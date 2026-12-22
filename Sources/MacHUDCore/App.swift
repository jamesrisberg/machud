import AppKit
import HUDKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: LayoutStore!
    private var monitor: DragMonitor!
    private var statusMenu: StatusMenu!
    private var editor: LayoutEditorController!
    private var panels: PanelRegistry!
    private var engine: LoadoutEngine!
    private var control: ControlServer!
    private var hudHost: MacHUDPanelHost!
    private var router: HUDControlRouter!
    private var externals: ExternalPanels!
    private var machud: MacHUDServices!
    private var catalog: CatalogServices!
    private var updater: MacHUDUpdater?
    private var displays: DisplayWatcher!
    private var displayReapply: DisplayLoadoutReapply?
    private var menuBar: MenuBarManager!
    private var menuHost: MenuHostPublisher!
    private var toolDock: ToolDock!
    private var widgets: WidgetLayer!
    private var widgetUI: WidgetUI!
    private var sessions: SessionsBroker!
    private var feed: FeedBroker!
    private var voice: VoiceServices!
    private var onboarding: OnboardingServices!
    private var diagnostics: DiagnoseMenu!
    private var startup: StartupLoadout?
    private var library: LoadoutLibrary!
    private var search: SearchServices!
    private var shortcuts: ShortcutRegistry!
    private var dockHotkey: (keys: HotKey?, id: UInt32?)?
    private var hudSummon: HUDSummon!
    private var trustTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        HUDEditMenu.install(appName: "MacHUD")
        store = LayoutStore()
        panels = PanelRegistry()
        engine = LoadoutEngine(store: store, panels: panels)
        library = LoadoutLibrary(store: store)
        library.onEdit = { [weak engine] edit, result in engine?.loadoutEdited(edit, result) }
        monitor = DragMonitor(store: store)
        statusMenu = StatusMenu(store: store)
        if !Env.isIsolated, Bundle.main.bundleURL.pathExtension == "app" {
            let updater = MacHUDUpdater()
            self.updater = updater
            statusMenu.updateItem = { updater.menuItem() }
        }
        editor = LayoutEditorController(store: store)
        control = ControlServer()
        // MacHUD contract (hello, panel, state, subscribe, settings, action, quit) first, so
        // MacHUD's own commands below extend it.
        hudHost = MacHUDPanelHost(registry: panels, parking: engine.parking)
        hudHost.ownSettings = MacHUDSettings(store: store, parking: engine.parking)
        router = HUDControlRouter(host: hudHost, server: control)
        router.install()
        registerControlCommands()
        // Other MacHUD-aware apps' panels, found through their machud.json.
        externals = ExternalPanels(registry: panels) { [weak store] in store?.config.discoveryApps ?? AppsConfig() }
        externals.placer = { [weak engine] app, placement in
            // Not `engine?.apply... ?? "gone"`: a nil (success) result would read as failure.
            guard let engine else { return "engine gone" }
            return engine.applyDefaultPlacement(app, placement)
        }
        externals.onAppStopped = { [weak engine] app in engine?.parking.forgetCooperative(socketPath: app.socketPath) }
        externals.autoLaunches = Env.autoApply
        externals.registerControl(control)
        externals.saveConfig = { [weak store] apps in
            guard let store else { return }
            var config = store.config
            var apps = apps
            // The externals see `discoveryApps` (catalog.installDir added to searchPaths);
            // keep the stored search paths as they were written.
            apps.searchPaths = config.apps?.searchPaths
            config.apps = apps
            store.save(config)
        }
        externals.rescan()
        externals.startWatching()
        sessions = SessionsBroker(externals: externals)
        sessions.registerControl(control)
        feed = FeedBroker(externals: externals)
        feed.registerControl(control)
        machud = MacHUDServices(externals: externals, host: hudHost)
        machud.configureSettingsPages(config: { [weak store] in store?.config ?? .defaults })
        machud.registerControl(control)
        installCatalog()
        installVoice()
        installMenuBar()
        installToolDock()
        installMenuHost()
        installWidgets()
        installOnboarding()
        installDiagnostics()
        // Every visibility change (socket, hotkey, menu, close button, sibling push)
        // reaches `subscribe`rs, not only the ones made through the socket.
        panels.onStateChange = { [weak router, weak toolDock] in
            router?.publishState()
            toolDock?.refresh()
        }
        // An announced, forgotten or newly installed app: push `state` and rebuild the dock
        // now, even when no panel's visibility changed.
        externals.onAppsChanged = { [weak self, weak router, weak toolDock] in
            router?.publishState()
            toolDock?.refresh()
            // Types may have come or gone: the gallery, the reveal hotkey and every app's widgets.
            self?.widgets.configChanged()
            self?.registerWidgetsHotkey()
            self?.shortcuts?.refresh()
        }
        control.start()
        displays = DisplayWatcher { [weak self] in self?.displaysChanged() }
        displays.start()
        editor.panelChoicesProvider = { [weak panels] in panels.map { PanelChoice.all(in: $0) } ?? [] }
        editor.captureProvider = { [weak engine] layout in engine?.capture(name: "", layout: layout).slots ?? [] }
        registerDockHotkey()
        statusMenu.hudSections.append { [weak onboarding] in onboarding.map { [$0.menuItem()] } ?? [] }
        statusMenu.hudSections.append { [weak menuBar] in menuBar?.menuItems() ?? [] }
        statusMenu.hudSections.append { [weak voice] in voice.map { [$0.menuItem()] } ?? [] }
        statusMenu.hudSections.append { [weak panels] in
            // Sibling apps' panels are in the Apps section below.
            (panels?.panels ?? []).filter { !($0 is ExternalPanel) && !($0 is MenuBarPanel) && !($0 is ToolDock) }.map { p in
                let item = NSMenuItem(title: (p.isVisible ? "Hide " : "Show ") + p.title, action: #selector(PanelMenuTarget.toggle(_:)), keyEquivalent: "")
                item.target = PanelMenuTarget.shared
                item.representedObject = p.id
                return item
            }
        }
        PanelMenuTarget.shared.registry = panels
        statusMenu.toolDockSection = { [weak toolDock] in toolDock?.statusMenuItems() ?? [] }
        statusMenu.widgetsSection = { [weak self] in
            guard let self, !self.widgets.servingApps.isEmpty || !self.widgets.records.isEmpty else { return [] }
            return [WidgetMenuModel.menuItem(self.widgets, hotkey: self.widgetUI.hotkeysEnabled ? self.store.hotkeys.widgetsReveal : nil) {
                [weak self] in self?.widgetUI.perform($0)
            }]
        }
        statusMenu.appsSection = { [weak machud] in machud?.menuItems() ?? [] }
        statusMenu.openSettings = { [weak machud] in machud?.settingsWindow.show() }
        AXWindow.ownWindowFilter = { [weak panels] w in panels?.panels.contains { $0.window === w } ?? false }
        editor.onClose = { [weak self] in self?.monitor.suspended = false }
        let openEditor: () -> Void = { [weak self] in
            guard let self else { return }
            self.monitor.suspended = true
            self.editor.open()
        }
        statusMenu.openEditor = openEditor
        monitor.onNoLayout = {
            Toast.ask("No layout, open the editor?", button: "Open Editor", seconds: 5) { openEditor() }
        }

        let loadoutMenu = LoadoutMenu.install(store: store, engine: engine, statusMenu: statusMenu, control: control)
        loadoutMenu.openEditor = openEditor
        loadoutMenu.openNewLayout = { [weak self] in
            guard let self else { return }
            self.monitor.suspended = true
            self.editor.openNew()
        }
        loadoutMenu.editLoadout = { [weak self] name in
            guard let self else { return }
            self.monitor.suspended = true
            self.editor.open(loadout: name)
        }
        loadoutMenu.library = library
        installHUDSummon(loadoutMenu)
        installDisplayReapply()
        loadoutMenu.widgetsState = { [weak widgets, weak hudSummon] in
            guard let widgets, !widgets.servingApps.isEmpty else { return nil }
            // As the user left them: the summon's own raising is not theirs to lower.
            let revealed = hudSummon?.userRevealed(widgets.revealed) ?? widgets.revealed
            return .init(revealed: revealed, editing: widgets.editing)
        }
        loadoutMenu.onWidgets = { [weak widgets] edit, on in
            guard let widgets else { return }
            if edit { widgets.setEditing(on) } else { widgets.setRevealed(on) }
        }
        installLoadoutsTab(loadoutMenu)
        installShortcuts()
        installSearch(loadoutMenu)
        startShortcutHosting()
        scheduleStartupLoadout()

        if CommandLine.arguments.contains("--edit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.statusMenu.openEditor?() }
        }

        if !Env.dragMonitor {
            NSLog("MacHUD: isolated instance, not watching window drags (MACHUD_DRAG=1 to enable)")
        // An isolated dev/test instance never raises the system prompt; it just waits. Neither
        // does a launch that shows the onboarding: its Permissions step asks.
        } else if Env.isIsolated || onboarding.wantsLaunch ? Accessibility.isTrusted : Accessibility.requestTrust() {
            monitor.start()
        } else {
            // Wait for the user to grant access in System Settings, then start.
            trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, Accessibility.isTrusted else { return }
                    t.invalidate()
                    self.monitor.start()
                }
            }
        }
    }
}

extension AppDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        displayReapply?.cancel()
        search?.semantic.shutdown()
        voice?.stop()
        // Step 10 of contract 0.6: release active holds and unregister all app shortcuts BEFORE
        // withdrawing host.json so sibling apps cleanly take their defaults back.
        shortcuts?.stopHosting()
        toolDock?.withdraw()
        menuHost?.withdraw()
    }

    /// `startupLoadout`, about two seconds in, once the siblings it names are listening.
    fileprivate func scheduleStartupLoadout() {
        guard let name = store.config.startupLoadout, !name.isEmpty else { return }
        guard Env.autoApply else {
            NSLog("MacHUD: isolated instance, not applying startup loadout '%@' (MACHUD_APPLY_STARTUP=1 to apply)", name)
            return
        }
        let supervisor = externals.supervisor
        let startup = StartupLoadout(schedule: supervisor.schedule, loadout: { [weak store] in
            store?.config.startupLoadout.flatMap { store?.loadout(named: $0) }
        }, isRunning: { [weak supervisor] id in !(supervisor?.livePIDs(id).isEmpty ?? true) },
           isReachable: { [weak supervisor] id in supervisor?.record(id)?.health == .running },
           apply: { [weak engine] loadout in engine?.applyAutomatically(loadout, .startup) })
        startup.start()
        self.startup = startup
    }
}

/// Menu target for "Show/Hide <panel>" items contributed to the status menu.
@MainActor
final class PanelMenuTarget: NSObject {
    static let shared = PanelMenuTarget()
    var registry: PanelRegistry?
    @objc func toggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        registry?.toggle(id)
    }
}

extension AppDelegate {
    /// Control-socket commands that only need the store and engine.
    fileprivate func registerControlCommands() {
        control.register("ping") { _, done in done(["ok": true, "pid": Int(getpid())]) }
        control.register("reload") { [store] _, done in store!.load(); done(["ok": true]) }
        control.register("layouts") { [store] _, done in
            done(["ok": true, "active": store!.activeLayout?.name ?? "",
                  "layouts": store!.layouts.map { ["name": $0.name, "hidden": $0.hidden ?? false, "regions": $0.regions.map { r in
                    ["id": r.id ?? "", "name": r.name ?? "", "x": r.x, "y": r.y, "w": r.w, "h": r.h] }] }])
        }
        control.register("loadouts") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            done(self.library.handle(args))
        }
        control.register("select-layout") { [store] args, done in
            guard let name = args["name"], let i = store!.layouts.firstIndex(where: { $0.name == name }) else {
                done(["ok": false, "error": "no such layout"]); return
            }
            store!.select(index: i); done(["ok": true])
        }
        // `edit` opens the editor; `loadout=<name>` on that loadout's layout, `new=1` on a blank one.
        control.register("edit") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            if let name = args["loadout"] {
                if let refusal = self.engine.editRefusal(loadout: name) { done(refusal); return }
                LoadoutMenu.shared?.editLoadout?(name)
            } else if ["1", "true", "yes"].contains((args["new"] ?? "0").lowercased()) {
                LoadoutMenu.shared?.openNewLayout?()
            } else {
                self.statusMenu.openEditor?()
            }
            done(["ok": true])
        }
        control.register("apply") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            self.engine.handleApply(args, done: done)
        }
        control.register("windows") { [weak self] _, done in
            done(["ok": true, "windows": self?.engine.windows().map { $0.json } ?? []])
        }
        control.register("panels") { [weak self] _, done in
            done(["ok": true, "panels": self?.panels.panels.map { panel -> [String: Any] in
                if let external = panel as? ExternalPanel { return external.json }
                return ["id": panel.id, "title": panel.title, "visible": panel.isVisible]
            } ?? []])
        }
        // The contract's `panel` verb, also accepting an external panel's short id
        // (`portal` for `xyz.viawormhole.wormhole/portal`) when it is unambiguous.
        control.register("panel") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            var args = args
            if let id = args["id"], let panel = self.panels.panel(id: id) { args["id"] = panel.id }
            self.router.handle("panel", args: args, done: done)
        }
        control.register("permissions") { args, done in
            let request = ["1", "true", "yes"].contains((args["request"] ?? "0").lowercased())
            done((request ? Permissions.requestAll() : Permissions.report()).json)
        }
        engine.registerControl(control)
    }
}

extension AppDelegate {
    /// Menu bar management: the `menubar` verb and panel, the ⌃⌥B hotkey, and the status
    /// items (only while `menuBar.enabled`). Follows layouts.json edits.
    fileprivate func installMenuBar() {
        let manager = MenuBarManager(items: StatusBarItems(), probe: SystemMenuBarProbe())
        if !Env.noHotkeys {
            manager.registerHotkey = { hk, press in HotKeyCenter.shared.register(hk, onPress: press) }
            manager.unregisterHotkey = { HotKeyCenter.shared.unregister($0) }
        }
        manager.persist = { [weak store] config in
            guard let store else { return }
            var c = store.config
            c.menuBar = config
            store.save(c)
        }
        manager.onChange = { [weak panels] in panels?.noteChange() }
        manager.registerControl(control)
        panels.register(MenuBarPanel(manager: manager))
        manager.configure(store.menuBar, hotkeys: store.config.hotkeys)
        // DragMonitor and the loadout menu chain onChange too; keep theirs.
        let previous = store.onChange
        store.onChange = { [weak store, weak manager] in
            previous?()
            guard let store else { return }
            MainActor.assumeIsolated { manager?.configure(store.menuBar, hotkeys: store.config.hotkeys) }
        }
        menuBar = manager
    }

    /// Holding the wheel's hotkey brings the tool dock and the desktop widgets up with the wheel
    /// (`HUDSummon`); while it is up, Esc is the summon's rather than the widgets'.
    fileprivate func installHUDSummon(_ menu: LoadoutMenu) {
        let hud = HUDSummon(watch: HUDSummonEvents())
        hud.dock = toolDock
        hud.widgets = widgets
        hud.onActiveChange = { [weak widgetUI] on in widgetUI?.escapeSuspended = on }
        menu.hud = hud
        engine.onWillApply = { [weak hud] in hud?.loadoutWillApply() }
        hudSummon = hud
    }

    /// The settings window's Loadouts tab: reads the store, edits through the library, and
    /// applies, previews, captures and edits through the loadout menu's own entry points.
    fileprivate func installLoadoutsTab(_ menu: LoadoutMenu) {
        let tab = LoadoutsTabModel(services: .init(
            config: { [weak store] in store?.config ?? .defaults },
            displays: { LoadoutSketch.Display.attached() },
            activeLoadout: { [weak engine] in engine?.activeLoadout },
            perform: { [weak library] edit in
                guard let library else { throw LoadoutEditError.noSuchLoadout("") }
                return try library.perform(edit)
            },
            apply: { [weak menu, weak store] name in
                guard let loadout = store?.loadout(named: name) else { return }
                menu?.apply(loadout, clear: false)
            },
            preview: { [weak menu, weak store] name in
                guard let loadout = store?.loadout(named: name) else { return }
                menu?.preview(loadout)
            },
            edit: { [weak menu] name in menu?.editLoadout?(name) },
            capture: { [weak menu] in menu?.captureCurrent() },
            drawNew: { [weak menu] in menu?.openNewLayout?() }))
        machud.settingsWindow.model.loadouts = tab
        let previous = store.onChange
        store.onChange = { [weak tab] in
            previous?()
            MainActor.assumeIsolated { tab?.reload() }
        }
        tab.reload()
    }

    /// The search bar (`search.bar.show(query:)`, `search.bar.hide()`) and the `search` verb;
    /// its loadout rows apply and preview through the loadout menu. A tap of the wheel's hotkey
    /// opens it, and `hotkeys.search` (re-registered when the config changes) toggles it.
    fileprivate func installSearch(_ menu: LoadoutMenu) {
        search = SearchServices(store: store, menu: menu, externals: externals, shortcuts: shortcuts)
        search.registerControl(control)
        let tab = machud.settingsWindow.model.searchTab
        tab?.saveScope = search.control.saveScope
        tab?.semantic = search.semantic
        var lastScope = store.config.documentSearch
        let previousScopeChange = store.onChange
        store.onChange = { [weak store, weak search, weak tab] in
            previousScopeChange?()
            MainActor.assumeIsolated {
                guard let store, lastScope != store.config.documentSearch else { return }
                lastScope = store.config.documentSearch
                tab?.reload()
                search?.control.cancelDocumentRequests()
                if let bar = search?.bar, bar.isVisible { bar.model.scopeChanged() }
            }
        }
        shortcuts.onOpenCommandInSearch = { [weak search, weak shortcuts] app, command in
            let target = CommandTarget(
                appID: app.id,
                appName: app.name,
                bundlePath: app.bundleURL.path,
                command: command,
                shortcutDisplay: shortcuts?.effectiveHotKey(appID: app.id, commandID: command.id)?.display)
            search?.bar.show(command: target)
        }
        menu.onTap = { [weak search] in search?.bar.show() }
        guard !Env.noHotkeys else { return }
        search.registerHotkey(store.hotkeys.effectiveSearch)
        let previous = store.onChange
        store.onChange = { [weak self, weak store, weak search] in
            previous?()
            MainActor.assumeIsolated {
                if let store { search?.registerHotkey(store.hotkeys.effectiveSearch) }
                self?.registerDockHotkey()
            }
        }
    }

    /// Unified shortcut registry across MacHUD and every discovered sibling app, plus the
    /// `shortcuts` control verb. Hosting starts in `startShortcutHosting()` once search is wired.
    fileprivate func installShortcuts() {
        let reg = ShortcutRegistry(
            supervisor: externals.supervisor,
            hostPublisher: menuHost,
            apps: { [weak externals] in externals?.apps ?? [] },
            config: { [weak store] in store?.config ?? .defaults },
            saveConfig: { [weak store] updated in store?.save(updated) },
            servesWidgets: { [weak widgets] in !(widgets?.servingApps.isEmpty ?? true) })
        reg.registerControl(control)
        shortcuts = reg
        machud.bindShortcuts(reg)
        hudHost.ownSettings?.clashCheck = { [weak reg] hk, excluded in reg?.clash(for: hk, excluding: excluded) }
        let previous = store.onChange
        store.onChange = { [weak reg, weak machud] in
            previous?()
            MainActor.assumeIsolated {
                reg?.refresh()
                machud?.settingsWindow.model.searchTab?.reload()
            }
        }
    }

    /// Announces `hostsHotkeys: true` in `host.json` and registers eligible app shortcuts
    /// (skipped under `MACHUD_NO_HOTKEYS`).
    fileprivate func startShortcutHosting() {
        if Env.noHotkeys {
            shortcuts.refresh()
        } else {
            shortcuts.startHosting()
        }
    }

    fileprivate func registerDockHotkey() {
        guard !Env.noHotkeys else { return }
        let hk = store.hotkeys.effectiveDock
        if let dockHotkey, dockHotkey.keys == hk { return }
        if let id = dockHotkey?.id { HotKeyCenter.shared.unregister(id) }
        let id = hk.flatMap { HotKeyCenter.shared.register($0, onPress: { [weak self] in
            MainActor.assumeIsolated {
                // Flips what is on screen: a showing dock, summoned or not, is turned off
                // (`toolDock.enabled` false; an auto-hidden dock that was on too).
                guard let dock = self?.toolDock else { return }
                dock.setEnabled(!dock.isShowing)
            }
        }) }
        dockHotkey = (hk, id)
    }

    /// The app catalog, the installer (`catalog`, `apps install`) and the Apps tab.
    fileprivate func installCatalog() {
        let appCatalog = AppCatalog { [weak store] in store?.config.catalog ?? CatalogConfig() }
        catalog = CatalogServices(externals: externals, catalog: appCatalog)
        catalog.tab.checkForAppUpdate = updater.map { updater in { updater.check() } }
        catalog.showTab = { [weak machud] in machud?.settingsWindow.show(select: AppsTabModel.tabID) }
        machud.settingsWindow.model.apps = catalog.tab
        machud.settingsWindow.onShow = { [weak catalog] in
            catalog?.reloadTab()
            catalog?.catalog.refreshIfStale()
        }
        externals.installActions = { [weak catalog] action, args, done in
            guard let catalog else { done(["ok": false, "error": "app gone"]); return }
            catalog.handleApps(action, args, done: done)
        }
        catalog.registerControl(control)
        appCatalog.start()
    }

    /// The built-in voice host: MacHUD runs it as a child process (`VoiceHostSupervisor`),
    /// forwards `voice …` to its socket, and adds the Voice and Brain settings tabs and the
    /// status menu's Voice submenu.
    fileprivate func installVoice() {
        let services = VoiceServices.live()
        services.openSettings = { [weak machud] tab in machud?.settingsWindow.show(select: tab) }
        services.registerControl(control)
        machud.settingsWindow.model.voice = services.settingsModel
        voice = services
        services.setOrbPosition(store.config.agentOrbPosition)
        let previous = store.onChange
        store.onChange = { [weak store, weak services] in
            previous?()
            MainActor.assumeIsolated {
                if let store { services?.setOrbPosition(store.config.agentOrbPosition) }
            }
        }
        services.start()
    }

    /// `diagnose`: the read-only snapshot of where the family's windows really are, as a socket verb
    /// and as Save Diagnostics in the status menu's Advanced submenu. After the tool dock, the
    /// widgets and the voice host, whose replies it embeds.
    fileprivate func installDiagnostics() {
        let service = DiagnoseLive.service(externals: externals, toolDock: toolDock, widgets: widgets, voice: voice)
        service.registerControl(control)
        diagnostics = DiagnoseMenu(service: service)
        statusMenu.advancedSection = { [weak diagnostics, weak updater] in
            [updater?.automaticChecksItem(), diagnostics?.menuItem()].compactMap { $0 }
        }
    }

    /// First-run onboarding: the full-screen overlay at launch until it is finished or skipped,
    /// Setup Guide… in the menu, and the `onboarding` verb. After the tool dock, which its
    /// Tool dock section drives.
    fileprivate func installOnboarding() {
        let model = OnboardingModel(voice: voice, apps: catalog.tab, permissions: LiveOnboardingPermissions())
        model.wheelOffersWidgets = !(widgets?.servingApps.isEmpty ?? true)
        model.hotkeys = OnboardingHotkeys(radialWheel: store.hotkeys.loadoutMenu?.display ?? "the wheel hotkey",
                                          toolDock: store.hotkeys.dock?.display ?? "the dock hotkey")
        model.toolDock = LiveOnboardingToolDock(dock: toolDock)
        model.loadouts = LiveOnboardingLoadouts(engine: engine, store: store)
        let services = OnboardingServices(model: model, presenter: OnboardingWindowController())
        services.prepareApps = { [weak catalog] in
            catalog?.preselectBundled()
            catalog?.reloadTab()
        }
        services.registerControl(control)
        onboarding = services
        // After the catalog and the voice host have had a moment to come up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak services] in
            MainActor.assumeIsolated { _ = services?.showIfNeeded() }
        }
    }

    /// The tool dock: registered as the `tooldock` panel, with its socket verbs, following
    /// layouts.json edits, the discovered apps and what is parked.
    fileprivate func installToolDock() {
        let dock = ToolDock(registry: panels, externals: externals, config: { [weak store] in
            store?.toolDock ?? ToolDockConfig()
        }, saveConfig: { [weak store] config in
            guard let store else { return }
            var c = store.config
            c.toolDock = config
            store.save(c)
        })
        dock.host = hudHost
        dock.dockRegistry = HUDDockRegistry(url: ToolDock.registryURL)
        dock.parking = engine.parking
        dock.regions = { [weak store] in
            (store?.activeLayout?.regions ?? []).enumerated().map { i, r in (r.name ?? "Region \(i + 1)", r.frame) }
        }
        dock.openSettings = { [weak machud] id in machud?.settingsWindow.show(select: id) }
        dock.registerControl(control)
        panels.register(dock)
        engine.parking.onParkedChange = { [weak dock] in dock?.refresh() }
        let previous = store.onChange
        store.onChange = { [weak dock] in
            previous?()
            MainActor.assumeIsolated { dock?.refresh() }
        }
        toolDock = dock
        engine.hudEngine = HUDLoadoutEngine(externals: externals, dockPosition: { [weak dock] in
            dock?.config().dockPosition
        }, setDockPosition: { [weak dock] position in dock?.position(position) })
        dock.refresh()
    }

    /// Menu bar consolidation: `host.json` tells the siblings whether to hide their status
    /// items (`menuBar.consumeSiblings`), the Apps section shows their menus, and "Show <App>"
    /// summons through the tool dock. `menu-host` reports it.
    fileprivate func installMenuHost() {
        let publisher = MenuHostPublisher()
        publisher.start(hostsMenus: store.menuBar.consumesSiblings)
        menuHost = publisher
        machud.liveMenus = { [weak store] in store?.menuBar.consumesSiblings ?? true }
        machud.summon = { [weak toolDock, weak panels] id in
            guard let panel = panels?.panel(id: id) else { return }
            if let toolDock { _ = toolDock.summon(panel) } else { _ = panels?.show(id) }
        }
        externals.menus.onUpdate = { [weak machud] id in machud?.appMenuUpdated(id) }
        let previous = store.onChange
        store.onChange = { [weak store, weak publisher] in
            previous?()
            guard let store else { return }
            MainActor.assumeIsolated { publisher?.update(hostsMenus: store.menuBar.consumesSiblings) }
        }
        control.register("menu-host") { [weak store, weak publisher] _, done in
            var r: [String: Any] = ["ok": true, "consumeSiblings": store?.menuBar.consumesSiblings ?? true]
            if let publisher { r.merge(publisher.json) { a, _ in a } }
            done(r)
        }
    }

    /// Desktop widgets: the `widgets` verb, sync with every app serving widgets as it
    /// connects, their events, and keeping apps with widgets running. Follows layouts.json edits.
    fileprivate func installWidgets() {
        let layer = WidgetLayer(externals: externals, config: { [weak store] in
            store?.config.widgets ?? WidgetsConfig()
        }, save: { [weak store] widgets in
            guard let store else { return }
            var c = store.config
            c.widgets = widgets
            store.save(c)
        })
        layer.grid = { [weak store] in store?.grid ?? .default }
        let supervisor = externals.supervisor
        externals.keepRunning = { [weak layer] in layer?.appsWithInstances ?? [] }
        supervisor.widgetFrames = { [weak layer] in layer?.frames(app: $0) ?? [] }
        supervisor.onConnected = { [weak layer] in layer?.appConnected($0) }
        supervisor.onAppEvent = { [weak layer] id, event in
            guard event["event"] as? String == "widget" else { return }
            layer?.handle(event: event, from: id)
        }
        layer.summon = { [weak machud] id in machud?.summon?(id) }
        layer.registerControl(control)
        let ui = WidgetUI(layer: layer)
        ui.regions = { [weak store] screen in
            store?.activeLayout?.regions.map { $0.frame.cocoaRect(in: screen.visible) } ?? []
        }
        editor.widgets = layer
        layer.onChange = { [weak ui, weak editor] in
            ui?.refresh()
            editor?.widgetsChanged()
        }
        monitor.isWidget = { [weak layer] frame in layer?.isWidgetFrame(frame) ?? false }
        let previous = store.onChange
        store.onChange = { [weak self, weak layer] in
            previous?()
            MainActor.assumeIsolated {
                layer?.configChanged()
                self?.registerWidgetsHotkey()
            }
        }
        widgets = layer
        widgetUI = ui
        registerWidgetsHotkey()
        externals.refreshKeepRunning()
        engine.hudEngine?.widgets = layer
    }

    /// ⌃⌥W (`hotkeys.widgets`) only while some app serves widgets, so the chord stays free otherwise;
    /// the setup guide's picture of the wheel shows Widgets on the same condition.
    fileprivate func registerWidgetsHotkey() {
        guard let widgets, let widgetUI else { return }
        widgetUI.registerHotkey(widgets.servingApps.isEmpty ? nil : store.hotkeys.widgetsReveal)
        onboarding?.model.wheelOffersWidgets = !widgets.servingApps.isEmpty
    }

    /// Keep the dock, widgets and display references current regardless of whether the user
    /// wants loadout suggestions. Windows only move after the opted-in prompt is accepted.
    fileprivate func displaysChanged() {
        toolDock.refresh()
        widgets.configChanged()
        store.pinDisplays()
        displayReapply?.displaysChanged()
    }

    fileprivate func installDisplayReapply() {
        let gate = DisplayLoadoutReapply(context: { [weak self] in
            guard let self, Env.autoApply, store.config.askToReapplyOnDisplayChange == true,
                  engine.applying == nil, let name = engine.activeLoadout,
                  let loadout = store.loadout(named: name),
                  ExperimentalLoadouts.refusal(for: loadout, in: store.config) == nil else { return nil }
            return .init(loadout: loadout, displays: displays.signature(), configuration: store.config)
        }, target: { [weak engine] in
            guard let screen = engine?.screen(nil) else { return nil }
            return .init(id: DisplayWatcher.id(for: screen), name: screen.localizedName)
        }, prompt: DisplayReapplyPopup(), apply: { [weak engine] request in
            guard let screen = NSScreen.screens.first(where: { DisplayWatcher.id(for: $0) == request.target.id }) else { return }
            engine?.applyAutomatically(request.context.loadout, .displaysChanged, screen: screen)
        })
        displayReapply = gate
        gate.register(on: control)
        let previousChange = store.onChange
        store.onChange = { [weak gate] in
            previousChange?()
            MainActor.assumeIsolated { gate?.contextChanged() }
        }
        let previousApply = engine.onWillApply
        engine.onWillApply = { [weak gate] in previousApply?(); gate?.cancel() }
    }
}

/// Process entry point, called from the thin `MacHUD` executable.
public enum MacHUDApp {
    public static func main() -> Never {
        // `MacHUD ctl <command> [key=value...]` talks to the running instance and exits.
        if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "ctl" {
            exit(ControlClient.run(arguments: Array(CommandLine.arguments.dropFirst(2))))
        }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
        exit(0)
    }
}
