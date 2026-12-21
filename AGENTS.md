# BarDeck 开发与构建约定

本仓库为 **BarDeck**（macOS Apple Silicon `arm64` 独立菜单栏收纳工具，`com.bardeck.app`）生产仓库。修改代码与打包时必须严格遵守以下硬规则。

## 1. macOS 26.6.2 四条必守避坑规则

1. **禁止直接 `UInt32(windowNumber)`**：macOS 26.6.2 下 `NSWindow.windowNumber` 可能返回超过 `UInt32.max` 的 64 位代理编号，统一使用 `UInt32(exactly:)` 安全判空并优先按坐标定位分界。
2. **Layer 25 扫描范围与自动隐藏并发抓图**：枚举顶部状态栏窗口时 `minY` 放宽至 `[-60.0, 10.0]`（兼容 `_HIHideMenuBar=1` 隐藏态 `y = -33`）；抓图遇自动隐藏时先将光标移至右上安全角唤出菜单栏，随即用 `withTaskGroup` 在 `<150ms` 内并发单帧抓取所有 `.secondary` 项，抓完立即复原光标。
3. **跳转系统设置前主动 TCC 登记**：打开系统设置隐私页前，必须先调用 `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`（辅助功能）或 `CGRequestScreenCaptureAccess()`（屏幕录制），确保 BarDeck 自动出现在系统权限列表中。
4. **`main.swift` 入口隔离**：使用 `MainActor.assumeIsolated` 构造并启动 `@MainActor` `AppDelegate`，保证 Xcode 26.3 / Swift 6.2.4 零编译错误与零 warning。

## 2. 严逻辑与隐私红线

- **退出强制还原**：`applicationWillTerminate` 与 `SIGTERM`/`SIGINT` 必须同步归零并移除 `curtainItem` 与 `triggerItem`，绝不残留隐藏状态栏图标。
- **未授辅助功能绝不介入**：`AXIsProcessTrusted() == false` 时严禁创建或拉长 `curtainItem`。
- **零常驻录屏与零落盘**：`Sources/` 中严禁 `SCStream(` 实例化、严禁图片写盘（`CGImageDestination` / PNG 等）、严禁网络请求（`URLSession`）、严禁 `NSAppleScript` / `osascript` / `launchctl bootout`。
- **代码安全红线**：严禁 `fatalError`、`preconditionFailure`、`as!`、`try!`、强制解包 `!` 与函数体内嵌套局部函数。
- **单测隔离**：`swift test` 绝不得修改宿主真实 `NSStatusItemSpacing` / `NSStatusItemSelectionPadding` defaults 或 `~/Library/Application Support/BarDeck/config.json`。

## 3. 常用命令

```bash
# 运行核心单元测试（纯隔离，不触碰宿主 defaults）
swift test

# Release arm64 编译、组装 build/BarDeck.app、代码签名与校验
./scripts/build_app.sh

# 使用自定义签名身份构建（如正式发布 Developer ID）
SIGN_IDENTITY="Developer ID Application: ..." ./scripts/build_app.sh

# 打包 DMG 并验证完整性
./scripts/package_dmg.sh
```
