import SwiftUI
import KeyfurlCore

@MainActor @Observable
final class HUDState {
    var router = LeaderRouter(menu: [])
    var palette: ConflictPaletteRouter?
    var profileBadge: String?
    var items: [Entry] { palette?.items ?? router.items }
    var selectedID: UUID? { palette?.selectedID ?? (ready || router.isChoosingProfile ? router.selectedID : nil) }
    var leader = Config.empty.leader
    var capture: KeyCaptureStatus?
    var ready: Bool { capture == .active || router.search != nil }
    var visible = false
    var feedback = false
    var shake = 0
    var handle: (String) -> Void = { _ in }
    var chooseItem: (Entry.ID) -> Void = { _ in }
    var chooseResult: (Entry.ID) -> Void = { _ in }
    var chooseProfile: (LauncherProfile.ID) -> Void = { _ in }
}

private struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 3 * sin(animatableData * .pi * 4), y: 0))
    }
}

struct HUDView: View {
    let state: HUDState
    var searchField: LeaderSearchField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let items = state.router.search == nil ? state.items : []
        let selectedID = state.selectedID
        let choosingProfile = state.router.isChoosingProfile
        let boundKeys = Set(items.compactMap(\.key))
        let selectionSymbol = boundKeys.contains("return") ? "checkmark" : "return"
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let searchField {
                    Image(symbol: "magnifyingglass", size: 16).foregroundStyle(.secondary)
                    searchField.frame(maxWidth: .infinity)
                } else if state.palette != nil {
                    Image(symbol: "square.stack", size: 16)
                    Text(tr("选择项目")).font(.system(size: 15, weight: .semibold)).fixedSize()
                } else if choosingProfile {
                    Image(symbol: "square.stack.3d.up", size: 16)
                    Text(tr("切换场景")).font(.system(size: 15, weight: .semibold)).fixedSize()
                } else if state.router.path.isEmpty {
                    Image(nsImage: Brand.logo).resizable().frame(width: 28, height: 28)
                    Text("Keyfurl").font(.system(size: 15, weight: .semibold))
                } else {
                    IconButton(symbol: "chevron.left", title: tr("返回上一级")) { state.handle("backspace") }
                    Text((["Keyfurl"] + state.router.path.map(\.name)).joined(separator: "  ›  "))
                        .lineLimit(1).truncationMode(.head).font(.system(size: 14, weight: .semibold))
                }
                if let name = state.profileBadge, !choosingProfile { profileBadge(name) }
                if searchField == nil {
                    Spacer(minLength: 4)
                    if state.palette == nil && !choosingProfile {
                        let hint = state.ready && !boundKeys.contains("/") ? tr("搜索菜单动作（/）") : tr("搜索菜单动作")
                        IconButton(symbol: "magnifyingglass", title: hint) { state.handle("search") }
                    }
                    Keycaps(symbols: state.leader.symbols).foregroundStyle(.secondary).layoutPriority(1)
                }
            }
            .padding(.horizontal, 16).frame(height: 52)
            Divider().padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if choosingProfile {
                            ForEach(state.router.profiles) { profile in profileRow(profile) }
                        } else if let search = state.router.search {
                            if search.results.isEmpty {
                                Text(tr("没有匹配的动作")).foregroundStyle(.secondary).frame(height: 48)
                            }
                            ForEach(search.results) { match in
                                HUDRow(entry: match.entry, key: match.keySequence, path: match.path,
                                       selectionSymbol: match.id == selectedID ? "return" : nil) {
                                    state.chooseResult(match.id)
                                }
                            }
                        } else if items.isEmpty {
                            Text(tr("这个分组还没有可用的项目")).foregroundStyle(.secondary).frame(height: 48)
                        }
                        ForEach(items) { item in
                            let number = state.palette?.key(for: item.id)
                            let symbol = item.id == selectedID ? selectionSymbol : nil
                            let detail = state.palette == nil ? nil : item.paletteDetail
                            HUDRow(entry: item, key: number ?? item.key, paletteDetail: detail, selectionSymbol: symbol) {
                                if let number { state.handle(number) }
                                else { state.chooseItem(item.id) }
                            }
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(state.router.path.last?.id)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.985).combined(with: .opacity))
                .padding(.vertical, 8)
                .onChange(of: selectedID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .id(choosingProfile)
            Divider().padding(.horizontal, 16)
            HStack(spacing: 8) {
                if let palette = state.palette, palette.pageCount > 1 {
                    HStack(spacing: 0) {
                        IconButton(symbol: "chevron.left", title: tr("上一页")) { state.handle("left") }
                        Text("\(palette.page + 1)/\(palette.pageCount)").font(.caption.monospacedDigit())
                        IconButton(symbol: "chevron.right", title: tr("下一页")) { state.handle("right") }
                    }
                }
                if state.feedback {
                    Label(tr("这个键还没有绑定"), systemImage: "keyboard").foregroundStyle(.orange)
                } else if searchField != nil {
                    Text(tr("↑ ↓ 选择，回车执行"))
                } else if state.capture == .accessibilityRequired {
                    Text(tr("辅助功能未授权，请点击选择")).lineLimit(1)
                } else if state.capture == .secureInput {
                    Text(tr("安全输入已开启，请点击选择")).lineLimit(1)
                } else if state.capture == .tapUnavailable {
                    Text(tr("键盘监听失败，请重新展开菜单")).lineLimit(1)
                } else if choosingProfile {
                    Text(tr("↑ ↓ 选择，回车切换"))
                } else if state.palette != nil {
                    Text(tr("按数字选择，或用 ↑ ↓ 和回车")).lineLimit(1)
                } else {
                    if !state.router.path.isEmpty {
                        Button { state.handle("backspace") } label: {
                            HStack { Keycaps(symbols: ["⌫"], height: 18); Text(tr("返回")) }
                        }.buttonStyle(.plain)
                    }
                    if !items.isEmpty {
                        Text(boundKeys.isDisjoint(with: ["up", "down", "return"])
                             ? tr("按对应键选择，或用 ↑ ↓ 和回车") : tr("按对应键选择")).lineLimit(1)
                    }
                    if state.router.canChooseProfile {
                        Keycaps(symbols: ["Tab"], height: 18)
                        Text(tr("切换场景"))
                    }
                }
                Spacer()
                Button { state.handle("escape") } label: {
                    HStack {
                        if state.ready { Keycaps(symbols: ["Esc"], height: 18) }
                        Text(choosingProfile ? tr("取消") : tr("收起"))
                    }
                }.buttonStyle(.plain)
            }
            .foregroundStyle(.secondary).font(.system(size: 12))
            .padding(.horizontal, 20).frame(height: 44)
        }
        .background { OverlayMaterial() }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(state.feedback ? Color.orange.opacity(0.55) : Color.primary.opacity(0.16), lineWidth: 0.8)
        }
        .modifier(Shake(animatableData: reduceMotion ? 0 : CGFloat(state.shake)))
        .scaleEffect(state.visible || reduceMotion ? 1 : 0.965)
        .opacity(state.visible ? 1 : 0)
        .padding(4)
    }

    @ViewBuilder private func profileBadge(_ name: String) -> some View {
        let canChoose = state.router.canChooseProfile
        let badge = HStack(spacing: 4) {
            Text(name).lineLimit(1).truncationMode(.middle)
            if canChoose { Image(symbol: "chevron.down", size: 9, weight: .semibold) }
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 20)
        .background(.primary.opacity(0.06), in: Capsule())
        .frame(maxWidth: 104, alignment: .leading)
        if canChoose {
            Button { state.handle("tab") } label: { badge }
                .buttonStyle(.plain).help(tr("切换场景（当前为\(name)）"))
                .accessibilityLabel(tr("切换场景，当前为\(name)"))
        } else {
            badge.help(name)
        }
    }

    private func profileRow(_ profile: LauncherProfile) -> some View {
        let selected = profile.id == state.selectedID
        return HUDRowButton(selected: selected, action: { state.chooseProfile(profile.id) }) {
            HStack(spacing: 12) {
                Text(profile.name).font(.system(size: 14, weight: .medium))
                    .lineLimit(1).truncationMode(.middle).help(profile.name)
                Spacer(minLength: 0)
                if profile.id == state.router.activeProfileID {
                    Label(tr("当前"), systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
                if selected && state.ready { Image(symbol: "return", size: 11).foregroundStyle(.secondary) }
            }
        }
        .id(profile.id)
    }
}

private struct HUDRow: View {
    let entry: Entry
    let key: String?
    var path: String? = nil
    var paletteDetail: String? = nil
    let selectionSymbol: String?
    let action: () -> Void

    var body: some View {
        HUDRowButton(selected: selectionSymbol != nil, action: action) {
            HStack(spacing: 12) {
                EntryIcon(entry: entry, size: 28, loadWebsite: path == nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if let path, !path.isEmpty {
                        Text(path).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head).help(path)
                    } else if let paletteDetail {
                        Text(paletteDetail).font(.system(size: 11).width(.condensed)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .accessibilityLabel(paletteDetail).help(paletteDetail)
                    }
                }
                Spacer(minLength: 0)
                if entry.kind == .group {
                    Image(symbol: "chevron.right", size: 11, weight: .semibold).foregroundStyle(.tertiary)
                }
                if let selectionSymbol { Image(symbol: selectionSymbol, size: 11).foregroundStyle(.secondary) }
                if let key, path != nil {
                    Text(key).font(.system(size: 11, weight: .medium, design: .monospaced))
                        .multilineTextAlignment(.trailing).lineLimit(2).minimumScaleFactor(0.75)
                        .frame(maxWidth: 180, alignment: .trailing).fixedSize().help(key)
                } else if let key {
                    Keycaps(symbols: [KeyMap.label(for: key)], height: 26)
                }
            }
        }
    }
}

private struct HUDRowButton<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    let content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 12).frame(height: 48)
                .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovered ? 0.07 : 0),
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
