import Foundation

public extension Entry {
    /// 分组可同时拥有单键和组合键，始终属于菜单树。
    var isDirectAction: Bool { kind != .group && shortcut != nil }

    internal var groupBindingIssue: String? {
        guard kind == .group, key == nil, shortcut == nil else { return nil }
        return tr("请至少绑定菜单单键或直达快捷键。")
    }
}

/// 暂存绑定转换和同级换键，确认保存前不改动配置。
public struct BindingDraft {
    public var entry: Entry {
        didSet {
            if entry.kind == .group && entry.shortcut == nil && oldValue.shortcut != nil { entry.scope = .global }
            if entry.key != oldValue.key || entry.id != oldValue.id { swappedSiblingID = nil }
        }
    }
    public var parent: UUID? {
        didSet { if parent != oldValue { swappedSiblingID = nil } }
    }
    private var swappedSiblingID: UUID?
    public private(set) var global: Bool
    private var previous: (key: String?, shortcut: Shortcut?, parent: UUID?)?
    public var isConverting: Bool { previous != nil }

    public init(_ entry: Entry, parent: UUID? = nil, global: Bool? = nil) {
        self.entry = entry
        self.parent = parent
        self.global = global ?? entry.isDirectAction
    }

    public var conversionIssue: String? {
        if entry.kind == .group { return tr("分组只能放在引导键菜单中。") }
        if entry.scope != .global { return tr("请先将「生效范围」改为「全局」。") }
        if entry.applicationMode == .quickPeek { return tr("请先将「触发行为」改为「智能切换」。") }
        return nil
    }

    public mutating func setGlobal(_ value: Bool) {
        guard value != global, conversionIssue == nil else { return }
        if let previous {
            entry.key = previous.key
            entry.shortcut = previous.shortcut
            parent = previous.parent
            self.previous = nil
        } else {
            previous = (entry.key, entry.shortcut, parent)
            entry.key = nil
            entry.shortcut = nil
            parent = nil
        }
        global = value
    }

    private func menuItems(in config: Config) -> [Entry] {
        guard let parent else { return config.menu }
        return config.path(to: parent).last?.children ?? []
    }

    public func swapCandidate(in config: Config) -> Entry? {
        guard !global, let key = entry.key else { return nil }
        let items = menuItems(in: config)
        guard let pair = items.swapIndices(of: entry.id, with: key) else { return nil }
        return items[pair.target]
    }

    public mutating func confirmSwap(in config: Config) {
        swappedSiblingID = swapCandidate(in: config)?.id
    }

    public func pendingSwap(in config: Config) -> Entry? {
        guard let swappedSiblingID, let sibling = swapCandidate(in: config), sibling.id == swappedSiblingID else { return nil }
        return sibling
    }

    public func issue(in config: Config, occupied: Set<Shortcut>) -> String? {
        if let issue = entry.groupBindingIssue { return issue }
        if let shortcut = entry.shortcut {
            if occupied.contains(shortcut), !ConflictDetector.keepsBinding(self, in: config) {
                return tr("这个组合已由 macOS 使用，请换一个组合。")
            }
            if let issue = ConflictDetector.issue(for: shortcut, in: config, excluding: entry.id) { return issue }
        }
        if let key = entry.key {
            if pendingSwap(in: config) != nil { return nil }
            return ConflictDetector.issue(for: key, among: menuItems(in: config), excluding: entry.id)
        }
        return nil
    }

    public mutating func rollbackConflict(in config: Config, occupied: Set<Shortcut>) -> String? {
        guard isConverting, var message = issue(in: config, occupied: occupied) else { return nil }
        if global, conversionIssue != nil {
            entry.scope = .global
            entry.applicationMode = .toggle
            message += tr("已撤销本次新增的直达专属设置。")
        }
        setGlobal(!global)
        return message
    }
}

private extension Array where Element == Entry {
    /// 本层每个单键都必须唯一，停用项也计入。
    func swapIndices(of id: UUID, with key: String) -> (source: Int, target: Int)? {
        var used = Set<String>()
        var source: Int?
        var target: Int?
        for (index, item) in enumerated() {
            guard let current = item.key else { continue }
            guard !item.isDirectAction, KeyMap.code(for: current) != nil,
                  used.insert(current).inserted else { return nil }
            if item.id == id { source = index }
            if current == key { target = index }
        }
        guard let source, let target, self[target].id != id else { return nil }
        return (source, target)
    }
}

/// 行边缘以相邻项定位，分组中央和菜单标题分别追加到分组和根层末尾。
public enum EntryPlacement: Equatable, Sendable {
    case before(UUID)
    case after(UUID)
    case inside(UUID)
    case root
}

public extension Config {
    /// 路径包含条目本身，直达项的路径只有一项。
    func path(to id: UUID) -> [Entry] {
        if let direct = hotkeys.first(where: { $0.id == id }) { return [direct] }
        func search(_ items: [Entry]) -> [Entry] {
            for entry in items {
                if entry.id == id { return [entry] }
                let nested = search(entry.children)
                if !nested.isEmpty { return [entry] + nested }
            }
            return []
        }
        return search(menu)
    }

    func siblings(of id: UUID) -> [Entry] {
        if hotkeys.contains(where: { $0.id == id }) { return hotkeys }
        let chain = path(to: id)
        guard !chain.isEmpty else { return [] }
        return chain.dropLast().last?.children ?? menu
    }

    mutating func swapSiblingKey(of id: UUID, with key: String) throws {
        func exchange(_ items: inout [Entry]) throws {
            guard let pair = items.swapIndices(of: id, with: key) else { throw EditError.invalidSwap }
            items[pair.target].key = items[pair.source].key
            items[pair.source].key = key
        }
        if let parent = path(to: id).dropLast().last?.id {
            guard try Self.editChildren(of: parent, in: &menu, exchange) else { throw EditError.invalidParent }
        } else {
            try exchange(&menu)
        }
    }

    /// 在副本上编辑。跨级移动先移除旧节点，因此无法把分组移到自己或后代中。
    mutating func upsert(_ item: Entry, parent: UUID?, global: Bool) throws {
        let candidate = try inserting(item, parent: parent, global: global)
        try ConfigStore.validate(candidate)
        self = candidate
    }

    // 预演时名称、目标和按键可能尚未填完，只投影位置，提交仍需完整校验。
    internal func inserting(_ item: Entry, parent: UUID?, global: Bool) throws -> Config {
        guard !global || parent == nil else { throw EditError.invalidParent }
        var candidate = self
        let current = path(to: item.id)
        let wasGlobal = hotkeys.contains(where: { $0.id == item.id })
        if wasGlobal != global || current.dropLast().last?.id != parent {
            candidate.remove(id: item.id)
        }

        func insert(_ entries: inout [Entry]) {
            if let index = entries.firstIndex(where: { $0.id == item.id }) {
                entries[index] = item
            } else {
                entries.append(item)
            }
        }

        if global {
            insert(&candidate.hotkeys)
        } else if let parent {
            guard Self.editChildren(of: parent, in: &candidate.menu, insert) else { throw EditError.invalidParent }
        } else {
            insert(&candidate.menu)
        }
        return candidate
    }

    mutating func remove(id: UUID) {
        func discard(_ entries: inout [Entry]) -> Bool {
            if let index = entries.firstIndex(where: { $0.id == id }) {
                entries.remove(at: index)
                return true
            }
            for index in entries.indices where discard(&entries[index].children) { return true }
            return false
        }
        if !discard(&hotkeys) { _ = discard(&menu) }
    }

    /// 移除整棵子树后再定位落点，避免同层下标偏移，也让自身及后代无法充当落点。
    mutating func move(_ id: UUID, to placement: EntryPlacement) throws {
        guard let item = path(to: id).last else { throw EditError.invalidMove }
        let direct = item.isDirectAction
        var candidate = self
        candidate.remove(id: id)
        let parent: UUID?
        switch placement {
        case .root:
            guard !direct else { throw EditError.incompatibleBinding }
            parent = nil
        case .inside(let group):
            guard !direct else { throw EditError.incompatibleBinding }
            parent = group
        case .before(let anchor), .after(let anchor):
            let path = candidate.path(to: anchor)
            guard let target = path.last else { throw EditError.invalidMove }
            guard direct == target.isDirectAction else { throw EditError.incompatibleBinding }
            parent = path.dropLast().last?.id
        }

        func insert(_ entries: inout [Entry]) throws {
            switch placement {
            case .before(let anchor), .after(let anchor):
                guard let index = entries.firstIndex(where: { $0.id == anchor }) else { throw EditError.invalidMove }
                entries.insert(item, at: placement == .after(anchor) ? index + 1 : index)
            case .inside, .root:
                entries.append(item)
            }
        }
        if direct {
            try insert(&candidate.hotkeys)
        } else if let parent {
            guard try Self.editChildren(of: parent, in: &candidate.menu, insert) else { throw EditError.invalidParent }
        } else {
            try insert(&candidate.menu)
        }
        try ConfigStore.validate(candidate)
        self = candidate
    }
}

private extension Config {
    enum EditError: LocalizedError {
        case invalidParent, invalidMove, incompatibleBinding, invalidSwap

        var errorDescription: String? {
            switch self {
            case .invalidParent: return tr("请选择有效的上级分组，不能移到自身或子分组中。")
            case .invalidMove: return tr("无法移动到这个位置，请重新选择目标。")
            case .incompatibleBinding: return tr("请在「绑定类型」中切换菜单按键和直达快捷键。")
            case .invalidSwap: return tr("请选择同级的两个菜单项，每个按键只能由其中一项使用。")
            }
        }
    }

    static func editChildren(
        of parent: UUID, in items: inout [Entry], _ edit: (inout [Entry]) throws -> Void
    ) rethrows -> Bool {
        for index in items.indices where items[index].kind == .group {
            if items[index].id == parent {
                try edit(&items[index].children)
                return true
            }
            if try editChildren(of: parent, in: &items[index].children, edit) { return true }
        }
        return false
    }
}
