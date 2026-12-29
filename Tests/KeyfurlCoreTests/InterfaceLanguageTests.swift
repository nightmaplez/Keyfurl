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
        XCTAssertEqual(english.text("动态路径段不能是「.」或「..」，浏览器会改变目标路径。请更换内容。"),
                       "A dynamic path segment can’t be “.” or “..” because the browser would change the destination path. Use a different value.")
    }

    func testDropAndGroupEnglishLabelsAndCounts() {
        let english = InterfaceLanguage.english
        let name = "Safari · 100%"
        XCTAssertEqual(english.text("添加当前应用（\(name)）…"), "Add Current App (Safari · 100%)…")
        XCTAssertEqual(english.text("打开分组「\(name)」"), "Open group “Safari · 100%”")
        XCTAssertEqual(english.text("请至少绑定菜单单键或直达快捷键。"), "Assign a menu key, a direct shortcut, or both.")
        XCTAssertEqual(english.text("清除菜单单键"), "Clear menu key")
        XCTAssertEqual(english.text("点选"), "Click")
        let added = 1, invalid = 2, duplicates = 3, excess = 4
        let summary = english.text("已添加 \(added) 项，跳过无效 \(invalid) 项、重复 \(duplicates) 项、超限 \(excess) 项。")
        XCTAssertEqual(summary, "Added 1. Skipped 2 invalid, 3 duplicate, and 4 over the limit. ")
        XCTAssertEqual(english.text("工作区网址不能包含动态占位符。"), "Workspace URLs can’t contain dynamic placeholders.")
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
