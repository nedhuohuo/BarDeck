import AppKit
import BarDeckCore
import SwiftUI

/// 权限与关于页（Tab 3：v2.0 仅展示辅助功能单权限状态、本地隐私透明声明、重置所有配置与退出 BarDeck）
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
            Text("将清除所有二级应用菜单/彻底隐藏分组排序、快捷键与偏好设置，并将菜单栏图标间距恢复为系统默认。此操作不可撤销。")
        }
    }

    // MARK: - 卡片 1：系统权限状态（单权限）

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

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("辅助功能（Accessibility）")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("识别菜单栏布局与无闪屏触发应用菜单（必需，唯一权限）")
                        .font(.callout)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                Spacer()

                let isGranted = controller.permissionSnapshot.accessibilityTrusted
                HStack(spacing: 4) {
                    Image(systemName: isGranted ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isGranted ? "已授予" : "未授予 · 必需")
                        .font(.subheadline)
                }
                .foregroundStyle(isGranted ? ThemeTokens.statusSuccessFg : ThemeTokens.statusDangerFg)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(isGranted ? ThemeTokens.statusSuccessBg : ThemeTokens.statusDangerBg)
                )

                if isGranted {
                    Button("查看设置") {
                        controller.permissionService.openAccessibilitySettingsOnly()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("前往系统设置") {
                        controller.permissionService.requestAccessibilityAndOpenSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            // 透明隐私声明
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .accessibilityHidden(true)
                    Text("本地隐私说明")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

                Text("100% 本地运行，无需屏幕录制权限，不抓屏、不存图、不联网。")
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
                    Text("BarDeck v2.0 (Apple Silicon arm64)")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text("独立签名分发 · 原生 Swift / AppKit / NSPopover")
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
