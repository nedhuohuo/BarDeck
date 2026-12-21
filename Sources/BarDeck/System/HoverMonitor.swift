import AppKit
import Foundation

/// 鼠标悬停 BarDeck 触发图标自动展开（移走自动收起）监听器：
/// - 仅监听全局与本地 `.mouseMoved`（零输入监控权限、零 `.keyDown`）
/// - 光标进入 `triggerFrame.insetBy(dx: -4, dy: -4)` 停留 150ms 自动呼出 Popover
/// - 仅当 Popover 由悬停呼出时，光标离开「触发图标 ∪ Popover ∪ 两者垂直桥接带」280ms 后自动收起
/// - 用户主动点击触发图标打开时走原生 `.transient` 交互，不因移开鼠标误关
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

    private var globalMoveMonitor: Any?
    private var localMoveMonitor: Any?
    private var openDwellTimer: Timer?
    private var closeLeaveTimer: Timer?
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

    func stopMonitoring() {
        isEnabled = false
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
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleMouseMoved(toAppKitPoint: location)
            }
        }

        localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            let location = NSEvent.mouseLocation
            self?.handleMouseMoved(toAppKitPoint: location)
            return event
        }
    }

    private func handleMouseMoved(toAppKitPoint point: CGPoint) {
        guard isEnabled else { return }
        let isOpen = isPopoverOpenProvider?() ?? false

        if !isOpen {
            cancelCloseLeaveTimer()
            guard let triggerFrame = triggerWindowFrameProvider?(),
                  triggerFrame.insetBy(dx: -4.0, dy: -4.0).contains(point) else {
                cancelOpenDwellTimer()
                return
            }
            if openDwellTimer == nil {
                openDwellTimer = Timer.scheduledTimer(
                    withTimeInterval: Self.openDwellSeconds,
                    repeats: false
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isEnabled else { return }
                        self.openDwellTimer = nil
                        guard !(self.isPopoverOpenProvider?() ?? false),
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
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isEnabled else { return }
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
