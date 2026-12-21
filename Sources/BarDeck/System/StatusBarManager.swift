import AppKit
import BarDeckCore
import CoreGraphics
import Foundation

/// 物理分隔符（curtainItem）的三种运行状态
enum CurtainPhysicalState: Equatable {
    /// 未授辅助功能或退出态：移除 curtainItem，绝不介入或隐藏任何图标（AC-03 / AC-13）
    case inactive
    /// 日常收纳态：curtainItem 拉长至 10_000pt，紧贴 triggerItem 紧左侧将左侧图标推离屏幕外隐藏
    case collapsed
    /// 原位展开 / 临时腾位态：curtainItem 归零，隐藏图标滑回顶部菜单栏可见
    case expanded
}

/// 顶部双 `NSStatusItem` 管理器：
/// - `triggerItem` 始终在右侧充当物理分隔锚点与交互入口（左键 `.leftMouseDown` 立即响应避免焦点扰动）
/// - `curtainItem` 紧贴 `triggerItem` 左侧，仅在辅助功能已授予后创建，退出时同步归零并移除（AC-13）
/// - 基于 macOS 26.6.2 Step 0 实测机制：通过轮换 `autosaveName` + 预写 `triggerPreferred + 1.0` + 先 `length=1` 后 `180ms` 拉长至 `10_000` 实现 0pt 紧贴吸合与插队自愈（AC-15）
@MainActor
final class StatusBarManager: NSObject {
    static let triggerAutosaveName = "com.bardeck.statusitem.trigger"
    static let curtainAutosavePrefix = "com.bardeck.statusitem.curtain"
    static let preferredPositionKeyPrefix = "NSStatusItem Preferred Position "
    static let triggerPreferredPositionKey = preferredPositionKeyPrefix + triggerAutosaveName
    static let collapsedCurtainLength: CGFloat = 10_000.0
    static let triggerItemLength: CGFloat = 26.0

    /// 首次无位置记录时的默认右侧偏移下限（约留出时钟/控制中心/Wi-Fi/电池系统常驻位）
    private static let defaultTriggerMinPreferredPosition: Double = 220.0
    private static let defaultTriggerFallbackPreferredPosition: Double = 240.0
    private static let maxSnapRetriesPerTriggerPosition = 2

    var onLeftClick: (() -> Void)?
    var onToggleInPlaceExpand: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenPermissionsRecovery: (() -> Void)?
    var onQuitRequested: (() -> Void)?
    /// 方案 A 在屏静默预抓钩子：在 `curtainItem.length == 1` 落位后、拉长推离第三方图标前执行一次在屏并发抓图
    var onBeforeCurtainCollapse: (() async -> Void)?

    private var triggerItem: NSStatusItem?
    private var curtainItem: NSStatusItem?
    private var warningDotView: NSView?

    private var triggerMoveObserver: NSObjectProtocol?
    private var triggerMoveDebounceTask: Task<Void, Never>?
    private var curtainSnapTask: Task<Void, Never>?
    private var postCollapseVerifyTask: Task<Void, Never>?

    private var curtainSequence: Int = 0
    private var isCurtainSnapInFlight = false
    private var lastSnapTriggerPreferred: Double?
    private var snapRetryCountForCurrentTriggerPos = 0

    private(set) var curtainState: CurtainPhysicalState = .inactive
    private var currentMode: OperationalMode = .blockedOnboarding
    private var currentStyle: TriggerIconStyle = .chevron
    private var isSecondaryBarOpen: Bool = false

    /// 同步运行模式、触发图标样式与物理分隔符形态。
    /// 严守 AC-03：当 `mode == .blockedOnboarding` 时严禁创建或拉长 `curtainItem`。
    func configure(
        mode: OperationalMode,
        iconStyle: TriggerIconStyle,
        isSecondaryBarOpen: Bool
    ) {
        currentMode = mode
        currentStyle = iconStyle
        self.isSecondaryBarOpen = isSecondaryBarOpen

        ensureTriggerItemExists()

        if mode == .blockedOnboarding {
            removeCurtainItemIfNeeded()
            curtainState = .inactive
        } else if curtainState == .inactive {
            setCurtainState(.collapsed)
        } else if curtainState == .collapsed {
            ensureCurtainSnappedLeftOfTrigger()
        }

        updateTriggerAppearance()
    }

    /// 切换物理分隔符形态；未授辅助功能时强制保持 `.inactive`
    func setCurtainState(_ state: CurtainPhysicalState) {
        if currentMode == .blockedOnboarding {
            removeCurtainItemIfNeeded()
            curtainState = .inactive
            updateTriggerAppearance()
            return
        }

        switch state {
        case .inactive:
            removeCurtainItemIfNeeded()
            curtainState = .inactive
        case .collapsed:
            curtainState = .collapsed
            postCollapseVerifyTask?.cancel()
            postCollapseVerifyTask = nil
            if curtainItem == nil {
                rebuildAndSnapCurtainLeftOfTrigger()
            } else if !isCurtainSnapInFlight {
                curtainItem?.length = Self.collapsedCurtainLength
                // 收起后延迟复查一次，若展开期间有图标插队进入夹缝则自动吸合纠偏
                postCollapseVerifyTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: 220_000_000)
                    } catch {
                        return
                    }
                    self?.ensureCurtainSnappedLeftOfTrigger()
                }
            }
        case .expanded:
            curtainSnapTask?.cancel()
            curtainSnapTask = nil
            postCollapseVerifyTask?.cancel()
            postCollapseVerifyTask = nil
            isCurtainSnapInFlight = false
            if curtainItem == nil {
                createSimpleExpandedCurtain()
            }
            curtainItem?.length = 0.0
            curtainState = .expanded
        }

        updateTriggerAppearance()
    }

    /// 完成显式整理或同步后，跳过重复预抓钩子直接强制重建并 0pt 吸合幕布（避免二次在屏抓图）
    func collapseAndSnapCurtainWithoutPreCapture() {
        if currentMode == .blockedOnboarding {
            removeCurtainItemIfNeeded()
            curtainState = .inactive
            updateTriggerAppearance()
            return
        }
        curtainState = .collapsed
        postCollapseVerifyTask?.cancel()
        postCollapseVerifyTask = nil
        rebuildAndSnapCurtainLeftOfTrigger(runPreCaptureHook: false)
        updateTriggerAppearance()
    }

    /// 校验隐藏幕布是否紧贴 `triggerItem` 紧左侧（容差 4pt）；若存在夹缝插队或左右反转则自动重建吸合（AC-15）
    func ensureCurtainSnappedLeftOfTrigger() {
        guard currentMode != .blockedOnboarding,
              curtainState == .collapsed,
              !isCurtainSnapInFlight else {
            return
        }
        guard let triggerFrame = triggerItem?.button?.window?.frame, triggerFrame.width > 0 else {
            return
        }

        let triggerPreferred = resolveCurrentTriggerPreferredPosition(triggerFrame: triggerFrame)

        if let curtainFrame = curtainItem?.button?.window?.frame {
            let delta = Double(triggerFrame.minX - curtainFrame.maxX)
            let isReversed = curtainFrame.minX > triggerFrame.minX
            let isWideEnough = Double(curtainFrame.width) >= 1000.0
            // 幕布右边界紧贴触发图标左边界（±4pt）且未反转、宽度已展开，无需重建
            if !isReversed && isWideEnough && abs(delta) <= 4.0 {
                lastSnapTriggerPreferred = triggerPreferred
                snapRetryCountForCurrentTriggerPos = 0
                return
            }
        }

        // 防死循环守卫：同一 triggerPreferred 下吸合重试上限 2 次
        if let last = lastSnapTriggerPreferred, abs(last - triggerPreferred) < 1.0 {
            if snapRetryCountForCurrentTriggerPos >= Self.maxSnapRetriesPerTriggerPosition {
                NSLog(
                    "BarDeck curtain snap reached retry cap (%d) at triggerPreferred=%.1f; skipping further rebuild",
                    Self.maxSnapRetriesPerTriggerPosition,
                    triggerPreferred
                )
                return
            }
            snapRetryCountForCurrentTriggerPos += 1
        } else {
            lastSnapTriggerPreferred = triggerPreferred
            snapRetryCountForCurrentTriggerPos = 1
        }

        rebuildAndSnapCurtainLeftOfTrigger(explicitTriggerPreferred: triggerPreferred)
    }

    func updateSecondaryBarOpenState(_ isOpen: Bool) {
        isSecondaryBarOpen = isOpen
        updateTriggerAppearance()
    }

    /// 退出前强制同步归零并移除全部状态栏项与监听（AC-13 安全红线）
    func teardownAllAndRestoreMenuBar() {
        triggerMoveDebounceTask?.cancel()
        triggerMoveDebounceTask = nil
        curtainSnapTask?.cancel()
        curtainSnapTask = nil
        postCollapseVerifyTask?.cancel()
        postCollapseVerifyTask = nil
        isCurtainSnapInFlight = false

        if let observer = triggerMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            triggerMoveObserver = nil
        }

        let systemBar = NSStatusBar.system
        if let curtain = curtainItem {
            curtain.length = 0.0
            systemBar.removeStatusItem(curtain)
            curtainItem = nil
        }
        if let trigger = triggerItem {
            trigger.button?.highlight(false)
            systemBar.removeStatusItem(trigger)
            triggerItem = nil
        }
        warningDotView = nil
        curtainState = .inactive
    }

    /// 返回 BarDeck 自身状态栏窗口的安全 `UInt32` 窗口编号集合（严格遵守 M0 避坑 #1：`UInt32(exactly:)`）
    func ownWindowIDs() -> Set<UInt32> {
        var ids: Set<UInt32> = []
        if let num = triggerItem?.button?.window?.windowNumber,
           let wid = UInt32(exactly: num) {
            ids.insert(wid)
        }
        if let num = curtainItem?.button?.window?.windowNumber,
           let wid = UInt32(exactly: num) {
            ids.insert(wid)
        }
        return ids
    }

    /// 返回 BarDeck 自身 `triggerItem` 与 `curtainItem` 窗口在 CG 顶部坐标系下的外接矩形（供扫描四重硬过滤）
    func ownStatusItemFramesInCG() -> [CGRect] {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else {
            return []
        }
        var frames: [CGRect] = []
        if let tFrame = triggerItem?.button?.window?.frame, tFrame.width > 0 {
            frames.append(CGRect(
                x: tFrame.minX,
                y: primaryMaxY - tFrame.maxY,
                width: tFrame.width,
                height: tFrame.height
            ))
        }
        if let cFrame = curtainItem?.button?.window?.frame, cFrame.width > 0 {
            frames.append(CGRect(
                x: cFrame.minX,
                y: primaryMaxY - cFrame.maxY,
                width: cFrame.width,
                height: cFrame.height
            ))
        }
        return frames
    }

    /// 获取触发图标在 AppKit 屏幕坐标系下的窗口矩形（供二级悬浮条居中对齐与外部点击排除）
    func triggerWindowFrameInAppKit() -> CGRect? {
        triggerItem?.button?.window?.frame
    }

    /// 获取触发图标左边界 `minX`；窗口尚不可用时返回 `nil`（严逻辑 #6：绝不编造假坐标）
    func triggerMinXInCG() -> Double? {
        guard let frame = triggerItem?.button?.window?.frame else {
            return nil
        }
        return Double(frame.minX)
    }

    // MARK: - 首次默认定位与 Step 0 验证吸合实现

    private func ensureTriggerItemExists() {
        guard triggerItem == nil else { return }

        // 首次安装无 trigger 位置记录时，默认定位在系统固定项紧左侧以实现首次开启即一键收净
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.triggerPreferredPositionKey) == nil {
            let defaultPos = computeDefaultTriggerPreferredPosition()
            defaults.set(defaultPos, forKey: Self.triggerPreferredPositionKey)
            defaults.synchronize()
        }

        let item = NSStatusBar.system.statusItem(withLength: Self.triggerItemLength)
        item.autosaveName = Self.triggerAutosaveName
        item.behavior = []

        if let button = item.button {
            button.target = self
            button.action = #selector(handleTriggerButtonAction(_:))
            // 左键改用 .leftMouseDown 立即响应，避免 AppKit 菜单栏焦点流转引发第三方窗口抢焦点（AC-16）
            button.sendAction(on: [.leftMouseDown, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("BarDeck 菜单栏收纳")
            button.setAccessibilityHelp("点击切换二级悬浮条，右键打开快捷菜单")

            let dot = NSView(frame: computeBottomRightDotFrame(in: button))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2.5
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            dot.isHidden = true
            button.addSubview(dot)
            warningDotView = dot

            if let window = button.window {
                installTriggerMoveObserver(for: window)
            }
        }

        triggerItem = item
    }

    private func installTriggerMoveObserver(for window: NSWindow) {
        if let existing = triggerMoveObserver {
            NotificationCenter.default.removeObserver(existing)
            triggerMoveObserver = nil
        }
        triggerMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleTriggerMoveSnapCheck()
            }
        }
    }

    private func scheduleTriggerMoveSnapCheck() {
        triggerMoveDebounceTask?.cancel()
        triggerMoveDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.ensureCurtainSnappedLeftOfTrigger()
        }
    }

    /// Step 0 实测有效方案：
    /// 1. 移除旧幕布并清理全部历史 `curtain*` Preferred Position 键（防 plist 膨胀）；
    /// 2. 轮换全新 `autosaveName` 并预写 `triggerPreferred + 1.0`；
    /// 3. 先以 `length = 1` 建项让 Control Center 精确锚定在 `triggerItem` 紧左侧；
    /// 4. 等待 `180ms` 完成布局落位后拉长至 `10_000pt`，确保 `curtain.maxX == trigger.minX`（0pt 夹缝）。
    private func rebuildAndSnapCurtainLeftOfTrigger(
        explicitTriggerPreferred: Double? = nil,
        runPreCaptureHook: Bool = true
    ) {
        curtainSnapTask?.cancel()
        curtainSnapTask = nil
        postCollapseVerifyTask?.cancel()
        postCollapseVerifyTask = nil

        if let existing = curtainItem {
            existing.length = 0.0
            NSStatusBar.system.removeStatusItem(existing)
            curtainItem = nil
        }

        cleanupStaleCurtainPreferredPositionKeys()

        let triggerPreferred: Double
        if let explicit = explicitTriggerPreferred {
            triggerPreferred = explicit
        } else if let triggerFrame = triggerItem?.button?.window?.frame {
            triggerPreferred = resolveCurrentTriggerPreferredPosition(triggerFrame: triggerFrame)
        } else if let stored = UserDefaults.standard.object(forKey: Self.triggerPreferredPositionKey) as? Double {
            triggerPreferred = stored
        } else {
            triggerPreferred = Self.defaultTriggerFallbackPreferredPosition
        }

        curtainSequence += 1
        let newAutosaveName = "\(Self.curtainAutosavePrefix).\(curtainSequence)"
        let curtainPreferredKey = Self.preferredPositionKeyPrefix + newAutosaveName

        UserDefaults.standard.set(triggerPreferred + 1.0, forKey: curtainPreferredKey)
        UserDefaults.standard.synchronize()

        let newCurtain = NSStatusBar.system.statusItem(withLength: 1.0)
        newCurtain.autosaveName = newAutosaveName
        newCurtain.behavior = []
        if let button = newCurtain.button {
            button.title = ""
            button.image = nil
            button.isEnabled = false
        }

        curtainItem = newCurtain
        isCurtainSnapInFlight = true

        curtainSnapTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.curtainItem === newCurtain {
                    self.isCurtainSnapInFlight = false
                }
            }
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.curtainItem === newCurtain,
                  self.curtainState == .collapsed,
                  self.currentMode != .blockedOnboarding else {
                return
            }

            // 此时幕布长度仍为 1pt，全部第三方图标均在主屏清晰可见；若非已完成整理/同步则静默预抓一帧入纯内存缓存
            if runPreCaptureHook {
                await self.onBeforeCurtainCollapse?()
            }

            // 预抓返回后再次复检 4 个守卫条件，确认期间未被退出、取消、切展开或重建幕布
            guard !Task.isCancelled,
                  self.curtainItem === newCurtain,
                  self.curtainState == .collapsed,
                  self.currentMode != .blockedOnboarding else {
                return
            }
            newCurtain.length = Self.collapsedCurtainLength
            self.updateTriggerAppearance()
        }
    }

    private func createSimpleExpandedCurtain() {
        guard curtainItem == nil else { return }
        curtainSequence += 1
        let newAutosaveName = "\(Self.curtainAutosavePrefix).\(curtainSequence)"
        let item = NSStatusBar.system.statusItem(withLength: 0.0)
        item.autosaveName = newAutosaveName
        item.behavior = []
        if let button = item.button {
            button.title = ""
            button.image = nil
            button.isEnabled = false
        }
        curtainItem = item
    }

    private func removeCurtainItemIfNeeded() {
        curtainSnapTask?.cancel()
        curtainSnapTask = nil
        postCollapseVerifyTask?.cancel()
        postCollapseVerifyTask = nil
        isCurtainSnapInFlight = false

        guard let curtain = curtainItem else { return }
        curtain.length = 0.0
        NSStatusBar.system.removeStatusItem(curtain)
        curtainItem = nil
    }

    /// 清理 UserDefaults 中所有旧幕布轮换键，防止 plist 无限膨胀
    private func cleanupStaleCurtainPreferredPositionKeys() {
        let defaults = UserDefaults.standard
        let prefix = Self.preferredPositionKeyPrefix + Self.curtainAutosavePrefix
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func resolveCurrentTriggerPreferredPosition(triggerFrame: CGRect) -> Double {
        if let stored = UserDefaults.standard.object(forKey: Self.triggerPreferredPositionKey) as? Double {
            return stored
        }
        let matchingScreen = NSScreen.screens.first { $0.frame.intersects(triggerFrame) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let screenMaxX = Double(matchingScreen?.frame.maxX ?? triggerFrame.maxX)
        return max(0.0, screenMaxX - Double(triggerFrame.maxX))
    }

    /// 首次安装计算默认 trigger 右侧偏移：优先紧贴最左侧系统固定项（Battery/WiFi/ControlCenter/Clock）左侧 + 4pt
    private func computeDefaultTriggerPreferredPosition() -> Double {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return Self.defaultTriggerFallbackPreferredPosition
        }
        let screenMaxX = Double(screen.frame.maxX)

        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return Self.defaultTriggerFallbackPreferredPosition
        }

        var leftmostSystemMinX: Double?
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 25 else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            let h = Double(bounds.height)
            let w = Double(bounds.width)
            let y = Double(bounds.minY)
            guard h >= 18.0 && h <= 45.0 && w > 0.0 && w < 1000.0 && y >= -60.0 && y <= 10.0 else {
                continue
            }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let cgName = entry[kCGWindowName as String] as? String
            if SectionReconciler.isSystemLockedItem(cgWindowName: cgName, ownerName: ownerName, bundleIdentifier: nil) {
                let minX = Double(bounds.minX)
                if minX >= Double(screen.frame.minX) && minX <= screenMaxX {
                    leftmostSystemMinX = min(leftmostSystemMinX ?? minX, minX)
                }
            }
        }

        if let leftmost = leftmostSystemMinX {
            return max(Self.defaultTriggerMinPreferredPosition, screenMaxX - leftmost + 4.0)
        }
        return Self.defaultTriggerFallbackPreferredPosition
    }

    /// 兼容 `NSStatusBarButton.isFlipped` 坐标系，将 5×5pt 琥珀圆点精确定位在图标右下角
    private func computeBottomRightDotFrame(in button: NSStatusBarButton) -> NSRect {
        let dotSize: CGFloat = 5.0
        let width = button.bounds.width > 0 ? button.bounds.width : Self.triggerItemLength
        let height = button.bounds.height > 0 ? button.bounds.height : 22.0
        let x = max(2.0, width - dotSize - 3.0)
        let y = button.isFlipped ? max(2.0, height - dotSize - 3.0) : 3.0
        return NSRect(x: x, y: y, width: dotSize, height: dotSize)
    }

    private func updateTriggerAppearance() {
        guard let button = triggerItem?.button else { return }

        if triggerMoveObserver == nil, let window = button.window {
            installTriggerMoveObserver(for: window)
        }

        let symbolName = isSecondaryBarOpen
            ? currentStyle.expandedSymbolName
            : currentStyle.collapsedSymbolName
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        if let baseImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: "BarDeck")?
            .withSymbolConfiguration(config) {
            baseImage.isTemplate = true
            button.image = baseImage
        }

        if let dot = warningDotView {
            dot.frame = computeBottomRightDotFrame(in: button)
            dot.isHidden = (currentMode != .degradedInPlace)
        }

        let isHighlighted = isSecondaryBarOpen || (curtainState == .expanded)
        button.highlight(isHighlighted)

        if currentMode == .degradedInPlace {
            button.setAccessibilityValue("屏幕录制权限待恢复，当前为原位展开模式")
        } else if isSecondaryBarOpen || curtainState == .expanded {
            button.setAccessibilityValue("已展开")
        } else {
            button.setAccessibilityValue("已收起")
        }
    }

    @objc private func handleTriggerButtonAction(_ sender: NSStatusBarButton) {
        let currentEvent = NSApp.currentEvent
        // 按住 ⌘ 准备原生拖拽触发图标时不误触发点击动作
        if currentEvent?.modifierFlags.contains(.command) == true {
            return
        }
        let isRightClick = currentEvent?.type == .rightMouseUp
            || (currentEvent?.modifierFlags.contains(.control) == true)

        if isRightClick {
            presentContextMenu(from: sender)
        } else {
            onLeftClick?()
        }
    }

    /// 弹出右键快捷菜单（严格对齐 UI 规范 §3.1.2）
    private func presentContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu(title: "BarDeck")
        menu.autoenablesItems = false

        if currentMode == .degradedInPlace {
            let recoveryItem = NSMenuItem(
                title: "屏幕录制未开启 · 点击前往恢复",
                action: #selector(handleMenuRecovery),
                keyEquivalent: ""
            )
            recoveryItem.target = self
            recoveryItem.image = NSImage(
                systemSymbolName: "exclamationmark.triangle.fill",
                accessibilityDescription: "权限提醒"
            )
            menu.addItem(recoveryItem)
            menu.addItem(.separator())
        }

        let expandTitle = (curtainState == .expanded) ? "收起原位展开" : "原位展开隐藏图标"
        let expandItem = NSMenuItem(
            title: expandTitle,
            action: #selector(handleMenuToggleExpand),
            keyEquivalent: ""
        )
        expandItem.target = self
        expandItem.isEnabled = (currentMode != .blockedOnboarding)
        menu.addItem(expandItem)

        let settingsItem = NSMenuItem(
            title: "设置与分组…",
            action: #selector(handleMenuOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 BarDeck",
            action: #selector(handleMenuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.setAccessibilityHelp("退出时自动还原全部菜单栏图标至可见状态")
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func handleMenuRecovery() {
        onOpenPermissionsRecovery?()
    }

    @objc private func handleMenuToggleExpand() {
        onToggleInPlaceExpand?()
    }

    @objc private func handleMenuOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleMenuQuit() {
        onQuitRequested?()
    }
}
