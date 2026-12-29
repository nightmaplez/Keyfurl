import Foundation

public struct LauncherProfile: Codable, Identifiable, Equatable, Sendable {
    /// 稳定的默认标识保证同一份旧配置多次只读导入时得到相同结果。
    public static let defaultID = UUID(uuidString: "FFDBF6F3-07E6-49AF-A9EA-0F652A47464E")!
    public var id: UUID
    public var name: String
    public var menu: [Entry]
    public var hotkeys: [Entry]

    public init(id: UUID = UUID(), name: String, menu: [Entry] = [], hotkeys: [Entry] = []) {
        self.id = id
        self.name = name
        self.menu = menu
        self.hotkeys = hotkeys
    }

    /// 直达动作在前，随后按菜单顺序展开分组。停用祖先只影响投影，不改原条目。
    var shortcutEntries: [Entry] {
        var result = hotkeys
        func collect(_ entries: [Entry], enabled: Bool) {
            for var group in entries where group.kind == .group {
                group.enabled = enabled && group.enabled
                if group.shortcut != nil { result.append(group) }
                collect(group.children, enabled: group.enabled)
            }
        }
        collect(menu, enabled: true)
        return result
    }

    fileprivate func copied(name: String) -> LauncherProfile {
        LauncherProfile(name: name, menu: menu.map(duplicate), hotkeys: hotkeys.map(duplicate))
    }
}

private func duplicate(_ entry: Entry) -> Entry {
    var copy = entry
    copy.id = UUID()
    // 没有菜单单键时，直达键是分组唯一的绑定，连同作用域一起保留。
    if copy.kind == .group, copy.key != nil {
        copy.shortcut = nil
        copy.scope = .global
    }
    copy.children = entry.children.map(duplicate)
    for index in copy.targets.indices { copy.targets[index].id = UUID() }
    return copy
}

public enum ProfileError: LocalizedError {
    case missing, invalidName, duplicateName, lastProfile, tooMany

    public var errorDescription: String? {
        switch self {
        case .missing: tr("找不到要使用的场景。")
        case .invalidName: tr("请填写不超过 40 个字符的单行场景名称。")
        case .duplicateName: tr("请为场景使用不同的名称。")
        case .lastProfile: tr("至少保留一个场景。")
        case .tooMany: tr("最多可创建 \(Config.maximumProfiles) 个场景。")
        }
    }
}

public extension Config {
    static let maximumProfiles = 32

    var activeProfile: LauncherProfile? { profiles.first { $0.id == activeProfileID } }
    var profileBadge: String? { profiles.count > 1 ? activeProfile?.name : nil }

    /// 默认在当前场景同层复制。其他场景的条目在这里没有路径，默认放到根层。
    func copyDraft(of source: Entry, parent: UUID? = nil) -> BindingDraft {
        var copy = duplicate(source)
        copy.key = nil
        copy.shortcut = nil
        if copy.kind == .group { copy.scope = .global }
        let destination = parent ?? path(to: source.id).dropLast().last?.id
        return BindingDraft(copy, parent: destination, global: source.isDirectAction)
    }

    func checkProfileName(_ name: String, excluding id: UUID? = nil) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, name == trimmed, name.count <= 40,
              name.rangeOfCharacter(from: .newlines) == nil,
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw ProfileError.invalidName }
        guard !profiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { throw ProfileError.duplicateName }
    }

    mutating func activateProfile(_ id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else { throw ProfileError.missing }
        activeProfileID = id
    }

    mutating func createProfile(name: String, copying source: UUID? = nil) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkProfileName(name)
        guard profiles.count < Self.maximumProfiles else { throw ProfileError.tooMany }
        let profile: LauncherProfile
        if let source {
            guard let existing = profiles.first(where: { $0.id == source }) else { throw ProfileError.missing }
            profile = existing.copied(name: name)
        } else {
            profile = LauncherProfile(name: name)
        }
        var candidate = self
        candidate.profiles.append(profile)
        candidate.activeProfileID = profile.id
        try ConfigStore.validate(candidate)
        self = candidate
    }

    mutating func renameProfile(_ id: UUID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.missing }
        try checkProfileName(name, excluding: id)
        profiles[index].name = name
    }

    mutating func removeProfile(_ id: UUID) throws {
        guard profiles.count > 1 else { throw ProfileError.lastProfile }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.missing }
        profiles.remove(at: index)
        if activeProfileID == id { activeProfileID = profiles[min(index, profiles.count - 1)].id }
    }
}
