import CryptoKit
import Foundation
import ImageIO
import os

private final class IconPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let valid = request.url?.scheme == "https" && request.url?.host == task.originalRequest?.url?.host
        completionHandler(valid ? request : nil)
    }
}

public actor FaviconCache {
    public static let shared = FaviconCache(
        directory: URL.cachesDirectory.appending(path: "Keyfurl/Favicons", directoryHint: .isDirectory)
    ) { url in await download(url) }

    private struct Waiter {
        let result: CheckedContinuation<Data?, Never>
        let cancelled: OSAllocatedUnfairLock<Bool>
        var isCancelled: Bool { cancelled.withLock { $0 } }
    }

    private struct Request {
        var waiters = [UUID: Waiter]()
        var task: Task<Void, Never>?
        var isNeeded: Bool { waiters.values.contains { !$0.isCancelled } }
    }

    private let directory: URL
    private let load: @Sendable (URL) async -> Data?
    private var requests = [String: Request]()
    private var queue = [String]()
    private var active = 0
    private var failures = [String: Date]()
    private static let policy = IconPolicy()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()
    private static let limit = 256 * 1024

    init(directory: URL, load: @escaping @Sendable (URL) async -> Data?) {
        self.directory = directory
        self.load = load
    }

    // 只有使用自动图标的网站才允许访问缓存和网络。
    public func imageData(for entry: Entry) async -> Data? {
        guard entry.kind == .website, entry.emoji == nil, entry.customIcon == nil else { return nil }
        return await imageData(for: entry.value)
    }

    func imageData(for value: String) async -> Data? {
        guard !Task.isCancelled, let host = URLNormalizer.normalize(value)?.host else { return nil }
        if let date = failures[host], date.timeIntervalSinceNow > -600 { return nil }
        let id = UUID()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let data: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                if requests[host] == nil {
                    // 队列可容纳一整份配置。满时拒绝新主机，已排队或在途的主机仍可合并。
                    guard queue.count < ConfigStore.maximumEntries else { return continuation.resume(returning: nil) }
                    queue.append(host)
                }
                requests[host, default: Request()].waiters[id] = Waiter(result: continuation, cancelled: cancelled)
                startNext()
            }
        } onCancel: {
            // 先同步标记。清理任务回到 actor 前，队头可能已获得空位。
            cancelled.withLock { $0 = true }
            Task { await self.cancel(host, id: id) }
        }
        return Task.isCancelled ? nil : data
    }

    func waiterCount(for host: String) -> Int {
        requests[host]?.waiters.count ?? 0
    }

    private func cancel(_ host: String, id: UUID) {
        guard let waiter = requests[host]?.waiters.removeValue(forKey: id) else { return }
        waiter.result.resume(returning: nil)
        guard waiterCount(for: host) == 0 else { return }
        if let task = requests.removeValue(forKey: host)?.task {
            task.cancel()
        } else {
            queue.removeAll { $0 == host }
        }
    }

    private func startNext() {
        guard active < 12, !queue.isEmpty else { return }
        let host = queue.removeFirst()
        active += 1
        requests[host]?.task = Task { await run(host) }
    }

    private func run(_ host: String) async {
        // 取消后等传输退出再让出名额。旧任务不能移除同主机的新请求或写入失败冷却。
        defer {
            active -= 1
            startNext()
        }
        guard !Task.isCancelled else { return }
        let data = requests[host]?.isNeeded == true ? await fetch(host) : nil
        guard !Task.isCancelled, let request = requests.removeValue(forKey: host) else { return }
        if data == nil, request.isNeeded {
            failures[host] = Date()
            if failures.count > 128, let oldest = failures.min(by: { $0.value < $1.value }) {
                failures[oldest.key] = nil
            }
        }
        for waiter in request.waiters.values { waiter.result.resume(returning: data) }
    }

    private func fetch(_ host: String) async -> Data? {
        let key = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(key + ".png")
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        if let date = values?.contentModificationDate, date.timeIntervalSinceNow > -604800,
           let size = values?.fileSize, size <= Self.limit, let data = try? Data(contentsOf: file) { return data }

        // 仅请求目标站点的标准图标，不发送用户网址中的路径、查询参数、凭据或第三方请求。
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/favicon.ico"
        guard let url = components.url, let data = await load(url), !Task.isCancelled,
              let png = thumbnail(data) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: file, options: .atomic)
        trim()
        return png
    }

    private static func download(_ url: URL) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(from: url, delegate: policy)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= limit else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }

    private func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["com.microsoft.ico", "public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"].contains(type)
        else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 128]
        let buffer = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? buffer as Data : nil
    }

    private func trim() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > 128 else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(128) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
