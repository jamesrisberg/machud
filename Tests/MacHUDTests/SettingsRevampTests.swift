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

    private func makeExternalApps() -> [ExternalApp] {
        let stashManifest = HUDManifest(
            id: "xyz.machud.stash",
            name: "Stash",
            socket: "stash",
            panels: [
                HUDManifest.Panel(id: "main", title: "Stash", symbol: "doc.on.clipboard",
                                  verbs: ["show", "hide", "toggle", "wheel", "clear"], kind: .hover),
            ],
            iconName: "doc.on.clipboard",
            commands: [
                HUDCommand(id: "toggle", title: "Show Stash", help: "Opens or closes the clipboard shelf.",
                           panel: "main", hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"])),
                HUDCommand(id: "quick-draw", title: "Quick Draw", help: "Hold to open the image wheel.",
                           action: "wheel", hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                           trigger: .hold, palette: false, keywords: ["images", "wheel"]),
                HUDCommand(id: "clear-history", title: "Clear Clipboard History", help: "Removes all saved clips.",
                           action: "clear", confirm: true, keywords: ["wipe", "delete"]),
            ]
        )
        let scratchManifest = HUDManifest(
            id: "xyz.machud.scratch",
            name: "Scratch",
            socket: "scratch",
            panels: [
                HUDManifest.Panel(id: "main", title: "Scratch", symbol: "note.text",
                                  verbs: ["show", "hide", "toggle", "new"], kind: .hover),
            ],
            iconName: "note.text",
            commands: [
                HUDCommand(id: "toggle", title: "Show Scratch", panel: "main",
                           hotkey: HUDHotKey(key: "n", modifiers: ["control", "option"])),
                HUDCommand(id: "new-pad", title: "New Scratch pad", help: "Creates a new scratch pad.",
                           action: "new", input: .init(arg: "title", placeholder: "Pad title"), keywords: ["note"]),
            ]
        )
        return [
            ExternalApp(manifest: scratchManifest, bundleURL: URL(fileURLWithPath: "/Applications/Scratch.app")),
            ExternalApp(manifest: stashManifest, bundleURL: URL(fileURLWithPath: "/Applications/Stash.app")),
        ]
    }

    private func makeLiveRegistry(
        configBox: Box<Config>,
        servesWidgets: Bool = false,
        systemShortcuts: [HUDHotKey: String] = [:]
    ) -> ShortcutRegistry {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("machud-settings-p2-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let supervisor = AppSupervisor(workspace: FakeWorkspace(), schedule: { _, _ in })
        let hostPublisher = MenuHostPublisher(url: dir.appendingPathComponent("host.json"))
        var nextID: UInt32 = 1
        let registrar = ShortcutRegistrar(
            register: { _, _, _ in defer { nextID += 1 }; return nextID },
            unregister: { _ in }
        )
        let apps = makeExternalApps()
        let registry = ShortcutRegistry(
            supervisor: supervisor,
            hostPublisher: hostPublisher,
            registrar: registrar,
            apps: { apps },
            config: { configBox.value },
            saveConfig: { configBox.value = $0 },
            servesWidgets: { servesWidgets },
            systemShortcuts: { systemShortcuts },
            yieldActivation: { _ in },
            schedule: { _, _ in }
        )
        registry.startHosting()
        return registry
    }

    // MARK: - Cross-App Settings Search

    func testSearchIndexesStaticManifestSchemasWithoutLaunchingApps() {
        let sources = makeSources()
        let index = SettingsSearchIndex.build(
            sources: sources,
            hasLoadouts: true,
            hasVoice: true,
            hasApps: true
        )

        XCTAssertTrue(index.search("   ").isEmpty)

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

        // Hidden General hotkey rows redirect to Shortcuts page
        let searchHotkeyHits = index.search("hotkeys.search")
        XCTAssertEqual(searchHotkeyHits.first?.pageID, ShortcutsTabModel.tabID)
        XCTAssertEqual(searchHotkeyHits.first?.targetKey, ShortcutRegistry.MacHUDID.search)

        // Command match via keyword
        let quickDrawHits = index.search("quick draw")
        XCTAssertEqual(quickDrawHits.first?.pageID, "xyz.machud.stash")
        XCTAssertEqual(quickDrawHits.first?.targetKey, "command:quick-draw")
        XCTAssertEqual(quickDrawHits.first?.kind, .command)

        // Voice static entry match
        let wakeHits = index.search("wake word")
        XCTAssertTrue(wakeHits.contains { $0.pageID == VoiceSettingsModel.voiceTabID })
    }

    // MARK: - General UI hides 3 legacy hotkey fields while keeping schema intact

    func testGeneralUIHidesLegacyHotkeyTextFieldsWhileKeepingSchemaAndTapTime() {
        // Socket schema keeps all keys intact.
        for key in MacHUDSettings.hiddenInGeneralUI {
            XCTAssertNotNil(MacHUDSettings.schema.field(key), "\(key) must remain in MacHUDSettings.schema")
        }
        let values = MacHUDSettings.values(config: .defaults, enabled: true, orbsHidden: false)
        let fullForm = SettingsForm.build(schema: MacHUDSettings.schema, values: values)
        let generalForm = fullForm.filtering(excluding: MacHUDSettings.hiddenInGeneralUI)

        XCTAssertNil(generalForm.row("hotkeys.loadoutMenu"))
        XCTAssertNil(generalForm.row("hotkeys.dock"))
        XCTAssertNil(generalForm.row("hotkeys.search"))
        XCTAssertNotNil(generalForm.row("hotkeys.tapMilliseconds"), "tap threshold stays visible in General")
    }

    // MARK: - Clash validation on settings set hotkeys.*

    func testMacHUDSettingsApplyRefusesFamilyAndSystemClashesAllOrNothing() throws {
        let spotlight = HUDHotKey(key: "space", modifiers: ["command"]).canonical
        let configBox = Box(Config.defaults)
        let registry = makeLiveRegistry(configBox: configBox, systemShortcuts: [spotlight: "Spotlight"])

        let applied = MacHUDSettings.validateHotKeyClashes(
            parsed: try MacHUDSettings.schema.validate(["hotkeys.search": "control+option+v", "gap": "12"]),
            clashCheck: { hk, id in registry.clash(for: hk, excluding: id) }
        )
        XCTAssertNotNil(applied, "Clashing with Stash's ⌃⌥V must be refused")

        let sysProblem = MacHUDSettings.validateHotKeyClashes(
            parsed: try MacHUDSettings.schema.validate(["hotkeys.search": "command+space"]),
            clashCheck: { hk, id in registry.clash(for: hk, excluding: id) }
        )
        XCTAssertNotNil(sysProblem, "Clashing with Spotlight ⌘Space must be refused")

        let batchDup = MacHUDSettings.validateHotKeyClashes(
            parsed: try MacHUDSettings.schema.validate([
                "hotkeys.dock": "control+option+x",
                "hotkeys.search": "control+option+x",
            ]),
            clashCheck: { hk, id in registry.clash(for: hk, excluding: id) }
        )
        XCTAssertNotNil(batchDup, "Two keys set to the same chord in one request must be refused")

        let okProblem = MacHUDSettings.validateHotKeyClashes(
            parsed: try MacHUDSettings.schema.validate(["hotkeys.dock": "control+option+k", "hotkeys.search": ""]),
            clashCheck: { hk, id in registry.clash(for: hk, excluding: id) }
        )
        XCTAssertNil(okProblem, "Non-clashing chord and empty clear must be accepted")

        // Atomic swap within one batch: dock currently ⌃⌥D, swapping dock->⌃⌥K and search->⌃⌥D succeeds.
        let swapProblem = MacHUDSettings.validateHotKeyClashes(
            parsed: try MacHUDSettings.schema.validate([
                "hotkeys.dock": "control+option+k",
                "hotkeys.search": "control+option+d",
            ]),
            clashCheck: { hk, id in registry.clash(for: hk, excluding: id) }
        )
        XCTAssertNil(swapProblem, "Reusing a chord vacated in the same settings set batch is valid")
    }

    // MARK: - Live ShortcutRegistry <-> ShortcutsTabModel integration

    func testLiveShortcutsDataSourceWiresMutationsClashesResetDisableAndInactiveStatus() throws {
        let spotlight = HUDHotKey(key: "space", modifiers: ["command"]).canonical
        let configBox = Box(Config.defaults)
        let registry = makeLiveRegistry(configBox: configBox, servesWidgets: false, systemShortcuts: [spotlight: "Spotlight"])
        let ds = LiveShortcutsDataSource(registry: registry, symbols: { [
            "xyz.machud.stash": "doc.on.clipboard",
            "xyz.machud.scratch": "note.text",
        ] })
        let model = ShortcutsTabModel(dataSource: ds)
        model.reload()

        // Groups: MacHUD first, then Scratch and Stash
        XCTAssertEqual(model.groups.map(\.id), ["machud", "xyz.machud.scratch", "xyz.machud.stash"])

        // Inactive MacHUD defaults (widgets with servesWidgets=false, menuBar with enabled=false)
        let widgetsEntry = try XCTUnwrap(model.entry(id: ShortcutRegistry.MacHUDID.widgets))
        XCTAssertTrue(widgetsEntry.isInactiveMacHUDDefault)
        XCTAssertNotNil(widgetsEntry.inactiveReason)
        let menuBarEntry = try XCTUnwrap(model.entry(id: ShortcutRegistry.MacHUDID.menuBar))
        XCTAssertTrue(menuBarEntry.isInactiveMacHUDDefault)
        XCTAssertNotNil(menuBarEntry.inactiveReason)

        // Family clash refused (Scratch toggle -> Stash toggle's ⌃⌥V)
        model.assign(HUDHotKey(key: "v", modifiers: ["control", "option"]), to: "xyz.machud.scratch/toggle")
        XCTAssertNotNil(model.lastError)
        XCTAssertNil(configBox.value.shortcuts?["xyz.machud.scratch/toggle"])

        // System clash refused (Search -> Spotlight ⌘Space)
        model.assign(spotlight, to: ShortcutRegistry.MacHUDID.search)
        XCTAssertNotNil(model.lastError)
        XCTAssertNil(configBox.value.hotkeys?.search)

        // Valid custom override persists to config.shortcuts & updates model
        model.assign(HUDHotKey(key: "k", modifiers: ["control", "option"]), to: "xyz.machud.scratch/toggle")
        XCTAssertNil(model.lastError)
        XCTAssertEqual(configBox.value.shortcuts?["xyz.machud.scratch/toggle"], HUDHotKey(key: "k", modifiers: ["control", "option"]))
        XCTAssertEqual(model.effectiveHotKey(appID: "xyz.machud.scratch", commandID: "toggle"),
                       HUDHotKey(key: "k", modifiers: ["control", "option"]))

        // Disable stores HUDHotKey.none and effectiveHotKey becomes nil (never falls back to default)
        model.disable("xyz.machud.scratch/toggle")
        XCTAssertNil(model.lastError)
        XCTAssertEqual(configBox.value.shortcuts?["xyz.machud.scratch/toggle"], HUDHotKey.none)
        let disabled = try XCTUnwrap(model.entry(id: "xyz.machud.scratch/toggle"))
        XCTAssertTrue(disabled.isDisabled)
        XCTAssertNil(disabled.effectiveHotKey)

        // Reset clears override and restores default ⌃⌥N
        model.reset("xyz.machud.scratch/toggle")
        XCTAssertNil(model.lastError)
        XCTAssertNil(configBox.value.shortcuts?["xyz.machud.scratch/toggle"])
        let restored = try XCTUnwrap(model.entry(id: "xyz.machud.scratch/toggle"))
        XCTAssertEqual(restored.effectiveHotKey, HUDHotKey(key: "n", modifiers: ["control", "option"]))
        XCTAssertFalse(restored.isOverridden)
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

    // MARK: - Key Recorder Converter

    func testKeyRecorderConverterTranslatesKeysAndModifiers() {
        let cmdSpace = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_Space), modifierFlags: [.command])
        XCTAssertEqual(cmdSpace, HUDHotKey(key: "space", modifiers: ["command"]))

        let ctrlOptG = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_ANSI_G), modifierFlags: [.control, .option])
        XCTAssertEqual(ctrlOptG, HUDHotKey(key: "g", modifiers: ["control", "option"]))

        let f5 = KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_F5), modifierFlags: [])
        XCTAssertEqual(f5, HUDHotKey(key: "f5", modifiers: []))

        XCTAssertNil(KeyRecorderConverter.hotKey(keyCode: UInt16(kVK_Escape), modifierFlags: []))
    }

    // MARK: - Search Tab Model

    func testSearchTabModelListsAppSearchProvidersAndCommandApps() {
        let sources = makeSources()
        let model = SearchTabModel(config: { .defaults }, sources: { sources })
        model.reload()

        XCTAssertEqual(model.providers.map(\.title), ["Scratch pads", "Stash snippets & Quick Draw"])
        XCTAssertEqual(model.providers.map(\.isRunning), [true, false])
        XCTAssertEqual(model.commandApps.map(\.appID), ["xyz.machud.scratch", "xyz.machud.stash"])
        XCTAssertEqual(model.commandApps.map(\.commandCount), [2, 2])
    }
}

private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}
