import Foundation
import XCTest
import KeyfurlCore

final class ConfigEditingTests: XCTestCase {
    private let a = Entry(name: "甲", key: "a")
    private let b = Entry(name: "乙", key: "b")
    private let c = Entry(name: "丙", key: "c")
    private let direct = Entry(name: "文档", kind: .file, value: "/tmp",
                               shortcut: .init(key: "d", modifiers: [.option]))

    func testPathAndSiblingsIncludeSelectedEntry() throws {
        let section = Entry(name: "阅读", key: "r", children: [a, b])
        let outer = Entry(name: "外层", key: "o", children: [section])
        let config = Config(menu: [outer, c], hotkeys: [direct])
        XCTAssertEqual(config.path(to: b.id), [outer, section, b])
        XCTAssertEqual(config.path(to: direct.id), [direct])
        XCTAssertEqual(config.siblings(of: a.id), [a, b])
        XCTAssertEqual(config.siblings(of: c.id), [outer, c])
        XCTAssertEqual(config.siblings(of: direct.id), [direct])
        XCTAssertTrue(config.path(to: UUID()).isEmpty)
        XCTAssertTrue(config.siblings(of: UUID()).isEmpty)
    }

    func testUpsertPreservesIndexOrAppendsAtNewParent() throws {
        var config = Config(menu: [a, b])
        var renamed = a
        renamed.name = "新分组"
        try config.upsert(renamed, parent: nil, global: false)
        XCTAssertEqual(config.menu, [renamed, b])
        try config.upsert(c, parent: renamed.id, global: false)
        try config.upsert(b, parent: renamed.id, global: false)
        XCTAssertEqual(config.menu.map(\.id), [renamed.id])
        XCTAssertEqual(config.siblings(of: b.id), [c, b])
        try config.upsert(b, parent: nil, global: false)
        XCTAssertEqual(config.menu.map(\.id), [renamed.id, b.id])
        XCTAssertEqual(config.siblings(of: c.id), [c])
    }

    func testMovesActionsBetweenMenuAndDirectShortcuts() throws {
        var config = Config(menu: [a], hotkeys: [direct])
        var child = direct
        child.shortcut = nil
        child.key = "d"
        try config.upsert(child, parent: a.id, global: false)
        XCTAssertEqual(config.menu.first?.children, [child])
        XCTAssertTrue(config.hotkeys.isEmpty)
        try config.upsert(direct, parent: nil, global: true)
        XCTAssertEqual(config.menu, [a])
        XCTAssertEqual(config.hotkeys, [direct])
    }

    func testInvalidMoveOrDuplicateKeepsOriginalConfiguration() throws {
        let section = Entry(name: "阅读", key: "r", children: [a, b])
        let original = Config(menu: [section, c], hotkeys: [direct])
        var config = original
        let duplicate = Entry(name: "新分组", key: "b")
        XCTAssertThrowsError(try config.upsert(duplicate, parent: section.id, global: false))
        XCTAssertThrowsError(try config.upsert(section, parent: a.id, global: false))
        XCTAssertThrowsError(try config.upsert(a, parent: a.id, global: false))
        XCTAssertThrowsError(try config.upsert(b, parent: UUID(), global: false))
        XCTAssertThrowsError(try config.upsert(direct, parent: a.id, global: true))
        XCTAssertThrowsError(try config.move(section.id, to: .before(b.id)))
        XCTAssertThrowsError(try config.move(a.id, to: .before(direct.id)))
        XCTAssertEqual(config, original)
    }

    func testMoveAcrossGroupsAndRootPreservesSubtreeAndOrder() throws {
        let site = Entry(name: "文档", kind: .website, value: "example.org", key: "w", query: "q={input}")
        let branch = Entry(name: "分支", enabled: false, key: "s", children: [site])
        let source = Entry(name: "来源", key: "g", children: [a, branch, b])
        let destination = Entry(name: "目标", key: "d", children: [c])
        var config = Config(menu: [source, destination], hotkeys: [direct])
        try config.move(branch.id, to: .inside(c.id))
        XCTAssertEqual(config.path(to: site.id).map(\.id), [destination.id, c.id, branch.id, site.id])
        XCTAssertEqual(config.path(to: branch.id).last, branch)
        XCTAssertEqual(config.siblings(of: a.id), [a, b])
        try config.move(a.id, to: .before(branch.id))
        XCTAssertEqual(config.siblings(of: a.id), [a, branch])
        try config.move(b.id, to: .after(a.id))
        XCTAssertEqual(config.siblings(of: b.id), [a, b, branch])
        XCTAssertTrue(config.menu[0].children.isEmpty)
        try config.move(branch.id, to: .before(destination.id))
        XCTAssertEqual(config.menu.map(\.id), [source.id, branch.id, destination.id])
        try config.move(b.id, to: .root)
        XCTAssertEqual(config.menu.last, b)
        XCTAssertEqual(config.hotkeys, [direct])
    }

    func testMoveRejectsCyclesDuplicateKeysAndBindingChangesAtomically() throws {
        let disabled = Entry(name: "停用项", enabled: false, key: "a")
        let leaf = Entry(name: "文件", kind: .file, value: "/tmp/", key: "f")
        let nested = Entry(name: "内部", key: "n", children: [leaf, disabled])
        let outer = Entry(name: "外部", key: "o", children: [nested])
        let original = Config(menu: [a, outer], hotkeys: [direct])
        var config = original
        let invalid: [(UUID, EntryPlacement)] = [
            (outer.id, .inside(outer.id)), (outer.id, .inside(nested.id)),
            (outer.id, .before(leaf.id)), (a.id, .inside(leaf.id)),
            (a.id, .inside(nested.id)), (a.id, .after(disabled.id)), (disabled.id, .root),
            (a.id, .before(direct.id)), (direct.id, .inside(outer.id)), (direct.id, .root),
            (a.id, .after(UUID())), (UUID(), .inside(nested.id))
        ]
        for (id, position) in invalid {
            XCTAssertThrowsError(try config.move(id, to: position))
            XCTAssertEqual(config, original)
        }
    }

    func testMoveChecksDepthOfEntireBranchAndKeepsOtherProfiles() throws {
        var chain = a
        for _ in 1..<(ConfigStore.maximumDepth - 1) {
            chain = Entry(name: "一级", key: "k", children: [chain])
        }
        let branch = Entry(name: "两层", key: "g", children: [b])
        var config = Config(menu: [chain, branch, c])
        let other = LauncherProfile(name: "工作", menu: [Entry(name: "其他", key: "x")])
        config.profiles.append(other)
        let original = config
        XCTAssertThrowsError(try config.move(branch.id, to: .inside(a.id)))
        XCTAssertThrowsError(try config.move(c.id, to: .inside(other.menu[0].id)))
        XCTAssertEqual(config, original)
        try config.move(c.id, to: .inside(a.id))
        XCTAssertEqual(config.path(to: c.id).count, ConfigStore.maximumDepth)
        XCTAssertEqual(config.profiles.last, other)
    }

    func testReorderAndRemoveWorkOnNestedAndDirectLists() throws {
        let section = Entry(name: "阅读", key: "r", children: [a, b, c])
        let other = Entry(name: "图片", kind: .file, value: "/tmp/照片",
                          shortcut: .init(key: "p", modifiers: [.option]))
        var config = Config(menu: [section], hotkeys: [direct, other])
        try config.move(a.id, to: .after(b.id))
        XCTAssertEqual(config.siblings(of: a.id), [b, a, c])
        try config.move(c.id, to: .before(b.id))
        XCTAssertEqual(config.siblings(of: c.id), [c, b, a])
        try config.move(direct.id, to: .after(other.id))
        XCTAssertEqual(config.hotkeys, [other, direct])
        config.remove(id: b.id)
        XCTAssertEqual(config.siblings(of: c.id), [c, a])
        config.remove(id: section.id)
        config.remove(id: direct.id)
        config.remove(id: UUID())
        XCTAssertEqual(config, Config(hotkeys: [other]))
    }
}
