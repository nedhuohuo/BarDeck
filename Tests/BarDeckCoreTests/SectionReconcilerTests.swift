import BarDeckCore
import CoreGraphics
import XCTest

final class SectionReconcilerTests: XCTestCase {
    func testStableItemKeyIgnoresDynamicUnreadBadgeTitles() {
        let firstScan = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 101,
                ownerPID: 500,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.tencent.xinWeChat",
                cgWindowName: "Item-0",
                axTitle: "微信 40",
                axIdentifier: nil,
                appDisplayName: "微信",
                bounds: CGRect(x: 420, y: 0, width: 46, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 102,
                ownerPID: 501,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.alibaba.DingTalkMac",
                cgWindowName: "Item-0",
                axTitle: "钉钉 19",
                axIdentifier: "DingTalk 19",
                appDisplayName: "钉钉",
                bounds: CGRect(x: 480, y: 0, width: 42, height: 24)
            )
        ])

        let secondScan = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 101,
                ownerPID: 500,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.tencent.xinWeChat",
                cgWindowName: "Item-0",
                axTitle: "微信 99+",
                axIdentifier: nil,
                appDisplayName: "微信",
                bounds: CGRect(x: 420, y: 0, width: 48, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 102,
                ownerPID: 501,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.alibaba.DingTalkMac",
                cgWindowName: "Item-0",
                axTitle: "钉钉 27",
                axIdentifier: "DingTalk 27",
                appDisplayName: "钉钉",
                bounds: CGRect(x: 480, y: 0, width: 42, height: 24)
            )
        ])

        XCTAssertEqual(firstScan.count, 2)
        XCTAssertEqual(firstScan[0].itemKey, "com.tencent.xinWeChat::slot::0")
        XCTAssertEqual(secondScan[0].itemKey, firstScan[0].itemKey)
        XCTAssertEqual(firstScan[1].itemKey, "com.alibaba.DingTalkMac::slot::0")
        XCTAssertEqual(secondScan[1].itemKey, firstScan[1].itemKey)
        XCTAssertFalse(firstScan[0].itemKey.contains("40"))
        XCTAssertFalse(firstScan[1].itemKey.contains("19"))
    }

    func testUnattributedBackgroundAgentsReceiveDeterministicFallbackNames() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 210,
                ownerPID: 99,
                ownerName: "ControlCenter",
                bundleIdentifier: nil,
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 310, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 215,
                ownerPID: 99,
                ownerName: "ControlCenter",
                bundleIdentifier: nil,
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 360, y: 0, width: 28, height: 24)
            )
        ])

        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[0].itemKey, "unattributed::wid::210")
        XCTAssertEqual(normalized[0].appName, "后台菜单项 #1")
        XCTAssertTrue(normalized[0].isNameFallback)
        XCTAssertEqual(normalized[1].itemKey, "unattributed::wid::215")
        XCTAssertEqual(normalized[1].appName, "后台菜单项 #2")
        XCTAssertTrue(normalized[1].isNameFallback)
    }

    func testPhysicalBoundaryReconcileAndOfflineMemoryPreservation() {
        let scanned = SectionReconciler.normalize(rawItems: [
            // BarDeck 自身触发图标（将被排除）
            RawScannedMenuBarItem(
                windowID: 900,
                ownerPID: 888,
                ownerName: "BarDeck",
                bundleIdentifier: "com.bardeck.app",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: "BarDeck",
                bounds: CGRect(x: 1100, y: 0, width: 26, height: 24)
            ),
            // 位于触发图标右侧的第三方常驻项
            RawScannedMenuBarItem(
                windowID: 901,
                ownerPID: 201,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.clash.verge",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "main",
                appDisplayName: "Clash Verge",
                bounds: CGRect(x: 1140, y: 0, width: 28, height: 24)
            ),
            // 系统固定项：Clock
            RawScannedMenuBarItem(
                windowID: 902,
                ownerPID: 100,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: "Clock",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 1410, y: 0, width: 88, height: 24)
            ),
            // 位于触发图标左侧（含刘海区）的 2 个收纳项
            RawScannedMenuBarItem(
                windowID: 903,
                ownerPID: 202,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.raycast.macos",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "tray",
                appDisplayName: "Raycast",
                bounds: CGRect(x: 700, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 904,
                ownerPID: 203,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.lowfreq.helper",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "helper",
                appDisplayName: "LowFreq Helper",
                bounds: CGRect(x: 640, y: 0, width: 28, height: 24)
            )
        ])

        let persisted: [MenuBarItemConfig] = [
            MenuBarItemConfig(
                itemKey: "com.lowfreq.helper::id::helper",
                appName: "LowFreq Helper",
                section: .hidden,
                orderIndex: 0
            ),
            // 离线应用的历史二级悬浮栏记忆
            MenuBarItemConfig(
                itemKey: "com.offline.app::slot::0",
                appName: "Offline App",
                section: .secondary,
                orderIndex: 0
            )
        ]

        let reconciled = SectionReconciler.reconcile(
            scanned: scanned,
            persisted: persisted,
            triggerMinX: 1100.0,
            ownWindowIDs: [900]
        )

        XCTAssertEqual(reconciled.visibleItems.map(\.itemKey), [
            "com.clash.verge::id::main",
            "system.cc.Clock"
        ])
        XCTAssertEqual(reconciled.secondaryItems.map(\.itemKey), [
            "com.raycast.macos::id::tray"
        ])
        XCTAssertEqual(reconciled.hiddenItems.map(\.itemKey), [
            "com.lowfreq.helper::id::helper"
        ])

        // 离线项仍完整保留在持久化数组中
        let savedOffline = reconciled.updatedPersistedConfigs.first { $0.itemKey == "com.offline.app::slot::0" }
        XCTAssertNotNil(savedOffline)
        XCTAssertEqual(savedOffline?.section, .secondary)
        XCTAssertEqual(savedOffline?.orderIndex, 0)
    }

    func testLogicalDragReorderAndSystemLockRejection() {
        let initial: [MenuBarItemConfig] = [
            MenuBarItemConfig(
                itemKey: "system.cc.Clock",
                appName: "时钟",
                section: .visible,
                orderIndex: 0,
                isSystemLocked: true
            ),
            MenuBarItemConfig(
                itemKey: "com.app.a::slot::0",
                appName: "App A",
                section: .secondary,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "com.app.b::slot::0",
                appName: "App B",
                section: .secondary,
                orderIndex: 1
            ),
            MenuBarItemConfig(
                itemKey: "com.app.c::slot::0",
                appName: "App C",
                section: .hidden,
                orderIndex: 0
            )
        ]

        // 拒绝拖动系统锁定项
        let lockAttempt = SectionReconciler.moveItem(
            itemKey: "system.cc.Clock",
            to: .hidden,
            at: 0,
            in: initial
        )
        XCTAssertEqual(lockAttempt, .failure(.systemLockedItemImmutable))

        // 拒绝直接拖入物理常驻区
        let visibleAttempt = SectionReconciler.moveItem(
            itemKey: "com.app.a::slot::0",
            to: .visible,
            at: 0,
            in: initial
        )
        XCTAssertEqual(visibleAttempt, .failure(.visibleSectionIsPhysicallyManaged))

        // 合法跨区拖拽：把 App C 从 hidden 拖到 secondary 第 0 位
        let crossZone = SectionReconciler.moveItem(
            itemKey: "com.app.c::slot::0",
            to: .secondary,
            at: 0,
            in: initial
        )
        guard case .success(let afterCross) = crossZone else {
            XCTFail("Expected cross-zone move to succeed")
            return
        }

        let secondaryOrder = afterCross
            .filter { $0.section == .secondary }
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(\.itemKey)
        XCTAssertEqual(secondaryOrder, [
            "com.app.c::slot::0",
            "com.app.a::slot::0",
            "com.app.b::slot::0"
        ])

        // 键盘微调：App B 向左移一位
        let nudged = SectionReconciler.nudgeItem(itemKey: "com.app.b::slot::0", offset: -1, in: afterCross)
        guard case .success(let afterNudge) = nudged else {
            XCTFail("Expected nudge to succeed")
            return
        }
        let nudgedOrder = afterNudge
            .filter { $0.section == .secondary }
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(\.itemKey)
        XCTAssertEqual(nudgedOrder, [
            "com.app.c::slot::0",
            "com.app.b::slot::0",
            "com.app.a::slot::0"
        ])
    }

    func testSystemLockedDetectionCoversAllProtectedModules() {
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: "Clock", ownerName: "ControlCenter", bundleIdentifier: nil))
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: "BentoBox-0", ownerName: "ControlCenter", bundleIdentifier: nil))
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: "Battery", ownerName: "ControlCenter", bundleIdentifier: nil))
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: "WiFi", ownerName: "ControlCenter", bundleIdentifier: nil))
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: "AudioVideoModule", ownerName: "ControlCenter", bundleIdentifier: nil))
        XCTAssertTrue(SectionReconciler.isSystemLockedItem(cgWindowName: nil, ownerName: "Spotlight", bundleIdentifier: "com.apple.Spotlight"))
        XCTAssertFalse(SectionReconciler.isSystemLockedItem(cgWindowName: "Item-0", ownerName: "ControlCenter", bundleIdentifier: "com.tencent.xinWeChat"))
    }
}
