import SwiftUI
import KeyfurlCore

/// HUD 本身不接收文字，只有这个非激活面板临时取得键盘焦点。
final class LeaderSearchPanel: OverlayPanel, NSTextFieldDelegate {
    override var canBecomeKey: Bool { true }
    private let state: HUDState
    private let field = NSTextField()

    init(state: HUDState) {
        self.state = state
        super.init()
        becomesKeyOnlyIfNeeded = false
        field.placeholderString = tr("搜索动作名称或分组路径")
        field.setAccessibilityLabel(tr("搜索菜单动作"))
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 16)
        field.delegate = self
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func present() {
        let content = OverlayHost(rootView: HUDView(state: state, searchField: LeaderSearchField(field: field)))
        content.sizingOptions = []
        contentView = content
        content.layoutSubtreeIfNeeded()
        initialFirstResponder = field
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    override func resignKey() {
        super.resignKey()
        state.handle("escape")
    }

    override func cancelOperation(_ sender: Any?) { state.handle("escape") }

    func controlTextDidChange(_ obj: Notification) {
        state.router.filter(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): state.handle("up")
        case #selector(NSResponder.moveDown(_:)): state.handle("down")
        case #selector(NSResponder.insertNewline(_:)): state.handle("return")
        case #selector(NSResponder.cancelOperation(_:)): state.handle("escape")
        default: return false
        }
        return true
    }
}

struct LeaderSearchField: NSViewRepresentable {
    let field: NSTextField
    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ view: NSTextField, context: Context) {}
}
