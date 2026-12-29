import KeyfurlCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceEditor: View {
    @Bindable var editor: SettingsState
    @State private var expanded: UUID?
    @State private var picking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var targets: [WorkspaceTarget] { editor.draft.targets }
    private var isFull: Bool { targets.count >= WorkspaceTarget.limit }
    private var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.17, bounce: 0.1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(tr("打开顺序")).font(.system(size: 13, weight: .semibold))
                Text("\(targets.count) / \(WorkspaceTarget.limit)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(tr("从已有动作添加")) { picking = true }
                    .fixedSize().disabled(isFull)
                    .help(tr("按勾选顺序复制为独立目标，之后的修改互不影响"))
                    .popover(isPresented: $picking) {
                        WorkspacePicker(editor: editor, add: copyTargets).id(editor.draftRevision)
                    }
                Menu {
                    ForEach(WorkspaceTarget.Kind.allCases, id: \.self) { kind in
                        Button { append(kind) } label: {
                            Label(kind == .application ? tr("应用") : kind == .website ? tr("网页") : tr("文件或文件夹"),
                                  systemImage: kind.entryKind.symbol)
                        }
                    }
                } label: { Label(tr("添加目标"), systemImage: "plus") }
                .fixedSize().disabled(isFull)
            }.padding(.horizontal, 4)
            Card {
                if targets.isEmpty {
                    Label(tr("拖入应用、网页或文件，按列表顺序依次打开。"), systemImage: "square.grid.2x2")
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 20)
                }
                ForEach($editor.draft.targets) { $target in
                    if targets.first?.id != target.id { Divider() }
                    WorkspaceRow(editor: editor, target: $target, expanded: $expanded)
                }
            }
            .modifier(TargetDrop(editor: editor, destination: .workspace))
            if !targets.isEmpty, let issue = ConfigStore.targetIssue(for: editor.draft) {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if targets.count > 1 {
                Text(tr("拖动左侧手柄排序。目标失效时将跳过并汇总提示。"))
                    .font(.callout).foregroundStyle(.secondary).padding(.leading, 4)
            }
        }
    }

    private func copyTargets(_ ids: [UUID]) -> Bool {
        withAnimation(motion) {
            guard editor.draft.appendTargets(copying: ids, from: editor.config) else { return false }
            expanded = nil
            return true
        }
    }

    private func append(_ kind: WorkspaceTarget.Kind) {
        guard !isFull else { return }
        var target = WorkspaceTarget(kind: kind, value: "")
        if kind != .website {
            guard let selected = editor.pickLocalTarget(target.entry) else { return }
            target.value = selected.value
        }
        withAnimation(motion) {
            editor.draft.targets.append(target)
            expanded = nil
        }
    }
}

private struct WorkspacePicker: View {
    let editor: SettingsState
    let add: ([UUID]) -> Bool
    @State private var selection = WorkspaceSelection()
    @State private var failed = false
    @FocusState private var searching: Bool
    @Environment(\.dismiss) private var dismiss
    private var remaining: Int { selection.remaining(after: editor.draft.targets) }

    var body: some View {
        let candidates = selection.candidates(in: editor.config, excluding: editor.draft.targets) { $0.symbols.joined() }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(symbol: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("搜索名称、分组、快捷键或目标"), text: $selection.query)
                    .textFieldStyle(.plain).focused($searching)
                if !selection.query.isEmpty {
                    IconButton(symbol: "xmark.circle.fill", title: tr("清除搜索")) { selection.query = "" }
                }
            }.frame(height: 24)
            Divider()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(candidates) { candidate in row(candidate) }
                }
            }
            .frame(height: 268)
            .overlay {
                if candidates.isEmpty {
                    Text(selection.query.isEmpty ? tr("当前场景没有可添加的动作") : tr("没有匹配的可添加动作"))
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            if failed {
                Label(tr("未能添加，请重新选择动作。"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Text(tr("按勾选顺序添加，还可选 \(remaining) 项"))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("添加 \(selection.ids.count) 项")) {
                    if add(selection.ids) { dismiss() } else { failed = true }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(selection.ids.isEmpty)
            }
        }
        .padding(16).frame(width: 424)
        .onAppear { searching = true }
        .onChange(of: editor.draft.targets) { _, targets in
            selection.reconcile(in: editor.config, excluding: targets)
        }
    }

    private func row(_ candidate: WorkspaceCandidate) -> some View {
        let entry = candidate.entry
        let source = candidate.source
        let hint = candidate.hint
        // 网站摘要独占次行，长主机优先保留末尾的浏览器选项。
        let (subtitle, detail) = entry.kind == .website ? (source, hint) : (hint, source)
        let index = selection.ids.firstIndex(of: candidate.id)
        let order = index.map { tr("，第 \($0 + 1) 项") } ?? ""
        return Toggle(isOn: Binding(get: { index != nil }, set: { _ in
            selection.toggle(candidate.id)
            failed = false
        })) {
            HStack(spacing: 8) {
                Image(symbol: entry.kind.symbol).frame(width: 20)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.name).fontWeight(.medium)
                        Text(subtitle).foregroundStyle(.secondary).truncationMode(.middle).help(subtitle)
                    }
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .truncationMode(entry.kind == .website ? .head : .middle).help(detail)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if let index {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(Color.accentColor)
                }
            }.frame(height: 48).contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(tr("\(entry.name)，\(hint)，\(source)\(order)"))
        .disabled(index == nil && remaining == 0)
    }
}

private struct WorkspaceRow: View {
    let editor: SettingsState
    @Binding var target: WorkspaceTarget
    @Binding var expanded: UUID?
    @State private var highlighted = false
    @FocusState private var focus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.17, bounce: 0.1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(symbol: "line.3.horizontal", size: 11).foregroundStyle(.secondary)
                    .frame(width: 20, height: 32).contentShape(Rectangle())
                    .draggable("keyfurl-target:" + target.id.uuidString)
                    .help(tr("拖动排序")).accessibilityLabel(tr("拖动排序"))
                EntryIcon(entry: target.entry, size: 24, loadWebsite: false)
                if target.kind == .website {
                    TextField("example.com", text: $target.value).textFieldStyle(.plain)
                        .focused($focus).onAppear { if target.value.isEmpty { focus = true } }
                    Button {
                        withAnimation(motion) { expanded = expanded == target.id ? nil : target.id }
                    } label: {
                        HStack(spacing: 4) {
                            if target.privateBrowsing { Image(symbol: "lock") }
                            Text(target.browser?.name ?? tr("默认浏览器")).font(.callout).lineLimit(1)
                            Image(symbol: expanded == target.id ? "chevron.up" : "chevron.down", size: 10)
                        }
                    }.buttonStyle(.plain).foregroundStyle(.secondary).help(target.browserProfile ?? tr("选择浏览器"))
                } else {
                    Text(target.title).lineLimit(1).truncationMode(.middle).help(target.value)
                    Spacer(minLength: 0)
                    Button(tr("更换…")) {
                        if let replacement = editor.pickLocalTarget(target.entry) { target.value = replacement.value }
                    }.font(.callout)
                }
                IconButton(symbol: "minus.circle", title: tr("移除目标")) {
                    let id = target.id
                    withAnimation(motion) {
                        if expanded == id { expanded = nil }
                        editor.draft.targets.removeAll { $0.id == id }
                    }
                }.foregroundStyle(.secondary)
            }.frame(minHeight: 52)
            if target.kind == .website, expanded == target.id {
                BrowserPicker(browser: $target.browser, profile: $target.browserProfile, privateBrowsing: $target.privateBrowsing)
                    .padding(.leading, 28)
            }
        }
        .background(Color.accentColor.opacity(highlighted ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
        .onDrop(of: [UTType.fileURL, .url, .plainText], isTargeted: $highlighted) { providers in
            if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
                return editor.receiveDrop(providers, at: .workspace)
            }
            guard let provider = providers.first, provider.canLoadObject(ofClass: NSString.self) else { return false }
            let destination = target.id
            let revision = editor.draftRevision
            provider.loadObject(ofClass: NSString.self) { value, _ in
                let prefix = "keyfurl-target:"
                guard let text = value as? String, text.hasPrefix(prefix),
                      let from = UUID(uuidString: String(text.dropFirst(prefix.count))) else { return }
                Task { @MainActor in
                    guard editor.draftRevision == revision else { return }
                    withAnimation(motion) { _ = editor.draft.moveTarget(from, to: destination) }
                }
            }
            return true
        }
        .accessibilityAction(named: tr("上移")) { shift(-1) }
        .accessibilityAction(named: tr("下移")) { shift(1) }
    }

    private func shift(_ offset: Int) {
        let list = editor.draft.targets
        guard let index = list.firstIndex(where: { $0.id == target.id }), list.indices.contains(index + offset) else { return }
        let id = target.id
        withAnimation(motion) { _ = editor.draft.moveTarget(id, to: list[index + offset].id) }
    }
}
