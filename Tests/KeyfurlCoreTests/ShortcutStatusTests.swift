import XCTest
import KeyfurlCore

final class ShortcutStatusTests: XCTestCase {
    private let safari = "com.apple.Safari"
    private let editor = "com.apple.TextEdit"
    private let key = Shortcut(key: "d", modifiers: [.control, .option])

    private func action(_ name: String, scope: ApplicationScope = .global, enabled: Bool = true) -> Entry {
        Entry(name: name, kind: .website, value: "https://example.org", enabled: enabled, shortcut: key, scope: scope)
    }

    private func registrations(_ config: Config, in app: String?) -> [Shortcut: ShortcutRegistration] {
        Dictionary(uniqueKeysWithValues: config.shortcutGroups(in: app).map {
            ($0.shortcut, ShortcutRegistration($0, succeeded: true))
        })
    }

    func testStatusResolvesOnlyTheOriginalActionInTheActiveProfile() throws {
        var config = Config()
        try config.createProfile(name: "工作")
        let first = action("同名")
        let second = action("同名")
        config.hotkeys = [first, second]
        let rows = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [],
                                           registrations: registrations(config, in: editor))
        XCTAssertEqual(rows.map(\.entryID), [first.id, second.id])
        XCTAssertEqual(rows.map(\.profileID), [config.activeProfileID, config.activeProfileID])
        XCTAssertEqual(rows.map(\.state), [.shared(2), .shared(2)])
        let status = try XCTUnwrap(rows.last)

        config.hotkeys.swapAt(0, 1)
        config.hotkeys[0].name = "新名称"
        XCTAssertEqual(status.entry(in: config), config.hotkeys.first)
        XCTAssertEqual(status.name, "同名")
        config.remove(id: second.id)
        XCTAssertNil(status.entry(in: config))

        var moved = second
        moved.shortcut = nil
        moved.key = "a"
        config.menu = [Entry(name: "分组", key: "g", children: [moved])]
        XCTAssertEqual(status.entry(in: config), moved)

        // 重新导入后，同一个动作 UUID 可能属于其他场景。
        config.menu = []
        try config.activateProfile(LauncherProfile.defaultID)
        config.hotkeys = [second]
        try ConfigStore.validate(config)
        XCTAssertNil(status.entry(in: config))
        try config.removeProfile(status.profileID)
        XCTAssertNil(status.entry(in: config))
    }

    func testMutuallyExclusiveScopesSelectOneActionInConfigurationOrder() {
        let config = Config(hotkeys: [
            action("浏览", scope: .init(.include, bundleIDs: [safari])),
            action("编辑", scope: .init(.exclude, bundleIDs: [safari]))
        ])
        let rows = config.shortcutStatuses(in: safari.lowercased(), paused: false, systemShortcuts: [],
                                           registrations: registrations(config, in: safari))
        XCTAssertEqual(rows.map(\.name), ["浏览", "编辑"])
        XCTAssertEqual(rows.map(\.shortcut), [key, key])
        XCTAssertEqual(rows.map(\.state), [.direct, .excluded])
        for app in [editor, nil] {
            let others = config.shortcutStatuses(in: app, paused: false, systemShortcuts: [],
                                                 registrations: registrations(config, in: app))
            XCTAssertEqual(others.map(\.state), [.notIncluded, .direct])
        }
    }

    func testReusingShortcutInAnotherProfileDoesNotShareIt() throws {
        var config = Config(hotkeys: [action("日常动作")])
        try config.createProfile(name: "工作")
        config.hotkeys = [action("工作动作")]
        try ConfigStore.validate(config)
        let rows = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [],
                                           registrations: registrations(config, in: editor))
        XCTAssertEqual(rows.map(\.name), ["工作动作"])
        XCTAssertEqual(rows.map(\.state), [.direct])
    }

    func testSharingCountsOnlyEnabledMatchesInTheForeground() {
        let config = Config(hotkeys: [
            action("通用"), action("停用", enabled: false),
            action("浏览", scope: .init(.include, bundleIDs: [safari]))
        ])
        let shared = config.shortcutStatuses(in: safari, paused: false, systemShortcuts: [],
                                             registrations: registrations(config, in: safari))
        XCTAssertEqual(shared.map(\.state), [.shared(2), .disabled, .shared(2)])
        XCTAssertEqual(shared.filter(\.isActive).count, 2)
        let direct = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [],
                                             registrations: registrations(config, in: editor))
        XCTAssertEqual(direct.map(\.state), [.direct, .disabled, .notIncluded])
        XCTAssertEqual(direct.filter(\.isActive).count, 1)
    }

    func testPauseAndQuietDoNotReportRegistrationProblems() {
        let config = Config(hotkeys: [action("启用"), action("停用", enabled: false)], doNotDisturb: [safari])
        let quiet = config.shortcutStatuses(in: safari.uppercased(), paused: false, systemShortcuts: [key], registrations: [:])
        XCTAssertEqual(quiet.map(\.state), [.quiet, .disabled])
        for app in [safari, editor] {
            let paused = config.shortcutStatuses(in: app, paused: true, systemShortcuts: [key], registrations: [:])
            XCTAssertEqual(paused.map(\.state), [.paused, .disabled])
            XCTAssertFalse(paused.contains(where: \.isActive))
        }
    }

    func testSystemReservationAndFailureApplyOnlyToMatchingGroupMembers() throws {
        var other = action("浏览器专用", scope: .init(.include, bundleIDs: [safari]))
        let otherKey = Shortcut(key: "e", modifiers: [.control, .option])
        other.shortcut = otherKey
        let config = Config(hotkeys: [
            action("甲"), other, action("停用", enabled: false),
            action("排除", scope: .init(.exclude, bundleIDs: [safari, editor])), action("乙")
        ])
        let browserGroup = try XCTUnwrap(config.shortcutGroups(in: safari).first { $0.shortcut == otherKey })
        let occupied = config.shortcutStatuses(in: safari, paused: false, systemShortcuts: [key],
                                               registrations: [otherKey: .init(browserGroup, succeeded: true)])
        XCTAssertEqual(occupied.map(\.state), [.systemReserved, .direct, .disabled, .excluded, .systemReserved])
        // 从文本编辑切入 Safari，原组合失败的成员不变，浏览器专用键尚未尝试注册。
        let previous = try XCTUnwrap(config.shortcutGroups(in: editor).first)
        let failed = config.shortcutStatuses(in: safari, paused: false, systemShortcuts: [],
                                             registrations: [key: .init(previous, succeeded: false)])
        XCTAssertEqual(failed.map(\.state), [.registrationFailed, .unregistered, .disabled, .excluded, .registrationFailed])
        XCTAssertFalse(failed.contains(where: \.isActive))
    }

    func testDelayedForegroundNotificationDoesNotReusePreviousBinding() throws {
        let config = Config(hotkeys: [
            action("浏览", scope: .init(.include, bundleIDs: [safari])),
            action("编辑", scope: .init(.include, bundleIDs: [editor]))
        ])
        let previous = try XCTUnwrap(config.shortcutGroups(in: safari).first)
        for succeeded in [true, false] {
            let pending = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [],
                                                  registrations: [key: .init(previous, succeeded: succeeded)])
            XCTAssertEqual(pending.map(\.state), [.notIncluded, .unregistered])
            XCTAssertFalse(pending.contains(where: \.isActive))
        }
        let updated = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [],
                                              registrations: registrations(config, in: editor))
        XCTAssertEqual(updated.map(\.state), [.notIncluded, .direct])
    }

    func testSharedRegistrationRequiresTheSameMembersInTheSameOrder() {
        var config = Config(hotkeys: [
            action("通用"), action("浏览", scope: .init(.include, bundleIDs: [safari])),
            action("编辑", scope: .init(.include, bundleIDs: [editor]))
        ])
        let previous = registrations(config, in: safari)
        let changed = config.shortcutStatuses(in: editor, paused: false, systemShortcuts: [], registrations: previous)
        XCTAssertEqual(changed.map(\.state), [.unregistered, .notIncluded, .unregistered])
        config.hotkeys.swapAt(0, 1)
        let reordered = config.shortcutStatuses(in: safari, paused: false, systemShortcuts: [], registrations: previous)
        XCTAssertEqual(reordered.map(\.state), [.unregistered, .unregistered, .notIncluded])
    }
}
