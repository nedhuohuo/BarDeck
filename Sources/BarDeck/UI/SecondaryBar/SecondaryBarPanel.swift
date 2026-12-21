import AppKit
import BarDeckCore
import SwiftUI

/// 降低透明度模式下的动态不透明降级容器：
/// 响应 `viewDidChangeEffectiveAppearance()` 实时刷新背景与描边语义色，确保深浅色切换零滞后（AC-14）
private final class OpaqueFallbackContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = ThemeTokens.panelCornerRadius
        layer?.masksToBounds = true
        applyDynamicColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDynamicColors()
    }

    private func applyDynamicColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderWidth = ThemeTokens.borderLineWidth
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// 二级悬浮条悬停名称提示条载荷（含 `itemKey` 防止槽位 A 的晚到 mouseExited 误清槽位 B）
struct SecondaryHoverTooltipPayload: Equatable {
    let itemKey: String
    let text: String
    let slotScreenRect: CGRect
}

/// 悬停名称提示条内容视图（高对比紧凑圆角胶囊，自动跟随系统浅色/深色与降低透明度）
private struct HoverLabelPillView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ThemeTokens.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: 260)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        ThemeTokens.reduceTransparency
                            ? Color(nsColor: .windowBackgroundColor)
                            : Color(nsColor: .controlBackgroundColor).opacity(0.96)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
            )
    }
}

/// 极简无焦点悬停名称提示浮层（不抢焦点、不拦截鼠标、层级 popUpMenu + 1、首入 70ms / 滑移 0ms 跟随）
@MainActor
private final class HoverLabelPanel: NSPanel {
    private static let initialDelayNanoseconds: UInt64 = 70_000_000
    private static let verticalGap: CGFloat = 6.0
    private static let screenEdgeMargin: CGFloat = 8.0

    private var hostingView: NSHostingView<HoverLabelPillView>?
    private var showDelayTask: Task<Void, Never>?
    private var isTooltipShown = false
    private(set) var activeItemKey: String?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // 先设 isFloatingPanel 再设 popUpMenu + 1，防止层级被重置为 .floating
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(payload: SecondaryHoverTooltipPayload, relativeTo parentFrame: CGRect) {
        activeItemKey = payload.itemKey
        showDelayTask?.cancel()
        showDelayTask = nil

        if isTooltipShown {
            // 已显示提示条时滑到相邻图标：0ms 立即切换文字并跟随移动到新图标正下方
            applyContentAndPosition(payload: payload, parentFrame: parentFrame)
            alphaValue = 1.0
            orderFrontRegardless()
            return
        }

        // 从无悬停进入首个图标：延迟 70ms 淡入，防快速划过闪烁
        let targetKey = payload.itemKey
        showDelayTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.initialDelayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.activeItemKey == targetKey else { return }
            self.presentAfterInitialDelay(payload: payload, parentFrame: parentFrame)
        }
    }

    private func presentAfterInitialDelay(payload: SecondaryHoverTooltipPayload, parentFrame: CGRect) {
        applyContentAndPosition(payload: payload, parentFrame: parentFrame)
        let reduceMotion = ThemeTokens.reduceMotion
        alphaValue = reduceMotion ? 1.0 : 0.0
        orderFrontRegardless()
        isTooltipShown = true
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                animator().alphaValue = 1.0
            }
        }
    }

    func hideIfMatching(itemKey: String) {
        guard activeItemKey == itemKey else { return }
        hideImmediately()
    }

    func hideImmediately() {
        showDelayTask?.cancel()
        showDelayTask = nil
        activeItemKey = nil
        isTooltipShown = false
        alphaValue = 0.0
        orderOut(nil)
    }

    private func applyContentAndPosition(payload: SecondaryHoverTooltipPayload, parentFrame: CGRect) {
        let view = HoverLabelPillView(text: payload.text)
        if let hosting = hostingView {
            hosting.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            hostingView = hosting
            contentView = hosting
        }

        guard let hosting = hostingView else { return }
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let pillWidth = min(260.0, max(36.0, ceil(fitted.width)))
        let pillHeight = max(22.0, ceil(fitted.height))

        let targetScreen = NSScreen.screens.first { $0.frame.intersects(payload.slotScreenRect) }
            ?? NSScreen.screens.first { $0.frame.intersects(parentFrame) }
            ?? NSScreen.main
        let screenFrame = targetScreen?.frame ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleMinY = targetScreen?.visibleFrame.minY ?? screenFrame.minY

        // 优先紧贴二级悬浮条下方 6pt；若靠近屏幕底边则自动翻到悬浮条上方 6pt
        var originY = parentFrame.minY - Self.verticalGap - pillHeight
        if originY < visibleMinY + Self.screenEdgeMargin {
            originY = parentFrame.maxY + Self.verticalGap
        }

        let desiredX = payload.slotScreenRect.midX - pillWidth / 2.0
        let minAllowedX = screenFrame.minX + Self.screenEdgeMargin
        let maxAllowedX = max(minAllowedX, screenFrame.maxX - Self.screenEdgeMargin - pillWidth)
        let clampedX = min(max(desiredX, minAllowedX), maxAllowedX)

        setFrame(
            CGRect(x: round(clampedX), y: round(originY), width: pillWidth, height: pillHeight),
            display: true
        )
    }
}

/// 二级悬浮条底层无焦点面板：
/// - 仅此功能悬浮层使用 macOS 26 原生 `NSGlassEffectView`（`.regular`, `cornerRadius = 14`）
/// - 当系统开启「降低透明度」时自动切换为响应深浅色变化的 100% 不透明系统容器
/// - 支持外部点击与 Esc 收起（非激活态 Esc 由协调器临时注册 Carbon 热键配合本地监听共同保障）
@MainActor
final class SecondaryBarPanel: NSPanel {
    var onDismissRequested: (() -> Void)?
    /// 本地键盘拦截回调（返回 true 表示已消费按键，用于方向键/Return/Space 导航）
    var onLocalKeyDown: ((NSEvent) -> Bool)?
    /// 提供顶部触发图标所在窗口矩形，避免点击触发图标时外部点击监听与切换动作冲突
    var triggerWindowFrameProvider: (() -> CGRect?)?

    private var hostingView: NSHostingView<AnyView>?
    private let hoverLabelPanel = HoverLabelPanel()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var accessibilityObserver: NSObjectProtocol?
    private var isShowing = false

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 46),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // 允许非激活状态下原生 Tooltip（右侧「原位展开 / 刷新 / 设置」）即时生效
        allowsToolTipsWhenApplicationIsInactive = true
        // 必须先设 isFloatingPanel = true 再设 level = .popUpMenu（101），避免 isFloatingPanel 将 level 重置回 .floating（3）
        isFloatingPanel = true
        level = .popUpMenu
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSurfaceContainerIfNeeded()
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onDismissRequested?()
    }

    /// 更新内容视图与面板布局并平滑弹出（遵循 UI 规范 160ms / Reduce Motion 100ms 规则）。
    /// - Parameter activateKeyboardFocus: 鼠标点击触发图标呼出传 `false`（仅 `orderFrontRegardless()` 零焦点扰动）；
    ///   仅通过全局快捷键呼出时传 `true` 才调用 `makeKey()` 与 `makeFirstResponder`。
    func present<Content: View>(
        rootView: Content,
        layout: SecondaryBarLayoutResult,
        activateKeyboardFocus: Bool
    ) {
        let wrapped = AnyView(rootView)
        if let hosting = hostingView {
            hosting.rootView = wrapped
        } else {
            let hosting = NSHostingView(rootView: wrapped)
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hostingView = hosting
            rebuildContentSurface(with: hosting)
        }

        let targetFrame = layout.panelFrame
        let reduceMotion = ThemeTokens.reduceMotion

        if !isShowing {
            let startFrame = reduceMotion
                ? targetFrame
                : targetFrame.offsetBy(dx: 0, dy: 4.0)
            setFrame(startFrame, display: false)
            alphaValue = 0.0
            orderFrontRegardless()
            if activateKeyboardFocus {
                makeKey()
                makeFirstResponder(hostingView)
            }
            isShowing = true

            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.10 : 0.16
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
                animator().alphaValue = 1.0
                if !reduceMotion {
                    animator().setFrame(targetFrame, display: true)
                }
            }

            installDismissMonitors()
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    /// 当用户主动按方向键进入键盘导航时按需接管面板内焦点
    func activateKeyboardNavigationIfNeeded() {
        guard isShowing else { return }
        if !isKeyWindow {
            makeKey()
        }
        if firstResponder !== hostingView {
            makeFirstResponder(hostingView)
        }
    }

    /// 面板已打开时增量刷新内容与几何（如 1.5s 抓图刷新或屏幕切换重算）
    func updateContent<Content: View>(rootView: Content, layout: SecondaryBarLayoutResult) {
        hostingView?.rootView = AnyView(rootView)
        if isShowing {
            setFrame(layout.panelFrame, display: true)
        }
    }

    /// 更新或隐藏悬停图标的即时名称提示条
    func updateHoverTooltip(_ payload: SecondaryHoverTooltipPayload?) {
        guard isShowing, let payload else {
            hoverLabelPanel.hideImmediately()
            return
        }
        hoverLabelPanel.show(payload: payload, relativeTo: frame)
    }

    /// 仅当离开的是当前正在展示提示条的槽位时隐藏（防槽位 A 晚到的 mouseExited 误清槽位 B）
    func clearHoverTooltip(forItemKey itemKey: String) {
        hoverLabelPanel.hideIfMatching(itemKey: itemKey)
    }

    func hideHoverTooltip() {
        hoverLabelPanel.hideImmediately()
    }

    /// 平滑收起面板并卸载事件监听
    func dismiss(animated: Bool = true) {
        hideHoverTooltip()
        removeDismissMonitors()
        guard isShowing else {
            orderOut(nil)
            return
        }
        isShowing = false

        guard animated else {
            alphaValue = 0.0
            orderOut(nil)
            return
        }

        let reduceMotion = ThemeTokens.reduceMotion
        let endFrame = reduceMotion ? frame : frame.offsetBy(dx: 0, dy: 4.0)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.10 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0.0
            if !reduceMotion {
                animator().setFrame(endFrame, display: true)
            }
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShowing else { return }
                self.orderOut(nil)
            }
        }
    }

    func teardown() {
        hideHoverTooltip()
        removeDismissMonitors()
        if let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
        orderOut(nil)
        isShowing = false
    }

    private func refreshSurfaceContainerIfNeeded() {
        guard let hosting = hostingView else { return }
        rebuildContentSurface(with: hosting)
    }

    private func rebuildContentSurface(with hosting: NSView) {
        let bounds = CGRect(origin: .zero, size: frame.size)
        hosting.removeFromSuperview()
        hosting.frame = bounds

        if ThemeTokens.reduceTransparency {
            let opaqueContainer = OpaqueFallbackContainerView(frame: bounds)
            opaqueContainer.addSubview(hosting)
            contentView = opaqueContainer
            return
        }

        if #available(macOS 26.0, *) {
            let glassView = NSGlassEffectView(frame: bounds)
            glassView.style = .regular
            glassView.cornerRadius = ThemeTokens.panelCornerRadius
            glassView.contentView = hosting
            contentView = glassView
        } else {
            let opaqueContainer = OpaqueFallbackContainerView(frame: bounds)
            opaqueContainer.addSubview(hosting)
            contentView = opaqueContainer
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            let screenPoint = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleExternalClick(at: screenPoint)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isShowing else { return event }
            let screenPoint = NSEvent.mouseLocation
            if !self.frame.contains(screenPoint) {
                self.handleExternalClick(at: screenPoint)
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isShowing else { return event }
            if event.keyCode == 53 { // Escape
                self.onDismissRequested?()
                return nil
            }
            if self.onLocalKeyDown?(event) == true {
                return nil
            }
            return event
        }
    }

    private func handleExternalClick(at screenPoint: CGPoint) {
        guard isShowing else { return }
        if frame.contains(screenPoint) {
            return
        }
        if let triggerFrame = triggerWindowFrameProvider?(),
           triggerFrame.insetBy(dx: -2, dy: -2).contains(screenPoint) {
            return
        }
        onDismissRequested?()
    }

    private func removeDismissMonitors() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }
}
