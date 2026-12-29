import Foundation

/// 只生成未绑定的动作。互联网位置文件只能提取网址，不能作为文件保存。
public enum DroppedTarget {
    public static func website(_ raw: String, title: String? = nil) throws -> Entry {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = text.prefix(8).lowercased()
        guard prefix.hasPrefix("https://") || prefix.hasPrefix("http://") else { throw QueryError.invalidURL }
        let site = try QueryTemplate.website(Entry(kind: .website, value: text))
        guard let host = site.base.host() else { throw QueryError.invalidURL }
        let name = (title ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Entry(name: name.isEmpty ? host : name, kind: .website,
                     value: text.contains("{") ? text : site.base.absoluteString)
    }

    public static func local(_ url: URL, handlerID: (URL) -> String?) throws -> Entry {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.path.hasPrefix("/"),
              url.query == nil, url.fragment == nil else { throw TargetError(tr("请选择本地绝对路径。")) }
        let ext = url.pathExtension.lowercased()
        if ext == "webloc" { return try webLocation(url) }
        let app = ext == "app"
        var entry = Entry(name: url.lastPathComponent, kind: app ? .application : .file, value: url.path(percentEncoded: false))
        let real = try LocalTarget.verify(entry, handlerID: handlerID).url
        entry.value = real.path
        if app {
            let name = FileManager.default.displayName(atPath: real.path)
            entry.name = name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
        } else {
            entry.name = real.lastPathComponent
            if real.hasDirectoryPath && !entry.value.hasSuffix("/") { entry.value += "/" }
        }
        return entry
    }

    private static func webLocation(_ url: URL) throws -> Entry {
        let limit = 64 * 1024
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              !FileManager.default.isExecutableFile(atPath: url.path),
              try url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile != true,
              let size = attributes[.size] as? Int, size <= limit else {
            throw TargetError(tr("请选择不超过 64 KiB 的普通 .webloc 文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit), data.count == size,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let address = plist["URL"] as? String else {
            throw TargetError(tr("无法从 .webloc 文件中读取网址。"))
        }
        return try website(address)
    }
}
