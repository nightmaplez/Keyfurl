import XCTest
import KeyfurlCore

final class ConflictDetectorTests: XCTestCase {
    func testDirectShortcutsShareWithoutBlockingOrCountingSelf() throws {
        let shortcut = Shortcut(key: "a", modifiers: [.shift, .option])
        let action = Entry(name: "文档", kind: .file, value: "/tmp", enabled: false, shortcut: shortcut)
        let config = Config(hotkeys: [action])
        let reordered = Shortcut(key: "a", modifiers: [.option, .shift])
        let other = Entry(name: "另一个", kind: .file, value: "/tmp", shortcut: reordered)
        XCTAssertNil(ConflictDetector.issue(for: reordered, in: config))
        XCTAssertEqual(ConflictDetector.sharedEntries(for: other, in: config), [action])
        XCTAssertTrue(ConflictDetector.sharedEntries(for: action, in: config).isEmpty)
        XCTAssertNil(ConflictDetector.issue(for: shortcut, in: config, excluding: action.id))
        XCTAssertNil(ConflictDetector.issue(for: .init(key: "a", modifiers: [.option]), in: config))
    }

    func testLeaderConflictWorksInBothDirections() throws {
        let config = Config.sample
        let direct = try XCTUnwrap(config.hotkeys.first?.shortcut)
        XCTAssertNotNil(ConflictDetector.issue(for: config.leader, in: config))
        XCTAssertNotNil(ConflictDetector.issue(for: direct, in: config, editingLeader: true))
        XCTAssertNil(ConflictDetector.issue(for: config.leader, in: config, editingLeader: true))
    }

    func testSystemConflictsAllowSwitchingUnrelatedChangesAndIncrementalRepair() throws {
        var saved = Config.sample
        let daily = saved.activeProfileID
        let conflict = try XCTUnwrap(saved.hotkeys[0].shortcut)
        try saved.createProfile(name: "演示")
        let occupied: Set<Shortcut> = [saved.leader, conflict]
        var next = saved
        try next.renameProfile(next.activeProfileID, to: "工作")
        XCTAssertNil(ConflictDetector.systemConflict(in: next, occupied: occupied, existing: saved))
        try next.activateProfile(daily)
        next.hotkeys[0].name = "新名称"
        XCTAssertNil(ConflictDetector.systemConflict(in: next, occupied: occupied, existing: saved))
        XCTAssertEqual(ConflictDetector.systemConflict(in: next, occupied: occupied), saved.leader)
        next.leader = .init(key: "l", modifiers: [.option])
        XCTAssertNil(ConflictDetector.systemConflict(in: next, occupied: occupied, existing: saved))
        XCTAssertEqual(ConflictDetector.systemConflict(in: next, occupied: occupied), conflict)
        next.hotkeys[0].shortcut = .init(key: "x", modifiers: [.option])
        XCTAssertNil(ConflictDetector.systemConflict(in: next, occupied: occupied))
    }

    func testSystemConflictsCannotBeCopiedMovedReboundOrReenabled() throws {
        var saved = Config.sample
        let conflict = try XCTUnwrap(saved.hotkeys[0].shortcut)
        let other = try XCTUnwrap(saved.hotkeys[1].shortcut)
        let occupied: Set<Shortcut> = [conflict, other]
        func check(_ next: Config, _ expected: Shortcut) {
            XCTAssertEqual(ConflictDetector.systemConflict(in: next, occupied: occupied, existing: saved), expected)
        }
        var next = saved
        try next.createProfile(name: "副本", copying: saved.activeProfileID)
        check(next, conflict)
        next = saved
        try next.createProfile(name: "工作")
        next.hotkeys = [next.profiles[0].hotkeys.removeFirst()]
        check(next, conflict)
        next = saved
        next.hotkeys[0].shortcut = other
        check(next, other)
        next = saved
        next.hotkeys[0].enabled = false
        XCTAssertNil(ConflictDetector.systemConflict(in: next, occupied: occupied, existing: saved))
        saved = next
        next.hotkeys[0].enabled = true
        check(next, conflict)
        next = saved
        next.hotkeys.removeFirst()
        next.leader = conflict
        check(next, conflict)
    }

    func testSingleKeysConflictOnlyAmongSiblings() throws {
        let existing = Entry(name: "个人", enabled: false, key: "a")
        XCTAssertNotNil(ConflictDetector.issue(for: "a", among: [existing]))
        XCTAssertNil(ConflictDetector.issue(for: "a", among: [existing], excluding: existing.id))
        XCTAssertNil(ConflictDetector.issue(for: "a", among: [Entry(name: "上级", key: "b", children: [existing])]))
        XCTAssertNil(ConflictDetector.issue(for: "b", among: [existing]))
    }

    func testCommonShortcutsWarnWithoutBlockingAvailableBindings() throws {
        let screenshot = Shortcut(key: "3", modifiers: [.shift, .command])
        XCTAssertTrue(try XCTUnwrap(ConflictDetector.warning(for: screenshot)).contains("截取屏幕"))
        let common = ["q", "w", "space", "tab", "h"].map { Shortcut(key: $0, modifiers: [.command]) }
        for shortcut in common + [screenshot] {
            XCTAssertNotNil(ConflictDetector.warning(for: shortcut))
            XCTAssertNil(ConflictDetector.issue(for: shortcut, in: .empty))
            XCTAssertNil(ConflictDetector.issue(for: shortcut, in: .empty, editingLeader: true))
        }
        XCTAssertNil(ConflictDetector.warning(for: .init(key: "3", modifiers: [.option, .command])))
        XCTAssertNotNil(ConflictDetector.issue(for: screenshot, in: Config(leader: screenshot)))
        let app = Entry(name: "浏览器", kind: .application, value: "/Applications/Safari.app", shortcut: screenshot)
        let config = Config(hotkeys: [app])
        XCTAssertNotNil(ConflictDetector.issue(for: screenshot, in: config, editingLeader: true))
        XCTAssertEqual(ConflictDetector.systemConflict(in: config, occupied: [screenshot]), screenshot)
        XCTAssertNil(ConflictDetector.systemConflict(in: config, occupied: []))
    }

    func testUnsupportedKeysStillBlockSaving() {
        XCTAssertNotNil(ConflictDetector.issue(for: .init(key: "a", modifiers: []), in: .empty))
        for key in ["escape", "backspace", "A", "unknown", ""] {
            XCTAssertNotNil(ConflictDetector.issue(for: .init(key: key, modifiers: [.option]), in: .empty))
            XCTAssertNotNil(ConflictDetector.issue(for: key, among: []))
        }
    }

    func testVirtualKeyNamesPreservePhysicalLocation() throws {
        XCTAssertEqual(KeyMap.code(for: "a"), 0)
        XCTAssertEqual(KeyMap.code(for: "space"), 49)
        XCTAssertEqual(KeyMap.code(for: "left"), 123)
        XCTAssertEqual(KeyMap.code(for: "f20"), 90)
        XCTAssertNil(KeyMap.key(for: 51))
        XCTAssertNil(KeyMap.key(for: 53))
        for code in UInt16(0)...126 {
            if let key = KeyMap.key(for: code) {
                XCTAssertEqual(KeyMap.code(for: key), code)
                XCTAssertFalse(KeyMap.label(for: key).isEmpty)
            }
        }
    }
}
