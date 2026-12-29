import AppKit

// 仅在开发期交互检查中启动，提供两个不含文档的普通窗口。即使检查进程异常，也会自动退出。
let app = NSApplication.shared
app.setActivationPolicy(.regular)
// 后台测试进程没有菜单点击事件。只向同一临时目录内已打开设置的测试进程交还激活权。
let driver = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Interaction")
let activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: app,
                                                         queue: .main) { _ in
    if let tester = NSWorkspace.shared.runningApplications.first(where: {
        $0.executableURL == driver && $0.activationPolicy == .regular
    }) {
        app.yieldActivation(to: tester)
    }
}
// 模拟关闭主窗口后仍留在后台的应用。单纯激活进程不会重新显示窗口。
final class ProbeDelegate: NSObject, NSApplicationDelegate {
    var windows = [NSWindow]()

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let first = windows.first else { return true }
        if first.isMiniaturized { first.deminiaturize(nil) }
        if !first.isVisible { first.makeKeyAndOrderFront(nil) }
        return true
    }
}
let delegate = ProbeDelegate()
app.delegate = delegate
let identifier = Bundle.main.bundleIdentifier!
// 微信等应用还会保留极小的辅助窗口，不能把它当作可供切换的主窗口。
let helper = NSWindow(contentRect: NSRect(x: 20, y: 40, width: 1, height: 2),
                      styleMask: .borderless, backing: .buffered, defer: false)
helper.hasShadow = false
helper.ignoresMouseEvents = true
let closeWindows = DistributedNotificationCenter.default().addObserver(
    forName: .init(identifier + ".close"), object: nil, queue: .main
) { _ in
    delegate.windows.forEach { $0.close() }
    helper.orderBack(nil)
}
let minimize = DistributedNotificationCenter.default().addObserver(
    forName: .init(identifier + ".minimize"), object: nil, queue: .main
) { _ in
    delegate.windows.first?.miniaturize(nil)
}
for index in 1...2 {
    let window = NSWindow(contentRect: NSRect(x: 80 * index, y: 100 * index, width: 280, height: 120),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Keyfurl 预览测试 · \(index)"
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    delegate.windows.append(window)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { app.terminate(nil) }
DispatchQueue.main.async { app.activate() }
app.run()
