import XCTest
import KeyfurlCore

final class ModifierGestureTests: XCTestCase {
    func testDoubleTapFiresOnSecondReleaseAndOnlyOnce() throws {
        var recognizer = ModifierGesture()
        for time in [2.0, 3.0] {
            XCTAssertFalse(recognizer.update(down: true, at: time, eligible: true))
            XCTAssertTrue(recognizer.tracking)
            XCTAssertFalse(recognizer.update(down: false, at: time + 0.05, eligible: true))
            XCTAssertFalse(recognizer.update(down: true, at: time + 0.12, eligible: true))
            XCTAssertTrue(recognizer.update(down: false, at: time + 0.22, eligible: true))
            XCTAssertFalse(recognizer.tracking)
            XCTAssertFalse(recognizer.update(down: false, at: time + 0.23, eligible: true))
        }
    }

    func testIneligibleStateOrOtherKeyCancelsAtEveryStage() throws {
        let sequence = [true, false, true, false]
        for blocked in sequence.indices {
            var recognizer = ModifierGesture()
            for (index, down) in sequence.enumerated() {
                XCTAssertFalse(recognizer.update(down: down, at: Double(index) * 0.08, eligible: index != blocked))
            }
        }
        var recognizer = ModifierGesture()
        XCTAssertFalse(recognizer.update(down: true, at: 0, eligible: true))
        recognizer.cancel()
        XCTAssertFalse(recognizer.update(down: false, at: 0.1, eligible: true))
        XCTAssertFalse(recognizer.tracking)
    }

    func testExpiredHoldBounceAndReversedClockAreRejected() throws {
        for times in [[0, 0.21, 0.25, 0.30], [0, 0.04, 0.32, 0.37], [0, 0.08, 0.09, 0.12],
                      [0, 0.18, 0.32, 0.42], [0, 0.10, 0.09, 0.2], [0, 0.1, 0.16, 0.39]] {
            var recognizer = ModifierGesture()
            for (index, time) in times.enumerated() {
                XCTAssertFalse(recognizer.update(down: index.isMultiple(of: 2), at: time, eligible: true))
            }
        }
    }

    func testPhysicalSidesAreDistinctAndExcludeCapsLock() throws {
        let codes = LeaderModifier.allCases.map(\.code)
        XCTAssertEqual(codes.count, Set(codes).count)
        XCTAssertEqual(LeaderModifier.rightCommand.code, 54)
        XCTAssertEqual(LeaderModifier.rightOption.code, 61)
        XCTAssertFalse(codes.contains(57))
        XCTAssertNil(Config.sample.doubleTap)
    }
}
