import Foundation

/// 菜单栏图标间距预设（基于 M0 macOS 26.6.2 Liquid Glass 实机验证锁定参数；额外区分系统已有的自定义非预设值）
public enum SpacingPreset: String, Codable, CaseIterable, Sendable, Equatable {
    case systemDefault
    case compact
    case ultraCompact
    case custom

    /// 设置页供用户点选的 3 档标准预设
    public static let selectablePresets: [SpacingPreset] = [
        .systemDefault,
        .compact,
        .ultraCompact
    ]

    /// `NSStatusItemSpacing` 写入值，`nil` 表示清除自定义键恢复系统默认（16pt）
    public var spacingValue: Int? {
        switch self {
        case .systemDefault, .custom:
            return nil
        case .compact:
            return 8
        case .ultraCompact:
            return 6
        }
    }

    /// `NSStatusItemSelectionPadding` 写入值，`nil` 表示恢复系统默认
    public var selectionPaddingValue: Int? {
        switch self {
        case .systemDefault, .custom:
            return nil
        case .compact:
            return 6
        case .ultraCompact:
            return 4
        }
    }

    public var displayTitle: String {
        switch self {
        case .systemDefault:
            return "系统默认"
        case .compact:
            return "紧凑"
        case .ultraCompact:
            return "极紧凑"
        case .custom:
            return "自定义"
        }
    }

    public var subtitle: String {
        switch self {
        case .systemDefault:
            return "原生间距 16pt（恢复系统原生留白）"
        case .compact:
            return "间距 8 / 6pt（约节省 20.6% 宽度，胶囊无裁切）"
        case .ultraCompact:
            return "间距 6 / 4pt（约节省 25.8% 宽度，高密度收纳）"
        case .custom:
            return "当前系统存在非预设自定义间距，可切换档位或一键恢复系统默认"
        }
    }

    public var badgeText: String? {
        self == .compact ? "推荐" : nil
    }

    public var shortValueLabel: String {
        switch self {
        case .systemDefault:
            return "16"
        case .compact:
            return "8, 6"
        case .ultraCompact:
            return "6, 4"
        case .custom:
            return "自定义"
        }
    }
}

/// 顶部菜单栏触发图标的 3 种单色模板样式
public enum TriggerIconStyle: String, Codable, CaseIterable, Sendable, Equatable {
    case chevron
    case dots
    case grid

    public var displayTitle: String {
        switch self {
        case .chevron:
            return "箭头"
        case .dots:
            return "圆点"
        case .grid:
            return "网格"
        }
    }

    public var collapsedSymbolName: String {
        switch self {
        case .chevron:
            return "chevron.down"
        case .dots:
            return "ellipsis"
        case .grid:
            return "square.grid.2x2"
        }
    }

    public var expandedSymbolName: String {
        switch self {
        case .chevron:
            return "chevron.up"
        case .dots:
            return "ellipsis"
        case .grid:
            return "square.grid.2x2"
        }
    }
}

/// Carbon 全局热键组合（不依赖输入监控权限，直接供 `RegisterEventHotKey` 使用）
public struct HotkeyCombo: Codable, Equatable, Hashable, Sendable {
    public static let cmdMask: UInt32 = 256       // Carbon cmdKey
    public static let shiftMask: UInt32 = 512     // Carbon shiftKey
    public static let optionMask: UInt32 = 2048   // Carbon optionKey
    public static let controlMask: UInt32 = 4096  // Carbon controlKey

    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// 至少包含一个功能修饰键才视为有效全局快捷键，避免拦截普通字母输入
    public var isValidGlobalShortcut: Bool {
        let allowed = Self.cmdMask | Self.shiftMask | Self.optionMask | Self.controlMask
        return (carbonModifiers & allowed) != 0
    }

    /// 生成 macOS 标准等宽快捷键展示文本（例如 `⌃⌥B`）
    public var displayString: String {
        var parts: [String] = []
        if (carbonModifiers & Self.controlMask) != 0 { parts.append("⌃") }
        if (carbonModifiers & Self.optionMask) != 0 { parts.append("⌥") }
        if (carbonModifiers & Self.shiftMask) != 0 { parts.append("⇧") }
        if (carbonModifiers & Self.cmdMask) != 0 { parts.append("⌘") }
        parts.append(Self.keyLabel(for: keyCode))
        return parts.joined()
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`",
            51: "⌫", 53: "⎋",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return map[keyCode] ?? "Key\(keyCode)"
    }
}

/// 设置窗 3 个固定 Tab 标识符（用于记忆上次停留页）
public enum SettingsTabID: String, Codable, CaseIterable, Sendable, Equatable {
    case grouping
    case general
    case permissionsAbout

    public var title: String {
        switch self {
        case .grouping:
            return "分组管理"
        case .general:
            return "常规与交互"
        case .permissionsAbout:
            return "权限与关于"
        }
    }

    public var symbolName: String {
        switch self {
        case .grouping:
            return "rectangle.3.group"
        case .general:
            return "slider.horizontal.3"
        case .permissionsAbout:
            return "checkmark.shield"
        }
    }
}

/// 用户偏好设置（严格遵循 PRD v1.1 默认值：`launchAtLogin = false`, `hoverToExpand = false`）
public struct BarDeckPreferences: Codable, Equatable, Sendable {
    public var launchAtLogin: Bool
    public var toggleHotkey: HotkeyCombo?
    public var hoverToExpand: Bool
    public var spacingPreset: SpacingPreset
    public var triggerIconStyle: TriggerIconStyle
    public var autoHideNoticeDismissed: Bool
    public var lastSelectedTab: SettingsTabID
    public var hasCompletedOnboarding: Bool

    public init(
        launchAtLogin: Bool = false,
        toggleHotkey: HotkeyCombo? = nil,
        hoverToExpand: Bool = false,
        spacingPreset: SpacingPreset = .systemDefault,
        triggerIconStyle: TriggerIconStyle = .chevron,
        autoHideNoticeDismissed: Bool = false,
        lastSelectedTab: SettingsTabID = .grouping,
        hasCompletedOnboarding: Bool = false
    ) {
        self.launchAtLogin = launchAtLogin
        self.toggleHotkey = toggleHotkey
        self.hoverToExpand = hoverToExpand
        self.spacingPreset = spacingPreset
        self.triggerIconStyle = triggerIconStyle
        self.autoHideNoticeDismissed = autoHideNoticeDismissed
        self.lastSelectedTab = lastSelectedTab
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    public static let `default` = BarDeckPreferences()
}

/// 磁盘持久化根文档（`~/Library/Application Support/BarDeck/config.json`）
public struct BarDeckConfigDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var preferences: BarDeckPreferences
    public var items: [MenuBarItemConfig]

    public init(
        schemaVersion: Int = BarDeckConfigDocument.currentSchemaVersion,
        preferences: BarDeckPreferences = .default,
        items: [MenuBarItemConfig] = []
    ) {
        self.schemaVersion = schemaVersion
        self.preferences = preferences
        self.items = items
    }

    public static let `default` = BarDeckConfigDocument()
}
