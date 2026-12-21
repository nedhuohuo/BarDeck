import Foundation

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

    /// 读取持久化配置；仅在配置文件尚不存在时返回默认配置，解析损坏时抛出错误由调用方记录处理
    public func load() throws -> BarDeckConfigDocument {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return .default
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        return try decoder.decode(BarDeckConfigDocument.self, from: data)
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
