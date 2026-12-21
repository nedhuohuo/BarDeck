import AppKit
import SwiftUI

/// 原生 `NSPopover` 应用二级菜单宿主（v2.0：0ms 瞬开、macOS 原生接管多分屏/自动隐藏/刘海避让）
@MainActor
final class SecondaryMenuPopover: NSObject, NSPopoverDelegate {
    var onDidClose: (() -> Void)?

    private let popover: NSPopover
    private var hostingController: NSHostingController<AnyView>?
    /// 记录最近一次由点击事件触发 `popoverWillClose` 的鼠标事件号，防止点击状态栏图标关闭 `.transient` Popover 时同一次点击立即重新弹出
    private var lastWillCloseMouseEventNumber: Int?

    override init() {
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        self.popover = p
        super.init()
        p.delegate = self
    }

    var isShown: Bool {
        popover.isShown
    }

    /// 获取当前已打开 Popover 窗口的屏幕坐标系矩形（供 `HoverMonitor` 移走自动收起安全区判定）
    var popoverWindowScreenFrame: CGRect? {
        guard popover.isShown else { return nil }
        return popover.contentViewController?.view.window?.frame
    }

    /// 0ms 弹出或原地平滑更新 Popover 内容与尺寸
    func show(relativeTo button: NSStatusBarButton, rootView: AnyView, contentSize: NSSize) {
        if let existingHosting = hostingController {
            existingHosting.rootView = rootView
        } else {
            let hosting = NSHostingController(rootView: rootView)
            hosting.view.wantsLayer = true
            hostingController = hosting
            popover.contentViewController = hosting
        }

        popover.contentSize = contentSize

        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // 允许非激活态原生 Tooltip 正常展示
            popover.contentViewController?.view.window?.allowsToolTipsWhenApplicationIsInactive = true
        }
    }

    /// Popover 已展示期间静默增量刷新内容与尺寸（供后台 50ms 扫描更新未读数或列表项）
    func updateIfShown(rootView: AnyView, contentSize: NSSize) {
        guard popover.isShown else { return }
        hostingController?.rootView = rootView
        popover.contentSize = contentSize
    }

    func close(animated: Bool = true) {
        guard popover.isShown else { return }
        if animated {
            popover.performClose(nil)
        } else {
            let previousAnimates = popover.animates
            popover.animates = false
            popover.close()
            popover.animates = previousAnimates
        }
    }

    /// 判断当前正在派发的鼠标事件是否刚刚触发了 `.transient` Popover 自动关闭
    func didDismissOnCurrentMouseEvent() -> Bool {
        guard let currentNumber = Self.currentMouseEventNumber(),
              let closedNumber = lastWillCloseMouseEventNumber else {
            return false
        }
        return currentNumber == closedNumber
    }

    func teardown() {
        popover.delegate = nil
        if popover.isShown {
            popover.close()
        }
        popover.contentViewController = nil
        hostingController = nil
        lastWillCloseMouseEventNumber = nil
    }

    // MARK: - NSPopoverDelegate

    func popoverWillClose(_ notification: Notification) {
        lastWillCloseMouseEventNumber = Self.currentMouseEventNumber()
    }

    func popoverDidClose(_ notification: Notification) {
        onDidClose?()
    }

    private static func currentMouseEventNumber() -> Int? {
        guard let event = NSApp.currentEvent else {
            return nil
        }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
            return event.eventNumber
        default:
            return nil
        }
    }
}
