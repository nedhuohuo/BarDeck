import Foundation

/// 配置加载结果（区分正常加载与坏文件自动备份后回退默认）
public struct ConfigLoadOutcome: Equatable, Sendable {
    public let document: BarDeckConfigDocument
    public let corruptedBackupURL: URL?

    public init(document: BarDeckConfigDocument, corruptedBackupURL: URL? = nil) {
        self.document = document
        self.corruptedBackupURL = corruptedBackupURL
    }
}

/// 本地 JSON 配置原子存储器（支持测试注入临时路径，不触碰宿主真实目录）
public final class ConfigStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = ConfigStore.defaultConfigURL()) {
        self.fileURL = fileURL
    }

    /// 默认配置路径：`~/Library/Application Support/BarDeck/config.json`
    public static func defaultConfigURL(fileManager: FileManager = .default) -> URL {
        let baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseDir
            .appendingPathComponent("BarDeck", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    /// 损坏配置备份路径（与 `config.json` 同目录的 `config.corrupted.json`）
    public var corruptedBackupURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("config.corrupted.json", isDirectory: false)
    }

    /// 严格读取持久化配置；文件不存在返回默认配置，解析失败向上抛错
    public func load() throws -> BarDeckConfigDocument {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return .default
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        return try decoder.decode(BarDeckConfigDocument.self, from: data)
    }

    /// 安全加载配置：若 `config.json` 损坏无法解码，先将其备份为 `config.corrupted.json` 再回退默认配置，绝不静默覆盖原始坏文件
    public func loadOrBackupCorrupted() -> ConfigLoadOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return ConfigLoadOutcome(document: .default, corruptedBackupURL: nil)
        }
        do {
            let document = try load()
            return ConfigLoadOutcome(document: document, corruptedBackupURL: nil)
        } catch {
            let backup = corruptedBackupURL
            do {
                if fm.fileExists(atPath: backup.path) {
                    try fm.removeItem(at: backup)
                }
                try fm.moveItem(at: fileURL, to: backup)
                return ConfigLoadOutcome(document: .default, corruptedBackupURL: backup)
            } catch {
                return ConfigLoadOutcome(document: .default, corruptedBackupURL: nil)
            }
        }
    }

    /// 原子写入配置文件（同目录临时文件 + `replaceItemAt` 替换，防止半写损坏）
    public func save(_ document: BarDeckConfigDocument) throws {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)

        let tempURL = directory.appendingPathComponent(".config.\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: tempURL, options: .atomic)

        if fm.fileExists(atPath: fileURL.path) {
            _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: fileURL)
        }
    }

    /// 清除配置文件并返回默认配置（供「重置所有配置…」使用）
    @discardableResult
    public func resetAll() throws -> BarDeckConfigDocument {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }
        return .default
    }
}
