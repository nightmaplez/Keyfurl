/// 只预演当前场景的配置规则。前台应用为 nil 时代表所有名单之外的应用。
public struct ShortcutPreview: Sendable {
    public enum Outcome: Equatable, Sendable {
        case quiet, noMatch
        case direct(Entry), shared([Entry])
    }

    public enum InactiveReason: Equatable, Sendable {
        case disabled, notIncluded, excluded, quiet
    }

    public let bundleIDs: [String]
    public let outcome: Outcome
    public let inactiveReason: InactiveReason?

    public init?(draft: Entry, in config: Config, frontmost: String?) {
        guard let shortcut = draft.shortcut else { return nil }

        // 先替换再筛选，改键后在新共享组中的位置也与保存后一致。
        var actions = config.hotkeys
        if let index = actions.firstIndex(where: { $0.id == draft.id }) {
            actions[index] = draft
        } else {
            actions.append(draft)
        }
        var candidate = config
        candidate.hotkeys = actions.filter { $0.shortcut == shortcut }
        var seen = Set<String>()
        bundleIDs = (candidate.hotkeys.flatMap { $0.scope.bundleIDs } + config.doNotDisturb)
            .filter { seen.insert($0.lowercased()).inserted }

        let matches = candidate.shortcutGroups(in: frontmost).first?.entries ?? []
        switch matches.count {
        case 0: outcome = candidate.isQuiet(in: frontmost) ? .quiet : .noMatch
        case 1: outcome = .direct(matches[0])
        default: outcome = .shared(matches)
        }
        if !draft.enabled { inactiveReason = .disabled }
        else if outcome == .quiet { inactiveReason = .quiet }
        else if matches.contains(where: { $0.id == draft.id }) { inactiveReason = nil }
        else { inactiveReason = draft.scope.mode == .include ? .notIncluded : .excluded }
    }
}
