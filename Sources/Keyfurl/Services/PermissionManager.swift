import AppKit
import Observation
import ServiceManagement

@MainActor @Observable
final class PermissionManager: NSObject {
    private(set) var trusted = AXIsProcessTrusted()
    private(set) var loginStatus = SMAppService.mainApp.status
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored var trustChanged: () -> Void = {}

    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(refresh), name: .init("com.apple.accessibility.api"), object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil
        )
    }

    @objc func refresh() {
        let current = AXIsProcessTrusted()
        if current != trusted { trusted = current; trustChanged() }
        let status = SMAppService.mainApp.status
        if status != loginStatus { loginStatus = status }
    }

    func openAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        // 部分系统不发出授权变更通知。只在用户主动前往设置后的短时间内复查。
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { return }
                self.refresh()
                if self.trusted { return }
            }
        }
    }

    func setLogin(_ enabled: Bool) throws {
        defer { refresh() }
        if enabled {
            try SMAppService.mainApp.register()
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
