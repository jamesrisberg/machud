import AppKit
import Carbon
import Foundation
import HUDKit

// MARK: - UI Extensions on ShortcutRegistry's Canonical Types

extension ShortcutClash {
    /// Human-readable message shown in the Shortcuts page clash badge.
    var message: String {
        switch self {
        case .family(_, let ownerName, let title):
            return "Clashes with \(ownerName): \(title)"
        case .system(let label):
            return "Used by macOS (\(label)) — turn it off in System Settings"
        }
    }
}

extension ShortcutEntry {
    /// Group identifier used by the Shortcuts page (`"machud"` for MacHUD, bundle id for apps).
    var groupID: String {
        switch owner {
        case .machud: return "machud"
        case .app(let id, _, _): return id
        }
    }

    /// Bundle URL for discovered app entries, nil for MacHUD itself.
    var bundleURL: URL? {
        switch owner {
        case .machud: return nil
        case .app(_, _, let url): return url
        }
    }

    /// True when a MacHUD built-in shortcut has a chord (e.g. `⌃⌥W` or `⌃⌥B`), no clash,
    /// and is currently inactive because its feature is off (no widget apps / menu bar hiding off).
    var isInactiveMacHUDDefault: Bool {
        owner == .machud && effectiveHotKey != nil && clash == nil && status == .unassigned
    }

    /// Explains why an inactive MacHUD built-in shortcut is not registered right now.
    var inactiveReason: String? {
        guard isInactiveMacHUDDefault else { return nil }
        switch id {
        case ShortcutRegistry.MacHUDID.widgets:
            return "No widget apps installed"
        case ShortcutRegistry.MacHUDID.menuBar:
            return "Menu bar hiding is off"
        default:
            return "Feature is off"
        }
    }
}

/// A section on the Shortcuts page: MacHUD or one discovered app.
struct ShortcutGroup: Identifiable, Equatable {
    var id: String
    var title: String
    var symbol: String
    var bundleURL: URL?
    var entries: [ShortcutEntry]
}

/// Abstraction backing the Shortcuts page (`ShortcutsTabModel`).
/// Production wires `LiveShortcutsDataSource` to `AppDelegate.shortcuts` (`ShortcutRegistry`);
/// offline snapshot/unit fixtures can use `StaticShortcutsDataSource`.
@MainActor
protocol ShortcutsDataSource: AnyObject {
    /// Called whenever underlying entries change externally (for example after rescan or socket edits).
    var onChange: (() -> Void)? { get set }
    /// Refreshes underlying state if needed (for example re-checking system shortcuts on window show).
    func refresh()
    /// All entries in display order: MacHUD first, then each discovered app's commands.
    func entries() -> [ShortcutEntry]
    /// Sets a custom shortcut (`HUDHotKey.none` disables). Throws `ShortcutError` on invalid chord or clash.
    func setOverride(_ hotKey: HUDHotKey, for id: String) throws
    /// Clears any override for `id`, restoring its default shortcut.
    func resetToDefault(for id: String) throws
    /// SF Symbol fallback for an app group header when no bundle icon is on disk.
    func symbol(forAppID appID: String) -> String
}

/// Live `ShortcutsDataSource` backed directly by `ShortcutRegistry`.
@MainActor
final class LiveShortcutsDataSource: ShortcutsDataSource {
    var onChange: (() -> Void)?

    private let registry: ShortcutRegistry
    private let symbolsProvider: () -> [String: String]

    init(registry: ShortcutRegistry, symbols: @escaping () -> [String: String] = { [:] }) {
        self.registry = registry
        self.symbolsProvider = symbols
        let previous = registry.onChange
        registry.onChange = { [weak self] in
            previous?()
            self?.onChange?()
        }
    }

    func refresh() {
        registry.refresh()
    }

    func entries() -> [ShortcutEntry] {
        registry.entries
    }

    func setOverride(_ hotKey: HUDHotKey, for id: String) throws {
        _ = try registry.set(hotKey, for: id)
    }

    func resetToDefault(for id: String) throws {
        _ = try registry.clear(id: id)
    }

    func symbol(forAppID appID: String) -> String {
        if appID == "machud" { return "rectangle.3.group" }
        return symbolsProvider()[appID] ?? "app"
    }
}

/// Offline `ShortcutsDataSource` backed by static `Config` + `SettingsSource` fixtures,
/// used by deterministic offscreen snapshot tests without launching a supervisor.
@MainActor
final class StaticShortcutsDataSource: ShortcutsDataSource {
    var onChange: (() -> Void)?

    private let configProvider: () -> Config
    private let sourcesProvider: () -> [SettingsSource]
    private let servesWidgets: () -> Bool
    private let systemClash: ((HUDHotKey) -> String?)?
    private var overrides: [String: HUDHotKey] = [:]

    init(
        config: @escaping () -> Config,
        sources: @escaping () -> [SettingsSource],
        servesWidgets: @escaping () -> Bool = { true },
        systemClash: ((HUDHotKey) -> String?)? = nil
    ) {
        self.configProvider = config
        self.sourcesProvider = sources
        self.servesWidgets = servesWidgets
        self.systemClash = systemClash
    }

    func refresh() {}

    func symbol(forAppID appID: String) -> String {
        if appID == "machud" { return "rectangle.3.group" }
        return sourcesProvider().first(where: { $0.id == appID })?.symbol ?? "app"
    }

    func entries() -> [ShortcutEntry] {
        let cfg = configProvider()
        let hk = cfg.hotkeys ?? .defaults
        let mb = cfg.menuBar ?? MenuBarConfig()

        struct Draft {
            var id: String
            var owner: ShortcutEntry.Owner
            var commandID: String
            var title: String
            var help: String?
            var trigger: HUDCommand.Trigger = .press
            var confirm: Bool = false
            var hasInput: Bool = false
            var palette: Bool = false
            var defaultHotKey: HUDHotKey?
            var overrideHotKey: HUDHotKey?
            var effectiveHotKey: HUDHotKey?
            var machudActive: Bool = true
        }

        var drafts: [Draft] = []

        func addMacHUD(id: String, commandID: String, title: String, help: String?,
                       defaultKey: HUDHotKey?, configuredKey: HUDHotKey?,
                       trigger: HUDCommand.Trigger = .press, active: Bool = true) {
            let override: HUDHotKey?
            if let mem = overrides[id] {
                override = mem
            } else if configuredKey?.canonical != defaultKey?.canonical {
                override = configuredKey ?? (defaultKey != nil ? HUDHotKey.none : nil)
            } else {
                override = nil
            }
            let effective = Self.effectiveKey(override: override, defaultKey: defaultKey)
            drafts.append(Draft(id: id, owner: .machud, commandID: commandID, title: title, help: help,
                                trigger: trigger, defaultHotKey: defaultKey, overrideHotKey: override,
                                effectiveHotKey: effective, machudActive: effective != nil && active))
        }

        addMacHUD(id: ShortcutRegistry.MacHUDID.loadoutMenu, commandID: "loadoutMenu",
                  title: "Loadout Wheel", help: "Hold to open the radial wheel; tap to open Search.",
                  defaultKey: Hotkeys.defaults.loadoutMenu, configuredKey: hk.effectiveLoadoutMenu, trigger: .hold)
        addMacHUD(id: ShortcutRegistry.MacHUDID.dock, commandID: "dock",
                  title: "Show / Hide Tool Dock", help: "Shows or hides the MacHUD tool dock.",
                  defaultKey: Hotkeys.defaults.dock, configuredKey: hk.effectiveDock)
        addMacHUD(id: ShortcutRegistry.MacHUDID.search, commandID: "search",
                  title: "Search Bar", help: "Opens or closes MacHUD's search bar.",
                  defaultKey: nil, configuredKey: hk.effectiveSearch)
        addMacHUD(id: ShortcutRegistry.MacHUDID.widgets, commandID: "widgets",
                  title: "Reveal Desktop Widgets", help: "Raises desktop widgets above your windows.",
                  defaultKey: Hotkeys.defaultWidgets, configuredKey: hk.widgetsReveal, active: servesWidgets())
        addMacHUD(id: ShortcutRegistry.MacHUDID.menuBar, commandID: "menuBar",
                  title: "Collapse / Expand Menu Bar", help: "Toggles hidden menu bar items.",
                  defaultKey: MenuBarConfig.defaultHotkey, configuredKey: mb.effectiveHotkey(hotkeys: cfg.hotkeys),
                  active: mb.isEnabled)

        for source in sourcesProvider() where source.id != "machud" {
            let url = source.bundleURL ?? URL(fileURLWithPath: "/Applications/\(source.title).app")
            let owner = ShortcutEntry.Owner.app(id: source.id, name: source.title, bundleURL: url)
            for cmd in source.commands {
                let id = "\(source.id)/\(cmd.id)"
                let override = overrides[id]
                let effective = Self.effectiveKey(override: override, defaultKey: cmd.hotkey?.canonical)
                drafts.append(Draft(id: id, owner: owner, commandID: cmd.id, title: cmd.title, help: cmd.help,
                                    trigger: cmd.trigger, confirm: cmd.confirm, hasInput: cmd.input != nil,
                                    palette: cmd.palette, defaultHotKey: cmd.hotkey?.canonical,
                                    overrideHotKey: override, effectiveHotKey: effective, machudActive: false))
            }
        }

        // Detect clashes
        var claimedBy: [HUDHotKey: (id: String, ownerName: String, title: String)] = [:]
        var clashes: [String: ShortcutClash] = [:]
        for draft in drafts {
            guard let chord = draft.effectiveHotKey?.canonical else { continue }
            if let owner = claimedBy[chord] {
                clashes[draft.id] = .family(entryID: owner.id, ownerName: owner.ownerName, title: owner.title)
            } else if let label = systemClash?(chord) {
                clashes[draft.id] = .system(label: label)
            } else {
                let ownerName: String
                switch draft.owner {
                case .machud: ownerName = "MacHUD"
                case .app(_, let name, _): ownerName = name
                }
                claimedBy[chord] = (draft.id, ownerName, draft.title)
            }
        }

        return drafts.map { draft in
            let clash = clashes[draft.id]
            let status: ShortcutEntry.RegistrationStatus
            if draft.effectiveHotKey == nil {
                status = .unassigned
            } else if clash != nil {
                status = .clash
            } else if draft.owner == .machud {
                status = draft.machudActive ? .registered : .unassigned
            } else {
                status = .registered
            }
            return ShortcutEntry(
                id: draft.id, owner: draft.owner, commandID: draft.commandID,
                title: draft.title, help: draft.help, trigger: draft.trigger,
                confirm: draft.confirm, hasInput: draft.hasInput, palette: draft.palette,
                defaultHotKey: draft.defaultHotKey, overrideHotKey: draft.overrideHotKey,
                effectiveHotKey: draft.effectiveHotKey, status: status, clash: clash
            )
        }
    }

    func setOverride(_ hotKey: HUDHotKey, for id: String) throws {
        let current = entries()
        guard current.contains(where: { $0.id == id }) else {
            throw ShortcutError.unknownEntry(id)
        }
        if hotKey.isNone {
            overrides[id] = HUDHotKey.none
            onChange?()
            return
        }
        if let problem = hotKey.problem {
            throw ShortcutError.invalidHotKey(problem)
        }
        let canonical = hotKey.canonical
        if let other = current.first(where: { $0.id != id && $0.effectiveHotKey?.canonical == canonical }) {
            throw ShortcutError.clash(canonical, .family(entryID: other.id, ownerName: other.appName, title: other.title))
        }
        if let label = systemClash?(canonical) {
            throw ShortcutError.clash(canonical, .system(label: label))
        }
        overrides[id] = canonical
        onChange?()
    }

    func resetToDefault(for id: String) throws {
        let current = entries()
        guard current.contains(where: { $0.id == id }) else {
            throw ShortcutError.unknownEntry(id)
        }
        overrides.removeValue(forKey: id)
        onChange?()
    }

    private static func effectiveKey(override: HUDHotKey?, defaultKey: HUDHotKey?) -> HUDHotKey? {
        if let override { return override.isNone ? nil : override }
        return defaultKey
    }
}

/// View model for the Shortcuts settings page.
@MainActor
final class ShortcutsTabModel: ObservableObject {
    static let tabID = "shortcuts"

    @Published private(set) var groups: [ShortcutGroup] = []
    @Published var filterText: String = ""
    @Published var recordingID: String?
    @Published var highlightedID: String?
    @Published var lastError: String?

    var dataSource: ShortcutsDataSource {
        didSet {
            bindDataSource()
            reload()
        }
    }

    init(dataSource: ShortcutsDataSource) {
        self.dataSource = dataSource
        bindDataSource()
    }

    private func bindDataSource() {
        dataSource.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Refreshes the underlying data source (re-checking system shortcuts) and rebuilds groups.
    func refreshAndReload() {
        dataSource.refresh()
        reload()
    }

    func reload() {
        let all = dataSource.entries()
        var order: [String] = []
        var byGroup: [String: [ShortcutEntry]] = [:]
        var meta: [String: (title: String, symbol: String, bundleURL: URL?)] = [:]
        for entry in all {
            let gid = entry.groupID
            if byGroup[gid] == nil {
                order.append(gid)
                meta[gid] = (entry.appName, dataSource.symbol(forAppID: gid), entry.bundleURL)
            }
            byGroup[gid, default: []].append(entry)
        }
        groups = order.compactMap { gid in
            guard let info = meta[gid], let entries = byGroup[gid] else { return nil }
            return ShortcutGroup(id: gid, title: info.title, symbol: info.symbol, bundleURL: info.bundleURL, entries: entries)
        }
    }

    var filteredGroups: [ShortcutGroup] {
        let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return groups }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return groups.compactMap { group in
            let matches = group.entries.filter { entry in
                let hay = [
                    entry.title,
                    entry.appName,
                    entry.help ?? "",
                    entry.effectiveHotKey?.display ?? "",
                    entry.defaultHotKey?.display ?? "",
                    entry.clash?.message ?? "",
                    entry.inactiveReason ?? "",
                    entry.id,
                ].joined(separator: " ").lowercased()
                return tokens.allSatisfy { hay.contains($0) }
            }
            guard !matches.isEmpty else { return nil }
            return ShortcutGroup(id: group.id, title: group.title, symbol: group.symbol, bundleURL: group.bundleURL, entries: matches)
        }
    }

    var totalCount: Int { groups.reduce(0) { $0 + $1.entries.count } }
    var clashCount: Int { groups.reduce(0) { $0 + $1.entries.filter { $0.clash != nil }.count } }

    func effectiveHotKey(appID: String, commandID: String) -> HUDHotKey? {
        entry(id: "\(appID)/\(commandID)")?.effectiveHotKey
    }

    func entry(id: String) -> ShortcutEntry? {
        for group in groups {
            if let match = group.entries.first(where: { $0.id == id }) { return match }
        }
        return nil
    }

    func assign(_ hotKey: HUDHotKey, to id: String) {
        do {
            try dataSource.setOverride(hotKey, for: id)
            lastError = nil
            recordingID = nil
            reload()
        } catch let err as ShortcutError {
            lastError = err.description
            recordingID = nil
        } catch {
            lastError = error.localizedDescription
            recordingID = nil
        }
    }

    func disable(_ id: String) {
        assign(HUDHotKey.none, to: id)
    }

    func reset(_ id: String) {
        do {
            try dataSource.resetToDefault(for: id)
            lastError = nil
            recordingID = nil
            reload()
        } catch let err as ShortcutError {
            lastError = err.description
        } catch {
            lastError = error.localizedDescription
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = [
            "total": totalCount,
            "clashes": clashCount,
            "groups": groups.map { group -> [String: Any] in
                [
                    "id": group.id,
                    "title": group.title,
                    "entries": group.entries.map(\.json),
                ]
            },
        ]
        if let lastError { d["lastError"] = lastError }
        return d
    }
}

/// Pure translation from macOS `NSEvent` keyCode + modifier flags to `HUDHotKey`,
/// so the key recorder's mapping is unit tested without synthetic system events.
enum KeyRecorderConverter {
    /// Returns a canonical `HUDHotKey` for a keyDown event, or `nil` when Escape is pressed
    /// (cancel recording) or the keyCode is not a supported shortcut key.
    static func hotKey(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> HUDHotKey? {
        if Int(keyCode) == kVK_Escape && modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
            return nil
        }
        guard let name = keyName(for: Int(keyCode)) else { return nil }
        var mods: [String] = []
        if modifierFlags.contains(.control) { mods.append("control") }
        if modifierFlags.contains(.option) { mods.append("option") }
        if modifierFlags.contains(.shift) { mods.append("shift") }
        if modifierFlags.contains(.command) { mods.append("command") }
        return HUDHotKey(key: name, modifiers: mods).canonical
    }

    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_Space: "space", kVK_Tab: "tab", kVK_Return: "return", kVK_Delete: "delete",
        kVK_UpArrow: "up", kVK_DownArrow: "down", kVK_LeftArrow: "left", kVK_RightArrow: "right",
        kVK_ANSI_Grave: "`", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_F1: "f1", kVK_F2: "f2", kVK_F3: "f3", kVK_F4: "f4", kVK_F5: "f5", kVK_F6: "f6",
        kVK_F7: "f7", kVK_F8: "f8", kVK_F9: "f9", kVK_F10: "f10", kVK_F11: "f11", kVK_F12: "f12",
    ]

    static func keyName(for keyCode: Int) -> String? { keyNames[keyCode] }
}
