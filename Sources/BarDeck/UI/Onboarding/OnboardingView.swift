import BarDeckCore
import SwiftUI

/// v2.0 极简单权限引导视图（仅 1 步「开启辅助功能」→ 完成态，彻底移除屏幕录制权限与月度复审负担）
struct OnboardingView: View {
    @ObservedObject var controller: BarDeckController

    @State private var didTriggerAXPrompt = false
    @State private var enableLaunchAtLoginOnFinish = false

    private var isAuthorized: Bool {
        controller.permissionSnapshot.accessibilityTrusted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepIndicatorBar

            Group {
                if !isAuthorized {
                    step1AccessibilityView
                } else {
                    completedView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            privacyFooterBar
        }
        .padding(ThemeTokens.windowPadding)
        .frame(width: 520, height: 472)
        .background(ThemeTokens.surfaceWindow)
    }

    // MARK: - 顶部单步胶囊指示条

    private var stepIndicatorBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                if isAuthorized {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ThemeTokens.statusSuccessFg)
                } else {
                    Text("1")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.accentColor))
                }

                Text(isAuthorized ? "辅助功能已开启" : "开启辅助功能（唯一所需权限）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isAuthorized ? ThemeTokens.statusSuccessBg : ThemeTokens.accentTint)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isAuthorized ? ThemeTokens.statusSuccessFg.opacity(0.35) : Color.accentColor.opacity(0.4),
                        lineWidth: 1
                    )
            )

            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isAuthorized ? "辅助功能权限已授予，准备就绪" : "第 1 步：开启辅助功能权限")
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
                    Text("唯一所需权限 · 无需屏幕录制，授权前绝不改动顶部任何图标")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }

            Text("用于识别顶部菜单栏布局、协调隐藏分区，并在你点击二级应用菜单时无闪屏触发应用原生下拉菜单。")
                .font(.body)
                .foregroundStyle(ThemeTokens.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if didTriggerAXPrompt {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("等待授权自动检测中… 已在列表中自动登记 BarDeck，打开开关后将自动完成。")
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
                        .accessibilityHidden(true)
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

    // MARK: - 完成态

    private var completedView: some View {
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
                    Text("无需屏幕录制权限，全部收纳与二级应用菜单能力已立即可用。")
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
                    Text("点击顶部 BarDeck 图标，0ms 呼出原生应用二级菜单并直接触发应用菜单。")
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
            Text("100% 本地运行 · 无需屏幕录制权限 · 不抓屏、不存图、不联网")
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
