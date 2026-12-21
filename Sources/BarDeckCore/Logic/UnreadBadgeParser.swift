import Foundation

/// 菜单栏状态项 `AXTitle` 未读数胶囊单一真源解析器。
/// 仅接受明确的正整数未读数形式，过滤所有非未读技术标题（如图标名、Bundle ID、状态文本）。
public enum UnreadBadgeParser {
    /// 从原始 `axTitle` 中提取可渲染的未读数胶囊文案；不符合契约时一律返回 `nil`。
    /// 仅允许两种明确形式：
    /// 1. 裁剪后的整串为正整数未读数（`^[1-9][0-9]*\+?$`）；
    /// 2. 裁剪后的 `appName` 非空，且以 `trimmedAppName` + 至少 1 个空白字符 + 正整数未读数构成。
    public static func parse(axTitle: String?, appName: String) -> String? {
        guard let trimmedTitle = axTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedTitle.isEmpty else {
            return nil
        }

        if isValidUnreadCount(trimmedTitle) {
            return trimmedTitle
        }

        let trimmedAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAppName.isEmpty, trimmedTitle.hasPrefix(trimmedAppName) else {
            return nil
        }

        let remainder = trimmedTitle.dropFirst(trimmedAppName.count)
        guard let firstAfterPrefix = remainder.unicodeScalars.first,
              CharacterSet.whitespacesAndNewlines.contains(firstAfterPrefix) else {
            return nil
        }

        let candidate = String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidUnreadCount(candidate) ? candidate : nil
    }

    /// 严格校验 ASCII 正整数未读数规则：`^[1-9][0-9]*\+?$`（不接受 `"0"`、前导零、小数或非数字）。
    private static func isValidUnreadCount(_ text: String) -> Bool {
        var scalars = text.unicodeScalars[...]
        guard !scalars.isEmpty else {
            return false
        }

        if scalars.last == "+" {
            scalars = scalars.dropLast()
        }

        guard let first = scalars.first, first >= "1" && first <= "9" else {
            return false
        }
        return scalars.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
    }
}
