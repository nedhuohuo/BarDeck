import AppKit
import SwiftUI

/// 原生 `NSPopover` 应用二级菜单宿主（v2.0：0ms 瞬开、macOS 原生接管多分屏/自动隐藏/刘海避让）
@MainActor
final class SecondaryMenuPopover: NSObject, NSPopoverDelegate {
    var onDidClose: (() -> Void)?

    private let popover: NSPopover
    private var hostingController: NSHostingController<AnyView>?
    /// 递增展示会话令牌：每次成功弹出递增，杜绝旧淡出 `popoverDidClose` 误清新建打开态
    private var presentationToken: UInt64 = 0
    /// 记录已进入关闭流程的会话令牌队列，与 `popoverDidClose` 一一配对
    private var pendingCloseTokens: [UInt64] = []
    /// 仅记录 `.leftMouseDown` 触发 `.transient` 关闭时的事件号，供状态栏左键去重并在消费或下一 RunLoop tick 清零
    private var lastWillCloseLeftMouseDownEventNumber: Int?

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

    /// 0ms 弹出或原地平滑更新 Popover 内容与尺寸；窗口不可见或锚点矩形为空时安全返回 `false` 防止 ObjC 异常
    @discardableResult
    func show(relativeTo button: NSStatusBarButton, rootView: AnyView, contentSize: NSSize) -> Bool {
        guard let window = button.window, window.isVisible, !button.bounds.isEmpty else {
            return false
        }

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
            presentationToken &+= 1
            lastWillCloseLeftMouseDownEventNumber = nil
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            guard popover.isShown else {
                return false
            }
            // 允许非激活态原生 Tooltip 正常展示
            popover.contentViewController?.view.window?.allowsToolTipsWhenApplicationIsInactive = true
        }
        return popover.isShown
    }

    /// Popover 已展示期间静默增量刷新内容与尺寸（供后台快速扫描更新未读数或列表项）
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

    /// 仅用于状态栏图标左键点击去重：若当前 `.leftMouseDown` 刚刚触发 `.transient` 关闭，则消费并返回 `true`
    func consumeDidDismissOnCurrentLeftMouseDown() -> Bool {
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown,
              let closedNumber = lastWillCloseLeftMouseDownEventNumber else {
            return false
        }
        lastWillCloseLeftMouseDownEventNumber = nil
        return event.eventNumber == closedNumber
    }

    func teardown() {
        popover.delegate = nil
        onDidClose = nil
        if popover.isShown {
            popover.close()
        }
        popover.contentViewController = nil
        hostingController = nil
        pendingCloseTokens.removeAll()
        lastWillCloseLeftMouseDownEventNumber = nil
    }

    // MARK: - NSPopoverDelegate

    func popoverWillClose(_ notification: Notification) {
        pendingCloseTokens.append(presentationToken)

        if let event = NSApp.currentEvent, event.type == .leftMouseDown {
            let eventNumber = event.eventNumber
            lastWillCloseLeftMouseDownEventNumber = eventNumber
            DispatchQueue.main.async { [weak self] in
                if self?.lastWillCloseLeftMouseDownEventNumber == eventNumber {
                    self?.lastWillCloseLeftMouseDownEventNumber = nil
                }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        let closedToken = pendingCloseTokens.isEmpty ? presentationToken : pendingCloseTokens.removeFirst()
        // 仅在 Popover 确实处于关闭态且关闭令牌匹配当前最新展示会话时通知外部，杜绝陈旧回调误清新建打开态
        guard !popover.isShown, closedToken == presentationToken else {
            return
        }
        onDidClose?()
    }
}
