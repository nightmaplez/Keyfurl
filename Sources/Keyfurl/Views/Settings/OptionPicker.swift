import AppKit
import SwiftUI

/// 共享原生下拉控件。值始终由有类型的选项映射，不从显示文案反向构造配置。
struct OptionPicker: NSViewRepresentable {
    private let label: String
    private let titles: [String]
    private let selection: Int
    private let select: (Int) -> Int?

    init<Value: Equatable>(_ label: String, selection: Binding<Value>, options: [(String, Value)]) {
        self.label = label
        titles = options.map(\.0)
        self.selection = options.firstIndex(where: { $0.1 == selection.wrappedValue }) ?? -1
        select = { index in
            guard options.indices.contains(index) else { return nil }
            selection.wrappedValue = options[index].1
            return options.firstIndex(where: { $0.1 == selection.wrappedValue })
        }
    }

    final class Coordinator: NSObject {
        var select: ((Int) -> Int?)?
        @objc func choose(_ sender: NSPopUpButton) {
            // 取消切换或保存失败时，原生选中项也要回到实际配置。
            if let index = select?(sender.indexOfSelectedItem), sender.indexOfSelectedItem != index {
                sender.selectItem(at: index)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.cell?.lineBreakMode = .byTruncatingMiddle
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.select = select
        button.setAccessibilityLabel(label)
        if button.itemTitles != titles {
            button.removeAllItems()
            for title in titles {
                button.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
            }
            button.invalidateIntrinsicContentSize()
        }
        if titles.indices.contains(selection) { button.selectItem(at: selection) }
        else { button.select(nil) }
    }
}
