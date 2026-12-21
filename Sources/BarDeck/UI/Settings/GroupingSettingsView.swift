import AppKit
import BarDeckCore
import SwiftUI
import UniformTypeIdentifiers

/// 流式折行容器（用于设置页常驻区与双区逻辑拖拽板，无外部依赖）
private struct FlowWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        let finalWidth = max(maxRowWidth, max(0, currentX - horizontalSpacing))
        let finalHeight = subviews.isEmpty ? 0 : (currentY + rowHeight)
        return CGSize(width: max(finalWidth, proposal.width ?? finalWidth), height: finalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 分组管理页（Tab 1，默认首页）
struct GroupingSettingsView: View {
    private static let dragPayloadPrefix = "bardeck-item:"

    @ObservedObject var controller: BarDeckController

    @State private var showUnmanagedHelpPopover = false
    @State private var draggingItemKey: String?
    @State private var isSecondaryZoneTargeted = false
    @State private var isHiddenZoneTargeted = false
    @State private var isVisibleZoneTargeted = false
    @State private var dragEndMouseMonitor: Any?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.sectionSpacing) {
                topActionHeader

                // 条件 Banner A：缺屏录降级 / 月度复审中断（不可关闭，直至恢复授权）
                if controller.operationalMode == .degradedInPlace {
                    degradedPermissionBanner
                }

                // 条件 Banner B：自动隐藏菜单栏兼容提示（可永久关闭）
                if controller.permissionSnapshot.menuBarAutoHidden && !controller.preferences.autoHideNoticeDismissed {
                    autoHideMenuBarBanner
                }

                // 区块 A：顶部常驻可见区（物理同步 · 只读）
                visibleSectionCard

                // 区块 B：主力双区逻辑拖拽板（二级悬浮栏 ↔ 彻底隐藏，0ms 即时生效）
                logicalSectionCard(
                    title: "二级悬浮栏区",
                    subtitle: "呼出悬浮条时按以下顺序展示；新发现的收纳图标默认进入此区",
                    emptyPlaceholder: "将下方图标拖入此处，或在顶部按住 ⌘ 将图标拖到 BarDeck 左侧",
                    section: .secondary,
                    items: controller.secondaryItems,
                    isTargeted: $isSecondaryZoneTargeted
                )

                logicalSectionCard(
                    title: "彻底隐藏区",
                    subtitle: "平时与二级悬浮条均不显示，仅在此处可见，随时可拖回二级悬浮栏",
                    emptyPlaceholder: "拖入不想在悬浮条看到的低频后台图标",
                    section: .hidden,
                    items: controller.hiddenItems,
                    isTargeted: $isHiddenZoneTargeted
                )
            }
            .padding(ThemeTokens.windowPadding)
        }
        .background(ThemeTokens.surfaceWindow)
        .onDisappear {
            clearDragState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            clearDragState()
        }
        .sheet(
            item: $controller.promoteToVisibleItem,
            onDismiss: {
                controller.handlePromoteSheetDismissed()
            }
        ) { item in
            PromoteToVisibleGuideSheet(
                item: item,
                onComplete: { controller.finishPromoteToVisible() },
                onCancel: { controller.cancelPromoteToVisible() }
            )
        }
    }

    // MARK: - 顶部工具操作栏

    private var topActionHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("菜单栏三区分组")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text("顶部常驻区由系统 ⌘ + 拖拽同步，下方收纳池支持 0ms 自由拖拽分组与排序")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }

            Spacer()

            Button {
                controller.syncMenuBarNow()
            } label: {
                Label("立即同步", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(controller.isSyncingMenuBar)
            .accessibilityHint("同步顶部菜单栏最新分区并刷新图标缓存")

            Button {
                showUnmanagedHelpPopover.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .accessibilityLabel("不可纳管图标说明")
            .popover(isPresented: $showUnmanagedHelpPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("关于无法纳管的菜单栏图标")
                        .font(.headline)
                    Text("在系统设置 → 菜单栏中手动关闭的第三方应用不会生成状态栏项，无法纳管。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(width: 280)
            }
        }
    }

    // MARK: - 条件 Banner

    private var degradedPermissionBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ThemeTokens.statusWarningFg)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("当前缺少屏幕录制权限，已自动降级为原位折叠/展开模式")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text("授予权限后即可启用下方 Liquid Glass 二级悬浮条与实时图标预览。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }

            Spacer()

            Button("开启屏幕录制权限") {
                controller.permissionService.requestScreenRecordingAndOpenSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .fill(ThemeTokens.statusWarningBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .strokeBorder(ThemeTokens.statusWarningFg.opacity(0.35), lineWidth: 1)
        )
    }

    private var autoHideMenuBarBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(ThemeTokens.accentText)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("检测到系统已开启“自动隐藏菜单栏”")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text("唤起悬浮条与点击转发需先唤出系统菜单栏，响应可能略有短暂延迟，核心功能仍正常可用。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }

            Spacer()

            Button {
                controller.dismissAutoHideNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeTokens.textSecondary)
            .accessibilityLabel("关闭自动隐藏菜单栏提示")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .fill(ThemeTokens.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
        )
    }

    // MARK: - 区块 A：顶部常驻可见区（物理同步 · 只读）

    private var visibleSectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("常驻可见区")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)

                countBadge(controller.visibleItems.count)

                Text("与顶部菜单栏实时同步 · 建议保留 3~6 个核心图标")
                    .font(.subheadline)
                    .foregroundStyle(ThemeTokens.textSecondary)

                Spacer()

                if controller.isOrganizingTopBar {
                    Button("取消") {
                        controller.cancelOrganizeTopBar()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(controller.isFinishingOrganizeTopBar)

                    Button("完成并锁定") {
                        controller.finishOrganizeTopBar()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.isFinishingOrganizeTopBar)
                } else {
                    Button {
                        controller.beginOrganizeTopBar()
                    } label: {
                        Label("整理顶部常驻", systemImage: "hand.draw")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(controller.operationalMode == .blockedOnboarding || controller.isSyncingMenuBar)
                }
            }

            if controller.isOrganizingTopBar {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.point.up.left.fill")
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text("顶部菜单栏已全部展开：请按住 ⌘ 将要常驻的图标拖至 BarDeck 右侧，其余留左侧，完成后点击「完成并锁定」。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .fill(ThemeTokens.accentTint)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1)
                )
            }

            // 微缩物理菜单栏边界语义条：刘海分界 + BarDeck 锚点线 + 物理常驻芯片
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("刘海 / 收纳分界")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.82)))

                    Rectangle()
                        .fill(ThemeTokens.borderSeparator)
                        .frame(width: 1, height: 14)

                    HStack(spacing: 4) {
                        Image(systemName: controller.preferences.triggerIconStyle.collapsedSymbolName)
                            .font(.system(size: 10, weight: .semibold))
                        Text("BarDeck 分隔锚点 → 右侧常驻")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(ThemeTokens.accentText)

                    Spacer()
                }

                if controller.visibleItems.isEmpty {
                    Text("暂未扫描到常驻图标，请点击右上角「立即同步」。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textTertiary)
                        .padding(.vertical, 6)
                } else {
                    FlowWrapLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(controller.visibleItems) { item in
                            VisibleItemChip(
                                item: item,
                                fallbackIcon: controller.appIconsByKey[item.itemKey]
                            )
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(isVisibleZoneTargeted ? ThemeTokens.accentTint : ThemeTokens.surfaceCardInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .strokeBorder(
                        isVisibleZoneTargeted ? Color.accentColor : ThemeTokens.borderSeparator,
                        style: StrokeStyle(
                            lineWidth: isVisibleZoneTargeted ? 1.5 : ThemeTokens.borderLineWidth,
                            dash: isVisibleZoneTargeted ? [5, 3] : []
                        )
                    )
            )
            .onDrop(of: [.plainText], isTargeted: $isVisibleZoneTargeted) { providers in
                handleDropOntoSection(providers: providers, targetSection: .visible, targetIndex: nil)
            }

            HStack(spacing: 6) {
                Text("⌘ + 拖拽")
                    .font(.footnote.monospaced().weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(ThemeTokens.surfaceCardInset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(ThemeTokens.borderSeparator, lineWidth: 1)
                    )

                Text("在屏幕顶部菜单栏按住 ⌘ 将常用图标拖至 BarDeck 图标右侧，即可固定为常驻可见。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }
        }
        .padding(ThemeTokens.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .fill(ThemeTokens.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
        )
    }

    // MARK: - 区块 B：二级悬浮栏 / 彻底隐藏 逻辑拖拽板

    private func logicalSectionCard(
        title: String,
        subtitle: String,
        emptyPlaceholder: String,
        section: MenuBarSection,
        items: [ScannedMenuBarItem],
        isTargeted: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)

                countBadge(items.count)

                Spacer()
            }

            Text(subtitle)
                .font(.callout)
                .foregroundStyle(ThemeTokens.textSecondary)

            ZStack(alignment: .topLeading) {
                if items.isEmpty {
                    HStack {
                        Spacer()
                        Text(emptyPlaceholder)
                            .font(.callout)
                            .foregroundStyle(ThemeTokens.textTertiary)
                            .padding(.vertical, 20)
                        Spacer()
                    }
                } else {
                    FlowWrapLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.itemKey) { index, item in
                            DraggableStorageChip(
                                item: item,
                                section: section,
                                orderPosition: index + 1,
                                totalInSection: items.count,
                                capturedIcon: controller.capturedIconsByKey[item.itemKey],
                                fallbackIcon: controller.appIconsByKey[item.itemKey],
                                isDragging: draggingItemKey == item.itemKey,
                                onMoveSection: { destination in
                                    controller.moveItem(itemKey: item.itemKey, to: destination, at: nil)
                                },
                                onNudge: { offset in
                                    controller.nudgeItem(itemKey: item.itemKey, offset: offset)
                                },
                                onPromoteToVisible: {
                                    controller.beginPromoteToVisible(item: item)
                                }
                            )
                            .onDrag {
                                beginDragState(for: item.itemKey)
                                let payload = "\(Self.dragPayloadPrefix)\(item.itemKey)"
                                return NSItemProvider(object: payload as NSString)
                            }
                            .onDrop(of: [.plainText], isTargeted: nil) { providers in
                                handleDropOntoSection(providers: providers, targetSection: section, targetIndex: index)
                            }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(isTargeted.wrappedValue ? ThemeTokens.accentTint : ThemeTokens.surfaceCardInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .strokeBorder(
                        isTargeted.wrappedValue ? Color.accentColor : ThemeTokens.borderSeparator,
                        style: StrokeStyle(
                            lineWidth: isTargeted.wrappedValue ? 2 : 1,
                            dash: isTargeted.wrappedValue ? [6, 3] : (items.isEmpty ? [4, 4] : [])
                        )
                    )
            )
            .onDrop(of: [.plainText], isTargeted: isTargeted) { providers in
                handleDropOntoSection(providers: providers, targetSection: section, targetIndex: nil)
            }
        }
        .padding(ThemeTokens.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .fill(ThemeTokens.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
        )
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count) 项")
            .font(.subheadline)
            .foregroundStyle(ThemeTokens.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(ThemeTokens.surfaceCardInset))
    }

    private func beginDragState(for itemKey: String) {
        clearDragState()
        draggingItemKey = itemKey
        // 拖拽取消（松手在目标区外）不会触发 onDrop，监听 mouseUp 兜底清零拖拽高亮状态
        dragEndMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            DispatchQueue.main.async {
                clearDragState()
            }
            return event
        }
    }

    private func clearDragState() {
        draggingItemKey = nil
        if let monitor = dragEndMouseMonitor {
            NSEvent.removeMonitor(monitor)
            dragEndMouseMonitor = nil
        }
    }

    /// 严格仅接受带 `"bardeck-item:"` 内部前缀的拖拽负载，拒绝外部任意 `.plainText` 劫持旧拖拽状态
    private func handleDropOntoSection(
        providers: [NSItemProvider],
        targetSection: MenuBarSection,
        targetIndex: Int?
    ) -> Bool {
        clearDragState()
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            return false
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String,
                  raw.hasPrefix(Self.dragPayloadPrefix) else {
                return
            }
            let itemKey = String(raw.dropFirst(Self.dragPayloadPrefix.count))
            guard !itemKey.isEmpty else { return }
            Task { @MainActor in
                controller.moveItem(itemKey: itemKey, to: targetSection, at: targetIndex)
            }
        }
        return true
    }
}

/// 顶部常驻可见区芯片（只读展示；系统固定项置灰加锁且不可拖出，满足 AC-06）
private struct VisibleItemChip: View {
    let item: ScannedMenuBarItem
    let fallbackIcon: NSImage?

    var body: some View {
        HStack(spacing: 6) {
            if item.isSystemLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textTertiary)
                    .accessibilityHidden(true)
            }

            if let icon = fallbackIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .saturation(item.isSystemLocked ? 0.1 : 1.0)
                    .opacity(item.isSystemLocked ? 0.65 : 1.0)
            } else {
                Image(systemName: item.isSystemLocked ? "macwindow" : "app")
                    .font(.system(size: 12))
                    .foregroundStyle(item.isSystemLocked ? ThemeTokens.textTertiary : ThemeTokens.textSecondary)
            }

            Text(item.appName)
                .font(.system(size: 12.5))
                .foregroundStyle(item.isSystemLocked ? ThemeTokens.textTertiary : ThemeTokens.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                .fill(item.isSystemLocked ? ThemeTokens.surfaceCardInset : ThemeTokens.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                .strokeBorder(ThemeTokens.borderSeparator, lineWidth: 1)
        )
        .help(item.isSystemLocked ? "系统固定项，不可隐藏" : "按住 ⌘ 在顶部菜单栏直接拖动位置")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.isSystemLocked ? "\(item.appName)，系统固定项" : "\(item.appName)，常驻可见")
        .accessibilityHint(
            item.isSystemLocked
                ? "受系统保护，不可移入二级悬浮栏或彻底隐藏"
                : "在屏幕顶部菜单栏按住 Command 键拖动以调整位置"
        )
    }
}

/// 可跨区拖拽与键盘操作替代的收纳池芯片（`IconChip`）
private struct DraggableStorageChip: View {
    let item: ScannedMenuBarItem
    let section: MenuBarSection
    let orderPosition: Int
    let totalInSection: Int
    let capturedIcon: CapturedMenuBarIcon?
    let fallbackIcon: NSImage?
    let isDragging: Bool
    let onMoveSection: (MenuBarSection) -> Void
    let onNudge: (Int) -> Void
    let onPromoteToVisible: () -> Void

    private var sectionDisplayName: String {
        section == .secondary ? "二级悬浮栏区" : "彻底隐藏区"
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ThemeTokens.textTertiary)
                .accessibilityHidden(true)

            iconPreviewBox

            VStack(alignment: .leading, spacing: 1) {
                Text(item.appName)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 140, alignment: .leading)

                if item.isNameFallback {
                    Text("未识别名称")
                        .font(.caption2)
                        .foregroundStyle(ThemeTokens.textTertiary)
                }
            }

            Menu {
                if section == .secondary {
                    Button("移至彻底隐藏") { onMoveSection(.hidden) }
                } else {
                    Button("移回二级悬浮栏") { onMoveSection(.secondary) }
                }

                Button("向左移一位") { onNudge(-1) }
                    .disabled(orderPosition <= 1)

                Button("向右移一位") { onNudge(1) }
                    .disabled(orderPosition >= totalInSection)

                Divider()

                Button("移到顶部常驻…") { onPromoteToVisible() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(RoundedRectangle(cornerRadius: 5))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("\(item.appName) 更多操作")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                .fill(ThemeTokens.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
        )
        .opacity(isDragging ? 0.78 : 1.0)
        .help(item.appName)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.appName)，位于\(sectionDisplayName)第 \(orderPosition) 位")
        .accessibilityAction(named: Text(section == .secondary ? "移至彻底隐藏" : "移回二级悬浮栏")) {
            onMoveSection(section == .secondary ? .hidden : .secondary)
        }
        .accessibilityAction(named: Text("前移")) {
            onNudge(-1)
        }
        .accessibilityAction(named: Text("后移")) {
            onNudge(1)
        }
        .accessibilityAction(named: Text("移到顶部常驻")) {
            onPromoteToVisible()
        }
    }

    @ViewBuilder
    private var iconPreviewBox: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(ThemeTokens.surfaceCardInset)

            if let captured = capturedIcon, captured.state == .valid, let cgImage = captured.image {
                Image(decorative: cgImage, scale: 2.0)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(2)
            } else if let appIcon = fallbackIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeTokens.textSecondary)
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// 「移到顶部常驻」临时腾位引导浮层（对齐 UI 规范 §3.4 Tab 1.4）
private struct PromoteToVisibleGuideSheet: View {
    let item: ScannedMenuBarItem
    let onComplete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("将「\(item.appName)」移到顶部常驻")
                .font(.title3.weight(.semibold))
                .foregroundStyle(ThemeTokens.textPrimary)

            HStack(spacing: 8) {
                Image(systemName: "arrow.up.to.line.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("已为你临时腾出顶部菜单栏右侧空间，收纳图标现已临时展开至顶部。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(ThemeTokens.accentTint)
            )

            VStack(alignment: .leading, spacing: 8) {
                stepLine(number: "1", text: "按住键盘 ⌘ Command 键不放；")
                stepLine(number: "2", text: "在屏幕顶部菜单栏拖动「\(item.appName)」图标；")
                stepLine(number: "3", text: "放置到 BarDeck 触发图标右侧后松开，再点击下方完成同步。")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(ThemeTokens.surfaceCardInset)
            )

            HStack {
                Button("取消并恢复原状") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("已完成，同步列表") {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func stepLine(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.body)
                .foregroundStyle(ThemeTokens.textPrimary)
        }
    }
}
