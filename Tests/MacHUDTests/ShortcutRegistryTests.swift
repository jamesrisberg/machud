import XCTest
import HUDKit
@testable import MacHUDCore

/// Fake hotkey registrar that records registrations and lets tests fire press/release events
/// without touching Carbon.
@MainActor
final class FakeHotKeyRegistrar {
    struct Slot {
        let id: UInt32
        let hotKey: HUDHotKey
        let onPress: () -> Void
        let onRelease: (() -> Void)?
    }

    private var nextID: UInt32 = 1
    private(set) var active: [UInt32: Slot] = [:]
    /// Log of `"register:<display>"` / `"unregister:<display>"` for ordering assertions.
    var log: [String] = []
    /// Chords that fail registration (simulating Carbon returning nil).
    var failingChords: Set<HUDHotKey> = []
    /// Called right before `register` succeeds (to assert host.json was written first).
    var onRegister: ((HUDHotKey) -> Void)?

    var registrar: ShortcutRegistrar {
        ShortcutRegistrar(
            register: { [weak self] hotKey, onPress, onRelease in
                guard let self else { return nil }
                self.onRegister?(hotKey)
                if self.failingChords.contains(hotKey.canonical) { return nil }
                let id = self.nextID
                self.nextID += 1
                self.active[id] = Slot(id: id, hotKey: hotKey, onPress: onPress, onRelease: onRelease)
                self.log.append("register:\(hotKey.canonical.display)")
                return id
            },
            unregister: { [weak self] id in
                guard let self, let slot = self.active.removeValue(forKey: id) else { return }
                self.log.append("unregister:\(slot.hotKey.canonical.display)")
            })
    }

    var registeredChords: Set<HUDHotKey> {
        Set(active.values.map { $0.hotKey.canonical })
    }

    func press(_ hotKey: HUDHotKey) {
        guard let slot = active.values.first(where: { $0.hotKey.sameChord(as: hotKey) }) else {
            XCTFail("No registered shortcut for \(hotKey.display)")
            return
        }
        slot.onPress()
    }

    func release(_ hotKey: HUDHotKey) {
        guard let slot = active.values.first(where: { $0.hotKey.sameChord(as: hotKey) }) else {
            XCTFail("No registered shortcut for \(hotKey.display)")
            return
        }
        slot.onRelease?()
    }
}

/// Tests the unified ShortcutRegistry, clash refusal, layouts.json persistence, `shortcuts`
/// socket verbs, and exact contract 0.6 handoff (steps 1–10) including hold press/release
/// ordering and confirm/input routing.
@MainActor
final class ShortcutRegistryTests: XCTestCase {
    private var dir: URL!
    private var hostURL: URL!
    private var workspace: FakeWorkspace!
    private var connector: FakeConnector!
    private var clock: ManualClock!
    private var supervisor: AppSupervisor!
    private var registrar: FakeHotKeyRegistrar!
    private var config: Config!
    private var systemHotKeys: [HUDHotKey: String]!
    private var yields: [String] = []
    private var openedInSearch: [(appID: String, commandID: String)] = []
    private var registry: ShortcutRegistry!

    override func setUp() {
        dir = FakeBundles.tempDir("shortcuts")
        hostURL = dir.appendingPathComponent("host.json")
        workspace = FakeWorkspace()
        connector = FakeConnector()
        clock = ManualClock()
        supervisor = AppSupervisor(workspace: workspace, connector: connector, schedule: clock.schedule)
        supervisor.now = { [unowned self] in self.clock.now }
        registrar = FakeHotKeyRegistrar()
        config = Config.defaults
        systemHotKeys = [:]
        yields = []
        openedInSearch = []
    }

    override func tearDown() {
        registry?.stopHosting()
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeApp(id: String = "xyz.machud.stash", name: String = "Stash", socket: String = "stash",
                         commands: [HUDCommand], panelKind: HUDManifest.Panel.Kind = .hover) -> ExternalApp {
        let panel = HUDManifest.Panel(id: "main", title: name, symbol: "doc.on.clipboard",
                                      verbs: ["show", "hide", "toggle", "quick-draw", "clear-all", "new-note", "ping"],
                                      kind: panelKind)
        let manifest = HUDManifest(id: id, name: name, socket: socket, panels: [panel], commands: commands)
        let bundle = dir.appendingPathComponent("\(name).app", isDirectory: true)
        workspace.installed.insert(id)
        return ExternalApp(manifest: manifest, bundleURL: bundle)
    }

    private func makeRegistry(apps: [ExternalApp], hostsHotkeys: Bool = true,
                              servesWidgets: Bool = false) -> ShortcutRegistry {
        supervisor.update(apps: apps, autoLaunch: [])
        let hostPublisher = MenuHostPublisher(url: hostURL, bundleID: "com.jrisberg.machud", pid: getpid())
        let reg = ShortcutRegistry(
            supervisor: supervisor,
            hostPublisher: hostPublisher,
            registrar: registrar.registrar,
            apps: { apps },
            config: { [unowned self] in self.config },
            saveConfig: { [unowned self] updated in self.config = updated },
            servesWidgets: { servesWidgets },
            systemShortcuts: { [unowned self] in self.systemHotKeys },
            yieldActivation: { [unowned self] appID in self.yields.append(appID) },
            schedule: clock.schedule)
        reg.onOpenCommandInSearch = { [unowned self] app, command in
            self.openedInSearch.append((app.id, command.id))
        }
        registry = reg
        if hostsHotkeys {
            hostPublisher.start(hostsMenus: true, hostsHotkeys: false)
            reg.startHosting()
        } else {
            reg.refresh()
        }
        return reg
    }

    // MARK: - Unified catalog & persistence

    func testCollectsAllUsableCommandsAndMacHUDOwnHotkeys() {
        let validToggle = HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                                     hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        let validAction = HUDCommand(id: "clear", title: "Clear History", action: "clear-all", confirm: true)
        let invalidCmd = HUDCommand(id: "broken", title: "Broken", action: "nonexistent-verb")
        let app = makeApp(commands: [validToggle, validAction, invalidCmd])
        config.loadouts = [Loadout(name: "Focus", layout: "Halves", slots: [],
                                   hotkey: HUDHotKey(key: "1", modifiers: ["control", "option"]))]
        let reg = makeRegistry(apps: [app], hostsHotkeys: false, servesWidgets: true)

        XCTAssertNotNil(reg.entry(id: "xyz.machud.stash/toggle"))
        XCTAssertNotNil(reg.entry(id: "xyz.machud.stash/clear"))
        XCTAssertNil(reg.entry(id: "xyz.machud.stash/broken"), "unusable commands are excluded")
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.loadoutMenu))
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.dock))
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.widgets))
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.menuBar))
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.search))
        XCTAssertNotNil(reg.entry(id: ShortcutRegistry.MacHUDID.loadout("Focus")))
        XCTAssertEqual(reg.effectiveHotKey(appID: "xyz.machud.stash", commandID: "toggle"),
                       HUDHotKey(key: "v", modifiers: ["control", "option"]))
    }

    func testConfigShortcutsPersistAndDisableOverrides() throws {
        let json = """
        {
          "shortcuts": {
            "xyz.machud.stash/toggle": {"key": "k", "modifiers": ["control", "option"]},
            "xyz.machud.sift/toggle": {"key": ""}
          }
        }
        """
        let decoded = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.shortcuts?["xyz.machud.stash/toggle"], HUDHotKey(key: "k", modifiers: ["control", "option"]))
        XCTAssertEqual(decoded.shortcuts?["xyz.machud.sift/toggle"], HUDHotKey.none)
        XCTAssertTrue(decoded.shortcuts?["xyz.machud.sift/toggle"]?.isNone == true)

        let stash = makeApp(id: "xyz.machud.stash", name: "Stash", socket: "stash", commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        let sift = makeApp(id: "xyz.machud.sift", name: "Sift", socket: "sift", commands: [
            HUDCommand(id: "toggle", title: "Show Sift", panel: "main",
                       hotkey: HUDHotKey(key: "f", modifiers: ["control", "option"]))
        ])
        config = decoded
        let reg = makeRegistry(apps: [stash, sift], hostsHotkeys: true)

        let stashEntry = try XCTUnwrap(reg.entry(id: "xyz.machud.stash/toggle"))
        XCTAssertEqual(stashEntry.effectiveHotKey, HUDHotKey(key: "k", modifiers: ["control", "option"]))
        XCTAssertEqual(stashEntry.defaultHotKey, HUDHotKey(key: "v", modifiers: ["control", "option"]))
        XCTAssertEqual(stashEntry.status, .preRegistered)

        let siftEntry = try XCTUnwrap(reg.entry(id: "xyz.machud.sift/toggle"))
        XCTAssertNil(siftEntry.effectiveHotKey)
        XCTAssertTrue(siftEntry.isDisabled)
        XCTAssertEqual(siftEntry.status, .unassigned)
        XCTAssertTrue(registrar.registeredChords.contains(HUDHotKey(key: "k", modifiers: ["control", "option"])))
        XCTAssertFalse(registrar.registeredChords.contains(HUDHotKey(key: "f", modifiers: ["control", "option"])))
    }

    // MARK: - Clash refusal & socket verbs

    func testSetRefusesFamilyAndSystemClashesAndClearResets() throws {
        let stash = makeApp(id: "xyz.machud.stash", name: "Stash", socket: "stash", commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        let sift = makeApp(id: "xyz.machud.sift", name: "Sift", socket: "sift", commands: [
            HUDCommand(id: "toggle", title: "Show Sift", panel: "main",
                       hotkey: HUDHotKey(key: "f", modifiers: ["control", "option"]))
        ])
        systemHotKeys = [HUDHotKey(key: "space", modifiers: ["command"]): "Show Spotlight search"]
        let reg = makeRegistry(apps: [stash, sift], hostsHotkeys: true)

        // Family clash with another app's shortcut
        XCTAssertThrowsError(try reg.set(HUDHotKey(key: "f", modifiers: ["control", "option"]), for: "xyz.machud.stash/toggle")) { error in
            XCTAssertTrue("\(error)".contains("Sift"))
        }

        // Family clash with MacHUD's own dock shortcut (⌃⌥D)
        XCTAssertThrowsError(try reg.set(HUDHotKey(key: "d", modifiers: ["control", "option"]), for: "xyz.machud.stash/toggle")) { error in
            XCTAssertTrue("\(error)".contains("MacHUD"))
        }

        // Known system clash (enabled Spotlight ⌘Space)
        XCTAssertThrowsError(try reg.set(HUDHotKey(key: "space", modifiers: ["command"]), for: ShortcutRegistry.MacHUDID.search)) { error in
            XCTAssertTrue("\(error)".contains("Spotlight"))
        }

        // Disabling Spotlight clears the system clash
        systemHotKeys = [:]
        let searchEntry = try reg.set(HUDHotKey(key: "space", modifiers: ["command"]), for: ShortcutRegistry.MacHUDID.search)
        XCTAssertEqual(searchEntry.effectiveHotKey, HUDHotKey(key: "space", modifiers: ["command"]))
        XCTAssertEqual(config.hotkeys?.search, HUDHotKey(key: "space", modifiers: ["command"]))

        // Valid app override via socket verb
        let setReply = reg.handle(["_": "set", "set": "1", "id": "xyz.machud.stash/toggle", "hotkey": "ctrl+alt+y"])
        XCTAssertEqual(setReply["ok"] as? Bool, true)
        XCTAssertEqual(config.shortcuts?["xyz.machud.stash/toggle"], HUDHotKey(key: "y", modifiers: ["control", "option"]))

        // List socket verb
        let listReply = reg.handle(["_": "list", "list": "1"])
        XCTAssertEqual(listReply["ok"] as? Bool, true)
        let items = try XCTUnwrap(listReply["shortcuts"] as? [[String: Any]])
        XCTAssertTrue(items.contains { $0["id"] as? String == "xyz.machud.stash/toggle" && $0["display"] as? String == "⌃⌥Y" })

        // Clear resets to default
        let clearReply = reg.handle(["_": "clear", "clear": "1", "id": "xyz.machud.stash/toggle"])
        XCTAssertEqual(clearReply["ok"] as? Bool, true)
        XCTAssertNil(config.shortcuts?["xyz.machud.stash/toggle"])
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.effectiveHotKey,
                       HUDHotKey(key: "v", modifiers: ["control", "option"]))
    }

    // MARK: - Contract 0.6 Handoff (Steps 1-4 & 10)

    func testStep1WritesHostJSONBeforeRegisteringAnyAppShortcut() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        var hostWasPublishedBeforeFirstRegister = false
        registrar.onRegister = { [unowned self] _ in
            let host = HUDMenuHost.read(from: self.hostURL)
            hostWasPublishedBeforeFirstRegister = (host?.hostsHotkeys == true)
        }
        _ = makeRegistry(apps: [app], hostsHotkeys: true)
        XCTAssertTrue(hostWasPublishedBeforeFirstRegister, "host.json with hostsHotkeys: true must be written BEFORE registering any app shortcut")
    }

    func testStep2PreRegistersNonRunningAppByNSRunningApplicationNotSocket() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        // App has a running process, even though its socket is NOT reachable yet.
        workspace.running[app.id] = [9001]
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .awaitingAck,
                       "must check process list, not failed socket connect")
        XCTAssertTrue(registrar.registeredChords.isEmpty)
    }

    func testStep3RegistersRunningAppOnlyAfterHasReleasedAck() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        workspace.running[app.id] = [9001]
        connector.reachable.insert(app.socketPath)
        // App initially still holds its shortcuts (hasReleased == false).
        connector.stateReply = [
            "ok": true, "panels": [],
            "hotkeys": ["hosted": false, "enabled": true, "registered": ["toggle"], "failed": [], "hostFile": hostURL.path]
        ]
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .awaitingAck)
        XCTAssertTrue(registrar.registeredChords.isEmpty)

        // Now app pushes `hotkeys` event with hasReleased == true.
        connector.onEvents[app.socketPath]?([
            "event": "hotkeys", "hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path
        ])
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .registered)
        XCTAssertTrue(registrar.registeredChords.contains(HUDHotKey(key: "v", modifiers: ["control", "option"])))
    }

    func testStep4UnregistersPreRegisteredAppWhenItStartsWithoutHotkeysSupport() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .preRegistered)
        XCTAssertTrue(registrar.registeredChords.contains(HUDHotKey(key: "v", modifiers: ["control", "option"])))

        // App starts, subscribes, and answers `state` + `hello` with NO `hotkeys` key (older app).
        connector.reachable.insert(app.socketPath)
        connector.stateReply = ["ok": true, "panels": []]
        connector.replies["hello"] = ["ok": true, "hudkit": "0.5.0"]
        workspace.start(app.id, pid: 9002)
        clock.runQueued()

        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .appManaged)
        XCTAssertTrue(registrar.registeredChords.isEmpty, "must unregister immediately so two holders do not both fire")

        // When the older app quits, MacHUD pre-registers again.
        workspace.stop(app.id)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .preRegistered)
        XCTAssertTrue(registrar.registeredChords.contains(HUDHotKey(key: "v", modifiers: ["control", "option"])))
    }

    // MARK: - Steps 5, 6, 7, 8, 10: Press, Yield, Hold, Confirm/Input, Stop Hosting

    func testStep5And6PressLaunchesStoppedAppAndYieldsActivationBeforeRequest() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ], panelKind: .windowed)
        _ = makeRegistry(apps: [app], hostsHotkeys: true)
        let chord = HUDHotKey(key: "v", modifiers: ["control", "option"])

        registrar.press(chord)
        XCTAssertEqual(workspace.launches, [app.id])
        XCTAssertTrue(yields.isEmpty, "yield happens after launch, right before writing the request")

        // App finishes launching and subscribes.
        connector.reachable.insert(app.socketPath)
        connector.stateReply = [
            "ok": true, "panels": [],
            "hotkeys": ["hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path]
        ]
        workspace.start(app.id, pid: 9100)
        clock.runQueued()

        XCTAssertEqual(yields, [app.id])
        let panelReq = connector.requests.first { $0.command == "panel" }
        XCTAssertEqual(panelReq?.args["action"], "toggle")
        XCTAssertEqual(panelReq?.args["id"], "main")
        XCTAssertEqual(panelReq?.args["reason"], "summon")
    }

    func testStep7HoldWaitsForPressReplyOr1sBoundAndLaunchesWithoutPhasesWhenStopped() {
        let holdCmd = HUDCommand(id: "quick-draw", title: "Quick Draw", action: "quick-draw",
                                 hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                                 trigger: .hold, palette: false)
        let app = makeApp(commands: [holdCmd])
        let chord = HUDHotKey(key: "g", modifiers: ["control", "option"])
        _ = makeRegistry(apps: [app], hostsHotkeys: true)

        // Not running at key down: launches app and sends NEITHER phase.
        registrar.press(chord)
        registrar.release(chord)
        XCTAssertEqual(workspace.launches, [app.id])
        XCTAssertTrue(connector.requests.filter { $0.command == "action" }.isEmpty)

        // Now app is running and acknowledged.
        connector.reachable.insert(app.socketPath)
        connector.stateReply = [
            "ok": true, "panels": [],
            "hotkeys": ["hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path]
        ]
        workspace.start(app.id, pid: 9200)
        clock.runQueued()

        // Defer replies to verify release waits for press reply.
        connector.deferred = []
        registrar.press(chord)
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press"])

        registrar.release(chord)
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press"],
                       "release waits until press replies or 1 s passes")

        // Press replies -> release goes out immediately.
        connector.deferred?.removeFirst().reply()
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press", "release"])

        // Second hold: press NEVER replies -> 1 s bound triggers release.
        connector.requests.removeAll()
        connector.deferred = []
        registrar.press(chord)
        registrar.release(chord)
        XCTAssertEqual(connector.requests.map { $0.args["phase"] }, ["press"])
        let delays = clock.runQueued()
        XCTAssertTrue(delays.contains(1.0))
        XCTAssertEqual(connector.requests.map { $0.args["phase"] }, ["press", "release"])
    }

    func testStep8BoundShortcutOnConfirmOrInputOpensSearchBarNeverRunsSilently() throws {
        let confirmCmd = HUDCommand(id: "clear", title: "Clear All", action: "clear-all", confirm: true)
        let inputCmd = HUDCommand(id: "new-note", title: "New Note", action: "new-note",
                                  input: .init(arg: "text", placeholder: "Note text"))
        let app = makeApp(commands: [confirmCmd, inputCmd])
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)

        let k1 = HUDHotKey(key: "x", modifiers: ["control", "option"])
        let k2 = HUDHotKey(key: "n", modifiers: ["control", "option"])
        try reg.set(k1, for: "xyz.machud.stash/clear")
        try reg.set(k2, for: "xyz.machud.stash/new-note")

        registrar.press(k1)
        registrar.press(k2)
        XCTAssertEqual(openedInSearch.map(\.commandID), ["clear", "new-note"])
        XCTAssertTrue(connector.requests.isEmpty, "confirm/input shortcuts must never send socket requests directly")
        XCTAssertTrue(workspace.launches.isEmpty)
    }

    func testStep10StopHostingReleasesActiveHoldUnregistersThenClearsHostJSON() {
        let holdCmd = HUDCommand(id: "quick-draw", title: "Quick Draw", action: "quick-draw",
                                 hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                                 trigger: .hold, palette: false)
        let app = makeApp(commands: [holdCmd])
        workspace.running[app.id] = [9300]
        connector.reachable.insert(app.socketPath)
        connector.stateReply = [
            "ok": true, "panels": [],
            "hotkeys": ["hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path]
        ]
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        let chord = HUDHotKey(key: "g", modifiers: ["control", "option"])

        // Hold key is currently down.
        registrar.press(chord)
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press"])

        reg.stopHosting()
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press", "release"],
                       "stopping hosting while a hold is active must release it")
        XCTAssertTrue(registrar.registeredChords.isEmpty)
        XCTAssertEqual(HUDMenuHost.read(from: hostURL)?.hostsHotkeys, false)
    }

    // MARK: - Real socket handoff + hold latency measurement

    func testRealSocketSubscribeOrderAndEndToEndHoldLatency() throws {
        let sockPath = dir.appendingPathComponent("real-stash.sock").path
        let holdCmd = HUDCommand(id: "quick-draw", title: "Quick Draw", action: "quick-draw",
                                 hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                                 trigger: .hold, palette: false)
        let panel = HUDManifest.Panel(id: "main", title: "Stash", symbol: "doc.on.clipboard",
                                      verbs: ["show", "hide", "toggle", "quick-draw"], kind: .hover)
        let manifest = HUDManifest(id: "xyz.machud.realstash", name: "RealStash", socket: sockPath,
                                   panels: [panel], commands: [holdCmd])

        final class MockHost: HUDPanelHost {
            let panelDescriptors: [HUDManifest.Panel]
            var panelStates: [HUDPanelState]
            var phases: [(phase: String, at: CFAbsoluteTime)] = []
            init(_ panel: HUDManifest.Panel) {
                panelDescriptors = [panel]
                panelStates = [HUDPanelState(id: panel.id, visible: false)]
            }
            func showPanel(_ id: String) {}
            func hidePanel(_ id: String) {}
            func performAction(_ verb: String, args: [String: String], done: @escaping ([String: Any]) -> Void) {
                phases.append((args["phase"] ?? "", CFAbsoluteTimeGetCurrent()))
                done(["ok": true])
            }
        }

        let host = MockHost(panel)
        let server = HUDSocketServer(path: sockPath, label: "machud.test.realstash")
        let router = HUDControlRouter(host: host, server: server, manifest: manifest)
        router.install()
        let runner = HUDCommandRunner(router: router, manifest: manifest)
        let appKeys = HUDCommandHotKeys(runner: runner, enabled: true, hostURL: hostURL, ownPID: 99999,
                                        isAlive: { _ in true }, registrar: HUDCommandHotKeys.Registrar(register: { _, _, _ in 1 }, unregister: { _ in }))
        router.commandHotKeys = appKeys
        appKeys.start()
        XCTAssertTrue(server.start())
        defer { appKeys.stop(); server.stop() }

        let realConnector = HUDSocketConnector()
        let realSupervisor = AppSupervisor(workspace: workspace, connector: realConnector)
        let app = ExternalApp(manifest: manifest, bundleURL: dir.appendingPathComponent("RealStash.app"))
        workspace.installed.insert(app.id)
        workspace.running[app.id] = [99999]
        realSupervisor.update(apps: [app], autoLaunch: [])

        let hostPublisher = MenuHostPublisher(url: hostURL, bundleID: "com.jrisberg.machud", pid: getpid())
        let reg = ShortcutRegistry(
            supervisor: realSupervisor,
            hostPublisher: hostPublisher,
            registrar: registrar.registrar,
            apps: { [app] },
            config: { [unowned self] in self.config },
            saveConfig: { [unowned self] in self.config = $0 },
            servesWidgets: { false },
            systemShortcuts: { [:] },
            yieldActivation: { _ in })
        registry = reg
        hostPublisher.start(hostsMenus: true, hostsHotkeys: false)
        reg.startHosting()
        // App reacts to host.json and publishes hotkeys event.
        appKeys.evaluate()

        XCTAssertTrue(spin(until: { reg.entry(id: "xyz.machud.realstash/quick-draw")?.status == ShortcutEntry.RegistrationStatus.registered }, timeout: 3))

        // Measure 25 press/release round trips through ShortcutRegistry -> HUDSocketConnector -> HUDSocketServer.
        let chord = HUDHotKey(key: "g", modifiers: ["control", "option"])
        var pressDelaysMs: [Double] = []
        for i in 0..<25 {
            let start = CFAbsoluteTimeGetCurrent()
            registrar.press(chord)
            XCTAssertTrue(spin(until: { host.phases.count == i * 2 + 1 }, timeout: 2))
            pressDelaysMs.append((host.phases.last!.at - start) * 1000)
            registrar.release(chord)
            XCTAssertTrue(spin(until: { host.phases.count == i * 2 + 2 }, timeout: 2))
        }
        let sorted = pressDelaysMs.sorted()
        let median = sorted[sorted.count / 2]
        let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
        let maxMs = sorted.last ?? 0
        NSLog("ShortcutRegistry hold press latency (n=25): median=%.2fms p95=%.2fms max=%.2fms", median, p95, maxMs)
        XCTAssertLessThan(median, 20.0, "hold press latency should be low single-digit milliseconds")
    }

    func testSystemShortcutsParsesSpotlightEnabledDisabledAndCustomChords() {
        // Absent key 64 defaults to enabled Spotlight on ⌘Space.
        let empty = SystemShortcuts.parse(plist: ["AppleSymbolicHotKeys": [:]])
        XCTAssertEqual(empty[HUDHotKey(key: "space", modifiers: ["command"]).canonical], "Show Spotlight search")

        // Explicitly disabled key 64 clears ⌘Space.
        let disabled = SystemShortcuts.parse(plist: [
            "AppleSymbolicHotKeys": [
                "64": ["enabled": false, "value": ["parameters": [32, 49, 1_048_576]]]
            ]
        ])
        XCTAssertNil(disabled[HUDHotKey(key: "space", modifiers: ["command"]).canonical])

        // Enabled key 64 on ⌘Space is reported.
        let enabled = SystemShortcuts.parse(plist: [
            "AppleSymbolicHotKeys": [
                "64": ["enabled": true, "value": ["parameters": [32, 49, 1_048_576]]]
            ]
        ])
        XCTAssertEqual(enabled[HUDHotKey(key: "space", modifiers: ["command"]).canonical], "Show Spotlight search")
    }

    func testErrorStateReplyDoesNotMarkAppSelfManaged() {
        let app = makeApp(commands: [
            HUDCommand(id: "toggle", title: "Show Stash", panel: "main",
                       hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]))
        ])
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .preRegistered)

        // App starts; `state` returns an error (`ok: false`) while `hello` is still in flight.
        connector.reachable.insert(app.socketPath)
        connector.stateReply = ["ok": false, "error": "busy"]
        connector.deferred = []
        workspace.start(app.id, pid: 9400)
        clock.runQueued()

        XCTAssertEqual(supervisor.record(app.id)?.hotkeysKnown, false,
                       "an error state reply must not mark hotkeysKnown or flip the app to appManaged")
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .preRegistered)
        XCTAssertTrue(registrar.registeredChords.contains(HUDHotKey(key: "v", modifiers: ["control", "option"])))

        // Now `hello` answers with hasReleased == true -> transitions cleanly to .registered.
        connector.replies["hello"] = [
            "ok": true, "hudkit": "0.6.0",
            "hotkeys": ["hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path]
        ]
        while let next = connector.deferred?.first {
            connector.deferred?.removeFirst()
            next.reply()
        }
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/toggle")?.status, .registered)
    }

    func testAppTerminatingMidHoldClearsActiveHoldSoNextPressWorks() {
        let holdCmd = HUDCommand(id: "quick-draw", title: "Quick Draw", action: "quick-draw",
                                 hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                                 trigger: .hold, palette: false)
        let app = makeApp(commands: [holdCmd])
        workspace.running[app.id] = [9500]
        connector.reachable.insert(app.socketPath)
        connector.stateReply = [
            "ok": true, "panels": [],
            "hotkeys": ["hosted": true, "enabled": true, "registered": [], "failed": [], "hostFile": hostURL.path]
        ]
        let reg = makeRegistry(apps: [app], hostsHotkeys: true)
        let chord = HUDHotKey(key: "g", modifiers: ["control", "option"])

        // Key down starts an active hold, then app crashes/terminates before key up arrives.
        registrar.press(chord)
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press"])

        workspace.stop(app.id)
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/quick-draw")?.status, .preRegistered)

        // App restarts and re-acknowledges.
        connector.requests.removeAll()
        workspace.start(app.id, pid: 9501)
        clock.runQueued()
        XCTAssertEqual(reg.entry(id: "xyz.machud.stash/quick-draw")?.status, .registered)

        // Subsequent press MUST fire (must not be wedged by stale activeHolds entry).
        registrar.press(chord)
        registrar.release(chord)
        XCTAssertEqual(connector.requests.filter { $0.command == "action" }.map { $0.args["phase"] }, ["press", "release"])
    }
}
