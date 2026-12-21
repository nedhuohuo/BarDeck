import AppKit
import BarDeckCore
import SwiftUI

/// 二级悬浮条展示模型
struct SecondaryBarDisplayItem: Identifiable {
    var id: String { item.itemKey }

    let item: ScannedMenuBarItem
    let capturedIcon: CapturedMenuBarIcon?
    let fallbackAppIcon: NSImage?
    let slotWidth: Double
}

/// 捕获左键 / Option+左键 / 右键的轻量 AppKit 覆盖层（确保右键不触发 SwiftUI 占位菜单，并回传屏幕槽位坐标驱动即时名称提示条）
private struct SecondarySlotMouseCatcher: NSViewRepresentable {
    let onHoverChanged: (Bool, CGRect?) -> Void
    let onPressChanged: (Bool) -> Void
    let onTrigger: (SecondaryClickKind) -> Void

    func makeNSView(context: Context) -> SlotMouseCatcherView {
        let view = SlotMouseCatcherView()
        view.onHoverChanged = onHoverChanged
        view.onPressChanged = onPressChanged
        view.onTrigger = onTrigger
        return view
    }

    func updateNSView(_ nsView: SlotMouseCatcherView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
        nsView.onPressChanged = onPressChanged
        nsView.onTrigger = onTrigger
    }
}

private final class SlotMouseCatcherView: NSView {
    var onHoverChanged: ((Bool, CGRect?) -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    var onTrigger: ((SecondaryClickKind) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    /// 确保非激活态悬浮面板首次左键点击即可立即命中，无需点两次
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        let rectInWindow = convert(bounds, to: nil)
        let screenRect = window?.convertToScreen(rectInWindow)
        onHoverChanged?(true, screenRect)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false, nil)
        onPressChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onHoverChanged?(false, nil)
        onPressChanged?(true)
    }

    override func mouseUp(with event: NSEvent) {
        onPressChanged?(false)
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPoint) else { return }

        if event.modifierFlags.contains(.control) {
            onTrigger?(.right)
        } else if event.modifierFlags.contains(.option) {
            onTrigger?(.optionLeft)
        } else {
            onTrigger?(.left)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onHoverChanged?(false, nil)
        onPressChanged?(true)
    }

    override func rightMouseUp(with event: NSEvent) {
        onPressChanged?(false)
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPoint) else { return }
        onTrigger?(.right)
    }
}

/// 二级悬浮条键盘焦点导航状态（由协调器按次打开会话重置，配合面板本地键盘监听在非激活态即刻响应方向键）
@MainActor
final class SecondaryBarNavigationState: ObservableObject {
    @Published var isKeyboardFocusVisible: Bool = false
    @Published var focusedIndex: Int? = nil

    func reset() {
        isKeyboardFocusVisible = false
        focusedIndex = nil
    }

    func moveHorizontal(delta: Int, itemCount: Int) {
        guard itemCount > 0 else { return }
        if !isKeyboardFocusVisible || focusedIndex == nil {
            isKeyboardFocusVisible = true
            focusedIndex = delta < 0 ? (itemCount - 1) : 0
            return
        }
        guard let current = focusedIndex else { return }
        focusedIndex = min(max(0, current + delta), itemCount - 1)
    }

    func moveVertical(rowDelta: Int, rows: [[SecondaryBarSlotLayout]]) {
        guard !rows.isEmpty else { return }
        if !isKeyboardFocusVisible || focusedIndex == nil {
            isKeyboardFocusVisible = true
            focusedIndex = rows[0].first?.itemIndex ?? 0
            return
        }
        guard let current = focusedIndex else { return }
        for (rowIdx, row) in rows.enumerated() {
            if let colIdx = row.firstIndex(where: { $0.itemIndex == current }) {
                let targetRow = min(max(0, rowIdx + rowDelta), rows.count - 1)
                let targetSlots = rows[targetRow]
                let clampedCol = min(colIdx, max(0, targetSlots.count - 1))
                if clampedCol < targetSlots.count {
                    focusedIndex = targetSlots[clampedCol].itemIndex
                }
                return
            }
        }
    }
}

/// 二级悬浮条主内容视图（支持空态胶囊、单行/≤3行折行/102pt 滚动、固定尾部工具区与键盘/VoiceOver 导航）
struct SecondaryBarView: View {
    let openSessionID: UInt64
    let items: [SecondaryBarDisplayItem]
    let layout: SecondaryBarLayoutResult
    let backingScaleFactor: Double
    let isRefreshingIcons: Bool
    @ObservedObject var navigationState: SecondaryBarNavigationState
    let onItemClick: (ScannedMenuBarItem, SecondaryClickKind) -> Void
    let onHoverEntered: (SecondaryHoverTooltipPayload) -> Void
    let onHoverExited: (String) -> Void
    let onInPlaceExpand: () -> Void
    let onRefreshIcons: () -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if layout.isEmptyCapsule {
                emptyCapsuleView
            } else {
                populatedBarView
            }
        }
        .onChange(of: openSessionID) { _, _ in
            navigationState.reset()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("BarDeck 二级悬浮条，共 \(items.count) 个应用图标")
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    /// AC-09 空态胶囊（固定 44pt 高度）
    private var emptyCapsuleView: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemeTokens.textSecondary)
                .accessibilityHidden(true)

            Text("当前没有收纳到二级栏的图标")
                .font(.system(size: 12))
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("去设置分组") {
                onOpenSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("去设置分组")
            .accessibilityHint("打开 BarDeck 分组管理页面")
        }
        .padding(.horizontal, 12)
        .frame(height: CGFloat(BarLayoutCalculator.emptyCapsuleHeight))
    }

    /// 正常图标流 + 固定右侧工具区
    private var populatedBarView: some View {
        HStack(alignment: .center, spacing: 0) {
            iconFlowContainer
                .frame(
                    width: CGFloat(layout.iconAreaWidth),
                    height: CGFloat(layout.iconAreaHeight),
                    alignment: .topLeading
                )

            fixedTrailingToolsArea
                .frame(width: CGFloat(BarLayoutCalculator.toolsAreaWidth))
        }
        .padding(.horizontal, CGFloat(BarLayoutCalculator.horizontalPadding))
        .padding(.vertical, CGFloat(BarLayoutCalculator.verticalPadding))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) {
            moveFocus(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveFocus(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveFocusVertically(rowDelta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveFocusVertically(rowDelta: 1)
            return .handled
        }
        .onKeyPress(.return) {
            triggerFocusedItem(kind: .left)
            return .handled
        }
        .onKeyPress(.space) {
            triggerFocusedItem(kind: .left)
            return .handled
        }
    }

    @ViewBuilder
    private var iconFlowContainer: some View {
        if layout.needsVerticalScroll {
            ScrollView(.vertical, showsIndicators: true) {
                rowsStack
            }
            .focusEffectDisabled()
            .frame(maxHeight: CGFloat(BarLayoutCalculator.maxIconAreaHeight))
        } else {
            rowsStack
                .focusEffectDisabled()
        }
    }

    private var rowsStack: some View {
        VStack(alignment: .leading, spacing: CGFloat(BarLayoutCalculator.rowGap)) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, rowSlots in
                HStack(spacing: CGFloat(BarLayoutCalculator.slotGap)) {
                    ForEach(rowSlots, id: \.itemIndex) { slot in
                        if slot.itemIndex < items.count {
                            let entry = items[slot.itemIndex]
                            SecondaryIconSlotView(
                                entry: entry,
                                slotWidth: CGFloat(slot.width),
                                slotHeight: CGFloat(slot.height),
                                backingScaleFactor: backingScaleFactor,
                                isKeyboardFocused: navigationState.isKeyboardFocusVisible
                                    && navigationState.focusedIndex == slot.itemIndex,
                                onHoverEntered: onHoverEntered,
                                onHoverExited: onHoverExited,
                                onTrigger: { kind in
                                    onHoverExited(entry.item.itemKey)
                                    navigationState.reset()
                                    onItemClick(entry.item, kind)
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private var fixedTrailingToolsArea: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(ThemeTokens.borderSeparator)
                .frame(width: 1, height: 18)
                .padding(.leading, 6)

            Button(action: onInPlaceExpand) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("原位展开")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(0.06))
            )
            .help("临时在顶部菜单栏原位展开全部隐藏图标")
            .accessibilityLabel("在顶部菜单栏原位展开隐藏图标")
            .accessibilityHint("无法直接弹出菜单时使用此兼容模式")

            Button(action: onRefreshIcons) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .opacity(isRefreshingIcons ? 0.45 : 1.0)
            .disabled(isRefreshingIcons)
            .help("短暂展开顶部菜单栏以刷新全部图标实时画面")
            .accessibilityLabel("刷新图标实时画面")
            .accessibilityHint("短暂展开顶部菜单栏重新抓取二级悬浮栏图标画面")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .help("打开 BarDeck 设置与分组管理")
            .accessibilityLabel("设置与分组")
            .accessibilityHint("打开 BarDeck 分组管理页面")
        }
    }

    private func moveFocus(delta: Int) {
        navigationState.moveHorizontal(delta: delta, itemCount: items.count)
    }

    private func moveFocusVertically(rowDelta: Int) {
        navigationState.moveVertical(rowDelta: rowDelta, rows: layout.rows)
    }

    private func triggerFocusedItem(kind: SecondaryClickKind) {
        guard navigationState.isKeyboardFocusVisible,
              let idx = navigationState.focusedIndex,
              idx >= 0 && idx < items.count else {
            return
        }
        onItemClick(items[idx].item, kind)
    }
}

/// 单个二级悬浮条图标槽位（实时抓图 / 空白兜底虚线框 + 90ms 悬停态 + 0.95 按压缩放）
private struct SecondaryIconSlotView: View {
    let entry: SecondaryBarDisplayItem
    let slotWidth: CGFloat
    let slotHeight: CGFloat
    let backingScaleFactor: Double
    let isKeyboardFocused: Bool
    let onHoverEntered: (SecondaryHoverTooltipPayload) -> Void
    let onHoverExited: (String) -> Void
    let onTrigger: (SecondaryClickKind) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    private var hasValidCapture: Bool {
        guard let capture = entry.capturedIcon else { return false }
        return capture.state == .valid && capture.image != nil
    }

    /// 仅当实时截图与原生应用图标均缺失时才显示虚线兜底框
    private var showsDashedPlaceholderBorder: Bool {
        !hasValidCapture && entry.fallbackAppIcon == nil
    }

    /// 悬停即时名称提示条文案：存在实时未读标题时以 `应用名 · 未读内容` 呈现（如 `钉钉 · 22`、`微信 · 44`）
    private var hoverLabelText: String {
        if let rawTitle = entry.item.axTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitle.isEmpty,
           rawTitle != entry.item.appName {
            return "\(entry.item.appName) · \(rawTitle)"
        }
        return entry.item.appName
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(isHovered ? Color.primary.opacity(0.09) : Color.clear)

            if showsDashedPlaceholderBorder {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        ThemeTokens.borderSeparator,
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )
            }

            if isKeyboardFocused {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }

            iconVisual
        }
        .frame(width: slotWidth, height: slotHeight)
        .scaleEffect(isPressed && !ThemeTokens.reduceMotion ? 0.95 : 1.0)
        .animation(ThemeTokens.reduceMotion ? nil : .easeOut(duration: 0.09), value: isHovered)
        .animation(ThemeTokens.reduceMotion ? nil : .easeOut(duration: 0.09), value: isPressed)
        .overlay(
            SecondarySlotMouseCatcher(
                onHoverChanged: { hovered, screenRect in
                    isHovered = hovered
                    if hovered, let screenRect {
                        onHoverEntered(
                            SecondaryHoverTooltipPayload(
                                itemKey: entry.item.itemKey,
                                text: hoverLabelText,
                                slotScreenRect: screenRect
                            )
                        )
                    } else {
                        onHoverExited(entry.item.itemKey)
                    }
                },
                onPressChanged: { isPressed = $0 },
                onTrigger: onTrigger
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hoverLabelText)
        .accessibilityHint(
            hasValidCapture
                ? "按 Return 触发应用菜单"
                : (entry.fallbackAppIcon != nil
                    ? "按 Return 触发应用菜单，当前为应用图标预览"
                    : "按 Return 触发应用菜单，图标预览暂不可用")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onTrigger(.left)
        }
        .accessibilityAction(named: Text("右键菜单")) {
            onTrigger(.right)
        }
    }

    @ViewBuilder
    private var iconVisual: some View {
        if let capture = entry.capturedIcon,
           capture.state == .valid,
           let cgImage = capture.image {
            Image(decorative: cgImage, scale: CGFloat(max(1.0, backingScaleFactor)))
                .interpolation(.high)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: slotWidth - 4, maxHeight: slotHeight - 4)
        } else if let appIcon = entry.fallbackAppIcon {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ThemeTokens.textSecondary)
        }
    }
}
