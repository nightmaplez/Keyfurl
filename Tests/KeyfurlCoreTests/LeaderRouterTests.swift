import XCTest
import KeyfurlCore

final class LeaderRouterTests: XCTestCase {
    private let site = Entry(name: "文档", kind: .website, value: "example.org", key: "d")

    private var router: LeaderRouter {
        let nested = Entry(name: "文档组", key: "d", children: [site])
        let section = Entry(name: "阅读", key: "r", children: [nested])
        return LeaderRouter(menu: [section, Entry(name: "已停用", enabled: false, key: "x")])
    }

    func testMenuDescentAndActionEndSession() throws {
        var session = router
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(session.path.isEmpty)
        XCTAssertEqual(session.handle("r"), .changed)
        XCTAssertEqual(session.handle("d"), .changed)
        XCTAssertEqual(session.path.map(\.name), ["阅读", "文档组"])
        XCTAssertEqual(session.items, [site])
        XCTAssertEqual(session.handle("d"), .execute(site))
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(session.items.isEmpty)
        XCTAssertTrue(session.path.isEmpty)
        XCTAssertNil(session.selectedID)
        XCTAssertEqual(session.handle("d"), .invalid)
    }

    func testBackspaceMovesExactlyOneLevelThenCancelsAtRoot() throws {
        var session = router
        XCTAssertEqual(session.handle("r"), .changed)
        XCTAssertEqual(session.handle("d"), .changed)
        XCTAssertEqual(session.handle("backspace"), .changed)
        XCTAssertEqual(session.path.map(\.name), ["阅读"])
        XCTAssertEqual(session.handle("backspace"), .changed)
        XCTAssertTrue(session.path.isEmpty)
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.handle("backspace"), .cancelled)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(session.selectedID)
    }

    func testEscapeCancelsEvenInNestedGroup() throws {
        var session = router
        XCTAssertEqual(session.handle("r"), .changed)
        XCTAssertEqual(session.handle("escape"), .cancelled)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(session.path.isEmpty)
        XCTAssertNil(session.selectedID)
        XCTAssertEqual(session.handle("r"), .invalid)
        XCTAssertEqual(session.handle("return"), .invalid)
    }

    func testDisabledAndUnboundKeysNeverNavigateOrExecute() throws {
        var session = router
        XCTAssertEqual(session.items.map(\.name), ["阅读"])
        XCTAssertEqual(session.handle("x"), .invalid)
        XCTAssertEqual(session.handle("d"), .invalid)
        XCTAssertEqual(session.handle("r"), .changed)
        let original = session.items
        XCTAssertEqual(session.handle("r"), .invalid)
        XCTAssertEqual(session.items, original)
        XCTAssertEqual(session.path.map(\.name), ["阅读"])
    }

    func testVerticalArrowsWrapAndSkipDisabledBindings() throws {
        let hidden = Entry(name: "隐藏", enabled: false, key: "up")
        let disabled = Entry(name: "停用", enabled: false, key: "down")
        let middle = Entry(name: "收藏", key: "f")
        let last = Entry(name: "阅读", key: "r")
        var session = LeaderRouter(menu: [hidden, site, disabled, middle, last])
        XCTAssertEqual(session.selectedID, site.id)
        XCTAssertEqual(session.handle("up"), .changed)
        XCTAssertEqual(session.selectedID, last.id)
        XCTAssertEqual(session.handle("down"), .changed)
        XCTAssertEqual(session.selectedID, site.id)
        XCTAssertEqual(session.handle("down"), .changed)
        XCTAssertEqual(session.selectedID, middle.id)
        XCTAssertEqual(session.handle(""), .invalid)
        XCTAssertEqual(session.selectedID, middle.id)
        XCTAssertEqual(session.handle("up"), .changed)
        XCTAssertEqual(session.selectedID, site.id)
    }

    func testBothEnterKeysOpenHighlightedGroupAndExecuteHighlightedActionOnce() throws {
        let disabled = Entry(name: "停用", enabled: false, key: "x")
        let first = Entry(name: "收藏", key: "f")
        let group = Entry(name: "阅读", key: "r", children: [disabled, first, site])
        let menu = [Entry(name: "应用", key: "a"), group]
        for (open, confirm) in [("return", "padenter"), ("padenter", "return")] {
            var session = LeaderRouter(menu: menu)
            XCTAssertEqual(session.selectedID, menu[0].id)
            XCTAssertEqual(session.handle("down"), .changed)
            XCTAssertEqual(session.handle(open), .changed)
            XCTAssertEqual(session.path, [group])
            XCTAssertEqual(session.selectedID, first.id)
            XCTAssertEqual(session.handle("down"), .changed)
            XCTAssertEqual(session.handle(confirm), .execute(site))
            XCTAssertNil(session.selectedID)
            XCTAssertTrue(session.path.isEmpty)
            XCTAssertFalse(session.isActive)
            XCTAssertEqual(session.handle(open), .invalid)
            XCTAssertEqual(session.handle("up"), .invalid)
        }
    }

    func testHorizontalArrowsOnlyChangeLevelsAndRestoreExitedGroup() throws {
        let group = Entry(name: "阅读", key: "r", children: [site])
        var session = LeaderRouter(menu: [Entry(name: "应用", key: "a"), group])
        XCTAssertEqual(session.handle("left"), .invalid)
        XCTAssertEqual(session.handle("down"), .changed)
        XCTAssertEqual(session.handle("right"), .changed)
        XCTAssertEqual(session.selectedID, site.id)
        XCTAssertEqual(session.handle("right"), .invalid)
        XCTAssertEqual(session.handle("down"), .changed)
        XCTAssertEqual(session.selectedID, site.id)
        XCTAssertEqual(session.handle("left"), .changed)
        XCTAssertTrue(session.path.isEmpty)
        XCTAssertEqual(session.selectedID, group.id)
        XCTAssertEqual(session.handle("a"), .changed)
        XCTAssertEqual(session.handle("backspace"), .changed)
        XCTAssertEqual(session.selectedID, session.items.first?.id)
    }

    func testExplicitBindingsOverrideNavigationForGroupsAndActionsAtEachLevel() throws {
        for key in ["up", "down", "left", "right", "return", "padenter"] {
            var action = site
            action.key = key
            let first = Entry(name: "收藏", key: "f")
            let group = Entry(name: "阅读", key: key, children: [first, action])
            var session = LeaderRouter(menu: [Entry(name: "应用", key: "a"), group])
            XCTAssertEqual(session.handle(key), .changed, key)
            XCTAssertEqual(session.path, [group], key)
            XCTAssertEqual(session.selectedID, first.id, key)
            XCTAssertEqual(session.handle(key), .execute(action), key)
        }
    }

    func testReturnBindingDoesNotOverrideKeypadEnterOrChildNavigation() throws {
        let group = Entry(name: "阅读", key: "return", children: [site])
        var session = LeaderRouter(menu: [Entry(name: "应用", key: "a"), group])
        XCTAssertEqual(session.handle("return"), .changed)
        XCTAssertEqual(session.handle("backspace"), .changed)
        XCTAssertEqual(session.selectedID, group.id)
        XCTAssertEqual(session.handle("up"), .changed)
        XCTAssertEqual(session.handle("padenter"), .changed)
        XCTAssertEqual(session.path.last?.key, "a")
        XCTAssertEqual(session.handle("left"), .changed)
        XCTAssertEqual(session.handle("return"), .changed)
        XCTAssertEqual(session.handle("return"), .execute(site))
    }

    func testEmptyRootAndDisabledGroupAllowBackAndCancel() throws {
        var empty = LeaderRouter(menu: [])
        XCTAssertNil(empty.selectedID)
        for key in ["up", "down", "left", "right", "return", "padenter"] {
            XCTAssertEqual(empty.handle(key), .invalid, key)
        }
        XCTAssertEqual(empty.handle("backspace"), .cancelled)

        var disabled = site
        disabled.enabled = false
        let group = Entry(name: "分组", key: "g", children: [disabled])
        var session = LeaderRouter(menu: [group])
        XCTAssertEqual(session.handle("g"), .changed)
        XCTAssertTrue(session.items.isEmpty)
        XCTAssertNil(session.selectedID)
        for key in ["up", "down", "right", "return", "padenter", "d"] {
            XCTAssertEqual(session.handle(key), .invalid, key)
        }
        XCTAssertEqual(session.handle("left"), .changed)
        XCTAssertEqual(session.selectedID, group.id)
        XCTAssertEqual(session.handle("return"), .changed)
        XCTAssertEqual(session.handle("escape"), .cancelled)
    }

    func testTabNeedsMultipleProfilesAndRespectsEnabledBindings() {
        var config = Config(menu: [site])
        var single = LeaderRouter(config: config)
        XCTAssertFalse(single.canChooseProfile)
        XCTAssertEqual(single.handle("tab"), .invalid)
        XCTAssertEqual(single.selectedID, site.id)

        config.profiles.append(LauncherProfile(name: "工作"))
        config.menu[0].key = "tab"
        var bound = LeaderRouter(config: config)
        XCTAssertFalse(bound.canChooseProfile)
        XCTAssertEqual(bound.handle("tab"), .execute(config.menu[0]))

        config.menu[0].enabled = false
        var disabled = LeaderRouter(config: config)
        XCTAssertTrue(disabled.items.isEmpty)
        XCTAssertTrue(disabled.canChooseProfile)
        XCTAssertEqual(disabled.handle("tab"), .changed)
        XCTAssertTrue(disabled.isChoosingProfile)
    }

    func testProfilePickerUnavailableInSubgroupsAndSearch() {
        var config = Config(menu: [Entry(name: "阅读", key: "r", children: [site])])
        config.profiles.append(LauncherProfile(name: "演示"))
        var session = LeaderRouter(config: config)
        XCTAssertEqual(session.handle("r"), .changed)
        XCTAssertFalse(session.canChooseProfile)
        XCTAssertEqual(session.handle("tab"), .invalid)
        XCTAssertEqual(session.selectedID, site.id)
        XCTAssertEqual(session.handle("left"), .changed)
        XCTAssertTrue(session.canChooseProfile)
        XCTAssertEqual(session.handle("/"), .searchRequested)
        session.beginSearch()
        XCTAssertFalse(session.canChooseProfile)
        XCTAssertEqual(session.handle("tab"), .invalid)
        XCTAssertEqual(session.chooseProfile(config.profiles[1].id), .invalid)
        XCTAssertEqual(session.handle("return"), .execute(site))
    }

    func testProfileSelectionWrapsAndConfirmsOnlyOnceIgnoringMenuKeys() {
        let bindings = ["up", "down", "return", "padenter"].map {
            Entry(name: "文档", kind: .website, value: "example.org", key: $0)
        }
        let work = LauncherProfile(name: "工作", menu: bindings + [site])
        let demo = LauncherProfile(name: "演示")
        var config = Config.empty
        config.profiles += [work, demo]
        config.activeProfileID = work.id
        for key in ["return", "padenter"] {
            var session = LeaderRouter(config: config)
            XCTAssertEqual(session.handle("tab"), .changed)
            XCTAssertEqual(session.selectedID, work.id)
            XCTAssertTrue(session.items.isEmpty)
            XCTAssertEqual(session.handle("d"), .invalid)
            XCTAssertEqual(session.handle("/"), .invalid)
            XCTAssertEqual(session.handle("up"), .changed)
            XCTAssertEqual(session.selectedID, config.profiles[0].id)
            XCTAssertEqual(session.handle("up"), .changed)
            XCTAssertEqual(session.selectedID, demo.id)
            XCTAssertEqual(session.handle("down"), .changed)
            XCTAssertEqual(session.selectedID, config.profiles[0].id)
            XCTAssertEqual(session.activeProfileID, work.id)
            XCTAssertEqual(session.handle(key), .switchProfile(config.profiles[0].id))
            XCTAssertFalse(session.isActive)
            XCTAssertNil(session.selectedID)
            XCTAssertEqual(session.handle(key), .invalid)
            XCTAssertEqual(session.chooseProfile(demo.id), .invalid)
        }
    }

    func testProfileEscapeCancelsAndClickOnlyAcceptsVisibleProfilesOnce() {
        var config = Config.empty
        let work = LauncherProfile(name: "工作")
        config.profiles.append(work)
        var session = LeaderRouter(config: config)
        XCTAssertEqual(session.chooseProfile(work.id), .invalid)
        XCTAssertEqual(session.handle("tab"), .changed)
        var click = session
        XCTAssertEqual(session.handle("down"), .changed)
        XCTAssertEqual(session.selectedID, work.id)
        XCTAssertEqual(session.handle("escape"), .cancelled)
        XCTAssertEqual(session.activeProfileID, config.activeProfileID)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.handle("return"), .invalid)
        XCTAssertEqual(session.chooseProfile(work.id), .invalid)

        XCTAssertEqual(click.chooseProfile(site.id), .invalid)
        XCTAssertEqual(click.chooseProfile(work.id), .switchProfile(work.id))
        XCTAssertEqual(click.chooseProfile(work.id), .invalid)
        XCTAssertEqual(click.handle("return"), .invalid)
    }
}
