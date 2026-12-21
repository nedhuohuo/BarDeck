import AppKit
import SwiftUI

/// 首次单步权限引导窗控制器（520 × 472 居中浮动窗，禁用最小化/最大化）
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private unowned let controller: BarDeckController

    init(controller: BarDeckController) {
        self.controller = controller
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 472),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "欢迎使用 BarDeck"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.backgroundColor = .windowBackgroundColor
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.center()

        super.init(window: window)
        window.delegate = self

        let hosting = NSHostingController(rootView: OnboardingView(controller: controller))
        window.contentViewController = hosting
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func present() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        controller.handleOnboardingWindowClosed()
    }
}
