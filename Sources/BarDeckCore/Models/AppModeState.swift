import Foundation

/// 当前系统权限与菜单栏自动隐藏环境快照（v2.0 免屏幕录制单权限架构：仅依赖辅助功能）
public struct PermissionSnapshot: Equatable, Sendable {
    public let accessibilityTrusted: Bool
    public let menuBarAutoHidden: Bool

    public init(
        accessibilityTrusted: Bool,
        menuBarAutoHidden: Bool = false
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.menuBarAutoHidden = menuBarAutoHidden
    }

    /// 单权限状态机：
    /// - 未授辅助功能：强制阻断，严禁创建/拉长分隔符（AC-03）
    /// - 已授辅助功能：直接进入完整可用态（无需屏幕录制权限）
    public var operationalMode: OperationalMode {
        accessibilityTrusted ? .full : .blockedOnboarding
    }
}

/// BarDeck v2.0 运行模式状态机（单权限）
public enum OperationalMode: String, Equatable, Sendable {
    case blockedOnboarding
    case full
}
