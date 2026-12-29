import KeyfurlCore
import SwiftUI
import UniformTypeIdentifiers

/// 仅接收访达或浏览器提供的 URL。侧栏的窗口内排序仍由 SidebarDrag 处理。
struct TargetDrop: ViewModifier {
    enum Destination: Equatable {
        case root, group(UUID), direct, workspace
    }

    let editor: SettingsState
    let destination: Destination
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: editor.acceptsExternalDrop ? [UTType.fileURL, .url] : [], isTargeted: $targeted) {
                editor.receiveDrop($0, at: destination)
            }
            .overlay {
                if targeted && editor.acceptsExternalDrop {
                    SidebarDrop.highlight.allowsHitTesting(false)
                }
            }
    }
}

extension SettingsState {
    func receiveDrop(_ providers: [NSItemProvider], at destination: TargetDrop.Destination) -> Bool {
        guard acceptsExternalDrop, !providers.isEmpty else { return false }
        guard destination == .workspace || providers.count == 1 else {
            notice = tr("侧栏一次只能添加一项。请将多项拖到工作区。")
            return false
        }
        let revision = draftRevision
        let profile = config.activeProfileID
        let startPage = page
        pendingDrop?.cancel()
        pendingDrop = Task { [weak self] in
            var results = [Result<Entry, Error>]()
            for provider in providers {
                guard !Task.isCancelled else { return }
                do { results.append(.success(try await provider.droppedEntry())) }
                catch { results.append(.failure(error)) }
            }
            guard !Task.isCancelled, let self, self.model.editor === self, self.acceptsExternalDrop,
                  self.draftRevision == revision, self.page == startPage, self.config.activeProfileID == profile else { return }
            self.pendingDrop = nil
            self.acceptDroppedTargets(results, at: destination)
        }
        return true
    }

    private func acceptDroppedTargets(_ results: [Result<Entry, Error>], at destination: TargetDrop.Destination) {
        if destination == .workspace {
            guard page == .entry, draft.kind == .workspace else { return }
            notice = draft.appendDroppedTargets(results)
            return
        }
        guard let result = results.first else { return }
        do {
            let entry = try result.get()
            var parent: UUID?
            if case .group(let id) = destination {
                guard config.path(to: id).last?.kind == .group else { return }
                parent = id
            }
            beginDraft(BindingDraft(entry, parent: parent, global: destination == .direct))
        } catch { notice = error.localizedDescription }
    }
}

private extension NSItemProvider {
    @MainActor func droppedEntry() async throws -> Entry {
        let file = hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        guard let raw = await string(for: file ? UTType.fileURL.identifier : UTType.url.identifier) else {
            throw TargetError(tr("无法读取拖入的文件或网址。"))
        }
        if file {
            guard let url = URL(string: raw) else { throw TargetError(tr("请选择本地绝对路径。")) }
            return try DroppedTarget.local(url, handlerID: ActionExecutor.handlerID)
        }
        let title = await string(for: "public.url-name")
        return try DroppedTarget.website(raw, title: title ?? suggestedName)
    }

    private func string(for type: String) async -> String? {
        guard hasItemConformingToTypeIdentifier(type) else { return nil }
        return await withCheckedContinuation { continuation in
            loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
            }
        }
    }
}
