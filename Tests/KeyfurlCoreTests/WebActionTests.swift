import Foundation
import XCTest
import KeyfurlCore

final class WebActionTests: XCTestCase {
    func testAddressEditingNeverExtractsTokensFromFragments() throws {
        for address in ["https://example.org/#/search?q={clipboard}", "example.org/?lang=zh#?q={selection}",
                        "example.org/#?q={input}#detail", "example.org/#\u{FE0F}?a={clipboard}"] {
            var draft = Entry(kind: .website)
            XCTAssertNil(try draft.updateWebsiteAddress(address))
            XCTAssertEqual(draft.value, address)
            XCTAssertNil(draft.query)
            XCTAssertNil(ConfigStore.targetIssue(for: draft))
        }
    }

    func testAddressEditingExtractsOnlyRealQueryAndPreservesExistingTemplate() throws {
        var draft = Entry(kind: .website)
        XCTAssertNil(try draft.updateWebsiteAddress("example.org/p%23?q={input}&lang=zh#/search?q={clipboard}"))
        XCTAssertEqual(draft.value, "example.org/p%23#/search?q={clipboard}")
        let template = try QueryTemplate(XCTUnwrap(draft.query))
        XCTAssertEqual(template.sources, [.input])
        let result = try template.resolve(base: draft.value, values: [.input: "a&b"])
        XCTAssertEqual(result.query, "q=a%26b&lang=zh")
        XCTAssertEqual(result.fragment(percentEncoded: false), "/search?q={clipboard}")
        XCTAssertNil(try draft.updateWebsiteAddress("example.org/?fixed=1#more"))
        XCTAssertEqual(draft.value, "example.org/?fixed=1#more")
        XCTAssertEqual(draft.query, "q={input}&lang=zh")
    }

    func testCancellingTemplateReplacementLeavesEntireDraftUnchanged() throws {
        let original = Entry(name: "草稿", kind: .website, value: "old.example/?fixed=1#old", key: "s",
                             browser: .chrome, browserProfile: "Default", query: "q={clipboard}")
        var draft = original
        let change = try XCTUnwrap(draft.updateWebsiteAddress("https://NEW.example/find?q={input}#anchor"))
        XCTAssertEqual(change.host, "new.example")
        XCTAssertEqual(change.oldSources, [.clipboard])
        XCTAssertEqual(change.newSources, [.input])
        // 取消只丢弃候选，原草稿始终可用。
        XCTAssertEqual(draft, original)
    }

    func testReplacingClipboardTemplateKeepsNewParametersAndFragmentOnlyOnce() throws {
        var draft = Entry(kind: .website, value: "old.example/?fixed=1", query: "q={clipboard}&lang=en")
        let address = "https://new.example/find?lang=zh%20CN&q={input}&mode=all#anchor?q={selection}"
        let change = try XCTUnwrap(draft.updateWebsiteAddress(address))
        draft = change.candidate
        XCTAssertEqual(draft.value, "https://new.example/find#anchor?q={selection}")
        XCTAssertEqual(draft.query, "lang=zh%20CN&q={input}&mode=all")
        XCTAssertNil(ConfigStore.targetIssue(for: draft))
        let template = try QueryTemplate(XCTUnwrap(draft.query))
        XCTAssertEqual(template.sources, [.input])
        let result = try template.resolve(base: draft.value, values: [.input: "a&b"])
        XCTAssertEqual(result.query, "lang=zh%20CN&q=a%26b&mode=all")
        XCTAssertEqual(result.fragment(percentEncoded: false), "anchor?q={selection}")
    }

    func testReplacingInputAndSelectionWithClipboardUsesOnlyNewSource() throws {
        var draft = Entry(kind: .website, value: "old.example", query: "q={input}&extra={selection}")
        let change = try XCTUnwrap(draft.updateWebsiteAddress("new.example/find?q={clipboard}#anchor"))
        XCTAssertEqual(change.oldSources, [.input, .selection])
        XCTAssertEqual(change.newSources, [.clipboard])
        draft = change.candidate
        let template = try QueryTemplate(XCTUnwrap(draft.query))
        XCTAssertEqual(template.sources, [.clipboard])
        let result = try template.resolve(base: draft.value, values: [.clipboard: "fixture"])
        XCTAssertEqual(result.absoluteString, "https://new.example/find?q=fixture#anchor")
    }

    func testStaticAddressesAndEncodedTokensPreserveExistingTemplateWithoutPrompt() throws {
        var draft = Entry(kind: .website, query: "q={selection}")
        for address in ["new.example/find?lang=zh&mode=all", "new.example/?literal=%7Binput%7D",
                        "new.example/?literal=%7binpt%7d", "new.example/#/find?q={clipboard}",
                        "new.example/?fixed=1#?q={input}", "new.example/?fixed=1#fragment?term={inpt}",
                        "new.example/path/%7Bliteral%7D?fixed=1#fragment}"] {
            XCTAssertNil(try draft.updateWebsiteAddress(address))
            XCTAssertEqual(draft.value, address)
            XCTAssertEqual(draft.query, "q={selection}")
        }
    }

    func testMatchingSourcesSkipConfirmationOnlyForIdenticalTemplates() throws {
        var draft = Entry(kind: .website, value: "old.example", query: "q={input}")
        XCTAssertNil(try draft.updateWebsiteAddress("new.example/?q={input}#title"))
        XCTAssertEqual(draft.value, "new.example/#title")
        XCTAssertEqual(draft.query, "q={input}")
        let change = try XCTUnwrap(draft.updateWebsiteAddress("new.example/?term={input}#title"))
        XCTAssertEqual(change.candidate.query, "term={input}")
        XCTAssertEqual(draft.query, "q={input}")
    }

    func testMalformedDynamicAddressesNeverMoveClipboardTemplateToNewHost() throws {
        let original = Entry(kind: .website, value: "old.example/search#old", query: "q={clipboard}")
        var draft = original
        for address in ["https://new.example/find?q={input}&debug", "new.example/?{selection}=word",
                        "new.example/?q={clipboard}&bad={unknown}#title", "new.example/{inpt}?debug",
                        "https:///find?q={input}"] {
            XCTAssertThrowsError(try draft.updateWebsiteAddress(address), address)
            XCTAssertEqual(draft, original, address)
        }
    }

    func testRawQueryBracesRequireValidPlaceholdersBeforeChangingTheDraft() throws {
        for query in ["q={clipboard}", nil] {
            let original = Entry(name: "搜索", kind: .website, value: "old.example/#old", key: "s",
                                 browser: .safari, query: query)
            var draft = original
            for term in ["{inpt}", "{Input}", "{input", "input}", "{", "}", "%7Binput}", "{input%7D"] {
                let address = "new.example/find?term=\(term)#?q={input}"
                XCTAssertThrowsError(try draft.updateWebsiteAddress(address), address)
                XCTAssertEqual(draft, original, address)
            }
        }
    }

    func testInvalidAddressEditBlocksUseOfPartialHostAndRestoresOriginalDraft() throws {
        let original = Entry(name: "草稿", kind: .website, value: "old.example/?fixed=1", query: "q={clipboard}")
        var draft = original
        var edit = WebsiteAddressEdit()
        let prefix = "new.example/find?term="
        XCTAssertNil(edit.update(prefix, in: &draft))
        for term in ["{", "{in", "{input", "{inpt}", "{Input}"] {
            let text = prefix + term
            XCTAssertNil(edit.update(text, in: &draft))
            XCTAssertEqual(edit.invalid?.text, text)
            XCTAssertTrue(try XCTUnwrap(edit.invalid).message.contains("{input}"))
            XCTAssertNotNil(ConfigStore.targetIssue(for: draft))
            XCTAssertEqual(draft.query, original.query)
        }
        edit.restore(in: &draft)
        XCTAssertNil(edit.invalid)
        XCTAssertEqual(draft, original)

        // 一次粘贴后可以直接修正，取消替换也不会留下空网址或新主机。
        XCTAssertNil(edit.update(prefix + "{inpt}", in: &draft))
        XCTAssertNotNil(ConfigStore.targetIssue(for: draft))
        let replacement = try XCTUnwrap(edit.update(prefix + "{input}", in: &draft))
        XCTAssertNil(edit.invalid)
        XCTAssertEqual(replacement.host, "new.example")
        XCTAssertEqual(replacement.newSources, [.input])
        XCTAssertEqual(draft, original)
    }

    func testSavingWithAddressFocusedRebasesRestoreAndCancelledReplacement() throws {
        let original = Entry(kind: .website, value: "https://a.example", query: "q={clipboard}")
        for token in ["{inpt}", "{input}"] {
            var draft = original
            var edit = WebsiteAddressEdit()
            XCTAssertNil(edit.update("https://b.example", in: &draft, draftRevision: 1))
            // ⌘S 成功，地址本身无需规范化，输入框和编辑会话都没有重建。
            let saved = draft
            XCTAssertEqual(saved.value, "https://b.example")
            let prefix = "https://c.example/find?term="
            XCTAssertNil(edit.update(prefix, in: &draft, draftRevision: 2))
            let change = edit.update(prefix + token, in: &draft, draftRevision: 2)
            if token == "{inpt}" {
                XCTAssertNil(change)
                XCTAssertNotNil(edit.invalid)
                edit.restore(in: &draft)
            } else {
                // 取消替换只丢弃候选。
                XCTAssertEqual(try XCTUnwrap(change).host, "c.example")
            }
            XCTAssertEqual(draft, saved)
        }
    }

    func testTypingThroughSavedAddressPreservesUnsavedDraftOnRestoreAndCancel() throws {
        let saved = Entry(kind: .website, value: "https://a.example", query: "q={clipboard}")
        var original = saved
        original.value += "/path"
        for token in ["{inpt}", "{input}"] {
            var draft = original
            var edit = WebsiteAddressEdit()
            // 同一次编辑中删除 /path 会经过已保存的网址，但没有发生保存。
            for text in [saved.value, saved.value + "?q=", saved.value + "?q={in"] {
                XCTAssertNil(edit.update(text, in: &draft, draftRevision: 1))
            }
            let change = edit.update(saved.value + "?q=" + token, in: &draft, draftRevision: 1)
            if token == "{inpt}" {
                XCTAssertNil(change)
                XCTAssertNotNil(edit.invalid)
                edit.restore(in: &draft)
            } else {
                XCTAssertEqual(try XCTUnwrap(change).candidate.query, "q={input}")
            }
            XCTAssertEqual(draft, original)
        }
    }

    func testExplicitReloadRebasesEvenWhenAddressTextDoesNotChange() {
        let saved = Entry(kind: .website, value: "https://a.example", query: "q={clipboard}")
        var draft = saved
        draft.value += "/path"
        var edit = WebsiteAddressEdit()
        XCTAssertNil(edit.update(saved.value, in: &draft, draftRevision: 1))
        // 重新载入同一条目，虽然文字没变，旧的 /path 也不应再恢复。
        draft = saved
        XCTAssertNil(edit.update(saved.value + "?q={inpt}", in: &draft, draftRevision: 2))
        XCTAssertNotNil(edit.invalid)
        edit.restore(in: &draft)
        XCTAssertEqual(draft, saved)
    }

    func testTypingCompleteAddressExtractsTemplateAndConfirmsOnlyAtClosingBrace() throws {
        let address = "new.example/find?lang=zh&term={input}"
        for query in ["q={clipboard}", nil] {
            let original = Entry(kind: .website, value: "old.example", query: query)
            var draft = original
            var edit = WebsiteAddressEdit()
            var text = ""
            for character in address.dropLast() {
                text.append(character)
                XCTAssertNil(edit.update(text, in: &draft))
                if text.contains("{") { XCTAssertNotNil(ConfigStore.targetIssue(for: draft)) }
            }
            let replacement = edit.update(address, in: &draft)
            XCTAssertNil(edit.invalid)
            if query != nil {
                XCTAssertEqual(draft, original)
                draft = try XCTUnwrap(replacement).candidate
            } else {
                XCTAssertNil(replacement)
            }
            XCTAssertEqual(draft.value, "new.example/find")
            XCTAssertEqual(draft.query, "lang=zh&term={input}")
            let template = try QueryTemplate(XCTUnwrap(draft.query))
            let url = try template.resolve(base: draft.value, values: [.input: "ok"])
            XCTAssertEqual(url.absoluteString, "https://new.example/find?lang=zh&term=ok")
        }
    }

    func testStoredV4AddressWithLiteralBracesStillRoundTrips() throws {
        let item = Entry(name: "搜索", kind: .website, value: "example.org/?term={inpt}", key: "s",
                         query: "q={clipboard}")
        let config = Config(menu: [item])
        var old = config
        old.schemaVersion = 4
        XCTAssertEqual(try ConfigStore.decode(JSONEncoder().encode(old)), config)
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
    }

    func testAddressRejectsMultipleSourcesButAllowsRepeatedUseOfOneSource() throws {
        let original = Entry(kind: .website, value: "old.example", query: "q={clipboard}")
        var draft = original
        XCTAssertThrowsError(try draft.updateWebsiteAddress("new.example/?a={input}&b={clipboard}"))
        XCTAssertEqual(draft, original)
        let change = try XCTUnwrap(draft.updateWebsiteAddress("new.example/?a={input}&b={input}"))
        XCTAssertEqual(change.newSources, [.input])
        XCTAssertEqual(change.candidate.query, "a={input}&b={input}")
    }

    func testInvalidExistingTemplateBlocksDynamicAddressChange() throws {
        let original = Entry(kind: .website, value: "old.example", query: "q={clipboard}&debug")
        var draft = original
        XCTAssertThrowsError(try draft.updateWebsiteAddress("https://new.example/find?q={selection}"))
        XCTAssertEqual(draft, original)
    }

    func testQueryEncodesValuesAndPreservesBaseQueryAndFragment() throws {
        let template = try QueryTemplate("q={input}&source={clipboard}&word=前{selection}后")
        XCTAssertEqual(template.sources, [.clipboard, .selection, .input])
        let url = try template.resolve(base: "example.org/Docs?lang=zh%20CN#title", values: [
            .input: "a+b &/?=#%'\n", .clipboard: "{selection}", .selection: "键"
        ])
        XCTAssertEqual(url.absoluteString, "https://example.org/Docs?lang=zh%20CN&q=a%2Bb%20%26%2F%3F%3D%23%25%27%0A&source=%7Bselection%7D&word=%E5%89%8D%E9%94%AE%E5%90%8E#title")
    }

    func testManualQuerySourcesIgnoreEncodedLiteralsAndDeduplicateMixedTokens() throws {
        let manual = try QueryTemplate("q={input}{input}&literal=%7Bclipboard%7D%7Bselection%7D")
        XCTAssertEqual(manual.sources, [.input])
        let mixed = try QueryTemplate("q={selection}{input}{clipboard}&again={clipboard}{selection}{input}")
        XCTAssertEqual(mixed.sources, [.input, .clipboard, .selection])
        let url = try mixed.resolve(base: "example.org", values: [.input: "A", .selection: "B", .clipboard: "C"])
        XCTAssertEqual(url.query, "q=BAC&again=CBA")
    }

    func testRepeatedSourceHasNoRecursiveExpansionOrAuthorityInjection() throws {
        let template = try QueryTemplate("first={input}&last={input}")
        let payload = "https://other.test?x=1&action={clipboard}#frag"
        let url = try template.resolve(base: "HTTP://localhost:8800/search", values: [.input: payload])
        XCTAssertEqual(url.host, "localhost")
        XCTAssertEqual(url.port, 8800)
        XCTAssertEqual(url.scheme, "http")
        XCTAssertNil(url.fragment)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.value), [payload, payload])
        XCTAssertThrowsError(try template.resolve(base: "javascript:alert(1)", values: [.input: payload]))
    }

    func testEncodedLiteralAndRawInputUseDifferentEncodingRules() throws {
        let template = try QueryTemplate("q=%22{input}%22&lang=zh%20CN")
        let url = try template.resolve(base: "example.org", values: [.input: "%2B+&a=b"])
        XCTAssertEqual(url.absoluteString, "https://example.org?q=%22%252B%2B%26a%3Db%22&lang=zh%20CN")
    }

    func testTemplateRejectsUnknownUnbalancedOrNonValuePlaceholders() throws {
        for text in ["", "q=fixed", "q={shell}", "{input}=a", "q={{input}}", "q={input", "q={input}}",
                     "q={clipBoard}", "q={input}#x", "q={input}&", "q={input}\na", "q={input}&=1", "q={input}?"] {
            XCTAssertThrowsError(try QueryTemplate(text), text)
        }
        let template = try QueryTemplate("q={clipboard}")
        for value in ["", " \n\t", String(repeating: "键", count: 4000)] {
            XCTAssertThrowsError(try template.resolve(base: "example.org", values: [.clipboard: value]))
        }
        XCTAssertThrowsError(try template.resolve(base: "example.org", values: [:]))
    }

    func testBrowserProfileParsingFiltersDirectoryNamesAndSortsNaturally() throws {
        let data = Data(#"{"profile":{"info_cache":{"Default":{"name":"个人"},"Profile 10":{"name":"十"},"Profile 2":{"name":"工作"},"../Bad":{},"Profile 1 --flag":{},"System Profile":{},"Profile 3":0}}}"#.utf8)
        let profiles = try BrowserProfile.parse(data)
        XCTAssertEqual(profiles.map(\.directory), ["Default", "Profile 2", "Profile 10"])
        XCTAssertEqual(profiles.first?.name, "个人")
        XCTAssertThrowsError(try BrowserProfile.parse(Data("{}".utf8)))
        XCTAssertThrowsError(try BrowserProfile.parse(Data(repeating: 0, count: BrowserProfile.maximumBytes + 1)))
        for name in ["", ".", "Profile 01", "Profile 0", "Profile -1", "Profile １", "Profile 1/..", "--incognito", "Default\n"] {
            XCTAssertFalse(BrowserProfile.validDirectory(name), name)
        }
    }

    func testOnlyVerifiedChromiumProfilesProduceFixedArguments() throws {
        let profiles = try BrowserProfile.parse(Data(#"{"profile":{"info_cache":{"Profile 2":{"name":"--malicious"}}}}"#.utf8))
        for browser in WebBrowser.allCases {
            XCTAssertEqual(try browser.arguments(profile: nil, privateBrowsing: false, verified: []), [])
            XCTAssertThrowsError(try browser.arguments(profile: "Default", privateBrowsing: false, verified: profiles))
            XCTAssertThrowsError(try browser.arguments(profile: nil, privateBrowsing: true, verified: []))
            if [.brave, .edge, .chrome].contains(browser) {
                XCTAssertEqual(try browser.arguments(profile: "Profile 2", privateBrowsing: true, verified: profiles),
                               ["--profile-directory=Profile 2", browser == .edge ? "--inprivate" : "--incognito"])
            } else {
                XCTAssertThrowsError(try browser.arguments(profile: "Profile 2", privateBrowsing: true, verified: profiles))
            }
        }
    }

    func testWebsiteOptionsRoundTripAndInvalidCombinationsFailValidation() throws {
        var item = Entry(name: "搜索", kind: .website, value: "example.org", key: "x", browser: .chrome,
                         browserProfile: "Default", privateBrowsing: true, query: "q={input}")
        let config = Config(menu: [item])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        item.browserProfile = "../evil"
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.browserProfile = nil
        item.browser = .firefox
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.privateBrowsing = false
        item.query = "q={code}"
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.kind = .file
        item.value = "/tmp"
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
    }
}
