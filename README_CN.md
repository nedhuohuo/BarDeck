[English](README.md) | 简体中文

# BarDeck

轻量级 macOS 原生菜单栏收纳工具：0ms 瞬开原生 `NSPopover` 应用二级菜单、极简稳定物理幕布，仅需「辅助功能」单一权限。

基于 Swift、SwiftUI 与 AppKit 原生构建（Apple Silicon `arm64`）。无需屏幕录制权限，不抓屏、不存图、不联网。

## 核心特性

### 1. 原生 `NSPopover` 应用二级菜单（0ms 瞬开）
- **0ms 瞬开与后台增量刷新**：点击顶部 BarDeck 图标（或通过全局快捷键 / 悬停）即刻弹出原生 `NSPopover`，随后在后台异步轻量扫描并原地静默更新应用列表与未读角标。
- **2 列紧凑应用网格**：宽 `328pt`，超过 6 行自动纵向滚动；清晰呈现应用图标、系统原生符号（如输入法 `keyboard`、密码 `key.fill`）或精致单色首字母徽章 + 本地化应用名 + 实时未读数胶囊（严格解析 `AXTitle` 正整数未读数）。
- **原生分层点击转发**：
  - **左键**：优先通过零闪屏 `AXPress` 直接触发目标应用菜单，必要时自动回退至顶部可见区点击转发或原位展开。
  - **右键 / `Control` + 左键**：转发应用右键菜单。
  - **`Option` + 左键**：转发 `Option` 修饰键点击。
- **底部轻量工具栏**：一键执行 **原位展开**、**立即同步**、打开 **设置与分组**；右键顶部 BarDeck 图标也可快捷切换原位展开、打开设置（`⌘,`）或退出（`⌘Q`）。

### 2. 鼠标悬停自动展开与移走自动收起
- 可在设置中按需开启（默认关闭）：光标停留在顶部 BarDeck 图标约 `150ms` 自动展开二级应用菜单；移出安全保留区（触发图标、Popover 窗口与两者垂直衔接桥接带）`280ms` 后自动收起。
- 仅使用 `.mouseMoved` 事件监听，无需输入监控权限，无全局按键监听。

### 3. 极简稳定幕布与三区分组管理
- **清晰的三区结构**：
  - **常驻可见区**：位于 BarDeck 锚点右侧，与系统原生 `⌘ + 拖拽` 实时同步。
  - **二级应用菜单区**：新发现的收纳图标默认进入此区，在设置页中 0ms 自由拖拽分组与排序。
  - **彻底隐藏区**：低频后台图标，平时与二级菜单均不展示，随时可拖回。
- **显式「整理顶部常驻」流程**：在分组管理页点击 **整理顶部常驻** 后幕布保持展开且不自动收起，方便按住 `⌘` 从容整理顶部图标，完成后点击 **完成并锁定** 秒级完成 0pt 吸合校验。
- **屏幕唤醒与环境变化自愈吸合**：系统唤醒、外接显示器/分屏参数变化或第三方图标插队时自动校验并重新吸合幕布。
- **多屏与自动隐藏菜单栏支持**：多屏下以主屏为单一真相源对账分组；系统开启“自动隐藏菜单栏”时在点击转发前自动唤出菜单栏。
- **退出强制还原**：正常退出（`⌘Q`）或收到 `SIGTERM` / `SIGINT` 信号时，同步将幕布长度归零并移除全部状态栏项，绝不残留隐藏图标。

### 4. 设置项与系统级增强
- **开机自动启动**：基于 `SMAppService.mainApp`（默认关闭）。
- **全局呼出快捷键**：基于 Carbon `RegisterEventHotKey`（无需输入监控权限；需搭配修饰键，自动保护 `⌘W` / `⌘Q`；弹出后可按 `Esc` 关闭）。
- **3 种顶部触发图标外观**：箭头（默认）、圆点、网格。
- **菜单栏图标间距预设**（系统级 `NSStatusItemSpacing` / `NSStatusItemSelectionPadding`）：
  - **系统默认**（`16`）
  - **紧凑**（`8, 6`，推荐）
  - **极紧凑**（`6, 4`）
  - 支持识别已有系统自定义间距与一键 **恢复系统默认**。新启动的应用即时生效，已运行的应用需重启对应应用或注销重新登录后全局生效。
- **本地原子化配置**：配置保存在 `~/Library/Application Support/BarDeck/config.json`；若文件损坏会自动备份为 `config.corrupted.json` 后回退默认配置，支持在设置页一键重置。

## 隐私与权限

- **100% 本地离线运行**：无任何网络请求（不调用 `URLSession`），无遥测、无云端同步。
- **仅需「辅助功能（Accessibility）」单一权限**：仅用于识别顶部菜单栏布局并无闪屏触发应用原生菜单。在授予辅助功能权限前，BarDeck 绝不创建或拉长隐藏幕布，不会改动任何现有图标。
- **无需屏幕录制权限**：完全不使用 `ScreenCaptureKit`，不抓屏、不截图、不向磁盘写入任何图标缓存。
- **无额外高危权限或后台常驻**：无 `launchctl` 后台 Daemon、无 AppleEvents / `osascript`、无全局 `.keyDown` 键盘监听。

## 系统要求

- **操作系统**：macOS 15.0 (Sequoia) 及以上
- **芯片架构**：Apple Silicon (`arm64`)

## 安装与卸载

### 安装方式

1. 前往 [GitHub Releases](https://github.com/nedhuohuo/BarDeck/releases) 下载 `BarDeck-2.0.0-arm64.dmg`（以及可选的 `.sha256` 校验文件）。
2. *（可选）* 校验安装包 SHA-256：
   ```sh
   shasum -a 256 -c BarDeck-2.0.0-arm64.dmg.sha256
   ```
3. 打开 DMG，将 `BarDeck.app` 拖入 `/Applications` 目录。
4. 启动 **BarDeck**，按引导在 **系统设置 → 隐私与安全性 → 辅助功能** 中开启权限。
   > **未公证版本首次打开说明（Gatekeeper）**：若 macOS 拦截未公证的独立签名版本，请先核对 SHA-256，随后前往 **系统设置 → 隐私与安全性** 点击 **仍要打开**，或在终端执行：
   > ```sh
   > xattr -cr /Applications/BarDeck.app
   > ```

### 卸载方式

1. 先退出 BarDeck（确保顶部所有菜单栏图标自动还原；如曾修改过图标间距，建议先在 **设置 → 常规与交互** 中点击 **恢复系统默认**）。
2. 将 `/Applications/BarDeck.app` 移至废纸篓。
3. *（可选）* 清理本地配置文件：
   ```sh
   rm -rf ~/Library/Application\ Support/BarDeck
   ```

## 从源码构建与测试

环境要求：Apple Silicon (`arm64`) Mac、macOS 15+、Swift 6 / Xcode Command Line Tools。

```sh
git clone https://github.com/nedhuohuo/BarDeck.git
cd BarDeck

# 运行纯隔离核心单元测试（绝不修改宿主 defaults 或本地用户配置）
swift test

# 编译 Release arm64 应用包（默认使用 ad-hoc '-' 签名）
./scripts/build_app.sh

# 如需使用本机 Apple Development 证书签名，可通过环境变量传入：
# BARDECK_CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/build_app.sh

# 打包 DMG 并校验完整性（版本号自动读取自 Resources/Info.plist）
./scripts/package_dmg.sh
```

## 项目目录结构

```text
BarDeck/
├── Package.swift                    # Swift Package 定义（macOS 15+，BarDeckCore + BarDeck）
├── Resources/
│   ├── Info.plist                   # 应用元信息与版本号单一真相源（CFBundleShortVersionString）
│   └── AppIcon.icns                 # 应用图标
├── Sources/
│   ├── BarDeck/                     # macOS 原生主应用（AppKit + SwiftUI）
│   │   ├── App/                     # 入口、AppDelegate、BarDeckController 状态协调器
│   │   ├── System/                  # StatusBarManager、MenuBarScanner、ClickForwarder、HoverMonitor、HotkeyService、PermissionService
│   │   └── UI/                      # SecondaryMenuPopover、SecondaryBarView、引导窗、3 Tab 设置窗
│   └── BarDeckCore/                 # 纯 Swift 核心库（分区对账、未读角标解析、数据模型、配置存储、间距与登录项管理）
├── Tests/BarDeckCoreTests/          # 核心单元测试
└── scripts/
    ├── build_app.sh                 # Release arm64 编译、组装 .app 与代码签名校验
    ├── package_dmg.sh               # 动态读取版本号打包 DMG 与 hdiutil 校验
    └── generate_icon.swift          # AppIcon.icns 生成脚本
```

## 开源协议

本项目基于 [MIT](LICENSE) 协议开源。
