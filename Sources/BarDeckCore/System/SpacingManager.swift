import Foundation

/// 菜单栏间距操作错误
public enum SpacingManagerError: Error, Equatable, Sendable {
    case unsupportedOSVersion(majorVersion: Int)
    case defaultsOperationFailed(key: String)
}

/// 抽象 `-currentHost -globalDomain` defaults 存储协议，确保单元测试 100% 内存隔离、不触碰宿主真实 defaults
public protocol SpacingDefaultsStore: Sendable {
    func readInt(key: String) -> Int?
    func writeInt(key: String, value: Int) -> Bool
    func delete(key: String) -> Bool
}

/// 生产环境实现：调用 `/usr/bin/defaults -currentHost ... -globalDomain`
public struct ProcessSpacingDefaultsStore: SpacingDefaultsStore {
    public init() {}

    public func readInt(key: String) -> Int? {
        let output = runDefaults(arguments: ["-currentHost", "read", "-globalDomain", key])
        guard output.exitCode == 0 else {
            return nil
        }
        return Int(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func writeInt(key: String, value: Int) -> Bool {
        let output = runDefaults(arguments: ["-currentHost", "write", "-globalDomain", key, "-int", "\(value)"])
        return output.exitCode == 0
    }

    public func delete(key: String) -> Bool {
        // 键原本不存在时视为已清理成功
        if readInt(key: key) == nil {
            return true
        }
        let output = runDefaults(arguments: ["-currentHost", "delete", "-globalDomain", key])
        return output.exitCode == 0
    }

    private func runDefaults(arguments: [String]) -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return (process.terminationStatus, text)
        } catch {
            return (-1, "")
        }
    }
}

/// 菜单栏图标间距预设管理器（AC-11；macOS 27+ 自动置灰不可用）
public final class SpacingManager: Sendable {
    public static let spacingKey = "NSStatusItemSpacing"
    public static let selectionPaddingKey = "NSStatusItemSelectionPadding"
    public static let maxSupportedOSMajorVersion = 26

    private let store: SpacingDefaultsStore
    private let osMajorVersionProvider: @Sendable () -> Int

    public init(
        store: SpacingDefaultsStore = ProcessSpacingDefaultsStore(),
        osMajorVersionProvider: @escaping @Sendable () -> Int = {
            ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        }
    ) {
        self.store = store
        self.osMajorVersionProvider = osMajorVersionProvider
    }

    /// 当前 macOS 大版本是否支持未公开间距键（macOS <= 26 支持，macOS >= 27 置灰禁用）
    public var isSupported: Bool {
        osMajorVersionProvider() <= Self.maxSupportedOSMajorVersion
    }

    /// 读取当前系统写入的间距键值对
    public func readCurrentValues() -> (spacing: Int?, selectionPadding: Int?) {
        let spacing = store.readInt(key: Self.spacingKey)
        let padding = store.readInt(key: Self.selectionPaddingKey)
        return (spacing, padding)
    }

    /// 将当前系统值映射为最接近的 BarDeck 预设档位
    public func detectCurrentPreset() -> SpacingPreset {
        let values = readCurrentValues()
        if values.spacing == SpacingPreset.compact.spacingValue
            && values.selectionPadding == SpacingPreset.compact.selectionPaddingValue {
            return .compact
        }
        if values.spacing == SpacingPreset.ultraCompact.spacingValue
            && values.selectionPadding == SpacingPreset.ultraCompact.selectionPaddingValue {
            return .ultraCompact
        }
        return .systemDefault
    }

    /// 写入指定预设档位；切换为 `.systemDefault` 时干净删除自定义键
    public func apply(preset: SpacingPreset) throws {
        let majorVersion = osMajorVersionProvider()
        guard majorVersion <= Self.maxSupportedOSMajorVersion else {
            throw SpacingManagerError.unsupportedOSVersion(majorVersion: majorVersion)
        }

        if let spacing = preset.spacingValue {
            guard store.writeInt(key: Self.spacingKey, value: spacing) else {
                throw SpacingManagerError.defaultsOperationFailed(key: Self.spacingKey)
            }
        } else {
            guard store.delete(key: Self.spacingKey) else {
                throw SpacingManagerError.defaultsOperationFailed(key: Self.spacingKey)
            }
        }

        if let padding = preset.selectionPaddingValue {
            guard store.writeInt(key: Self.selectionPaddingKey, value: padding) else {
                throw SpacingManagerError.defaultsOperationFailed(key: Self.selectionPaddingKey)
            }
        } else {
            guard store.delete(key: Self.selectionPaddingKey) else {
                throw SpacingManagerError.defaultsOperationFailed(key: Self.selectionPaddingKey)
            }
        }
    }

    /// 一键恢复系统默认间距（删除自定义键）
    public func restoreSystemDefault() throws {
        try apply(preset: .systemDefault)
    }
}
