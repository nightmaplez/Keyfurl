import Foundation

public extension Entry {
    /// 直达键可能受前台作用域限制，菜单路径中标明需要手动选择的步骤。
    var menuStepLabel: String { key.map(KeyMap.label(for:)) ?? tr("点选") }
}

/// 只在进入搜索时展开当前场景的菜单，按配置顺序保留同分项。
public struct LeaderSearch: Sendable {
    fileprivate struct Group: Sendable {
        let id: Entry.ID
        let name: String
        let normalized: String
    }

    fileprivate typealias PathMatch = (contains: Bool, remainder: Substring)

    public struct Match: Identifiable, Sendable {
        public let entry: Entry
        public let keySequence: String
        fileprivate let normalized: String
        fileprivate let groups: [Group]
        public var id: Entry.ID { entry.id }

        // 检索时共享祖先名称，只有展示结果行时才拼出完整路径。
        public var path: String { groups.map(\.name).joined(separator: " › ") }

        fileprivate func rank(for word: String, paths: inout [Entry.ID: PathMatch]) -> Int? {
            if normalized == word { return 0 }
            if normalized.hasPrefix(word) { return 1 }
            if normalized.contains(word) { return 2 }

            // 同一分组对每个词只计算一次。保留未匹配的后缀，允许跨分组跳字。
            var path: PathMatch = (false, word[...])
            for group in groups {
                if let cached = paths[group.id] {
                    path = cached
                } else {
                    path.contains = group.normalized.contains(word)
                    if !path.contains { path.remainder = Self.remainder(of: path.remainder, in: group.normalized) }
                    paths[group.id] = path
                }
                if path.contains { return 3 }
            }
            if Self.remainder(of: word[...], in: normalized).isEmpty { return 4 }
            return path.remainder.isEmpty ? 5 : nil
        }

        private static func remainder(of word: Substring, in text: String) -> Substring {
            var rest = word
            for character in text {
                guard let next = rest.first else { break }
                if character == next { rest.removeFirst() }
            }
            return rest
        }
    }

    private let all: [Match]
    public private(set) var results: [Match]

    init(menu: [Entry]) {
        var matches = [Match]()
        func visit(_ entries: [Entry], groups: [Group], keys: [String]) {
            for entry in entries where entry.enabled {
                let sequence = keys + [entry.menuStepLabel]
                let name = entry.name.lowercased()
                if entry.kind == .group {
                    let group = Group(id: entry.id, name: entry.name, normalized: groups.isEmpty ? name : " › " + name)
                    visit(entry.children, groups: groups + [group], keys: sequence)
                } else if entry.key != nil {
                    matches.append(Match(entry: entry, keySequence: sequence.joined(separator: " → "),
                                         normalized: name, groups: groups))
                }
            }
        }
        visit(menu, groups: [], keys: [])
        all = matches
        results = matches
    }

    mutating func filter(_ query: String) {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { results = all; return }
        var ranked = all.map { (item: $0, rank: 0) }
        for word in words {
            var paths = [Entry.ID: PathMatch]()
            ranked = ranked.compactMap { item, rank in
                item.rank(for: word, paths: &paths).map { (item, rank + $0) }
            }
            if ranked.isEmpty { break }
        }
        results = ranked.sorted { $0.rank < $1.rank }.map(\.item)
    }
}
