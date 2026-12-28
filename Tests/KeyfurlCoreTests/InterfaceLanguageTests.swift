import Foundation
import XCTest
@testable import KeyfurlCore

final class InterfaceLanguageTests: XCTestCase {
    func testEnglishResourcesAndChineseSource() {
        let english = InterfaceLanguage.english
        let chinese = InterfaceLanguage.chinese
        XCTAssertEqual(english.text("通用设置"), "General")
        XCTAssertEqual(chinese.text("通用设置"), "通用设置")
        XCTAssertEqual(english.text("浅色"), "Light")
        XCTAssertEqual(english.text("深色"), "Dark")
        XCTAssertEqual(english.text("跟随系统"), "System")
        XCTAssertEqual(english.text("语言"), "Language")
        XCTAssertEqual(english.text("展开引导菜单"), "Open Launcher Menu")
        XCTAssertEqual(english.text("辅助功能已授权"), "Accessibility access granted")
        XCTAssertEqual(english.text("请填写有效的 HTTP 或 HTTPS 网址。"), "Enter a valid HTTP or HTTPS URL.")
    }

    func testInterpolationKeepsArgumentsVerbatim() {
        let name = "通用设置 50% %@ %2F"
        let count = 12
        XCTAssertEqual(InterfaceLanguage.chinese.text("删除「\(name)」？"), "删除「\(name)」？")
        XCTAssertEqual(InterfaceLanguage.english.text("删除「\(name)」？"), "Delete “\(name)”?")
        XCTAssertEqual(InterfaceLanguage.english.text("直达键状态  ·  \(count)/\(count) 项生效"),
                       "Direct shortcuts  ·  12/12 active")
    }
}
