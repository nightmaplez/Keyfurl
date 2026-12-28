/// 睡眠和会话通知可能交错或重复。只在开始暂停和最后一个原因解除时通知应用。
public struct SystemSuspension {
    public enum Reason { case sleeping, inactiveSession }
    public enum Transition { case suspend, resume }
    private var reasons = Set<Reason>()

    public init() {}
    public var isSuspended: Bool { !reasons.isEmpty }

    public mutating func set(_ reason: Reason, active: Bool) -> Transition? {
        let previous = isSuspended
        if active { reasons.insert(reason) } else { reasons.remove(reason) }
        guard previous != isSuspended else { return nil }
        return isSuspended ? .suspend : .resume
    }
}
