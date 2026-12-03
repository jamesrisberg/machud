import AppKit
import XCTest
@testable import VoiceHostCore

@MainActor
final class OrbViewTests: XCTestCase {
    private func orb() -> OrbView {
        let geometry = OrbSnapshot.geometry
        let size = OrbLayout.windowSize(stretch: 0, geometry: geometry)
        return OrbView(frame: CGRect(origin: .zero, size: size), geometry: geometry)
    }

    func testOrbIsAnAccessibleButtonThatClicks() {
        let view = orb()
        var clicks = 0
        view.onClick = { clicks += 1 }
        XCTAssertEqual(view.accessibilityRole(), .button)
        XCTAssertEqual(view.accessibilityLabel(), "Voice assistant")
        XCTAssertEqual(view.accessibilityValue() as? String, "Ready")
        XCTAssertTrue(view.accessibilityPerformPress())
        XCTAssertEqual(clicks, 1)
    }

    func testAccessibilityValueFollowsTheScene() {
        let view = orb()
        view.scene = OrbSceneTracker.map(.working, muted: false)
        XCTAssertEqual(view.accessibilityValue() as? String, "Working")
    }

    func testAudioDragHighlightsTheOrbAndDeliversTheFileOnDrop() {
        let view = orb()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let audio = URL(fileURLWithPath: "/tmp/voice note.m4a")
        board.writeObjects([audio as NSURL])
        let drag = OrbAudioDrag(pasteboard: board)
        var dropped: [URL] = []
        view.onAudioFileDrop = { dropped.append($0) }
        XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertTrue(view.dropTargeted)
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertTrue(view.performDragOperation(drag))
        XCTAssertEqual(dropped, [audio])
        XCTAssertFalse(view.dropTargeted)
        _ = view.draggingEntered(drag)
        view.draggingExited(drag)
        XCTAssertFalse(view.dropTargeted)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/document.txt") as NSURL])
        XCTAssertEqual(view.draggingUpdated(drag), [])
        XCTAssertFalse(view.performDragOperation(drag))
        XCTAssertEqual(dropped, [audio])
    }

    func testArmedSwellsExceptUnderReduceMotion() {
        let view = orb()
        let resting = view.shapeRect().rect
        view.scene = OrbSceneTracker.map(.idle, muted: false, gesturePending: true)
        var animator = OrbAnimator()
        for _ in 0..<60 { animator.advance(dt: 1.0 / 60, scene: view.scene, level: 0, reduceMotion: false) }
        view.animator = animator
        XCTAssertGreaterThan(view.shapeRect().rect.width, resting.width)
        // The swell and the ring stay inside the room the window keeps for the pulse.
        XCTAssertLessThanOrEqual(view.shapeRect().rect.width + 2 * OrbView.armedRingReach(level: 1),
                                 OrbLayout.orbDiameter + OrbLayout.pulseRoom(stretch: 0))
        view.reduceMotion = true
        XCTAssertEqual(view.shapeRect().rect.width, resting.width)
    }

    func testTheWorkingArcIsDrawnHoweverLongTheOrbHasRun() {
        // 2,400 s of motion (40 minutes) turns the arc past 1e4 radians, an angle CoreGraphics
        // refuses to draw.
        for phase in [0, 1, 1_000, 2_400, 10_000, 1e6, 1e9] {
            let start = OrbView.spinStartAngle(phase: phase, reduceMotion: false)
            XCTAssertGreaterThanOrEqual(start, 0, "phase \(phase)")
            XCTAssertLessThan(start, 2 * .pi, "phase \(phase)")
            let arc = CGMutablePath()
            arc.addArc(center: .zero, radius: 10, startAngle: start, endAngle: start + .pi * 0.55, clockwise: false)
            XCTAssertFalse(arc.isEmpty, "phase \(phase)")
        }
        XCTAssertEqual(OrbView.spinStartAngle(phase: 1, reduceMotion: false), 4.2, accuracy: 1e-9, "it still turns")
        XCTAssertEqual(OrbView.spinStartAngle(phase: 2, reduceMotion: false), 8.4 - 2 * .pi, accuracy: 1e-9)
        XCTAssertEqual(OrbView.spinStartAngle(phase: 1e9, reduceMotion: true), -.pi / 2, "still at the top")
    }

    func testOnlyTheShapeTakesTheMouse() {
        let view = orb()
        let container = NSView(frame: view.frame)
        container.addSubview(view)
        let center = CGPoint(x: view.bounds.midX, y: OrbLayout.orbTopGap + OrbLayout.orbDiameter / 2)
        XCTAssertTrue(view.hitTest(view.convert(center, to: container)) === view)
        XCTAssertNil(view.hitTest(view.convert(CGPoint(x: 0, y: view.bounds.maxY), to: container)))
    }

    func testCardButtonsSendTheApprovalID() {
        let card = OrbCardView(frame: .zero)
        var approved: [String] = []
        var denied: [String] = []
        var closed = 0
        card.onApprove = { approved.append($0) }
        card.onDeny = { denied.append($0) }
        card.onClose = { closed += 1 }
        card.update(card: VoiceCard(prompt: "p", approval: VoiceApproval(id: "a1", summary: "Run ls")), errorMessage: nil)
        card.approveButton.performClick(nil)
        card.denyButton.performClick(nil)
        card.closeButton.performClick(nil)
        XCTAssertEqual(approved, ["a1"])
        XCTAssertEqual(denied, ["a1"])
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(card.approveButton.accessibilityLabel(), "Approve: Run ls")
        XCTAssertEqual(card.closeButton.accessibilityLabel(), "Close reply")
    }

    func testCardGrowsWithItsContent() {
        let card = OrbCardView(frame: .zero)
        card.update(card: nil, errorMessage: "No mic")
        let message = card.fittingCardSize.height
        card.update(card: VoiceCard(prompt: "What's up?", reply: "A reply"), errorMessage: nil)
        let short = card.fittingCardSize.height
        card.update(card: VoiceCard(prompt: "What's up?", reply: String(repeating: "word ", count: 80),
                                    progress: ["one", "two"], approval: VoiceApproval(id: "a", summary: "Do it", detail: "rm -rf /tmp/x")),
                    errorMessage: nil)
        let long = card.fittingCardSize.height
        XCTAssertGreaterThan(message, 0)
        XCTAssertGreaterThan(short, message)
        XCTAssertGreaterThan(long, short)
        XCTAssertEqual(card.fittingCardSize.width, OrbLayout.cardWidth)
    }
}

@MainActor
private final class OrbAudioDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
