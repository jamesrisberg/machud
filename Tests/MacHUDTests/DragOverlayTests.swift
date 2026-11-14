import AppKit
import HUDKit
import XCTest
@testable import MacHUDCore

@MainActor
final class DragOverlayTests: XCTestCase {
    func testShowingTheOverlayRepairsAllDesktopMembershipWithoutTakingInput() throws {
        _ = NSApplication.shared
        let overlay = OverlayController()
        let window = overlay.makeWindow()
        defer { window.orderOut(nil) }
        window.setFrame(CGRect(x: -10000, y: -10000, width: 1, height: 1), display: false)
        window.collectionBehavior.remove(.canJoinAllSpaces)
        window.orderFrontRegardless()
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertEqual(window.level, .screenSaver)
        overlay.hide()
        let hidden = expectation(description: "overlay remains dismissed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { hidden.fulfill() }
        wait(for: [hidden], timeout: 2)
        XCTAssertFalse(window.isVisible, "desktop recovery must not reopen a dismissed drag overlay")
    }
}
