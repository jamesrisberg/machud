import AppKit
import Carbon
import HUDKit
import XCTest
@testable import MacHUDCore

@MainActor
final class SettingsRevampTests: XCTestCase {
    // MARK: - Fixtures

    private func makeSources() -> [SettingsSource] {
        let machud = SettingsSource(
            id: "machud",
            title: "MacHUD",
            symbol: "rectangle.3.group",
            socketPath: "/nonexistent",
            bundleSchema: MacHUDSettings.schema,
            isRunning: true,
            canLaunch: false
        )
        let stashSchema = HUDSettingsSchema(settings: [
            .init(key: "historyLimit", title: "History limit", type: .int, default: .int(200),
                  group: "Clipboard", help: "Maximum clipboard items kept in history.", min: 20, max: 1000, step: 20),
            .init(key: "ignorePasswords", title: "Ignore password managers", type: .bool, default: .bool(true),
                  group: "Clipboard", help: "Skip concealed pasteboard entries from 1Password and Keychain."),
        ])
        let stashCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show Stash", help: "Opens or closes the clipboard shelf.",
                       panel: "main", hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"])),
            HUDCommand(id: "quick-draw", title: "Quick Draw", help: "Hold to open the image wheel.",
                       action: "wheel", hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                       trigger: .hold, palette: false, keywords: ["images", "wheel"]),
            HUDCommand(id: "clear-history", title: "Clear Clipboard History", help: "Removes all saved clips.",
                       action: "clear", confirm: true, keywords: ["wipe", "delete"]),
        ]
        let stash = SettingsSource(
            id: "xyz.machud.stash",
            title: "Stash",
            symbol: "doc.on.clipboard",
            socketPath: "/nonexistent",
            bundleSchema: stashSchema,
            isRunning: false,
            canLaunch: true,
            commands: stashCommands,
            searchSpec: HUDSearchSpec(title: "Stash snippets & Quick Draw")
        )
        let scratchSchema = HUDSettingsSchema(settings: [
            .init(key: "autosaveDelay", title: "Autosave delay (seconds)", type: .number, default: .double(0.75),
                  group: "Editor", help: "How long after typing to save the pad.", min: 0.1, max: 10, step: 0.05),
        ])
        let scratchCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show Scratch", panel: "main",
                       hotkey: HUDHotKey(key: "n", modifiers: ["control", "option"])),
            HUDCommand(id: "new-pad", title: "New Scratch pad", help: "Creates a new scratch pad.",
                       action: "new", input: .init(arg: "title", placeholder: "Pad title"), keywords: ["note"]),
        ]
        let scratch = SettingsSource(
            id: "xyz.machud.scratch",
            title: "Scratch",
            symbol: "note.text",
            socketPath: "/nonexistent",
            bundleSchema: scratchSchema,
            isRunning: true,
            canLaunch: true,
            commands: scratchCommands,
            searchSpec: HUDSearchSpec(title: "Scratch pads")
        )
        return [machud, scratch, stash]
    }

    // MARK: - Cross-App Settings Search

    func testSearchIndexesStaticManifestSchemasWithoutLaunchingApps() {
        let sources = makeSources()
        // Stash has isRunning: false, yet its static bundleSchema is indexed.
        let index = SettingsSearchIndex.build(
            sources: sources,
            hasLoadouts: true,
            hasVoice: true,
            hasApps: true
        )

        let empty = index.search("   ")
        XCTAssertTrue(empty.isEmpty)

        // Exact/prefix setting match on stopped app
        let historyHits = index.search("History limit")
        XCTAssertEqual(historyHits.first?.pageID, "xyz.machud.stash")
        XCTAssertEqual(historyHits.first?.targetKey, "historyLimit")
        XCTAssertEqual(historyHits.first?.kind, .setting)

        // Match via help text on stopped app
        let passwordHits = index.search("1Password")
        XCTAssertEqual(passwordHits.first?.pageID, "xyz.machud.stash")
        XCTAssertEqual(passwordHits.first?.targetKey, "ignorePasswords")

        // Multi-word app + setting match
        let autosaveHits = index.search("scratch autosave")
        XCTAssertEqual(autosaveHits.first?.pageID, "xyz.machud.scratch")
        XCTAssertEqual(autosaveHits.first?.targetKey, "autosaveDelay")

        // MacHUD own setting match -> General ("machud")
        let iconHits = index.search("toolDock.iconSize")
        XCTAssertEqual(iconHits.first?.pageID, "machud")
        XCTAssertEqual(iconHits.first?.pageTitle, "General")
        XCTAssertEqual(iconHits.first?.targetKey, "toolDock.iconSize")

        // Command match via keyword
        let quickDrawHits = index.search("quick draw")
        XCTAssertEqual(quickDrawHits.first?.pageID, "xyz.machud.stash")
        XCTAssertEqual(quickDrawHits.first?.targetKey, "command:quick-draw")
        XCTAssertEqual(quickDrawHits.first?.kind, .command)

        // Voice static entry match
        let wakeHits = index.search("wake word")
        XCTAssertTrue(wakeHits.contains { $0.pageID == VoiceSettingsModel.voiceTabID })
    }

    // MARK: - Sidebar Navigation & Routing

    func testSidebarSelectionAndSearchHitRouting() {
        let sources = makeSources()
        let controller = SettingsWindowController()
        controller.sources = { sources }
        let shortcutsDS = StaticShortcutsDataSource(config: { .defaults }, sources: { sources })
        controller.model.shortcuts = ShortcutsTabModel(dataSource: shortcutsDS)
        controller.model.searchTab = SearchTabModel(config: { .defaults }, sources: { sources })
        controller.model.voice = VoiceSettingsModel()
        controller.model.apps = AppsTabModel()

        XCTAssertEqual(controller.model.resolveSelection("general", tabs: sources.map(SettingsTabModel.init)), "machud")
        XCTAssertEqual(controller.model.resolveSelection("machud", tabs: sources.map(SettingsTabModel.init)), "machud")
        XCTAssertEqual(controller.model.resolveSelection("shortcuts", tabs: sources.map(SettingsTabModel.init)), ShortcutsTabModel.tabID)
        XCTAssertEqual(controller.model.resolveSelection("search", tabs: sources.map(SettingsTabModel.init)), SearchTabModel.tabID)
        XCTAssertEqual(controller.model.resolveSelection("stash", tabs: sources.map(SettingsTabModel.init)), "xyz.machud.stash")
        XCTAssertEqual(controller.model.resolveSelection("xyz.machud.scratch", tabs: sources.map(SettingsTabModel.init)), "xyz.machud.scratch")

        controller.model.tabs = sources.map(SettingsTabModel.init)
        controller.model.searchQuery = "autosave"
        let hit = try? XCTUnwrap(controller.model.searchResults.first)
        XCTAssertEqual(hit?.pageID, "xyz.machud.scratch")
        if let hit {
            controller.model.selectSearchHit(hit)
            XCTAssertEqual(controller.model.selection, "xyz.machud.scratch")
            XCTAssertEqual(controller.model.highlightedSetting, SettingsHighlight(pageID: "xyz.machud.scratch", targetID: "autosaveDelay"))
        }

        // Jump from app page to Shortcuts
        controller.model.jumpToShortcut(appID: "xyz.machud.stash", commandID: "quick-draw")
        XCTAssertEqual(controller.model.selection, ShortcutsTabModel.tabID)
        XCTAssertEqual(controller.model.shortcuts?.highlightedID, "xyz.machud.stash/quick-draw")
    }

    // MARK: - ShortcutsDataSource & Clash Prevention

    func testStaticShortcutsDataSourceListsOverridesResetsAndRefusesClashes() throws {
        let sources = makeSources()
        var config = Config.defaults
        config.hotkeys?.search = HUDHotKey(key: "space", modifiers: ["command"])
        let ds = StaticShortcutsDataSource(
            config: { config },
            sources: { sources },
            systemClash: { hk in
                hk.canonical == HUDHotKey(key: "space", modifiers: ["command"]).canonical
                    ? "Spotlight uses ⌘Space" : nil
            }
        )

        let entries = ds.entries()
        // MacHUD entries + Scratch + Stash commands
        XCTAssertTrue(entries.contains { $0.id == "machud/loadoutMenu" && $0.effectiveHotKey == Hotkeys.defaults.loadoutMenu })
        XCTAssertTrue(entries.contains { $0.id == "machud/dock" && $0.effectiveHotKey == Hotkeys.defaults.dock })
        XCTAssertTrue(entries.contains { $0.id == "xyz.machud.stash/quick-draw" && $0.trigger == .hold })
        XCTAssertTrue(entries.contains { $0.id == "xyz.machud.stash/clear-history" && $0.confirm })
        XCTAssertTrue(entries.contains { $0.id == "xyz.machud.scratch/new-pad" && $0.hasInput })

        // System clash flagged on search bar ⌘Space
        let searchEntry = try XCTUnwrap(entries.first { $0.id == "machud/search" })
        XCTAssertEqual(searchEntry.clash, .system("Spotlight uses ⌘Space"))

        // Refuses family clash (setting Scratch toggle to Stash toggle's ⌃⌥V)
        XCTAssertThrowsError(try ds.setOverride(HUDHotKey(key: "v", modifiers: ["control", "option"]), for: "xyz.machud.scratch/toggle")) { error in
            guard case ShortcutMutationError.clash(.family(let otherID, _, _)) = error else {
                return XCTFail("Expected family clash, got \(error)")
            }
            XCTAssertEqual(otherID, "xyz.machud.stash/toggle")
        }

        // Refuses invalid hotkey (bare letter)
        XCTAssertThrowsError(try ds.setOverride(HUDHotKey(key: "k", modifiers: []), for: "xyz.machud.scratch/toggle")) { error in
            guard case ShortcutMutationError.invalidHotKey = error else {
                return XCTFail("Expected invalidHotKey, got \(error)")
            }
        }

        // Valid custom override succeeds
        try ds.setOverride(HUDHotKey(key: "k", modifiers: ["control", "option"]), for: "xyz.machud.scratch/toggle")
        let updated = try XCTUnwrap(ds.entries().first { $0.id == "xyz.machud.scratch/toggle" })
        XCTAssertEqual(updated.effectiveHotKey, HUDHotKey(key: "k", modifiers: ["control", "option"]))
        XCTAssertTrue(updated.isCustomized)
        XCTAssertFalse(updated.isDisabled)

        // Disable sets HUDHotKey.none
        try ds.setOverride(HUDHotKey.none, for: "xyz.machud.scratch/toggle")
        let disabled = try XCTUnwrap(ds.entries().first { $0.id == "xyz.machud.scratch/toggle" })
        XCTAssertNil(disabled.effectiveHotKey)
        XCTAssertTrue(disabled.isDisabled)
        XCTAssertEqual(disabled.state, .disabled)

        // Reset restores default
        try ds.resetToDefault(for: "xyz.machud.scratch/toggle")
        let restored = try XCTUnwrap(ds.entries().first { $0.id == "xyz.machud.scratch/toggle" })
        XCTAssertEqual(restored.effectiveHotKey, HUDHotKey(key: "n", modifiers: ["control", "option"]))
        XCTAssertFalse(restored.isCustomized)
    }

    func testShortcutsTabModelGroupingAndFiltering() {
        let sources = makeSources()
        let ds = StaticShortcutsDataSource(config: { .defaults }, sources: { sources })
        let model = ShortcutsTabModel(dataSource: ds)
        model.reload()

        XCTAssertEqual(model.groups.map(\.id), ["machud", "xyz.machud.scratch", "xyz.machud.stash"])
        XCTAssertEqual(model.filteredGroups.count, 3)

        model.filterText = "Quick Draw"
        XCTAssertEqual(model.filteredGroups.map(\.id), ["xyz.machud.stash"])
        XCTAssertEqual(model.filteredGroups.first?.entries.map(\.id), ["xyz.machud.stash/quick-draw"])

        // Recording a clash surfaces lastError without mutating
        model.filterText = ""
        model.assign(HUDHotKey(key: "v", modifiers: ["control", "option"]), to: "xyz.machud.scratch/toggle")
        XCTAssertNotNil(model.lastError)
    }

    // MARK: - Key Recorder Converter

    func testKeyRecorderConverterTranslatesKeysAndModifiers() {
        let cmdSpace = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_Space), modifierFlags: [.command])
        XCTAssertEqual(cmdSpace, HUDHotKey(key: "space", modifiers: ["command"]))

        let ctrlOptG = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_ANSI_G), modifierFlags: [.control, .option])
        XCTAssertEqual(ctrlOptG, HUDHotKey(key: "g", modifiers: ["control", "option"]))

        let f5 = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_F5), modifierFlags: [])
        XCTAssertEqual(f5, HUDHotKey(key: "f5", modifiers: []))

        // Escape cancels (returns nil)
        XCTAssertNil(KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_Escape), modifierFlags: []))
    }

    // MARK: - Search Tab Model

    func testSearchTabModelListsAppSearchProvidersAndCommandApps() {
        let sources = makeSources()
        let model = SearchTabModel(config: { .defaults }, sources: { sources })
        model.reload()

        XCTAssertEqual(model.providers.map(\.title), ["Scratch pads", "Stash snippets & Quick Draw"])
        XCTAssertEqual(model.providers.map(\.isRunning), [true, false])
        // Scratch has 2 palette commands; Stash has 2 palette commands (quick-draw has palette: false)
        XCTAssertEqual(model.commandApps.map(\.appID), ["xyz.machud.scratch", "xyz.machud.stash"])
        XCTAssertEqual(model.commandApps.map(\.commandCount), [2, 2])
    }
}
