import KeyfurlCore
import SwiftUI

private enum ProfileOperation: String, Identifiable {
    case create, rename, duplicate
    var title: String {
        switch self {
        case .create: tr("新建场景")
        case .rename: tr("重命名场景")
        case .duplicate: tr("复制场景")
        }
    }
    var id: String { rawValue }
}

struct ProfileManager: View {
    let editor: SettingsState
    @State private var operation: ProfileOperation?
    private var config: Config { editor.config }

    var body: some View {
        Card {
            DetailRow(title: tr("当前场景"), subtitle: tr("各自保存菜单和直达快捷键")) {
                OptionPicker(tr("当前场景"), selection: Binding(get: { config.activeProfileID }, set: { editor.model.switchProfile(to: $0) }),
                             options: config.profiles.map { ($0.name, $0.id) }).frame(maxWidth: 164)
                Menu {
                    Button(tr("新建场景…")) { operation = .create }
                    Button(tr("重命名…")) { operation = .rename }
                    Button(tr("复制场景…")) { operation = .duplicate }
                    Divider()
                    Button(tr("删除场景…"), role: .destructive, action: remove)
                        .disabled(config.profiles.count < 2)
                } label: { Image(symbol: "ellipsis.circle", size: 16) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(tr("管理场景")).accessibilityLabel(tr("管理场景"))
            }
        }
        .onChange(of: operation) { _, new in
            editor.editingProfile = new != nil
            if new == nil { editor.model.cloud.resumeIfDeferred() }
        }
        .sheet(item: $operation) { action in
            ProfileNameSheet(editor: editor, operation: action)
        }
    }

    private func remove() {
        guard let profile = config.activeProfile, config.profiles.count > 1,
              editor.confirm(tr("删除「\(profile.name)」？"), message: tr("此场景的全部菜单和直达快捷键将被移除。"), action: tr("删除"))
        else { return }
        var next = config
        do {
            try next.removeProfile(profile.id)
            if editor.model.commit(next) { editor.resetAfterReplacement() }
        } catch { editor.model.errorMessage = error.localizedDescription }
    }
}

private struct ProfileNameSheet: View {
    let editor: SettingsState
    let operation: ProfileOperation
    let sourceID: UUID
    @State private var name: String
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(editor: SettingsState, operation: ProfileOperation) {
        self.editor = editor
        self.operation = operation
        self.sourceID = editor.config.activeProfileID
        let current = editor.config.activeProfile?.name ?? ""
        _name = State(initialValue: operation == .create ? "" : operation == .rename ? current : current + tr(" 副本"))
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var issue: String? {
        do { try editor.config.checkProfileName(trimmed, excluding: operation == .rename ? sourceID : nil); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(operation.title).font(.system(size: 17, weight: .semibold))
            TextField(tr("场景名称"), text: $name).focused($focused)
                .onChange(of: name) { _, _ in failure = nil }
            if let message = failure ?? (name.isEmpty ? nil : issue) {
                Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("保存"), action: save).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).disabled(issue != nil)
            }
        }.padding(24).frame(width: 360).controlSize(.large)
        .onAppear { focused = true }
    }

    private func save() {
        var next = editor.config
        do {
            switch operation {
            case .create: try next.createProfile(name: trimmed)
            case .rename: try next.renameProfile(sourceID, to: trimmed)
            case .duplicate: try next.createProfile(name: trimmed, copying: sourceID)
            }
            if editor.model.commit(next) {
                editor.resetAfterReplacement()
                dismiss()
            } else {
                failure = editor.model.errorMessage
                editor.model.errorMessage = nil
            }
        } catch { failure = error.localizedDescription }
    }
}
