import AppKit
import Darwin
import Foundation

/// BarDeck 应用生命周期代理：
/// - 纯菜单栏常驻模式（`.accessory`，无 Dock 图标）
/// - 严守 AC-13：`applicationWillTerminate` 及 `SIGTERM`/`SIGINT` 同步归零并移除全部状态栏分隔符
/// - 响应 `⌘,` 打开设置窗、屏幕参数变化与系统休眠唤醒通知
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = BarDeckController()
    private var signalSources: [DispatchSourceSignal] = []
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupApplicationMenu()
        setupSignalHandlers()
        setupWorkspaceObservers()
        controller.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        controller.syncPermissionsAndRuntimeState()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller.handleScreenParametersChanged()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 菜单栏常驻应用关闭设置窗或引导窗后保持常驻
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
        controller.prepareForTermination()
    }

    private func setupApplicationMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "BarDeck")

        let settingsItem = NSMenuItem(
            title: "设置与分组…",
            action: #selector(handleOpenSettingsCommand),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let closeWindowItem = NSMenuItem(
            title: "关闭窗口",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        appMenu.addItem(closeWindowItem)

        let quitItem = NSMenuItem(
            title: "退出 BarDeck",
            action: #selector(handleQuitCommand),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    /// 注册 `SIGTERM` 与 `SIGINT` 信号源，确保命令行/系统关机退出时同步释放物理分隔符（AC-13）
    private func setupSignalHandlers() {
        let handledSignals: [Int32] = [SIGTERM, SIGINT]
        for sig in handledSignals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.controller.prepareForTermination()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func setupWorkspaceObservers() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.controller.handleSystemWake()
            }
        }
    }

    @objc private func handleOpenSettingsCommand() {
        controller.openSettingsWindow(tab: nil)
    }

    @objc private func handleQuitCommand() {
        controller.requestQuitApplication()
    }
}
