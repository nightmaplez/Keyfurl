import Foundation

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
        self.init(draft: draft, parent: config.path(to: draft.id).dropLast().last?.id, in: config, frontmost: frontmost)
    }

    public init?(draft: Entry, parent: UUID?, in config: Config, frontmost: String?) {
        guard let shortcut = draft.shortcut,
              let candidate = try? config.inserting(draft, parent: parent, global: draft.isDirectAction) else { return nil }
        let entries = candidate.shortcutEntries.filter { $0.shortcut == shortcut }
        var seen = Set<String>()
        bundleIDs = (entries.flatMap { $0.scope.bundleIDs } + config.doNotDisturb)
            .filter { seen.insert($0.lowercased()).inserted }

        let matches = candidate.shortcutGroups(in: frontmost).first { $0.shortcut == shortcut }?.entries ?? []
        switch matches.count {
        case 0: outcome = candidate.isQuiet(in: frontmost) ? .quiet : .noMatch
        case 1: outcome = .direct(matches[0])
        default: outcome = .shared(matches)
        }
        if entries.first(where: { $0.id == draft.id })?.enabled == false { inactiveReason = .disabled }
        else if outcome == .quiet { inactiveReason = .quiet }
        else if matches.contains(where: { $0.id == draft.id }) { inactiveReason = nil }
        else { inactiveReason = draft.scope.mode == .include ? .notIncluded : .excluded }
    }
}
