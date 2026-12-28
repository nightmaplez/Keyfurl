import Foundation
import XCTest
import KeyfurlCore

final class ScopeTests: XCTestCase {
    private let a = "com.apple.Safari"
    private let b = "com.apple.TextEdit"
    private let c = "org.mozilla.firefox"

    func testEveryPairOfScopeModesIsSymmetric() throws {
        let scopes: [ApplicationScope] = [
            .global, .init(.include, bundleIDs: [a]), .init(.include, bundleIDs: [b]),
            .init(.include, bundleIDs: [a, b]), .init(.exclude, bundleIDs: [a]),
            .init(.exclude, bundleIDs: [b]), .init(.exclude, bundleIDs: [a, b])
        ]
        for quiet in [[], [a], [a, b]] {
            for lhs in scopes {
                for rhs in scopes {
                    let expected = [a, b, c].contains { !quiet.contains($0) && lhs.matches($0) && rhs.matches($0) }
                    XCTAssertEqual(lhs.intersects(rhs, excluding: quiet), expected, "\(lhs) ∩ \(rhs)")
                    XCTAssertEqual(rhs.intersects(lhs, excluding: quiet), expected)
                }
            }
        }
    }

    func testMatchingIsCaseInsensitiveAndUnknownApplicationDoesNotEnterIncludeList() throws {
        let include = ApplicationScope(.include, bundleIDs: [a])
        let exclude = ApplicationScope(.exclude, bundleIDs: [a.uppercased()])
        XCTAssertTrue(include.matches(a.lowercased()))
        XCTAssertFalse(include.matches(nil))
        XCTAssertTrue(exclude.matches(nil))
        XCTAssertFalse(exclude.matches(a))
        XCTAssertFalse(include.intersects(exclude))
        XCTAssertFalse(include.intersects(.global, excluding: [a.uppercased()]))
        XCTAssertTrue(ApplicationScope.global.matches(nil))
    }

    func testGroupingAndSharedWarningsRespectScopeQuietListAndDisabledState() throws {
        var first = Config.sample.hotkeys[0]
        var second = Config.sample.hotkeys[1]
        second.shortcut = first.shortcut
        first.scope = ApplicationScope(.include, bundleIDs: [a])
        second.scope = ApplicationScope(.exclude, bundleIDs: [a])
        var config = Config(hotkeys: [first, second])
        XCTAssertTrue(ConflictDetector.sharedEntries(for: first, in: config).isEmpty)
        XCTAssertEqual(config.shortcutGroups(in: a).first?.entries, [first])
        XCTAssertEqual(config.shortcutGroups(in: b).first?.entries, [second])
        second.scope = .global
        config.hotkeys[1] = second
        XCTAssertEqual(ConflictDetector.sharedEntries(for: first, in: config), [second])
        XCTAssertEqual(config.shortcutGroups(in: a).first?.entries, [first, second])
        config.doNotDisturb = [a.lowercased()]
        XCTAssertTrue(ConflictDetector.sharedEntries(for: first, in: config).isEmpty)
        XCTAssertTrue(config.shortcutGroups(in: a).isEmpty)
        config.hotkeys[1].enabled = false
        XCTAssertTrue(config.shortcutGroups(in: b).isEmpty)
        XCTAssertNotNil(ConflictDetector.issue(for: first.shortcut!, in: config, editingLeader: true))
    }

    func testLiveShortcutGroupRequiresSameCandidatesOrderAndTargets() throws {
        let key = Shortcut(key: "v", modifiers: [.option, .control])
        let site = Entry(name: "查询", kind: .website, value: "one.test", shortcut: key, query: "q={clipboard}")
        let extra = Entry(name: "同键", kind: .website, value: "two.test", shortcut: key,
                          scope: .init(.include, bundleIDs: [b]))
        var config = Config(hotkeys: [site, extra])
        let direct = try XCTUnwrap(config.shortcutGroups(in: a).first)
        let shared = try XCTUnwrap(config.shortcutGroups(in: b).first)
        XCTAssertTrue(config.matchesShortcutGroup(direct, in: c))
        XCTAssertFalse(config.matchesShortcutGroup(direct, in: b))
        XCTAssertFalse(config.matchesShortcutGroup(shared, in: a))
        XCTAssertTrue(config.matchesShortcutGroup(shared, in: b.uppercased()))
        config.doNotDisturb = [c.uppercased()]
        XCTAssertFalse(config.matchesShortcutGroup(direct, in: c))
        config.hotkeys.reverse()
        XCTAssertFalse(config.matchesShortcutGroup(shared, in: b))
        config.hotkeys[0].enabled = false
        XCTAssertTrue(config.matchesShortcutGroup(direct, in: b))
        config.hotkeys[1].value = "changed.test"
        XCTAssertFalse(config.matchesShortcutGroup(direct, in: a))
    }

    func testScopeValidationAndRoundTrip() throws {
        let global = try JSONDecoder().decode(ApplicationScope.self, from: Data(#"{"mode":"global"}"#.utf8))
        XCTAssertEqual(global, .global)
        let invalid = try JSONDecoder().decode(ApplicationScope.self, from: Data(#"{"mode":"include"}"#.utf8))
        XCTAssertFalse(invalid.isValid)
        var config = Config.sample
        config.doNotDisturb = [c]
        config.doubleTap = .rightCommand
        config.hotkeys[0].scope = .init(.include, bundleIDs: [a, b])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        config.menu[0].scope = .init(.exclude, bundleIDs: [a])
        XCTAssertThrowsError(try ConfigStore.validate(config))
        for ids in [[""], [a, a.lowercased()], ["a..b"], ["com.错误"], ["a/b"], ["a\nb"],
                    ["a "], [".app"], ["app."], [String(repeating: "a", count: 256)],
                    (0...ApplicationScope.maximumApplications).map { "com.test.\($0)" }] {
            XCTAssertFalse(ApplicationScope.validList(ids))
            XCTAssertThrowsError(try ConfigStore.validate(Config(doNotDisturb: ids)))
        }
        XCTAssertFalse(ApplicationScope(.include).isValid)
        XCTAssertFalse(ApplicationScope(.exclude).isValid)
        XCTAssertFalse(ApplicationScope(.global, bundleIDs: [a]).isValid)
    }

    func testLargestSharedGroupAndLongDisjointApplicationLists() throws {
        let shortcut = Shortcut(key: "v", modifiers: [.option, .control])
        let left = (0..<ApplicationScope.maximumApplications).map { "a.\($0)" }
        let right = (0..<ApplicationScope.maximumApplications).map { "b.\($0)" }
        let entries = (0..<ConfigStore.maximumEntries).map { number in
            Entry(name: "文件 \(number)", kind: .file, value: "/tmp/", shortcut: shortcut,
                  scope: .init(.include, bundleIDs: number.isMultiple(of: 2) ? left : right))
        }
        let config = Config(hotkeys: entries)
        try ConfigStore.validate(config)
        let shared = ConflictDetector.sharedEntries(for: entries[0], in: config)
        XCTAssertEqual(shared.count, ConfigStore.maximumEntries / 2 - 1)
        XCTAssertEqual(shared.first?.id, entries[2].id)
        XCTAssertEqual(config.shortcutGroups(in: "A.127").first?.entries.count, ConfigStore.maximumEntries / 2)
        XCTAssertTrue(config.shortcutGroups(in: "unrelated").isEmpty)
        var palette = ConflictPaletteRouter(entries: entries)
        XCTAssertEqual(palette.handle("up"), .changed)
        XCTAssertEqual(palette.pageCount, 57)
        XCTAssertEqual(palette.handle("8"), .execute(entries.last!))
    }
}
