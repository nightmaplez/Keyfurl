import AppKit
import KeyfurlCore
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class SettingsState {
    enum Page { case general, leader, entry }
    struct SidebarReveal: Equatable {
        let id: UUID
        let token = UUID() // 连续定位同一项时，每次都要滚动。
    }

    let model: AppModel
    var page = Page.general
    private var binding = BindingDraft(Entry())
    private(set) var draftRevision = 0
    var draft: Entry {
        get { binding.entry }
        set {
            let changedKey = newValue.key != draft.key || newValue.shortcut != draft.shortcut
            binding.entry = newValue
            if changedKey { checkConversion() }
        }
    }
    var leader: Shortcut
    var parent: UUID? {
        get { binding.parent }
        set { binding.parent = newValue; checkConversion() }
    }
    var global: Bool {
        get { binding.global }
        set {
            binding.setGlobal(newValue)
            recordingIssue = nil
            conversionWarning = nil
        }
    }
    var conversionIssue: String? { binding.conversionIssue }
    private(set) var conversionWarning: String?
    var search = ""
    var searchQuery: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var bindingFilter: Shortcut?
    private(set) var sidebarReveal: SidebarReveal?
    var isFiltering: Bool { bindingFilter != nil || !search.isEmpty }
    var canMoveEntries: Bool { !isFiltering && !dirty && !model.recording && !editingProfile && iconRequest == nil }
    @ObservationIgnored var pendingDrop: Task<Void, Never>?
    @ObservationIgnored private var drag: (ticket: UUID, id: UUID, direct: Bool)?

    var expanded = Set<UUID>()
    var recordingIssue: String?
    var notice: String?
    var acceptsExternalDrop: Bool { !model.recording && iconRequest == nil && !editingProfile }
    private var newEntry: Entry?
    var isNew: Bool { newEntry != nil }
    var editingProfile = false
    let updates = UpdateChecker()
    struct IconRequest: Identifiable {
        let id = UUID()
        let url: URL
        let entryID: UUID
        let revision: Int
    }
    var iconRequest: IconRequest?

    init(model: AppModel) {
        self.model = model
        leader = model.config.leader
        model.editor = self
        if let first = model.config.menu.first ?? model.config.hotkeys.first {
            if first.kind == .group { expanded.insert(first.id) }
            select(first.children.first ?? first)
        }
    }

    var config: Config { model.config }
    private var originalPath: [Entry] { config.path(to: draft.id) }
    var dirty: Bool {
        switch page {
        case .leader: return leader != config.leader
        case .general: return false
        case .entry: return isNew || originalPath.last != draft || originalPath.dropLast().last?.id != parent
        }
    }

    func filterByBinding(_ shortcut: Shortcut?) {
        search = ""
        bindingFilter = shortcut
    }

    private func matchesBindingFilter(_ id: UUID) -> Bool {
        guard let bindingFilter else { return false }
        return BindingLookup.matches(for: bindingFilter, in: config).contains { $0.id == id }
    }

    func checkConversion() {
        conversionWarning = binding.rollbackConflict(in: config, occupied: model.systemShortcuts)
    }

    var swapCandidate: Entry? {
        guard page == .entry, recordingIssue == nil, !model.recording else { return nil }
        return binding.swapCandidate(in: config)
    }

    func swapSiblingKey() {
        binding.confirmSwap(in: config)
    }

    var swapHint: String? {
        guard page == .entry, let sibling = binding.pendingSwap(in: config), let key = originalPath.last?.key else { return nil }
        return tr("保存后，「\(sibling.name)」将改用 \(KeyMap.label(for: key))。")
    }

    var bindingIssue: String? {
        if let recordingIssue { return recordingIssue }
        if page != .leader { return binding.issue(in: config, occupied: model.systemShortcuts) }
        if model.systemShortcuts.contains(leader), !keepsOccupiedBinding {
            return tr("这个组合已由 macOS 使用，请换一个组合。")
        }
        return ConflictDetector.issue(for: leader, in: config, editingLeader: true)
    }

    var keepsOccupiedBinding: Bool {
        if page == .leader { return leader == config.leader && model.systemShortcuts.contains(leader) }
        guard let shortcut = draft.shortcut, model.systemShortcuts.contains(shortcut) else { return false }
        return ConflictDetector.keepsBinding(binding, in: config)
    }

    var shortcutWarning: String? {
        guard let shortcut = page == .leader ? leader : draft.shortcut,
              !model.systemShortcuts.contains(shortcut) else { return nil }
        return ConflictDetector.warning(for: shortcut)
    }

    var canPreviewShortcut: Bool {
        page == .entry && draft.shortcut != nil && bindingIssue == nil && draft.scope.isValid
    }

    var sharingHint: String? {
        guard canPreviewShortcut else { return nil }
        let shared = ConflictDetector.sharedEntries(for: draft, in: config)
        guard !shared.isEmpty else { return nil }
        let count = shared.filter(\.enabled).count
        if !draft.enabled || count == 0 { return tr("同时启用后，另有 \(shared.count) 项可能共用此键。") }
        return tr("另有 \(count) 项可能共用此键，实际触发取决于前台应用。")
    }

    var canSave: Bool {
        guard dirty, !model.recording, iconRequest == nil, bindingIssue == nil else { return false }
        if page == .leader { return true }
        return !(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && ConfigStore.targetIssue(for: draft) == nil
            && draft.scope.isValid
            && (draft.kind == .group || (global ? draft.shortcut != nil : draft.key != nil))
    }

    func testTarget(for item: Entry) -> Entry? {
        guard page == .entry, draft.id == item.id else { return item }
        guard !model.recording, ConfigStore.targetIssue(for: draft) == nil else { return nil }
        return draft
    }

    func test(_ item: Entry) {
        // 右键菜单可能比草稿更早构建，点击时重新取一次目标。
        if let target = testTarget(for: item) { model.execute(target) }
    }

    func confirm(_ title: String, message: String, action: String, accessoryView: NSView? = nil) -> Bool {
        let prompt = NSAlert()
        prompt.messageText = title
        prompt.informativeText = message
        prompt.accessoryView = accessoryView
        prompt.addButton(withTitle: action).hasDestructiveAction = true
        prompt.addButton(withTitle: tr("取消"))
        return prompt.runModal() == .alertFirstButtonReturn
    }

    func allowLeaving() -> Bool {
        guard iconRequest == nil else { return false }
        return (!dirty && !editingProfile) || confirm(tr("放弃尚未保存的更改？"), message: tr("已保存的快捷键不会受影响。"), action: tr("放弃更改"))
    }

    func select(_ item: Entry) {
        notice = nil
        newEntry = nil
        let path = config.path(to: item.id).dropLast()
        expanded.formUnion(path.map(\.id))
        binding = BindingDraft(item, parent: path.last?.id)
        // 保存成功、取消草稿和重新载入同一条目都经过这里，普通输入不会推进版本。
        draftRevision &+= 1
        conversionWarning = nil
        recordingIssue = nil
        page = .entry
    }

    func reveal(_ item: Entry) {
        if editingProfile {
            editingProfile = false
            model.cloud.resumeIfDeferred()
        }
        leader = config.leader
        select(item)
        if bindingFilter != nil && !matchesBindingFilter(item.id) { bindingFilter = nil }
        if !item.matchesSidebarSearch(searchQuery) { search = "" }
        sidebarReveal = SidebarReveal(id: item.id)
    }

    func navigate(to destination: Page, item: Entry? = nil) {
        guard allowLeaving() else { return }
        if let item { select(item); return }
        resetDraft(for: destination)
    }

    private func resetDraft(for destination: Page) {
        notice = nil
        newEntry = nil
        binding = BindingDraft(Entry())
        conversionWarning = nil
        recordingIssue = nil
        page = destination
        leader = config.leader
    }

    func create(_ kind: EntryKind, parent: UUID? = nil, global: Bool = false) {
        beginDraft(BindingDraft(Entry(kind: kind), parent: parent, global: global))
    }

    func copy(_ source: Entry, parent: UUID? = nil) {
        beginDraft(config.copyDraft(of: source, parent: parent))
    }

    func beginDraft(_ draft: BindingDraft) {
        guard allowLeaving() else { return }
        installDraft(draft)
    }

    func addCurrentApplication(_ url: URL) {
        guard !model.recording, allowLeaving(), model.editor === self else { return }
        do {
            let entry = try DroppedTarget.local(url, handlerID: ActionExecutor.handlerID)
            guard entry.kind == .application else { throw TargetError(tr("请选择 .app 应用。")) }
            editingProfile = false
            installDraft(BindingDraft(entry))
        } catch { notice = error.localizedDescription }
    }

    private func installDraft(_ draft: BindingDraft) {
        notice = nil
        binding = draft
        newEntry = draft.entry
        draftRevision &+= 1
        conversionWarning = nil
        recordingIssue = nil
        page = .entry
        filterByBinding(nil)
        if let parent { expanded.insert(parent) }
    }

    func cancelChanges() {
        if page == .leader { resetDraft(for: .leader) }
        else if let item = originalPath.last { select(item) }
        else if let parent, let item = config.path(to: parent).last { select(item) }
        else { resetDraft(for: .general) }
    }

    func save() {
        guard canSave else { return }
        var next = config
        if page == .leader {
            next.leader = leader
            model.commit(next)
            return
        }
        var item = draft
        // 换图标、复制、转换绑定或交换按键时保留未编辑的名称和网址。
        let swap = binding.pendingSwap(in: config)
        let saved = originalPath.last
        let iconChanged = item.customIcon != saved?.customIcon || item.emoji != saved?.emoji
        let original = newEntry ?? (binding.isConverting || swap != nil || iconChanged ? saved : nil)
        if item.name != original?.name { item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if item.kind == .website, item.value != original?.value, let value = URLNormalizer.websiteValue(item.value) {
            item.value = value
        }
        for index in item.targets.indices where item.targets[index].kind == .website {
            let target = item.targets[index]
            if target.value != original?.targets.first(where: { $0.id == target.id })?.value,
               let url = URLNormalizer.normalize(target.value) { item.targets[index].value = url.absoluteString }
        }
        do {
            if let key = swap?.key { try next.swapSiblingKey(of: item.id, with: key) }
            try next.upsert(item, parent: parent, global: global)
            let wasMatched = matchesBindingFilter(item.id)
            if model.commit(next) {
                let revealNew = isNew && !isFiltering
                select(item)
                if revealNew || (wasMatched && !matchesBindingFilter(item.id)) {
                    bindingFilter = nil
                    sidebarReveal = SidebarReveal(id: item.id)
                }
            }
        } catch { model.errorMessage = error.localizedDescription }
    }

    func remove(_ entry: Entry) {
        if dirty, draft.id != entry.id { guard allowLeaving() else { return }; cancelChanges() }
        guard confirm(tr("删除「\(entry.name)」？"), message: entry.kind == .group ? tr("这也会移除分组内的所有快捷键。") : tr("原始应用和文件会保留。"), action: tr("删除")) else { return }
        var next = config
        next.remove(id: entry.id)
        if model.commit(next), page == .entry {
            if let updated = next.path(to: draft.id).last { select(updated) } else { page = .general }
        }
    }

    func toggle(_ entry: Entry) {
        if dirty { guard allowLeaving() else { return }; cancelChanges() }
        var updated = entry
        updated.enabled.toggle()
        var next = config
        do {
            try next.upsert(updated, parent: config.path(to: entry.id).dropLast().last?.id, global: entry.isDirectAction)
            if model.commit(next), page == .entry, let selected = next.path(to: draft.id).last { select(selected) }
        } catch { model.errorMessage = error.localizedDescription }
    }

    // 拖放只传一次性标识。新拖动、提交配置和切换场景都会让旧标识失效。
    func beginDrag(_ item: Entry) -> UUID? {
        drag = nil
        guard canMoveEntries, config.path(to: item.id).last == item else { return nil }
        let ticket = UUID()
        drag = (ticket, item.id, item.isDirectAction)
        return ticket
    }

    func cancelDrag() {
        drag = nil
        pendingDrop?.cancel()
        pendingDrop = nil
    }

    func acceptsDrag(over target: Entry?) -> Bool {
        guard let drag, drag.direct == (target?.isDirectAction == true), canMoveEntries else { return false }
        guard let target else { return true }
        return !config.path(to: target.id).contains(where: { $0.id == drag.id })
    }

    func finishDrag(_ ticket: UUID, to placement: EntryPlacement) -> Bool {
        guard let drag, drag.ticket == ticket else { return false }
        self.drag = nil
        guard model.editor === self else { return false }
        return move(drag.id, to: placement)
    }

    func move(_ id: UUID, to placement: EntryPlacement) -> Bool {
        guard canMoveEntries else { return false }
        var next = config
        do {
            let oldParent = next.path(to: id).dropLast().last?.id
            try next.move(id, to: placement)
            guard next != config else { return false }
            let path = next.path(to: id)
            guard let moved = path.last, model.commit(next) else { return false }
            if oldParent != path.dropLast().last?.id {
                // 仅在落盘后展开新路径。拖走选中项的祖先时保留原来的检查器。
                let selected = next.path(to: draft.id)
                if page == .entry, selected.contains(where: { $0.id == id }), let item = selected.last {
                    reveal(item)
                } else {
                    reveal(moved)
                }
            } else if page == .entry, let item = next.path(to: draft.id).last {
                select(item)
            }
            return true
        } catch { model.errorMessage = error.localizedDescription; return false }
    }

    func chooseIcon() {
        let revision = draftRevision
        let id = draft.id
        let picker = NSOpenPanel()
        picker.title = tr("选择图标图片")
        picker.allowedContentTypes = [.png, .jpeg, .heic, .heif, .webP, .gif, .tiff]
        picker.canChooseDirectories = false
        picker.resolvesAliases = false
        picker.prompt = tr("选择")
        guard picker.runModal() == .OK, let url = picker.url, model.editor === self,
              page == .entry, revision == draftRevision, draft.id == id else { return }
        iconRequest = IconRequest(url: url, entryID: id, revision: revision)
    }

    func applyIcon(_ icon: CustomIcon, for request: IconRequest) {
        guard model.editor === self, iconRequest?.id == request.id,
              page == .entry, draft.id == request.entryID, draftRevision == request.revision else { return }
        draft.customIcon = icon
    }

    func chooseTarget() {
        if let selected = pickLocalTarget(draft) { draft = selected }
    }

    func pickLocalTarget(_ source: Entry) -> Entry? {
        let picker = NSOpenPanel()
        let application = source.kind == .application
        picker.canChooseDirectories = !application
        picker.canChooseFiles = true
        if application {
            picker.allowedContentTypes = [.applicationBundle]
            picker.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        picker.prompt = tr("选择")
        guard picker.runModal() == .OK, let url = picker.url else { return nil }
        var item = source
        item.value = url.path(percentEncoded: false)
        if !application, url.hasDirectoryPath, !item.value.hasSuffix("/") { item.value += "/" }
        do {
            _ = try ActionExecutor.localTarget(item)
            if item.name.isEmpty || item.name == displayName(source.value) { item.name = displayName(item.value) }
            return item
        } catch { model.errorMessage = error.localizedDescription; return nil }
    }

    private func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    func replace(with next: Config, action: String, accessoryView: NSView? = nil) {
        let message = tr("全部场景、引导键和免打扰名单将被替换。需要保留时，请先导出配置。")
        guard confirm(tr("\(action)？"), message: message, action: action, accessoryView: accessoryView) else { return }
        if model.commit(next, source: .replacement) { resetAfterReplacement() }
    }

    func resetAfterReplacement() {
        let selectFirst = page == .entry
        resetDraft(for: .general)
        filterByBinding(nil)
        expanded = []
        if selectFirst, let first = config.menu.first ?? config.hotkeys.first {
            select(first.children.first ?? first)
        }
    }

    func chooseApplications(addingTo current: [String]) -> [String] {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.applicationBundle]
        picker.allowsMultipleSelection = true
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = tr("添加")
        guard picker.runModal() == .OK else { return current }
        var ids = current
        for url in picker.urls {
            // 此处应用仅用于匹配前台身份，不构造任何可启动的动作。
            guard let id = Bundle(url: url.resolvingSymlinksInPath())?.bundleIdentifier else {
                model.errorMessage = tr("无法识别所选应用的标识符。")
                return current
            }
            if !ids.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) { ids.append(id) }
        }
        guard ApplicationScope.validList(ids) else {
            model.errorMessage = tr("请检查应用标识符，名单最多可添加 \(ApplicationScope.maximumApplications) 项。")
            return current
        }
        return ids
    }

    func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = tr("导入")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let candidate = try ConfigStore.load(from: url)
            let preview = ImportPreviewView.accessory(for: ImportPreview(candidate))
            replace(with: candidate, action: tr("导入配置"), accessoryView: preview)
        } catch { model.errorMessage = tr("导入失败。\(error.localizedDescription)") }
    }

    func exportConfig(_ copy: Config? = nil) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = copy == nil ? "Keyfurl.json" : tr("Keyfurl-副本.json")
        panel.allowedContentTypes = [.json]
        panel.prompt = tr("导出")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.export(copy, to: url) }
        catch { model.errorMessage = tr("导出失败。\(error.localizedDescription)") }
    }
}
