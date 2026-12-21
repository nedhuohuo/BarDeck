import AppKit
import ApplicationServices
import BarDeckCore
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation

/// 点击二级悬浮条图标时的交互类型
enum SecondaryClickKind: Equatable {
    case left
    case right
    case optionLeft
}

/// 分层点击转发结果
enum ClickForwardOutcome: Equatable {
    /// Tier 1：`AXPress` 无闪屏直接触发成功
    case axPressSucceeded
    /// Tier 2：已在顶部可见区转发合成点击，调用方需在外部点击或 Esc 后归位分隔符
    case forwardedInVisibleZone
    /// Tier 3：顶部右侧满载无法滑入可见区，自动转入原位展开兜底态
    case fellBackToInPlaceExpand
    /// 转发过程中被取消（例如应用退出或新一轮操作打断）
    case cancelled
}

/// 分层点击转发与辅助功能优雅注销服务：
/// - Tier 1：左键无修饰键且存在 AX 元素时优先 `AXPress`（设 0.15s 短超时，零闪烁）
/// - Tier 2：右键 / Option+点击 / AXPress 失败时临时展开可见区并转发带窗口目标的 CGEvent
/// - Tier 3：若顶部常驻满载无法滑入可见区，平滑转入原位展开兜底态，绝不静默吞点击
@MainActor
final class ClickForwarder {
    private let scanner: MenuBarScanner
    private let permissionService: PermissionService

    init(scanner: MenuBarScanner, permissionService: PermissionService) {
        self.scanner = scanner
        self.permissionService = permissionService
    }

    func forwardClick(
        item: ScannedMenuBarItem,
        axElement: AXUIElement?,
        kind: SecondaryClickKind,
        geometry: ScreenMenuBarGeometry,
        beforeVisibleExpand: @escaping @MainActor () -> Void,
        expandCurtain: @escaping @MainActor () -> Void
    ) async -> ClickForwardOutcome {
        guard !Task.isCancelled else {
            return .cancelled
        }

        // Tier 1：普通左键优先无闪屏 AXPress（设置短超时防止阻塞主线程）
        if kind == .left, let axElement {
            AXUIElementSetMessagingTimeout(axElement, MenuBarScanner.axMessagingTimeoutSeconds)
            let result = AXUIElementPerformAction(axElement, kAXPressAction as CFString)
            if result == .success {
                return .axPressSucceeded
            }
        }

        guard !Task.isCancelled else {
            return .cancelled
        }

        // Tier 2：收起悬浮条并临时展开物理分隔符，使目标项滑入顶部刘海右侧可见区
        beforeVisibleExpand()
        let revealToken = await permissionService.ensureMenuBarRevealedIfNeeded(geometry: geometry, timeoutMs: 300)
        if Task.isCancelled {
            permissionService.restoreCursor(from: revealToken)
            return .cancelled
        }

        expandCurtain()

        // 等待系统完成菜单栏重排（约 90ms）
        do {
            try await Task.sleep(nanoseconds: 90_000_000)
        } catch {
            permissionService.restoreCursor(from: revealToken)
            return .cancelled
        }

        guard !Task.isCancelled else {
            permissionService.restoreCursor(from: revealToken)
            return .cancelled
        }

        // 严逻辑 #10：严格校验目标窗口已进入 `visibleRightMinX`（无放宽容差）
        guard let updatedBounds = scanner.findWindowBounds(windowID: item.windowID),
              Double(updatedBounds.minX) >= geometry.visibleRightMinX else {
            permissionService.restoreCursor(from: revealToken)
            return .fellBackToInPlaceExpand
        }

        let targetPoint = CGPoint(x: updatedBounds.midX, y: updatedBounds.midY)
        let savedCursor = revealToken.savedCursorLocation ?? CGEvent(source: nil)?.location

        let didPost = postSyntheticClick(
            at: targetPoint,
            windowID: item.windowID,
            kind: kind
        )

        if let saved = savedCursor {
            do {
                try await Task.sleep(nanoseconds: 25_000_000)
            } catch {
                CGWarpMouseCursorPosition(saved)
                return .cancelled
            }
            CGWarpMouseCursorPosition(saved)
        }

        return didPost ? .forwardedInVisibleZone : .fellBackToInPlaceExpand
    }

    /// 判断指定 AppKit 坐标点是否命中第三方应用弹出的菜单/Popover 浮层窗口：
    /// 命中时外部点击自动收起不应提前推走宿主状态栏图标，防止误杀正在交互的第三方弹窗
    func isPointInsideThirdPartyPopupWindow(appKitPoint: CGPoint) -> Bool {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else {
            return false
        }
        let cgPoint = CGPoint(x: appKitPoint.x, y: primaryMaxY - appKitPoint.y)

        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let ownPID = Int(getpid())
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int else {
                continue
            }
            // 普通应用主窗口（layer <= 0）不属于菜单/Popover 浮层；跳过桌面与常规窗口
            if layer <= 0 {
                continue
            }
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? Int, ownerPID != ownPID else {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 0 && bounds.height > 0 else {
                continue
            }
            // 排除顶部菜单栏条本身（layer 25 且高度 <= 45pt）
            if layer == 25 && bounds.height <= 45.0 {
                continue
            }
            if bounds.contains(cgPoint) {
                return true
            }
        }
        return false
    }

    /// 通过已有辅助功能权限发送系统原生注销快捷键 `⇧⌘Q`，不触发 Automation/AppleEvents 权限弹窗
    func triggerGracefulLogoutViaAccessibility() -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false) else {
            return false
        }
        let flags: CGEventFlags = [.maskCommand, .maskShift]
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func postSyntheticClick(
        at point: CGPoint,
        windowID: UInt32,
        kind: SecondaryClickKind
    ) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return false
        }

        let downType: CGEventType
        let upType: CGEventType
        let button: CGMouseButton
        var flags: CGEventFlags = []

        switch kind {
        case .left:
            downType = .leftMouseDown
            upType = .leftMouseUp
            button = .left
        case .right:
            downType = .rightMouseDown
            upType = .rightMouseUp
            button = .right
        case .optionLeft:
            downType = .leftMouseDown
            upType = .leftMouseUp
            button = .left
            flags = .maskAlternate
        }

        CGWarpMouseCursorPosition(point)

        guard let downEvent = CGEvent(
            mouseEventSource: source,
            mouseType: downType,
            mouseCursorPosition: point,
            mouseButton: button
        ),
        let upEvent = CGEvent(
            mouseEventSource: source,
            mouseType: upType,
            mouseCursorPosition: point,
            mouseButton: button
        ) else {
            return false
        }

        downEvent.flags = flags
        upEvent.flags = flags
        downEvent.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        upEvent.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))

        downEvent.post(tap: .cghidEventTap)
        upEvent.post(tap: .cghidEventTap)
        return true
    }
}
