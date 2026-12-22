import AppKit
import HUDKit
import XCTest
@testable import MacHUDCore

/// Renders the search bar offscreen for review, at the size it opens: empty, mixed list (apps,
/// commands with shortcuts, loadouts, app results with thumbnails, files), inline input mode,
/// and inline confirm mode. Nothing is ordered on screen.
@MainActor
final class SearchBarSnapshotTests: XCTestCase {
    private var directory: URL? {
        ProcessInfo.processInfo.environment["MACHUD_SEARCH_SNAPSHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    static let mixed: [SearchResult] = [
        SearchResult(kind: .app, id: "/System/Applications/Messages.app", title: "Messages", subtitle: "/System/Applications", score: 1016),
        SearchResult(kind: .command, id: "xyz.machud.servershud/toggle", title: "Show servers", subtitle: "serversHUD", score: 920,
                     appBundlePath: "/System/Applications/Utilities/Terminal.app", shortcutDisplay: "⌃⌥S"),
        SearchResult(kind: .loadout, id: "Messaging", title: "Messaging", subtitle: "", score: 894),
        SearchResult(kind: .appResult, id: "xyz.machud.stash/s1", title: "Meeting notes", subtitle: "mtg · Default · ## Attendees",
                     score: 850, kindLabel: "Snippet", symbolName: "text.quote"),
        SearchResult(kind: .app, id: "/System/Applications/Mail.app", title: "Mail", subtitle: "/System/Applications", score: 520),
        SearchResult(kind: .file, id: "/Users/me/Documents/message drafts.md", title: "message drafts.md", subtitle: "~/Documents", score: 897),
    ]

    private func shot(_ name: String, query: String, results: [SearchResult], selection: Int = 0) throws {
        let rep = try XCTUnwrap(SearchBarSnapshot.render(query: query, results: results, selection: selection))
        XCTAssertEqual(rep.size.width, SearchBarMetrics.width)
        XCTAssertEqual(rep.size.height, SearchBarMetrics.height(rows: results.count))
        guard let directory else { return }
        try SearchBarSnapshot.write(query: query, results: results, selection: selection,
                                    to: directory.appendingPathComponent("search-\(name).png"))
    }

    func testSemanticSetupInSearchSettings() throws {
        guard SemanticSearch.supported else { throw XCTSkip("Requires Apple silicon") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let search = SemanticSearch(root: root.resolvingSymlinksInPath())
        XCTAssertNil(search.perform("enable"))
        let controller = SettingsWindowController()
        let tab = SearchTabModel(config: { .defaults }, sources: { [] })
        tab.semantic = search
        controller.model.searchTab = tab
        controller.model.selection = SearchTabModel.tabID
        controller.model.searchQuery = "semantic"
        XCTAssertEqual(controller.model.searchResults.first?.pageID, SearchTabModel.tabID)
        controller.model.searchQuery = ""
        let size = CGSize(width: 940, height: 1510)
        let rep = try XCTUnwrap(LoadoutsSnapshot.render(controller.model, size: size))
        XCTAssertEqual(rep.size, size)
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("search-settings.png"))
        }
    }

    func testDocumentMatches() throws {
        var pdf = FileHit(path: "/Invoices/April.pdf", name: "April.pdf")
        pdf.evidence = DocumentExcerpt(text: "Payment received for invoice INV-4815 on April 18.", page: 3)
        let imported = FileHit(path: "/Invoices/Summary.docx", name: "Summary.docx")
        let rows = SearchRanking.files([], query: "INV-4815", content: [pdf, imported])
        try shot("documents", query: "in: INV-4815", results: rows)
    }

    func testSnapshots() throws {
        try shot("empty", query: "", results: [])
        try shot("mixed", query: "mes", results: Self.mixed)
        try shot("mixed-loadout-selected", query: "mes", results: Self.mixed, selection: 2)
        try shot("mixed-file-selected", query: "mes", results: Self.mixed, selection: 5)

        let inputTarget = CommandTarget(
            appID: "xyz.machud.scratch", appName: "Scratch", bundlePath: "/System/Applications/Notes.app",
            command: HUDCommand(id: "new-pad", title: "New Scratch pad", help: "Create a new scratch pad.",
                                action: "new", input: .init(arg: "title", placeholder: "Pad title")),
            shortcutDisplay: nil)
        let inputRep = try XCTUnwrap(SearchBarSnapshot.render(query: "", results: [],
                                                              mode: .input(inputTarget, placeholder: "Pad title"),
                                                              inputText: "Groceries"))
        XCTAssertEqual(inputRep.size.height, SearchBarMetrics.height(rows: 1))

        let confirmTarget = CommandTarget(
            appID: "xyz.machud.servershud", appName: "serversHUD", bundlePath: "/System/Applications/Utilities/Terminal.app",
            command: HUDCommand(id: "kill-all", title: "Stop all servers", help: "Terminates every running server.",
                                action: "kill-all", confirm: true),
            shortcutDisplay: nil)
        let confirmRep = try XCTUnwrap(SearchBarSnapshot.render(query: "", results: [],
                                                                mode: .confirm(confirmTarget, input: nil)))
        XCTAssertEqual(confirmRep.size.height, SearchBarMetrics.height(rows: 1))
    }
}
