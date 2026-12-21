import AppKit
import BarDeckCore
import Foundation

/// 物理分隔符（curtainItem）的三种运行状态
enum CurtainPhysicalState: Equatable {
    /// 未授辅助功能或退出态：移除 curtainItem，绝不介入或隐藏任何图标（AC-03 / AC-13）
    case inactive
    /// 日常收纳态：curtainItem 拉长至 10_000pt，将左侧图标推离屏幕外隐藏
    case collapsed
    /// 原位展开 / 临时腾位态：curtainItem 归零，隐藏图标滑回顶部菜单栏可见
    case expanded
}

/// 顶部双 `NSStatusItem` 管理器：
/// - `triggerItem` 始终在右侧充当物理分隔锚点与交互入口
/// - `curtainItem` 紧贴 `triggerItem` 左侧，仅在辅助功能已授予后创建，退出时同步归零并移除（AC-13）
@MainActor
final class StatusBarManager: NSObject {
    static let triggerAutosaveName = "com.bardeck.statusitem.trigger"
    static let curtainAutosaveName = "com.bardeck.statusitem.curtain"
    static let collapsedCurtainLength: CGFloat = 10_000.0
    static let triggerItemLength: CGFloat = 26.0

    var onLeftClick: (() -> Void)?
    var onToggleInPlaceExpand: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenPermissionsRecovery: (() -> Void)?
    var onQuitRequested: (() -> Void)?

    private var triggerItem: NSStatusItem?
    private var curtainItem: NSStatusItem?
    private var warningDotView: NSView?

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
        } else {
            ensureCurtainItemExists()
            if curtainState == .inactive {
                setCurtainState(.collapsed)
            }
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
            ensureCurtainItemExists()
            curtainItem?.length = Self.collapsedCurtainLength
            curtainState = .collapsed
        case .expanded:
            ensureCurtainItemExists()
            curtainItem?.length = 0.0
            curtainState = .expanded
        }

        updateTriggerAppearance()
    }

    func updateSecondaryBarOpenState(_ isOpen: Bool) {
        isSecondaryBarOpen = isOpen
        updateTriggerAppearance()
    }

    /// 退出前强制同步归零并移除全部状态栏项（AC-13 安全红线）
    func teardownAllAndRestoreMenuBar() {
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

    private func ensureTriggerItemExists() {
        guard triggerItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: Self.triggerItemLength)
        item.autosaveName = Self.triggerAutosaveName
        item.behavior = []

        if let button = item.button {
            button.target = self
            button.action = #selector(handleTriggerButtonAction(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("BarDeck 菜单栏收纳")
            button.setAccessibilityHelp("点击切换二级悬浮条，右键打开快捷菜单")

            // 5×5pt 琥珀状态圆点（仅缺屏录降级态显示，独立子视图以保持主图标 template 反色能力）
            let dot = NSView(frame: computeBottomRightDotFrame(in: button))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2.5
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            dot.isHidden = true
            button.addSubview(dot)
            warningDotView = dot
        }

        triggerItem = item
    }

    private func ensureCurtainItemExists() {
        guard curtainItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: Self.collapsedCurtainLength)
        item.autosaveName = Self.curtainAutosaveName
        item.behavior = []
        if let button = item.button {
            button.title = ""
            button.image = nil
            button.isEnabled = false
        }
        curtainItem = item
    }

    private func removeCurtainItemIfNeeded() {
        guard let curtain = curtainItem else { return }
        curtain.length = 0.0
        NSStatusBar.system.removeStatusItem(curtain)
        curtainItem = nil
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
