import Foundation

/// Consent, model installation and the derived index are independent. Nothing here
/// starts on launch or on a normal launcher query.
@MainActor
final class SemanticSearch: ObservableObject {
    struct Settings: Codable {
        var scope = DocumentScope()
        var updated: Date?
        var indexed = 0
        var files = 0
        var paused = false
        var purgePending = false
        var uninstallPending: Bool?
    }

    #if arch(arm64)
    static let supported = true
    #else
    static let supported = false
    #endif

    let store: SemanticStorage
    @Published private(set) var settings = Settings()
    @Published private(set) var installed = false
    @Published private(set) var work: String?
    @Published private(set) var progress: Double?
    @Published private(set) var error: String?
    @Published private(set) var indexBytes: Int64 = 0
    var openSearch: () -> Void = {}
    var invalidated: () -> Void = {}
    var scope: DocumentScope { settings.scope }
    private var worker: SemanticWorker?
    private var installation: Task<Void, Never>?
    private(set) var generation = 0
    private var nextID = 0
    private var pending: [Int: Request] = [:]
    private var indexFinished = false
    private var onStopped: (() -> Void)?
    private(set) var encoderReady = false
    private(set) var loadFailed = false
    var canCancelDownload: Bool { installation != nil }
    var canPause: Bool { worker?.role == .index && worker?.stopping == false }

    init(root: URL) {
        store = SemanticStorage(root: root.standardizedFileURL)
        guard FileManager.default.fileExists(atPath: store.root.path) else { return }
        do {
            try store.validate()
            installed = store.installed
            refreshSize()
            settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: store.config))
        } catch {
            loadFailed = true
            self.error = "Cannot read semantic settings. Check storage or remove the model and index to reset."
            return
        }
        do {
            try store.detachImage()
            try store.remove(store.staging)
        } catch { self.error = error.localizedDescription }
        if settings.purgePending {
            do { try finishPurge() }
            catch { self.error = "Removal was interrupted. Check permissions and retry." }
        }
    }

    private func save(_ value: Settings) throws {
        guard !loadFailed else { throw SemanticError("Semantic settings could not be loaded.") }
        try store.validate(create: true)
        try JSONEncoder().encode(value).write(to: store.config, options: .atomic)
        settings = value
    }

    private func refreshSize() {
        indexBytes = ["index.sqlite", "index.sqlite-shm", "index.sqlite-wal"].reduce(0) {
            $0 + (DocumentVersion.at(store.index.appendingPathComponent($1).path)?.size ?? 0)
        }
    }

    var availability: String {
        if !Self.supported { return "unsupported" }
        if !scope.enabled || loadFailed { return "disabled" }
        if work != nil { return "busy" }
        if !installed { return "download" }
        if scope.roots.isEmpty { return "folders" }
        if settings.paused { return "paused" }
        if settings.updated == nil || settings.purgePending || !FileManager.default.fileExists(atPath: store.index.appendingPathComponent("index.sqlite").path) { return "unindexed" }
        return "ready"
    }

    static func hint(_ state: String) -> String {
        switch state {
        case "unsupported": return "Semantic search requires Apple silicon."
        case "disabled": return "Turn on Semantic Search in Settings → Search → Experimental."
        case "download": return "Download the semantic model in Settings → Search."
        case "folders": return "Choose semantic search folders in Settings → Search."
        case "paused": return "Resume semantic indexing in Settings → Search."
        case "unindexed": return "Build the semantic index in Settings → Search."
        case "busy": return "Semantic search is busy. Check progress in Settings → Search."
        case "warming": return "Starting the local search model…"
        case "empty": return "No matches. Try another description or refresh the index in Settings → Search."
        case "timeout": return "Semantic search timed out. Try again."
        case "changed": return "Search settings changed."
        default: return "Semantic search unavailable. Check Settings → Search."
        }
    }

    var json: [String: Any] {
        var result: [String: Any] = ["supported": Self.supported, "enabled": scope.enabled, "roots": scope.roots,
            "installed": installed, "status": availability, "files": settings.files, "indexed": settings.indexed,
            "indexBytes": indexBytes, "downloadBytes": SemanticAssets.total, "paused": settings.paused,
            "running": worker != nil, "warm": encoderReady, "removalPending": settings.purgePending]
        result["updated"] = settings.updated?.timeIntervalSince1970
        result["work"] = work
        result["progress"] = progress
        result["error"] = error
        return result
    }

    /// The same transitions serve Settings and the local control socket.
    @discardableResult
    func perform(_ action: String, path: String? = nil, confirmed: Bool = false) -> String? {
        do {
            guard Self.supported else { throw SemanticError(Self.hint("unsupported")) }
            if action == "cancel", let installation {
                installation.cancel()
                work = "Cancelling download…"
                return nil
            }
            guard work == nil || action == "disable" || (canPause && (action == "pause" || action == "remove")) else {
                throw SemanticError("Wait for the current operation or cancel it first.")
            }
            if loadFailed {
                guard action == "uninstall", confirmed else { throw SemanticError("Remove the model and index to reset unreadable settings.") }
                try store.validate()
                loadFailed = false
            }
            error = nil
            var next = settings
            switch action {
            case "enable", "disable":
                next.scope.enabled = action == "enable"
                if next.scope.enabled {
                    try save(next)
                    invalidated()
                } else {
                    if canPause { next.paused = true }
                    installation?.cancel()
                    try revoke(next)
                }
            case "add":
                guard let path, path.hasPrefix("/") else { throw SemanticError("Choose an absolute folder path.") }
                let folder = URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath().path
                guard folder != store.root.path, !folder.hasPrefix(store.root.path + "/") else {
                    throw SemanticError("Choose a folder outside MacHUD’s semantic storage.")
                }
                guard !scope.roots.contains(where: { folder.hasPrefix($0 + "/") || $0.hasPrefix(folder + "/") }) else {
                    throw SemanticError("Choose separate folders. This selection overlaps an existing folder.")
                }
                let enabled = next.scope.enabled
                try next.scope.add(URL(filePath: path))
                next.scope.enabled = enabled
                guard next.scope.roots != scope.roots else { return nil }
                next.updated = nil
                try save(next)
                stop()
            case "remove", "purge", "uninstall":
                if action == "remove" {
                    guard let path, scope.roots.contains(path) else { throw SemanticError("Unknown folder.") }
                    next.scope.roots.removeAll { $0 == path }
                } else if !confirmed { throw SemanticError("Confirm removal with confirm=1.") }
                if action == "uninstall" {
                    next.scope.enabled = false
                    next.uninstallPending = true
                }
                next.purgePending = true
                next.updated = nil
                next.paused = false
                next.indexed = 0
                next.files = 0
                try revoke(next)
            case "download":
                if settings.purgePending {
                    try finishPurge()
                    next = settings
                }
                guard scope.enabled else { throw SemanticError(Self.hint("disabled")) }
                guard !installed else { throw SemanticError("Remove the installed model before downloading it again.") }
                try save(next)
                startDownload()
            case "refresh", "resume", "rebuild":
                guard scope.enabled && installed && !scope.roots.isEmpty else { throw SemanticError(Self.hint(availability)) }
                guard action != "rebuild" || confirmed else { throw SemanticError("Confirm rebuilding with confirm=1.") }
                guard scope.roots.allSatisfy({ DocumentScope.eligibleRoot(URL(filePath: $0)) }) else {
                    throw SemanticError("A folder is missing or unreadable. Reconnect it or remove it.")
                }
                next.updated = nil
                next.paused = true
                try save(next)
                stop { [weak self] in self?.startIndex(rebuild: action == "rebuild") }
            case "pause":
                guard worker?.role == .index else { throw SemanticError("No indexing in progress.") }
                next.paused = true
                try save(next)
                stop()
            default: throw SemanticError("Unknown semantic search operation.")
            }
            return error
        } catch {
            self.error = error.localizedDescription
            return error.localizedDescription
        }
    }

    /// Revoke before any fallible I/O. Keep the deletion intent until both the worker
    /// and the last derived file are gone, even across a quit or a second disable.
    private func revoke(_ next: Settings) throws {
        settings = next
        do { try save(next) }
        catch {
            settings.scope.enabled = false
            stop()
            throw SemanticError("Search stopped, but this change could not be saved. Check storage and retry before quitting.")
        }
        stop { [weak self] in
            guard let self, self.settings.purgePending else { return }
            do { try self.finishPurge() }
            catch { self.error = "Removal failed. Check permissions and retry." }
        }
    }

    private func finishPurge() throws {
        try store.remove(store.index)
        if settings.uninstallPending == true {
            try store.detachImage()
            try store.remove(store.staging)
            try store.remove(store.assets)
            installed = false
        }
        var next = settings
        next.uninstallPending = nil
        next.purgePending = false
        try save(next)
        refreshSize()
        error = nil
    }

    private func startDownload() {
        work = "Downloading and verifying…"
        progress = 0
        error = nil
        installation = Task { [weak self, store] in
            guard let self else { return }
            defer {
                self.installed = store.installed
                self.installation = nil
                self.work = nil
                self.progress = nil
            }
            do {
                try await SemanticAssets.download(store) { [weak self] fraction in
                    Task { @MainActor in
                        if self?.installation != nil { self?.progress = min(1, fraction) }
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func startIndex(rebuild: Bool) {
        do {
            if rebuild || settings.purgePending { try finishPurge() }
            try store.validate()
            try FileManager.default.createDirectory(at: store.index, withIntermediateDirectories: true)
            error = nil
            work = "Scanning selected folders…"
            indexFinished = false
            try launch(.index)
        } catch {
            work = nil
            self.error = error.localizedDescription
        }
    }

    private func launch(_ role: SemanticWorker.Role) throws {
        let process = SemanticWorker(role: role)
        process.event = { [weak self] event in self?.receive(event) }
        process.exited = { [weak self] success in self?.didExit(success) }
        try process.start(store, roots: scope.roots)
        worker = process
    }

    private func receive(_ event: [String: Any]) {
        if worker?.role == .search {
            receiveSearch(event)
            return
        }
        switch event["event"] as? String {
        case "sync", "idle":
            settings.files = event["files"] as? Int ?? 0
            settings.indexed = event["searchable"] as? Int ?? 0
            refreshSize()
            work = "Indexing \(settings.files) files…"
            if event["event"] as? String == "idle" {
                indexFinished = true
                work = "Finishing index…"
            }
        case "file", "rest":
            let done = event["done"] as? Int ?? 0, total = event["total"] as? Int ?? 0
            work = event["event"] as? String == "rest" ? "Reading long documents…" : "Indexed \(done) of \(total)"
            if total > 0 { progress = min(1, Double(done) / Double(total)) }
        case "waiting", "error", "missing":
            error = "Indexing stopped. Check the model, folders and free disk space, then retry."
            worker?.stop(failure: true)
        default: break
        }
    }

    private func didExit(_ success: Bool) {
        let indexing = worker?.role == .index
        let stopping = worker?.stopping == true
        worker = nil
        encoderReady = false
        work = nil
        progress = nil
        if let callback = onStopped {
            onStopped = nil
            callback()
            return
        }
        if indexing {
            refreshSize()
            guard success, indexFinished else {
                error = error ?? "Indexing was interrupted. Resume to continue."
                return
            }
            var next = settings
            next.paused = false
            next.updated = Date()
            do { try save(next) } catch { self.error = "Could not save index status." }
            invalidated()
        } else {
            if !stopping && !success { error = "Search helper stopped. Retry or rebuild the index." }
            finishAll("unavailable")
        }
    }

    private func stop(then completion: @escaping () -> Void = {}) {
        generation += 1
        encoderReady = false
        finishAll("changed")
        if let worker {
            work = "Stopping…"
            // A disable supersedes a queued refresh. Removal is durable in settings.
            onStopped = completion
            worker.stop()
        } else {
            completion()
        }
        invalidated()
    }

    func shutdown() {
        installation?.cancel()
        onStopped = nil
        worker?.stop()
    }

    private final class Request: SearchCancellable {
        var query = ""
        var limit = 0
        var outcome = "warming"
        var timer: Timer?
        var completion: (([SearchResult], String) -> Void)?
        var cancelRequest: (() -> Void)?
        func cancel() {
            timer?.invalidate()
            completion = nil
            cancelRequest?()
            cancelRequest = nil
        }
    }

    /// The bar can wait for a cold encoder. Socket callers keep their normal two-second
    /// budget and can retry while the helper finishes warming up.
    func search(_ query: String, limit: Int, timeout: TimeInterval,
                done: @escaping ([SearchResult], String) -> Void) -> SearchCancellable? {
        guard availability == "ready" else { done([], availability); return nil }
        guard !query.isEmpty else { done([], "empty"); return nil }
        guard query.utf8.count <= 4096, pending.count < 12 else { done([], "busy"); return nil }
        do {
            if worker == nil { try launch(.search) }
            guard let worker, worker.role == .search, !worker.stopping else { done([], "busy"); return nil }
            nextID += 1
            let id = nextID
            let request = Request()
            let literal = Self.isIdentifier(query)
            request.outcome = encoderReady || literal ? "timeout" : "warming"
            request.completion = done
            request.cancelRequest = { [weak self] in self?.pending[id] = nil }
            request.timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.finish(id, [], timeout <= 2 ? request.outcome : "timeout")
                    if timeout > 2 { self?.worker?.stop(failure: true) }
                }
            }
            request.query = query
            request.limit = limit
            pending[id] = request
            do {
                try worker.send(["id": id, "op": "search", "q": query, "limit": max(limit, 10),
                                 "meaning": !literal, "prefix_last": false])
            } catch {
                request.cancel()
                throw error
            }
            return request
        } catch {
            self.error = error.localizedDescription
            done([], "unavailable")
            return nil
        }
    }

    private func receiveSearch(_ event: [String: Any]) {
        if event["event"] as? String == "encoder" {
            encoderReady = event["state"] as? String == "ready"
            if event["state"] as? String == "unavailable" { error = "Could not load the model. Remove it and download again." }
            return
        }
        guard let id = event["id"] as? Int, let request = pending[id] else { return }
        let literal = Self.isIdentifier(request.query)
        guard event["meaning"] as? Bool == !literal, let hits = event["hits"] as? [[String: Any]],
              let strong = event["strong"] as? Int, strong >= 0 else {
            finish(id, [], "unavailable")
            return
        }
        let selected = Array(hits.prefix(strong))
        let current = scope, ticket = generation, query = request.query, limit = request.limit
        Task { [weak self] in
            let rows = await Task.detached(priority: .userInitiated) {
                Self.rows(selected, scope: current, query: query, limit: limit)
            }.value
            guard let self, self.generation == ticket, self.pending[id] != nil else { return }
            self.finish(id, rows, rows.isEmpty ? "empty" : "complete")
        }
    }

    nonisolated static func isIdentifier(_ text: String) -> Bool {
        !text.contains(where: \.isWhitespace) && text.contains(where: \.isNumber)
    }

    nonisolated static func rows(_ hits: [[String: Any]], scope: DocumentScope,
                                  query: String, limit: Int) -> [SearchResult] {
        var seen = Set<String>()
        var rows = [SearchResult]()
        let literal = isIdentifier(query)
        for hit in hits {
            guard rows.count < limit, let raw = hit["path"] as? String, raw.hasPrefix("/") else { continue }
            let url = URL(filePath: raw).standardizedFileURL
            let path = url.path
            guard scope.allows(path), let version = DocumentVersion.at(path),
                  let modified = hit["modified"] as? Double, let size = hit["size"] as? Int64, version.size == size,
                  abs(Double(version.seconds) + Double(version.nanoseconds) / 1e9 - modified) < 0.000001,
                  !seen.contains(path) else { continue }
            if literal {
                // DigUp marks each FTS token independently, e.g. «INV»-«4824».
                let excerpt = (hit["excerpt"] as? String ?? "").filter { $0 != "«" && $0 != "»" }
                let haystack = url.lastPathComponent + "\n" + excerpt
                let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: query) + "(?![\\p{L}\\p{N}])"
                guard haystack.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            }
            seen.insert(path)
            let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            rows.append(SearchResult(kind: .file, id: path, title: url.lastPathComponent,
                                     subtitle: (literal ? "Exact text" : "Possible match") + " · " + folder,
                                     score: max(1, limit - rows.count), kindLabel: literal ? "Text" : "Semantic",
                                     matchedBy: [literal ? "identifier" : "meaning"], documentVersion: version))
        }
        return rows
    }

    private func finish(_ id: Int, _ rows: [SearchResult], _ status: String) {
        guard let request = pending.removeValue(forKey: id) else { return }
        let reply = request.completion
        request.outcome = status
        request.cancel()
        reply?(rows, status)
    }

    private func finishAll(_ status: String) {
        for id in Array(pending.keys) { finish(id, [], status) }
    }
}
