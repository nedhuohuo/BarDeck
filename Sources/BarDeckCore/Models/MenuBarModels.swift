import CoreGraphics
import Foundation

/// 菜单栏图标三区分组语义：
/// - `visible`: 物理位于顶部 BarDeck 分隔符右侧（由系统原生 Command + 拖拽决定，设置页只读同步）
/// - `secondary`: 位于分隔符左侧且归入二级悬浮条展示
/// - `hidden`: 位于分隔符左侧且彻底隐藏（仅在设置页可见）
public enum MenuBarSection: String, Codable, CaseIterable, Sendable, Equatable {
    case visible
    case secondary
    case hidden
}

/// 持久化配置中的单个菜单栏图标项（按稳定 `itemKey` 索引，支持离线记忆保留）
public struct MenuBarItemConfig: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { itemKey }

    public let itemKey: String
    public var appName: String
    public var isNameFallback: Bool
    public var section: MenuBarSection
    public var orderIndex: Int
    public var isSystemLocked: Bool

    public init(
        itemKey: String,
        appName: String,
        isNameFallback: Bool = false,
        section: MenuBarSection,
        orderIndex: Int,
        isSystemLocked: Bool = false
    ) {
        self.itemKey = itemKey
        self.appName = appName
        self.isNameFallback = isNameFallback
        self.section = section
        self.orderIndex = orderIndex
        self.isSystemLocked = isSystemLocked
    }
}

/// 扫描层原始窗口数据（供 `SectionReconciler` 统一构造稳定 `itemKey` 与锁定标记）
public struct RawScannedMenuBarItem: Equatable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerName: String
    public let bundleIdentifier: String?
    public let cgWindowName: String?
    public let axTitle: String?
    public let axIdentifier: String?
    public let appDisplayName: String?
    /// CG 屏幕坐标系（左上角原点）下的窗口外接矩形
    public let bounds: CGRect

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        ownerName: String,
        bundleIdentifier: String?,
        cgWindowName: String?,
        axTitle: String?,
        axIdentifier: String?,
        appDisplayName: String?,
        bounds: CGRect
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.cgWindowName = cgWindowName
        self.axTitle = axTitle
        self.axIdentifier = axIdentifier
        self.appDisplayName = appDisplayName
        self.bounds = bounds
    }
}

/// 规范化后的在线状态栏项（已生成稳定 `itemKey`、系统锁定标记与展示名）
public struct ScannedMenuBarItem: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { itemKey }

    public let itemKey: String
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerName: String
    public let bundleIdentifier: String?
    public let cgWindowName: String?
    public let axTitle: String?
    public let appName: String
    public let isNameFallback: Bool
    public let isSystemLocked: Bool
    /// CG 屏幕坐标系（左上角原点）下的窗口外接矩形
    public let bounds: CGRect

    public init(
        itemKey: String,
        windowID: UInt32,
        ownerPID: Int32,
        ownerName: String,
        bundleIdentifier: String?,
        cgWindowName: String?,
        axTitle: String? = nil,
        appName: String,
        isNameFallback: Bool,
        isSystemLocked: Bool,
        bounds: CGRect
    ) {
        self.itemKey = itemKey
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.cgWindowName = cgWindowName
        self.axTitle = axTitle
        self.appName = appName
        self.isNameFallback = isNameFallback
        self.isSystemLocked = isSystemLocked
        self.bounds = bounds
    }
}

/// 单帧内存抓图状态（严禁落盘）
public enum IconCaptureState: Equatable, Sendable {
    case pending
    case valid
    case blankFallback
    case failed
}
