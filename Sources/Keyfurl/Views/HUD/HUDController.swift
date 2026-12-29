import SwiftUI
import KeyfurlCore

class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
    }
}

final class OverlayHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HUDController {
    private let engine: HUDKeyCapture
    private var panel: OverlayPanel?
    private var toast: OverlayPanel?
    private var state: HUDState?
    private(set) var sessionGeneration = 0
    private var monitors: [Any] = []
    private var action: ((Entry) -> Void)?
    private var screenFrame = NSRect.zero
    private var feedbackReset: Task<Void, Never>?
    var didDismiss: () -> Void = {}
    var switchProfile: (UUID) -> Void = { _ in }
    var isOpen: Bool { state != nil }

    init(engine: HUDKeyCapture) { self.engine = engine }

    func accessibilityGranted() {
        // 临时 Esc 也算正在监听。只为等待授权的菜单重试，仍由引擎复核权限和安全输入。
        guard let state, state.capture == .accessibilityRequired else { return }
        state.capture = engine.beginCapture(state.handle)
    }

    private var activeFrame: NSRect {
        (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    private var motion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(duration: 0.17, bounce: 0.10)
    }

    func open(_ config: Config, initialPath: [Entry] = [], execute: @escaping (Entry) -> Void) {
        if isOpen && initialPath.isEmpty { dismiss(); return }
        let reuse = !initialPath.isEmpty && state?.palette != nil
        if isOpen && !reuse { dismiss() }
        let state = self.state ?? HUDState()
        state.feedback = false
        state.palette = nil
        state.profileBadge = config.profileBadge
        state.leader = config.leader
        state.router = LeaderRouter(config: config, initialPath: initialPath)
        state.chooseItem = { [weak self, weak state] id in
            guard let self, let state, self.state === state else { return }
            var router = state.router
            let result = router.chooseItem(id)
            self.apply(result, to: state, router: router, palette: nil)
        }
        state.chooseProfile = { [weak self, weak state] id in
            guard let self, let state, self.state === state else { return }
            var router = state.router
            if case .switchProfile(let target) = router.chooseProfile(id) { self.confirmProfile(target) }
        }
        if reuse {
            // 同一次会话原地切到分组，保留面板、键盘与鼠标监听。
            action = execute
            resize()
        } else { present(state, execute: execute) }
    }

    func openPalette(_ group: ShortcutGroup, profileBadge: String? = nil, execute: @escaping (Entry) -> Void) {
        let same = state?.palette != nil && state?.leader == group.shortcut
        dismiss()
        guard !same else { return }
        let state = HUDState()
        state.profileBadge = profileBadge
        state.leader = group.shortcut
        state.palette = ConflictPaletteRouter(entries: group.entries)
        present(state, execute: execute)
    }

    private func present(_ state: HUDState, execute: @escaping (Entry) -> Void) {
        sessionGeneration &+= 1
        toast?.orderOut(nil)
        let panel = OverlayPanel()
        self.panel = panel
        self.state = state
        action = execute
        screenFrame = activeFrame
        state.handle = { [weak self, weak state] key in
            guard let state, self?.state === state else { return }
            self?.route(key)
        }
        state.capture = engine.beginCapture(state.handle)
        resize()
        let content = OverlayHost(rootView: HUDView(state: state))
        content.sizingOptions = []
        panel.contentView = content
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state === state else { return }
            withAnimation(self.motion) { state.visible = true }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.dismiss()
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if event.window !== self?.panel { self?.dismiss() }
            return event
        }) { monitors.append(local) }
    }

    private func resize() {
        guard let state, let panel else { return }
        let count = state.router.isChoosingProfile ? state.router.profiles.count : state.items.count
        let height = min(CGFloat(max(1, count)) * 48 + 122, 602, screenFrame.height - 32)
        let rect = NSRect(x: screenFrame.midX - 212, y: screenFrame.midY - height / 2 + min(40, (screenFrame.height - height) / 2),
                          width: 424, height: height)
        panel.setFrame(rect.integral, display: true)
    }

    private func showSearch(_ state: HUDState) {
        panel?.orderOut(nil)
        panel?.contentView = nil
        state.router.beginSearch()
        state.feedback = false
        state.chooseResult = { [weak self, weak state] id in
            guard let self, let state, self.state === state,
                  case .execute(let entry) = state.router.chooseResult(id) else { return }
            self.execute(entry)
        }
        let search = LeaderSearchPanel(state: state)
        panel = search
        resize()
        search.present()
    }

    private func route(_ key: String) {
        guard let state else { return }
        var router = state.router
        var palette = state.palette
        let result = palette?.handle(key) ?? router.handle(key)
        apply(result, to: state, router: router, palette: palette)
    }

    private func apply(_ result: LeaderResult, to state: HUDState, router: LeaderRouter, palette: ConflictPaletteRouter?) {
        switch result {
        case .searchRequested:
            engine.endCapture()
            // 从释放监听到搜索框取得焦点之间，授权变化也不能重新拦截单键。
            state.capture = nil
            // 让 CGEventTap 回调先返回。切换会话或关闭菜单后不再打开旧面板。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.state === state, !state.router.isChoosingProfile,
                      state.router.search == nil else { return }
                self.showSearch(state)
            }
        case .changed:
            state.feedback = false
            // 同层移动时立即更新高亮，避免连续按键反复调整面板和播放切层动画。
            if palette == nil, router.path.last?.id == state.router.path.last?.id,
               router.isChoosingProfile == state.router.isChoosingProfile {
                state.router = router
                return
            }
            withAnimation(motion) {
                state.router = router
                state.palette = palette
            }
            if router.isChoosingProfile {
                // 同轮点击徽章优先于尚未展开的搜索。等 tap 返回再恢复搜索释放的监听、调整窗口。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.state === state else { return }
                    if !self.engine.isCapturing { state.capture = self.engine.beginCapture(state.handle) }
                    self.resize()
                }
            } else {
                resize()
            }
        case .execute(let item):
            execute(item)
        case .switchProfile(let id):
            confirmProfile(id)
        case .cancelled:
            dismiss()
        case .invalid:
            guard router.search == nil else { return }
            feedbackReset?.cancel()
            state.feedback = true
            withAnimation(.linear(duration: 0.18)) { state.shake += 1 }
            feedbackReset = Task {
                do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
                state.feedback = false
            }
        }
    }

    private func execute(_ item: Entry) {
        if item.kind == .group { action?(item); return }
        closeAndDeliver { [action] in action?(item) }
    }

    private func confirmProfile(_ id: UUID) {
        closeAndDeliver { [switchProfile] in switchProfile(id) }
    }

    private func closeAndDeliver(_ deliver: @escaping () -> Void) {
        // 同步释放监听并保留本次代次。新面板或再次 dismiss（包括挂起）会使选择失效。
        let generation = sessionGeneration
        closePanel()
        DispatchQueue.main.async { [weak self] in
            guard self?.sessionGeneration == generation else { return }
            deliver()
        }
    }

    func dismiss() {
        sessionGeneration &+= 1
        closePanel()
    }

    private func closePanel() {
        guard let panel, let state else { return }
        engine.endCapture()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        feedbackReset?.cancel()
        feedbackReset = nil
        action = nil
        self.panel = nil
        self.state = nil
        defer { didDismiss() }
        if panel is LeaderSearchPanel {
            // 先归还键盘焦点，再允许执行动作或接收推迟的同步。
            panel.orderOut(nil)
            panel.contentView = nil
            WindowMemory.releaseAfterClosing()
            return
        }
        panel.ignoresMouseEvents = true
        withAnimation(motion) { state.visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + (motion == nil ? 0 : 0.17)) {
            panel.orderOut(nil)
            panel.contentView = nil
            WindowMemory.releaseAfterClosing()
        }
    }

    func notify(_ text: String) {
        toast?.orderOut(nil)
        let window = OverlayPanel()
        toast = window
        window.ignoresMouseEvents = true
        let frame = activeFrame
        let view = OverlayHost(rootView:
            HStack(spacing: 12) {
                Image(symbol: "exclamationmark.circle.fill", size: 18).foregroundStyle(.orange)
                Text(text).font(.body).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(width: 384, alignment: .leading)
            .background { OverlayMaterial() }.clipShape(RoundedRectangle(cornerRadius: 16))
        )
        let height = view.fittingSize.height
        window.setFrame(.init(x: frame.midX - 192, y: frame.maxY - height - 48, width: 384, height: height), display: true)
        window.contentView = view
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            window.orderOut(nil)
            if self?.toast === window { self?.toast = nil }
        }
    }
}
