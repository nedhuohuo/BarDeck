import AppKit
import ApplicationServices
import BarDeckCore
import CoreGraphics
import Foundation

/// 当前屏幕的菜单栏几何信息（同时提供 AppKit 左下角坐标系与 CG 顶部坐标系所需参数）
struct ScreenMenuBarGeometry: Equatable {
    /// AppKit 坐标系屏幕 frame
    let screenFrame: CGRect
    /// 顶部菜单栏高度（刘海屏约 37pt，普通外接屏约 24pt）
    let menuBarHeight: Double
    /// 刘海右侧可见区起点 X（非刘海屏退化为 screenFrame.minX）
    let visibleRightMinX: Double
    /// 刘海水平范围（非刘海屏为 nil）
    let notchRangeX: ClosedRange<Double>?
    /// 屏幕缩放倍率
    let backingScaleFactor: Double
}

/// 自动隐藏菜单栏临时唤出状态（供 Tier 2 点击转发使用，步骤完成后必须调用 `restoreCursor` 复原）
struct MenuBarRevealToken {
    let didMoveCursor: Bool
    let savedCursorLocation: CGPoint?
}

/// v2.0 单权限（仅辅助功能）监测、TCC 主动登记、屏幕几何读取与自动隐藏菜单栏唤出服务
@MainActor
final class PermissionService {
    private var onboardingPollTimer: Timer?

    func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// 读取系统全局 `_HIHideMenuBar` 状态（判断是否开启「自动隐藏菜单栏」）
    func isMenuBarAutoHidden() -> Bool {
        if let rawValue = CFPreferencesCopyAppValue("_HIHideMenuBar" as CFString, kCFPreferencesAnyApplication) {
            if let boolValue = rawValue as? Bool {
                return boolValue
            }
            if let numberValue = rawValue as? NSNumber {
                return numberValue.boolValue
            }
        }
        if let domain = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain),
           let numberValue = domain["_HIHideMenuBar"] as? NSNumber {
            return numberValue.boolValue
        }
        return false
    }

    func currentSnapshot() -> PermissionSnapshot {
        PermissionSnapshot(
            accessibilityTrusted: isAccessibilityTrusted(),
            menuBarAutoHidden: isMenuBarAutoHidden()
        )
    }

    /// 先主动向系统 TCC 登记，再打开系统设置 → 辅助功能页
    func requestAccessibilityAndOpenSettings() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettingsOnly()
    }

    func openAccessibilitySettingsOnly() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// 引导窗打开期间每 500ms 轮询辅助功能状态，授权通过自动推进至完成态
    func startOnboardingPolling(onUpdate: @escaping @MainActor (PermissionSnapshot) -> Void) {
        stopOnboardingPolling()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                onUpdate(self.currentSnapshot())
            }
        }
        onboardingPollTimer = timer
    }

    func stopOnboardingPolling() {
        onboardingPollTimer?.invalidate()
        onboardingPollTimer = nil
    }

    /// 读取指定屏幕（默认主屏）的菜单栏高度与刘海几何信息；无可用显示器时返回 `nil`
    func readScreenGeometry(for targetScreen: NSScreen? = nil) -> ScreenMenuBarGeometry? {
        guard let screen = targetScreen ?? NSScreen.main ?? NSScreen.screens.first else {
            return nil
        }

        let frame = screen.frame
        let leftArea = screen.auxiliaryTopLeftArea
        let rightArea = screen.auxiliaryTopRightArea

        var notchRange: ClosedRange<Double>?
        var visibleRightMinX = Double(frame.minX)
        var barHeight = 24.0

        if let left = leftArea, let right = rightArea, right.minX > left.maxX {
            notchRange = Double(left.maxX)...Double(right.minX)
            visibleRightMinX = Double(right.minX)
            barHeight = Double(max(left.height, right.height))
        } else if let right = rightArea {
            visibleRightMinX = Double(right.minX)
            barHeight = Double(right.height)
        } else {
            let inferred = Double(frame.maxY - screen.visibleFrame.maxY)
            if inferred >= 18.0 {
                barHeight = inferred
            }
        }

        return ScreenMenuBarGeometry(
            screenFrame: frame,
            menuBarHeight: barHeight,
            visibleRightMinX: visibleRightMinX,
            notchRangeX: notchRange,
            backingScaleFactor: Double(max(1.0, screen.backingScaleFactor))
        )
    }

    /// 按闭区间定位包含指定 AppKit 坐标点的屏幕（兼容顶部边缘 `y == screen.frame.maxY`）
    func screen(containingAppKitPoint point: CGPoint) -> NSScreen? {
        for screen in NSScreen.screens {
            let frame = screen.frame
            if point.x >= frame.minX && point.x <= frame.maxX
                && point.y >= frame.minY && point.y <= frame.maxY {
                return screen
            }
        }
        return nil
    }

    /// 按顶部菜单栏带定位状态栏触发器所在屏幕（防止自动隐藏收起态主屏触发器误落正上方外接屏）
    func screen(forMenuBarWindowFrame frame: CGRect) -> NSScreen? {
        let midX = Double(frame.midX)
        let midY = Double(frame.midY)
        var bestScreen: NSScreen?
        var bestDistance = Double.greatestFiniteMagnitude

        for screen in NSScreen.screens {
            let sFrame = screen.frame
            let matchesX = midX >= Double(sFrame.minX) - 4.0 && midX <= Double(sFrame.maxX) + 4.0
            let matchesTopBand = midY >= Double(sFrame.maxY) - 60.0 && midY <= Double(sFrame.maxY) + 60.0
            if matchesX && matchesTopBand {
                let dist = abs(Double(sFrame.maxY) - midY)
                if dist < bestDistance {
                    bestDistance = dist
                    bestScreen = screen
                }
            }
        }
        return bestScreen
    }

    /// 判断目标屏菜单栏此刻是否展开可见（供 Tier 2 点击转发在自动隐藏模式下按需唤出）
    func isMenuBarCurrentlyVisible(on geometry: ScreenMenuBarGeometry) -> Bool {
        let primaryScreen = NSScreen.screens.first
        let isPrimary = primaryScreen.map { $0.frame == geometry.screenFrame } ?? false
        if isPrimary && !NSMenu.menuBarVisible() {
            return false
        }

        let primaryMaxY = Double(primaryScreen?.frame.maxY ?? geometry.screenFrame.maxY)
        let cgTopY = primaryMaxY - Double(geometry.screenFrame.maxY)
        return Self.hasVisibleOnscreenMenuBarWindow(
            cgTopY: cgTopY,
            screenMinX: Double(geometry.screenFrame.minX),
            screenMaxX: Double(geometry.screenFrame.maxX)
        )
    }

    private nonisolated static func hasVisibleOnscreenMenuBarWindow(
        cgTopY: Double,
        screenMinX: Double,
        screenMaxX: Double
    ) -> Bool {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let minBandY = cgTopY - 60.0
        let maxBandY = cgTopY + 10.0
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 25 else {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let h = Double(bounds.height)
            let w = Double(bounds.width)
            let y = Double(bounds.minY)
            let midX = Double(bounds.midX)
            guard h >= 18.0 && h <= 45.0 && w > 0.0,
                  midX >= screenMinX && midX <= screenMaxX,
                  y >= minBandY && y <= maxBandY else {
                continue
            }
            let isOnscreen = (entry[kCGWindowIsOnscreen as String] as? Bool == true)
                || ((entry[kCGWindowIsOnscreen as String] as? Int) == 1)
            if isOnscreen && y >= cgTopY - 2.0 {
                return true
            }
        }
        return false
    }

    /// 自动隐藏菜单栏模式下，为 Tier 2 合成点击短暂唤出顶部菜单栏（支持取消立即退出）
    func ensureMenuBarRevealedIfNeeded(geometry: ScreenMenuBarGeometry, timeoutMs: Int = 500) async -> MenuBarRevealToken {
        guard !Task.isCancelled else {
            return MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }

        guard isMenuBarAutoHidden() && !isMenuBarCurrentlyVisible(on: geometry) else {
            return MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }

        let primaryMaxY = Double(NSScreen.screens.first?.frame.maxY ?? geometry.screenFrame.maxY)
        let cgTopY = primaryMaxY - Double(geometry.screenFrame.maxY)
        let revealPoint = CGPoint(x: Double(geometry.screenFrame.maxX) - 24.0, y: cgTopY + 1.0)

        let savedLocation = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(revealPoint)
        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: revealPoint,
            mouseButton: .left
        ) {
            moveEvent.post(tap: .cghidEventTap)
        }

        let effectiveTimeoutMs = max(timeoutMs, 500)
        let deadline = Date().addingTimeInterval(Double(effectiveTimeoutMs) / 1000.0)

        while Date() < deadline {
            if Task.isCancelled {
                break
            }
            if isMenuBarCurrentlyVisible(on: geometry) {
                break
            }
            do {
                try await Task.sleep(nanoseconds: 25_000_000)
            } catch {
                break
            }
        }

        return MenuBarRevealToken(didMoveCursor: true, savedCursorLocation: savedLocation)
    }

    /// 复原自动隐藏唤出前保存的光标位置
    func restoreCursor(from token: MenuBarRevealToken) {
        guard token.didMoveCursor, let saved = token.savedCursorLocation else {
            return
        }
        CGWarpMouseCursorPosition(saved)
    }
}
