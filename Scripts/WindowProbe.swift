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
var windows = [NSWindow]()
for index in 1...2 {
    let window = NSWindow(contentRect: NSRect(x: 80 * index, y: 100 * index, width: 280, height: 120),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Keyfurl 预览测试 · \(index)"
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    windows.append(window)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { app.terminate(nil) }
DispatchQueue.main.async { app.activate() }
app.run()
