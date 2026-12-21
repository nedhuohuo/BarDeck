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

/// 后台扫描阶段产物（携带原始 AX 元素映射，回主线程补全 `NSImage` 图标）
private struct DetachedScanPayload: @unchecked Sendable {
    let items: [ScannedMenuBarItem]
    let axElementsByKey: [String: AXUIElement]
}

/// 单次 Layer 25 状态栏扫描产物（含用于 Tier 1 无闪屏点击的 AXUIElement 映射）
struct MenuBarScanOutput {
    let items: [ScannedMenuBarItem]
    let axElementsByKey: [String: AXUIElement]
    let appIconsByKey: [String: NSImage]
}

/// Layer 25 状态栏扫描器：
/// - 耗时的 `proc_listpids` 与全进程 `AXExtrasMenuBar` 遍历完全脱离 `@MainActor` 执行，保障悬浮条首帧响应
/// - 为 `appElement`、`extrasBar` 与每个 `child` 统一设置 0.15s AX 短超时
/// - 严守严逻辑 #4：仅凭 `AXExtrasMenuBar` 唯一几何匹配或 Control Center 原生名归属，不按 `ownerPID` 猜归属
@MainActor
final class MenuBarScanner {
    private nonisolated static let axMatchTolerance: Double = 3.0
    nonisolated static let axMessagingTimeoutSeconds: Float = 0.15

    /// 异步执行全量状态栏扫描（后台线程枚举 Layer 25 + AX，并前置四重硬过滤排除 BarDeck 自身窗口）
    func scanAsync(
        accessibilityTrusted: Bool,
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
        let ownPID = Int32(getpid())

        let payload = await Task.detached(priority: .userInitiated) {
            Self.performDetachedScan(
                accessibilityTrusted: accessibilityTrusted,
                workspaceApps: workspaceApps,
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

            var resolvedIcon: NSImage?
            var resolvedLocalizedName: String?

            if let running = runningApps.first(where: { $0.bundleIdentifier == bundleID }) {
                resolvedIcon = running.icon
                if let name = running.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    resolvedLocalizedName = name
                }
            }

            if resolvedIcon == nil || resolvedLocalizedName == nil,
               let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                if resolvedIcon == nil {
                    resolvedIcon = NSWorkspace.shared.icon(forFile: appURL.path)
                }
                if resolvedLocalizedName == nil {
                    let rawDisplay = FileManager.default.displayName(atPath: appURL.path)
                    let stripped = rawDisplay.hasSuffix(".app")
                        ? String(rawDisplay.dropLast(4))
                        : rawDisplay
                    let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        resolvedLocalizedName = trimmed
                    }
                }
            }

            if let icon = resolvedIcon {
                iconsByKey[item.itemKey] = icon
            }

            if item.appName == bundleID, let localizedName = resolvedLocalizedName {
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
            appIconsByKey: iconsByKey
        )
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

    // MARK: - 后台线程核心扫描逻辑

    private nonisolated static func performDetachedScan(
        accessibilityTrusted: Bool,
        workspaceApps: [WorkspaceAppSnapshot],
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
            return DetachedScanPayload(items: [], axElementsByKey: [:])
        }

        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return DetachedScanPayload(items: [], axElementsByKey: [:])
        }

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

            // 四重硬过滤：排除超宽幕布占位窗（>= 1000pt）、自身窗口 ID、自身 PID、cgWindowName 含 com.bardeck. 及几何匹配项
            if width >= 1000.0 || ownWindowIDs.contains(wid) {
                continue
            }

            let ownerPID = Int32((entry[kCGWindowOwnerPID as String] as? Int) ?? 0)
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let cgWindowName = entry[kCGWindowName as String] as? String

            if ownerPID == ownPID {
                continue
            }
            if let cgName = cgWindowName, cgName.lowercased().contains("com.bardeck.") {
                continue
            }
            let matchesOwnFrame = ownFramesInCG.contains { ownFrame in
                abs(Double(bounds.minX - ownFrame.minX)) <= 4.0
                    && abs(Double(bounds.width - ownFrame.width)) <= 4.0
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
            let isCCOwner = (ownerName == "Control Center" || ownerName == "ControlCenter")
            if matchedAX == nil && isCCOwner {
                if let extractedBundle = SectionReconciler.extractThirdPartyBundleID(
                    fromCGWindowName: cgWindowName,
                    ownBundleID: ownBundleID
                ) {
                    resolvedBundleID = extractedBundle
                    resolvedDisplayName = workspaceNameByBundle[extractedBundle]
                }
            }

            rawItems.append(
                RawScannedMenuBarItem(
                    windowID: wid,
                    ownerPID: matchedAX?.pid ?? ownerPID,
                    ownerName: ownerName,
                    bundleIdentifier: resolvedBundleID,
                    cgWindowName: cgWindowName,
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

        return DetachedScanPayload(items: normalized, axElementsByKey: axByKey)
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
