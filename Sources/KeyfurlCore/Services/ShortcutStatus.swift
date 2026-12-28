import Foundation

public struct ShortcutRegistration: Sendable {
    let entryIDs: [UUID]
    public let succeeded: Bool

    public init(_ group: ShortcutGroup, succeeded: Bool) {
        entryIDs = group.entries.map(\.id)
        self.succeeded = succeeded
    }
}

public struct ShortcutStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case direct, shared(Int)
        case notIncluded, excluded
        case disabled, paused, quiet
        case systemReserved, registrationFailed, unregistered
    }

    public let profileID: UUID
    public let entryID: UUID
    public let name: String
    public let shortcut: Shortcut
    public let state: State

    public var isActive: Bool {
        switch state {
        case .direct, .shared: true
        default: false
        }
    }

    /// 改名、改键或移进菜单后仍定位同一动作，不跟随场景切换。
    public func entry(in config: Config) -> Entry? {
        guard config.activeProfileID == profileID,
              let entry = config.path(to: entryID).last, entry.kind != .group else { return nil }
        return entry
    }
}

public extension Config {
    /// 只解释活动场景。注册结果按组合键记录，作用域和启用状态则属于每个动作。
    func shortcutStatuses(
        in bundleID: String?, paused: Bool, systemShortcuts: Set<Shortcut>, registrations: [Shortcut: ShortcutRegistration]
    ) -> [ShortcutStatus] {
        func groupState(_ group: ShortcutGroup) -> ShortcutStatus.State {
            if systemShortcuts.contains(group.shortcut) { return .systemReserved }
            // 前台通知可能晚于菜单打开，同键的回调仍绑定旧动作和选择顺序。
            guard let registration = registrations[group.shortcut],
                  registration.entryIDs == group.entries.map(\.id) else { return .unregistered }
            guard registration.succeeded else { return .registrationFailed }
            return group.entries.count == 1 ? .direct : .shared(group.entries.count)
        }

        let quiet = isQuiet(in: bundleID)
        var matched = [UUID: ShortcutStatus.State]()
        for group in paused ? [] : shortcutGroups(in: bundleID) {
            let state = groupState(group)
            for entry in group.entries { matched[entry.id] = state }
        }
        return hotkeys.compactMap { entry in
            guard let shortcut = entry.shortcut else { return nil }
            let state: ShortcutStatus.State
            if !entry.enabled { state = .disabled }
            else if paused { state = .paused }
            else if quiet { state = .quiet }
            else if let match = matched[entry.id] { state = match }
            else { state = entry.scope.mode == .include ? .notIncluded : .excluded }
            return ShortcutStatus(profileID: activeProfileID, entryID: entry.id, name: entry.name,
                                  shortcut: shortcut, state: state)
        }
    }
}
