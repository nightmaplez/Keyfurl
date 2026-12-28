import KeyfurlCore
import XCTest

final class ShortcutPreviewTests: XCTestCase {
    private let safari = "com.apple.Safari"
    private let xcode = "com.apple.dt.Xcode"
    private let key = Shortcut(key: "d", modifiers: [.control, .option])

    private func action(_ name: String, scope: ApplicationScope = .global) -> Entry {
        Entry(name: name, kind: .file, value: "/tmp/", shortcut: key, scope: scope)
    }

    func testGlobalAndTwoExclusiveScopesNeverShowThreeChoices() throws {
        let global = action("通用")
        let web = action("浏览", scope: .init(.include, bundleIDs: [safari]))
        let code = action("开发", scope: .init(.include, bundleIDs: [xcode]))
        let config = Config(hotkeys: [global, web, code])
        let browser = try XCTUnwrap(ShortcutPreview(draft: global, in: config, frontmost: safari))
        XCTAssertEqual(browser.bundleIDs, [safari, xcode])
        XCTAssertEqual(browser.outcome, .shared([global, web]))
        XCTAssertNil(browser.inactiveReason)
        let editor = try XCTUnwrap(ShortcutPreview(draft: web, in: config, frontmost: xcode))
        XCTAssertEqual(editor.outcome, .shared([global, code]))
        XCTAssertEqual(editor.inactiveReason, .notIncluded)
        let other = try XCTUnwrap(ShortcutPreview(draft: global, in: config, frontmost: nil))
        XCTAssertEqual(other.outcome, .direct(global))
        XCTAssertNil(other.inactiveReason)
    }

    func testDisabledDraftAndDisabledPeersAreOmitted() throws {
        let original = action("当前")
        var disabled = action("已停用")
        disabled.enabled = false
        let config = Config(hotkeys: [original, disabled])
        XCTAssertEqual(ShortcutPreview(draft: original, in: config, frontmost: nil)?.outcome, .direct(original))
        var draft = original
        draft.enabled = false
        let preview = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: nil))
        XCTAssertEqual(preview.outcome, .noMatch)
        XCTAssertEqual(preview.inactiveReason, .disabled)
        XCTAssertEqual(config.hotkeys, [original, disabled])
    }

    func testExclusionAndApplicationChoicesIgnoreBundleIDCase() throws {
        let draft = action("编辑", scope: .init(.exclude, bundleIDs: [safari]))
        let web = action("浏览", scope: .init(.include, bundleIDs: [safari.lowercased()]))
        let config = Config(hotkeys: [draft, web])
        let preview = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: safari.uppercased()))
        XCTAssertEqual(preview.bundleIDs, [safari])
        XCTAssertEqual(preview.outcome, .direct(web))
        XCTAssertEqual(preview.inactiveReason, .excluded)
        XCTAssertEqual(ShortcutPreview(draft: draft, in: config, frontmost: nil)?.outcome, .direct(draft))
    }

    func testQuietApplicationBlocksEntireGroup() throws {
        let global = action("通用")
        let web = action("浏览", scope: .init(.include, bundleIDs: [safari]))
        let config = Config(hotkeys: [global, web], doNotDisturb: [safari.uppercased(), xcode])
        let preview = try XCTUnwrap(ShortcutPreview(draft: web, in: config, frontmost: safari.lowercased()))
        XCTAssertEqual(preview.bundleIDs, [safari, xcode])
        XCTAssertEqual(preview.outcome, .quiet)
        XCTAssertEqual(preview.inactiveReason, .quiet)
        XCTAssertEqual(ShortcutPreview(draft: global, in: config, frontmost: xcode)?.outcome, .quiet)
        XCTAssertEqual(ShortcutPreview(draft: global, in: config, frontmost: nil)?.outcome, .direct(global))
    }

    func testDisabledDraftKeepsItsReasonInQuietGroup() throws {
        var draft = action("当前")
        let config = Config(hotkeys: [draft, action("同键")], doNotDisturb: [safari])
        draft.enabled = false
        let preview = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: safari))
        XCTAssertEqual(preview.outcome, .quiet)
        XCTAssertEqual(preview.inactiveReason, .disabled)
    }

    func testOnlyActiveProfileContributesActionsAndApplications() throws {
        var config = Config(hotkeys: [action("日常", scope: .init(.include, bundleIDs: [safari]))])
        try config.createProfile(name: "工作")
        let work = action("工作")
        config.hotkeys = [work]
        let preview = try XCTUnwrap(ShortcutPreview(draft: work, in: config, frontmost: safari))
        XCTAssertTrue(preview.bundleIDs.isEmpty)
        XCTAssertEqual(preview.outcome, .direct(work))
    }

    func testNewDraftAppendsOnlyAfterRecordingShortcut() throws {
        let first = action("已有")
        let config = Config(hotkeys: [first])
        var draft = Entry(kind: .file, scope: .init(.include, bundleIDs: [safari]))
        XCTAssertNil(ShortcutPreview(draft: draft, in: config, frontmost: safari))
        draft.shortcut = key
        let preview = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: safari))
        XCTAssertEqual(preview.bundleIDs, [safari])
        XCTAssertEqual(preview.outcome, .shared([first, draft]))
        XCTAssertEqual(config.hotkeys, [first])
    }

    func testChangingScopeAndShortcutReplacesDraftAtOriginalPosition() throws {
        let original = action("原动作", scope: .init(.include, bundleIDs: [safari]))
        var peer = action("新键动作")
        peer.shortcut = Shortcut(key: "e", modifiers: [.control, .option])
        let config = Config(hotkeys: [original, peer])
        var draft = original
        draft.name = "修改后的动作"
        draft.scope.bundleIDs = [xcode]
        let removed = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: safari))
        XCTAssertEqual(removed.bundleIDs, [xcode])
        XCTAssertEqual(removed.outcome, .noMatch)
        XCTAssertEqual(removed.inactiveReason, .notIncluded)
        draft.shortcut = peer.shortcut
        let changed = try XCTUnwrap(ShortcutPreview(draft: draft, in: config, frontmost: xcode))
        XCTAssertEqual(changed.outcome, .shared([draft, peer]))
        XCTAssertEqual(config.hotkeys, [original, peer])
    }
}
