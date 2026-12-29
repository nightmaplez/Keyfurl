import Foundation
import os
import XCTest
import KeyfurlCore

final class SavePresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let beforeWrite: @Sendable () -> Void
    private(set) var writes = 0
    private(set) var deletions = 0

    init(_ file: URL, beforeWrite: @escaping @Sendable () -> Void = {}) {
        presentedItemURL = file
        self.beforeWrite = beforeWrite
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        writes += 1
        beforeWrite()
        writer(nil)
    }

    func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable (Error?) -> Void) {
        deletions += 1
        completionHandler(nil)
    }
}

final class ConfigStoreTests: XCTestCase {
    private func withFile(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("config.json"))
    }

    func testRoundTripPreservesOrderAndProducesStableJSON() throws {
        try withFile { file in
            var config = Config.sample
            config.menu[0].enabled = false
            config.menu[0].name = "👨‍👩‍👦 家人"
            config.menu[1].emoji = "🏳️‍🌈"
            config.menu[1].customIcon = testIcon
            config.hotkeys.reverse()
            try ConfigStore.save(config, to: file)
            let first = try Data(contentsOf: file)
            let loaded = try ConfigStore.load(from: file)
            XCTAssertEqual(loaded, config)
            let text = String(decoding: first, as: UTF8.self)
            XCTAssertTrue(text.contains("\"schemaVersion\" : \(Config.currentVersion)"))
            XCTAssertTrue(text.contains("https://"))
            XCTAssertTrue(text.hasSuffix("\n"))
            try ConfigStore.save(loaded, to: file)
            XCTAssertEqual(try Data(contentsOf: file), first)
        }
    }

    func testVersionOneDefaultsAndUnknownOptionalMetadata() throws {
        try withFile { file in
            let old = """
            {
              "schemaVersion": 1,
              "leader": {"key":"space","modifiers":["option"]},
              "menu": [
                {"id":"3BCF8C4C-D12E-4AEC-95F3-41CF6F24C62A","kind":"group","name":"阅读","key":"r"}
              ],
              "hotkeys": [],
              "metadata": {"source": "v1"}
            }
            """
            try Data(old.utf8).write(to: file)
            let loaded = try ConfigStore.load(from: file)
            let entry = try XCTUnwrap(loaded.menu.first)
            XCTAssertTrue(entry.enabled)
            XCTAssertEqual(entry.value, "")
            XCTAssertTrue(entry.children.isEmpty)
            XCTAssertNil(entry.emoji)
            XCTAssertNil(entry.customIcon)
            XCTAssertEqual(loaded.leader.modifiers, [.option])
        }
    }

    func testInvalidOrUnsupportedImportLeavesFileUntouched() throws {
        try withFile { file in
            for raw in [
                "", "{", "[]", "{}", #"{"schemaVersion":1}"#, #"{"schemaVersion":0}"#,
                #"{"schemaVersion":2,"profiles":[]}"#,
                #"{"schemaVersion":1,"leader":{"key":"s","modifiers":["alt"]},"menu":[],"hotkeys":[]}"#,
                #"{"schemaVersion":1,"leader":{"key":"s","modifiers":["option","option"]},"menu":[],"hotkeys":[]}"#,
                #"{"schemaVersion":1,"leader":{"key":"s","modifiers":["option"]},"menu":[{}],"hotkeys":[]}"#
            ] {
                let bytes = Data(raw.utf8)
                try bytes.write(to: file)
                XCTAssertThrowsError(try ConfigStore.load(from: file), raw)
                XCTAssertEqual(try Data(contentsOf: file), bytes)
            }
            try Data(repeating: 32, count: 2 * 1024 * 1024 + 1).write(to: file)
            XCTAssertThrowsError(try ConfigStore.load(from: file)) { error in
                XCTAssertTrue(error.localizedDescription.contains("2 MB"))
            }
        }
    }

    func testFailedSaveKeepsLastValidConfiguration() throws {
        try withFile { file in
            let nested = file.appendingPathComponent("config.json")
            try ConfigStore.save(.sample, to: nested)
            var rejected = Config.sample
            rejected.schemaVersion += 1
            XCTAssertThrowsError(try ConfigStore.save(rejected, to: nested))
            XCTAssertEqual(try ConfigStore.load(from: nested), .sample)
        }
    }

    func testExternalRewriteWithSameSizeAndDateRejectsDraftUntilOriginalReturns() throws {
        try withFile { file in
            let original = try ConfigStore.encoded(.empty)
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            try original.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            let active = try ConfigStore.openActive(from: file)
            var draft = active.config
            draft.menu = [Entry(name: "草稿", key: "a")]

            var external = Config.empty
            external.profiles[0].name = "工作"
            let changed = try ConfigStore.encoded(external)
            XCTAssertEqual(changed.count, original.count)
            try changed.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            for _ in 0..<2 {
                XCTAssertThrowsError(try active.saving(draft)) { error in
                    XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
                }
                XCTAssertEqual(try Data(contentsOf: file), changed)
                XCTAssertEqual(active.config, .empty)
            }
            try original.write(to: file, options: .atomic)
            let saved = try active.saving(draft)
            XCTAssertEqual(saved.config.menu.first?.name, "草稿")
            XCTAssertEqual(try ConfigStore.load(from: file), draft)
        }
    }

    func testDeletedOriginalIsNeverRecreatedByOrdinarySave() throws {
        try withFile { file in
            let active = try ConfigStore.ActiveFile(newAt: file, config: .sample).saving(.sample)
            var draft = active.config
            draft.menu[0].name = "待保存的分组"
            try FileManager.default.removeItem(at: file)
            XCTAssertThrowsError(try active.saving(draft)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .missing)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(active.config, .sample)
            try ConfigStore.save(active.config, to: file)
            XCTAssertEqual(try active.saving(draft).config.menu[0].name, "待保存的分组")
        }
    }

    func testRawBaselineIgnoresTimestampButDetectsUnknownFieldsAndWhitespace() throws {
        try withFile { file in
            let compact = try JSONEncoder().encode(Config.empty)
            try compact.write(to: file)
            let active = try ConfigStore.openActive(from: file)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: compact) as? [String: Any])
            json["extra"] = 42
            for raw in [compact + Data(" ".utf8), try JSONSerialization.data(withJSONObject: json)] {
                try raw.write(to: file)
                XCTAssertEqual(try ConfigStore.load(from: file), active.config)
                XCTAssertThrowsError(try active.saving(.sample)) { error in
                    XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
                }
                XCTAssertEqual(try Data(contentsOf: file), raw)
            }
            try compact.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: file.path)
            XCTAssertEqual(try active.saving(.sample).config, .sample)
        }
    }

    func testConsecutiveSavesAdvanceOnlyAfterSuccessAndRejectStaleEditors() throws {
        try withFile { file in
            try ConfigStore.save(.sample, to: file)
            let first = try ConfigStore.openActive(from: file)
            let second = try first.saving(.empty)
            XCTAssertEqual(try Data(contentsOf: file), try ConfigStore.encoded(second.config))
            XCTAssertThrowsError(try first.saving(.sample)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
            }
            var invalid = Config.sample
            invalid.menu[0].name = ""
            XCTAssertThrowsError(try second.saving(invalid))
            XCTAssertEqual(try ConfigStore.load(from: file), .empty)
            let third = try second.saving(.sample)
            XCTAssertEqual(try ConfigStore.load(from: file), .sample)
            XCTAssertEqual(try third.saving(.empty).config, .empty)
            XCTAssertEqual(try ConfigStore.load(from: file), .empty)
        }
    }

    func testConcurrentSavesFromSameBaselineAllowExactlyOneWriter() throws {
        try withFile { file in
            try ConfigStore.save(.empty, to: file)
            let active = try ConfigStore.openActive(from: file)
            let ready = DispatchGroup()
            ready.enter()
            ready.enter()
            let outcomes = OSAllocatedUnfairLock(initialState: (saved: [Config](), conflicts: [ConfigStore.SaveConflict]()))
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                var draft = active.config
                draft.profiles[0].name = "并发编辑\(index)"
                ready.leave()
                guard ready.wait(timeout: .now() + 5) == .success else { return XCTFail("两个写入者未同时就绪") }
                do {
                    let saved = try active.saving(draft)
                    outcomes.withLock { $0.saved.append(saved.config) }
                } catch let conflict as ConfigStore.SaveConflict {
                    outcomes.withLock { $0.conflicts.append(conflict) }
                } catch { XCTFail("并发保存异常：\(error)") }
            }
            let (saved, conflicts) = outcomes.withLock { $0 }
            XCTAssertEqual(saved, [try ConfigStore.load(from: file)])
            XCTAssertEqual(conflicts, [.changed])
        }
    }

    func testCoordinatedSaveAndRejectedRetryNeverAnnounceDeletion() throws {
        try withFile { file in
            try ConfigStore.save(.empty, to: file)
            let active = try ConfigStore.openActive(from: file)
            let presenter = SavePresenter(file)
            NSFileCoordinator.addFilePresenter(presenter)
            defer { NSFileCoordinator.removeFilePresenter(presenter) }
            _ = try active.saving(.sample)
            XCTAssertThrowsError(try active.saving(.empty)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
            }
            presenter.presentedItemOperationQueue.waitUntilAllOperationsAreFinished()
            XCTAssertEqual(presenter.writes, 2)
            XCTAssertEqual(presenter.deletions, 0)
            XCTAssertEqual(try ConfigStore.load(from: file), .sample)
        }
    }

    func testFirstCreationCannotOverwriteFileThatAppearedDuringStartup() throws {
        try withFile { file in
            let new = ConfigStore.ActiveFile(newAt: file, config: .sample)
            try ConfigStore.save(.empty, to: file)
            XCTAssertThrowsError(try new.saving(.sample)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .changed)
            }
            XCTAssertEqual(try ConfigStore.load(from: file), .empty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
                           [file.lastPathComponent])
        }
    }

    func testSaveRefusesUnreadableReplacementsAndNeverFollowsSymlink() throws {
        try withFile { file in
            try ConfigStore.save(.empty, to: file)
            let active = try ConfigStore.openActive(from: file)
            for raw in [Data("{".utf8), Data(#"{"schemaVersion":99}"#.utf8), Data(repeating: 0, count: 2 * 1024 * 1024 + 1)] {
                try raw.write(to: file)
                XCTAssertThrowsError(try active.saving(.sample))
                XCTAssertEqual(try Data(contentsOf: file), raw)
            }
            let other = file.appendingPathExtension("other")
            try ConfigStore.save(.empty, to: other)
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
            XCTAssertThrowsError(try active.saving(.sample)) { error in
                XCTAssertEqual(error as? ConfigStore.SaveConflict, .unreadable)
            }
            XCTAssertEqual(try ConfigStore.load(from: other), .empty)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), other.path)
        }
    }

    func testUpgradeAndRecoveryUseWrittenBytesForNextSave() throws {
        try withFile { file in
            var old = Config.empty
            old.schemaVersion = 3
            try JSONEncoder().encode(old).write(to: file)
            let upgraded = try ConfigStore.openActive(from: file)
            XCTAssertEqual(try upgraded.saving(.sample).config, .sample)

            let broken = Data("{".utf8)
            try broken.write(to: file)
            do {
                _ = try ConfigStore.openActive(from: file)
                XCTFail("未进入损坏配置恢复")
            } catch let recovery as ConfigStore.Recovery {
                let repaired = try recovery.save(.empty)
                let saved = try repaired.saving(.sample)
                try broken.write(to: file)
                XCTAssertThrowsError(try saved.saving(.empty))
                XCTAssertEqual(try Data(contentsOf: file), broken)
            }
        }
    }

    func testDepthAndCountLimitsApplyToProgrammaticAndImportedConfigs() throws {
        try withFile { file in
            var group = Entry(name: "分组", key: "a")
            for _ in 1..<ConfigStore.maximumDepth {
                group = Entry(name: "分组", key: "a", children: [group])
            }
            let deepest = Config(menu: [group])
            try ConfigStore.save(deepest, to: file)
            XCTAssertEqual(try ConfigStore.load(from: file), deepest)
            let deeper = Config(menu: [Entry(name: "外层", key: "a", children: [group])])
            XCTAssertThrowsError(try ConfigStore.validate(deeper))
            try JSONEncoder().encode(deeper).write(to: file)
            XCTAssertThrowsError(try ConfigStore.load(from: file))
            let large = Config(menu: Array(repeating: group, count: ConfigStore.maximumEntries + 1))
            XCTAssertThrowsError(try ConfigStore.validate(large))
        }
    }

    func testRejectsStructuralErrorsAcrossBranches() throws {
        let shortcut = Shortcut(key: "x", modifiers: [.option])
        let site = Entry(name: "站点", kind: .website, value: "example.org", key: "s")
        let group = Entry(name: "分组", key: "g", children: [site])
        let direct = Entry(name: "文档", kind: .file, value: "/tmp/文件.pdf", shortcut: shortcut)
        XCTAssertNoThrow(try ConfigStore.validate(.empty))
        XCTAssertNoThrow(try ConfigStore.validate(Config(menu: [group], hotkeys: [direct])))
        for config in [
            Config(menu: [site, group]), // 跨层级重复 ID
            Config(menu: [Entry(name: "  ", key: "a")]),
            Config(menu: [Entry(name: "\u{00}", key: "a")]),
            Config(menu: [Entry(name: "多\n行", key: "a")]),
            Config(menu: [Entry(name: "分组", emoji: "\u{00}", key: "a")]),
            Config(menu: [Entry(name: "分组", emoji: "🍏🍎", key: "a")]),
            Config(menu: [Entry(name: "分组", value: "/tmp", key: "a")]),
            Config(menu: [Entry(name: "站点", kind: .website, value: "example.org", key: "a", children: [site])]),
            Config(menu: [Entry(name: "网站", kind: .website, value: "example.com", key: "a", shortcut: shortcut)]),
            Config(menu: [direct]),
            Config(hotkeys: [site]),
            Config(hotkeys: [Entry(name: "分组", shortcut: shortcut)]),
            Config(hotkeys: [Entry(name: "文件夹", kind: .file, value: "/tmp", key: "a", shortcut: shortcut)])
        ] {
            XCTAssertThrowsError(try ConfigStore.validate(config))
        }
    }

    func testConflictsAreRejectedWhenImportingEvenIfRecorderWasBypassed() throws {
        try withFile { file in
            var global = Config.sample
            global.leader = try XCTUnwrap(global.hotkeys.first?.shortcut)
            var menu = Config.sample
            menu.menu[1].key = menu.menu[0].key
            var duplicate = Config.sample
            duplicate.hotkeys[0].shortcut = duplicate.hotkeys[1].shortcut
            try JSONEncoder().encode(duplicate).write(to: file)
            XCTAssertEqual(try ConfigStore.load(from: file), duplicate)
            let invalid = Config(leader: Shortcut(key: "q", modifiers: []))
            for config in [global, menu, invalid] {
                try JSONEncoder().encode(config).write(to: file)
                XCTAssertThrowsError(try ConfigStore.load(from: file))
            }
        }
    }

    func testCommonShortcutWarningsDoNotPreventSavingOrReloading() throws {
        try withFile { file in
            var config = Config(leader: .init(key: "4", modifiers: [.shift, .command]))
            let app = Entry(name: "浏览器", kind: .application, value: "/Applications/Safari.app",
                            shortcut: .init(key: "3", modifiers: [.command, .shift]))
            try config.upsert(app, parent: nil, global: true)
            try ConfigStore.save(config, to: file)
            XCTAssertEqual(try ConfigStore.load(from: file), config)
            XCTAssertEqual(try ConfigStore.openActive(from: file).config, config)
        }
    }

    func testTargetValidationDoesNotDependOnFilesystemAvailability() throws {
        for path in ["/tmp/未挂载目录/项目.pdf", "/Users/Shared/a b", "/tmp/"] {
            XCTAssertNil(ConfigStore.targetIssue(for: Entry(kind: .file, value: path)))
        }
        for path in ["", "~/file", "relative", "//host/path", "file:///tmp/a", "/bad\0name",
                     "/tmp/evil.COMMAND", "/tmp/code.sh", "/tmp/evil.app/", "/tmp/x.webloc",
                     "/tmp/X.scptd", "/tmp/a.terminal", "/tmp/a.pkg", "/tmp/a.workflow"] {
            XCTAssertNotNil(ConfigStore.targetIssue(for: Entry(kind: .file, value: path)), path)
        }
        XCTAssertNil(ConfigStore.targetIssue(for: Entry(kind: .application, value: "/missing/X.app")))
        for path in ["X.app", "/tmp/X", "/tmp/Terminal.app"] {
            XCTAssertNotNil(ConfigStore.targetIssue(for: Entry(kind: .application, value: path)))
        }
        let invalid = Entry(name: "网址", kind: .website, value: "file:///tmp", key: "a")
        XCTAssertThrowsError(try ConfigStore.validate(Config(menu: [invalid])))
    }
}
