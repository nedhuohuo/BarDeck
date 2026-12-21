import AppKit
import BarDeckCore
import SwiftUI

/// 原生 `NSPopover` 应用二级菜单纯尺寸计算器
enum SecondaryMenuPopoverSizing {
    static let emptyWidth: CGFloat = 268
    static let emptyHeight: CGFloat = 96

    static let popoverWidth: CGFloat = 328
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 10
    static let columnSpacing: CGFloat = 6
    static let rowSpacing: CGFloat = 4
    static let tileHeight: CGFloat = 34
    static let maxUnscrolledRows: Int = 6
    /// 超过 6 行时固定最大列表高度 224pt 并开启纵向滚动（6 * 34 + 5 * 4 = 224）
    static let maxScrollListHeight: CGFloat = 224
    static let footerToolbarHeight: CGFloat = 36

    static func contentSize(itemCount: Int) -> NSSize {
        if itemCount <= 0 {
            return NSSize(width: emptyWidth, height: emptyHeight)
        }
        let rowCount = (itemCount + 1) / 2
        let rawListHeight = CGFloat(rowCount) * tileHeight + CGFloat(max(0, rowCount - 1)) * rowSpacing
        let listHeight = min(rawListHeight, maxScrollListHeight)
        let totalHeight = verticalPadding * 2 + listHeight + footerToolbarHeight + 1
        return NSSize(width: popoverWidth, height: totalHeight)
    }

    static func needsVerticalScroll(itemCount: Int) -> Bool {
        let rowCount = (itemCount + 1) / 2
        return rowCount > maxUnscrolledRows
    }
}

/// 二级应用菜单单项展示模型
struct SecondaryBarDisplayItem: Identifiable {
    var id: String { item.itemKey }

    let item: ScannedMenuBarItem
    let appIcon: NSImage?
}

/// 捕获左键 / Option+左键 / 右键的轻量 AppKit 覆盖层（确保右键直达应用菜单转发而不弹无关菜单）
private struct SecondaryTileMouseCatcher: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void
    let onPressChanged: (Bool) -> Void
    let onTrigger: (SecondaryClickKind) -> Void

    func makeNSView(context: Context) -> TileMouseCatcherView {
        let view = TileMouseCatcherView()
        view.onHoverChanged = onHoverChanged
        view.onPressChanged = onPressChanged
        view.onTrigger = onTrigger
        return view
    }

    func updateNSView(_ nsView: TileMouseCatcherView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
        nsView.onPressChanged = onPressChanged
        nsView.onTrigger = onTrigger
    }
}

private final class TileMouseCatcherView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    var onTrigger: ((SecondaryClickKind) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onHoverChanged?(false)
            onPressChanged?(false)
        }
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
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        onPressChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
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
        onPressChanged?(true)
    }

    override func rightMouseUp(with event: NSEvent) {
        onPressChanged?(false)
        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPoint) else { return }
        onTrigger?(.right)
    }
}

/// v2.0 原生 `NSPopover` 应用二级菜单主视图（2 列紧凑网格 + 底部 36pt 工具栏）
struct SecondaryBarView: View {
    let items: [SecondaryBarDisplayItem]
    let isSyncing: Bool
    let onItemClick: (ScannedMenuBarItem, SecondaryClickKind) -> Void
    let onInPlaceExpand: () -> Void
    let onSyncNow: () -> Void
    let onOpenSettings: () -> Void

    private let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: SecondaryMenuPopoverSizing.columnSpacing),
        GridItem(.flexible(), spacing: SecondaryMenuPopoverSizing.columnSpacing)
    ]

    var body: some View {
        Group {
            if items.isEmpty {
                emptyPopoverView
            } else {
                populatedPopoverView
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("BarDeck 二级应用菜单，共 \(items.count) 个应用")
    }

    /// 空态（268 × 96pt）
    private var emptyPopoverView: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "tray")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .accessibilityHidden(true)

                Text("当前没有收纳到二级栏的应用")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeTokens.textPrimary)
                    .lineLimit(1)
            }

            Button("去设置分组") {
                onOpenSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityLabel("去设置分组")
            .accessibilityHint("打开 BarDeck 分组管理页面")
        }
        .padding(.horizontal, 14)
        .frame(
            width: SecondaryMenuPopoverSizing.emptyWidth,
            height: SecondaryMenuPopoverSizing.emptyHeight
        )
    }

    /// 2 列紧凑应用网格 + 底部固定 36pt 轻量工具栏
    private var populatedPopoverView: some View {
        VStack(spacing: 0) {
            gridListArea
                .padding(.horizontal, SecondaryMenuPopoverSizing.horizontalPadding)
                .padding(.vertical, SecondaryMenuPopoverSizing.verticalPadding)

            Divider()

            footerToolbar
                .frame(height: SecondaryMenuPopoverSizing.footerToolbarHeight)
                .padding(.horizontal, SecondaryMenuPopoverSizing.horizontalPadding)
        }
        .frame(width: SecondaryMenuPopoverSizing.popoverWidth)
    }

    @ViewBuilder
    private var gridListArea: some View {
        let grid = LazyVGrid(
            columns: gridColumns,
            alignment: .leading,
            spacing: SecondaryMenuPopoverSizing.rowSpacing
        ) {
            ForEach(items) { entry in
                SecondaryAppTileView(
                    entry: entry,
                    onTrigger: { kind in
                        onItemClick(entry.item, kind)
                    }
                )
            }
        }

        if SecondaryMenuPopoverSizing.needsVerticalScroll(itemCount: items.count) {
            ScrollView(.vertical, showsIndicators: true) {
                grid
            }
            .frame(height: SecondaryMenuPopoverSizing.maxScrollListHeight)
        } else {
            grid
        }
    }

    private var footerToolbar: some View {
        HStack(spacing: 6) {
            Button(action: onInPlaceExpand) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("原位展开")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
            )
            .help("临时在顶部菜单栏原位展开全部隐藏图标")
            .accessibilityLabel("在顶部菜单栏原位展开隐藏图标")
            .accessibilityHint("临时在主菜单栏展开全部隐藏项供直接点击")

            Spacer()

            Button(action: onSyncNow) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 24)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .opacity(isSyncing ? 0.45 : 1.0)
            .disabled(isSyncing)
            .help("立即同步顶部菜单栏分组")
            .accessibilityLabel("立即同步")
            .accessibilityHint("重新扫描顶部菜单栏状态并同步应用列表")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 26, height: 24)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .help("打开 BarDeck 设置与分组管理")
            .accessibilityLabel("设置与分组")
            .accessibilityHint("打开 BarDeck 分组管理页面")
        }
    }
}

/// 单个应用格（34pt 高：18×18 清晰图标/系统符号/首字母徽章 + 本地化应用名 + 实时未读数胶囊）
private struct SecondaryAppTileView: View {
    let entry: SecondaryBarDisplayItem
    let onTrigger: (SecondaryClickKind) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    private var unreadBadgeText: String? {
        UnreadBadgeParser.parse(axTitle: entry.item.axTitle, appName: entry.item.appName)
    }

    private var accessibilityText: String {
        if let badge = unreadBadgeText {
            return "\(entry.item.appName)，\(badge)"
        }
        return entry.item.appName
    }

    var body: some View {
        HStack(spacing: 7) {
            appGlyphView
                .frame(width: 18, height: 18)

            // 135pt 内宽下固定 56pt 保底可读宽度，并由 maxWidth: .infinity 承接剩余空间，避免右侧胶囊被拉伸
            Text(entry.item.appName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ThemeTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 56, maxWidth: .infinity, alignment: .leading)

            if let badge = unreadBadgeText {
                Text(badge)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: SecondaryMenuPopoverSizing.tileHeight)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
        )
        .scaleEffect(isPressed && !ThemeTokens.reduceMotion ? 0.97 : 1.0)
        .animation(ThemeTokens.reduceMotion ? nil : .easeOut(duration: 0.08), value: isHovered)
        .animation(ThemeTokens.reduceMotion ? nil : .easeOut(duration: 0.08), value: isPressed)
        .overlay(
            SecondaryTileMouseCatcher(
                onHoverChanged: { isHovered = $0 },
                onPressChanged: { isPressed = $0 },
                onTrigger: onTrigger
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("左键弹出应用菜单，右键转发右键菜单")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onTrigger(.left)
        }
        .accessibilityAction(named: Text("右键菜单")) {
            onTrigger(.right)
        }
    }

    @ViewBuilder
    private var appGlyphView: some View {
        if entry.item.bundleIdentifier == "com.apple.TextInputMenuAgent" {
            Image(systemName: "keyboard")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(ThemeTokens.textPrimary)
        } else if entry.item.bundleIdentifier == "com.apple.Passwords.MenuBarExtra" {
            Image(systemName: "key.fill")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(ThemeTokens.textPrimary)
        } else if let icon = entry.appIcon {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
        } else {
            initialLetterBadge
        }
    }

    /// 精致单色首字母圆角徽章；应用名为空时使用中性 SF Symbol `app`（绝不伪造字母、绝不显示白纸网格图）
    @ViewBuilder
    private var initialLetterBadge: some View {
        let trimmed = entry.item.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            Text(String(first).uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(ThemeTokens.textPrimary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4.5)
                        .fill(Color.primary.opacity(0.11))
                )
        } else {
            Image(systemName: "app")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeTokens.textSecondary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4.5)
                        .fill(Color.primary.opacity(0.11))
                )
        }
    }
}
