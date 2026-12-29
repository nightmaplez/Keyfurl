import Foundation
import KeyfurlCore
import XCTest

final class SiblingKeySwapTests: XCTestCase {
    private let website = Entry(name: "查询", kind: .website, value: "example.org/search", customIcon: testIcon,
                                enabled: false, key: "s", browser: .chrome, browserProfile: "Profile 2",
                                privateBrowsing: true, query: "q={input}")
    private let app = Entry(name: "浏览器", kind: .application, value: "/Applications/Safari.app",
                            key: "a", cycleWindows: true)
    private let direct = Entry(name: "预览", kind: .application, value: "/Applications/Safari.app",
                               shortcut: .init(key: "a", modifiers: [.option]), applicationMode: .quickPeek,
                               scope: .init(.include, bundleIDs: ["com.apple.finder"]))

    func testRootSwapOnlyChangesKeysAndRoundTrips() throws {
        var config = Config(menu: [website, app], hotkeys: [direct])
        config.profiles.append(LauncherProfile(name: "工作", menu: [Entry(name: "工作应用", key: "a")]))
        var expected = config
        expected.menu[0].key = "a"
        expected.menu[1].key = "s"
        try config.swapSiblingKey(of: website.id, with: "a")
        XCTAssertEqual(config, expected)
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), expected)
    }

    func testNestedSwapIsLocalToOneParent() throws {
        let other = Entry(name: "其他", key: "a", children: [
            Entry(name: "网站", key: "s"), Entry(name: "应用", key: "a")
        ])
        let group = Entry(name: "工具", key: "s", children: [app, website])
        var config = Config(menu: [other, group])
        var expected = config
        expected.menu[1].children[0].key = "s"
        expected.menu[1].children[1].key = "a"
        try config.swapSiblingKey(of: website.id, with: "a")
        XCTAssertEqual(config, expected)
    }

    func testShortcutOnlySiblingNeitherBlocksNorParticipatesInSwap() throws {
        let group = Entry(name: "仅直达", shortcut: .init(key: "g", modifiers: [.option]))
        var config = Config(menu: [website, group, app])
        var draft = BindingDraft(website)
        draft.entry.key = "a"
        XCTAssertEqual(draft.swapCandidate(in: config), app)
        draft.confirmSwap(in: config)
        XCTAssertNil(draft.issue(in: config, occupied: []))
        try config.swapSiblingKey(of: website.id, with: "a")
        XCTAssertEqual(config.menu.map(\.key), ["a", nil, "s"])
        XCTAssertEqual(config.menu[1], group)
        try ConfigStore.validate(config)

        var unkeyed = BindingDraft(group)
        unkeyed.entry.key = "s"
        XCTAssertNil(unkeyed.swapCandidate(in: config))
        unkeyed.confirmSwap(in: config)
        XCTAssertNotNil(unkeyed.issue(in: config, occupied: []))
        assertRejected(config, id: group.id, key: "s")
    }

    func testGroupAndActionKeepSubtreeAndOrder() throws {
        let group = Entry(name: "收藏", key: "f", children: [Entry(name: "搜索", key: "a", children: [website])])
        var config = Config(menu: [group, app])
        var expected = config
        expected.menu[0].key = "a"
        expected.menu[1].key = "f"
        try config.swapSiblingKey(of: group.id, with: "a")
        XCTAssertEqual(config, expected)
    }

    private func assertRejected(_ original: Config, id: UUID, key: String) {
        var config = original
        XCTAssertThrowsError(try config.swapSiblingKey(of: id, with: key))
        XCTAssertEqual(config, original)
    }

    func testRejectsMissingSelfOtherParentDirectAndUnknownKeys() {
        let group = Entry(name: "组", key: "g", children: [app])
        let config = Config(menu: [group, website], hotkeys: [direct])
        for key in ["a", "s", "z", "backspace", "escape", "A", ""] {
            assertRejected(config, id: website.id, key: key)
        }
        assertRejected(config, id: app.id, key: "s")
        assertRejected(config, id: direct.id, key: "g")
        assertRejected(config, id: UUID(), key: "g")
    }

    func testRejectsAmbiguousAndInvalidBindingsOnEitherSide() {
        var draft = BindingDraft(website)
        draft.entry.key = "a"
        for extra in [Entry(name: "重复", key: "a"), Entry(name: "重复", key: "s"), app, website] {
            let config = Config(menu: [website, app, extra])
            assertRejected(config, id: website.id, key: "a")
            XCTAssertNil(draft.swapCandidate(in: config))
            XCTAssertNotNil(draft.issue(in: config, occupied: []))
        }
        let reserved = Entry(name: "保留键", key: "escape")
        let config = Config(menu: [website, reserved])
        assertRejected(config, id: website.id, key: "escape")
        assertRejected(config, id: reserved.id, key: "s")
    }

    func testRejectsDuplicateKeysOutsideSwapPair() {
        let config = Config(menu: [website, app, Entry(name: "甲", key: "x"), Entry(name: "乙", key: "x")])
        assertRejected(config, id: website.id, key: "a")
        var draft = BindingDraft(website)
        draft.entry.key = "a"
        XCTAssertNil(draft.swapCandidate(in: config))
    }

    func testConfirmationDoesNotTransferToANewOwnerOfTheKey() {
        var config = Config(menu: [website, app])
        var draft = BindingDraft(website)
        draft.entry.key = "a"
        draft.confirmSwap(in: config)
        config.menu[1] = Entry(name: "其他", key: "a")
        XCTAssertNil(draft.pendingSwap(in: config))
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
    }

    func testConflictRequiresExplicitConfirmationAndKeepsDraftEdits() throws {
        let config = Config(menu: [website, app])
        var draft = BindingDraft(website)
        draft.entry.name = "搜索文档"
        draft.entry.value = "docs.example.org"
        draft.entry.enabled = true
        draft.entry.key = "a"
        let edited = draft.entry
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        XCTAssertNil(draft.pendingSwap(in: config))
        XCTAssertEqual(draft.swapCandidate(in: config), app)
        draft.confirmSwap(in: config)
        XCTAssertNil(draft.issue(in: config, occupied: []))
        XCTAssertEqual(draft.entry, edited)
        draft.entry.customIcon = nil
        var candidate = config
        let key = try XCTUnwrap(draft.pendingSwap(in: config)?.key)
        try candidate.swapSiblingKey(of: draft.entry.id, with: key)
        try candidate.upsert(draft.entry, parent: draft.parent, global: draft.global)
        var changedApp = app
        changedApp.key = "s"
        XCTAssertEqual(candidate.menu, [draft.entry, changedApp])
        XCTAssertEqual(config.menu, [website, app])
    }

    func testChangingKeyParentOrBindingRequiresFreshConfirmation() {
        let group = Entry(name: "其他", key: "g", children: [Entry(name: "同键", key: "a")])
        let config = Config(menu: [website, app, group], hotkeys: [direct])
        var draft = BindingDraft(website)
        draft.entry.key = "a"
        draft.confirmSwap(in: config)
        draft.entry.key = "g"
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        draft.entry.key = "a"
        XCTAssertNil(draft.pendingSwap(in: config))
        draft.confirmSwap(in: config)
        draft.parent = group.id
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        XCTAssertNil(draft.swapCandidate(in: config))
        draft.parent = nil
        XCTAssertNil(draft.pendingSwap(in: config))
        draft.confirmSwap(in: config)
        draft.setGlobal(true)
        XCTAssertNil(draft.swapCandidate(in: config))
        draft.setGlobal(false)
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        XCTAssertNil(BindingDraft(Entry(name: "新增", key: "a")).swapCandidate(in: config))
    }
}
