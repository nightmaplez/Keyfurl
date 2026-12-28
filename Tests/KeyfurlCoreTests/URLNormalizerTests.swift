import XCTest
import KeyfurlCore

final class URLNormalizerTests: XCTestCase {
    func testDefaultsToHTTPSAndPreservesCaseSensitiveParts() throws {
        let normalized = URLNormalizer.normalize("  Example.ORG/Docs?a=Key%20Furl&b=123#Intro\n")
        XCTAssertEqual(normalized?.absoluteString, "https://example.org/Docs?a=Key%20Furl&b=123#Intro")
        XCTAssertEqual(URLNormalizer.normalize("//example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(URLNormalizer.normalize("HTTP://EXAMPLE.COM/Z")?.absoluteString, "http://example.com/Z")
    }

    func testSupportsLocalServersAndExplicitPorts() throws {
        for address in ["localhost:8080/path", "127.0.0.1:3000", "[::1]:443", "example.com:8443"] {
            XCTAssertEqual(URLNormalizer.normalize(address)?.absoluteString, "https://" + address)
        }
        XCTAssertNotNil(URLNormalizer.normalize("https://intranet"))
    }

    func testInternationalDomainAndPathEncoding() throws {
        let url = try XCTUnwrap(URLNormalizer.normalize("例子.测试/文 档"))
        XCTAssertEqual(url.path(percentEncoded: false), "/文 档")
        XCTAssertEqual(url.host(), "xn--fsqu00a.xn--0zwm56d")
        XCTAssertEqual(URLNormalizer.normalize(url.absoluteString), url)
    }

    func testRejectsUnknownSchemesCredentialsAndMalformedHosts() throws {
        for invalid in [
            "", "  ", "https://", "https:///missing", "not a url", "/Users/example",
            "ssh://example.org", "file:///etc/hosts", "mailto:a@example.org", "javascript:alert(1)",
            "javascript:123", "data:text/html,bad", "https://user:pass@example.com",
            "https://example.com\\@other.org/", "https://a\nb", "http://invalid host/",
            "http://.example.org", "http://bad..org", "example.com:", "example.com:noport",
            "example.com:9999999999999999999999999", "example.com:65536", "example.com:0",
            "[1:2:3]", "999.999.999.999", "https://%2Fexample.org"
        ] {
            XCTAssertNil(URLNormalizer.normalize(invalid), invalid)
        }
    }
}
