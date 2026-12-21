import Foundation

/// 菜单栏间距操作错误
public enum SpacingManagerError: Error, Equatable, Sendable {
    case unsupportedOSVersion(majorVersion: Int)
    case customPresetCannotBeAppliedDirectly
    case defaultsOperationFailed(key: String)
}

/// 抽象 `-currentHost -globalDomain` defaults 存储协议，确保单元测试 100% 内存隔离、不触碰宿主真实 defaults
public protocol SpacingDefaultsStore: Sendable {
    func readInt(key: String) -> Int?
    /// 读取键是否存在（含非整型脏键），用于准确识别自定义态
    func exists(key: String) -> Bool
    func writeInt(key: String, value: Int) -> Bool
    /// 删除键：成功或确认键本就不存在时返回 true，其余真实失败（含无法删除非整型脏键）返回 false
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

    public func exists(key: String) -> Bool {
        let output = runDefaults(arguments: ["-currentHost", "read", "-globalDomain", key])
        return output.exitCode == 0
    }

    public func writeInt(key: String, value: Int) -> Bool {
        let output = runDefaults(arguments: ["-currentHost", "write", "-globalDomain", key, "-int", "\(value)"])
        return output.exitCode == 0
    }

    /// 直接执行 `defaults -currentHost delete -globalDomain <key>`：
    /// 退出码 0 视为成功；非 0 时复读一次，仅当输出明确包含 `does not exist` 才视为键本就不存在，绝不误判非整型脏键
    public func delete(key: String) -> Bool {
        let deleteResult = runDefaults(arguments: ["-currentHost", "delete", "-globalDomain", key])
        if deleteResult.exitCode == 0 {
            return true
        }
        let readResult = runDefaults(arguments: ["-currentHost", "read", "-globalDomain", key])
        if readResult.exitCode != 0 {
            let combined = (readResult.stdout + "\n" + readResult.stderr).lowercased()
            if combined.contains("does not exist") {
                return true
            }
        }
        return false
    }

    private func runDefaults(arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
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
            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stdout = String(data: outData, encoding: .utf8) ?? ""
            let stderr = String(data: errData, encoding: .utf8) ?? ""
            return (process.terminationStatus, stdout, stderr)
        } catch {
            return (-1, "", "\(error)")
        }
    }
}

/// 菜单栏图标间距预设管理器（AC-11；支持识别非预设 `.custom` 态；macOS 27+ 自动置灰不可用）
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

    /// 读取当前系统写入的整型间距键值对
    public func readCurrentValues() -> (spacing: Int?, selectionPadding: Int?) {
        let spacing = store.readInt(key: Self.spacingKey)
        let padding = store.readInt(key: Self.selectionPaddingKey)
        return (spacing, padding)
    }

    /// 准确识别当前系统间距档位：
    /// - 两个键均不存在 → `.systemDefault`
    /// - `(8, 6)` → `.compact`
    /// - `(6, 4)` → `.ultraCompact`
    /// - 其他任意存在值（含单边设置或非整型自定义值）→ `.custom`（不静默回退 `.systemDefault`）
    public func detectCurrentPreset() -> SpacingPreset {
        let spacingExists = store.exists(key: Self.spacingKey)
        let paddingExists = store.exists(key: Self.selectionPaddingKey)
        if !spacingExists && !paddingExists {
            return .systemDefault
        }

        let values = readCurrentValues()
        if values.spacing == SpacingPreset.compact.spacingValue
            && values.selectionPadding == SpacingPreset.compact.selectionPaddingValue {
            return .compact
        }
        if values.spacing == SpacingPreset.ultraCompact.spacingValue
            && values.selectionPadding == SpacingPreset.ultraCompact.selectionPaddingValue {
            return .ultraCompact
        }
        return .custom
    }

    /// 写入指定预设档位；切换为 `.systemDefault` 时干净删除自定义键
    public func apply(preset: SpacingPreset) throws {
        let majorVersion = osMajorVersionProvider()
        guard majorVersion <= Self.maxSupportedOSMajorVersion else {
            throw SpacingManagerError.unsupportedOSVersion(majorVersion: majorVersion)
        }
        guard preset != .custom else {
            throw SpacingManagerError.customPresetCannotBeAppliedDirectly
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

    /// 一键恢复系统默认间距（删除自定义键，即使当前为 `.custom` 亦可干净还原）
    public func restoreSystemDefault() throws {
        try apply(preset: .systemDefault)
    }
}
