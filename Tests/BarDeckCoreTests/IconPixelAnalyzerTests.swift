import BarDeckCore
import CoreGraphics
import XCTest

final class IconPixelAnalyzerTests: XCTestCase {
    func testLightModePureBlackTemplateIconIsValid() {
        let width = 32
        let height = 24
        let pixelCount = width * height
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)

        // 约 15% 像素为浅色模式纯黑不透明模板笔画 (R=0, G=0, B=0, A=255)，其余全透明
        let activePixels = pixelCount * 15 / 100
        for idx in 0..<activePixels {
            rgba[idx * 4 + 3] = 255
        }

        let metrics = IconPixelAnalyzer.analyzePremultipliedRGBA(bytes: rgba, pixelCount: pixelCount)
        XCTAssertTrue(metrics.isValidIconFrame)
        XCTAssertGreaterThanOrEqual(metrics.nonTransparentRatio, 0.14)
        XCTAssertGreaterThan(metrics.lumaStdDev, 30.0)
    }

    func testDarkModePureWhiteTemplateIconIsValid() {
        let width = 32
        let height = 24
        let pixelCount = width * height
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)

        // 约 15% 像素为深色模式纯白不透明模板笔画 (R=255, G=255, B=255, A=255)，其余全透明
        let activePixels = pixelCount * 15 / 100
        for idx in 0..<activePixels {
            let base = idx * 4
            rgba[base] = 255
            rgba[base + 1] = 255
            rgba[base + 2] = 255
            rgba[base + 3] = 255
        }

        let metrics = IconPixelAnalyzer.analyzePremultipliedRGBA(bytes: rgba, pixelCount: pixelCount)
        XCTAssertTrue(metrics.isValidIconFrame)
        XCTAssertGreaterThanOrEqual(metrics.nonTransparentRatio, 0.14)
        XCTAssertGreaterThan(metrics.lumaStdDev, 30.0)
    }

    func testFullyTransparentFrameIsBlankFallback() {
        let pixelCount = 32 * 24
        let rgba = [UInt8](repeating: 0, count: pixelCount * 4)

        let metrics = IconPixelAnalyzer.analyzePremultipliedRGBA(bytes: rgba, pixelCount: pixelCount)
        XCTAssertFalse(metrics.isValidIconFrame)
        XCTAssertEqual(metrics.nonTransparentRatio, 0.0, accuracy: 0.0001)
        XCTAssertEqual(metrics.lumaStdDev, 0.0, accuracy: 0.0001)
    }

    func testTrimHorizontalTransparentMarginsRemovesOnlyEmptySideMargins() {
        // 2x Retina 80×48px（逻辑 40×24pt），前景仅占 x ∈ [20, 51]（宽 32px = 16pt）
        let width = 80
        let height = 48
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)

        for y in 12..<36 {
            for x in 20..<52 {
                let base = y * bytesPerRow + x * 4
                rgba[base] = 20
                rgba[base + 1] = 20
                rgba[base + 2] = 20
                rgba[base + 3] = 255
            }
        }

        guard let sourceImage = makeCGImage(rgba: rgba, width: width, height: height) else {
            XCTFail("Failed to create test CGImage")
            return
        }

        // horizontalPaddingPt = 2.0 @ scale 2.0 => 左右各留 4px，预期宽度 32 + 8 = 40px（逻辑 20pt），高度不变 48px（24pt）
        let trimmed = IconPixelAnalyzer.trimHorizontalTransparentMargins(
            cgImage: sourceImage,
            scale: 2.0,
            horizontalPaddingPt: 2.0
        )

        XCTAssertEqual(trimmed.image.width, 40)
        XCTAssertEqual(trimmed.image.height, height)
        XCTAssertEqual(trimmed.logicalWidth, 20.0, accuracy: 0.01)
        XCTAssertEqual(trimmed.logicalHeight, 24.0, accuracy: 0.01)
    }

    func testTrimHorizontalTransparentMarginsLeavesFullyTransparentImageUnchanged() {
        let width = 64
        let height = 48
        let rgba = [UInt8](repeating: 0, count: width * height * 4)

        guard let transparentImage = makeCGImage(rgba: rgba, width: width, height: height) else {
            XCTFail("Failed to create transparent CGImage")
            return
        }

        let result = IconPixelAnalyzer.trimHorizontalTransparentMargins(
            cgImage: transparentImage,
            scale: 2.0,
            horizontalPaddingPt: 2.0
        )

        XCTAssertEqual(result.image.width, width)
        XCTAssertEqual(result.image.height, height)
        XCTAssertEqual(result.logicalWidth, 32.0, accuracy: 0.01)
        XCTAssertEqual(result.logicalHeight, 24.0, accuracy: 0.01)
    }

    private func makeCGImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        var copy = rgba
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return copy.withUnsafeMutableBytes { rawBuffer -> CGImage? in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }
            return ctx.makeImage()
        }
    }
}
