import Foundation
import HUDKit
import HUDFileSearch

/// The search bar and what feeds it: the app index and launch counts (seeded once from Alfred),
/// discovered family apps' manifest `commands`, Spotlight's files, the offered loadouts, running
/// apps' `search` verb results, and MacHUD's `search` socket verb.
///
/// An isolated instance reads no Alfred history unless `MACHUD_ALFRED_DB` names one, and queries
/// no live `/Applications` apps unless `apps.standardDirectories == false` or `MACHUD_APP_SEARCH`
/// is set.
@MainActor
final class SearchServices {
    let bar: SearchBar
    let control: SearchControl
    let semantic: SemanticSearch
    private let counts: LaunchCounts
    private let index: AppIndex
    private let performer = SearchPerformer()
    private let alfred: URL?

    init(store: LayoutStore, menu: LoadoutMenu, externals: ExternalPanels,
         shortcuts: ShortcutRegistry? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        let counts = LaunchCounts()
        let index = AppIndex()
        let supervisor = externals.supervisor
        let commandsProvider: () -> [CommandEntry] = { [weak externals, weak shortcuts] in
            guard let externals else { return [] }
            return externals.apps.flatMap { app in
                app.manifest.usableCommands.filter(\.palette).map { cmd in
                    CommandEntry(
                        appID: app.id,
                        appName: app.name,
                        bundlePath: app.bundleURL.path,
                        command: cmd,
                        shortcutDisplay: shortcuts?.effectiveHotKey(appID: app.id, commandID: cmd.id)?.display)
                }
            }
        }
        let appSearchFactory: () -> AppSearchSource? = { [weak store, weak externals, weak supervisor] in
            let isolated = Env.isIsolated(in: environment)
            let allowSearch = !isolated
                || Env.value("APP_SEARCH", in: environment) != nil
                || store?.config.apps?.standardDirectories == false
            guard allowSearch else { return nil }
            return AppSearchClient(providers: {
                guard let externals, let supervisor else { return [] }
                return AppSearchClient.runningProviders(apps: externals.apps, supervisor: supervisor)
            })
        }
        let engines = Self.engines(apps: index, counts: { counts.counts }, loadouts: { [weak store] in
            store.map { ExperimentalLoadouts.offered(in: $0.config).map(\.name) } ?? []
        }, commands: commandsProvider, appSearch: appSearchFactory, files: SpotlightFileSearch())
        let scope: () -> DocumentScope = { [weak store] in store?.config.documentSearch ?? DocumentScope() }
        let base = Env.configURL(in: environment)?.deletingLastPathComponent()
            ?? URL.applicationSupportDirectory.appendingPathComponent("MacHUD")
        let semantic = SemanticSearch(root: base.appendingPathComponent("SemanticSearch"))
        self.semantic = semantic
        for source in [engines.bar, engines.verb] {
            source.semantic = semantic
            source.documentScope = scope
            source.content = DocumentSearch(scope: scope)
        }
        let engine = engines.bar

        performer.loadout = { [weak store, weak menu] name, run in
            guard let loadout = store?.loadout(named: name) else { return }
            switch run {
            case .apply: menu?.apply(loadout, clear: false)
            case .clearAndApply: menu?.apply(loadout, clear: true)
            case .preview: menu?.preview(loadout)
            }
        }
        performer.sendAppRequest = { [weak supervisor] appID, request, done in
            guard let supervisor else { done(["ok": false, "error": "supervisor gone"]); return }
            supervisor.send(appID, command: request.verb, args: request.args, yieldActivation: true) { result in
                switch result {
                case .success(let reply): done(reply)
                case .failure(let error): done(["ok": false, "error": "\(error)"])
                }
            }
        }
        let model = SearchModel(engine: engine)
        model.perform = { [performer] in performer.perform($0) }
        model.recordLaunch = { counts.record($0) }
        bar = SearchBar(model: model)
        semantic.openSearch = { [weak bar] in bar?.show(query: "meaning: ") }
        semantic.invalidated = { [weak bar] in
            guard let bar, bar.isVisible, bar.model.request.mode == .meaning else { return }
            bar.model.scopeChanged()
        }
        control = SearchControl(engine: engines.verb, bar: bar)
        control.saveScope = { [weak store] scope in
            guard let store else { return "Settings unavailable" }
            guard store.loadError == nil else { return "Resolve the configuration error before saving" }
            var config = store.config
            config.documentSearch = scope
            store.save(config)
            return store.loadError
        }
        let sift = "xyz.machud.sift"
        let supports: (String) -> Bool = { [weak externals] verb in
            externals?.apps.first { $0.id == sift }?.manifest.panel(id: "browser")?.verbs.contains(verb) == true
        }
        model.canExpand = { [weak model] in
            guard let request = model?.request else { return false }
            return supports(request.snapshot(active: scope().active) ? "findResults" : "find")
        }
        bar.expand = { [weak bar, weak performer] query, path, done in
            let request = SearchRequest(query)
            let useSnapshot = request.snapshot(active: scope().active)
            let action = useSnapshot ? "findResults" : "find"
            guard supports(action), let send = performer?.sendAppRequest else {
                done("Install or update Sift to expand this search")
                return
            }
            let semanticGeneration = semantic.generation
            let original = request.mode == .meaning ? semantic.scope : scope()
            let currentScope = { request.mode == .meaning ? semantic.scope : scope() }
            let session = bar?.session
            @MainActor func handoff(_ rows: [SearchResult]) {
                guard let bar, bar.session == session, bar.query == query, currentScope() == original,
                      request.mode != .meaning || (semantic.generation == semanticGeneration && semantic.availability == "ready") else {
                    done("Search changed")
                    return
                }
                var args = ["name": action, "q": request.text]
                args["selected"] = path
                if useSnapshot {
                    let limit = FileSearchSnapshot.limit
                    let snapshot = FileSearchSnapshot(paths: rows.prefix(limit).map(\.id), truncated: rows.count > limit)
                    guard let encoded = try? snapshot.encoded() else { done("Cannot send these results to Sift"); return }
                    args["snapshot"] = encoded
                }
                bar.hide()
                let hidden = bar.session
                send(sift, HUDCommand.Request(verb: "action", args: args)) { [weak bar] reply in
                    let error = AppSearchClient.problem(in: reply)
                    if error != nil, let bar, !bar.isVisible, bar.session == hidden {
                        bar.show(query: query, restoring: path)
                    }
                    done(error)
                }
            }
            guard useSnapshot else { handoff([]); return }
            engines.verb.collect(query, timeout: 2, expanded: true) { rows in
                guard currentScope() == original, bar?.session == session, bar?.query == query else {
                    done("Search changed")
                    return
                }
                if request.mode == .meaning && (rows.isEmpty || semantic.availability != "ready") {
                    done("No semantic results to send. Check Settings → Search.")
                    return
                }
                let documents = rows.prefix(FileSearchSnapshot.limit)
                    .filter { $0.matchedBy == ["content"] || $0.isSemantic }.map { ($0.id, $0.documentVersion) }
                Task { @MainActor in
                    let valid = await Task.detached(priority: .userInitiated) {
                        documents.allSatisfy { path, version in
                            original.allows(path) && version == DocumentVersion.at(path)
                        }
                    }.value
                    guard valid else { done("A document is no longer available"); return }
                    handoff(rows)
                }
            }
        }
        self.counts = counts
        self.index = index
        alfred = Self.alfredDatabase(environment: environment)
        index.refresh()
        seedFromAlfred()
    }

    func registerControl(_ server: HUDSocketServer) {
        control.registerControl(server)
    }

    /// The search bar's own hotkey (`hotkeys.search`): opens the bar, or closes it when open.
    /// Re-registers only when the keys changed, so calling it on every config change is cheap.
    func registerHotkey(_ hotkey: HotKey?) {
        let effective = hotkey.flatMap { $0.isNone ? nil : $0 }
        if let registered, registered.keys == effective { return }
        if let id = registered?.id { HotKeyCenter.shared.unregister(id) }
        let id = effective.flatMap { HotKeyCenter.shared.register($0, onPress: { [weak self] in
            MainActor.assumeIsolated {
                guard let bar = self?.bar else { return }
                if bar.isVisible { bar.hide() } else { bar.show() }
            }
        }) }
        registered = (effective, id)
    }

    private var registered: (keys: HotKey?, id: UInt32?)?

    /// The bar's engine and the `search` verb's: the same sources, each with its own app-search
    /// client so a `search query` verb request never cancels or replaces the bar's in-flight query.
    static func engines(apps: AppSource, counts: @escaping () -> [String: Int], loadouts: @escaping () -> [String],
                        commands: @escaping () -> [CommandEntry] = { [] },
                        appSearch: () -> AppSearchSource?,
                        files: FileSearching?) -> (bar: SearchEngine, verb: SearchEngine) {
        (SearchEngine(apps: apps, counts: counts, loadouts: loadouts, commands: commands, appSearch: appSearch(), files: files),
         SearchEngine(apps: apps, counts: counts, loadouts: loadouts, commands: commands, appSearch: appSearch(), files: files))
    }

    /// The Alfred history to seed from: `MACHUD_ALFRED_DB`, else Alfred's own; none for an
    /// isolated instance.
    nonisolated static func alfredDatabase(environment: [String: String]) -> URL? {
        if let path = Env.value("ALFRED_DB", in: environment), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return Env.isIsolated(in: environment) ? nil : AlfredHistory.defaultURL
    }

    /// Alfred's launch counts, read once off the main thread, if they have not been yet.
    private func seedFromAlfred() {
        guard !counts.alfredSeeded, let url = alfred else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let history = AlfredHistory.launchCounts(at: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.counts.seed(fromAlfred: history) else { return }
                    NSLog("MacHUD: search bar launch counts seeded from Alfred's history (%d apps)", history?.count ?? 0)
                }
            }
        }
    }
}
