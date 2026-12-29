import AppKit
import KeyfurlCore
import SwiftUI

struct SettingsRoot: View {
    @Bindable var editor: SettingsState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var model: AppModel { editor.model }

    var body: some View {
        @Bindable var updates = editor.updates
        Group {
            if model.needsWelcome {
                Welcome(model: model).background(Color(nsColor: .windowBackgroundColor))
            } else {
                HSplitView {
                    Sidebar(editor: editor)
                        .frame(minWidth: 304, idealWidth: 304, maxWidth: 372, maxHeight: .infinity)
                        .background {
                            if opaque { Color(nsColor: .controlBackgroundColor) }
                            else { Glass(material: .sidebar) }
                        }
                    VStack(spacing: 0) {
                        if let message = editor.notice {
                            notice(message, action: tr("知道了")) { editor.notice = nil }
                        }
                        if model.paused {
                            notice(tr("所有快捷键已暂停"), action: tr("恢复"), handler: model.togglePause)
                        } else if model.quiet {
                            notice(tr("当前应用处于免打扰名单，切出后自动恢复。"), action: tr("管理")) {
                                editor.navigate(to: .general)
                            }
                        } else if !model.registrationIssues.isEmpty {
                            notice(tr("按键可能已被占用  ·  ") + model.registrationIssues.joined(separator: tr("、")),
                                   action: tr("重试"), handler: model.refreshHotkeys)
                        }
                        if editor.page == .general { General(editor: editor) }
                        else {
                            Inspector(editor: editor)
                                .id(editor.page == .entry ? editor.draft.id.uuidString : "leader")
                        }
                    }
                    .frame(minWidth: 452, idealWidth: 656, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                .background(Color(nsColor: .separatorColor))
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: 828, minHeight: 576)
        .onChange(of: editor.dirty) { _, dirty in
            if !dirty { model.cloud.resumeIfDeferred() }
        }
        .sheet(isPresented: $updates.isPresented) {
            UpdateCheckSheet(checker: updates)
        }
        .alert("Keyfurl", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            if let copy = model.conflictCopy {
                Button(tr("另存副本…")) {
                    DispatchQueue.main.async { editor.exportConfig(copy) }
                }
                Button(tr("取消"), role: .cancel) {}
            } else {
                Button(tr("好")) {}
            }
        } message: { Text(model.errorMessage ?? "") }
    }

    private func notice(_ message: String, action: String, handler: @escaping () -> Void) -> some View {
        HStack {
            Image(symbol: "exclamationmark.circle.fill").foregroundStyle(.orange)
            Text(message).lineLimit(2).font(.callout).help(message)
            Spacer()
            Button(action, action: handler).buttonStyle(.link)
        }
        .padding(.vertical, 12).padding(.horizontal, 24)
        .background(Color.orange.opacity(0.08))
    }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?
    private var editor: SettingsState?

    init(model: AppModel) { self.model = model }

    var canCheckForUpdates: Bool {
        window?.attachedSheet == nil && editor?.updates.isPresented != true && !model.recording && model.errorMessage == nil
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        // 复用当前设置窗口，保留正在编辑的项目和未保存的草稿。
        present()
        editor?.updates.isPresented = true
    }

    func addCurrentApplication(_ url: URL) {
        present()
        model.needsWelcome = false
        editor?.addCurrentApplication(url)
    }

    func reveal(_ status: ShortcutStatus) {
        guard status.entry(in: model.config) != nil else { return }
        present()
        // 放弃草稿的确认框会运行嵌套事件循环，返回后复核窗口和动作。
        guard let editor, editor.allowLeaving(), self.editor === editor,
              let item = status.entry(in: model.config) else { return }
        model.needsWelcome = false
        editor.reveal(item)
    }

    @discardableResult
    func present() -> NSWindow {
        model.permissions.refresh()
        let window = self.window ?? makeWindow()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    private func makeWindow() -> NSWindow {
        let editor = SettingsState(model: model)
        let controller = NSHostingController(rootView: SettingsRoot(editor: editor))
        let window = NSWindow(contentViewController: controller)
        window.title = "Keyfurl"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 960, height: 660))
        window.contentMinSize = NSSize(width: 828, height: 576)
        window.center()
        window.setFrameAutosaveName("KeyfurlSettings")
        window.delegate = self
        self.editor = editor
        self.window = window
        // 设置窗口存续期间保留 Dock 和 ⌘Tab 入口，切换应用或最小化时仍可切回。
        NSApp.setActivationPolicy(.regular)
        return window
    }

    func allowLeaving() -> Bool { editor?.allowLeaving() ?? true }
    func windowShouldClose(_ sender: NSWindow) -> Bool { allowLeaving() }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        editor?.updates.isPresented = false
        editor?.cancelDrag()
        model.setRecording(false)
        model.needsWelcome = false
        editor = nil
        model.editor = nil
        model.cloud.resumeIfDeferred()
        window = nil
        // 只有确认关闭才恢复菜单栏模式，取消放弃草稿时不会走到这里。
        NSApp.setActivationPolicy(.accessory)
        WindowMemory.releaseAfterClosing()
    }
}
