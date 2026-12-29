import Foundation

public enum URLNormalizer {
    public static func normalize(_ raw: String) -> URL? {
        address(raw)?.url
    }

    /// 只规范化固定部分。把路径模板交给 URL.absoluteString 会将花括号变成静态转义。
    public static func websiteValue(_ raw: String) -> String? {
        guard let (url, path) = address(raw) else { return nil }
        guard path.contains("{"), var origin = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        let suffix = (origin.percentEncodedQuery.map { "?" + $0 } ?? "")
            + (origin.percentEncodedFragment.map { "#" + $0 } ?? "")
        origin.path = ""
        origin.query = nil
        origin.fragment = nil
        return origin.string.map { $0 + path + suffix }
    }

    static func fixedHost(_ raw: String) -> String? { address(raw)?.url.host() }

    /// 在 Foundation 编码花括号前保留原始路径。已编码的 %7B 和片段永远不是模板。
    static func address(_ raw: String) -> (url: URL, path: String)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"), text.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }

        // 不直接采用 URL.scheme。像 example.org:8080 这样的主机与端口会被误读为协议。
        let prefix = text.prefix(8).lowercased()
        let hasScheme = prefix.hasPrefix("https://") || prefix.hasPrefix("http://")
        let full = hasScheme ? text : (text.hasPrefix("//") ? "https:" : "https://") + text
        let remainder = full.unicodeScalars.dropFirst(full.prefix(8).lowercased() == "https://" ? 8 : 7)
        let authority = remainder.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.isEmpty, authority.last != ":", !authority.contains("@"),
              !authority.contains("{"), !authority.contains("}"),
              var parts = URLComponents(string: full),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil,
              let host = parts.encodedHost?.lowercased(), !host.isEmpty,
              validHost(host, explicitScheme: hasScheme) else { return nil }
        // 端口溢出时 URLComponents.port 也会是 nil，必须区分“没写端口”和“端口非法”。
        if authority.last != "]", authority.contains(":") {
            guard let port = parts.port, (1...65535).contains(port) else { return nil }
        }
        parts.scheme = scheme
        parts.encodedHost = host
        guard let url = parts.url else { return nil }
        let path = remainder[authority.endIndex...].prefix { $0 != "?" && $0 != "#" }
        return (url, String(path))
    }

    private static func validHost(_ host: String, explicitScheme: Bool) -> Bool {
        if host.first == "[", host.last == "]" {
            var address = in6_addr()
            return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1
        }
        if host == "localhost" { return true }
        if host.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) {
            var address = in_addr()
            return inet_pton(AF_INET, host, &address) == 1
        }
        // 国际域名经 URLComponents 转为 ASCII 后再按 DNS 标签检查。
        let domain = host.last == "." ? host.dropLast() : host[...]
        guard domain.utf8.count <= 253, explicitScheme || domain.contains(".") else { return false }
        return domain.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
