import Foundation
import KeyfurlCore
import XCTest

final class GroupShortcutTests: XCTestCase {
    private let shortcut = Shortcut(key: "f", modifiers: [.option, .command])
    private let app = "com.apple.Safari"

    private func makeGroup(key: String? = "f") -> Entry {
        Entry(name: "收藏", key: key, shortcut: shortcut, children: [
            Entry(name: "网站", kind: .website, value: "example.com", key: "w"),
            Entry(name: "文件", kind: .file, value: "/tmp/", key: "t")
        ], scope: ApplicationScope(.include, bundleIDs: [app]))
    }

    func testGroupBindingRoundTripAndValidationInEveryProfile() throws {
        let group = makeGroup()
        var config = Config(menu: [group])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        config.menu[0].key = nil
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        config.menu[0].shortcut = nil
        config.menu[0].scope = .global
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu = [group]
        config.menu[0].shortcut = nil
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu[0].scope = .global
        XCTAssertNoThrow(try ConfigStore.validate(config))
        config.menu[0].children[0].shortcut = shortcut
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu[0].children[0].key = nil
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu[0].children[0].shortcut = nil
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu = [group]
        config.menu[0].shortcut?.modifiers = []
        XCTAssertThrowsError(try ConfigStore.validate(config))
        config.menu = [group]
        config.menu[0].enabled = false
        try config.createProfile(name: "第二")
        config.leader = shortcut
        XCTAssertThrowsError(try ConfigStore.validate(config))
        XCTAssertNotNil(ConflictDetector.issue(for: shortcut, in: config, editingLeader: true))
    }

    func testShortcutOnlyDraftSavesInMenuAndCannotLoseBothBindings() throws {
        var config = Config.empty
        var draft = BindingDraft(Entry(name: "仅直达"))
        let message = "请至少绑定菜单单键或直达快捷键。"
        XCTAssertEqual(draft.issue(in: config, occupied: []), message)
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: nil, global: false)) {
            XCTAssertTrue($0.localizedDescription.contains(message))
        }
        draft.entry.shortcut = shortcut
        draft.entry.scope = .init(.include, bundleIDs: [app])
        XCTAssertNil(draft.issue(in: config, occupied: []))
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        XCTAssertEqual(config.schemaVersion, 6)
        XCTAssertEqual(config.menu, [draft.entry])
        XCTAssertTrue(config.hotkeys.isEmpty)
        XCTAssertThrowsError(try config.upsert(draft.entry, parent: nil, global: true))

        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config.json")
        try ConfigStore.save(config, to: file)
        draft.entry.shortcut = nil
        XCTAssertEqual(draft.entry.scope, .global)
        XCTAssertEqual(draft.issue(in: config, occupied: []), message)
        XCTAssertThrowsError(try ConfigStore.save(Config(menu: [draft.entry]), to: file))
        XCTAssertEqual(try ConfigStore.load(from: file), config)
    }

    func testAncestorStateScopeQuietAndStatusProjection() throws {
        let group = makeGroup()
        let outer = Entry(name: "外层", key: "a", children: [group])
        var config = Config(menu: [outer])
        let binding = try XCTUnwrap(config.shortcutGroups(in: app).first)
        XCTAssertEqual(binding.entries, [group])
        XCTAssertTrue(config.shortcutGroups(in: nil).isEmpty)
        let registrations = [shortcut: ShortcutRegistration(binding, succeeded: true)]
        func status(_ config: Config) throws -> ShortcutStatus {
            try XCTUnwrap(config.shortcutStatuses(in: app, paused: false, systemShortcuts: [], registrations: registrations).first)
        }
        XCTAssertEqual(try status(config).state, .direct)
        XCTAssertEqual(try status(config).entry(in: config), group)
        config.doNotDisturb = [app]
        XCTAssertTrue(config.shortcutGroups(in: app).isEmpty)
        XCTAssertEqual(try status(config).state, .quiet)
        config.doNotDisturb = []
        config.menu[0].enabled = false
        XCTAssertEqual(try status(config).state, .disabled)
        XCTAssertTrue(config.shortcutGroups(in: app).isEmpty)
        XCTAssertFalse(config.matchesShortcutGroup(binding, in: app))
        XCTAssertEqual(ShortcutPreview(draft: group, in: config, frontmost: app)?.inactiveReason, .disabled)
        XCTAssertEqual(BindingLookup.matches(for: shortcut, in: config).first?.groups, config.menu)
        XCTAssertEqual(BindingLookup.matches(for: shortcut, in: config).first?.entry, group)
        XCTAssertEqual(ShortcutPreview(draft: group, parent: nil, in: config, frontmost: app)?.outcome, .direct(group))
        try config.move(group.id, to: .root)
        XCTAssertEqual(config.shortcutGroups(in: app), [binding])
        config.menu[1].enabled = false
        XCTAssertTrue(config.shortcutGroups(in: app).isEmpty)
    }

    func testSharedActionAndGroupHaveOneRegistrationAndStableSelection() throws {
        try checkSharedShortcut(makeGroup())
        try checkSharedShortcut(makeGroup(key: nil))
    }

    private func checkSharedShortcut(_ group: Entry) throws {
        let action = Entry(name: "普通", kind: .file, value: "/tmp/", shortcut: shortcut)
        let config = Config(menu: [group], hotkeys: [action])
        XCTAssertEqual(ConflictDetector.sharedEntries(for: action, in: config), [group])
        XCTAssertEqual(ConflictDetector.sharedEntries(for: group, in: config), [action])
        XCTAssertEqual(ImportPreview(config).profiles.first?.includedApps, [app])
        XCTAssertEqual(config.shortcutGroups(in: app).count, 1)
        let binding = try XCTUnwrap(config.shortcutGroups(in: app).first)
        XCTAssertEqual(binding.entries, [action, group])
        XCTAssertFalse(config.matchesShortcutGroup(binding, in: nil))
        var palette = ConflictPaletteRouter(entries: binding.entries)
        XCTAssertEqual(palette.key(for: group.id), "2")
        XCTAssertEqual(palette.handle("2"), .execute(group))
        XCTAssertEqual(palette.handle("2"), .invalid)
        XCTAssertEqual(ShortcutPreview(draft: group, in: config, frontmost: app)?.outcome, .shared([action, group]))
        XCTAssertEqual(ShortcutPreview(draft: action, in: config, frontmost: nil)?.outcome, .direct(action))
        XCTAssertEqual(config.shortcutStatuses(in: app, paused: false, systemShortcuts: [],
                       registrations: [shortcut: ShortcutRegistration(binding, succeeded: true)]).map(\.state), [.shared(2), .shared(2)])
        XCTAssertEqual(BindingLookup.matches(for: shortcut, in: config).map(\.id), [action.id, group.id])
        XCTAssertEqual(BindingLookup.matches(for: .init(key: "f", modifiers: []), in: config).map(\.id),
                       group.key == nil ? [] : [group.id])
    }

    func testSystemConflictIncludesNestedGroupsAndAncestorReactivation() {
        let group = makeGroup()
        let config = Config(menu: [Entry(name: "外层", key: "a", children: [group])])
        XCTAssertEqual(ConflictDetector.systemConflict(in: config, occupied: [shortcut]), shortcut)
        XCTAssertNil(ConflictDetector.systemConflict(in: config, occupied: [shortcut], existing: config))
        var previous = config
        previous.menu[0].enabled = false
        XCTAssertEqual(ConflictDetector.systemConflict(in: config, occupied: [shortcut], existing: previous), shortcut)
        XCTAssertNil(ConflictDetector.systemConflict(in: previous, occupied: [shortcut], existing: config))
        var draft = BindingDraft(group, parent: config.menu[0].id)
        XCTAssertFalse(draft.global)
        draft.entry.shortcut = config.leader
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        draft.entry.shortcut = nil
        XCTAssertEqual(draft.entry.scope, .global)
        XCTAssertEqual(draft.entry.key, group.key)
        XCTAssertNil(draft.issue(in: config, occupied: []))
    }

    func testOccupiedGroupCanBeRenamedUnderDisabledAncestorButCannotBeReactivated() throws {
        let group = makeGroup()
        let parent = Entry(name: "父组", key: "p", children: [group])
        let outer = Entry(name: "停用", enabled: false, key: "d", children: [parent])
        let enabled = Entry(name: "启用", key: "e")
        let config = Config(menu: [outer, enabled])
        var draft = BindingDraft(group, parent: parent.id)
        draft.entry.name = "改名"
        XCTAssertTrue(ConflictDetector.keepsBinding(draft, in: config))
        XCTAssertNil(draft.issue(in: config, occupied: [shortcut]))
        var saved = config
        try saved.upsert(draft.entry, parent: draft.parent, global: draft.global)
        XCTAssertNil(ConflictDetector.systemConflict(in: saved, occupied: [shortcut], existing: config))
        XCTAssertTrue(try XCTUnwrap(saved.path(to: group.id).last).enabled)
        XCTAssertEqual(saved.path(to: group.id).last?.name, "改名")

        var reactivated = saved
        reactivated.menu[0].enabled = true
        XCTAssertEqual(ConflictDetector.systemConflict(in: reactivated, occupied: [shortcut], existing: saved), shortcut)
        for destination in [enabled.id, nil] {
            draft.parent = destination
            XCTAssertFalse(ConflictDetector.keepsBinding(draft, in: saved))
            XCTAssertNotNil(draft.issue(in: saved, occupied: [shortcut]))
            var moved = saved
            try moved.upsert(draft.entry, parent: destination, global: false)
            XCTAssertEqual(ConflictDetector.systemConflict(in: moved, occupied: [shortcut], existing: saved), shortcut)
        }
        draft.parent = outer.id
        XCTAssertNil(draft.issue(in: saved, occupied: [shortcut]))
    }

    func testInitialPathKeepsBreadcrumbsBackSearchAndKeyboardNavigation() {
        let group = makeGroup()
        let outer = Entry(name: "外层", key: "a", children: [group])
        let config = Config(menu: [outer])
        let path = config.path(to: group.id)
        var router = LeaderRouter(config: config, initialPath: path)
        XCTAssertEqual(router.path, [outer, group])
        XCTAssertEqual(router.items, group.children)
        XCTAssertEqual(router.selectedID, group.children.first?.id)
        XCTAssertEqual(router.handle("down"), .changed)
        XCTAssertEqual(router.handle("return"), .execute(group.children[1]))
        router = LeaderRouter(config: config, initialPath: path)
        XCTAssertEqual(router.handle("left"), .changed)
        XCTAssertEqual(router.path, [outer])
        XCTAssertEqual(router.selectedID, group.id)
        XCTAssertEqual(router.handle("right"), .changed)
        XCTAssertEqual(router.handle("backspace"), .changed)
        XCTAssertEqual(router.handle("backspace"), .changed)
        XCTAssertEqual(router.selectedID, outer.id)
        XCTAssertEqual(router.handle("backspace"), .cancelled)
        router = LeaderRouter(config: config, initialPath: path)
        XCTAssertEqual(router.handle("/"), .searchRequested)
        router.beginSearch()
        router.filter("网站")
        XCTAssertEqual(router.items, [group.children[0]])
        XCTAssertEqual(router.handle("escape"), .cancelled)
        router = LeaderRouter(config: config, initialPath: path)
        XCTAssertEqual(router.handle("w"), .execute(group.children[0]))
        XCTAssertFalse(LeaderRouter(config: config, initialPath: [group]).isActive)
    }

    func testShortcutOnlyGroupSupportsClicksNavigationAndDirectEntry() {
        let group = makeGroup(key: nil)
        let site = group.children[0]
        let other = Entry(name: "另组", key: "o")
        let outer = Entry(name: "外层", key: "a", children: [other, group])
        let config = Config(menu: [outer])
        var router = LeaderRouter(config: config)
        XCTAssertEqual(router.chooseItem(group.id), .invalid)
        XCTAssertEqual(router.handle("a"), .changed)
        XCTAssertEqual(router.items, [other, group])
        XCTAssertEqual(router.chooseItem(group.id), .changed)
        XCTAssertEqual(router.path, [outer, group])
        XCTAssertEqual(router.chooseItem(site.id), .execute(site))
        XCTAssertEqual(router.chooseItem(site.id), .invalid)

        router = LeaderRouter(config: config, initialPath: config.path(to: group.id))
        XCTAssertEqual(router.items, group.children)
        XCTAssertEqual(router.handle("left"), .changed)
        XCTAssertEqual(router.selectedID, group.id)
        XCTAssertEqual(router.handle("up"), .changed)
        XCTAssertEqual(router.handle("down"), .changed)
        XCTAssertEqual(router.handle("right"), .changed)
        XCTAssertEqual(router.handle("backspace"), .changed)
        XCTAssertEqual(router.handle("return"), .changed)
        XCTAssertEqual(router.path, [outer, group])
    }

    func testSearchAndLookupMarkShortcutOnlyStepsInMenuPaths() throws {
        let group = makeGroup(key: nil)
        let site = group.children[0]
        let config = Config(menu: [Entry(name: "外层", key: "a", children: [group])])
        var router = LeaderRouter(config: config)
        XCTAssertEqual(router.handle("/"), .searchRequested)
        router.beginSearch()
        router.filter("外层 收藏 网站")
        XCTAssertEqual(router.items, [site])
        let match = try XCTUnwrap(router.search?.results.first)
        XCTAssertEqual(match.path, "外层 › 收藏")
        XCTAssertEqual(match.keySequence, "A → 点选 → W")
        let lookup = try XCTUnwrap(BindingLookup.matches(for: .init(key: "w", modifiers: []), in: config).first)
        XCTAssertEqual(lookup.path, match.path)
        XCTAssertEqual(lookup.groupSequence, "A → 点选")
        XCTAssertEqual(router.chooseResult(site.id), .execute(site))
    }

    func testCopiesKeepOnlyBindingOfShortcutOnlyDescendantsAndProfileRoots() throws {
        let child = makeGroup(key: nil)
        let parent = Entry(name: "父组", shortcut: shortcut, children: [child],
                           scope: .init(.exclude, bundleIDs: [app]))
        var config = Config(menu: [parent])
        var draft = config.copyDraft(of: parent)
        XCTAssertNil(draft.entry.key)
        XCTAssertNil(draft.entry.shortcut)
        XCTAssertEqual(draft.entry.scope, .global)
        XCTAssertNotNil(draft.issue(in: config, occupied: []))
        let nested = try XCTUnwrap(draft.entry.children.first)
        XCTAssertNotEqual(nested.id, child.id)
        XCTAssertNil(nested.key)
        XCTAssertEqual(nested.shortcut, shortcut)
        XCTAssertEqual(nested.scope, child.scope)
        draft.entry.shortcut = shortcut
        try config.upsert(draft.entry, parent: draft.parent, global: draft.global)
        XCTAssertEqual(config.shortcutGroups(in: app).first?.entries, [child, draft.entry, nested])
        try config.createProfile(name: "复制场景", copying: config.activeProfileID)
        XCTAssertEqual(config.menu[0].scope, parent.scope)
        XCTAssertEqual(config.menu[0].shortcut, shortcut)
        XCTAssertNotEqual(config.menu[0].id, parent.id)
        XCTAssertEqual(config.menu[0].children[0].scope, child.scope)
        XCTAssertEqual(config.menu[0].children[0].shortcut, shortcut)
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
    }

    func testGroupCopyClearsNestedShortcutsButKeepsDescendantKeysAndSwap() throws {
        let group = makeGroup()
        let parent = Entry(name: "父组", key: "p", shortcut: shortcut, children: [group],
                           scope: .init(.exclude, bundleIDs: [app]))
        var config = Config(menu: [parent, Entry(name: "另组", key: "o")])
        let copy = config.copyDraft(of: parent)
        XCTAssertFalse(copy.global)
        XCTAssertNil(copy.entry.key)
        XCTAssertNil(copy.entry.shortcut)
        XCTAssertEqual(copy.entry.scope, .global)
        XCTAssertNil(copy.entry.children[0].shortcut)
        XCTAssertEqual(copy.entry.children[0].scope, .global)
        XCTAssertEqual(copy.entry.children[0].key, "f")
        XCTAssertNotEqual(copy.entry.children[0].id, group.id)
        try config.swapSiblingKey(of: parent.id, with: "o")
        XCTAssertEqual(config.menu[0].shortcut, shortcut)
        XCTAssertEqual(config.menu[0].key, "o")
        try config.createProfile(name: "副本", copying: config.activeProfileID)
        XCTAssertTrue(config.shortcutEntries.isEmpty)
        XCTAssertEqual(config.menu[0].children[0].key, "f")
    }
}
