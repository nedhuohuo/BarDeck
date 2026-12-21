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

    /// 平滑收起面板并卸载事件监听
    func dismiss(animated: Bool = true) {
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
