import CoreGraphics
import CryptoKit
import Darwin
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
/// - 全公开接口经 `NSLock` 串行保护，满足 `Sendable` 并发安全；
/// - 文件名严格校验 `sha256(itemKey)_<appearance>.png`，拦截 `index.json` 篡改与路径穿越；
/// - 使用 POSIX `open(O_CREAT | O_EXCL | O_WRONLY, 0o600)` + `rename` 实现无 `0o644` 竞态窗口的原子写入；
/// - 撤销权限或重置配置时 `clearAll()` 逐文件独立容错清零，正常退出保留供冷启动秒开。
public final class IconDiskCache: @unchecked Sendable {
    private static let indexFileName = "index.json"
    private static let pngUTI = "public.png" as CFString

    public let directoryURL: URL
    private let lock = NSLock()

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

    /// 读取指定外观（浅色/深色）下全部合法缓存图标；非法路径或损坏文件跳过并记日志，绝不越界读取
    public func loadAll(for appearance: IconAppearanceVariant) -> [String: CachedIconPayload] {
        lock.lock()
        defer { lock.unlock() }

        let (index, _) = readValidatedIndex()
        guard !index.isEmpty else {
            return [:]
        }

        var loaded: [String: CachedIconPayload] = [:]
        for (compositeKey, entry) in index {
            guard let parsed = Self.parseCompositeKey(compositeKey),
                  parsed.appearance == appearance else {
                continue
            }

            let fileURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let data = try? Data(contentsOf: fileURL),
                  let image = Self.decodePNG(data) else {
                NSLog("BarDeck IconDiskCache skipped unreadable cache file: %@", entry.fileName)
                continue
            }

            loaded[parsed.itemKey] = CachedIconPayload(
                image: image,
                logicalWidth: entry.logicalWidth,
                logicalHeight: entry.logicalHeight
            )
        }

        return loaded
    }

    /// 批量原子保存指定外观下的有效抓图 PNG 与索引（校验有限正宽高，POSIX `0o600` 无竞态原子写）
    public func saveBatch(_ icons: [String: CachedIconPayload], appearance: IconAppearanceVariant) {
        guard !icons.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        guard ensureSecureDirectoryExists() else { return }

        var (index, wasSanitized) = readValidatedIndex()
        let now = Date().timeIntervalSince1970
        var didMutate = wasSanitized

        for (itemKey, payload) in icons {
            guard !itemKey.isEmpty,
                  payload.logicalWidth.isFinite,
                  payload.logicalWidth > 0.0,
                  payload.logicalHeight.isFinite,
                  payload.logicalHeight > 0.0,
                  let pngData = Self.encodePNG(payload.image) else {
                continue
            }

            let fileName = Self.fileName(forItemKey: itemKey, appearance: appearance)
            let fileURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
            if writeDataAtomicallyMode600(pngData, to: fileURL) {
                let compositeKey = Self.compositeKey(itemKey: itemKey, appearance: appearance)
                index[compositeKey] = CachedIconEntry(
                    fileName: fileName,
                    logicalWidth: payload.logicalWidth,
                    logicalHeight: payload.logicalHeight,
                    updatedAt: now
                )
                didMutate = true
            }
        }

        if didMutate {
            writeIndex(index)
        }
    }

    /// 仅保留 `validKeys` 内的合法缓存条目（双外观均受保护），同步删除淘汰 PNG 与目录内未登记孤儿 `.png`；
    /// 绝不删除 `icon-cache/` 目录之外的任何路径。
    public func prune(retainingKeys validKeys: Set<String>) {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return }

        let (oldIndex, wasCorruptedOrSanitized) = readValidatedIndex()
        var nextIndex: [String: CachedIconEntry] = [:]
        var retainedFileNames: Set<String> = []

        for (compositeKey, entry) in oldIndex {
            guard let parsed = Self.parseCompositeKey(compositeKey) else {
                continue
            }
            if validKeys.contains(parsed.itemKey) {
                nextIndex[compositeKey] = entry
                retainedFileNames.insert(entry.fileName)
            } else {
                let obsoleteURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
                do {
                    if fm.fileExists(atPath: obsoleteURL.path) {
                        try fm.removeItem(at: obsoleteURL)
                    }
                } catch {
                    NSLog("BarDeck IconDiskCache failed to remove obsolete file %@: %@", entry.fileName, "\(error)")
                }
            }
        }

        if nextIndex != oldIndex || wasCorruptedOrSanitized {
            writeIndex(nextIndex)
        }

        do {
            let contents = try fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
            for fileURL in contents where fileURL.pathExtension.lowercased() == "png" {
                let name = fileURL.lastPathComponent
                if !retainedFileNames.contains(name) {
                    do {
                        try fm.removeItem(at: fileURL)
                    } catch {
                        NSLog("BarDeck IconDiskCache failed to remove orphan PNG %@: %@", name, "\(error)")
                    }
                }
            }
        } catch {
            NSLog("BarDeck IconDiskCache failed to enumerate directory during prune: %@", "\(error)")
        }
    }

    /// 隐私清零红线（撤权 / 重置全部配置）：逐文件独立容错删除 `icon-cache/` 内全部文件与索引，不因单项失败中断
    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return }

        do {
            let contents = try fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
            for url in contents {
                do {
                    try fm.removeItem(at: url)
                } catch {
                    NSLog("BarDeck IconDiskCache clearAll failed to remove %@: %@", url.lastPathComponent, "\(error)")
                }
            }
        } catch {
            NSLog("BarDeck IconDiskCache clearAll failed to list directory: %@", "\(error)")
        }

        if fm.fileExists(atPath: indexFileURL.path) {
            do {
                try fm.removeItem(at: indexFileURL)
            } catch {
                NSLog("BarDeck IconDiskCache clearAll failed to remove index.json: %@", "\(error)")
            }
        }
    }

    // MARK: - 内部编解码、索引校验与无竞态 POSIX 0o600 原子写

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

    /// 读取并严格校验 `index.json`：丢弃任何 `fileName` 不匹配预期 SHA-256 命名或含非有限宽高的条目，防路径穿越
    private func readValidatedIndex() -> (entries: [String: CachedIconEntry], wasCorruptedOrSanitized: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexFileURL.path) else {
            return ([:], false)
        }

        let rawDecoded: [String: CachedIconEntry]
        do {
            let data = try Data(contentsOf: indexFileURL)
            rawDecoded = try JSONDecoder().decode([String: CachedIconEntry].self, from: data)
        } catch {
            NSLog("BarDeck IconDiskCache failed to decode index.json: %@", "\(error)")
            return ([:], true)
        }

        var validated: [String: CachedIconEntry] = [:]
        var sanitized = false

        for (compositeKey, entry) in rawDecoded {
            guard let parsed = Self.parseCompositeKey(compositeKey) else {
                NSLog("BarDeck IconDiskCache dropped malformed index key: %@", compositeKey)
                sanitized = true
                continue
            }
            let expectedFileName = Self.fileName(forItemKey: parsed.itemKey, appearance: parsed.appearance)
            guard entry.fileName == expectedFileName,
                  entry.logicalWidth.isFinite,
                  entry.logicalWidth > 0.0,
                  entry.logicalHeight.isFinite,
                  entry.logicalHeight > 0.0 else {
                NSLog(
                    "BarDeck IconDiskCache rejected invalid/tampered entry for key=%@ fileName=%@",
                    compositeKey,
                    entry.fileName
                )
                sanitized = true
                continue
            }
            validated[compositeKey] = entry
        }

        return (validated, sanitized)
    }

    private func writeIndex(_ index: [String: CachedIconEntry]) {
        guard ensureSecureDirectoryExists() else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(index)
            _ = writeDataAtomicallyMode600(data, to: indexFileURL)
        } catch {
            NSLog("BarDeck IconDiskCache failed to encode index.json: %@", "\(error)")
        }
    }

    /// 使用 POSIX `open(O_CREAT | O_EXCL | O_WRONLY, 0o600)` 写临时文件并 `rename` 原子替换，彻底消除 `0o644` 短暂暴露窗口
    private func writeDataAtomicallyMode600(_ data: Data, to destinationURL: URL) -> Bool {
        let tempName = ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp"
        let tempURL = directoryURL.appendingPathComponent(tempName, isDirectory: false)
        let tempPath = tempURL.path
        let destPath = destinationURL.path

        let fd = Darwin.open(tempPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            NSLog("BarDeck IconDiskCache open(0o600) failed for %@: errno=%d", tempName, errno)
            return false
        }

        var didRename = false
        defer {
            if !didRename {
                _ = Darwin.unlink(tempPath)
            }
        }

        let writeSucceeded: Bool = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else {
                return data.isEmpty
            }
            var totalWritten = 0
            while totalWritten < data.count {
                let remaining = data.count - totalWritten
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), remaining)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    NSLog("BarDeck IconDiskCache write failed for %@: errno=%d", tempName, errno)
                    return false
                }
                totalWritten += written
            }
            return true
        }

        // 确保权限严格为 0o600（不受进程 umask 异常放大影响）
        if writeSucceeded && Darwin.fchmod(fd, mode_t(0o600)) != 0 {
            NSLog("BarDeck IconDiskCache fchmod(0o600) failed for %@: errno=%d", tempName, errno)
        }

        if Darwin.close(fd) != 0 {
            NSLog("BarDeck IconDiskCache close failed for %@: errno=%d", tempName, errno)
            return false
        }

        guard writeSucceeded else {
            return false
        }

        if Darwin.rename(tempPath, destPath) != 0 {
            NSLog("BarDeck IconDiskCache rename failed for %@: errno=%d", destinationURL.lastPathComponent, errno)
            return false
        }

        didRename = true
        return true
    }

    public static func fileName(forItemKey itemKey: String, appearance: IconAppearanceVariant) -> String {
        "\(sha256Hex(itemKey))_\(appearance.rawValue).png"
    }

    private static func compositeKey(itemKey: String, appearance: IconAppearanceVariant) -> String {
        "\(appearance.rawValue)|\(itemKey)"
    }

    private static func parseCompositeKey(_ compositeKey: String) -> (appearance: IconAppearanceVariant, itemKey: String)? {
        guard let barIndex = compositeKey.firstIndex(of: "|") else {
            return nil
        }
        let appearanceRaw = String(compositeKey[..<barIndex])
        guard let appearance = IconAppearanceVariant(rawValue: appearanceRaw) else {
            return nil
        }
        let nextIndex = compositeKey.index(after: barIndex)
        let key = String(compositeKey[nextIndex...])
        guard !key.isEmpty else {
            return nil
        }
        return (appearance, key)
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
