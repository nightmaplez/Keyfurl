import AppKit
import KeyfurlCore

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let model: AppModel
    let settings: SettingsWindow
    private var lastPaused: Bool?
    private var shortcutContext = ""
    private var shortcutStatuses: [ShortcutStatus] = []

    init(model: AppModel, settings: SettingsWindow) {
        self.model = model
        self.settings = settings
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        model.statusChanged = { [weak self] in self?.updateIcon() }
        updateIcon()
    }

    private func updateIcon() {
        let paused = model.effectivelyPaused
        item.button?.toolTip = model.paused ? tr("Keyfurl · 已暂停") : model.quiet ? tr("Keyfurl · 免打扰") : "Keyfurl"
        guard lastPaused != paused else { return }
        lastPaused = paused
        let name = paused ? "keyfurl-menubar-paused" : "keyfurl-menubar"
        let image = NSImage(size: NSSize(width: 18, height: 18))
        for suffix in ["", "@2x"] {
            guard let path = Bundle.main.url(forResource: name + suffix, withExtension: "png"),
                  let data = try? Data(contentsOf: path), let rep = NSBitmapImageRep(data: data) else { continue }
            rep.size = image.size
            image.addRepresentation(rep)
        }
        let icon = image.representations.isEmpty
            ? NSImage(systemSymbolName: paused ? "pause.fill" : "keyboard", accessibilityDescription: "Keyfurl")
            : image
        icon?.isTemplate = true
        item.button?.image = icon
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // 子菜单只展示主菜单打开时的快照，展开时才创建逐项明细。
        if menu !== item.menu {
            menu.addItem(.sectionHeader(title: shortcutContext))
            for status in shortcutStatuses {
                let title = "\(status.shortcut.symbols.joined())    \(status.label)  ·  \(status.name)"
                let row = menu.addItem(withTitle: title, action: #selector(revealShortcut(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = status
                row.toolTip = tr("在设置中定位此项目")
            }
            return
        }

        let app = NSWorkspace.shared.frontmostApplication
        let bundleID = app?.bundleIdentifier
        let config = model.config
        func add(_ title: String, _ icon: String, _ action: Selector, key: String = "", target: URL? = nil) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.representedObject = target
            entry.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        add(tr("展开引导菜单"), "square.stack.3d.up", #selector(show))
        if config.isQuiet(in: bundleID) { menu.addItem(withTitle: tr("当前应用免打扰"), action: nil, keyEquivalent: "") }
        add(model.paused ? tr("恢复快捷键") : tr("暂停快捷键"), model.paused ? "play" : "pause", #selector(pause))
        shortcutStatuses = config.shortcutStatuses(
            in: bundleID, paused: model.paused || model.recording,
            systemShortcuts: model.systemShortcuts, registrations: model.shortcutRegistrations
        )
        if !shortcutStatuses.isEmpty {
            shortcutContext = tr("前台应用  ·  ") + (app?.localizedName ?? bundleID ?? tr("未知"))
            if let profile = config.profileBadge { shortcutContext += tr("    场景  ·  ") + profile }
            let count = shortcutStatuses.lazy.filter(\.isActive).count
            let title = tr("直达键状态  ·  \(count)/\(shortcutStatuses.count) 项生效")
            let summary = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            summary.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
            let submenu = NSMenu()
            submenu.delegate = self
            summary.submenu = submenu
        }
        if config.profiles.count > 1 {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: tr("场景")))
            for profile in config.profiles {
                let option = menu.addItem(withTitle: profile.name, action: #selector(selectProfile(_:)), keyEquivalent: "")
                option.target = self
                option.representedObject = profile.id
                option.state = profile.id == config.activeProfileID ? .on : .off
            }
        }
        menu.addItem(.separator())
        add(model.registrationIssues.isEmpty ? tr("设置…") : tr("设置…  ·  有快捷键未生效"), "gearshape", #selector(openSettings), key: ",")
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           app.bundleIdentifier != Bundle.main.bundleIdentifier, let url = app.bundleURL,
           let target = try? DroppedTarget.local(url, handlerID: ActionExecutor.handlerID), target.kind == .application {
            add(tr("添加当前应用（\(target.name)）…"), "plus.app", #selector(addApplication(_:)), target: url)
        }
        add(tr("检查更新…"), "arrow.triangle.2.circlepath", #selector(checkForUpdates))
        add(tr("退出 Keyfurl"), "power", #selector(quit), key: "q")
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(checkForUpdates) || settings.canCheckForUpdates
    }

    @objc private func show() { DispatchQueue.main.async { self.model.showHUD() } }
    @objc private func pause() { model.togglePause() }
    @objc private func revealShortcut(_ sender: NSMenuItem) {
        guard let status = sender.representedObject as? ShortcutStatus else { return }
        settings.reveal(status)
    }
    @objc private func selectProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.switchProfile(to: id)
        if model.errorMessage != nil { settings.present() }
    }
    @objc private func addApplication(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        settings.addCurrentApplication(url)
    }
    @objc private func openSettings() { settings.present() }
    @objc private func checkForUpdates() { settings.checkForUpdates() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private extension ShortcutStatus {
    var label: String {
        switch state {
        case .direct: tr("直达")
        case .shared(let count): tr("共享触发（\(count) 项）")
        case .notIncluded: tr("当前应用不在名单中")
        case .excluded: tr("已排除当前应用")
        case .disabled: tr("已停用")
        case .paused: tr("已暂停")
        case .quiet: tr("免打扰")
        case .systemReserved: tr("macOS 已占用")
        case .registrationFailed: tr("注册失败")
        case .unregistered: tr("尚未注册")
        }
    }
}
