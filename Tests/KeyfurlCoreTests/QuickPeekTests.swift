import CoreGraphics
import XCTest
import KeyfurlCore

final class QuickPeekTests: XCTestCase {
    func testShortTapDoesNotLaunchAndRepeatedPressIsIgnored() throws {
        var state = QuickPeekState()
        XCTAssertTrue(state.press())
        XCTAssertFalse(state.press())
        XCTAssertEqual(state.release(focus: .previous), .clear)
        XCTAssertEqual(state.threshold(focus: .previous), .none)
        XCTAssertEqual(state.release(focus: .target), .none)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.press())
        XCTAssertEqual(state.threshold(focus: .other), .clear)
    }

    func testHoldLaunchAndReleaseRestoreExactlyOnce() throws {
        var state = QuickPeekState()
        XCTAssertTrue(state.press())
        XCTAssertEqual(state.threshold(focus: .previous), .open)
        XCTAssertEqual(state.threshold(focus: .previous), .none)
        XCTAssertEqual(state.activated(.target), .none)
        XCTAssertEqual(state.phase, .visible)
        XCTAssertEqual(state.release(focus: .target), .restore)
        XCTAssertEqual(state.release(focus: .target), .none)
        XCTAssertEqual(state.activated(.target), .none)
    }

    func testReleaseDuringColdLaunchWaitsOnlyForTarget() throws {
        var state = QuickPeekState()
        for focus: QuickPeekState.Focus in [.target, .other] {
            XCTAssertTrue(state.press())
            XCTAssertEqual(state.threshold(focus: .previous), .open)
            XCTAssertEqual(state.release(focus: .previous), .none)
            XCTAssertEqual(state.phase, .releasedDuringLaunch)
            XCTAssertEqual(state.release(focus: .previous), .none)
            XCTAssertEqual(state.activated(focus), focus == .target ? .restore : .clear)
            XCTAssertEqual(state.activated(.target), .none)
        }
    }

    func testThirdPartyActivationNeverStealsFocus() throws {
        for focus: QuickPeekState.Focus in [.previous, .other] {
            var state = QuickPeekState()
            XCTAssertTrue(state.press())
            XCTAssertEqual(state.threshold(focus: .previous), .open)
            XCTAssertEqual(state.activated(.target), .none)
            XCTAssertEqual(state.activated(focus), .clear)
            XCTAssertEqual(state.release(focus: .target), .none)
        }
    }

    func testPauseFailureSleepAndLateCallbacksResetState() throws {
        var state = QuickPeekState()
        XCTAssertTrue(state.press())
        XCTAssertEqual(state.interrupt(focus: .target, restore: true), .clear)
        XCTAssertTrue(state.press())
        XCTAssertEqual(state.threshold(focus: .previous), .open)
        XCTAssertEqual(state.interrupt(focus: .other, restore: false), .clear)
        XCTAssertEqual(state.activated(.target), .none)
        XCTAssertTrue(state.press())
        XCTAssertEqual(state.threshold(focus: .previous), .open)
        XCTAssertEqual(state.activated(.target), .none)
        XCTAssertEqual(state.interrupt(focus: .target, restore: true), .restore)
        XCTAssertEqual(state.interrupt(focus: .target, restore: true), .none)
    }

    func testWindowCyclePreservesOrderDespiteFrontToBackReordering() throws {
        var cycle = WindowCycle<Int>()
        XCTAssertNil(cycle.next(visible: [1], focused: 1))
        XCTAssertEqual(cycle.next(visible: [1, 2, 3], focused: 1), 2)
        XCTAssertEqual(cycle.next(visible: [2, 1, 3], focused: 2), 3)
        XCTAssertEqual(cycle.next(visible: [3, 2, 1], focused: 3), 1)
        XCTAssertEqual(cycle.next(visible: [1, 3, 4], focused: 1), 3)
        XCTAssertEqual(cycle.next(visible: [3, 1, 4], focused: 3), 4)
        XCTAssertNil(cycle.next(visible: [1, 2], focused: 3))
        XCTAssertNil(cycle.next(visible: [], focused: 1))
    }

    func testOnlyUnambiguousScreenFramesCanParticipateInWindowCycling() throws {
        let first = CGRect(x: -800, y: 10, width: 720, height: 480)
        let second = CGRect(x: 10, y: 10, width: 720, height: 480)
        let otherSpace = CGRect(x: 20, y: 10, width: 720, height: 480)
        let rounded = second.offsetBy(dx: 1, dy: -1)
        XCTAssertEqual(WindowFrameMatcher.visibleIndices(windows: [first, otherSpace, second],
                                                         onScreen: [rounded, first]), [0, 2])
        XCTAssertEqual(WindowFrameMatcher.visibleIndices(windows: [first, second], onScreen: [second]), [1])
        XCTAssertEqual(WindowFrameMatcher.visibleIndices(windows: [first, second], onScreen: []), [])
        // 两个 AX 窗口指向同一可见矩形，或一个 AX 窗口能匹配多个可见矩形。
        XCTAssertNil(WindowFrameMatcher.visibleIndices(windows: [first, second, second], onScreen: [first, second]))
        XCTAssertNil(WindowFrameMatcher.visibleIndices(windows: [second, rounded], onScreen: [second]))
        XCTAssertNil(WindowFrameMatcher.visibleIndices(windows: [first, second], onScreen: [first, second, rounded]))
        XCTAssertNil(WindowFrameMatcher.visibleIndices(windows: [second, second], onScreen: [second, second]))
        XCTAssertEqual(WindowFrameMatcher.visibleIndices(windows: [second, second.offsetBy(dx: 2, dy: 0)],
                                                         onScreen: [second]), [0])
    }

    func testOnlyDirectApplicationsCanPeekAndCyclingRequiresToggle() throws {
        var app = Config.sample.hotkeys[0]
        XCTAssertEqual(app.applicationMode, .toggle)
        XCTAssertFalse(app.cycleWindows)
        app.applicationMode = .quickPeek
        let config = Config(hotkeys: [app])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        app.cycleWindows = true
        XCTAssertThrowsError(try ConfigStore.validate(Config(hotkeys: [app])))
        app.cycleWindows = false
        app.key = "a"
        app.shortcut = nil
        XCTAssertThrowsError(try ConfigStore.validate(Config(menu: [app])))
        app.applicationMode = .toggle
        app.cycleWindows = true
        XCTAssertNoThrow(try ConfigStore.validate(Config(menu: [app])))
        app.kind = .website
        app.value = "example.org"
        XCTAssertThrowsError(try ConfigStore.validate(Config(menu: [app])))
    }
}
