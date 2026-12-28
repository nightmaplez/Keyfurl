import XCTest
import KeyfurlCore

final class LeaderSearchTests: XCTestCase {
    private let site = Entry(name: "GitHub", kind: .website, value: "github.com", key: "g")
    private let workspace = Entry(name: "晨会", kind: .workspace, key: "m",
                                  targets: [WorkspaceTarget(kind: .file, value: "/tmp/")])

    func testSlashPrefersEnabledBindingsAtEveryLevel() {
        var action = site
        action.key = "/"
        let group = Entry(name: "开发", key: "/", children: [action])
        var router = LeaderRouter(menu: [group])
        XCTAssertEqual(router.handle("/"), .changed)
        XCTAssertNil(router.search)
        XCTAssertEqual(router.path, [group])
        XCTAssertEqual(router.handle("/"), .execute(action))
        XCTAssertNil(router.search)

        var clicked = LeaderRouter(menu: [group])
        XCTAssertEqual(clicked.handle("search"), .searchRequested)
        XCTAssertNil(clicked.search)
        clicked.beginSearch()
        XCTAssertEqual(clicked.search?.results.first?.keySequence, "/ → /")
        XCTAssertEqual(clicked.handle("return"), .execute(action))
    }

    func testSearchFromSubgroupIncludesOnlyEnabledLeavesOfActiveMenu() throws {
        let hidden = Entry(name: "隐藏", enabled: false, key: "h", children: [
            Entry(name: "子组", key: "s", children: [Entry(name: "文件", kind: .file, value: "/tmp/", key: "f")])
        ])
        let group = Entry(name: "开发", key: "d", children: [
            Entry(name: "停用", kind: .website, value: "example.org", enabled: false, key: "/"), site
        ])
        var config = Config.sample
        let direct = Entry(name: "直达", kind: .file, value: "/tmp/", shortcut: .init(key: "j", modifiers: [.option]))
        let profile = LauncherProfile(name: "工作", menu: [hidden, group, workspace], hotkeys: [direct])
        config.profiles.append(profile)
        config.activeProfileID = profile.id
        try ConfigStore.validate(config)
        var router = LeaderRouter(menu: config.menu)
        XCTAssertEqual(router.handle("d"), .changed)
        XCTAssertEqual(router.handle("/"), .searchRequested)
        XCTAssertNil(router.search)
        XCTAssertEqual(router.items, [site])
        router.beginSearch()
        XCTAssertEqual(router.items, [site, workspace])
        XCTAssertEqual(router.search?.results.map(\.path), ["开发", ""])
        XCTAssertEqual(router.search?.results.map(\.keySequence), ["D → G", "M"])
        router.filter("tmp")
        XCTAssertTrue(router.items.isEmpty)
        router.filter("晨")
        XCTAssertEqual(router.handle("return"), .execute(workspace))
    }

    func testMatchesNameAndParentPathWithFullKeySequence() {
        let inner = Entry(name: "代码托管", key: "space", children: [site])
        let group = Entry(name: "DevTools", key: "f12", children: [inner, workspace])
        var router = LeaderRouter(menu: [group])
        router.beginSearch()
        router.filter("  DEV   码管 gH ")
        XCTAssertEqual(router.items, [site])
        XCTAssertEqual(router.search?.results.first?.path, "DevTools › 代码托管")
        XCTAssertEqual(router.search?.results.first?.keySequence, "F12 → Space → G")
        router.filter("tools")
        XCTAssertEqual(router.items, [site, workspace])
        router.filter("github.com")
        XCTAssertTrue(router.items.isEmpty)
        router.filter("   ")
        XCTAssertEqual(router.items, [site, workspace])
    }

    func testLongAncestorSharedAcrossSubgroups() {
        let ancestor = String(repeating: "A", count: 128 * 1024) + "Launch"
        let groups = (0..<10).map { index in
            Entry(name: "分区\(index)", key: String(index), children: [
                Entry(name: "Manual", kind: .website, key: "m"),
                Entry(name: "Issues", kind: .website, key: "i")
            ])
        }
        var router = LeaderRouter(menu: [Entry(name: ancestor, key: "g", children: groups)])
        XCTAssertEqual(router.handle("/"), .searchRequested)
        XCTAssertNil(router.search)
        router.beginSearch()
        router.filter("LAUNCH")
        XCTAssertEqual(router.items, groups.flatMap(\.children))
        router.filter("lh7")
        XCTAssertEqual(router.items, groups[7].children)
        router.filter("launch 分区3 iss")
        XCTAssertEqual(router.items, [groups[3].children[1]])
        XCTAssertEqual(router.search?.results.first?.path, ancestor + " › 分区3")
        XCTAssertEqual(router.search?.results.first?.keySequence, "G → 3 → I")
    }

    func testRankingKeepsMenuOrderForSameNameAcrossGroups() {
        let first = Entry(name: "Git", kind: .application, key: "z")
        let second = Entry(name: "Git", kind: .website, key: "a")
        let substring = Entry(name: "My Git", kind: .file, key: "b")
        let fuzzy = Entry(name: "Guide to Swift", kind: .file, key: "f")
        let menu = [fuzzy, Entry(name: "Git", key: "m", children: [workspace]), substring, site,
                    Entry(name: "Z", key: "z", children: [first]), Entry(name: "A", key: "a", children: [second])]
        var router = LeaderRouter(menu: menu)
        router.beginSearch()
        router.filter("gIT")
        XCTAssertEqual(router.items, [first, second, site, substring, workspace, fuzzy])
        router.filter("a git")
        XCTAssertEqual(router.items, [second])
        router.filter("git")
        XCTAssertEqual(router.items.prefix(2).map(\.id), [first.id, second.id])
    }

    func testEmptyResultsDoNotExecuteOrRetainTheOldSelection() {
        var router = LeaderRouter(menu: [site, workspace])
        router.beginSearch()
        XCTAssertEqual(router.handle("down"), .changed)
        router.filter("不存在")
        XCTAssertNil(router.selectedID)
        for key in ["up", "down", "return", "padenter"] {
            XCTAssertEqual(router.handle(key), .invalid)
        }
        XCTAssertEqual(router.chooseResult(workspace.id), .invalid)
        router.filter("git")
        XCTAssertEqual(router.selectedID, site.id)
        XCTAssertEqual(router.handle("escape"), .cancelled)
        XCTAssertFalse(router.isActive)
        XCTAssertNil(router.search)
        XCTAssertEqual(router.handle("return"), .invalid)
    }

    func testSearchNavigationIgnoresMenuBindingsAndExecutesOnlyOnce() {
        var action = site
        action.key = "return"
        for key in ["return", "padenter"] {
            var router = LeaderRouter(menu: [action, workspace])
            router.beginSearch()
            XCTAssertEqual(router.selectedID, action.id)
            XCTAssertEqual(router.handle("up"), .changed)
            XCTAssertEqual(router.selectedID, workspace.id)
            XCTAssertEqual(router.handle("down"), .changed)
            XCTAssertEqual(router.selectedID, action.id)
            XCTAssertEqual(router.handle("down"), .changed)
            XCTAssertEqual(router.handle(key), .execute(workspace))
            XCTAssertEqual(router.handle(key), .invalid)
            XCTAssertEqual(router.chooseResult(action.id), .invalid)
            XCTAssertFalse(router.isActive)
        }
    }

    func testClickExecutesOnlyVisibleResultOnce() {
        var router = LeaderRouter(menu: [site, workspace])
        router.beginSearch()
        XCTAssertEqual(router.chooseResult(workspace.id), .execute(workspace))
        XCTAssertEqual(router.chooseResult(workspace.id), .invalid)
        XCTAssertEqual(router.handle("return"), .invalid)
    }
}
