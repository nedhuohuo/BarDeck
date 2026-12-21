import Foundation
import ServiceManagement

/// macOS 登录项管理封装（使用原生 `SMAppService.mainApp`，默认关闭）
public final class LoginItemManager: Sendable {
    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// 切换开机自启；失败时向上抛错由调用方记录日志并回滚开关状态，绝不崩溃
    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
