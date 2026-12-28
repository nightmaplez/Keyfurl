import AppKit
import KeyfurlCore

/// 系统通知与应用状态之间的单一入口，不使用常驻计时器。
@MainActor
final class ApplicationEvents: NSObject {
    var activated: (NSRunningApplication) -> Void = { _ in }
    var terminated: (NSRunningApplication) -> Void = { _ in }
    var suspended: () -> Void = {}
    var resumed: () -> Void = {}
    private var suspension = SystemSuspension()
    var isSuspended: Bool { suspension.isSuspended }

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(activate), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminate), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(updateSuspension), name: name, object: nil)
        }
    }

    func stop() { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    @objc private func activate(_ note: Notification) {
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { activated(app) }
    }

    @objc private func terminate(_ note: Notification) {
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { terminated(app) }
    }

    @objc private func updateSuspension(_ note: Notification) {
        let transition: SystemSuspension.Transition?
        switch note.name {
        case NSWorkspace.willSleepNotification: transition = suspension.set(.sleeping, active: true)
        case NSWorkspace.didWakeNotification: transition = suspension.set(.sleeping, active: false)
        case NSWorkspace.sessionDidResignActiveNotification: transition = suspension.set(.inactiveSession, active: true)
        case NSWorkspace.sessionDidBecomeActiveNotification: transition = suspension.set(.inactiveSession, active: false)
        default: return
        }
        switch transition {
        case .suspend: suspended()
        case .resume: resumed()
        case nil: break
        }
    }
}
