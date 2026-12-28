import Foundation
import XCTest
import KeyfurlCore

final class WorkspaceCopyTests: XCTestCase {
    func testCandidatesFollowActiveMenuAndHotkeyOrder() throws {
        let app = Entry(name: "日历", kind: .application, value: "/System/Applications/Calendar.app", key: "c")
        let file = Entry(name: "笔记", kind: .file, value: "/tmp/notes.txt", key: "n")
        let folder = Entry(name: "资料", kind: .file, value: "/tmp/docs/", key: "d")
        let group = Entry(name: "工作", key: "w", children: [app, Entry(name: "文档", key: "f", children: [file])])
        let site = Entry(name: "文档", kind: .website, value: "example.org", shortcut: .init(key: "d", modifiers: [.option]))
        var config = Config(menu: [group, folder], hotkeys: [site])
        let other = LauncherProfile(name: "演示", menu: [Entry(name: "首页", kind: .website, value: "example.com", key: "h")])
        config.profiles.append(other)
        let selection = WorkspaceSelection()
        let candidates = selection.candidates(in: config) { _ in "⌥D" }
        XCTAssertEqual(candidates.map(\.entry), [app, file, folder, site])
        XCTAssertEqual(candidates.map(\.source), ["工作", "工作 › 文档", "引导键菜单", "直达 ⌥D"])
        XCTAssertEqual(candidates.map(\.hint), ["Calendar.app", "notes.txt", "docs", "example.org"])
        XCTAssertEqual(candidates.last?.entry.shortcut, site.shortcut)
        try config.activateProfile(other.id)
        XCTAssertEqual(selection.candidates(in: config).map(\.entry), other.menu)
        var draft = Entry(kind: .workspace)
        XCTAssertFalse(draft.appendTargets(copying: [site.id], from: config))
        XCTAssertTrue(draft.targets.isEmpty)
    }

    func testSelectionKeepsCheckOrderAcrossGroupHostAndShortcutSearches() throws {
        let first = Entry(name: "文档", kind: .website, value: "alpha.example.org/start", key: "d")
        let second = Entry(name: "文档", kind: .website, value: "beta.example.org/guide", key: "d")
        let direct = Entry(name: "文档", kind: .file, value: "/tmp/guide.pdf", shortcut: .init(key: "g", modifiers: [.option]))
        let config = Config(menu: [Entry(name: "项目", key: "p", children: [
            Entry(name: "设计", key: "a", children: [first]),
            Entry(name: "开发", key: "b", children: [second])
        ])], hotkeys: [direct])
        var selection = WorkspaceSelection()
        let all = selection.candidates(in: config) { _ in "⌥G" }
        XCTAssertEqual(all.map(\.source), ["项目 › 设计", "项目 › 开发", "直达 ⌥G"])
        XCTAssertEqual(all.map(\.hint), ["alpha.example.org", "beta.example.org", "guide.pdf"])

        selection.query = "直达 ⌥G"
        let shortcuts = selection.candidates(in: config) { _ in "⌥G" }
        XCTAssertEqual(shortcuts.map(\.id), [direct.id])
        selection.toggle(try XCTUnwrap(shortcuts.first).id)
        selection.query = "开发 文档"
        selection.toggle(try XCTUnwrap(selection.candidates(in: config).first).id)
        selection.query = " 项目  ALPHA "
        selection.toggle(try XCTUnwrap(selection.candidates(in: config).first).id)
        selection.query = "不存在"
        XCTAssertTrue(selection.candidates(in: config).isEmpty)
        XCTAssertEqual(selection.ids, [direct.id, second.id, first.id])
        var draft = Entry(kind: .workspace)
        XCTAssertTrue(draft.appendTargets(copying: selection.ids, from: config))
        XCTAssertEqual(draft.targets.map(\.value), [direct.value, second.value, first.value])
        selection.toggle(second.id)
        selection.toggle(second.id)
        XCTAssertEqual(selection.ids, [direct.id, first.id, second.id])
    }

    func testLongAncestorMatchesAcrossSubgroups() {
        let shared = String(repeating: "A", count: 128 * 1024) + "Launch"
        let groups = (0..<10).map { index in
            Entry(name: "分区\(index)", key: String(index), children: [
                Entry(name: "文档", kind: .website, value: "example.org/\(index)", key: "d")
            ])
        }
        let config = Config(menu: [Entry(name: shared, key: "g", children: groups)])
        var selection = WorkspaceSelection()
        selection.query = "launch"
        XCTAssertEqual(selection.candidates(in: config).map(\.entry), groups.flatMap(\.children))
        selection.query = "launch 分区3"
        XCTAssertEqual(selection.candidates(in: config).map(\.source), [shared + " › 分区3"])
    }

    func testCandidatesAndCopyRejectScopesQueriesGroupsAndWorkspaces() {
        let queries = QuerySource.allCases.map { Entry(kind: .website, value: "example.org", query: "q=" + $0.token) }
        let group = Entry(kind: .group, children: queries)
        let nested = Entry(kind: .workspace, targets: [.init(kind: .website, value: "example.org")])
        let included = Entry(kind: .file, value: "/tmp/", scope: .init(.include, bundleIDs: ["com.apple.finder"]))
        let excluded = Entry(kind: .application, value: "/Applications/Safari.app",
                             scope: .init(.exclude, bundleIDs: ["com.apple.Safari"]))
        let config = Config(menu: [group, nested], hotkeys: [included, excluded])
        XCTAssertTrue(WorkspaceSelection().candidates(in: config).isEmpty)
        var draft = Entry(kind: .workspace)
        let file = Entry(name: "资料", kind: .file, value: "/tmp/", key: "f")
        var mixed = config
        mixed.menu.append(file)
        for action in config.menu + config.hotkeys + queries {
            XCTAssertFalse(draft.appendTargets(copying: [action.id], from: mixed))
            XCTAssertFalse(draft.appendTargets(copying: [file.id, action.id], from: mixed))
            XCTAssertTrue(draft.targets.isEmpty)
        }
        XCTAssertFalse(draft.appendTargets(copying: [file.id, UUID()], from: mixed))
        XCTAssertFalse(draft.appendTargets(copying: [file.id, file.id], from: mixed))
        XCTAssertTrue(draft.targets.isEmpty)
    }

    func testExistingLocalTargetRejectsSingleAndWholeBatch() {
        let folder = Entry(name: "资料", kind: .file, value: "/tmp/docs/", key: "f")
        let alias = Entry(name: "别名", kind: .file, value: "/tmp/project/../docs/", key: "a")
        let site = Entry(name: "新项目", kind: .website, value: "example.org", key: "n")
        let config = Config(menu: [folder, alias, site])
        let original = Entry(kind: .workspace, targets: [.init(kind: .file, value: folder.value)])
        let candidates = WorkspaceSelection().candidates(in: config, excluding: original.targets)
        XCTAssertEqual(candidates.map(\.entry), [site])
        var draft = original
        XCTAssertFalse(draft.appendTargets(copying: [folder.id], from: config))
        XCTAssertFalse(draft.appendTargets(copying: [site.id, alias.id], from: config))
        XCTAssertEqual(draft, original)
    }

    func testDifferentSourcesForSameWebsiteRollBackWholeBatch() {
        let menu = Entry(name: "项目", kind: .website, value: "EXAMPLE.org/docs", key: "m",
                         browser: .edge, browserProfile: "Default", privateBrowsing: true)
        let direct = Entry(name: "文档", kind: .website, value: "https://example.org/docs",
                           shortcut: .init(key: "d", modifiers: [.option]),
                           browser: .edge, browserProfile: "Default", privateBrowsing: true)
        let config = Config(menu: [menu], hotkeys: [direct])
        var selection = WorkspaceSelection()
        XCTAssertEqual(selection.candidates(in: config).map(\.id), [menu.id, direct.id])
        selection.toggle(direct.id)
        XCTAssertEqual(selection.candidates(in: config).map(\.id), [direct.id])
        selection.query = "项目"
        XCTAssertTrue(selection.candidates(in: config).isEmpty)
        selection.toggle(direct.id)
        XCTAssertEqual(selection.candidates(in: config).map(\.id), [menu.id])

        var draft = Entry(kind: .workspace)
        XCTAssertFalse(draft.appendTargets(copying: [direct.id, menu.id], from: config))
        XCTAssertTrue(draft.targets.isEmpty)
        XCTAssertTrue(draft.appendTargets(copying: [direct.id], from: config))
        selection.toggle(menu.id)
        XCTAssertTrue(selection.candidates(in: config, excluding: draft.targets).isEmpty)
        XCTAssertFalse(draft.appendTargets(copying: [menu.id], from: config))
    }

    func testWebsiteRootAndDefaultPortAliasesAreExcludedAndRejected() {
        let pairs = [
            ("example.org", "https://example.org/"),
            ("example.org", "https://example.org:443/"),
            ("http://EXAMPLE.org:80/", "http://example.org"),
            ("https://example.org:443/docs?q=x", "example.org/docs?q=x")
        ]
        for (address, alias) in pairs {
            let existing = WorkspaceTarget(kind: .website, value: address)
            let source = Entry(name: "网站", kind: .website, value: alias, key: "s")
            let config = Config(menu: [source])
            var draft = Entry(kind: .workspace, targets: [existing])
            XCTAssertTrue(WorkspaceSelection().candidates(in: config, excluding: draft.targets).isEmpty, alias)
            XCTAssertFalse(draft.appendTargets(copying: [source.id], from: config), alias)
            XCTAssertEqual(draft.targets, [existing])
        }
    }

    func testWebsiteComparisonPreservesDistinctPathsPortsQueriesAndOriginalSpelling() {
        let addresses = ["example.org", "http://example.org:80/", "https://example.org:80/", "http://example.org:443/",
                         "example.org/docs", "example.org/docs/", "example.org?lang=en", "example.org/?lang=zh",
                         "https://EXAMPLE.org:443/docs#intro"]
        let sources = addresses.enumerated().map { Entry(name: "文档", kind: .website, value: $1, key: String($0)) }
        var draft = Entry(kind: .workspace)
        XCTAssertTrue(draft.appendTargets(copying: sources.map(\.id), from: Config(menu: sources)))
        XCTAssertEqual(draft.targets.map(\.value), addresses)
    }

    func testBrowserProfileAndPrivacyEachDistinguishWebsiteTargets() {
        let url = "https://example.org/docs"
        let original = WorkspaceTarget(kind: .website, value: url, browser: .chrome, browserProfile: "Default")
        let variants = [
            Entry(name: "浏览器", kind: .website, value: url, key: "a", browser: .edge, browserProfile: "Default"),
            Entry(name: "资料", kind: .website, value: url, key: "b", browser: .chrome, browserProfile: "Profile 1"),
            Entry(name: "隐私", kind: .website, value: url, key: "c", browser: .chrome, browserProfile: "Default", privateBrowsing: true)
        ]
        let config = Config(menu: variants)
        var draft = Entry(kind: .workspace, targets: [original])
        let candidates = WorkspaceSelection().candidates(in: config, excluding: draft.targets)
        XCTAssertEqual(candidates.map(\.entry), variants)
        XCTAssertTrue(draft.appendTargets(copying: candidates.map(\.id), from: config))
        XCTAssertEqual(draft.targets.map(\.browser), [.chrome, .edge, .chrome, .chrome])
        XCTAssertEqual(draft.targets.map(\.browserProfile), ["Default", "Default", "Profile 1", "Default"])
        XCTAssertEqual(draft.targets.map(\.privateBrowsing), [false, false, false, true])
    }

    func testSameNameWebsiteHintsAndReverseSelectionSurviveSave() throws {
        let address = "https://Docs.EXAMPLE.org:8443/private?token=secret#account"
        let sites = [
            Entry(name: "文档", kind: .website, value: address, key: "a", browser: .chrome, browserProfile: "Default"),
            Entry(name: "文档", kind: .website, value: address, key: "b", browser: .chrome, browserProfile: "Profile 2"),
            Entry(name: "文档", kind: .website, value: address, key: "c", browser: .chrome, browserProfile: "Profile 2",
                  privateBrowsing: true),
            Entry(name: "文档", kind: .website, value: address, key: "d", browser: .edge, browserProfile: "Profile 2",
                  privateBrowsing: true)
        ]
        var config = Config(menu: [Entry(name: "项目", key: "p", children: sites)])
        var selection = WorkspaceSelection()
        let rows = selection.candidates(in: config)
        XCTAssertEqual(rows.map(\.hint), [
            "docs.example.org · Google Chrome · Default",
            "docs.example.org · Google Chrome · Profile 2",
            "docs.example.org · Google Chrome · Profile 2 · 隐私模式",
            "docs.example.org · Microsoft Edge · Profile 2 · 隐私模式"
        ])
        for row in rows.reversed() { selection.toggle(row.id) }
        var draft = Entry(name: "工作区", kind: .workspace, key: "w")
        XCTAssertTrue(draft.appendTargets(copying: selection.ids, from: config))
        config.menu.append(draft)
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try ConfigStore.save(config, to: file)
        let reloaded = try ConfigStore.load(from: file)
        let targets = try XCTUnwrap(reloaded.menu.last?.targets)
        XCTAssertEqual(targets, draft.targets)
        let expected = sites.reversed()
        XCTAssertEqual(targets.map(\.value), expected.map(\.value))
        XCTAssertEqual(targets.map(\.browser), expected.map(\.browser))
        XCTAssertEqual(targets.map(\.browserProfile), expected.map(\.browserProfile))
        XCTAssertEqual(targets.map(\.privateBrowsing), expected.map(\.privateBrowsing))
    }

    func testWebsiteHintNeverFallsBackToAnAddressWithCredentials() {
        let site = Entry(name: "文档", kind: .website, value: "https://user:password@example.org/private?token=secret#account")
        XCTAssertEqual(WorkspaceSelection().candidates(in: Config(menu: [site])).first?.hint, "网站")
    }

    func testDisabledActionsAndDescendantsAreUnavailable() {
        let file = Entry(name: "资料", kind: .file, value: "/tmp/docs/", key: "f")
        let off = Entry(name: "停用", kind: .website, value: "closed.example.org", enabled: false, key: "s")
        let group = Entry(name: "外层", key: "g", children: [Entry(name: "内层", key: "i", children: [file])])
        let direct = Entry(name: "直达", kind: .website, value: "direct.example.org", enabled: false,
                           shortcut: .init(key: "d", modifiers: [.option]))
        var config = Config(menu: [group, off], hotkeys: [direct])
        var selection = WorkspaceSelection()
        XCTAssertEqual(selection.candidates(in: config).map(\.id), [file.id])
        selection.toggle(file.id)
        config.menu[0].enabled = false
        XCTAssertTrue(selection.candidates(in: config).isEmpty)
        var draft = Entry(kind: .workspace)
        XCTAssertFalse(draft.appendTargets(copying: [off.id], from: config))
        XCTAssertFalse(draft.appendTargets(copying: selection.ids, from: config))
        XCTAssertFalse(draft.appendTargets(copying: [direct.id], from: config))
        XCTAssertTrue(draft.targets.isEmpty)
        selection.reconcile(in: config, excluding: draft.targets)
        XCTAssertTrue(selection.ids.isEmpty)
    }

    func testDraftChangesDropUnavailableChoicesBeforeApplyingCapacity() {
        let first = Entry(name: "首页", kind: .website, value: "example.org", key: "a")
        let second = Entry(name: "文档", kind: .website, value: "example.org/docs", key: "b")
        let third = Entry(name: "新闻", kind: .website, value: "example.org/news", key: "c")
        let config = Config(menu: [first, second, third])
        var selection = WorkspaceSelection()
        for source in [first, third, second] { selection.toggle(source.id) }
        selection.query = "文档"
        var targets = (1...10).map { WorkspaceTarget(kind: .website, value: "example.org/\($0)") }
        targets.append(.init(kind: .website, value: "https://example.org:443/"))
        selection.reconcile(in: config, excluding: targets)
        XCTAssertEqual(selection.ids, [third.id])
        XCTAssertEqual(selection.remaining(after: targets), 0)
        targets.removeLast()
        selection.reconcile(in: config, excluding: targets)
        XCTAssertEqual(selection.ids, [third.id])
        XCTAssertEqual(selection.remaining(after: targets), 1)
        XCTAssertEqual(selection.query, "文档")
        targets += [WorkspaceTarget(kind: .website, value: "example.org/a"), WorkspaceTarget(kind: .website, value: "example.org/b")]
        XCTAssertEqual(selection.remaining(after: targets), 0)
        selection.reconcile(in: config, excluding: targets)
        XCTAssertTrue(selection.ids.isEmpty)
    }

    func testWebsiteCopiesAreIndependentAndPreserveBrowserOptions() throws {
        let address = "https://example.org/docs?lang=zh#start"
        var source = Entry(name: "文档", kind: .website, value: address, customIcon: testIcon, key: "d",
                           browser: .edge, browserProfile: "Profile 3", privateBrowsing: true)
        var draft = Entry(name: "项目", kind: .workspace, key: "w")
        var other = Entry(name: "私用", kind: .workspace, key: "p")
        XCTAssertTrue(draft.appendTargets(copying: [source.id], from: Config(menu: [source])))
        XCTAssertFalse(draft.appendTargets(copying: [source.id], from: Config(menu: [source])))
        XCTAssertTrue(other.appendTargets(copying: [source.id], from: Config(menu: [source])))
        let copies = draft.targets + other.targets
        XCTAssertEqual(Set([source.id] + copies.map(\.id)).count, 3)

        source.value = "example.com"
        source.browser = .safari
        source.browserProfile = nil
        source.privateBrowsing = false
        for target in copies {
            XCTAssertEqual(target, WorkspaceTarget(id: target.id, kind: .website, value: address,
                                                   browser: .edge, browserProfile: "Profile 3", privateBrowsing: true))
        }
        let config = Config(menu: [source, draft, other])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
    }

    func testBatchRefusesTwoWhenOnlyOneSlotRemains() {
        let file = Entry(name: "资料", kind: .file, value: "/tmp/", key: "f")
        let site = Entry(name: "首页", kind: .website, value: "example.org", key: "w")
        let config = Config(menu: [file, site])
        let existing = (1...11).map { WorkspaceTarget(kind: .website, value: "example.org/\($0)") }
        var draft = Entry(kind: .workspace, targets: existing)
        XCTAssertFalse(draft.appendTargets(copying: [site.id, file.id], from: config))
        XCTAssertEqual(draft.targets, existing)
        XCTAssertTrue(draft.appendTargets(copying: [file.id], from: config))
        XCTAssertEqual(draft.targets.count, 12)
        XCTAssertEqual(draft.targets.last?.value, file.value)
        let full = draft.targets
        XCTAssertFalse(draft.appendTargets(copying: [site.id], from: config))
        XCTAssertEqual(draft.targets, full)
    }

    func testLocalCopiesKeepOnlyPathsInSelectionOrder() {
        let preview = Entry(name: "预览", kind: .application, value: "/Applications/Safari.app",
                            shortcut: .init(key: "s", modifiers: [.option]), applicationMode: .quickPeek)
        let cycle = Entry(name: "轮换", kind: .application, value: "/System/Applications/Notes.app", key: "n", cycleWindows: true)
        let folder = Entry(name: "资料", kind: .file, value: "/tmp/docs/", key: "d")
        var draft = Entry(kind: .workspace)
        let config = Config(menu: [cycle, folder], hotkeys: [preview])
        XCTAssertTrue(draft.appendTargets(copying: [cycle.id, folder.id, preview.id], from: config))
        XCTAssertEqual(draft.targets.map(\.value), [cycle.value, folder.value, preview.value])
        XCTAssertEqual(draft.targets.map(\.kind), [.application, .file, .application])
        for target in draft.targets {
            XCTAssertEqual(target.entry, Entry(id: target.id, name: target.title, kind: target.kind.entryKind, value: target.value))
        }
    }

    func testThirteenthCopyIsRefusedWithoutChangingTargets() {
        var draft = Entry(kind: .workspace)
        let sites = (1...12).map { Entry(name: "网站", kind: .website, value: "example.org/\($0)", key: "f\($0)") }
        let file = Entry(name: "文件", kind: .file, value: "/tmp/", key: "d")
        let config = Config(menu: sites + [file])
        XCTAssertTrue(draft.appendTargets(copying: sites.map(\.id), from: config))
        let full = draft.targets
        XCTAssertEqual(full.count, 12)
        XCTAssertFalse(draft.appendTargets(copying: [file.id], from: config))
        XCTAssertEqual(draft.targets, full)
    }
}
