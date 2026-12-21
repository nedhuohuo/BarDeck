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

/// 按需并发单帧抓图服务：
/// - 严格零 `SCStream` 常驻录屏流，仅调用 `SCScreenshotManager.captureImage`
/// - 严格零磁盘写入，所有图像仅存内存
/// - 遇 `_HIHideMenuBar=1` 自动隐藏态先短暂唤出菜单栏，再用 `withTaskGroup` 并发抓取所有二级栏项后立即复原光标
@MainActor
final class IconCaptureService {
    private let permissionService: PermissionService
    private(set) var cache: [String: CapturedMenuBarIcon] = [:]

    init(permissionService: PermissionService) {
        self.permissionService = permissionService
    }

    /// 收起二级悬浮条或退出时立即释放全部内存图像引用
    func clearCache() {
        cache.removeAll()
    }

    /// 并发单帧抓取指定 `.secondary` 状态栏图标集合，更新纯内存缓存并返回最新映射
    func captureSecondaryItems(
        _ items: [ScannedMenuBarItem],
        geometry: ScreenMenuBarGeometry
    ) async -> [String: CapturedMenuBarIcon] {
        guard !items.isEmpty else {
            cache.removeAll()
            return [:]
        }
        guard permissionService.isScreenRecordingGranted() else {
            cache.removeAll()
            return [:]
        }

        let revealToken = await permissionService.ensureMenuBarRevealedIfNeeded(geometry: geometry, timeoutMs: 350)
        defer {
            permissionService.restoreCursor(from: revealToken)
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
            let failedMap = buildFallbackResults(for: items, state: .failed)
            cache = failedMap
            return failedMap
        }

        let scale = max(1.0, geometry.backingScaleFactor)
        var capturedResults: [String: CapturedMenuBarIcon] = [:]

        await withTaskGroup(of: CapturedMenuBarIcon.self) { group in
            for item in items {
                let matchedWindow = shareableWindows[item.windowID]
                let logicalWidth = max(18.0, Double(item.bounds.width))
                let logicalHeight = max(18.0, Double(item.bounds.height))
                let itemKey = item.itemKey

                group.addTask {
                    await Self.captureSingleIcon(
                        itemKey: itemKey,
                        scWindow: matchedWindow,
                        logicalWidth: logicalWidth,
                        logicalHeight: logicalHeight,
                        scale: scale
                    )
                }
            }

            for await icon in group {
                capturedResults[icon.itemKey] = icon
            }
        }

        cache = capturedResults
        return capturedResults
    }

    private func buildFallbackResults(
        for items: [ScannedMenuBarItem],
        state: IconCaptureState
    ) -> [String: CapturedMenuBarIcon] {
        var results: [String: CapturedMenuBarIcon] = [:]
        for item in items {
            results[item.itemKey] = CapturedMenuBarIcon(
                itemKey: item.itemKey,
                image: nil,
                logicalWidth: max(18.0, Double(item.bounds.width)),
                logicalHeight: max(18.0, Double(item.bounds.height)),
                state: state
            )
        }
        return results
    }

    /// 单个窗口的单帧独立抓图与内存空白帧校验（无任何文件写入）
    private nonisolated static func captureSingleIcon(
        itemKey: String,
        scWindow: SCWindow?,
        logicalWidth: Double,
        logicalHeight: Double,
        scale: Double
    ) async -> CapturedMenuBarIcon {
        guard let scWindow else {
            return CapturedMenuBarIcon(
                itemKey: itemKey,
                image: nil,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                state: .blankFallback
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
            return CapturedMenuBarIcon(
                itemKey: itemKey,
                image: isValid ? cgImage : nil,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                state: isValid ? .valid : .blankFallback
            )
        } catch {
            return CapturedMenuBarIcon(
                itemKey: itemKey,
                image: nil,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                state: .blankFallback
            )
        }
    }

    /// 纯内存 RGBA 像素统计：非透明像素占比 >= 1% 且亮度标准差 >= 2.0 判定为有效非空白图标帧
    private nonisolated static func isNonBlankIconImage(_ image: CGImage) -> Bool {
        let width = min(image.width, 96)
        let height = min(image.height, 48)
        guard width > 0 && height > 0 else {
            return false
        }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let totalPixels = width * height
        var nonTransparentCount = 0
        var lumaSum = 0.0
        var lumaSqSum = 0.0

        for idx in 0..<totalPixels {
            let base = idx * 4
            let alpha = buffer[base + 3]
            if alpha >= 16 {
                nonTransparentCount += 1
            }
            let r = Double(buffer[base])
            let g = Double(buffer[base + 1])
            let b = Double(buffer[base + 2])
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumaSum += luma
            lumaSqSum += luma * luma
        }

        let ratio = Double(nonTransparentCount) / Double(totalPixels)
        let mean = lumaSum / Double(totalPixels)
        let variance = max(0.0, (lumaSqSum / Double(totalPixels)) - (mean * mean))
        let stdDev = sqrt(variance)

        return ratio >= 0.01 && stdDev >= 2.0
    }
}
