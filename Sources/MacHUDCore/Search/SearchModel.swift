import Foundation
import HUDKit

/// The search bar's state: the query, ranked rows, selection, and inline command modes
/// (`input` argument entry and `confirm` confirmation).
///
/// Apps, commands and loadouts are ranked on every keystroke; running apps' `search` results
/// merge progressively as each app answers, and Spotlight's files once typing pauses. A reply
/// to an older query is dropped. Until new replies arrive, previous rows that still match stay
/// listed so the list does not flicker as you type.
@MainActor
final class SearchModel: ObservableObject {
    enum Mode: Equatable {
        case search
        case input(CommandTarget, placeholder: String?)
        case confirm(CommandTarget, input: String?)
    }

    @Published private(set) var mode: Mode = .search
    @Published private(set) var query = ""
    @Published private(set) var searchNotice: String?
    @Published private(set) var inputText = ""
    @Published private(set) var results: [SearchResult] = []
    @Published private(set) var selection = 0

    let engine: SearchEngine

    /// Hides the bar; called before a row runs, so the app you were in has the keyboard back.
    var onHide: () -> Void = {}
    /// Runs a row (launch, open, apply, command, app search result).
    var perform: (SearchAction) -> Void = { _ in }
    /// Counts an app launched from the bar.
    var recordLaunch: (String) -> Void = { _ in }
    /// Runs `work` after a delay on the main thread (a test runs it by hand).
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    /// After `results` or `mode` changes (the bar fits its height and updates field chrome).
    var onResultsChange: () -> Void = {}
    /// After `mode` transitions (so the bar updates the text field text/chip/placeholder).
    var onModeChange: () -> Void = {}

    /// How long typing must pause before Spotlight is asked.
    var fileDebounce: TimeInterval = 0.15

    private var immediate: [SearchResult] = []
    private var appHitsOrder: [String] = []
    private var appHitsByProvider: [String: [AppSearchHit]] = [:]
    private var fileHits: [FileHit] = []
    private var documentHits: [FileHit] = []
    private var documentTask: SearchCancellable?
    private var reloadWhenReturning = false
    private var restorePath: String?

    func scopeChanged() {
        if mode == .search { setQuery(query); return }
        fileTask?.cancel()
        fileTask = nil
        generation += 1
        clearDocuments()
        results = []
        reloadWhenReturning = true
    }

    func validTarget(_ row: SearchResult) -> Bool {
        if row.isSemantic {
            guard let semantic = engine.semantic, semantic.availability == "ready" else { return false }
            return row.documentVersion != nil && semantic.scope.allows(row.id) && row.documentVersion == DocumentVersion.at(row.id)
        }
        return !row.matchedBy.contains("content") || (engine.documentScope().allows(row.id) &&
            (row.documentVersion == nil || row.documentVersion == DocumentVersion.at(row.id)))
    }

    var request: SearchRequest { SearchRequest(query) }

    private func clearDocuments() {
        searchNotice = nil
        documentTask?.cancel()
        documentTask = nil
        documentHits = []
    }

    private var generation = 0
    private var fileTask: SearchCancellable?
    /// The selection was moved by hand since the last keystroke: it then stays on its row as
    /// replies arrive; otherwise it stays on the top row, the best match.
    private var chosen = false
    private var navigated = false
    var fileAction: (SearchFileAction) -> String? = { _ in "File action unavailable" }
    var closePreview: () -> Bool = { false }
    var refreshPreview: () -> Void = {}
    var canExpand: () -> Bool = { false }
    var reportError: (String) -> Void = { Toast.show($0, seconds: 3) }

    func resumeTyping() {
        navigated = false
        _ = closePreview()
    }

    func pinSelection() { chosen = true }
    /// True when opened directly into `.input`/`.confirm` via a bound shortcut (Escape hides
    /// immediately instead of returning to `.search`).
    private var openedDirectly = false

    init(engine: SearchEngine) {
        self.engine = engine
    }

    var selected: SearchResult? { results.indices.contains(selection) ? results[selection] : nil }

    /// Effective number of rows below the top bar for window sizing.
    var displayRowCount: Int {
        switch mode {
        case .search: return searchNotice == nil ? results.count : 1
        case .input, .confirm: return 1
        }
    }

    func setQuery(_ field: String, restoring path: String? = nil) {
        if mode != .search {
            mode = .search
            openedDirectly = false
            onModeChange()
        }
        resumeTyping()
        reloadWhenReturning = false
        query = field
        restorePath = path
        clearDocuments()
        let request = self.request
        let text = request.text
        chosen = false
        generation += 1
        fileTask?.cancel()
        fileTask = nil
        if request.mode == .meaning {
            immediate = []
            appHitsOrder = []
            appHitsByProvider = [:]
            fileHits = []
            results = []
            selection = 0
            let state = engine.semantic?.availability ?? "disabled"
            searchNotice = state != "ready" ? SemanticSearch.hint(state) :
                text.isEmpty ? "Describe a file, for example “payment failed”." : "Searching local files…"
            onResultsChange()
            guard state == "ready", !text.isEmpty else { return }
            let current = generation
            schedule(0.3) { [weak self] in
                guard let self, self.generation == current, let semantic = self.engine.semantic else { return }
                if !SemanticSearch.isIdentifier(text), !semantic.encoderReady {
                    self.searchNotice = SemanticSearch.hint("warming")
                }
                self.documentTask = semantic.search(text, limit: SearchRanking.maxFiles, timeout: 35) { [weak self] rows, status in
                    guard let self, self.generation == current else { return }
                    self.results = rows
                    self.selection = rows.firstIndex { $0.id == self.restorePath } ?? 0
                    self.searchNotice = rows.isEmpty ? SemanticSearch.hint(status) : nil
                    self.documentTask = nil
                    self.onResultsChange()
                }
            }
            return
        }
        guard !SearchEngine.isEmpty(text) else {
            immediate = []
            appHitsOrder = []
            appHitsByProvider = [:]
            fileHits = []
            update(keepSelection: false)
            return
        }
        if request.mode != .mixed {
            appHitsOrder = []
            appHitsByProvider = [:]
        }
        immediate = request.mode == .mixed ? engine.immediate(text) : []
        // Prune providers that stopped running, and keep remaining app results whose title/subtitle
        // still match until fresh replies land.
        let liveProviders = Set(engine.appSearch?.providerIDs ?? [])
        appHitsOrder.removeAll { !liveProviders.contains($0) }
        for (appID, hits) in appHitsByProvider {
            guard liveProviders.contains(appID) else {
                appHitsByProvider.removeValue(forKey: appID)
                continue
            }
            appHitsByProvider[appID] = hits.filter { hit in
                [hit.result.title, hit.result.subtitle ?? ""].contains { FuzzyMatch.score(text, $0) != nil }
            }
        }
        fileHits = request.searchesNames ? fileHits.filter { FuzzyMatch.score(text, $0.name) != nil } : []
        update(keepSelection: false)

        let current = generation
        // Two concurrent metadata queries can stall Spotlight's filename delivery.
        // Let the first list paint before doing deeper work, even after a long pause.
        var deferredDocuments: (() -> Void)?
        var gatheringNames = false
        if request.searchesContent && engine.contentEnabled {
            let startDocuments = { [weak self] in
                guard let self, self.generation == current, self.engine.contentEnabled else { return }
                self.documentTask = self.engine.content?.search(text, limit: SearchEngine.fileLimit) { [weak self] hits in
                    guard let self, self.generation == current else { return }
                    self.documentTask = nil
                    self.documentHits = hits
                    self.update(keepSelection: true)
                }
            }
            schedule(0.3) {
                if gatheringNames { deferredDocuments = startDocuments }
                else { startDocuments() }
            }
        }
        if request.mode == .mixed {
            engine.searchApps(text) { [weak self] appID, hits in
                guard let self, self.generation == current else { return }
                if !self.appHitsOrder.contains(appID) { self.appHitsOrder.append(appID) }
                self.appHitsByProvider[appID] = hits
                self.update(keepSelection: true)
            }
        }
        guard request.searchesNames else { return }
        schedule(fileDebounce) { [weak self] in
            guard let self, self.generation == current else { return }
            gatheringNames = true
            let task = self.engine.searchFiles(text) { [weak self] hits in
                guard let self, self.generation == current else { return }
                gatheringNames = false
                self.fileTask = nil
                self.fileHits = hits
                self.update(keepSelection: true)
                deferredDocuments?()
                deferredDocuments = nil
            }
            if task == nil { gatheringNames = false }
            if gatheringNames { self.fileTask = task }
        }
    }

    func setInputText(_ text: String) {
        inputText = text
    }

    /// Opens the bar directly at a command (used when a bound shortcut fires for a `confirm`
    /// or `input` command).
    func openCommand(_ target: CommandTarget) {
        stop()
        openedDirectly = true
        inputText = ""
        if let input = target.command.input {
            mode = .input(target, placeholder: input.placeholder)
        } else if target.command.confirm {
            mode = .confirm(target, input: nil)
        } else {
            openedDirectly = false
            setQuery(target.command.title)
            return
        }
        onModeChange()
        onResultsChange()
    }

    /// Shows `results` for `query` as they are, asking no source (snapshots).
    func present(query: String, results: [SearchResult], selection: Int = 0, mode: Mode = .search,
                 inputText: String = "") {
        generation += 1
        self.mode = mode
        self.query = query
        self.inputText = inputText
        self.results = results
        self.selection = min(max(0, selection), max(0, results.count - 1))
    }

    /// Re-ranks; a reply arriving keeps a chosen selection on the row it was on.
    private func update(keepSelection: Bool) {
        let key = selected?.key
        let allAppHits = appHitsOrder.flatMap { appHitsByProvider[$0] ?? [] }
        let files = SearchRanking.files(fileHits, query: request.text, content: documentHits)
        var visible = Array(files.prefix(SearchRanking.maxFiles))
        if keepSelection, chosen, let key, let selected = files.first(where: { $0.key == key }),
           !visible.contains(where: { $0.key == key }), !visible.isEmpty { visible[visible.count - 1] = selected }
        results = SearchRanking.merge(immediate + SearchRanking.appResults(allAppHits), files: visible)
        if let path = restorePath, let index = results.firstIndex(where: { $0.kind == .file && $0.id == path }) {
            selection = index
            restorePath = nil
            chosen = true
            onResultsChange()
            return
        }
        let kept = keepSelection && chosen ? key.flatMap { k in results.firstIndex { $0.key == k } } : nil
        if chosen && kept == nil { _ = closePreview() }
        selection = kept ?? 0
        refreshPreview()
        onResultsChange()
    }

    /// Return false to pass typing and editing shortcuts to the field editor.
    @discardableResult
    func handle(_ command: SearchCommand) -> Bool {
        switch mode {
        case .search:
            switch command {
            case .file(let action):
                if action == .space && !navigated { return false }
                if action == .expand {
                    guard !SearchEngine.isEmpty(query) else { return false }
                } else if selected?.kind != .file { return false }
                if let error = fileAction(action == .space ? .preview : action) { reportError(error) }
            case .move(let delta):
                guard !results.isEmpty else { return true }
                restorePath = nil
                selection = min(max(0, selection + delta), results.count - 1)
                chosen = true
                navigated = true
                refreshPreview()
            case .run(let modifier):
                run(row: selection, modifier)
            case .runRow(let row):
                run(row: row, .plain)
            case .close:
                if !closePreview() { onHide() }
            }
        case .input(let target, _):
            switch command {
            case .run:
                let argValue = inputText.isEmpty ? nil : inputText
                if target.command.confirm {
                    mode = .confirm(target, input: argValue)
                    onModeChange()
                    onResultsChange()
                } else {
                    executeAndHide(.runCommand(appID: target.appID, command: target.command, input: argValue))
                }
            case .close:
                backOutOrHide()
            case .file: return false
            case .move, .runRow:
                break
            }
        case .confirm(let target, let input):
            switch command {
            case .run:
                executeAndHide(.runCommand(appID: target.appID, command: target.command, input: input))
            case .close:
                backOutOrHide()
            case .file: return false
            case .move, .runRow:
                break
            }
        }
        return true
    }

    /// Confirm button action in `.confirm` mode.
    func confirmNow() {
        guard case .confirm(let target, let input) = mode else { return }
        executeAndHide(.runCommand(appID: target.appID, command: target.command, input: input))
    }

    /// Cancel button action in `.confirm` or `.input` mode.
    func cancelInline() {
        backOutOrHide()
    }

    private func backOutOrHide() {
        if openedDirectly {
            resetMode()
            onHide()
        } else {
            resetMode()
            if reloadWhenReturning { setQuery(query) }
            onModeChange()
            onResultsChange()
        }
    }

    private func resetMode() {
        mode = .search
        inputText = ""
        openedDirectly = false
    }

    /// Hides the bar, then runs the row (or enters inline input/confirm mode for commands that
    /// require it).
    func run(row: Int, _ modifier: SearchModifier) {
        guard results.indices.contains(row) else { return }
        let selectedRow = results[row]
        guard validTarget(selectedRow) else { reportError("This document is no longer available"); return }
        _ = closePreview()
        if selectedRow.kind == .command, let target = selectedRow.commandTarget {
            if let input = target.command.input {
                openedDirectly = false
                inputText = ""
                mode = .input(target, placeholder: input.placeholder)
                onModeChange()
                onResultsChange()
                return
            }
            if target.command.confirm {
                openedDirectly = false
                mode = .confirm(target, input: nil)
                onModeChange()
                onResultsChange()
                return
            }
        }
        guard let action = SearchKeys.action(for: selectedRow, modifier) else { return }
        executeAndHide(action, target: selectedRow)
    }

    private func executeAndHide(_ action: SearchAction, target: SearchResult? = nil) {
        resetMode()
        onHide()
        if case .launch(let path) = action { recordLaunch(path) }
        // On the next turn of the run loop, out of the key event.
        schedule(0) { [weak self] in
            guard let self else { return }
            if let target, target.kind == .file, !self.validTarget(target) { return }
            self.perform(action)
        }
    }

    /// Stops any search still out (the bar closed) and drops cached async results.
    func stop() {
        resumeTyping()
        clearDocuments()
        results = []
        generation += 1
        fileTask?.cancel()
        fileTask = nil
        appHitsOrder = []
        appHitsByProvider = [:]
        fileHits = []
        resetMode()
    }
}
