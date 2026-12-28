/// 只汇总候选配置声明的全局设置、场景和查询来源，不解析运行时的参数值。
public struct ImportPreview: Equatable, Sendable {
    public struct Profile: Equatable, Sendable {
        public let name: String
        public let isActive: Bool
        public let includedApps: [String]
        public let excludedApps: [String]

        fileprivate init(_ profile: LauncherProfile, isActive: Bool) {
            // 作用域属于各条直达键。按名单类型分别汇总，保留标识符首次出现的写法。
            func apps(_ mode: ApplicationScope.Mode) -> [String] {
                var seen = Set<String>()
                return profile.hotkeys.filter { $0.scope.mode == mode }.flatMap { $0.scope.bundleIDs }
                    .filter { seen.insert($0.lowercased()).inserted }
            }
            name = profile.name
            self.isActive = isActive
            includedApps = apps(.include)
            excludedApps = apps(.exclude)
        }
    }

    public struct Destination: Equatable, Sendable {
        public let host: String
        public let sources: [QuerySource]
    }

    public let leader: Shortcut
    public let doubleTap: LeaderModifier?
    public let doNotDisturbCount: Int
    public let doNotDisturbPreview: [String]
    public let profiles: [Profile]
    public let destinations: [Destination]

    public init(_ config: Config) {
        leader = config.leader
        doubleTap = config.doubleTap
        doNotDisturbCount = config.doNotDisturb.count
        // 保留前三项的完整标识符，界面按实际宽度截断，悬停时仍能核对原文。
        doNotDisturbPreview = Array(config.doNotDisturb.prefix(3))
        profiles = config.profiles.map { Profile($0, isActive: $0.id == config.activeProfileID) }

        var byHost = [String: Set<QuerySource>]()
        func scan(_ entries: [Entry]) {
            for entry in entries {
                if entry.kind == .group { scan(entry.children) }
                guard entry.kind == .website, let query = entry.query,
                      let template = try? QueryTemplate(query) else { continue }
                let sources = template.sources.intersection([.clipboard, .selection])
                guard !sources.isEmpty, let host = URLNormalizer.normalize(entry.value)?.host() else { continue }
                byHost[host, default: []].formUnion(sources)
            }
        }

        // 导入会替换所有场景，未选中的场景和停用项也要纳入预览。
        for profile in config.profiles {
            scan(profile.menu)
            scan(profile.hotkeys)
        }
        destinations = byHost.map { host, sources in
            Destination(host: host, sources: QuerySource.allCases.filter(sources.contains))
        }.sorted { $0.host < $1.host }
    }
}
