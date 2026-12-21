import AppKit

// M0 避坑 #4：在 Swift 6.2.4 下通过 MainActor.assumeIsolated 安全构造并启动 @MainActor AppDelegate
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
