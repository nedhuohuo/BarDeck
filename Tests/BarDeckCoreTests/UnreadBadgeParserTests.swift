import BarDeckCore
import XCTest

final class UnreadBadgeParserTests: XCTestCase {
    func testAcceptsPurePositiveUnreadCounts() {
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "2", appName: "微信"), "2")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "43", appName: "钉钉"), "43")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "99+", appName: "Slack"), "99+")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "999+", appName: "飞书"), "999+")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "  43 \n", appName: "微信"), "43")
    }

    func testAcceptsAppNamePrefixedUnreadCountsWithWhitespace() {
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "微信 40", appName: "微信"), "40")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "钉钉   19+", appName: "钉钉"), "19+")
        XCTAssertEqual(UnreadBadgeParser.parse(axTitle: "  微信 \t 40 \n", appName: " 微信 "), "40")
    }

    func testRejectsEmptyZeroAndInvalidNumericFormats() {
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: nil, appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "   ", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "0", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "00", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "01", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "0+", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "+", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "99++", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "12.5", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "微信 0", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "微信 01", appName: "微信"))
    }

    func testRejectsNonUnreadTitlesAndMalformedPrefixes() {
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "密码", appName: "密码"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "square_menu_icon", appName: "Easydict"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "apple.passwords", appName: "密码"))
        XCTAssertNil(
            UnreadBadgeParser.parse(axTitle: "com.apple.Passwords.MenuBarExtra", appName: "密码")
        )
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "WeChat 43 unread", appName: "WeChat"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "微信40", appName: "微信"))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "微信 40", appName: ""))
        XCTAssertNil(UnreadBadgeParser.parse(axTitle: "钉钉 40", appName: "微信"))
    }
}
