import Foundation

public enum ConflictDetector {
    private static let commonUses: [Shortcut: String.LocalizationValue] = [
        .init(key: "q", modifiers: [.command]): "退出应用",
        .init(key: "w", modifiers: [.command]): "关闭窗口",
        .init(key: "h", modifiers: [.command]): "隐藏应用",
        .init(key: "m", modifiers: [.command]): "最小化窗口",
        .init(key: "space", modifiers: [.command]): "聚焦搜索",
        .init(key: "tab", modifiers: [.command]): "切换应用",
        .init(key: "tab", modifiers: [.command, .shift]): "反向切换应用",
        .init(key: "`", modifiers: [.command]): "切换窗口",
        .init(key: "space", modifiers: [.option, .command]): "访达搜索",
        .init(key: "space", modifiers: [.control]): "切换输入法",
        .init(key: "q", modifiers: [.command, .control]): "锁定屏幕",
        .init(key: "q", modifiers: [.command, .shift]): "退出登录",
        .init(key: "3", modifiers: [.command, .shift]): "截取屏幕",
        .init(key: "4", modifiers: [.command, .shift]): "截取选区",
        .init(key: "5", modifiers: [.command, .shift]): "截屏工具"
    ]

    /// 常见用途只供编辑时提醒。当前系统是否占用由 AppKit 层查询。
    public static func warning(for shortcut: Shortcut) -> String? {
        guard let action = commonUses[shortcut] else { return nil }
        return tr("macOS 常用此组合键执行「\(tr(action))」。仍可直接保存。")
    }

    public static func issue(
        for shortcut: Shortcut, in config: Config, excluding id: UUID? = nil, editingLeader: Bool = false
    ) -> String? {
        guard !shortcut.modifiers.isEmpty else { return tr("请同时按住 ⌘、⌥、⌃ 或 ⇧ 中的至少一个键。") }
        guard KeyMap.code(for: shortcut.key) != nil else { return tr("暂不支持该按键，请换一个键。") }
        if !editingLeader && config.leader == shortcut { return tr("这个组合已用作引导键。") }
        if editingLeader, let other = config.profiles.lazy.flatMap(\.shortcutEntries).first(where: { $0.shortcut == shortcut }) {
            return tr("「\(other.name)」已使用这个快捷键。")
        }
        return nil
    }

    public static func sharedEntries(for entry: Entry, in config: Config) -> [Entry] {
        guard let shortcut = entry.shortcut else { return [] }
        return config.shortcutEntries.filter {
            $0.id != entry.id && $0.shortcut == shortcut && entry.scope.intersects($0.scope, excluding: config.doNotDisturb)
        }
    }

    /// 导入或整体替换时不传原配置。本机编辑仅放行同场景、同条目已保存且未重新启用的占用。
    public static func systemConflict(in candidate: Config, occupied: Set<Shortcut>,
                                      existing: Config? = nil) -> Shortcut? {
        if occupied.contains(candidate.leader), candidate.leader != existing?.leader { return candidate.leader }
        for profile in candidate.profiles {
            let previous = existing?.profiles.first { $0.id == profile.id }
            for entry in profile.shortcutEntries {
                guard let shortcut = entry.shortcut, occupied.contains(shortcut) else { continue }
                if !keepsBinding(entry, in: previous) { return shortcut }
            }
        }
        return nil
    }

    /// 保存时 shortcutEntries 已折入祖先状态。草稿需沿拟移入的父组计算相同的有效状态。
    public static func keepsBinding(_ draft: BindingDraft, in config: Config) -> Bool {
        var entry = draft.entry
        if let parent = draft.parent {
            entry.enabled = entry.enabled && config.path(to: parent).allSatisfy(\.enabled)
        }
        return keepsBinding(entry, in: config.activeProfile)
    }

    /// entry 使用 shortcutEntries 的有效启用态，草稿应传入上面的 BindingDraft 重载。
    public static func keepsBinding(_ entry: Entry, in profile: LauncherProfile?) -> Bool {
        guard let original = profile?.shortcutEntries.first(where: { $0.id == entry.id }) else { return false }
        return original.shortcut == entry.shortcut && (original.enabled || !entry.enabled)
    }

    public static func issue(for key: String, among siblings: [Entry], excluding id: UUID? = nil) -> String? {
        guard KeyMap.code(for: key) != nil else { return tr("请选择一个可用的单键，Esc 和 ⌫ 用于导航。") }
        if let other = siblings.first(where: { $0.id != id && $0.key == key }) {
            return tr("同级的「\(other.name)」已使用这个按键。")
        }
        return nil
    }
}
