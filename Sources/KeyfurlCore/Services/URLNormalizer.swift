import Foundation

public enum URLNormalizer {
    public static func normalize(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"), text.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }

        // 不直接采用 URL.scheme。像 example.org:8080 这样的主机与端口会被误读为协议。
        let prefix = text.prefix(8).lowercased()
        let hasScheme = prefix.hasPrefix("https://") || prefix.hasPrefix("http://")
        let full = hasScheme ? text : (text.hasPrefix("//") ? "https:" : "https://") + text
        let authority = full.dropFirst(full.prefix(8).lowercased() == "https://" ? 8 : 7)
            .prefix(while: { !"/?#".contains($0) })
        guard !authority.isEmpty, !authority.hasSuffix(":"), !authority.contains("@"),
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
        return parts.url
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
