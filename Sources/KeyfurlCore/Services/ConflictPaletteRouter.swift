import Foundation

public struct ShortcutGroup: Equatable, Sendable {
    public let shortcut: Shortcut
    public fileprivate(set) var entries: [Entry]
}

/// 按配置顺序合并，同一组合只需注册一次。每页重用九个数字，所有条目都能单键选取。
public struct ConflictPaletteRouter: Sendable {
    public static let pageSize = 9
    public let entries: [Entry]
    public private(set) var selection = 0
    public private(set) var isActive = true

    public static func groups(in hotkeys: [Entry]) -> [ShortcutGroup] {
        var result = [ShortcutGroup]()
        var index = [Shortcut: Int]()
        for entry in hotkeys where entry.enabled && entry.kind != .group {
            guard let shortcut = entry.shortcut else { continue }
            if let position = index[shortcut] {
                result[position].entries.append(entry)
            } else {
                index[shortcut] = result.count
                result.append(ShortcutGroup(shortcut: shortcut, entries: [entry]))
            }
        }
        return result
    }

    public init(entries: [Entry]) {
        self.entries = entries.filter { $0.enabled && $0.kind != .group }
    }

    public var page: Int { selection / Self.pageSize }
    public var pageCount: Int { (entries.count + Self.pageSize - 1) / Self.pageSize }
    public var selectedID: UUID? { isActive && !entries.isEmpty ? entries[selection].id : nil }
    public var items: [Entry] {
        guard isActive else { return [] }
        return Array(entries.dropFirst(page * Self.pageSize).prefix(Self.pageSize))
    }

    public func key(for id: UUID) -> String? {
        items.firstIndex { $0.id == id }.map { String($0 + 1) }
    }

    public mutating func handle(_ key: String) -> LeaderResult {
        guard isActive else { return .invalid }
        if key == "escape" {
            isActive = false
            return .cancelled
        }
        guard !entries.isEmpty else { return .invalid }
        switch key {
        case "up", "down":
            selection = (selection + entries.count + (key == "up" ? -1 : 1)) % entries.count
        case "left", "right":
            guard pageCount > 1 else { return .invalid }
            selection = ((page + pageCount + (key == "left" ? -1 : 1)) % pageCount) * Self.pageSize
        case "return", "padenter":
            isActive = false
            return .execute(entries[selection])
        default:
            guard key.utf8.count == 1, let index = Int(key), (1...Self.pageSize).contains(index),
                  index <= items.count else { return .invalid }
            let choice = items[index - 1]
            isActive = false
            return .execute(choice)
        }
        return .changed
    }
}
