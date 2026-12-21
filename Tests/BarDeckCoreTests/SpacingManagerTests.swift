import BarDeckCore
import Foundation
import XCTest

/// 纯内存 defaults 桩实现，保证单元测试 100% 不触碰宿主系统 defaults
private final class InMemorySpacingDefaultsStore: SpacingDefaultsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Int] = [:]

    func readInt(key: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func writeInt(key: String, value: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
        return true
    }

    func delete(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
        return true
    }
}

final class SpacingManagerTests: XCTestCase {
    func testPresetMappingAndCleanRestoreOnMacOS26() throws {
        let store = InMemorySpacingDefaultsStore()
        let manager = SpacingManager(store: store, osMajorVersionProvider: { 26 })

        XCTAssertTrue(manager.isSupported)
        XCTAssertEqual(manager.detectCurrentPreset(), .systemDefault)

        // 紧凑 (8, 6)
        try manager.apply(preset: .compact)
        let compactValues = manager.readCurrentValues()
        XCTAssertEqual(compactValues.spacing, 8)
        XCTAssertEqual(compactValues.selectionPadding, 6)
        XCTAssertEqual(manager.detectCurrentPreset(), .compact)

        // 极紧凑 (6, 4)
        try manager.apply(preset: .ultraCompact)
        let ultraValues = manager.readCurrentValues()
        XCTAssertEqual(ultraValues.spacing, 6)
        XCTAssertEqual(ultraValues.selectionPadding, 4)
        XCTAssertEqual(manager.detectCurrentPreset(), .ultraCompact)

        // 恢复系统默认：干净删除自定义键值
        try manager.restoreSystemDefault()
        let restoredValues = manager.readCurrentValues()
        XCTAssertNil(restoredValues.spacing)
        XCTAssertNil(restoredValues.selectionPadding)
        XCTAssertEqual(manager.detectCurrentPreset(), .systemDefault)
    }

    func testMacOS27MarksSpacingUnsupportedAndRefusesWrites() {
        let store = InMemorySpacingDefaultsStore()
        let manager = SpacingManager(store: store, osMajorVersionProvider: { 27 })

        XCTAssertFalse(manager.isSupported)
        XCTAssertThrowsError(try manager.apply(preset: .compact)) { error in
            XCTAssertEqual(error as? SpacingManagerError, .unsupportedOSVersion(majorVersion: 27))
        }
        XCTAssertNil(store.readInt(key: SpacingManager.spacingKey))
        XCTAssertNil(store.readInt(key: SpacingManager.selectionPaddingKey))
    }
}
