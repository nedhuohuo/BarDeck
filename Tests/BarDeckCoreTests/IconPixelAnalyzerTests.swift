import BarDeckCore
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
}
