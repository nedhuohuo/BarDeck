import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// 图标磁盘缓存外观分槽（浅色 / 深色各自独立保存，切换系统外观即时命中）
public enum IconAppearanceVariant: String, Codable, CaseIterable, Sendable, Equatable {
    case light
    case dark
}

/// 磁盘缓存单条图标索引元数据
public struct CachedIconEntry: Codable, Equatable, Sendable {
    public let fileName: String
    public let logicalWidth: Double
    public let logicalHeight: Double
    public let updatedAt: TimeInterval

    public init(
        fileName: String,
        logicalWidth: Double,
        logicalHeight: Double,
        updatedAt: TimeInterval
    ) {
        self.fileName = fileName
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.updatedAt = updatedAt
    }
}

/// 从磁盘缓存读回或待写入的单个图标内存负载（保留完整 Alpha 与 Retina 分辨率）
public struct CachedIconPayload: @unchecked Sendable {
    public let image: CGImage
    public let logicalWidth: Double
    public let logicalHeight: Double

    public init(image: CGImage, logicalWidth: Double, logicalHeight: Double) {
        self.image = image
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
    }
}

/// Owner 批准的本地 `(itemKey, 外观) → PNG` 持久化缓存：
/// - 默认落盘于 `~/Library/Application Support/BarDeck/icon-cache/`（目录权限 `0o700`，文件权限 `0o600`）
/// - 文件名采用 `sha256(itemKey)_<appearance>.png`，彻底避免路径穿越与非法字符
/// - 撤销权限或重置全部配置时调用 `clearAll()` 彻底清空；正常退出保留供冷启动秒开
public final class IconDiskCache: Sendable {
    private static let indexFileName = "index.json"
    private static let pngUTI = "public.png" as CFString

    public let directoryURL: URL

    public init(directoryURL: URL = IconDiskCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    public static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL {
        let baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseDir
            .appendingPathComponent("BarDeck", isDirectory: true)
            .appendingPathComponent("icon-cache", isDirectory: true)
    }

    public var indexFileURL: URL {
        directoryURL.appendingPathComponent(Self.indexFileName, isDirectory: false)
    }

    /// 读取指定外观（浅色/深色）下全部有效缓存图标；单条损坏文件跳过并记录日志，绝不崩溃
    public func loadAll(for appearance: IconAppearanceVariant) -> [String: CachedIconPayload] {
        let index = readIndex()
        guard !index.isEmpty else {
            return [:]
        }

        let prefix = "\(appearance.rawValue)|"
        var loaded: [String: CachedIconPayload] = [:]

        for (compositeKey, entry) in index where compositeKey.hasPrefix(prefix) {
            let itemKey = String(compositeKey.dropFirst(prefix.count))
            guard !itemKey.isEmpty else { continue }

            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let data = try? Data(contentsOf: fileURL),
                  let image = Self.decodePNG(data) else {
                NSLog("BarDeck IconDiskCache skipped unreadable cache file: %@", entry.fileName)
                continue
            }

            loaded[itemKey] = CachedIconPayload(
                image: image,
                logicalWidth: entry.logicalWidth,
                logicalHeight: entry.logicalHeight
            )
        }

        return loaded
    }

    /// 批量原子保存指定外观下的有效抓图 PNG 与索引，目录权限固定 `0o700`、文件权限固定 `0o600`
    public func saveBatch(_ icons: [String: CachedIconPayload], appearance: IconAppearanceVariant) {
        guard !icons.isEmpty else { return }
        guard ensureSecureDirectoryExists() else { return }

        var index = readIndex()
        let now = Date().timeIntervalSince1970
        var didMutate = false

        for (itemKey, payload) in icons {
            guard !itemKey.isEmpty,
                  let pngData = Self.encodePNG(payload.image) else {
                continue
            }

            let fileName = Self.fileName(forItemKey: itemKey, appearance: appearance)
            let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
            do {
                try pngData.write(to: fileURL, options: .atomic)
                applyFilePermissions(to: fileURL)
                let compositeKey = Self.compositeKey(itemKey: itemKey, appearance: appearance)
                index[compositeKey] = CachedIconEntry(
                    fileName: fileName,
                    logicalWidth: payload.logicalWidth,
                    logicalHeight: payload.logicalHeight,
                    updatedAt: now
                )
                didMutate = true
            } catch {
                NSLog("BarDeck IconDiskCache failed to write %@: %@", fileName, "\(error)")
            }
        }

        if didMutate {
            writeIndex(index)
        }
    }

    /// 仅保留 `validKeys` 内的缓存条目，同步删除已淘汰 PNG 与不在索引中的目录孤儿 `.png` 文件
    public func prune(retainingKeys validKeys: Set<String>) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return }

        let oldIndex = readIndex()
        var nextIndex: [String: CachedIconEntry] = [:]
        var retainedFileNames: Set<String> = []

        for (compositeKey, entry) in oldIndex {
            guard let itemKey = Self.extractItemKey(fromCompositeKey: compositeKey) else {
                continue
            }
            if validKeys.contains(itemKey) {
                nextIndex[compositeKey] = entry
                retainedFileNames.insert(entry.fileName)
            } else {
                let obsoleteURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
                try? fm.removeItem(at: obsoleteURL)
            }
        }

        if nextIndex != oldIndex {
            writeIndex(nextIndex)
        }

        // 清理未登记在索引中的目录孤儿 .png 文件
        if let contents = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
            for fileURL in contents where fileURL.pathExtension.lowercased() == "png" {
                let name = fileURL.lastPathComponent
                if !retainedFileNames.contains(name) {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }
    }

    /// 隐私清零红线（撤权 / 重置全部配置）：彻底删除 `icon-cache/` 目录内全部 PNG 与索引文件
    public func clearAll() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return }
        do {
            let contents = try fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
            for url in contents {
                try fm.removeItem(at: url)
            }
        } catch {
            NSLog("BarDeck IconDiskCache failed to clear cache directory: %@", "\(error)")
        }
    }

    // MARK: - 内部编解码、索引与权限辅助

    private func ensureSecureDirectoryExists() -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            return true
        } catch {
            NSLog("BarDeck IconDiskCache failed to prepare directory: %@", "\(error)")
            return false
        }
    }

    private func applyFilePermissions(to url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func readIndex() -> [String: CachedIconEntry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexFileURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: indexFileURL)
            return try JSONDecoder().decode([String: CachedIconEntry].self, from: data)
        } catch {
            NSLog("BarDeck IconDiskCache failed to decode index.json: %@", "\(error)")
            return [:]
        }
    }

    private func writeIndex(_ index: [String: CachedIconEntry]) {
        guard ensureSecureDirectoryExists() else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(index)
            try data.write(to: indexFileURL, options: .atomic)
            applyFilePermissions(to: indexFileURL)
        } catch {
            NSLog("BarDeck IconDiskCache failed to write index.json: %@", "\(error)")
        }
    }

    public static func fileName(forItemKey itemKey: String, appearance: IconAppearanceVariant) -> String {
        "\(sha256Hex(itemKey))_\(appearance.rawValue).png"
    }

    private static func compositeKey(itemKey: String, appearance: IconAppearanceVariant) -> String {
        "\(appearance.rawValue)|\(itemKey)"
    }

    private static func extractItemKey(fromCompositeKey compositeKey: String) -> String? {
        guard let barIndex = compositeKey.firstIndex(of: "|") else {
            return nil
        }
        let nextIndex = compositeKey.index(after: barIndex)
        let key = String(compositeKey[nextIndex...])
        return key.isEmpty ? nil : key
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        guard let mutableData = CFDataCreateMutable(nil, 0) else {
            return nil
        }
        guard let destination = CGImageDestinationCreateWithData(mutableData, Self.pngUTI, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    private static func decodePNG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
