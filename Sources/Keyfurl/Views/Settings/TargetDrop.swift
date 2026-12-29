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
        // 跨进程拖放的授权限于 onDrop 回调。返回前必须为每一项发起所有表示的加载。
        let items = providers.map(PendingTarget.init)
        pendingDrop = Task { [weak self] in
            var results = [Result<Entry, Error>]()
            for item in items {
                guard !Task.isCancelled else { return }
                do { results.append(.success(try await item.entry())) }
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

/// 每种表示仅回调一次。先缓冲已完成的结果，再按拖入顺序消费。
private struct PendingTarget {
    private let file: Bool
    private let address: AsyncStream<String>
    private let title: AsyncStream<String>?
    private let suggestedName: String?

    init(_ provider: NSItemProvider) {
        func load(_ type: String) -> AsyncStream<String> {
            AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    if let data, let text = String(data: data, encoding: .utf8) { continuation.yield(text) }
                    continuation.finish()
                }
            }
        }
        file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        address = load(file ? UTType.fileURL.identifier : UTType.url.identifier)
        title = !file && provider.hasItemConformingToTypeIdentifier("public.url-name") ? load("public.url-name") : nil
        suggestedName = provider.suggestedName
    }

    @MainActor func entry() async throws -> Entry {
        guard let raw = await address.first(where: { _ in true }) else {
            throw TargetError(tr("无法读取拖入的文件或网址。"))
        }
        if file {
            guard let url = URL(string: raw) else { throw TargetError(tr("请选择本地绝对路径。")) }
            return try DroppedTarget.local(url, handlerID: ActionExecutor.handlerID)
        }
        let name = await title?.first(where: { _ in true })
        return try DroppedTarget.website(raw, title: name ?? suggestedName)
    }
}
