import Foundation

/// 只在用户请求时检查公开发行版。当前版本只用于本机比较。
public enum UpdateCheck: Equatable, Sendable {
    case current
    case available(version: String, page: URL)
    case failed(Failure)

    public enum Failure: Equatable, Sendable {
        case network, rateLimited, noRelease, invalidRelease, unavailable
    }

    public static let releasesPage = URL(string: "https://github.com/nightmaplez/Keyfurl/releases")!
    private static let endpoint = URL(string: "https://api.github.com/repos/nightmaplez/Keyfurl/releases/latest")!
    private static let limit = 256 * 1024

    private struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease
        }
    }

    public static func check(currentVersion: String) async -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint)
        request.setValue("Keyfurl", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse, http.url == endpoint else { return .failed(.unavailable) }
            if let failure = failure(for: http.statusCode) { return .failed(failure) }
            guard response.expectedContentLength <= limit else { return .failed(.invalidRelease) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return .failed(.invalidRelease) }
                data.append(byte)
            }
            return compare(data, currentVersion: currentVersion)
        } catch {
            return .failed(.network)
        }
    }

    static func failure(for status: Int) -> Failure? {
        switch status {
        case 200: nil
        case 403, 429: .rateLimited
        case 404: .noRelease
        default: .unavailable
        }
    }

    static func compare(_ data: Data, currentVersion: String) -> Self {
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease else { return .failed(.invalidRelease) }
        let tag = release.tagName
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard let latest = components(version), let current = components(currentVersion) else {
            return .failed(.invalidRelease)
        }
        guard current.lexicographicallyPrecedes(latest) else { return .current }
        // 仅使用校验过的标签构造项目内链接，忽略返回的网页地址、正文和下载链接。
        return .available(version: version, page: releasesPage.appendingPathComponent("tag").appendingPathComponent(tag))
    }

    private static func components(_ version: String) -> [UInt]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers = [UInt]()
        for part in parts {
            guard let number = UInt(part), String(number) == part else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
