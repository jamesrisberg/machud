import XCTest
import HUDKit
@testable import MacHUDCore

/// Tests `SearchKind.command` in ⌘Space search: mixed ranking (no `>` prefix), matching on title /
/// app name / keywords, shortcut display, inline `input` chip mode, inline `confirm` mode, and
/// opening directly at a command from a bound hotkey.
@MainActor
final class CommandPaletteTests: XCTestCase {
    private var model: SearchModel!
    private var events: [String] = []
    private var scheduled: [(delay: TimeInterval, work: () -> Void)] = []
    private var commands: [CommandEntry] = []

    override func setUp() {
        events = []
        scheduled = []
        commands = [
            CommandEntry(appID: "xyz.machud.servershud", appName: "serversHUD", bundlePath: "/Applications/serversHUD.app",
                         command: HUDCommand(id: "toggle", title: "Show servers", panel: "main",
                                             hotkey: HUDHotKey(key: "s", modifiers: ["control", "option"])),
                         shortcutDisplay: "⌃⌥S"),
            CommandEntry(appID: "xyz.machud.servershud", appName: "serversHUD", bundlePath: "/Applications/serversHUD.app",
                         command: HUDCommand(id: "kill-all", title: "Stop all servers", help: "Terminates every running server.",
                                             action: "kill-all", confirm: true, keywords: ["terminate", "nuke"]),
                         shortcutDisplay: nil),
            CommandEntry(appID: "xyz.machud.scratch", appName: "Scratch", bundlePath: "/Applications/Scratch.app",
                         command: HUDCommand(id: "new-pad", title: "New Scratch pad", action: "new",
                                             input: .init(arg: "title", placeholder: "Pad title"),
                                             keywords: ["note"]),
                         shortcutDisplay: "⌃⌥N"),
            CommandEntry(appID: "xyz.machud.stash", appName: "Stash", bundlePath: "/Applications/Stash.app",
                         command: HUDCommand(id: "quick-draw", title: "Quick Draw", action: "quick-draw",
                                             hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                                             trigger: .hold, palette: false),
                         shortcutDisplay: "⌃⌥G"),
            CommandEntry(appID: "xyz.machud.scratch", appName: "Scratch", bundlePath: "/Applications/Scratch.app",
                         command: HUDCommand(id: "wipe-tag", title: "Delete pads with tag", action: "wipe",
                                             input: .init(arg: "tag", placeholder: "Tag name"),
                                             confirm: true),
                         shortcutDisplay: nil),
        ]
        let apps = FakeAppSource([
            AppEntry(path: "/Applications/Safari.app", name: "Safari", fileName: "Safari"),
            AppEntry(path: "/Applications/Scratch.app", name: "Scratch", fileName: "Scratch"),
        ])
        let engine = SearchEngine(apps: apps, counts: { [:] }, loadouts: { ["Focus"] },
                                  commands: { [unowned self] in self.commands }, appSearch: nil, files: nil)
        model = SearchModel(engine: engine)
        model.onHide = { [unowned self] in events.append("hide") }
        model.perform = { [unowned self] action in events.append("\(action)") }
        model.schedule = { [unowned self] delay, work in scheduled.append((delay, work)) }
    }

    private func flush() {
        while !scheduled.isEmpty { scheduled.removeFirst().work() }
    }

    func testCommandsMixDirectlyWithAppsAndExcludePaletteFalse() {
        // Matches by keyword ("nuke") with no `>` prefix mode.
        model.setQuery("nuke")
        XCTAssertEqual(model.results.map(\.kind), [.command])
        XCTAssertEqual(model.results.map(\.title), ["Stop all servers"])
        XCTAssertEqual(model.results.first?.id, "xyz.machud.servershud/kill-all")

        // Matches by app name: Scratch app itself stays above Scratch's commands.
        model.setQuery("Scratch")
        XCTAssertEqual(model.results.first?.kind, .app)
        XCTAssertEqual(model.results.first?.title, "Scratch")
        XCTAssertTrue(model.results.contains { $0.kind == .command && $0.title == "New Scratch pad" })

        // `palette: false` (hold command) is never offered in the search bar.
        model.setQuery("Quick Draw")
        XCTAssertTrue(model.results.isEmpty)
    }

    func testCommandRowCarriesAppIconPathAndEffectiveShortcut() throws {
        model.setQuery("Show servers")
        let row = try XCTUnwrap(model.results.first)
        XCTAssertEqual(row.kind, .command)
        XCTAssertEqual(row.appBundlePath, "/Applications/serversHUD.app")
        XCTAssertEqual(row.shortcutDisplay, "⌃⌥S")
    }

    func testReturnOnPlainCommandHidesAndRunsImmediately() {
        model.setQuery("Show servers")
        model.handle(.run(.plain))
        flush()
        XCTAssertEqual(events.first, "hide")
        XCTAssertTrue(events.last?.contains("runCommand") == true)
        XCTAssertTrue(events.last?.contains("xyz.machud.servershud") == true)
    }

    func testInputCommandEntersInlineInputModeAndSubmitsArgument() {
        model.setQuery("New Scratch pad")
        model.handle(.run(.plain))
        flush()

        XCTAssertEqual(events, [], "entering input mode keeps the search bar open")
        guard case .input(let target, let placeholder) = model.mode else {
            XCTFail("expected .input mode, got \(model.mode)"); return
        }
        XCTAssertEqual(target.command.id, "new-pad")
        XCTAssertEqual(placeholder, "Pad title")

        // Typing updates inputText without leaving input mode.
        model.setInputText("Groceries")
        XCTAssertEqual(model.inputText, "Groceries")

        // Return hides bar and runs command with typed argument.
        model.handle(.run(.plain))
        flush()
        XCTAssertEqual(model.mode, .search)
        XCTAssertEqual(events, [
            "hide",
            "\(SearchAction.runCommand(appID: "xyz.machud.scratch", command: commands[2].command, input: "Groceries"))"
        ])
    }

    func testInputCommandEscapeReturnsToSearchQuery() {
        model.setQuery("New Scratch pad")
        model.handle(.run(.plain))
        XCTAssertNotEqual(model.mode, .search)

        // First Escape backs out to search mode (bar stays open, prior query intact).
        model.handle(.close)
        XCTAssertEqual(model.mode, .search)
        XCTAssertEqual(model.query, "New Scratch pad")
        XCTAssertEqual(events, [])

        // Second Escape closes the bar.
        model.handle(.close)
        XCTAssertEqual(events, ["hide"])
    }

    func testConfirmCommandAsksInlineBeforeRunning() {
        model.setQuery("Stop all servers")
        model.handle(.run(.plain))
        flush()

        XCTAssertEqual(events, [], "confirm command must not run without explicit confirmation")
        guard case .confirm(let target, let input) = model.mode else {
            XCTFail("expected .confirm mode, got \(model.mode)"); return
        }
        XCTAssertEqual(target.command.id, "kill-all")
        XCTAssertNil(input)

        // Escape cancels back to search without running.
        model.handle(.close)
        XCTAssertEqual(model.mode, .search)
        XCTAssertEqual(events, [])

        // Enter confirm again and press Return to confirm.
        model.handle(.run(.plain))
        model.handle(.run(.plain))
        flush()
        XCTAssertEqual(model.mode, .search)
        XCTAssertEqual(events, [
            "hide",
            "\(SearchAction.runCommand(appID: "xyz.machud.servershud", command: commands[1].command, input: nil))"
        ])
    }

    func testCommandWithBothInputAndConfirmChainsInputThenConfirm() {
        model.setQuery("Delete pads with tag")
        model.handle(.run(.plain))
        guard case .input = model.mode else { XCTFail("expected .input first"); return }

        model.setInputText("old")
        model.handle(.run(.plain))
        flush()
        XCTAssertEqual(events, [], "must still ask for confirmation after input")
        guard case .confirm(let target, let input) = model.mode else {
            XCTFail("expected .confirm after .input"); return
        }
        XCTAssertEqual(target.command.id, "wipe-tag")
        XCTAssertEqual(input, "old")

        model.handle(.run(.plain))
        flush()
        XCTAssertEqual(events, [
            "hide",
            "\(SearchAction.runCommand(appID: "xyz.machud.scratch", command: commands[4].command, input: "old"))"
        ])
    }

    func testOpenCommandDirectlyFromBoundShortcutHidesOnEscape() {
        let target = CommandTarget(entry: commands[1]) // confirm command
        model.openCommand(target)
        guard case .confirm(let t, _) = model.mode else { XCTFail("expected .confirm"); return }
        XCTAssertEqual(t.command.id, "kill-all")

        model.handle(.close)
        XCTAssertEqual(events, ["hide"], "opened directly by hotkey -> Escape closes the bar immediately")
    }
}
