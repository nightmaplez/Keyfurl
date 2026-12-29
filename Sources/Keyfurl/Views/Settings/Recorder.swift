import AppKit
import KeyfurlCore
import SwiftUI

struct Recorder: View {
    @Bindable var editor: SettingsState
    var groupShortcut = false
    private var combination: Bool { editor.page == .leader || editor.global || groupShortcut }
    private var symbols: [String] {
        if editor.page == .leader { return editor.leader.symbols }
        if combination { return editor.draft.shortcut?.symbols ?? [] }
        if let key = editor.draft.key { return [KeyMap.label(for: key)] }
        return []
    }

    var body: some View {
        HStack(spacing: 8) {
            KeyRecorder(model: editor.model, onRecord: receive, onIssue: { editor.recordingIssue = $0 }, content: button)
            if editor.page == .entry, editor.draft.kind == .group, !symbols.isEmpty {
                IconButton(symbol: "xmark.circle", title: groupShortcut ? tr("清除直达快捷键") : tr("清除菜单单键")) {
                    if groupShortcut { editor.draft.shortcut = nil }
                    else { editor.draft.key = nil }
                    editor.recordingIssue = nil
                }.disabled(editor.model.recording)
            }
        }
    }

    private func button(pressed: [String]?, start: @escaping () -> Void) -> some View {
        Button(action: start) {
            HStack(spacing: 8) {
                if let pressed {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                    if pressed.isEmpty {
                        Text(combination ? tr("请按组合键…") : tr("请按单键…")).foregroundStyle(Color.accentColor)
                    } else { Keycaps(symbols: pressed, height: 26) }
                } else {
                    if symbols.isEmpty { Text(tr("录制按键")).foregroundStyle(Color.accentColor) }
                    else { Keycaps(symbols: symbols, height: 26) }
                    Image(symbol: "record.circle", size: 14).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).frame(height: 40)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(pressed != nil ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: pressed != nil ? 1.5 : 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pressed != nil ? tr("按 Esc 取消录制") : tr("点击录制新按键"))
    }

    private func receive(_ shortcut: Shortcut) {
        if combination {
            if editor.page == .leader { editor.leader = shortcut }
            else { editor.draft.shortcut = shortcut }
        } else if !shortcut.modifiers.isEmpty {
            editor.recordingIssue = tr("这里只需要一个按键，请松开修饰键后重新录制。")
        } else { editor.draft.key = shortcut.key }
    }
}

/// 只在本地接收一次按键。编辑器与侧栏各自处理录制结果和提示。
struct KeyRecorder<Content: View>: View {
    let model: AppModel
    let onRecord: (Shortcut) -> Void
    let onIssue: (String?) -> Void
    let content: ([String]?, @escaping () -> Void) -> Content
    @State private var monitor: Any?
    @State private var pressed: [String] = []
    @State private var captured: (code: UInt16, shortcut: Shortcut?)?

    var body: some View {
        let workspace = NSWorkspace.shared.notificationCenter
        content(monitor == nil ? nil : captured?.shortcut?.symbols ?? pressed, start)
            .onDisappear { stop() }
            .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in stop() }
            .onReceive(workspace.publisher(for: NSWorkspace.didWakeNotification)) { _ in stop() }
            .onReceive(workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in stop() }
            .onReceive(workspace.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification)) { _ in stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                if monitor != nil {
                    onIssue(tr("录制已中断。如果系统接管了组合键，请更换后重试。"))
                    stop()
                }
            }
    }

    private func start() {
        guard !model.recording else { return }
        onIssue(nil)
        model.setRecording(true)
        let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            switch event.type {
            case .flagsChanged:
                pressed = Array(Shortcut(key: "", flags: event.modifierFlags).symbols.dropLast())
                return event
            case .keyDown:
                guard !event.isARepeat else { return nil }
                if event.keyCode == 53 { stop(); return nil }
                // 上一次的抬起可能丢失，即使主键相同也以这次按下的修饰键为准。
                let shortcut = KeyMap.key(for: event.keyCode).map { Shortcut(key: $0, flags: event.modifierFlags) }
                captured = (event.keyCode, shortcut)
                return nil
            case .keyUp:
                // 等主键抬起后再恢复注册，避免长按时重复输入或触发刚查找的动作。
                guard let captured, captured.code == event.keyCode else { return event }
                if let shortcut = captured.shortcut { onRecord(shortcut) }
                else { onIssue(tr("这个键用于菜单导航或暂不可用，请换一个键。")) }
                stop()
                return nil
            default:
                stop()
                return event
            }
        }
        if monitor == nil {
            model.setRecording(false)
            onIssue(tr("无法开始录制，请重试。"))
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        captured = nil
        pressed = []
        model.setRecording(false)
    }
}
