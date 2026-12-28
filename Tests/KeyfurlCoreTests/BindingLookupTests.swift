import XCTest
import KeyfurlCore

final class BindingLookupTests: XCTestCase {
    private let shortcut = Shortcut(key: "c", modifiers: [.control, .option])
    private let single = Shortcut(key: "c", modifiers: [])

    func testExactShortcutKeepsSharedDisabledAndScopedEntriesInOrder() {
        let first = Entry(name: "同名", kind: .file, value: "/tmp/", shortcut: shortcut)
        let other = Entry(name: "其他", kind: .file, value: "/tmp/", shortcut: .init(key: "d", modifiers: shortcut.modifiers))
        let disabled = Entry(name: "同名", kind: .file, value: "/tmp/", enabled: false, shortcut: shortcut)
        let scoped = Entry(name: "同名", kind: .file, value: "/tmp/", shortcut: shortcut,
                           scope: .init(.include, bundleIDs: ["com.apple.finder"]))
        let config = Config(menu: [Entry(name: "同名", key: "c")], hotkeys: [first, other, disabled, scoped])
        let reversed = Shortcut(key: "c", modifiers: [.option, .control])
        let matches = BindingLookup.matches(for: reversed, in: config)
        XCTAssertEqual(matches.map(\.id), [first.id, disabled.id, scoped.id])
        XCTAssertTrue(matches.allSatisfy { $0.groups.isEmpty })
        for key in [Shortcut(key: "c", modifiers: [.option]),
                    Shortcut(key: "c", modifiers: [.control, .option, .shift]), config.leader] {
            XCTAssertTrue(BindingLookup.matches(for: key, in: config).isEmpty)
        }
    }

    func testSingleKeyFindsGroupsAndActionsEvenInsideDisabledGroups() {
        let first = Entry(name: "同名", kind: .file, value: "/tmp/", key: "c")
        let second = Entry(name: "同名", kind: .file, value: "/tmp/", enabled: false, key: "c")
        let group = Entry(name: "文档", enabled: false, key: "c", children: [first, Entry(name: "其他", key: "x")])
        let work = Entry(name: "工作", key: "w", children: [group])
        let home = Entry(name: "日常", key: "h", children: [second])
        let direct = Entry(name: "同名", kind: .file, value: "/tmp/", shortcut: shortcut)
        let config = Config(menu: [work, home], hotkeys: [direct])
        let matches = BindingLookup.matches(for: single, in: config)
        XCTAssertEqual(matches.map(\.id), [group.id, first.id, second.id])
        XCTAssertEqual(matches.map(\.path), ["工作", "工作 › 文档", "日常"])
        XCTAssertEqual(matches.map { $0.groups.map(\.id) }, [[work.id], [work.id, group.id], [home.id]])
    }

    func testBothKindsOfLookupFollowTheActiveProfileOnly() throws {
        let group = Entry(name: "分组", key: "c")
        let direct = Entry(name: "文件", kind: .file, value: "/tmp/", shortcut: shortcut)
        var config = Config(menu: [group], hotkeys: [direct])
        let originalID = config.activeProfileID
        try config.createProfile(name: "副本", copying: originalID)
        for id in [config.activeProfileID, originalID] {
            try config.activateProfile(id)
            XCTAssertEqual(BindingLookup.matches(for: single, in: config).map(\.entry), config.menu)
            XCTAssertEqual(BindingLookup.matches(for: shortcut, in: config).map(\.entry), config.hotkeys)
        }
    }

    func testPhysicalNumberRowAndKeypadStayDistinctWithAndWithoutModifiers() throws {
        let keys = try [18, 83].map { try XCTUnwrap(KeyMap.key(for: $0)) }
        let menu = keys.map { Entry(name: "数字", key: $0) }
        let direct = keys.map { Entry(name: "数字", kind: .file, value: "/tmp/", shortcut: .init(key: $0, modifiers: [.option])) }
        let config = Config(menu: menu, hotkeys: direct)
        let before = try ConfigStore.encoded(config)
        for (index, key) in keys.enumerated() {
            let plain = Shortcut(key: key, modifiers: [])
            let modified = Shortcut(key: key, modifiers: [.option])
            XCTAssertEqual(BindingLookup.matches(for: plain, in: config).map(\.id), [menu[index].id])
            XCTAssertEqual(BindingLookup.matches(for: modified, in: config).map(\.id), [direct[index].id])
        }
        XCTAssertEqual(try ConfigStore.encoded(config), before)
    }
}
