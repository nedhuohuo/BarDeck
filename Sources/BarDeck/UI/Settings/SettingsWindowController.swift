import AppKit
import BarDeckCore
import SwiftUI

/// 设置与图标分组窗口控制器（680 × 560 固定 3 Tab NSToolbar 窗口，记忆上次停留页，禁最小化/最大化）
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private unowned let controller: BarDeckController
    private var selectedTab: SettingsTabID
    private var toolbarRef: NSToolbar?

    private static let toolbarIdentifier = NSToolbar.Identifier("com.bardeck.settings.toolbar")
    private static let groupingItemID = NSToolbarItem.Identifier(SettingsTabID.grouping.rawValue)
    private static let generalItemID = NSToolbarItem.Identifier(SettingsTabID.general.rawValue)
    private static let permissionsItemID = NSToolbarItem.Identifier(SettingsTabID.permissionsAbout.rawValue)

    init(controller: BarDeckController) {
        self.controller = controller
        self.selectedTab = controller.preferences.lastSelectedTab

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 640, height: 520)
        window.maxSize = NSSize(width: 840, height: 820)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        window.toolbarStyle = .preference
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.center()

        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar
        toolbarRef = toolbar

        switchToTab(selectedTab, persist: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func present(selectedTab: SettingsTabID) {
        switchToTab(selectedTab, persist: false)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if controller.isOrganizingTopBar {
            controller.finishOrganizeTopBar()
        }
        controller.handleSettingsWindowClosed()
    }

    private func switchToTab(_ tab: SettingsTabID, persist: Bool) {
        selectedTab = tab
        if persist {
            controller.setLastSelectedSettingsTab(tab)
        }
        window?.title = tab.title
        toolbarRef?.selectedItemIdentifier = NSToolbarItem.Identifier(tab.rawValue)

        let rootView: AnyView
        switch tab {
        case .grouping:
            rootView = AnyView(GroupingSettingsView(controller: controller))
        case .general:
            rootView = AnyView(GeneralSettingsView(controller: controller))
        case .permissionsAbout:
            rootView = AnyView(PermissionsAboutView(controller: controller))
        }

        if let hosting = window?.contentViewController as? NSHostingController<AnyView> {
            hosting.rootView = rootView
        } else {
            window?.contentViewController = NSHostingController(rootView: rootView)
        }
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.groupingItemID, Self.generalItemID, Self.permissionsItemID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.groupingItemID, Self.generalItemID, Self.permissionsItemID]
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.groupingItemID, Self.generalItemID, Self.permissionsItemID]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTabID(rawValue: itemIdentifier.rawValue) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(handleToolbarItemSelection(_:))
        return item
    }

    @objc private func handleToolbarItemSelection(_ sender: NSToolbarItem) {
        guard let tab = SettingsTabID(rawValue: sender.itemIdentifier.rawValue) else {
            return
        }
        switchToTab(tab, persist: true)
    }
}
