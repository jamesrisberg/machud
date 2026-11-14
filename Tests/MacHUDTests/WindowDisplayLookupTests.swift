import AppKit
import XCTest
@testable import MacHUDCore

final class WindowDisplayLookupTests: XCTestCase {
    private let monitor = CGRect(x: 0, y: 0, width: 3008, height: 1692)
    private let laptop = CGRect(x: 3008, y: 233, width: 1728, height: 1117)

    func testAVisibleLaptopWindowIsNotOnTheRequestedMonitor() {
        let frame = CGRect(x: 3200, y: 400, width: 800, height: 600)
        XCTAssertEqual(WindowLocator.screenIndex(containing: frame, frames: [monitor, laptop]), 1)
        XCTAssertEqual(WindowLocator.screenIndex(containing: frame, frames: [laptop, monitor]), 0)
    }

    func testAnOffscreenWindowIsNotAssignedToAnArbitraryDisplay() {
        let frame = CGRect(x: 10000, y: 400, width: 800, height: 600)
        XCTAssertNil(WindowLocator.screenIndex(containing: frame, frames: [monitor, laptop]))
        XCTAssertNil(WindowLocator.screenIndex(containing: frame, frames: []))
    }

    func testOverlapIsUsedWhenTheWindowCenterIsOffscreen() {
        let frame = CGRect(x: -400, y: 400, width: 600, height: 600)
        XCTAssertEqual(WindowLocator.screenIndex(containing: frame, frames: [monitor, laptop]), 0)
    }
}
