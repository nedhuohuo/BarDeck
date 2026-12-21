import AppKit
import SwiftUI

/// 严格对齐《BarDeck UI设计规范》§2 的系统语义动态色、尺寸与无障碍辅助 Token
enum ThemeTokens {
    // MARK: - 圆角与间距标尺
    static let chipCornerRadius: CGFloat = 8
    static let cardCornerRadius: CGFloat = 10
    static let panelCornerRadius: CGFloat = 14
    static let windowPadding: CGFloat = 20
    static let cardPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 16

    // MARK: - 动态系统语义色（自动跟随浅色/深色与高对比度模式）
    static var surfaceWindow: Color { Color(nsColor: .windowBackgroundColor) }
    static var surfaceCard: Color { Color(nsColor: .controlBackgroundColor) }
    static var surfaceCardInset: Color { Color(nsColor: .underPageBackgroundColor) }
    static var borderSeparator: Color { Color(nsColor: .separatorColor) }

    static var textPrimary: Color { Color(nsColor: .labelColor) }
    static var textSecondary: Color { Color(nsColor: .secondaryLabelColor) }
    static var textTertiary: Color { Color(nsColor: .tertiaryLabelColor) }
    static var accentText: Color { Color(nsColor: .linkColor) }
    static var accentTint: Color { Color.accentColor.opacity(0.12) }

    static var statusSuccessFg: Color { Color(nsColor: .systemGreen) }
    static var statusSuccessBg: Color { Color(nsColor: .systemGreen).opacity(0.14) }

    static var statusWarningFg: Color { Color(nsColor: .systemOrange) }
    static var statusWarningBg: Color { Color(nsColor: .systemOrange).opacity(0.13) }

    static var statusDangerFg: Color { Color(nsColor: .systemRed) }
    static var statusDangerBg: Color { Color(nsColor: .systemRed).opacity(0.12) }

    // MARK: - 无障碍系统偏好查询
    @MainActor
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    @MainActor
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @MainActor
    static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// 高对比度下适当加粗描边，普通模式保持克制 1px 细边
    @MainActor
    static var borderLineWidth: CGFloat {
        increaseContrast ? 1.5 : 1.0
    }
}
