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
    var semantic: SemanticSearch?
    var content: FileSearching?
    var documentScope: () -> DocumentScope = { DocumentScope() }
    var contentEnabled: Bool {
        if let provider = content as? DocumentSearch { return provider.scope().active }
        return content != nil
    }

    /// Rows requested per app from `search`.
    static let appSearchLimit = 8
    /// Files asked of Spotlight; the best `SearchRanking.maxFiles` by name are shown.
    static let fileLimit = 20
    /// One letter would match most of the disk.
    static let minFileQuery = 2

    init(apps: AppSource, counts: @escaping () -> [String: Int], loadouts: @escaping () -> [String],
         commands: @escaping () -> [CommandEntry] = { [] }, appSearch: AppSearchSource? = nil,
         files: FileSearching? = nil, content: FileSearching? = nil) {
        self.apps = apps
        self.counts = counts
        self.loadouts = loadouts
        self.commands = commands
        self.appSearch = appSearch
        self.files = files
        self.content = content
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

    /// Independent requests for the control socket and Sift. Arm all pending flags
    /// before starting providers, which can report a failure synchronously.
    func collect(_ query: String, files includeFiles: Bool = true, timeout: TimeInterval,
                 expanded: Bool = false, status: ((String) -> Void)? = nil,
                 done: @escaping ([SearchResult]) -> Void) {
        let request = SearchRequest(query)
        let text = request.text
        if request.mode == .meaning {
            guard includeFiles, let semantic else { status?("disabled"); done([]); return }
            _ = semantic.search(text, limit: expanded ? 101 : SearchRanking.maxFiles, timeout: timeout) { rows, state in
                status?(state)
                done(rows)
            }
            return
        }
        let mixed = !expanded && request.mode == .mixed
        let ranked = mixed ? immediate(text) : []
        let expectedApps = mixed && !Self.isEmpty(text) ? (appSearch?.providerIDs ?? []) : []
        let scope = documentScope()
        var remainingApps = Set(expectedApps)
        var appHits: [String: [AppSearchHit]] = [:]
        var names: [FileHit] = []
        var documents: [FileHit] = []
        var needsNames = includeFiles && request.searchesNames && files != nil && text.count >= Self.minFileQuery
        var needsContent = includeFiles && request.searchesContent && contentEnabled
        let asked = needsContent
        let limit = expanded ? 101 : Self.fileLimit
        var documentTask: SearchCancellable?
        var tasks: [SearchCancellable] = []
        var finished = false
        var timer: Timer?

        func finish() {
            guard !finished else { return }
            finished = true
            timer?.invalidate()
            let outcome = documentTask?.outcome ?? "complete"
            documentTask = nil
            tasks.forEach { $0.cancel() }
            tasks.removeAll()
            let ordered = expectedApps.flatMap { appHits[$0] ?? [] }
            let current = scope == documentScope()
            let fileRows = SearchRanking.files(names, query: text, content: current ? documents : [])
            status?(!asked ? "skipped" : !current ? "changed" : needsContent ? "timeout" : outcome)
            done(expanded ? fileRows : SearchRanking.merge(ranked + SearchRanking.appResults(ordered), files: fileRows))
        }
        func check() {
            if remainingApps.isEmpty && !needsNames && !needsContent { finish() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { _ in
            MainActor.assumeIsolated { finish() }
        }
        if needsNames, let files {
            let task = files.search(text, limit: limit) { hits in
                names = hits
                needsNames = false
                check()
            }
            if !finished { tasks.append(task) }
        }
        if needsContent, let content {
            let task = content.search(text, limit: limit) { hits in
                documents = hits
                needsContent = false
                check()
            }
            if !finished {
                documentTask = task
                tasks.append(task)
            }
        }
        if !expectedApps.isEmpty {
            searchApps(text) { appID, hits in
                appHits[appID] = hits
                remainingApps.remove(appID)
                check()
            }
        }
        check()
    }
}
