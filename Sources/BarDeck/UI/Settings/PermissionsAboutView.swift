import AppKit
import BarDeckCore
import SwiftUI

/// 权限与关于页（Tab 3：实时权限徽章、本地隐私与月度复审说明、重置所有配置二次确认、退出 BarDeck）
struct PermissionsAboutView: View {
    @ObservedObject var controller: BarDeckController

    @State private var showResetConfirmAlert = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.sectionSpacing) {
                permissionsStatusCard
                aboutAndDataCard
            }
            .padding(ThemeTokens.windowPadding)
        }
        .background(ThemeTokens.surfaceWindow)
        .onAppear {
            controller.syncPermissionsAndRuntimeState()
        }
        .alert("重置所有 BarDeck 配置？", isPresented: $showResetConfirmAlert) {
            Button("取消", role: .cancel) {}
            Button("确认重置", role: .destructive) {
                controller.resetAllConfiguration()
            }
        } message: {
            Text("将清除所有二级悬浮栏/彻底隐藏分组排序、快捷键与偏好设置，并将菜单栏图标间距恢复为系统默认。此操作不可撤销。")
        }
    }

    // MARK: - 卡片 1：系统权限状态（实时监听）

    private var permissionsStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("系统权限状态")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.textPrimary)
                Spacer()
                Button("刷新状态") {
                    controller.syncPermissionsAndRuntimeState()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(spacing: 12) {
                permissionRow(
                    title: "辅助功能（Accessibility）",
                    description: "识别菜单栏布局与无闪屏触发应用菜单（必需）",
                    isGranted: controller.permissionSnapshot.accessibilityTrusted,
                    ungrantedLabel: "未授予 · 必需",
                    isCriticalIfMissing: true,
                    onOpenSettings: {
                        if controller.permissionSnapshot.accessibilityTrusted {
                            controller.permissionService.openAccessibilitySettingsOnly()
                        } else {
                            controller.permissionService.requestAccessibilityAndOpenSettings()
                        }
                    }
                )

                Divider()

                permissionRow(
                    title: "屏幕录制（Screen & System Audio Recording）",
                    description: "按需单帧抓取二级悬浮条图标预览（推荐）",
                    isGranted: controller.permissionSnapshot.screenRecordingGranted,
                    ungrantedLabel: "未开启 · 基础模式",
                    isCriticalIfMissing: false,
                    onOpenSettings: {
                        if controller.permissionSnapshot.screenRecordingGranted {
                            controller.permissionService.openScreenRecordingSettingsOnly()
                        } else {
                            controller.permissionService.requestScreenRecordingAndOpenSettings()
                        }
                    }
                )
            }

            // 透明隐私声明与月度复审说明
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(ThemeTokens.textSecondary)
                    Text("隐私与定期复审说明")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                Text("BarDeck 100% 本地运行，不联网、无遥测，抓取的图标画面仅保存在内存中，绝不写入磁盘。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("macOS 约每月弹出一次屏幕录制复审确认，属系统安全机制；若误点拒绝将自动降级为原位折叠/展开，可随时在此一键重新授权。")
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ThemeTokens.chipCornerRadius)
                    .fill(ThemeTokens.surfaceCardInset)
            )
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

    private func permissionRow(
        title: String,
        description: String,
        isGranted: Bool,
        ungrantedLabel: String,
        isCriticalIfMissing: Bool,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text(description)
                    .font(.callout)
                    .foregroundStyle(ThemeTokens.textSecondary)
            }

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: isGranted ? "checkmark.circle.fill" : (isCriticalIfMissing ? "xmark.circle.fill" : "exclamationmark.triangle.fill"))
                    .font(.system(size: 11, weight: .semibold))
                Text(isGranted ? "已授予" : ungrantedLabel)
                    .font(.subheadline)
            }
            .foregroundStyle(
                isGranted
                    ? ThemeTokens.statusSuccessFg
                    : (isCriticalIfMissing ? ThemeTokens.statusDangerFg : ThemeTokens.statusWarningFg)
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    isGranted
                        ? ThemeTokens.statusSuccessBg
                        : (isCriticalIfMissing ? ThemeTokens.statusDangerBg : ThemeTokens.statusWarningBg)
                )
            )

            if isGranted {
                Button("查看设置", action: onOpenSettings)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button("前往系统设置", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - 卡片 2：应用信息与数据管理

    private var aboutAndDataCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("BarDeck v1.0 (Apple Silicon arm64)")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("独立签名与公证分发 · 原生 Swift / AppKit / Liquid Glass")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                Spacer()
            }

            Divider()

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Button("重置所有配置…") {
                        showResetConfirmAlert = true
                    }
                    .buttonStyle(.bordered)

                    if let resetError = controller.resetFeedbackError {
                        Text(resetError)
                            .font(.caption2)
                            .foregroundStyle(ThemeTokens.statusDangerFg)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Button(role: .destructive) {
                        controller.requestQuitApplication()
                    } label: {
                        Text("退出 BarDeck")
                    }
                    .buttonStyle(.bordered)

                    Text("退出前将自动还原所有菜单栏图标至可见状态")
                        .font(.caption2)
                        .foregroundStyle(ThemeTokens.textTertiary)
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
}
