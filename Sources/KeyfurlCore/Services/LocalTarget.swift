import Foundation
import UniformTypeIdentifiers

public struct TargetError: LocalizedError {
    let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum LocalTarget {
    private static let terminalIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        "com.termius-dmg.mac", "com.termius.mac", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.automator.runner"
    ]

    /// 运行和收纳共用真实路径、类型及可执行文件校验。由调用端查询系统默认打开应用。
    public static func verify(_ entry: Entry, handlerID: (URL) -> String?) throws -> (url: URL, finderFolder: Bool) {
        guard entry.kind == .file || entry.kind == .application, entry.value.hasPrefix("/") else {
            throw TargetError(tr("请先选择本地项目。"))
        }
        if let issue = ConfigStore.targetIssue(for: entry) { throw TargetError(issue) }
        let url = URL(fileURLWithPath: entry.value).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TargetError(tr("找不到「\(entry.name)」，文件可能已移动。请在设置中重新选择。"))
        }
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isAliasFileKey, .contentTypeKey, .isRegularFileKey])
        let folder = info.isDirectory == true && info.isPackage != true
        if entry.kind == .file, entry.value.hasSuffix("/"), info.isDirectory != true {
            throw TargetError(tr("所选目录已被文件替换，请重新选择。"))
        }
        var resolved = entry
        resolved.value = url.path + (folder && url.path != "/" ? "/" : "")
        if let issue = ConfigStore.targetIssue(for: resolved) { throw TargetError(issue) }
        if entry.kind == .application {
            guard url.pathExtension.lowercased() == "app", info.isDirectory == true,
                  let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  let executable = bundle.executableURL?.resolvingSymlinksInPath(),
                  !terminalIDs.contains(id.lowercased()), !id.lowercased().hasPrefix("com.apple.scripteditor.id."),
                  !id.lowercased().hasPrefix("com.apple.automator."),
                  !id.lowercased().hasPrefix("com.apple.shortcuts.run"),
                  !["Automator Application Stub", "applet", "droplet", "WorkflowServiceRunner",
                    "Shortcuts Events"].contains(executable.lastPathComponent),
                  bundle.url(forResource: "main", withExtension: "scpt", subdirectory: "Scripts") == nil,
                  bundle.url(forResource: "document", withExtension: "wflow") == nil,
                  bundle.url(forResource: "script", withExtension: nil) == nil,
                  isNativeExecutable(executable, inside: url)
            else { throw TargetError(tr("请选择普通的 .app 应用。Keyfurl 不运行脚本或终端。")) }
        } else {
            let type = info.contentType
            let handler = handlerID(url)
            guard info.isAliasFile != true,
                  type?.conforms(to: .application) != true, type?.conforms(to: .script) != true,
                  type?.conforms(to: .executable) != true, type?.conforms(to: .internetLocation) != true,
                  folder || (info.isRegularFile == true && !FileManager.default.isExecutableFile(atPath: url.path)),
                  !terminalIDs.contains(handler?.lowercased() ?? "")
            else { throw TargetError(tr("请选择普通文件或文件夹。无法打开可执行文件、脚本、替身或链接。")) }
            return (url, folder && handler == "com.apple.finder")
        }
        return (url, false)
    }

    // 只接受包内的 Mach-O 主程序，脚本、指向包外的启动器和伪装的 .app 均不可执行。
    private static func isNativeExecutable(_ executable: URL, inside app: URL) -> Bool {
        guard executable.path.hasPrefix(app.path + "/Contents/MacOS/"),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path),
              let file = try? FileHandle(forReadingFrom: executable) else { return false }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 4), bytes.count == 4 else { return false }
        let magic = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return [0xfeedfacf, 0xcffaedfe, 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca].contains(magic)
    }
}
