import AppKit
import KeyfurlCore
import SwiftUI

// 仅供开发期编译。与主程序共享优化后的应用源码，在临时配置上驱动真实的窗口生命周期。
@main @MainActor
enum Measure {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await measure(); exit(0) }
            catch { print(error); exit(1) }
        }
        app.run()
    }

    static func measure() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var sample = Config.sample
        sample.hotkeys[1].shortcut = sample.hotkeys[0].shortcut
        let location = folder.appendingPathComponent("config.json")
        try ConfigStore.save(sample, to: location)
        let model = AppModel(location: location)
        defer { model.shutDown() }
        let status = StatusMenu(model: model, settings: SettingsWindow(model: model))
        model.refreshHotkeys()
        try await report("刚启动")
        try await showSettings(model)
        for pass in 1...2 {
            for step in 0..<6 {
                if step.isMultiple(of: 2) { model.showHUD() }
                else { model.trigger(ConflictPaletteRouter.groups(in: sample.hotkeys)[0]) }
                NSApp.windows.first { $0.contentView is NSHostingView<HUDView> }?
                    .setFrameOrigin(NSPoint(x: -10000, y: -10000))
                try await Task.sleep(for: .milliseconds(200))
                model.showHUD()
                try await Task.sleep(for: .milliseconds(240))
            }
            try await report("关闭设置及开合\(pass * 6)次浮窗后")
        }
        if CommandLine.arguments.dropFirst().first == "all" {
            for pass in 1...2 {
                try await showSettings(model, edit: true)
                try await report("浏览全部设置第\(pass)次关闭后")
            }
        }
        withExtendedLifetime(status) {}
    }

    static func showSettings(_ model: AppModel, edit: Bool = false) async throws {
        let editor = SettingsState(model: model)
        let controller = NSHostingController(rootView: SettingsRoot(editor: editor))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 960, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(650))
        if edit {
            editor.navigate(to: .general)
            try await Task.sleep(for: .milliseconds(350))
            editor.select(model.config.hotkeys[0])
            editor.draft.applicationMode = .quickPeek
            editor.draft.scope = .init(.include, bundleIDs: ["com.apple.Safari"])
            try await Task.sleep(for: .milliseconds(350))
            editor.cancelChanges()
            editor.create(.website, global: true)
            editor.draft.value = "example.org/search"
            editor.draft.query = "q={input}"
            editor.draft.browser = .safari
            try await Task.sleep(for: .milliseconds(350))
            editor.cancelChanges()
            editor.create(.workspace)
            editor.draft.targets = [.init(kind: .website, value: "example.org"), .init(kind: .file, value: "/tmp/")]
            try await Task.sleep(for: .milliseconds(350))
            editor.cancelChanges()
        }
        window.close()
        window.contentViewController = nil
        WindowMemory.releaseAfterClosing()
    }

    static func report(_ stage: String) async throws {
        try await Task.sleep(for: .seconds(4))
        print(stage, getpid())
        fflush(stdout)
        try await Task.sleep(for: .seconds(2))
    }
}
