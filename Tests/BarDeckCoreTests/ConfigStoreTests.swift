import BarDeckCore
import Foundation
import XCTest

final class ConfigStoreTests: XCTestCase {
    private var tempDirectory: URL?

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bardeck-config-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectory = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func testDefaultPreferencesMatchPRDDefaults() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let store = ConfigStore(fileURL: dir.appendingPathComponent("config.json"))
        let loaded = try store.load()

        XCTAssertEqual(loaded.schemaVersion, BarDeckConfigDocument.currentSchemaVersion)
        XCTAssertFalse(loaded.preferences.launchAtLogin)
        XCTAssertFalse(loaded.preferences.hoverToExpand)
        XCTAssertNil(loaded.preferences.toggleHotkey)
        XCTAssertEqual(loaded.preferences.spacingPreset, .systemDefault)
        XCTAssertEqual(loaded.preferences.triggerIconStyle, .chevron)
        XCTAssertFalse(loaded.preferences.autoHideNoticeDismissed)
        XCTAssertEqual(loaded.preferences.lastSelectedTab, .grouping)
        XCTAssertTrue(loaded.items.isEmpty)
    }

    func testAtomicSaveLoadAndResetAll() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let configURL = dir.appendingPathComponent("nested/config.json")
        let store = ConfigStore(fileURL: configURL)

        let hotkey = HotkeyCombo(
            keyCode: 11, // B
            carbonModifiers: HotkeyCombo.controlMask | HotkeyCombo.optionMask
        )
        XCTAssertEqual(hotkey.displayString, "⌃⌥B")
        XCTAssertTrue(hotkey.isValidGlobalShortcut)

        var doc = BarDeckConfigDocument()
        doc.preferences.toggleHotkey = hotkey
        doc.preferences.hoverToExpand = true
        doc.preferences.spacingPreset = .compact
        doc.preferences.triggerIconStyle = .grid
        doc.preferences.lastSelectedTab = .general
        doc.items = [
            MenuBarItemConfig(
                itemKey: "com.tencent.xinWeChat::slot::0",
                appName: "微信",
                section: .secondary,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "unattributed::wid::77",
                appName: "后台菜单项 #1",
                isNameFallback: true,
                section: .hidden,
                orderIndex: 0
            )
        ]

        try store.save(doc)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))

        let reloaded = try store.load()
        XCTAssertEqual(reloaded, doc)

        let afterReset = try store.resetAll()
        XCTAssertEqual(afterReset, .default)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))
    }

    func testOverwriteExistingConfigUsesReplaceItemAtCleanly() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let configURL = dir.appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: configURL)

        var first = BarDeckConfigDocument()
        first.preferences.triggerIconStyle = .dots
        try store.save(first)

        var second = first
        second.preferences.triggerIconStyle = .grid
        second.preferences.hoverToExpand = true
        try store.save(second)

        let loaded = try store.load()
        XCTAssertEqual(loaded, second)
    }

    func testCorruptedJSONIsBackedUpBeforeFallingBackToDefault() throws {
        guard let dir = tempDirectory else {
            XCTFail("Temp directory unavailable")
            return
        }
        let configURL = dir.appendingPathComponent("config.json")
        let badPayload = "{ not valid json"
        try Data(badPayload.utf8).write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        let outcome = store.loadOrBackupCorrupted()

        XCTAssertEqual(outcome.document, .default)
        XCTAssertEqual(outcome.corruptedBackupURL, store.corruptedBackupURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.corruptedBackupURL.path))

        let backedUpText = try String(contentsOf: store.corruptedBackupURL, encoding: .utf8)
        XCTAssertEqual(backedUpText, badPayload)
    }

    func testOperationalModeStateMachine() {
        let blocked1 = PermissionSnapshot(accessibilityTrusted: false, screenRecordingGranted: false)
        XCTAssertEqual(blocked1.operationalMode, .blockedOnboarding)

        let blocked2 = PermissionSnapshot(accessibilityTrusted: false, screenRecordingGranted: true)
        XCTAssertEqual(blocked2.operationalMode, .blockedOnboarding)

        let degraded = PermissionSnapshot(accessibilityTrusted: true, screenRecordingGranted: false)
        XCTAssertEqual(degraded.operationalMode, .degradedInPlace)

        let full = PermissionSnapshot(accessibilityTrusted: true, screenRecordingGranted: true)
        XCTAssertEqual(full.operationalMode, .full)
    }
}
