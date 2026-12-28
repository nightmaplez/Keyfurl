import Foundation
import XCTest
import KeyfurlCore

final class QueryFallbackTests: XCTestCase {
    private func selection(_ query: String = "q={selection}", trusted: Bool = true, secureInput: Bool = false,
                           read: () -> String? = { "" }) throws -> QueryFallback.Selection {
        let base = try XCTUnwrap(URLNormalizer.normalize("Search.Example.org:8443/docs?lang=zh#top"))
        return QueryFallback.selection(for: try QueryTemplate(query), base: base, trusted: trusted,
                                       secureInput: secureInput, read: read)
    }

    func testEmptySelectionPromptsWithOnlyTheDestinationHost() throws {
        guard case .prompt(let fallback) = try selection() else { return XCTFail("空选区应允许手输") }
        XCTAssertEqual(fallback.host, "search.example.org")
    }

    func testDeniedAccessAndSecureInputPreventReadingOrPrompting() throws {
        for (trusted, secureInput) in [(false, false), (true, true)] {
            let result = try selection(trusted: trusted, secureInput: secureInput) {
                XCTFail("此时不能读取选区")
                return ""
            }
            guard case .denied = result else { return XCTFail("应保留授权或安全输入错误") }
        }
    }

    func testFailedReadAndSelectedWhitespaceDoNotConfirmAnEmptySelection() throws {
        for text in [nil, " \t\n"] {
            guard case .unavailable = try selection(read: { text }) else { return XCTFail("不能回退到手输") }
        }
    }

    func testMixedSourcesNeverPromptForMissingSelection() throws {
        for query in ["q={selection}&x={clipboard}", "q={input}{selection}", "q={clipboard}{selection}{input}"] {
            guard case .unavailable = try selection(query) else { return XCTFail(query) }
        }
    }

    func testExistingSelectionIsUsedUnchanged() throws {
        for query in ["q={selection}", "q={selection}&x={clipboard}"] {
            guard case .text(let text) = try selection(query, read: { " 查询 " }) else { return XCTFail(query) }
            XCTAssertEqual(text, " 查询 ")
        }
    }

    func testCancellationAndEmptySubmissionProduceNoURL() throws {
        guard case .prompt(let fallback) = try selection() else { return XCTFail("应允许手输") }
        for submission in [nil, "", " \t\n"] {
            XCTAssertThrowsError(try fallback.resolve(submission)) { XCTAssertTrue($0 is CancellationError) }
        }
    }

    func testSubmissionEncodesRepeatedSelectionAndPreservesDestination() throws {
        let result = try selection("q={selection}&type=doc&again={selection}")
        guard case .prompt(let fallback) = result else { return XCTFail("重复的选区仍是单一来源") }
        let url = try fallback.resolve("键 +&=#%{clipboard}")
        let encoded = "%E9%94%AE%20%2B%26%3D%23%25%7Bclipboard%7D"
        XCTAssertEqual(url.host(), fallback.host)
        XCTAssertEqual(url.absoluteString, "https://search.example.org:8443/docs?lang=zh&q=\(encoded)&type=doc&again=\(encoded)#top")
    }
}
