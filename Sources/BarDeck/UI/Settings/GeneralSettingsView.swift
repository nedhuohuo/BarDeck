import AppKit
import BarDeckCore
import SwiftUI

/// 常规与交互设置页（Tab 2：开机自启、快捷键录制器、悬停开关、触发图标样式、Spacing 3 档预设与二次确认注销）
struct GeneralSettingsView: View {
    @ObservedObject var controller: BarDeckController

    @State private var showLogoutConfirmAlert = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.sectionSpacing) {
                launchAndInteractionCard
                triggerIconAppearanceCard
                spacingCard
            }
            .padding(ThemeTokens.windowPadding)
        }
        .background(ThemeTokens.surfaceWindow)
        .alert("确认立即注销 macOS？", isPresented: $showLogoutConfirmAlert) {
            Button("取消", role: .cancel) {}
            Button("立即注销", role: .destructive) {
                controller.executeGracefulLogoutAfterConfirmation()
            }
        } message: {
            Text("注销将关闭所有正在运行的应用窗口并重新登录，以便新的菜单栏图标间距全局生效。请先保存未保存的工作。")
        }
    }

    // MARK: - 卡片 1：启动与呼出方式

    private var launchAndInteractionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("启动与呼出方式")
                .font(.headline)
                .foregroundStyle(ThemeTokens.textPrimary)

            VStack(alignment: .leading, spacing: 12) {
                // 开机自动启动（默认关闭）
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开机自动启动")
                            .font(.body)
                            .foregroundStyle(ThemeTokens.textPrimary)
                        Text("通过 macOS 登录项在开机时静默启动 BarDeck")
                            .font(.callout)
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { controller.preferences.launchAtLogin },
                            set: { controller.setLaunchAtLogin($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("开机自动启动")
                }

                if let error = controller.loginItemError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.statusDangerFg)
                }

                Divider()

                // 全局呼出快捷键（Carbon RegisterEventHotKey，零输入监控权限）
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("全局呼出快捷键")
                                .font(.body)
                                .foregroundStyle(ThemeTokens.textPrimary)
                            Text("在任意应用中快速呼出或收起二级应用菜单（需包含修饰键，不支持 ⌘W / ⌘Q）")
                                .font(.callout)
                                .foregroundStyle(ThemeTokens.textSecondary)
                        }
                        Spacer()
                        HotkeyRecorderView(
                            combo: controller.preferences.toggleHotkey,
                            onChange: { newCombo in
                                controller.setToggleHotkey(newCombo)
                            }
                        )
                    }

                    if let hotkeyErr = controller.hotkeyRegistrationError {
                        Text(hotkeyErr)
                            .font(.callout)
                            .foregroundStyle(ThemeTokens.statusDangerFg)
                    }
                }

                Divider()

                // 鼠标悬停 BarDeck 图标自动展开（默认关闭，停留 150ms 展开，移走 280ms 自动收起）
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("鼠标悬停 BarDeck 图标自动展开（移走自动收起）")
                            .font(.body)
                            .foregroundStyle(ThemeTokens.textPrimary)
                        Text("将指针停留在顶部 BarDeck 图标约 150ms 自动展开二级应用菜单，移开指针后自动收起")
                            .font(.callout)
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { controller.preferences.hoverToExpand },
                            set: { controller.setHoverToExpand($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("鼠标悬停 BarDeck 图标自动展开（移走自动收起）")
                }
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

    // MARK: - 卡片 2：顶部触发图标外观

    private var triggerIconAppearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("顶部触发图标外观")
                .font(.headline)
                .foregroundStyle(ThemeTokens.textPrimary)

            HStack(spacing: 12) {
                ForEach(TriggerIconStyle.allCases, id: \.self) { style in
                    let isSelected = (controller.preferences.triggerIconStyle == style)
                    Button {
                        controller.setTriggerIconStyle(style)
                    } label: {
                        VStack(spacing: 8) {
                            // 模拟 24pt 系统菜单栏预览条
                            HStack(spacing: 8) {
                                Image(systemName: style.collapsedSymbolName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                Circle()
                                    .fill(ThemeTokens.textTertiary.opacity(0.45))
                                    .frame(width: 5, height: 5)
                                Image(systemName: "wifi")
                                    .font(.system(size: 11))
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(ThemeTokens.surfaceCardInset)
                            )

                            HStack(spacing: 4) {
                                Text(style.displayTitle)
                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                if style == .chevron {
                                    Text("默认")
                                        .font(.caption2)
                                        .foregroundStyle(ThemeTokens.textSecondary)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                                .fill(isSelected ? ThemeTokens.accentTint : ThemeTokens.surfaceCard)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : ThemeTokens.borderSeparator,
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("触发图标样式：\(style.displayTitle)")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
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

    // MARK: - 卡片 3：菜单栏图标间距（系统级增强 · AC-11）

    private var spacingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("菜单栏图标间距")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)

                Text("系统级增强")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ThemeTokens.surfaceCardInset))

                Spacer()

                Button("恢复系统默认") {
                    controller.restoreDefaultSpacing()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!controller.isSpacingSupported || controller.preferences.spacingPreset == .systemDefault)
            }

            if !controller.isSpacingSupported {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(ThemeTokens.textSecondary)
                    Text("当前 macOS 版本暂不支持间距调整 — 此限制不影响 BarDeck 核心分组与二级应用菜单功能。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .fill(ThemeTokens.surfaceCardInset)
                )
            }

            if controller.isSpacingSupported && controller.preferences.spacingPreset == .custom {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.below.rectangle")
                        .foregroundStyle(ThemeTokens.accentText)
                    Text(controller.customSpacingValuesSummary ?? "当前系统存在非预设自定义间距，可切换档位或点击右上角恢复系统默认。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .fill(ThemeTokens.accentTint)
                )
            }

            HStack(spacing: 10) {
                ForEach(SpacingPreset.selectablePresets, id: \.self) { preset in
                    spacingPresetOptionCard(preset)
                }
            }
            .opacity(controller.isSpacingSupported ? 1.0 : 0.55)
            .disabled(!controller.isSpacingSupported)

            if let errorMsg = controller.spacingFeedbackError {
                Text(errorMsg)
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.statusDangerFg)
            }

            // 非热生效内联提示条（严禁承诺热生效）
            if controller.showSpacingNoticeBanner {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(ThemeTokens.statusWarningFg)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("已更新间距配置（不会对已运行应用即时生效）")
                                .font(.headline)
                                .foregroundStyle(ThemeTokens.textPrimary)
                            Text("新启动的第三方应用将直接生效；已运行的应用需重启对应应用（局部生效）或注销重新登录（全局彻底生效）。")
                                .font(.callout)
                                .foregroundStyle(ThemeTokens.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let fallbackHint = controller.logoutFallbackHint {
                        Text(fallbackHint)
                            .font(.callout)
                            .foregroundStyle(ThemeTokens.statusDangerFg)
                    }

                    HStack(spacing: 10) {
                        Button("注销以立即全局生效…") {
                            showLogoutConfirmAlert = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("知道了，稍后生效") {
                            controller.dismissSpacingNoticeBanner()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .fill(ThemeTokens.statusWarningBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                        .strokeBorder(ThemeTokens.statusWarningFg.opacity(0.35), lineWidth: 1)
                )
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

    private func spacingPresetOptionCard(_ preset: SpacingPreset) -> some View {
        let isSelected = (controller.preferences.spacingPreset == preset)
        return Button {
            controller.applySpacingPreset(preset)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(preset.displayTitle)
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)

                    if let badge = preset.badgeText {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(ThemeTokens.accentTint))
                    }

                    Spacer()

                    Text(preset.shortValueLabel)
                        .font(.footnote.monospaced())
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                Text(preset.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(isSelected ? ThemeTokens.accentTint : ThemeTokens.surfaceCardInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .strokeBorder(
                        isSelected ? Color.accentColor : ThemeTokens.borderSeparator,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.displayTitle)\(preset.badgeText.map { "，\($0)" } ?? "")，\(preset.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// 轻量几何锚点视图：用于判断鼠标点击是否落在 `HotkeyRecorderView` 外部
private struct RecorderBoundsAnchor: NSViewRepresentable {
    let onViewReady: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            onViewReady(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            onViewReady(nsView)
        }
    }
}

/// 全局快捷键录制器控件（160 × 28pt 圆角框；点击或按 Space 开始录制，Esc 取消，Delete / × 清除）
struct HotkeyRecorderView: View {
    let combo: HotkeyCombo?
    let onChange: (HotkeyCombo?) -> Void

    @State private var isRecording = false
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @State private var reservedHint: String?
    @State private var anchorView: NSView?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isRecording {
                            Text("按下组合键…")
                                .font(.callout)
                                .foregroundStyle(Color.accentColor)
                        } else if let combo {
                            Text(combo.displayString)
                                .font(.footnote.monospaced().weight(.semibold))
                                .foregroundStyle(ThemeTokens.textPrimary)
                        } else {
                            Text("点击录制快捷键")
                                .font(.callout)
                                .foregroundStyle(ThemeTokens.textTertiary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
                .buttonStyle(.plain)

                if combo != nil && !isRecording {
                    Button {
                        reservedHint = nil
                        onChange(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeTokens.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 6)
                    .accessibilityLabel("清除快捷键")
                }
            }
            .frame(width: 160, height: 28)
            .background(
                RecorderBoundsAnchor { view in
                    anchorView = view
                }
            )
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(isRecording ? ThemeTokens.accentTint : ThemeTokens.surfaceCardInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .strokeBorder(
                        isRecording ? Color.accentColor : ThemeTokens.borderSeparator,
                        lineWidth: isRecording ? 1.5 : 1
                    )
            )

            if let reservedHint {
                Text(reservedHint)
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.statusWarningFg)
            }
        }
        .onDisappear {
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("呼出二级应用菜单全局快捷键")
        .accessibilityValue(combo.map { "当前为 \($0.displayString)" } ?? "未设置")
        .accessibilityHint("按空格开始录制，按 Delete 清除")
    }

    private func startRecording() {
        stopRecording()
        reservedHint = nil
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isRecording else { return event }

            // Esc 取消录制
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }

            let cleanFlags = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // 无修饰键的 Backspace / Forward Delete 清除已设快捷键
            if cleanFlags.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
                onChange(nil)
                stopRecording()
                return nil
            }

            // 禁止将系统标准窗口关闭 ⌘W（13）或退出 ⌘Q（12）误录为全局热键
            if cleanFlags == .command && (event.keyCode == 13 || event.keyCode == 12) {
                reservedHint = "⌘W / ⌘Q 为系统保留快捷键"
                return nil
            }

            let carbonModifiers = convertToCarbonModifiers(cleanFlags)
            let recorded = HotkeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: carbonModifiers)
            if recorded.isValidGlobalShortcut {
                reservedHint = nil
                onChange(recorded)
                stopRecording()
            } else {
                reservedHint = "请搭配 ⌃ / ⌥ / ⇧ / ⌘ 修饰键"
            }
            return nil
        }

        // 点击录制框外任意位置立即结束录制并卸载本地键盘监听，杜绝吞键泄漏
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard isRecording else { return event }
            if let view = anchorView, event.window === view.window {
                let localPoint = view.convert(event.locationInWindow, from: nil)
                if view.bounds.contains(localPoint) {
                    return event
                }
            }
            stopRecording()
            return event
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    private func convertToCarbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= HotkeyCombo.cmdMask }
        if flags.contains(.shift) { mask |= HotkeyCombo.shiftMask }
        if flags.contains(.option) { mask |= HotkeyCombo.optionMask }
        if flags.contains(.control) { mask |= HotkeyCombo.controlMask }
        return mask
    }
}
