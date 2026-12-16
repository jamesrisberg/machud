import AppKit
import XCTest
import HUDKit
@testable import MacHUDCore

/// Tests generic contract 0.6 app-provided search results (`search` verb): querying only running
/// apps declaring `search`, short per-app timeouts, progressive merging, `score` (0–1) ranking vs
/// app-order preservation, `image` thumbnail metadata, and opening via `HUDSearchResult.request()`
/// with `yieldActivation`.
@MainActor
final class AppSearchTests: XCTestCase {
    private var dir: URL!
    private var servers: [HUDSocketServer] = []
    private var retained: [AnyObject] = []

    override func setUp() {
        dir = FakeBundles.tempDir("appsearch")
        servers = []
        retained = []
    }

    override func tearDown() {
        for s in servers { s.stop() }
        retained = []
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeProvider(id: String, name: String, socketPath: String,
                              searchTitle: String? = nil) -> AppSearchProvider {
        AppSearchProvider(appID: id, appName: name, bundlePath: "/Applications/\(name).app",
                          socketPath: socketPath, searchTitle: searchTitle ?? name)
    }

    private func startSearchServer(socketName: String,
                                   handler: @escaping (HUDSearchQuery, @escaping ([HUDSearchResult]) -> Void) -> Void) -> String {
        let path = dir.appendingPathComponent("\(socketName).sock").path
        let panel = HUDManifest.Panel(id: "main", title: socketName, verbs: ["show", "hide", "toggle", "open", "paste-image"])
        let manifest = HUDManifest(id: "xyz.machud.\(socketName)", name: socketName, socket: path,
                                   panels: [panel], search: HUDSearchSpec(title: socketName))
        final class Host: HUDPanelHost {
            let panelDescriptors: [HUDManifest.Panel]
            var panelStates: [HUDPanelState]
            init(_ p: HUDManifest.Panel) {
                panelDescriptors = [p]
                panelStates = [HUDPanelState(id: p.id, visible: false)]
            }
            func showPanel(_ id: String) {}
            func hidePanel(_ id: String) {}
        }
        let server = HUDSocketServer(path: path, label: "machud.test.\(socketName)")
        let host = Host(panel)
        let router = HUDControlRouter(host: host, server: server, manifest: manifest)
        router.searchHandler = handler
        router.install()
        XCTAssertTrue(server.start())
        servers.append(server)
        retained.append(host)
        retained.append(router)
        return path
    }

    func testQueriesRunningAppsAndParsesResultsWithImageAndScore() throws {
        let stashPath = startSearchServer(socketName: "stash") { query, reply in
            XCTAssertEqual(query.text, "diag")
            reply([
                HUDSearchResult(id: "img-12", title: "diagram.png", subtitle: "Quick Draw", kind: "image",
                                image: "/tmp/diagram.png", action: "paste-image", args: ["id": "12"], score: 0.92)
            ])
        }
        let scratchPath = startSearchServer(socketName: "scratch") { _, reply in
            reply([
                HUDSearchResult(id: "pad-3", title: "Diagrams", subtitle: "notes", kind: "pad",
                                symbol: "note.text", action: "open", args: ["id": "3"], score: 0.75)
            ])
        }

        let providers = [
            makeProvider(id: "xyz.machud.stash", name: "Stash", socketPath: stashPath),
            makeProvider(id: "xyz.machud.scratch", name: "Scratch", socketPath: scratchPath),
        ]
        let client = AppSearchClient(providers: { providers })
        var received: [String: [AppSearchHit]] = [:]
        client.search(query: "diag", limit: 8) { appID, hits in
            received[appID] = hits
        }
        XCTAssertTrue(spin(until: { received.count == 2 }, timeout: 3))

        let stashHit = try XCTUnwrap(received["xyz.machud.stash"]?.first)
        XCTAssertEqual(stashHit.result.id, "img-12")
        XCTAssertEqual(stashHit.result.image, "/tmp/diagram.png")
        XCTAssertEqual(stashHit.result.score, 0.92)

        let scratchHit = try XCTUnwrap(received["xyz.machud.scratch"]?.first)
        XCTAssertEqual(scratchHit.result.id, "pad-3")
        XCTAssertEqual(scratchHit.result.symbol, "note.text")
    }

    func testFiltersProvidersToOnlyRunningAppsDeclaringSearch() {
        let workspace = FakeWorkspace()
        let connector = FakeConnector()
        let clock = ManualClock()
        let supervisor = AppSupervisor(workspace: workspace, connector: connector, schedule: clock.schedule)

        let panel = HUDManifest.Panel(id: "main", title: "Main", verbs: ["show", "hide"])
        let runningWithSearch = ExternalApp(
            manifest: HUDManifest(id: "xyz.machud.stash", name: "Stash", socket: "stash",
                                  panels: [panel], search: HUDSearchSpec(title: "Snippets")),
            bundleURL: dir.appendingPathComponent("Stash.app"))
        let stoppedWithSearch = ExternalApp(
            manifest: HUDManifest(id: "xyz.machud.scratch", name: "Scratch", socket: "scratch",
                                  panels: [panel], search: HUDSearchSpec(title: "Pads")),
            bundleURL: dir.appendingPathComponent("Scratch.app"))
        let runningWithoutSearch = ExternalApp(
            manifest: HUDManifest(id: "xyz.machud.sift", name: "Sift", socket: "sift", panels: [panel]),
            bundleURL: dir.appendingPathComponent("Sift.app"))

        for app in [runningWithSearch, stoppedWithSearch, runningWithoutSearch] {
            workspace.installed.insert(app.id)
        }
        workspace.running[runningWithSearch.id] = [101]
        workspace.running[runningWithoutSearch.id] = [102]
        connector.reachable.insert(runningWithSearch.socketPath)
        connector.reachable.insert(runningWithoutSearch.socketPath)
        supervisor.update(apps: [runningWithSearch, stoppedWithSearch, runningWithoutSearch], autoLaunch: [])

        let providers = AppSearchClient.runningProviders(apps: [runningWithSearch, stoppedWithSearch, runningWithoutSearch],
                                                         supervisor: supervisor)
        XCTAssertEqual(providers.map(\.appID), ["xyz.machud.stash"],
                       "only running apps declaring `search` are queried; stopped apps are never launched")
        XCTAssertTrue(workspace.launches.isEmpty)
    }

    func testRankingUsesScoreAcrossAppsAndPreservesOrderWhenScoreIsAbsent() {
        let appA = makeProvider(id: "xyz.machud.a", name: "AppA", socketPath: "/tmp/a.sock")
        let appB = makeProvider(id: "xyz.machud.b", name: "AppB", socketPath: "/tmp/b.sock")

        // Scored rows rank across apps by score descending.
        let scoredHits = [
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "a1", title: "Low A", action: "open", score: 0.4), order: 0),
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "a2", title: "High A", action: "open", score: 0.9), order: 1),
            AppSearchHit(provider: appB, result: HUDSearchResult(id: "b1", title: "Mid B", action: "open", score: 0.7), order: 0),
        ]
        let mergedScored = SearchRanking.merge(SearchRanking.appResults(scoredHits), files: [])
        XCTAssertEqual(mergedScored.map(\.title), ["High A", "Mid B", "Low A"])

        // Unscored rows strictly preserve app order (never re-sorted alphabetically).
        let unscoredHits = [
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "u1", title: "Zebra", action: "open"), order: 0),
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "u2", title: "Apple", action: "open"), order: 1),
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "u3", title: "Mango", action: "open"), order: 2),
        ]
        let mergedUnscored = SearchRanking.merge(SearchRanking.appResults(unscoredHits), files: [])
        XCTAssertEqual(mergedUnscored.map(\.title), ["Zebra", "Apple", "Mango"])
    }

    func testProgressiveMergingDropsSlowAppWithoutBlockingFastApp() {
        @MainActor
        final class ControlledConnector: SocketConnector {
            var pending: [String: (Result<[String: Any], Error>) -> Void] = [:]
            func subscribe(path: String, onEvent: @escaping ([String: Any]) -> Void, onClose: @escaping () -> Void,
                           completion: @escaping (Result<SocketSubscription, Error>) -> Void) {}
            func request(path: String, command: String, args: [String: String],
                         completion: @escaping (Result<[String: Any], Error>) -> Void) {
                pending[path] = completion
            }
        }

        let connector = ControlledConnector()
        let fast = makeProvider(id: "xyz.machud.fast", name: "Fast", socketPath: "/tmp/fast.sock")
        let slow = makeProvider(id: "xyz.machud.slow", name: "Slow", socketPath: "/tmp/slow.sock")
        let client = AppSearchClient(providers: { [fast, slow] }, connector: connector)
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] },
                                  commands: { [] }, appSearch: client, files: nil)
        let model = SearchModel(engine: engine)
        model.schedule = { _, _ in }

        model.setQuery("gro")
        XCTAssertEqual(model.results, [])

        // Fast app answers right away; slow app is still pending.
        connector.pending["/tmp/fast.sock"]?(.success([
            "ok": true,
            "results": [["id": "p1", "title": "Groceries", "action": "open", "score": 0.85]]
        ]))
        XCTAssertEqual(model.results.map(\.title), ["Groceries"], "fast app merges immediately without waiting for slow app")

        // Slow app answers later and merges in too.
        connector.pending["/tmp/slow.sock"]?(.success([
            "ok": true,
            "results": [["id": "s1", "title": "Groove", "action": "open", "score": 0.95]]
        ]))
        XCTAssertEqual(model.results.map(\.title), ["Groove", "Groceries"])
    }

    func testOnlyLatestQueryWaitsBehindInFlightPerApp() {
        @MainActor
        final class HoldingConnector: SocketConnector {
            var requests: [(path: String, q: String, done: (Result<[String: Any], Error>) -> Void)] = []
            func subscribe(path: String, onEvent: @escaping ([String: Any]) -> Void, onClose: @escaping () -> Void,
                           completion: @escaping (Result<SocketSubscription, Error>) -> Void) {}
            func request(path: String, command: String, args: [String: String],
                         completion: @escaping (Result<[String: Any], Error>) -> Void) {
                requests.append((path, args["q"] ?? "", completion))
            }
        }

        let connector = HoldingConnector()
        let p = makeProvider(id: "xyz.machud.stash", name: "Stash", socketPath: "/tmp/s.sock")
        let client = AppSearchClient(providers: { [p] }, connector: connector)
        var answers: [String: [AppSearchHit]] = [:]
        for q in ["a", "ab", "abc"] {
            client.search(query: q, limit: 5) { _, hits in answers[q] = hits }
        }
        XCTAssertEqual(connector.requests.map(\.q), ["a"])
        XCTAssertEqual(answers["ab"], [], "superseded queued query answered empty without sending")

        connector.requests[0].done(.failure(HUDSocketError.timeout))
        XCTAssertEqual(connector.requests.map(\.q), ["a", "abc"])
        connector.requests[1].done(.success([
            "ok": true, "results": [["id": "1", "title": "abc", "action": "open"]]
        ]))
        XCTAssertEqual(answers["abc"]?.map(\.result.id), ["1"])
    }

    func testOpeningAppResultRunsHUDSearchResultRequestWithYieldActivation() throws {
        let workspace = FakeWorkspace()
        let connector = FakeConnector()
        let clock = ManualClock()
        let supervisor = AppSupervisor(workspace: workspace, connector: connector, schedule: clock.schedule)
        var yields: [String] = []
        supervisor.yieldActivation = { yields.append($0) }

        let panel = HUDManifest.Panel(id: "main", title: "Stash", verbs: ["show", "hide", "paste-image"])
        let app = ExternalApp(manifest: HUDManifest(id: "xyz.machud.stash", name: "Stash", socket: "stash", panels: [panel]),
                              bundleURL: dir.appendingPathComponent("Stash.app"))
        workspace.installed.insert(app.id)
        workspace.running[app.id] = [555]
        connector.reachable.insert(app.socketPath)
        supervisor.update(apps: [app], autoLaunch: [])

        let performer = SearchPerformer()
        performer.sendAppRequest = { [weak supervisor] appID, request, done in
            supervisor?.send(appID, command: request.verb, args: request.args, yieldActivation: true) { result in
                if case .success(let reply) = result { done(reply) }
            }
        }

        let row = HUDSearchResult(id: "img-1", title: "diagram.png", image: "/tmp/d.png",
                                  action: "paste-image", args: ["id": "1"])
        performer.perform(.runAppResult(appID: app.id, result: row))

        XCTAssertEqual(yields, [app.id])
        let actionReq = try XCTUnwrap(connector.requests.first { $0.command == "action" })
        XCTAssertEqual(actionReq.args["name"], "paste-image")
        XCTAssertEqual(actionReq.args["id"], "1")
    }

    func testImageThumbnailLoadsAndCachesForAppSearchRow() throws {
        let pngURL = dir.appendingPathComponent("thumb.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: pngURL)

        let row = SearchResult(kind: .appResult, id: "xyz.machud.stash/img-1", title: "thumb.png",
                               subtitle: "Quick Draw", score: 900, kindLabel: "Image", imagePath: pngURL.path)
        let resolved = SearchIcons.resolve(for: row)
        XCTAssertTrue(resolved.isThumbnail)
        XCTAssertFalse(resolved.isTemplate)
        XCTAssertEqual(resolved.image.size.width, 16)
    }

    func testStaleAppResultsClearedOnStopAndWhenProviderQuits() {
        @MainActor
        final class ControlledConnector: SocketConnector {
            var pending: [String: (Result<[String: Any], Error>) -> Void] = [:]
            func subscribe(path: String, onEvent: @escaping ([String: Any]) -> Void, onClose: @escaping () -> Void,
                           completion: @escaping (Result<SocketSubscription, Error>) -> Void) {}
            func request(path: String, command: String, args: [String: String],
                         completion: @escaping (Result<[String: Any], Error>) -> Void) {
                pending[path] = completion
            }
        }

        let connector = ControlledConnector()
        let appA = makeProvider(id: "xyz.machud.a", name: "AppA", socketPath: "/tmp/a.sock")
        let appB = makeProvider(id: "xyz.machud.b", name: "AppB", socketPath: "/tmp/b.sock")
        var currentProviders = [appA, appB]
        let client = AppSearchClient(providers: { currentProviders }, connector: connector)
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] },
                                  commands: { [] }, appSearch: client, files: nil)
        let model = SearchModel(engine: engine)
        model.schedule = { _, _ in }

        model.setQuery("gro")
        connector.pending["/tmp/a.sock"]?(.success([
            "ok": true, "results": [["id": "a1", "title": "Groceries", "action": "open", "score": 0.9]]
        ]))
        connector.pending["/tmp/b.sock"]?(.success([
            "ok": true, "results": [["id": "b1", "title": "Groove", "action": "open", "score": 0.8]]
        ]))
        XCTAssertEqual(model.results.map(\.title), ["Groceries", "Groove"])

        // App B quits -> next keystroke prunes App B's cached results immediately.
        currentProviders = [appA]
        connector.pending.removeAll()
        model.setQuery("gro")
        XCTAssertEqual(model.results.map(\.title), ["Groceries"],
                       "quit provider's stale rows must be pruned immediately")

        // Bar closes (`stop()`) and reopens (`setQuery`) -> cached results from previous session are cleared.
        model.stop()
        model.setQuery("gro")
        XCTAssertEqual(model.results, [], "stop() must clear cached app results before the next session")
    }

    func testMergeTieOrderingPreservesInputOrderAcrossInterleavedAppResults() {
        let appA = makeProvider(id: "xyz.machud.a", name: "AppA", socketPath: "/tmp/a.sock")
        let appB = makeProvider(id: "xyz.machud.b", name: "AppB", socketPath: "/tmp/b.sock")
        // Out-of-order sourceOrder from App A bracketing App B at equal score must still obey
        // strict weak ordering (using input offset order).
        let rows = SearchRanking.appResults([
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "a2", title: "Second A", action: "open", score: 0.5), order: 2),
            AppSearchHit(provider: appB, result: HUDSearchResult(id: "b1", title: "First B", action: "open", score: 0.5), order: 1),
            AppSearchHit(provider: appA, result: HUDSearchResult(id: "a0", title: "First A", action: "open", score: 0.5), order: 0),
        ])
        let merged = SearchRanking.merge(rows, files: [])
        XCTAssertEqual(merged.map(\.title), ["Second A", "First B", "First A"])
    }
}
