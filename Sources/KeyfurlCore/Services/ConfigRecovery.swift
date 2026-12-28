import CryptoKit
import Foundation

extension ConfigStore {
    /// 仅由活动配置读取失败产生。一次恢复绑定一个原件和一个备份名，写入失败后可安全重试。
    public struct Recovery: LocalizedError {
        private let location: URL
        private let backup: URL
        private let originalDigest: SHA256.Digest
        public let errorDescription: String?

        private init(at url: URL, digest: SHA256.Digest, reason: String) {
            location = url
            backup = url.deletingLastPathComponent().appendingPathComponent("config-\(UUID()).bak")
            originalDigest = digest
            errorDescription = reason
        }

        init(at url: URL, original: Data, reason: String) {
            self.init(at: url, digest: SHA256.hash(data: original), reason: reason)
        }

        init(at url: URL, prefix: Data, remainder: FileHandle) throws {
            // JSONDecoder 也能读取 UTF-16/32。超限时只扫描 UTF-8，遇到其他编码的字节序标记或前导空字节就保护原件。
            let start = prefix.prefix(4)
            if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF])
                || (start.contains(0) && start.contains(where: { $0 != 0 })) {
                throw ConfigReadError.unverified(tr("无法核实超限文件的字符编码。"))
            }
            var header = OversizedHeader()
            var hash = SHA256()
            var block = prefix
            while !block.isEmpty {
                try header.inspect(block)
                hash.update(data: block)
                block = try remainder.read(upToCount: 64 * 1024) ?? Data()
            }
            self.init(at: url, digest: hash.finalize(), reason: tr("配置超过 2 MiB，请减少条目后再试。"))
        }

        @discardableResult
        public func save(_ config: Config) throws -> ActiveFile {
            try save(config, write: { try $0.write(to: $1, options: .atomic) })
        }

        func save(_ config: Config, write: (Data, URL) throws -> Void) throws -> ActiveFile {
            let data = try ConfigStore.encoded(config)
            try ConfigStore.coordinateWrite(at: location) { url in
                let manager = FileManager.default
                func verifyOriginal() throws {
                    try ConfigStore.verifyOriginal(matching: originalDigest) { try digest(at: url) }
                }
                if !manager.fileExists(atPath: backup.path) {
                    try verifyOriginal()
                    try manager.copyItem(at: url, to: backup)
                }
                guard try digest(at: backup) == originalDigest else {
                    throw ConfigReadError.unverified(tr("恢复备份已变化，请重新打开。"))
                }
                try verifyOriginal()
                try write(data, url)
            }
            return ActiveFile(config, at: location, bytes: data)
        }

        private func digest(at url: URL) throws -> SHA256.Digest {
            let file = try ConfigStore.openRegularFile(url)
            defer { try? file.close() }
            var hash = SHA256()
            while let block = try file.read(upToCount: 64 * 1024), !block.isEmpty {
                hash.update(data: block)
            }
            return hash.finalize()
        }
    }
}

/// 超限文件绝不解码为 Config。逐块定位 UTF-8 根对象的版本字段，避免漏掉排在大字段后的未来版本。
private struct OversizedHeader {
    // 即使键名全用 \u 转义，版本字段和 Int 值也远小于 128 字节。
    private static let memberLimit = 128
    private var depth = 0
    private var quoted = false
    private var escaped = false
    private var member = Data()
    private var finished = false

    mutating func inspect(_ block: Data) throws {
        guard !finished else { return }
        for byte in block {
            if quoted {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
            } else {
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0D: continue
                case UInt8(ascii: "\""): quoted = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    continue
                case UInt8(ascii: "}"), UInt8(ascii: "]"), UInt8(ascii: ","):
                    if depth == 1 {
                        try checkMember()
                        member.removeAll(keepingCapacity: true)
                    }
                    if byte != UInt8(ascii: ",") { depth -= 1 }
                    if depth == 0 { finished = true; return }
                    continue
                default: break
                }
            }
            if depth == 1, member.count < Self.memberLimit { member.append(byte) }
        }
    }

    private func checkMember() throws {
        guard let colon = member.firstIndex(of: UInt8(ascii: ":")),
              (try? JSONDecoder().decode(String.self, from: member[..<colon])) == "schemaVersion" else { return }
        guard member.count < Self.memberLimit,
              let version = try? JSONDecoder().decode(Int.self, from: member[(colon + 1)...]) else {
            throw ConfigReadError.unverified(tr("无法核实超限配置的版本。"))
        }
        if version > Config.currentVersion { throw ConfigReadError.future(version) }
        if (1..<Config.currentVersion).contains(version) {
            throw ConfigReadError.migration(tr("旧版配置超过 2 MiB。"))
        }
    }
}
