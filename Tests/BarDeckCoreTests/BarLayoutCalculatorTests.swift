import BarDeckCore
import CoreGraphics
import XCTest

final class BarLayoutCalculatorTests: XCTestCase {
    private let mbp14Frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let externalDisplayFrame = CGRect(x: 1512, y: 0, width: 2560, height: 1440)

    func testEmptyStateRendersCompact44ptCapsuleBelowMenuBar() {
        let layout = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 1120.0,
            capturedItemWidths: []
        )

        XCTAssertTrue(layout.isEmptyCapsule)
        XCTAssertFalse(layout.needsVerticalScroll)
        XCTAssertEqual(layout.panelFrame.height, 44.0, accuracy: 0.5)
        // 紧贴 37pt 菜单栏下方 6pt：maxY = 982 - 37 - 6 = 939
        XCTAssertEqual(layout.panelFrame.maxY, 939.0, accuracy: 0.5)
    }

    func testSingleRowFiveItemsAndAdaptiveWideSlot() {
        // 含微信宽角标 46pt，其余 22pt（紧凑槽宽：46+4=50pt，最小槽位 28pt，行高 28+6*2=40pt）
        let layout = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 1100.0,
            capturedItemWidths: [46.0, 22.0, 22.0, 22.0, 22.0]
        )

        XCTAssertFalse(layout.isEmptyCapsule)
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertFalse(layout.needsVerticalScroll)
        XCTAssertEqual(layout.rows[0][0].width, 50.0, accuracy: 0.5) // 46 + 4
        XCTAssertEqual(layout.rows[0][1].width, 28.0, accuracy: 0.5) // 最小槽位 28pt
        XCTAssertEqual(layout.panelFrame.height, 40.0, accuracy: 0.5) // 28 + 6*2
        XCTAssertEqual(layout.panelFrame.maxY, 939.0, accuracy: 0.5)
    }

    func testToolsAreaWidthAccommodatesRefreshButtonAndFourteenItemsWrapWithinThreeRows() {
        XCTAssertEqual(BarLayoutCalculator.toolsAreaWidth, 160.0, accuracy: 0.1)
        XCTAssertEqual(BarLayoutCalculator.fallbackIconSlotWidth, 28.0, accuracy: 0.1)
        let widths = Array(repeating: 24.0, count: 14) // 每槽 28pt
        let layout = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 1120.0,
            capturedItemWidths: widths
        )

        XCTAssertGreaterThan(layout.rows.count, 1)
        XCTAssertLessThanOrEqual(layout.rows.count, 3)
        XCTAssertFalse(layout.needsVerticalScroll)
        XCTAssertLessThanOrEqual(layout.iconAreaHeight, 92.0)
        XCTAssertLessThanOrEqual(layout.panelFrame.width, 560.0)
    }

    func testTwentyEightItemsCapHeightAt92ptAndEnableVerticalScroll() {
        // 极限紧凑下单行可放 8 个 46pt 宽槽位（8*46+7*2=382<=384），28 个必超 3 行并触发 92pt 滚动上限
        let widths = Array(repeating: 42.0, count: 28)
        let layout = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 1120.0,
            capturedItemWidths: widths
        )

        XCTAssertGreaterThan(layout.rows.count, 3)
        XCTAssertTrue(layout.needsVerticalScroll)
        XCTAssertEqual(layout.iconAreaHeight, 92.0, accuracy: 0.5) // 3*28 + 2*4
        XCTAssertEqual(layout.panelFrame.height, 104.0, accuracy: 0.5) // 92 + 6*2
    }

    func testScreenEdgeClampingEnforces12ptMargins() {
        let widths = Array(repeating: 24.0, count: 10)

        // 触发图标贴近屏幕最右侧时，面板右边缘必须夹紧至 maxX - 12
        let rightClamped = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 1500.0,
            capturedItemWidths: widths
        )
        XCTAssertLessThanOrEqual(rightClamped.panelFrame.maxX, mbp14Frame.maxX - 12.0 + 0.5)
        XCTAssertGreaterThanOrEqual(rightClamped.panelFrame.minX, mbp14Frame.minX + 12.0 - 0.5)

        // 触发图标贴近屏幕最左侧时，面板左边缘必须夹紧至 minX + 12
        let leftClamped = BarLayoutCalculator.calculate(
            screenFrame: mbp14Frame,
            menuBarHeight: 37.0,
            triggerCenterX: 10.0,
            capturedItemWidths: widths
        )
        XCTAssertGreaterThanOrEqual(leftClamped.panelFrame.minX, mbp14Frame.minX + 12.0 - 0.5)
    }

    func testExternalNonNotchDisplayRecalculatesCoordinates() {
        let layout = BarLayoutCalculator.calculate(
            screenFrame: externalDisplayFrame,
            menuBarHeight: 24.0,
            triggerCenterX: 3800.0,
            capturedItemWidths: [24.0, 24.0, 24.0]
        )

        // 外接屏非刘海 24pt 菜单栏：maxY = 1440 - 24 - 6 = 1410
        XCTAssertEqual(layout.panelFrame.maxY, 1410.0, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(layout.panelFrame.minX, externalDisplayFrame.minX + 12.0)
        XCTAssertLessThanOrEqual(layout.panelFrame.maxX, externalDisplayFrame.maxX - 12.0)
    }

    func testNarrowScreenStrictlyEnforces12ptHorizontalMargins() {
        let narrowScreen = CGRect(x: 0, y: 0, width: 200, height: 600)

        let emptyLayout = BarLayoutCalculator.calculate(
            screenFrame: narrowScreen,
            menuBarHeight: 24.0,
            triggerCenterX: 180.0,
            capturedItemWidths: []
        )
        XCTAssertGreaterThanOrEqual(emptyLayout.panelFrame.minX, narrowScreen.minX + 12.0)
        XCTAssertLessThanOrEqual(emptyLayout.panelFrame.maxX, narrowScreen.maxX - 12.0)

        let populatedLayout = BarLayoutCalculator.calculate(
            screenFrame: narrowScreen,
            menuBarHeight: 24.0,
            triggerCenterX: 180.0,
            capturedItemWidths: [32.0, 32.0, 32.0]
        )
        XCTAssertGreaterThanOrEqual(populatedLayout.panelFrame.minX, narrowScreen.minX + 12.0)
        XCTAssertLessThanOrEqual(populatedLayout.panelFrame.maxX, narrowScreen.maxX - 12.0)
    }
}
