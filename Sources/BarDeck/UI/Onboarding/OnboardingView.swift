import BarDeckCore
import SwiftUI

/// 两步权限引导视图（Step 1 辅助功能必选阻断 → Step 2 屏幕录制可跳过降级 → Step 3 完成态）
struct OnboardingView: View {
    @ObservedObject var controller: BarDeckController

    @State private var didTriggerAXPrompt = false
    @State private var didTriggerScreenRecPrompt = false
    @State private var isConfirmingDegradedMode = false
    @State private var enableLaunchAtLoginOnFinish = false

    private var currentStep: Int {
        if !controller.permissionSnapshot.accessibilityTrusted {
            return 1
        }
        if !controller.permissionSnapshot.screenRecordingGranted {
            return 2
        }
        return 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepIndicatorBar

            Group {
                if currentStep == 1 {
                    step1AccessibilityView
                } else if currentStep == 2 {
                    if isConfirmingDegradedMode {
                        step2DegradedConfirmView
                    } else {
                        step2ScreenRecordingView
                    }
                } else {
                    step3CompletedView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            privacyFooterBar
        }
        .padding(ThemeTokens.windowPadding)
        .frame(width: 520, height: 472)
        .background(ThemeTokens.surfaceWindow)
    }

    // MARK: - 顶部两步胶囊进度条

    private var stepIndicatorBar: some View {
        HStack(spacing: 10) {
            stepCapsule(number: 1, title: "辅助功能", isCompleted: currentStep > 1, isCurrent: currentStep == 1)

            Rectangle()
                .fill(currentStep > 1 ? ThemeTokens.statusSuccessFg.opacity(0.6) : ThemeTokens.borderSeparator)
                .frame(height: 1.5)
                .frame(maxWidth: 36)

            stepCapsule(number: 2, title: "屏幕录制", isCompleted: currentStep > 2, isCurrent: currentStep == 2)

            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(currentStep == 3 ? "两步权限均已授予" : "当前位于第 \(currentStep) 步，共 2 步")
    }

    private func stepCapsule(number: Int, title: String, isCompleted: Bool, isCurrent: Bool) -> some View {
        HStack(spacing: 6) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.statusSuccessFg)
            } else {
                Text("\(number)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isCurrent ? Color.white : ThemeTokens.textSecondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(isCurrent ? Color.accentColor : ThemeTokens.surfaceCardInset))
            }

            Text(title)
                .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                .foregroundStyle(isCurrent || isCompleted ? ThemeTokens.textPrimary : ThemeTokens.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isCurrent ? ThemeTokens.accentTint : ThemeTokens.surfaceCard)
        )
        .overlay(
            Capsule()
                .strokeBorder(isCurrent ? Color.accentColor.opacity(0.4) : ThemeTokens.borderSeparator, lineWidth: 1)
        )
    }

    // MARK: - Step 1：辅助功能（必选阻断，严禁跳过）

    private var step1AccessibilityView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.square.on.square")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("开启「辅助功能」权限")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("必需权限 · 授权前 BarDeck 不会改动顶部任何图标")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            Text("用于识别顶部菜单栏布局、协调隐藏分区，并在你点击二级悬浮条图标时无闪屏触发应用菜单。")
                .font(.body)
                .foregroundStyle(ThemeTokens.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if didTriggerAXPrompt {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("等待授权自动检测中… 已在列表中自动登记 BarDeck，打开开关后将自动进入下一步。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                        .fill(ThemeTokens.surfaceCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                        .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
                )
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(ThemeTokens.statusDangerFg)
                    Text("未开启辅助功能前，收纳与分组功能保持暂停状态，不会隐藏任何现有状态栏图标。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                        .fill(ThemeTokens.statusDangerBg)
                )
            }

            Spacer(minLength: 8)

            HStack {
                Button("退出 BarDeck") {
                    controller.requestQuitApplication()
                }
                .buttonStyle(.bordered)
                .accessibilityHint("关闭应用，不对顶部菜单栏做任何修改")

                Spacer()

                Button("前往系统设置开启辅助功能") {
                    didTriggerAXPrompt = true
                    controller.permissionService.requestAccessibilityAndOpenSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Step 2：屏幕录制（推荐，可跳过降级）

    private var step2ScreenRecordingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.dashed.badge.record")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("开启「屏幕录制」权限")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("推荐权限 · 用于渲染下方二级悬浮条图标预览")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            Text("仅在你打开二级悬浮条的瞬间并发抓取单帧图标画面（包括被刘海遮挡的图标）；收起期间零抓图、不常驻系统录屏指示胶囊。")
                .font(.body)
                .foregroundStyle(ThemeTokens.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            // 诚实前置说明：月度复审提示卡片
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(ThemeTokens.statusWarningFg)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("关于 macOS 定期复审")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("macOS 系统约每月会弹出一次“允许 BarDeck 继续录制屏幕”的安全确认弹窗，届时点击允许即可；若暂不开启，仍可使用基础的原位折叠/展开模式。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .fill(ThemeTokens.statusWarningBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .strokeBorder(ThemeTokens.statusWarningFg.opacity(0.35), lineWidth: 1)
            )

            if didTriggerScreenRecPrompt {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("等待授权自动检测中… 开启开关后将自动进入完成页。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            Spacer(minLength: 4)

            HStack {
                Button("暂不开启，先用基础模式") {
                    isConfirmingDegradedMode = true
                }
                .buttonStyle(.link)

                Spacer()

                Button("前往系统设置开启屏幕录制") {
                    didTriggerScreenRecPrompt = true
                    controller.permissionService.requestScreenRecordingAndOpenSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Step 2 跳过降级确认态

    private var step2DegradedConfirmView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认以基础原位模式继续？")
                .font(.title2.weight(.semibold))
                .foregroundStyle(ThemeTokens.textPrimary)

            VStack(alignment: .leading, spacing: 8) {
                Label("保留能力：顶部原位折叠/展开、原生 ⌘ + 拖拽划界、菜单栏间距压缩", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(ThemeTokens.statusSuccessFg)
                    .font(.callout)

                Label("降级变化：下方二级悬浮条与实时图标预览暂不可用，点击顶部触发图标改为原位展开，随时可在设置页一键开启", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(ThemeTokens.statusWarningFg)
                    .font(.callout)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .fill(ThemeTokens.surfaceCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
            )

            Spacer(minLength: 8)

            HStack {
                Button("返回开启屏幕录制") {
                    isConfirmingDegradedMode = false
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("进入基础模式") {
                    controller.completeOnboarding(enableLaunchAtLogin: false, openSettingsAfter: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Step 3：双权限完成态

    private var step3CompletedView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(ThemeTokens.statusSuccessFg)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("准备就绪，BarDeck 已开启")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("两项权限均已授予，全部核心收纳能力已可用。")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Text("1.")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                    Text("在屏幕顶部菜单栏按住 ⌘ 拖拽最常用图标至 BarDeck 分隔符右侧，设为常驻可见。")
                        .font(.body)
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                HStack(alignment: .top, spacing: 8) {
                    Text("2.")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                    Text("点击顶部 BarDeck 图标，随时在菜单栏正下方呼出 Liquid Glass 二级悬浮条。")
                        .font(.body)
                        .foregroundStyle(ThemeTokens.textPrimary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .fill(ThemeTokens.surfaceCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeTokens.cardCornerRadius)
                    .strokeBorder(ThemeTokens.borderSeparator, lineWidth: ThemeTokens.borderLineWidth)
            )

            Toggle("开机自动启动 BarDeck", isOn: $enableLaunchAtLoginOnFinish)
                .toggleStyle(.checkbox)
                .font(.body)

            Spacer(minLength: 4)

            HStack {
                Spacer()
                Button("完成并整理图标分组") {
                    controller.completeOnboarding(
                        enableLaunchAtLogin: enableLaunchAtLoginOnFinish,
                        openSettingsAfter: true
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: - 贯穿全程的隐私声明栏

    private var privacyFooterBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemeTokens.textSecondary)
                .accessibilityHidden(true)
            Text("100% 本地运行 · 零联网 · 截屏画面绝不落盘")
                .font(.subheadline)
                .foregroundStyle(ThemeTokens.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                .fill(ThemeTokens.surfaceCardInset)
        )
    }
}
