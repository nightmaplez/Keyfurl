/// 设置侧栏查找已配置的键位，保留停用项和受前台作用域限制的直达键。
public enum BindingLookup {
    public struct Match: Identifiable, Sendable {
        public let entry: Entry
        public let groups: [Entry]
        public var id: Entry.ID { entry.id }
        public var path: String { groups.map(\.name).joined(separator: " › ") }
    }

    public static func matches(for shortcut: Shortcut, in config: Config) -> [Match] {
        if !shortcut.modifiers.isEmpty {
            return config.hotkeys.filter { $0.shortcut == shortcut }.map { Match(entry: $0, groups: []) }
        }

        var matches: [Match] = []
        func visit(_ entries: [Entry], groups: [Entry]) {
            for entry in entries {
                if entry.key == shortcut.key { matches.append(Match(entry: entry, groups: groups)) }
                if entry.kind == .group { visit(entry.children, groups: groups + [entry]) }
            }
        }
        visit(config.menu, groups: [])
        return matches
    }
}
