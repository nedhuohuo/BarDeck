import CoreGraphics
import Foundation

/// 二级悬浮条单个槽位尺寸计算结果
public struct SecondaryBarSlotLayout: Equatable, Sendable {
    public let itemIndex: Int
    public let width: Double
    public let height: Double

    public init(itemIndex: Int, width: Double, height: Double) {
        self.itemIndex = itemIndex
        self.width = width
        self.height = height
    }
}

/// 二级悬浮条完整几何计算结果（使用 AppKit 屏幕坐标系：左下角原点）
public struct SecondaryBarLayoutResult: Equatable, Sendable {
    public let panelFrame: CGRect
    public let rows: [[SecondaryBarSlotLayout]]
    public let iconAreaWidth: Double
    public let iconAreaHeight: Double
    public let needsVerticalScroll: Bool
    public let isEmptyCapsule: Bool

    public init(
        panelFrame: CGRect,
        rows: [[SecondaryBarSlotLayout]],
        iconAreaWidth: Double,
        iconAreaHeight: Double,
        needsVerticalScroll: Bool,
        isEmptyCapsule: Bool
    ) {
        self.panelFrame = panelFrame
        self.rows = rows
        self.iconAreaWidth = iconAreaWidth
        self.iconAreaHeight = iconAreaHeight
        self.needsVerticalScroll = needsVerticalScroll
        self.isEmptyCapsule = isEmptyCapsule
    }
}

/// 二级悬浮条布局与坐标计算器（严格对齐 UI 规范 §3.2.1 与技术规格 §3.5）
public enum BarLayoutCalculator {
    public static let topGapBelowMenuBar: Double = 6.0
    public static let screenHorizontalMargin: Double = 12.0
    public static let horizontalPadding: Double = 8.0
    public static let verticalPadding: Double = 6.0
    public static let minSlotWidth: Double = 28.0
    public static let maxSlotWidth: Double = 160.0
    public static let slotHorizontalInset: Double = 4.0
    public static let fallbackIconSlotWidth: Double = 28.0
    public static let slotHeight: Double = 28.0
    public static let slotGap: Double = 2.0
    public static let rowGap: Double = 4.0
    public static let maxVisibleRows: Int = 3
    /// 最多展示 3 行时的图标区最大可视高度：3 × 28 + 2 × 4 = 92pt
    public static let maxIconAreaHeight: Double = 92.0
    public static let maxPanelWidthCap: Double = 560.0
    /// 右侧固定工具区宽度（1px 分隔线 + 间距 +「原位展开」按钮 + 28×28 刷新按钮 + 28×28 设置按钮）
    public static let toolsAreaWidth: Double = 160.0
    public static let emptyCapsuleHeight: Double = 44.0
    public static let emptyCapsulePreferredWidth: Double = 336.0

    /// 计算单个图标槽位宽度：至少 28pt，宽角标项按 `ceil(captureWidth) + 4pt` 紧致自适应
    public static func slotWidth(forCapturedWidth capturedWidth: Double) -> Double {
        let clampedCapture = max(0.0, capturedWidth)
        let adaptive = ceil(clampedCapture) + slotHorizontalInset
        return min(maxSlotWidth, max(minSlotWidth, adaptive))
    }

    /// 计算二级悬浮条在指定屏幕上的最终窗口坐标、折行结构与是否开启纵向滚动。
    /// - Parameters:
    ///   - screenFrame: 当前屏幕 AppKit 坐标系 frame（左下角为原点）
    ///   - menuBarHeight: 当前屏幕顶部菜单栏高度（如 14" 刘海屏约 37pt，普通外接屏约 24pt）
    ///   - triggerCenterX: 顶部 BarDeck 触发图标的水平中心 X 坐标
    ///   - capturedItemWidths: 二级悬浮栏中每个图标的逻辑抓图宽度数组（空数组返回 44pt 空态胶囊）
    public static func calculate(
        screenFrame: CGRect,
        menuBarHeight: Double,
        triggerCenterX: Double,
        capturedItemWidths: [Double]
    ) -> SecondaryBarLayoutResult {
        let screenWidth = Double(screenFrame.width)
        // 严格守住左右 >= 12pt 屏边约束，窄屏不强拉最小宽度突破边界
        let availableHorizontalWidth = max(minSlotWidth, screenWidth - screenHorizontalMargin * 2.0)
        let maxAllowedWidth = min(availableHorizontalWidth, min(max(minSlotWidth, screenWidth - 48.0), maxPanelWidthCap))

        // 空态胶囊（AC-09）：固定 44pt 紧凑高度，宽度不突破屏幕左右 12pt 边距
        if capturedItemWidths.isEmpty {
            let panelWidth = min(emptyCapsulePreferredWidth, availableHorizontalWidth)
            let panelHeight = emptyCapsuleHeight
            let panelFrame = computeClampedFrame(
                screenFrame: screenFrame,
                menuBarHeight: menuBarHeight,
                triggerCenterX: triggerCenterX,
                panelWidth: panelWidth,
                panelHeight: panelHeight
            )
            return SecondaryBarLayoutResult(
                panelFrame: panelFrame,
                rows: [],
                iconAreaWidth: 0,
                iconAreaHeight: 0,
                needsVerticalScroll: false,
                isEmptyCapsule: true
            )
        }

        let effectiveToolsWidth = min(toolsAreaWidth, max(0.0, maxAllowedWidth - horizontalPadding * 2.0 - minSlotWidth))
        let maxIconAreaWidth = max(minSlotWidth, maxAllowedWidth - horizontalPadding * 2.0 - effectiveToolsWidth)

        // 流式折行排布
        var rows: [[SecondaryBarSlotLayout]] = []
        var currentRow: [SecondaryBarSlotLayout] = []
        var currentRowWidth: Double = 0.0
        var widestRowWidth: Double = 0.0

        for (idx, rawWidth) in capturedItemWidths.enumerated() {
            let width = min(slotWidth(forCapturedWidth: rawWidth), maxIconAreaWidth)
            let slot = SecondaryBarSlotLayout(itemIndex: idx, width: width, height: slotHeight)
            let candidateWidth = currentRow.isEmpty ? width : currentRowWidth + slotGap + width

            if !currentRow.isEmpty && candidateWidth > maxIconAreaWidth {
                rows.append(currentRow)
                widestRowWidth = max(widestRowWidth, currentRowWidth)
                currentRow = [slot]
                currentRowWidth = width
            } else {
                currentRow.append(slot)
                currentRowWidth = candidateWidth
            }
        }

        if !currentRow.isEmpty {
            rows.append(currentRow)
            widestRowWidth = max(widestRowWidth, currentRowWidth)
        }

        let rowCount = rows.count
        let totalRowsHeight = Double(rowCount) * slotHeight + Double(max(0, rowCount - 1)) * rowGap
        let needsVerticalScroll = rowCount > maxVisibleRows
        let visibleIconHeight = min(totalRowsHeight, maxIconAreaHeight)
        let scrollIndicatorReserve = needsVerticalScroll ? 8.0 : 0.0
        let actualIconAreaWidth = min(maxIconAreaWidth, widestRowWidth + scrollIndicatorReserve)

        let panelWidth = min(
            maxAllowedWidth,
            actualIconAreaWidth + effectiveToolsWidth + horizontalPadding * 2
        )
        let panelHeight = visibleIconHeight + verticalPadding * 2

        let panelFrame = computeClampedFrame(
            screenFrame: screenFrame,
            menuBarHeight: menuBarHeight,
            triggerCenterX: triggerCenterX,
            panelWidth: panelWidth,
            panelHeight: panelHeight
        )

        return SecondaryBarLayoutResult(
            panelFrame: panelFrame,
            rows: rows,
            iconAreaWidth: actualIconAreaWidth,
            iconAreaHeight: visibleIconHeight,
            needsVerticalScroll: needsVerticalScroll,
            isEmptyCapsule: false
        )
    }

    /// 垂直紧贴菜单栏下方 6pt，水平居中对齐触发图标并夹紧至距屏幕左右边缘 >= 12pt
    private static func computeClampedFrame(
        screenFrame: CGRect,
        menuBarHeight: Double,
        triggerCenterX: Double,
        panelWidth: Double,
        panelHeight: Double
    ) -> CGRect {
        let minAllowedX = Double(screenFrame.minX) + screenHorizontalMargin
        let maxAllowedX = Double(screenFrame.maxX) - screenHorizontalMargin - panelWidth
        let desiredX = triggerCenterX - panelWidth / 2.0

        let clampedX: Double
        if maxAllowedX < minAllowedX {
            clampedX = minAllowedX
        } else {
            clampedX = min(max(desiredX, minAllowedX), maxAllowedX)
        }

        let topY = Double(screenFrame.maxY) - max(0.0, menuBarHeight) - topGapBelowMenuBar
        let originY = topY - panelHeight

        return CGRect(
            x: round(clampedX),
            y: round(originY),
            width: round(panelWidth),
            height: round(panelHeight)
        )
    }
}
