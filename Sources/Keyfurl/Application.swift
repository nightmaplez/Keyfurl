import AppKit
import KeyfurlCore

@main @MainActor
enum KeyfurlApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var settings: SettingsWindow?
    private var menu: StatusMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel()
        installEditingMenu()
        model.display.languageChanged = { [weak self] in
            self?.installEditingMenu()
            self?.model?.statusChanged()
        }
        let settings = SettingsWindow(model: model)
        self.model = model
        self.settings = settings
        menu = StatusMenu(model: model, settings: settings)
        model.refreshHotkeys()
        if model.needsWelcome || model.errorMessage != nil { settings.present() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings?.present()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        settings?.allowLeaving() == false ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { model?.shutDown() }

    // 设置窗口打开时显示应用菜单，并通过响应链支持文本编辑和窗口关闭。
    private func installEditingMenu() {
        let main = NSMenu()
        let file = NSMenu()
        file.addItem(withTitle: tr("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: tr("退出 Keyfurl"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Keyfurl", action: nil, keyEquivalent: "").submenu = file
        let edit = NSMenu()
        for (title, name, key) in [(tr("撤销"), "undo:", "z"), (tr("重做"), "redo:", "Z"), (tr("剪切"), "cut:", "x"),
                                   (tr("拷贝"), "copy:", "c"), (tr("粘贴"), "paste:", "v"), (tr("全选"), "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(name), keyEquivalent: key)
        }
        main.addItem(withTitle: tr("编辑"), action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
}
