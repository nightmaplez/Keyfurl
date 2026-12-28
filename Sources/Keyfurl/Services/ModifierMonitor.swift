import AppKit
import Carbon.HIToolbox
import KeyfurlCore

@MainActor
final class ModifierMonitor {
    private struct Tap {
        let port: CFMachPort
        let source: CFRunLoopSource

        func stop() {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(port)
        }
    }

    private var modifier: LeaderModifier?
    private var flagsTap: Tap?
    private var cancelTap: Tap?
    private var expiry: Task<Void, Never>?
    private var gesture = ModifierGesture()
    var allowed: () -> Bool = { false }
    var trigger: () -> Void = {}
    var unavailable: () -> Void = {}

    @discardableResult
    func configure(_ value: LeaderModifier?) -> Bool {
        guard let value, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
            stop()
            return value == nil
        }
        if modifier == value, flagsTap != nil { return true }
        stop()
        modifier = value
        flagsTap = install(.flagsChanged)
        return flagsTap != nil
    }

    func stop() {
        cancel()
        flagsTap?.stop()
        flagsTap = nil
        modifier = nil
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        cancelTap?.stop()
        cancelTap = nil
        gesture.cancel()
    }

    private func install(_ type: CGEventType) -> Tap? {
        let mask = CGEventMask(1) << type.rawValue
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    MainActor.assumeIsolated {
                        let monitor = Unmanaged<ModifierMonitor>.fromOpaque(context).takeUnretainedValue()
                        switch type {
                        case .flagsChanged: monitor.changed(event)
                        case .keyDown: monitor.cancel()
                        case .tapDisabledByTimeout, .tapDisabledByUserInput:
                            monitor.stop()
                            monitor.unavailable()
                        default: break
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return Tap(port: port, source: source)
    }

    private func changed(_ event: CGEvent) {
        guard let modifier, allowed(), !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(modifier.code)
        else { cancel(); return }
        let flag: CGEventFlags
        switch modifier.modifier {
        case .command: flag = .maskCommand
        case .control: flag = .maskControl
        case .option: flag = .maskAlternate
        case .shift: flag = .maskShift
        }
        let held = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn])
        let result = gesture.update(down: held.contains(flag), at: TimeInterval(event.timestamp) / 1_000_000_000,
                                    eligible: held.isEmpty || held == flag)
        if !gesture.tracking {
            cancel()
            if result {
                // 避免在 tap 的同步回调内创建窗口。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.modifier == modifier, self.allowed(),
                          !IsSecureEventInputEnabled(), AXIsProcessTrusted() else { return }
                    self.trigger()
                }
            }
        } else if cancelTap == nil {
            // 仅在候选的 400ms 内根据 keyDown 事件类型取消，不读取普通键的键码或文字。
            cancelTap = install(.keyDown)
            guard cancelTap != nil else { cancel(); unavailable(); return }
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(ModifierGesture.windowMilliseconds)) } catch { return }
                self?.cancel()
            }
        }
    }
}
