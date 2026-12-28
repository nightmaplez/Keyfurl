import Foundation

/// 配置只持有枚举标识和目录短名，不能指定浏览器路径、启动参数或用户数据目录。
public enum WebBrowser: String, CaseIterable, Codable, Sendable {
    case safari, chrome, arc, brave, edge, firefox, orion

    public var name: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .arc: "Arc"
        case .brave: "Brave"
        case .edge: "Microsoft Edge"
        case .firefox: "Firefox"
        case .orion: "Orion"
        }
    }

    public var bundleID: String {
        switch self {
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .arc: "company.thebrowser.Browser"
        case .brave: "com.brave.Browser"
        case .edge: "com.microsoft.edgemac"
        case .firefox: "org.mozilla.firefox"
        case .orion: "com.kagi.kagimacOS"
        }
    }

    public var dataDirectory: String? {
        switch self {
        case .chrome: "Google/Chrome"
        case .brave: "BraveSoftware/Brave-Browser"
        case .edge: "Microsoft Edge"
        default: nil
        }
    }

    public func arguments(profile: String?, privateBrowsing: Bool, verified: [BrowserProfile]) throws -> [String] {
        guard profile != nil || privateBrowsing else { return [] }
        guard dataDirectory != nil, !verified.isEmpty else { throw BrowserError.unavailable }
        var flags = [String]()
        if let profile {
            guard BrowserProfile.validDirectory(profile), verified.contains(where: { $0.directory == profile })
            else { throw BrowserError.missingProfile }
            flags.append("--profile-directory=" + profile)
        }
        if privateBrowsing { flags.append(self == .edge ? "--inprivate" : "--incognito") }
        return flags
    }
}

public enum BrowserError: LocalizedError {
    case unavailable, missingProfile, permissionDenied, wrongFile

    public var errorDescription: String? {
        switch self {
        case .unavailable: tr("无法验证浏览器资料，请先在本机打开该浏览器或重新选择。")
        case .missingProfile: tr("找不到指定的浏览器资料，请在设置中重新选择。")
        case .permissionDenied: tr("macOS 未允许读取浏览器资料。请在网站设置中允许读取 Local State。")
        case .wrongFile: tr("只允许选择当前浏览器标准目录中的 Local State 文件。")
        }
    }
}

public struct BrowserProfile: Identifiable, Equatable, Sendable {
    public let directory: String
    public let name: String
    public var id: String { directory }
    public static let maximumBytes = 8 * 1024 * 1024

    public static func validDirectory(_ directory: String) -> Bool {
        if directory == "Default" { return true }
        guard directory.hasPrefix("Profile ") else { return false }
        let digits = directory.dropFirst(8).utf8
        return (1...6).contains(digits.count) && digits.first != 48 && digits.allSatisfy { (48...57).contains($0) }
    }

    public static func parse(_ data: Data) throws -> [BrowserProfile] {
        guard data.count <= maximumBytes,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { throw BrowserError.unavailable }
        return cache.compactMap { directory, value -> BrowserProfile? in
            guard validDirectory(directory), let info = value as? [String: Any] else { return nil }
            let name = (info["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let usable = !name.isEmpty && name.count <= 128 && name.rangeOfCharacter(from: .controlCharacters) == nil
            return BrowserProfile(directory: directory, name: usable ? name : directory)
        }.sorted { $0.directory.compare($1.directory, options: .numeric) == .orderedAscending }
    }
}
