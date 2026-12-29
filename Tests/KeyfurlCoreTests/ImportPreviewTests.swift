import Foundation
import KeyfurlCore
import XCTest

final class ImportPreviewTests: XCTestCase {
    func testLegacyPreviewKeepsLeaderAndIgnoresNewerTriggerFields() throws {
        for version in 1...3 {
            let data = Data("""
            {
              "schemaVersion": \(version),
              "leader": {"key": "f12", "modifiers": ["shift", "control"]},
              "menu": [], "hotkeys": [],
              "doubleTap": "rightCommand", "doNotDisturb": ["com.example.Ignored"]
            }
            """.utf8)
            let candidate = try ConfigStore.decode(data)
            let preview = ImportPreview(candidate)
            XCTAssertEqual(candidate.schemaVersion, Config.currentVersion)
            XCTAssertEqual(preview.leader, Shortcut(key: "f12", modifiers: [.control, .shift]))
            XCTAssertNil(preview.doubleTap)
            XCTAssertEqual(preview.doNotDisturbCount, 0)
            XCTAssertTrue(preview.doNotDisturbPreview.isEmpty)
        }
    }

    func testPreviewKeepsCustomLeaderDoubleTapSideAndQuietListOrder() throws {
        let leader = Shortcut(key: "padenter", modifiers: [.option, .shift, .command, .control])
        let ids = ["org.example.Work", "com.apple.Safari"]
        for modifier in [nil] + LeaderModifier.allCases.map(Optional.some) {
            let config = Config(leader: leader, doubleTap: modifier, doNotDisturb: ids)
            let preview = ImportPreview(try ConfigStore.decode(ConfigStore.encoded(config)))
            XCTAssertEqual(preview.leader, leader)
            XCTAssertEqual(preview.doubleTap, modifier)
            XCTAssertEqual(preview.doNotDisturbCount, 2)
            XCTAssertEqual(preview.doNotDisturbPreview, ids)
        }
    }

    func testQuietListPreviewLimitsRowsWithoutChangingCountOrCandidate() throws {
        let ids = (0..<128).map { String(repeating: "W", count: 251) + String(format: ".%03d", $0) }
        let config = Config(doNotDisturb: ids)
        let candidate = try ConfigStore.decode(ConfigStore.encoded(config))
        let preview = ImportPreview(candidate)
        XCTAssertEqual(preview.doNotDisturbCount, 128)
        XCTAssertEqual(preview.doNotDisturbPreview, Array(ids.prefix(3)))
        XCTAssertEqual(candidate, config)
    }

    func testOrdinarySitesAndInputOnlyTemplatesHaveNoPrivateSources() throws {
        var config = Config.sample
        config.menu[1].children[0].value = "example.org/#?q={clipboard}"
        config.menu[1].children[1].query = "q={input}&literal=%7Bselection%7D"
        let preview = ImportPreview(try ConfigStore.decode(ConfigStore.encoded(config)))
        XCTAssertEqual(preview.profiles.map(\.name), ["日常"])
        XCTAssertTrue(preview.destinations.isEmpty)
    }

    func testDestinationsMergeSourcesAndSortByNormalizedHostOnly() throws {
        let config = Config(menu: [
            Entry(name: "复制", kind: .website, value: "HTTP://Z.Example.org:8000/private?token=1#part",
                  key: "a", query: "q={clipboard}{clipboard}"),
            Entry(name: "选择", kind: .website, value: "//b.example.org", key: "b", query: "q={selection}"),
            Entry(name: "两者", kind: .website, value: "z.example.org/other", key: "c",
                  query: "q={selection}&x={input}&y={clipboard}"),
            Entry(name: "粘贴", kind: .website, value: "A.example.org:8443", key: "d", query: "q={clipboard}")
        ])
        let destinations = ImportPreview(try ConfigStore.decode(ConfigStore.encoded(config))).destinations
        XCTAssertEqual(destinations.map(\.host), ["a.example.org", "b.example.org", "z.example.org"])
        XCTAssertEqual(destinations.map(\.sources), [[.clipboard], [.selection], [.clipboard, .selection]])
    }

    func testScansNestedMenusAndDisabledHotkeysInInactiveProfiles() throws {
        let nested = Entry(name: "搜索", kind: .website, value: "search.example.org", key: "s", query: "q={selection}")
        let group = Entry(name: "工具", enabled: false, key: "t", children: [
            Entry(name: "网站", key: "w", children: [nested])
        ])
        let hotkey = Entry(name: "翻译", kind: .website, value: "other.example.org", enabled: false,
                           shortcut: .init(key: "d", modifiers: [.option, .control]), query: "q={clipboard}")
        var config = Config(menu: [Entry(name: "查找", kind: .website, value: "search.example.org",
                                        key: "s", query: "q={clipboard}")])
        config.profiles.append(LauncherProfile(name: "工作", menu: [group], hotkeys: [hotkey]))
        try ConfigStore.validate(config)
        let preview = ImportPreview(config)
        XCTAssertEqual(preview.destinations.map(\.host), ["other.example.org", "search.example.org"])
        XCTAssertEqual(preview.destinations.map(\.sources), [[.clipboard], [.clipboard, .selection]])
    }

    func testImportRejectsInvalidAddressesBeforePreview() throws {
        for address in ["custom://host.test/path", "file:///tmp/private", "https:///missing", "https://{input}.test"] {
            let item = Entry(name: "查询", kind: .website, value: address, key: "s", query: "q={selection}")
            let data = try JSONEncoder().encode(Config(menu: [item]))
            XCTAssertThrowsError(try ConfigStore.decode(data), address)
        }
    }

    func testLocalAndInternationalHostsIncludePathsButIgnoreFragments() throws {
        let config = Config(menu: [
            Entry(name: "本机", kind: .website, value: "localhost:8080/{selection}", key: "a", query: "q={clipboard}"),
            Entry(name: "国际", kind: .website, value: "例子.测试/#q={clipboard}", key: "b", query: "q={selection}")
        ])
        try ConfigStore.validate(config)
        let destinations = ImportPreview(config).destinations
        XCTAssertEqual(destinations.map(\.host), ["localhost", "xn--fsqu00a.xn--0zwm56d"])
        XCTAssertEqual(destinations.map(\.sources), [[.clipboard, .selection], [.selection]])
    }

    func testProfilesKeepOrderAndSeparatePerHotkeyIncludeAndExcludeLists() throws {
        var config = Config.sample
        config.hotkeys[0].scope = .init(.include, bundleIDs: ["com.apple.Safari", "com.apple.TextEdit"])
        config.hotkeys[1].scope = .init(.include, bundleIDs: ["com.apple.safari"])
        let other = Entry(name: "其他", kind: .file, value: "/tmp/", shortcut: .init(key: "d", modifiers: [.option]),
                          scope: .init(.exclude, bundleIDs: ["com.apple.Safari"]))
        config.hotkeys.append(other)
        try config.createProfile(name: "演示")
        let profiles = ImportPreview(config).profiles
        XCTAssertEqual(profiles.map(\.name), ["日常", "演示"])
        XCTAssertEqual(profiles.map(\.isActive), [false, true])
        XCTAssertEqual(profiles.map(\.includedApps), [["com.apple.Safari", "com.apple.TextEdit"], []])
        XCTAssertEqual(profiles.map(\.excludedApps), [["com.apple.Safari"], []])
    }

    func testPreviewHasNoReferencesToLiveQuerySystemTextReadersOrHotkeyRegistration() throws {
        // 静态检查预览链路，无需访问真实剪贴板、前台应用、辅助功能权限或系统热键。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        for path in ["KeyfurlCore/Services/ImportPreview.swift", "Keyfurl/Views/Settings/ImportPreviewView.swift",
                     "Keyfurl/Views/Settings/SettingsState.swift"] {
            let code = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            for symbol in ["QueryResolver", "NSPasteboard", "AXUIElement", "AXIsProcessTrusted", "kAXSelectedText",
                           "HotkeyEngine", "RegisterEventHotKey", "refreshHotkeys"] {
                XCTAssertFalse(code.contains(symbol), "\(path) 引用了 \(symbol)")
            }
        }
    }
}
