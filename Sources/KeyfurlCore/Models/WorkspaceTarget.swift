import Foundation

public enum ApplicationMode: String, Codable, Sendable {
    case toggle, quickPeek
}

/// 工作区只保存可打开的叶子目标，不具备触发器、切换行为或嵌套能力。
public struct WorkspaceTarget: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case application, website, file

        public var entryKind: EntryKind {
            switch self {
            case .application: .application
            case .website: .website
            case .file: .file
            }
        }
    }

    public static let limit = 12
    public var id: UUID
    public var kind: Kind
    public var value: String
    public var browser: WebBrowser?
    public var browserProfile: String?
    public var privateBrowsing: Bool

    public init(id: UUID = UUID(), kind: Kind, value: String, browser: WebBrowser? = nil,
                browserProfile: String? = nil, privateBrowsing: Bool = false) {
        self.id = id
        self.kind = kind
        self.value = value
        self.browser = browser
        self.browserProfile = browserProfile
        self.privateBrowsing = privateBrowsing
    }

    var hasPlaceholder: Bool {
        guard kind == .website else { return false }
        let address = value.unicodeScalars.prefix { $0 != "#" }
        return QuerySource.allCases.contains { address.contains($0.token.unicodeScalars) }
    }

    public var title: String {
        if kind == .website { return URLNormalizer.fixedHost(value) ?? tr("网站") }
        let component = (value as NSString).lastPathComponent
        return kind == .application ? (component as NSString).deletingPathExtension : component
    }

    public var entry: Entry {
        Entry(id: id, name: title, kind: kind.entryKind, value: value, browser: browser,
              browserProfile: browserProfile, privateBrowsing: privateBrowsing)
    }

    fileprivate enum Destination: Hashable {
        case local(Kind, String)
        case website(String, WebBrowser?, String?, Bool)
    }

    // 仅在复制时比较规范化目标，不改写配置，也不访问本机路径。
    fileprivate var destination: Destination {
        if kind == .website {
            return .website(websiteKey, browser, browserProfile, privateBrowsing)
        }
        return .local(kind, URL(filePath: value, directoryHint: .notDirectory).standardizedFileURL.path)
    }

    private var websiteKey: String {
        guard let url = URLNormalizer.normalize(value),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return value }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        return parts.string ?? value
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, value, browser, browserProfile, privateBrowsing
    }

    private enum Forbidden: String, CodingKey, CaseIterable {
        case children, targets, shortcut, key, query, applicationMode, cycleWindows, arguments, command, script, scope
    }

    public init(from decoder: Decoder) throws {
        let extra = try decoder.container(keyedBy: Forbidden.self)
        guard !Forbidden.allCases.contains(where: extra.contains) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "工作区仅允许普通目标。"))
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        kind = try fields.decode(Kind.self, forKey: .kind)
        value = try fields.decode(String.self, forKey: .value)
        if kind == .website { value = try decoder.migrateWebsitePath(value) }
        browser = try fields.decodeIfPresent(WebBrowser.self, forKey: .browser)
        browserProfile = try fields.decodeIfPresent(String.self, forKey: .browserProfile)
        privateBrowsing = try fields.decodeIfPresent(Bool.self, forKey: .privateBrowsing) ?? false
    }
}

public struct WorkspaceCandidate: Identifiable, Sendable {
    public let entry: Entry
    public var id: UUID { entry.id }
    fileprivate let sourceComponents: [String]

    // 同组动作共享祖先名称，只为显示的行拼接路径。
    public var source: String { sourceComponents.joined(separator: " › ") }
    public var hint: String {
        if entry.kind == .website { return entry.paletteDetail ?? tr("网站") }
        return (entry.value as NSString).lastPathComponent
    }
}

/// 弹出列表只记录来源 ID。筛选不改变勾选顺序，关闭时可直接丢弃。
public struct WorkspaceSelection: Sendable {
    public var query = ""
    public private(set) var ids: [UUID] = []

    public init() {}

    public mutating func toggle(_ id: UUID) {
        if let index = ids.firstIndex(of: id) { ids.remove(at: index) }
        else { ids.append(id) }
    }

    public func remaining(after targets: [WorkspaceTarget]) -> Int {
        max(0, WorkspaceTarget.limit - targets.count - ids.count)
    }

    /// 草稿增删目标时按原勾选顺序保留仍可添加的项，不受当前搜索词影响。
    public mutating func reconcile(in config: Config, excluding targets: [WorkspaceTarget]) {
        var occupied = Set(targets.map(\.destination))
        let valid = ids.filter { id in
            guard let target = config.workspaceSource(id)?.workspaceTarget else { return false }
            return occupied.insert(target.destination).inserted
        }
        ids = Array(valid.prefix(max(0, WorkspaceTarget.limit - targets.count)))
    }

    /// 按侧栏顺序展开当前场景的菜单，再列出直达动作。祖先已命中的词无需在子树中重复匹配。
    public func candidates(in config: Config, excluding targets: [WorkspaceTarget] = [],
                           shortcutLabel: (Shortcut) -> String = { KeyMap.label(for: $0.key) }) -> [WorkspaceCandidate] {
        var result = [WorkspaceCandidate]()
        let existing = Set(targets.map(\.destination))
        let selected = Set(ids.compactMap { config.workspaceSource($0)?.workspaceTarget?.destination })
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func collect(_ entries: [Entry], groups: [String], matching words: [String]) {
            for entry in entries {
                if entry.kind == .group {
                    guard entry.enabled else { continue }
                    let rest = words.filter { !entry.name.localizedStandardContains($0) }
                    collect(entry.children, groups: groups + [entry.name], matching: rest)
                    continue
                }
                guard let target = entry.workspaceTarget else { continue }
                let label = entry.shortcut.map { tr("直达 ") + shortcutLabel($0) } ?? (groups.isEmpty ? tr("引导键菜单") : nil)
                guard words.allSatisfy({ word in
                    entry.name.localizedStandardContains(word) || entry.value.localizedStandardContains(word)
                        || label?.localizedStandardContains(word) == true
                }) else { continue }
                // 保留勾选的来源以便取消，隐藏指向同一目标的其他来源。
                let destination = target.destination
                guard !existing.contains(destination),
                      ids.contains(entry.id) || !selected.contains(destination) else { continue }
                result.append(WorkspaceCandidate(entry: entry, sourceComponents: label.map { [$0] } ?? groups))
            }
        }
        collect(config.menu, groups: [], matching: words)
        collect(config.hotkeys, groups: [], matching: words)
        return result
    }
}

private extension Config {
    func workspaceSource(_ id: UUID) -> Entry? {
        let path = path(to: id)
        return path.dropLast().allSatisfy(\.enabled) ? path.last : nil
    }
}

public extension Entry {
    fileprivate var workspaceTarget: WorkspaceTarget? {
        guard enabled, scope == .global, query == nil,
              let targetKind = WorkspaceTarget.Kind.allCases.first(where: { $0.entryKind == kind }) else { return nil }
        var target = WorkspaceTarget(id: id, kind: targetKind, value: value)
        if targetKind == .website {
            target.browser = browser
            target.browserProfile = browserProfile
            target.privateBrowsing = privateBrowsing
        }
        return target.hasPlaceholder ? nil : target
    }

    /// 每次添加都创建独立目标，只复制打开目标所需的字段。
    private mutating func appendTarget(copying source: Entry) -> Bool {
        guard var target = source.workspaceTarget else { return false }
        let destination = target.destination
        guard !targets.contains(where: { $0.destination == destination }) else { return false }
        target.id = UUID()
        targets.append(target)
        return true
    }

    /// 确认时在当前场景重新解析勾选项，整批成功后才替换草稿目标。
    mutating func appendTargets(copying ids: [UUID], from config: Config) -> Bool {
        guard kind == .workspace, !ids.isEmpty, ids.count <= WorkspaceTarget.limit - targets.count else { return false }
        var copy = self
        for id in ids {
            guard let source = config.workspaceSource(id), copy.appendTarget(copying: source) else { return false }
        }
        targets = copy.targets
        return true
    }

    /// 拖入目标已在入口核验真实路径；按拖入次序保留可用项，单项失败不影响其余项。
    mutating func appendDroppedTargets(_ results: [Result<Entry, Error>]) -> String? {
        guard kind == .workspace else { return nil }
        let start = targets.count
        var duplicates = 0, excess = 0, invalid = 0
        var reason: String?
        var occupied = Set(targets.map(\.destination))
        for result in results {
            do {
                let entry = try result.get()
                guard var target = entry.workspaceTarget else {
                    throw TargetError(tr("工作区网址不能包含动态占位符。"))
                }
                guard occupied.insert(target.destination).inserted else { duplicates += 1; continue }
                guard targets.count < WorkspaceTarget.limit else { excess += 1; continue }
                target.id = UUID()
                targets.append(target)
            } catch {
                invalid += 1
                if reason == nil { reason = error.localizedDescription }
            }
        }
        guard invalid + duplicates + excess > 0 else { return nil }
        return tr("已添加 \(targets.count - start) 项，跳过无效 \(invalid) 项、重复 \(duplicates) 项、超限 \(excess) 项。") + (reason ?? "")
    }

    /// 只移动当前工作区内已有的目标，外部拖放的数据不能增加新路径。
    mutating func moveTarget(_ source: UUID, to destination: UUID) -> Bool {
        guard kind == .workspace, source != destination,
              let from = targets.firstIndex(where: { $0.id == source }),
              let to = targets.firstIndex(where: { $0.id == destination }) else { return false }
        let target = targets.remove(at: from)
        targets.insert(target, at: to)
        return true
    }
}

public struct WorkspaceReport: Equatable, Sendable {
    public private(set) var failures = [String]()

    public init() {}

    public mutating func failed(_ target: WorkspaceTarget, at index: Int) {
        let title = target.title.components(separatedBy: .newlines).joined(separator: " ")
        failures.append(tr("第\(index + 1)项「\(String(title.prefix(22)))」"))
    }

    public var message: String? {
        guard !failures.isEmpty else { return nil }
        let summary = failures.prefix(2).joined(separator: tr("、"))
        return tr("\(failures.count) 个目标未能打开，\(summary)") + (failures.count > 2 ? tr("等。") : tr("。"))
    }
}
