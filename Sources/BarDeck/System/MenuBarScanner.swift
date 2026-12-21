import AppKit
import ApplicationServices
import BarDeckCore
import CoreGraphics
import Darwin
import Foundation

/// 运行中应用的可跨线程只读快照（主线程采集，后台线程用于 AX 归属补全）
private struct WorkspaceAppSnapshot: Sendable {
    let pid: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
}

/// 单个 `AXExtrasMenuBar` 项的几何与元信息
private struct AXExtraItemRecord {
    let pid: pid_t
    let bundleIdentifier: String?
    let appDisplayName: String?
    let axTitle: String?
    let axIdentifier: String?
    let frame: CGRect
    let element: AXUIElement
}

/// 单个跨屏同位抓图候选窗口（按 无刘海宽屏 > 当前激活屏 > 其他分屏 排序供互补抓图短路）
struct CaptureWindowCandidate: Sendable {
    let windowID: UInt32
    let bounds: CGRect
    let backingScaleFactor: Double
    let isWideNonNotch: Bool
    let isActiveScreen: Bool
}

/// 后台扫描阶段产物（携带主屏基准 `primaryTriggerMinX` 与原始 AX 元素映射）
private struct DetachedScanPayload: @unchecked Sendable {
    let items: [ScannedMenuBarItem]
    let axElementsByKey: [String: AXUIElement]
    let primaryTriggerMinX: Double?
}

/// 单次 Layer 25 状态栏扫描产物（含主屏基准 `primaryTriggerMinX` 与用于 Tier 1 无闪屏点击的 AXUIElement 映射）
struct MenuBarScanOutput {
    let items: [ScannedMenuBarItem]
    let axElementsByKey: [String: AXUIElement]
    let appIconsByKey: [String: NSImage]
    let primaryTriggerMinX: Double?
}

/// 内部原始 Layer 25 窗口记录
private struct RawLayer25Window {
    let windowID: UInt32
    let ownerPID: Int32
    let ownerName: String
    let cgWindowName: String?
    let bounds: CGRect
    let isOnscreen: Bool
}

/// 单块物理屏描述快照（主线程采集供跨屏候选检索）
private struct DisplayCaptureDescriptor {
    let frame: CGRect
    let cgTopY: Double
    let backingScaleFactor: Double
    let isWideNonNotch: Bool
    let isActiveScreen: Bool
    let isPrimaryScreen: Bool
}

/// Layer 25 状态栏扫描器：
/// - 耗时的 `proc_listpids` 与全进程 `AXExtrasMenuBar` 遍历完全脱离 `@MainActor` 执行，保障悬浮条首帧响应
/// - 为 `appElement`、`extrasBar` 与每个 `child` 统一设置 0.15s AX 短超时
/// - 严守严逻辑 #4：仅凭 `AXExtrasMenuBar` 唯一几何匹配或 Control Center 原生名归属，不按 `ownerPID` 猜归属
@MainActor
final class MenuBarScanner {
    private nonisolated static let axMatchTolerance: Double = 3.0
    nonisolated static let axMessagingTimeoutSeconds: Float = 0.15

    /// 异步执行主屏基准单点扫描（后台线程枚举主屏 Layer 25 + AX，严格隔离横向并排副屏，并返回主屏基准 `primaryTriggerMinX`）
    func scanAsync(
        accessibilityTrusted: Bool,
        activeTriggerFrame: CGRect? = nil,
        activeScreenFrame: CGRect? = nil,
        ownWindowIDs: Set<UInt32> = [],
        ownFramesInCG: [CGRect] = [],
        ownBundleID: String = Bundle.main.bundleIdentifier ?? "com.bardeck.app"
    ) async -> MenuBarScanOutput {
        let workspaceApps = NSWorkspace.shared.runningApplications.map { app in
            WorkspaceAppSnapshot(
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName
            )
        }
        let primaryScreenFrame = NSScreen.screens.first?.frame
        let ownPID = Int32(getpid())

        let payload = await Task.detached(priority: .userInitiated) {
            Self.performDetachedScan(
                accessibilityTrusted: accessibilityTrusted,
                workspaceApps: workspaceApps,
                primaryScreenFrame: primaryScreenFrame,
                activeTriggerFrame: activeTriggerFrame,
                activeScreenFrame: activeScreenFrame,
                ownWindowIDs: ownWindowIDs,
                ownFramesInCG: ownFramesInCG,
                ownBundleID: ownBundleID,
                ownPID: ownPID
            )
        }.value

        var iconsByKey: [String: NSImage] = [:]
        var enrichedItems: [ScannedMenuBarItem] = []
        enrichedItems.reserveCapacity(payload.items.count)

        let runningApps = NSWorkspace.shared.runningApplications
        for item in payload.items {
            guard let bundleID = item.bundleIdentifier, !bundleID.isEmpty else {
                enrichedItems.append(item)
                continue
            }

            let running = runningApps.first(where: { $0.bundleIdentifier == bundleID })
            let resolvedIcon = resolveAppIcon(forBundleID: bundleID, runningApp: running)
            var resolvedLocalizedName: String? = SectionReconciler.friendlyDisplayName(forBundleID: bundleID)

            if resolvedLocalizedName == nil,
               let name = running?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                resolvedLocalizedName = name
            }

            if resolvedLocalizedName == nil,
               let appURL = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let rawDisplay = FileManager.default.displayName(atPath: appURL.path)
                let stripped = rawDisplay.hasSuffix(".app")
                    ? String(rawDisplay.dropLast(4))
                    : rawDisplay
                let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    resolvedLocalizedName = trimmed
                }
            }

            if let icon = resolvedIcon {
                iconsByKey[item.itemKey] = icon
            }

            if let localizedName = resolvedLocalizedName,
               (item.appName == bundleID || SectionReconciler.friendlyDisplayName(forBundleID: bundleID) != nil) {
                enrichedItems.append(
                    ScannedMenuBarItem(
                        itemKey: item.itemKey,
                        windowID: item.windowID,
                        ownerPID: item.ownerPID,
                        ownerName: item.ownerName,
                        bundleIdentifier: item.bundleIdentifier,
                        cgWindowName: item.cgWindowName,
                        axTitle: item.axTitle,
                        appName: localizedName,
                        isNameFallback: item.isNameFallback,
                        isSystemLocked: item.isSystemLocked,
                        bounds: item.bounds
                    )
                )
            } else {
                enrichedItems.append(item)
            }
        }

        return MenuBarScanOutput(
            items: enrichedItems,
            axElementsByKey: payload.axElementsByKey,
            appIconsByKey: iconsByKey,
            primaryTriggerMinX: payload.primaryTriggerMinX
        )
    }

    /// 解析应用兜底图标：
    /// 若目标为未声明自身图标的嵌套 Helper（例如 `Orca.app/Contents/Resources/Orca Menu Bar.app`），
    /// 即使 `runningApp.icon` 非空也会返回默认白纸图标，因此优先向上定位外层宿主 `.app` 图标返回。
    private func resolveAppIcon(forBundleID bundleID: String, runningApp: NSRunningApplication?) -> NSImage? {
        let appURL = runningApp?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        if let appURL {
            if !bundleDeclaresOwnIcon(at: appURL),
               let hostAppURL = enclosingHostAppURL(forNestedAppURL: appURL) {
                return NSWorkspace.shared.icon(forFile: hostAppURL.path)
            }
            if let runningIcon = runningApp?.icon {
                return runningIcon
            }
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        return runningApp?.icon
    }

    /// 判断 `.app` Bundle 是否在 Info.plist 声明了 `CFBundleIconFile`/`CFBundleIconName` 或在 `Resources/` 下存在 `.icns`
    private func bundleDeclaresOwnIcon(at appURL: URL) -> Bool {
        if let info = Bundle(url: appURL)?.infoDictionary {
            if let iconFile = info["CFBundleIconFile"] as? String,
               !iconFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            if let iconName = info["CFBundleIconName"] as? String,
               !iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        if let contents = try? FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil
        ) {
            if contents.contains(where: { $0.pathExtension.lowercased() == "icns" }) {
                return true
            }
        }
        return false
    }

    /// 若 `appURL` 嵌套于外层 `*.app/Contents/...` 目录内，向上返回最近的宿主 `.app` URL
    private func enclosingHostAppURL(forNestedAppURL appURL: URL) -> URL? {
        var current = appURL.deletingLastPathComponent()
        var sawContentsDir = false
        while current.path != "/" && !current.path.isEmpty {
            if current.lastPathComponent == "Contents" {
                sawContentsDir = true
            } else if sawContentsDir && current.pathExtension.lowercased() == "app" {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return nil
    }

    /// 多屏同位镜像抓图候选集构造：
    /// 遍历全部物理屏提取在屏收纳区窗口，优先按 Bundle ID 精确匹配、其次按左到右相对序位 + 宽度误差 <= 2pt 对齐，
    /// 最终按「当前激活无刘海宽屏 > 其他无刘海宽屏 > 当前激活屏 > 其余分屏」排序，供单帧互补抓图短路命中。
    func findCaptureCandidatesAcrossScreens(
        for targetItems: [ScannedMenuBarItem],
        activeScreen: NSScreen?,
        activeTriggerFrame: CGRect?,
        ownWindowIDs: Set<UInt32>,
        ownFramesInCG: [CGRect],
        ownBundleID: String = Bundle.main.bundleIdentifier ?? "com.bardeck.app"
    ) -> [String: [CaptureWindowCandidate]] {
        guard !targetItems.isEmpty,
              let primaryScreen = NSScreen.screens.first,
              let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }

        let primaryMaxY = Double(primaryScreen.frame.maxY)
        // 严逻辑 #1：绝不回退 `?? NSScreen.main` 造成跨屏错配；仅当 activeScreen 真实包含 activeTriggerFrame 才算跨屏右缘偏移
        let activeRightOffset: Double?
        if let activeScreen,
           let activeTriggerFrame,
           Self.isTriggerFrame(activeTriggerFrame, onMenuBarOf: activeScreen.frame) {
            activeRightOffset = Double(activeScreen.frame.maxX) - Double(activeTriggerFrame.minX)
        } else {
            activeRightOffset = nil
        }
        let ownPID = Int32(getpid())

        let descriptors: [DisplayCaptureDescriptor] = NSScreen.screens.map { screen in
            let cgTopY = primaryMaxY - Double(screen.frame.maxY)
            let isWideNonNotch = (screen.auxiliaryTopLeftArea == nil && Double(screen.frame.width) >= 1200.0)
            return DisplayCaptureDescriptor(
                frame: screen.frame,
                cgTopY: cgTopY,
                backingScaleFactor: Double(max(1.0, screen.backingScaleFactor)),
                isWideNonNotch: isWideNonNotch,
                isActiveScreen: (activeScreen != nil && screen == activeScreen),
                isPrimaryScreen: (screen == primaryScreen)
            )
        }

        // 按基准屏物理左到右排列待抓项，供跨屏等数一一对齐
        let orderedTargets = targetItems.sorted { lhs, rhs in
            if lhs.bounds.minX != rhs.bounds.minX {
                return lhs.bounds.minX < rhs.bounds.minX
            }
            return lhs.windowID < rhs.windowID
        }

        var targetKeyByWindowID: [UInt32: String] = [:]
        var targetKeyByUniqueBundle: [String: String] = [:]
        var bundleCounts: [String: Int] = [:]
        for item in orderedTargets {
            targetKeyByWindowID[item.windowID] = item.itemKey
            if let b = item.bundleIdentifier, !b.isEmpty {
                bundleCounts[b, default: 0] += 1
            }
        }
        for item in orderedTargets {
            if let b = item.bundleIdentifier, bundleCounts[b] == 1 {
                targetKeyByUniqueBundle[b] = item.itemKey
            }
        }

        var candidatesByKey: [String: [CaptureWindowCandidate]] = [:]

        for desc in descriptors {
            let minBandY = desc.cgTopY - 60.0
            let maxBandY = desc.cgTopY + 10.0
            let screenMinX = Double(desc.frame.minX)
            let screenMaxX = Double(desc.frame.maxX)

            var screenRawWindows: [RawLayer25Window] = []
            for entry in infoList {
                guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 25 else { continue }
                guard let number = entry[kCGWindowNumber as String] as? Int,
                      let wid = UInt32(exactly: number) else { continue }
                guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
                let h = Double(bounds.height)
                let w = Double(bounds.width)
                let y = Double(bounds.minY)
                guard h >= 18.0 && h <= 45.0 && w > 0.0 && y >= minBandY && y <= maxBandY else { continue }
                // 统一使用 midX 归属判定，杜绝横向并排双屏时钟边缘溢出 2pt 串入邻屏
                let midX = Double(bounds.midX)
                guard midX >= screenMinX && midX <= screenMaxX else { continue }

                let ownerPID = Int32((entry[kCGWindowOwnerPID as String] as? Int) ?? 0)
                let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
                let cgName = entry[kCGWindowName as String] as? String
                let isOnscreen = Self.parseWindowIsOnscreen(entry)
                screenRawWindows.append(
                    RawLayer25Window(
                        windowID: wid,
                        ownerPID: ownerPID,
                        ownerName: ownerName,
                        cgWindowName: cgName,
                        bounds: bounds,
                        isOnscreen: isOnscreen
                    )
                )
            }

            // 非激活屏必须至少存在 1 个同时满足 isOnscreen == true 且 minY >= cgTopY - 2.0 的 Layer 25 窗口，否则视为隐藏跳过
            if !desc.isActiveScreen {
                let hasVisibleOnscreenWindow = screenRawWindows.contains {
                    $0.isOnscreen && Double($0.bounds.minY) >= desc.cgTopY - 2.0
                }
                if !hasVisibleOnscreenWindow {
                    continue
                }
            }

            let screenTriggerMinX: Double? = resolveTriggerMinXInBand(
                windows: screenRawWindows,
                screenFrame: desc.frame,
                activeTriggerFrame: desc.isActiveScreen ? activeTriggerFrame : nil,
                fallbackRightOffset: activeRightOffset
            )

            let screenStorageWindows = screenRawWindows
                .filter { win in
                    if Double(win.bounds.width) >= 1000.0 || ownWindowIDs.contains(win.windowID) || win.ownerPID == ownPID {
                        return false
                    }
                    if let name = win.cgWindowName, name.lowercased().contains("com.bardeck.") {
                        return false
                    }
                    if ownFramesInCG.contains(where: {
                        abs(Double(win.bounds.minX - $0.minX)) <= 4.0
                            && abs(Double(win.bounds.width - $0.width)) <= 4.0
                            && abs(Double(win.bounds.minY - $0.minY)) <= 45.0
                    }) {
                        return false
                    }
                    if let trigMinX = screenTriggerMinX, Double(win.bounds.midX) >= trigMinX {
                        return false
                    }
                    return true
                }
                .sorted { lhs, rhs in
                    if lhs.bounds.minX != rhs.bounds.minX {
                        return lhs.bounds.minX < rhs.bounds.minX
                    }
                    return lhs.windowID < rhs.windowID
                }

            guard !screenStorageWindows.isEmpty else { continue }

            var matchedWindowIDs: Set<UInt32> = []
            var matchedTargetKeys: Set<String> = []

            // ⓪ 主屏自身窗口最优先按真实 windowID 精确匹配，绝不被其他窗口抢位
            if desc.isPrimaryScreen {
                for win in screenStorageWindows {
                    if let targetKey = targetKeyByWindowID[win.windowID] {
                        let candidate = CaptureWindowCandidate(
                            windowID: win.windowID,
                            bounds: win.bounds,
                            backingScaleFactor: desc.backingScaleFactor,
                            isWideNonNotch: desc.isWideNonNotch,
                            isActiveScreen: desc.isActiveScreen
                        )
                        candidatesByKey[targetKey, default: []].append(candidate)
                        matchedWindowIDs.insert(win.windowID)
                        matchedTargetKeys.insert(targetKey)
                    }
                }
                continue
            }

            // ① 跨屏镜像优先按 cgWindowName 提取的第三方 Bundle ID 唯一匹配
            var screenBundleCounts: [String: Int] = [:]
            for win in screenStorageWindows {
                if let b = SectionReconciler.extractThirdPartyBundleID(
                    fromCGWindowName: win.cgWindowName,
                    ownBundleID: ownBundleID
                ) {
                    screenBundleCounts[b, default: 0] += 1
                }
            }

            for win in screenStorageWindows {
                guard let b = SectionReconciler.extractThirdPartyBundleID(
                    fromCGWindowName: win.cgWindowName,
                    ownBundleID: ownBundleID
                ),
                screenBundleCounts[b] == 1,
                let targetKey = targetKeyByUniqueBundle[b] else {
                    continue
                }
                let candidate = CaptureWindowCandidate(
                    windowID: win.windowID,
                    bounds: win.bounds,
                    backingScaleFactor: desc.backingScaleFactor,
                    isWideNonNotch: desc.isWideNonNotch,
                    isActiveScreen: desc.isActiveScreen
                )
                candidatesByKey[targetKey, default: []].append(candidate)
                matchedWindowIDs.insert(win.windowID)
                matchedTargetKeys.insert(targetKey)
            }

            // ② 仅当剩余未匹配窗口数 == 基准屏剩余目标数 且逐项宽度差 <= 2.0pt 时一一对齐；数量不等直接跳过防错配落盘
            let remainingWindows = screenStorageWindows.filter { !matchedWindowIDs.contains($0.windowID) }
            let remainingTargets = orderedTargets.filter { !matchedTargetKeys.contains($0.itemKey) }
            if !remainingWindows.isEmpty && remainingWindows.count == remainingTargets.count {
                let allWidthsMatch = zip(remainingWindows, remainingTargets).allSatisfy { win, target in
                    abs(Double(win.bounds.width) - Double(target.bounds.width)) <= 2.0
                }
                if allWidthsMatch {
                    for (win, target) in zip(remainingWindows, remainingTargets) {
                        let candidate = CaptureWindowCandidate(
                            windowID: win.windowID,
                            bounds: win.bounds,
                            backingScaleFactor: desc.backingScaleFactor,
                            isWideNonNotch: desc.isWideNonNotch,
                            isActiveScreen: desc.isActiveScreen
                        )
                        candidatesByKey[target.itemKey, default: []].append(candidate)
                    }
                }
            }
        }

        // 候选排序严格将当前已唤出激活屏（isActiveScreen == true）排在绝对第 1 位，再按无刘海宽屏优先排其余可见分屏
        for key in candidatesByKey.keys {
            candidatesByKey[key]?.sort { lhs, rhs in
                candidatePriorityRank(lhs) < candidatePriorityRank(rhs)
            }
        }
        return candidatesByKey
    }

    private func candidatePriorityRank(_ candidate: CaptureWindowCandidate) -> Int {
        if candidate.isActiveScreen && candidate.isWideNonNotch { return 0 }
        if candidate.isActiveScreen { return 1 }
        if candidate.isWideNonNotch { return 2 }
        return 3
    }

    private func resolveTriggerMinXInBand(
        windows: [RawLayer25Window],
        screenFrame: CGRect,
        activeTriggerFrame: CGRect?,
        fallbackRightOffset: Double?
    ) -> Double? {
        if let activeFrame = activeTriggerFrame,
           Self.isTriggerFrame(activeFrame, onMenuBarOf: screenFrame) {
            return Double(activeFrame.minX)
        }
        if let namedTrigger = windows.first(where: {
            $0.cgWindowName?.lowercased().contains("com.bardeck.statusitem.trigger") == true
        }) {
            return Double(namedTrigger.bounds.minX)
        }
        if let offset = fallbackRightOffset {
            return Double(screenFrame.maxX) - offset
        }
        return nil
    }

    /// 快速重查指定窗口 ID 的当前 Layer 25 边界（用于 Tier 2 点击转发展开后验证目标是否已滑入可见区）
    func findWindowBounds(windowID: UInt32) -> CGRect? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 25 else {
                continue
            }
            guard let number = entry[kCGWindowNumber as String] as? Int,
                  let wid = UInt32(exactly: number),
                  wid == windowID else {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            return bounds
        }
        return nil
    }

    /// 读取当前前台应用 `AXMenuBar` 全部左侧菜单项的最大 `maxX`（替代硬编码 340pt 魔法数）；读取失败返回 `nil`
    func frontmostAppMenuBarMaxX(on screenFrame: CGRect) -> Double? {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef,
              CFGetTypeID(menuBarRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let menuBar = unsafeBitCast(menuBarRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(menuBar, Self.axMessagingTimeoutSeconds)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement],
              !children.isEmpty else {
            return nil
        }

        var maxMenuX: Double?
        for child in children {
            AXUIElementSetMessagingTimeout(child, Self.axMessagingTimeoutSeconds)
            guard let frame = Self.readAXFrame(of: child), frame.width > 0 else {
                continue
            }
            let minX = Double(frame.minX)
            let maxX = Double(frame.maxX)
            // 仅统计落于目标屏幕内的左侧应用菜单项
            if minX >= Double(screenFrame.minX) - 2.0 && maxX <= Double(screenFrame.maxX) + 2.0 {
                maxMenuX = max(maxMenuX ?? maxX, maxX)
            }
        }
        return maxMenuX
    }

    // MARK: - 后台线程核心扫描逻辑（主屏单点基准真相源 + 严格隔离横向副屏）

    private nonisolated static func performDetachedScan(
        accessibilityTrusted: Bool,
        workspaceApps: [WorkspaceAppSnapshot],
        primaryScreenFrame: CGRect?,
        activeTriggerFrame: CGRect?,
        activeScreenFrame: CGRect?,
        ownWindowIDs: Set<UInt32>,
        ownFramesInCG: [CGRect],
        ownBundleID: String,
        ownPID: Int32
    ) -> DetachedScanPayload {
        // 先采集 AX 项，再紧接着采 CGWindowList，缩短两次采样间的时间差
        let axRecords = accessibilityTrusted
            ? collectAXExtraMenuBarItems(workspaceApps: workspaceApps)
            : []

        guard !Task.isCancelled else {
            return DetachedScanPayload(items: [], axElementsByKey: [:], primaryTriggerMinX: nil)
        }

        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return DetachedScanPayload(items: [], axElementsByKey: [:], primaryTriggerMinX: nil)
        }

        // 先收集全部处于主屏 Quartz 顶边 Y 带（minY ∈ [-60, 10]）的 Layer 25 窗口
        var primaryBandWindows: [RawLayer25Window] = []
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 25 else {
                continue
            }
            guard let windowNumber = entry[kCGWindowNumber as String] as? Int,
                  let wid = UInt32(exactly: windowNumber) else {
                continue
            }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            // M0 避坑 #2：minY 放宽至 [-60, 10] 以兼容 _HIHideMenuBar=1 隐藏态（y = -33）
            let height = Double(bounds.height)
            let width = Double(bounds.width)
            let minY = Double(bounds.minY)
            guard height >= 18.0 && height <= 45.0 && width > 0.0 && minY >= -60.0 && minY <= 10.0 else {
                continue
            }

            let ownerPID = Int32((entry[kCGWindowOwnerPID as String] as? Int) ?? 0)
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let cgWindowName = entry[kCGWindowName as String] as? String
            let isOnscreen = Self.parseWindowIsOnscreen(entry)
            primaryBandWindows.append(
                RawLayer25Window(
                    windowID: wid,
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    cgWindowName: cgWindowName,
                    bounds: bounds,
                    isOnscreen: isOnscreen
                )
            )
        }

        guard let primaryFrame = primaryScreenFrame else {
            return DetachedScanPayload(items: [], axElementsByKey: [:], primaryTriggerMinX: nil)
        }

        // 定位主屏超宽幕布（width >= 1000 且 maxX 落在主屏水平区间）
        let primaryCurtain = primaryBandWindows.first { win in
            Double(win.bounds.width) >= 1000.0
                && Double(win.bounds.maxX) >= Double(primaryFrame.minX) - 2.0
                && Double(win.bounds.maxX) <= Double(primaryFrame.maxX) + 4.0
        }

        // 计算主屏基准 `primaryTriggerMinX`（三步确定性解析：主屏直接取值 → 主屏精确名匹配 → 跨屏右缘等距换算）
        let primaryTriggerMinX = resolvePrimaryTriggerMinX(
            primaryFrame: primaryFrame,
            activeTriggerFrame: activeTriggerFrame,
            activeScreenFrame: activeScreenFrame,
            primaryBandWindows: primaryBandWindows
        )

        // 严格隔离横向并排外接屏：仅保留 midX 落主屏内的项 + 紧贴主屏超宽幕布向左连续的隐藏图标链（相邻间距 <= 8pt）
        let isolatedWindows = isolatePrimaryScreenWindows(
            primaryBandWindows: primaryBandWindows,
            primaryFrame: primaryFrame,
            primaryCurtain: primaryCurtain
        )

        var rawItems: [RawScannedMenuBarItem] = []
        var axElementByWindowID: [UInt32: AXUIElement] = [:]
        let lowerOwnBundleID = ownBundleID.lowercased()
        let workspaceNameByBundle: [String: String] = Dictionary(
            workspaceApps.compactMap { app -> (String, String)? in
                guard let bundle = app.bundleIdentifier, !bundle.isEmpty,
                      let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                    return nil
                }
                return (bundle, name)
            },
            uniquingKeysWith: { first, _ in first }
        )

        for win in isolatedWindows {
            let wid = win.windowID
            let bounds = win.bounds
            let width = Double(bounds.width)

            // 四重硬过滤：排除超宽幕布占位窗（>= 1000pt）、自身窗口 ID、自身 PID、cgWindowName 含 com.bardeck. 及几何匹配项
            if width >= 1000.0 || ownWindowIDs.contains(wid) || win.ownerPID == ownPID {
                continue
            }
            if let cgName = win.cgWindowName, cgName.lowercased().contains("com.bardeck.") {
                continue
            }
            let matchesOwnFrame = ownFramesInCG.contains { ownFrame in
                abs(Double(bounds.minX - ownFrame.minX)) <= 4.0
                    && abs(Double(bounds.width - ownFrame.width)) <= 4.0
                    && abs(Double(bounds.minY - ownFrame.minY)) <= 45.0
            }
            if matchesOwnFrame {
                continue
            }

            // 严逻辑 #4：仅通过 AXExtrasMenuBar 中心对齐唯一匹配，或由 Control Center cgWindowName 还原第三方 Bundle ID
            let matchedAX = findUniqueAXMatch(for: bounds, in: axRecords)
            if let matchedBundle = matchedAX?.bundleIdentifier,
               matchedBundle.lowercased() == lowerOwnBundleID || matchedBundle.lowercased().contains("com.bardeck.") {
                continue
            }

            if let axElement = matchedAX?.element {
                axElementByWindowID[wid] = axElement
            }

            var resolvedBundleID = matchedAX?.bundleIdentifier
            var resolvedDisplayName = matchedAX?.appDisplayName
            let isCCOwner = (win.ownerName == "Control Center" || win.ownerName == "ControlCenter")
            if matchedAX == nil && isCCOwner {
                if let extractedBundle = SectionReconciler.extractThirdPartyBundleID(
                    fromCGWindowName: win.cgWindowName,
                    ownBundleID: ownBundleID
                ) {
                    resolvedBundleID = extractedBundle
                    resolvedDisplayName = workspaceNameByBundle[extractedBundle]
                }
            }

            rawItems.append(
                RawScannedMenuBarItem(
                    windowID: wid,
                    ownerPID: matchedAX?.pid ?? win.ownerPID,
                    ownerName: win.ownerName,
                    bundleIdentifier: resolvedBundleID,
                    cgWindowName: win.cgWindowName,
                    axTitle: matchedAX?.axTitle,
                    axIdentifier: matchedAX?.axIdentifier,
                    appDisplayName: resolvedDisplayName,
                    bounds: bounds
                )
            )
        }

        let normalized = SectionReconciler.normalize(rawItems: rawItems)
        var axByKey: [String: AXUIElement] = [:]
        for item in normalized {
            if let axElement = axElementByWindowID[item.windowID] {
                axByKey[item.itemKey] = axElement
            }
        }

        return DetachedScanPayload(
            items: normalized,
            axElementsByKey: axByKey,
            primaryTriggerMinX: primaryTriggerMinX
        )
    }

    private nonisolated static func parseWindowIsOnscreen(_ entry: [String: Any]) -> Bool {
        if let boolVal = entry[kCGWindowIsOnscreen as String] as? Bool {
            return boolVal
        }
        if let intVal = entry[kCGWindowIsOnscreen as String] as? Int {
            return intVal == 1
        }
        return false
    }

    /// 判断 AppKit 坐标系下的 `triggerFrame` 是否真实属于目标屏顶部菜单栏带（兼容自动隐藏收起态 `midY ≈ maxY + 16.5`，排除下方副屏）
    private nonisolated static func isTriggerFrame(_ triggerFrame: CGRect, onMenuBarOf screenFrame: CGRect) -> Bool {
        let midX = Double(triggerFrame.midX)
        let midY = Double(triggerFrame.midY)
        return midX >= Double(screenFrame.minX)
            && midX <= Double(screenFrame.maxX)
            && midY >= Double(screenFrame.maxY) - 60.0
            && midY <= Double(screenFrame.maxY) + 60.0
    }

    /// 解析主屏基准 `primaryTriggerMinX`（绝不拿外接屏触发坐标直接比主屏图标，不做启发式宽度猜测）
    private nonisolated static func resolvePrimaryTriggerMinX(
        primaryFrame: CGRect,
        activeTriggerFrame: CGRect?,
        activeScreenFrame: CGRect?,
        primaryBandWindows: [RawLayer25Window]
    ) -> Double? {
        // ① 当前 activeTriggerFrame 真实落在主屏顶部菜单栏带内，直接取其 minX
        if let activeTrigger = activeTriggerFrame,
           isTriggerFrame(activeTrigger, onMenuBarOf: primaryFrame) {
            return Double(activeTrigger.minX)
        }

        // ② 仅凭主屏 Layer 25 内精确 `com.bardeck.statusitem.trigger` 名称匹配（不做宽度猜测）
        let onPrimaryWindows = primaryBandWindows.filter { win in
            let midX = Double(win.bounds.midX)
            return midX >= Double(primaryFrame.minX) && midX <= Double(primaryFrame.maxX)
        }
        if let namedTrigger = onPrimaryWindows.first(where: {
            $0.cgWindowName?.lowercased().contains("com.bardeck.statusitem.trigger") == true
        }) {
            return Double(namedTrigger.bounds.minX)
        }

        // ③ 仅当 activeScreenFrame 真实包含 activeTriggerFrame（含顶部菜单栏 Y 带）时，执行跨屏右缘等距换算
        if let activeScreen = activeScreenFrame,
           let activeTrigger = activeTriggerFrame,
           isTriggerFrame(activeTrigger, onMenuBarOf: activeScreen) {
            return Double(primaryFrame.maxX) - (Double(activeScreen.maxX) - Double(activeTrigger.minX))
        }
        return nil
    }

    /// 严格隔离横向并排外接屏：仅保留 `midX` 落主屏内的项 + 紧贴主屏幕布 `minX` 向左连续（间距 <= 8pt）的隐藏链
    private nonisolated static func isolatePrimaryScreenWindows(
        primaryBandWindows: [RawLayer25Window],
        primaryFrame: CGRect,
        primaryCurtain: RawLayer25Window?
    ) -> [RawLayer25Window] {
        let primaryMinX = Double(primaryFrame.minX)
        let primaryMaxX = Double(primaryFrame.maxX)
        var keptIDs: Set<UInt32> = []

        for win in primaryBandWindows {
            let midX = Double(win.bounds.midX)
            if midX >= primaryMinX && midX <= primaryMaxX {
                keptIDs.insert(win.windowID)
            }
        }

        if let curtain = primaryCurtain {
            let leftOfCurtain = primaryBandWindows
                .filter { Double($0.bounds.width) < 1000.0 && Double($0.bounds.maxX) <= Double(curtain.bounds.minX) + 4.0 }
                .sorted { Double($0.bounds.maxX) > Double($1.bounds.maxX) }

            var chainLeftEdge = Double(curtain.bounds.minX)
            for candidate in leftOfCurtain {
                let gap = chainLeftEdge - Double(candidate.bounds.maxX)
                if gap <= 8.0 && gap >= -6.0 {
                    keptIDs.insert(candidate.windowID)
                    chainLeftEdge = min(chainLeftEdge, Double(candidate.bounds.minX))
                } else if gap > 8.0 {
                    // 遇到断链即停止，杜绝串入横向并排外接屏的其他隐藏链
                    break
                }
            }
        }

        return primaryBandWindows.filter { keptIDs.contains($0.windowID) }
    }

    /// 合并主线程传入的运行中应用与 `proc_listpids` 当前用户后台代理进程，收集全部 `AXExtrasMenuBar` 项
    private nonisolated static func collectAXExtraMenuBarItems(
        workspaceApps: [WorkspaceAppSnapshot]
    ) -> [AXExtraItemRecord] {
        var workspaceByPID: [pid_t: WorkspaceAppSnapshot] = [:]
        var candidatePIDs: [pid_t] = []
        var seenPIDs: Set<pid_t> = []
        let currentPID = getpid()
        let currentUID = getuid()

        for app in workspaceApps {
            guard app.pid > 1 && app.pid != currentPID else { continue }
            workspaceByPID[app.pid] = app
            if seenPIDs.insert(app.pid).inserted {
                candidatePIDs.append(app.pid)
            }
        }

        for pid in enumerateCurrentUserPIDs(currentUID: currentUID, excluding: currentPID) {
            if seenPIDs.insert(pid).inserted {
                candidatePIDs.append(pid)
            }
        }

        var records: [AXExtraItemRecord] = []
        for pid in candidatePIDs {
            if Task.isCancelled {
                break
            }

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)

            var extrasRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &extrasRef)
            guard err == .success, let extrasRef else {
                continue
            }
            guard CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else {
                continue
            }
            let extrasBar = unsafeBitCast(extrasRef, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(extrasBar, Self.axMessagingTimeoutSeconds)

            var childrenRef: CFTypeRef?
            let childrenErr = AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenRef)
            guard childrenErr == .success, let children = childrenRef as? [AXUIElement], !children.isEmpty else {
                continue
            }

            let snapshot = workspaceByPID[pid]
            let bundleID = snapshot?.bundleIdentifier ?? resolveBundleIdentifier(forPID: pid)
            let displayName = snapshot?.localizedName ?? resolveProcessName(forPID: pid)

            for child in children {
                // 对每个子元素同样设置短超时，避免个别无响应子控件拖挂整个扫描
                AXUIElementSetMessagingTimeout(child, Self.axMessagingTimeoutSeconds)
                guard let frame = readAXFrame(of: child), frame.width > 0 else {
                    continue
                }
                let title = readAXString(child, attribute: kAXTitleAttribute)
                let identifier = readAXString(child, attribute: kAXIdentifierAttribute)
                records.append(
                    AXExtraItemRecord(
                        pid: pid,
                        bundleIdentifier: bundleID,
                        appDisplayName: displayName,
                        axTitle: title,
                        axIdentifier: identifier,
                        frame: frame,
                        element: child
                    )
                )
            }
        }

        return records
    }

    /// 枚举当前用户的全部存活进程 PID（仅筛当前 UID 且排除系统内核/自身进程）
    private nonisolated static func enumerateCurrentUserPIDs(currentUID: uid_t, excluding selfPID: pid_t) -> [pid_t] {
        let initialBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialBytes > 0 else {
            return []
        }
        let capacity = Int(initialBytes) / MemoryLayout<pid_t>.stride + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &pids,
            Int32(pids.count * MemoryLayout<pid_t>.stride)
        )
        guard actualBytes > 0 else {
            return []
        }

        let count = Int(actualBytes) / MemoryLayout<pid_t>.stride
        var result: [pid_t] = []
        result.reserveCapacity(count)

        for idx in 0..<count {
            let pid = pids[idx]
            guard pid > 1 && pid != selfPID else { continue }
            var bsdInfo = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, size)
            if ret == size && bsdInfo.pbi_uid == currentUID {
                result.append(pid)
            }
        }
        return result
    }

    private nonisolated static func resolveBundleIdentifier(forPID pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let execPath = String(cString: pathBuffer)
        let execURL = URL(fileURLWithPath: execPath)

        var current = execURL.deletingLastPathComponent()
        while current.path != "/" {
            if current.pathExtension == "app" {
                return Bundle(url: current)?.bundleIdentifier
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    private nonisolated static func resolveProcessName(forPID pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let execURL = URL(fileURLWithPath: String(cString: pathBuffer))
        let name = execURL.lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// 基于实测中心对齐规则的 AX 唯一匹配（兼容 Rex/Chrome 对称内边距与自动隐藏菜单栏 Y 偏移，并防垂直副屏同 X 碰撞）
    private nonisolated static func findUniqueAXMatch(
        for bounds: CGRect,
        in records: [AXExtraItemRecord]
    ) -> AXExtraItemRecord? {
        let candidates = records.filter { record in
            let centerDelta = abs(Double(record.frame.midX - bounds.midX))
            let minYDelta = abs(Double(record.frame.minY - bounds.minY))
            let axWidth = Double(record.frame.width)
            let cgWidth = Double(bounds.width)
            return centerDelta <= Self.axMatchTolerance
                && minYDelta <= 60.0
                && axWidth >= cgWidth - 18.0
                && axWidth <= cgWidth + 4.0
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private nonisolated static func readAXFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        let posVal = unsafeBitCast(posRef, to: AXValue.self)
        let sizeVal = unsafeBitCast(sizeRef, to: AXValue.self)
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private nonisolated static func readAXString(_ element: AXUIElement, attribute: String) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }
}
