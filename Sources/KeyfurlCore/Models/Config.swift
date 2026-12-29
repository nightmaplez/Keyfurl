import Foundation

public enum Modifier: String, Codable, CaseIterable, Sendable {
    case command, option, control, shift
}

public struct Shortcut: Hashable, Codable, Sendable {
    public var key: String
    public var modifiers: Set<Modifier>

    public init(key: String, modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey {
        case key, modifiers
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        key = try fields.decode(String.self, forKey: .key)
        let list = try fields.decode([Modifier].self, forKey: .modifiers)
        modifiers = Set(list)
        guard list.count == modifiers.count else {
            throw DecodingError.dataCorruptedError(forKey: .modifiers, in: fields, debugDescription: "修饰键重复。")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(key, forKey: .key)
        // 让每次导出的顺序一致，便于人工比对版本。
        try fields.encode(Modifier.allCases.filter(modifiers.contains), forKey: .modifiers)
    }
}

public enum EntryKind: String, CaseIterable, Codable, Sendable {
    case group, application, website, file, workspace
}

extension Decoder {
    /// 在源版本仍可用时升级旧网站和工作区网址，避免旧字面量被 v6 解析为动态内容。
    func migrateWebsitePath(_ raw: String) throws -> String {
        guard sourceVersion < 6, let path = URLNormalizer.address(raw)?.path,
              path.unicodeScalars.contains(where: { $0 == "{" || $0 == "}" }) else { return raw }
        guard !QuerySource.allCases.contains(where: { path.utf8.contains($0.token.utf8) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "旧版不支持路径占位符。"))
        }
        // 协议和主机部分已排除花括号。保留原有转义、查询和片段，不重新编码整个网址。
        let scalars = raw.unicodeScalars
        let end = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
        return String(scalars[..<end])
            .replacingOccurrences(of: "{", with: "%7B", options: .literal)
            .replacingOccurrences(of: "}", with: "%7D", options: .literal) + String(scalars[end...])
    }
}

public struct Entry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: EntryKind
    public var value: String
    public var emoji: String?
    public var customIcon: CustomIcon?
    public var enabled: Bool
    public var key: String?
    public var shortcut: Shortcut?
    public var children: [Entry]
    public var browser: WebBrowser?
    public var browserProfile: String?
    public var privateBrowsing: Bool
    public var query: String?
    public var applicationMode: ApplicationMode
    public var cycleWindows: Bool
    public var targets: [WorkspaceTarget]
    public var scope: ApplicationScope

    public init(
        id: UUID = UUID(), name: String = "", kind: EntryKind = .group, value: String = "",
        emoji: String? = nil, customIcon: CustomIcon? = nil, enabled: Bool = true, key: String? = nil,
        shortcut: Shortcut? = nil, children: [Entry] = [],
        browser: WebBrowser? = nil, browserProfile: String? = nil,
        privateBrowsing: Bool = false, query: String? = nil,
        applicationMode: ApplicationMode = .toggle, cycleWindows: Bool = false, targets: [WorkspaceTarget] = [],
        scope: ApplicationScope = .global
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.value = value
        self.emoji = emoji
        self.customIcon = customIcon
        self.enabled = enabled
        self.key = key
        self.shortcut = shortcut
        self.children = children
        self.browser = browser
        self.browserProfile = browserProfile
        self.privateBrowsing = privateBrowsing
        self.query = query
        self.applicationMode = applicationMode
        self.cycleWindows = cycleWindows
        self.targets = targets
        self.scope = scope
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, value, emoji, customIcon, enabled, key, shortcut, children
        case browser, browserProfile, privateBrowsing, query
        case applicationMode, cycleWindows, targets, scope
    }

    public init(from decoder: Decoder) throws {
        // 每一级数组和下标占用两个路径元素。在递归解码 children 之前就限制深度。
        let prefix = decoder.codingPath.first?.stringValue == "profiles" ? 2 : 0
        guard decoder.codingPath.count - prefix <= 2 * ConfigStore.maximumDepth else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "菜单不能超过 \(ConfigStore.maximumDepth) 层。"
            ))
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        scope = decoder.sourceVersion >= 4 ? try fields.decodeIfPresent(ApplicationScope.self, forKey: .scope) ?? .global : .global
        name = try fields.decode(String.self, forKey: .name)
        kind = try fields.decode(EntryKind.self, forKey: .kind)
        value = try fields.decodeIfPresent(String.self, forKey: .value) ?? ""
        if kind == .website { value = try decoder.migrateWebsitePath(value) }
        if decoder.sourceVersion < 6, kind == .group {
            key = try fields.decode(String.self, forKey: .key)
            if fields.contains(.shortcut) || fields.contains(.scope) {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: fields, debugDescription: "旧版分组不支持直达快捷键和作用域。")
            }
        } else {
            key = try fields.decodeIfPresent(String.self, forKey: .key)
        }
        emoji = try fields.decodeIfPresent(String.self, forKey: .emoji)
        customIcon = decoder.sourceVersion >= 5 ? try fields.decodeIfPresent(CustomIcon.self, forKey: .customIcon) : nil
        enabled = try fields.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        shortcut = try fields.decodeIfPresent(Shortcut.self, forKey: .shortcut)
        children = try fields.decodeIfPresent([Entry].self, forKey: .children) ?? []
        if decoder.sourceVersion >= 2 {
            browser = try fields.decodeIfPresent(WebBrowser.self, forKey: .browser)
            browserProfile = try fields.decodeIfPresent(String.self, forKey: .browserProfile)
            privateBrowsing = try fields.decodeIfPresent(Bool.self, forKey: .privateBrowsing) ?? false
            query = try fields.decodeIfPresent(String.self, forKey: .query)
        } else {
            privateBrowsing = false
        }
        if decoder.sourceVersion >= 3 {
            applicationMode = try fields.decodeIfPresent(ApplicationMode.self, forKey: .applicationMode) ?? .toggle
            cycleWindows = try fields.decodeIfPresent(Bool.self, forKey: .cycleWindows) ?? false
            targets = try fields.decodeIfPresent([WorkspaceTarget].self, forKey: .targets) ?? []
        } else {
            guard kind != .workspace else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: fields, debugDescription: "旧版不支持工作区。")
            }
            applicationMode = .toggle
            cycleWindows = false
            targets = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(name, forKey: .name)
        try fields.encode(kind, forKey: .kind)
        try fields.encodeIfPresent(emoji, forKey: .emoji)
        try fields.encodeIfPresent(customIcon, forKey: .customIcon)
        try fields.encode(enabled, forKey: .enabled)
        try fields.encodeIfPresent(key, forKey: .key)
        try fields.encodeIfPresent(shortcut, forKey: .shortcut)
        if scope != .global { try fields.encode(scope, forKey: .scope) }
        try fields.encodeIfPresent(browser, forKey: .browser)
        try fields.encodeIfPresent(browserProfile, forKey: .browserProfile)
        if privateBrowsing { try fields.encode(true, forKey: .privateBrowsing) }
        try fields.encodeIfPresent(query, forKey: .query)
        if applicationMode != .toggle { try fields.encode(applicationMode, forKey: .applicationMode) }
        if cycleWindows { try fields.encode(true, forKey: .cycleWindows) }
        if kind == .workspace || !targets.isEmpty { try fields.encode(targets, forKey: .targets) }
        if (kind != .group && kind != .workspace) || !value.isEmpty { try fields.encode(value, forKey: .value) }
        if kind == .group || !children.isEmpty { try fields.encode(children, forKey: .children) }
    }
}

public struct Config: Codable, Equatable, Sendable {
    public static let currentVersion = 6
    public var schemaVersion: Int
    public var leader: Shortcut
    public var profiles: [LauncherProfile]
    public var activeProfileID: UUID
    public var doubleTap: LeaderModifier?
    public var doNotDisturb: [String]

    // 编辑器与路由共用活动场景的投影，避免出现第二份不同步的菜单。
    public var menu: [Entry] {
        get { activeProfile?.menu ?? [] }
        set {
            if let index = profiles.firstIndex(where: { $0.id == activeProfileID }) { profiles[index].menu = newValue }
        }
    }

    public var hotkeys: [Entry] {
        get { activeProfile?.hotkeys ?? [] }
        set {
            if let index = profiles.firstIndex(where: { $0.id == activeProfileID }) { profiles[index].hotkeys = newValue }
        }
    }

    public init(
        schemaVersion: Int = Config.currentVersion,
        leader: Shortcut = .init(key: "space", modifiers: [.option]),
        menu: [Entry] = [], hotkeys: [Entry] = [], doubleTap: LeaderModifier? = nil, doNotDisturb: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.leader = leader
        self.doubleTap = doubleTap
        self.doNotDisturb = doNotDisturb
        activeProfileID = LauncherProfile.defaultID
        profiles = [LauncherProfile(id: activeProfileID, name: "日常", menu: menu, hotkeys: hotkeys)]
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, leader, menu, hotkeys, profiles, activeProfileID, doubleTap, doNotDisturb
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        leader = try fields.decode(Shortcut.self, forKey: .leader)
        if schemaVersion < 4 {
            let menu = try fields.decode([Entry].self, forKey: .menu)
            let hotkeys = try fields.decode([Entry].self, forKey: .hotkeys)
            activeProfileID = LauncherProfile.defaultID
            profiles = [LauncherProfile(id: activeProfileID, name: "日常", menu: menu, hotkeys: hotkeys)]
            doubleTap = nil
            doNotDisturb = []
        } else {
            profiles = try fields.decode([LauncherProfile].self, forKey: .profiles)
            activeProfileID = try fields.decode(UUID.self, forKey: .activeProfileID)
            doubleTap = try fields.decodeIfPresent(LeaderModifier.self, forKey: .doubleTap)
            doNotDisturb = try fields.decodeIfPresent([String].self, forKey: .doNotDisturb) ?? []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(schemaVersion, forKey: .schemaVersion)
        try fields.encode(leader, forKey: .leader)
        if schemaVersion < 4 {
            try fields.encode(menu, forKey: .menu)
            try fields.encode(hotkeys, forKey: .hotkeys)
        } else {
            try fields.encode(profiles, forKey: .profiles)
            try fields.encode(activeProfileID, forKey: .activeProfileID)
            try fields.encodeIfPresent(doubleTap, forKey: .doubleTap)
            if !doNotDisturb.isEmpty { try fields.encode(doNotDisturb, forKey: .doNotDisturb) }
        }
    }

    public static let empty = Config()

    public static let sample = Config(
        menu: [
            Entry(name: "常用应用", key: "a", children: [
                Entry(name: "Safari", kind: .application, value: "/Applications/Safari.app", key: "s"),
                Entry(name: "日历", kind: .application, value: "/System/Applications/Calendar.app", key: "c"),
                Entry(name: "音乐", kind: .application, value: "/System/Applications/Music.app", key: "m")
            ]),
            Entry(name: "常用网站", key: "w", children: [
                Entry(name: "Apple", kind: .website, value: "https://www.apple.com", key: "a"),
                Entry(name: "GitHub", kind: .website, value: "https://github.com", key: "g")
            ]),
            Entry(name: "备忘录", kind: .application, value: "/System/Applications/Notes.app", key: "n"),
            Entry(name: "下载", kind: .file,
                  value: URL.downloadsDirectory.path(percentEncoded: false), key: "d")
        ],
        hotkeys: [
            Entry(name: "计算器", kind: .application, value: "/System/Applications/Calculator.app",
                  shortcut: .init(key: "c", modifiers: [.control, .option])),
            Entry(name: "提醒事项", kind: .application, value: "/System/Applications/Reminders.app",
                  shortcut: .init(key: "r", modifiers: [.control, .option]))
        ]
    )
}
