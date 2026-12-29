import AppKit
import KeyfurlCore
import SwiftUI

struct ModifierPreferences: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailRow(title: tr("双击修饰键"), subtitle: tr("额外展开引导菜单，保留原组合键")) {
                OptionPicker(tr("双击修饰键"), selection: Binding(get: { model.config.doubleTap }, set: { value in
                    var next = model.config
                    next.doubleTap = value
                    model.commit(next)
                }), options: [(tr("关闭"), nil)] + LeaderModifier.allCases.map { ($0.title, Optional($0)) }).fixedSize()
            }
            if model.config.doubleTap != nil {
                if !model.permissions.trusted {
                    Label(tr("需要辅助功能授权，原引导键仍可用。"), systemImage: "accessibility")
                        .font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
                } else if model.gestureUnavailable {
                    HStack {
                        Text(tr("安全输入或系统限制使双击暂不可用。"))
                        Button(tr("重试")) { model.refreshHotkeys() }.buttonStyle(.link)
                    }.font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
                } else {
                    Text(tr("400 毫秒内双击同一侧，按下其他键即取消。"))
                        .font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
                }
            }
            Text(tr("Hyper 可直接录制 ⌃⌥⇧⌘ 加主键。为避免异常退出后键位改变，Keyfurl 保留 Caps Lock 原有功能。"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        }
    }
}

struct ScopeEditor: View {
    @Bindable var editor: SettingsState

    var body: some View {
        DetailRow(title: tr("生效范围")) {
            OptionPicker(tr("生效范围"), selection: Binding(get: { editor.draft.scope.mode }, set: { mode in
                if mode == .global { editor.draft.scope = .global }
                else { editor.draft.scope.mode = mode }
            }), options: [(tr("全局"), .global), (tr("仅在指定应用"), .include), (tr("排除指定应用"), .exclude)]).fixedSize()
        }
        if editor.draft.scope.mode != .global {
            ApplicationList(editor: editor, ids: $editor.draft.scope.bundleIDs, required: true)
        }
        ShortcutPreviewSection(editor: editor)
    }
}

struct ShortcutPreviewSection: View {
    let editor: SettingsState
    @State private var frontmost: String?

    var body: some View {
        if editor.canPreviewShortcut,
           let preview = ShortcutPreview(draft: editor.draft, parent: editor.parent, in: editor.config, frontmost: frontmost) {
            Divider()
            DetailRow(title: tr("前台应用预演")) {
                OptionPicker(tr("预演前台应用"), selection: $frontmost,
                             options: [(tr("其他应用"), nil)] + preview.bundleIDs.map { ($0, Optional($0)) })
                    .frame(maxWidth: 240, alignment: .trailing)
                    .disabled(preview.bundleIDs.isEmpty)
                    .onChange(of: preview.bundleIDs, initial: true) { _, ids in
                        if let selected = frontmost {
                            frontmost = ids.first { $0.caseInsensitiveCompare(selected) == .orderedSame }
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                switch preview.outcome {
                case .quiet:
                    Text(tr("前台应用在免打扰名单中，所有快捷键均暂停。"))
                case .noMatch:
                    Text(tr("不会触发任何动作"))
                case .direct(let entry):
                    Text(entry.kind == .group ? tr("打开分组「\(displayName(entry))」") : tr("直接触发「\(displayName(entry))」"))
                case .shared(let entries):
                    Label(tr("弹出选择面板（\(entries.count) 项）"), systemImage: "square.stack")
                    ForEach(entries) { entry in
                        Text(displayName(entry) + (entry.id == editor.draft.id ? tr("（当前动作）") : ""))
                            .lineLimit(1).truncationMode(.middle).padding(.leading, 20)
                    }
                }
                if let message = explanation(preview.inactiveReason) {
                    Text(message).foregroundStyle(.secondary)
                }
                Text(tr("仅按配置规则预演，不代表系统热键注册一定成功。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        }
    }

    private func displayName(_ entry: Entry) -> String {
        entry.name.isEmpty ? tr("未命名动作") : entry.name
    }

    private func explanation(_ reason: ShortcutPreview.InactiveReason?) -> String? {
        switch reason {
        case .disabled: tr("当前项目或上级分组已停用。")
        case .notIncluded: tr("前台应用不在当前动作的包含名单中。")
        case .excluded: tr("前台应用在当前动作的排除名单中。")
        case .quiet, nil: nil
        }
    }
}

struct QuietApplications: View {
    let editor: SettingsState
    private var ids: Binding<[String]> {
        Binding(get: { editor.config.doNotDisturb }, set: { value in
            var next = editor.config
            next.doNotDisturb = value
            editor.model.commit(next)
        })
    }

    var body: some View {
        Card {
            DetailRow(title: tr("免打扰应用"), subtitle: tr("在这些应用处于前台时自动暂停所有快捷键")) {
                AddApplications(editor: editor, ids: ids)
            }
            if !ids.wrappedValue.isEmpty {
                Divider()
                ApplicationList(editor: editor, ids: ids, required: false)
            }
        }
    }
}

private struct AddApplications: View {
    let editor: SettingsState
    @Binding var ids: [String]

    var body: some View {
        Button {
            let next = editor.chooseApplications(addingTo: ids)
            if next != ids { ids = next }
        } label: { Label(tr("添加应用…"), systemImage: "plus") }
        .disabled(ids.count >= ApplicationScope.maximumApplications)
    }
}

private struct ApplicationList: View {
    let editor: SettingsState
    @Binding var ids: [String]
    let required: Bool

    var body: some View {
        VStack(spacing: 4) {
            ForEach(ids, id: \.self) { id in
                HStack(spacing: 8) {
                    AppLabel(id: id)
                    Spacer(minLength: 0)
                    IconButton(symbol: "minus.circle", title: tr("移除应用")) { ids.removeAll { $0 == id } }
                        .foregroundStyle(.secondary)
                }.frame(minHeight: 36)
            }
            if required {
                HStack {
                    if ids.isEmpty { Text(tr("请至少选择一个应用。")).font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    AddApplications(editor: editor, ids: $ids)
                }
            }
        }.padding(.bottom, 12).padding(.top, 4)
    }
}

private struct AppLabel: View {
    let id: String
    @State private var app: Entry?

    var body: some View {
        HStack(spacing: 8) {
            if let app {
                EntryIcon(entry: app)
                Text(app.name).lineLimit(1)
            } else {
                Image(symbol: "app.dashed").frame(width: 24)
                Text(id).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
        }
        .help(id)
        .task(id: id) {
            let selected = await Task.detached(priority: .utility) { () -> Entry? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                let name = FileManager.default.displayName(atPath: url.path)
                return Entry(name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, kind: .application, value: url.path)
            }.value
            if !Task.isCancelled { app = selected }
        }
    }
}
