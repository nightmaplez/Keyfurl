import Foundation
import os
import XCTest
@testable import KeyfurlCore

// 由测试逐个放行。即使收到取消，也能模拟传输稍后才退出的情况。
private actor SlowTransport {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    private var pending = [(host: String, result: CheckedContinuation<Data?, Never>)]()
    private(set) var urls = [URL]()
    private(set) var cancelled = [String]()
    private(set) var peak = 0

    func load(_ url: URL) async -> Data? {
        let host = url.host!
        urls.append(url)
        let data: Data? = await withCheckedContinuation { continuation in
            pending.append((host, continuation))
            peak = max(peak, pending.count)
        }
        if Task.isCancelled { cancelled.append(host) }
        return data
    }

    func finish(_ host: String, data: Data? = png) {
        guard let index = pending.firstIndex(where: { $0.host == host }) else { return XCTFail("没有在途请求 \(host)") }
        pending.remove(at: index).result.resume(returning: data)
    }

    func finishAll() {
        while let request = pending.popLast() { request.result.resume(returning: Self.png) }
    }
}

private func until(_ ready: () async -> Bool) async throws {
    while !(await ready()) {
        try Task.checkCancellation()
        await Task.yield()
    }
}

private struct Fixture {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let transport = SlowTransport()
    let cache: FaviconCache

    init() {
        cache = FaviconCache(directory: directory) { [transport] url in await transport.load(url) }
    }

    // 等入队完成再提交下一项，避免把 Task 的调度顺序当作 FIFO 顺序。
    func request(_ value: String) async throws -> Task<Data?, Never> {
        let host = URLNormalizer.normalize(value)!.host!
        let count = await cache.waiterCount(for: host)
        let task = Task { await cache.imageData(for: value) }
        try await until { await cache.waiterCount(for: host) == count + 1 }
        return task
    }

    func saturate() async throws -> [Task<Data?, Never>] {
        var active = [Task<Data?, Never>]()
        for index in 0..<12 { active.append(try await request("site\(index).test")) }
        try await until { await transport.urls.count == 12 }
        return active
    }
}

final class FaviconCacheTests: XCTestCase {
    private func withCache(_ body: @escaping (Fixture) async throws -> Void) {
        let done = expectation(description: "图标请求结束")
        let task = Task {
            let fixture = Fixture()
            defer {
                try? FileManager.default.removeItem(at: fixture.directory)
                done.fulfill()
            }
            do { try await body(fixture) } catch { XCTFail("\(error)") }
        }
        wait(for: [done], timeout: 10)
        task.cancel()
    }

    func testLegacyEmojiAndCustomImageNeverStartFaviconRequests() {
        withCache { fixture in
            let requests = OSAllocatedUnfairLock(initialState: [URL]())
            let cache = FaviconCache(directory: fixture.directory) { url in
                requests.withLock { $0.append(url) }
                return SlowTransport.png
            }
            let config = try ConfigStore.decode(versionFourJSON)
            var site = try XCTUnwrap(config.menu.first?.children.first)
            XCTAssertEqual(site.emoji, "👩🏽‍💻")
            let emoji = await cache.imageData(for: site)
            XCTAssertNil(emoji)
            site.customIcon = testIcon
            site.emoji = nil
            let image = await cache.imageData(for: site)
            XCTAssertNil(image)
            XCTAssertTrue(requests.withLock { $0.isEmpty })

            site.customIcon = nil
            let data = await cache.imageData(for: site)
            XCTAssertNotNil(data)
            XCTAssertEqual(requests.withLock { $0.map(\.absoluteString) }, ["https://example.test/favicon.ico"])
        }
    }

    func testSlowDownloadsDrainInOrderWithAtMostTwelveActiveHosts() {
        withCache { fixture in
            var tasks = try await fixture.saturate()
            let hosts = ["one.test", "two.test", "three.test"]
            for host in hosts { tasks.append(try await fixture.request(host)) }
            for (index, host) in hosts.enumerated() {
                await fixture.transport.finish("site\(index).test")
                try await until { await fixture.transport.urls.count >= 13 + index }
                let started = await fixture.transport.urls[12 + index]
                XCTAssertEqual(started.host, host)
            }
            await fixture.transport.finishAll()
            for task in tasks {
                let result = await task.value
                XCTAssertNotNil(result)
            }
            let peak = await fixture.transport.peak
            XCTAssertEqual(peak, 12)
        }
    }

    func testFullQueueRejectsOnlyNewHostsAndReusesCancelledSlot() {
        withCache { fixture in
            let active = try await fixture.saturate()
            var queued = [Task<Data?, Never>]()
            for index in 0..<ConfigStore.maximumEntries {
                queued.append(try await fixture.request("queued\(index).test"))
            }
            let overflow = await fixture.cache.imageData(for: "overflow.test")
            XCTAssertNil(overflow)
            let duplicate = try await fixture.request("http://QUEUED0.test/path")
            duplicate.cancel()
            _ = await duplicate.value
            let stillFull = await fixture.cache.imageData(for: "overflow.test")
            XCTAssertNil(stillFull)
            let last = queued.removeLast()
            last.cancel()
            _ = await last.value
            queued.append(try await fixture.request("overflow.test"))
            for task in queued { task.cancel() }
            for task in queued { _ = await task.value }
            await fixture.transport.finishAll()
            for task in active { _ = await task.value }
            let urls = await fixture.transport.urls
            XCTAssertEqual(urls.count, 12)
        }
    }

    func testQueuedCancellationSkipsHostAndPreservesOtherWaiters() {
        withCache { fixture in
            let active = try await fixture.saturate()
            let skipped = try await fixture.request("skip.test")
            let first = try await fixture.request("shared.test")
            let second = try await fixture.request("https://shared.test/other")
            skipped.cancel()
            first.cancel()
            // 立即释放名额，不等取消回调处理完毕。
            await fixture.transport.finish("site0.test")
            let skippedData = await skipped.value
            let firstData = await first.value
            XCTAssertNil(skippedData)
            XCTAssertNil(firstData)
            try await until { await fixture.transport.urls.count == 13 }
            let next = await fixture.transport.urls.last
            XCTAssertEqual(next?.host, "shared.test")
            await fixture.transport.finishAll()
            let result = await second.value
            XCTAssertNotNil(result)
            for task in active { _ = await task.value }
        }
    }

    func testSharedDownloadSurvivesPartialCancellationAndPopulatesDiskCache() {
        withCache { fixture in
            let first = try await fixture.request("http://EXAMPLE.test:8000/private/{clipboard}?q=secret#{selection}")
            try await until { await fixture.transport.urls.count == 1 }
            let second = try await fixture.request("example.test/page")
            first.cancel()
            let cancelled = await first.value
            XCTAssertNil(cancelled)
            await fixture.transport.finish("example.test")
            let data = await second.value
            XCTAssertNotNil(data)
            let cached = await fixture.cache.imageData(for: "example.test")
            XCTAssertEqual(cached, data)
            let urls = await fixture.transport.urls
            let cancellations = await fixture.transport.cancelled
            XCTAssertEqual(urls.map(\.absoluteString), ["https://example.test/favicon.ico"])
            XCTAssertTrue(cancellations.isEmpty)
        }
    }

    func testLastCancellationReleasesSlotAfterExitAndDoesNotPoisonRetry() {
        withCache { fixture in
            let active = try await fixture.saturate()
            let next = try await fixture.request("next.test")
            active[0].cancel()
            let cancelled = await active[0].value
            XCTAssertNil(cancelled)
            let retry = try await fixture.request("site0.test")
            await fixture.transport.finish("site0.test", data: nil)
            try await until { await fixture.transport.urls.count >= 13 }
            let started = await fixture.transport.urls.last
            XCTAssertEqual(started?.host, "next.test")
            await fixture.transport.finish("next.test")
            try await until { await fixture.transport.urls.count == 14 }
            await fixture.transport.finishAll()
            let retried = await retry.value
            XCTAssertNotNil(retried)
            _ = await next.value
            for task in active { _ = await task.value }
            let cancellations = await fixture.transport.cancelled
            let peak = await fixture.transport.peak
            XCTAssertEqual(cancellations, ["site0.test"])
            XCTAssertEqual(peak, 12)
        }
    }

    func testImmediateRetryWithSpareCapacitySurvivesCancelledDownloadExiting() {
        withCache { fixture in
            let first = try await fixture.request("retry.test")
            try await until { await fixture.transport.urls.count == 1 }
            first.cancel()
            let cancelled = await first.value
            XCTAssertNil(cancelled)

            // 旧传输仍在等待退出时，同站重试应能占用另一个空位。
            let retry = try await fixture.request("retry.test/page")
            try await until { await fixture.transport.urls.count == 2 }
            let peak = await fixture.transport.peak
            XCTAssertEqual(peak, 2)
            await fixture.transport.finish("retry.test", data: nil)
            try await until { await fixture.transport.cancelled == ["retry.test"] }
            await fixture.transport.finish("retry.test")
            let data = await retry.value
            XCTAssertNotNil(data)
        }
    }

    func testFailureCooldownEvictsOnlyOldestHost() {
        withCache { fixture in
            for index in 0...128 {
                let host = "failed\(index).test"
                let task = try await fixture.request(host)
                try await until { await fixture.transport.urls.count == index + 1 }
                await fixture.transport.finish(host, data: nil)
                let result = await task.value
                XCTAssertNil(result)
            }
            let cooled = await fixture.cache.imageData(for: "failed1.test/other")
            XCTAssertNil(cooled)
            let retry = try await fixture.request("failed0.test")
            try await until { await fixture.transport.urls.count == 130 }
            await fixture.transport.finish("failed0.test")
            let data = await retry.value
            XCTAssertNotNil(data)
        }
    }
}
