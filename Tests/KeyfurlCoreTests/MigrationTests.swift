import Foundation
import os
import XCTest
@testable import KeyfurlCore

// 由 39e5072 的 v4 编码器导出。这里压缩了空白，摘要取自旧版规范化原件。
let versionFourDigest = "e1015ceb36b3a48dcaf5fe879b28169477f23445fa8895a83f9f287ce1452514"
let versionFourJSON = Data(#"""
{
  "schemaVersion": 4, "leader": {"key": "space", "modifiers": ["option"]},
  "activeProfileID": "FFDBF6F3-07E6-49AF-A9EA-0F652A47464E",
  "doNotDisturb": ["com.apple.Safari"], "doubleTap": "leftCommand",
  "profiles": [{
    "id": "FFDBF6F3-07E6-49AF-A9EA-0F652A47464E", "name": "日常",
    "hotkeys": [{
      "id": "5C44653E-3D3C-47B4-93E7-1B109B490C03", "kind": "file", "name": "文档",
      "value": "/tmp/", "emoji": "📖", "enabled": false,
      "scope": {"bundleIDs": ["com.apple.dt.Xcode"], "mode": "include"},
      "shortcut": {"key": "d", "modifiers": ["option", "control"]}
    }],
    "menu": [{
      "id": "B310EA4B-3164-4E5C-86B2-2E4811BD63CF", "kind": "group", "name": "分组",
      "key": "g", "emoji": "📂", "enabled": true,
      "children": [{
        "id": "5EB2C941-F63C-41D6-AF4D-102844073B72", "kind": "website", "name": "资料",
        "key": "s", "emoji": "👩🏽‍💻", "enabled": true, "browser": "safari",
        "query": "q={input}", "value": "https://example.test/search"
      }]
    }]
  }]
}
"""#.utf8)

final class MigrationTests: XCTestCase {
    func testVersionFiveUpgradeRetainsIconTimestampAndVerifiesBackupBeforeRetry() throws {
        var original = Config.sample
        original.schemaVersion = 5
        original.menu[0].customIcon = testIcon
        let data = try JSONEncoder().encode(original)
        try withOriginal(data) { file in
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            XCTAssertEqual(try ConfigStore.load(from: file).schemaVersion, 6)
            XCTAssertTrue(try backups(file).isEmpty)
            XCTAssertThrowsError(try ConfigStore.loadActive(from: file) { _, _ in throw CocoaError(.fileWriteNoPermission) }) {
                guard case ConfigReadError.migration = $0 else { return XCTFail("升级失败应只读") }
            }
            XCTAssertEqual(try Data(contentsOf: file), data)
            let backup = try XCTUnwrap(backups(file).first)
            XCTAssertTrue(backup.lastPathComponent.hasPrefix("config-v5-"))
            let id = try XCTUnwrap(UUID(uuidString: String(backup.deletingPathExtension().lastPathComponent.dropFirst(10))))
            XCTAssertEqual(id.uuid.6 >> 4, 8)
            XCTAssertEqual(id.uuid.8 >> 6, 2)
            let digits = id.uuidString.lowercased().filter { $0 != "-" }
            let digest = ConfigSync.digest(data)
            for (index, pair) in zip(digits, digest).enumerated() where index != 12 && index != 16 {
                XCTAssertEqual(pair.0, pair.1)
            }
            XCTAssertEqual(try Data(contentsOf: backup), data)
            try Data("bad".utf8).write(to: backup)
            XCTAssertThrowsError(try ConfigStore.openActive(from: file))
            XCTAssertEqual(try Data(contentsOf: file), data)
            try data.write(to: backup)
            var upgraded = original
            upgraded.schemaVersion = 6
            XCTAssertEqual(try ConfigStore.loadActive(from: file), upgraded)
            XCTAssertEqual(try Data(contentsOf: file), try ConfigStore.encoded(upgraded))
            XCTAssertEqual(try backups(file), [backup])
            XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date)
        }
    }

    func testVersionSevenIsReadOnlyEvenForExport() throws {
        let data = Data(#"{"schemaVersion":7}"#.utf8)
        try withOriginal(data) { file in
            XCTAssertThrowsError(try ConfigStore.openActive(from: file)) {
                guard case ConfigReadError.future(7) = $0 else { return XCTFail("应只读保护未来版本") }
            }
            XCTAssertThrowsError(try ConfigStore.save(.sample, to: file))
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertTrue(try backups(file).isEmpty)
        }
    }

    func testLegacyWebsitePathsEscapeOnlyLiteralBracesAndUpgradeOnce() throws {
        let raw = "HTTP://EXAMPLE.org:8443/api/{literal}/%7Binput%7D/{/}?q={fixed}#x={selection}"
        let expected = "HTTP://EXAMPLE.org:8443/api/%7Bliteral%7D/%7Binput%7D/%7B/%7D?q={fixed}#x={selection}"
        for version in 1...5 {
            let site = Entry(name: "网站", kind: .website, value: raw, key: "s")
            let direct = Entry(name: "直达", kind: .website, value: "example.org/api/{literal}",
                               shortcut: .init(key: "f", modifiers: [.option]))
            let legacy = Config(schemaVersion: version, menu: [Entry(name: "目录", key: "g", children: [site])], hotkeys: [direct])
            let data = try JSONEncoder().encode(legacy)
            try withOriginal(data) { file in
                let upgraded = try ConfigStore.loadActive(from: file)
                XCTAssertEqual(upgraded.schemaVersion, 6)
                XCTAssertEqual(upgraded.menu[0].children[0].value, expected)
                XCTAssertTrue(upgraded.menu[0].children[0].allQuerySources.isEmpty)
                XCTAssertEqual(upgraded.hotkeys[0].value, "example.org/api/%7Bliteral%7D")
                XCTAssertEqual(try ConfigStore.loadActive(from: file), upgraded)
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups(file).first)), data)
            }
        }
    }

    func testLegacyWorkspaceEscapesStaticBracesButStillRejectsDynamicSources() throws {
        for version in 3...5 {
            let url = "//example.org/{literal}/%7binput%7d?lang=zh#{selection}"
            let workspace = Entry(name: "工作区", kind: .workspace, key: "w", targets: [.init(kind: .website, value: url)])
            var legacy = Config(schemaVersion: version, menu: [workspace])
            let upgraded = try ConfigStore.decode(JSONEncoder().encode(legacy))
            XCTAssertEqual(upgraded.menu[0].targets[0].value, "//example.org/%7Bliteral%7D/%7binput%7d?lang=zh#{selection}")
            XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(upgraded)), upgraded)
            for source in QuerySource.allCases {
                legacy.menu[0].targets[0].value = "https://example.org/{literal}/" + source.token
                XCTAssertThrowsError(try ConfigStore.decode(JSONEncoder().encode(legacy)))
            }
        }
    }

    func testEveryLegacyVersionRejectsGroupFieldsAndPathSourcesBeforeMigration() throws {
        for version in 1...5 {
            let site = Entry(name: "网站", kind: .website, value: "example.test/%7Binput%7D#x={clipboard}", key: "w")
            let config = Config(schemaVersion: version, menu: [Entry(name: "分组", key: "g", children: [site])])
            let encoded = try JSONEncoder().encode(config)
            let decoded = try ConfigStore.decode(encoded)
            XCTAssertEqual(decoded.menu[0].children[0].value, site.value)
            XCTAssertTrue(decoded.menu[0].children[0].allQuerySources.isEmpty)
            var missingKey = config
            missingKey.menu[0].key = nil
            XCTAssertThrowsError(try ConfigStore.decode(JSONEncoder().encode(missingKey))) {
                XCTAssertTrue($0.localizedDescription.contains("key"))
            }
            missingKey.menu[0].shortcut = Shortcut(key: "g", modifiers: [.option])
            XCTAssertThrowsError(try ConfigStore.decode(JSONEncoder().encode(missingKey)))
            for source in QuerySource.allCases {
                var dynamic = config
                dynamic.menu[0].children[0].value = "example.test/" + source.token
                XCTAssertThrowsError(try ConfigStore.decode(JSONEncoder().encode(dynamic)))
            }
            for field in ["shortcut", "scope"] {
                let raw = String(decoding: encoded, as: UTF8.self)
                    .replacingOccurrences(of: #""kind":"group""#, with: #""kind":"group","\#(field)":null"#)
                XCTAssertThrowsError(try ConfigStore.decode(Data(raw.utf8)), field)
            }
            var direct = config
            direct.menu[0].shortcut = Shortcut(key: "g", modifiers: [.option])
            let source = try JSONEncoder().encode(direct)
            try withOriginal(source) { file in
                XCTAssertThrowsError(try ConfigStore.openActive(from: file)) {
                    guard case ConfigReadError.migration = $0 else { return XCTFail("旧版字段非法，禁止覆盖") }
                }
                XCTAssertEqual(try Data(contentsOf: file), source)
                XCTAssertTrue(try backups(file).isEmpty)
            }
        }
    }

    func testVersionFourEmojiSurviveActiveUpgradeAndSave() throws {
        try withOriginal(versionFourJSON) { file in
            let loaded = try ConfigStore.openActive(from: file)
            XCTAssertEqual(loaded.config.menu.first?.children.first?.emoji, "👩🏽‍💻")
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups(file).first)), versionFourJSON)
            _ = try loaded.saving(loaded.config)
            var expected = try XCTUnwrap(JSONSerialization.jsonObject(with: versionFourJSON) as? [String: Any])
            expected["schemaVersion"] = Config.currentVersion
            let saved = try Data(contentsOf: file)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: saved) as? NSDictionary, expected as NSDictionary)
            XCTAssertEqual(try ConfigStore.decode(saved), loaded.config)
        }
        for invalid in ["", "  ", "🍏🍎", "\\n"] {
            let text = String(decoding: versionFourJSON, as: UTF8.self).replacingOccurrences(of: "👩🏽‍💻", with: invalid)
            try withOriginal(Data(text.utf8)) { file in
                XCTAssertThrowsError(try ConfigStore.openActive(from: file))
                XCTAssertEqual(try Data(contentsOf: file), Data(text.utf8))
                XCTAssertTrue(try backups(file).isEmpty)
            }
        }
    }

    func testVersionFourUpgradePreservesProfilesAndIgnoresUnknownIconData() throws {
        var legacy = Config.sample
        legacy.schemaVersion = 4
        legacy.doubleTap = .leftCommand
        legacy.doNotDisturb = ["com.apple.Safari"]
        legacy.profiles.append(LauncherProfile(name: "备用"))
        legacy.menu[0].customIcon = testIcon
        let source = try JSONEncoder().encode(legacy)
        try withOriginal(source) { file in
            var expected = legacy
            expected.menu[0].customIcon = nil
            expected.schemaVersion = Config.currentVersion
            XCTAssertEqual(try ConfigStore.load(from: file), expected)
            XCTAssertEqual(try Data(contentsOf: file), source)
            XCTAssertEqual(try ConfigStore.loadActive(from: file), expected)
            let backup = try XCTUnwrap(backups(file).first)
            XCTAssertTrue(backup.lastPathComponent.hasPrefix("config-v4-"))
            XCTAssertEqual(try Data(contentsOf: backup), source)
            XCTAssertEqual(try ConfigStore.loadActive(from: file), expected)
            XCTAssertEqual(try backups(file), [backup])
        }
    }

    private func withOriginal(_ data: Data, body: (URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.json")
        try data.write(to: url)
        try body(url)
    }

    private func backups(_ file: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "bak" }
    }

    private func versionOne() throws -> Data {
        var original = Config.sample
        original.schemaVersion = 1
        original.menu.reverse()
        original.menu[3].children.reverse()
        original.hotkeys[0].enabled = false
        original.hotkeys[1].emoji = "🌱"
        return try JSONEncoder().encode(original)
    }

    func testReadOnlyImportAndActiveUpgradePreserveIDsOrderDefaultsAndExactBackup() throws {
        let data = try versionOne()
        try withOriginal(data) { file in
            let candidate = try ConfigStore.load(from: file)
            XCTAssertTrue(try backups(file).isEmpty)
            XCTAssertEqual(try Data(contentsOf: file), data)
            let upgraded = try ConfigStore.loadActive(from: file)
            XCTAssertEqual(upgraded, candidate)
            XCTAssertEqual(upgraded.profiles.count, 1)
            XCTAssertEqual(upgraded.activeProfile?.name, "日常")
            XCTAssertNil(upgraded.doubleTap)
            XCTAssertTrue(upgraded.doNotDisturb.isEmpty)
            XCTAssertEqual(upgraded.schemaVersion, Config.currentVersion)
            XCTAssertEqual(upgraded.menu.map(\.id), Config.sample.menu.reversed().map(\.id))
            XCTAssertEqual(upgraded.menu.last?.children, Array(Config.sample.menu[0].children.reversed()))
            XCTAssertEqual(upgraded.hotkeys.map(\.id), Config.sample.hotkeys.map(\.id))
            XCTAssertFalse(upgraded.hotkeys[0].enabled)
            XCTAssertEqual(upgraded.hotkeys[1].emoji, "🌱")
            XCTAssertNil(upgraded.hotkeys[1].customIcon)
            XCTAssertEqual(try ConfigStore.loadActive(from: file), upgraded)
            let saved = try backups(file)
            XCTAssertEqual(saved.count, 1)
            XCTAssertTrue(saved[0].lastPathComponent.hasPrefix("config-v1-"))
            XCTAssertEqual(try Data(contentsOf: saved[0]), data)
            XCTAssertEqual(try Data(contentsOf: file), try ConfigStore.encoded(upgraded))
        }
    }

    func testLegacyUnknownFieldsCannotActivateNewCapabilities() throws {
        let source = #"{"schemaVersion":1,"leader":{"key":"s","modifiers":["option"]},"menu":[{"id":"B310EA4B-3164-4E5C-86B2-2E4811BD63CF","kind":"website","key":"a","name":"A","value":"example.org","query":"q={clipboard}","privateBrowsing":true,"browser":"other"}],"hotkeys":[]}"#
        let loaded = try ConfigStore.decode(Data(source.utf8))
        let item = try XCTUnwrap(loaded.menu.first)
        XCTAssertNil(item.browser)
        XCTAssertNil(item.query)
        XCTAssertFalse(item.privateBrowsing)
    }

    func testVersionTwoRetainsSharedKeysAndWebOptionsWithoutOptingIntoPeek() throws {
        var legacy = Config.sample
        legacy.schemaVersion = 2
        legacy.hotkeys[1].shortcut = legacy.hotkeys[0].shortcut
        legacy.hotkeys[0].applicationMode = .quickPeek
        legacy.menu[1].children[0].query = "q={input}"
        legacy.menu[1].children[0].browser = .edge
        let data = try JSONEncoder().encode(legacy)
        try withOriginal(data) { file in
            let config = try ConfigStore.loadActive(from: file)
            XCTAssertEqual(config.menu, legacy.menu)
            XCTAssertEqual(config.hotkeys[0].applicationMode, .toggle)
            XCTAssertEqual(config.hotkeys[1].shortcut, config.hotkeys[0].shortcut)
            XCTAssertTrue(try XCTUnwrap(backups(file).first).lastPathComponent.hasPrefix("config-v2-"))
        }
    }

    func testFailedReplacementLeavesOriginalAndBackupAndCanRetry() throws {
        for version in 1..<Config.currentVersion {
            let original = try JSONEncoder().encode(Config(schemaVersion: version))
            try withOriginal(original) { file in
                let candidate = try ConfigStore.load(from: file)
                XCTAssertTrue(try backups(file).isEmpty)
                XCTAssertEqual(try Data(contentsOf: file), original)
                XCTAssertThrowsError(try ConfigStore.loadActive(from: file) { _, _ in
                    throw CocoaError(.fileWriteOutOfSpace)
                }) { error in
                    guard case ConfigReadError.migration = error else { return XCTFail("升级失败未进入只读保护：\(error)") }
                }
                XCTAssertEqual(try Data(contentsOf: file), original)
                let backup = try XCTUnwrap(backups(file).first)
                XCTAssertEqual(try Data(contentsOf: backup), original)
                XCTAssertEqual(try ConfigStore.loadActive(from: file), candidate)
                XCTAssertEqual(try backups(file), [backup])
            }
        }
    }

    func testMigrationRetryRejectsChangedBackup() throws {
        let original = try versionOne()
        try withOriginal(original) { file in
            XCTAssertThrowsError(try ConfigStore.loadActive(from: file) { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
            let backup = try XCTUnwrap(backups(file).first)
            let changed = original + Data(" ".utf8)
            try changed.write(to: backup)
            XCTAssertThrowsError(try ConfigStore.openActive(from: file)) { error in
                guard case ConfigReadError.migration = error else { return XCTFail("未拒绝被改动的备份：\(error)") }
            }
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try backups(file), [backup])
            XCTAssertEqual(try Data(contentsOf: backup), changed)
        }
    }

    func testMigrationRetryRejectsDirectoryAndSymlinkAtBackupPath() throws {
        let manager = FileManager.default
        for version in 1..<Config.currentVersion {
            let original = try JSONEncoder().encode(Config(schemaVersion: version))
            try withOriginal(original) { file in
                XCTAssertThrowsError(try ConfigStore.loadActive(from: file) { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
                let backup = try XCTUnwrap(backups(file).first)
                for type in [FileAttributeType.typeDirectory, .typeSymbolicLink] {
                    try manager.removeItem(at: backup)
                    if type == .typeDirectory {
                        try manager.createDirectory(at: backup, withIntermediateDirectories: false)
                    } else {
                        // 直接指向原件的链接能读到相同字节，却不能在替换后保留原件。
                        try manager.createSymbolicLink(at: backup, withDestinationURL: file)
                    }
                    XCTAssertThrowsError(try ConfigStore.openActive(from: file)) { error in
                        guard case ConfigReadError.migration = error else { return XCTFail("未保护旧版配置：\(error)") }
                    }
                    XCTAssertEqual(try Data(contentsOf: file), original)
                    XCTAssertEqual(try backups(file).map(\.lastPathComponent), [backup.lastPathComponent])
                    XCTAssertEqual(try manager.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType, type)
                }
            }
        }
    }

    func testMigrationRechecksOriginalWhenPresenterYieldsToWriter() throws {
        let future = Data(#"{"schemaVersion":99,"unknown":true}"#.utf8)
        for version in 1..<Config.currentVersion {
            let original = try JSONEncoder().encode(Config(schemaVersion: version))
            try withOriginal(original) { file in
                // 已解码旧版，协调器尚未允许写入。在这个确定的时点让另一方保存新版本。
                let presenter = SavePresenter(file) {
                    do { try future.write(to: file, options: .atomic) }
                    catch { XCTFail("无法写入未来版本：\(error)") }
                }
                NSFileCoordinator.addFilePresenter(presenter)
                defer { NSFileCoordinator.removeFilePresenter(presenter) }
                XCTAssertThrowsError(try ConfigStore.openActive(from: file)) { error in
                    guard case ConfigReadError.migration = error else { return XCTFail("未中止升级：\(error)") }
                }
                presenter.presentedItemOperationQueue.waitUntilAllOperationsAreFinished()
                XCTAssertEqual(presenter.writes, 1)
                XCTAssertEqual(try Data(contentsOf: file), future)
                XCTAssertTrue(try backups(file).isEmpty)
            }
        }
    }

    // 写入者已到替换点。让另一方尝试打开，确认它不能在原写入者释放协调前完成。
    private func startCompetingOpen(in group: DispatchGroup, _ open: @escaping @Sendable () throws -> Void) {
        let started = DispatchSemaphore(value: 0)
        DispatchQueue.global().async(group: group) {
            started.signal()
            do { try open() }
            catch { XCTFail("并发打开失败：\(error)") }
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(group.wait(timeout: .now() + 0.1), .timedOut)
    }

    func testConcurrentMigrationUpgradesOnlyOnceAndPreservesSavedRename() throws {
        var renamed = Config.empty
        renamed.profiles[0].name = "并发改名"
        for version in 1..<Config.currentVersion {
            let original = try JSONEncoder().encode(Config(schemaVersion: version))
            try withOriginal(original) { file in
                let finished = DispatchGroup()
                _ = try ConfigStore.loadActive(from: file) { data, url in
                    startCompetingOpen(in: finished) { [renamed] in
                        let active: ConfigStore.ActiveFile
                        do {
                            active = try ConfigStore.loadActive(from: file) { bytes, destination in
                                XCTFail("v\(version) 原件被重复升级")
                                try bytes.write(to: destination, options: .atomic)
                            }
                        } catch ConfigReadError.migration {
                            active = try ConfigStore.openActive(from: file)
                        }
                        _ = try active.saving(renamed)
                    }
                    try data.write(to: url, options: .atomic)
                }
                XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(try Data(contentsOf: file), try ConfigStore.encoded(renamed))
                XCTAssertEqual(try backups(file).map { try Data(contentsOf: $0) }, [original])
            }
        }
    }

    func testMigrationWaitingForFutureVersionCannotBackUpOrReplaceIt() throws {
        let future = Data(#"{"schemaVersion":99,"unknown":true}"#.utf8)
        for version in 1..<Config.currentVersion {
            let original = try JSONEncoder().encode(Config(schemaVersion: version))
            try withOriginal(original) { file in
                let finished = DispatchGroup()
                try ConfigStore.coordinateWrite(at: file) { url in
                    startCompetingOpen(in: finished) {
                        XCTAssertThrowsError(try ConfigStore.openActive(from: file)) { error in
                            switch error {
                            case ConfigReadError.migration, ConfigReadError.future(99): break
                            default: XCTFail("未来版本未受保护：\(error)")
                            }
                        }
                    }
                    try future.write(to: url, options: .atomic)
                }
                XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(try Data(contentsOf: file), future)
                XCTAssertTrue(try backups(file).isEmpty)
            }
        }
    }

    func testVersionThreeMigrationPreservesWorkspacesAndActionsButIgnoresUnknownScope() throws {
        var legacy = Config.sample
        legacy.schemaVersion = 3
        legacy.menu.append(Entry(name: "资料", kind: .workspace, key: "f", targets: [
            .init(kind: .website, value: "example.org", browser: .edge, browserProfile: "Profile 1"),
            .init(kind: .file, value: "/tmp/")
        ]))
        legacy.hotkeys[0].applicationMode = .quickPeek
        legacy.hotkeys[1].cycleWindows = true
        legacy.hotkeys[1].scope = .init(.exclude, bundleIDs: ["com.example.app"])
        let original = try JSONEncoder().encode(legacy)
        try withOriginal(original) { file in
            let result = try ConfigStore.loadActive(from: file)
            XCTAssertEqual(result.activeProfile?.name, "日常")
            XCTAssertEqual(result.activeProfile?.menu, legacy.menu)
            XCTAssertEqual(result.hotkeys[0].applicationMode, .quickPeek)
            XCTAssertTrue(result.hotkeys[1].cycleWindows)
            XCTAssertEqual(result.hotkeys[1].scope, .global)
            let backup = try XCTUnwrap(backups(file).first)
            XCTAssertTrue(backup.lastPathComponent.hasPrefix("config-v3-"))
            XCTAssertEqual(try Data(contentsOf: backup), original)
        }
    }

    func testDocumentedSchemaExamplesDecodeMigrateAndRoundTrip() throws {
        let v1Sample = #"""
        {
          "schemaVersion": 1,
          "leader": { "key": "space", "modifiers": ["option"] },
          "menu": [
            {
              "id": "B310EA4B-3164-4E5C-86B2-2E4811BD63CF",
              "kind": "group", "name": "常用网站", "enabled": true, "key": "w",
              "children": [
                {
                  "id": "5EB2C941-F63C-41D6-AF4D-102844073B72",
                  "kind": "website", "name": "Apple", "key": "a",
                  "value": "https://www.apple.com"
                }
              ]
            }
          ],
          "hotkeys": [
            {
              "id": "5C44653E-3D3C-47B4-93E7-1B109B490C03",
              "kind": "application", "name": "计算器",
              "value": "/System/Applications/Calculator.app",
              "shortcut": { "key": "c", "modifiers": ["option", "control"] }
            }
          ]
        }
        """#
        let v5Sample = #"""
        {
          "schemaVersion": 5,
          "leader": { "key": "space", "modifiers": ["option"] },
          "activeProfileID": "FFDBF6F3-07E6-49AF-A9EA-0F652A47464E",
          "profiles": [
            {
              "id": "FFDBF6F3-07E6-49AF-A9EA-0F652A47464E",
              "name": "日常",
              "menu": [],
              "hotkeys": [
                {
                  "id": "5EB2C941-F63C-41D6-AF4D-102844073B72",
                  "kind": "website",
                  "name": "搜索文档",
                  "value": "https://developer.apple.com/search/",
                  "query": "q={input}",
                  "browser": "safari",
                  "shortcut": { "key": "d", "modifiers": ["control", "option"] },
                  "scope": { "mode": "include", "bundleIDs": ["com.apple.dt.Xcode"] }
                }
              ]
            },
            {
              "id": "60CAFCCE-EFE7-4BF2-A226-AD0A46EDB152",
              "name": "演示",
              "menu": [],
              "hotkeys": []
            }
          ]
        }
        """#
        let samples = [v1Sample, v5Sample]
        let configs = try samples.map { try ConfigStore.decode(Data($0.utf8)) }
        for config in configs {
            XCTAssertEqual(config.schemaVersion, Config.currentVersion)
            XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        }
        XCTAssertEqual(configs.first?.profiles.count, 1)
        XCTAssertEqual(configs.last?.profiles.count, 2)
        XCTAssertEqual(configs.last?.hotkeys.first?.query, "q={input}")
    }

    func testMalformedAndFutureVersionsNeverMigrateOrOverwriteFutureData() throws {
        for text in [#"{"schemaVersion":1}"#, #"{"schemaVersion":99,"completelyDifferent":true}"#] {
            let data = Data(text.utf8)
            try withOriginal(data) { file in
                XCTAssertThrowsError(try ConfigStore.loadActive(from: file))
                if text.contains("99") {
                    XCTAssertThrowsError(try ConfigStore.save(.sample, to: file))
                }
                XCTAssertTrue(try backups(file).isEmpty)
                XCTAssertEqual(try Data(contentsOf: file), data)
            }
        }
    }

    func testInvalidLegacyTreeIsNeverPartiallyUpgraded() throws {
        var config = Config.sample
        config.schemaVersion = 1
        config.hotkeys[1].shortcut = config.hotkeys[0].shortcut
        let invalid = try JSONEncoder().encode(config)
        try withOriginal(invalid) { file in
            XCTAssertThrowsError(try ConfigStore.loadActive(from: file))
            XCTAssertEqual(try Data(contentsOf: file), invalid)
            XCTAssertTrue(try backups(file).isEmpty)
        }
    }

    func testRecognizedLegacyDecodeAndValidationFailuresAreReadOnly() throws {
        let file = Entry(name: "旧文档", kind: .file, value: "/tmp/example.lua", key: "l")
        XCTAssertNotNil(ConfigStore.targetIssue(for: file))
        for version in 1..<Config.currentVersion {
            let old = Config(schemaVersion: version, menu: [file])
            for original in [try JSONEncoder().encode(old), Data("{\"schemaVersion\":\(version)}".utf8)] {
                try withOriginal(original) { url in
                    XCTAssertThrowsError(try ConfigStore.load(from: url))
                    XCTAssertThrowsError(try ConfigStore.loadActive(from: url)) { error in
                        guard case ConfigReadError.migration = error else {
                            return XCTFail("旧版解码或校验失败未进入只读保护：\(error)")
                        }
                    }
                    XCTAssertEqual(try Data(contentsOf: url), original)
                    XCTAssertTrue(try backups(url).isEmpty)
                }
            }
        }
    }

    private func recovery(for url: URL) throws -> ConfigStore.Recovery {
        do { _ = try ConfigStore.loadActive(from: url) }
        catch let recovery as ConfigStore.Recovery { return recovery }
        throw CocoaError(.fileReadCorruptFile)
    }

    func testConcurrentRecoveriesOfDamagedAndOversizedFilesAllowExactlyOneWriter() throws {
        let oversized = Data(repeating: 32, count: ConfigStore.maximumBytes) + (try ConfigStore.encoded(.empty))
        for bytes in [Data("{".utf8), oversized] {
            try withOriginal(bytes) { file in
                let repairs = try [recovery(for: file), recovery(for: file)]
                let ready = DispatchGroup()
                ready.enter()
                ready.enter()
                let outcomes = OSAllocatedUnfairLock(initialState: (saved: [Config](), conflicts: [ConfigStore.SaveConflict]()))
                DispatchQueue.concurrentPerform(iterations: 2) { index in
                    var draft = Config.empty
                    draft.profiles[0].name = "并发恢复\(index)"
                    ready.leave()
                    guard ready.wait(timeout: .now() + 5) == .success else { return XCTFail("两个恢复写入者未同时就绪") }
                    do {
                        let saved = try repairs[index].save(draft)
                        outcomes.withLock { $0.saved.append(saved.config) }
                    } catch let conflict as ConfigStore.SaveConflict {
                        outcomes.withLock { $0.conflicts.append(conflict) }
                    } catch { XCTFail("并发恢复异常：\(error)") }
                }
                let (saved, conflicts) = outcomes.withLock { $0 }
                XCTAssertEqual(conflicts, [.changed])
                XCTAssertEqual(try saved.map(ConfigStore.encoded), [try Data(contentsOf: file)])
                XCTAssertEqual(try backups(file).map { try Data(contentsOf: $0) }, [bytes])
            }
        }
    }

    func testDamagedRecoveryRetryProtectsFutureVersionAndReusesOriginalBackup() throws {
        let bytes = Data("{".utf8)
        try withOriginal(bytes) { file in
            let repair = try recovery(for: file)
            XCTAssertThrowsError(try repair.save(.sample) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
            }
            let backup = try XCTUnwrap(backups(file).first)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(try Data(contentsOf: backup), bytes)

            let future = Data(#"{"schemaVersion":99}"#.utf8)
            try future.write(to: file, options: .atomic)
            XCTAssertThrowsError(try ConfigStore.loadActive(from: file)) { error in
                guard case ConfigReadError.future(99) = error else { return XCTFail("未来版本未受保护：\(error)") }
            }
            XCTAssertThrowsError(try repair.save(.sample)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
            }
            XCTAssertEqual(try Data(contentsOf: file), future)

            try bytes.write(to: file, options: .atomic)
            try repair.save(.sample)
            XCTAssertEqual(try ConfigStore.loadActive(from: file), .sample)
            XCTAssertEqual(try backups(file), [backup])
            XCTAssertEqual(try Data(contentsOf: backup), bytes)
        }
    }

    func testOversizedRecoveryValidatesFirstAndReusesExactBackupAfterWriteFailure() throws {
        let limit = ConfigStore.maximumBytes
        let bytes = Data(repeating: 32, count: limit) + (try ConfigStore.encoded(.empty))
        try withOriginal(bytes) { file in
            XCTAssertThrowsError(try ConfigStore.load(from: file))
            XCTAssertThrowsError(try ConfigStore.save(.sample, to: file))
            let repair = try recovery(for: file)
            var invalid = Config.sample
            invalid.menu[0].name = ""
            XCTAssertThrowsError(try repair.save(invalid))
            XCTAssertTrue(try backups(file).isEmpty)
            for _ in 0..<2 {
                XCTAssertThrowsError(try repair.save(.sample) { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
                XCTAssertEqual(try Data(contentsOf: file), bytes)
                XCTAssertEqual(try backups(file).count, 1)
            }
            try repair.save(.sample)
            XCTAssertEqual(try ConfigStore.loadActive(from: file), .sample)
            XCTAssertEqual(try backups(file).map { try Data(contentsOf: $0) }, [bytes])
            XCTAssertThrowsError(try repair.save(.empty))
        }
    }

    func testDamagedRecoveryRejectsChangedOriginalOrBackupAndSymlinks() throws {
        for bytes in [Data("{".utf8), Data(repeating: 0, count: ConfigStore.maximumBytes + 1)] {
            try withOriginal(bytes) { file in
                let repair = try recovery(for: file)
                let future = Data(#"{"schemaVersion":99}"#.utf8)
                try future.write(to: file, options: .atomic)
                XCTAssertThrowsError(try repair.save(.sample)) { error in
                    XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
                }
                XCTAssertTrue(try backups(file).isEmpty)
                XCTAssertEqual(try Data(contentsOf: file), future)
                try FileManager.default.removeItem(at: file)
                XCTAssertThrowsError(try repair.save(.sample)) { error in
                    XCTAssertEqual(error as? ConfigStore.SaveConflict, .missing)
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                try bytes.write(to: file)
                XCTAssertThrowsError(try repair.save(.sample) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }) { error in
                    XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
                }
                let backup = try XCTUnwrap(backups(file).first)
                try Data("changed".utf8).write(to: backup)
                XCTAssertThrowsError(try repair.save(.empty)) { error in
                    guard case ConfigReadError.unverified = error else { return XCTFail("应报告备份校验失败") }
                }
                try FileManager.default.removeItem(at: backup)
                try FileManager.default.createSymbolicLink(at: backup, withDestinationURL: file)
                XCTAssertThrowsError(try repair.save(.empty)) { error in
                    XCTAssertFalse(error is ConfigStore.SaveConflict)
                }
                XCTAssertEqual(try Data(contentsOf: file), bytes)
            }
        }
    }

    func testOversizedVersionCheckHandlesLateEscapedKeysAndIgnoresNestedFields() throws {
        let padding = String(repeating: "x", count: ConfigStore.maximumBytes + 65536)
        for version in [1, 3, 4, Config.currentVersion, 99] {
            let text = #"{"extra":[{"schemaVersion":99}],"text":"\#(padding)\"},\"schemaVersion\":4","schema\u0056ersion" : \#(version)}"#
            let bytes = Data(text.utf8)
            try withOriginal(bytes) { file in
                if version == Config.currentVersion {
                    try recovery(for: file).save(.empty)
                    XCTAssertEqual(try backups(file).map { try Data(contentsOf: $0) }, [bytes])
                    return
                }
                XCTAssertThrowsError(try ConfigStore.loadActive(from: file)) { error in
                    switch error {
                    case ConfigReadError.migration where version < Config.currentVersion: break
                    case ConfigReadError.future(99) where version == 99: break
                    default: XCTFail("超限配置未保护 v\(version)：\(error)")
                    }
                }
                XCTAssertTrue(try backups(file).isEmpty)
                XCTAssertEqual(try Data(contentsOf: file), bytes)
            }
        }
    }

    func testOversizedFutureHeaderAcrossReadBoundaryOrWithOtherEncodingStaysProtected() throws {
        let start = String(repeating: " ", count: ConfigStore.maximumBytes - 5)
        let text = start + #"{"schemaVersion":99,"changed":true}"#
        for encoding: String.Encoding in [.utf8, .utf16LittleEndian, .utf32] {
            let bytes = try XCTUnwrap(text.data(using: encoding))
            try withOriginal(bytes) { file in
                XCTAssertThrowsError(try ConfigStore.loadActive(from: file)) { error in
                    XCTAssertTrue(error is ConfigReadError)
                }
                XCTAssertThrowsError(try ConfigStore.save(.sample, to: file))
                XCTAssertTrue(try backups(file).isEmpty)
                XCTAssertEqual(try Data(contentsOf: file), bytes)
            }
        }
    }
}
