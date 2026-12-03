import AppKit
import HUDKit
import XCTest
@testable import VoiceHostCore

/// The presenter's windows. The notch interaction test renders on an offscreen display frame.
@MainActor
final class VoiceOrbPresenterTests: XCTestCase {
    private let actions = NoActions()
    private var logged: [String] = []

    private func makePresenter() -> VoiceOrbPresenter {
        VoiceOrbPresenter(actions: actions, log: { [unowned self] in logged.append($0) })
    }

    func testTheFullScreenEvidenceIsWhatHUDKitSaw() {
        let window = HUDWindowSnapshot(windowID: 4321, ownerPID: 567, layer: 0,
                                       bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), alpha: 1)
        XCTAssertEqual(VoiceFullScreenEvidence(window, app: "Safari"),
                       VoiceFullScreenEvidence(id: 4321, pid: 567, app: "Safari",
                                               frame: VoiceRect(CGRect(x: 0, y: 0, width: 2560, height: 1440)), layer: 0))
    }

    func testItsWindowsHaveIdentifiersForHUDKitsLog() {
        let presenter = makePresenter()
        let windows = [presenter.orbWindow, presenter.cardWindow, presenter.conversationWindow, presenter.scrimWindow]
        XCTAssertEqual(windows.map { $0.identifier?.rawValue },
                       ["voice-orb", "voice-card", "voice-conversation", "voice-scrim"])
    }

    func testAudioDropIsForwardedToTheController() throws {
        let presenter = makePresenter()
        let orb = try XCTUnwrap(presenter.orbWindow.contentView as? OrbView)
        let url = URL(fileURLWithPath: "/tmp/note.wav")
        orb.onAudioFileDrop?(url)
        XCTAssertEqual(actions.performed, [.transcribeAudio(url)])
    }

    func testItSaysWhichScreenItIsAnchoredToAtStart() throws {
        _ = makePresenter()
        let screen = try XCTUnwrap(VoiceOrbScreen.current(), "needs a display")
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].hasPrefix("anchored to screen \(HUDScreenSnapshot.id(for: screen)): frame "), logged[0])
        XCTAssertTrue(logged[0].hasSuffix(" (start)"), logged[0])
    }

    func testTheOrbsWindowIsReportedAsAppKitHasIt() throws {
        let presenter = makePresenter()
        let report = try XCTUnwrap(presenter.orbWindowReport())
        XCTAssertFalse(report.isVisible, "ordered in by the first render")
        XCTAssertEqual(report.number, presenter.orbWindow.windowNumber)
        XCTAssertEqual(report.alpha, Double(presenter.orbWindow.alphaValue))
        XCTAssertEqual(report.frame, VoiceRect(presenter.orbWindow.frame))
        XCTAssertEqual(report.level, presenter.orbWindow.level.rawValue)
        if let screen = VoiceOrbScreen.current() {
            XCTAssertEqual(report.screen.id, Int(HUDScreenSnapshot.id(for: screen)))
            XCTAssertEqual(report.screen.frame, VoiceRect(screen.frame))
            XCTAssertEqual(report.screen.hasNotch, HUDNotchGeometry(screen: screen).hasNotch)
        }
    }

    func testNotchHoverAndVoiceRevealTheOffscreenPanel() async throws {
        let display = CGRect(x: -40000, y: 0, width: 1512, height: 982)
        let geometry = HUDNotchGeometry(screenFrame: display, visibleFrame: display, safeAreaInsetTop: 32, notchWidth: 185)
        let notch = try XCTUnwrap(geometry.notchRect)
        var mouse = CGPoint.zero
        let presenter = VoiceOrbPresenter(actions: actions, log: { _ in }, insideNotch: true,
                                          geometry: geometry, mouseLocation: { mouse })
        let panel = presenter.orbWindow
        defer { panel.orderOut(nil) }
        presenter.render(VoiceHostState())
        XCTAssertTrue(presenter.intendsToTuckOrb)
        XCTAssertTrue(notch.contains(panel.frame))
        XCTAssertTrue(panel.ignoresMouseEvents)

        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition())
        }
        mouse = CGPoint(x: notch.midX, y: notch.midY)
        try await waitUntil { !presenter.intendsToTuckOrb && panel.frame.maxY == notch.minY }
        XCTAssertFalse(panel.ignoresMouseEvents)
        mouse = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertFalse(presenter.intendsToTuckOrb, "the pointer can move down to click the orb")
        mouse = .zero
        try await waitUntil { presenter.intendsToTuckOrb && panel.ignoresMouseEvents }

        presenter.render(VoiceHostState(phase: .listening(.dictation)))
        try await waitUntil { panel.frame == OrbLayout.windowFrame(stretch: 1, geometry: geometry) }
        XCTAssertFalse(presenter.intendsToTuckOrb)
        presenter.setOrbInsideNotch(false)
        presenter.render(VoiceHostState())
        try await waitUntil { panel.frame == OrbLayout.windowFrame(stretch: 0, geometry: geometry) }
        XCTAssertFalse(presenter.intendsToTuckOrb)
    }
}

@MainActor
private final class NoActions: VoiceHostActing {
    var performed: [VoiceHostAction] = []
    func perform(_ action: VoiceHostAction) { performed.append(action) }
    func send(typed text: String) -> String? { nil }
}
