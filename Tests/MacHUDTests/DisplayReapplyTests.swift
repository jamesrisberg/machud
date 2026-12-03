import AppKit
import HUDKit
import XCTest
@testable import MacHUDCore

@MainActor
final class DisplayReapplyTests: XCTestCase {
    private var context: DisplayLoadoutReapply.Context?
    private var target = DisplayLoadoutReapply.Target(id: "external", name: "DELL")
    private var prompt: FakeDisplayReapplyPrompt!
    private var applied: [DisplayLoadoutReapply.Request] = []

    private func controller() -> DisplayLoadoutReapply {
        prompt = FakeDisplayReapplyPrompt()
        return DisplayLoadoutReapply(context: { [unowned self] in context },
                                     target: { [unowned self] in target }, prompt: prompt,
                                     apply: { [unowned self] in applied.append($0) })
    }

    private func available(_ name: String = "Messaging") -> DisplayLoadoutReapply.Context {
        .init(loadout: Loadout(name: name, layout: "Main", slots: [], hotkey: nil),
              displays: ["builtin", "external"])
    }

    func testDisplayReapplyIsOffForExistingAndNewConfigsAndExposedAsAnOptIn() throws {
        let old = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertFalse(old.askToReapplyOnDisplayChange ?? false)
        XCTAssertFalse(Config.defaults.askToReapplyOnDisplayChange ?? false)
        let key = "askToReapplyOnDisplayChange"
        let field = try XCTUnwrap(MacHUDSettings.schema.settings.first { $0.key == key })
        XCTAssertEqual(field.type, .bool)
        XCTAssertEqual(field.default, .bool(false))
        XCTAssertEqual(MacHUDSettings.values(config: old, enabled: true, orbsHidden: false)[key] as? Bool, false)
        let on = MacHUDSettings.applying(try MacHUDSettings.schema.validate([key: "true"]), to: old)
        XCTAssertEqual(on.askToReapplyOnDisplayChange, true)
        let decoded = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(on))
        XCTAssertEqual(decoded.askToReapplyOnDisplayChange, true)
        let off = MacHUDSettings.applying(try MacHUDSettings.schema.validate([key: "false"]), to: decoded)
        XCTAssertFalse(off.askToReapplyOnDisplayChange ?? false)
    }

    func testUnavailableContextNeverPromptsOrMovesWindows() {
        let gate = controller()
        gate.displaysChanged()
        XCTAssertTrue(prompt.requests.isEmpty)
        XCTAssertTrue(applied.isEmpty)
    }

    func testOptingInAsksAndOnlyAnExplicitYesApplies() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        XCTAssertEqual(prompt.requests.count, 1)
        XCTAssertTrue(applied.isEmpty)
        prompt.answer(false)
        XCTAssertTrue(applied.isEmpty)
        gate.displaysChanged()
        prompt.answer(true)
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied.first?.context.loadout.name, "Messaging")
    }

    func testTheTargetScreenIsCapturedBeforeClickingThePopup() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        target = .init(id: "builtin", name: "Laptop")
        prompt.answer(true)
        XCTAssertEqual(applied.first?.target.id, "external")
    }

    func testIdenticalMonitorModelsHaveDistinctConnectedScreenIDs() {
        let first = DisplayWatcher.id(persistentID: "same-model-no-serial", displayID: 10)
        let second = DisplayWatcher.id(persistentID: "same-model-no-serial", displayID: 20)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first, DisplayWatcher.id(persistentID: "same-model-no-serial", displayID: 30),
                          "a new connected screen instance invalidates an older approval")
    }

    func testEditingTheSavedLayoutInvalidatesThePrompt() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        context?.configuration.gap = 24
        gate.contextChanged()
        prompt.answer(true)
        XCTAssertTrue(applied.isEmpty)
        XCTAssertEqual(prompt.dismissals, 1)
    }

    func testTopologyOrLoadoutChangesMakeAResponseStale() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        context?.displays = ["builtin"]
        prompt.answer(true)
        XCTAssertTrue(applied.isEmpty)
        context = available()
        gate.displaysChanged()
        context = available("Work")
        prompt.answer(true)
        XCTAssertTrue(applied.isEmpty)
    }

    func testTurningTheSettingOffDismissesAPendingPromptAndIgnoresItsAnswer() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        context = nil
        gate.contextChanged()
        XCTAssertEqual(prompt.dismissals, 1)
        prompt.answer(true)
        XCTAssertTrue(applied.isEmpty)
    }

    func testASecondDisplayChangeReplacesThePromptWithoutQueuingWindows() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        gate.displaysChanged()
        XCTAssertEqual(prompt.requests.count, 2)
        XCTAssertEqual(prompt.dismissals, 1)
        prompt.answer(true, index: 0)
        XCTAssertTrue(applied.isEmpty)
        prompt.answer(true, index: 1)
        XCTAssertEqual(applied.count, 1)
    }

    func testAnExplicitApplyCancelsThePendingSuggestion() {
        context = available()
        let gate = controller()
        gate.displaysChanged()
        gate.cancel()
        prompt.answer(true)
        XCTAssertTrue(applied.isEmpty)
    }

    func testPopupDefaultsToLeavingWindowsAndRequiresItsOwnCurrentButton() throws {
        var answers: [Bool] = []
        let popup = DisplayReapplyPopup(show: { _ in })
        let request = DisplayLoadoutReapply.Request(context: available(), target: target)
        popup.present(request) { answers.append($0) }
        let view = try XCTUnwrap(popup.view)
        XCTAssertTrue(view.heading.stringValue.contains("Messaging"))
        XCTAssertTrue(view.detail.stringValue.contains("DELL"))
        XCTAssertEqual(view.keepButton.title, "Leave Windows As They Are")
        XCTAssertEqual(view.keepButton.keyEquivalent, "\r")
        view.keepButton.performClick(nil)
        XCTAssertEqual(answers, [false])
        popup.present(request) { answers.append($0) }
        view.reapplyButton.performClick(nil)
        XCTAssertEqual(answers, [false], "a button from the dismissed prompt cannot accept the current prompt")
        popup.view?.reapplyButton.performClick(nil)
        XCTAssertEqual(answers, [false, true])
    }

    func testSocketResponsesRequireTheCurrentPromptID() throws {
        context = available()
        let gate = controller()
        XCTAssertTrue(gate.handle([:])["pending"] is NSNull)
        gate.displaysChanged()
        let pending = try XCTUnwrap(gate.handle([:])["pending"] as? [String: Any])
        let id = try XCTUnwrap(pending["id"] as? String)
        XCTAssertEqual(gate.handle(["action": "accept"])["ok"] as? Bool, false)
        XCTAssertEqual(gate.handle(["action": "accept", "id": UUID().uuidString])["ok"] as? Bool, false)
        XCTAssertTrue(applied.isEmpty)
        XCTAssertEqual(gate.handle(["action": "accept", "id": id])["ok"] as? Bool, true)
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(gate.handle(["action": "accept", "id": id])["ok"] as? Bool, false)
    }

    func testPopupFitsItsContentsAndCanRenderOffscreen() throws {
        let popup = DisplayReapplyPopup(show: { window in window.setFrameOrigin(CGPoint(x: -20000, y: -20000)) })
        let request = DisplayLoadoutReapply.Request(context: available(), target: target)
        popup.present(request) { _ in }
        defer { popup.dismiss() }
        let view = try XCTUnwrap(popup.view)
        view.appearance = NSAppearance(named: .darkAqua)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.bounds.width, 400)
        XCTAssertGreaterThan(view.bounds.height, 120)
        for control in [view.heading, view.detail, view.keepButton, view.reapplyButton] as [NSView] {
            let rect = view.convert(control.bounds, from: control)
            XCTAssertTrue(view.bounds.insetBy(dx: -1, dy: -1).contains(rect), "popup must contain \(control)")
        }
        guard let path = ProcessInfo.processInfo.environment["MACHUD_DISPLAY_PROMPT_SNAPSHOT"] else { return }
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path))
    }
}

@MainActor
private final class FakeDisplayReapplyPrompt: DisplayReapplyPrompting {
    var requests: [DisplayLoadoutReapply.Request] = []
    var completions: [(Bool) -> Void] = []
    var dismissals = 0
    func present(_ request: DisplayLoadoutReapply.Request, completion: @escaping (Bool) -> Void) {
        requests.append(request)
        completions.append(completion)
    }
    func dismiss() { dismissals += 1 }
    func answer(_ yes: Bool, index: Int? = nil) { completions[index ?? completions.count - 1](yes) }
}
