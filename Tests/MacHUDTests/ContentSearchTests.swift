import CoreText
import XCTest
import PDFKit
@testable import MacHUDCore

final class ContentSearchTests: XCTestCase {
    @MainActor
    func testSlowExcerptKeepsValidatedHitsOnceAndRevocationDropsThem() {
        let hit = FileHit(path: "/docs/April.pdf", name: "April.pdf")
        for revoked in [false, true] {
            let done = expectation(description: "one terminal reply")
            var replies: [[FileHit]] = []
            let request = DocumentSearch.DocumentRequest({ hits in
                replies.append(hits)
                done.fulfill()
            }, timeout: 0.01)
            request.fallback = [hit]
            if revoked { request.finish("changed", []) }
            wait(for: [done], timeout: 1)
            request.finish("complete", [hit])
            XCTAssertEqual(replies, [revoked ? [] : [hit]])
            XCTAssertEqual(request.outcome, revoked ? "changed" : "timeout")
        }
    }

    func testATimeoutKeepsTheWordStartHits() {
        func hit(_ path: String) -> FileHit { FileHit(path: path, name: path, lastUsed: nil) }
        let early = [hit("/a"), hit("/b"), hit("/c")]
        func paths(_ found: [FileHit], _ outcome: String, limit: Int = 9) -> [String] {
            DocumentSearch.completing(found, outcome: outcome, with: early, limit: limit).map(\.path)
        }
        XCTAssertEqual(paths([], "timeout"), ["/a", "/b", "/c"])
        XCTAssertEqual(paths([hit("/b")], "timeout"), ["/b", "/a", "/c"], "each file once")
        XCTAssertEqual(paths([hit("/b")], "timeout", limit: 2), ["/b", "/a"])
        XCTAssertEqual(paths([hit("/z")], "complete"), ["/z"], "a finished query stands on its own")
    }

    func testWordStartPredicateTakesTheTextLiterally() {
        let body = ["kMDItemTextContent": "Payment failed"]
        XCTAssertEqual(DocumentSearch.wordStartPredicate("payment")?.evaluate(with: body), true)
        XCTAssertFalse(DocumentSearch.wordStartPredicate("payment") is NSCompoundPredicate,
                       "NSMetadataQuery raises on a compound of one part")
        XCTAssertTrue(DocumentSearch.wordStartPredicate("payment failed") is NSCompoundPredicate)
        XCTAssertNil(DocumentSearch.wordStartPredicate("pay*"))
        XCTAssertNil(DocumentSearch.wordStartPredicate("a?b"))
        XCTAssertNil(DocumentSearch.wordStartPredicate("a\\b"))
        XCTAssertNil(DocumentSearch.wordStartPredicate("  "))
    }

    func testScopesAndLinks() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let allowed = base.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let other = base.appendingPathComponent("docs-2")
        try Data("secret".utf8).write(to: other)
        let link = allowed.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        let config = DocumentScope(enabled: true, roots: [allowed.path])
        XCTAssertFalse(config.allows(other.path))
        XCTAssertFalse(config.allows(link.path))
        XCTAssertFalse(config.allows(allowed.appendingPathComponent(".hidden").path))
        let file = allowed.appendingPathComponent("report.txt")
        try Data("Some text with invoice INV-4815 paid.".utf8).write(to: file)
        XCTAssertTrue(config.allows(file.path))
        XCTAssertEqual(DocumentExcerpt.read(file, query: "INV-4815", scope: config)?.text, "Some text with invoice INV-4815 paid.")
        XCTAssertNil(DocumentExcerpt.read(link, query: "secret", scope: config))
        XCTAssertNil(DocumentExcerpt.read(file, query: "INV-4816", scope: config))
        XCTAssertNil(DocumentExcerpt.read(file, query: "paid", scope: DocumentScope()))
        let version = try XCTUnwrap(DocumentVersion.at(file.path))
        try Data("Replacement INV-4815 paid.".utf8).write(to: file, options: .atomic)
        XCTAssertNil(DocumentExcerpt.read(file, query: "INV-4815", scope: config, version: version))
        try Data("INV-48150 XINV-4815".utf8).write(to: file)
        XCTAssertNil(DocumentExcerpt.read(file, query: "INV-4815", scope: config))
    }

    @MainActor
    func testMergedRowCannotPreviewAReplacementAtTheOldPage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var scope = DocumentScope()
        try scope.add(folder)
        let url = folder.appendingPathComponent("April.pdf")
        try Data("original".utf8).write(to: url)
        let name = FileHit(path: url.path, name: "April.pdf")
        var content = name
        content.evidence = DocumentExcerpt(text: "April payment", page: 3)
        content.version = try XCTUnwrap(DocumentVersion.at(url.path))
        let row = try XCTUnwrap(SearchRanking.files([name], query: "April", content: [content]).first)
        XCTAssertEqual(row.matchedBy, ["name", "content"])
        XCTAssertEqual(row.documentVersion, content.version)
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] })
        engine.documentScope = { scope }
        let model = SearchModel(engine: engine)
        XCTAssertTrue(model.validTarget(row))
        try Data("replacement".utf8).write(to: url, options: .atomic)
        XCTAssertFalse(model.validTarget(row))
    }

    func testDeduplicatesAndKeepsUnrelatedBodyMatch() {
        let hit = FileHit(path: "/docs/report.txt", name: "report.txt")
        let body = FileHit(path: "/docs/April.pdf", name: "April.pdf")
        let rows = SearchRanking.files([hit], query: "report", content: [body, hit, body])
        XCTAssertEqual(rows.map(\.id), [hit.path, body.path])
        XCTAssertEqual(rows.first?.matchedBy, ["name", "content"])
        XCTAssertEqual(rows.last?.matchedBy, ["content"])
    }

    @MainActor
    func testFocusedQueryBypassesProvidersAndNames() {
        let providers = FakeAppSearchSource([])
        let names = FakeFileSearch([])
        let docs = FakeFileSearch([FileHit(path: "/doc", name: "Statement.pdf")])
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { ["INV-4815"] },
                                  appSearch: providers, files: names, content: docs)
        let finished = expectation(description: "content reply")
        engine.collect("in: INV-4815", timeout: 1) { rows in
            XCTAssertEqual(rows.map(\.id), ["/doc"])
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
        XCTAssertEqual(docs.queries, ["INV-4815"])
        XCTAssertEqual(providers.queries, [])
        XCTAssertEqual(names.queries, [])
    }
}

extension ContentSearchTests {
    @MainActor
    func testSDKTextProbe() throws {
        guard ProcessInfo.processInfo.environment["MACHUD_TEST_SDK_SEARCH"] == "1" else {
            throw XCTSkip("Opt into the indexed SDK probe with MACHUD_TEST_SDK_SEARCH=1")
        }
        var scope = DocumentScope()
        let root = URL(filePath: "/Library/Developer/CommandLineTools")
        try scope.add(root)
        XCTAssertTrue(DocumentScope.eligibleRoot(root))
        let search = DocumentSearch { scope }
        let result = expectation(description: "Known SDK text")
        let request = search.search("Foundation", limit: 60) { hits in
            XCTAssertFalse(hits.isEmpty)
            XCTAssertTrue(hits.contains { !$0.name.lowercased().contains("foundation") })
            XCTAssertTrue(hits.allSatisfy { scope.allows($0.path) })
            result.fulfill()
        }
        withExtendedLifetime(request) { wait(for: [result], timeout: 3) }
    }
}

extension ContentSearchTests {
    func testPDFPageAndIdentifierRanking() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("April.pdf")
        var box = CGRect(x: 0, y: 0, width: 450, height: 600)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for value in ["INV-48150 paid", "INV-4816 paid", "INV-4815 paid"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 40, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value)), context)
            context.endPDFPage()
        }
        context.closePDF()
        var scope = DocumentScope()
        try scope.add(folder)
        let excerpt = try XCTUnwrap(DocumentExcerpt.read(url, query: "INV-4815", scope: scope))
        XCTAssertEqual(excerpt.page, 3)
        XCTAssertTrue(excerpt.text.contains("INV-4815"))
    }

    @MainActor
    func testVerifiedIdentifierBeatsRecentAndExcerptsAreOptIn() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var scope = DocumentScope()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        try scope.add(file)
        var hit = FileHit(path: file.appendingPathComponent("April.pdf").path, name: "April.pdf")
        hit.evidence = DocumentExcerpt(text: "INV-4815 paid", page: 3)
        let competing = (0..<8).map { FileHit(path: "/other\($0)", name: "May", lastUsed: Date()) }
        XCTAssertEqual(DocumentSearch.ranked(competing + [hit]).first?.path, hit.path)
        let content = FakeFileSearch([hit])
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] }, content: content)
        engine.documentScope = { scope }
        let bar = FakeSearchBar()
        let control = SearchControl(engine: engine, bar: bar)
        for enabled in ["0", "1"] {
            let done = expectation(description: enabled)
            control.handle(["_": "query", "text": "INV-4815", "mode": "content", "excerpts": enabled]) { reply in
                let results = reply["results"] as? [[String: Any]]
                XCTAssertEqual(results?.first?["excerpt"] as? String, enabled == "1" ? "INV-4815 paid" : nil)
                done.fulfill()
            }
            wait(for: [done], timeout: 2)
        }
        for args in [["_": "query", "text": "in: "], ["_": "query", "text": "in: x", "files": "0"],
                     ["_": "query", "text": "x", "mode": "invalid"]] {
            control.handle(args) { XCTAssertEqual($0["ok"] as? Bool, false) }
        }
        XCTAssertEqual(content.queries.count, 2)
    }

    @MainActor
    func testDocumentSearchWaitsForInFlightFilenameLookup() {
        let names = FakeFileSearch([FileHit(path: "/note.txt", name: "note.txt")])
        let documents = FakeFileSearch([])
        let model = SearchModel(engine: SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] },
                                                     files: names, content: documents))
        var pending: [TimeInterval: () -> Void] = [:]
        model.schedule = { pending[$0] = $1 }
        model.setQuery("note")
        pending[0.15]?()
        pending[0.3]?()
        XCTAssertEqual(names.queries, ["note"])
        XCTAssertTrue(documents.queries.isEmpty)
        let delivered = expectation(description: "name delivered first")
        DispatchQueue.main.async { delivered.fulfill() }
        wait(for: [delivered], timeout: 1)
        XCTAssertEqual(model.results.first?.id, "/note.txt")
        XCTAssertEqual(documents.queries, ["note"])
    }

    @MainActor
    func testSelectionSurvivesLateNamesAndScopeRevocation() {
        let names = FakeFileSearch((1...5).map { FileHit(path: "/note\($0)", name: "note\($0)") })
        let docs = FakeFileSearch((1...5).map { FileHit(path: "/file\($0)", name: "file\($0)") })
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] }, files: names, content: docs)
        let model = SearchModel(engine: engine)
        var pending: [TimeInterval: () -> Void] = [:]
        model.schedule = { pending[$0] = $1 }
        model.setQuery("note")
        pending[0.3]?()
        let loaded = expectation(description: "documents")
        DispatchQueue.main.async { loaded.fulfill() }
        wait(for: [loaded], timeout: 1)
        model.handle(.move(4))
        XCTAssertEqual(model.selected?.id, "/file5")
        pending[0.15]?()
        let joined = expectation(description: "names")
        DispatchQueue.main.async { joined.fulfill() }
        wait(for: [joined], timeout: 1)
        XCTAssertEqual(model.selected?.id, "/file5")
        XCTAssertEqual(model.results.count, 5)
        engine.content = nil
        model.scopeChanged()
        XCTAssertFalse(model.results.contains { $0.matchedBy.contains("content") })
    }
}
