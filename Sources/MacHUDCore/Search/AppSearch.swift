import Foundation
import HUDKit

/// One running sibling app that declares `search` in its `machud.json`.
struct AppSearchProvider: Equatable {
    var appID: String
    var appName: String
    var bundlePath: String
    var socketPath: String
    var searchTitle: String
}

/// One row returned by a running sibling app's `search` verb, tagged with its provider and
/// arrival order within that app's reply.
struct AppSearchHit: Equatable {
    var provider: AppSearchProvider
    var result: HUDSearchResult
    /// 0-based position in the app's reply (preserves app order when `score` is absent).
    var order: Int
}

/// Queries running apps that declare `search` and delivers each app's rows as they arrive.
@MainActor
protocol AppSearchSource: AnyObject {
    /// Currently eligible provider app IDs (for bounded collection in `search query`).
    var providerIDs: [String] { get }
    /// Sends `search` to every eligible running app in parallel; calls `onAppResults(appID, hits)`
    /// once per app as it replies (or with `[]` on error/timeout).
    func search(query: String, limit: Int, onAppResults: @escaping (String, [AppSearchHit]) -> Void)
}

/// Generic contract 0.6 app-search client (`search` verb: `q=`, `limit=`).
///
/// Queries ONLY already-running apps whose manifest declares `search`, never launching an app,
/// with a short per-app socket timeout. Keeps at most one request in flight per app so a slow
/// app never builds up a backlog of superseded queries while the user types.
@MainActor
final class AppSearchClient: AppSearchSource {
    /// Short per-app socket budget so a slow sibling never stalls search results.
    nonisolated static let defaultTimeout: TimeInterval = 0.4

    private let providers: () -> [AppSearchProvider]
    private let connector: SocketConnector

    private final class AppSlot {
        var inFlight = false
        var queued: (provider: AppSearchProvider, query: String, limit: Int,
                     completion: ([AppSearchHit]) -> Void)?
    }
    private var slots: [String: AppSlot] = [:]

    init(providers: @escaping () -> [AppSearchProvider],
         timeout: TimeInterval = AppSearchClient.defaultTimeout,
         connector: SocketConnector? = nil) {
        self.providers = providers
        if let connector {
            self.connector = connector
        } else {
            let c = HUDSocketConnector()
            c.timeout = timeout
            self.connector = c
        }
    }

    var providerIDs: [String] {
        providers().map(\.appID)
    }

    func search(query: String, limit: Int, onAppResults: @escaping (String, [AppSearchHit]) -> Void) {
        let current = providers()
        for provider in current {
            let appID = provider.appID
            request(provider: provider, query: query, limit: limit) { hits in
                onAppResults(appID, hits)
            }
        }
    }

    private func request(provider: AppSearchProvider, query: String, limit: Int,
                         completion: @escaping ([AppSearchHit]) -> Void) {
        let slot = slots[provider.appID] ?? {
            let s = AppSlot()
            slots[provider.appID] = s
            return s
        }()
        guard !slot.inFlight else {
            slot.queued?.completion([])
            slot.queued = (provider, query, limit, completion)
            return
        }
        slot.inFlight = true
        let wireArgs = HUDSearchQuery(text: query, limit: limit).args
        connector.request(path: provider.socketPath, command: HUDControlRouter.searchVerb,
                          args: wireArgs) { [weak self, weak slot] result in
            if case .success(let reply) = result {
                completion(Self.parse(reply, provider: provider, limit: limit))
            } else {
                completion([])
            }
            guard let self, let slot else { return }
            slot.inFlight = false
            if let next = slot.queued {
                slot.queued = nil
                self.request(provider: next.provider, query: next.query, limit: next.limit,
                             completion: next.completion)
            }
        }
    }

    /// Running, subscribed apps whose manifest declares `search`. Never launches an app.
    static func runningProviders(apps: [ExternalApp], supervisor: AppSupervisor) -> [AppSearchProvider] {
        apps.compactMap { app in
            guard let spec = app.manifest.search else { return nil }
            guard !supervisor.livePIDs(app.id).isEmpty,
                  supervisor.record(app.id)?.isSubscribed == true else { return nil }
            return AppSearchProvider(
                appID: app.id,
                appName: app.name,
                bundlePath: app.bundleURL.path,
                socketPath: app.socketPath,
                searchTitle: spec.title?.isEmpty == false ? spec.title! : app.name)
        }
    }

    /// Parses a `search` reply, dropping malformed/problematic rows and duplicate ids.
    nonisolated static func parse(_ reply: [String: Any], provider: AppSearchProvider,
                                  limit: Int) -> [AppSearchHit] {
        guard reply["ok"] as? Bool != false,
              let rawList = reply["results"] as? [[String: Any]] else { return [] }
        var seen: Set<String> = []
        var hits: [AppSearchHit] = []
        for obj in rawList {
            guard hits.count < limit,
                  let row = try? HUDSearchResult.decode(obj),
                  row.problem == nil,
                  seen.insert(row.id).inserted else { continue }
            hits.append(AppSearchHit(provider: provider, result: row, order: hits.count))
        }
        return hits
    }

    /// User-facing error/hint from an app's reply when running a command or search result.
    nonisolated static func problem(in reply: [String: Any]) -> String? {
        if reply["ok"] as? Bool == false {
            return reply["error"] as? String ?? "Command failed"
        }
        if reply["pasted"] as? Bool == false {
            return reply["hint"] as? String ?? "Could not paste"
        }
        return nil
    }
}
