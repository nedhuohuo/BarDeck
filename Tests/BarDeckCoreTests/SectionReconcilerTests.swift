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
        // 第三方应用即便窗口名碰巧与系统模块同名也不得被误锁
        XCTAssertFalse(SectionReconciler.isSystemLockedItem(cgWindowName: "Battery", ownerName: "MyBatteryApp", bundleIdentifier: "com.thirdparty.battery"))
    }

    func testThirdPartyNonGenericWindowNameIsNotHijackedAsControlCenter() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 301,
                ownerPID: 600,
                ownerName: "CustomMenuApp",
                bundleIdentifier: "com.thirdparty.custommenu",
                cgWindowName: "MainStatusWidget",
                axTitle: nil,
                axIdentifier: "mainStatus",
                appDisplayName: "CustomMenuApp",
                bounds: CGRect(x: 500, y: 0, width: 28, height: 24)
            )
        ])

        XCTAssertEqual(normalized.count, 1)
        XCTAssertEqual(normalized[0].itemKey, "com.thirdparty.custommenu::id::mainStatus")
        XCTAssertFalse(normalized[0].itemKey.hasPrefix("system.cc."))
        XCTAssertFalse(normalized[0].isSystemLocked)
    }

    func testVolatileAXIdentifiersWithSpacesDigitsParensOrPlusFallbackToSlot() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 401,
                ownerPID: 700,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.chat.app1",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "WeChat 99+",
                appDisplayName: "Chat1",
                bounds: CGRect(x: 410, y: 0, width: 38, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 402,
                ownerPID: 701,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.chat.app2",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "Messages (3)",
                appDisplayName: "Chat2",
                bounds: CGRect(x: 460, y: 0, width: 38, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 403,
                ownerPID: 702,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.chat.app3",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "Badge42",
                appDisplayName: "Chat3",
                bounds: CGRect(x: 510, y: 0, width: 38, height: 24)
            )
        ])

        XCTAssertEqual(normalized.map(\.itemKey), [
            "com.chat.app1::slot::0",
            "com.chat.app2::slot::0",
            "com.chat.app3::slot::0"
        ])
    }

    func testStraddlingSeparatorUsesMidXAndCrossSectionAppendsToEnd() {
        // triggerMinX = 1000
        // itemA: minX=988, width=30 -> midX=1003 >= 1000 => .visible
        // itemB: minX=980, width=30 -> midX=995  < 1000 => .secondary（曾为 .visible orderIndex=0，应追加至末尾而非插队到首位）
        // itemC: minX=700, width=28 -> .secondary（原 orderIndex=0）
        let scanned = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 501,
                ownerPID: 801,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.test.a",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "a",
                appDisplayName: "App A",
                bounds: CGRect(x: 988, y: 0, width: 30, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 502,
                ownerPID: 802,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.test.b",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "b",
                appDisplayName: "App B",
                bounds: CGRect(x: 980, y: 0, width: 30, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 503,
                ownerPID: 803,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.test.c",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "c",
                appDisplayName: "App C",
                bounds: CGRect(x: 700, y: 0, width: 28, height: 24)
            )
        ])

        let persisted: [MenuBarItemConfig] = [
            MenuBarItemConfig(itemKey: "com.test.b::id::b", appName: "App B", section: .visible, orderIndex: 0),
            MenuBarItemConfig(itemKey: "com.test.c::id::c", appName: "App C", section: .secondary, orderIndex: 0)
        ]

        let reconciled = SectionReconciler.reconcile(
            scanned: scanned,
            persisted: persisted,
            triggerMinX: 1000.0,
            ownWindowIDs: []
        )

        XCTAssertEqual(reconciled.visibleItems.map(\.itemKey), ["com.test.a::id::a"])
        XCTAssertEqual(reconciled.secondaryItems.map(\.itemKey), [
            "com.test.c::id::c",
            "com.test.b::id::b"
        ])

        // 持久化配置中的顺序也应把跨区新来的 App B 排在末尾
        let persistedSecondaryOrder = reconciled.updatedPersistedConfigs
            .filter { $0.section == .secondary }
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(\.itemKey)
        XCTAssertEqual(persistedSecondaryOrder, [
            "com.test.c::id::c",
            "com.test.b::id::b"
        ])
    }

    func testMovingVisibleNonLockedItemViaLogicalMoveIsRejected() {
        let configs: [MenuBarItemConfig] = [
            MenuBarItemConfig(
                itemKey: "com.clash.verge::id::main",
                appName: "Clash Verge",
                section: .visible,
                orderIndex: 0,
                isSystemLocked: false
            )
        ]

        let result = SectionReconciler.moveItem(
            itemKey: "com.clash.verge::id::main",
            to: .secondary,
            at: 0,
            in: configs
        )
        XCTAssertEqual(result, .failure(.visibleSectionIsPhysicallyManaged))
    }

    func testControlCenterProxiedThirdPartyBundleIsNeverHijackedOrLocked() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 601,
                ownerPID: 901,
                ownerName: "Control Center",
                bundleIdentifier: "com.thirdparty.tool",
                cgWindowName: "Item-1",
                axTitle: nil,
                axIdentifier: "mainTray",
                appDisplayName: "ThirdPartyTool",
                bounds: CGRect(x: 420, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 602,
                ownerPID: 902,
                ownerName: "Control Center",
                bundleIdentifier: "com.thirdparty.battery",
                cgWindowName: "Battery",
                axTitle: nil,
                axIdentifier: "batteryStatus",
                appDisplayName: "BatteryHelper",
                bounds: CGRect(x: 460, y: 0, width: 30, height: 24)
            )
        ])

        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[0].itemKey, "com.thirdparty.tool::id::mainTray")
        XCTAssertFalse(normalized[0].itemKey.hasPrefix("system.cc."))
        XCTAssertFalse(normalized[0].isSystemLocked)

        XCTAssertEqual(normalized[1].itemKey, "com.thirdparty.battery::id::batteryStatus")
        XCTAssertFalse(normalized[1].itemKey.hasPrefix("system.cc."))
        XCTAssertFalse(normalized[1].isSystemLocked)
    }

    func testFourLayerSelfFilterAndLegacyDirtyConfigCleanup() {
        let scanned = SectionReconciler.normalize(rawItems: [
            // 1. cgWindowName 含 com.bardeck.
            RawScannedMenuBarItem(
                windowID: 701,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "com.bardeck.statusitem.trigger",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 1100, y: 0, width: 42, height: 33)
            ),
            // 2. 超宽幕布占位窗（>= 1000pt）
            RawScannedMenuBarItem(
                windowID: 702,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: -3916, y: 0, width: 5016, height: 33)
            ),
            // 3. 几何匹配 ownFramesInCG 的未命名自身窗口
            RawScannedMenuBarItem(
                windowID: 703,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 1101, y: 0, width: 41, height: 33)
            ),
            // 4. 正常第三方应用项（必须保留）
            RawScannedMenuBarItem(
                windowID: 704,
                ownerPID: 555,
                ownerName: "Control Center",
                bundleIdentifier: "com.raycast.macos",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: "tray",
                appDisplayName: "Raycast",
                bounds: CGRect(x: 700, y: 0, width: 28, height: 24)
            )
        ])

        let dirtyPersisted: [MenuBarItemConfig] = [
            MenuBarItemConfig(
                itemKey: "system.cc.com.bardeck.app",
                appName: "com.bardeck.app",
                section: .secondary,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "system.cc.com.bardeck.statusitem.trigger",
                appName: "trigger",
                section: .visible,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "system.cc.com.bardeck.statusitem.curtain.1",
                appName: "curtain",
                section: .hidden,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "com.valid.offline::slot::0",
                appName: "Valid Offline App",
                section: .secondary,
                orderIndex: 1
            )
        ]

        let reconciled = SectionReconciler.reconcile(
            scanned: scanned,
            persisted: dirtyPersisted,
            triggerMinX: 1100.0,
            ownWindowIDs: [],
            ownBundleID: "com.bardeck.app",
            ownFramesInCG: [CGRect(x: 1100, y: 0, width: 42, height: 33)],
            ownPID: 9999
        )

        XCTAssertTrue(reconciled.visibleItems.isEmpty)
        XCTAssertEqual(reconciled.secondaryItems.map(\.itemKey), ["com.raycast.macos::id::tray"])
        XCTAssertTrue(reconciled.hiddenItems.isEmpty)

        // 历史脏条目全部被清洗，合法离线记忆仍保留
        let persistedKeys = reconciled.updatedPersistedConfigs.map(\.itemKey)
        XCTAssertFalse(persistedKeys.contains { $0.lowercased().contains("com.bardeck.") })
        XCTAssertTrue(persistedKeys.contains("com.valid.offline::slot::0"))
        XCTAssertTrue(persistedKeys.contains("com.raycast.macos::id::tray"))
    }

    func testExtractThirdPartyBundleIDMatchesSpecAndRejectsControlCenterAndBarDeck() {
        let validBundles = [
            "com.alibaba.DingTalkMac",
            "com.tencent.xinWeChat",
            "com.coolmac.app",
            "com.superlogical.rex",
            "com.google.Chrome",
            "com.stablyai.orca.menu-bar",
            "io.github.clash-verge-rev.clash-verge-rev",
            "com.apple.Passwords.MenuBarExtra",
            "com.apple.TextInputMenuAgent"
        ]
        for candidate in validBundles {
            XCTAssertEqual(
                SectionReconciler.extractThirdPartyBundleID(fromCGWindowName: candidate),
                candidate,
                "Expected \(candidate) to be extracted as third-party bundle ID"
            )
        }

        let rejectedNames: [String?] = [
            nil,
            "",
            "Clock",
            "BentoBox-0",
            "WiFi",
            "Battery",
            "Sound",
            "Item-0",
            "statusitem",
            "com.apple.controlcenter",
            "COM.APPLE.CONTROLCENTER",
            "com.bardeck.app",
            "com.bardeck.statusitem.trigger",
            "com.bardeck.statusitem.curtain.2",
            "com.bad space.app",
            "123.numeric.start",
            "com..emptysegment"
        ]
        for rejected in rejectedNames {
            XCTAssertNil(
                SectionReconciler.extractThirdPartyBundleID(fromCGWindowName: rejected),
                "Expected \(String(describing: rejected)) to be rejected"
            )
        }
    }

    func testControlCenterThirdPartyBundleCGWindowNameNormalizesToSlotAndPreservesAXTitle() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 801,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "com.alibaba.DingTalkMac",
                axTitle: "钉钉 22",
                axIdentifier: nil,
                appDisplayName: "钉钉",
                bounds: CGRect(x: 400, y: 0, width: 42, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 802,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "io.github.clash-verge-rev.clash-verge-rev",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 450, y: 0, width: 32, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 803,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "Clock",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 1400, y: 0, width: 88, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 804,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "BentoBox-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 1350, y: 0, width: 36, height: 24)
            )
        ])

        XCTAssertEqual(normalized.count, 4)

        XCTAssertEqual(normalized[0].itemKey, "com.alibaba.DingTalkMac::slot::0")
        XCTAssertEqual(normalized[0].bundleIdentifier, "com.alibaba.DingTalkMac")
        XCTAssertEqual(normalized[0].axTitle, "钉钉 22")
        XCTAssertFalse(normalized[0].isSystemLocked)

        XCTAssertEqual(normalized[1].itemKey, "io.github.clash-verge-rev.clash-verge-rev::slot::0")
        XCTAssertEqual(normalized[1].bundleIdentifier, "io.github.clash-verge-rev.clash-verge-rev")
        XCTAssertFalse(normalized[1].isSystemLocked)

        // Control Center 原生模块仍为 system.cc.* 且系统锁定
        XCTAssertEqual(normalized[2].itemKey, "system.cc.BentoBox-0")
        XCTAssertTrue(normalized[2].isSystemLocked)
        XCTAssertEqual(normalized[3].itemKey, "system.cc.Clock")
        XCTAssertTrue(normalized[3].isSystemLocked)
    }

    func testReconcileMigratesAndDeduplicatesLegacySystemCCBundleKeys() {
        let scanned = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 810,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "com.alibaba.DingTalkMac",
                axTitle: "22",
                axIdentifier: nil,
                appDisplayName: "钉钉",
                bounds: CGRect(x: 400, y: 0, width: 42, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 811,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "com.tencent.xinWeChat",
                axTitle: "44",
                axIdentifier: nil,
                appDisplayName: "微信",
                bounds: CGRect(x: 460, y: 0, width: 46, height: 24)
            )
        ])

        let legacyPersisted: [MenuBarItemConfig] = [
            // 目标不存在：应迁移为 com.alibaba.DingTalkMac::slot::0 并保留 .hidden 分区
            MenuBarItemConfig(
                itemKey: "system.cc.com.alibaba.DingTalkMac",
                appName: "com.alibaba.DingTalkMac",
                section: .hidden,
                orderIndex: 0
            ),
            // 目标已存在：应直接丢弃旧的 system.cc.com.tencent.xinWeChat，保留新条目的 .secondary
            MenuBarItemConfig(
                itemKey: "system.cc.com.tencent.xinWeChat",
                appName: "com.tencent.xinWeChat",
                section: .hidden,
                orderIndex: 1
            ),
            MenuBarItemConfig(
                itemKey: "com.tencent.xinWeChat::slot::0",
                appName: "微信",
                section: .secondary,
                orderIndex: 0
            )
        ]

        let reconciled = SectionReconciler.reconcile(
            scanned: scanned,
            persisted: legacyPersisted,
            triggerMinX: 1100.0,
            ownWindowIDs: []
        )

        XCTAssertEqual(reconciled.hiddenItems.map(\.itemKey), ["com.alibaba.DingTalkMac::slot::0"])
        XCTAssertEqual(reconciled.secondaryItems.map(\.itemKey), ["com.tencent.xinWeChat::slot::0"])

        let savedKeys = reconciled.updatedPersistedConfigs.map(\.itemKey)
        XCTAssertFalse(savedKeys.contains("system.cc.com.alibaba.DingTalkMac"))
        XCTAssertFalse(savedKeys.contains("system.cc.com.tencent.xinWeChat"))
        XCTAssertEqual(savedKeys.filter { $0 == "com.tencent.xinWeChat::slot::0" }.count, 1)
    }

    func testEphemeralUnattributedWidKeysNeverPersistAndStaleEntriesAreCleaned() {
        let scanned = SectionReconciler.normalize(rawItems: [
            // 在线的临时未归属后台项：当次会话展示，但绝不写入持久化配置
            RawScannedMenuBarItem(
                windowID: 910,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 420, y: 0, width: 28, height: 24)
            ),
            // 在线的正常已归属第三方应用
            RawScannedMenuBarItem(
                windowID: 911,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.tencent.xinWeChat",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: "微信",
                bounds: CGRect(x: 470, y: 0, width: 42, height: 24)
            )
        ])

        let persisted: [MenuBarItemConfig] = [
            // 历史残留的离线 unattributed::wid::* 必须被清除
            MenuBarItemConfig(
                itemKey: "unattributed::wid::500",
                appName: "后台菜单项 #1",
                isNameFallback: true,
                section: .secondary,
                orderIndex: 0
            ),
            MenuBarItemConfig(
                itemKey: "unattributed::wid::501",
                appName: "后台菜单项 #2",
                isNameFallback: true,
                section: .hidden,
                orderIndex: 0
            ),
            // 正常的离线第三方 App 记忆必须完整保留
            MenuBarItemConfig(
                itemKey: "com.offline.keepme::slot::0",
                appName: "Offline KeepMe",
                section: .hidden,
                orderIndex: 0
            )
        ]

        let reconciled = SectionReconciler.reconcile(
            scanned: scanned,
            persisted: persisted,
            triggerMinX: 1100.0,
            ownWindowIDs: []
        )

        // 当次会话内存结果仍正常包含在线的未归属项，且离线历史 wid 已被清洗
        XCTAssertTrue(reconciled.secondaryItems.contains { $0.itemKey == "unattributed::wid::910" })
        XCTAssertTrue(reconciled.secondaryItems.contains { $0.itemKey == "com.tencent.xinWeChat::slot::0" })

        let sessionKeys = reconciled.updatedPersistedConfigs.map(\.itemKey)
        XCTAssertTrue(sessionKeys.contains("unattributed::wid::910"))
        XCTAssertFalse(sessionKeys.contains("unattributed::wid::500"))
        XCTAssertFalse(sessionKeys.contains("unattributed::wid::501"))

        // 当次会话内可将在线 unattributed::wid::910 正常拖入 .hidden
        let moveResult = SectionReconciler.moveItem(
            itemKey: "unattributed::wid::910",
            to: .hidden,
            at: 0,
            in: reconciled.updatedPersistedConfigs
        )
        guard case .success(let afterSessionMove) = moveResult else {
            XCTFail("Expected online ephemeral item moveItem to .hidden to succeed during session")
            return
        }
        XCTAssertEqual(
            afterSessionMove.first(where: { $0.itemKey == "unattributed::wid::910" })?.section,
            .hidden
        )

        // 落盘过滤函数必须剔除全部 unattributed::wid::*，同时完整保留第三方已归属 App 的在线与离线记忆
        let diskConfigs = SectionReconciler.configsForDiskPersistence(afterSessionMove)
        let diskKeys = diskConfigs.map(\.itemKey)
        XCTAssertFalse(diskKeys.contains { SectionReconciler.isEphemeralUnattributedKey($0) })
        XCTAssertTrue(diskKeys.contains("com.tencent.xinWeChat::slot::0"))
        XCTAssertTrue(diskKeys.contains("com.offline.keepme::slot::0"))
    }

    func testFriendlyChineseNamesForSystemAgentBundles() {
        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 950,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: "com.apple.TextInputMenuAgent",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: nil,
                bounds: CGRect(x: 410, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 951,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.Passwords.MenuBarExtra",
                cgWindowName: "Item-0",
                axTitle: nil,
                axIdentifier: nil,
                appDisplayName: "Passwords",
                bounds: CGRect(x: 450, y: 0, width: 28, height: 24)
            )
        ])

        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[0].bundleIdentifier, "com.apple.TextInputMenuAgent")
        XCTAssertEqual(normalized[0].appName, "输入法")
        XCTAssertEqual(normalized[0].itemKey, "com.apple.TextInputMenuAgent::slot::0")
        XCTAssertFalse(normalized[0].isSystemLocked)

        XCTAssertEqual(normalized[1].bundleIdentifier, "com.apple.Passwords.MenuBarExtra")
        XCTAssertEqual(normalized[1].appName, "密码")
        XCTAssertEqual(normalized[1].itemKey, "com.apple.Passwords.MenuBarExtra::slot::0")
        XCTAssertFalse(normalized[1].isSystemLocked)
    }

    func testControlCenterSystemItemsRecognizedAndLockedViaAXWithoutCGWindowName() {
        // 免屏幕录制权限场景下，CGWindowList 返回的 cgWindowName 为 nil，须仅凭 AX axIdentifier/axDescription 识别与锁定
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: "com.apple.menuextra.clock",
                axDescription: nil
            )
        )
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "ControlCenter",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: nil,
                axDescription: "控制中心"
            )
        )
        // 无 bundleIdentifier（nil）时绝不凭 AX 属性误判或劫持（防非 .app 第三方裸进程被误锁）
        XCTAssertFalse(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "ControlCenter",
                bundleIdentifier: nil,
                axIdentifier: "com.apple.menuextra.clock",
                axDescription: "时钟"
            )
        )
        // 即使在 com.apple.controlcenter 下，NowPlaying 等含 Clock/Battery/Siri 子串的描述或未命中 axIdentifier 也不得被误锁
        XCTAssertFalse(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: "com.apple.menuextra.nowplaying",
                axDescription: "Clock Song - Battery Remix (Siri)"
            )
        )
        XCTAssertFalse(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: nil,
                axDescription: "正在播放 Clock 歌曲"
            )
        )
        // 带逗号/冒号状态后缀的系统描述（如 "电池，92%" / "Wi-Fi, MyClockHotspot"）仍按首段主标签精准识别
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: nil,
                axDescription: "Wi-Fi，MyClockHotspot"
            )
        )
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: nil,
                axDescription: "电池，92%"
            )
        )
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: "com.apple.menuextra.wifi",
                axDescription: "Wi-Fi"
            )
        )
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: nil,
                axDescription: "电池"
            )
        )
        XCTAssertTrue(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                axIdentifier: "AudioVideoModule",
                axDescription: nil
            )
        )
        // 第三方应用即便 axDescription 含 Battery/Clock 也不得被误锁
        XCTAssertFalse(
            SectionReconciler.isSystemLockedItem(
                cgWindowName: nil,
                ownerName: "Control Center",
                bundleIdentifier: "com.thirdparty.battery",
                axIdentifier: "BatteryWidget",
                axDescription: "电池"
            )
        )

        let normalized = SectionReconciler.normalize(rawItems: [
            RawScannedMenuBarItem(
                windowID: 960,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: "com.apple.menuextra.clock",
                axDescription: "时钟",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 900, y: 0, width: 80, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 961,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: "BentoBox",
                axDescription: "控制中心",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 990, y: 0, width: 32, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 962,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                axDescription: "无线局域网",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 1030, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 963,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                axDescription: "声音",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 700, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 964,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: nil,
                axDescription: "专注模式",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 740, y: 0, width: 28, height: 24)
            ),
            RawScannedMenuBarItem(
                windowID: 965,
                ownerPID: 400,
                ownerName: "Control Center",
                bundleIdentifier: "com.thirdparty.battery",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: "main",
                axDescription: "电池",
                appDisplayName: "BatteryBuddy",
                bounds: CGRect(x: 650, y: 0, width: 28, height: 24)
            ),
            // 非 .app 裸进程（bundleIdentifier == nil）即便 axDescription 含 Clock 也不得被误锁或归入 system.cc.*
            RawScannedMenuBarItem(
                windowID: 966,
                ownerPID: 401,
                ownerName: "Control Center",
                bundleIdentifier: nil,
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: "Clock",
                axDescription: "时钟",
                appDisplayName: nil,
                bounds: CGRect(x: 610, y: 0, width: 28, height: 24)
            ),
            // com.apple.controlcenter 下的 NowPlaying 含 Clock 子串描述也不得被误锁为系统时钟
            RawScannedMenuBarItem(
                windowID: 967,
                ownerPID: 100,
                ownerName: "Control Center",
                bundleIdentifier: "com.apple.controlcenter",
                cgWindowName: nil,
                axTitle: nil,
                axIdentifier: "com.apple.menuextra.nowplaying",
                axDescription: "Clock Song",
                appDisplayName: "控制中心",
                bounds: CGRect(x: 570, y: 0, width: 28, height: 24)
            )
        ])

        let byWindowID = Dictionary(uniqueKeysWithValues: normalized.map { ($0.windowID, $0) })

        XCTAssertEqual(byWindowID[960]?.itemKey, "system.cc.Clock")
        XCTAssertEqual(byWindowID[960]?.appName, "时钟")
        XCTAssertEqual(byWindowID[960]?.isSystemLocked, true)

        XCTAssertEqual(byWindowID[961]?.itemKey, "system.cc.BentoBox-0")
        XCTAssertEqual(byWindowID[961]?.appName, "控制中心")
        XCTAssertEqual(byWindowID[961]?.isSystemLocked, true)

        XCTAssertEqual(byWindowID[962]?.itemKey, "system.cc.WiFi")
        XCTAssertEqual(byWindowID[962]?.appName, "Wi-Fi")
        XCTAssertEqual(byWindowID[962]?.isSystemLocked, true)

        XCTAssertEqual(byWindowID[963]?.itemKey, "system.cc.Sound")
        XCTAssertEqual(byWindowID[963]?.appName, "声音")
        XCTAssertEqual(byWindowID[963]?.isSystemLocked, false)

        XCTAssertEqual(byWindowID[964]?.itemKey, "system.cc.FocusModes")
        XCTAssertEqual(byWindowID[964]?.appName, "专注模式")
        XCTAssertEqual(byWindowID[964]?.isSystemLocked, false)

        XCTAssertEqual(byWindowID[965]?.itemKey, "com.thirdparty.battery::id::main")
        XCTAssertEqual(byWindowID[965]?.appName, "BatteryBuddy")
        XCTAssertEqual(byWindowID[965]?.isSystemLocked, false)

        XCTAssertEqual(byWindowID[966]?.itemKey, "unattributed::wid::966")
        XCTAssertEqual(byWindowID[966]?.isSystemLocked, false)

        XCTAssertEqual(byWindowID[967]?.itemKey, "com.apple.controlcenter::id::com.apple.menuextra.nowplaying")
        XCTAssertEqual(byWindowID[967]?.isSystemLocked, false)

        // 对账时即使 Clock/BentoBox/WiFi 坐标位于 triggerMinX (1100) 左侧，也必须被强制锁定在 visibleItems
        let reconciled = SectionReconciler.reconcile(
            scanned: normalized,
            persisted: [],
            triggerMinX: 1100.0,
            ownWindowIDs: []
        )
        XCTAssertEqual(
            reconciled.visibleItems.map(\.itemKey),
            ["system.cc.Clock", "system.cc.BentoBox-0", "system.cc.WiFi"]
        )
        XCTAssertEqual(
            reconciled.secondaryItems.map(\.itemKey),
            [
                "com.apple.controlcenter::id::com.apple.menuextra.nowplaying",
                "unattributed::wid::966",
                "com.thirdparty.battery::id::main",
                "system.cc.Sound",
                "system.cc.FocusModes"
            ]
        )
    }
}
