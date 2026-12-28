import AppKit
import Carbon.HIToolbox
import KeyfurlCore

extension Shortcut {
    init(key: String, flags: NSEvent.ModifierFlags) {
        var modifiers = Set<Modifier>()
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self.init(key: key, modifiers: modifiers)
    }

    var carbonFlags: UInt32 {
        modifiers.reduce(0) { flags, modifier in
            switch modifier {
            case .command: return flags | UInt32(cmdKey)
            case .option: return flags | UInt32(optionKey)
            case .control: return flags | UInt32(controlKey)
            case .shift: return flags | UInt32(shiftKey)
            }
        }
    }

    var symbols: [String] {
        let ordered: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return ordered.compactMap { modifiers.contains($0.0) ? $0.1 : nil } + [KeyMap.label(for: key)]
    }
}

enum KeyCaptureStatus {
    case active, accessibilityRequired, secureInput, tapUnavailable
}

@MainActor
protocol HUDKeyCapture: AnyObject {
    var isCapturing: Bool { get }
    func beginCapture(_ onKey: @escaping (String) -> Void) -> KeyCaptureStatus
    func endCapture()
}

@MainActor
final class HotkeyEngine: HUDKeyCapture {
    /// 在主线程注册前读取一次系统实际启用的全局快捷键，不在事件回调里查询。
    static func systemShortcuts() -> Set<Shortcut> {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr,
              let entries = result?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode] as? UInt16, let key = KeyMap.key(for: code),
                  let flags = entry[kHISymbolicHotKeyModifiers] as? UInt32 else { return nil }
            var modifiers = Set<Modifier>()
            if flags & UInt32(cmdKey) != 0 { modifiers.insert(.command) }
            if flags & UInt32(optionKey) != 0 { modifiers.insert(.option) }
            if flags & UInt32(controlKey) != 0 { modifiers.insert(.control) }
            if flags & UInt32(shiftKey) != 0 { modifiers.insert(.shift) }
            let shortcut = Shortcut(key: key, modifiers: modifiers)
            return shortcut.carbonFlags == flags ? shortcut : nil
        })
    }

    private var registrations: [Shortcut: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var releases: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 0
    private static let signature: UInt32 = 0x4B46554C
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var onKey: ((String) -> Void)?
    private var heldIDs = Set<UInt32>()
    private var retiring: [UInt32: Shortcut] = [:]
    private var escapeRef: EventHotKeyRef?
    var isCapturing: Bool { tap != nil || escapeRef != nil }

    init() {
        var events = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotkey = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkey) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                guard hotkey.signature == HotkeyEngine.signature else { return OSStatus(eventNotHandledErr) }
                let engine = Unmanaged<HotkeyEngine>.fromOpaque(context).takeUnretainedValue()
                engine.receive(hotkey.id, pressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
                return noErr
            }
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func receive(_ id: UInt32, pressed: Bool) {
        guard let action = actions[id] else { return }
        if pressed {
            if heldIDs.insert(id).inserted { action() }
        } else if heldIDs.remove(id) != nil {
            let onRelease = releases[id]
            if let shortcut = retiring[id] { remove(shortcut) }
            onRelease?()
        }
    }

    func identifier(for shortcut: Shortcut) -> EventHotKeyID? {
        guard let registration = registrations[shortcut] else { return nil }
        return EventHotKeyID(signature: Self.signature, id: registration.id)
    }

    func isHeld(_ shortcut: Shortcut) -> Bool {
        guard let id = identifier(for: shortcut)?.id else { return false }
        return heldIDs.contains(id)
    }

    func register(_ shortcut: Shortcut, release: (() -> Void)? = nil, action: @escaping () -> Void) -> Bool {
        if let current = registrations[shortcut] {
            retiring[current.id] = nil
            actions[current.id] = action
            releases[current.id] = release
            return true
        }
        guard let code = KeyMap.code(for: shortcut.key), handler != nil else { return false }
        nextID &+= 1
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: nextID)
        guard RegisterEventHotKey(UInt32(code), shortcut.carbonFlags, id, GetApplicationEventTarget(),
                                  0, &ref) == noErr, let ref else { return false }
        registrations[shortcut] = (nextID, ref)
        actions[nextID] = action
        releases[nextID] = release
        return true
    }

    // 前台应用改变时，只撤销失效的组合。若正在按住预览，必须等 Carbon 交付释放事件。
    func keepOnly(_ desired: Set<Shortcut>) {
        for (shortcut, registration) in registrations where !desired.contains(shortcut) {
            if heldIDs.contains(registration.id) {
                retiring[registration.id] = shortcut
            } else { remove(shortcut) }
        }
    }

    private func remove(_ shortcut: Shortcut) {
        guard let item = registrations.removeValue(forKey: shortcut) else { return }
        UnregisterEventHotKey(item.ref)
        retiring[item.id] = nil
        actions[item.id] = nil
        releases[item.id] = nil
    }

    func clear() {
        registrations.values.forEach { UnregisterEventHotKey($0.ref) }
        registrations.removeAll()
        heldIDs.removeAll()
        retiring.removeAll()
        actions.removeAll()
        releases.removeAll()
    }

    // 仅在 HUD 打开时在主线程 RunLoop 吞掉按键，不向当前文本框泄漏输入。
    func beginCapture(_ onKey: @escaping (String) -> Void) -> KeyCaptureStatus {
        endCapture()
        guard !IsSecureEventInputEnabled() else { return .secureInput }
        guard AXIsProcessTrusted() else {
            reserveEscape(onKey)
            return .accessibilityRequired
        }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return MainActor.assumeIsolated {
                    let engine = Unmanaged<HotkeyEngine>.fromOpaque(context).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        engine.onKey?("escape")
                        return Unmanaged.passUnretained(event)
                    }
                    guard type == .keyDown, let handler = engine.onKey else { return Unmanaged.passUnretained(event) }
                    if IsSecureEventInputEnabled() || !AXIsProcessTrusted() {
                        handler("escape")
                        return Unmanaged.passUnretained(event)
                    }
                    if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                        handler(HotkeyEngine.menuKey(code: code, flags: event.flags))
                    }
                    return nil
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            reserveEscape(onKey)
            return .tapUnavailable
        }
        self.onKey = onKey
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            endCapture()
            reserveEscape(onKey)
            return .tapUnavailable
        }
        return .active
    }

    static func menuKey(code: UInt16, flags: CGEventFlags) -> String {
        if code == 53 { return "escape" }
        // 不把 ⌘Q 之类的组合键误解为菜单中的普通 Q。
        guard flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty else { return "" }
        return code == 51 ? "backspace" : KeyMap.key(for: code) ?? ""
    }

    private func reserveEscape(_ onKey: @escaping (String) -> Void) {
        // 无辅助功能权限时仍可尝试用 Carbon 注册临时退出键，不监听其他文字输入。
        let id = EventHotKeyID(signature: Self.signature, id: 0)
        if RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &escapeRef) == noErr {
            actions[0] = { onKey("escape") }
        }
    }

    func endCapture() {
        if let escapeRef { UnregisterEventHotKey(escapeRef) }
        escapeRef = nil
        actions[0] = nil
        heldIDs.remove(0)
        onKey = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func stop() {
        endCapture()
        clear()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
