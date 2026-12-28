import KeyfurlCore
import XCTest

final class PaletteDetailTests: XCTestCase {
    func testSameNameAndIconShowOnlyNormalizedHosts() {
        let sites = ["HTTP://Docs.Example:8443/private?token=secret#account", "//work.example/find"]
            .map { Entry(name: "搜索", kind: .website, value: $0, customIcon: testIcon) }
        XCTAssertEqual(sites.map(\.paletteDetail), ["docs.example", "work.example"])
    }

    func testSameHostDistinguishesBrowserProfileAndPrivacy() {
        var site = Entry(name: "搜索", kind: .website, value: "work.example", browser: .safari)
        XCTAssertEqual(site.paletteDetail, "work.example · Safari")
        site.browser = .chrome
        site.browserProfile = "Default"
        XCTAssertEqual(site.paletteDetail, "work.example · Google Chrome · Default")
        site.browserProfile = "Profile 2"
        XCTAssertEqual(site.paletteDetail, "work.example · Google Chrome · Profile 2")
        site.privateBrowsing = true
        XCTAssertEqual(site.paletteDetail, "work.example · Google Chrome · Profile 2 · 隐私模式")
    }

    func testDeclaredSourcesAppearOnceInStableOrderWithoutParameterValues() {
        let site = Entry(kind: .website, value: "search.example/private?account=secret#section",
                         browser: .edge, privateBrowsing: true,
                         query: "q={input}{selection}&extra=prefix{clipboard}suffix&again={clipboard}&key=secret")
        XCTAssertEqual(site.paletteDetail, "search.example · Microsoft Edge · 隐私模式 · 剪贴板、选区、手输")
    }

    func testOnlyRealTemplateTokensCountAsSources() {
        var site = Entry(kind: .website, value: "search.example/?q=%7Binput%7D#/search?q={clipboard}")
        XCTAssertEqual(site.paletteDetail, "search.example")
        site.query = "q={selection}&literal=%7Binput%7D"
        XCTAssertEqual(site.paletteDetail, "search.example · 选区")
        site.query = "q={input}&literal=%7bclipboard%7d"
        XCTAssertEqual(site.paletteDetail, "search.example · 手输")
        site.query = "q={clipboard}"
        XCTAssertEqual(site.paletteDetail, "search.example · 剪贴板")
    }

    func testNonWebsitesAndInvalidAddressesHaveNoDetail() {
        for kind in EntryKind.allCases where kind != .website {
            XCTAssertNil(Entry(kind: kind, value: "work.example").paletteDetail)
        }
        XCTAssertNil(Entry(kind: .website, value: "https://user:secret@work.example/").paletteDetail)
    }
}
