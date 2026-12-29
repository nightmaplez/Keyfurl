import Foundation
import XCTest
@testable import KeyfurlCore

final class UpdateCheckTests: XCTestCase {
    private func compare(_ tag: String, current: String = "1.0.1", draft: Bool = false, prerelease: Bool = false) throws -> UpdateCheck {
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "html_url": "https://example.org/untrusted"
        ])
        return UpdateCheck.compare(data, currentVersion: current)
    }

    func testNumericVersionsAndFixedReleaseDestination() throws {
        XCTAssertEqual(try compare("v1.10.0", current: "1.9.9"), .available(version: "1.10.0",
            page: URL(string: "https://github.com/nightmaplez/Keyfurl/releases/tag/v1.10.0")!))
        XCTAssertEqual(try compare("2.0.0", current: "1.99.99"), .available(version: "2.0.0",
            page: URL(string: "https://github.com/nightmaplez/Keyfurl/releases/tag/2.0.0")!))
        XCTAssertEqual(try compare("v1.0.1"), .current)
        XCTAssertEqual(try compare("v1.0.9", current: "1.0.10"), .current)
    }

    func testInvalidTagsAndUnpublishedReleasesAreNeverOffered() throws {
        for tag in ["", "v", "v1", "v1.0", "v1.2.3.4", "v1..3", "v1.02.3", "v1.2.-1", "v1.2.+3",
                    "v2.0.0-beta", "v2.0.0/path", "v2.0.0?url=bad", "v2.0.0#bad", "v2.0.0\n", "vv2.0.0"] {
            XCTAssertEqual(try compare(tag), .failed(.invalidRelease), tag)
        }
        XCTAssertEqual(try compare("v2.0.0", draft: true), .failed(.invalidRelease))
        XCTAssertEqual(try compare("v2.0.0", prerelease: true), .failed(.invalidRelease))
        XCTAssertEqual(try compare("v2.0.0", current: "invalid"), .failed(.invalidRelease))
        for text in ["<html>", "{}", #"{"tag_name":"v2.0.0"}"#] {
            XCTAssertEqual(UpdateCheck.compare(Data(text.utf8), currentVersion: "1.0.1"), .failed(.invalidRelease))
        }
    }

    func testHTTPResponsesDoNotReportFalseSuccess() {
        XCTAssertNil(UpdateCheck.failure(for: 200))
        XCTAssertEqual(UpdateCheck.failure(for: 404), .noRelease)
        XCTAssertEqual(UpdateCheck.failure(for: 403), .rateLimited)
        XCTAssertEqual(UpdateCheck.failure(for: 429), .rateLimited)
        XCTAssertEqual(UpdateCheck.failure(for: 301), .unavailable)
        XCTAssertEqual(UpdateCheck.failure(for: 503), .unavailable)
    }

    func testLocalizedUpdateLabelsPreserveVersion() {
        let version = "1.10.2"
        XCTAssertEqual(InterfaceLanguage.english.text("检查更新…"), "Check for Updates…")
        XCTAssertEqual(InterfaceLanguage.english.text("发现新版本 Keyfurl \(version)"), "Keyfurl 1.10.2 Is Available")
        XCTAssertEqual(InterfaceLanguage.chinese.text("发现新版本 Keyfurl \(version)"), "发现新版本 Keyfurl 1.10.2")
    }
}
