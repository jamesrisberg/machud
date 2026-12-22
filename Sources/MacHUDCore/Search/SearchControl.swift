import Foundation
import HUDKit

/// What the `search` verb drives: the bar on screen.
@MainActor
protocol SearchBarPresenting: AnyObject {
    var isVisible: Bool { get }
    var query: String { get }
    func show(query: String?)
    var selectedFile: String? { get }
    var previewVisible: Bool { get }
    func performFileAction(_ action: SearchFileAction) -> String?
    func expandSearch(done: @escaping (String?) -> Void)
    func hide()
    /// Renders the bar showing `results` for `query` to a PNG, offscreen.
    func writeSnapshot(to url: URL, query: String, results: [SearchResult]) throws
}

extension SearchBarPresenting {
    func expandSearch(done: @escaping (String?) -> Void) { done("Sift unavailable") }
    var selectedFile: String? { nil }
    var previewVisible: Bool { false }
    func performFileAction(_ action: SearchFileAction) -> String? { "File actions unavailable" }
}

/// The `search` verb: `search [state]`, `search show [query=]`, `search hide`,
/// `search query text= [files=0]` (the ranked results as JSON, the bar untouched) and
/// `search snapshot path= [query=]`.
@MainActor
final class SearchControl {
    var saveScope: ((DocumentScope) -> String?)?
    static let actions = ["index", "sources", "roots", "state", "show", "hide", "query", "snapshot", "copy", "preview", "expand"]

    let engine: SearchEngine
    private(set) weak var bar: SearchBarPresenting?
    /// How long `search query` waits for running apps and Spotlight.
    var collectTimeout: TimeInterval = 2

    init(engine: SearchEngine, bar: SearchBarPresenting) {
        self.engine = engine
        self.bar = bar
    }

    func registerControl(_ control: HUDSocketServer) {
        control.register("search") { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "app gone"]); return }
            self.handle(args, done: done)
        }
    }

    private var state: [String: Any] {
        var response: [String: Any] = ["ok": true, "visible": bar?.isVisible ?? false,
                                        "query": bar?.query ?? "", "preview": bar?.previewVisible ?? false]
        if let bar, bar.isVisible {
            response["selectedFile"] = bar.selectedFile
            response["notice"] = (bar as? SearchBar)?.model.searchNotice
        }
        return response
    }

    /// `key=`'s value, unless `key` is the action's own word (`search query` sends `query: 1`).
    private static func value(_ args: [String: String], _ key: String, action: String) -> String? {
        action == key ? nil : args[key]
    }

    func handle(_ args: [String: String], done: @escaping ([String: Any]) -> Void) {
        // `machud search show query=saf` arrives as `_: show, show: 1, query: saf`.
        let action = args["action"].flatMap { $0 == "1" ? nil : $0 } ?? args["_"]
            ?? Self.actions.first { args[$0] == "1" } ?? "state"
        let mode = args["mode"].flatMap(SearchRequest.Mode.init(rawValue:))
        if args["mode"] != nil && mode == nil {
            done(["ok": false, "error": "mode must be mixed, name, content or meaning"])
            return
        }
        switch action {
        case "index":
            guard let semantic = engine.semantic else { done(["ok": false, "error": "Semantic search unavailable"]); return }
            let op = args["op"] ?? "status"
            if op != "status", let issue = semantic.perform(op, path: args["path"], confirmed: args["confirm"] == "1") {
                done(["ok": false, "error": issue])
                return
            }
            var reply = semantic.json
            reply["ok"] = true
            done(reply)
        case "sources", "roots":
            var scope = engine.documentScope()
            if action == "roots" {
                do {
                    let operations = ["add", "remove", "enabled"].filter { args[$0] != nil }
                    guard operations.count <= 1 else { throw CocoaError(.validationMultipleErrors) }
                    if let path = args["add"] {
                        guard path.hasPrefix("/") else { throw CocoaError(.fileReadInvalidFileName) }
                        try scope.add(URL(filePath: path))
                    } else if let path = args["remove"] {
                        guard scope.roots.contains(path) else { throw CocoaError(.fileNoSuchFile) }
                        scope.roots.removeAll { $0 == path }
                    } else if let enabled = args["enabled"] {
                        guard ["0", "1"].contains(enabled) else { throw CocoaError(.fileReadInvalidFileName) }
                        scope.enabled = enabled == "1"
                    }
                    if !operations.isEmpty {
                        guard let saveScope else { done(["ok": false, "error": "Read only"]); return }
                        if let error = saveScope(scope) { done(["ok": false, "error": error]); return }
                    }
                } catch { done(["ok": false, "error": "Use add=/folder, remove=/folder or enabled=0|1 with a readable local directory"]); return }
            }
            done(["ok": true, "enabled": scope.active, "roots": scope.roots,
                  "unavailable": scope.roots.filter { !DocumentScope.eligibleRoot(URL(filePath: $0)) }])
        case "state":
            done(state)
        case "show":
            let text = Self.value(args, "query", action: action)
            bar?.show(query: mode == nil ? text : SearchRequest.field(text ?? "", mode: mode))
            done(state)
        case "hide":
            bar?.hide()
            done(state)
        case "preview", "copy", "expand":
            guard let bar, bar.isVisible, let fileAction = SearchFileAction(rawValue: action),
                  args["id"] == nil || args["id"] == bar.selectedFile else {
                done(["ok": false, "error": "Search bar closed or selection changed"])
                return
            }
            if fileAction == .expand {
                bar.expandSearch { [self] error in
                    if let error { done(["ok": false, "error": error]) }
                    else { done(state) }
                }
                return
            }
            if let error = bar.performFileAction(fileAction) { done(["ok": false, "error": error]) }
            else { done(state) }
        case "query":
            guard let text = args["text"], !SearchEngine.isEmpty(text) else {
                done(["ok": false, "error": "search query needs text=<text>"]); return
            }
            let files = !["0", "false", "no", "off"].contains((args["files"] ?? "1").lowercased())
            let field = SearchRequest.field(text, mode: mode)
            guard !SearchRequest(field).text.isEmpty else {
                done(["ok": false, "error": "Enter a query after the prefix"])
                return
            }
            guard files || SearchRequest(field).mode == .mixed else {
                done(["ok": false, "error": "File-only search requires files=1"])
                return
            }
            var status = "skipped"
            engine.collect(field, files: files, timeout: collectTimeout, status: { status = $0 }) { results in
                let rows = Self.disclosed(results, args: args)
                let key = SearchRequest(field).mode == .meaning ? "semantic" : "content"
                done(["ok": true, "query": text, key: status, "results": Self.json(rows)])
            }
        case "snapshot":
            guard let path = Self.value(args, "path", action: action), !path.isEmpty else {
                done(["ok": false, "error": "search snapshot needs path=<png>"]); return
            }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let query = Self.value(args, "query", action: action) ?? bar?.query ?? ""
            let field = SearchRequest.field(query, mode: mode)
            engine.collect(field, timeout: collectTimeout) { [weak bar] hits in
                let results = Self.disclosed(hits, args: args)
                do {
                    guard let bar else { throw CocoaError(.fileWriteUnknown) }
                    try bar.writeSnapshot(to: url, query: field, results: results)
                    done(["ok": true, "path": url.path, "query": query, "results": Self.json(results)])
                } catch {
                    done(["ok": false, "error": "could not write \(url.path): \(error)"])
                }
            }
        default:
            done(["ok": false, "error": "search takes \(Self.actions.joined(separator: ", ")), not \(action)"])
        }
    }

    func cancelDocumentRequests() {
        (engine.content as? DocumentSearch)?.invalidate()
    }

    private static func disclosed(_ hits: [SearchResult], args: [String: String]) -> [SearchResult] {
        guard args["excerpts"] != "1" else { return hits }
        return hits.map { hit in
            var row = hit
            row.excerpt = nil
            return row
        }
    }

    /// Each result's JSON with its 1-based `rank` (the row it shows on).
    static func json(_ results: [SearchResult]) -> [[String: Any]] {
        results.enumerated().map { i, r in
            var row = r.json
            row["rank"] = i + 1
            row["excerpt"] = r.excerpt?.text
            return row
        }
    }
}
