import AppKit
import Foundation

/// 鼠标悬停顶部菜单栏空白区自动展开监听器：
/// - 默认关闭，开启后仅监听 `.mouseMoved`（零输入监控权限）
/// - 须在顶部空白区连续驻留 250ms 才触发，防止切换浏览器标签或划过菜单栏时误弹
@MainActor
final class HoverMonitor {
    static let dwellDelaySeconds: TimeInterval = 0.25

    var onHoverExpand: (() -> Void)?
    /// 提供当前是否允许悬停展开及左侧边界（避免落入左侧应用菜单或右侧已有图标区）
    var evaluateBlankHoverEligibility: ((CGPoint) -> Bool)?

    private var globalMoveMonitor: Any?
    private var dwellTimer: Timer?
    private var hasTriggeredForCurrentEntry = false
    private(set) var isEnabled = false

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            startMonitoring()
        } else {
            stopMonitoring()
        }
    }

    func stopMonitoring() {
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        cancelDwellTimer()
        hasTriggeredForCurrentEntry = false
    }

    private func startMonitoring() {
        stopMonitoring()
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

        // 同一次进入空白区只触发一次，避免反复抖动
        if hasTriggeredForCurrentEntry || dwellTimer != nil {
            return
        }

        dwellTimer = Timer.scheduledTimer(withTimeInterval: Self.dwellDelaySeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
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
