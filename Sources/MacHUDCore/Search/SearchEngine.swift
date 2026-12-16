import Foundation

/// The bar's sources behind one interface: apps, commands and loadouts answer at once, running
/// apps' `search` results join progressively as each answers, and Spotlight's files once typing
/// pauses.
@MainActor
final class SearchEngine {
    let apps: AppSource
    private let counts: () -> [String: Int]
    private let loadouts: () -> [String]
    private let commands: () -> [CommandEntry]
    let appSearch: AppSearchSource?
    let files: FileSearching?

    /// Rows requested per app from `search`.
    static let appSearchLimit = 8
    /// Files asked of Spotlight; the best `SearchRanking.maxFiles` by name are shown.
    static let fileLimit = 20
    /// One letter would match most of the disk.
    static let minFileQuery = 2

    init(apps: AppSource, counts: @escaping () -> [String: Int], loadouts: @escaping () -> [String],
         commands: @escaping () -> [CommandEntry] = { [] }, appSearch: AppSearchSource? = nil,
         files: FileSearching? = nil) {
        self.apps = apps
        self.counts = counts
        self.loadouts = loadouts
        self.commands = commands
        self.appSearch = appSearch
        self.files = files
    }

    static func isEmpty(_ query: String) -> Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Apps, commands and loadouts matching `query`, scored.
    func immediate(_ query: String) -> [SearchResult] {
        guard !Self.isEmpty(query) else { return [] }
        return SearchRanking.apps(apps.apps, query: query, counts: counts())
            + SearchRanking.commands(commands(), query: query)
            + SearchRanking.loadouts(loadouts(), query: query)
    }

    /// Queries every running app declaring `search`; delivers each app's rows as it answers.
    func searchApps(_ query: String, onAppResults: @escaping (String, [AppSearchHit]) -> Void) {
        guard let appSearch, !Self.isEmpty(query) else { return }
        appSearch.search(query: query, limit: Self.appSearchLimit, onAppResults: onAppResults)
    }

    /// Spotlight's files for `query`; nil (and no call back) when the query is too short.
    func searchFiles(_ query: String, done: @escaping ([FileHit]) -> Void) -> SearchCancellable? {
        guard let files, query.trimmingCharacters(in: .whitespaces).count >= Self.minFileQuery else { return nil }
        return files.search(query, limit: Self.fileLimit, completion: done)
    }

    /// Every source's results for `query`, ranked as the bar shows them, once all have answered
    /// or `timeout` has passed (a source still out by then is left out). For `search query`.
    func collect(_ query: String, files includeFiles: Bool = true, timeout: TimeInterval,
                 done: @escaping ([SearchResult]) -> Void) {
        let ranked = immediate(query)
        let expectedApps = Self.isEmpty(query) ? [] : (appSearch?.providerIDs ?? [])
        var remainingApps = Set(expectedApps)
        var appHits: [String: [AppSearchHit]] = [:]
        var fileHits: [FileHit]?
        var fileTask: SearchCancellable?
        var finished = false
        var timer: Timer?

        func finish() {
            guard !finished else { return }
            finished = true
            timer?.invalidate()
            fileTask?.cancel()
            let orderedAppHits = expectedApps.flatMap { appHits[$0] ?? [] }
            done(SearchRanking.merge(ranked + SearchRanking.appResults(orderedAppHits),
                                     files: SearchRanking.files(fileHits ?? [], query: query)))
        }
        func check() {
            if remainingApps.isEmpty && (fileHits != nil || fileTask == nil) { finish() }
        }
        if includeFiles {
            fileTask = searchFiles(query) { hits in
                fileHits = hits
                fileTask = nil
                check()
            }
        }
        if !expectedApps.isEmpty {
            searchApps(query) { appID, hits in
                appHits[appID] = hits
                remainingApps.remove(appID)
                check()
            }
        }
        check()
        guard !finished else { return }
        timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { _ in
            MainActor.assumeIsolated { finish() }
        }
    }
}
