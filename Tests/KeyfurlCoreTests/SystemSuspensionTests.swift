import XCTest
import KeyfurlCore

final class SystemSuspensionTests: XCTestCase {
    func testWakeAndSessionActivationOnlyReleaseTheirOwnReason() throws {
        let reasons: [SystemSuspension.Reason] = [.sleeping, .inactiveSession]
        for first in reasons {
            for last in reasons {
                var state = SystemSuspension()
                XCTAssertEqual(state.set(first, active: true), .suspend)
                XCTAssertNil(state.set(first, active: true))
                XCTAssertNil(state.set(first == .sleeping ? .inactiveSession : .sleeping, active: true))
                let earlier: SystemSuspension.Reason = last == .sleeping ? .inactiveSession : .sleeping
                XCTAssertNil(state.set(earlier, active: false))
                XCTAssertNil(state.set(earlier, active: false))
                XCTAssertTrue(state.isSuspended)
                XCTAssertEqual(state.set(last, active: false), .resume)
                XCTAssertFalse(state.isSuspended)
                XCTAssertNil(state.set(last, active: false))
            }
        }
    }

    func testUnpairedNotificationsAndRepeatedSleepDuringInactiveSession() throws {
        var state = SystemSuspension()
        XCTAssertNil(state.set(.sleeping, active: false))
        XCTAssertEqual(state.set(.inactiveSession, active: true), .suspend)
        XCTAssertNil(state.set(.sleeping, active: false))
        for _ in 0..<2 {
            XCTAssertNil(state.set(.sleeping, active: true))
            XCTAssertNil(state.set(.sleeping, active: false))
            XCTAssertTrue(state.isSuspended)
        }
        XCTAssertEqual(state.set(.inactiveSession, active: false), .resume)
        XCTAssertEqual(state.set(.sleeping, active: true), .suspend)
        XCTAssertNil(state.set(.inactiveSession, active: false))
        XCTAssertEqual(state.set(.sleeping, active: false), .resume)
    }
}
