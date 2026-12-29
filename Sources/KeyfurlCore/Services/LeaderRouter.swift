import Foundation

public enum LeaderResult: Equatable, Sendable {
    case changed
    case searchRequested
    case cancelled
    case execute(Entry)
    case switchProfile(LauncherProfile.ID)
    case invalid
}

/// 每次呼出创建独立会话。会话终止后不再接收事件，避免连击重复执行。
public struct LeaderRouter: Sendable {
    private let menu: [Entry]
    private let supportsProfilePicker: Bool
    public let profiles: [LauncherProfile]
    public let activeProfileID: LauncherProfile.ID
    public private(set) var path: [Entry] = []
    public private(set) var search: LeaderSearch?
    public private(set) var isChoosingProfile = false
    public private(set) var selectedID: UUID?
    public private(set) var isActive = true

    public init(menu: [Entry]) {
        self.init(config: Config(menu: menu))
    }

    public init(config: Config, initialPath: [Entry] = []) {
        menu = config.menu
        profiles = config.profiles
        activeProfileID = config.activeProfileID
        supportsProfilePicker = profiles.count > 1 && !menu.contains { $0.enabled && $0.key == "tab" }
        if let target = initialPath.last {
            let current = config.path(to: target.id)
            guard current.map(\.id) == initialPath.map(\.id), current.allSatisfy({ $0.enabled && $0.kind == .group })
            else { isActive = false; return }
            path = current
        }
        selectedID = (path.last?.children ?? menu).first(where: \.enabled)?.id
    }

    public var canChooseProfile: Bool {
        supportsProfilePicker && isActive && !isChoosingProfile && search == nil && path.isEmpty
    }

    public var items: [Entry] {
        guard isActive, !isChoosingProfile else { return [] }
        if let search { return search.results.map(\.entry) }
        return (path.last?.children ?? menu).filter(\.enabled)
    }

    /// 调用方先结束单键监听，再在事件回调之外展开菜单。
    public mutating func beginSearch() {
        guard isActive, !isChoosingProfile else { return }
        search = LeaderSearch(menu: menu)
        selectedID = search?.results.first?.id
    }

    public mutating func filter(_ query: String) {
        guard search != nil else { return }
        search?.filter(query)
        selectedID = search?.results.first?.id
    }

    public mutating func handle(_ key: String) -> LeaderResult {
        guard isActive else { return .invalid }
        if key == "escape" { return finish(.cancelled) }
        if key == "tab", canChooseProfile {
            isChoosingProfile = true
            selectedID = activeProfileID
            return .changed
        }
        if isChoosingProfile {
            guard let index = profiles.firstIndex(where: { $0.id == selectedID }) else { return .invalid }
            switch key {
            case "up", "down":
                let offset = key == "up" ? -1 : 1
                selectedID = profiles[(index + offset + profiles.count) % profiles.count].id
                return .changed
            case "return", "padenter":
                return finish(.switchProfile(profiles[index].id))
            default:
                return .invalid
            }
        }

        let visible = items
        if search == nil {
            if key == "backspace" { return back() }
            // 本层绑定优先。放大镜直接发送 search，不借用可能已绑定的斜杠。
            if let entry = visible.first(where: { $0.key == key }) { return choose(entry) }
            if key == "/" || key == "search" { return .searchRequested }
            if key == "left" { return path.isEmpty ? .invalid : back() }
        }

        guard let index = visible.firstIndex(where: { $0.id == selectedID }) else { return .invalid }
        switch key {
        case "up", "down":
            let offset = key == "up" ? -1 : 1
            selectedID = visible[(index + offset + visible.count) % visible.count].id
            return .changed
        case "return", "padenter":
            return choose(visible[index])
        case "right" where visible[index].kind == .group:
            return choose(visible[index])
        default:
            return .invalid
        }
    }

    public mutating func chooseItem(_ id: Entry.ID) -> LeaderResult {
        guard search == nil, let entry = items.first(where: { $0.id == id }) else { return .invalid }
        return choose(entry)
    }

    public mutating func chooseResult(_ id: Entry.ID) -> LeaderResult {
        guard let match = search?.results.first(where: { $0.id == id }) else { return .invalid }
        return finish(.execute(match.entry))
    }

    public mutating func chooseProfile(_ id: LauncherProfile.ID) -> LeaderResult {
        guard isChoosingProfile, profiles.contains(where: { $0.id == id }) else { return .invalid }
        return finish(.switchProfile(id))
    }

    private mutating func choose(_ entry: Entry) -> LeaderResult {
        guard entry.kind == .group else { return finish(.execute(entry)) }
        path.append(entry)
        selectedID = entry.children.first(where: \.enabled)?.id
        return .changed
    }

    private mutating func back() -> LeaderResult {
        guard let group = path.popLast() else { return finish(.cancelled) }
        selectedID = group.id
        return .changed
    }

    private mutating func finish(_ result: LeaderResult) -> LeaderResult {
        isActive = false
        path.removeAll()
        search = nil
        isChoosingProfile = false
        selectedID = nil
        return result
    }
}
