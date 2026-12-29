import AppKit
import Carbon.HIToolbox
import KeyfurlCore
@testable import Keyfurl

// 只驱动本次编译的测试应用。不向其他应用发送键盘事件，不改变辅助功能权限。
@main @MainActor
enum Interaction {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await exercise(); exit(0) }
            catch { print(error.localizedDescription, (error as NSError).userInfo); exit(1) }
        }
        app.run()
    }

    static func waitFor(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TargetError(message)
    }

    // 直接向本测试进程的 Carbon 事件目标提交已注册 ID，不创建或发送系统键盘输入。
    static func send(_ identifier: EventHotKeyID, pressed: Bool) throws {
        var event: EventRef?
        var key = identifier
        let kind = UInt32(pressed ? kEventHotKeyPressed : kEventHotKeyReleased)
        guard CreateEvent(nil, OSType(kEventClassKeyboard), kind, GetCurrentEventTime(), 0, &event) == noErr,
              let event else { throw TargetError("无法建立测试事件。") }
        defer { ReleaseEvent(event) }
        guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                MemoryLayout<EventHotKeyID>.size, &key) == noErr,
              SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr else {
            throw TargetError("Carbon 测试事件未送达。")
        }
    }

    static func exercise() async throws {
        let probe = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        guard probe.lastPathComponent == "WindowProbe.app",
              let id = Bundle(url: probe)?.bundleIdentifier, id.hasPrefix("app.keyfurl.WindowProbe."),
              NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            throw TargetError("需要本次检查专用的独立窗口应用。")
        }
        let original = NSWorkspace.shared.frontmostApplication
        let location = probe.deletingLastPathComponent().appendingPathComponent("scope.json")
        // 测试组合键避开默认引导键和常用直达键。
        let config = Config(leader: .init(key: "pad6", modifiers: Set(Modifier.allCases)), doNotDisturb: [id])
        try ConfigStore.save(config, to: location)
        let engine = HotkeyEngine()
        let model = AppModel(location: location, engine: engine)
        model.refreshHotkeys()
        defer { model.shutDown() }
        let shortcut = Shortcut(key: "pad7", modifiers: Set(Modifier.allCases))
        var entry = Entry(name: "预览测试", kind: .application, value: probe.path, shortcut: shortcut, applicationMode: .quickPeek)
        let controller = QuickPeekController()
        var launchError: String?
        controller.notify = { launchError = $0; print($0) }
        let events = ApplicationEvents()
        events.activated = controller.activated
        events.terminated = controller.terminated
        func target() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                $0.bundleURL?.resolvingSymlinksInPath().path == probe.path && !$0.isTerminated
            }
        }
        defer {
            events.stop()
            controller.interrupt()
            if let active = target(), active.isActive, let original {
                NSApp.yieldActivation(to: original)
                original.activate(options: [])
            }
            target()?.terminate()
        }

        controller.press(entry)
        controller.release(shortcut)
        try await Task.sleep(for: .milliseconds(240))
        guard target() == nil else { throw TargetError("轻点不应启动应用。") }
        controller.press(entry)
        do {
            try await waitFor("冷启动预览未能显示测试应用。") { target()?.isActive == true || launchError != nil }
        } catch {
            let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            print("预览中", controller.isActive, "测试进程", candidates.count, "路径匹配", target() != nil,
                  "隐藏", target()?.isHidden as Any, "前台未变", NSWorkspace.shared.frontmostApplication == original)
            throw error
        }
        if let launchError { throw TargetError(launchError) }
        try await waitFor("切入测试应用时没有自动免打扰。") { model.quiet && !model.paused }
        try await Task.sleep(for: .milliseconds(300))
        controller.release(shortcut)
        try await waitFor("松开后没有隐藏测试应用或未回到原前台。") {
            target()?.isHidden == true && NSWorkspace.shared.frontmostApplication?.processIdentifier == original?.processIdentifier
        }
        try await waitFor("切出测试应用时没有自动恢复。") { !model.effectivelyPaused }
        print("前台通知驱动的免打扰与自动恢复通过")
        print("轻点防闪、冷启动预览与松开返回通过")
        try await Task.sleep(for: .milliseconds(240))
        controller.press(entry)
        try await waitFor("未能再次显示测试应用。") { target()?.isActive == true }
        try await Task.sleep(for: .milliseconds(240))
        controller.interrupt()
        try await waitFor("中断没有恢复前台。") { target()?.isHidden == true && target()?.isActive == false }
        try await Task.sleep(for: .milliseconds(240))
        entry.applicationMode = .toggle
        try await ActionExecutor.run(entry)
        try await waitFor("智能切换未能激活应用。") { target()?.isActive == true }
        try await Task.sleep(for: .milliseconds(240))
        // 前台刚交还就再次触发直达动作，确保同一进程的再次唤起不会被误报为隐藏失败。
        guard let running = target() else { throw TargetError("连按前测试应用已退出。") }
        let hide = Task { try await ActionExecutor.run(entry) }
        try await waitFor("连按时未能隐藏测试应用。") {
            running.isHidden && !model.quiet && NSWorkspace.shared.frontmostApplication == original
        }
        try await ActionExecutor.run(entry)
        try await waitFor("连按时未能重新显示测试应用的两个窗口。") {
            running.isActive && !running.isHidden && model.quiet && visibleWindowCount(running) == 2
        }
        _ = try await hide.value
        print("快速隐藏后再次唤起通过")
        let workspace = Entry(name: "重复打开", kind: .workspace, targets: [.init(kind: .application, value: probe.path)])
        try await ActionExecutor.run(workspace)
        guard target()?.isActive == true else { throw TargetError("工作区不应隐藏已在前台的应用。") }
        entry.cycleWindows = true
        try await ActionExecutor.run(entry)
        if AXIsProcessTrusted() {
            guard target()?.isActive == true else { throw TargetError("轮换窗口后丢失前台。") }
            print("多窗口轮换保持前台通过")
            entry.cycleWindows = false
            try await ActionExecutor.run(entry)
        } else {
            print("当前未授权辅助功能，检查轮换降级为隐藏")
        }
        try await waitFor("智能切换未能隐藏前台应用。") { target()?.isHidden == true }
        print("预览中断、后台唤起、工作区保持前台与智能隐藏通过")
        entry.cycleWindows = false
        try await ActionExecutor.run(entry)
        try await waitFor("两个测试窗口未恢复。") { running.isActive && visibleWindowCount(running) == 2 }
        // 隐藏整个应用不应改变用户已最小化的窗口。
        try await removeWindows("minimize", in: running, remaining: 1)
        try await ActionExecutor.run(entry)
        try await waitFor("未隐藏测试应用。") { running.isHidden && !running.isActive && visibleWindowCount(running) == 0 }
        try await ActionExecutor.run(entry)
        try await waitFor("未重新显示测试应用。") { running.isActive && !running.isHidden && visibleWindowCount(running) > 0 }
        try await Task.sleep(for: .milliseconds(500))
        guard visibleWindowCount(running) == 1 else { throw TargetError("取消隐藏时误恢复了已最小化的窗口。") }
        print("取消隐藏时保留其他窗口的最小化状态通过")
        try await ActionExecutor.run(entry)
        try await waitFor("隐藏后没有归还前台。") { running.isHidden && NSWorkspace.shared.frontmostApplication == original }
        target()?.terminate()
        try await waitFor("测试应用未退出。") { target() == nil }
        entry.applicationMode = .quickPeek
        controller.press(entry)
        try await Task.sleep(for: .milliseconds(QuickPeekState.delayMilliseconds + 24))
        controller.release(shortcut)
        try await waitFor("启动途中松键未归还前台。") {
            !controller.isActive && target()?.isHidden == true &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == original?.processIdentifier
        }
        print("启动途中松键返回通过")
        var scoped = config
        entry.scope = .init(.exclude, bundleIDs: [id])
        scoped.hotkeys = [entry]
        guard model.commit(scoped), let event = engine.identifier(for: shortcut) else {
            throw TargetError("无法注册预览测试组合键。")
        }
        try send(event, pressed: true)
        try send(event, pressed: true)
        try await waitFor("按下事件未能启动预览并触发免打扰。") {
            target()?.isActive == true && model.quiet
        }
        precondition(engine.identifier(for: config.leader) == nil && engine.isHeld(shortcut))
        try await Task.sleep(for: .milliseconds(200))
        try send(event, pressed: false)
        try await waitFor("跨作用域松开后没有恢复注册。") {
            !model.effectivelyPaused && target()?.isHidden == true && engine.identifier(for: config.leader) != nil
        }
        precondition(!engine.isHeld(shortcut) && engine.identifier(for: shortcut)?.id != event.id)
        print("Carbon 连续按下去重、跨免打扰释放和重新注册通过")
        try await checkSettings(model, probe: probe)
    }

    static func checkSettings(_ model: AppModel, probe: URL) async throws {
        let settings = SettingsWindow(model: model)
        precondition(NSApp.activationPolicy() == .accessory)
        let window = settings.present()
        defer { if window.isVisible { window.close() } }
        try await waitFor("设置窗口未以普通应用模式打开。") {
            NSRunningApplication.current.activationPolicy == .regular && window.isVisible
        }

        guard let editor = model.editor else { throw TargetError("设置窗口缺少编辑器。") }
        editor.draft.name = "未保存的更改"
        let other = try await ActionExecutor.activate(probe, name: "测试应用")
        try await waitFor("未能从设置切到测试应用。") { other.isActive && !window.isKeyWindow }
        precondition(NSApp.activationPolicy() == .regular)
        // 由本次测试应用交还前台，验证切回时无需重新调用 present。
        NSRunningApplication.current.activate(from: other, options: [])
        try await waitFor("切回应用后设置窗口没有恢复焦点。") { NSApp.isActive && window.isKeyWindow }
        precondition(model.editor === editor && editor.dirty)

        try await checkReopen(other, probe: probe, model: model)
        try await waitFor("测试应用隐藏后未回到设置窗口。") { NSApp.isActive && window.isKeyWindow }

        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
        }
        window.performClose(nil)
        precondition(window.isVisible && editor.dirty && NSApp.activationPolicy() == .regular)
        editor.cancelChanges()
        window.miniaturize(nil)
        try await waitFor("设置窗口未最小化。") { window.isMiniaturized }
        precondition(NSApp.activationPolicy() == .regular)
        let restored = settings.present()
        precondition(restored === window)
        try await waitFor("重新打开设置未恢复原窗口。") { !window.isMiniaturized && window.isKeyWindow }
        window.performClose(nil)
        try await waitFor("关闭设置后未恢复菜单栏模式。") {
            NSRunningApplication.current.activationPolicy == .accessory && model.editor == nil
        }
        print("设置窗口切出与切回、取消关闭、最小化恢复和菜单栏模式检查通过")
    }

    // 关闭与最小化动画会缩小窗口，等普通窗口完全消失，只剩探针的辅助窗口再触发。
    static func visibleWindowCount(_ app: NSRunningApplication) -> Int {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (windows as? [[String: Any]])?.filter { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.size != CGSize(width: 1, height: 2)
        }.count ?? -1
    }

    static func removeWindows(_ action: String, in app: NSRunningApplication, remaining: Int = 0) async throws {
        guard let id = app.bundleIdentifier else { throw TargetError("测试进程缺少标识。") }
        try await waitFor("操作前测试窗口不可见。") { visibleWindowCount(app) > remaining }
        DistributedNotificationCenter.default().postNotificationName(.init(id + "." + action), object: nil,
                                                                     userInfo: nil, deliverImmediately: true)
        try await waitFor("测试窗口未能关闭或最小化。") { visibleWindowCount(app) == remaining }
    }

    static func checkReopen(_ app: NSRunningApplication, probe: URL, model: AppModel) async throws {
        let entry = Entry(name: "重新打开测试", kind: .application, value: probe.path, key: "w")
        try await removeWindows("close", in: app)
        guard !app.isActive && !app.isHidden else { throw TargetError("测试应用没有留在后台。") }
        try await ActionExecutor.run(entry)
        try await waitFor("后台应用未激活。") { app.isActive }
        try await waitFor("后台应用已激活，但关闭的窗口没有恢复。") { visibleWindowCount(app) == 1 }
        try await removeWindows("close", in: app)
        guard app.isActive else { throw TargetError("关闭窗口后测试应用未保持前台。") }
        try await ActionExecutor.run(entry)
        try await waitFor("前台无窗口时应恢复主窗口。") { app.isActive && visibleWindowCount(app) == 1 }
        try await removeWindows("close", in: app)
        app.hide()
        try await waitFor("无窗口应用未隐藏。") { app.isHidden && NSApp.isActive }
        model.execute(entry)
        try await waitFor("取消隐藏后没有普通窗口，应请求重开。") { app.isActive && visibleWindowCount(app) == 1 }
        try await removeWindows("minimize", in: app)
        try await ActionExecutor.run(entry)
        try await waitFor("最小化的窗口没有恢复。") { app.isActive && visibleWindowCount(app) == 1 }
        // 窗口在 Dock 还原动画开始时已可见，等动画结束后再检查隐藏。
        try await Task.sleep(for: .milliseconds(500))
        try await ActionExecutor.run(entry)
        try await waitFor("窗口恢复后再次触发未隐藏应用。") { app.isHidden }
        print("前台、后台、隐藏时无窗口及最小化后恢复窗口与再次隐藏通过")
    }
}
