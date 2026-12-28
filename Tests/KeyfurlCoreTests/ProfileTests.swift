import Foundation
import XCTest
import KeyfurlCore

final class ProfileTests: XCTestCase {
    func testNewSceneUsesGlobalPreferencesAndIndependentContent() throws {
        var config = Config.sample
        config.doubleTap = .rightOption
        config.doNotDisturb = ["com.example.player"]
        let original = config.activeProfileID
        XCTAssertNil(config.profileBadge)
        try config.createProfile(name: "  工作  ")
        XCTAssertTrue(config.menu.isEmpty && config.hotkeys.isEmpty)
        XCTAssertEqual(config.profileBadge, "工作")
        let new = config.activeProfileID
        let item = Entry(name: "文档", key: "x")
        try config.upsert(item, parent: nil, global: false)
        try config.activateProfile(original)
        XCTAssertEqual(config.menu, Config.sample.menu)
        XCTAssertTrue(config.path(to: item.id).isEmpty)
        XCTAssertEqual(config.doubleTap, .rightOption)
        XCTAssertEqual(config.doNotDisturb, ["com.example.player"])
        try config.activateProfile(new)
        XCTAssertEqual(config.menu, [item])
        try config.renameProfile(new, to: "专注")
        XCTAssertEqual(config.profileBadge, "专注")
        let bytes = try ConfigStore.encoded(config)
        XCTAssertEqual(try ConfigStore.decode(bytes), config)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(root["menu"])
        XCTAssertNil(root["hotkeys"])
        XCTAssertNotNil(root["activeProfileID"])
        XCTAssertNotNil(root["profiles"])
    }

    func testCopyRegeneratesAllIDsAndKeepsOrderAndBehavior() throws {
        var config = Config.sample
        config.menu.append(Entry(name: "设计", kind: .workspace, key: "v", targets: [
            .init(kind: .website, value: "example.org", browser: .brave, browserProfile: "Default")
        ]))
        config.hotkeys[0].applicationMode = .quickPeek
        let original = config
        try config.createProfile(name: "演示", copying: config.activeProfileID)
        XCTAssertEqual(config.menu.map(\.name), original.menu.map(\.name))
        XCTAssertNotEqual(config.menu[0].id, original.menu[0].id)
        XCTAssertNotEqual(config.menu[0].children[1].id, original.menu[0].children[1].id)
        XCTAssertNotEqual(config.hotkeys[0].id, original.hotkeys[0].id)
        XCTAssertEqual(config.hotkeys[0].applicationMode, .quickPeek)
        XCTAssertNotEqual(config.menu.last?.targets.first?.id, original.menu.last?.targets.first?.id)
        XCTAssertEqual(config.menu.last?.targets.first?.browserProfile, "Default")
        config.menu[0].children[0].name = "新名称"
        XCTAssertEqual(config.profiles[0], original.profiles[0])
        try config.removeProfile(config.activeProfileID)
        XCTAssertEqual(config, original)
        XCTAssertThrowsError(try config.removeProfile(config.activeProfileID))
    }

    func testRejectsInvalidProfileIDsNamesAndInactiveCorruption() throws {
        var config = Config.sample
        for name in ["", " ", "a\nb", String(repeating: "x", count: 41), "日常"] {
            XCTAssertThrowsError(try config.createProfile(name: name))
            XCTAssertEqual(config, Config.sample)
        }
        XCTAssertThrowsError(try config.activateProfile(UUID()))
        XCTAssertThrowsError(try config.createProfile(name: "副本", copying: UUID()))
        try config.createProfile(name: "Work")
        XCTAssertThrowsError(try config.createProfile(name: "work"))
        XCTAssertThrowsError(try config.renameProfile(config.activeProfileID, to: "日常"))
        var invalid = config
        invalid.profiles[0].id = config.activeProfileID
        XCTAssertThrowsError(try ConfigStore.validate(invalid))
        invalid = config
        invalid.activeProfileID = UUID()
        XCTAssertThrowsError(try ConfigStore.validate(invalid))
        invalid = config
        invalid.profiles[0].menu[0].children[0].name = ""
        XCTAssertThrowsError(try ConfigStore.validate(invalid))
        invalid = config
        invalid.profiles = []
        XCTAssertThrowsError(try ConfigStore.validate(invalid))
        invalid = config
        invalid.menu = config.profiles[0].menu
        XCTAssertThrowsError(try ConfigStore.validate(invalid))
    }

    func testProfileRemovedAfterHUDConfirmationCannotBeActivated() throws {
        var config = Config.empty
        let demo = LauncherProfile(name: "演示")
        config.profiles.append(demo)
        var session = LeaderRouter(config: config)
        XCTAssertEqual(session.handle("tab"), .changed)
        XCTAssertEqual(session.handle("down"), .changed)
        guard case .switchProfile(let id) = session.handle("return") else {
            return XCTFail("确认时应只交付目标场景标识符")
        }
        XCTAssertEqual(id, demo.id)
        try config.removeProfile(id)
        let current = config
        XCTAssertThrowsError(try config.activateProfile(id))
        XCTAssertEqual(config, current)
    }

    func testLeaderChecksAllProfilesButSharingNeverCrossesProfiles() throws {
        var config = Config.sample
        let item = config.hotkeys[0]
        try config.createProfile(name: "演示")
        var copy = item
        copy.id = UUID()
        XCTAssertTrue(ConflictDetector.sharedEntries(for: copy, in: config).isEmpty)
        XCTAssertNotNil(ConflictDetector.issue(for: item.shortcut!, in: config, editingLeader: true))
        config.hotkeys = [copy]
        XCTAssertNoThrow(try ConfigStore.validate(config))
        config.leader = item.shortcut!
        XCTAssertThrowsError(try ConfigStore.validate(config))
    }
}
