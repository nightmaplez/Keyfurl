import KeyfurlCore
import SwiftUI

struct CreateMenu: View {
    let editor: SettingsState
    var parent: UUID?
    var global = false
    var compact = true

    var body: some View {
        Menu {
            ForEach([EntryKind.application, .website, .file, .workspace], id: \.self) { kind in
                Button { editor.create(kind, parent: parent, global: global) } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
            if !global {
                Divider()
                Button { editor.create(.group, parent: parent) } label: { Label(tr("新建分组"), systemImage: "folder.badge.plus") }
            }
            let sources = editor.config.profiles.filter {
                $0.id != editor.config.activeProfileID && !(global ? $0.hotkeys : $0.menu).isEmpty
            }
            if !sources.isEmpty {
                Divider()
                Menu(tr("从其他场景复制")) {
                    ForEach(sources) { profile in
                        Menu(profile.name) {
                            ForEach(copyOptions(global ? profile.hotkeys : profile.menu), id: \.entry.id) { option in
                                Button { editor.copy(option.entry, parent: parent) } label: {
                                    Label(option.title, systemImage: option.entry.kind.symbol)
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            if compact {
                Image(symbol: "plus", weight: .medium).frame(width: 24, height: 24)
            } else { Label(tr("添加项目"), systemImage: "plus") }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(global ? tr("添加单快捷键") : tr("添加菜单项目"))
        .accessibilityLabel(global ? tr("添加单快捷键") : tr("添加菜单项目"))
    }

    func copyOptions(_ entries: [Entry], path: String = "") -> [(entry: Entry, title: String)] {
        var options: [(Entry, String)] = []
        for entry in entries {
            let keys = [entry.key.map(KeyMap.label(for:)), entry.shortcut?.symbols.joined()]
                .compactMap { $0 }.joined(separator: " · ")
            // 先限制每段显示名，再传给子项。按标量截断也能限制超长的组合字符。
            let prefix = entry.name.unicodeScalars.prefix(24)
            let name = prefix.endIndex == entry.name.endIndex ? entry.name : String(prefix) + "…"
            let title = path + "\(name) · \(keys)"
            options.append((entry, title))
            if !entry.children.isEmpty { options += copyOptions(entry.children, path: title + " › ") }
        }
        return options
    }
}

private struct TreeRow: Identifiable {
    var item: Entry
    var depth: Int
    var id: UUID { item.id }
}

extension Entry {
    func matchesSidebarSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let keys = (key ?? "") + (shortcut?.symbols.joined() ?? "")
        return ([name, value, keys] + targets.map(\.value)).contains { $0.localizedStandardContains(query) }
    }
}

struct Sidebar: View {
    @Bindable var editor: SettingsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lookupIssue: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: Brand.logo).resizable().frame(width: 36, height: 36)
                Text("Keyfurl").font(.system(size: 19, weight: .semibold))
                Spacer()
                IconButton(symbol: editor.model.paused ? "play.circle.fill" : "pause.circle",
                           title: editor.model.paused ? tr("恢复快捷键") : tr("暂停快捷键")) { editor.model.togglePause() }
                    .foregroundStyle(editor.model.paused ? Color.orange : Color.primary.opacity(0.64))
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
            searchBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if let shortcut = editor.bindingFilter {
                            section(global: !shortcut.modifiers.isEmpty)
                        } else {
                            section(global: false)
                            section(global: true)
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .modifier(SidebarDrag(editor: editor, proxy: proxy))
                .onChange(of: editor.sidebarReveal, initial: true) { _, request in
                    if let request { proxy.scrollTo(request.id, anchor: .center) }
                }
            }
            Divider().padding(.horizontal, 16)
            HStack {
                Button { editor.navigate(to: .general) } label: {
                    HStack(spacing: 8) {
                        Image(symbol: "gearshape").foregroundStyle(Color.primary.opacity(0.72))
                        Text(tr("通用设置"))
                    }
                        .padding(.horizontal, 8).frame(height: 32)
                        .background(Color.primary.opacity(editor.page == .general ? 0.08 : 0),
                                    in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
                Spacer()
                if editor.model.paused {
                    Text(tr("已暂停")).foregroundStyle(.orange).font(.caption)
                } else if editor.model.quiet {
                    Label(tr("免打扰"), systemImage: "moon.fill").font(.caption).foregroundStyle(.secondary)
                } else if !editor.model.permissions.trusted {
                    Button(tr("辅助功能未授权")) { editor.navigate(to: .general) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var searchBar: some View {
        KeyRecorder(model: editor.model, onRecord: editor.filterByBinding, onIssue: { lookupIssue = $0 }) { pressed, start in
            HStack(spacing: 8) {
                if let pressed {
                    Image(symbol: "keyboard").foregroundStyle(Color.accentColor)
                    if pressed.isEmpty { Text(tr("请按单键或组合键")) }
                    else { Keycaps(symbols: pressed, height: 20) }
                    Spacer()
                    Text(tr("Esc 取消")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Image(symbol: "magnifyingglass").foregroundStyle(Color.primary.opacity(0.60))
                    if let shortcut = editor.bindingFilter {
                        Keycaps(symbols: shortcut.symbols, height: 20)
                        Spacer(minLength: 0)
                    } else {
                        TextField(tr("搜索名称、目标或按键"), text: $editor.search)
                            .textFieldStyle(.plain).font(.system(size: 13))
                    }
                    if editor.isFiltering {
                        Button { editor.filterByBinding(nil) } label: {
                            Image(symbol: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).help(tr("清除筛选")).accessibilityLabel(tr("清除筛选"))
                    }
                    IconButton(symbol: "keyboard", title: tr("按键查找"), action: start)
                }
            }
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 32)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
        .padding(.horizontal, 16)
        if let lookupIssue {
            HStack {
                Label(lookupIssue, systemImage: "exclamationmark.circle").font(.caption)
                IconButton(symbol: "xmark", title: tr("关闭提示")) { self.lookupIssue = nil }
            }.padding(.horizontal, 16).padding(.top, 4)
        }
    }

    @ViewBuilder
    private func section(global: Bool) -> some View {
        let canMove = editor.canMoveEntries
        HStack(spacing: 8) {
            Text(global ? tr("直达快捷键") : tr("引导键菜单")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .help(global ? tr("拖入目标创建直达草稿，拖动已有快捷键调整顺序") : tr("拖入目标创建根层草稿，拖动菜单项可移回最外层"))
            if !global {
                Button { editor.navigate(to: .leader) } label: {
                    Keycaps(symbols: editor.config.leader.symbols, height: 19)
                }
                .buttonStyle(.plain)
                .foregroundStyle(editor.page == .leader ? Color.accentColor : Color.secondary)
                .help(tr("编辑引导键"))
            }
            Spacer()
            CreateMenu(editor: editor, global: global)
        }
        .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background { if !global && canMove { SidebarFrame(item: nil, depth: 0) } }
        .modifier(TargetDrop(editor: editor, destination: global ? .direct : .root))
        .padding(.top, 16)
        if let shortcut = editor.bindingFilter {
            let matches = BindingLookup.matches(for: shortcut, in: editor.config)
            if matches.isEmpty { emptySection(global: global) }
            ForEach(matches) { match in
                let keys = match.groups.compactMap(\.key).map(KeyMap.label(for:)).joined(separator: " → ")
                SidebarRow(editor: editor, item: match.entry, path: keys.isEmpty ? "" : "\(keys) · \(match.path)",
                           parentDisabled: match.groups.contains { !$0.enabled })
                    .id(match.id)
            }
        } else {
            let rows = rows(in: global ? editor.config.hotkeys : editor.config.menu)
            if rows.isEmpty { emptySection(global: global) }
            ForEach(rows) { row in
                SidebarRow(editor: editor, item: row.item, depth: row.depth,
                           open: editor.isFiltering || editor.expanded.contains(row.id)) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        if editor.expanded.contains(row.id) { editor.expanded.remove(row.id) }
                        else { editor.expanded.insert(row.id) }
                    }
                }
                .background { if canMove { SidebarFrame(item: row.item, depth: row.depth) } }
                .id(row.id)
            }
        }
    }

    private func emptySection(global: Bool) -> some View {
        Text(editor.isFiltering ? tr("没有匹配的项目") : tr("点按 ＋ 添加项目"))
            .font(.system(size: 12)).foregroundStyle(.tertiary).frame(maxWidth: .infinity).frame(height: 40)
            .modifier(TargetDrop(editor: editor, destination: global ? .direct : .root))
    }

    private func rows(in entries: [Entry], depth: Int = 0) -> [TreeRow] {
        var output: [TreeRow] = []
        let query = editor.searchQuery
        for entry in entries {
            let reveal = !query.isEmpty || editor.expanded.contains(entry.id)
            let children = reveal ? rows(in: entry.children, depth: depth + 1) : []
            if !children.isEmpty || entry.matchesSidebarSearch(query) {
                output.append(.init(item: entry, depth: depth))
                output.append(contentsOf: children)
            }
        }
        return output
    }
}

private struct SidebarRow: View {
    let editor: SettingsState
    let item: Entry
    var depth = 0
    var open = false
    var path = ""
    var parentDisabled = false
    var toggle: (() -> Void)?
    @State private var hover = false
    private var selected: Bool { editor.page == .entry && editor.draft.id == item.id }

    var body: some View {
        HStack(spacing: 8) {
            if item.kind == .group, let toggle {
                Button(action: toggle) {
                    Image(symbol: open ? "chevron.down" : "chevron.right", size: 10, weight: .bold)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: 12, height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(open ? tr("折叠") : tr("展开"))
            } else if toggle != nil { Color.clear.frame(width: 12) }
            Button {
                if editor.draft.id != item.id || editor.page != .entry { editor.navigate(to: .entry, item: item) }
                else if item.kind == .group { toggle?() }
            } label: {
                HStack(spacing: 8) {
                    EntryIcon(entry: item, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.system(size: 13, weight: selected ? .semibold : .regular))
                        if !path.isEmpty { Text(path).font(.caption).foregroundStyle(.secondary) }
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !item.enabled || parentDisabled { Image(symbol: "pause.fill", size: 10) }
                    if item.scope.mode != .global {
                        Image(symbol: "app.badge", size: 10).help(tr("已限定生效应用"))
                    }
                    Group {
                        if let shortcut = item.shortcut { Keycaps(symbols: shortcut.symbols, height: 20) }
                        if let key = item.key { Keycaps(symbols: [KeyMap.label(for: key)], height: 20) }
                    }
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .opacity(item.enabled && !parentDisabled ? 1 : 0.5)
        .padding(.leading, 8 + CGFloat(min(depth, 4)) * 16).padding(.trailing, 8)
        .frame(height: SidebarDrop.rowHeight)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hover ? 0.055 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            if item.kind == .group {
                Menu(tr("添加到分组")) {
                    ForEach(EntryKind.allCases, id: \.self) { kind in
                        Button(kind.title) { editor.create(kind, parent: item.id) }
                    }
                }
            } else {
                Button(tr("立即测试")) { editor.test(item) }
                    .disabled(editor.testTarget(for: item) == nil)
            }
            Button(tr("复制为新草稿")) { editor.copy(item) }
            Button(item.enabled ? tr("停用") : tr("启用")) { editor.toggle(item) }
            Divider()
            Button(tr("删除"), role: .destructive) { editor.remove(item) }
        }
        .modifier(TargetDrop(editor: editor, destination: item.kind == .group ? .group(item.id)
                                                            : item.isDirectAction ? .direct : .root))
        .help(helpText)
    }

    private var helpText: String {
        let name = path.isEmpty ? item.name : "\(path) › \(item.name)"
        if !item.enabled { return tr("\(name) · 已停用") }
        return parentDisabled ? tr("\(name) · 所在分组已停用") : name
    }
}

private struct SidebarFrame: View {
    let item: Entry?
    let depth: Int

    var body: some View {
        GeometryReader { geometry in
            Color.clear.preference(key: SidebarFrames.self, value: [
                SidebarDrop(item: item, depth: depth, frame: geometry.frame(in: .named("sidebarList")))
            ])
        }
    }
}

private struct SidebarFrames: PreferenceKey {
    static let defaultValue = [SidebarDrop]()
    static func reduce(value: inout [SidebarDrop], nextValue: () -> [SidebarDrop]) {
        value.append(contentsOf: nextValue())
    }
}

struct SidebarDrop: Equatable {
    static let rowHeight: CGFloat = 38
    static var highlight: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.accentColor.opacity(0.12))
            .strokeBorder(Color.accentColor, lineWidth: 1.5)
    }
    let item: Entry?
    let depth: Int
    let frame: CGRect

    static func destination(over item: Entry?, y: CGFloat) -> EntryPlacement {
        guard let item else { return .root }
        if item.kind == .group, y >= 9, y <= rowHeight - 9 { return .inside(item.id) }
        return y < rowHeight / 2 ? .before(item.id) : .after(item.id)
    }
}

// 整个滚动区共用一次拖动，来源行滚出懒加载列表后仍能完成移组。
private struct SidebarDrag: ViewModifier {
    private struct Session {
        let ticket: UUID
        let name: String
        var point: CGPoint
    }

    let editor: SettingsState
    let proxy: ScrollViewProxy
    @State private var targets = [SidebarDrop]()
    @State private var viewport: CGSize = .zero
    @State private var drag: Session?
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "sidebarList")
            .onPreferenceChange(SidebarFrames.self) { targets = $0 }
            .highPriorityGesture(gesture, including: editor.canMoveEntries ? .all : .subviews)
            .onChange(of: dragging) { _, active in
                if !active { drag = nil; editor.cancelDrag() }
            }
            .overlay {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.size, initial: true) { _, size in viewport = size }
                    if let drag {
                        if let (target, placement) = destination(at: drag.point) {
                            indicator(for: placement)
                                .padding(.leading, CGFloat(min(target.depth, 4)) * 16)
                                .frame(width: target.frame.width, height: target.frame.height)
                                .position(x: target.frame.midX, y: target.frame.midY)
                        }
                        Text(drag.name).lineLimit(1).font(.callout)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .shadow(radius: 3, y: 1)
                            .frame(width: 140)
                            .position(x: min(geometry.size.width - 70, max(70, drag.point.x + 45)), y: drag.point.y - 28)
                            .task(id: direction(at: drag.point, in: geometry.size)) {
                                await scroll(direction(at: drag.point, in: geometry.size), height: geometry.size.height)
                            }
                    }
                }
                .allowsHitTesting(false)
                .clipped()
            }
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("sidebarList"))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                if drag == nil, let item = targets.first(where: { $0.frame.contains(value.startLocation) })?.item,
                   let ticket = editor.beginDrag(item) {
                    drag = Session(ticket: ticket, name: item.name, point: value.location)
                }
                drag?.point = value.location
            }
            .onEnded { value in
                defer { drag = nil; editor.cancelDrag() }
                guard let drag, let (_, placement) = destination(at: value.location) else { return }
                _ = editor.finishDrag(drag.ticket, to: placement)
            }
    }

    private func destination(at point: CGPoint) -> (SidebarDrop, EntryPlacement)? {
        guard CGRect(origin: .zero, size: viewport).contains(point),
              let target = targets.first(where: { $0.frame.insetBy(dx: 0, dy: -1).contains(point) }),
              editor.acceptsDrag(over: target.item) else { return nil }
        return (target, SidebarDrop.destination(over: target.item, y: point.y - target.frame.minY))
    }

    private func direction(at point: CGPoint, in size: CGSize) -> Int {
        guard CGRect(origin: .zero, size: size).contains(point) else { return 0 }
        return point.y < 18 ? -1 : (point.y > size.height - 18 ? 1 : 0)
    }

    private func scroll(_ direction: Int, height: CGFloat) async {
        guard direction != 0 else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            let visible = targets.filter { $0.frame.maxY > 0 && $0.frame.minY < height }
            guard let edge = direction < 0 ? visible.first : visible.last, let item = edge.item else { return }
            proxy.scrollTo(item.id, anchor: UnitPoint(x: 0.5, y: direction < 0 ? 0.12 : 0.88))
        }
    }

    @ViewBuilder private func indicator(for placement: EntryPlacement) -> some View {
        switch placement {
        case .inside, .root:
            SidebarDrop.highlight
        case .before:
            insertionLine.frame(maxHeight: .infinity, alignment: .top)
        case .after:
            insertionLine.frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var insertionLine: some View {
        HStack(spacing: 0) {
            Circle().frame(width: 6, height: 6)
            Capsule().frame(height: 2)
        }
        .foregroundStyle(Color.accentColor)
    }
}
