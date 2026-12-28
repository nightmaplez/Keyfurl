import AppKit
import KeyfurlCore
import Security

enum BrowserService {
    @MainActor private static var grants: [WebBrowser: URL] = [:]

    static func application(for browser: WebBrowser) -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID)?
            .resolvingSymlinksInPath(), app.pathExtension.lowercased() == "app",
            Bundle(url: app)?.bundleIdentifier == browser.bundleID else { return nil }
        return app
    }

    static func stateFile(for browser: WebBrowser, root: URL = .applicationSupportDirectory) throws -> URL {
        guard let directory = browser.dataDirectory else { throw BrowserError.unavailable }
        return root.appending(path: directory, directoryHint: .isDirectory)
            .appending(path: "Local State", directoryHint: .notDirectory)
    }

    /// 只有用户主动点击才打开系统选取器。保留本次运行的文件授权，不保存书签或复制用户资料。
    @MainActor static func requestAccess(to browser: WebBrowser) throws -> Bool {
        let expected = try stateFile(for: browser)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.directoryURL = expected.deletingLastPathComponent()
        picker.nameFieldStringValue = expected.lastPathComponent
        picker.message = tr("请选取 \(browser.name) 标准目录中的 Local State。Keyfurl 只读取资料名称和目录。")
        picker.prompt = tr("允许读取")
        guard picker.runModal() == .OK, let url = picker.url else { return false }
        guard url.isFileURL && url.path == expected.path else { throw BrowserError.wrongFile }
        grants[browser] = url
        return true
    }

    @MainActor static func availableProfiles(for browser: WebBrowser) async throws -> [BrowserProfile] {
        let authorized = grants[browser]
        return try await Task.detached(priority: .userInitiated) {
            let access = authorized?.startAccessingSecurityScopedResource() == true
            defer { if access { authorized?.stopAccessingSecurityScopedResource() } }
            return try profiles(for: browser)
        }.value
    }

    static func denied(_ error: Error) -> Bool {
        let problem = error as NSError
        return (problem.domain == NSCocoaErrorDomain && problem.code == CocoaError.fileReadNoPermission.rawValue) ||
            (problem.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(problem.code))
    }

    static func profiles(for browser: WebBrowser, root: URL = .applicationSupportDirectory) throws -> [BrowserProfile] {
        do { return try readProfiles(for: browser, root: root) }
        catch where denied(error) { throw BrowserError.permissionDenied }
        catch { throw BrowserError.unavailable }
    }

    /// 仅读取固定目录下的 Local State 和目录属性，不访问浏览记录或账号文件。
    private static func readProfiles(for browser: WebBrowser, root: URL) throws -> [BrowserProfile] {
        let state = try stateFile(for: browser, root: root)
        let base = state.deletingLastPathComponent()
        let info = try state.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= BrowserProfile.maximumBytes,
              let directory = browser.dataDirectory,
              base.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent(directory).path
        else { throw BrowserError.unavailable }
        let file = try FileHandle(forReadingFrom: state)
        defer { try? file.close() }
        let data = try file.read(upToCount: BrowserProfile.maximumBytes + 1) ?? Data()
        return try BrowserProfile.parse(data).filter { profile in
            let folder = base.appending(path: profile.directory, directoryHint: .isDirectory)
            do {
                let attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return attributes.isDirectory == true && attributes.isSymbolicLink != true
            } catch where denied(error) { throw error }
            catch { return false }
        }
    }

    /// 启动选项只交给厂商签名匹配的正式浏览器，防止本机同名应用冒充。
    static func signedBrowser(_ app: URL, browser: WebBrowser) -> Bool {
        let team: String
        switch browser {
        case .chrome: team = "EQHXZ8M8AV"
        case .edge: team = "UBF8T346G9"
        case .brave: team = "KL8N8XSYF4"
        default: return false
        }
        let rule = "anchor apple generic and identifier \"\(browser.bundleID)\" and certificate leaf[subject.OU] = \"\(team)\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags()
        guard SecStaticCodeCreateWithPath(app as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }

    typealias Opener = @MainActor (URL) async throws -> Void

    /// 准备阶段只核验浏览器，不持有查询结果。交付前由调用方最后一次复核动作代次。
    @MainActor static func prepare(for entry: Entry, context: ActionContext) async throws -> Opener {
        guard let browser = entry.browser else {
            guard entry.browserProfile == nil, !entry.privateBrowsing else { throw BrowserError.unavailable }
            return { url in
                do { _ = try await NSWorkspace.shared.open(url, configuration: .init()) }
                catch { throw TargetError(tr("无法打开网址，请检查默认浏览器。")) }
            }
        }
        guard let app = application(for: browser) else { throw TargetError(tr("未安装 \(browser.name)，请在设置中重新选择。")) }
        _ = try ActionExecutor.localTarget(Entry(name: browser.name, kind: .application, value: app.path))
        let options = NSWorkspace.OpenConfiguration()
        options.allowsRunningApplicationSubstitution = false
        if entry.browserProfile != nil || entry.privateBrowsing {
            let signed = await Task.detached(priority: .userInitiated) { signedBrowser(app, browser: browser) }.value
            try context.check()
            guard signed else { throw BrowserError.unavailable }
            let verified = try await availableProfiles(for: browser)
            options.arguments = try browser.arguments(profile: entry.browserProfile, privateBrowsing: entry.privateBrowsing,
                                                       verified: verified)
            options.createsNewApplicationInstance = true
        }
        return { url in
            do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: options) }
            catch { throw TargetError(tr("无法使用 \(browser.name) 打开网站，请检查浏览器设置。")) }
        }
    }
}
