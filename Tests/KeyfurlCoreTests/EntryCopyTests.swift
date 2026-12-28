import Foundation
import XCTest
import KeyfurlCore

final class EntryCopyTests: XCTestCase {
    private let shortcut = Shortcut(key: "s", modifiers: [.control, .option])
    private let site = Entry(name: "查询", kind: .website, value: "example.org/search?lang=zh#help", key: "q",
                             browser: .chrome, browserProfile: "Profile 2", privateBrowsing: true, query: "q={input}")

    func testSiblingCopyRequiresNewKeyAndCannotSwapWithSource() throws {
        let parent = Entry(name: "工具", key: "t", children: [site])
        var config = Config(menu: [parent])
        let original = config
        var draft = config.copyDraft(of: site)
        XCTAssertFalse(draft.global)
        XCTAssertEqual(draft.parent, parent.id)
        XCTAssertNil(draft.entry.key)
        XCTAssertNil(draft.entry.shortcut)
        XCTAssertNotEqual(draft.entry.id, site.id)
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: draft.parent, global: draft.global))
        draft.entry.key = site.key
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        XCTAssertNil(draft.swapCandidate(in: config))
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: draft.parent, global: draft.global))
        XCTAssertEqual(config, original)

        draft.entry.key = "s"
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        var expected = site
        expected.id = draft.entry.id
        expected.key = "s"
        XCTAssertEqual(config.menu[0].children, [site, expected])
    }

    func testCrossProfileGroupRenewsEveryIDAndKeepsDescendantsInOrder() throws {
        let workspace = Entry(name: "工作", kind: .workspace, customIcon: testIcon, enabled: false, key: "w", targets: [
            .init(kind: .website, value: "example.org", browser: .edge, browserProfile: "Default", privateBrowsing: true),
            .init(kind: .file, value: "/tmp/")
        ])
        let nested = Entry(name: "内层", key: "n", children: [workspace])
        let group = Entry(name: String(repeating: "分组", count: 4096), customIcon: testIcon, enabled: false,
                          key: "g", children: [site, nested])
        let source = LauncherProfile(name: "工作", menu: [Entry(name: "外层", key: "a", children: [group])])
        var config = Config.empty
        config.profiles.append(source)
        let active = config.activeProfileID
        var draft = config.copyDraft(of: group)
        XCTAssertEqual(draft.entry.name, group.name, "菜单显示时的截断不能改变副本名称")
        XCTAssertNil(draft.parent)
        XCTAssertNil(draft.entry.key)
        XCTAssertFalse(draft.global)

        func ids(_ entry: Entry) -> [UUID] {
            [entry.id] + entry.targets.map(\.id) + entry.children.flatMap(ids)
        }
        let all = ids(group) + ids(draft.entry) + ids(config.copyDraft(of: group).entry)
        XCTAssertEqual(Set(all).count, ids(group).count * 3)

        // 标识符已独立核对，比较其他字段时统一替换为同一个值。
        func withoutIDs(_ entry: Entry) -> Entry {
            var item = entry
            item.id = group.id
            item.children = entry.children.map(withoutIDs)
            for index in item.targets.indices { item.targets[index].id = group.id }
            return item
        }

        draft.entry.key = "c"
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        XCTAssertEqual(config.activeProfileID, active)
        XCTAssertEqual(config.profiles[1], source)
        var expected = withoutIDs(group)
        expected.key = "c"
        XCTAssertEqual(config.menu.map(withoutIDs), [expected])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
    }

    func testDirectCopyKeepsScopeAndModeWithNoImplicitShortcut() throws {
        let app = Entry(name: "预览", kind: .application, value: "/Applications/Safari.app", shortcut: shortcut,
                        applicationMode: .quickPeek, scope: .init(.include, bundleIDs: ["com.apple.finder"]))
        let source = LauncherProfile(name: "工作", hotkeys: [app])
        var config = Config.empty
        config.profiles.append(source)
        var draft = config.copyDraft(of: app)
        XCTAssertTrue(draft.global)
        XCTAssertNil(draft.parent)
        XCTAssertNil(draft.entry.shortcut)
        XCTAssertNil(draft.entry.key)
        XCTAssertNotEqual(draft.entry.id, app.id)
        let original = config
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: nil, global: draft.global))
        draft.entry.shortcut = config.leader
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: nil, global: draft.global))
        XCTAssertEqual(config, original)

        draft.entry.shortcut = Shortcut(key: "d", modifiers: [.control, .option])
        try config.upsert(draft.entry, parent: nil, global: draft.global)
        XCTAssertEqual(config.hotkeys.first?.scope, app.scope)
        XCTAssertEqual(config.hotkeys.first?.applicationMode, .quickPeek)
        XCTAssertEqual(config.profiles[1], source)
        let sibling = config.copyDraft(of: draft.entry)
        XCTAssertTrue(sibling.global)
        XCTAssertNil(sibling.entry.shortcut)
    }

    func testRejectsTooDeepCopyAndDuplicateChildKeyWithoutChangingEitherProfile() throws {
        var group = Entry(name: "分组", key: "g", children: [site, Entry(name: "文档", key: "d")])
        for _ in 2..<ConfigStore.maximumDepth { group = Entry(name: "上层", key: "g", children: [group]) }
        let parent = Entry(name: "目标", key: "p")
        var config = Config(menu: [parent])
        config.profiles.append(LauncherProfile(name: "来源", menu: [group]))
        let original = config
        try ConfigStore.validate(config)
        var draft = config.copyDraft(of: group, parent: parent.id)
        draft.entry.key = "c"
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: draft.parent, global: draft.global)) {
            XCTAssertTrue($0.localizedDescription.contains("层"))
        }
        var invalid = config.copyDraft(of: group)
        invalid.entry.key = "i"
        invalid.entry.children.append(Entry(name: "重复", enabled: false, key: "g"))
        XCTAssertThrowsError(try config.upsert(invalid.entry, parent: nil, global: false)) {
            XCTAssertTrue($0.localizedDescription.contains("同级"))
        }
        XCTAssertEqual(config, original)
        try config.upsert(draft.entry, parent: nil, global: draft.global)
        XCTAssertEqual(config.profiles[1], original.profiles[1])
    }

    func testCopyCountsWholeSubtreeAcrossProfiles() throws {
        let group = Entry(name: "分组", key: "g", children: [site])
        let hotkeys = (0..<(ConfigStore.maximumEntries - 3)).map { _ in
            Entry(name: "文档", kind: .file, value: "/tmp/", shortcut: shortcut)
        }
        var config = Config(hotkeys: hotkeys)
        config.profiles.append(LauncherProfile(name: "来源", menu: [group]))
        try ConfigStore.validate(config)
        let original = config
        var draft = config.copyDraft(of: group)
        draft.entry.key = "c"
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: nil, global: draft.global)) {
            XCTAssertTrue($0.localizedDescription.contains(String(ConfigStore.maximumEntries)))
        }
        XCTAssertEqual(config, original)
        config.hotkeys.removeLast()
        try config.upsert(draft.entry, parent: nil, global: draft.global)
        XCTAssertEqual(config.menu, [draft.entry])
    }
}
