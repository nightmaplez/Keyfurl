import AppKit
import Carbon.HIToolbox
import KeyfurlCore

@MainActor
final class WindowCycler {
    private var process: pid_t?
    private var cycle = WindowCycle<AXUIElement>()

    func reset() {
        process = nil
        cycle = WindowCycle()
    }

    func terminated(_ app: NSRunningApplication) {
        if process == app.processIdentifier { reset() }
    }

    func raiseNext(in application: NSRunningApplication) throws -> Bool {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), application.isActive else {
            reset()
            return false
        }
        let pid = application.processIdentifier
        if process != pid { reset(); process = pid }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let all = attribute(app, kAXWindowsAttribute) as? [AXUIElement], all.count > 1
        else { reset(); return false }

        // 歧义时不能返回 false，否则调用方会按单窗口处理，隐藏应用并切走焦点。
        func uncertain() -> TargetError {
            reset()
            return TargetError(tr("无法区分当前桌面的窗口，已跳过轮换。"))
        }
        guard let focused = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { throw uncertain() }
        var candidates = [(window: AXUIElement, frame: CGRect)]()
        for window in all {
            AXUIElementSetMessagingTimeout(window, 0.1)
            guard let role = attribute(window, kAXSubroleAttribute) as? String else { throw uncertain() }
            guard role == kAXStandardWindowSubrole else { continue }
            guard let minimized = attribute(window, kAXMinimizedAttribute) as? Bool else { throw uncertain() }
            if minimized { continue }
            guard let rect = bounds(of: window) else { throw uncertain() }
            candidates.append((window, rect))
        }
        // 只取当前 Space 的普通层、同一进程窗口的矩形。不请求屏幕图像、窗口标题或内容。
        guard let indices = WindowFrameMatcher.visibleIndices(windows: candidates.map(\.frame), onScreen: visibleFrames(pid))
        else { throw uncertain() }
        let windows = indices.map { candidates[$0].window }
        let current = focused as! AXUIElement
        guard windows.contains(current) else { throw uncertain() }
        guard let next = cycle.next(visible: windows, focused: current) else { reset(); return false }
        guard let latest = attribute(app, kAXFocusedWindowAttribute), CFEqual(latest, current),
              application.isActive, !IsSecureEventInputEnabled(),
              AXUIElementPerformAction(next, kAXRaiseAction as CFString) == .success else { throw uncertain() }
        AXUIElementSetAttributeValue(next, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, next)
        return true
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func visibleFrames(_ pid: pid_t) -> [CGRect] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (info as? [[String: Any]] ?? []).compactMap { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    private func bounds(of window: AXUIElement) -> CGRect? {
        guard let position = attribute(window, kAXPositionAttribute),
              let dimensions = attribute(window, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
