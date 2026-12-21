import AppKit
import BarDeckCore
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// 单个状态栏图标的内存单帧抓图结果（严禁落盘，随悬浮条收起/刷新即时释放）
struct CapturedMenuBarIcon {
    let itemKey: String
    let image: CGImage?
    let logicalWidth: Double
    let logicalHeight: Double
    let state: IconCaptureState
}

/// 单帧抓图任务返回载体（携带是否触发了屏幕录制权限拒绝信号）
private struct SingleFrameCaptureOutcome {
    let icon: CapturedMenuBarIcon
    let isPermissionDeniedError: Bool
}

/// 按需并发单帧抓图服务：
/// - 严格零 `SCStream` 常驻录屏流，仅调用 `SCScreenshotManager.captureImage`
/// - 严格零磁盘写入，所有图像仅存内存
/// - 单飞串行化保护，杜绝并发抓图互相踩踏自动隐藏光标位置与迟到回写缓存
@MainActor
final class IconCaptureService {
    private nonisolated static let singleFrameTimeoutNs: UInt64 = 300_000_000
    private nonisolated static let batchTimeoutNs: UInt64 = 900_000_000

    /// 当 ScreenCaptureKit 返回 TCC 拒绝/权限异常时回调通知协调器立即复检权限态
    var onPermissionDenied: (() -> Void)?

    private let permissionService: PermissionService
    private(set) var cache: [String: CapturedMenuBarIcon] = [:]
    private var inFlightCaptureTask: Task<[String: CapturedMenuBarIcon]?, Never>?
    private var inFlightTaskToken: UInt64 = 0
    private var captureGeneration: UInt64 = 0

    init(permissionService: PermissionService) {
        self.permissionService = permissionService
    }

    /// 取消任何在途抓图任务（不提前清空句柄，统一由运行中任务在光标复原完成后自行清零，防新抓图抢跑踩光标）
    func cancelInFlightCapture() {
        captureGeneration &+= 1
        inFlightCaptureTask?.cancel()
    }

    /// 收起二级悬浮条或退出时取消在途抓图并立即释放全部内存图像引用
    func clearCache() {
        cancelInFlightCapture()
        cache.removeAll()
    }

    /// 返回当前所有物理屏幕中最左侧边界 `minX`（用于统一判定状态栏项是否在屏内）
    static func leftmostDisplayMinX() -> Double {
        NSScreen.screens.map { Double($0.frame.minX) }.min() ?? 0.0
    }

    /// 单飞并发单帧抓取指定状态栏图标集合中的在屏项；被取消时返回 `nil` 且绝不回写缓存。
    /// - 严格跳过已推至所有物理屏幕之外的离屏窗口，彻底消除无意义的 `-3811` 报错刷屏。
    /// - `allowCursorReveal`: 仅在屏预抓或手动刷新时为 `true`。
    func captureSecondaryItems(
        _ items: [ScannedMenuBarItem],
        geometry: ScreenMenuBarGeometry,
        allowCursorReveal: Bool = true,
        batchTimeoutMs: Int = 900
    ) async -> [String: CapturedMenuBarIcon]? {
        // 循环取消并等待全部前序在途抓图完成光标复原，杜绝并发抓图互相踩踏光标
        while let previousTask = inFlightCaptureTask {
            captureGeneration &+= 1
            previousTask.cancel()
            _ = await previousTask.value
        }

        guard !Task.isCancelled else {
            return nil
        }
        guard permissionService.isScreenRecordingGranted() else {
            cache.removeAll()
            return [:]
        }

        let leftmostMinX = Self.leftmostDisplayMinX()
        let onScreenItems = items.filter { Double($0.bounds.maxX) > leftmostMinX }
        guard !onScreenItems.isEmpty else {
            return [:]
        }

        captureGeneration &+= 1
        let myGeneration = captureGeneration
        inFlightTaskToken &+= 1
        let myToken = inFlightTaskToken

        let task = Task<[String: CapturedMenuBarIcon]?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if self.inFlightTaskToken == myToken {
                    self.inFlightCaptureTask = nil
                }
            }
            return await self.performSingleFlightCapture(
                items: onScreenItems,
                geometry: geometry,
                generation: myGeneration,
                allowCursorReveal: allowCursorReveal,
                batchTimeoutMs: batchTimeoutMs
            )
        }
        inFlightCaptureTask = task
        return await task.value
    }

    /// 多屏互补单飞抓图：
    /// 对每个 `item` 按「无刘海宽屏 > 激活屏 > 其他分屏」候选列表依次单帧抓图，拿到首个非空白有效帧即短路返回。
    func captureItemsAcrossScreens(
        items: [ScannedMenuBarItem],
        candidatesByKey: [String: [CaptureWindowCandidate]],
        geometry: ScreenMenuBarGeometry,
        allowCursorReveal: Bool = true,
        batchTimeoutMs: Int = 900
    ) async -> [String: CapturedMenuBarIcon]? {
        while let previousTask = inFlightCaptureTask {
            captureGeneration &+= 1
            previousTask.cancel()
            _ = await previousTask.value
        }

        guard !Task.isCancelled else {
            return nil
        }
        guard permissionService.isScreenRecordingGranted() else {
            cache.removeAll()
            return [:]
        }
        guard !items.isEmpty else {
            return [:]
        }

        let leftmostMinX = Self.leftmostDisplayMinX()
        let primaryScreen = NSScreen.screens.first
        let primaryMinX = Double(primaryScreen?.frame.minX ?? 0.0)
        let primaryScale = Double(max(1.0, primaryScreen?.backingScaleFactor ?? 1.0))
        let primaryIsWideNonNotch = (primaryScreen?.auxiliaryTopLeftArea == nil
            && Double(primaryScreen?.frame.width ?? 0.0) >= 1200.0)

        // 为每个 item 整理过滤掉离屏项后的有序候选列表；主屏兜底候选严格使用主屏真实 DPI 与主屏 minX 在屏判定
        var filteredCandidatesByKey: [String: [CaptureWindowCandidate]] = [:]
        for item in items {
            let externalCandidates = (candidatesByKey[item.itemKey] ?? [])
                .filter { Double($0.bounds.maxX) > leftmostMinX }
            var combined = externalCandidates
            if Double(item.bounds.maxX) > primaryMinX,
               !combined.contains(where: { $0.windowID == item.windowID }) {
                combined.append(
                    CaptureWindowCandidate(
                        windowID: item.windowID,
                        bounds: item.bounds,
                        backingScaleFactor: primaryScale,
                        isWideNonNotch: primaryIsWideNonNotch,
                        isActiveScreen: false
                    )
                )
            }
            if !combined.isEmpty {
                filteredCandidatesByKey[item.itemKey] = combined
            }
        }

        guard !filteredCandidatesByKey.isEmpty else {
            return [:]
        }

        captureGeneration &+= 1
        let myGeneration = captureGeneration
        inFlightTaskToken &+= 1
        let myToken = inFlightTaskToken

        let task = Task<[String: CapturedMenuBarIcon]?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if self.inFlightTaskToken == myToken {
                    self.inFlightCaptureTask = nil
                }
            }
            return await self.performMultiScreenSingleFlightCapture(
                items: items,
                candidatesByKey: filteredCandidatesByKey,
                geometry: geometry,
                generation: myGeneration,
                allowCursorReveal: allowCursorReveal,
                batchTimeoutMs: batchTimeoutMs
            )
        }
        inFlightCaptureTask = task
        return await task.value
    }

    private func performMultiScreenSingleFlightCapture(
        items: [ScannedMenuBarItem],
        candidatesByKey: [String: [CaptureWindowCandidate]],
        geometry: ScreenMenuBarGeometry,
        generation: UInt64,
        allowCursorReveal: Bool,
        batchTimeoutMs: Int
    ) async -> [String: CapturedMenuBarIcon]? {
        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        let revealToken: MenuBarRevealToken
        if allowCursorReveal {
            revealToken = await permissionService.ensureMenuBarRevealedIfNeeded(geometry: geometry, timeoutMs: 350)
        } else {
            revealToken = MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }
        defer {
            permissionService.restoreCursor(from: revealToken)
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        let shareableWindows: [UInt32: SCWindow]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            var windowMap: [UInt32: SCWindow] = [:]
            for scWin in content.windows {
                windowMap[scWin.windowID] = scWin
            }
            shareableWindows = windowMap
        } catch {
            let nsError = error as NSError
            NSLog(
                "BarDeck SCShareableContent failed: domain=%@ code=%ld desc=%@",
                nsError.domain,
                nsError.code,
                nsError.localizedDescription
            )
            if Self.isPermissionError(error) {
                onPermissionDenied?()
            }
            guard !Task.isCancelled, generation == captureGeneration else {
                return nil
            }
            return [:]
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        var capturedResults: [String: CapturedMenuBarIcon] = [:]
        var hitPermissionError = false
        let effectiveTimeoutSeconds = Double(max(100, batchTimeoutMs)) / 1000.0
        let batchDeadline = Date().addingTimeInterval(effectiveTimeoutSeconds)

        await withTaskGroup(of: SingleFrameCaptureOutcome.self) { group in
            for item in items {
                guard let candidates = candidatesByKey[item.itemKey], !candidates.isEmpty else { continue }
                let itemKey = item.itemKey
                let candidatePairs: [(candidate: CaptureWindowCandidate, scWindow: SCWindow)] = candidates.compactMap { cand in
                    guard let win = shareableWindows[cand.windowID] else { return nil }
                    return (cand, win)
                }
                guard !candidatePairs.isEmpty else { continue }

                group.addTask {
                    var lastOutcome = SingleFrameCaptureOutcome(
                        icon: CapturedMenuBarIcon(
                            itemKey: itemKey,
                            image: nil,
                            logicalWidth: Double(item.bounds.width),
                            logicalHeight: Double(item.bounds.height),
                            state: .blankFallback
                        ),
                        isPermissionDeniedError: false
                    )
                    for pair in candidatePairs {
                        if Task.isCancelled { break }
                        let outcome = await Self.captureSingleIconWithTimeout(
                            itemKey: itemKey,
                            scWindow: pair.scWindow,
                            logicalWidth: Double(pair.candidate.bounds.width),
                            logicalHeight: Double(pair.candidate.bounds.height),
                            scale: max(1.0, pair.candidate.backingScaleFactor),
                            timeoutNs: Self.singleFrameTimeoutNs
                        )
                        if outcome.isPermissionDeniedError {
                            return outcome
                        }
                        if outcome.icon.state == .valid, outcome.icon.image != nil {
                            // 命中首个有效非空白帧即短路返回
                            return outcome
                        }
                        lastOutcome = outcome
                    }
                    return lastOutcome
                }
            }

            for await outcome in group {
                if outcome.isPermissionDeniedError {
                    hitPermissionError = true
                }
                if outcome.icon.state == .valid, outcome.icon.image != nil {
                    capturedResults[outcome.icon.itemKey] = outcome.icon
                }
                if Task.isCancelled || Date() >= batchDeadline {
                    group.cancelAll()
                    break
                }
            }
        }

        if hitPermissionError {
            onPermissionDenied?()
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }
        return capturedResults
    }

    /// 方案 A 纯内存缓存合并：
    /// - 仅写入 `state == .valid && image != nil` 的有效新帧，绝不用 `.blankFallback` 覆盖既有有效帧；
    /// - 仅保留 `retainingKeys` 集合内的在线/已知项，防止卸载或离线项长期占内存。
    @discardableResult
    func mergeValidCapturedIcons(
        _ newResults: [String: CapturedMenuBarIcon],
        retainingKeys validKeys: Set<String>
    ) -> [String: CapturedMenuBarIcon] {
        var merged: [String: CapturedMenuBarIcon] = [:]
        for (key, existing) in cache where validKeys.contains(key) {
            if existing.state == .valid, existing.image != nil {
                merged[key] = existing
            }
        }
        for (key, incoming) in newResults where validKeys.contains(key) {
            if incoming.state == .valid, incoming.image != nil {
                merged[key] = incoming
            }
        }
        cache = merged
        return merged
    }

    private func performSingleFlightCapture(
        items: [ScannedMenuBarItem],
        geometry: ScreenMenuBarGeometry,
        generation: UInt64,
        allowCursorReveal: Bool,
        batchTimeoutMs: Int
    ) async -> [String: CapturedMenuBarIcon]? {
        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        let revealToken: MenuBarRevealToken
        if allowCursorReveal {
            revealToken = await permissionService.ensureMenuBarRevealedIfNeeded(geometry: geometry, timeoutMs: 350)
        } else {
            revealToken = MenuBarRevealToken(didMoveCursor: false, savedCursorLocation: nil)
        }
        defer {
            permissionService.restoreCursor(from: revealToken)
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        let shareableWindows: [UInt32: SCWindow]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            var windowMap: [UInt32: SCWindow] = [:]
            for scWin in content.windows {
                windowMap[scWin.windowID] = scWin
            }
            shareableWindows = windowMap
        } catch {
            let nsError = error as NSError
            NSLog(
                "BarDeck SCShareableContent failed: domain=%@ code=%ld desc=%@",
                nsError.domain,
                nsError.code,
                nsError.localizedDescription
            )
            if Self.isPermissionError(error) {
                onPermissionDenied?()
            }
            guard !Task.isCancelled, generation == captureGeneration else {
                return nil
            }
            return [:]
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        let scale = max(1.0, geometry.backingScaleFactor)
        var capturedResults: [String: CapturedMenuBarIcon] = [:]
        var hitPermissionError = false
        let effectiveTimeoutSeconds = Double(max(100, batchTimeoutMs)) / 1000.0
        let batchDeadline = Date().addingTimeInterval(effectiveTimeoutSeconds)

        await withTaskGroup(of: SingleFrameCaptureOutcome.self) { group in
            for item in items {
                let matchedWindow = shareableWindows[item.windowID]
                let logicalWidth = Double(item.bounds.width)
                let logicalHeight = Double(item.bounds.height)
                let itemKey = item.itemKey

                group.addTask {
                    await Self.captureSingleIconWithTimeout(
                        itemKey: itemKey,
                        scWindow: matchedWindow,
                        logicalWidth: logicalWidth,
                        logicalHeight: logicalHeight,
                        scale: scale,
                        timeoutNs: Self.singleFrameTimeoutNs
                    )
                }
            }

            for await outcome in group {
                if outcome.isPermissionDeniedError {
                    hitPermissionError = true
                }
                if outcome.icon.state == .valid, outcome.icon.image != nil {
                    capturedResults[outcome.icon.itemKey] = outcome.icon
                }
                if Task.isCancelled || Date() >= batchDeadline {
                    group.cancelAll()
                    break
                }
            }
        }

        if hitPermissionError {
            onPermissionDenied?()
        }

        guard !Task.isCancelled, generation == captureGeneration else {
            return nil
        }

        return capturedResults
    }

    /// 单帧超时保护封装（避免单个窗口抓图挂起拖垮整批）
    private nonisolated static func captureSingleIconWithTimeout(
        itemKey: String,
        scWindow: SCWindow?,
        logicalWidth: Double,
        logicalHeight: Double,
        scale: Double,
        timeoutNs: UInt64
    ) async -> SingleFrameCaptureOutcome {
        guard !Task.isCancelled else {
            return SingleFrameCaptureOutcome(
                icon: CapturedMenuBarIcon(
                    itemKey: itemKey,
                    image: nil,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    state: .blankFallback
                ),
                isPermissionDeniedError: false
            )
        }

        let fallbackOutcome = SingleFrameCaptureOutcome(
            icon: CapturedMenuBarIcon(
                itemKey: itemKey,
                image: nil,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                state: .blankFallback
            ),
            isPermissionDeniedError: false
        )

        return await withTaskGroup(of: SingleFrameCaptureOutcome?.self) { group in
            group.addTask {
                await captureSingleIcon(
                    itemKey: itemKey,
                    scWindow: scWindow,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    scale: scale
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNs)
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallbackOutcome
        }
    }

    /// 单个窗口的单帧独立抓图与内存空白帧校验（无任何文件写入）
    private nonisolated static func captureSingleIcon(
        itemKey: String,
        scWindow: SCWindow?,
        logicalWidth: Double,
        logicalHeight: Double,
        scale: Double
    ) async -> SingleFrameCaptureOutcome {
        guard !Task.isCancelled, let scWindow, logicalWidth > 0.0, logicalHeight > 0.0 else {
            return SingleFrameCaptureOutcome(
                icon: CapturedMenuBarIcon(
                    itemKey: itemKey,
                    image: nil,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    state: .blankFallback
                ),
                isPermissionDeniedError: false
            )
        }

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = max(1, Int(ceil(logicalWidth * scale)))
        config.height = max(1, Int(ceil(logicalHeight * scale)))
        config.scalesToFit = false
        config.showsCursor = false
        config.backgroundColor = .clear

        do {
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let isValid = Self.isNonBlankIconImage(cgImage)
            if isValid {
                let trimmed = IconPixelAnalyzer.trimHorizontalTransparentMargins(
                    cgImage: cgImage,
                    scale: scale
                )
                return SingleFrameCaptureOutcome(
                    icon: CapturedMenuBarIcon(
                        itemKey: itemKey,
                        image: trimmed.image,
                        logicalWidth: trimmed.logicalWidth,
                        logicalHeight: trimmed.logicalHeight,
                        state: .valid
                    ),
                    isPermissionDeniedError: false
                )
            }
            return SingleFrameCaptureOutcome(
                icon: CapturedMenuBarIcon(
                    itemKey: itemKey,
                    image: nil,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    state: .blankFallback
                ),
                isPermissionDeniedError: false
            )
        } catch {
            let nsError = error as NSError
            NSLog(
                "BarDeck SCScreenshotManager captureImage failed (item=%@): domain=%@ code=%ld desc=%@",
                itemKey,
                nsError.domain,
                nsError.code,
                nsError.localizedDescription
            )
            return SingleFrameCaptureOutcome(
                icon: CapturedMenuBarIcon(
                    itemKey: itemKey,
                    image: nil,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    state: .blankFallback
                ),
                isPermissionDeniedError: Self.isPermissionError(error)
            )
        }
    }

    /// 判断 ScreenCaptureKit 错误是否源于 TCC 权限被拒绝或撤销
    private nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain {
            // SCStreamError.userDeclined = -3801
            return nsError.code == SCStreamError.userDeclined.rawValue
        }
        return false
    }

    /// 纯内存 RGBA 像素校验：
    /// 全部 CGContext 构造、绘制与读取严格包入 `withUnsafeMutableBytes` 作用域内（消灭临时指针逃逸 UB），
    /// 并委托 `BarDeckCore.IconPixelAnalyzer` 做中性灰 (128,128,128) 合成分析（浅色纯黑与深色纯白模板图均不误判）。
    private nonisolated static func isNonBlankIconImage(_ image: CGImage) -> Bool {
        let width = min(image.width, 96)
        let height = min(image.height, 48)
        let pixelCount = width * height
        guard width > 0 && height > 0 && pixelCount > 0 else {
            return false
        }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        return buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else {
                return false
            }
            guard let context = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }

            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.clear(rect)
            context.draw(image, in: rect)

            let typedBuffer = rawBuffer.bindMemory(to: UInt8.self)
            let metrics = IconPixelAnalyzer.analyzePremultipliedRGBA(
                bytes: UnsafeBufferPointer(typedBuffer),
                pixelCount: pixelCount
            )
            return metrics.isValidIconFrame
        }
    }
}
