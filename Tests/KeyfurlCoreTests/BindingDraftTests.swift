import XCTest
import KeyfurlCore

final class BindingDraftTests: XCTestCase {
    private let shortcut = Shortcut(key: "d", modifiers: [.control, .option])

    func testWorkspaceMovesBothWaysWithOriginalIDsAndTargetOrder() throws {
        let workspace = Entry(name: "工作", kind: .workspace, customIcon: testIcon, enabled: false, key: "w", targets: [
            .init(kind: .file, value: "/tmp/"),
            .init(kind: .website, value: "example.org", browser: .edge, browserProfile: "Profile 1", privateBrowsing: true),
            .init(kind: .application, value: "/Applications/Safari.app")
        ])
        let group = Entry(name: "日常", key: "d", children: [workspace])
        let original = Config(menu: [group])
        var config = original
        var direct = BindingDraft(workspace, parent: group.id)
        direct.setGlobal(true)
        XCTAssertNil(direct.parent)
        XCTAssertNil(direct.entry.key)
        XCTAssertNil(direct.entry.shortcut)
        direct.entry.shortcut = shortcut
        try config.upsert(direct.entry, parent: direct.parent, global: direct.global)
        XCTAssertTrue(config.menu[0].children.isEmpty)
        XCTAssertEqual(config.hotkeys[0].id, workspace.id)
        XCTAssertEqual(config.hotkeys[0].targets, workspace.targets)

        var menu = BindingDraft(config.hotkeys[0])
        menu.setGlobal(false)
        XCTAssertNil(menu.entry.shortcut)
        menu.parent = group.id
        menu.entry.key = "w"
        try config.upsert(menu.entry, parent: menu.parent, global: menu.global)
        XCTAssertEqual(config, original)
    }

    func testWebsiteKeepsOptionsAndCanShareDirectShortcut() throws {
        let website = Entry(name: "搜索", kind: .website, value: "example.org/search?lang=zh#help", key: "s",
                            browser: .chrome, browserProfile: "Default", privateBrowsing: true, query: "q={input}")
        let other = Entry(name: "文件", kind: .file, value: "/tmp/", shortcut: shortcut)
        var config = Config(menu: [website], hotkeys: [other])
        var draft = BindingDraft(website)
        draft.setGlobal(true)
        draft.entry.shortcut = shortcut
        XCTAssertNil(draft.rollbackConflict(in: config, occupied: []))
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        var expected = website
        expected.key = nil
        expected.shortcut = shortcut
        XCTAssertEqual(config.hotkeys, [other, expected])
        XCTAssertTrue(config.menu.isEmpty)
    }

    func testGroupCannotBecomeDirect() {
        let group = Entry(name: "分组", key: "g")
        var draft = BindingDraft(group)
        XCTAssertNotNil(draft.conversionIssue)
        draft.setGlobal(true)
        XCTAssertFalse(draft.global)
        XCTAssertFalse(draft.isConverting)
        XCTAssertEqual(draft.entry, group)
    }

    func testScopeRequiresExplicitRemoval() {
        for mode in [ApplicationScope.Mode.include, .exclude] {
            let item = Entry(name: "文档", kind: .file, value: "/tmp/", shortcut: shortcut,
                             scope: .init(mode, bundleIDs: ["com.apple.finder"]))
            var draft = BindingDraft(item)
            draft.setGlobal(false)
            XCTAssertTrue(draft.global)
            XCTAssertEqual(draft.entry, item)
            draft.entry.scope = .global
            draft.setGlobal(false)
            XCTAssertFalse(draft.global)
            XCTAssertNil(draft.entry.shortcut)
        }
    }

    func testQuickPeekBlocksConversionUntilSwitchedToToggle() throws {
        let app = Entry(name: "浏览器", kind: .application, value: "/Applications/Safari.app",
                        shortcut: shortcut, applicationMode: .quickPeek)
        var draft = BindingDraft(app)
        draft.setGlobal(false)
        XCTAssertTrue(draft.global)
        XCTAssertEqual(draft.entry, app)
        draft.entry.applicationMode = .toggle
        draft.entry.cycleWindows = true
        draft.setGlobal(false)
        draft.entry.key = "s"
        var config = Config(hotkeys: [app])
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        XCTAssertTrue(config.hotkeys.isEmpty)
        XCTAssertTrue(config.menu[0].cycleWindows)
        XCTAssertEqual(config.menu[0].id, app.id)
    }

    func testSwitchingBackRestoresOriginalBindingAndParent() {
        let group = Entry(name: "常用", key: "g")
        let item = Entry(name: "文档", kind: .file, value: "/tmp/", key: "f")
        var draft = BindingDraft(item, parent: group.id)
        draft.setGlobal(true)
        draft.entry.shortcut = shortcut
        draft.setGlobal(false)
        XCTAssertEqual(draft.entry, item)
        XCTAssertEqual(draft.parent, group.id)
        XCTAssertFalse(draft.global)
        XCTAssertFalse(draft.isConverting)
    }

    func testOnlyConflictingOrOccupiedShortcutsRollBackConversion() {
        let item = Entry(name: "文档", kind: .file, value: "/tmp/", key: "f")
        let group = Entry(name: "常用", key: "g", children: [item])
        let config = Config(menu: [group])
        var draft = BindingDraft(item, parent: group.id)
        let screenshot = Shortcut(key: "3", modifiers: [.command, .shift])
        for conflict in [config.leader, screenshot, shortcut] {
            draft.setGlobal(true)
            draft.entry.shortcut = conflict
            XCTAssertNotNil(draft.rollbackConflict(in: config, occupied: [screenshot, shortcut]))
            XCTAssertEqual(draft.entry, item)
            XCTAssertEqual(draft.parent, group.id)
            XCTAssertFalse(draft.global)
            XCTAssertFalse(draft.isConverting)
        }
        draft.setGlobal(true)
        draft.entry.shortcut = screenshot
        XCTAssertNil(draft.rollbackConflict(in: config, occupied: [shortcut]))
        XCTAssertTrue(draft.global)
        XCTAssertEqual(draft.entry.shortcut, screenshot)
    }

    func testShortcutConflictKeepsWorkspaceEditsMadeDuringConversion() {
        let file = WorkspaceTarget(kind: .file, value: "/tmp/")
        let site = WorkspaceTarget(kind: .website, value: "example.org", browser: .safari)
        let workspace = Entry(name: "工作", kind: .workspace, key: "w", targets: [file])
        let group = Entry(name: "常用", key: "g", children: [workspace])
        let config = Config(menu: [group])
        var draft = BindingDraft(workspace, parent: group.id)
        draft.setGlobal(true)
        draft.entry.name = "晨间阅读"
        draft.entry.targets.insert(site, at: 0)
        draft.entry.shortcut = config.leader
        XCTAssertNotNil(draft.rollbackConflict(in: config, occupied: []))
        var expected = workspace
        expected.name = "晨间阅读"
        expected.targets = [site, file]
        XCTAssertEqual(draft.entry, expected)
        XCTAssertEqual(draft.parent, group.id)
        XCTAssertFalse(draft.global)
        XCTAssertFalse(draft.isConverting)
    }

    func testConflictRemovesDirectOnlyOptionsAddedDuringConversion() {
        let app = Entry(name: "浏览器", kind: .application, value: "/Applications/Safari.app", key: "s")
        let config = Config(menu: [app])
        var draft = BindingDraft(app)
        draft.setGlobal(true)
        draft.entry.enabled = false
        draft.entry.scope = .init(.include, bundleIDs: ["com.apple.finder"])
        draft.entry.applicationMode = .quickPeek
        draft.entry.shortcut = config.leader
        XCTAssertNotNil(draft.rollbackConflict(in: config, occupied: []))
        var expected = app
        expected.enabled = false
        XCTAssertEqual(draft.entry, expected)
        XCTAssertFalse(draft.global)
        XCTAssertFalse(draft.isConverting)
    }

    func testSiblingConflictAfterChoosingParentRestoresDirectDraft() {
        let direct = Entry(name: "文档", kind: .file, value: "/tmp/", shortcut: shortcut)
        let group = Entry(name: "常用", key: "g", children: [Entry(name: "占用", enabled: false, key: "f")])
        let config = Config(menu: [group], hotkeys: [direct])
        var draft = BindingDraft(direct)
        draft.setGlobal(false)
        draft.entry.name = "新名称"
        draft.entry.key = "f"
        XCTAssertNil(draft.rollbackConflict(in: config, occupied: []))
        draft.parent = group.id
        XCTAssertNotNil(draft.rollbackConflict(in: config, occupied: []))
        var expected = direct
        expected.name = "新名称"
        XCTAssertEqual(draft.entry, expected)
        XCTAssertNil(draft.parent)
        XCTAssertTrue(draft.global)
        XCTAssertFalse(draft.isConverting)
    }
}
