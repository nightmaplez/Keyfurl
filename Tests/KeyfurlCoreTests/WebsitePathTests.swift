import Foundation
import XCTest
@testable import KeyfurlCore

final class WebsitePathTests: XCTestCase {
    private func resolve(_ entry: Entry, _ values: [QuerySource: String]) throws -> URL {
        let site = try QueryTemplate.website(entry)
        return try site.template.resolve(base: site.base, values: values)
    }

    func testCombinedSourcesEncodeOnceAndKeepStaticAuthorityQueryAndFragment() throws {
        let entry = Entry(name: "问题", kind: .website,
                          value: "HTTP://EXAMPLE.org:8080/a%20b/%7Binput%7D/{selection}/{input}-{clipboard}?x=1#q={input}",
                          key: "a", query: "q={selection}&again={clipboard}")
        XCTAssertEqual(entry.allQuerySources, [.selection, .input, .clipboard])
        XCTAssertEqual(entry.paletteDetail, "example.org · 剪贴板、选区、手输")
        let config = Config(menu: [entry])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        let url = try resolve(entry, [.selection: "/?#% 键", .input: "{selection}", .clipboard: "%2F"])
        let path = "/a%20b/%7Binput%7D/%2F%3F%23%25%20%E9%94%AE/%7Bselection%7D-%252F"
        XCTAssertEqual(url.path(percentEncoded: true), path)
        XCTAssertEqual(url.host(), "example.org")
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.port, 8080)
        XCTAssertEqual(url.query, "x=1&q=%2F%3F%23%25%20%E9%94%AE&again=%252F")
        XCTAssertEqual(url.fragment(percentEncoded: false), "q={input}")
        let preview = ImportPreview(config)
        XCTAssertEqual(preview.destinations.map(\.host), ["example.org"])
        XCTAssertEqual(preview.destinations.first?.sources, [.clipboard, .selection])
    }

    func testPathOnlyDoesNotReadEncodedTokensOrFragment() throws {
        let entry = Entry(kind: .website, value: "//example.org/{clipboard}/%7Binput%7D#{selection}")
        XCTAssertEqual(URLNormalizer.websiteValue("  //EXAMPLE.org:8443/{clipboard}/%7Binput%7D?x=1#fragment "),
                       "https://example.org:8443/{clipboard}/%7Binput%7D?x=1#fragment")
        XCTAssertEqual(entry.allQuerySources, [.clipboard])
        XCTAssertEqual(try resolve(entry, [.clipboard: "//alt.test/u?x=1#t"]).absoluteString,
                       "https://example.org/%2F%2Falt.test%2Fu%3Fx%3D1%23t/%7Binput%7D#%7Bselection%7D")
        XCTAssertThrowsError(try resolve(entry, [:]))
        XCTAssertThrowsError(try resolve(entry, [.clipboard: " \n"]))
        XCTAssertEqual(ImportPreview(Config(menu: [entry])).destinations.first?.sources, [.clipboard])
    }

    func testRejectsDynamicDotSegmentsAfterJoiningAllParts() throws {
        for (segment, input) in [("{input}", "."), ("{input}", ".."), (".{input}", "."), ("{input}.", "."),
                                 ("{input}{input}", "."), ("%2e{input}", "."), ("{input}%2E", "."),
                                 ("{selection}{clipboard}", ".")] {
            let entry = Entry(kind: .website, value: "example.org/safe/\(segment)/leaf")
            XCTAssertThrowsError(try resolve(entry, [.input: input, .selection: ".", .clipboard: "."]), segment) {
                guard case QueryError.dotSegment = $0 else { return XCTFail("应明确报告动态点段") }
            }
        }
    }

    func testBrowserDotSegmentRecognitionDoesNotDecodeUserPercentSignsTwice() throws {
        for encoded in [".", "..", "%2E", "%2e", ".%2e", "%2E.", "%2e%2E", "%2E%2e"] {
            XCTAssertTrue(QueryTemplate.isDotSegment(encoded), encoded)
        }
        let item = Entry(kind: .website, value: "example.org/safe/{selection}/leaf")
        for (input, encoded) in [("../y", "..%2Fy"), ("%2e", "%252e"), ("%2E%2e", "%252E%252e"), ("...", "..."), (".a", ".a")] {
            XCTAssertEqual(try resolve(item, [.selection: input]).absoluteString, "https://example.org/safe/\(encoded)/leaf")
        }
        let fixed = Entry(kind: .website, value: "example.org/./%2E%2E/a{input}", query: "q={input}")
        XCTAssertEqual(try resolve(fixed, [.input: ".."]).absoluteString, "https://example.org/./%2E%2E/a..?q=..")
    }

    func testMalformedLocationsAreRejectedInConfigAndEditing() throws {
        for raw in ["{input}://site.test/path", "http{input}://site.test/", "https://x.{input}.test/",
                    "https://{selection}@site.test/", "https://user:{clipboard}@site.test", "site.test:{input}/a",
                    "https://[::{input}]/", "https://site.test/{unknown}", "site.test/{input", "site.test/%{input}"] {
            XCTAssertNotNil(ConfigStore.targetIssue(for: Entry(kind: .website, value: raw)), raw)
            var edit = WebsiteAddressEdit()
            var entry = Entry(kind: .website, value: "old.test/{input}")
            XCTAssertNil(edit.update(raw, in: &entry))
            XCTAssertEqual(edit.invalid?.text, raw)
            XCTAssertEqual(entry.value, "")
            edit.restore(in: &entry)
            XCTAssertEqual(entry.value, "old.test/{input}")
        }
    }

    func testAddressKeepsPathAndConfirmsQueryReplacementWithCombinedSources() throws {
        var edit = WebsiteAddressEdit()
        var entry = Entry(kind: .website, value: "old.test/{input}", query: "q={selection}")
        let change = try XCTUnwrap(edit.update("new.test/{selection}?q={clipboard}#v", in: &entry))
        XCTAssertEqual(change.oldSources, [.input, .selection])
        XCTAssertEqual(change.newSources, [.selection, .clipboard])
        XCTAssertEqual(change.host, "new.test")
        XCTAssertEqual(change.candidate.value, "new.test/{selection}#v")
        XCTAssertEqual(entry.value, "old.test/{input}")
        XCTAssertNil(edit.update("new.test/{input}/{clipboard}", in: &entry))
        XCTAssertEqual(entry.value, "new.test/{input}/{clipboard}")
        XCTAssertEqual(entry.query, "q={selection}")
        XCTAssertNil(edit.update("{input}.test", in: &entry, draftRevision: 1))
        edit.restore(in: &entry)
        XCTAssertEqual(entry.value, "new.test/{input}/{clipboard}")
    }

    func testFinalByteLimitIncludesPathAndQuery() throws {
        let prefix = "https://a.test/"
        let entry = Entry(kind: .website, value: prefix + "{input}")
        let exact = String(repeating: "x", count: 16 * 1024 - prefix.utf8.count)
        XCTAssertEqual(try resolve(entry, [.input: exact]).absoluteString.utf8.count, 16 * 1024)
        XCTAssertThrowsError(try resolve(entry, [.input: exact + "x"]))
        XCTAssertThrowsError(try resolve(entry, [.input: String(repeating: "键", count: 2000)]))
        var combined = entry
        combined.query = "q={input}"
        XCTAssertThrowsError(try resolve(combined, [.input: String(exact.prefix(8192))]))
    }

    func testEmptySelectionFallbackUsesPathAndQueryOnlyForSingleSource() throws {
        var entry = Entry(kind: .website, value: "example.org/x/{selection}", query: "q={selection}")
        for query in [nil, "q={selection}", "q={input}"] {
            entry.query = query
            let (base, template) = try QueryTemplate.website(entry)
            let result = QueryFallback.selection(for: template, base: base, trusted: true, secureInput: false) { "" }
            if query == "q={input}" {
                guard case .unavailable = result else { return XCTFail("混合来源不能回退") }
            } else {
                guard case .prompt(let prompt) = result else { return XCTFail("空选区应回退") }
                XCTAssertEqual(prompt.host, "example.org")
                XCTAssertEqual(try prompt.resolve("a/b").absoluteString,
                               "https://example.org/x/a%2Fb" + (query == nil ? "" : "?q=a%2Fb"))
            }
        }
    }

    func testWorkspaceBlocksDynamicPathsInConfigurationAndExistingActions() throws {
        for source in QuerySource.allCases {
            let url = "https://site.test/x/" + source.token
            let action = Entry(name: "动态", kind: .website, value: url, key: "y")
            let config = Config(menu: [action])
            var workspace = Entry(name: "工作", kind: .workspace, key: "w")
            XCTAssertTrue(WorkspaceSelection().candidates(in: config).isEmpty)
            XCTAssertFalse(workspace.appendTargets(copying: [action.id], from: config))
            workspace.targets = [.init(kind: .website, value: url)]
            XCTAssertNotNil(ConfigStore.targetIssue(for: workspace))
            XCTAssertThrowsError(try ConfigStore.encoded(Config(menu: [workspace])))
            workspace.targets[0].value = "site.test/%7Binput%7D#q={selection}"
            XCTAssertNil(ConfigStore.targetIssue(for: workspace))
        }
    }
}
