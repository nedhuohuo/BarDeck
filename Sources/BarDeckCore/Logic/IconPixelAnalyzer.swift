import CoreGraphics
import Foundation

/// 内存 RGBA 像素分析指标（用于空白帧判定与回归单测）
public struct IconPixelMetrics: Equatable, Sendable {
    public let nonTransparentRatio: Double
    public let lumaStdDev: Double

    public init(nonTransparentRatio: Double, lumaStdDev: Double) {
        self.nonTransparentRatio = nonTransparentRatio
        self.lumaStdDev = lumaStdDev
    }

    /// 沿用 M0 PoC 实测阈值：非透明像素占比 >= 1% 且中性灰合成亮度标准差 >= 2.0 为有效图标帧
    public var isValidIconFrame: Bool {
        nonTransparentRatio >= 0.01 && lumaStdDev >= 2.0
    }
}

/// 纯内存 Premultiplied RGBA 像素空白帧判定器：
/// 将每个像素合成到中性灰 `(128, 128, 128)` 底色上再计算亮度标准差，
/// 确保全透明帧方差为 0，而浅色模式纯黑模板图与深色模式纯白模板图均具显著方差不被误判为空白。
public enum IconPixelAnalyzer {
    public static func analyzePremultipliedRGBA(
        bytes: UnsafeBufferPointer<UInt8>,
        pixelCount: Int
    ) -> IconPixelMetrics {
        guard pixelCount > 0, bytes.count >= pixelCount * 4 else {
            return IconPixelMetrics(nonTransparentRatio: 0.0, lumaStdDev: 0.0)
        }

        var nonTransparentCount = 0
        var lumaSum = 0.0
        var lumaSqSum = 0.0

        for idx in 0..<pixelCount {
            let offset = idx * 4
            let rPre = Double(bytes[offset])
            let gPre = Double(bytes[offset + 1])
            let bPre = Double(bytes[offset + 2])
            let alphaByte = bytes[offset + 3]

            if alphaByte > 10 {
                nonTransparentCount += 1
            }

            // Premultiplied alpha 合成至中性灰 (128, 128, 128) 底面
            let invAlpha = 1.0 - (Double(alphaByte) / 255.0)
            let rComp = rPre + 128.0 * invAlpha
            let gComp = gPre + 128.0 * invAlpha
            let bComp = bPre + 128.0 * invAlpha
            let luma = 0.299 * rComp + 0.587 * gComp + 0.114 * bComp

            lumaSum += luma
            lumaSqSum += luma * luma
        }

        let total = Double(pixelCount)
        let ratio = Double(nonTransparentCount) / total
        let mean = lumaSum / total
        let variance = max(0.0, (lumaSqSum / total) - (mean * mean))
        return IconPixelMetrics(nonTransparentRatio: ratio, lumaStdDev: sqrt(variance))
    }

    public static func analyzePremultipliedRGBA(bytes: [UInt8], pixelCount: Int) -> IconPixelMetrics {
        bytes.withUnsafeBufferPointer { buffer in
            analyzePremultipliedRGBA(bytes: buffer, pixelCount: pixelCount)
        }
    }

    /// 自动裁剪抓图左右纯透明留白（仅裁水平透明边，绝不裁剪高度与前景/未读角标文字）：
    /// - 全程在 `buffer.withUnsafeMutableBytes` 内完成 RGBA 采样，无临时指针逃逸；
    /// - 寻找最左/最右非透明列（`alpha >= 8`），左右各留 `horizontalPaddingPt` 呼吸边并夹紧至 `[0, width]`；
    /// - 全透明或 `cropping` 失败时安全原样返回原始图像与逻辑尺寸。
    public static func trimHorizontalTransparentMargins(
        cgImage: CGImage,
        scale: Double,
        horizontalPaddingPt: Double = 2.0
    ) -> (image: CGImage, logicalWidth: Double, logicalHeight: Double) {
        let effectiveScale = (scale.isFinite && scale > 0.0) ? scale : 1.0
        let width = cgImage.width
        let height = cgImage.height
        let fallbackLogicalWidth = Double(width) / effectiveScale
        let fallbackLogicalHeight = Double(height) / effectiveScale

        guard width > 0, height > 0 else {
            return (cgImage, fallbackLogicalWidth, fallbackLogicalHeight)
        }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let boundsX: (minX: Int, maxX: Int)? = buffer.withUnsafeMutableBytes { rawBuffer -> (Int, Int)? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }

            let drawRect = CGRect(x: 0, y: 0, width: width, height: height)
            context.clear(drawRect)
            context.draw(cgImage, in: drawRect)

            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var foundMinX = width
            var foundMaxX = -1

            for y in 0..<height {
                let rowBase = y * bytesPerRow
                for x in 0..<width {
                    let alpha = bytes[rowBase + x * 4 + 3]
                    if alpha >= 8 {
                        if x < foundMinX { foundMinX = x }
                        if x > foundMaxX { foundMaxX = x }
                    }
                }
            }

            guard foundMaxX >= foundMinX else {
                return nil
            }
            return (foundMinX, foundMaxX)
        }

        guard let boundsX else {
            return (cgImage, fallbackLogicalWidth, fallbackLogicalHeight)
        }

        let padPx = max(0, Int(ceil(max(0.0, horizontalPaddingPt) * effectiveScale)))
        let cropStartX = max(0, boundsX.minX - padPx)
        let cropEndX = min(width, boundsX.maxX + 1 + padPx)
        let cropWidth = cropEndX - cropStartX

        guard cropWidth > 0, cropWidth < width else {
            return (cgImage, fallbackLogicalWidth, fallbackLogicalHeight)
        }

        let cropRect = CGRect(x: cropStartX, y: 0, width: cropWidth, height: height)
        guard let cropped = cgImage.cropping(to: cropRect) else {
            return (cgImage, fallbackLogicalWidth, fallbackLogicalHeight)
        }

        return (
            image: cropped,
            logicalWidth: Double(cropped.width) / effectiveScale,
            logicalHeight: Double(cropped.height) / effectiveScale
        )
    }
}
