import AppKit
import HUDKit

/// Abstraction over `HUDHotKeyCenter` so `ShortcutRegistry` is fully testable without Carbon.
struct ShortcutRegistrar {
    let register: (HUDHotKey, @escaping () -> Void, (() -> Void)?) -> UInt32?
    let unregister: (UInt32) -> Void

    static var shared: ShortcutRegistrar {
        ShortcutRegistrar(
            register: { HUDHotKeyCenter.shared.register($0, onPress: $1, onRelease: $2) },
            unregister: { HUDHotKeyCenter.shared.unregister($0) })
    }
}

/// Why a shortcut chord cannot be registered or assigned.
enum ShortcutClash: Equatable {
    /// Another MacHUD or family-app shortcut already uses this chord.
    case family(entryID: String, ownerName: String, title: String)
    /// A known enabled macOS symbolic hotkey (e.g. Spotlight ⌘Space) uses this chord.
    case system(label: String)

    var description: String {
        switch self {
        case .family(_, let ownerName, let title):
            return "already used by \(ownerName) (\(title))"
        case .system(let label):
            return "used by macOS (\(label)). Turn it off in System Settings first"
        }
    }

    var json: [String: Any] {
        switch self {
        case .family(let entryID, let ownerName, let title):
            return ["kind": "family", "entryID": entryID, "ownerName": ownerName, "title": title]
        case .system(let label):
            return ["kind": "system", "label": label]
        }
    }
}

/// Typed errors thrown by `ShortcutRegistry.set/disable/clear`.
enum ShortcutError: Error, Equatable, CustomStringConvertible {
    case unknownEntry(String)
    case invalidHotKey(String)
    case clash(HUDHotKey, ShortcutClash)

    var description: String {
        switch self {
        case .unknownEntry(let id):
            return "unknown shortcut \(id)"
        case .invalidHotKey(let reason):
            return reason
        case .clash(let chord, let clash):
            return "\(chord.display) is \(clash.description)"
        }
    }
}

/// One entry in the unified `ShortcutRegistry` (either a MacHUD built-in shortcut or a
/// discovered app's usable manifest command).
struct ShortcutEntry: Identifiable, Equatable {
    enum Owner: Equatable {
        case machud
        case app(id: String, name: String, bundleURL: URL)
    }

    enum RegistrationStatus: String, Equatable {
        /// Registered by MacHUD for a running app (after `hasReleased`) or MacHUD itself.
        case registered
        /// Pre-registered by MacHUD while the app is not running (or starting before first reply).
        case preRegistered
        /// Running app has not yet acknowledged releasing its shortcuts.
        case awaitingAck
        /// Running app does not report `hotkeys`; it registers its own shortcuts.
        case appManaged
        /// Effective chord clashes with another family entry or a known system shortcut.
        case clash
        /// Carbon `RegisterEventHotKey` refused registration.
        case failed
        /// No effective shortcut (unassigned or disabled).
        case unassigned
        /// MacHUD shortcut hosting is turned off (e.g. `MACHUD_NO_HOTKEYS`).
        case hostingOff
    }

    let id: String
    let owner: Owner
    let commandID: String
    let title: String
    let help: String?
    let trigger: HUDCommand.Trigger
    let confirm: Bool
    let hasInput: Bool
    let palette: Bool
    let defaultHotKey: HUDHotKey?
    /// Explicit override in `layouts.json`; `HUDHotKey.none` when disabled.
    let overrideHotKey: HUDHotKey?
    /// The chord in effect (nil when unassigned or disabled).
    let effectiveHotKey: HUDHotKey?
    let status: RegistrationStatus
    let clash: ShortcutClash?

    var isDisabled: Bool { overrideHotKey?.isNone == true }
    var isOverridden: Bool { overrideHotKey != nil }
    var display: String { effectiveHotKey?.display ?? "" }

    var appID: String {
        switch owner {
        case .machud: return ExternalAppCatalog.ownBundleID
        case .app(let id, _, _): return id
        }
    }

    var appName: String {
        switch owner {
        case .machud: return "MacHUD"
        case .app(_, let name, _): return name
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = [
            "id": id,
            "owner": owner == .machud ? "machud" : "app",
            "appID": appID,
            "appName": appName,
            "commandID": commandID,
            "title": title,
            "trigger": trigger.rawValue,
            "confirm": confirm,
            "hasInput": hasInput,
            "palette": palette,
            "display": display,
            "disabled": isDisabled,
            "overridden": isOverridden,
            "status": status.rawValue,
        ]
        if let help { d["help"] = help }
        if let defaultHotKey { d["default"] = ["key": defaultHotKey.key, "modifiers": defaultHotKey.modifiers] }
        if let overrideHotKey { d["override"] = ["key": overrideHotKey.key, "modifiers": overrideHotKey.modifiers] }
        if let effectiveHotKey { d["effective"] = ["key": effectiveHotKey.key, "modifiers": effectiveHotKey.modifiers] }
        if let clash { d["clash"] = clash.json }
        return d
    }
}

/// Unified shortcut registry and contract 0.6 shortcut host across MacHUD and every discovered
/// family app.
///
/// Owns:
/// - The live catalog of every MacHUD shortcut + every discovered app's `usableCommands`.
/// - Override persistence in `layouts.json` (`shortcuts: {"<appID>/<commandID>": HUDHotKey}`
///   and MacHUD's own `hotkeys` / `menuBar.hotkey` / `loadouts[].hotkey`).
/// - Clash refusal against all family entries and known enabled macOS symbolic hotkeys.
/// - Exact contract 0.6 shortcut handoff (`CONTRACT.md` § The shortcut handoff, steps 1–10),
///   including `host.json` ordering, `NSRunningApplication` pre-registration, `hotkeys` ack
///   gating, `NSApp.yieldActivation(to:)`, hold press/release sequencing with 1 s bound,
///   and routing `confirm`/`input` hotkeys to the search bar.
@MainActor
final class ShortcutRegistry: ObservableObject {
    /// Stable entry IDs for MacHUD's own shortcuts.
    enum MacHUDID {
        static let loadoutMenu = "machud/loadoutMenu"
        static let dock = "machud/dock"
        static let widgets = "machud/widgets"
        static let menuBar = "machud/menuBar"
        static let search = "machud/search"
        static let loadoutPrefix = "machud/loadout:"
        static func loadout(_ name: String) -> String { loadoutPrefix + name }
    }

    static let holdReleaseTimeout: TimeInterval = 1.0
    static let socketActions = ["list", "set", "clear", "reset"]

    @Published private(set) var entries: [ShortcutEntry] = []
    @Published private(set) var isHosting = false

    /// Called whenever `entries` or `isHosting` changes.
    var onChange: (() -> Void)?
    /// Called when a user-bound shortcut fires for a `confirm` or `input` command (step 8).
    var onOpenCommandInSearch: ((ExternalApp, HUDCommand) -> Void)?

    private let supervisor: AppSupervisor
    private let hostPublisher: MenuHostPublisher
    private let registrar: ShortcutRegistrar
    private let apps: () -> [ExternalApp]
    private let config: () -> Config
    private let saveConfig: (Config) -> Void
    private let servesWidgets: () -> Bool
    private let systemShortcutsProvider: () -> [HUDHotKey: String]
    private let yieldActivation: (String) -> Void
    private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private var cachedSystemShortcuts: [HUDHotKey: String] = [:]

    /// Active Carbon registrations for app commands, keyed by entry ID.
    private struct ActiveRegistration {
        let regID: UInt32
        let chord: HUDHotKey
        let app: ExternalApp
        let command: HUDCommand
    }
    private var activeRegistrations: [String: ActiveRegistration] = [:]

    /// Apps for which MacHUD pre-registered shortcuts while they were not running.
    /// Kept across launch until their first `state`/`hello`/`hotkeys` decides handoff (step 4).
    private var preRegisteredApps: Set<String> = []

    /// Active hold commands currently pressed (press written, release not yet sent).
    private final class ActiveHold {
        let appID: String
        let command: HUDCommand
        var pressReplied = false
        var releaseRequested = false
        var releaseSent = false

        init(appID: String, command: HUDCommand) {
            self.appID = appID
            self.command = command
        }
    }
    private var activeHolds: [String: ActiveHold] = [:]

    init(supervisor: AppSupervisor,
         hostPublisher: MenuHostPublisher,
         registrar: ShortcutRegistrar = .shared,
         apps: @escaping () -> [ExternalApp],
         config: @escaping () -> Config,
         saveConfig: @escaping (Config) -> Void,
         servesWidgets: @escaping () -> Bool = { false },
         systemShortcuts: @escaping () -> [HUDHotKey: String] = SystemShortcuts.current,
         yieldActivation: ((String) -> Void)? = nil,
         schedule: ((TimeInterval, @escaping @MainActor () -> Void) -> Void)? = nil) {
        self.supervisor = supervisor
        self.hostPublisher = hostPublisher
        self.registrar = registrar
        self.apps = apps
        self.config = config
        self.saveConfig = saveConfig
        self.servesWidgets = servesWidgets
        self.systemShortcutsProvider = systemShortcuts
        self.yieldActivation = yieldActivation ?? AppSupervisor.yieldActivationToApp
        self.schedule = schedule ?? { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
        }
        supervisor.yieldActivation = self.yieldActivation
        let previousHotKeys = supervisor.onHotKeysChange
        supervisor.onHotKeysChange = { [weak self] appID in
            previousHotKeys?(appID)
            self?.reconcile(refreshSystem: false)
        }
    }

    // MARK: - Hosting lifecycle (Steps 1 & 10)

    /// Announces `hostsHotkeys: true` in `host.json` BEFORE registering any app shortcut (step 1).
    func startHosting() {
        isHosting = true
        hostPublisher.update(hostsHotkeys: true)
        reconcile(refreshSystem: true)
    }

    /// Releases any active holds, unregisters every app shortcut, then clears `hostsHotkeys`
    /// in `host.json` (step 10).
    func stopHosting() {
        releaseAllActiveHolds()
        unregisterAllAppShortcuts()
        preRegisteredApps.removeAll()
        isHosting = false
        if hostPublisher.isPublished {
            hostPublisher.update(hostsHotkeys: false)
        }
        reconcile(refreshSystem: false)
    }

    /// Rebuilds the registry from current manifests, config, supervisor state, and system
    /// shortcuts, reconciling Carbon registrations.
    func refresh() {
        reconcile(refreshSystem: true)
    }

    // MARK: - Queries (for Lane D Phase 2 and Command Palette)

    func entry(id: String) -> ShortcutEntry? {
        entries.first { $0.id == id }
    }

    func entries(forApp appID: String) -> [ShortcutEntry] {
        entries.filter { $0.appID == appID }
    }

    func effectiveHotKey(appID: String, commandID: String) -> HUDHotKey? {
        entry(id: "\(appID)/\(commandID)")?.effectiveHotKey
    }

    /// Checks whether `hotKey` clashes with any other family entry or any known enabled macOS
    /// symbolic hotkey. Refreshes system shortcuts first so System Settings changes are seen.
    func clash(for hotKey: HUDHotKey, excluding entryID: String? = nil) -> ShortcutClash? {
        clash(for: hotKey, excluding: entryID.map { [$0] } ?? [])
    }

    /// Checks whether `hotKey` clashes with any family entry not in `entryIDs` or any known
    /// enabled macOS symbolic hotkey.
    func clash(for hotKey: HUDHotKey, excluding entryIDs: Set<String>) -> ShortcutClash? {
        cachedSystemShortcuts = systemShortcutsProvider()
        let canonical = hotKey.canonical
        if let other = entries.first(where: { !entryIDs.contains($0.id) && $0.effectiveHotKey?.canonical == canonical }) {
            return .family(entryID: other.id, ownerName: other.appName, title: other.title)
        }
        if let label = cachedSystemShortcuts[canonical] {
            return .system(label: label)
        }
        return nil
    }

    // MARK: - Mutations (set / disable / clear)

    /// Assigns `hotKey` (or disables when `hotKey.isNone`) for `id`, refusing invalid chords and
    /// family/system clashes. Persists to `layouts.json` and reconciles registrations.
    @discardableResult
    func set(_ hotKey: HUDHotKey, for id: String) throws -> ShortcutEntry {
        guard entry(id: id) != nil else { throw ShortcutError.unknownEntry(id) }
        let valueToStore: HUDHotKey
        if hotKey.isNone {
            valueToStore = .none
        } else {
            if let problem = hotKey.problem {
                throw ShortcutError.invalidHotKey(problem)
            }
            let canonical = hotKey.canonical
            if let conflict = clash(for: canonical, excluding: id) {
                throw ShortcutError.clash(canonical, conflict)
            }
            valueToStore = canonical
        }
        persist(value: valueToStore, for: id)
        reconcile(refreshSystem: false)
        return entry(id: id)!
    }

    /// Disables the shortcut for `id` (`{"key": ""}`).
    @discardableResult
    func disable(id: String) throws -> ShortcutEntry {
        try set(.none, for: id)
    }

    /// Clears the override for `id`, restoring its manifest/built-in default.
    @discardableResult
    func clear(id: String) throws -> ShortcutEntry {
        guard entry(id: id) != nil else { throw ShortcutError.unknownEntry(id) }
        persist(value: nil, for: id)
        reconcile(refreshSystem: true)
        return entry(id: id)!
    }

    // MARK: - Persistence into layouts.json

    private func persist(value: HUDHotKey?, for id: String) {
        var cfg = config()
        if id == MacHUDID.loadoutMenu {
            var hk = cfg.hotkeys ?? .defaults
            if let value {
                hk.loadoutMenu = value.isNone ? nil : value
            } else {
                hk.loadoutMenu = Hotkeys.defaults.loadoutMenu
            }
            cfg.hotkeys = hk
        } else if id == MacHUDID.dock {
            var hk = cfg.hotkeys ?? .defaults
            if let value {
                hk.dock = value.isNone ? nil : value
            } else {
                hk.dock = Hotkeys.defaults.dock
            }
            cfg.hotkeys = hk
        } else if id == MacHUDID.widgets {
            var hk = cfg.hotkeys ?? .defaults
            hk.widgets = value
            cfg.hotkeys = hk
        } else if id == MacHUDID.menuBar {
            var mb = cfg.menuBar ?? MenuBarConfig()
            mb.hotkey = value
            cfg.menuBar = mb
            if value == nil { cfg.hotkeys?.menuBar = nil }
        } else if id == MacHUDID.search {
            var hk = cfg.hotkeys ?? .defaults
            hk.search = (value?.isNone == true) ? nil : value
            cfg.hotkeys = hk
        } else if id.hasPrefix(MacHUDID.loadoutPrefix) {
            let name = String(id.dropFirst(MacHUDID.loadoutPrefix.count))
            if var list = cfg.loadouts, let idx = list.firstIndex(where: { $0.name == name }) {
                list[idx].hotkey = (value?.isNone == true) ? nil : value
                cfg.loadouts = list
            }
        } else {
            var map = cfg.shortcuts ?? [:]
            if let value {
                map[id] = value
            } else {
                map.removeValue(forKey: id)
            }
            cfg.shortcuts = map.isEmpty ? nil : map
        }
        saveConfig(cfg)
    }

    // MARK: - Reconciliation & Handoff State Machine (Steps 2–4)

    private struct Draft {
        let id: String
        let owner: ShortcutEntry.Owner
        let commandID: String
        let title: String
        let help: String?
        let trigger: HUDCommand.Trigger
        let confirm: Bool
        let hasInput: Bool
        let palette: Bool
        let defaultHotKey: HUDHotKey?
        let overrideHotKey: HUDHotKey?
        let effectiveHotKey: HUDHotKey?
        let app: ExternalApp?
        let command: HUDCommand?
        let machudActive: Bool
    }

    private func reconcile(refreshSystem: Bool) {
        if refreshSystem {
            cachedSystemShortcuts = systemShortcutsProvider()
        }
        let cfg = config()
        let discoveredApps = apps()
        let drafts = buildDrafts(config: cfg, apps: discoveredApps)

        // First pass: detect family and system clashes in deterministic order.
        var claimedBy: [HUDHotKey: (id: String, ownerName: String, title: String)] = [:]
        var clashes: [String: ShortcutClash] = [:]
        for draft in drafts {
            guard let chord = draft.effectiveHotKey?.canonical else { continue }
            if let owner = claimedBy[chord] {
                clashes[draft.id] = .family(entryID: owner.id, ownerName: owner.ownerName, title: owner.title)
            } else if let sysLabel = cachedSystemShortcuts[chord] {
                clashes[draft.id] = .system(label: sysLabel)
            } else {
                let ownerName: String
                switch draft.owner {
                case .machud: ownerName = "MacHUD"
                case .app(_, let name, _): ownerName = name
                }
                claimedBy[chord] = (draft.id, ownerName, draft.title)
            }
        }

        // Second pass: determine per-app handoff eligibility (steps 2, 3, 4).
        enum AppHostingMode {
            case preRegistered
            case hosted
            case awaitingAck
            case appManaged
            case hostingOff
        }
        var appModes: [String: AppHostingMode] = [:]
        let discoveredIDs = Set(discoveredApps.map(\.id))
        preRegisteredApps.formIntersection(discoveredIDs)

        for app in discoveredApps {
            if !isHosting {
                appModes[app.id] = .hostingOff
                continue
            }
            let running = !supervisor.livePIDs(app.id).isEmpty
            if !running {
                preRegisteredApps.insert(app.id)
                appModes[app.id] = .preRegistered
            } else if let record = supervisor.record(app.id), record.hotkeysKnown {
                if let hk = record.hotkeys {
                    if hk.hasReleased {
                        preRegisteredApps.remove(app.id)
                        appModes[app.id] = .hosted
                    } else {
                        preRegisteredApps.remove(app.id)
                        appModes[app.id] = .awaitingAck
                    }
                } else {
                    // Step 4: app's first state/hello has no `hotkeys` -> unregister immediately.
                    preRegisteredApps.remove(app.id)
                    appModes[app.id] = .appManaged
                }
            } else {
                // Process is up, no state/hello/hotkeys received yet.
                if preRegisteredApps.contains(app.id) {
                    appModes[app.id] = .preRegistered
                } else {
                    // Step 3: was already running; wait for `hasReleased` ack.
                    appModes[app.id] = .awaitingAck
                }
            }
        }

        // Clear active holds for any app that is no longer hosted (e.g. terminated mid-hold).
        for (id, hold) in activeHolds where appModes[hold.appID] != .hosted {
            releaseActiveHoldIfNeeded(id)
            activeHolds.removeValue(forKey: id)
        }

        // Third pass: compute wanted app registrations, unregister dropped/changed ones, register new ones.
        var wantedAppEntries: [String: (chord: HUDHotKey, app: ExternalApp, command: HUDCommand)] = [:]
        for draft in drafts {
            guard let app = draft.app, let command = draft.command,
                  let chord = draft.effectiveHotKey?.canonical,
                  clashes[draft.id] == nil else { continue }
            let mode = appModes[app.id] ?? .hostingOff
            if mode == .preRegistered || mode == .hosted {
                wantedAppEntries[draft.id] = (chord, app, command)
            }
        }

        // Unregister anything no longer wanted or whose chord/command changed.
        for (id, existing) in activeRegistrations {
            let wanted = wantedAppEntries[id]
            let unchanged = wanted != nil
                && wanted!.chord == existing.chord
                && wanted!.command.trigger == existing.command.trigger
                && wanted!.command.confirm == existing.command.confirm
                && (wanted!.command.input != nil) == (existing.command.input != nil)
            if !unchanged {
                releaseActiveHoldIfNeeded(id)
                registrar.unregister(existing.regID)
                activeRegistrations.removeValue(forKey: id)
            }
        }

        // Register missing wanted chords.
        var failedIDs: Set<String> = []
        for draft in drafts {
            guard let wanted = wantedAppEntries[draft.id] else { continue }
            if let existing = activeRegistrations[draft.id] {
                // Keep live registration; refresh app/command metadata if needed.
                activeRegistrations[draft.id] = ActiveRegistration(
                    regID: existing.regID, chord: existing.chord, app: wanted.app, command: wanted.command)
                continue
            }
            let entryID = draft.id
            let app = wanted.app
            let command = wanted.command
            let regID: UInt32?
            if command.confirm || command.input != nil {
                // Step 8: bound shortcut on confirm/input opens search bar at that command.
                regID = registrar.register(wanted.chord, { [weak self] in
                    self?.onOpenCommandInSearch?(app, command)
                }, nil)
            } else if command.trigger == .hold {
                // Step 7: hold command press + release.
                regID = registrar.register(wanted.chord, { [weak self] in
                    self?.handleHoldPress(entryID: entryID, app: app, command: command)
                }, { [weak self] in
                    self?.handleHoldRelease(entryID: entryID)
                })
            } else {
                // Steps 5 & 6: press command with origin: .hotkey + yieldActivation.
                regID = registrar.register(wanted.chord, { [weak self] in
                    self?.runPressCommand(app: app, command: command)
                }, nil)
            }
            if let regID {
                activeRegistrations[draft.id] = ActiveRegistration(
                    regID: regID, chord: wanted.chord, app: app, command: command)
            } else {
                failedIDs.insert(draft.id)
            }
        }

        // Fourth pass: assemble final ShortcutEntry array.
        let built: [ShortcutEntry] = drafts.map { draft in
            let entryClash = clashes[draft.id]
            let status: ShortcutEntry.RegistrationStatus
            if draft.effectiveHotKey == nil {
                status = .unassigned
            } else if entryClash != nil {
                status = .clash
            } else if draft.owner == .machud {
                if !isHosting {
                    status = .hostingOff
                } else {
                    status = draft.machudActive ? .registered : .unassigned
                }
            } else {
                let mode = appModes[draft.app?.id ?? ""] ?? .hostingOff
                switch mode {
                case .hostingOff: status = .hostingOff
                case .awaitingAck: status = .awaitingAck
                case .appManaged: status = .appManaged
                case .preRegistered: status = failedIDs.contains(draft.id) ? .failed : .preRegistered
                case .hosted: status = failedIDs.contains(draft.id) ? .failed : .registered
                }
            }
            return ShortcutEntry(
                id: draft.id,
                owner: draft.owner,
                commandID: draft.commandID,
                title: draft.title,
                help: draft.help,
                trigger: draft.trigger,
                confirm: draft.confirm,
                hasInput: draft.hasInput,
                palette: draft.palette,
                defaultHotKey: draft.defaultHotKey,
                overrideHotKey: draft.overrideHotKey,
                effectiveHotKey: draft.effectiveHotKey,
                status: status,
                clash: entryClash)
        }

        if built != entries {
            entries = built
            onChange?()
        }
    }

    private func buildDrafts(config cfg: Config, apps discoveredApps: [ExternalApp]) -> [Draft] {
        var out: [Draft] = []
        let hk = cfg.hotkeys ?? .defaults
        let mb = cfg.menuBar ?? MenuBarConfig()

        // MacHUD's own hotkeys
        let wheelDefault = Hotkeys.defaults.loadoutMenu
        let wheelEffective = hk.effectiveLoadoutMenu
        let wheelOverride: HUDHotKey? = {
            guard let raw = cfg.hotkeys else { return nil }
            if raw.loadoutMenu == nil || raw.loadoutMenu?.isNone == true { return HUDHotKey.none }
            return raw.loadoutMenu?.canonical == wheelDefault?.canonical ? nil : raw.loadoutMenu
        }()
        out.append(Draft(id: MacHUDID.loadoutMenu, owner: .machud, commandID: "loadoutMenu",
                         title: "Loadout Wheel", help: "Hold to open the radial wheel; tap to open Search.",
                         trigger: .hold, confirm: false, hasInput: false, palette: false,
                         defaultHotKey: wheelDefault, overrideHotKey: wheelOverride, effectiveHotKey: wheelEffective,
                         app: nil, command: nil, machudActive: wheelEffective != nil))

        let dockDefault = Hotkeys.defaults.dock
        let dockEffective = hk.effectiveDock
        let dockOverride: HUDHotKey? = {
            guard let raw = cfg.hotkeys else { return nil }
            if raw.dock == nil || raw.dock?.isNone == true { return HUDHotKey.none }
            return raw.dock?.canonical == dockDefault?.canonical ? nil : raw.dock
        }()
        out.append(Draft(id: MacHUDID.dock, owner: .machud, commandID: "dock",
                         title: "Show / Hide Tool Dock", help: "Shows or hides the MacHUD tool dock.",
                         trigger: .press, confirm: false, hasInput: false, palette: false,
                         defaultHotKey: dockDefault, overrideHotKey: dockOverride, effectiveHotKey: dockEffective,
                         app: nil, command: nil, machudActive: dockEffective != nil))

        let searchEffective = hk.effectiveSearch
        out.append(Draft(id: MacHUDID.search, owner: .machud, commandID: "search",
                         title: "Search Bar", help: "Opens or closes MacHUD's search bar.",
                         trigger: .press, confirm: false, hasInput: false, palette: false,
                         defaultHotKey: nil, overrideHotKey: searchEffective, effectiveHotKey: searchEffective,
                         app: nil, command: nil, machudActive: searchEffective != nil))

        let widgetsDefault = Hotkeys.defaultWidgets
        let widgetsEffective = hk.widgetsReveal
        let widgetsOverride: HUDHotKey? = {
            guard let raw = cfg.hotkeys?.widgets else { return nil }
            if raw.isNone { return HUDHotKey.none }
            return raw.canonical == widgetsDefault.canonical ? nil : raw
        }()
        out.append(Draft(id: MacHUDID.widgets, owner: .machud, commandID: "widgets",
                         title: "Reveal Desktop Widgets", help: "Raises desktop widgets above your windows.",
                         trigger: .press, confirm: false, hasInput: false, palette: false,
                         defaultHotKey: widgetsDefault, overrideHotKey: widgetsOverride, effectiveHotKey: widgetsEffective,
                         app: nil, command: nil, machudActive: widgetsEffective != nil && servesWidgets()))

        let mbDefault = MenuBarConfig.defaultHotkey
        let mbEffective = mb.effectiveHotkey(hotkeys: cfg.hotkeys)
        let mbRaw = mb.hotkey ?? cfg.hotkeys?.menuBar
        let mbOverride: HUDHotKey? = {
            guard let mbRaw else { return nil }
            if mbRaw.isNone { return HUDHotKey.none }
            return mbRaw.canonical == mbDefault.canonical ? nil : mbRaw
        }()
        out.append(Draft(id: MacHUDID.menuBar, owner: .machud, commandID: "menuBar",
                         title: "Collapse / Expand Menu Bar", help: "Toggles hidden menu bar items.",
                         trigger: .press, confirm: false, hasInput: false, palette: false,
                         defaultHotKey: mbDefault, overrideHotKey: mbOverride, effectiveHotKey: mbEffective,
                         app: nil, command: nil, machudActive: mbEffective != nil && mb.isEnabled))

        // Per-loadout hotkeys
        for loadout in ExperimentalLoadouts.offered(in: cfg) {
            let eff = loadout.hotkey.flatMap { $0.isNone ? nil : $0 }
            out.append(Draft(id: MacHUDID.loadout(loadout.name), owner: .machud, commandID: "loadout:\(loadout.name)",
                             title: "Apply Loadout: \(loadout.name)", help: "Applies the \(loadout.name) loadout.",
                             trigger: .press, confirm: false, hasInput: false, palette: false,
                             defaultHotKey: nil, overrideHotKey: eff, effectiveHotKey: eff,
                             app: nil, command: nil, machudActive: eff != nil))
        }

        // Discovered family apps' usable commands
        let overrides = cfg.shortcuts ?? [:]
        for app in discoveredApps {
            let owner = ShortcutEntry.Owner.app(id: app.id, name: app.name, bundleURL: app.bundleURL)
            for cmd in app.manifest.usableCommands {
                let entryID = "\(app.id)/\(cmd.id)"
                let overrideHK = overrides[entryID]
                let effective: HUDHotKey?
                if let overrideHK {
                    effective = overrideHK.isNone ? nil : overrideHK.canonical
                } else {
                    effective = cmd.hotkey?.canonical
                }
                out.append(Draft(id: entryID, owner: owner, commandID: cmd.id,
                                 title: cmd.title, help: cmd.help, trigger: cmd.trigger,
                                 confirm: cmd.confirm, hasInput: cmd.input != nil, palette: cmd.palette,
                                 defaultHotKey: cmd.hotkey?.canonical, overrideHotKey: overrideHK,
                                 effectiveHotKey: effective, app: app, command: cmd, machudActive: false))
            }
        }
        return out
    }

    // MARK: - Command Dispatch (Steps 5, 6, 7)

    private func runPressCommand(app: ExternalApp, command: HUDCommand) {
        guard let request = try? command.request(origin: .hotkey) else { return }
        supervisor.send(app.id, command: request.verb, args: request.args, yieldActivation: true) { result in
            if case .success(let reply) = result, reply["ok"] as? Bool == false,
               let error = reply["error"] as? String {
                Toast.show("\(app.name): \(command.title) failed", detail: error, seconds: 4)
            }
        }
    }

    private func handleHoldPress(entryID: String, app: ExternalApp, command: HUDCommand) {
        guard activeHolds[entryID] == nil else { return }
        // Step 7: if app is not running at key down, launch it and send neither phase.
        guard !supervisor.livePIDs(app.id).isEmpty else {
            _ = supervisor.launch(app.id)
            return
        }
        guard let request = try? command.request(origin: .hotkey, phase: .press) else { return }
        let hold = ActiveHold(appID: app.id, command: command)
        let sent = supervisor.sendIfSubscribed(app.id, command: request.verb, args: request.args,
                                               yieldActivation: true) { [weak self, weak hold] _ in
            guard let self, let hold else { return }
            hold.pressReplied = true
            if hold.releaseRequested && !hold.releaseSent {
                self.sendHoldRelease(entryID: entryID, hold: hold)
            }
        }
        if sent {
            activeHolds[entryID] = hold
        }
    }

    private func handleHoldRelease(entryID: String) {
        guard let hold = activeHolds[entryID], !hold.releaseRequested else { return }
        hold.releaseRequested = true
        if hold.pressReplied {
            sendHoldRelease(entryID: entryID, hold: hold)
            return
        }
        // Step 7: wait for press reply or 1 s bound, whichever is first.
        schedule(Self.holdReleaseTimeout) { [weak self, weak hold] in
            guard let self, let hold, !hold.releaseSent else { return }
            self.sendHoldRelease(entryID: entryID, hold: hold)
        }
    }

    private func sendHoldRelease(entryID: String, hold: ActiveHold) {
        guard !hold.releaseSent else { return }
        hold.releaseSent = true
        if activeHolds[entryID] === hold { activeHolds.removeValue(forKey: entryID) }
        guard let request = try? hold.command.request(origin: .hotkey, phase: .release) else { return }
        supervisor.sendIfSubscribed(hold.appID, command: request.verb, args: request.args)
    }

    private func releaseActiveHoldIfNeeded(_ entryID: String) {
        guard let hold = activeHolds[entryID], !hold.releaseSent else { return }
        hold.releaseRequested = true
        sendHoldRelease(entryID: entryID, hold: hold)
    }

    private func releaseAllActiveHolds() {
        for (id, hold) in activeHolds where !hold.releaseSent {
            hold.releaseRequested = true
            sendHoldRelease(entryID: id, hold: hold)
        }
        activeHolds.removeAll()
    }

    private func unregisterAllAppShortcuts() {
        for (_, active) in activeRegistrations {
            registrar.unregister(active.regID)
        }
        activeRegistrations.removeAll()
    }

    // MARK: - Socket Verb (`shortcuts`)

    func registerControl(_ server: HUDSocketServer) {
        server.register("shortcuts") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            done(self.handle(args))
        }
    }

    func handle(_ args: [String: String]) -> [String: Any] {
        let action = args["action"].flatMap { $0 == "1" ? nil : $0 } ?? args["_"]
            ?? Self.socketActions.first { args[$0] == "1" } ?? "list"
        switch action {
        case "list":
            reconcile(refreshSystem: true)
            return [
                "ok": true,
                "hosting": isHosting,
                "hostFile": hostPublisher.url.path,
                "shortcuts": entries.map(\.json),
            ]
        case "set":
            guard let id = args["id"], !id.isEmpty else {
                return ["ok": false, "error": "shortcuts set needs id=<shortcut id>"]
            }
            let hotKey: HUDHotKey
            if ["1", "true", "yes"].contains((args["disable"] ?? "").lowercased()) {
                hotKey = .none
            } else if let text = args["hotkey"] {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.lowercased() == "none" {
                    hotKey = .none
                } else {
                    if let problem = HotKeyText.problem(trimmed),
                       HUDHotKey(key: trimmed.lowercased(), modifiers: []).problem != nil {
                        return ["ok": false, "error": problem]
                    }
                    guard let parsed = Self.parseHotKeyText(trimmed) else {
                        return ["ok": false, "error": "invalid hotkey \(trimmed)"]
                    }
                    hotKey = parsed
                }
            } else if let key = args["key"] {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    hotKey = .none
                } else {
                    let mods = (args["modifiers"] ?? "")
                        .split(whereSeparator: { ",+ ".contains($0) })
                        .map { String($0).trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    hotKey = HUDHotKey(key: trimmed, modifiers: mods)
                }
            } else {
                return ["ok": false, "error": "shortcuts set needs hotkey=<chord>, key=<key>, or disable=1"]
            }
            do {
                let updated = try set(hotKey, for: id)
                return ["ok": true, "shortcut": updated.json]
            } catch let error as ShortcutError {
                var reply: [String: Any] = ["ok": false, "error": error.description]
                if case .clash(_, let clash) = error { reply["clash"] = clash.json }
                return reply
            } catch {
                return ["ok": false, "error": "\(error)"]
            }
        case "clear", "reset":
            guard let id = args["id"], !id.isEmpty else {
                return ["ok": false, "error": "shortcuts clear needs id=<shortcut id>"]
            }
            do {
                let updated = try clear(id: id)
                return ["ok": true, "shortcut": updated.json]
            } catch {
                return ["ok": false, "error": "\(error)"]
            }
        default:
            return ["ok": false, "error": "shortcuts takes list, set or clear, not \(action)"]
        }
    }

    /// Parses `"ctrl+alt+s"`, `"⌘+space"`, `"f5"`, etc. into a `HUDHotKey`.
    nonisolated static func parseHotKeyText(_ text: String) -> HUDHotKey? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = HotKeyText.parts(trimmed)
        guard let key = parts.last else { return nil }
        let mods = parts.dropLast().map { HotKeyText.modifiers[$0] ?? $0 }
        return HUDHotKey(key: key, modifiers: mods)
    }
}
