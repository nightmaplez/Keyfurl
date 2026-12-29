import Foundation
import XCTest
@testable import KeyfurlCore

final class ConfigSyncTests: XCTestCase {
    private let first = Date(timeIntervalSince1970: 1_770_000_000)
    private var later: Date { first.addingTimeInterval(60) }

    private func withFiles(_ body: (URL, URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try body(folder.appendingPathComponent("config.json"), folder.appendingPathComponent("Documents/Keyfurl.json"))
    }

    private func save(_ config: Config, at date: Date, to url: URL) throws {
        try ConfigStore.save(config, to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func testVersionFiveBaselineSurvivesUpgradeWithoutHidingGroupShortcutEdit() throws {
        try withFiles { local, remote in
            var legacy = Config.sample
            legacy.schemaVersion = 5
            let data = try ConfigStore.canonicalData(legacy)
            try data.write(to: local)
            try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: local.path)
            let loaded = try ConfigStore.loadActive(from: local)
            var edited = loaded
            edited.menu[0].shortcut = .init(key: "d", modifiers: [.option])
            try save(edited, at: first, to: remote)
            let result = try ConfigSync.reconcile(local: local, expected: loaded, remote: remote, common: ConfigSync.digest(data))
            XCTAssertEqual(result.plan, .download(conflict: false))
            XCTAssertEqual(result.incoming, edited)
        }
    }

    func testClearingOnlyMenuKeyPreservesShortcutDuringSync() throws {
        try withFiles { local, remote in
            let original = Config(menu: [Entry(name: "分组", key: "g", shortcut: .init(key: "g", modifiers: [.option]))])
            try save(original, at: later, to: local)
            var edited = original
            edited.menu[0].key = nil
            try save(edited, at: first, to: remote)
            let common = ConfigSync.digest(try ConfigStore.encoded(original))
            let result = try ConfigSync.reconcile(local: local, expected: original, remote: remote, common: common)
            XCTAssertEqual(result.plan, .download(conflict: false))
            XCTAssertEqual(result.incoming, edited)
        }
    }

    func testVersionFourUpgradeKeepsEditTimeAndRecognizesBothOldBaselines() throws {
        for useInitial in [false, true] {
            try withFiles { local, remote in
                try versionFourJSON.write(to: local)
                try FileManager.default.setAttributes([.modificationDate: later, .posixPermissions: 0o600], ofItemAtPath: local.path)
                let loaded = try ConfigStore.loadActive(from: local)
                let attributes = try FileManager.default.attributesOfItem(atPath: local.path)
                XCTAssertEqual(attributes[.modificationDate] as? Date, later)
                XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
                XCTAssertNotEqual(ConfigSync.digest(try Data(contentsOf: local)), versionFourDigest)

                // 云端仍运行旧版，且其时钟落后于未编辑的本机。
                let edited = String(decoding: versionFourJSON, as: UTF8.self)
                    .replacingOccurrences(of: "👩🏽‍💻", with: "🪴")
                try FileManager.default.createDirectory(at: remote.deletingLastPathComponent(), withIntermediateDirectories: true)
                let cloud = Data(edited.utf8)
                try cloud.write(to: remote)
                try FileManager.default.setAttributes([.modificationDate: first], ofItemAtPath: remote.path)
                let result = try ConfigSync.reconcile(local: local, expected: loaded, remote: remote,
                    common: useInitial ? nil : versionFourDigest, initial: useInitial ? versionFourDigest : nil)
                XCTAssertEqual(result.plan, .download(conflict: false))
                XCTAssertEqual(result.incoming?.menu.first?.children.first?.emoji, "🪴")
                XCTAssertEqual(result.common, ConfigSync.digest(try ConfigStore.encoded(ConfigStore.decode(cloud))))
                XCTAssertTrue(result.conflicts.isEmpty)
                XCTAssertEqual(try Data(contentsOf: remote), cloud)
            }
        }
    }

    func testOldBaselineOnCloudOrSystemVersionDoesNotHideNewImageEdit() throws {
        for useVersion in [false, true] {
            try withFiles { local, remote in
                let base = try ConfigStore.decode(versionFourJSON)
                var changed = base
                changed.menu[0].children[0].customIcon = testIcon
                try save(useVersion ? base : changed, at: first, to: local)
                try save(useVersion ? changed : base, at: first, to: remote)
                let unchanged = useVersion ? local.appendingPathExtension("old") : remote
                try versionFourJSON.write(to: unchanged)
                try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: unchanged.path)
                let result = try ConfigSync.reconcile(local: local, expected: useVersion ? base : changed,
                    remote: remote, common: versionFourDigest, versions: useVersion ? [.init(url: unchanged)] : [])
                XCTAssertEqual(result.plan, useVersion ? .download(conflict: false) : .upload(conflict: false))
                XCTAssertEqual(try ConfigStore.load(from: remote), changed)
                XCTAssertEqual(result.common, ConfigSync.digest(try ConfigStore.encoded(changed)))
            }
        }
    }

    func testOnlySystemVersionMatchesOldBaselineAndMustNotWinByTime() throws {
        try withFiles { local, remote in
            var device = try ConfigStore.decode(versionFourJSON)
            var cloud = device
            device.profiles[0].name = "本机编辑"
            cloud.profiles[0].name = "云端编辑"
            try save(device, at: first, to: local)
            try save(cloud, at: later, to: remote)
            let version = local.appendingPathExtension("old")
            try versionFourJSON.write(to: version)
            // 只有时间最新的系统版本是旧共同版本。两个真实编辑中应由较新的云端胜出。
            let result = try ConfigSync.reconcile(local: local, expected: device, remote: remote,
                common: versionFourDigest, versions: [.init(url: version, date: later.addingTimeInterval(60))])
            XCTAssertEqual(result.plan, .download(conflict: true))
            XCTAssertEqual(result.incoming, cloud)
            XCTAssertEqual(result.common, ConfigSync.digest(try ConfigStore.encoded(cloud)))
            XCTAssertEqual(try ConfigStore.load(from: remote), cloud)
            XCTAssertEqual(Set(try result.conflicts.map { try Data(contentsOf: $0) }),
                           [versionFourJSON, try ConfigStore.encoded(device)])
        }
    }

    func testInitialVersionFourSampleDoesNotOutrankOlderEditedSystemVersion() throws {
        try withFiles { local, remote in
            try versionFourJSON.write(to: local)
            let sample = try ConfigStore.loadActive(from: local)
            try save(sample, at: later, to: remote)
            let edited = local.appendingPathExtension("edited")
            try save(.empty, at: first, to: edited)
            let result = try ConfigSync.reconcile(local: local, expected: sample, remote: remote,
                common: nil, initial: versionFourDigest, versions: [.init(url: edited)])
            XCTAssertEqual(result.plan, .download(conflict: false))
            XCTAssertEqual(result.incoming, .empty)
            XCTAssertEqual(try ConfigStore.load(from: remote), .empty)
        }
    }

    func testSingleSidedChangesWinIrrespectiveOfClockSkew() throws {
        let a = SyncRevision(digest: "a", date: later)
        let b = SyncRevision(digest: "b", date: first)
        XCTAssertEqual(SyncPlan.choose(local: a, remote: b, common: "a", isSample: false), .download(conflict: false))
        XCTAssertEqual(SyncPlan.choose(local: b, remote: a, common: "a", isSample: false), .upload(conflict: false))
        XCTAssertEqual(SyncPlan.choose(local: a, remote: nil, common: "b", isSample: false), .upload(conflict: false))
        XCTAssertEqual(SyncPlan.choose(local: a, remote: a, common: nil, isSample: false), .unchanged)
        XCTAssertEqual(SyncPlan.choose(local: a, remote: b, common: nil, isSample: true), .download(conflict: false))
    }

    func testSimultaneousEditsChooseNewerThenStableIdentifier() throws {
        let a = SyncRevision(digest: "a", date: later)
        for date in [first, later] {
            let b = SyncRevision(digest: "b", date: date)
            XCTAssertEqual(SyncPlan.choose(local: a, remote: b, common: "old", isSample: false),
                           date == first ? .upload(conflict: true) : .download(conflict: true))
            XCTAssertEqual(SyncPlan.choose(local: b, remote: a, common: nil, isSample: false),
                           date == first ? .download(conflict: true) : .upload(conflict: true))
        }
    }

    func testFirstUploadAndOfflineEditsConvergeWithoutRewritingIdenticalData() throws {
        try withFiles { local, remote in
            var config = Config.sample
            try save(config, at: first, to: local)
            let initial = try ConfigSync.reconcile(local: local, expected: config, remote: remote, common: nil)
            XCTAssertEqual(initial.plan, .upload(conflict: false))
            XCTAssertEqual(try Data(contentsOf: remote), try ConfigStore.encoded(config))
            try config.createProfile(name: "离线")
            try save(config, at: later, to: local)
            let changed = try ConfigSync.reconcile(local: local, expected: config, remote: remote, common: initial.common)
            XCTAssertTrue(changed.conflicts.isEmpty)
            XCTAssertEqual(try ConfigStore.load(from: remote), config)
            XCTAssertNotEqual(initial.common, changed.common)
            let stable = try ConfigSync.reconcile(local: local, expected: config, remote: remote, common: changed.common)
            XCTAssertEqual(stable.plan, .unchanged)
            XCTAssertNil(stable.incoming)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: remote.path)[.modificationDate] as? Date, later)
        }
    }

    func testBothConflictDirectionsPreserveExactLosingBytesBeforeCommit() throws {
        for localWins in [false, true] {
            try withFiles { local, remote in
                var cloud = Config.sample
                cloud.menu.reverse()
                try save(.sample, at: localWins ? later : first, to: local)
                try save(cloud, at: localWins ? first : later, to: remote)
                let before = try Data(contentsOf: localWins ? remote : local)
                let result = try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: "old")
                XCTAssertEqual(result.conflicts.count, 1)
                XCTAssertEqual(try Data(contentsOf: result.conflicts[0]), before)
                XCTAssertEqual(result.incoming, localWins ? nil : cloud)
                XCTAssertEqual(try ConfigStore.load(from: local), .sample)
                XCTAssertEqual(try ConfigStore.load(from: remote), localWins ? .sample : cloud)
                if let incoming = result.incoming { try ConfigStore.save(incoming, to: local) }
                let stable = try ConfigSync.reconcile(local: local, expected: localWins ? .sample : cloud,
                                                      remote: remote, common: result.common)
                XCTAssertEqual(stable.plan, .unchanged)
            }
        }
    }

    func testSystemFileVersionsKeepEveryDistinctLoser() throws {
        try withFiles { local, remote in
            try save(.sample, at: first, to: local)
            try save(.sample, at: first, to: remote)
            var middle = Config.sample
            middle.hotkeys.reverse()
            var newest = Config.sample
            newest.menu.reverse()
            let a = local.deletingLastPathComponent().appendingPathComponent("a.json")
            let b = local.deletingLastPathComponent().appendingPathComponent("b.json")
            try save(middle, at: later, to: a)
            try save(newest, at: later.addingTimeInterval(30), to: b)
            let base = ConfigSync.digest(try ConfigStore.encoded(.sample))
            let result = try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: base,
                                                  versions: [.init(url: b), .init(url: a)])
            XCTAssertEqual(result.incoming, newest)
            XCTAssertEqual(try ConfigStore.load(from: remote), newest)
            let copies = try result.conflicts.map { try ConfigStore.load(from: $0) }
            XCTAssertTrue(copies.contains(.sample))
            XCTAssertTrue(copies.contains(middle))
            XCTAssertFalse(copies.contains(newest))
        }
    }

    func testOlderSystemEditBeatsUnchangedHeadAndLocalRegardlessOfOrder() throws {
        for reversed in [false, true] {
            try withFiles { local, remote in
                try save(.sample, at: later, to: local)
                try save(.sample, at: later, to: remote)
                let base = try Data(contentsOf: local)
                let alternative = local.appendingPathExtension("edit")
                let duplicate = local.appendingPathExtension("base")
                try save(.empty, at: first, to: alternative)
                try base.write(to: duplicate)
                var versions = [SyncFileVersion(url: alternative), .init(url: duplicate, date: later)]
                if reversed { versions.reverse() }
                let result = try ConfigSync.reconcile(local: local, expected: .sample, remote: remote,
                                                      common: ConfigSync.digest(base), versions: versions)
                XCTAssertEqual(result.plan, .download(conflict: false))
                XCTAssertEqual(result.incoming, Config.empty)
                XCTAssertEqual(result.common, ConfigSync.digest(try ConfigStore.encoded(.empty)))
                XCTAssertEqual(try ConfigStore.load(from: remote), .empty)
                XCTAssertEqual(try Data(contentsOf: local), base)
                XCTAssertEqual(try result.conflicts.map { try Data(contentsOf: $0) }, [base])
            }
        }
    }

    func testOnlyChangedCandidatesCompeteByTimeAcrossLocalHeadAndVersions() throws {
        try withFiles { local, remote in
            let alternative = local.appendingPathExtension("edit")
            try save(.empty, at: later, to: local)
            try save(.sample, at: later.addingTimeInterval(120), to: remote)
            var edited = Config.sample
            edited.menu.reverse()
            try save(edited, at: first, to: alternative)
            let base = try Data(contentsOf: remote)
            let loser = try Data(contentsOf: alternative)
            let result = try ConfigSync.reconcile(local: local, expected: .empty, remote: remote,
                                                  common: ConfigSync.digest(base), versions: [.init(url: alternative)])
            XCTAssertEqual(result.plan, .upload(conflict: true))
            XCTAssertEqual(try ConfigStore.load(from: remote), .empty)
            XCTAssertEqual(Set(try result.conflicts.map { try Data(contentsOf: $0) }), [base, loser])
        }
    }

    func testNewerCommonVersionCannotSupplantAnEditedHead() throws {
        try withFiles { local, remote in
            try save(.empty, at: later, to: local)
            try save(.sample, at: first, to: remote)
            let base = try Data(contentsOf: local)
            let head = try Data(contentsOf: remote)
            let version = local.appendingPathExtension("same")
            try base.write(to: version)
            let result = try ConfigSync.reconcile(local: local, expected: .empty, remote: remote,
                                                  common: ConfigSync.digest(base), versions: [.init(url: version, date: later)])
            XCTAssertEqual(result.plan, .download(conflict: false))
            XCTAssertEqual(result.incoming, .sample)
            XCTAssertEqual(try Data(contentsOf: remote), head)
            XCTAssertEqual(try result.conflicts.map { try Data(contentsOf: $0) }, [base])
        }
    }

    func testUnchangedHeadDoesNotPermitResolutionWithoutRawBackup() throws {
        try withFiles { local, remote in
            try save(.sample, at: first, to: local)
            try save(.sample, at: later, to: remote)
            let base = try Data(contentsOf: remote)
            let version = local.appendingPathExtension("same")
            try (base + Data([0x0A])).write(to: version)
            let blocked = local.deletingLastPathComponent().appendingPathComponent("Conflicts")
            try Data().write(to: blocked)
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: remote,
                                                          common: ConfigSync.digest(base), versions: [.init(url: version)]))
            XCTAssertEqual(try Data(contentsOf: remote), base)
            XCTAssertEqual(try Data(contentsOf: local), base)
        }
    }

    func testSameContentSystemVersionsPreserveDistinctRawBytesEvenWhenUnchanged() throws {
        try withFiles { local, remote in
            try save(.empty, at: first, to: local)
            try save(.empty, at: first, to: remote)
            let base = try Data(contentsOf: remote)
            let extra = Data(#"{"unknown":true,"#.utf8) + base.dropFirst()
            let compact = try JSONEncoder().encode(Config.empty)
            let a = local.appendingPathExtension("extra")
            let b = local.appendingPathExtension("compact")
            try extra.write(to: a)
            try compact.write(to: b)
            let versions = [SyncFileVersion(url: a, date: first), .init(url: b, date: later), .init(url: a, date: later)]
            for _ in 0..<2 {
                let result = try ConfigSync.reconcile(local: local, expected: .empty, remote: remote,
                                                      common: ConfigSync.digest(base), versions: versions)
                XCTAssertEqual(result.plan, .unchanged)
                XCTAssertEqual(result.conflicts.count, 2)
                XCTAssertEqual(Set(try result.conflicts.map { try Data(contentsOf: $0) }), [extra, compact])
                XCTAssertEqual(try Data(contentsOf: remote), base)
            }
        }
    }

    func testNoncanonicalWinningVersionRequiresBackupBeforeRewritingHead() throws {
        try withFiles { local, remote in
            try save(.sample, at: first, to: local)
            try save(.sample, at: first, to: remote)
            let base = try Data(contentsOf: remote)
            let alternate = local.appendingPathExtension("alternate")
            let raw = try JSONEncoder().encode(Config.empty)
            try raw.write(to: alternate)
            let folder = local.deletingLastPathComponent().appendingPathComponent("Conflicts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let collision = folder.appendingPathComponent("config-conflict-\(ConfigSync.digest(raw)).json")
            try Data().write(to: collision)
            func reconcile() throws -> SyncResult {
                try ConfigSync.reconcile(local: local, expected: .sample, remote: remote,
                                         common: ConfigSync.digest(base), versions: [.init(url: alternate, date: later)])
            }
            XCTAssertThrowsError(try reconcile())
            XCTAssertEqual(try Data(contentsOf: remote), base)
            try FileManager.default.removeItem(at: collision)
            let result = try reconcile()
            XCTAssertEqual(try Data(contentsOf: remote), try ConfigStore.encoded(.empty))
            XCTAssertEqual(Set(try result.conflicts.map { try Data(contentsOf: $0) }), [base, raw])
        }
    }

    func testUnreadableFutureOrMalformedCloudNeverChangesEitherCopy() throws {
        try withFiles { local, remote in
            try ConfigStore.save(.sample, to: local)
            try ConfigStore.save(.empty, to: remote)
            for content in [Data("{".utf8), Data(#"{"schemaVersion":99}"#.utf8), Data(repeating: 0, count: 2_097_153)] {
                try content.write(to: remote, options: .atomic)
                XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: nil))
                XCTAssertEqual(try ConfigStore.load(from: local), .sample)
                XCTAssertEqual(try Data(contentsOf: remote), content)
            }
        }
    }

    func testLocalRaceConflictingBackupFailureAndSymlinkAreFailClosed() throws {
        try withFiles { local, remote in
            try save(.sample, at: later, to: local)
            try save(.empty, at: first, to: remote)
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .empty, remote: remote, common: nil))
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: local, common: nil))
            let blocked = local.deletingLastPathComponent().appendingPathComponent("Conflicts")
            try Data().write(to: blocked)
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: "old"))
            XCTAssertEqual(try ConfigStore.load(from: remote), .empty)
            let alias = remote.deletingLastPathComponent().appendingPathComponent("link.json")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: remote)
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: alias, common: nil))
            XCTAssertEqual(try ConfigStore.load(from: local), .sample)
        }
    }

    func testRetriedConflictDoesNotDuplicateBackupsAndNeverHidesDamagedVersions() throws {
        try withFiles { local, remote in
            try save(.sample, at: first, to: local)
            try save(.empty, at: later, to: remote)
            let one = try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: "old")
            let two = try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: "old")
            XCTAssertEqual(one.conflicts, two.conflicts)
            let folder = try XCTUnwrap(one.conflicts.first?.deletingLastPathComponent())
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
            let future = local.deletingLastPathComponent().appendingPathComponent("unresolved.json")
            let bytes = Data(#"{"schemaVersion":99}"#.utf8)
            try bytes.write(to: future)
            XCTAssertThrowsError(try ConfigSync.reconcile(local: local, expected: .sample, remote: remote, common: "old",
                                                          versions: [.init(url: future)]))
            XCTAssertEqual(try Data(contentsOf: future), bytes)
            XCTAssertEqual(try ConfigStore.load(from: local), .sample)
            XCTAssertEqual(try ConfigStore.load(from: remote), .empty)
        }
    }
}
