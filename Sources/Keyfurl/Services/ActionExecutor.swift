import AppKit
import KeyfurlCore

@MainActor
enum ActionExecutor {
    static let cycler = WindowCycler()

    @discardableResult
    static func run(_ entry: Entry, input: QueryInputController? = nil, website: WebsiteAction = .init()) async throws -> String? {
        if let issue = ConfigStore.targetIssue(for: entry) { throw TargetError(issue) }
        if entry.kind == .workspace {
            let report = try await openWorkspace(entry.targets) { target in
                try await open(target, input: nil, toggle: false, website: website)
            }
            return report.message
        }
        try await open(entry, input: input, toggle: entry.applicationMode == .toggle, website: website)
        return nil
    }

    static func openWorkspace(_ targets: [WorkspaceTarget],
                              open: @MainActor (Entry) async throws -> Void) async throws -> WorkspaceReport {
        guard (1...WorkspaceTarget.limit).contains(targets.count) else { throw TargetError(tr("工作区目标数量无效。")) }
        return try await WorkspaceTasks.run(targets) { item in
            if let issue = ConfigStore.targetIssue(for: item) { throw TargetError(issue) }
            try await open(item)
        }
    }

    private static func open(_ entry: Entry, input: QueryInputController?, toggle: Bool,
                             website: WebsiteAction) async throws {
        switch entry.kind {
        case .application:
            let url = try localTarget(entry)
            _ = try await activate(url, name: entry.name, toggleEntry: toggle ? entry : nil, context: website.context)
        case .website:
            let url = try await QueryResolver.resolve(entry, input: input, website: website)
            try website.context.check()
            let open = try await website.prepare(entry, website.context)
            // 签名和资料核验可能跨过一次完整的挂起与恢复。
            try website.context.check()
            try await open(url)
        case .file:
            let target = try verifiedTarget(entry)
            try website.context.check()
            let options = website.context.fileOptions(finderFolder: target.finderFolder)
            do { _ = try await NSWorkspace.shared.open(target.url, configuration: options) }
            catch is CancellationError { throw CancellationError() }
            catch { throw TargetError(tr("无法打开「\(entry.name)」，请检查读取权限和默认应用。")) }
        case .group, .workspace:
            throw TargetError(tr("此处只能打开应用、网站、文件或文件夹。"))
        }
    }

    static func activate(_ url: URL, name: String, toggleEntry: Entry? = nil,
                         context: ActionContext = .init()) async throws -> NSRunningApplication {
        guard let identifier = Bundle(url: url)?.bundleIdentifier else {
            throw TargetError(tr("无法识别这个应用，请重新选择。"))
        }
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == url.path })
        else { return try await openApplication(url, name: name) }

        let hidden = running.isHidden
        if hidden {
            running.unhide()
        } else {
            let frames = toggleEntry == nil ? nil : WindowCycler.visibleFrames(running.processIdentifier)
            if running.activationPolicy == .regular, frames?.isEmpty == true {
                cycler.reset()
                return try await openApplication(url, name: name)
            }
            if running.isActive {
                guard let toggleEntry else { return running }
                if toggleEntry.cycleWindows, try cycler.raiseNext(in: running, onScreen: frames) { return running }
                guard running.isActive else { return running }
                try await hide(running, name: name)
                return running
            }
        }
        NSApp.yieldActivation(to: running)
        guard running.activate(options: []) else { return try await openApplication(url, name: name) }
        guard hidden, let toggleEntry, running.activationPolicy == .regular else { return running }

        // 隐藏会让所有窗口暂时离开屏幕列表，甚至比 isHidden 的变化更晚恢复。
        // 立即激活，等系统还原窗口后只复查一次，避免误打开其他已最小化的窗口。
        try await Task.sleep(for: .milliseconds(180))
        guard context.canReopenApplication(), running.isActive, !running.isHidden, !running.isTerminated,
              NSWorkspace.shared.frontmostApplication == running,
              WindowCycler.visibleFrames(running.processIdentifier)?.isEmpty == true,
              try localTarget(toggleEntry) == url else { return running }
        cycler.reset()
        return try await openApplication(url, name: name)
    }

    private static func openApplication(_ url: URL, name: String) async throws -> NSRunningApplication {
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.allowsRunningApplicationSubstitution = false
        do { return try await NSWorkspace.shared.openApplication(at: url, configuration: options) }
        catch { throw TargetError(tr("无法启动「\(name)」。请检查应用是否兼容当前系统。")) }
    }

    private static func hide(_ app: NSRunningApplication, name: String) async throws {
        guard !app.hide() else { return }
        // hide() 可能先返回 false，下一轮 RunLoop 才发布隐藏状态。首次隐藏就结束检查，
        // 避免把连按时的再次唤起误判为上一次隐藏失败。
        let timeout = Task { try await Task.sleep(for: .milliseconds(180)) }
        let observation = app.observe(\.isHidden, options: [.initial, .new]) { _, change in
            if change.newValue == true { timeout.cancel() }
        }
        defer { observation.invalidate() }
        _ = await timeout.result
        try Task.checkCancellation()
        if !timeout.isCancelled && !app.isHidden && !app.isTerminated && app.isActive {
            throw TargetError(tr("无法隐藏「\(name)」。"))
        }
    }

    // 选择和执行时都检查真实目标，避免移动、符号链接或替换文件使旧配置失效。
    static func localTarget(_ entry: Entry) throws -> URL {
        try verifiedTarget(entry).url
    }

    private static func verifiedTarget(_ entry: Entry) throws -> (url: URL, finderFolder: Bool) {
        try LocalTarget.verify(entry, handlerID: handlerID)
    }

    static func handlerID(for url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).flatMap(Bundle.init(url:))?.bundleIdentifier
    }
}
