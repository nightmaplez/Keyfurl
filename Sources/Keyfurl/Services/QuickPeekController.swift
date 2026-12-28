import AppKit
import KeyfurlCore

@MainActor
final class QuickPeekController {
    private final class Session {
        let entry: Entry
        let previous: NSRunningApplication?
        var targetURL: URL?
        var process: pid_t?
        var state = QuickPeekState()
        var delay: Task<Void, Never>?
        var timeout: Task<Void, Never>?

        init(entry: Entry) {
            self.entry = entry
            previous = NSWorkspace.shared.frontmostApplication
        }
    }

    private var session: Session?
    var notify: (String) -> Void = { _ in }
    var didFinish: () -> Void = {}
    var isActive: Bool { session != nil }

    func press(_ entry: Entry) {
        interrupt()
        let current = Session(entry: entry)
        guard current.state.press() else { return }
        session = current
        current.delay = Task { [weak self, weak current] in
            do { try await Task.sleep(for: .milliseconds(QuickPeekState.delayMilliseconds)) } catch { return }
            guard let self, let current, self.session === current else { return }
            let effect = current.state.threshold(focus: self.focus(current))
            if effect == .open { await self.open(current) }
            else { self.apply(effect, to: current) }
        }
    }

    func release(_ shortcut: Shortcut) {
        guard let current = session, current.entry.shortcut == shortcut else { return }
        let effect = current.state.release(focus: focus(current))
        apply(effect, to: current)
    }

    func activated(_ app: NSRunningApplication) {
        guard let current = session else { return }
        let effect = current.state.activated(focus(current, front: app))
        apply(effect, to: current)
    }

    func terminated(_ app: NSRunningApplication) {
        guard let current = session, current.process == app.processIdentifier else { return }
        interrupt(restore: false)
    }

    func interrupt(restore: Bool = true) {
        guard let current = session else { return }
        let effect = current.state.interrupt(focus: focus(current), restore: restore)
        apply(effect, to: current)
    }

    private func open(_ current: Session) async {
        do {
            let url = try ActionExecutor.localTarget(current.entry)
            if current.previous?.bundleURL?.resolvingSymlinksInPath().path == url.path {
                apply(.clear, to: current)
                return
            }
            current.targetURL = url
            // 限制冷启动等待时间。可见后立即取消，不靠轮询推测前台状态。
            current.timeout = Task { [weak self, weak current] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, let current, self.session === current else { return }
                self.interrupt()
                self.notify(tr("未能及时显示「\(current.entry.name)」，已结束预览。"))
            }
            let app = try await ActionExecutor.activate(url, name: current.entry.name)
            guard session === current else { return }
            current.process = app.processIdentifier
            if app.isActive { activated(app) }
        } catch {
            guard session === current else { return }
            interrupt(restore: false)
            notify(error.localizedDescription)
        }
    }

    private func focus(_ current: Session, front: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> QuickPeekState.Focus {
        guard let front else { return current.state.phase == .opening || current.previous == nil ? .previous : .other }
        if front.processIdentifier == current.previous?.processIdentifier { return .previous }
        if let process = current.process { return front.processIdentifier == process ? .target : .other }
        if let url = current.targetURL, front.bundleURL?.resolvingSymlinksInPath().path == url.path {
            current.process = front.processIdentifier
            return .target
        }
        return .other
    }

    private func apply(_ effect: QuickPeekState.Effect, to current: Session) {
        guard session === current else { return }
        if current.state.phase == .visible { current.timeout?.cancel() }
        guard effect == .clear || effect == .restore else { return }
        session = nil
        didFinish()
        current.delay?.cancel()
        current.timeout?.cancel()
        guard effect == .restore, let front = NSWorkspace.shared.frontmostApplication,
              focus(current, front: front) == .target, front.isActive else { return }
        front.hide()
        guard let previous = current.previous, !previous.isTerminated else { return }
        if previous.isHidden { previous.unhide() }
        NSApp.yieldActivation(to: previous)
        previous.activate(options: [])
    }
}
