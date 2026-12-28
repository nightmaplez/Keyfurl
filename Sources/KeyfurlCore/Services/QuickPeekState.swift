/// 单次按住预览的纯状态机。应用层负责确认进程身份与前台归属，并丢弃旧会话的异步回调。
public struct QuickPeekState: Sendable {
    public enum Phase: Sendable { case idle, waiting, opening, visible, releasedDuringLaunch }
    public enum Focus: Sendable { case previous, target, other }
    public enum Effect: Sendable { case none, open, restore, clear }

    public static let delayMilliseconds = 140
    public private(set) var phase = Phase.idle

    public init() {}

    public mutating func press() -> Bool {
        guard phase == .idle else { return false }
        phase = .waiting
        return true
    }

    public mutating func threshold(focus: Focus) -> Effect {
        guard phase == .waiting else { return .none }
        guard focus == .previous else { return finish(.clear) }
        phase = .opening
        return .open
    }

    public mutating func activated(_ focus: Focus) -> Effect {
        guard phase != .idle else { return .none }
        switch focus {
        case .other: return finish(.clear)
        case .previous: return phase == .visible ? finish(.clear) : .none
        case .target:
            if phase == .releasedDuringLaunch { return finish(.restore) }
            if phase == .waiting { return finish(.clear) }
            phase = .visible
            return .none
        }
    }

    public mutating func release(focus: Focus) -> Effect {
        switch phase {
        case .idle, .releasedDuringLaunch: return .none
        case .waiting: return finish(.clear)
        case .opening where focus == .previous:
            phase = .releasedDuringLaunch
            return .none
        case .opening, .visible:
            return finish(focus == .target ? .restore : .clear)
        }
    }

    public mutating func interrupt(focus: Focus, restore: Bool) -> Effect {
        guard phase != .idle else { return .none }
        return finish(restore && focus == .target && phase != .waiting ? .restore : .clear)
    }

    private mutating func finish(_ result: Effect) -> Effect {
        phase = .idle
        return result
    }
}

/// AX 返回的前后顺序会随 raise 改变。保留仍然可见的窗口顺序，将新窗口追加到末尾。
public struct WindowCycle<Window: Equatable> {
    private var order = [Window]()

    public init() {}

    public mutating func next(visible: [Window], focused: Window) -> Window? {
        order.removeAll { !visible.contains($0) }
        for window in visible where !order.contains(window) { order.append(window) }
        guard order.count > 1, let index = order.firstIndex(of: focused) else { return nil }
        return order[(index + 1) % order.count]
    }
}
