import AppKit
import Foundation

/// 鼠标悬停顶部菜单栏空白区自动展开监听器：
/// - 默认关闭，开启后仅监听 `.mouseMoved`（零输入监控权限）
/// - 须在顶部空白区连续驻留 250ms 才触发，防止切换浏览器标签或划过菜单栏时误弹
@MainActor
final class HoverMonitor {
    static let dwellDelaySeconds: TimeInterval = 0.25

    var onHoverExpand: (() -> Void)?
    /// 提供当前光标是否落于所在屏幕顶部菜单栏空白区
    var evaluateBlankHoverEligibility: ((CGPoint) -> Bool)?

    private var globalMoveMonitor: Any?
    private var dwellTimer: Timer?
    private var hasTriggeredForCurrentEntry = false
    private(set) var isEnabled = false

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard !isEnabled || globalMoveMonitor == nil else { return }
            isEnabled = true
            startMonitoring()
        } else {
            stopMonitoring()
        }
    }

    /// 停止监听并同步将启用态归零，确保后续再次 `setEnabled(true)` 可正常重启
    func stopMonitoring() {
        isEnabled = false
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        cancelDwellTimer()
        hasTriggeredForCurrentEntry = false
    }

    private func startMonitoring() {
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        cancelDwellTimer()
        hasTriggeredForCurrentEntry = false

        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleMouseMoved(toAppKitPoint: location)
            }
        }
    }

    private func handleMouseMoved(toAppKitPoint point: CGPoint) {
        guard isEnabled else { return }
        let eligible = evaluateBlankHoverEligibility?(point) ?? false

        if !eligible {
            cancelDwellTimer()
            hasTriggeredForCurrentEntry = false
            return
        }

        if hasTriggeredForCurrentEntry || dwellTimer != nil {
            return
        }

        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwellDelaySeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.dwellTimer = nil
                let stillEligible = self.evaluateBlankHoverEligibility?(NSEvent.mouseLocation) ?? false
                guard stillEligible else { return }
                self.hasTriggeredForCurrentEntry = true
                self.onHoverExpand?()
            }
        }
    }

    private func cancelDwellTimer() {
        dwellTimer?.invalidate()
        dwellTimer = nil
    }
}
