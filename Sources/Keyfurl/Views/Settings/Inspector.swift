import SwiftUI
import KeyfurlCore

// 固定卡片和行容器的类型，避免为每种表单重复实例化相同的布局、描边与阴影。
struct Card: View {
    private let content: AnyView
    @Environment(\.colorScheme) private var scheme

    init<Content: View>(@ViewBuilder content: () -> Content) {
        self.content = AnyView(content())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(scheme == .dark ? 0.045 : 0.82))
                    .shadow(color: .black.opacity(0.035), radius: 3, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.65)
            }
    }
}

struct DetailRow: View {
    private let title: String
    private let subtitle: String?
    private let content: AnyView

    init<Content: View>(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = AnyView(content())
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(minWidth: 64, alignment: .leading)
            Spacer(minLength: 0)
            content
        }
        .padding(.vertical, 12).frame(minHeight: 52)
    }
}

private struct GroupOption: Identifiable {
    let id: UUID
    let title: String
}

struct Inspector: View {
    @Bindable var editor: SettingsState
    private var item: Entry { editor.draft }
    private var leader: Bool { editor.page == .leader }
    private var heading: String {
        if leader { return tr("引导键") }
        if item.name.isEmpty {
            guard editor.isNew else { return item.kind.title }
            switch item.kind {
            case .group: return tr("新建分组")
            case .website: return tr("添加网站")
            case .application: return tr("添加应用")
            case .file: return tr("添加文件或文件夹")
            case .workspace: return tr("新建工作区")
            }
        }
        return item.name
    }
    private var parentNames: [String] {
        if let parent = editor.parent { return editor.config.path(to: parent).map(\.name) }
        return []
    }
    private var context: String {
        if leader { return tr("键盘快捷键") }
        if editor.global { return tr("直达快捷键") }
        return ([tr("引导键菜单")] + parentNames).joined(separator: "  /  ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(context).lineLimit(1).truncationMode(.head)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                if !leader && !editor.isNew {
                    IconButton(symbol: "trash", title: tr("删除项目")) { editor.remove(item) }.foregroundStyle(.secondary)
                }
            }
            .frame(height: 32).padding(.horizontal, 32).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if !leader { properties }
                    if !leader && item.kind == .workspace { WorkspaceEditor(editor: editor) }
                    binding
                    if !leader && item.kind == .group { members }
                }
                .frame(maxWidth: 672, alignment: .leading)
                .padding(.horizontal, 32).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            if editor.dirty || editor.recordingIssue != nil {
                Divider()
                HStack(spacing: 12) {
                    Text(editor.isNew && !leader ? tr("新建项目") : tr("更改尚未保存")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("取消")) { editor.cancelChanges() }
                    Button(tr("保存")) { editor.save() }
                        .keyboardShortcut("s", modifiers: .command)
                        .buttonStyle(.borderedProminent).disabled(!editor.canSave)
                }
                .controlSize(.large)
                .padding(.horizontal, 32).padding(.vertical, 16)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            if leader {
                Image(nsImage: Brand.logo).resizable().frame(width: 64, height: 64)
            } else {
                EntryIcon(entry: item, size: 60, loadWebsite: !editor.dirty)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(heading).font(.system(size: 24, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if leader {
                    Text(tr("展开菜单，然后逐级按键选择。")).foregroundStyle(.secondary)
                } else {
                    Text(item.kind.title + (item.enabled ? "" : tr("  ·  已停用"))).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if leader {
                Button(tr("预览菜单")) { editor.model.showHUD(preview: editor.leader) }
                    .disabled(editor.model.recording || editor.bindingIssue != nil)
            } else if item.kind == .group, !editor.isNew {
                CreateMenu(editor: editor, parent: item.id, compact: false)
            } else if item.kind != .group {
                Button { editor.test(item) } label: { Label(tr("立即测试"), systemImage: "play.fill") }
                    .disabled(editor.testTarget(for: item) == nil)
            }
        }
        .controlSize(.large).padding(.bottom, 4)
    }

    private var properties: some View {
        Card {
            DetailRow(title: tr("名称")) {
                TextField(tr("输入显示名称"), text: $editor.draft.name)
                    .multilineTextAlignment(.trailing).textFieldStyle(.plain)
                    .frame(minWidth: 160, maxWidth: .infinity)
            }
            if item.kind != .group && item.kind != .workspace {
                Divider()
                target
                if item.kind == .application { applicationOptions }
            }
            Divider()
            IconField(editor: editor)
            Divider()
            DetailRow(title: tr("启用")) { Toggle(tr("启用"), isOn: $editor.draft.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small) }
        }
    }

    @ViewBuilder private var applicationOptions: some View {
        if editor.global {
            Divider()
            DetailRow(title: tr("触发行为")) {
                Picker(tr("触发行为"), selection: Binding(get: { item.applicationMode }, set: { mode in
                    editor.draft.applicationMode = mode
                    if mode == .quickPeek { editor.draft.cycleWindows = false }
                })) {
                    Text(tr("智能切换")).tag(ApplicationMode.toggle)
                    Text(tr("按住预览")).tag(ApplicationMode.quickPeek)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 220)
            }
        }
        if item.applicationMode == .toggle {
            Divider()
            DetailRow(title: tr("同应用多窗口轮换"), subtitle: editor.model.permissions.trusted
                      ? tr("只有一个普通窗口时，再按一次隐藏应用") : tr("需要辅助功能权限，未授权时仍可切换应用")) {
                Toggle(tr("同应用多窗口轮换"), isOn: $editor.draft.cycleWindows)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        } else {
            Text(editor.sharingHint == nil ? tr("按住组合键预览，松开返回。轻点不会触发。")
                 : tr("按住组合键并点选此项可预览，松开后再选择则直接打开。"))
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 12)
        }
    }

    @ViewBuilder private var target: some View {
        if item.kind == .website {
            WebsiteFields(entry: $editor.draft, draftRevision: editor.draftRevision)
        } else {
            DetailRow(title: item.kind == .application ? tr("应用") : tr("目标")) {
                HStack(spacing: 12) {
                    if !item.value.isEmpty {
                        Text((item.value as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.value)
                    }
                    Button(tr("选择…")) { editor.chooseTarget() }
                }
            }
        }
    }

    private var binding: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("触发方式")).font(.system(size: 13, weight: .semibold)).padding(.leading, 4)
            Card {
                if !leader && item.kind != .group {
                    DetailRow(title: tr("绑定类型"), subtitle: editor.conversionIssue) {
                        Picker(tr("绑定类型"), selection: $editor.global) {
                            Text(tr("引导键菜单")).tag(false)
                            Text(tr("直达快捷键")).tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 220)
                        .disabled(editor.conversionIssue != nil || editor.model.recording)
                        .onChange(of: editor.model.systemShortcuts) { editor.checkConversion() }
                    }
                    Divider()
                }
                if !leader && !editor.global {
                    DetailRow(title: tr("所在分组")) {
                        OptionPicker(tr("所在分组"), selection: $editor.parent, options: [(tr("引导键菜单"), nil)] +
                                     groups(editor.config.menu).map { ($0.title, Optional($0.id)) })
                            .frame(maxWidth: 260, alignment: .trailing)
                    }
                    Divider()
                }
                DetailRow(title: leader ? tr("全局引导键") : editor.global ? tr("直达快捷键") : tr("菜单按键"),
                          subtitle: editor.model.recording ? tr("按 Esc 取消录制") : leader || editor.global ? tr("点击右侧录制组合键") : tr("点击右侧录制单键")) {
                    Recorder(editor: editor)
                }
                if !leader && item.kind == .group {
                    Divider()
                    DetailRow(title: tr("直达快捷键"), subtitle: tr("可选，直接打开此分组")) {
                        HStack(spacing: 8) {
                            Recorder(editor: editor, groupShortcut: true)
                            if item.shortcut != nil {
                                IconButton(symbol: "xmark.circle", title: tr("清除直达快捷键")) {
                                    editor.draft.shortcut = nil
                                    editor.recordingIssue = nil
                                }.disabled(editor.model.recording)
                            }
                        }
                    }
                }
                if let issue = editor.bindingIssue {
                    VStack(alignment: .leading, spacing: 8) {
                        warning(issue)
                        if let sibling = editor.swapCandidate {
                            Button(tr("与「\(sibling.name)」交换按键")) { editor.swapSiblingKey() }
                                .buttonStyle(.link).lineLimit(1).truncationMode(.middle)
                        }
                    }.padding(.bottom, 12)
                } else if let hint = editor.swapHint {
                    Label(hint, systemImage: "arrow.left.arrow.right")
                        .font(.callout).foregroundStyle(.secondary).padding(.bottom, 12)
                } else if !leader, let issue = editor.conversionWarning {
                    warning(tr("已取消转换。\(issue)")).padding(.bottom, 12)
                } else if editor.keepsOccupiedBinding {
                    warning(tr("macOS 已占用这个组合。可保存其他更改，换键后才能使用此快捷键。")).padding(.bottom, 12)
                } else if editor.model.recording && (leader || editor.global) {
                    Text(tr("如果按键触发了系统功能，请先在「系统设置」中关闭对应的快捷键，再重新录制。"))
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
                } else {
                    if let message = editor.shortcutWarning {
                        warning(message).padding(.bottom, 12)
                    }
                    if let message = editor.sharingHint {
                        Label(message, systemImage: "square.stack")
                            .font(.callout).foregroundStyle(.secondary).padding(.bottom, 12)
                    }
                }
                if !leader && (editor.global || item.shortcut != nil) {
                    Divider()
                    ScopeEditor(editor: editor)
                }
            }
            if leader {
                Text(tr("按 ⌫ 返回上一级，按 Esc 或点击菜单外部收起。"))
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            } else if !editor.global {
                ScrollView(.horizontal) { routePreview.padding(.bottom, 4) }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private var routePreview: some View {
        HStack(spacing: 8) {
            Keycaps(symbols: editor.config.leader.symbols, height: 20)
            if let parent = editor.parent {
                ForEach(editor.config.path(to: parent)) { group in
                    Image(symbol: "chevron.right", size: 10)
                    Keycaps(symbols: [KeyMap.label(for: group.key ?? "")], height: 20)
                }
            }
            if let key = item.key {
                Image(symbol: "chevron.right", size: 10)
                Keycaps(symbols: [KeyMap.label(for: key)], height: 20)
            }
        }.foregroundStyle(.secondary).padding(.leading, 4).padding(.top, 4)
    }

    private var members: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("分组项目 · \(item.children.count)")).font(.system(size: 13, weight: .semibold)).padding(.leading, 4)
            if editor.isNew && !item.children.isEmpty {
                Text(tr("保存分组后即可编辑子项。")).font(.callout).foregroundStyle(.secondary).padding(.leading, 4)
            }
            Card {
                if item.children.isEmpty {
                    Text(editor.isNew ? tr("保存分组后即可添加项目。") : tr("点按「添加项目」创建第一个快捷键。"))
                        .foregroundStyle(.secondary).padding(.vertical, 20)
                }
                ForEach(item.children) { entry in
                    if entry.id != item.children.first?.id { Divider() }
                    let open = memberAction(for: entry)
                    let row = HStack(spacing: 12) {
                        EntryIcon(entry: entry, loadWebsite: open != nil)
                        Text(entry.name)
                        Spacer()
                        Keycaps(symbols: [KeyMap.label(for: entry.key ?? "")])
                        if open != nil { Image(symbol: "chevron.right").foregroundStyle(.secondary) }
                    }.frame(height: 48).contentShape(Rectangle())
                    if let open { Button(action: open) { row }.buttonStyle(.plain) }
                    else { row }
                }
            }
        }
    }

    func memberAction(for entry: Entry) -> (() -> Void)? {
        guard !editor.isNew else { return nil }
        return { [editor] in editor.navigate(to: .entry, item: entry) }
    }

    private func groups(_ entries: [Entry], prefix: String = "") -> [GroupOption] {
        var result: [GroupOption] = []
        for entry in entries where entry.kind == .group && entry.id != item.id {
            let title = prefix + entry.name
            result.append(GroupOption(id: entry.id, title: title))
            result += groups(entry.children, prefix: title + " / ")
        }
        return result
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
