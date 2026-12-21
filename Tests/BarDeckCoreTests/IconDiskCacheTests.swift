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

        let loadedDark = cache.loadAll(for: .dark)
        XCTAssertEqual(loadedDark.count, 1)
        XCTAssertEqual(loadedDark[key]?.image.width, 40)
        XCTAssertEqual(loadedDark[key]?.logicalWidth ?? 0, 20.0, accuracy: 0.01)
    }

    func testPruneRemovesUnretainedEntriesAndOrphanPNGsAndClearAllEmptiesCache() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let cache = IconDiskCache(directoryURL: dir)
        guard let img = makeSolidTestImage(width: 24, height: 24, r: 80, g: 120, b: 200, a: 255) else {
            XCTFail("Failed to synthesize test CGImage")
            return
        }

        let keepKey = "com.alibaba.DingTalkMac::slot::0"
        let dropKey = "com.obsolete.app::slot::0"

        cache.saveBatch(
            [
                keepKey: CachedIconPayload(image: img, logicalWidth: 24.0, logicalHeight: 24.0),
                dropKey: CachedIconPayload(image: img, logicalWidth: 24.0, logicalHeight: 24.0)
            ],
            appearance: .light
        )

        // 额外放入一个不在 index.json 中的孤儿 .png 文件
        let orphanURL = dir.appendingPathComponent("orphan_untracked.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: orphanURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        cache.prune(retainingKeys: [keepKey])

        let remaining = cache.loadAll(for: .light)
        XCTAssertEqual(Array(remaining.keys), [keepKey])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        let droppedURL = dir.appendingPathComponent(IconDiskCache.fileName(forItemKey: dropKey, appearance: .light))
        XCTAssertFalse(FileManager.default.fileExists(atPath: droppedURL.path))

        // clearAll 彻底清空所有文件与索引
        cache.clearAll()
        XCTAssertTrue(cache.loadAll(for: .light).isEmpty)
        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertTrue(contents.isEmpty)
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
