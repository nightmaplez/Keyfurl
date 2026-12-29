import AppKit
import Carbon.HIToolbox
import KeyfurlCore

typealias FrontmostApplication = (bundleID: String?, pid: pid_t?)

struct ActionContext {
    var selectionPID: pid_t?
    var canActivateFolder: @MainActor () -> Bool = { true }
    var canReopenApplication: @MainActor () -> Bool = { true }
    var isCurrent: @MainActor () -> Bool = { true }

    @MainActor func check() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    // 访达自行处理窗口顺序。只有交付前已失效的目录请求才需要禁止激活。
    @MainActor func fileOptions(finderFolder: Bool) -> NSWorkspace.OpenConfiguration {
        let options = NSWorkspace.OpenConfiguration()
        if finderFolder && !canActivateFolder() { options.activates = false }
        return options
    }
}

/// 每次网站动作独立携带交付条件，测试可替换系统读写边界。
struct WebsiteAction {
    var context = ActionContext()
    var frontmostApplication: @MainActor () -> FrontmostApplication = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.bundleIdentifier, app?.processIdentifier)
    }
    var readSelection: @MainActor (QueryTemplate, URL, pid_t?) -> QueryFallback.Selection = { template, base, pid in
        QueryFallback.selection(for: template, base: base, trusted: AXIsProcessTrusted(),
                                secureInput: IsSecureEventInputEnabled()) { QueryResolver.selectedText(in: pid) }
    }
    var readClipboard: @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) }
    var prepare: @MainActor (Entry, ActionContext) async throws -> BrowserService.Opener = {
        try await BrowserService.prepare(for: $0, context: $1)
    }
}

@MainActor
enum QueryResolver {
    /// 只在动作触发时获取显式请求的内容。在显示输入框前一次性读取，避免选区发生变化。
    static func resolve(_ entry: Entry, input: QueryInputController?, website: WebsiteAction = .init()) async throws -> URL {
        guard let base = URLNormalizer.normalize(entry.value) else { throw QueryError.invalidURL }
        guard let query = entry.query else { return base }
        let template = try QueryTemplate(query)
        func request(host: String, fallback: Bool = false) async throws -> String {
            // AX 或剪贴板跨进程读取期间可能失焦，不能在新应用上弹出旧输入框。
            try website.context.check()
            guard let text = await input?.request(title: entry.name, host: host, sources: template.sources,
                                                  isSelectionFallback: fallback) else { throw CancellationError() }
            try website.context.check()
            return text
        }
        var values = [QuerySource: String]()
        if template.sources.contains(.selection) {
            try website.context.check()
            switch website.readSelection(template, base, website.context.selectionPID) {
            case .denied:
                throw TargetError(tr("无法读取选区。请允许辅助功能，并退出安全输入框后重试。"))
            case .unavailable:
                throw TargetError(tr("请先在当前应用中选中文字。"))
            case .text(let text):
                values[.selection] = text
            case .prompt(let fallback):
                return try fallback.resolve(await request(host: fallback.host, fallback: true))
            }
        }
        if template.sources.contains(.clipboard) {
            // 混合查询在 AX 返回后失效时，不再读取下一项来源。
            try website.context.check()
            guard let text = website.readClipboard(),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw TargetError(tr("剪贴板中没有纯文本，请先复制文字。")) }
            values[.clipboard] = text
        }
        if template.sources.contains(.input) {
            values[.input] = try await request(host: base.host ?? "")
        }
        return try template.resolve(base: entry.value, values: values)
    }

    fileprivate static func selectedText(in pid: pid_t?) -> String? {
        // 前台通知和 AX 焦点变化可能不同步。存在来源进程时只向该进程查询聚焦元素。
        let root = pid.map(AXUIElementCreateApplication) ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }
}
