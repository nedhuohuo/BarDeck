English | [简体中文](README_CN.md)

# BarDeck

A lightweight, native macOS menu bar manager with an instant `NSPopover` secondary app menu, a simplified physical curtain, and Accessibility-only permissions.

Built with Swift, SwiftUI, and AppKit for Apple Silicon (`arm64`). Zero Screen Recording permission, zero screenshots or disk icon cache, and zero network access.

## Features

### 1. Instant Native `NSPopover` Secondary App Menu
- **0ms open**: Click the BarDeck icon in the menu bar (or use your global shortcut / hover) to open a native `NSPopover` immediately, while a lightweight background scan refreshes the list and unread counts in place.
- **Compact 2-column grid**: Displays crisp app icons, native SF Symbols (e.g. Input Source & Passwords), or clean initial-letter badges alongside localized app names and live unread count badges (strictly parsed from `AXTitle` positive integer unread counts). Automatically scrolls vertically when exceeding 6 rows.
- **Native click forwarding**:
  - **Left-click**: Triggers the target app's native menu via zero-flicker `AXPress` first, falling back to visible-zone click forwarding or in-place expansion only when needed.
  - **Right-click / `Control` + Left-click**: Forwards right-click menu actions.
  - **`Option` + Left-click**: Forwards Option-click actions.
- **Popover footer toolbar**: Quick access to **In-Place Expand (`原位展开`)**, **Sync Now (`立即同步`)**, and **Settings & Grouping (`设置与分组`)**. Right-clicking the BarDeck menu bar icon also opens a quick menu (`⌘,` Settings, `⌘Q` Quit).

### 2. Hover-to-Expand & Auto-Collapse
- Optional setting (off by default): hover over the BarDeck menu bar icon for `150ms` to expand the secondary menu automatically; move the pointer out of the safe zone (trigger icon, popover, and vertical bridge) for `280ms` to collapse automatically.
- Uses `.mouseMoved` only — no Input Monitoring permission or global keylogging.

### 3. Simplified Curtain & Three-Section Grouping
- **Three sections**:
  - **Always Visible**: Icons to the right of BarDeck's anchor (managed natively via `⌘ + drag` in the top menu bar).
  - **Secondary App Menu**: Default pool for hidden icons, freely reorderable and movable in Settings with 0ms effect.
  - **Completely Hidden**: Low-frequency background items hidden from both the top bar and the secondary menu.
- **Organize Top Bar (`整理顶部常驻`)**: Expands the curtain without auto-collapsing so you can `⌘ + drag` icons to the right of BarDeck, then **Finish & Lock (`完成并锁定`)** snaps the curtain back to `0pt` alignment.
- **Self-healing curtain snap**: Automatically verifies and re-snaps the curtain after display wake, screen configuration changes, or third-party icon insertion.
- **Multi-display & auto-hide menu bar support**: Anchors section reconciliation to the primary display as a single source of truth, and reveals an auto-hidden menu bar when needed for click forwarding.
- **Safe restoration on quit**: Quitting BarDeck (`⌘Q`, `SIGTERM`, or `SIGINT`) synchronously resets the curtain length to `0` and removes BarDeck's status items so no icons are ever left hidden.

### 4. Settings & System Enhancements
- **Launch at Login** via `SMAppService.mainApp` (off by default).
- **Global Shortcut Recorder** powered by Carbon `RegisterEventHotKey` (no Input Monitoring permission; requires a modifier key; protects `⌘W` / `⌘Q`; press `Esc` to close the popover).
- **3 Trigger Icon Styles**: Chevron (default), Dots, and Grid.
- **Menu Bar Icon Spacing Presets** (`NSStatusItemSpacing` / `NSStatusItemSelectionPadding`):
  - **System Default** (`16`)
  - **Compact** (`8, 6`) — recommended
  - **Ultra Compact** (`6, 4`)
  - Detects existing custom system values and provides one-click **Restore System Default**. Changes take effect immediately for newly launched apps, and for already-running apps after restarting them or logging out and back in.
- **Local atomic config**: Saved to `~/Library/Application Support/BarDeck/config.json`. Corrupted configs are automatically backed up to `config.corrupted.json` before falling back to defaults.

## Privacy & Permissions

- **100% local & offline**: No network requests (`URLSession`), no telemetry, no cloud sync.
- **Accessibility only (single permission)**: Required solely to read menu bar layout and trigger app menus cleanly. Until Accessibility is granted, BarDeck does not create or expand the hiding curtain and never touches your menu bar icons.
- **No Screen Recording permission**: Does not use `ScreenCaptureKit`, never captures screenshots, and never writes icon images to disk.
- **No privileged daemons or keylogging**: No `launchctl` background daemons, no AppleEvents / `osascript`, and no global `.keyDown` event taps.

## System Requirements

- **OS**: macOS 15.0 (Sequoia) or later
- **Architecture**: Apple Silicon (`arm64`)

## Installation

1. Download the latest `BarDeck-2.0.0-arm64.dmg` (and optional `.sha256`) from [GitHub Releases](https://github.com/nedhuohuo/BarDeck/releases).
2. *(Optional)* Verify the SHA-256 checksum:
   ```sh
   shasum -a 256 -c BarDeck-2.0.0-arm64.dmg.sha256
   ```
3. Open the DMG and drag `BarDeck.app` into `/Applications`.
4. Launch **BarDeck** and grant **Accessibility** permission in **System Settings → Privacy & Security → Accessibility**.
   > **Note on Gatekeeper (unnotarized build):** If macOS blocks the first launch of a community/self-signed build, verify the SHA-256 checksum and either go to **System Settings → Privacy & Security → Open Anyway**, or run:
   > ```sh
   > xattr -cr /Applications/BarDeck.app
   > ```

### Uninstallation

1. Quit BarDeck from its menu bar right-click menu or Settings (if you modified menu bar icon spacing, click **Restore System Default** in **Settings → General** first).
2. Move `/Applications/BarDeck.app` to the Trash.
3. *(Optional)* Remove local configuration:
   ```sh
   rm -rf ~/Library/Application\ Support/BarDeck
   ```

## Build & Test from Source

Requirements: macOS 15+ with Swift 6 / Xcode Command Line Tools on Apple Silicon (`arm64`).

```sh
git clone https://github.com/nedhuohuo/BarDeck.git
cd BarDeck

# Run isolated unit tests (does not touch host defaults or user config)
swift test

# Build Release arm64 app bundle (uses ad-hoc '-' signing by default)
./scripts/build_app.sh

# Or sign with your local Apple Development certificate:
# BARDECK_CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/build_app.sh

# Package compressed DMG (version is read dynamically from Resources/Info.plist)
./scripts/package_dmg.sh
```

## Project Structure

```text
BarDeck/
├── Package.swift                    # Swift Package manifest (macOS 15+, BarDeckCore + BarDeck)
├── Resources/
│   ├── Info.plist                   # Bundle metadata & CFBundleShortVersionString (SSOT)
│   └── AppIcon.icns                 # App icon bundle
├── Sources/
│   ├── BarDeck/                     # Native macOS app (AppKit + SwiftUI)
│   │   ├── App/                     # Entry point, AppDelegate, BarDeckController
│   │   ├── System/                  # StatusBarManager, MenuBarScanner, ClickForwarder, HoverMonitor, HotkeyService, PermissionService
│   │   └── UI/                      # SecondaryMenuPopover, SecondaryBarView, Onboarding, 3-Tab Settings
│   └── BarDeckCore/                 # Pure Swift core library (reconciliation, unread badge parser, models, config, spacing, login item)
├── Tests/BarDeckCoreTests/          # Isolated unit tests
└── scripts/
    ├── build_app.sh                 # Release arm64 build, bundle assembly & codesign
    ├── package_dmg.sh               # Version-synced DMG packaging & hdiutil verification
    └── generate_icon.swift          # Programmatic AppIcon.icns generator
```

## License

This project is licensed under the [MIT License](LICENSE).
