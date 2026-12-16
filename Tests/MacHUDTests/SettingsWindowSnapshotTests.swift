import AppKit
import HUDKit
import XCTest
@testable import MacHUDCore

@MainActor
final class SettingsWindowSnapshotTests: XCTestCase {
    private var snapshotDirectory: URL {
        if let dir = ProcessInfo.processInfo.environment["MACHUD_SETTINGS_SNAPSHOT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("machud-settings-snapshots-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        return scratch
    }

    func testCaptureRevampedSettingsWindowSnapshots() throws {
        let dir = snapshotDirectory
        let size = CGSize(width: 940, height: 620)
        let window = makeSampleWindow()

        var written: [URL] = []

        // 1. General (MacHUD)
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = "machud"
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("general.png"), size: size))

        // 2. Shortcuts (grouped by MacHUD + apps, with clash badge, custom & disabled states)
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = ShortcutsTabModel.tabID
        window.shortcuts?.filterText = ""
        window.shortcuts?.highlightedID = nil
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("shortcuts.png"), size: size))

        // 3. Active cross-app settings search (sidebar hits across apps + navigated & highlighted setting)
        window.searchQuery = "history"
        if let hit = window.searchResults.first {
            window.selectSearchHit(hit)
        }
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("search-active.png"), size: size))

        // 4. App page with manifest commands above schema-driven settings
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = "xyz.machud.stash"
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("app-stash.png"), size: size))

        // 5. Voice page hosted cleanly in the sidebar layout
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = VoiceSettingsModel.voiceTabID
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("voice.png"), size: size))

        // 6. Search settings page (activation, built-in sources, app search providers, commands)
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = SearchTabModel.tabID
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("search-page.png"), size: size))

        // 7. Loadouts page inside the sidebar layout
        window.searchQuery = ""
        window.highlightedSetting = nil
        window.selection = LoadoutsTabModel.tabID
        written.append(try LoadoutsSnapshot.write(window, to: dir.appendingPathComponent("loadouts.png"), size: size))

        try assertNotBlank(written)
    }

    // MARK: - Sample Fixture (Public Family Apps Only)

    private func makeSampleWindow() -> SettingsWindowModel {
        let window = SettingsWindowModel()
        let machudSource = SettingsSource(
            id: "machud",
            title: "MacHUD",
            symbol: "rectangle.3.group",
            socketPath: "/nonexistent",
            bundleSchema: MacHUDSettings.schema,
            isRunning: false,
            canLaunch: false
        )
        let machudTab = SettingsTabModel(source: machudSource)
        machudTab.load()

        let stashCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show Stash", help: "Open or hide the clipboard and snippet shelf.",
                       panel: "main", hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"])),
            HUDCommand(id: "quick-draw", title: "Quick Draw", help: "Hold to open the radial image picker.",
                       action: "wheel", hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                       trigger: .hold, palette: false, keywords: ["images", "wheel"]),
            HUDCommand(id: "clear-history", title: "Clear Clipboard History", help: "Delete all saved clipboard entries.",
                       action: "clear", confirm: true, keywords: ["wipe", "delete"]),
        ]
        let scratchCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show Scratch", help: "Toggle the floating scratch pad.",
                       panel: "main", hotkey: HUDHotKey(key: "n", modifiers: ["control", "option"])),
            HUDCommand(id: "new-pad", title: "New Scratch pad", help: "Create a named pad from the search bar.",
                       action: "new", input: .init(arg: "title", placeholder: "Pad title"), keywords: ["note"]),
        ]
        let serversCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show servers", help: "Show or hide running local dev servers.",
                       panel: "main", hotkey: HUDHotKey(key: "s", modifiers: ["control", "option"])),
            HUDCommand(id: "kill-all", title: "Stop all servers", help: "Terminate every tracked dev server.",
                       action: "kill-all", confirm: true),
        ]
        let siftCommands: [HUDCommand] = [
            HUDCommand(id: "toggle", title: "Show Sift", help: "Open the file shelf window.",
                       panel: "main", hotkey: HUDHotKey(key: "f", modifiers: ["control", "option"])),
        ]

        let appSpecs: [(id: String, name: String, symbol: String, running: Bool, schema: HUDSettingsSchema, commands: [HUDCommand], search: HUDSearchSpec?)] = [
            ("xyz.machud.archibald", "Archibald", "doc.text.magnifyingglass", false, HUDSettingsSchema(settings: [
                .init(key: "maxResults", title: "Maximum results", type: .int, default: .int(20), group: "Search"),
            ]), [], nil),
            ("xyz.machud.calhud", "calHUD", "calendar", true, HUDSettingsSchema(settings: [
                .init(key: "daysAhead", title: "Days ahead", type: .int, default: .int(7), group: "Calendar", min: 1, max: 30),
                .init(key: "showAllDay", title: "Show all-day events", type: .bool, default: .bool(true), group: "Calendar"),
            ]), [], nil),
            ("xyz.machud.ffmpeghud", "ffmpegHUD", "film", false, HUDSettingsSchema(settings: [
                .init(key: "defaultPreset", title: "Default preset", type: .enum, default: .string("mp4-h264"),
                      options: [.init(value: "mp4-h264", title: "MP4 (H.264)"), .init(value: "gif", title: "Animated GIF")],
                      group: "Conversion"),
            ]), [], nil),
            ("xyz.machud.magickhud", "magickHUD", "photo", false, HUDSettingsSchema(settings: [
                .init(key: "defaultFormat", title: "Output format", type: .enum, default: .string("webp"),
                      options: [.init(value: "webp", title: "WebP"), .init(value: "png", title: "PNG")],
                      group: "Images"),
            ]), [], nil),
            ("xyz.machud.scratch", "Scratch", "note.text", true, HUDSettingsSchema(settings: [
                .init(key: "autosaveDelay", title: "Autosave delay (seconds)", type: .number, default: .double(0.75),
                      group: "Editor", help: "How long after typing to save the pad.", min: 0.1, max: 10, step: 0.05),
                .init(key: "fontSize", title: "Editor font size", type: .int, default: .int(13), group: "Editor", min: 10, max: 24),
                .init(key: "menuBar.consumed", title: "Hide menu bar icon while MacHUD runs", type: .bool, default: .bool(true), group: "Menu Bar"),
            ]), scratchCommands, HUDSearchSpec(title: "Scratch pads")),
            ("xyz.machud.servershud", "serversHUD", "server.rack", true, HUDSettingsSchema(settings: [
                .init(key: "pollInterval", title: "Poll interval (seconds)", type: .number, default: .double(2),
                      group: "Monitoring", min: 0.5, max: 30, step: 0.5),
                .init(key: "showSystemPorts", title: "Include system ports", type: .bool, default: .bool(false), group: "Monitoring"),
            ]), serversCommands, nil),
            ("xyz.machud.sift", "Sift", "folder", false, HUDSettingsSchema(settings: [
                .init(key: "defaultFolder", title: "Default folder", type: .path, default: .string("~/Downloads"),
                      group: "Files", help: "Empty reopens the last folder."),
                .init(key: "showHidden", title: "Show hidden files", type: .bool, default: .bool(false), group: "Files"),
                .init(key: "collisionPolicy", title: "When names collide", type: .enum, default: .string("keepBoth"),
                      options: [.init(value: "keepBoth", title: "Keep both"), .init(value: "skip", title: "Skip")],
                      group: "Files"),
            ]), siftCommands, nil),
            ("xyz.machud.stash", "Stash", "doc.on.clipboard", true, HUDSettingsSchema(settings: [
                .init(key: "historyLimit", title: "History limit", type: .int, default: .int(200),
                      group: "Clipboard", help: "Maximum clipboard items kept in history.", min: 20, max: 1000, step: 20),
                .init(key: "ignorePasswords", title: "Ignore password managers", type: .bool, default: .bool(true),
                      group: "Clipboard", help: "Skip concealed pasteboard entries from 1Password and Keychain."),
                .init(key: "quickDrawKeepDays", title: "Keep Quick Draw images (days)", type: .int, default: .int(14),
                      group: "Quick Draw", min: 1, max: 90),
                .init(key: "menuBar.consumed", title: "Hide menu bar icon while MacHUD runs", type: .bool,
                      default: .bool(true), group: "Menu Bar"),
            ]), stashCommands, HUDSearchSpec(title: "Stash snippets & Quick Draw")),
            ("xyz.machud.usagehud", "UsageHUD", "chart.bar", false, HUDSettingsSchema(settings: [
                .init(key: "refreshSeconds", title: "Refresh interval (seconds)", type: .int, default: .int(60),
                      group: "Usage", min: 10, max: 600),
            ]), [], nil),
            ("xyz.machud.widgethud", "widgetHUD", "square.grid.2x2", true, HUDSettingsSchema(settings: [
                .init(key: "temperatureUnit", title: "Temperature unit", type: .enum, default: .string("celsius"),
                      options: [.init(value: "celsius", title: "Celsius"), .init(value: "fahrenheit", title: "Fahrenheit")],
                      group: "Weather"),
            ]), [], nil),
            ("xyz.viawormhole.wormhole", "Wormhole", "arrow.triangle.2.circlepath", false, HUDSettingsSchema(settings: [
                .init(key: "syncOnWake", title: "Sync after wake", type: .bool, default: .bool(true), group: "Sync"),
            ]), [], nil),
        ]

        var allSources = [machudSource]
        var tabs = [machudTab]
        for spec in appSpecs {
            // Keep isRunning false on SettingsTabModel so offscreen snapshot does not attempt socket I/O,
            // while still preserving the running indicator in SearchTabModel via the source spec.
            let tabSource = SettingsSource(
                id: spec.id,
                title: spec.name,
                symbol: spec.symbol,
                socketPath: "/nonexistent",
                bundleSchema: spec.schema,
                isRunning: false,
                canLaunch: true,
                commands: spec.commands,
                searchSpec: spec.search
            )
            let tab = SettingsTabModel(source: tabSource)
            tab.load()
            tabs.append(tab)

            var displaySource = tabSource
            displaySource.isRunning = spec.running
            allSources.append(displaySource)
        }
        window.tabs = tabs

        var config = (try? LoadoutsFixture.config(multiDesktop: false)) ?? .defaults
        config.hotkeys = Hotkeys(
            loadoutMenu: Hotkeys.defaults.loadoutMenu,
            dock: Hotkeys.defaults.dock,
            search: HUDHotKey(key: "space", modifiers: ["command"])
        )

        let shortcutsDS = StaticShortcutsDataSource(
            config: { config },
            sources: { allSources },
            servesWidgets: { false },
            systemClash: { hk in
                hk.canonical == HUDHotKey(key: "space", modifiers: ["command"]).canonical
                    ? "Spotlight" : nil
            }
        )
        // Show one custom override and one disabled shortcut in the snapshot for full visual coverage.
        try? shortcutsDS.setOverride(HUDHotKey(key: "k", modifiers: ["control", "option"]), for: "xyz.machud.sift/toggle")
        try? shortcutsDS.setOverride(HUDHotKey.none, for: "xyz.machud.scratch/toggle")

        let shortcuts = ShortcutsTabModel(dataSource: shortcutsDS)
        shortcuts.reload()
        window.shortcuts = shortcuts

        let searchTab = SearchTabModel(config: { config }, sources: { allSources })
        searchTab.reload()
        window.searchTab = searchTab

        let loadouts = LoadoutsTabModel(services: .init(
            config: { config },
            displays: { LoadoutsFixture.displays },
            activeLoadout: { "Code" },
            perform: { _ in LoadoutEditResult(loadout: nil) }))
        loadouts.reload()
        window.loadouts = loadouts

        window.voice = VoiceSettingsModel()

        let apps = AppsTabModel()
        apps.catalogNote = "11 apps in the MacHUD catalog"
        window.apps = apps

        return window
    }

    private func assertNotBlank(_ files: [URL]) throws {
        for url in files {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)), url.lastPathComponent)
            XCTAssertGreaterThan(rep.pixelsWide, 0)
            let corner = try XCTUnwrap(rep.colorAt(x: 2, y: 2))
            var differs = false
            for x in stride(from: 40, to: rep.pixelsWide - 40, by: 37) where !differs {
                for y in stride(from: 60, to: rep.pixelsHigh - 40, by: 29) where rep.colorAt(x: x, y: y) != corner {
                    differs = true
                    break
                }
            }
            XCTAssertTrue(differs, "\(url.lastPathComponent) is blank")
        }
    }
}
