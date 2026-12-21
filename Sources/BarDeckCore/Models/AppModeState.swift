import Foundation

/// 当前系统权限与菜单栏自动隐藏环境快照
public struct PermissionSnapshot: Equatable, Sendable {
    public let accessibilityTrusted: Bool
    public let screenRecordingGranted: Bool
    public let menuBarAutoHidden: Bool

    public init(
        accessibilityTrusted: Bool,
        screenRecordingGranted: Bool,
        menuBarAutoHidden: Bool = false
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.screenRecordingGranted = screenRecordingGranted
        self.menuBarAutoHidden = menuBarAutoHidden
    }

    /// 按状态机规则推导运行模式：
    /// - 未授辅助功能：强制阻断，严禁创建/拉长分隔符
    /// - 仅授辅助功能：自动降级为顶部原位展开/折叠模式
    /// - 双权限完整：启用完整 Liquid Glass 二级悬浮条模式
    public var operationalMode: OperationalMode {
        if !accessibilityTrusted {
            return .blockedOnboarding
        }
        if !screenRecordingGranted {
            return .degradedInPlace
        }
        return .full
    }
}

/// BarDeck 运行模式状态机（AC-01 / AC-02 / AC-03）
public enum OperationalMode: String, Equatable, Sendable {
    case blockedOnboarding
    case degradedInPlace
    case full
}
