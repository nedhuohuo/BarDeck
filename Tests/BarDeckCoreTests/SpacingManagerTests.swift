import BarDeckCore
import Foundation
import XCTest

/// 纯内存 defaults 桩实现（支持模拟非整型脏键与删除失败），保证单元测试 100% 不触碰宿主系统 defaults
private final class InMemorySpacingDefaultsStore: SpacingDefaultsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failDeleteKeys: Set<String> = []

    func seedRaw(key: String, rawValue: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = rawValue
    }

    func readInt(key: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let raw = storage[key] else { return nil }
        return Int(raw)
    }

    func exists(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage[key] != nil
    }

    func writeInt(key: String, value: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = "\(value)"
        return true
    }

    func delete(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if failDeleteKeys.contains(key) {
            return false
        }
        // 与真实 ProcessSpacingDefaultsStore 语义对齐：存在则删，不存在视为 does not exist 成功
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

    func testCustomNonPresetValuesDetectedAsCustomAndRestorable() throws {
        let store = InMemorySpacingDefaultsStore()
        store.seedRaw(key: SpacingManager.spacingKey, rawValue: "12")
        store.seedRaw(key: SpacingManager.selectionPaddingKey, rawValue: "10")

        let manager = SpacingManager(store: store, osMajorVersionProvider: { 26 })
        XCTAssertEqual(manager.detectCurrentPreset(), .custom)

        // 一键恢复默认应彻底清理自定义键
        try manager.restoreSystemDefault()
        XCTAssertEqual(manager.detectCurrentPreset(), .systemDefault)
        XCTAssertFalse(store.exists(key: SpacingManager.spacingKey))
        XCTAssertFalse(store.exists(key: SpacingManager.selectionPaddingKey))
    }

    func testNonIntegerStaleKeyIsDetectedAsCustomAndDeleteFailureThrows() throws {
        let store = InMemorySpacingDefaultsStore()
        store.seedRaw(key: SpacingManager.spacingKey, rawValue: "not-an-int")

        let manager = SpacingManager(store: store, osMajorVersionProvider: { 26 })
        XCTAssertNil(manager.readCurrentValues().spacing)
        XCTAssertEqual(manager.detectCurrentPreset(), .custom)

        // 若删除命令真实失败，绝不可因 readInt == nil 而误判成功
        store.failDeleteKeys = [SpacingManager.spacingKey]
        XCTAssertThrowsError(try manager.restoreSystemDefault()) { error in
            XCTAssertEqual(error as? SpacingManagerError, .defaultsOperationFailed(key: SpacingManager.spacingKey))
        }

        // 解除故障后正常删除成功
        store.failDeleteKeys = []
        try manager.restoreSystemDefault()
        XCTAssertFalse(store.exists(key: SpacingManager.spacingKey))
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
