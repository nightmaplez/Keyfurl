import KeyfurlCore
import SwiftUI

/// 手输回退拒绝粘贴、服务导入和文本拖入。
private final class ManualQueryEditor: NSTextView {
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
    override func readSelection(from pboard: NSPasteboard) -> Bool { false }
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
    override func paste(_ sender: Any?) {}
    override func pasteAsPlainText(_ sender: Any?) {}
    override func pasteAsRichText(_ sender: Any?) {}
}

@MainActor @Observable
final class QueryField: NSObject, NSTextFieldDelegate {
    @ObservationIgnored let field = NSTextField()
    let finish: (String?) -> Void
    let isSelectionFallback: Bool
    private(set) var empty = true

    init(isSelectionFallback: Bool, finish: @escaping (String?) -> Void) {
        self.isSelectionFallback = isSelectionFallback
        self.finish = finish
        super.init()
        field.placeholderString = isSelectionFallback ? tr("未选中文字，请输入关键词") : tr("输入查询内容")
        field.setAccessibilityLabel(tr("查询内容"))
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.font = .systemFont(ofSize: 17)
        field.delegate = self
        if !isSelectionFallback {
            field.target = self
            field.action = #selector(submit)
        }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func controlTextDidChange(_ obj: Notification) {
        empty = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) { submit(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { finish(nil); return true }
        return false
    }

    @objc func submit() {
        let value = field.currentEditor()?.string ?? field.stringValue
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { finish(value) }
    }
}

private struct QueryTextField: NSViewRepresentable {
    let input: QueryField
    func makeNSView(context: Context) -> NSTextField { input.field }
    func updateNSView(_ view: NSTextField, context: Context) {}
}

/// 只有文字输入浮窗可以临时成为 key。非激活面板由 AppKit 归还前一个应用的键盘焦点。
private final class InputPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var manualEditor: ManualQueryEditor?
    var cancel: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { cancel() }
}

@MainActor
final class QueryInputController: NSObject, NSWindowDelegate {
    private var panel: InputPanel?
    private var completion: CheckedContinuation<String?, Never>?
    private var previous: NSRunningApplication?
    private weak var previousKey: NSWindow?
    private var clicks: [Any] = []
    var didFinish: () -> Void = {}
    var isOpen: Bool { panel != nil }

    func request(title: String, host: String, sources: Set<QuerySource>,
                 isSelectionFallback: Bool = false) async -> String? {
        finish(nil)
        return await withCheckedContinuation { continuation in
            completion = continuation
            previous = NSWorkspace.shared.frontmostApplication
            previousKey = NSApp.keyWindow
            let window = InputPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: true)
            panel = window
            window.delegate = self
            if isSelectionFallback { window.manualEditor = ManualQueryEditor.fieldEditor() }
            window.cancel = { [weak self] in self?.finish(nil) }
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            window.isFloatingPanel = true
            window.isReleasedWhenClosed = false
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.becomesKeyOnlyIfNeeded = false
            window.animationBehavior = .none
            window.isExcludedFromWindowsMenu = true
            let input = QueryField(isSelectionFallback: isSelectionFallback) { [weak self, weak window] text in
                guard let self, let window, self.panel === window else { return }
                self.finish(text)
            }
            let content = NSHostingView(rootView: QueryInputView(title: title, host: host, sources: sources, input: input))
            let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 800, height: 600)
            let height = content.fittingSize.height
            window.setFrame(NSRect(x: frame.midX - 208, y: frame.midY + 40 - height / 2, width: 416, height: height).integral,
                            display: true)
            window.contentView = content
            content.layoutSubtreeIfNeeded()
            window.initialFirstResponder = input.field
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(input.field)
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                self?.finish(nil, restore: false)
            }) { clicks.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                if event.window !== self?.panel { self?.finish(nil, restore: false) }
                return event
            }) { clicks.append(local) }
        }
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        (sender as? InputPanel)?.manualEditor
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, panel === window else { return }
        finish(nil, restore: false)
    }

    func finish(_ value: String?, restore: Bool = true) {
        guard let window = panel else { return }
        panel = nil
        clicks.forEach(NSEvent.removeMonitor)
        clicks.removeAll()
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        WindowMemory.releaseAfterClosing()
        // 用户主动切到第三个应用时不抢回焦点。
        if restore, NSApp.isActive, let previous, !previous.isTerminated {
            if previous == .current { previousKey?.makeKey() }
            else {
                NSApp.yieldActivation(to: previous)
                previous.activate(options: [])
            }
        }
        previous = nil
        previousKey = nil
        let continuation = completion
        completion = nil
        continuation?.resume(returning: value)
        didFinish()
    }
}

struct QueryInputView: View {
    let title: String
    let host: String
    let sources: Set<QuerySource>
    let input: QueryField
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var mixedHint: String? {
        guard !input.isSelectionFallback, sources.contains(.input), sources.count > 1 else { return nil }
        let names = QuerySource.allCases.filter { $0 != .input && sources.contains($0) }
            .map { $0 == .clipboard ? tr("剪贴板内容") : $0.title }.joined(separator: tr("和"))
        return tr("按回车会将\(names)一并发送到")
    }

    var body: some View {
        let hint = mixedHint
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(symbol: "globe")
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if !input.isSelectionFallback && hint == nil {
                    Text(host).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button { input.finish(nil) } label: { Keycaps(symbols: ["Esc"], height: 18) }
                    .buttonStyle(.plain).help(tr("取消输入"))
            }
            HStack(spacing: 12) {
                QueryTextField(input: input).frame(maxWidth: .infinity)
                if input.isSelectionFallback {
                    Keycaps(symbols: ["↩"], height: 26).accessibilityHidden(true)
                } else {
                    Button(action: input.submit) { Keycaps(symbols: ["↩"], height: 26) }
                        .buttonStyle(.plain).disabled(input.empty).help(tr("打开网站"))
                }
            }.frame(height: 32)
            if input.isSelectionFallback {
                Text(tr("按回车发送到 \(host)"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let hint {
                HStack(spacing: 4) {
                    Text(hint).layoutPriority(1)
                    Text(host).truncationMode(.middle).help(host)
                }
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16).frame(width: 416)
        .background { OverlayMaterial() }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.16), lineWidth: 0.8))
        .scaleEffect(visible || reduceMotion ? 1 : 0.97)
        .opacity(visible ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.17, bounce: 0.10)) { visible = true }
        }
    }
}
