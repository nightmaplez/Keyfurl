import Foundation

/// 以物理键位区分左右。只有目标修饰键的按下与抬起参与判断。
public enum LeaderModifier: String, Codable, CaseIterable, Sendable {
    case rightCommand, leftCommand, rightOption, leftOption, rightControl, leftControl, rightShift, leftShift

    public var code: UInt16 {
        switch self {
        case .rightCommand: 54
        case .leftCommand: 55
        case .rightOption: 61
        case .leftOption: 58
        case .rightControl: 62
        case .leftControl: 59
        case .rightShift: 60
        case .leftShift: 56
        }
    }

    public var modifier: Modifier {
        switch self {
        case .leftCommand, .rightCommand: .command
        case .leftOption, .rightOption: .option
        case .leftControl, .rightControl: .control
        case .leftShift, .rightShift: .shift
        }
    }

    public var title: String {
        switch self {
        case .rightCommand: tr("右侧 ⌘")
        case .leftCommand: tr("左侧 ⌘")
        case .rightOption: tr("右侧 ⌥")
        case .leftOption: tr("左侧 ⌥")
        case .rightControl: tr("右侧 ⌃")
        case .leftControl: tr("左侧 ⌃")
        case .rightShift: tr("右侧 ⇧")
        case .leftShift: tr("左侧 ⇧")
        }
    }
}

public struct ModifierGesture: Sendable {
    private enum Phase { case idle, firstDown, gap, secondDown }
    public static let windowMilliseconds = 400
    private var phase = Phase.idle
    private var started: TimeInterval = 0
    private var changed: TimeInterval = 0
    public var tracking: Bool { phase != .idle }

    public init() {}

    public mutating func cancel() { self = ModifierGesture() }

    /// 调用方只给出“目标键是否按下”。其他物理键、组合键和安全输入统一取消。
    public mutating func update(down: Bool, at time: TimeInterval, eligible: Bool) -> Bool {
        guard eligible, time.isFinite, time >= changed else { cancel(); return false }
        if tracking && time - started > Double(Self.windowMilliseconds) / 1000 { cancel() }
        let duration = time - changed
        switch (phase, down) {
        case (.idle, true):
            started = time
            phase = .firstDown
        case (.firstDown, false) where duration <= 0.20:
            phase = .gap
        case (.gap, true) where duration >= 0.02 && duration <= 0.25:
            phase = .secondDown
        case (.secondDown, false) where duration <= 0.20:
            cancel()
            return true
        default:
            cancel()
            return false
        }
        changed = time
        return false
    }
}
