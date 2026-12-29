import CryptoKit
import Foundation

/// 版本比较只使用配置内容与文件修改时间。同步偏好、设备权限、登录状态均不写入文档。
public struct SyncRevision: Equatable, Comparable, Sendable {
    public let digest: String
    public let date: Date

    public init(digest: String, date: Date) {
        self.digest = digest
        self.date = date
    }

    public static func < (lhs: SyncRevision, rhs: SyncRevision) -> Bool {
        lhs.date == rhs.date ? lhs.digest < rhs.digest : lhs.date < rhs.date
    }

    /// 所有副本使用同一顺序。共同版本的时间再新，也不能淘汰实际修改。
    func preferred(over other: SyncRevision, common: String?) -> Bool {
        if digest != other.digest {
            if digest == common { return false }
            if other.digest == common { return true }
        }
        return self > other
    }
}

public enum SyncPlan: Equatable, Sendable {
    case unchanged
    case upload(conflict: Bool)
    case download(conflict: Bool)

    /// 比较上次一致的内容，先识别单边编辑。仅并发修改需要按时间裁决，时间相同时稳定决胜。
    public static func choose(local: SyncRevision, remote: SyncRevision?, common: String?, isSample: Bool) -> Self {
        guard let remote else { return .upload(conflict: false) }
        if local.digest == remote.digest { return .unchanged }
        if common == nil && isSample { return .download(conflict: false) }
        let conflict = local.digest != common && remote.digest != common
        return remote.preferred(over: local, common: common) ? .download(conflict: conflict) : .upload(conflict: conflict)
    }
}

public struct SyncFileVersion: Sendable {
    public let url: URL
    public let date: Date?

    public init(url: URL, date: Date? = nil) {
        self.url = url
        self.date = date
    }
}

public struct SyncResult: Sendable {
    public let common: String
    public let incoming: Config?
    public let conflicts: [URL]
    public let plan: SyncPlan
}

public enum SyncError: LocalizedError {
    case localChanged, remoteChanged, unsafeLocation

    public var errorDescription: String? {
        switch self {
        case .localChanged: tr("本机配置已变化，已跳过此次同步。")
        case .remoteChanged: tr("云端文件刚刚被修改，请重试同步。")
        case .unsafeLocation: tr("同步位置不安全，已保留本机配置。")
        }
    }
}

public enum ConfigSync {
    private struct Snapshot {
        let raw: Data
        let config: Config
        let canonical: Data
        let revision: SyncRevision

        init(_ version: SyncFileVersion) throws {
            // URL 会缓存资源值。原子替换后重新从文件系统读时间和类型，不能沿用上次同步的时间戳。
            let values = try FileManager.default.attributesOfItem(atPath: version.url.path)
            guard values[.type] as? FileAttributeType == .typeRegular else { throw SyncError.unsafeLocation }
            raw = try ConfigStore.read(version.url)
            config = try ConfigStore.decode(raw)
            canonical = try ConfigStore.encoded(config)
            let date = version.date ?? (values[.modificationDate] as? Date) ?? .distantPast
            revision = SyncRevision(digest: ConfigSync.digest(canonical), date: date)
        }

        // 保留全部字段复算旧摘要，新增字段仍会被识别为编辑。
        func matches(_ baseline: String?) throws -> Bool {
            guard let baseline else { return false }
            if revision.digest == baseline { return true }
            var legacy = config
            for version in [5, 4] {
                legacy.schemaVersion = version
                if try ConfigSync.digest(ConfigStore.canonicalData(legacy)) == baseline { return true }
            }
            return false
        }
    }

    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 由系统文件协调器包围云端读写。这里只返回候选，实际本机写入仍由 AppModel 统一提交。
    public static func reconcile(local: URL, expected: Config, remote: URL, common: String?,
                                 initial: String? = nil, versions: [SyncFileVersion] = []) throws -> SyncResult {
        guard local.isFileURL, remote.isFileURL,
              local.resolvingSymlinksInPath().standardizedFileURL != remote.resolvingSymlinksInPath().standardizedFileURL
        else { throw SyncError.unsafeLocation }
        // 共同版本可能仅存在于云端或系统冲突版本中。识别后统一用当前规范化摘要裁决。
        var baseline: String?
        func snapshot(_ version: SyncFileVersion) throws -> Snapshot {
            let copy = try Snapshot(version)
            if baseline == nil, try copy.matches(common) { baseline = copy.revision.digest }
            return copy
        }
        let disk = try snapshot(.init(url: local))
        guard disk.config == expected else { throw SyncError.localChanged }
        let isSample = try common == nil && disk.matches(initial)
        let manager = FileManager.default
        let head = try manager.fileExists(atPath: remote.path) ? snapshot(.init(url: remote)) : nil
        // 逐个处理系统冲突版本，避免同时保留许多 2 MiB 原件。
        let folder = local.deletingLastPathComponent().appendingPathComponent("Conflicts", isDirectory: true)
        var copies = [URL]()
        func preserve(_ raw: Data) throws {
            let name = "config-conflict-\(digest(raw)).json"
            let file = folder.appendingPathComponent(name)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            guard folder.resolvingSymlinksInPath().deletingLastPathComponent().path ==
                    local.resolvingSymlinksInPath().deletingLastPathComponent().path else { throw SyncError.unsafeLocation }
            if manager.fileExists(atPath: file.path) {
                guard try ConfigStore.read(file) == raw else { throw SyncError.unsafeLocation }
            } else {
                try raw.write(to: file, options: .withoutOverwriting)
            }
            if !copies.contains(file) { copies.append(file) }
        }
        var cloud = head
        var originals = [(url: URL, digest: String)]()
        for version in versions {
            try Task.checkCancellation()
            let alternative = try snapshot(version)
            originals.append((version.url, digest(alternative.raw)))
            // 首次同步也不能让同内容的示例凭较新的时间淘汰唯一的云端编辑。
            let cloudBase = isSample ? disk.revision.digest : baseline
            if let current = cloud, !alternative.revision.preferred(over: current.revision, common: cloudBase) { continue }
            cloud = alternative
        }
        let plan = SyncPlan.choose(local: disk.revision, remote: cloud?.revision, common: baseline, isSample: isSample)
        let winner: Snapshot
        let incoming: Config?
        switch plan {
        case .download(let conflict):
            guard let cloud else { throw SyncError.unsafeLocation }
            if conflict || !versions.isEmpty || disk.raw != disk.canonical { try preserve(disk.raw) }
            winner = cloud
            incoming = cloud.config
        case .upload, .unchanged:
            winner = disk
            incoming = nil
        }
        // 规范化摘要只用于裁决。逐字节检查解决冲突后仍会留下的文档，胜出的原件也可能含未知字段。
        let rewrite = head?.revision.digest != winner.revision.digest
        let retained = rewrite ? winner.canonical : head?.raw
        for original in originals {
            try Task.checkCancellation()
            let raw = try ConfigStore.read(original.url)
            guard digest(raw) == original.digest else { throw SyncError.remoteChanged }
            if raw != retained { try preserve(raw) }
        }
        if rewrite, let head, plan == .upload(conflict: true) || !versions.isEmpty || head.raw != head.canonical {
            try preserve(head.raw)
        }
        try Task.checkCancellation()
        guard try ConfigStore.read(local) == disk.raw else { throw SyncError.localChanged }
        if let head {
            guard try ConfigStore.read(remote) == head.raw else { throw SyncError.remoteChanged }
        } else if manager.fileExists(atPath: remote.path) {
            throw SyncError.remoteChanged
        }
        if rewrite {
            try manager.createDirectory(at: remote.deletingLastPathComponent(), withIntermediateDirectories: true)
            try winner.canonical.write(to: remote, options: .atomic)
            try manager.setAttributes([.modificationDate: winner.revision.date], ofItemAtPath: remote.path)
        }
        return SyncResult(common: winner.revision.digest, incoming: incoming, conflicts: copies, plan: plan)
    }
}
