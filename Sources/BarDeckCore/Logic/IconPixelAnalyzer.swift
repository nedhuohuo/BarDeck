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
}
