import XCTest
import KeyfurlCore

final class ConflictPaletteTests: XCTestCase {
    private let shortcut = Shortcut(key: "s", modifiers: [.option, .control])

    private func choices(_ count: Int) -> [Entry] {
        (0..<count).map { Entry(name: "站点 \($0)", kind: .website, value: "example.org", shortcut: shortcut) }
    }

    func testGroupOrderDisabledItemsAndSingleAction() throws {
        var actions = choices(5)
        actions[0].enabled = false
        actions[2].shortcut = .init(key: "b", modifiers: [.command, .shift])
        actions[3].shortcut = .init(key: "s", modifiers: [.control, .option])
        actions[4].shortcut = nil
        let groups = ConflictPaletteRouter.groups(in: actions)
        XCTAssertEqual(groups.map(\.entries), [[actions[1], actions[3]], [actions[2]]])
        XCTAssertEqual(groups.map(\.shortcut), [shortcut, actions[2].shortcut!])
        actions[1].enabled = false
        XCTAssertEqual(ConflictPaletteRouter.groups(in: actions).map(\.entries), [[actions[2]], [actions[3]]])
    }

    func testAutomaticKeysOnlyExecuteOnce() throws {
        let actions = choices(9)
        var router = ConflictPaletteRouter(entries: actions)
        XCTAssertEqual(router.items.compactMap { router.key(for: $0.id) }, (1...9).map(String.init))
        for key in ["0", "12", "a", "backspace", "", "left"] { XCTAssertEqual(router.handle(key), .invalid) }
        XCTAssertEqual(router.handle("9"), .execute(actions[8]))
        XCTAssertTrue(router.items.isEmpty)
        XCTAssertNil(router.selectedID)
        XCTAssertEqual(router.handle("return"), .invalid)
    }

    func testArrowsWrapAndSelectAcrossPages() throws {
        let actions = choices(20)
        var router = ConflictPaletteRouter(entries: actions)
        XCTAssertEqual(router.handle("up"), .changed)
        XCTAssertEqual(router.pageCount, 3)
        XCTAssertEqual(router.selectedID, actions.last?.id)
        XCTAssertEqual(router.items.count, 2)
        XCTAssertEqual(router.handle("3"), .invalid)
        XCTAssertEqual(router.handle("down"), .changed)
        XCTAssertEqual(router.page, 0)
        XCTAssertEqual(router.handle("right"), .changed)
        XCTAssertEqual(router.handle("down"), .changed)
        XCTAssertEqual(router.handle("return"), .execute(actions[10]))
        router = ConflictPaletteRouter(entries: actions)
        XCTAssertEqual(router.handle("left"), .changed)
        XCTAssertEqual(router.handle("2"), .execute(actions[19]))
    }

    func testCancelEmptyAndDisabledActions() throws {
        var actions = choices(2)
        actions[0].enabled = false
        var router = ConflictPaletteRouter(entries: actions)
        XCTAssertEqual(router.handle("padenter"), .execute(actions[1]))
        router = ConflictPaletteRouter(entries: [])
        XCTAssertEqual(router.handle("down"), .invalid)
        XCTAssertEqual(router.handle("return"), .invalid)
        XCTAssertEqual(router.handle("escape"), .cancelled)
        XCTAssertEqual(router.handle("escape"), .invalid)
    }
}
