import AppKit
import KeyfurlCore
import Observation

@MainActor @Observable
final class AppModel {
    private var activeFile: ConfigStore.ActiveFile
    var config: Config { activeFile.config }
    private var leaderUnavailable = false
    private var unavailableActions: [String] = []
    var registrationIssues: [String] {
        guard leaderUnavailable else { return unavailableActions }
        return [tr("引导键 \(config.leader.symbols.joined())")] + unavailableActions
    }
    @ObservationIgnored private(set) var shortcutRegistrations: [Shortcut: ShortcutRegistration] = [:]
    private(set) var systemShortcuts: Set<Shortcut>
    @ObservationIgnored private let readSystemShortcuts: @MainActor () -> Set<Shortcut>
    private(set) var paused = false
    private(set) var quiet = false
    private(set) var gestureUnavailable = false
    var effectivelyPaused: Bool { paused || quiet }
    private(set) var recording = false
    var needsWelcome = false
    private var alert: (message: String, copy: Config?)?
    var conflictCopy: Config? { alert?.copy }
    var errorMessage: String? {
        get { alert?.message }
        set { alert = newValue.map { ($0, nil) } }
    }
    let permissions = PermissionManager()
    let display: DisplayPreferences
    let cloud: CloudSync
    @ObservationIgnored private let engine: HotkeyEngine
    @ObservationIgnored private lazy var hud: HUDController = {
        let controller = HUDController(engine: engine)
        controller.didDismiss = { [weak self] in self?.cloud.resumeIfDeferred() }
        controller.switchProfile = { [weak self] id in
            guard let self, let failure = self.switchProfile(to: id), self.editor == nil else { return }
            self.hud.notify(failure)
        }
        return controller
    }()
    @ObservationIgnored private let input = QueryInputController()
    @ObservationIgnored private let peek = QuickPeekController()
    @ObservationIgnored private let workspaceTasks = WorkspaceTasks()
    @ObservationIgnored private var actionGeneration = (system: 0, quiet: 0, input: 0, folder: 0, reopen: 0)
    @ObservationIgnored private let website: WebsiteAction
    @ObservationIgnored private let events = ApplicationEvents()
    @ObservationIgnored private let modifierMonitor = ModifierMonitor()
    @ObservationIgnored private var registeredFrontmost: FrontmostApplication
    private typealias Foreground = (application: FrontmostApplication, generation: Int, quiet: Bool, selectionAuthorized: Bool)
    @ObservationIgnored private var observedForeground: Foreground
    @ObservationIgnored private var lastCandidateChange: [Shortcut: Int] = [:]
    @ObservationIgnored weak var editor: SettingsState?
    @ObservationIgnored var statusChanged: () -> Void = {}
    @ObservationIgnored private var recovery: ConfigStore.Recovery?
    @ObservationIgnored private var readOnlyReason: Error?
    private let location: URL

    init(location: URL = ConfigStore.defaultURL, engine: HotkeyEngine? = nil, website: WebsiteAction = .init(),
         readSystemShortcuts: @escaping @MainActor () -> Set<Shortcut> = { HotkeyEngine.systemShortcuts() }) {
        self.location = location
        self.readSystemShortcuts = readSystemShortcuts
        systemShortcuts = readSystemShortcuts()
        display = DisplayPreferences(defaults: location == ConfigStore.defaultURL ? .standard : nil)
        self.engine = engine ?? HotkeyEngine()
        self.website = website
        let frontmost = website.frontmostApplication()
        registeredFrontmost = frontmost
        observedForeground = (frontmost, 0, quiet: false, selectionAuthorized: true)
        cloud = CloudSync(local: location)
        activeFile = ConfigStore.ActiveFile(newAt: location, config: .empty)
        if FileManager.default.fileExists(atPath: location.path) {
            do { activeFile = try ConfigStore.openActive(from: location) }
            catch let error as ConfigStore.Recovery {
                recovery = error
                errorMessage = tr("配置读取失败。\(error.localizedDescription)\n已保留原文件。下次保存新配置时将先生成备份。")
            } catch {
                readOnlyReason = error
                errorMessage = error.localizedDescription + tr("\n已暂停注册，禁止覆盖原配置。")
            }
        } else {
            do {
                activeFile = try activeFile.saving(.sample)
                needsWelcome = true
            } catch { errorMessage = error.localizedDescription + tr("\n已暂停注册，请重新打开 Keyfurl。") }
        }
        peek.notify = { [weak self] in self?.hud.notify($0) }
        peek.didFinish = { [weak self] in self?.cloud.resumeIfDeferred() }
        input.didFinish = { [weak self] in self?.cloud.resumeIfDeferred() }
        events.activated = { [weak self] app in
            self?.peek.activated(app)
            self?.frontmostChanged(to: app.bundleIdentifier, pid: app.processIdentifier)
        }
        events.terminated = { [weak self] app in
            self?.peek.terminated(app)
            ActionExecutor.cycler.terminated(app)
        }
        events.suspended = { [weak self] in
            guard let self else { return }
            self.cancelActions()
            self.cancelPendingFocus(restore: false)
            self.peek.interrupt(restore: false)
            self.hud.dismiss()
            self.refreshHotkeys()
        }
        events.resumed = { [weak self] in
            self?.refreshHotkeys()
            self?.cloud.request()
        }
        permissions.trustChanged = { [weak self] in
            guard let self else { return }
            if self.permissions.trusted {
                self.hud.accessibilityGranted()
            } else {
                self.hud.dismiss()
                ActionExecutor.cycler.reset()
            }
            self.updateModifier()
        }
        modifierMonitor.allowed = { [weak self] in
            guard let self else { return false }
            return self.ready && !self.hud.isOpen && !self.input.isOpen && !self.peek.isActive
        }
        modifierMonitor.trigger = { [weak self] in self?.showHUD() }
        modifierMonitor.unavailable = { [weak self] in self?.gestureUnavailable = true }
        cloud.attach(self)
    }

    var canApplySync: Bool {
        !recording && !events.isSuspended && activeFile.hasBaseline && editor?.dirty != true
            && editor?.editingProfile != true && editor?.iconRequest == nil && NSApp.modalWindow == nil
            && !hud.isOpen && !input.isOpen && !peek.isActive
    }

    func installFromCloud(_ next: Config) -> Bool {
        // 与本机编辑共用提交前的逐字节原件检查。
        guard canApplySync, commit(next, source: .cloud) else { return false }
        editor?.resetAfterReplacement()
        return true
    }

    enum CommitSource { case edit, replacement, cloud }

    @discardableResult
    func commit(_ next: Config, source: CommitSource = .edit) -> Bool {
        if let readOnlyReason { errorMessage = readOnlyReason.localizedDescription; return false }
        var refresh = updateSystemShortcuts()
        // 系统刚占用的键在提交失败时也要撤销。成功时只用新配置注册一次。
        defer { if refresh { resetRegistrations() } }
        let existing = source == .edit && recovery == nil ? config : nil
        if let conflict = ConflictDetector.systemConflict(in: next, occupied: systemShortcuts, existing: existing) {
            errorMessage = tr("\(conflict.symbols.joined()) 已由 macOS 使用，请更换快捷键。")
            return false
        }
        do {
            let saved = try recovery?.save(next) ?? activeFile.saving(next)
            recovery = nil
            cancelPendingFocus()
            hud.dismiss()
            activeFile = saved
            refresh = true
            if source != .cloud { cloud.localDidChange() }
            return true
        } catch let conflict as ConfigStore.SaveConflict {
            if source == .cloud || editor?.editingProfile == true {
                errorMessage = conflict.localizedDescription
            } else {
                let retained = editor?.dirty == true ? tr("草稿已保留。") : ""
                let hint = tr("可先另存包含本次更改的副本，重启后从「通用设置」导入。导入会替换所有场景。")
                alert = (conflict.localizedDescription + "\n" + retained + hint, next)
            }
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func switchProfile(to id: UUID) -> String? {
        let generation = hud.sessionGeneration
        guard id != config.activeProfileID, !events.isSuspended, !recording, editor?.editingProfile != true,
              editor?.allowLeaving() != false else { return nil }
        // 确认框运行嵌套事件循环。新 HUD 和挂起时的 dismiss 都会使旧代次失效。
        guard hud.sessionGeneration == generation, !events.isSuspended else { return nil }
        var next = config
        do {
            try next.activateProfile(id)
            guard commit(next) else { return errorMessage }
            editor?.resetAfterReplacement()
            return nil
        } catch { errorMessage = error.localizedDescription }
        return errorMessage
    }

    func togglePause() {
        paused.toggle()
        cancelPendingFocus()
        hud.dismiss()
        refreshHotkeys()
    }

    func export(_ copy: Config? = nil, to url: URL) throws {
        let destination = url.standardizedFileURL.resolvingSymlinksInPath().path
        let active = location.standardizedFileURL.resolvingSymlinksInPath().path
        guard destination.caseInsensitiveCompare(active) != .orderedSame else {
            throw TargetError(tr("这是 Keyfurl 正在使用的配置文件，请选择其他位置。"))
        }
        try ConfigStore.save(copy ?? config, to: url)
    }

    func setRecording(_ value: Bool) {
        guard recording != value else { return }
        recording = value
        cancelPendingFocus()
        hud.dismiss()
        refreshHotkeys()
        if !value { cloud.resumeIfDeferred() }
    }

    func refreshHotkeys() {
        _ = updateSystemShortcuts()
        resetRegistrations()
    }

    private func updateSystemShortcuts() -> Bool {
        let occupied = readSystemShortcuts()
        guard occupied != systemShortcuts else { return false }
        systemShortcuts = occupied
        return true
    }

    private func resetRegistrations() {
        editor?.cancelDrag()
        peek.interrupt()
        hud.dismiss()
        ActionExecutor.cycler.reset()
        engine.clear()
        updateFrontmost(website.frontmostApplication())
        updateRegistrations()
    }

    private var available: Bool { !paused && !recording && !events.isSuspended && activeFile.hasBaseline }
    private var ready: Bool { available && !quiet }

    func frontmostChanged(to bundleID: String?, pid: pid_t? = nil) {
        modifierMonitor.cancel()
        let leavingSystemSettings = registeredFrontmost.bundleID == "com.apple.systempreferences"
        guard updateFrontmost((bundleID, pid)) else { return }
        // 离开系统设置时更新草稿提示和现有注册，避免每次切换应用都遍历系统快捷键。
        let shortcutsChanged = leavingSystemSettings && updateSystemShortcuts()
        if shortcutsChanged || !config.doNotDisturb.isEmpty || config.shortcutEntries.contains(where: { $0.scope.mode != .global }) {
            updateRegistrations()
        } else if gestureUnavailable { updateModifier() }
    }

    @discardableResult
    private func updateFrontmost(_ application: FrontmostApplication) -> Bool {
        observeForeground(application)
        guard registeredFrontmost != application else { return false }
        registeredFrontmost = application
        if hud.isOpen { hud.dismiss() }
        cancelPendingFocus(restore: false, frontmostChanged: true)
        return true
    }

    // 实时读取和激活通知共用撤销代次。即使触发被拒，也不能在切回后恢复旧动作。
    private func observeForeground(_ application: FrontmostApplication) {
        let isQuiet = config.isQuiet(in: application.bundleID)
        if isQuiet && !observedForeground.quiet { actionGeneration.quiet &+= 1 }
        let previous = observedForeground.application
        if previous != application { observedForeground.generation &+= 1 }
        // 只有已启用的受限动作进出候选集才会改变同键解析。切回时也保留最后一次变更。
        if previous.bundleID != application.bundleID {
            for entry in config.shortcutEntries where entry.enabled && entry.scope.mode != .global {
                if let key = entry.shortcut,
                   entry.scope.matches(previous.bundleID) != entry.scope.matches(application.bundleID) {
                    lastCandidateChange[key] = observedForeground.generation
                }
            }
        }
        observedForeground.application = application
        observedForeground.quiet = isQuiet
    }

    private func currentForeground() -> Foreground {
        observeForeground(website.frontmostApplication())
        // 确认后才到达的激活通知不能给这次面板或直达动作补授权。
        observedForeground.selectionAuthorized = observedForeground.application == registeredFrontmost
        return observedForeground
    }

    private func permitsDelivery(of entry: Entry, group: ShortcutGroup?, from source: Foreground, in live: Foreground) -> Bool {
        guard entry.scope.matches(registeredFrontmost.bundleID), entry.scope.matches(live.application.bundleID) else { return false }
        if entry.kind == .workspace { return true }
        guard !quiet else { return false }
        // 普通动作确认后允许正常切换应用，动态查询还需核对整组候选。
        if let group, !entry.allQuerySources.isEmpty {
            return (lastCandidateChange[group.shortcut] ?? 0) <= source.generation
                && config.matchesShortcutGroup(group, in: live.application.bundleID)
        }
        return !live.quiet
    }

    private func updateModifier() {
        let requested = ready ? config.doubleTap : nil
        gestureUnavailable = !modifierMonitor.configure(requested)
    }

    private func updateRegistrations() {
        quiet = observedForeground.quiet
        updateModifier()
        leaderUnavailable = false
        unavailableActions = []
        shortcutRegistrations.removeAll()
        defer { statusChanged() }
        guard ready else { engine.keepOnly([]); return }
        let groups = config.shortcutGroups(in: registeredFrontmost.bundleID)
        engine.keepOnly(Set([config.leader] + groups.map(\.shortcut)).subtracting(systemShortcuts))
        if systemShortcuts.contains(config.leader) || !engine.register(config.leader, action: { [weak self] in self?.showHUD() }) {
            leaderUnavailable = true
        }
        for group in groups {
            let shortcut = group.shortcut
            if !systemShortcuts.contains(shortcut) {
                let registered = engine.register(shortcut, release: { [weak self] in
                    self?.peek.release(shortcut)
                }, action: { [weak self] in self?.trigger(group) })
                shortcutRegistrations[shortcut] = ShortcutRegistration(group, succeeded: registered)
            }
            if shortcutRegistrations[shortcut]?.succeeded != true {
                unavailableActions.append("\(group.entries[0].name) \(group.shortcut.symbols.joined())")
            }
        }
    }

    func trigger(_ group: ShortcutGroup) {
        // 收起旧预览或输入框可能归还焦点，直达查询需先记住触发时的前台。
        let source = currentForeground()
        guard ready, config.matchesShortcutGroup(group, in: source.application.bundleID) else { return }
        modifierMonitor.cancel()
        peek.interrupt()
        cancelPendingFocus()
        if group.entries.count == 1, let direct = group.entries.first {
            dispatch(direct, group: group, source: source, folderGeneration: actionGeneration.folder)
        } else {
            permissions.refresh()
            hud.openPalette(group, profileBadge: config.profileBadge, execute: panelAction(group: group, source: source))
        }
    }

    // 面板收起到异步交付之间进入免打扰，只撤销单项动作，保留已确认的工作区和场景切换。
    private func panelAction(group: ShortcutGroup? = nil, source: Foreground) -> (Entry) -> Void {
        { [weak self, actionGeneration] entry in
            guard let self, self.actionGeneration.system == actionGeneration.system,
                  group == nil || self.available,
                  entry.kind == .workspace || self.actionGeneration.quiet == actionGeneration.quiet,
                  self.permitsDelivery(of: entry, group: group, from: source, in: self.currentForeground())
            else { return }
            // 确认后切换前台，已经取消的输入不能在动作入队时重新生效。
            let allowInput = self.actionGeneration.input == actionGeneration.input
            self.dispatch(entry, group: group, source: source, folderGeneration: actionGeneration.folder, allowInput: allowInput)
        }
    }

    private func dispatch(_ entry: Entry, group: ShortcutGroup?, source: Foreground, folderGeneration: Int,
                          allowInput: Bool = true) {
        guard entry.scope.matches(registeredFrontmost.bundleID) else { return }
        if entry.kind == .group {
            guard let group, ready, config.matchesShortcutGroup(group, in: currentForeground().application.bundleID) else {
                hud.dismiss()
                return
            }
            permissions.refresh()
            hud.open(config, initialPath: config.path(to: entry.id), execute: panelAction(source: source))
        } else if let group, entry.applicationMode == .quickPeek, engine.isHeld(group.shortcut) {
            hud.dismiss()
            peek.press(entry)
        } else {
            execute(entry, source: source, group: group, folderGeneration: folderGeneration, allowInput: allowInput)
        }
    }

    func showHUD(preview leader: Shortcut? = nil) {
        guard !recording, !events.isSuspended else { return }
        let source = currentForeground()
        guard !quiet, !source.quiet else { return }
        modifierMonitor.cancel()
        peek.interrupt()
        cancelPendingFocus()
        permissions.refresh()
        var snapshot = config
        if let leader { snapshot.leader = leader }
        hud.open(snapshot, execute: panelAction(source: source))
    }

    // 设置里的「立即测试」没有快捷键上下文，仍须检查系统代次和选区来源。
    func execute(_ entry: Entry) {
        actionGeneration.folder &+= 1
        actionGeneration.reopen &+= 1
        execute(entry, source: nil, folderGeneration: actionGeneration.folder)
    }

    private func execute(_ entry: Entry, source: Foreground?, group: ShortcutGroup? = nil,
                         folderGeneration: Int, allowInput: Bool = true) {
        guard !events.isSuspended else { return }
        var website = self.website
        let selection = entry.allQuerySources.contains(.selection) ? (source ?? currentForeground()) : nil
        let trigger = entry.kind == .workspace ? nil : source
        if let trigger, selection != nil, !trigger.selectionAuthorized { return }
        let boundSource = selection ?? (entry.scope.mode == .global ? nil : trigger)
        // 工作区和全局动作可继续交付，但只有触发时的前台进程仍在、期间未切换才允许置前。
        let origin = source ?? selection ?? currentForeground()
        website.context = ActionContext(
            selectionPID: selection?.application.pid,
            canActivateFolder: { [weak self, pid = origin.application.pid, generation = origin.generation] in
                guard let self, let pid, self.actionGeneration.folder == folderGeneration else { return false }
                let live = self.currentForeground()
                return live.application.pid == pid && live.generation == generation
            },
            canReopenApplication: { [weak self, generation = actionGeneration.reopen] in
                // 允许目标应用自身接过前台，期间切到第三个应用或发起新动作就放弃复查。
                guard let self, self.actionGeneration.reopen == generation else { return false }
                return self.currentForeground().generation == origin.generation &+ 1
            }
        ) { [weak self, actionGeneration] in
            guard let self, !self.events.isSuspended, self.actionGeneration.system == actionGeneration.system else { return false }
            guard trigger != nil || boundSource != nil else { return true }
            let live = self.currentForeground()
            if let boundSource, boundSource.generation != live.generation { return false }
            guard let trigger else { return true }
            return self.actionGeneration.quiet == actionGeneration.quiet
                && self.permitsDelivery(of: entry, group: group, from: trigger, in: live)
        }
        peek.interrupt()
        hud.dismiss()
        // 置前代次已在触发时冻结，面板回调和排队的工作区不能为自己续期。
        cancelPendingInput()
        let action: @MainActor (QueryInputController?) async -> Void = { [weak self, website] input in
            let message: String?
            do {
                try website.context.check()
                message = try await ActionExecutor.run(entry, input: input, website: website)
            } catch is CancellationError { return }
            catch { message = error.localizedDescription }
            if let message, website.context.isCurrent() { self?.hud.notify(message) }
        }
        if entry.kind == .workspace {
            workspaceTasks.start { await action(nil) }
        } else {
            Task { [weak self, actionGeneration] in
                guard let self else { return }
                // 手输请求另行计数。同一前台连续触发时，选区查询仍可读取，只禁用旧手输回退。
                let canPrompt = allowInput && self.actionGeneration.input == actionGeneration.input
                if !canPrompt, entry.allQuerySources.contains(.input) { return }
                await action(canPrompt ? self.input : nil)
            }
        }
    }

    private func cancelPendingFocus(restore: Bool = true, frontmostChanged: Bool = false) {
        if !frontmostChanged { actionGeneration.reopen &+= 1 }
        actionGeneration.folder &+= 1
        cancelPendingInput(restore: restore)
    }

    private func cancelPendingInput(restore: Bool = true) {
        // 尚未创建面板时也要撤销排队的输入请求。
        actionGeneration.input &+= 1
        input.finish(nil, restore: restore)
    }

    private func cancelActions() {
        actionGeneration.system &+= 1
        workspaceTasks.cancelAll()
    }

    func shutDown() {
        editor?.cancelDrag()
        cancelActions()
        cloud.stop()
        events.stop()
        modifierMonitor.stop()
        peek.interrupt()
        ActionExecutor.cycler.reset()
        cancelPendingFocus()
        hud.dismiss()
        engine.stop()
    }
}
