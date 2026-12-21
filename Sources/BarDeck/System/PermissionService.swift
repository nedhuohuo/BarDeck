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

    /// 读取指定屏幕（默认主屏）的菜单栏高度与刘海几何信息
    func readScreenGeometry(for targetScreen: NSScreen? = nil) -> ScreenMenuBarGeometry {
        let screen = targetScreen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else {
            return ScreenMenuBarGeometry(
                screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                menuBarHeight: 37.0,
                visibleRightMinX: 0.0,
                notchRangeX: nil,
                backingScaleFactor: 2.0
            )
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

    /// 根据 AppKit 坐标点定位所属屏幕
    func screen(containingAppKitPoint point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// 采样顶部 Layer 25 状态栏窗口的最小 Y 坐标，用于判断是否处于自动隐藏收回态（`y < -2`）
    nonisolated func sampleTopMenuBarMinY() -> Double? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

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
            if h >= 18.0 && h <= 45.0 && w > 0.0 && y >= -60.0 && y <= 10.0 {
                candidateYs.append(y)
            }
        }

        guard !candidateYs.isEmpty else {
            return nil
        }
        candidateYs.sort()
        return candidateYs[candidateYs.count / 2]
    }

    /// 自动隐藏菜单栏模式下，先将光标移至屏幕右上安全角 `(maxX - 24, 1)` 唤出菜单栏（最多轮询 350ms）
    func ensureMenuBarRevealedIfNeeded(geometry: ScreenMenuBarGeometry, timeoutMs: Int = 350) async -> MenuBarRevealToken {
        let initialMinY = sampleTopMenuBarMinY()
        let isCurrentlyHidden = initialMinY.map { $0 < -2.0 } ?? false
        guard isMenuBarAutoHidden() && isCurrentlyHidden else {
            return MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }

        let savedLocation = CGEvent(source: nil)?.location
        let revealPoint = CGPoint(x: Double(geometry.screenFrame.maxX) - 24.0, y: 1.0)
        CGWarpMouseCursorPosition(revealPoint)
        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: revealPoint,
            mouseButton: .left
        ) {
            moveEvent.post(tap: .cghidEventTap)
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if let currentY = sampleTopMenuBarMinY(), currentY >= -2.0 {
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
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
