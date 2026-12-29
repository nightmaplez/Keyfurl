import AppKit
import SwiftUI
import KeyfurlCore
@testable import Keyfurl

// 同步记录加载请求，由测试控制跨进程回调的完成次序。
private final class DeferredDropProvider: NSItemProvider, @unchecked Sendable {
    private let types: Set<String>
    private var callbacks = [String: @Sendable (Data?, Error?) -> Void]()

    init(_ types: String...) {
        self.types = Set(types)
        super.init()
    }

    required init?(coder: NSCoder) { return nil }

    override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
        types.contains(typeIdentifier)
    }

    override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String,
                                         completionHandler: @escaping @Sendable (Data?, Error?) -> Void) -> Progress {
        precondition(types.contains(typeIdentifier) && callbacks[typeIdentifier] == nil)
        callbacks[typeIdentifier] = completionHandler
        return Progress(totalUnitCount: 1)
    }

    func finish(_ type: String, _ value: String) {
        guard let callback = callbacks.removeValue(forKey: type) else {
            preconditionFailure("onDrop 返回前没有发起所有加载")
        }
        callback(Data(value.utf8), nil)
    }
}

// 独立测试进程，无需激活主窗口或修改真实配置、辅助功能和登录项。
@main @MainActor
enum Smoke {
    // 使用随测试程序复制的本机图片，网站样例不发出图标请求。
    static let testIcon = try! CustomIcon(png: Data(contentsOf: Bundle.main.url(forResource: "keyfurl-menubar", withExtension: "png")!))

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--offline" {
            Task { @MainActor in
                do {
                    try await checkOfflineDrafts()
                    try checkOfflineGroupConflict()
                    try await checkOfflineDelivery()
                    print("离线拖放同步加载与保序、草稿、分组占键、动态点段拦截、置前代次、前台通知延迟、工作区排队、暂停、录制、新动作和合成查询检查通过")
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 15))
            print("离线检查超时")
            exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await exercise()
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        app.run()
    }

    // 使用临时配置和合成的拖入数据，确保草稿不会触发写盘或热键注册。
    static func checkOfflineDrafts() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = folder.appendingPathComponent("config.json")
        let group = Entry(name: "分组", key: "f", shortcut: .init(key: "g", modifiers: [.option]))
        let config = Config(menu: [group])
        try ConfigStore.save(config, to: location)
        let original = try Data(contentsOf: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        let editor = SettingsState(model: model)
        precondition(editor.draft == group && !editor.global)
        precondition(editor.canPreviewShortcut && editor.acceptsExternalDrop)
        editor.draft.key = nil
        precondition(editor.canSave && editor.canPreviewShortcut && !editor.global)
        editor.draft.shortcut = nil
        precondition(!editor.canSave && editor.bindingIssue != nil)
        editor.draft.key = "f"
        precondition(editor.canSave && editor.bindingIssue == nil)
        editor.cancelChanges()
        let website = NSItemProvider(object: URL(string: "https://example.org/doc")! as NSURL)
        website.suggestedName = "文档"
        precondition(!editor.receiveDrop([website, website], at: .root))
        precondition(!editor.dirty && editor.notice != nil)
        editor.editingProfile = true
        precondition(!editor.receiveDrop([website], at: .root))
        editor.editingProfile = false
        precondition(editor.receiveDrop([website], at: .root))
        let stale = editor.pendingDrop
        editor.cancelDrag()
        await stale?.value
        precondition(!editor.dirty)
        precondition(editor.receiveDrop([website], at: .group(group.id)))
        await editor.pendingDrop?.value
        precondition(editor.isNew && !editor.global && editor.parent == group.id && editor.draft.name == "文档")
        precondition(editor.draft.key == nil && !editor.canSave)
        editor.cancelChanges()
        let file = folder.appending(path: "notes.txt")
        try Data().write(to: file)
        let document = NSItemProvider(object: file as NSURL)
        precondition(editor.receiveDrop([document], at: .direct))
        await editor.pendingDrop?.value
        precondition(editor.global && editor.draft.kind == .file && editor.draft.shortcut == nil)
        editor.cancelChanges()
        editor.addCurrentApplication(URL(filePath: "/System/Applications/Calculator.app"))
        precondition(editor.parent == nil && !editor.global && editor.draft.kind == .application && editor.dirty)
        editor.cancelChanges()
        editor.create(.workspace)
        let first = DeferredDropProvider("public.url", "public.url-name")
        let second = DeferredDropProvider("public.file-url")
        let duplicate = DeferredDropProvider("public.file-url")
        precondition(editor.receiveDrop([first, second, duplicate], at: .workspace))
        // 不让出主线程就逆序交付。若请求被推迟到 Task，这里拿不到回调。
        duplicate.finish("public.file-url", file.absoluteString)
        second.finish("public.file-url", file.absoluteString)
        first.finish("public.url-name", "文档")
        first.finish("public.url", "https://example.org/doc")
        await editor.pendingDrop?.value
        precondition(editor.draft.targets.map(\.kind) == [.website, .file] && editor.notice != nil)
        editor.cancelChanges()
        let link = DeferredDropProvider("public.url", "public.url-name")
        precondition(editor.receiveDrop([link], at: .root))
        link.finish("public.url", "https://example.org/doc")
        link.finish("public.url-name", "拖入的标题")
        await editor.pendingDrop?.value
        precondition(editor.draft.name == "拖入的标题" && editor.parent == nil && !editor.global)
        let unchanged = try Data(contentsOf: location)
        precondition(unchanged == original && model.config == config && model.shortcutRegistrations.isEmpty && NSApp == nil)
    }

    static func checkOfflineGroupConflict() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = folder.appendingPathComponent("config.json")
        let key = Shortcut(key: "g", modifiers: [.option])
        let child = Entry(name: "子组", key: "c", shortcut: key)
        let parent = Entry(name: "父组", enabled: false, key: "p", children: [child])
        let other = Entry(name: "启用", key: "e")
        try ConfigStore.save(Config(menu: [parent, other]), to: location)
        let model = AppModel(location: location, readSystemShortcuts: { [key] })
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)
        editor.create(.group)
        editor.draft.name = "仅直达"
        precondition(!editor.canSave && editor.bindingIssue != nil)
        editor.draft.shortcut = .init(key: "t", modifiers: [.option])
        precondition(editor.canSave && !editor.global)
        let created = editor.draft
        editor.save()
        let updated = try ConfigStore.load(from: location)
        precondition(updated.menu.last == created && updated.hotkeys.isEmpty && !editor.dirty)
        guard let ticket = editor.beginDrag(created) else { preconditionFailure("仅直达分组应支持菜单内拖动") }
        precondition(editor.acceptsDrag(over: other) && editor.finishDrag(ticket, to: .inside(other.id)))
        precondition(editor.draft == created && editor.parent == other.id && editor.expanded.contains(other.id))
        editor.select(child)
        editor.draft.name = "改名"
        precondition(editor.keepsOccupiedBinding && editor.bindingIssue == nil && editor.canSave)
        editor.save()
        let saved = try ConfigStore.load(from: location)
        precondition(!editor.dirty && saved.path(to: child.id).last?.name == "改名")
        editor.parent = other.id
        precondition(!editor.keepsOccupiedBinding && editor.bindingIssue != nil && !editor.canSave)
        editor.cancelChanges()
        editor.toggle(saved.menu[0])
        precondition(model.errorMessage != nil && model.config == saved && model.shortcutRegistrations.isEmpty && NSApp == nil)
    }

    // 在创建 NSApplication 前核对合成网站交付时实际排队的 ActionContext 和打开选项。
    static func checkOfflineDelivery() async throws {
        let dot = Entry(kind: .website, value: "https://example.org/safe/%2e{clipboard}/leaf")
        var blocked = WebsiteAction()
        blocked.readClipboard = { "." }
        blocked.prepare = { _, _ in preconditionFailure("动态点段不应交给浏览器") }
        do {
            try await ActionExecutor.run(dot, website: blocked)
            preconditionFailure("动态点段必须报错")
        } catch QueryError.dotSegment {}

        precondition(ActionContext().fileOptions(finderFolder: true).activates)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = folder.appendingPathComponent("config.json")
        let direct = Entry(name: "查询", kind: .website, value: "https://old.test/{selection}/{clipboard}",
                           shortcut: .init(key: "a", modifiers: [.option, .control]), query: "c={clipboard}")
        let workspace = Entry(name: "工作区", kind: .workspace, shortcut: .init(key: "b", modifiers: [.option, .control]),
                              targets: [.init(kind: .website, value: "https://first.test/"),
                                        .init(kind: .website, value: "https://old.test/")])
        let next = Entry(name: "新动作", kind: .website, value: "https://new.test/")
        let plain = Entry(name: "全局静态", kind: .website, value: "https://old.test/",
                          shortcut: .init(key: "c", modifiers: [.option, .control]))
        let config = Config(hotkeys: [direct, workspace, plain])
        try ConfigStore.save(config, to: location)
        let groups = config.shortcutGroups(in: "app.test")
        enum Change: CaseIterable { case none, pause, record, newer, switched, switchedBack }
        for group in groups {
            let batch = group.entries[0].kind == .workspace
            let query = group.entries[0].query != nil
            for change in Change.allCases {
                if query && [.switched, .switchedBack].contains(change) { continue }
                var activations = [String](), delivered = [String]()
                var selections = 0, copies = 0
                var interrupt: () -> Void = {}
                var pid: pid_t = 101
                var website = WebsiteAction()
                website.frontmostApplication = { ("app.test", pid) }
                website.readSelection = { _, _, pid in
                    precondition(pid == 101)
                    selections += 1
                    return .text("selected")
                }
                website.readClipboard = { copies += 1; return "copied" }
                website.prepare = { _, context in
                    { url in
                        guard let host = url.host else { preconditionFailure("缺少测试主机") }
                        if query && host == "old.test" { precondition(url.path == "/selected/copied" && url.query == "c=copied") }
                        delivered.append(host)
                        if host == "first.test" { interrupt(); return }
                        try context.check()
                        if context.fileOptions(finderFolder: true).activates { activations.append(host) }
                        precondition(context.fileOptions(finderFolder: false).activates, "普通文件应沿用默认打开方式")
                    }
                }
                let model = AppModel(location: location, website: website)
                defer { model.shutDown() }
                interrupt = { [weak model] in
                    switch change {
                    case .none: break
                    case .pause: model?.togglePause()
                    case .record: model?.setRecording(true)
                    case .newer: model?.execute(next)
                    case .switched: pid = 102
                    case .switchedBack:
                        // 仅用一个已过期的快捷键快照观察 B，未派发新动作，也不发送前台通知。
                        pid = 102
                        var stale = plain
                        stale.id = UUID()
                        model?.trigger(ConflictPaletteRouter.groups(in: [stale])[0])
                        pid = 101
                    }
                }
                model.trigger(group)
                if !batch { interrupt() }
                for _ in 0..<4 { await nextTurn() }
                let expected = change == .none ? ["old.test"] : change == .newer ? ["new.test"] : []
                precondition(activations == expected, "过期置前请求未撤销或干扰了新请求")
                precondition(delivered.contains("old.test") && selections == (query ? 1 : 0) && copies == selections)
                precondition(model.shortcutRegistrations.isEmpty && NSApp == nil)
            }
        }

        // 取消隐藏会让目标接过一次前台。随后发生的中断或其他前台变化必须撤销重开请求。
        for change in Change.allCases {
            var pid: pid_t = 101
            var website = WebsiteAction()
            website.frontmostApplication = { ("app.test", pid) }
            var pending: ActionContext?
            website.prepare = { _, context in pending = context; return { _ in } }
            let model = AppModel(location: location, website: website)
            defer { model.shutDown() }
            model.execute(plain)
            await nextTurn()
            guard let pending else { throw TargetError("未取得交付条件。") }
            pid = 102
            model.frontmostChanged(to: "app.test", pid: pid)
            precondition(pending.canReopenApplication())
            switch change {
            case .none: break
            case .pause: model.togglePause()
            case .record: model.setRecording(true)
            case .newer: model.execute(next)
            case .switched, .switchedBack:
                pid = 103
                model.frontmostChanged(to: "app.test", pid: pid)
                if change == .switchedBack { pid = 102 }
            }
            precondition(pending.canReopenApplication() == (change == .none))
            precondition(model.shortcutRegistrations.isEmpty && NSApp == nil)
        }

        // 置前取消不参与动态来源授权。通知补到、排队时换进程和读取中失焦都不能继续传值。
        enum Switch: CaseIterable { case beforeTrigger, queued, duringSelection, duringPrepare }
        for timing in Switch.allCases {
            var pid: pid_t = 101
            var selections = 0, copies = 0, sends = 0
            var website = WebsiteAction()
            website.frontmostApplication = { ("app.test", pid) }
            website.readSelection = { _, _, source in
                precondition(source == 101)
                selections += 1
                if timing == .duringSelection { pid = 102 }
                return .text("selected")
            }
            website.readClipboard = { copies += 1; return "copied" }
            website.prepare = { _, _ in
                if timing == .duringPrepare { await nextTurn(); pid = 102 }
                return { _ in sends += 1 }
            }
            let model = AppModel(location: location, website: website)
            defer { model.shutDown() }
            if timing == .beforeTrigger { pid = 102 }
            model.trigger(groups[0])
            if timing == .beforeTrigger { model.frontmostChanged(to: "app.test", pid: pid) }
            if timing == .queued { pid = 102 }
            for _ in 0..<4 { await nextTurn() }
            precondition(selections == (timing == .duringSelection || timing == .duringPrepare ? 1 : 0))
            precondition(copies == (timing == .duringPrepare ? 1 : 0) && sends == 0)
            precondition(model.shortcutRegistrations.isEmpty && NSApp == nil)
        }
    }

    static func snapshot(_ view: NSView, name: String) async throws {
        try await Task.sleep(for: .milliseconds(name == "inspector" ? 1200 : 350))
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw TargetError("无法渲染 \(name)") }
        view.cacheDisplay(in: view.bounds, to: rep)
        let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: output)
    }

    static func exercise() async throws {
        if CommandLine.arguments.dropFirst().first == "--mixed-query-hint" {
            try checkMixedQueryHint()
            print("混合查询来源、长主机、空选区回退与单次提交或取消检查通过")
            return
        }
        // Smoke <截图目录> --palette-only 只渲染共享面板，不创建 AppModel 或执行网站动作。
        if CommandLine.arguments.dropFirst(2).first == "--palette-only" {
            try await checkLargePalette(front: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            print("共享面板分页、行高和前台焦点检查通过，数字键仅交付一次完整动作。网站去向请核对两页截图。")
            return
        }
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        if CommandLine.arguments.dropFirst().first == "--sidebar-move" {
            try await checkSidebarMove(in: folder)
            return
        }
        if CommandLine.arguments.dropFirst(2).first == "--icon-crop" {
            try await checkIconCrop(in: folder)
            return
        }
        if CommandLine.arguments.dropFirst(2).first == "--display" {
            try await checkDisplay(in: folder)
            return
        }
        if CommandLine.arguments.dropFirst(2).first == "--updates" {
            try await checkUpdates(in: folder)
            return
        }
        if CommandLine.arguments.dropFirst().first == "--import-preview" {
            try checkImportPreview(in: folder)
            print("导入预览、查询去向与按钮布局、取消导入和热键隔离检查通过")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--status-jump" {
            try await checkStatusJump(in: folder)
            print("直达键状态快照、按场景与动作定位、草稿确认、筛选滚动和只读检查通过")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--scope-preview" {
            try await checkShortcutPreview(in: folder)
            print("未保存作用域预演、磁盘配置、热键注册与前台应用检查通过")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--workspace-picker" {
            try await checkWorkspacePicker(in: folder)
            print("工作区同名网站摘要、取消、重载清空、连续增删余量、整批回滚、勾选顺序、拖排与保存重载检查通过")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--action-delivery" {
            try await checkSelectionDelivery(in: folder)
            print("直达、引导菜单和共享面板的选区来源、手输回退与网址交付检查通过")
            try await checkQueuedActions(in: folder)
            print("单项动作排队、取消与恢复检查通过")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--query-delivery" {
            try await checkQueryDelivery(in: folder)
            print("实时前台、动态查询交付、已确认工作区和侧栏草稿测试检查通过")
            return
        }
        let hudOnly = CommandLine.arguments.dropFirst(2).first == "--hud-only"
        if !hudOnly {
            try checkEntryCopy(in: folder)
            if CommandLine.arguments.dropFirst().first == "--copy-entry" {
                print("复制草稿、取消、原件复核与保存后定位检查通过")
                return
            }
            try checkSiblingSwap(in: folder)
            try await checkSidebarMove(in: folder)
            try checkSaveSelection(in: folder)
            try checkSystemShortcutChanges(in: folder)
            try await checkSidebarScroll(in: folder)
            if CommandLine.arguments.dropFirst().first == "--save-selection" {
                print("按键筛选下的保存、选中项与侧栏滚动视口检查通过")
                return
            }
            try await checkShortcutPreview(in: folder)
        }
        try await checkHUDPermissionChange()
        try await checkHUDActionDelivery()
        try await checkHUDProfiles(in: folder)
        // 独立运行 Smoke <截图目录> --hud-only，无需查询输入框取得键盘焦点。
        if hudOnly {
            try await checkSearchCapture()
            try await checkLargePalette(front: NSWorkspace.shared.frontmostApplication?.processIdentifier)
            print("HUD 动作交付、场景切换、搜索和共享面板检查通过")
            return
        }
        let location = folder.appendingPathComponent("config.json")
        let model = AppModel(location: location)
        defer { model.shutDown() }
        let editor = SettingsState(model: model)
        let menu = StatusMenu(model: model, settings: SettingsWindow(model: model))
        let normal = menu.item.button!.image!
        try await checkPicker()
        try await checkIconCrop(in: folder)
        try await checkDisplay(in: folder)
        precondition(normal.isTemplate && normal.size.width == 18 && normal.representations.count == 2)
        precondition(Brand.logo.size.width == 104)
        model.togglePause()
        checkBindingRecorder(editor)
        let paused = menu.item.button!.image!
        precondition(paused.isTemplate && normal.tiffRepresentation != paused.tiffRepresentation)
        precondition(model.needsWelcome && editor.draft.name == "Safari")
        _ = try ActionExecutor.localTarget(editor.draft)
        _ = try ActionExecutor.localTarget(Entry(kind: .file, value: folder.path))
        _ = try ActionExecutor.localTarget(Entry(kind: .file, value: location.path))
        let namedFolder = folder.appendingPathComponent("Next.js", isDirectory: true)
        try FileManager.default.createDirectory(at: namedFolder, withIntermediateDirectories: false)
        _ = try ActionExecutor.localTarget(Entry(kind: .file, value: namedFolder.path + "/"))
        let invalidFile = folder.appendingPathComponent("example.command")
        try Data().write(to: invalidFile)
        let link = folder.appendingPathComponent("document.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: invalidFile)
        for path in [invalidFile.path, invalidFile.path + "/", link.path, folder.appendingPathComponent("missing").path] {
            let result = try? ActionExecutor.localTarget(Entry(kind: .file, value: path))
            precondition(result == nil)
        }
        precondition(HotkeyEngine.menuKey(code: 12, flags: []) == "q")
        precondition(HotkeyEngine.menuKey(code: 12, flags: .maskCommand).isEmpty)
        precondition(HotkeyEngine.menuKey(code: 53, flags: []) == "escape")
        precondition(HotkeyEngine.menuKey(code: 51, flags: []) == "backspace")
        let controller = NSHostingController(rootView: SettingsRoot(editor: editor))
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 960, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        try await snapshot(controller.view, name: "welcome")
        model.needsWelcome = false
        model.togglePause()
        print("当前未能注册的快捷键", model.registrationIssues)
        try await snapshot(controller.view, name: "inspector")
        if let split = descendant(NSSplitView.self, in: controller.view) {
            guard let width = split.subviews.first?.frame.width, (304...372).contains(width) else {
                throw TargetError("设置侧栏宽度超出范围。")
            }
        }
        editor.navigate(to: .general)
        try await snapshot(controller.view, name: "general")
        editor.select(model.config.menu[0])
        window.appearance = NSAppearance(named: .darkAqua)
        try await snapshot(controller.view, name: "group")
        editor.select(model.config.hotkeys[0])
        editor.draft.shortcut = model.config.leader
        precondition(editor.bindingIssue != nil && !editor.canSave)
        try await snapshot(controller.view, name: "conflict")
        editor.cancelChanges()
        if let reserved = model.systemShortcuts.first(where: { !$0.modifiers.isEmpty && $0 != editor.draft.shortcut }) {
            editor.draft.shortcut = reserved
            precondition(editor.bindingIssue != nil && editor.shortcutWarning == nil && !editor.canSave)
            editor.cancelChanges()
        }
        editor.create(.website)
        editor.draft.name = "测试"
        editor.draft.key = "x"
        editor.draft.customIcon = testIcon
        editor.draft.value = "example.com"
        precondition(editor.canSave)
        try checkSaveConflicts(editor, at: location)
        editor.save()
        let config = try ConfigStore.load(from: location)
        precondition(config.menu.last?.value == "https://example.com")
        let backup = folder.appendingPathComponent("export.json")
        try model.export(to: backup)
        let copy = try ConfigStore.load(from: backup)
        precondition(copy == config)
        do { try model.export(to: location); preconditionFailure("允许覆盖内部配置") }
        catch is TargetError {}
        try await checkBrowserProfiles(in: folder)
        editor.create(.website, global: true)
        editor.draft.name = "查找文档"
        editor.draft.value = "example.org/search"
        editor.draft.query = "q={input}"
        editor.draft.browser = .safari
        editor.draft.customIcon = testIcon
        editor.draft.shortcut = model.config.hotkeys[0].shortcut
        precondition(editor.canSave && editor.sharingHint != nil)
        window.appearance = NSAppearance(named: .aqua)
        try await snapshot(controller.view, name: "website")
        editor.save()
        precondition(model.registrationIssues.isEmpty && model.config.hotkeys.count == 3)
        try await checkWorkspace(editor: editor, controller: controller, folder: folder)
        try await checkProfiles(editor: editor, controller: controller, status: menu)
        try await checkCloud(model: model, editor: editor, location: location)
        window.orderOut(nil)
        // 等系统完成窗口关闭、应用激活与通知投递，再固定本次检查的前台基准。
        try await Task.sleep(for: .milliseconds(250))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        model.showHUD()
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }),
              let content = panel.contentView else { throw TargetError("浮窗未展示") }
        precondition(!panel.canBecomeKey && !panel.canBecomeMain && panel.level == .floating)
        precondition(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        guard let host = content as? NSHostingView<HUDView> else { throw TargetError("缺少 HUD 视图") }
        let state = host.rootView.state
        precondition(NSApp.activationPolicy() == .accessory)
        precondition(state.profileBadge == "日常")
        precondition(!model.canApplySync && !model.installFromCloud(.empty))
        try await snapshot(content, name: "hud")
        guard state.visible, panel.isVisible else { throw TargetError("桌面检查期间 HUD 已收起。") }
        state.handle("a")
        guard state.router.path.last?.name == "常用应用" else { throw TargetError("没有进入常用应用分组。") }
        state.handle("z")
        precondition(state.feedback && state.router.items.count == 3)
        state.handle("backspace")
        precondition(state.router.path.isEmpty)
        precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        state.handle("escape")
        try await Task.sleep(for: .milliseconds(240))
        precondition(!panel.isVisible)
        try await checkSearchCapture()
        try await checkPaletteAndInput(model: model, front: front)
        try await checkLargePalette(front: front)
        try checkCreationConflict(in: folder)
        let broken = folder.appendingPathComponent("broken.json")
        let original = Data("{".utf8)
        try original.write(to: broken)
        let recovering = AppModel(location: broken)
        defer { recovering.shutDown() }
        precondition(recovering.errorMessage != nil)
        recovering.togglePause()
        var invalid = Config.empty
        invalid.menu = [Entry(name: "无效", kind: .website, value: "file:///tmp", key: "f")]
        precondition(!recovering.commit(invalid) && !recovering.canApplySync)
        let untouched = try Data(contentsOf: broken)
        precondition(untouched == original)
        try FileManager.default.removeItem(at: broken)
        precondition(!recovering.commit(.empty) && recovering.conflictCopy == .empty)
        precondition(!recovering.canApplySync && !FileManager.default.fileExists(atPath: broken.path))
        recovering.errorMessage = nil
        try original.write(to: broken)
        precondition(recovering.commit(.empty))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let preserved = try files.filter { $0.pathExtension == "bak" }.map { try Data(contentsOf: $0) }
        precondition(preserved == [original])
        let future = folder.appendingPathComponent("future.json")
        let futureData = Data(#"{"schemaVersion":999}"#.utf8)
        try futureData.write(to: future)
        let readOnly = AppModel(location: future)
        defer { readOnly.shutDown() }
        precondition(readOnly.errorMessage != nil && !readOnly.commit(.sample))
        let kept = try Data(contentsOf: future)
        precondition(kept == futureData)
        withExtendedLifetime(menu) {}
        print("界面、快捷键注册、菜单栏图标与浮窗焦点检查通过")
    }

    static func checkImportPreview(in folder: URL) throws {
        let location = folder.appendingPathComponent("config.json")
        let source = folder.appendingPathComponent("import.json")
        let active = Config.sample
        try ConfigStore.save(active, to: location)
        let before = try Data(contentsOf: location)
        let engine = HotkeyEngine()
        let model = AppModel(location: location, engine: engine)
        defer { model.shutDown() }
        model.togglePause()
        var refreshed = false
        model.statusChanged = { refreshed = true }
        let editor = SettingsState(model: model)

        let ids = (0..<128).map { String(repeating: "W", count: 251) + String(format: ".%03d", $0) }
        let key = Shortcut(key: "d", modifiers: [.option, .control])
        var incoming = Config(leader: .init(key: "padenter", modifiers: [.control, .option, .shift, .command]),
                              doubleTap: .rightOption, doNotDisturb: ids)
        incoming.profiles = (0..<Config.maximumProfiles).map { index in
            let item = Entry(name: String(repeating: "长", count: 4096), kind: .website,
                             value: "search\(index).example.org", shortcut: key,
                             query: "q={clipboard}&s={selection}", scope: .init(.include, bundleIDs: ids))
            return LauncherProfile(name: String(repeating: "场", count: 38) + "\(index)", hotkeys: [item])
        }
        incoming.activeProfileID = incoming.profiles[0].id
        try ConfigStore.save(incoming, to: source)
        let original = try Data(contentsOf: source)
        let candidate = try ConfigStore.load(from: source)
        let preview = ImportPreview(candidate)
        precondition(preview.destinations.count == Config.maximumProfiles)
        let view = ImportPreviewView.accessory(for: preview)
        // 同样显示三项时，名单长度和标识符长度都不能撑大预览。
        var short = candidate
        short.doNotDisturb = ["org.a", "org.b", "org.c", "org.d"]
        precondition(view.fittingSize == ImportPreviewView.accessory(for: ImportPreview(short)).fittingSize)
        short.doNotDisturb = []
        let empty = ImportPreviewView.accessory(for: ImportPreview(short))
        precondition(view.fittingSize.height >= empty.fittingSize.height + 3 * 12)

        let keys = [active.leader, incoming.leader, key] + active.hotkeys.compactMap(\.shortcut)
        func checkRegistrations() {
            precondition(!refreshed && model.shortcutRegistrations.isEmpty)
            precondition(keys.allSatisfy { engine.identifier(for: $0) == nil })
        }
        checkRegistrations()
        // 确认框接入视图时即隐藏，随后从模态事件循环检查真实布局并取消。
        final class Offscreen: NSView {
            override func viewWillMove(toWindow newWindow: NSWindow?) {
                super.viewWillMove(toWindow: newWindow)
                newWindow?.animationBehavior = .none
                newWindow?.alphaValue = 0
            }
        }
        view.addSubview(Offscreen(frame: .zero))
        var cancelled = false
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, view.window === window,
                      let content = window.contentView else { preconditionFailure("未显示导入确认框") }
                window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
                let cancel = checkImportLayout(view, in: content)
                checkRegistrations()
                cancelled = true
                cancel.performClick(nil)
            }
        }
        editor.replace(with: candidate, action: "导入配置", accessoryView: view)
        checkRegistrations()
        let after = try Data(contentsOf: location)
        let unchanged = try Data(contentsOf: source)
        precondition(cancelled && model.config == active && before == after && original == unchanged)
    }

    static func checkImportLayout(_ view: NSView, in content: NSView) -> NSButton {
        content.layoutSubtreeIfNeeded()
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            preconditionFailure("无法渲染导入确认框")
        }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            if let item = root as? T { return [item] }
            return root.subviews.flatMap { descendants(type, in: $0) }
        }
        let bounds = content.convert(content.bounds, to: nil)
        let frame = view.convert(view.bounds, to: nil)
        precondition(bounds.contains(frame) && frame.width == 360 && frame.height <= 420)
        // 场景和查询去向各有可独立滚动的视口，底部按钮完整位于预览下方。
        let lists = descendants(NSScrollView.self, in: view).map { $0.convert($0.visibleRect, to: nil) }
        precondition(lists.count == 2 && !lists[0].intersects(lists[1]))
        precondition(lists.allSatisfy { frame.contains($0) && $0.height >= 80 })
        let buttons = descendants(NSButton.self, in: content)
        guard let confirm = buttons.first(where: { $0.title == "导入配置" }),
              let cancel = buttons.first(where: { $0.title == "取消" }) else {
            preconditionFailure("缺少导入或取消按钮")
        }
        for button in [confirm, cancel] {
            let rect = button.convert(button.bounds, to: nil)
            precondition(button.isEnabled && !button.isHiddenOrHasHiddenAncestor)
            precondition(bounds.contains(rect) && rect.maxY <= frame.minY)
        }
        return cancel
    }

    // 在未显示的面板内投递本进程事件，保持手动暂停，不占用系统热键。
    static func checkBindingRecorder(_ editor: SettingsState) {
        let draft = editor.draft
        var begin: (() -> Void)?
        let recorder = KeyRecorder(model: editor.model, onRecord: editor.filterByBinding, onIssue: { _ in }) { _, start in
            begin = start
            return Text("按键查找")
        }
        let view = NSHostingView(rootView: recorder)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 32),
                            styleMask: .nonactivatingPanel, backing: .buffered, defer: false)
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        defer { begin = nil }
        func send(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeatKey, keyCode: code)!)
        }

        begin?()
        send(.keyDown, 0, .option)
        send(.keyDown, 8, .option)
        send(.keyUp, 0) // 旧的 A 抬起不能提交正在录制的 C。
        precondition(editor.model.recording && editor.bindingFilter == nil)
        // 丢失 ⌥C 的抬起，接着按 ⌃C。长按重复不能替换新候选。
        send(.keyDown, 8, .control)
        send(.keyDown, 8, .shift, repeatKey: true)
        send(.keyUp, 8)
        precondition(!editor.model.recording && editor.bindingFilter == Shortcut(key: "c", modifiers: [.control]))
        editor.filterByBinding(nil)

        let center = NSWorkspace.shared.notificationCenter
        for (suspend, resume) in [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                                  (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            begin?()
            send(.keyDown, 8, .option)
            center.post(name: suspend, object: nil)
            precondition(!editor.model.recording)
            center.post(name: resume, object: nil)
            begin?()
            send(.keyUp, 8)
            precondition(editor.model.recording && editor.bindingFilter == nil)
            send(.keyDown, 53)
            precondition(!editor.model.recording && editor.model.paused)
        }
        precondition(editor.draft == draft)
    }

    static func checkCreationConflict(in folder: URL) throws {
        // 悬空链接能稳定复现存在性检查未命中、独占创建时路径已占用的情况。
        let file = folder.appendingPathComponent("occupied.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: folder.appendingPathComponent("absent"))
        let engine = HotkeyEngine()
        let model = AppModel(location: file, engine: engine)
        defer { model.shutDown() }
        precondition(model.errorMessage != nil && !model.needsWelcome && !model.canApplySync)
        model.refreshHotkeys()
        precondition(engine.identifier(for: model.config.leader) == nil && model.registrationIssues.isEmpty)
    }

    static func checkIconCrop(in folder: URL) async throws {
        let url = folder.appendingPathComponent("icons.json")
        let model = AppModel(location: url)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)
        let before = try Data(contentsOf: url)
        let file = Bundle.main.url(forResource: "keyfurl-logo", withExtension: "png")!
        let image = try CustomIcon.preview(from: file)
        var crop = IconCrop(image: image)
        crop.resize(to: 0.5)
        crop.move(by: CGSize(width: 60, height: -120))
        let icon = try CustomIcon(image: image, crop: crop)
        let view = NSHostingView(rootView: IconCropEditor(image: image) { _ in }
            .background(Color(nsColor: .windowBackgroundColor)))
        view.setFrameSize(view.fittingSize)
        try await snapshot(view, name: "icon-crop")
        func request() -> SettingsState.IconRequest {
            SettingsState.IconRequest(url: file, entryID: editor.draft.id, revision: editor.draftRevision)
        }
        let stale = request()
        editor.iconRequest = stale
        precondition(!model.canApplySync && !editor.canMoveEntries && !editor.canSave)
        editor.iconRequest = nil
        editor.applyIcon(icon, for: stale)
        precondition(!editor.dirty && editor.draft.customIcon == nil)
        let current = request()
        editor.iconRequest = current
        editor.applyIcon(icon, for: current)
        editor.iconRequest = nil
        let unsaved = try Data(contentsOf: url)
        precondition(editor.canSave && editor.draft.customIcon == icon && unsaved == before)
        editor.save()
        let saved = try ConfigStore.load(from: url)
        precondition(saved.path(to: current.entryID).last?.customIcon == icon && !editor.dirty)
        editor.draft.customIcon = nil
        editor.cancelChanges()
        precondition(editor.draft.customIcon == icon)
        editor.draft.customIcon = nil
        editor.save()
        let restored = try Data(contentsOf: url)
        precondition(before == restored)
        print("图片裁剪、过期回调、草稿保存、取消和恢复默认图标检查通过")
    }

    static func checkSidebarMove(in folder: URL) async throws {
        let url = folder.appendingPathComponent("sidebar-move.json")
        let child = Entry(name: "文档", kind: .file, value: "/tmp/", key: "d")
        let group = Entry(name: "来源", key: "s", children: [child])
        let other = Entry(name: "目标", key: "t")
        let conflict = Entry(name: "停用仍占键", kind: .file, value: "/tmp/", enabled: false, key: "d")
        let original = Config(menu: [group, other, conflict], hotkeys: Config.sample.hotkeys)
        try ConfigStore.save(original, to: url)
        let model = AppModel(location: url)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)
        precondition(SidebarDrop.destination(over: nil, y: 6) == .root)
        precondition(SidebarDrop.destination(over: other, y: 4) == .before(other.id))
        precondition(SidebarDrop.destination(over: other, y: 19) == .inside(other.id))
        precondition(SidebarDrop.destination(over: other, y: 35) == .after(other.id))
        precondition(SidebarDrop.destination(over: child, y: 12) == .before(child.id))
        precondition(SidebarDrop.destination(over: child, y: 28) == .after(child.id))

        guard let ticket = editor.beginDrag(child) else { throw TargetError("无法开始侧栏拖动。") }
        precondition(editor.acceptsDrag(over: other) && !editor.acceptsDrag(over: original.hotkeys[0]))
        precondition(editor.finishDrag(ticket, to: .inside(other.id)))
        precondition(!editor.finishDrag(ticket, to: .root))
        precondition(editor.parent == other.id && editor.draft == child && editor.expanded.contains(other.id))
        precondition(editor.sidebarReveal?.id == child.id && !editor.dirty)
        let moved = try ConfigStore.load(from: url)
        precondition(moved == model.config && moved.menu[0].children.isEmpty && moved.menu[1].children == [child])

        let bytes = try Data(contentsOf: url)
        let reveal = editor.sidebarReveal
        precondition(!editor.move(child.id, to: .root) && model.errorMessage != nil)
        precondition(editor.sidebarReveal == reveal && editor.parent == other.id)
        model.errorMessage = nil
        precondition(!editor.move(child.id, to: .inside(other.id)) && model.errorMessage == nil)
        editor.search = "文档"
        precondition(editor.beginDrag(child) == nil && !editor.move(child.id, to: .inside(group.id)))
        precondition(model.errorMessage == nil)
        editor.search = ""
        editor.draft.name = "未保存"
        precondition(editor.beginDrag(child) == nil && !editor.move(child.id, to: .inside(group.id)))
        precondition(model.errorMessage == nil)
        let unchanged = try Data(contentsOf: url)
        precondition(unchanged == bytes && editor.draft.name == "未保存")
        editor.cancelChanges()
        model.errorMessage = nil
        let old = editor.beginDrag(child)!
        let fresh = editor.beginDrag(moved.menu[1])!
        precondition(!editor.acceptsDrag(over: child) && !editor.finishDrag(old, to: .root))
        precondition(editor.finishDrag(fresh, to: .inside(group.id)))
        precondition(editor.draft == child && editor.parent == other.id && editor.expanded.contains(group.id))
        precondition(model.config.path(to: child.id).map(\.id) == [group.id, other.id, child.id])
        let stale = editor.beginDrag(child)!
        precondition(editor.move(other.id, to: .root))
        precondition(!editor.finishDrag(stale, to: .inside(group.id)))
        let saved = model.config
        try ConfigStore.save(.empty, to: url)
        precondition(!editor.move(child.id, to: .inside(group.id)))
        let disk = try ConfigStore.load(from: url)
        precondition(model.config == saved && disk == .empty && editor.draft == child && editor.parent == other.id)
        print("跨层拖动、选中与展开、拖动过期、冲突和保存失败回滚检查通过")
    }

    static func checkSiblingSwap(in folder: URL) throws {
        let location = folder.appendingPathComponent("swap.json")
        let site = Entry(name: "查询", kind: .website, value: "example.org", key: "s")
        let file = Entry(name: "文档", kind: .file, value: "/tmp/", enabled: false, key: "f")
        let initial = Config(menu: [Entry(name: "常用", key: "g", children: [site, file])])
        try ConfigStore.save(initial, to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)
        let filter = Shortcut(key: "s", modifiers: [])
        editor.filterByBinding(filter)
        editor.draft.name = "资料"
        editor.draft.value = "docs.example.org"
        editor.draft.enabled = false
        editor.draft.key = "f"
        let edited = editor.draft
        precondition(editor.bindingIssue != nil && !editor.canSave && editor.swapCandidate == file)
        editor.recordingIssue = "录制中断"
        precondition(editor.swapCandidate == nil)
        editor.recordingIssue = nil
        editor.swapSiblingKey()
        precondition(editor.bindingIssue == nil && editor.canSave && editor.swapHint != nil)
        precondition(editor.draft == edited && model.config == initial && editor.bindingFilter == filter)
        editor.cancelChanges()
        precondition(!editor.dirty && editor.draft == site && editor.swapHint == nil)
        precondition(editor.bindingFilter == filter && !editor.move(site.id, to: .before(file.id)))
        model.errorMessage = nil
        let unchanged = try ConfigStore.load(from: location)
        precondition(unchanged == initial)

        editor.draft.key = "f"
        editor.swapSiblingKey()
        editor.draft.name = "查询资料"
        var expected = initial
        expected.menu[0].children[0].key = "f"
        expected.menu[0].children[0].name = "查询资料"
        expected.menu[0].children[1].key = "s"
        precondition(!editor.move(site.id, to: .before(file.id)))
        try ConfigStore.save(.empty, to: location)
        let external = try Data(contentsOf: location)
        editor.save()
        precondition(model.conflictCopy == expected && model.config == initial && editor.canSave)
        precondition(editor.bindingFilter == filter)
        let unchangedExternal = try Data(contentsOf: location)
        precondition(unchangedExternal == external)
        model.errorMessage = nil
        try ConfigStore.save(initial, to: location)
        editor.expanded.removeAll()
        editor.save()
        let saved = try ConfigStore.load(from: location)
        precondition(saved == expected && model.config == expected && editor.draft.id == site.id)
        precondition(!editor.dirty && editor.swapHint == nil)
        guard !editor.isFiltering, editor.page == .entry, editor.expanded.contains(initial.menu[0].id) else {
            throw TargetError("交换按键保存成功后，侧栏未显示原选中项。")
        }
    }

    static func checkEntryCopy(in folder: URL) throws {
        let location = folder.appendingPathComponent("entry-copy.json")
        let item = Entry(name: "资料", kind: .file, value: "/tmp/", key: "f")
        let parent = Entry(name: "目标", key: "p", children: [item])
        let site = Entry(name: "搜索", kind: .website, value: "example.org", key: "s", query: "q={input}")
        let group = Entry(name: "查询", key: "g", children: [site])
        let direct = Entry(name: "工作区", kind: .workspace, shortcut: .init(key: "w", modifiers: [.option]),
                           targets: [.init(kind: .website, value: "example.org", browser: .chrome, browserProfile: "Default")],
                           scope: .init(.include, bundleIDs: ["com.apple.finder"]))
        let keys = Array("abcdefghijklmnop").map(String.init)
        let root = Entry(name: String(repeating: "长", count: 8192), key: "a", children: keys.map { key in
            Entry(name: "分组", key: key, children: keys.map { Entry(name: "子项", key: $0) })
        })
        let source = LauncherProfile(name: "来源", menu: [group, root], hotkeys: [direct])
        var initial = Config(menu: [parent])
        initial.profiles.append(source)
        try ConfigStore.save(initial, to: location)
        let baseline = try Data(contentsOf: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)

        // 来源含 16 个分组，每组 16 项。显示标题不得反复拼入完整祖先名。
        let options = CreateMenu(editor: editor).copyOptions(editor.config.profiles[1].menu)
        precondition(options.count == 275 && options[2].entry == root)
        precondition(options.last?.title.hasSuffix("分组 · P › 子项 · P") == true)
        precondition(options.allSatisfy { $0.title.utf8.count <= 384 })

        func discard(_ entry: Entry, to destination: SettingsState.Page? = nil) {
            editor.copy(entry)
            let copyID = editor.draft.id
            precondition(editor.isNew && editor.dirty)
            if let destination {
                var confirmed = false
                RunLoop.main.perform(inModes: [.modalPanel]) {
                    MainActor.assumeIsolated {
                        confirmed = true
                        NSApp.stopModal(withCode: .alertFirstButtonReturn)
                    }
                }
                editor.navigate(to: destination)
                precondition(confirmed)
            } else { editor.cancelChanges() }
            precondition(editor.page == (destination ?? .general) && !editor.dirty)
            precondition(!editor.isNew && !editor.global && editor.parent == nil)
            precondition(editor.draft.id != copyID && editor.draft == Entry(id: editor.draft.id))
        }
        discard(group)
        discard(direct)
        discard(group, to: .general)
        discard(direct, to: .leader)

        editor.filterByBinding(.init(key: "f", modifiers: []))
        editor.copy(item)
        precondition(editor.isNew && editor.parent == parent.id && !editor.isFiltering && !editor.canSave)
        editor.draft.key = "c"
        precondition(editor.canSave)
        editor.cancelChanges()
        let unchanged = try Data(contentsOf: location)
        precondition(unchanged == baseline && model.config == initial && !editor.dirty && !editor.isNew)

        editor.copy(group, parent: parent.id)
        let inspector = Inspector(editor: editor)
        let child = editor.draft.children[0]
        precondition(child.id != site.id && inspector.memberAction(for: child) == nil)
        precondition(editor.draft.key == nil && !editor.canSave && model.config == initial)
        editor.draft.key = item.key
        precondition(!editor.canSave && editor.bindingIssue != nil && editor.swapCandidate == nil)
        editor.draft.key = "r"
        let copy = editor.draft

        // 只改变原件字节，解码后的配置完全相同，仍须拒绝覆盖并保留草稿。
        let external = baseline + Data([0x0a])
        try external.write(to: location, options: .atomic)
        editor.save()
        let retained = try Data(contentsOf: location)
        precondition(retained == external && model.config == initial && model.conflictCopy != nil)
        precondition(editor.isNew && editor.draft == copy && editor.canSave && editor.sidebarReveal == nil)
        precondition(inspector.memberAction(for: child) == nil)
        model.errorMessage = nil
        try baseline.write(to: location, options: .atomic)
        editor.expanded.removeAll()
        editor.save()
        let saved = try ConfigStore.load(from: location)
        precondition(saved == model.config && saved.menu[0].children == [item, copy])
        precondition(saved.activeProfileID == initial.activeProfileID && saved.profiles[1] == source)
        precondition(!editor.dirty && !editor.isNew && editor.page == .entry && editor.draft == copy)
        precondition(editor.expanded.contains(parent.id) && editor.sidebarReveal?.id == copy.id)
        inspector.memberAction(for: child)?()
        precondition(editor.draft == child && editor.parent == copy.id)

        editor.copy(direct)
        precondition(editor.global && editor.draft.shortcut == nil && !editor.canSave)
        editor.draft.shortcut = try availableShortcut(for: model)
        let workspace = editor.draft
        editor.save()
        let final = try ConfigStore.load(from: location)
        precondition(final.hotkeys == [workspace] && final.profiles[1] == source && final.activeProfileID == initial.activeProfileID)
        precondition(!editor.dirty && editor.draft == workspace && editor.sidebarReveal?.id == workspace.id)
    }

    static func checkSaveSelection(in folder: URL) throws {
        let location = folder.appendingPathComponent("selection.json")
        let item = Entry(name: "甲", kind: .file, value: "/tmp/", key: "a")
        let other = Entry(name: "乙", key: "b")
        let group = Entry(name: "资料", key: "g", children: [item, other])
        let root = Entry(name: "工作", key: "w", children: [group])
        try ConfigStore.save(Config(menu: [root]), to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)

        func saveKeepingFilter(_ filter: Shortcut?, search: String = "") {
            let edited = editor.draft
            editor.save()
            precondition(!editor.dirty && editor.draft == edited)
            precondition(editor.bindingFilter == filter && editor.search == search && editor.sidebarReveal == nil)
            precondition(!editor.move(item.id, to: .before(other.id)))
            model.errorMessage = nil
        }

        let single = Shortcut(key: "a", modifiers: [])
        editor.filterByBinding(single)
        editor.select(item)
        editor.draft.name = "甲改名"
        saveKeepingFilter(single)
        editor.draft.value = "/tmp/example.txt"
        saveKeepingFilter(single)

        // 查找 B 时只有乙命中，改动甲不应清除筛选。
        let unrelated = Shortcut(key: "b", modifiers: [])
        editor.filterByBinding(unrelated)
        editor.draft.key = "c"
        saveKeepingFilter(unrelated)
        editor.filterByBinding(nil)
        editor.search = "c"
        editor.draft.key = "a"
        saveKeepingFilter(nil, search: "c")

        func saveAndCheckSelection(_ filter: Shortcut) {
            precondition(editor.bindingFilter == filter && editor.canSave)
            let edited = editor.draft
            editor.expanded.removeAll()
            editor.save()
            precondition(!editor.dirty && !editor.isFiltering && editor.page == .entry && editor.draft.id == item.id)
            let path = editor.config.path(to: item.id)
            precondition(path.last == edited && path.dropLast().allSatisfy { editor.expanded.contains($0.id) })
        }

        let direct = try availableShortcut(for: model)
        let plain = Shortcut(key: direct.key, modifiers: [])
        editor.filterByBinding(single)
        editor.draft.key = plain.key
        saveAndCheckSelection(single)
        editor.filterByBinding(plain)
        editor.global = true
        editor.draft.shortcut = direct
        saveAndCheckSelection(plain)
        precondition(editor.config.hotkeys.first?.id == item.id)
        editor.filterByBinding(direct)
        editor.global = false
        editor.parent = group.id
        editor.draft.key = plain.key
        saveAndCheckSelection(direct)
        precondition(editor.parent == group.id)

        // 优先覆盖已在系统设置中关闭的截屏键。全程暂停注册，只写临时配置。
        let screenshot = Shortcut(key: "3", modifiers: [.command, .shift])
        let common = [screenshot, Shortcut(key: "q", modifiers: [.command]), Shortcut(key: "w", modifiers: [.command])]
        if let key = common.first(where: { !model.systemShortcuts.contains($0) }) {
            editor.create(.application, global: true)
            editor.draft.name = "浏览器"
            editor.draft.value = "/Applications/Safari.app"
            editor.draft.shortcut = key
            precondition(editor.shortcutWarning != nil && editor.bindingIssue == nil && editor.canSave)
            editor.save()
            let saved = try ConfigStore.load(from: location)
            precondition(!editor.dirty && saved.hotkeys.last?.shortcut == key)
            editor.navigate(to: .leader)
            editor.leader = key
            precondition(editor.bindingIssue != nil && !editor.canSave)
            print("常用组合键提醒、直接保存和引导键冲突检查通过", key.symbols.joined())
        }
    }

    static func checkSystemShortcutChanges(in folder: URL) throws {
        // 只注册测试用数字键，截屏键始终留在草稿中，模拟在系统设置中打开和关闭占用。
        let location = folder.appendingPathComponent("system-shortcuts.json")
        let key = Shortcut(key: "pad7", modifiers: Set(Modifier.allCases))
        let screenshot = Shortcut(key: "3", modifiers: [.shift, .command])
        let direct = Entry(name: "资料", kind: .file, value: "/tmp/", shortcut: key)
        let config = Config(leader: .init(key: "pad6", modifiers: Set(Modifier.allCases)), hotkeys: [direct])
        try ConfigStore.save(config, to: location)
        var occupied = Set<Shortcut>()
        let engine = HotkeyEngine()
        let model = AppModel(location: location, engine: engine, readSystemShortcuts: { occupied })
        defer { model.shutDown() }
        model.refreshHotkeys()
        let editor = SettingsState(model: model)
        editor.draft.shortcut = screenshot
        guard engine.identifier(for: key) != nil, editor.canSave, editor.shortcutWarning != nil else {
            throw TargetError("测试快捷键未注册或未显示截屏键提示。")
        }
        model.frontmostChanged(to: "com.apple.systempreferences")
        occupied = [key, screenshot]
        model.frontmostChanged(to: "app.test")
        guard engine.identifier(for: key) == nil, !editor.canSave, editor.bindingIssue != nil,
              editor.shortcutWarning == nil else { throw TargetError("系统重新占用后仍保留旧注册或保存提示。") }
        model.frontmostChanged(to: "com.apple.systempreferences")
        occupied = []
        model.frontmostChanged(to: "app.test")
        precondition(engine.identifier(for: key) != nil && editor.canSave && editor.shortcutWarning != nil)
        let saved = try ConfigStore.load(from: location)
        precondition(editor.draft.shortcut == screenshot && model.config == config && saved == config)
        print("系统重新占用和释放快捷键时更新注册与草稿提示通过")
    }

    static func availableShortcut(for model: AppModel) throws -> Shortcut {
        let shortcuts = ["d", "e", "f"].map { Shortcut(key: $0, modifiers: Set(Modifier.allCases)) }
        guard let direct = shortcuts.first(where: { !model.systemShortcuts.contains($0) }) else {
            throw TargetError("测试用的直达快捷键均已被系统占用。")
        }
        return direct
    }

    static func checkSidebarScroll(in folder: URL) async throws {
        let location = folder.appendingPathComponent("scroll.json")
        var menu = "abcdefghijklmnopqrstuvwxyz".map {
            Entry(name: "项目" + $0.uppercased(), kind: .file, value: "/tmp/", customIcon: testIcon, key: String($0))
        }
        let group = Entry(name: "内层", key: "g")
        let middle = Entry(name: "中层", key: "c", children: [group])
        // 分组放在列表中段，滚到文档末尾无法露出它的深层子项。
        let groupIndex = 12
        menu[groupIndex] = Entry(name: "项目M", key: "m", children: [middle])
        let item = menu[25]
        let source = Entry(name: "跨场景副本", key: "g", children: [Entry(name: "子分组", key: "s")])
        var initial = Config(menu: menu)
        initial.profiles.append(LauncherProfile(name: "来源", menu: [source]))
        try ConfigStore.save(initial, to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)
        let view = NSHostingView(rootView: Sidebar(editor: editor))
        let panel = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 304, height: 576),
                            styleMask: .nonactivatingPanel, backing: .buffered, defer: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func layout() async throws {
            try await Task.sleep(for: .milliseconds(80))
            view.layoutSubtreeIfNeeded()
        }
        try await layout()
        guard let scroll = descendant(NSScrollView.self, in: view), let document = scroll.documentView else {
            throw TargetError("未找到侧栏滚动视图。")
        }
        func checkTop() async throws {
            try await layout()
            precondition(scroll.documentVisibleRect.minY == 0 && editor.sidebarReveal == nil)
        }
        func filter(_ shortcut: Shortcut) async throws {
            editor.filterByBinding(shortcut)
            try await layout()
            precondition(BindingLookup.matches(for: shortcut, in: editor.config).map(\.id) == [item.id])
            precondition(scroll.documentVisibleRect.minY == 0 && document.bounds.height < scroll.documentVisibleRect.height)
        }

        let single = Shortcut(key: "z", modifiers: [])
        editor.select(item)
        try await checkTop()
        try await filter(single)
        // 单项筛选时实测菜单首行下沿，扣除栈底留白。普通行高 38 pt，行间距 2 pt。
        let bottomPadding: CGFloat = 16
        let rowHeight: CGFloat = 38
        let firstRowBottom = document.bounds.maxY - bottomPadding
        editor.filterByBinding(nil)
        try await checkTop()
        editor.search = "项目"
        editor.draft.name = "项目Z改名"
        editor.save()
        try await checkTop()
        precondition(!editor.dirty && editor.search == "项目")
        try await filter(single)
        editor.draft.name = item.name
        editor.save()
        try await checkTop()
        precondition(!editor.dirty && editor.bindingFilter == single)
        editor.draft.key = "1"
        editor.cancelChanges()
        try await checkTop()
        editor.draft.key = "1"
        try ConfigStore.save(.empty, to: location)
        editor.save()
        try await checkTop()
        precondition(model.conflictCopy != nil && editor.bindingFilter == single && editor.dirty)
        model.errorMessage = nil
        try ConfigStore.save(model.config, to: location)

        func saveAndCheckRow(_ action: String) async throws {
            let request = editor.sidebarReveal
            precondition(editor.canSave)
            editor.save()
            try await layout()
            precondition(!editor.isFiltering && !editor.dirty && editor.draft.id == item.id)
            precondition(editor.sidebarReveal != request && editor.sidebarReveal?.id == item.id)
            // 菜单中的 Z 在根层末尾或 M 的单支路径上，直达项则在整份文档的最后一行。
            let ancestors = editor.config.path(to: item.id).dropLast()
            precondition(ancestors.allSatisfy { editor.expanded.contains($0.id) })
            let index = ancestors.isEmpty ? menu.count - 1 : groupIndex + ancestors.count
            let bottom = editor.global ? document.bounds.maxY - bottomPadding
                : firstRowBottom + CGFloat(index) * (rowHeight + 2)
            let visible = scroll.documentVisibleRect
            guard visible.minY <= bottom - rowHeight && bottom <= visible.maxY else {
                throw TargetError("\(action)后 Z 行 \(bottom - rowHeight)…\(bottom) 未完全滚入侧栏视口 \(visible)。")
            }
        }

        try await saveAndCheckRow("改键")
        try await filter(Shortcut(key: "1", modifiers: []))
        editor.draft.key = "a"
        editor.swapSiblingKey()
        try await saveAndCheckRow("同级交换")
        try await filter(Shortcut(key: "a", modifiers: []))
        let direct = try availableShortcut(for: model)
        editor.global = true
        editor.draft.shortcut = direct
        try await saveAndCheckRow("菜单转直达")
        try await filter(direct)
        editor.global = false
        editor.parent = group.id
        editor.draft.key = "z"
        try await saveAndCheckRow("直达转深层菜单")
        precondition(editor.parent == group.id)

        let visible = scroll.documentVisibleRect
        editor.select(menu[1])
        try await layout()
        precondition(scroll.documentVisibleRect == visible)

        // 折叠所有分组，从列表上端保存副本，新增行应完整滚入视口。
        editor.expanded.removeAll()
        editor.copy(source)
        editor.draft.key = "2"
        let copy = editor.draft
        scroll.contentView.scroll(to: .zero)
        try await layout()
        let bottom = firstRowBottom + CGFloat(editor.config.menu.count) * (rowHeight + 2)
        precondition(scroll.documentVisibleRect.maxY < bottom - rowHeight)
        editor.save()
        try await layout()
        precondition(editor.config.menu.last == copy && editor.sidebarReveal?.id == copy.id)
        guard scroll.documentVisibleRect.minY <= bottom - rowHeight, bottom <= scroll.documentVisibleRect.maxY else {
            throw TargetError("保存后新增副本未完整滚入侧栏视口。")
        }
    }

    static func checkSaveConflicts(_ editor: SettingsState, at location: URL) throws {
        let model = editor.model
        let original = try Data(contentsOf: location)
        let active = model.config
        let draft = editor.draft
        let external = try ConfigStore.encoded(.empty)
        try external.write(to: location, options: .atomic)
        for deleted in [false, true] {
            if deleted { try FileManager.default.removeItem(at: location) }
            editor.save()
            precondition(editor.dirty && editor.isNew && editor.draft == draft && editor.canSave)
            precondition(model.config == active && !model.canApplySync)
            precondition(model.errorMessage?.contains(deleted ? "找不到" : "外部修改") == true)
            guard let copy = model.conflictCopy else { throw TargetError("缺少可另存的草稿。") }
            do { try model.export(copy, to: location); preconditionFailure("副本覆盖了活动配置") }
            catch is TargetError {}
            let exported = location.deletingLastPathComponent().appendingPathComponent("draft.json")
            try model.export(copy, to: exported)
            let saved = try ConfigStore.load(from: exported)
            precondition(saved.menu.last?.id == draft.id && saved.menu.last?.value == "https://example.com")
            let disk = try? Data(contentsOf: location)
            precondition(deleted ? disk == nil : disk == external)
            model.errorMessage = nil
            precondition(editor.draft == draft && editor.dirty && model.conflictCopy == nil)
        }
        try original.write(to: location, options: .atomic)
    }

    static func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }

    // 通过真实菜单打开设置表单。全部检查使用合成结果，不访问网络或打开浏览器。
    static func checkUpdates(in folder: URL) async throws {
        let location = folder.appendingPathComponent("updates.json")
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.needsWelcome = false
        model.togglePause()
        let before = try Data(contentsOf: location)
        let settings = SettingsWindow(model: model)
        let status = StatusMenu(model: model, settings: settings)
        defer { NSStatusBar.system.removeStatusItem(status.item) }
        let window = settings.present()
        defer { window.close() }
        guard let editor = model.editor, let menu = status.item.menu else { throw TargetError("未建立设置和菜单。") }
        editor.draft.name = "保留草稿"
        let draft = editor.draft
        var calls = 0, cancelled = false
        let available = UpdateCheck.available(version: "1.10.2", page: UpdateCheck.releasesPage)
        let expected: [UpdateCheck?] = [nil, .failed(.network), available, .current]
        editor.updates.fetch = {
            calls += 1
            switch calls {
            case 1:
                do { try await Task.sleep(for: .seconds(10)) } catch { cancelled = true }
                return .current
            case 2: return .failed(.network)
            case 3: return available
            default: return .current
            }
        }
        status.menuNeedsUpdate(menu)
        guard let index = menu.items.firstIndex(where: { $0.title == tr("检查更新…") }) else {
            throw TargetError("找不到检查更新入口。")
        }
        precondition(calls == 0 && status.validateMenuItem(menu.items[index]))
        for (offset, name) in ["checking", "offline", "available", "current"].enumerated() {
            if offset == 2 {
                model.display.language = .english
                model.display.appearance = .dark
                editor.updates.check()
                editor.updates.check()
            } else {
                menu.performActionForItem(at: index)
                settings.checkForUpdates()
            }
            try await Task.sleep(for: .milliseconds(350))
            guard let sheet = window.attachedSheet, let view = sheet.contentView,
                  !status.validateMenuItem(menu.items[index]) else { throw TargetError("检查更新表单未显示或允许重复打开。") }
            try await snapshot(view, name: "update-" + name)
            precondition(calls == offset + 1 && editor.updates.result == expected[offset] && editor.dirty && editor.draft == draft)
            if offset == 1 { continue } // 断网后在原表单内重试。
            editor.updates.isPresented = false
            for _ in 0..<40 {
                if cancelled && settings.canCheckForUpdates { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard window.attachedSheet == nil && cancelled && settings.canCheckForUpdates else {
                throw TargetError("检查更新取消异常，仍显示表单 \(window.attachedSheet != nil)，已取消请求 \(cancelled)，可再次检查 \(settings.canCheckForUpdates)。")
            }
        }
        status.menuNeedsUpdate(menu)
        precondition(menu.items.contains { $0.title == "Check for Updates…" })
        let after = try Data(contentsOf: location)
        precondition(before == after && editor.dirty && editor.draft == draft)
        editor.cancelChanges()
        print("检查更新的按需请求、取消、重复点击、重试、新版、当前版本和草稿保护通过")
    }

    static func checkDisplay(in folder: URL) async throws {
        let suite = "app.keyfurl.DisplayTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let previous = NSApp.appearance
        let language = InterfaceLanguage.current
        defer {
            defaults.removePersistentDomain(forName: suite)
            language.apply()
            NSApp.appearance = previous
        }
        let preferences = DisplayPreferences(defaults: defaults)
        precondition(preferences.appearance == .system && preferences.language == .chinese)
        preferences.appearance = .dark
        preferences.language = .english
        let restored = DisplayPreferences(defaults: UserDefaults(suiteName: suite))
        precondition(restored.appearance == .dark && restored.language == .english)
        precondition(NSApp.appearance?.name == .darkAqua && tr("通用设置") == "General")
        restored.appearance = .system
        restored.language = .chinese
        precondition(NSApp.appearance == nil && tr("通用设置") == "通用设置")

        let url = folder.appendingPathComponent("display.json")
        let model = AppModel(location: url)
        defer { model.shutDown() }
        let before = try Data(contentsOf: url)
        let editor = SettingsState(model: model)
        let controller = NSHostingController(rootView: SettingsRoot(editor: editor))
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(NSSize(width: 828, height: 576))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let menu = StatusMenu(model: model, settings: SettingsWindow(model: model))
        defer { NSStatusBar.system.removeStatusItem(menu.item) }
        model.needsWelcome = false
        editor.navigate(to: .general)
        model.display.appearance = .light
        try await snapshot(controller.view, name: "general-zh-light")
        func languagePicker(in view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton, button.itemTitles == ["简体中文", "English"] { return button }
            for child in view.subviews {
                if let match = languagePicker(in: child) { return match }
            }
            return nil
        }
        guard let picker = languagePicker(in: controller.view), let action = picker.action
        else { throw TargetError("未找到语言选择器。") }
        picker.selectItem(at: 1)
        precondition(picker.sendAction(action, to: picker.target))
        try await Task.sleep(for: .milliseconds(100))
        precondition(picker.accessibilityLabel() == "Language" && window.effectiveAppearance.name == .aqua)
        model.display.appearance = .dark
        try await snapshot(controller.view, name: "general-en-dark")
        precondition(model.display.language == .english && window.effectiveAppearance.name == .darkAqua)
        menu.menuNeedsUpdate(menu.item.menu!)
        precondition(menu.item.menu?.items.first?.title == "Open Launcher Menu")
        let commandQ = Shortcut(key: "q", modifiers: [.command])
        precondition(ConflictDetector.warning(for: commandQ)?.contains("Quit App") == true)
        precondition(QuerySource.clipboard.title == "Clipboard" && EntryKind.group.title == "Group")
        model.needsWelcome = true
        try await snapshot(controller.view, name: "welcome-en-dark")
        model.needsWelcome = false
        editor.select(model.config.hotkeys[0])
        try await snapshot(controller.view, name: "direct-en-dark")
        editor.draft.name = "名称 %2F"
        let draft = editor.draft
        model.display.language = .chinese
        model.display.appearance = .light
        await nextTurn()
        menu.menuNeedsUpdate(menu.item.menu!)
        precondition(menu.item.menu?.items.first?.title == "展开引导菜单")
        precondition(ConflictDetector.warning(for: commandQ)?.contains("退出应用") == true)
        precondition(editor.dirty && editor.draft == draft && window.effectiveAppearance.name == .aqua)
        let after = try Data(contentsOf: url)
        precondition(after == before)
        print("中英文切换、独立外观、偏好恢复、菜单和草稿保护检查通过")
    }

    static func checkPicker() async throws {
        let first = UUID()
        let second = UUID()
        var selection: UUID? = second
        let picker = OptionPicker("测试分组", selection: Binding(get: { selection }, set: { selection = $0 }),
                                  options: [("无", nil), ("同名", first), ("同名", second)])
        let view = NSHostingView(rootView: picker)
        view.frame = NSRect(x: 0, y: 0, width: 180, height: 32)
        view.layoutSubtreeIfNeeded()
        guard let control = descendant(NSPopUpButton.self, in: view), let action = control.action else {
            throw TargetError("未创建原生下拉控件。")
        }
        precondition(control.itemTitles == ["无", "同名", "同名"] && control.indexOfSelectedItem == 2)
        control.selectItem(at: 1)
        precondition(control.sendAction(action, to: control.target) && selection == first)
        control.selectItem(at: 0)
        precondition(control.sendAction(action, to: control.target) && selection == nil)
        let immutable = OptionPicker("未提交的切换", selection: .constant(first), options: [("原场景", first), ("新场景", second)])
        view.rootView = immutable
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        guard let locked = descendant(NSPopUpButton.self, in: view), let choose = locked.action else {
            throw TargetError("无法更新原生下拉选项。")
        }
        locked.selectItem(at: 1)
        precondition(locked.sendAction(choose, to: locked.target) && locked.indexOfSelectedItem == 0)
    }

    static func checkCloud(model: AppModel, editor: SettingsState, location: URL) async throws {
        let original = model.config
        let before = try Data(contentsOf: location)
        precondition(!model.cloud.enabled && !CloudStorage.signedForCloud)
        model.cloud.setEnabled(true)
        precondition(!model.cloud.enabled && model.cloud.needsAttention && model.cloud.message != nil)
        let after = try Data(contentsOf: location)
        precondition(before == after)

        // 使用与云端相同的系统文件协调器，只把两侧 URL 放在本次测试的临时目录。
        let documents = location.deletingLastPathComponent().appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let remote = documents.appendingPathComponent(CloudStorage.fileName)
        let storage = CloudStorage()
        let (initial, _) = try await storage.reconcile(local: location, expected: original, remote: remote,
                                                       common: nil, initial: nil, account: nil)
        precondition(initial.plan == .upload(conflict: false))
        var incoming = original
        try incoming.renameProfile(incoming.profiles[1].id, to: "演示")
        try ConfigStore.save(incoming, to: remote)
        let (updated, _) = try await storage.reconcile(local: location, expected: original, remote: remote,
                                                       common: initial.common, initial: nil, account: nil)
        precondition(updated.incoming == incoming && updated.conflicts.isEmpty)
        editor.draft.name = "未保存"
        precondition(editor.dirty && !model.installFromCloud(incoming))
        precondition(model.config == original && editor.draft.name == "未保存")
        editor.cancelChanges()
        try ConfigStore.save(.empty, to: location)
        precondition(!model.installFromCloud(incoming))
        precondition(model.errorMessage?.contains("外部修改") == true && model.conflictCopy == nil)
        model.errorMessage = nil
        let changed = try ConfigStore.load(from: location)
        precondition(changed == .empty)
        try ConfigStore.save(original, to: location)
        precondition(model.installFromCloud(incoming))
        let applied = try ConfigStore.load(from: location)
        precondition(applied == incoming && !editor.dirty)
        print("无云签名本地降级、文件协调、草稿保护与远端候选应用通过")
    }

    static func checkProfiles(editor: SettingsState, controller: NSHostingController<SettingsRoot>, status: StatusMenu) async throws {
        let model = editor.model
        let daily = model.config.activeProfileID
        let original = model.config.menu
        var next = model.config
        try next.createProfile(name: "工作")
        next.doubleTap = .rightCommand
        next.doNotDisturb = ["app.keyfurl.ExampleGame"]
        precondition(model.commit(next))
        editor.resetAfterReplacement()
        precondition(editor.config.menu.isEmpty && editor.page == .general)
        guard let menu = status.item.menu else { throw TargetError("菜单未建立") }
        status.menuNeedsUpdate(menu)
        guard let index = menu.items.firstIndex(where: { $0.representedObject as? UUID == daily }) else {
            throw TargetError("菜单栏没有场景选择项")
        }
        precondition(menu.items.first { $0.title == "工作" }?.state == .on)
        menu.performActionForItem(at: index)
        precondition(model.config.activeProfileID == daily && model.config.menu == original)
        try await snapshot(controller.view, name: "profiles")
        if let window = controller.view.window {
            window.setContentSize(NSSize(width: 828, height: 576))
            try await snapshot(controller.view, name: "general-compact")
            window.setContentSize(NSSize(width: 960, height: 660))
        }
        // 主菜单打开后收到免打扰通知，延迟展开的子菜单仍应使用原来的共享组。
        status.menuNeedsUpdate(menu)
        guard let details = menu.items.first(where: { $0.title.hasPrefix("直达键状态") })?.submenu else {
            throw TargetError("菜单栏没有直达键状态")
        }
        model.frontmostChanged(to: "app.keyfurl.ExampleGame")
        precondition(model.quiet && model.effectivelyPaused && status.item.button?.toolTip?.contains("免打扰") == true)
        status.menuNeedsUpdate(details)
        precondition(details.items.filter { $0.title.contains("共享触发") }.count == 2)
        model.togglePause()
        model.frontmostChanged(to: "com.example.other")
        precondition(model.paused && !model.quiet && model.effectivelyPaused)
        model.togglePause()
        precondition(!model.effectivelyPaused)
        editor.select(model.config.hotkeys[1])
        editor.draft.scope = .init(.include)
        precondition(!editor.canSave)
        editor.draft.scope.bundleIDs = ["com.apple.Safari", "com.apple.TextEdit"]
        precondition(editor.canSave)
        try await snapshot(controller.view, name: "scope")
        editor.save()
        precondition(model.registrationIssues.isEmpty)
        if !AXIsProcessTrusted() { precondition(model.gestureUnavailable) }
        var disabled = model.config
        disabled.doubleTap = nil
        precondition(model.commit(disabled))
        precondition(!model.gestureUnavailable)
    }

    static func checkStatusJump(in folder: URL) async throws {
        let location = folder.appendingPathComponent("status.json")
        let key = Shortcut(key: "pad1", modifiers: Set(Modifier.allCases))
        // 同名同键的每一项都指向不存在的文件。误执行会产生错误浮窗。
        let entries = (1...36).map { index in
            Entry(name: "资料", kind: .file, value: folder.appendingPathComponent("\(index).txt").path,
                  customIcon: testIcon, shortcut: key)
        }
        let target = entries.last!
        var config = Config(hotkeys: entries)
        let other = LauncherProfile(name: "工作")
        config.profiles.append(other)
        try ConfigStore.save(config, to: location)
        // 让无意中按相同内容重新保存的操作也能被逐字节检查发现。
        let original = try Data("  ".utf8) + Data(contentsOf: location)
        try original.write(to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        let settings = SettingsWindow(model: model)
        let status = StatusMenu(model: model, settings: settings)
        defer { NSStatusBar.system.removeStatusItem(status.item) }
        guard let menu = status.item.menu else { throw TargetError("未建立状态菜单。") }
        status.menuNeedsUpdate(menu)
        guard let details = menu.items.first(where: { $0.title.hasPrefix("直达键状态") })?.submenu else {
            throw TargetError("找不到直达键状态子菜单。")
        }
        status.menuNeedsUpdate(details)
        let rows = details.items.compactMap { $0.representedObject as? ShortcutStatus }
        precondition(rows.map(\.entryID) == entries.map(\.id) && rows.allSatisfy { $0.state != .paused })
        precondition(details.items[1].title == details.items.last?.title && model.editor == nil)

        func click(_ index: Int, answer: NSApplication.ModalResponse? = nil, replacing next: Config? = nil) async throws {
            let expected = next ?? model.config
            let bytes = try next.map(ConfigStore.encoded) ?? Data(contentsOf: location)
            var prompted = false
            // 也接住过期明细不应弹出的确认框，避免回归时卡在模态循环。
            let responder = Timer(timeInterval: 0.01, repeats: false) { _ in
                MainActor.assumeIsolated {
                    precondition(NSApp.modalWindow != nil)
                    prompted = true
                    if let next { precondition(model.commit(next)) }
                    NSApp.stopModal(withCode: answer ?? .alertSecondButtonReturn)
                }
            }
            RunLoop.main.add(responder, forMode: .modalPanel)
            details.performActionForItem(at: index)
            responder.invalidate()
            try await Task.sleep(for: .milliseconds(120))
            guard prompted == (answer != nil), model.config == expected, try Data(contentsOf: location) == bytes,
                  model.errorMessage == nil, !NSApp.windows.contains(where: { $0 is OverlayPanel && $0.isVisible }) else {
                throw TargetError("状态定位时确认流程异常、配置改变或误执行了动作。")
            }
        }

        // 首次点击时保持未暂停，确保误触发共享动作时也会检测到面板。
        try await click(entries.count)
        precondition(NSApp.activationPolicy() == .regular)
        guard let editor = model.editor, let window = NSApp.windows.first(where: { $0.delegate === settings }),
              window.isVisible, let view = window.contentView, let scroll = descendant(NSScrollView.self, in: view),
              let document = scroll.documentView else { throw TargetError("状态明细未打开设置侧栏。") }
        defer { if window.isVisible { window.close() } }
        func checkLastRow() throws {
            view.layoutSubtreeIfNeeded()
            let bottom = document.bounds.maxY - 16
            let visible = scroll.documentVisibleRect
            guard editor.page == .entry, editor.draft == target, !editor.dirty, editor.sidebarReveal?.id == target.id,
                  visible.minY > 0, visible.minY <= bottom - 38, bottom <= visible.maxY else {
                throw TargetError("同名同键末项未被选中或滚入视口，行底 \(bottom)，视口 \(visible)。")
            }
        }
        try checkLastRow()
        // 主菜单保持打开，暂停后再次展开子菜单仍应沿用同一份快照。
        model.togglePause()
        status.menuNeedsUpdate(details)
        precondition(details.items.compactMap { $0.representedObject as? ShortcutStatus } == rows)
        try await click(1)
        precondition(editor.draft == entries[0])
        editor.draft.name = "未保存"
        editor.search = "不匹配"
        let draft = editor.draft
        let revision = editor.draftRevision
        let request = editor.sidebarReveal
        try await click(entries.count, answer: .alertSecondButtonReturn)
        precondition(editor.dirty && editor.draft == draft && editor.search == "不匹配")
        precondition(editor.draftRevision == revision && editor.sidebarReveal == request)
        try await click(entries.count, answer: .alertFirstButtonReturn)
        precondition(!editor.isFiltering)
        try checkLastRow()

        for filter in [key, Shortcut(key: "z", modifiers: [])] {
            editor.filterByBinding(filter)
            try await Task.sleep(for: .milliseconds(80))
            scroll.contentView.scroll(to: .zero)
            let previous = editor.sidebarReveal
            try await click(entries.count)
            precondition(editor.bindingFilter == (filter == key ? key : nil) && editor.sidebarReveal != previous)
            try checkLastRow()
        }
        editor.search = "  资料 "
        try await click(1)
        precondition(editor.search == "  资料 " && editor.draft == entries[0])
        guard try Data(contentsOf: location) == original else { throw TargetError("定位覆盖了原始字节。") }

        // 快照中的动作已移入菜单，仍应按最新路径展开并选中。
        var moved = target
        moved.shortcut = nil
        moved.key = "a"
        let group = Entry(name: "分组", key: "g", children: [moved])
        config.remove(id: target.id)
        config.menu = [group]
        precondition(model.commit(config))
        editor.filterByBinding(key)
        try await click(entries.count)
        precondition(editor.draft == moved && !editor.isFiltering && editor.expanded.contains(group.id))

        // 放弃确认期间删除目标，以及再次点击同一条过期明细，都不得丢失当前草稿。
        editor.select(entries[0])
        editor.draft.name = draft.name
        editor.filterByBinding(key)
        let previous = editor.sidebarReveal
        config.remove(id: target.id)
        try await click(entries.count, answer: .alertFirstButtonReturn, replacing: config)
        try await click(entries.count)
        precondition(editor.dirty && editor.draft == draft && editor.sidebarReveal == previous && editor.bindingFilter == key)

        // 将相同 UUID 的动作放入另一场景，旧明细既不能跟过去，也不能切回原场景。
        try config.activateProfile(other.id)
        config.hotkeys = [target]
        precondition(model.commit(config))
        try await click(entries.count)
        precondition(editor.draft == draft && editor.sidebarReveal == previous && editor.bindingFilter == key)
        window.close()
        try await click(entries.count)
        precondition(model.editor == nil && NSApp.activationPolicy() == .accessory)
    }

    static func checkShortcutPreview(in folder: URL) async throws {
        let location = folder.appendingPathComponent("scope-preview.json")
        let safari = "com.apple.Safari"
        let xcode = "com.apple.dt.Xcode"
        let key = Shortcut(key: "d", modifiers: [.control, .option])
        let first = Entry(name: "当前", kind: .file, value: "/tmp/", shortcut: key,
                          scope: .init(.include, bundleIDs: [safari]))
        let second = Entry(name: "开发", kind: .file, value: "/tmp/", shortcut: key,
                           scope: .init(.include, bundleIDs: [xcode]))
        let config = Config(hotkeys: [first, second])
        try ConfigStore.save(config, to: location)
        let before = try Data(contentsOf: location)
        let engine = HotkeyEngine()
        let model = AppModel(location: location, engine: engine)
        defer { model.shutDown() }
        model.togglePause() // 保持 Carbon 无注册，预演仍按配置匹配。
        var refreshed = false
        model.statusChanged = { refreshed = true }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let editor = SettingsState(model: model)
        let view = NSHostingView(rootView: VStack { ShortcutPreviewSection(editor: editor) })
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        view.layoutSubtreeIfNeeded()
        guard let picker = descendant(NSPopUpButton.self, in: view), let action = picker.action else {
            throw TargetError("未找到前台应用预演选项。")
        }
        precondition(picker.itemTitles == ["其他应用", safari, xcode])
        picker.selectItem(withTitle: xcode)
        precondition(picker.sendAction(action, to: picker.target))

        func check(_ outcome: ShortcutPreview.Outcome, reason: ShortcutPreview.InactiveReason?) async throws -> CGFloat {
            await nextTurn()
            view.layoutSubtreeIfNeeded()
            precondition(picker.titleOfSelectedItem == xcode)
            let preview = ShortcutPreview(draft: editor.draft, in: editor.config, frontmost: picker.titleOfSelectedItem)
            precondition(preview?.outcome == outcome && preview?.inactiveReason == reason)
            let bytes = try Data(contentsOf: location)
            precondition(bytes == before && model.config == config)
            precondition(!refreshed && model.shortcutRegistrations.isEmpty)
            precondition(engine.identifier(for: key) == nil && engine.identifier(for: config.leader) == nil)
            precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
            return view.fittingSize.height
        }

        let direct = try await check(.direct(second), reason: .notIncluded)
        editor.draft.scope.bundleIDs = [xcode]
        let shared = try await check(.shared([editor.draft, second]), reason: nil)
        precondition(editor.dirty && picker.itemTitles == ["其他应用", xcode])
        editor.draft.enabled = false
        let disabled = try await check(.direct(second), reason: .disabled)
        // 同一预演区域只有共享时才显示两行动作，确认实际界面也随草稿展开、收回。
        precondition(shared > direct && shared > disabled)

        func checkVisibility(_ visible: Bool) async {
            await nextTurn()
            view.layoutSubtreeIfNeeded()
            precondition((descendant(NSPopUpButton.self, in: view) != nil) == visible)
            precondition((editor.sharingHint != nil) == visible)
        }
        editor.draft.enabled = true
        editor.draft.scope = .global
        for invalid in [Shortcut(key: "d", modifiers: []), config.leader] {
            editor.draft.shortcut = invalid
            precondition(editor.bindingIssue != nil)
            await checkVisibility(false)
        }
        editor.draft.shortcut = key
        editor.draft.scope = .init(.exclude)
        await checkVisibility(false)
        editor.draft.scope.bundleIDs = [safari]
        await checkVisibility(true)
    }

    static func checkWorkspace(editor: SettingsState, controller: NSHostingController<SettingsRoot>, folder: URL) async throws {
        let app = editor.config.hotkeys[1]
        editor.select(app)
        editor.draft.applicationMode = .quickPeek
        precondition(editor.canSave)
        try await snapshot(controller.view, name: "quick-peek")
        editor.save()
        let peek = QuickPeekController()
        let shortcut = app.shortcut!
        var errors = [String]()
        peek.notify = { errors.append($0) }
        var missing = editor.draft
        missing.value = folder.appendingPathComponent("Missing.app").path
        peek.press(missing)
        peek.release(shortcut)
        try await Task.sleep(for: .milliseconds(200))
        precondition(!peek.isActive && errors.isEmpty)
        peek.press(missing)
        peek.interrupt()
        precondition(!peek.isActive)
        peek.press(missing)
        try await Task.sleep(for: .milliseconds(240))
        precondition(!peek.isActive && errors.count == 1)

        let documents = folder.appendingPathComponent("项目资料", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let valid = WorkspaceTarget(kind: .file, value: documents.path + "/")
        let application = WorkspaceTarget(kind: .application, value: "/Applications/Safari.app")
        let site = WorkspaceTarget(kind: .website, value: "example.org", browser: .safari)
        let absent = WorkspaceTarget(kind: .file, value: folder.appendingPathComponent("absent.pdf").path)
        let unsafe = WorkspaceTarget(kind: .file, value: folder.appendingPathComponent("document.txt").path)
        let batch = [valid, absent, application, unsafe, site]
        var attempted = [UUID]()
        let report = try await ActionExecutor.openWorkspace(batch) { item in
            attempted.append(item.id)
            if item.kind != .website { _ = try ActionExecutor.localTarget(item) }
        }
        precondition(attempted == batch.map(\.id) && report.failures.count == 2)
        precondition(report.message?.contains("第2项") == true && report.message?.contains("第4项") == true)

        // 可执行位和 .app 扩展名都不足以证明目标是普通应用。
        let wrapper = folder.appendingPathComponent("Wrapper.app")
        let executable = wrapper.appendingPathComponent("Contents/MacOS/Wrapper")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a native application".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let info = ["CFBundleIdentifier": "app.keyfurl.test.wrapper", "CFBundleExecutable": "Wrapper", "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(info).write(to: wrapper.appendingPathComponent("Contents/Info.plist"))
        let rejected = try? ActionExecutor.localTarget(Entry(kind: .application, value: wrapper.path))
        precondition(rejected == nil)

        editor.create(.workspace)
        editor.draft.name = "晨间阅读"
        editor.draft.key = "b"
        precondition(!editor.canSave)
        editor.draft.targets = [application, site, valid]
        precondition(editor.draft.moveTarget(valid.id, to: site.id))
        precondition(editor.canSave)
        try await snapshot(controller.view, name: "workspace")
        editor.save()
        precondition(editor.config.menu.last?.targets.map(\.id) == [application.id, valid.id, site.id])
        precondition(editor.config.menu.last?.targets.last?.value == "https://example.org")
        try await checkWorkspacePicker(in: folder)
    }

    static func checkWorkspacePicker(in folder: URL) async throws {
        let location = folder.appendingPathComponent("workspace-picker.json")
        let design = Entry(name: "文档", kind: .website, value: "design.example.org", key: "d",
                           browser: .edge, browserProfile: "Profile 3", privateBrowsing: true)
        let work = Entry(name: "文档", kind: .website, value: design.value, key: "w",
                         browser: .edge, browserProfile: "Profile 3")
        let personal = Entry(name: "文档", kind: .website, value: design.value, key: "p",
                             browser: .edge, browserProfile: "Default")
        let guide = Entry(name: "文档", kind: .website, value: "guide.example.org/start", key: "g",
                          browser: .chrome, browserProfile: "Default")
        let existing = WorkspaceTarget(kind: .website, value: "https://other.example.org", browser: .safari)
        let duplicate = Entry(name: "已有目标", kind: .website, value: "https://other.example.org:443/", key: "o", browser: .safari)
        let workspace = Entry(name: "研究", kind: .workspace, key: "w", targets: [existing])
        let config = Config(menu: [workspace, Entry(name: "设计", key: "a", children: [design, work, personal]),
                                   Entry(name: "开发", key: "b", children: [guide]), duplicate])
        try ConfigStore.save(config, to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        model.togglePause()
        let editor = SettingsState(model: model)

        let panel = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 540, height: 500),
                            styleMask: .nonactivatingPanel, backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: WorkspaceEditor(editor: editor).padding(12))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))

        // 事件只发给本进程的离屏编辑器。先排入抬起事件，供按钮的跟踪循环消费。
        func click(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
            let time = ProcessInfo.processInfo.systemUptime
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: time,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            }
            NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
            window.sendEvent(mouse(.leftMouseDown))
            try await Task.sleep(for: .milliseconds(300))
        }

        func openPicker() async throws -> (NSWindow, NSRect) {
            let bounds = panel.contentLayoutRect
            try await click(panel, x: bounds.maxX - 196, y: bounds.maxY - 24)
            guard let popup = panel.childWindows?.first(where: { $0.isVisible && $0.accessibilityRole() == .popover }),
                  let content = popup.contentView, let list = descendant(NSScrollView.self, in: content)
            else { throw TargetError("未打开工作区动作列表。") }
            return (popup, list.convert(list.bounds, to: nil))
        }

        let (first, rows) = try await openPicker()
        let candidates = WorkspaceSelection().candidates(in: editor.config, excluding: editor.draft.targets)
        precondition(candidates.map(\.hint) == [
            "design.example.org · Microsoft Edge · Profile 3 · 隐私模式",
            "design.example.org · Microsoft Edge · Profile 3",
            "design.example.org · Microsoft Edge · Default",
            "guide.example.org · Google Chrome · Default"
        ])
        try await click(first, x: rows.midX, y: rows.maxY - 24)
        try await click(first, x: rows.maxX - 110, y: rows.minY - 36)
        precondition(!first.isVisible && editor.draft == workspace && !editor.dirty)
        precondition(!editor.draft.appendTargets(copying: [guide.id, duplicate.id], from: editor.config))
        precondition(editor.draft == workspace && !editor.dirty)

        func checkFirstMatch(_ word: String, in popup: NSWindow, list: NSRect) async throws {
            guard let field = descendant(NSTextField.self, in: popup.contentView!) else { throw TargetError("缺少动作搜索框。") }
            field.stringValue = word
            field.currentEditor()?.string = word
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            try await Task.sleep(for: .milliseconds(80))
            try await click(popup, x: list.midX, y: list.maxY - 24)
        }

        // 不保存，连续增至 11 项。检查同版草稿收缩队列前后的余量，再由弹窗确认先勾选的项目。
        let revision = editor.draftRevision
        let (live, area) = try await openPicker()
        try await checkFirstMatch("开发", in: live, list: area)
        try await checkFirstMatch("设计", in: live, list: area)
        var pending = WorkspaceSelection()
        pending.toggle(guide.id)
        pending.toggle(design.id)
        let additions = (1...10).map { WorkspaceTarget(kind: .website, value: "https://other.example.org/\($0)") }
        for (target, expected) in zip(additions, [8, 7, 6, 5, 4, 3, 2, 1, 0, 0]) {
            editor.draft.targets.append(target)
            precondition(pending.remaining(after: editor.draft.targets) == expected)
            try await Task.sleep(for: .milliseconds(50))
            pending.reconcile(in: editor.config, excluding: editor.draft.targets)
            precondition(pending.remaining(after: editor.draft.targets) == expected)
        }
        precondition(pending.ids == [guide.id] && editor.draftRevision == revision)
        editor.draft.targets.removeLast()
        try await Task.sleep(for: .milliseconds(100))
        pending.reconcile(in: editor.config, excluding: editor.draft.targets)
        precondition(pending.remaining(after: editor.draft.targets) == 1)
        try await click(live, x: area.maxX - 40, y: area.minY - 36)
        precondition(!live.isVisible && editor.draft.targets.count == 11 && editor.draft.targets.last?.value == guide.value)
        editor.draft = workspace
        try await Task.sleep(for: .milliseconds(100))

        // 保存同一 UUID 时，旧的两项勾选和搜索词不能带到只剩一个名额的草稿。
        let (limited, frame) = try await openPicker()
        try await checkFirstMatch("开发", in: limited, list: frame)
        try await checkFirstMatch("设计", in: limited, list: frame)
        editor.draft.targets += additions
        editor.save()
        try await Task.sleep(for: .milliseconds(300))
        let saved = editor.draft
        precondition(saved.id == workspace.id && saved.targets.count == 11 && editor.draftRevision > revision)
        guard descendant(NSTextField.self, in: limited.contentView!)?.stringValue == "" else {
            throw TargetError("重载同一工作区后仍保留旧搜索词。")
        }
        try await click(limited, x: frame.maxX - 40, y: frame.minY - 36)
        precondition(limited.isVisible && editor.draft == saved)
        precondition(!editor.draft.appendTargets(copying: [guide.id, design.id], from: editor.config))
        precondition(editor.draft == saved)
        try await checkFirstMatch("开发", in: limited, list: frame)
        try await checkFirstMatch("设计", in: limited, list: frame)
        try await click(limited, x: frame.maxX - 40, y: frame.minY - 36)
        precondition(!limited.isVisible && editor.draft.targets.count == 12 && editor.draft.targets.last?.value == guide.value)
        editor.draft = workspace
        editor.save()
        try await Task.sleep(for: .milliseconds(100))

        let (popup, list) = try await openPicker()
        try await checkFirstMatch("开发", in: popup, list: list)
        try await checkFirstMatch("design.example.org", in: popup, list: list)
        precondition(editor.draft == workspace)
        try await click(popup, x: list.maxX - 40, y: list.minY - 36)
        let added = editor.draft.targets
        precondition(!popup.isVisible && added.map(\.value) == [existing.value, guide.value, design.value])
        precondition(editor.config == config && editor.canSave)
        precondition(editor.draft.moveTarget(added[2].id, to: existing.id))
        editor.save()
        let reloaded = try ConfigStore.load(from: location)
        precondition(!editor.dirty && reloaded == editor.config)
        precondition(reloaded.menu.first?.targets == [
            WorkspaceTarget(id: added[2].id, kind: .website, value: "https://design.example.org",
                            browser: .edge, browserProfile: "Profile 3", privateBrowsing: true),
            existing,
            WorkspaceTarget(id: added[1].id, kind: .website, value: "https://guide.example.org/start",
                            browser: .chrome, browserProfile: "Default")
        ])

        // 已添加的隐私模式不应隐藏同站的两个普通资料。按相反顺序勾选剩余两行。
        let (profiles, choices) = try await openPicker()
        for row in [1, 0] {
            try await click(profiles, x: choices.midX, y: choices.maxY - 24 - CGFloat(row) * 52)
        }
        try await click(profiles, x: choices.maxX - 40, y: choices.minY - 36)
        precondition(!profiles.isVisible && editor.canSave)
        editor.save()
        let savedTargets = try ConfigStore.load(from: location).menu[0].targets
        let previous = reloaded.menu[0].targets
        precondition(savedTargets.starts(with: previous))
        let copied = savedTargets.dropFirst(previous.count)
        precondition(copied.map(\.browserProfile) == ["Default", "Profile 3"])
        precondition(copied.allSatisfy {
            $0.value == "https://design.example.org" && $0.browser == .edge && !$0.privateBrowsing
        })
    }

    static func checkBrowserProfiles(in folder: URL) async throws {
        let root = folder.appendingPathComponent("Google/Chrome")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Default"), withIntermediateDirectories: true)
        let state = root.appendingPathComponent("Local State")
        let bytes = Data(#"{"profile":{"info_cache":{"Default":{"name":"测试"},"Profile 1":{},"Profile 2":{},"../other":{}}}}"#.utf8)
        try bytes.write(to: state)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Profile 1"), withDestinationURL: folder)
        let profiles = try BrowserService.profiles(for: .chrome, root: folder)
        precondition(profiles.map(\.directory) == ["Default"])
        precondition(BrowserService.denied(CocoaError(.fileReadNoPermission)))
        precondition(!BrowserService.denied(CocoaError(.fileReadNoSuchFile)))
        let choices = BrowserPicker(browser: .constant(.chrome), profile: .constant("Default"),
                                    privateBrowsing: .constant(true), loadProfiles: { _ in profiles })
        let controller = NSHostingController(rootView: Card { choices }.padding(16).frame(width: 524))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        try await snapshot(controller.view, name: "browser-options")
        window.close()
        let unchanged = try Data(contentsOf: state)
        precondition(bytes == unchanged)
        let original = root.appendingPathComponent("untrusted.json")
        try FileManager.default.moveItem(at: state, to: original)
        try FileManager.default.createSymbolicLink(at: state, withDestinationURL: original)
        guard (try? BrowserService.profiles(for: .chrome, root: folder)) == nil else {
            throw TargetError("不应接受指向其他文件的 Local State 链接。")
        }
        if let safari = BrowserService.application(for: .safari) {
            precondition(!BrowserService.signedBrowser(safari, browser: .chrome))
        }
        if let chrome = BrowserService.application(for: .chrome) {
            let signed = BrowserService.signedBrowser(chrome, browser: .chrome)
            print("本机 Chrome 厂商签名核验", signed ? "通过" : "不可用")
        }
    }

    // 只用合成模板和离屏输入框，不启动动作、不访问系统选区或剪贴板。
    static func checkMixedQueryHint() throws {
        func check(_ query: String, hint: String?, host: String = "search.example.org",
                   fallback: Bool = false, cancel: Bool = false) throws -> CGFloat {
            let template = try QueryTemplate(query)
            guard let base = URLNormalizer.normalize("https://\(host)/private?secret=hidden#fragment"),
                  let destination = base.host else { throw TargetError("测试主机无效。") }
            if fallback {
                guard case .prompt(let prompt) = QueryFallback.selection(
                    for: template, base: base, trusted: true, secureInput: false, read: { "" }
                ), prompt.host == destination else { throw TargetError("空选区应回退到手输。") }
            }
            var results = [String?]()
            let input = QueryField(isSelectionFallback: fallback) { results.append($0) }
            let root = QueryInputView(title: "查找", host: destination, sources: template.sources, input: input)
            precondition(root.host == host && root.mixedHint == hint)
            precondition(input.field.placeholderString == (fallback ? "未选中文字，请输入关键词" : "输入查询内容"))
            let view = NSHostingView(rootView: root)
            let size = view.fittingSize
            view.frame = NSRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            precondition(size.width == 416 && size.height > 0 && view.window == nil)
            precondition(input.field.isDescendant(of: view) && input.field.stringValue.isEmpty)

            let editor = NSTextView()
            let enter = #selector(NSResponder.insertNewline(_:))
            let escape = #selector(NSResponder.cancelOperation(_:))
            precondition(input.control(input.field, textView: editor, doCommandBy: enter) && results.isEmpty)
            input.field.stringValue = "手输词"
            precondition(input.control(input.field, textView: editor, doCommandBy: cancel ? escape : enter))
            precondition(results == [cancel ? nil : "手输词"])
            return size.height
        }

        let plain = try check("q={input}", hint: nil)
        let selection = try check("q={input}&s={selection}", hint: "按回车会将所选文本一并发送到")
        let clipboard = try check("q={clipboard}{input}", hint: "按回车会将剪贴板内容一并发送到", cancel: true)
        let both = "按回车会将剪贴板内容和所选文本一并发送到"
        let mixed = try check("q={selection}{input}{clipboard}", hint: both)
        let repeated = try check("q={input}{clipboard}{selection}&r={selection}{clipboard}{input}", hint: both)
        let longHost = String(repeating: String(repeating: "w", count: 60) + ".", count: 4) + "test"
        let long = try check("q={input}&s={selection}&c={clipboard}", hint: both, host: longHost)
        let fallback = try check("q={selection}", hint: nil, fallback: true, cancel: true)
        precondition(mixed > plain && fallback > plain)
        precondition([selection, clipboard, repeated, long].allSatisfy { $0 == mixed })
    }

    static func checkPaletteAndInput(model: AppModel, front: pid_t?) async throws {
        guard let group = ConflictPaletteRouter.groups(in: model.config.hotkeys).first, group.entries.count == 2
        else { throw TargetError("未合并同键项目") }
        model.trigger(group)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<HUDView> }),
              let view = window.contentView as? NSHostingView<HUDView> else { throw TargetError("选择面板未展示") }
        let state = view.rootView.state
        precondition(!window.canBecomeKey && !window.canBecomeMain && state.palette != nil)
        state.handle("down")
        precondition(state.palette?.selectedID == group.entries[1].id)
        try await snapshot(view, name: "palette")
        precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        state.handle("escape")
        try await Task.sleep(for: .milliseconds(200))
        let input = QueryInputController()
        if !AXIsProcessTrusted() {
            let selection = Entry(kind: .website, value: "example.org", query: "q={selection}")
            do {
                _ = try await QueryResolver.resolve(selection, input: nil)
                preconditionFailure("未授权不得读取选区")
            } catch is TargetError {}
        }
        let search = Entry(name: "查找文档", kind: .website, value: "example.org", query: "q={input}")
        let pending = Task { try await QueryResolver.resolve(search, input: input) }
        try await Task.sleep(for: .milliseconds(240))
        guard let field = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<QueryInputView> }),
              let content = field.contentView else { throw TargetError("输入浮窗未显示") }
        precondition(field.canBecomeKey && !field.canBecomeMain && field.styleMask.contains(.nonactivatingPanel))
        try await snapshot(content, name: "input")
        guard input.isOpen else { throw TargetError("输入前面板已因外部点击或失焦而收起。") }
        guard field.isKeyWindow else { throw TargetError("输入面板没有取得键盘焦点。") }
        guard let editor = field.firstResponder as? NSTextView else { throw TargetError("文字编辑器没有就绪。") }
        guard editor.string.isEmpty else { input.finish(nil); throw TargetError("输入框在测试写入前已有内容。") }
        editor.insertText("Keyfurl 查询", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        guard input.isOpen, field.isKeyWindow else { throw TargetError("提交前输入浮窗已失去焦点。") }
        editor.insertNewline(nil)
        try await Task.sleep(for: .milliseconds(100))
        guard !input.isOpen else { input.finish(nil); throw TargetError("回车未结束输入") }
        let url = try await pending.value
        guard url.absoluteString == "https://example.org?q=Keyfurl%20%E6%9F%A5%E8%AF%A2" else {
            throw TargetError("回车提交后的查询参数不符。")
        }
        let cancelled = Task {
            await input.request(title: "取消测试", host: "example.org", sources: [.selection], isSelectionFallback: true)
        }
        try await Task.sleep(for: .milliseconds(180))
        let second = NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<QueryInputView> }
        guard let second, let manual = second.firstResponder as? NSTextView, let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: second.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ) else { throw TargetError("未建立测试输入面板。") }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        precondition(pasteboard.setString("不可导入", forType: .string))
        precondition(manual.readablePasteboardTypes.isEmpty && manual.acceptableDragTypes.isEmpty
                     && !manual.readSelection(from: pasteboard) && !manual.readSelection(from: pasteboard, type: .string)
                     && manual.string.isEmpty)
        second.sendEvent(escape)
        try await Task.sleep(for: .milliseconds(100))
        guard !input.isOpen else { input.finish(nil); throw TargetError("取消未关闭浮窗") }
        let value = await cancelled.value
        precondition(value == nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
    }

    static func currentHUD() throws -> (panel: NSWindow, view: NSHostingView<HUDView>, state: HUDState) {
        // 刚收起的面板在淡出期间仍可见，只取能交互的新面板。
        guard let panel = NSApp.windows.first(where: {
            $0.isVisible && !$0.ignoresMouseEvents && $0.contentView is NSHostingView<HUDView>
        }), let host = panel.contentView as? NSHostingView<HUDView> else { throw TargetError("引导菜单未展示") }
        return (panel, host, host.rootView.state)
    }

    static func nextTurn() async {
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
    }

    static func checkSelectionDelivery(in folder: URL) async throws {
        let original = "app.keyfurl.Original", other = "app.keyfurl.Other", quiet = "app.keyfurl.Quiet"
        let address = "https://selection.test/"
        let templates = ["q={selection}", "q={input}&s={selection}", "q={selection}&c={clipboard}",
                         "q={input}&s={selection}&c={clipboard}"]
        func shortcut(_ number: Int) -> Shortcut { .init(key: "pad\(number)", modifiers: Set(Modifier.allCases)) }
        func site(_ query: String?, key: String? = nil, direct: Shortcut? = nil) -> Entry {
            Entry(name: "选区测试", kind: .website, value: address, customIcon: testIcon, key: key, shortcut: direct, query: query)
        }
        let menu = templates.enumerated().map { site($1, key: String($0 + 1)) }
        let direct = templates.enumerated().map { site($1, direct: shortcut($0 + 1)) }
        let shared = templates.map { site($0, direct: shortcut(templates.count + 1)) }
        let ordinary = [site(nil, direct: shortcut(6)), site("q={clipboard}", direct: shortcut(7))]
        var scoped = site(templates[0], direct: shortcut(8))
        scoped.scope = .init(.include, bundleIDs: [original])
        let config = Config(leader: shortcut(0), menu: menu, hotkeys: direct + shared + ordinary + [scoped], doNotDisturb: [quiet])
        let location = folder.appendingPathComponent("selection-actions.json")
        try ConfigStore.save(config, to: location)
        let groups = config.shortcutGroups(in: original)
        var front: FrontmostApplication = (original, 101)
        var nextObservation: FrontmostApplication?
        var selected: String? = "selected"
        var switchDuringRead = false
        var reads = 0, copies = 0
        var delivered = [URL]()
        // 合成系统边界。保留真实路由、主队列交付、查询编码和输入控制器。
        var website = WebsiteAction()
        website.frontmostApplication = {
            defer { nextObservation = nil }
            return nextObservation ?? front
        }
        website.readSelection = { template, base, source in
            reads += 1
            precondition(source == front.pid)
            if switchDuringRead { front = (other, 102) }
            return QueryFallback.selection(for: template, base: base, trusted: true, secureInput: false) { selected }
        }
        website.readClipboard = { copies += 1; return "copied" }
        website.prepare = { _, _ in { delivered.append($0) } }
        let model = AppModel(location: location, website: website)
        defer { model.shutDown() }
        func switchTo(_ app: String?, _ process: pid_t?) {
            front = (app, process)
            model.frontmostChanged(to: app, pid: process)
        }
        enum Route: CaseIterable { case direct, menu, palette }
        func trigger(_ route: Route, _ index: Int) throws {
            switch route {
            case .direct: model.trigger(groups[index]); return
            case .menu: model.showHUD()
            case .palette: model.trigger(groups[templates.count])
            }
            if front.bundleID == quiet {
                guard (try? currentHUD()) == nil else { throw TargetError("免打扰前台打开了面板") }
                return
            }
            let hud = try currentHUD()
            hud.panel.orderOut(nil)
            hud.state.handle(String(index + 1))
        }
        func inputs() -> [QueryInputView] {
            NSApp.windows.filter(\.isVisible).compactMap { ($0.contentView as? NSHostingView<QueryInputView>)?.rootView }
        }
        enum SwitchTiming { case beforeSubmit, afterSubmit }
        func expect(_ scenario: String, selection: Int = 0, clipboard: Int = 0, prompt: Bool? = nil,
                    switchAt: SwitchTiming? = nil, urls: [String] = [], _ enqueue: () throws -> Void) async throws {
            switchTo(original, 101)
            reads = 0
            copies = 0
            delivered.removeAll()
            let existing = Set(NSApp.windows)
            try enqueue()
            await nextTurn()
            await nextTurn()
            if let prompt {
                let views = inputs()
                guard views.count == 1, views[0].input.isSelectionFallback == prompt else {
                    throw TargetError("\(scenario) 未显示预期的输入框。")
                }
                if switchAt == .beforeSubmit {
                    switchTo(other, 102)
                    guard inputs().isEmpty else { throw TargetError("\(scenario) 切换前台后旧输入框仍可见。") }
                }
                views[0].input.finish("manual") // 失焦后旧面板的迟到提交也不能交付。
                if switchAt == .afterSubmit { switchTo(other, 102) }
                await nextTurn()
            }
            let notified = NSApp.windows.contains {
                $0 is OverlayPanel && !existing.contains($0) && $0.isVisible && !($0.contentView is NSHostingView<HUDView>)
            }
            guard reads == selection, copies == clipboard, delivered.map(\.absoluteString) == urls,
                  inputs().isEmpty, !notified else {
                throw TargetError("\(scenario) 选区读取 \(reads) 次，剪贴板读取 \(copies) 次，交付 \(delivered.count) 次，残留输入框 \(inputs().count) 个，错误提示 \(notified)。")
            }
        }

        let queries = ["q=selected", "q=manual&s=selected", "q=selected&c=copied", "q=manual&s=selected&c=copied"]
        for route in Route.allCases {
            for index in templates.indices {
                let name = "\(route) \(templates[index])"
                for app in [other, quiet] {
                    try await expect("\(name) 确认后切到 \(app)") {
                        try trigger(route, index)
                        switchTo(app, 102)
                    }
                }
                let sources = try QueryTemplate(templates[index]).sources
                try await expect("\(name) 前台不变", selection: 1, clipboard: sources.contains(.clipboard) ? 1 : 0,
                                 prompt: sources.contains(.input) ? false : nil, urls: [address + "?" + queries[index]]) {
                    try trigger(route, index)
                }
            }
            try await expect("\(route) 触发前已切到免打扰应用，通知尚未送达") {
                front = (quiet, 102)
                try trigger(route, 0)
            }
            try await expect("\(route) 触发后切换，通知尚未送达") { try trigger(route, 0); front = (other, 102) }
            try await expect("\(route) 同一应用的不同进程间切走再切回") {
                try trigger(route, 0)
                switchTo(original, 102)
                switchTo(original, 101)
            }
        }
        try await expect("触发前已离开作用域，通知尚未送达") {
            front = (other, 102)
            model.trigger(groups.last!)
        }
        try await expect("刷新先于激活通知观测到切换，又在通知前切回") {
            try trigger(.direct, 0)
            front = (other, 102)
            model.refreshHotkeys()
            model.frontmostChanged(to: other, pid: 102)
            front = (original, 101)
        }
        try await expect("立即测试时实时前台与注册快照不同，刷新后切回") {
            front = (other, 102)
            model.execute(direct[0])
            front = (original, 101)
            model.refreshHotkeys()
            front = (other, 102)
        }
        try await expect("免打扰应用中的触发被拒后切回原应用") {
            try trigger(.direct, 0)
            front = (quiet, 102)
            try trigger(.direct, 0)
            front = (original, 101)
        }
        try await expect("第一笔复核时看到切换，切回后第二笔也已失效") {
            try trigger(.direct, 0)
            try trigger(.direct, 0)
            nextObservation = (other, 102)
        }
        try await expect("同一前台刷新和重复通知", selection: 1, urls: [address + "?q=selected"]) {
            try trigger(.direct, 0)
            model.refreshHotkeys()
            model.frontmostChanged(to: original, pid: 101)
        }
        try await expect("面板交付后、动作任务运行前切换") {
            try trigger(.menu, 0)
            DispatchQueue.main.async { switchTo(other, 102) }
        }
        try await expect("混合查询等待提交时切换", selection: 1, prompt: false, switchAt: .beforeSubmit) {
            try trigger(.direct, 1)
        }
        try await expect("混合查询刚提交即切换", selection: 1, prompt: false, switchAt: .afterSubmit) {
            try trigger(.direct, 1)
        }
        switchDuringRead = true
        try await expect("选区读取期间切换，不再读取剪贴板", selection: 1) { try trigger(.direct, 3) }
        for text in ["selected", nil, ""] {
            selected = text
            try await expect("读取选区时切换前台", selection: 1) { try trigger(.direct, 0) }
        }
        switchDuringRead = false
        selected = ""
        try await expect("空选区回退", selection: 1, prompt: true, urls: [address + "?q=manual"]) {
            try trigger(.direct, 0)
        }
        try await expect("回退刚提交即切换", selection: 1, prompt: true, switchAt: .afterSubmit) {
            try trigger(.palette, 0)
        }
        selected = "selected"
        let result = address + "?q=selected"
        try await expect("同一前台连续触发", selection: 2, urls: [result, result]) {
            model.trigger(groups[0])
            model.trigger(groups[0])
        }
        try await expect("无前台进程时立即测试", selection: 1, urls: [result]) {
            switchTo(nil, nil)
            model.execute(direct[0])
        }
        for item in ordinary {
            let plain = item.query == nil
            try await expect("静态网站或纯剪贴板", clipboard: plain ? 0 : 1, urls: [plain ? address : address + "?q=copied"]) {
                model.trigger(groups.first { $0.shortcut == item.shortcut }!)
                switchTo(other, 102)
            }
        }
        try await expect("免打扰中立即测试选区", selection: 1, urls: [result]) {
            switchTo(quiet, 102)
            model.execute(direct[0])
        }
        try await expect("切换通知未送达时立即测试选区", selection: 1, urls: [result]) {
            front = (quiet, 102)
            model.execute(direct[0])
        }
        try await expect("免打扰中立即测试", clipboard: 1, urls: [address + "?q=copied"]) {
            switchTo(quiet, 102)
            model.execute(site("q={clipboard}"))
        }
    }

    static func checkQueryDelivery(in folder: URL) async throws {
        let allowed = "app.keyfurl.Allowed", other = "app.keyfurl.Other", quiet = "app.keyfurl.Quiet"
        func key(_ number: Int) -> Shortcut { .init(key: "pad\(number)", modifiers: Set(Modifier.allCases)) }
        let item = Entry(name: "查询", kind: .website, value: "https://old.test/", customIcon: testIcon, shortcut: key(1),
                         query: "q={clipboard}", scope: .init(.include, bundleIDs: [allowed]))
        let mixed = Entry(name: "混合", kind: .website, value: "https://mixed.test/", customIcon: testIcon, shortcut: key(2),
                          query: "q={input}&c={clipboard}")
        let shared = Entry(name: "共享", kind: .website, value: "https://shared.test/", customIcon: testIcon, shortcut: key(3),
                           query: "q={clipboard}")
        let work = Entry(name: "工作区", kind: .workspace, shortcut: key(3),
                         targets: [.init(kind: .website, value: "https://confirmed.test/")])
        let profile = Entry(name: "资料", kind: .website, value: "https://profile.test/", customIcon: testIcon, shortcut: key(4),
                            browser: .chrome, browserProfile: "Default", query: "q={selection}")
        var menu = shared
        menu.id = UUID()
        menu.shortcut = nil
        menu.key = "m"
        let extra = Entry(name: "同键", kind: .website, value: "https://extra.test/", customIcon: testIcon, shortcut: key(3),
                          scope: .init(.include, bundleIDs: [other]))
        let ordinary = Entry(name: "普通", kind: .website, value: "https://plain.test/", customIcon: testIcon, shortcut: key(3))
        let global = Entry(name: "全局", kind: .website, value: "https://global.test/", customIcon: testIcon,
                           shortcut: key(5), query: "q={clipboard}")
        let selected = Entry(name: "共享选区", kind: .website, value: "https://palette.test/", customIcon: testIcon,
                             shortcut: key(3), query: "q={selection}")
        let menuSelection = Entry(name: "菜单选区", kind: .website, value: "https://menu.test/", customIcon: testIcon,
                                  key: "s", query: "q={selection}")
        let config = Config(leader: key(0), menu: [menu, menuSelection],
                            hotkeys: [item, mixed, shared, work, ordinary, selected, profile, extra, global],
                            doNotDisturb: [quiet])
        let location = folder.appendingPathComponent("query-delivery.json")
        try ConfigStore.save(config, to: location)
        let groups = config.shortcutGroups(in: allowed)
        var front: FrontmostApplication = (allowed, 101)
        var copies = 0, selections = 0, verifications = 0
        var switchDuringRead = false
        var delivered = [String]()
        let center = NSWorkspace.shared.notificationCenter
        func sleepWake() {
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
        var website = WebsiteAction()
        website.frontmostApplication = { front }
        website.readSelection = { _, _, _ in selections += 1; return .text("selected") }
        website.readClipboard = {
            copies += 1
            if switchDuringRead { front = (other, 102) }
            return "copied"
        }
        website.prepare = { entry, _ in
            if entry.browserProfile != nil {
                // 模拟等待资料核验，PID 不变，期间系统完整挂起并恢复。
                await nextTurn()
                verifications += 1
                if verifications == 1 { sleepWake() }
            }
            return { delivered.append($0.absoluteString) }
        }
        let model = AppModel(location: location, website: website)
        defer { model.shutDown() }
        model.refreshHotkeys()
        func check(_ name: String, reads: Int = 0, selection: Int = 0, urls: [String] = []) async throws {
            for _ in 0..<3 { await nextTurn() }
            guard copies == reads, selections == selection, delivered == urls, (try? currentHUD()) == nil,
                  !NSApp.windows.contains(where: { $0.isVisible && $0.contentView is NSHostingView<QueryInputView> })
            else { throw TargetError("\(name) 剪贴板读取 \(copies) 次，选区读取 \(selections) 次，交付 \(delivered.count) 次，请核对面板状态。") }
            copies = 0
            selections = 0
            delivered.removeAll()
            front = (allowed, 101)
        }

        for group in [groups[0], groups[4]] {
            model.trigger(group)
            front = (quiet, 102)
            model.trigger(group)
            front = (allowed, 101)
            try await check("\(group.entries[0].name)排队后观察到免打扰，通知前切回")
        }
        model.trigger(groups[0])
        front = (other, 102)
        model.frontmostChanged(to: other, pid: 102)
        front = (allowed, 101)
        model.frontmostChanged(to: allowed, pid: 101)
        try await check("排队后离开作用域又切回")

        model.trigger(groups[2])
        try currentHUD().state.handle("1")
        front = (other, 102)
        model.trigger(groups[2]) // 旧组被拒，尚未收到激活通知。
        front = (allowed, 101)
        try await check("共享查询确认后观察到候选变化，通知前切回")

        let sameGroup = "app.keyfurl.SameGroup"
        for app in [other, sameGroup] {
            model.trigger(groups[2])
            try currentHUD().state.handle("1")
            front = (app, 102)
            model.frontmostChanged(to: app, pid: 102)
            front = (allowed, 101)
            model.frontmostChanged(to: allowed, pid: 101)
            if app == other { try await check("共享查询确认后同键候选增加又恢复") }
            else { try await check("共享查询确认后同键候选不变", reads: 1, urls: ["https://shared.test/?q=copied"]) }
        }
        for palette in [true, false] {
            front = (sameGroup, 102)
            if palette { model.trigger(groups[2]) } else { model.showHUD() }
            try currentHUD().state.handle(palette ? "4" : "s")
            model.frontmostChanged(to: sameGroup, pid: 102)
            try await check("\(palette ? "共享面板" : "菜单")确认选区后才补到激活通知")
            model.frontmostChanged(to: allowed, pid: 101)
        }

        for app in [quiet, other] {
            front = (app, 102)
            model.trigger(groups[0])
            model.trigger(groups[2]) // 另一应用多出同键候选，旧面板不得出现。
            front = (allowed, 101)
            try await check("触发时已切到 \(app)，通知未送达，入队后又切回")
            model.trigger(groups[0])
            front = (app, 102)
            try await check("剪贴板读取前切到 \(app)，通知未送达")
            model.trigger(groups[2])
            try currentHUD().state.handle("1")
            front = (app, 102)
            try await check("共享面板确认后切到 \(app)")
        }
        model.showHUD()
        try currentHUD().state.handle("m")
        front = (quiet, 102)
        try await check("菜单确认后切到免打扰应用")
        model.trigger(groups[2])
        try currentHUD().state.handle("3")
        front = (other, 102)
        try await check("普通全局动作确认后切换应用", urls: ["https://plain.test/"])
        switchDuringRead = true
        model.trigger(groups[0])
        try await check("读取剪贴板期间离开作用域", reads: 1)
        switchDuringRead = false
        model.trigger(groups[0])
        try await check("正常查询", reads: 1, urls: ["https://old.test/?q=copied"])

        func submit() async throws {
            model.trigger(groups[1])
            await nextTurn()
            guard let input = NSApp.windows.filter(\.isVisible).compactMap({
                ($0.contentView as? NSHostingView<QueryInputView>)?.rootView.input
            }).first else { throw TargetError("混合查询没有显示手输框") }
            input.finish("manual")
        }
        try await submit()
        sleepWake()
        try await check("提交后同轮休眠恢复", reads: 1)
        try await submit()
        front = (quiet, 102)
        try await check("提交后进入免打扰应用", reads: 1)
        model.trigger(groups[3])
        try await check("浏览器资料核验期间休眠恢复", selection: 1)
        precondition(verifications == 1)
        front = (other, 102)
        model.trigger(groups[3])
        model.frontmostChanged(to: other, pid: 102)
        try await check("选区触发时注册仍指向旧应用，排队后才收到新应用通知")
        model.frontmostChanged(to: allowed, pid: 101)
        try await submit()
        try await check("恢复后的新查询", reads: 1, urls: ["https://mixed.test/?q=manual&c=copied"])

        model.trigger(groups[2])
        try currentHUD().state.handle("2")
        front = (quiet, 102)
        model.frontmostChanged(to: quiet, pid: 102)
        try await check("工作区确认后停在免打扰应用", urls: ["https://confirmed.test/"])
        model.frontmostChanged(to: allowed, pid: 101)
        model.trigger(groups[2])
        try currentHUD().state.handle("2")
        model.togglePause()
        try await check("工作区确认后暂停")
        model.togglePause()
        model.trigger(groups[2])
        try currentHUD().state.handle("2")
        sleepWake()
        try await check("工作区确认后休眠恢复")

        let editor = SettingsState(model: model)
        editor.select(item)
        editor.filterByBinding(item.shortcut)
        let view = NSHostingView(rootView: Sidebar(editor: editor))
        let panel = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 304, height: 576),
                            styleMask: .nonactivatingPanel, backing: .buffered, defer: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func testRow(enabled: Bool) async throws {
            try await Task.sleep(for: .milliseconds(80))
            view.layoutSubtreeIfNeeded()
            guard let document = descendant(NSScrollView.self, in: view)?.documentView else { throw TargetError("未找到侧栏") }
            // 按键筛选只留一行，减去底部留白和半行高度，向实际侧栏请求右键菜单。
            let point = document.convert(NSPoint(x: 85, y: document.bounds.maxY - 16 - 19), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let menu = view.menu(for: event) else { throw TargetError("未找到侧栏右键菜单") }
            menu.update()
            guard let index = menu.items.firstIndex(where: { $0.title == "立即测试" }), menu.items[index].isEnabled == enabled
            else { throw TargetError("侧栏「立即测试」状态不符") }
            if enabled { menu.performActionForItem(at: index) }
        }
        var edit = WebsiteAddressEdit()
        _ = edit.update("https://draft.test/?q={inpt}", in: &editor.draft, draftRevision: editor.draftRevision)
        precondition(!editor.canSave && editor.testTarget(for: editor.draft) == nil)
        try await testRow(enabled: false)
        editor.test(item) // 已打开的菜单也必须在点击时核对草稿。
        try await check("错误草稿")
        editor.filterByBinding(profile.shortcut)
        try await testRow(enabled: true)
        try await check("非当前行仍使用原动作", selection: 1, urls: ["https://profile.test/?q=selected"])
        precondition(verifications == 2)
        editor.filterByBinding(item.shortcut)
        _ = edit.update("https://draft.test/?q={clipboard}", in: &editor.draft, draftRevision: editor.draftRevision)
        precondition(editor.dirty && editor.testTarget(for: item) == editor.draft)
        try await testRow(enabled: true)
        try await check("合法草稿", reads: 1, urls: ["https://draft.test/?q=copied"])
        guard try ConfigStore.load(from: location) == config else { throw TargetError("立即测试改写了配置") }

        try await submit()
        model.shutDown()
        try await check("提交后同轮退出", reads: 1)
    }

    static func checkQueuedActions(in folder: URL) async throws {
        let location = folder.appendingPathComponent("actions.json")
        let missing = folder.appendingPathComponent("missing.txt").path
        let quiet = "app.keyfurl.ExampleGame"
        let modifiers = Set(Modifier.allCases)
        let item = Entry(name: "菜单", kind: .file, value: missing, customIcon: testIcon, key: "d")
        let workspace = Entry(name: "工作区", kind: .workspace, key: "w", targets: [.init(kind: .file, value: missing)])
        let direct = Entry(name: "直达", kind: .file, value: missing, shortcut: .init(key: "pad1", modifiers: modifiers))
        let other = Entry(name: "另一文件", kind: .file, value: folder.appendingPathComponent("other.txt").path,
                          shortcut: .init(key: "pad2", modifiers: modifiers))
        let shared = Shortcut(key: "pad3", modifiers: modifiers)
        let sharedFile = Entry(name: "共享文件", kind: .file, value: missing, shortcut: shared)
        let sharedWorkspace = Entry(name: "共享工作区", kind: .workspace, shortcut: shared,
                                    targets: [.init(kind: .file, value: missing)])
        let allowed = "app.keyfurl.Allowed"
        let blocked = "app.keyfurl.Blocked"
        let included = Entry(name: "仅允许指定应用", kind: .file, value: missing,
                             shortcut: .init(key: "pad4", modifiers: modifiers), scope: .init(.include, bundleIDs: [allowed]))
        let excluded = Entry(name: "排除指定应用", kind: .file, value: missing,
                             shortcut: .init(key: "pad5", modifiers: modifiers), scope: .init(.exclude, bundleIDs: [blocked]))
        let query = Entry(name: "手输查询", kind: .website, value: "example.org", customIcon: testIcon,
                          shortcut: .init(key: "pad6", modifiers: modifiers), query: "q={input}")
        let nextQuery = Entry(name: "后续查询", kind: .website, value: "example.org", customIcon: testIcon,
                              shortcut: .init(key: "pad7", modifiers: modifiers), query: "q={input}")
        let menuQuery = Entry(name: "菜单查询", kind: .website, value: "example.org", customIcon: testIcon,
                              key: "q", query: "q={input}")
        let sharedQuery = Entry(name: "共享查询", kind: .website, value: "example.org", customIcon: testIcon,
                                shortcut: shared, query: "q={input}")
        var config = Config(leader: .init(key: "pad0", modifiers: modifiers), menu: [item, workspace, menuQuery],
                            hotkeys: [direct, other, sharedFile, sharedWorkspace, sharedQuery,
                                      included, excluded, query, nextQuery],
                            doNotDisturb: [quiet])
        let work = LauncherProfile(name: "工作")
        config.profiles.append(work)
        try ConfigStore.save(config, to: location)
        var front = allowed
        let model = AppModel(location: location, website: .init(frontmostApplication: { (front, nil) }))
        let groups = config.shortcutGroups(in: allowed)
        let group = groups[0]
        let queryGroup = groups[5]
        let center = NSWorkspace.shared.notificationCenter

        // 缺失文件每次进入执行器都会生成独立的错误浮窗。两轮分别等 HUD 交付和动作任务。
        func expect(_ count: Int, _ scenario: String, _ enqueue: () -> Void) async throws {
            let existing = Set(NSApp.windows)
            enqueue()
            await nextTurn()
            await nextTurn()
            let actual = NSApp.windows.filter { $0 is OverlayPanel && !existing.contains($0) }.count
            guard actual == count else {
                throw TargetError("\(scenario)应执行 \(count) 次，实际执行 \(actual) 次。")
            }
        }

        try await expect(1, "正常直达") { model.trigger(group) }
        try await expect(2, "连续直达") { model.trigger(group); model.trigger(group) }
        try await expect(2, "不同动作连续直达") { model.trigger(group); model.trigger(groups[1]) }
        try await expect(1, "全局直达在交付前切换前台") {
            model.trigger(group)
            front = blocked
            model.frontmostChanged(to: front)
        }
        front = allowed
        model.frontmostChanged(to: front)
        for scoped in [groups[3], groups[4]] {
            let name = scoped.entries[0].name
            try await expect(1, "\(name)在作用域内") { model.trigger(scoped) }
            try await expect(0, "\(name)在交付前离开作用域") {
                model.trigger(scoped)
                model.frontmostChanged(to: blocked)
            }
            model.frontmostChanged(to: allowed)
            try await expect(1, "\(name)回到作用域后重新触发") { model.trigger(scoped) }
        }
        model.frontmostChanged(to: nil)
        try await expect(1, "作用域外立即测试") { model.execute(included) }

        // 在同一轮主线程上触发和取消，不提交查询，也不读取选区或剪贴板。
        func expectInputs(_ titles: [String], _ scenario: String, _ enqueue: () -> Void) async throws {
            enqueue()
            await nextTurn()
            await nextTurn()
            let actual = NSApp.windows.filter(\.isVisible).compactMap {
                ($0.contentView as? NSHostingView<QueryInputView>)?.rootView.title
            }
            guard actual == titles else {
                throw TargetError("\(scenario)应显示查询框 \(titles)，实际显示 \(actual)。")
            }
        }

        model.frontmostChanged(to: allowed)
        try await expectInputs([], "直达查询后切换前台") {
            model.trigger(queryGroup)
            model.frontmostChanged(to: blocked)
        }
        model.frontmostChanged(to: allowed)
        model.showHUD()
        let pendingMenu = try currentHUD().state
        try await expectInputs([], "菜单确认查询后切换前台") {
            pendingMenu.handle("q")
            model.frontmostChanged(to: blocked)
        }
        model.frontmostChanged(to: allowed)
        model.trigger(groups[2])
        let pendingPalette = try currentHUD().state
        try await expectInputs([], "共享面板确认查询后切换前台") {
            pendingPalette.handle("3")
            model.frontmostChanged(to: blocked)
        }
        model.showHUD()
        let pendingFile = try currentHUD().state
        try await expect(1, "菜单确认普通动作后切换前台") {
            pendingFile.handle("d")
            model.frontmostChanged(to: allowed)
        }
        model.showHUD()
        let queryMenu = try currentHUD().state
        try await expectInputs([menuQuery.name], "正常菜单查询") { queryMenu.handle("q") }
        model.trigger(groups[2])
        let queryPalette = try currentHUD().state
        try await expectInputs([sharedQuery.name], "正常共享面板查询") { queryPalette.handle("3") }
        try await expectInputs([query.name], "正常直达查询") { model.trigger(queryGroup) }
        guard let previousPanel = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<QueryInputView> }),
              let previous = previousPanel.contentView as? NSHostingView<QueryInputView> else {
            throw TargetError("未找到直达查询面板。")
        }
        try await expectInputs([nextQuery.name], "连续触发不同查询") { model.trigger(queryGroup); model.trigger(groups[6]) }
        // 重复回调由控制器按窗口身份丢弃，旧输入框不能结束新查询。
        try await expectInputs([nextQuery.name], "旧输入框重复取消") {
            previous.rootView.input.finish(nil)
            precondition(!previousPanel.isVisible)
        }
        try await expectInputs([], "查询后展开引导菜单") { model.trigger(queryGroup); model.showHUD() }
        try currentHUD().state.handle("escape")
        try await expectInputs([], "查询后开始录制") { model.trigger(queryGroup); model.setRecording(true) }
        model.setRecording(false)
        try await expectInputs([], "查询后手动暂停") { model.trigger(queryGroup); model.togglePause() }
        try await expectInputs([query.name], "手动暂停时立即测试查询") { model.execute(query) }
        model.togglePause()
        try await expectInputs([], "查询后切换场景") { model.trigger(queryGroup); model.switchProfile(to: work.id) }
        guard model.config.activeProfileID == work.id else { throw TargetError("查询后未切换场景") }
        model.switchProfile(to: config.activeProfileID)
        precondition(model.config == config)

        for (suspend, resume) in [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                                  (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            try await expect(0, "直达后挂起") {
                model.trigger(group)
                center.post(name: suspend, object: nil)
            }
            center.post(name: resume, object: nil)
            try await expect(0, "直达后挂起并立即恢复") {
                model.trigger(group)
                center.post(name: suspend, object: nil)
                center.post(name: resume, object: nil)
            }
            try await expect(1, "恢复后的新直达") { model.trigger(group) }
        }
        try await expect(0, "直达后进入免打扰再切出") {
            model.trigger(group)
            model.frontmostChanged(to: quiet)
            model.frontmostChanged(to: nil)
        }
        for (key, count) in [("d", 0), ("w", 1)] {
            model.showHUD()
            let menu = try currentHUD().state
            try await expect(count, "菜单确认 \(key) 后进入免打扰") {
                menu.handle(key)
                model.frontmostChanged(to: quiet)
            }
            model.frontmostChanged(to: nil)
        }
        for (key, count) in [("1", 0), ("2", 1)] {
            model.trigger(groups[2])
            let palette = try currentHUD().state
            try await expect(count, "共享面板确认 \(key) 后进入免打扰再切出") {
                palette.handle(key)
                model.frontmostChanged(to: quiet)
                model.frontmostChanged(to: nil)
            }
        }
        model.showHUD()
        let pending = try currentHUD().state
        try await expect(0, "菜单已交付但执行器尚未运行时进入免打扰") {
            pending.handle("d")
            DispatchQueue.main.async { model.frontmostChanged(to: quiet) }
        }
        model.frontmostChanged(to: nil)
        model.showHUD()
        let fresh = try currentHUD().state
        try await expect(1, "退出免打扰后的新菜单") { fresh.handle("d") }

        model.showHUD()
        let picker = try currentHUD().state
        picker.handle("tab")
        picker.chooseProfile(work.id)
        model.frontmostChanged(to: quiet)
        await nextTurn()
        guard model.config.activeProfileID == work.id else { throw TargetError("免打扰取消了已确认的场景切换") }
        model.frontmostChanged(to: nil)

        // 菜单栏切换场景时没有打开 HUD，草稿确认期间进出免打扰不能撤销切换。
        let editor = SettingsState(model: model)
        editor.create(.group)
        let status = StatusMenu(model: model, settings: SettingsWindow(model: model))
        defer { NSStatusBar.system.removeStatusItem(status.item) }
        guard let menu = status.item.menu else { throw TargetError("菜单未建立") }
        status.menuNeedsUpdate(menu)
        guard let index = menu.items.firstIndex(where: { $0.representedObject as? UUID == config.activeProfileID }) else {
            throw TargetError("找不到原场景")
        }
        var confirmed = false
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated {
                precondition(NSApp.modalWindow != nil)
                model.frontmostChanged(to: quiet)
                model.frontmostChanged(to: nil)
                confirmed = true
                NSApp.stopModal(withCode: .alertFirstButtonReturn)
            }
        }
        menu.performActionForItem(at: index)
        guard confirmed, !editor.dirty, model.config == config, try ConfigStore.load(from: location) == config else {
            throw TargetError("草稿确认期间进出免打扰取消了菜单栏场景切换")
        }

        model.togglePause()
        try await expect(1, "手动暂停时立即测试") {
            model.execute(item)
            model.frontmostChanged(to: quiet)
        }
        model.togglePause()
        precondition(!model.effectivelyPaused)
        try await expect(0, "直达后退出") { model.trigger(group); model.shutDown() }
    }

    static func checkHUDPermissionChange() async throws {
        // 模拟授权、临时 Esc 和安装失败，不改变真实的辅助功能权限。
        final class Capture: HUDKeyCapture {
            var result = KeyCaptureStatus.accessibilityRequired
            var attempts = 0
            var handler: ((String) -> Void)?
            var isCapturing: Bool { handler != nil }

            func beginCapture(_ onKey: @escaping (String) -> Void) -> KeyCaptureStatus {
                attempts += 1
                handler = result == .secureInput ? nil : onKey
                return result
            }

            func endCapture() { handler = nil }
        }

        let engine = Capture()
        let hud = HUDController(engine: engine)
        defer { hud.dismiss() }
        let item = Entry(name: "文档", kind: .file, value: "/tmp/", customIcon: testIcon, key: "d")
        let config = Config(menu: [Entry(name: "阅读", key: "r", children: [item])])
        func open() throws -> HUDState {
            engine.result = .accessibilityRequired
            hud.open(config) { _ in preconditionFailure("授权变化不应执行动作") }
            return try currentHUD().state
        }

        let state = try open()
        precondition(!state.ready && engine.isCapturing && state.capture == .accessibilityRequired)
        state.handle("r")
        engine.result = .active
        hud.accessibilityGranted()
        hud.accessibilityGranted()
        precondition(engine.attempts == 2 && state.ready && state.selectedID == item.id)
        engine.handler?("backspace")
        precondition(state.router.path.isEmpty)
        engine.handler?("escape")
        hud.accessibilityGranted()
        precondition(!hud.isOpen && !engine.isCapturing && engine.attempts == 2)

        for failure in [KeyCaptureStatus.secureInput, .tapUnavailable] {
            let blocked = try open()
            engine.result = failure
            hud.accessibilityGranted()
            precondition(!blocked.ready && blocked.capture == failure)
            hud.dismiss()
        }

        let search = try open()
        search.handle("search")
        let attempts = engine.attempts
        engine.result = .active
        hud.accessibilityGranted()
        await nextTurn()
        hud.accessibilityGranted()
        precondition(search.router.search != nil && search.ready && !engine.isCapturing && engine.attempts == attempts)
    }

    static func checkHUDActionDelivery() async throws {
        let engine = HotkeyEngine()
        let hud = HUDController(engine: engine)
        let events = ApplicationEvents()
        events.suspended = hud.dismiss // 与 AppModel 一样，挂起时撤销当前会话。
        defer { events.stop(); hud.dismiss(); engine.stop() }
        let item = Entry(name: "资料", kind: .file, value: "/tmp/", customIcon: testIcon, key: "/")
        let config = Config(menu: [item])
        var executed = [Entry]()
        func open() throws -> HUDState {
            hud.open(config) { executed.append($0) }
            return try currentHUD().state
        }

        // 本层已绑定斜杠，选中后立即收起，待下一轮主队列才交付。
        try open().handle("/")
        precondition(!hud.isOpen && !engine.isCapturing && executed.isEmpty)
        let fresh = try open()
        await nextTurn()
        guard executed.isEmpty, hud.isOpen, try currentHUD().state === fresh else {
            throw TargetError("旧动作跨会话执行或影响了新菜单")
        }
        fresh.handle("/")
        fresh.handle("/")
        precondition(!hud.isOpen && !engine.isCapturing && executed.isEmpty)
        await nextTurn()
        precondition(executed == [item])
        executed.removeAll()

        try open().handle("/")
        hud.dismiss()
        await nextTurn()
        precondition(executed.isEmpty)

        try open().handle("/")
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        precondition(events.isSuspended)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await nextTurn()
        precondition(!events.isSuspended && executed.isEmpty)
    }

    static func checkHUDProfiles(in folder: URL) async throws {
        let location = folder.appendingPathComponent("profiles.json")
        var config = Config.empty
        let work = LauncherProfile(name: "工作")
        config.profiles.append(work)
        try ConfigStore.save(config, to: location)
        let engine = HotkeyEngine()
        let model = AppModel(location: location, engine: engine)
        defer { model.shutDown() }
        model.togglePause() // 只用菜单入口，不注册全局引导键。

        func open() throws -> HUDState {
            model.showHUD()
            return try currentHUD().state
        }

        let state = try open()
        let capturing = engine.isCapturing
        state.handle("/")
        precondition(!engine.isCapturing)
        state.handle("tab") // 搜索换窗之前点击徽章。
        await nextTurn()
        precondition(state.router.isChoosingProfile && state.router.search == nil && engine.isCapturing == capturing)
        precondition(!NSApp.windows.contains { $0 is LeaderSearchPanel && $0.isVisible })

        state.handle("down")
        state.handle("return")
        precondition(!engine.isCapturing && model.config == config)
        let replacement = try open()
        await nextTurn()
        precondition(model.config == config && model.errorMessage == nil)
        replacement.handle("tab")
        precondition(replacement.router.isChoosingProfile)
        replacement.chooseProfile(work.id)
        // 只给本进程的通知中心发送事件。即使同轮恢复，也不能续跑旧选择。
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        model.switchProfile(to: work.id)
        precondition(model.config == config && model.errorMessage == nil)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        await nextTurn()
        let saved = try ConfigStore.load(from: location)
        precondition(model.config == config && saved == config && !engine.isCapturing)

        // 关闭设置时仍须展示非激活提示，并为之后的「另存副本」保留候选。
        try ConfigStore.save(.empty, to: location)
        for deleted in [false, true] {
            if deleted { try FileManager.default.removeItem(at: location) }
            let picker = try open()
            picker.handle("tab")
            let existing = Set(NSApp.windows)
            picker.chooseProfile(work.id)
            await nextTurn()
            precondition(model.editor == nil && model.config == config && model.conflictCopy?.activeProfileID == work.id)
            precondition(model.errorMessage?.contains(deleted ? "找不到" : "外部修改") == true)
            guard let toast = NSApp.windows.first(where: { !existing.contains($0) && $0 is OverlayPanel && $0.isVisible }),
                  toast.ignoresMouseEvents, !toast.canBecomeKey, !toast.canBecomeMain else {
                throw TargetError("切换场景失败时缺少非激活提示")
            }
            model.errorMessage = nil
        }
        try ConfigStore.save(config, to: location)
        let original = try Data(contentsOf: location)
        let editor = SettingsState(model: model)
        editor.create(.group)
        editor.draft.name = "未保存的分组"
        editor.draft.key = "g"
        let draft = editor.draft

        func confirmDuringModal(_ action: @escaping @MainActor () -> Void) async throws {
            let picker = try open()
            picker.handle("tab")
            picker.handle("down")
            var confirmed = false
            RunLoop.main.perform(inModes: [.modalPanel]) {
                MainActor.assumeIsolated {
                    precondition(NSApp.modalWindow != nil)
                    action()
                    confirmed = true
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
            }
            picker.handle("return")
            await nextTurn()
            precondition(confirmed)
        }

        // 确认框内换会话或经历挂起后，即使选了「放弃更改」也不能提交旧请求。
        for replace in [true, false] {
            try await confirmDuringModal {
                if replace {
                    model.showHUD()
                } else {
                    center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
                    center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
                }
            }
            let bytes = try Data(contentsOf: location)
            guard bytes == original, model.config == config, model.errorMessage == nil,
                  editor.dirty, editor.draft == draft else {
                throw TargetError("确认期间\(replace ? "打开新菜单" : "挂起又恢复")后，旧请求仍更改了配置或草稿")
            }
            if replace {
                let fresh = try currentHUD().state
                fresh.handle("tab")
                precondition(fresh.router.isChoosingProfile)
                fresh.handle("escape")
            }
        }
        try await confirmDuringModal {}
        let switched = try ConfigStore.load(from: location)
        precondition(switched.activeProfileID == work.id && model.config == switched && !editor.dirty && !engine.isCapturing)
    }

    static func checkSearchCapture() async throws {
        let engine = HotkeyEngine()
        let hud = HUDController(engine: engine)
        defer { hud.dismiss(); engine.stop() }
        let item = Entry(name: "文档", kind: .website, value: "example.org", customIcon: testIcon, key: "d")
        let config = Config(menu: [Entry(name: "阅读", key: "r", children: [item])])
        hud.open(config) { _ in preconditionFailure("取消搜索不应执行动作") }
        let (panel, _, state) = try currentHUD()
        precondition(!state.ready || engine.isCapturing)
        state.handle("/")
        // 当前回调内就要释放 tap 或临时 Esc，遍历和换窗必须在返回后进行。
        precondition(!engine.isCapturing && state.router.search == nil && panel.isVisible)
        await nextTurn()
        precondition(!engine.isCapturing && state.router.search?.results.first?.id == item.id && !panel.isVisible)
        state.handle("escape")
        precondition(!hud.isOpen)

        var executed = [Entry]()
        hud.open(config) { executed.append($0) }
        let search = try currentHUD().state
        search.handle("/")
        await nextTurn()
        search.chooseResult(item.id)
        precondition(!hud.isOpen && executed.isEmpty)
        await nextTurn()
        precondition(executed == [item])
    }

    static func checkLargePalette(front: pid_t?) async throws {
        let shortcut = Shortcut(key: "padenter", modifiers: Set(Modifier.allCases))
        var entries = (1...9).map { number in
            Entry(name: "搜索", kind: .website, value: "site\(number).test/private?key=secret", customIcon: testIcon,
                  shortcut: shortcut, query: "q={selection}")
        }
        entries[0].value = "a-long-subdomain.for-testing-full-destination-labels.example.test"
        entries[1].query = "q={input}"
        entries[2].browser = .edge
        entries[2].browserProfile = "Profile 3"
        entries[2].query = "q={selection}&c={clipboard}&other={input}"
        entries[3].browser = .safari
        entries[3].query = nil
        for (profile, isPrivate) in [("Profile 2", true), ("Profile 2", false), ("Default", false)] {
            entries.append(Entry(name: "搜索", kind: .website, value: "work.test", customIcon: testIcon, shortcut: shortcut,
                                 browser: .chrome, browserProfile: profile, privateBrowsing: isPrivate,
                                 query: "q={clipboard}"))
        }
        let engine = HotkeyEngine()
        let hud = HUDController(engine: engine)
        defer { hud.dismiss(); engine.stop() }
        let group = ConflictPaletteRouter.groups(in: entries)[0]
        var executed = [Entry]()
        hud.openPalette(group, profileBadge: "这是一个较长的演示场景名称") { executed.append($0) }
        let (panel, view, state) = try currentHUD()
        // 在下一轮淡入前撤下窗口和按键监听，只向面板状态投递测试按键。
        panel.orderOut(nil)
        engine.endCapture()

        func checkPage(_ name: String, expected: ArraySlice<Entry>) async throws {
            try await snapshot(view, name: name)
            guard !panel.isVisible, executed.isEmpty, state.items.map(\.id) == expected.map(\.id),
                  state.palette?.selectedID == expected.first?.id,
                  let document = descendant(NSScrollView.self, in: view)?.documentView,
                  document.bounds.height == CGFloat(expected.count) * 48,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == front else {
                throw TargetError("共享面板 \(name) 的分页、行高或前台应用不符。")
            }
        }
        precondition(state.palette?.pageCount == 2)
        try await checkPage("palette-first", expected: entries.prefix(9))
        state.handle("right")
        try await checkPage("palette-paged", expected: entries.suffix(3))
        state.handle("2")
        state.handle("1")
        try await Task.sleep(for: .milliseconds(220))
        guard executed == [entries[10]], !hud.isOpen,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == front else {
            throw TargetError("多页选择面板没有单次执行，或前台应用发生变化。")
        }
    }
}
