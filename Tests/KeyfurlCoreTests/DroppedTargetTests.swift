import Foundation
import KeyfurlCore
import XCTest

final class DroppedTargetTests: XCTestCase {
    private func local(_ url: URL) throws -> Entry {
        try DroppedTarget.local(url) { _ in nil }
    }

    private func temporaryFolder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testNamesRealPathsAndUnboundDefaults() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appending(path: "我的笔记.txt")
        try Data().write(to: document)
        let link = folder.appending(path: "快捷方式.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: document)
        let file = try local(link)
        XCTAssertEqual(file.kind, .file)
        XCTAssertEqual(file.name, document.lastPathComponent)
        XCTAssertEqual(file.value, document.resolvingSymlinksInPath().path)
        let directory = try local(folder)
        XCTAssertEqual(directory.name, folder.lastPathComponent)
        XCTAssertEqual(directory.value, folder.resolvingSymlinksInPath().path + "/")
        let appURL = URL(filePath: "/System/Applications/Calculator.app")
        let app = try local(appURL)
        XCTAssertEqual(app.kind, .application)
        let display = FileManager.default.displayName(atPath: appURL.path)
        XCTAssertEqual(app.name, display.hasSuffix(".app") ? String(display.dropLast(4)) : display)
        XCTAssertEqual(app.value, appURL.path)
        XCTAssertNil(app.key)
        XCTAssertNil(app.shortcut)
    }

    func testFilesExecutablesSymlinksDisguisedAppsAndTerminalAreChecked() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "program.txt")
        try Data("text".utf8).write(to: file)
        XCTAssertThrowsError(try DroppedTarget.local(file) { _ in "com.apple.Terminal" })
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        XCTAssertThrowsError(try local(file))
        for name in ["bad.sh", "script.command", "bad.url", "bad.inetloc", "bad.app", "bad.scpt"] {
            let file = folder.appending(path: name)
            try Data().write(to: file)
            XCTAssertThrowsError(try local(file), name)
            let link = folder.appending(path: name + ".txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            XCTAssertThrowsError(try local(link), name)
            try FileManager.default.removeItem(at: file)
            XCTAssertThrowsError(try local(link), name)
        }
        XCTAssertThrowsError(try local(URL(filePath: "/System/Applications/Utilities/Terminal.app")))
        XCTAssertThrowsError(try local(XCTUnwrap(URL(string: "file://remote.test/tmp/a"))))
    }

    func testWebsiteRequiresHTTPAndUsesTitleOrHost() throws {
        let site = try DroppedTarget.website("HTTPS://EXAMPLE.org:8443/path", title: "  书签\n标题 ")
        XCTAssertEqual(site.kind, .website)
        XCTAssertEqual(site.name, "书签 标题")
        XCTAssertEqual(site.value, "https://example.org:8443/path")
        XCTAssertEqual(try DroppedTarget.website("https://EXAMPLE.org/a", title: "  ").name, "example.org")
        for raw in ["file:///tmp", "ssh://example.org", "javascript:alert(1)", "example.org", "https://name@example.org/"] {
            XCTAssertThrowsError(try DroppedTarget.website(raw), raw)
        }
    }

    func testWebLocationAllowsOnlyTopLevelURLInRegularFileAtMost64KiB() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "站点.webloc")
        let site = "https://Example.org/static"
        var xml = try PropertyListSerialization.data(fromPropertyList: ["URL": site], format: .xml, options: 0)
        xml += Data(repeating: 32, count: 64 * 1024 - xml.count)
        try xml.write(to: file)
        let entry = try local(file)
        XCTAssertEqual(entry.kind, .website)
        XCTAssertEqual(entry.value, "https://example.org/static")
        XCTAssertEqual(entry.name, "example.org")
        XCTAssertNotNil(ConfigStore.targetIssue(for: Entry(kind: .file, value: file.path)))
        XCTAssertNotNil(ConfigStore.targetIssue(for: Entry(kind: .file, value: file.path + "/")))
        XCTAssertThrowsError(try LocalTarget.verify(Entry(kind: .file, value: file.path)) { _ in nil })
        let link = folder.appending(path: "链接.webloc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try local(link))
        xml.append(32)
        try xml.write(to: file)
        XCTAssertThrowsError(try local(file))
        try Data("invalid".utf8).write(to: file)
        XCTAssertThrowsError(try local(file))
        for object: Any in [["URL": 1], ["url": site], ["nested": ["URL": site]], ["URL": "file:///tmp"],
                            ["URL": "custom://example.org"], ["URL": "https://user:p@site.org"], [site]] {
            try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0).write(to: file)
            XCTAssertThrowsError(try local(file))
        }
        try PropertyListSerialization.data(fromPropertyList: ["URL": site], format: .binary, options: 0).write(to: file)
        XCTAssertEqual(try local(file).value, entry.value)
        let dynamic = ["URL": "https://example.org/{clipboard}"]
        try PropertyListSerialization.data(fromPropertyList: dynamic, format: .binary, options: 0).write(to: file)
        var workspace = Entry(kind: .workspace)
        XCTAssertNotNil(try workspace.appendDroppedTargets([.success(local(file))]))
        XCTAssertTrue(workspace.targets.isEmpty)
    }

    func testWorkspaceKeepsValidOrderSkipsDuplicatesAndCapsAtTwelve() throws {
        let targets: [WorkspaceTarget] = (0..<10).map { .init(kind: .website, value: "https://site\($0).test") }
        var draft = Entry(kind: .workspace, targets: targets)
        let a = try DroppedTarget.website("https://SITE0.test:443/")
        let b = try DroppedTarget.website("https://site10.test/")
        let c = try DroppedTarget.website("https://site11.test/")
        let extra = try DroppedTarget.website("https://site12.test/")
        let dynamic = try DroppedTarget.website("https://site.example/{selection}")
        let message = try XCTUnwrap(draft.appendDroppedTargets([
            .success(a), .success(b), .success(b), .failure(QueryError.invalidURL),
            .success(dynamic), .success(c), .success(extra)
        ]))
        XCTAssertEqual(draft.targets.count, 12)
        XCTAssertEqual(draft.targets.suffix(2).map(\.value), [b.value, c.value])
        XCTAssertTrue(message.contains("已添加 2 项，跳过无效 2 项、重复 2 项、超限 1 项"))
        XCTAssertNil(ConfigStore.targetIssue(for: draft))
        let before = draft
        XCTAssertNotNil(draft.appendDroppedTargets([.success(extra), .failure(QueryError.invalidURL)]))
        XCTAssertEqual(draft, before)
        var empty = Entry(kind: .workspace)
        XCTAssertNotNil(empty.appendDroppedTargets([.success(dynamic), .failure(QueryError.invalidURL)]))
        XCTAssertTrue(empty.targets.isEmpty)
    }
}
