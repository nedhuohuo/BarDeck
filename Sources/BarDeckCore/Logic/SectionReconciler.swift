import CoreGraphics
import Foundation

/// 逻辑分组变更错误（设置页据此拦截非法拖放并给出明确引导）
public enum SectionMutationError: Error, Equatable, Sendable {
    /// 试图将图标直接拖入物理同步的「常驻可见区」
    case visibleSectionIsPhysicallyManaged
    /// 试图移动受系统保护的固定项（时钟、控制中心、隐私胶囊等）
    case systemLockedItemImmutable
    /// 目标项不存在于当前配置中
    case itemNotFound
}

/// 单次对账结果：分别输出当前在线三区视图数据与更新后的全量持久化配置（含离线记忆）
public struct ReconciledSections: Equatable, Sendable {
    public let visibleItems: [ScannedMenuBarItem]
    public let secondaryItems: [ScannedMenuBarItem]
    public let hiddenItems: [ScannedMenuBarItem]
    public let updatedPersistedConfigs: [MenuBarItemConfig]

    public init(
        visibleItems: [ScannedMenuBarItem],
        secondaryItems: [ScannedMenuBarItem],
        hiddenItems: [ScannedMenuBarItem],
        updatedPersistedConfigs: [MenuBarItemConfig]
    ) {
        self.visibleItems = visibleItems
        self.secondaryItems = secondaryItems
        self.hiddenItems = hiddenItems
        self.updatedPersistedConfigs = updatedPersistedConfigs
    }
}

/// 菜单栏三区唯一真相源（SSOT）对账器与纯逻辑分组引擎
public enum SectionReconciler {
    /// 物理分隔边界容差（单位 pt）
    public static let boundaryTolerance: Double = 2.0

    /// 唯一真相源：从 Control Center 代理窗口的 `cgWindowName` 提取第三方应用 Bundle ID。
    /// 规则：trim 后非空、含至少一个 `.`、仅由 `[A-Za-z0-9._-]` 构成、按 `.` 切分不少于 2 段且每段非空、首段以 ASCII 字母开头，
    /// 并严格排除 `com.apple.controlcenter`、`ownBundleID` 及任何 `com.bardeck.*`。
    public static func extractThirdPartyBundleID(
        fromCGWindowName cgWindowName: String?,
        ownBundleID: String = "com.bardeck.app"
    ) -> String? {
        guard let raw = cgWindowName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.contains(".") else {
            return nil
        }

        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isDigit = (v >= 48 && v <= 57)
            let isAllowedPunct = (v == 46 || v == 95 || v == 45) // '.' '_' '-'
            if !(isLetter || isDigit || isAllowedPunct) {
                return nil
            }
        }

        let segments = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else {
            return nil
        }
        for segment in segments where segment.isEmpty {
            return nil
        }

        guard let firstScalar = segments[0].unicodeScalars.first else {
            return nil
        }
        let firstVal = firstScalar.value
        let startsWithASCIILetter = (firstVal >= 65 && firstVal <= 90) || (firstVal >= 97 && firstVal <= 122)
        guard startsWithASCIILetter else {
            return nil
        }

        let lower = raw.lowercased()
        if lower == controlCenterBundleIdentifier || lower.contains("com.bardeck.") {
            return nil
        }
        let lowerOwn = ownBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerOwn.isEmpty && lower == lowerOwn {
            return nil
        }
        return raw
    }

    private static func isGenericWindowName(_ trimmedName: String) -> Bool {
        let lower = trimmedName.lowercased()
        if lower == "statusitem" {
            return true
        }
        if lower.hasPrefix("item-") {
            let suffix = lower.dropFirst(5)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
        return false
    }

    /// 严格判定是否属于真正的系统 Control Center 原生模块：
    /// 必须满足 `bundleIdentifier == nil || bundleIdentifier == "com.apple.controlcenter"`，
    /// 防止 Control Center 代理托管的第三方应用（带有第三方 bundleID）被误归为 `system.cc.*` 或误锁。
    private static func isControlCenterOwned(ownerName: String, bundleIdentifier: String?) -> Bool {
        let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasThirdPartyBundle = trimmedBundle.map { !$0.isEmpty && $0 != controlCenterBundleIdentifier } ?? false
        if hasThirdPartyBundle {
            return false
        }
        return controlCenterOwnerNames.contains(ownerName) || trimmedBundle == controlCenterBundleIdentifier
    }

    /// 仅当明确携带 `com.apple.controlcenter` Bundle ID 时，才允许免屏录下凭 AX 属性识别系统模块（防止误伤 `bundleIdentifier == nil` 的第三方裸进程）
    private static func isExplicitControlCenterBundle(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == controlCenterBundleIdentifier
    }

    private static let lockedExactWindowNames: Set<String> = [
        "Clock",
        "ControlCenter",
        "Siri",
        "Spotlight",
        "AudioVideoModule",
        "PrivacyIndicator",
        "SystemStatus",
        "ScreenCapture",
        "Battery",
        "WiFi"
    ]

    private static let lockedBundleIdentifiers: Set<String> = [
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.WindowServer"
    ]

    private static let controlCenterOwnerNames: Set<String> = [
        "Control Center",
        "ControlCenter"
    ]

    private static let controlCenterBundleIdentifier = "com.apple.controlcenter"

    private static let controlCenterDisplayNames: [String: String] = [
        "Clock": "时钟",
        "BentoBox-0": "控制中心",
        "ControlCenter": "控制中心",
        "WiFi": "Wi-Fi",
        "Battery": "电池",
        "Sound": "声音",
        "FocusModes": "专注模式",
        "Siri": "Siri",
        "Spotlight": "聚焦搜索",
        "AudioVideoModule": "隐私指示器",
        "PrivacyIndicator": "隐私指示器",
        "ScreenCapture": "屏幕录制指示器",
        "SystemStatus": "系统状态"
    ]

    /// 常见系统后台代理状态栏项的友好中文名称映射
    public static let friendlyBundleDisplayNames: [String: String] = [
        "com.apple.TextInputMenuAgent": "输入法",
        "com.apple.Passwords.MenuBarExtra": "密码"
    ]

    public static func friendlyDisplayName(forBundleID bundleID: String) -> String? {
        friendlyBundleDisplayNames[bundleID]
    }

    /// 判断是否为受 macOS 保护、不可移入二级菜单或彻底隐藏的系统固定项（AC-06；免屏录时支持按 Control Center AX 属性识别）
    public static func isSystemLockedItem(
        cgWindowName: String?,
        ownerName: String,
        bundleIdentifier: String?,
        axIdentifier: String? = nil,
        axDescription: String? = nil
    ) -> Bool {
        if let bundleID = bundleIdentifier, lockedBundleIdentifiers.contains(bundleID) {
            return true
        }
        let isCCOwned = isControlCenterOwned(ownerName: ownerName, bundleIdentifier: bundleIdentifier)
        if isCCOwned {
            if let rawName = cgWindowName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
                if lockedExactWindowNames.contains(rawName) || rawName.hasPrefix("BentoBox") {
                    return true
                }
            }
        }
        if isExplicitControlCenterBundle(bundleIdentifier),
           let axModule = resolveControlCenterModuleFromAX(
               axIdentifier: axIdentifier,
               axDescription: axDescription
           ), axModule.isLocked {
            return true
        }
        if ownerName == "WindowServer" || ownerName == "Spotlight" || ownerName == "Siri" {
            return true
        }
        return false
    }

    /// 免屏幕录制权限场景下，仅针对 `com.apple.controlcenter` 项依据 AX 属性严格识别原生系统模块：
    /// - 优先单独对 `axIdentifier` 按精确/段边界匹配；存在 `axIdentifier` 但未命中时绝不落回 `axDescription`
    /// - 仅当 `axIdentifier` 为空时，对 `axDescription` 首段（精确或 `,`/`，`/`:`/`：` 前前缀）做精确词匹配，杜绝子串误锁
    private static func resolveControlCenterModuleFromAX(
        axIdentifier: String?,
        axDescription: String?
    ) -> (moduleKey: String, displayName: String, isLocked: Bool)? {
        let trimmedID = axIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedID.isEmpty {
            let lowerID = trimmedID.lowercased()
            let segments = Set(
                lowerID.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" }).map(String.init)
            )

            if lowerID == "clock" || segments.contains("clock") {
                return ("Clock", "时钟", true)
            }
            if lowerID == "bentobox" || lowerID.hasPrefix("bentobox-")
                || segments.contains("bentobox") || segments.contains("controlcenter") {
                return ("BentoBox-0", "控制中心", true)
            }
            if segments.contains("wifi") || segments.contains("airport") {
                return ("WiFi", "Wi-Fi", true)
            }
            if segments.contains("battery") {
                return ("Battery", "电池", true)
            }
            if segments.contains("siri") {
                return ("Siri", "Siri", true)
            }
            if segments.contains("spotlight") {
                return ("Spotlight", "聚焦搜索", true)
            }
            if segments.contains("audiovideomodule") || segments.contains("audiovideo")
                || segments.contains("privacyindicator") {
                return ("PrivacyIndicator", "隐私指示器", true)
            }
            if segments.contains("screencapture") {
                return ("ScreenCapture", "屏幕录制指示器", true)
            }
            if segments.contains("sound") || segments.contains("volume") {
                return ("Sound", "声音", false)
            }
            if segments.contains("focusmodes") || segments.contains("focus") {
                return ("FocusModes", "专注模式", false)
            }
            return nil
        }

        let trimmedDesc = axDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedDesc.isEmpty else {
            return nil
        }
        // 取主标签段（去掉 macOS VoiceOver 在逗号/冒号后追加的实时状态值，如 "电池，92%" 或 "Wi-Fi, Connected"）
        let primaryLabel: String
        if let sepIndex = trimmedDesc.firstIndex(where: { $0 == "," || $0 == "，" || $0 == ":" || $0 == "：" }) {
            primaryLabel = trimmedDesc[..<sepIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        } else {
            primaryLabel = trimmedDesc.lowercased()
        }

        switch primaryLabel {
        case "clock", "时钟":
            return ("Clock", "时钟", true)
        case "bentobox", "controlcenter", "control center", "控制中心":
            return ("BentoBox-0", "控制中心", true)
        case "wifi", "wi-fi", "无线局域网":
            return ("WiFi", "Wi-Fi", true)
        case "battery", "电池":
            return ("Battery", "电池", true)
        case "siri":
            return ("Siri", "Siri", true)
        case "spotlight", "聚焦", "聚焦搜索":
            return ("Spotlight", "聚焦搜索", true)
        case "privacy indicator", "privacyindicator", "隐私指示器", "音频和视频":
            return ("PrivacyIndicator", "隐私指示器", true)
        case "screen capture", "screencapture", "屏幕录制", "屏幕录制指示器":
            return ("ScreenCapture", "屏幕录制指示器", true)
        case "sound", "volume", "声音", "音量":
            return ("Sound", "声音", false)
        case "focus", "focus modes", "专注", "专注模式":
            return ("FocusModes", "专注模式", false)
        default:
            return nil
        }
    }

    /// 将扫描层原始窗口数据规范化为具备稳定 `itemKey` 的在线项。
    /// 严禁把动态未读数（`axTitle`，例如微信 `" 40"`、钉钉 `"19"`）编入 `itemKey`。
    public static func normalize(rawItems: [RawScannedMenuBarItem]) -> [ScannedMenuBarItem] {
        let sortedRaw = rawItems.sorted { lhs, rhs in
            if lhs.bounds.minX != rhs.bounds.minX {
                return lhs.bounds.minX < rhs.bounds.minX
            }
            return lhs.windowID < rhs.windowID
        }

        var slotCounterByBundle: [String: Int] = [:]
        var usedKeys: Set<String> = []
        var fallbackCounter = 0
        var result: [ScannedMenuBarItem] = []
        result.reserveCapacity(sortedRaw.count)

        for raw in sortedRaw {
            let trimmedWindowName = raw.cgWindowName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trimmedRawBundle = raw.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)

            // 当 AX 未给出 bundleID 且窗口由 Control Center 代理托管时，尝试从 cgWindowName 直接还原第三方 Bundle ID
            let inferredBundleID: String?
            if (trimmedRawBundle == nil || trimmedRawBundle?.isEmpty == true)
                && controlCenterOwnerNames.contains(raw.ownerName) {
                inferredBundleID = extractThirdPartyBundleID(fromCGWindowName: raw.cgWindowName)
            } else {
                inferredBundleID = nil
            }
            let effectiveBundleID: String? = (trimmedRawBundle?.isEmpty == false) ? trimmedRawBundle : inferredBundleID

            let isThirdPartyBundleID = effectiveBundleID.map {
                $0.lowercased() != controlCenterBundleIdentifier
            } ?? false
            let isCCOwned = isControlCenterOwned(ownerName: raw.ownerName, bundleIdentifier: effectiveBundleID)
            let ccAXModule = isExplicitControlCenterBundle(effectiveBundleID)
                ? resolveControlCenterModuleFromAX(axIdentifier: raw.axIdentifier, axDescription: raw.axDescription)
                : nil

            // 仅 Control Center 原生模块允许归入 system.cc.*；无屏录权限 cgWindowName 为空时支持按 AX 属性识别
            let hasNativeWindowName = !trimmedWindowName.isEmpty && !isGenericWindowName(trimmedWindowName)
            let isControlCenterNative = isCCOwned
                && !isThirdPartyBundleID
                && (hasNativeWindowName || ccAXModule != nil)

            let locked = isSystemLockedItem(
                cgWindowName: raw.cgWindowName,
                ownerName: raw.ownerName,
                bundleIdentifier: effectiveBundleID,
                axIdentifier: raw.axIdentifier,
                axDescription: raw.axDescription
            )

            let itemKey: String
            let displayName: String
            let isNameFallback: Bool

            if isControlCenterNative {
                let moduleToken = hasNativeWindowName ? trimmedWindowName : (ccAXModule?.moduleKey ?? trimmedWindowName)
                let candidateKey = "system.cc.\(moduleToken)"
                if usedKeys.contains(candidateKey) {
                    itemKey = "\(candidateKey)::\(raw.windowID)"
                } else {
                    itemKey = candidateKey
                }
                displayName = hasNativeWindowName
                    ? controlCenterDisplayName(for: trimmedWindowName)
                    : (ccAXModule?.displayName ?? controlCenterDisplayName(for: moduleToken))
                isNameFallback = false
            } else if let bundleID = effectiveBundleID, !bundleID.isEmpty {
                let trimmedAXID = raw.axIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if isStableAXIdentifier(trimmedAXID) {
                    let candidateKey = "\(bundleID)::id::\(trimmedAXID)"
                    if usedKeys.contains(candidateKey) {
                        let ordinal = slotCounterByBundle[bundleID] ?? 0
                        slotCounterByBundle[bundleID] = ordinal + 1
                        itemKey = "\(bundleID)::slot::\(ordinal)"
                    } else {
                        itemKey = candidateKey
                    }
                } else {
                    let ordinal = slotCounterByBundle[bundleID] ?? 0
                    slotCounterByBundle[bundleID] = ordinal + 1
                    itemKey = "\(bundleID)::slot::\(ordinal)"
                }
                let preferredName = raw.appDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let friendlyName = friendlyDisplayName(forBundleID: bundleID) {
                    displayName = friendlyName
                } else if !preferredName.isEmpty {
                    displayName = preferredName
                } else if !raw.ownerName.isEmpty && !controlCenterOwnerNames.contains(raw.ownerName) {
                    displayName = raw.ownerName
                } else {
                    displayName = bundleID
                }
                isNameFallback = false
            } else {
                fallbackCounter += 1
                itemKey = "unattributed::wid::\(raw.windowID)"
                displayName = "后台菜单项 #\(fallbackCounter)"
                isNameFallback = true
            }

            usedKeys.insert(itemKey)

            result.append(
                ScannedMenuBarItem(
                    itemKey: itemKey,
                    windowID: raw.windowID,
                    ownerPID: raw.ownerPID,
                    ownerName: raw.ownerName,
                    bundleIdentifier: effectiveBundleID,
                    cgWindowName: raw.cgWindowName,
                    axTitle: raw.axTitle,
                    appName: displayName,
                    isNameFallback: isNameFallback,
                    isSystemLocked: locked,
                    bounds: raw.bounds
                )
            )
        }

        return result
    }

    /// 核心 SSOT 对账：
    /// 1. 四重硬过滤排除 BarDeck 自身的触发图标与幕布占位窗，并同步清洗历史脏配置中的 `com.bardeck.*` 条目；
    /// 2. 物理坐标中心点 `midX >= triggerMinX`（或系统锁定项）强制归入 `.visible`；
    /// 3. 位于左侧的收纳池按持久化配置划入 `.secondary` 或 `.hidden`，新发现项默认追加至 `.secondary` 末尾；
    /// 4. 未运行应用的离线 `.secondary` / `.hidden` 配置原样保留，重新启动后自动归位。
    public static func reconcile(
        scanned: [ScannedMenuBarItem],
        persisted: [MenuBarItemConfig],
        triggerMinX: Double,
        ownWindowIDs: Set<UInt32>,
        ownBundleID: String = "com.bardeck.app",
        ownFramesInCG: [CGRect] = [],
        ownPID: Int32? = nil
    ) -> ReconciledSections {
        let filtered = scanned.filter { item in
            !isOwnBarDeckItem(
                item,
                ownWindowIDs: ownWindowIDs,
                ownBundleID: ownBundleID,
                ownFramesInCG: ownFramesInCG,
                ownPID: ownPID
            )
        }

        let onlineKeySet = Set(filtered.map(\.itemKey))

        // 清洗历史脏配置（com.bardeck.*）、清理未在线的历史临时 `unattributed::wid::*`，并对旧版 `system.cc.<bundleID>` 做一次性迁移或去重
        let withoutDirtyAndStaleWid = persisted.filter { config in
            if isDirtyBarDeckConfigKey(config.itemKey, ownBundleID: ownBundleID) {
                return false
            }
            if isEphemeralUnattributedKey(config.itemKey) && !onlineKeySet.contains(config.itemKey) {
                return false
            }
            return true
        }
        let cleanedPersisted = migrateLegacyControlCenterBundleConfigs(withoutDirtyAndStaleWid, ownBundleID: ownBundleID)

        var persistedByKey: [String: MenuBarItemConfig] = [:]
        for config in cleanedPersisted {
            persistedByKey[config.itemKey] = config
        }

        var visibleRaw: [ScannedMenuBarItem] = []
        var secondaryPairs: [(item: ScannedMenuBarItem, sortRank: Int, scanIdx: Int)] = []
        var hiddenPairs: [(item: ScannedMenuBarItem, sortRank: Int, scanIdx: Int)] = []
        var onlineKeys: Set<String> = []

        for (index, item) in filtered.enumerated() {
            onlineKeys.insert(item.itemKey)
            // 横跨分隔符项统一按中心点 `midX >= triggerMinX` 划归常驻区，否则归入收纳池
            let isPhysicallyVisible = Double(item.bounds.midX) >= triggerMinX
            if item.isSystemLocked || isPhysicallyVisible {
                visibleRaw.append(item)
                continue
            }

            if let existing = persistedByKey[item.itemKey], existing.section == .hidden {
                hiddenPairs.append((item: item, sortRank: existing.orderIndex, scanIdx: index))
            } else if let existing = persistedByKey[item.itemKey], existing.section == .secondary {
                secondaryPairs.append((item: item, sortRank: existing.orderIndex, scanIdx: index))
            } else {
                // 新发现的收纳项默认追加至二级悬浮栏末尾
                secondaryPairs.append((item: item, sortRank: Int.max, scanIdx: index))
            }
        }

        let sortedVisible = visibleRaw.sorted { lhs, rhs in
            if lhs.bounds.minX != rhs.bounds.minX {
                return lhs.bounds.minX < rhs.bounds.minX
            }
            return lhs.windowID < rhs.windowID
        }

        let sortedSecondary = secondaryPairs.sorted { lhs, rhs in
            if lhs.sortRank != rhs.sortRank {
                return lhs.sortRank < rhs.sortRank
            }
            return lhs.scanIdx < rhs.scanIdx
        }.map { $0.item }

        let sortedHidden = hiddenPairs.sorted { lhs, rhs in
            if lhs.sortRank != rhs.sortRank {
                return lhs.sortRank < rhs.sortRank
            }
            return lhs.scanIdx < rhs.scanIdx
        }.map { $0.item }

        // 组装更新后的持久化配置：保留离线收纳记忆，在线项更新最新名称与紧凑序号
        var updatedConfigs: [MenuBarItemConfig] = []

        for (idx, item) in sortedVisible.enumerated() {
            updatedConfigs.append(
                MenuBarItemConfig(
                    itemKey: item.itemKey,
                    appName: item.appName,
                    isNameFallback: item.isNameFallback,
                    section: .visible,
                    orderIndex: idx,
                    isSystemLocked: item.isSystemLocked
                )
            )
        }

        // 合并在线与离线的 secondary 项，保留离线项的相对 orderIndex 记忆（已清洗历史脏条目）
        let offlineSecondary = cleanedPersisted
            .filter { $0.section == .secondary && !onlineKeys.contains($0.itemKey) }
            .sorted { $0.orderIndex < $1.orderIndex }

        let mergedSecondary = mergeOnlineAndOffline(
            online: sortedSecondary,
            offline: offlineSecondary,
            persistedByKey: persistedByKey,
            section: .secondary
        )
        updatedConfigs.append(contentsOf: mergedSecondary)

        let offlineHidden = cleanedPersisted
            .filter { $0.section == .hidden && !onlineKeys.contains($0.itemKey) }
            .sorted { $0.orderIndex < $1.orderIndex }

        let mergedHidden = mergeOnlineAndOffline(
            online: sortedHidden,
            offline: offlineHidden,
            persistedByKey: persistedByKey,
            section: .hidden
        )
        updatedConfigs.append(contentsOf: mergedHidden)

        // 内存 `updatedPersistedConfigs` 保留当次会话在线的 `unattributed::wid::*` 以便设置页自由分组/调序；
        // 写盘前须调用 `configsForDiskPersistence(_:)` 过滤临时 wid，仅跨重启持久化已归属应用配置。
        return ReconciledSections(
            visibleItems: sortedVisible,
            secondaryItems: sortedSecondary,
            hiddenItems: sortedHidden,
            updatedPersistedConfigs: updatedConfigs
        )
    }

    /// 设置页 0ms 纯逻辑跨区移动与区内排序（拒绝直接拖入 `.visible` 与移动系统锁定项）
    public static func moveItem(
        itemKey: String,
        to targetSection: MenuBarSection,
        at targetIndex: Int?,
        in configs: [MenuBarItemConfig]
    ) -> Result<[MenuBarItemConfig], SectionMutationError> {
        if targetSection == .visible {
            return .failure(.visibleSectionIsPhysicallyManaged)
        }

        guard let existing = configs.first(where: { $0.itemKey == itemKey }) else {
            return .failure(.itemNotFound)
        }

        if existing.isSystemLocked {
            return .failure(.systemLockedItemImmutable)
        }

        // 物理常驻区只读，禁止通过逻辑层移动到二级悬浮栏或彻底隐藏
        if existing.section == .visible {
            return .failure(.visibleSectionIsPhysicallyManaged)
        }

        var visibleList = configs
            .filter { $0.section == .visible && $0.itemKey != itemKey }
            .sorted { $0.orderIndex < $1.orderIndex }
        var secondaryList = configs
            .filter { $0.section == .secondary && $0.itemKey != itemKey }
            .sorted { $0.orderIndex < $1.orderIndex }
        var hiddenList = configs
            .filter { $0.section == .hidden && $0.itemKey != itemKey }
            .sorted { $0.orderIndex < $1.orderIndex }

        var moved = existing
        moved.section = targetSection

        if targetSection == .secondary {
            let clamped = clampedInsertionIndex(targetIndex, count: secondaryList.count)
            secondaryList.insert(moved, at: clamped)
        } else {
            let clamped = clampedInsertionIndex(targetIndex, count: hiddenList.count)
            hiddenList.insert(moved, at: clamped)
        }

        visibleList = reindex(visibleList, section: .visible)
        secondaryList = reindex(secondaryList, section: .secondary)
        hiddenList = reindex(hiddenList, section: .hidden)

        return .success(visibleList + secondaryList + hiddenList)
    }

    /// 键盘与 VoiceOver 快捷调序（向左移一位 `offset = -1` / 向右移一位 `offset = +1`）
    public static func nudgeItem(
        itemKey: String,
        offset: Int,
        in configs: [MenuBarItemConfig]
    ) -> Result<[MenuBarItemConfig], SectionMutationError> {
        guard let existing = configs.first(where: { $0.itemKey == itemKey }) else {
            return .failure(.itemNotFound)
        }
        if existing.isSystemLocked {
            return .failure(.systemLockedItemImmutable)
        }
        if existing.section == .visible {
            return .failure(.visibleSectionIsPhysicallyManaged)
        }

        let siblings = configs
            .filter { $0.section == existing.section }
            .sorted { $0.orderIndex < $1.orderIndex }
        guard let currentIndex = siblings.firstIndex(where: { $0.itemKey == itemKey }) else {
            return .failure(.itemNotFound)
        }

        let maxIndex = max(0, siblings.count - 1)
        let destination = min(max(0, currentIndex + offset), maxIndex)
        return moveItem(itemKey: itemKey, to: existing.section, at: destination, in: configs)
    }

    /// 四重硬过滤判断：任一命中即判定为 BarDeck 自身状态栏窗口或幕布占位窗，严禁进入业务分组
    public static func isOwnBarDeckItem(
        _ item: ScannedMenuBarItem,
        ownWindowIDs: Set<UInt32>,
        ownBundleID: String,
        ownFramesInCG: [CGRect],
        ownPID: Int32?
    ) -> Bool {
        if ownWindowIDs.contains(item.windowID) {
            return true
        }
        // 1. cgWindowName 或 itemKey 含 com.bardeck. 前缀/片段（大小写不敏感）
        if let cgName = item.cgWindowName, cgName.lowercased().contains("com.bardeck.") {
            return true
        }
        if isDirtyBarDeckConfigKey(item.itemKey, ownBundleID: ownBundleID) {
            return true
        }
        // 2. bundleIdentifier 等于自身或 ownerPID 等于自身进程
        if let bundleID = item.bundleIdentifier, bundleID.lowercased() == ownBundleID.lowercased() {
            return true
        }
        if let ownPID, item.ownerPID == ownPID {
            return true
        }
        // 3. 几何位置匹配 BarDeck 自身 trigger / curtain 窗口
        for ownFrame in ownFramesInCG {
            if abs(Double(item.bounds.minX - ownFrame.minX)) <= 4.0
                && abs(Double(item.bounds.width - ownFrame.width)) <= 4.0 {
                return true
            }
        }
        // 4. 超宽幕布占位窗（>= 1000pt 绝非第三方应用图标）
        if Double(item.bounds.width) >= 1000.0 {
            return true
        }
        return false
    }

    /// 将历史遗留的 `system.cc.<thirdPartyBundleID>` 一次性迁移为 `<thirdPartyBundleID>::slot::0`；
    /// 若目标 key 已存在于 persisted 中则直接去重丢弃旧条目，保留用户原始分区与排序。
    private static func migrateLegacyControlCenterBundleConfigs(
        _ configs: [MenuBarItemConfig],
        ownBundleID: String
    ) -> [MenuBarItemConfig] {
        let legacyPrefix = "system.cc."
        var existingNonLegacyKeys = Set(
            configs.compactMap { config -> String? in
                guard config.itemKey.hasPrefix(legacyPrefix) else { return config.itemKey }
                let suffix = String(config.itemKey.dropFirst(legacyPrefix.count))
                return extractThirdPartyBundleID(fromCGWindowName: suffix, ownBundleID: ownBundleID) == nil
                    ? config.itemKey
                    : nil
            }
        )

        var migrated: [MenuBarItemConfig] = []
        migrated.reserveCapacity(configs.count)

        for config in configs {
            if config.itemKey.hasPrefix(legacyPrefix) {
                let suffix = String(config.itemKey.dropFirst(legacyPrefix.count))
                if let bundleID = extractThirdPartyBundleID(fromCGWindowName: suffix, ownBundleID: ownBundleID) {
                    let targetKey = "\(bundleID)::slot::0"
                    if existingNonLegacyKeys.contains(targetKey) {
                        // 目标 key 已存在，丢弃重复的历史 system.cc.<bundleID> 条目
                        continue
                    }
                    existingNonLegacyKeys.insert(targetKey)
                    migrated.append(
                        MenuBarItemConfig(
                            itemKey: targetKey,
                            appName: config.appName,
                            isNameFallback: config.isNameFallback,
                            section: config.section,
                            orderIndex: config.orderIndex,
                            isSystemLocked: false
                        )
                    )
                    continue
                }
            }
            migrated.append(config)
        }
        return migrated
    }

    /// 判断是否为仅限当次会话有效的临时未归属窗口键（`unattributed::wid::*`，绝不跨重启持久化）
    public static func isEphemeralUnattributedKey(_ key: String) -> Bool {
        key.hasPrefix("unattributed::wid::")
    }

    /// 生成可安全落盘到 `config.json` 的持久化配置列表（剔除全部 `unattributed::wid::*` 临时项，完整保留已归属应用记忆）
    public static func configsForDiskPersistence(_ configs: [MenuBarItemConfig]) -> [MenuBarItemConfig] {
        configs.filter { !isEphemeralUnattributedKey($0.itemKey) }
    }

    /// 识别持久化历史配置中的 BarDeck 自身脏条目（用于升级自动清洗）
    public static func isDirtyBarDeckConfigKey(_ itemKey: String, ownBundleID: String = "com.bardeck.app") -> Bool {
        let lower = itemKey.lowercased()
        if lower.contains("com.bardeck.") {
            return true
        }
        let lowerOwn = ownBundleID.lowercased()
        if !lowerOwn.isEmpty && lower.contains(lowerOwn) {
            return true
        }
        return false
    }

    private static func controlCenterDisplayName(for cgWindowName: String) -> String {
        if let mapped = controlCenterDisplayNames[cgWindowName] {
            return mapped
        }
        if cgWindowName.hasPrefix("BentoBox") {
            return "控制中心"
        }
        return cgWindowName
    }

    /// 严格校验稳定 AX Identifier：凡含空白、数字、括号或加号计数后缀（如 "WeChat 99+"、"Messages (3)"）一律判不稳定，退回 slot 编号
    private static func isStableAXIdentifier(_ identifier: String) -> Bool {
        guard !identifier.isEmpty else {
            return false
        }
        let hasLetter = identifier.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        guard hasLetter else {
            return false
        }
        let volatileCharacters = CharacterSet.whitespacesAndNewlines
            .union(.decimalDigits)
            .union(CharacterSet(charactersIn: "()+"))
        if identifier.unicodeScalars.contains(where: { volatileCharacters.contains($0) }) {
            return false
        }
        return true
    }

    private static func mergeOnlineAndOffline(
        online: [ScannedMenuBarItem],
        offline: [MenuBarItemConfig],
        persistedByKey: [String: MenuBarItemConfig],
        section: MenuBarSection
    ) -> [MenuBarItemConfig] {
        var entries: [(config: MenuBarItemConfig, rank: Int, isOnline: Bool, seq: Int)] = []
        var seq = 0

        for item in online {
            // 仅当持久化记录本就属于同一分区时沿用旧 orderIndex；跨区移入（如从 visible 拖入收纳池）一律追加至末尾
            let existingSameSection = persistedByKey[item.itemKey].flatMap { $0.section == section ? $0 : nil }
            let rank = existingSameSection?.orderIndex ?? (Int.max - 10_000 + seq)
            let config = MenuBarItemConfig(
                itemKey: item.itemKey,
                appName: item.appName,
                isNameFallback: item.isNameFallback,
                section: section,
                orderIndex: rank,
                isSystemLocked: item.isSystemLocked
            )
            entries.append((config: config, rank: rank, isOnline: true, seq: seq))
            seq += 1
        }

        for off in offline {
            entries.append((config: off, rank: off.orderIndex, isOnline: false, seq: seq))
            seq += 1
        }

        entries.sort { lhs, rhs in
            if lhs.rank != rhs.rank {
                return lhs.rank < rhs.rank
            }
            if lhs.isOnline != rhs.isOnline {
                return lhs.isOnline
            }
            return lhs.seq < rhs.seq
        }

        return entries.enumerated().map { idx, entry in
            var copy = entry.config
            copy.section = section
            copy.orderIndex = idx
            return copy
        }
    }

    private static func clampedInsertionIndex(_ targetIndex: Int?, count: Int) -> Int {
        guard let raw = targetIndex else {
            return count
        }
        return min(max(0, raw), count)
    }

    private static func reindex(_ items: [MenuBarItemConfig], section: MenuBarSection) -> [MenuBarItemConfig] {
        items.enumerated().map { idx, item in
            var copy = item
            copy.section = section
            copy.orderIndex = idx
            return copy
        }
    }
}
