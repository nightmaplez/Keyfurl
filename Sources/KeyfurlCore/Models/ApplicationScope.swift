import Foundation

public struct ApplicationScope: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case global, include, exclude
    }

    public var mode: Mode
    public var bundleIDs: [String]
    public static let global = ApplicationScope()
    public static let maximumApplications = 128

    public init(_ mode: Mode = .global, bundleIDs: [String] = []) {
        self.mode = mode
        self.bundleIDs = bundleIDs
    }

    private enum CodingKeys: String, CodingKey { case mode, bundleIDs }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        mode = try fields.decode(Mode.self, forKey: .mode)
        bundleIDs = try fields.decodeIfPresent([String].self, forKey: .bundleIDs) ?? []
    }

    public static func validList(_ ids: [String]) -> Bool {
        guard ids.count <= maximumApplications, Set(ids.map { $0.lowercased() }).count == ids.count else { return false }
        return ids.allSatisfy { id in
            (1...255).contains(id.utf8.count) && !id.hasPrefix(".") && !id.hasSuffix(".") && !id.contains("..")
                && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || $0 == 46 || $0 == 45 || $0 == 95 }
        }
    }

    public var isValid: Bool {
        (mode == .global ? bundleIDs.isEmpty : !bundleIDs.isEmpty) && Self.validList(bundleIDs)
    }

    public func matches(_ frontmost: String?) -> Bool {
        guard mode != .global else { return true }
        let contains = frontmost.map { current in
            let key = current.lowercased()
            return bundleIDs.contains { $0 == current || $0.lowercased() == key }
        } ?? false
        return mode == .include ? contains : !contains
    }

    /// 包含名单是有限集合。两个排除名单之外始终还有其他可能的前台应用。
    public func intersects(_ other: ApplicationScope, excluding quiet: [String] = []) -> Bool {
        guard mode == .include || other.mode == .include else { return true }
        let (limited, comparison) = mode == .include ? (self, other) : (other, self)
        // 使用集合运算，名单较大时也无需逐对比较所有标识符。
        var active = Set(limited.bundleIDs.map { $0.lowercased() })
        for id in quiet { active.remove(id.lowercased()) }
        switch comparison.mode {
        case .global: return !active.isEmpty
        case .include: return comparison.bundleIDs.contains { active.contains($0.lowercased()) }
        case .exclude:
            for id in comparison.bundleIDs { active.remove(id.lowercased()) }
            return !active.isEmpty
        }
    }
}

public extension Config {
    var shortcutEntries: [Entry] { activeProfile?.shortcutEntries ?? [] }

    func isQuiet(in bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return doNotDisturb.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func shortcutGroups(in bundleID: String?) -> [ShortcutGroup] {
        guard !isQuiet(in: bundleID) else { return [] }
        return ConflictPaletteRouter.groups(in: shortcutEntries.filter { $0.scope.matches(bundleID) })
    }

    /// 只重算触发的组合键。作用域变化可能增减同键候选，不能沿用旧的直达或选择顺序。
    func matchesShortcutGroup(_ group: ShortcutGroup, in bundleID: String?) -> Bool {
        guard !isQuiet(in: bundleID) else { return false }
        let candidates = shortcutEntries.filter { $0.shortcut == group.shortcut && $0.scope.matches(bundleID) }
        return ConflictPaletteRouter.groups(in: candidates).first == group
    }
}
