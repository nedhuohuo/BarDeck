import AppKit
import ApplicationServices
import BarDeckCore
import CoreGraphics
import Darwin
import Foundation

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

/// 单次 Layer 25 状态栏扫描产物（含用于 Tier 1 无闪屏点击的 AXUIElement 映射）
struct MenuBarScanOutput {
    let items: [ScannedMenuBarItem]
    let axElementsByKey: [String: AXUIElement]
    let appIconsByKey: [String: NSImage]
}

/// Layer 25 状态栏扫描器（合并 NSWorkspace 与 proc_listpids 后台进程 AX 归属，遵守 macOS 26.6.2 避坑规则 #1/#2）
@MainActor
final class MenuBarScanner {
    private static let axMatchTolerance: Double = 3.0

    /// 执行全量状态栏扫描，返回已生成稳定 `itemKey` 的在线项及对应的 `AXUIElement` 映射
    func scan(accessibilityTrusted: Bool) -> MenuBarScanOutput {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return MenuBarScanOutput(items: [], axElementsByKey: [:], appIconsByKey: [:])
        }

        let axRecords = accessibilityTrusted ? collectAXExtraMenuBarItems() : []
        var rawItems: [RawScannedMenuBarItem] = []
        var axElementByWindowID: [UInt32: AXUIElement] = [:]
        var pidByWindowID: [UInt32: pid_t] = [:]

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

            let matchedAX = findUniqueAXMatch(for: bounds, in: axRecords)

            var resolvedBundleID = matchedAX?.bundleIdentifier
            var resolvedDisplayName = matchedAX?.appDisplayName
            var resolvedPID: pid_t = matchedAX?.pid ?? ownerPID

            if resolvedBundleID == nil,
               ownerName != "ControlCenter",
               ownerName != "WindowServer",
               let runningApp = NSRunningApplication(processIdentifier: ownerPID) {
                resolvedBundleID = runningApp.bundleIdentifier
                resolvedDisplayName = runningApp.localizedName
                resolvedPID = ownerPID
            }

            if let axElement = matchedAX?.element {
                axElementByWindowID[wid] = axElement
            }
            pidByWindowID[wid] = resolvedPID

            rawItems.append(
                RawScannedMenuBarItem(
                    windowID: wid,
                    ownerPID: resolvedPID,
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
        var iconsByKey: [String: NSImage] = [:]
        for item in normalized {
            if let axElement = axElementByWindowID[item.windowID] {
                axByKey[item.itemKey] = axElement
            }
            let pid = pidByWindowID[item.windowID] ?? item.ownerPID
            if let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon {
                iconsByKey[item.itemKey] = icon
            } else if let bundleID = item.bundleIdentifier,
                      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                iconsByKey[item.itemKey] = NSWorkspace.shared.icon(forFile: url.path)
            }
        }

        return MenuBarScanOutput(
            items: normalized,
            axElementsByKey: axByKey,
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

    /// 合并 `NSWorkspace.shared.runningApplications` 与 `proc_listpids` 当前用户后台代理进程，收集全部 `AXExtrasMenuBar` 项
    private func collectAXExtraMenuBarItems() -> [AXExtraItemRecord] {
        var workspaceByPID: [pid_t: NSRunningApplication] = [:]
        var candidatePIDs: [pid_t] = []
        var seenPIDs: Set<pid_t> = []
        let currentPID = getpid()
        let currentUID = getuid()

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 1 && pid != currentPID else { continue }
            workspaceByPID[pid] = app
            if seenPIDs.insert(pid).inserted {
                candidatePIDs.append(pid)
            }
        }

        for pid in enumerateCurrentUserPIDs(currentUID: currentUID, excluding: currentPID) {
            if seenPIDs.insert(pid).inserted {
                candidatePIDs.append(pid)
            }
        }

        var records: [AXExtraItemRecord] = []
        for pid in candidatePIDs {
            let appElement = AXUIElementCreateApplication(pid)
            // 短超时保护，防止个别卡死后台进程阻塞整个状态栏扫描
            AXUIElementSetMessagingTimeout(appElement, 0.05)

            var extrasRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &extrasRef)
            guard err == .success, let extrasRef else {
                continue
            }
            guard CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else {
                continue
            }
            let extrasBar = unsafeBitCast(extrasRef, to: AXUIElement.self)

            var childrenRef: CFTypeRef?
            let childrenErr = AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenRef)
            guard childrenErr == .success, let children = childrenRef as? [AXUIElement], !children.isEmpty else {
                continue
            }

            let runningApp = workspaceByPID[pid] ?? NSRunningApplication(processIdentifier: pid)
            let bundleID = runningApp?.bundleIdentifier ?? resolveBundleIdentifier(forPID: pid)
            let displayName = runningApp?.localizedName ?? resolveProcessName(forPID: pid)

            for child in children {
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
    private func enumerateCurrentUserPIDs(currentUID: uid_t, excluding selfPID: pid_t) -> [pid_t] {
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

    private func resolveBundleIdentifier(forPID pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let execPath = String(cString: pathBuffer)
        let execURL = URL(fileURLWithPath: execPath)

        // 向上查找最近的 `.app` Bundle 目录
        var current = execURL.deletingLastPathComponent()
        while current.path != "/" {
            if current.pathExtension == "app" {
                return Bundle(url: current)?.bundleIdentifier
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    private func resolveProcessName(forPID pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let execURL = URL(fileURLWithPath: String(cString: pathBuffer))
        let name = execURL.lastPathComponent
        return name.isEmpty ? nil : name
    }

    private func findUniqueAXMatch(for bounds: CGRect, in records: [AXExtraItemRecord]) -> AXExtraItemRecord? {
        let candidates = records.filter { record in
            abs(Double(record.frame.minX - bounds.minX)) <= Self.axMatchTolerance
                && abs(Double(record.frame.width - bounds.width)) <= Self.axMatchTolerance
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func readAXFrame(of element: AXUIElement) -> CGRect? {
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

    private func readAXString(_ element: AXUIElement, attribute: String) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }
}
