# BarDeck v2.0 开发与构建约定

本仓库为 **BarDeck**（macOS Apple Silicon `arm64` 独立菜单栏收纳工具，`com.bardeck.app`）生产仓库，采用**免屏幕录制单权限（仅辅助功能）+ 原生 `NSPopover` 应用二级菜单 + 极简物理幕布**架构。

## 1. macOS 26 关键避坑规则

1. **禁止直接 `UInt32(windowNumber)`**：macOS 26 下 `NSWindow.windowNumber` 可能返回超过 `UInt32.max` 的 64 位代理编号，统一使用 `UInt32(exactly:)` 安全判空。
2. **Layer 25 扫描范围**：枚举主屏基准状态栏窗口时 `minY` 放宽至 `[-60.0, 10.0]`（兼容 `_HIHideMenuBar=1` 自动隐藏态 `y = -33`）；幕布吸合采用轮换 `autosaveName` + 预写 `triggerPreferred + 1.0` + 先 `length = 1` 落位 `180ms` 再拉长至 `10_000`。
3. **跳转系统设置前主动 TCC 登记**：打开系统设置辅助功能页前，先调用 `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])` 完成 TCC 登记。
4. **`main.swift` 入口隔离**：使用 `MainActor.assumeIsolated` 构造并启动 `@MainActor` `AppDelegate`，保证 Xcode 26.3 / Swift 6.2.4 零错误零 warning。

## 2. 严逻辑与隐私红线

- **退出强制还原（AC-13）**：`applicationWillTerminate` 与 `SIGTERM`/`SIGINT` 必须同步归零并移除 `curtainItem` 与 `triggerItem`，绝不残留隐藏状态栏图标。
- **未授辅助功能绝不介入（AC-03）**：`AXIsProcessTrusted() == false` 时严禁创建或拉长 `curtainItem`。
- **绝对单权限、零抓屏与零落盘**：`Sources/` 中严禁 `ScreenCaptureKit` / `SCStream` / `SCScreenshotManager` / `CGImageDestination` / 网络请求（`URLSession`）/ `NSAppleScript` / `osascript` / `launchctl` / 全局 `.keyDown` 监听。
- **代码安全红线**：严禁 `fatalError`、`preconditionFailure`、`as!`、`try!`、强制解包 `!` 与函数体内嵌套局部函数。
- **单测隔离**：`swift test` 绝不得修改宿主真实 `NSStatusItemSpacing` / `NSStatusItemSelectionPadding` defaults 或 `~/Library/Application Support/BarDeck/config.json`。

## 3. 常用命令

```bash
# 运行核心单元测试（纯隔离，不触碰宿主 defaults）
swift test

# Release arm64 编译、组装 build/BarDeck.app、代码签名与校验
./scripts/build_app.sh

# 打包 DMG 并验证完整性
./scripts/package_dmg.sh
```
