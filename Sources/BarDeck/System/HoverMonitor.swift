import AppKit
import Foundation

/// 鼠标悬停 BarDeck 触发图标自动展开（移走自动收起）监听器：
/// - 仅监听全局与本地 `.mouseMoved`（零输入监控权限、零 `.keyDown`）
/// - 光标进入 `triggerFrame.insetBy(dx: -4, dy: -4)` 停留 150ms 自动呼出 Popover
/// - 仅当 Popover 由悬停呼出时，光标离开「触发图标 ∪ Popover ∪ 两者垂直桥接带」280ms 后自动收起
/// - 用户主动点击/Esc 关闭后，若光标仍停留在触发图标上则要求移开一次再重新武装，避免 150ms 立即弹回
@MainActor
final class HoverMonitor {
    static let openDwellSeconds: TimeInterval = 0.15
    static let closeLeaveDelaySeconds: TimeInterval = 0.28

    var onHoverOpen: (() -> Void)?
    var onHoverClose: (() -> Void)?

    var triggerWindowFrameProvider: (() -> CGRect?)?
    var popoverWindowFrameProvider: (() -> CGRect?)?
    var isPopoverOpenProvider: (() -> Bool)?
    var wasOpenedByHoverProvider: (() -> Bool)?

    private nonisolated(unsafe) var globalMoveMonitor: Any?
    private nonisolated(unsafe) var localMoveMonitor: Any?
    private nonisolated(unsafe) var openDwellTimer: Timer?
    private nonisolated(unsafe) var closeLeaveTimer: Timer?
    private var requireCursorLeaveBeforeReopen = false
    private(set) var isEnabled = false

    deinit {
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMoveMonitor {
            NSEvent.removeMonitor(monitor)
        }
        openDwellTimer?.invalidate()
        closeLeaveTimer?.invalidate()
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard !isEnabled || globalMoveMonitor == nil else { return }
            isEnabled = true
            startMonitoring()
        } else {
            stopMonitoring()
        }
    }

    func stopMonitoring() {
        isEnabled = false
        requireCursorLeaveBeforeReopen = false
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        if let monitor = localMoveMonitor {
            NSEvent.removeMonitor(monitor)
            localMoveMonitor = nil
        }
        cancelOpenDwellTimer()
        cancelCloseLeaveTimer()
    }

    func resetTimers() {
        cancelOpenDwellTimer()
        cancelCloseLeaveTimer()
    }

    /// 主动点击/Esc 关闭 Popover 后调用：若光标此刻仍在触发图标上，要求光标离开触发图标一次后再重新武装悬停展开
    func suppressReopenUntilCursorLeavesTrigger() {
        cancelOpenDwellTimer()
        cancelCloseLeaveTimer()
        if let triggerFrame = triggerWindowFrameProvider?(),
           triggerFrame.insetBy(dx: -4.0, dy: -4.0).contains(NSEvent.mouseLocation) {
            requireCursorLeaveBeforeReopen = true
        } else {
            requireCursorLeaveBeforeReopen = false
        }
    }

    private func startMonitoring() {
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        if let monitor = localMoveMonitor {
            NSEvent.removeMonitor(monitor)
            localMoveMonitor = nil
        }
        cancelOpenDwellTimer()
        cancelCloseLeaveTimer()

        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleMouseMoved(toAppKitPoint: NSEvent.mouseLocation)
            }
        }

        localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.handleMouseMoved(toAppKitPoint: NSEvent.mouseLocation)
            return event
        }
    }

    private func handleMouseMoved(toAppKitPoint point: CGPoint) {
        guard isEnabled else { return }
        guard let isOpen = isPopoverOpenProvider?() else { return }

        if !isOpen {
            cancelCloseLeaveTimer()
            guard let triggerFrame = triggerWindowFrameProvider?(),
                  triggerFrame.insetBy(dx: -4.0, dy: -4.0).contains(point) else {
                requireCursorLeaveBeforeReopen = false
                cancelOpenDwellTimer()
                return
            }
            if requireCursorLeaveBeforeReopen {
                cancelOpenDwellTimer()
                return
            }
            if openDwellTimer == nil {
                openDwellTimer = Timer.scheduledTimer(
                    withTimeInterval: Self.openDwellSeconds,
                    repeats: false
                ) { [weak self] firedTimer in
                    MainActor.assumeIsolated {
                        guard let self, self.isEnabled, firedTimer === self.openDwellTimer else { return }
                        self.openDwellTimer = nil
                        guard let currentlyOpen = self.isPopoverOpenProvider?(),
                              !currentlyOpen,
                              !self.requireCursorLeaveBeforeReopen,
                              let latestTrigger = self.triggerWindowFrameProvider?(),
                              latestTrigger.insetBy(dx: -4.0, dy: -4.0).contains(NSEvent.mouseLocation) else {
                            return
                        }
                        self.onHoverOpen?()
                    }
                }
            }
            return
        }

        // Popover 已打开：仅当由悬停呼出时启用「移出安全保留区 280ms 自动收起」
        cancelOpenDwellTimer()
        guard wasOpenedByHoverProvider?() == true else {
            cancelCloseLeaveTimer()
            return
        }

        if isPointInsideSafeRetentionZone(point) {
            cancelCloseLeaveTimer()
            return
        }

        if closeLeaveTimer == nil {
            closeLeaveTimer = Timer.scheduledTimer(
                withTimeInterval: Self.closeLeaveDelaySeconds,
                repeats: false
            ) { [weak self] firedTimer in
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled, firedTimer === self.closeLeaveTimer else { return }
                    self.closeLeaveTimer = nil
                    guard self.isPopoverOpenProvider?() == true,
                          self.wasOpenedByHoverProvider?() == true else {
                        return
                    }
                    if !self.isPointInsideSafeRetentionZone(NSEvent.mouseLocation) {
                        self.onHoverClose?()
                    }
                }
            }
        }
    }

    /// 安全保留区 = `triggerFrame(-6,-8)` ∪ `popoverFrame(-6,-6)` ∪ 两者之间的垂直衔接桥接带
    private func isPointInsideSafeRetentionZone(_ point: CGPoint) -> Bool {
        let triggerSafe = triggerWindowFrameProvider?()?.insetBy(dx: -6.0, dy: -8.0)
        let popoverSafe = popoverWindowFrameProvider?()?.insetBy(dx: -6.0, dy: -6.0)

        if let triggerSafe, triggerSafe.contains(point) {
            return true
        }
        if let popoverSafe, popoverSafe.contains(point) {
            return true
        }
        if let triggerSafe, let popoverSafe {
            let bridgeMinX = min(triggerSafe.minX, popoverSafe.minX)
            let bridgeMaxX = max(triggerSafe.maxX, popoverSafe.maxX)
            let bridgeMinY = min(popoverSafe.maxY, triggerSafe.minY)
            let bridgeMaxY = max(popoverSafe.maxY, triggerSafe.minY)
            let bridgeRect = CGRect(
                x: bridgeMinX,
                y: bridgeMinY,
                width: max(0.0, bridgeMaxX - bridgeMinX),
                height: max(0.0, bridgeMaxY - bridgeMinY)
            )
            if bridgeRect.contains(point) {
                return true
            }
        }
        return false
    }

    private func cancelOpenDwellTimer() {
        openDwellTimer?.invalidate()
        openDwellTimer = nil
    }

    private func cancelCloseLeaveTimer() {
        closeLeaveTimer?.invalidate()
        closeLeaveTimer = nil
    }
}
