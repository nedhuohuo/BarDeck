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

/// 自动隐藏菜单栏临时唤出状态（步骤完成后必须调用 `restoreCursor` 复原）
struct MenuBarRevealToken {
    let didMoveCursor: Bool
    let savedCursorLocation: CGPoint?
}

/// 权限监听、TCC 主动登记、屏幕几何读取与自动隐藏菜单栏检测服务
@MainActor
final class PermissionService {
    private var onboardingPollTimer: Timer?

    func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func isScreenRecordingGranted() -> Bool {
        CGPreflightScreenCaptureAccess()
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
            screenRecordingGranted: isScreenRecordingGranted(),
            menuBarAutoHidden: isMenuBarAutoHidden()
        )
    }

    /// 先主动向系统 TCC 登记（M0 避坑 #3），再打开系统设置 → 辅助功能页
    func requestAccessibilityAndOpenSettings() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacyPane(anchor: "Privacy_Accessibility")
    }

    /// 先主动调用 `CGRequestScreenCaptureAccess()` 完成 TCC 登记（M0 避坑 #3），再打开系统设置 → 屏幕录制页
    func requestScreenRecordingAndOpenSettings() {
        _ = CGRequestScreenCaptureAccess()
        openPrivacyPane(anchor: "Privacy_ScreenCapture")
    }

    func openAccessibilitySettingsOnly() {
        openPrivacyPane(anchor: "Privacy_Accessibility")
    }

    func openScreenRecordingSettingsOnly() {
        openPrivacyPane(anchor: "Privacy_ScreenCapture")
    }

    /// 引导窗打开期间每 500ms 轮询权限状态，授权后自动推进流程；关闭引导窗时务必停止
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

    /// 读取指定屏幕（默认主屏）的菜单栏高度与刘海几何信息；无可用显示器时返回 `nil`，绝不编造假尺寸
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

    /// 按顶部菜单栏带定位状态栏触发器所在屏幕（与 `MenuBarScanner.isTriggerFrame` 保持唯一真相源）：
    /// `midX ∈ [minX - 4, maxX + 4]` 且 `midY ∈ [maxY - 60, maxY + 60]`，
    /// 杜绝自动隐藏收起态下主屏触发器（`midY ≈ maxY + 16.5`）被误判落入正上方外接屏。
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

    /// 采样指定屏幕（或默认主屏）顶部 Layer 25 状态栏窗口的中位 Y 坐标，兼容全部上下/左右多显示器
    func sampleTopMenuBarMinY(for geometry: ScreenMenuBarGeometry? = nil) -> Double? {
        if let geometry {
            let primaryMaxY = Double(NSScreen.screens.first?.frame.maxY ?? geometry.screenFrame.maxY)
            let cgTopY = primaryMaxY - Double(geometry.screenFrame.maxY)
            return Self.sampleTopMenuBarMinY(
                cgTopY: cgTopY,
                screenMinX: Double(geometry.screenFrame.minX),
                screenMaxX: Double(geometry.screenFrame.maxX)
            )
        }
        return Self.sampleTopMenuBarMinY(cgTopY: 0.0, screenMinX: nil, screenMaxX: nil)
    }

    private nonisolated static func sampleTopMenuBarMinY(
        cgTopY: Double,
        screenMinX: Double?,
        screenMaxX: Double?
    ) -> Double? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let minBandY = cgTopY - 60.0
        let maxBandY = cgTopY + 10.0
        var candidateYs: [Double] = []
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
            guard h >= 18.0 && h <= 45.0 && w > 0.0 && y >= minBandY && y <= maxBandY else {
                continue
            }
            if let minX = screenMinX, let maxX = screenMaxX {
                let midX = Double(bounds.midX)
                guard midX >= minX - 2.0 && midX <= maxX + 2.0 else {
                    continue
                }
            }
            candidateYs.append(y)
        }

        guard !candidateYs.isEmpty else {
            return nil
        }
        candidateYs.sort()
        return candidateYs[candidateYs.count / 2]
    }

    /// 精确判断目标屏菜单栏此刻是否真正展开可见：
    /// 必须存在至少 1 个目标屏 Layer 25 窗口同时满足 `minY >= cgTopY - 2.0` 且 `kCGWindowIsOnscreen == true`，
    /// 且目标屏为主屏时进一步要求 `NSMenu.menuBarVisible() == true`（避免自动隐藏态下 y=0 但未 onscreen 的假可见）。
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

    /// 自动隐藏菜单栏模式下，先将光标移至目标屏 Quartz 真实顶边右上安全角唤出菜单栏，
    /// 轮询直至 `isMenuBarCurrentlyVisible == true` 后再等待 `60ms` 让 WindowServer 完成帧合成（支持取消立即退出）
    func ensureMenuBarRevealedIfNeeded(geometry: ScreenMenuBarGeometry, timeoutMs: Int = 500) async -> MenuBarRevealToken {
        guard !Task.isCancelled else {
            return MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }

        guard isMenuBarAutoHidden() && !isMenuBarCurrentlyVisible(on: geometry) else {
            return MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }

        // 将目标屏顶边换算为 Quartz 全局坐标系顶边，兼容全部上下/左右多显示器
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
        var didBecomeVisible = false

        while Date() < deadline {
            if Task.isCancelled {
                break
            }
            if isMenuBarCurrentlyVisible(on: geometry) {
                didBecomeVisible = true
                break
            }
            do {
                try await Task.sleep(nanoseconds: 25_000_000)
            } catch {
                // Task 被取消时立即跳出，避免在 @MainActor 上空转死循环
                break
            }
        }

        // 命中可见后再额外等待 60ms，确保 WindowServer 完成展开动画与帧合成再抓图
        if didBecomeVisible && !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: 60_000_000)
            } catch {
                // 忽略取消，立即返回交由调用方复原光标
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

    private func openPrivacyPane(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
