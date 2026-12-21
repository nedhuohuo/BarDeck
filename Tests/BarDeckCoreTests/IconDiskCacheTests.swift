import BarDeckCore
import CoreGraphics
import Foundation
import XCTest

final class IconDiskCacheTests: XCTestCase {
    private var tempDirectory: URL?

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bardeck-icon-cache-tests-\(UUID().uuidString)", isDirectory: true)
        tempDirectory = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func testSaveAndLoadLightDarkSlotsWithSecurePermissions() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let cache = IconDiskCache(directoryURL: dir)
        guard let lightImg = makeSolidTestImage(width: 36, height: 24, r: 20, g: 20, b: 20, a: 255),
              let darkImg = makeSolidTestImage(width: 40, height: 24, r: 240, g: 240, b: 240, a: 255) else {
            XCTFail("Failed to synthesize test CGImage")
            return
        }

        let key = "com.tencent.xinWeChat::slot::0"
        cache.saveBatch(
            [key: CachedIconPayload(image: lightImg, logicalWidth: 18.0, logicalHeight: 12.0)],
            appearance: .light
        )
        cache.saveBatch(
            [key: CachedIconPayload(image: darkImg, logicalWidth: 20.0, logicalHeight: 12.0)],
            appearance: .dark
        )

        // 验证目录权限 0o700 与文件权限 0o600
        let fm = FileManager.default
        let dirAttrs = try fm.attributesOfItem(atPath: dir.path)
        let dirPerm = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirPerm, 0o700)

        let indexAttrs = try fm.attributesOfItem(atPath: cache.indexFileURL.path)
        let indexPerm = (indexAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(indexPerm, 0o600)

        let lightFileURL = dir.appendingPathComponent(IconDiskCache.fileName(forItemKey: key, appearance: .light))
        let lightAttrs = try fm.attributesOfItem(atPath: lightFileURL.path)
        let lightPerm = (lightAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(lightPerm, 0o600)

        // 验证浅色与深色分槽互不串槽且分辨率/逻辑宽高完整还原
        let loadedLight = cache.loadAll(for: .light)
        XCTAssertEqual(loadedLight.count, 1)
        XCTAssertEqual(loadedLight[key]?.image.width, 36)
        XCTAssertEqual(loadedLight[key]?.logicalWidth ?? 0, 18.0, accuracy: 0.01)
        XCTAssertEqual(loadedLight[key]?.logicalHeight ?? 0, 12.0, accuracy: 0.01)

        let loadedDark = cache.loadAll(for: .dark)
        XCTAssertEqual(loadedDark.count, 1)
        XCTAssertEqual(loadedDark[key]?.image.width, 40)
        XCTAssertEqual(loadedDark[key]?.logicalWidth ?? 0, 20.0, accuracy: 0.01)
        XCTAssertEqual(loadedDark[key]?.logicalHeight ?? 0, 12.0, accuracy: 0.01)

        // 覆盖写同一 key 后，权限仍严格保持 0o600
        cache.saveBatch(
            [key: CachedIconPayload(image: darkImg, logicalWidth: 22.0, logicalHeight: 14.0)],
            appearance: .light
        )
        let overwrittenAttrs = try fm.attributesOfItem(atPath: lightFileURL.path)
        XCTAssertEqual((overwrittenAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let reloadedLight = cache.loadAll(for: .light)
        XCTAssertEqual(reloadedLight[key]?.logicalWidth ?? 0, 22.0, accuracy: 0.01)
        XCTAssertEqual(reloadedLight[key]?.logicalHeight ?? 0, 14.0, accuracy: 0.01)
    }

    func testPruneDualThemesRemovesUnretainedAndOrphansAndClearAllEmptiesCache() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let cache = IconDiskCache(directoryURL: dir)
        guard let lightImg = makeSolidTestImage(width: 24, height: 24, r: 80, g: 120, b: 200, a: 255),
              let darkImg = makeSolidTestImage(width: 28, height: 24, r: 220, g: 220, b: 220, a: 255) else {
            XCTFail("Failed to synthesize test CGImage")
            return
        }

        let keepKey = "com.alibaba.DingTalkMac::slot::0"
        let dropKey = "com.obsolete.app::slot::0"

        cache.saveBatch(
            [
                keepKey: CachedIconPayload(image: lightImg, logicalWidth: 24.0, logicalHeight: 24.0),
                dropKey: CachedIconPayload(image: lightImg, logicalWidth: 24.0, logicalHeight: 24.0)
            ],
            appearance: .light
        )
        cache.saveBatch(
            [
                keepKey: CachedIconPayload(image: darkImg, logicalWidth: 28.0, logicalHeight: 24.0),
                dropKey: CachedIconPayload(image: darkImg, logicalWidth: 28.0, logicalHeight: 24.0)
            ],
            appearance: .dark
        )

        // 额外放入一个不在 index.json 中的孤儿 .png 文件
        let orphanURL = dir.appendingPathComponent("orphan_untracked.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: orphanURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        cache.prune(retainingKeys: [keepKey])

        // 双主题下保留项均完整留存，未保留项在双主题下均被清理
        let remainingLight = cache.loadAll(for: .light)
        let remainingDark = cache.loadAll(for: .dark)
        XCTAssertEqual(Array(remainingLight.keys), [keepKey])
        XCTAssertEqual(Array(remainingDark.keys), [keepKey])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(IconDiskCache.fileName(forItemKey: dropKey, appearance: .light)).path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(IconDiskCache.fileName(forItemKey: dropKey, appearance: .dark)).path
            )
        )

        // clearAll 彻底清空所有文件与索引
        cache.clearAll()
        XCTAssertTrue(cache.loadAll(for: .light).isEmpty)
        XCTAssertTrue(cache.loadAll(for: .dark).isEmpty)
        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(contents.isEmpty)
    }

    func testTamperedPathTraversalEntryIsRejectedAndNeverDeletesExternalFile() throws {
        guard let rootDir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let cacheDir = rootDir.appendingPathComponent("icon-cache", isDirectory: true)
        let externalFile = rootDir.appendingPathComponent("escape.png", isDirectory: false)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try Data("external-secret-do-not-delete".utf8).write(to: externalFile)

        let cache = IconDiskCache(directoryURL: cacheDir)
        let tamperedIndex: [String: CachedIconEntry] = [
            "light|com.evil.app::slot::0": CachedIconEntry(
                fileName: "../escape.png",
                logicalWidth: 24.0,
                logicalHeight: 24.0,
                updatedAt: 1.0
            )
        ]
        let rawIndex = try JSONEncoder().encode(tamperedIndex)
        try rawIndex.write(to: cache.indexFileURL)

        // loadAll 拒绝越界路径
        XCTAssertTrue(cache.loadAll(for: .light).isEmpty)
        // prune 拒绝按篡改 fileName 删除父目录外部文件，并重写干净索引
        cache.prune(retainingKeys: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalFile.path))
        let intactContent = try String(contentsOf: externalFile, encoding: .utf8)
        XCTAssertEqual(intactContent, "external-secret-do-not-delete")
    }

    private func makeSolidTestImage(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8
    ) -> CGImage? {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for idx in 0..<(width * height) {
            let base = idx * 4
            buffer[base] = r
            buffer[base + 1] = g
            buffer[base + 2] = b
            buffer[base + 3] = a
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return buffer.withUnsafeMutableBytes { rawBuffer -> CGImage? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }
            return ctx.makeImage()
        }
    }
}
