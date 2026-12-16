import AppKit
import Carbon
import Foundation
import HUDKit

/// Why a shortcut chord conflicts with another binding.
enum ShortcutClash: Equatable, Hashable, Sendable {
    /// Another MacHUD or discovered family app command uses the same chord.
    case family(entryID: String, title: String, appName: String)
    /// A known macOS system shortcut (for example enabled Spotlight ⌘Space).
    case system(String)

    var message: String {
        switch self {
        case .family(_, let title, let appName): return "Clashes with \(appName): \(title)"
        case .system(let detail): return detail
        }
    }
}

/// Registration / handoff state of one shortcut entry.
enum ShortcutRegistrationState: Equatable, Hashable, Sendable {
    case registered
    case appOwned
    case disabled
    case unbound
    case clash
    case failed(String)

    var label: String {
        switch self {
        case .registered: return "Active"
        case .appOwned: return "App-owned"
        case .disabled: return "Disabled"
        case .unbound: return "Unbound"
        case .clash: return "Clash"
        case .failed(let reason): return "Failed: \(reason)"
        }
    }
}

/// One row on the Shortcuts page: either a MacHUD hotkey (`machud/<key>`) or an app manifest
/// command (`<appID>/<commandID>`).
struct ShortcutEntry: Identifiable, Equatable, Sendable {
    /// `"machud/<name>"` or `"<appID>/<commandID>"`.
    var id: String
    var appID: String
    var appName: String
    var appSymbol: String
    var bundleURL: URL?
    var title: String
    var help: String?
    var defaultHotKey: HUDHotKey?
    /// `nil` = using default; `HUDHotKey.none` = explicitly disabled; other = custom override.
    var override: HUDHotKey?
    var trigger: HUDCommand.Trigger = .press
    var confirm: Bool = false
    var hasInput: Bool = false
    var clash: ShortcutClash?
    var state: ShortcutRegistrationState = .registered

    var isDisabled: Bool { override?.isNone == true }
    var isCustomized: Bool { override != nil }

    var effectiveHotKey: HUDHotKey? {
        if let override { return override.isNone ? nil : override }
        return defaultHotKey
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

enum ShortcutMutationError: Error, LocalizedError, Equatable {
    case invalidHotKey(String)
    case clash(ShortcutClash)
    case unknownEntry(String)
    case readOnly(String)

    var errorDescription: String? {
        switch self {
        case .invalidHotKey(let reason): return reason
        case .clash(let clash): return clash.message
        case .unknownEntry(let id): return "Unknown shortcut \(id)"
        case .readOnly(let reason): return reason
        }
    }
}

/// Abstraction backing the Shortcuts page.
///
/// Phase 1 binds to `StaticShortcutsDataSource` (reading `layouts.json` hotkeys and static
/// `HUDManifest.usableCommands` defaults). Phase 2 swaps in Lane BC's live `ShortcutRegistry`
/// without changing the Shortcuts UI.
@MainActor
protocol ShortcutsDataSource: AnyObject {
    /// Called whenever underlying entries change externally (for example after rescan or socket edits).
    var onChange: (() -> Void)? { get set }
    /// All entries in display order: MacHUD first, then each discovered app's commands.
    func entries() -> [ShortcutEntry]
    /// Sets a custom shortcut (`HUDHotKey.none` disables). Throws `ShortcutMutationError` on invalid chord or clash.
    func setOverride(_ hotKey: HUDHotKey, for id: String) throws
    /// Clears any override for `id`, restoring its default shortcut.
    func resetToDefault(for id: String) throws
}

/// Phase 1 `ShortcutsDataSource`: reads MacHUD hotkeys from `Config` (`layouts.json`) and app
/// command defaults from static `SettingsSource.commands`. Keeps overrides in memory (and optionally
/// persists MacHUD's own hotkeys when `saveConfig` is wired) with full family & system clash refusal.
@MainActor
final class StaticShortcutsDataSource: ShortcutsDataSource {
    var onChange: (() -> Void)?

    private let configProvider: () -> Config
    private let sourcesProvider: () -> [SettingsSource]
    private let saveConfig: ((Config) -> Void)?
    private let systemClash: ((HUDHotKey) -> String?)?

    /// Phase 1 overrides keyed by entry id (`"machud/<key>"` or `"<appID>/<commandID>"`).
    private var overrides: [String: HUDHotKey] = [:]

    init(
        config: @escaping () -> Config,
        sources: @escaping () -> [SettingsSource],
        saveConfig: ((Config) -> Void)? = nil,
        systemClash: ((HUDHotKey) -> String?)? = nil
    ) {
        self.configProvider = config
        self.sourcesProvider = sources
        self.saveConfig = saveConfig
        self.systemClash = systemClash
    }

    func entries() -> [ShortcutEntry] {
        var raw = buildRawEntries()
        applyClashes(to: &raw)
        return raw
    }

    func setOverride(_ hotKey: HUDHotKey, for id: String) throws {
        let current = entries()
        guard current.contains(where: { $0.id == id }) else {
            throw ShortcutMutationError.unknownEntry(id)
        }

        if hotKey.isNone {
            overrides[id] = HUDHotKey.none
            persistMacHUDHotKeyIfNeeded(id: id, hotKey: HUDHotKey.none)
            onChange?()
            return
        }

        let canonical = hotKey.canonical
        if let problem = canonical.problem {
            throw ShortcutMutationError.invalidHotKey(problem)
        }

        // Refuse family clash against any other active entry.
        if let other = current.first(where: { $0.id != id && $0.effectiveHotKey?.canonical == canonical }) {
            throw ShortcutMutationError.clash(.family(entryID: other.id, title: other.title, appName: other.appName))
        }

        // Refuse known system clash.
        if let reason = systemClash?(canonical) {
            throw ShortcutMutationError.clash(.system(reason))
        }

        overrides[id] = canonical
        persistMacHUDHotKeyIfNeeded(id: id, hotKey: canonical)
        onChange?()
    }

    func resetToDefault(for id: String) throws {
        let current = entries()
        guard let entry = current.first(where: { $0.id == id }) else {
            throw ShortcutMutationError.unknownEntry(id)
        }
        // Check if restoring default would clash with another active entry.
        if let def = entry.defaultHotKey?.canonical {
            if let other = current.first(where: { $0.id != id && $0.effectiveHotKey?.canonical == def }) {
                throw ShortcutMutationError.clash(.family(entryID: other.id, title: other.title, appName: other.appName))
            }
            if let reason = systemClash?(def) {
                throw ShortcutMutationError.clash(.system(reason))
            }
        }
        overrides.removeValue(forKey: id)
        persistMacHUDHotKeyIfNeeded(id: id, hotKey: nil)
        onChange?()
    }

    // MARK: - Building entries

    private func buildRawEntries() -> [ShortcutEntry] {
        let config = configProvider()
        let hotkeys = config.hotkeys ?? .defaults
        let menuBar = config.menuBar ?? MenuBarConfig()
        var out: [ShortcutEntry] = []

        func addMacHUD(
            key: String,
            title: String,
            help: String?,
            defaultKey: HUDHotKey?,
            configuredKey: HUDHotKey?,
            trigger: HUDCommand.Trigger = .press
        ) {
            let id = "machud/\(key)"
            let override: HUDHotKey?
            if let mem = overrides[id] {
                override = mem
            } else if configuredKey?.canonical != defaultKey?.canonical {
                if let configuredKey {
                    override = configuredKey
                } else if defaultKey != nil {
                    override = HUDHotKey.none
                } else {
                    override = nil
                }
            } else {
                override = nil
            }
            let effective = Self.effectiveKey(override: override, defaultKey: defaultKey)
            let state: ShortcutRegistrationState = override?.isNone == true
                ? .disabled
                : (effective == nil ? .unbound : .registered)
            out.append(ShortcutEntry(
                id: id,
                appID: "machud",
                appName: "MacHUD",
                appSymbol: "rectangle.3.group",
                bundleURL: nil,
                title: title,
                help: help,
                defaultHotKey: defaultKey,
                override: override,
                trigger: trigger,
                clash: nil,
                state: state
            ))
        }

        addMacHUD(
            key: "loadoutMenu",
            title: "Radial menu",
            help: "Hold for the loadout wheel; tap to open search.",
            defaultKey: Hotkeys.defaults.loadoutMenu,
            configuredKey: hotkeys.loadoutMenu,
            trigger: .hold
        )
        addMacHUD(
            key: "dock",
            title: "Tool dock",
            help: "Show or hide the tool dock.",
            defaultKey: Hotkeys.defaults.dock,
            configuredKey: hotkeys.dock
        )
        addMacHUD(
            key: "menuBar",
            title: "Menu bar",
            help: "Expand or collapse hidden menu bar items.",
            defaultKey: MenuBarConfig.defaultHotkey,
            configuredKey: menuBar.effectiveHotkey(hotkeys: config.hotkeys)
        )
        addMacHUD(
            key: "widgets",
            title: "Reveal desktop widgets",
            help: "Raise desktop widgets above windows.",
            defaultKey: Hotkeys.defaultWidgets,
            configuredKey: hotkeys.widgetsReveal
        )
        addMacHUD(
            key: "search",
            title: "Search bar",
            help: "Open or close the search bar (turn Spotlight's ⌘Space off first to use ⌘Space).",
            defaultKey: nil,
            configuredKey: hotkeys.search
        )

        // Per-loadout hotkeys for offered loadouts that define one.
        for loadout in ExperimentalLoadouts.offered(in: config) where loadout.hotkey != nil {
            let slug = loadout.name.lowercased().replacingOccurrences(of: " ", with: "-")
            let id = "machud/loadout/\(slug)"
            let override = overrides[id]
            let effective = Self.effectiveKey(override: override, defaultKey: loadout.hotkey)
            let state: ShortcutRegistrationState = override?.isNone == true
                ? .disabled
                : (effective == nil ? .unbound : .registered)
            out.append(ShortcutEntry(
                id: id,
                appID: "machud",
                appName: "MacHUD",
                appSymbol: "rectangle.3.group",
                bundleURL: nil,
                title: "Apply \"\(loadout.name)\"",
                help: "Apply the \(loadout.name) loadout directly.",
                defaultHotKey: loadout.hotkey,
                override: override,
                clash: nil,
                state: state
            ))
        }

        // Discovered apps' manifest commands.
        for source in sourcesProvider() where source.id != "machud" {
            for command in source.commands {
                let id = "\(source.id)/\(command.id)"
                let override = overrides[id]
                let effective = Self.effectiveKey(override: override, defaultKey: command.hotkey)
                let state: ShortcutRegistrationState = override?.isNone == true
                    ? .disabled
                    : (effective == nil ? .unbound : .registered)
                out.append(ShortcutEntry(
                    id: id,
                    appID: source.id,
                    appName: source.title,
                    appSymbol: source.symbol,
                    bundleURL: source.bundleURL,
                    title: command.title,
                    help: command.help,
                    defaultHotKey: command.hotkey,
                    override: override,
                    trigger: command.trigger,
                    confirm: command.confirm,
                    hasInput: command.input != nil,
                    clash: nil,
                    state: state
                ))
            }
        }
        return out
    }

    private static func effectiveKey(override: HUDHotKey?, defaultKey: HUDHotKey?) -> HUDHotKey? {
        if let override { return override.isNone ? nil : override }
        return defaultKey
    }

    private func applyClashes(to entries: inout [ShortcutEntry]) {
        // Group indices by canonical chord to detect family clashes.
        var byChord: [HUDHotKey: [Int]] = [:]
        for idx in entries.indices {
            if let hk = entries[idx].effectiveHotKey?.canonical {
                byChord[hk, default: []].append(idx)
            }
        }
        for (_, indices) in byChord where indices.count > 1 {
            for idx in indices {
                if let otherIdx = indices.first(where: { $0 != idx }) {
                    let other = entries[otherIdx]
                    entries[idx].clash = .family(entryID: other.id, title: other.title, appName: other.appName)
                    entries[idx].state = .clash
                }
            }
        }
        // System clashes (only when not already flagged as a family clash).
        if let systemClash {
            for idx in entries.indices where entries[idx].clash == nil {
                if let hk = entries[idx].effectiveHotKey?.canonical, let reason = systemClash(hk) {
                    entries[idx].clash = .system(reason)
                    entries[idx].state = .clash
                }
            }
        }
    }

    private func persistMacHUDHotKeyIfNeeded(id: String, hotKey: HUDHotKey?) {
        guard let saveConfig, id.hasPrefix("machud/") else { return }
        var config = configProvider()
        switch id {
        case "machud/loadoutMenu":
            config.hotkeys = config.hotkeys ?? .defaults
            config.hotkeys?.loadoutMenu = hotKey.map { $0.isNone ? nil : $0 } ?? Hotkeys.defaults.loadoutMenu
        case "machud/dock":
            config.hotkeys = config.hotkeys ?? .defaults
            config.hotkeys?.dock = hotKey.map { $0.isNone ? nil : $0 } ?? Hotkeys.defaults.dock
        case "machud/menuBar":
            config.menuBar = config.menuBar ?? MenuBarConfig()
            config.menuBar?.hotkey = hotKey
            if hotKey == nil { config.hotkeys?.menuBar = nil }
        case "machud/widgets":
            config.hotkeys = config.hotkeys ?? .defaults
            config.hotkeys?.widgets = hotKey
        case "machud/search":
            config.hotkeys = config.hotkeys ?? .defaults
            config.hotkeys?.search = hotKey.flatMap { $0.isNone ? nil : $0 }
        default:
            return
        }
        saveConfig(config)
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

    func reload() {
        let all = dataSource.entries()
        var order: [String] = []
        var byApp: [String: [ShortcutEntry]] = [:]
        var meta: [String: (title: String, symbol: String, bundleURL: URL?)] = [:]
        for entry in all {
            if byApp[entry.appID] == nil {
                order.append(entry.appID)
                meta[entry.appID] = (entry.appName, entry.appSymbol, entry.bundleURL)
            }
            byApp[entry.appID, default: []].append(entry)
        }
        groups = order.compactMap { appID in
            guard let info = meta[appID], let entries = byApp[appID] else { return nil }
            return ShortcutGroup(id: appID, title: info.title, symbol: info.symbol, bundleURL: info.bundleURL, entries: entries)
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
        let id = "\(appID)/\(commandID)"
        return groups.first { $0.id == appID }?.entries.first { $0.id == id }?.effectiveHotKey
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
                    "entries": group.entries.map { entry -> [String: Any] in
                        var e: [String: Any] = [
                            "id": entry.id,
                            "title": entry.title,
                            "state": entry.state.label,
                            "disabled": entry.isDisabled,
                            "customized": entry.isCustomized,
                        ]
                        if let hk = entry.effectiveHotKey { e["hotkey"] = hk.display }
                        if let clash = entry.clash { e["clash"] = clash.message }
                        return e
                    },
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
