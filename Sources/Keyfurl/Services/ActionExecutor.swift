import AppKit
import KeyfurlCore
import UniformTypeIdentifiers

struct TargetError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
enum ActionExecutor {
    private static let terminalIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        "com.termius-dmg.mac", "com.termius.mac", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.automator.runner"
    ]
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
        guard entry.kind == .file || entry.kind == .application, entry.value.hasPrefix("/") else {
            throw TargetError(tr("请先选择本地项目。"))
        }
        if let issue = ConfigStore.targetIssue(for: entry) { throw TargetError(issue) }
        let url = URL(fileURLWithPath: entry.value).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TargetError(tr("找不到「\(entry.name)」，文件可能已移动。请在设置中重新选择。"))
        }
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isAliasFileKey, .contentTypeKey, .isRegularFileKey])
        let folder = info.isDirectory == true && info.isPackage != true
        if entry.kind == .file, entry.value.hasSuffix("/"), info.isDirectory != true {
            throw TargetError(tr("所选目录已被文件替换，请重新选择。"))
        }
        var resolved = entry
        resolved.value = url.path + (folder && url.path != "/" ? "/" : "")
        if let issue = ConfigStore.targetIssue(for: resolved) { throw TargetError(issue) }
        if entry.kind == .application {
            guard url.pathExtension.lowercased() == "app", info.isDirectory == true,
                  let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  let executable = bundle.executableURL?.resolvingSymlinksInPath(),
                  !terminalIDs.contains(id.lowercased()), !id.lowercased().hasPrefix("com.apple.scripteditor.id."),
                  !id.lowercased().hasPrefix("com.apple.automator."),
                  !id.lowercased().hasPrefix("com.apple.shortcuts.run"),
                  !["Automator Application Stub", "applet", "droplet", "WorkflowServiceRunner",
                    "Shortcuts Events"].contains(executable.lastPathComponent),
                  bundle.url(forResource: "main", withExtension: "scpt", subdirectory: "Scripts") == nil,
                  bundle.url(forResource: "document", withExtension: "wflow") == nil,
                  bundle.url(forResource: "script", withExtension: nil) == nil,
                  isNativeExecutable(executable, inside: url)
            else { throw TargetError(tr("请选择普通的 .app 应用。Keyfurl 不运行脚本或终端。")) }
        } else {
            let type = info.contentType
            let handler = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap(Bundle.init(url:))
            guard info.isAliasFile != true,
                  type?.conforms(to: .application) != true, type?.conforms(to: .script) != true,
                  type?.conforms(to: .executable) != true, type?.conforms(to: .internetLocation) != true,
                  folder || (info.isRegularFile == true && !FileManager.default.isExecutableFile(atPath: url.path)),
                  !terminalIDs.contains(handler?.bundleIdentifier?.lowercased() ?? "")
            else { throw TargetError(tr("请选择普通文件或文件夹。无法打开可执行文件、脚本、替身或链接。")) }
            return (url, folder && handler?.bundleIdentifier == "com.apple.finder")
        }
        return (url, false)
    }

    // 只接受包内的 Mach-O 主程序，脚本、指向包外的启动器和伪装的 .app 均不可执行。
    private static func isNativeExecutable(_ executable: URL, inside app: URL) -> Bool {
        guard executable.path.hasPrefix(app.path + "/Contents/MacOS/"),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path),
              let file = try? FileHandle(forReadingFrom: executable) else { return false }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 4), bytes.count == 4 else { return false }
        let magic = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return [0xfeedfacf, 0xcffaedfe, 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca].contains(magic)
    }
}
