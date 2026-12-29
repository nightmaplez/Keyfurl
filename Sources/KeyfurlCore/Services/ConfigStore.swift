import CryptoKit
import Foundation

private let versionKey = CodingUserInfoKey(rawValue: "Keyfurl.sourceVersion")!

extension Decoder {
    var sourceVersion: Int { userInfo[versionKey] as? Int ?? Config.currentVersion }
}

public enum ConfigReadError: LocalizedError {
    case future(Int)
    case migration(String)
    case unverified(String)

    public var errorDescription: String? {
        switch self {
        case .future(let version): tr("配置版本 \(version) 高于当前支持的 \(Config.currentVersion)，请升级 Keyfurl。")
        case .migration(let message): tr("配置升级失败，原文件已保留。\(message)")
        case .unverified(let message): tr("无法安全替换原配置。\(message)")
        }
    }
}

public enum ConfigStore {
    public static let maximumDepth = 8
    public static let maximumEntries = 512
    static let maximumBytes = 2 * 1024 * 1024

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Keyfurl/config.json", directoryHint: .notDirectory)
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    static func openRegularFile(_ url: URL) throws -> FileHandle {
        guard url.isFileURL, try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else {
            throw Problem(tr("请选取本地 JSON 配置文件。"))
        }
        return try FileHandle(forReadingFrom: url)
    }

    static func read(_ url: URL) throws -> Data {
        let file = try openRegularFile(url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
        try checkSize(data)
        return data
    }

    /// 导入只构造候选，不在外部文件旁写入备份或修改内容。
    public static func load(from url: URL) throws -> Config {
        try decode(read(url))
    }

    public static func decode(_ data: Data) throws -> Config {
        try checkSize(data)
        let decoder = JSONDecoder()
        do {
            // 先看版本，避免更高版本的其他字段变化被误报为文件损坏。
            let version = try decoder.decode(Header.self, from: data).schemaVersion
            guard version <= Config.currentVersion else { throw ConfigReadError.future(version) }
            guard version >= 1 else { throw Problem(tr("不支持配置版本 \(version)。")) }
            decoder.userInfo[versionKey] = version
            var config = try decoder.decode(Config.self, from: data)
            if version == 1 {
                // v1 仅解码原有字段。即使旧文件含同名未知字段，也不会触发动态取值。
                let shortcuts = config.hotkeys.compactMap(\.shortcut)
                guard Set(shortcuts).count == shortcuts.count else { throw Problem(tr("v1 配置含有重复快捷键。")) }
                config.schemaVersion = 2
            }
            if config.schemaVersion == 2 {
                // v2 没有应用行为和工作区，Entry 解码时已使用原有的智能切换行为。
                config.schemaVersion = 3
            }
            if config.schemaVersion == 3 {
                // 旧根数组已原序装入「日常」。不为旧配置擅自开启双击或限定生效范围。
                config.schemaVersion = 4
            }
            if config.schemaVersion == 4 {
                // 旧版没有图片字段，不接收旧配置中的同名扩展。
                config.schemaVersion = 5
            }
            if config.schemaVersion == 5 { config.schemaVersion = 6 }
            try validate(config)
            return config
        } catch let DecodingError.keyNotFound(key, _) {
            throw Problem(tr("配置缺少字段「\(key.stringValue)」。"))
        } catch let DecodingError.dataCorrupted(context) where context.debugDescription.hasPrefix("菜单不能超过") {
            throw Problem(tr("菜单不能超过 \(maximumDepth) 层。"))
        } catch is DecodingError {
            throw Problem(tr("无法读取配置，请检查 JSON 格式、字段类型和动作类别。"))
        }
    }

    public enum SaveConflict: LocalizedError {
        case changed, missing, unreadable

        public var errorDescription: String? {
            switch self {
            case .changed: tr("配置文件已被外部修改，本次更改未保存。请恢复原文件后重试，或退出并重新打开 Keyfurl 以载入磁盘版本。")
            case .missing: tr("找不到原配置文件，本次更改未保存。请将 config.json 恢复到原位置后重试。")
            case .unreadable: tr("无法核实原配置文件，本次更改未保存。请检查 config.json 的文件类型、大小和读取权限后重试。")
            }
        }
    }

    static func verifyOriginal(matching expected: SHA256.Digest, readDigest: () throws -> SHA256.Digest) throws {
        let actual: SHA256.Digest
        do { actual = try readDigest() }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { throw SaveConflict.missing }
        catch { throw SaveConflict.unreadable }
        guard actual == expected else { throw SaveConflict.changed }
    }

    /// 将复核和替换放在同一次文件协调内，避免两个协作写入者都通过旧原件检查。
    static func coordinateWrite(at location: URL, _ write: (URL) throws -> Void) throws {
        var problem: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: location, options: [], error: &problem) { url in
            result = Result {
                guard url.standardizedFileURL == location.standardizedFileURL else { throw SaveConflict.missing }
                try write(url)
            }
        }
        if let problem { throw problem }
        guard let result else { throw SaveConflict.unreadable }
        try result.get()
    }

    /// 配置与原件摘要始终成对发布。只有首次创建时可以没有原件。
    public struct ActiveFile {
        public let config: Config
        public var hasBaseline: Bool { digest != nil }
        private let location: URL
        private let digest: SHA256.Digest?

        public init(newAt url: URL, config: Config) {
            self.config = config
            location = url
            digest = nil
        }

        init(_ config: Config, at url: URL, bytes: Data) {
            self.config = config
            location = url
            digest = SHA256.hash(data: bytes)
        }

        public func saving(_ next: Config) throws -> Self {
            guard location.isFileURL else { throw Problem(tr("请选择本地保存位置。")) }
            let data = try encoded(next)
            if let digest {
                try coordinateWrite(at: location) { url in
                    try verifyOriginal(matching: digest) { try SHA256.hash(data: ConfigStore.read(url)) }
                    try data.write(to: url, options: .atomic)
                }
            } else {
                try create(data)
            }
            return Self(next, at: location, bytes: data)
        }

        private func create(_ data: Data) throws {
            let manager = FileManager.default
            let folder = location.deletingLastPathComponent()
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // 先写完同目录临时文件，再原子创建目录项。启动期间出现的新文件不能被示例覆盖。
            let temporary = folder.appendingPathComponent(".\(UUID()).tmp")
            try data.write(to: temporary, options: .withoutOverwriting)
            defer { try? manager.removeItem(at: temporary) }
            do { try manager.linkItem(at: temporary, to: location) }
            catch CocoaError.fileWriteFileExists { throw SaveConflict.changed }
        }
    }

    public static func loadActive(from url: URL) throws -> Config {
        try openActive(from: url).config
    }

    /// 只在加载活动文件时升级。先完整校验，保留逐字节原件，最后原子替换。
    public static func openActive(from url: URL) throws -> ActiveFile {
        try loadActive(from: url, write: { try $0.write(to: $1, options: .withoutOverwriting) })
    }

    static func loadActive(from url: URL, write: (Data, URL) throws -> Void) throws -> ActiveFile {
        let file = try openRegularFile(url)
        defer { try? file.close() }
        let original = try file.read(upToCount: maximumBytes + 1) ?? Data()
        if original.count > maximumBytes {
            let recovery = try Recovery(at: url, prefix: original, remainder: file)
            throw recovery
        }
        guard let version = try? JSONDecoder().decode(Header.self, from: original).schemaVersion,
              (1..<Config.currentVersion).contains(version) else {
            do { return try ActiveFile(decode(original), at: url, bytes: original) }
            catch let error as ConfigReadError { throw error }
            catch { throw Recovery(at: url, original: original, reason: error.localizedDescription) }
        }
        do {
            // 旧版合法目标也可能不再符合当前安全规则。解码和校验失败同样禁止覆盖原件。
            let config = try decode(original)
            let result = try encoded(config)
            let digest = SHA256.hash(data: original)
            try coordinateWrite(at: url) { location in
                func verifySource() throws {
                    try verifyOriginal(matching: digest) { try SHA256.hash(data: read(location)) }
                }
                try verifySource()
                let name = "config-v\(version)-\(migrationBackupID(for: digest)).bak"
                let backup = location.deletingLastPathComponent().appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .withoutOverwriting)
                }
                guard try read(backup) == original else { throw Problem(tr("升级备份与原文件不一致。")) }
                // 升级不是用户编辑。在原子替换前给同目录临时文件设置原时间，失败时原件仍在。
                let manager = FileManager.default
                let attributes = try manager.attributesOfItem(atPath: location.path)
                guard let date = attributes[.modificationDate] as? Date else { throw SaveConflict.unreadable }
                let temporary = location.deletingLastPathComponent().appendingPathComponent(".\(UUID()).tmp")
                defer { try? manager.removeItem(at: temporary) }
                try write(result, temporary)
                try manager.setAttributes([.modificationDate: date], ofItemAtPath: temporary.path)
                try verifySource()
                _ = try manager.replaceItemAt(location, withItemAt: temporary)
            }
            return ActiveFile(config, at: url, bytes: result)
        } catch { throw ConfigReadError.migration(error.localizedDescription) }
    }

    /// 用原件摘要的前 16 字节构造 UUIDv8，重试时可直接核实同一份备份。
    private static func migrationBackupID(for digest: SHA256.Digest) -> UUID {
        var id = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        id.6 = (id.6 & 0x0f) | 0x80
        id.8 = (id.8 & 0x3f) | 0x80
        return UUID(uuid: id)
    }

    public static func encoded(_ config: Config) throws -> Data {
        try validate(config)
        return try canonicalData(config)
    }

    // 同步需要用旧版格式复算已校验内容的摘要。所有配置写入仍经 encoded 校验。
    static func canonicalData(_ config: Config) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0a)
        try checkSize(data)
        return data
    }

    /// 导出独立副本。活动文件必须通过 ActiveFile 核对原件后保存。
    public static func save(_ config: Config, to url: URL) throws {
        guard url.isFileURL else { throw Problem(tr("请选择本地保存位置。")) }
        let data = try encoded(config)
        if FileManager.default.fileExists(atPath: url.path) {
            let original = try read(url)
            if let header = try? JSONDecoder().decode(Header.self, from: original),
               header.schemaVersion > Config.currentVersion { throw ConfigReadError.future(header.schemaVersion) }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func validate(_ config: Config) throws {
        try checkVersion(config.schemaVersion)
        guard !config.profiles.isEmpty else { throw ProfileError.lastProfile }
        guard config.profiles.count <= Config.maximumProfiles else { throw ProfileError.tooMany }
        guard config.activeProfile != nil else { throw ProfileError.missing }
        guard Set(config.profiles.map(\.id)).count == config.profiles.count else { throw Problem(tr("场景标识符重复。")) }
        guard ApplicationScope.validList(config.doNotDisturb) else { throw Problem(tr("免打扰应用名单无效或重复。")) }
        if let issue = ConflictDetector.issue(for: config.leader, in: config, editingLeader: true) {
            throw Problem(tr("引导键：\(issue)"))
        }

        var ids = Set<UUID>()
        func visit(_ entries: [Entry], depth: Int) throws {
            guard depth <= maximumDepth else { throw Problem(tr("菜单不能超过 \(maximumDepth) 层。")) }
            guard entries.count <= maximumEntries - ids.count else {
                throw Problem(tr("配置最多容纳 \(maximumEntries) 个分组和动作。"))
            }
            for entry in entries {
                guard ids.insert(entry.id).inserted else { throw Problem(tr("配置中有重复的条目标识符。")) }
                guard ids.count <= maximumEntries else { throw Problem(tr("配置不能超过 \(maximumEntries) 项。")) }
                guard isSingleLine(entry.name) else {
                    throw Problem(tr("请为每一项填写单行名称。"))
                }
                if let emoji = entry.emoji, emoji.count != 1 || !isSingleLine(emoji) {
                    throw Problem(tr("「\(entry.name)」只能使用一个表情作为图标。"))
                }
                if let issue = targetIssue(for: entry) { throw Problem(tr("「\(entry.name)」\(issue)")) }
                if let issue = entry.groupBindingIssue { throw Problem(tr("「\(entry.name)」\(issue)")) }
                if !entry.scope.isValid || (entry.shortcut == nil && entry.scope != .global) {
                    throw Problem(tr("只有直达快捷键可限定作用域，请选择有效且不重复的应用。"))
                }
                if depth != 0 && entry.applicationMode == .quickPeek {
                    throw Problem(tr("只有应用直达快捷键可设置按住预览。"))
                }
                let conflict: String?
                if depth == 0 {
                    guard entry.kind != .group, entry.key == nil, let shortcut = entry.shortcut else {
                        throw Problem(tr("单快捷键仅支持使用组合键的动作。"))
                    }
                    conflict = ConflictDetector.issue(for: shortcut, in: config, excluding: entry.id)
                } else {
                    guard entry.kind == .group || (entry.key != nil && entry.shortcut == nil) else {
                        throw Problem(tr("请为菜单中的「\(entry.name)」设置一个单键。"))
                    }
                    if let shortcut = entry.shortcut,
                       let issue = ConflictDetector.issue(for: shortcut, in: config, excluding: entry.id) {
                        throw Problem(tr("「\(entry.name)」\(issue)"))
                    }
                    conflict = entry.key.flatMap { ConflictDetector.issue(for: $0, among: entries, excluding: entry.id) }
                }
                if let conflict { throw Problem(tr("「\(entry.name)」\(conflict)")) }
                if !entry.children.isEmpty { try visit(entry.children, depth: depth + 1) }
            }
        }
        for profile in config.profiles {
            try config.checkProfileName(profile.name, excluding: profile.id)
            try visit(profile.menu, depth: 1)
            try visit(profile.hotkeys, depth: 0)
        }
    }

    /// 只校验配置中的目标，不要求文件当前存在。实际打开前还要检查解析后的文件类型。
    public static func targetIssue(for entry: Entry) -> String? {
        if entry.kind != .group, !entry.children.isEmpty { return tr("只有分组可以包含子项。") }
        if entry.kind != .workspace && !entry.targets.isEmpty { return tr("只有工作区可以包含目标列表。") }
        if entry.kind != .application && (entry.applicationMode != .toggle || entry.cycleWindows) {
            return tr("只有应用可以设置切换行为。")
        }
        if entry.applicationMode == .quickPeek && (entry.cycleWindows || entry.key != nil) {
            return tr("按住预览仅适用于应用直达快捷键，不能同时轮换窗口。")
        }
        if entry.kind != .website,
           entry.browser != nil || entry.browserProfile != nil || entry.privateBrowsing || entry.query != nil {
            return tr("只有网站可使用浏览器选项和查询参数。")
        }
        switch entry.kind {
        case .workspace:
            guard entry.value.isEmpty else { return tr("工作区只接受目标列表。") }
            guard (1...WorkspaceTarget.limit).contains(entry.targets.count) else { return tr("工作区需要 1 至 12 个目标。") }
            var ids = Set<UUID>()
            for (index, target) in entry.targets.enumerated() {
                guard ids.insert(target.id).inserted else { return tr("工作区中有重复的目标标识符。") }
                if target.hasPlaceholder { return tr("工作区网址不能包含动态占位符。") }
                if let issue = targetIssue(for: target.entry) { return tr("第 \(index + 1) 项，\(issue)") }
            }
            return nil
        case .group:
            return entry.value.isEmpty ? nil : tr("分组不应包含打开目标。")
        case .website:
            if entry.browserProfile != nil || entry.privateBrowsing {
                guard entry.browser?.dataDirectory != nil else { return tr("请选择支持资料和隐私模式的浏览器。") }
                if let profile = entry.browserProfile, !BrowserProfile.validDirectory(profile) {
                    return tr("浏览器资料目录无效。")
                }
            }
            do { _ = try QueryTemplate.website(entry) }
            catch { return error.localizedDescription }
            return nil
        case .application, .file:
            guard entry.value.hasPrefix("/"), !entry.value.hasPrefix("//"), !entry.value.contains("\0") else {
                return tr("请选择本地绝对路径。")
            }
            let path = URL(filePath: entry.value, directoryHint: .notDirectory)
            let ext = path.pathExtension.lowercased()
            if entry.kind == .application {
                if terminalNames.contains(path.lastPathComponent.lowercased()) { return tr("不支持打开终端。") }
                return ext == "app" ? nil : tr("请选择 .app 应用。")
            }
            // 普通目录也可能名为 Next.js。尾斜线声明目录，执行时必须核实实际类型。
            let directory = entry.value.hasSuffix("/") && !["app", "scptd", "workflow", "action", "pkg", "mpkg", "webloc", "inetloc", "url"].contains(ext)
            return !directory && blockedExtensions.contains(ext) ? tr("请选取普通文档或文件夹。") : nil
        }
    }

    private static let terminalNames: Set<String> = [
        "terminal.app", "iterm.app", "iterm2.app", "ghostty.app", "warp.app", "alacritty.app",
        "kitty.app", "wezterm.app", "termius.app", "hyper.app", "tabby.app", "rio.app"
    ]

    private static let blockedExtensions: Set<String> = [
        "app", "command", "tool", "sh", "bash", "zsh", "csh", "ksh", "fish", "terminal", "itermprofiles",
        "scpt", "scptd", "applescript", "workflow", "action", "shortcut", "webloc", "inetloc", "url",
        "pkg", "mpkg", "py", "pyw", "pl", "rb", "php", "js", "jxa", "osax", "pyc", "lua",
        "bat", "cmd", "ps1", "vbs", "jse", "mjs", "cjs", "tcl", "wflow", "automator", "scptx"
    ]

    private static func isSingleLine(_ text: String) -> Bool {
        // 保留零宽连接符，允许名称中的组合字符。
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.rangeOfCharacter(from: .newlines) == nil
            && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func checkSize(_ data: Data) throws {
        guard data.count <= maximumBytes else { throw Problem(tr("配置超过 2 MB，请减少条目后再试。")) }
    }

    private static func checkVersion(_ version: Int) throws {
        guard version == Config.currentVersion else {
            throw Problem(tr("不支持配置版本 \(version)，当前版本为 \(Config.currentVersion)。"))
        }
    }
}
