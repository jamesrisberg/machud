import XCTest
@testable import MacHUDCore

@MainActor
final class SemanticSearchTests: XCTestCase {
    func testExplicitRouting() {
        let request = SearchRequest(" meaning:  payment failed ")
        XCTAssertEqual(request.mode, .meaning)
        XCTAssertEqual(request.text, "payment failed")
        XCTAssertFalse(request.searchesNames)
        XCTAssertFalse(request.searchesContent)
        XCTAssertTrue(request.snapshot(active: false))
        XCTAssertEqual(SearchRequest(SearchRequest.field("meaning: file", mode: .name)).text, "meaning: file")
        XCTAssertEqual(SearchRequest("meaningful").mode, .mixed)
    }

    func testMeaningNeverLeaksToAppsOrSpotlight() {
        let apps = FakeAppSearchSource([]), names = FakeFileSearch([]), docs = FakeFileSearch([])
        let engine = SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { ["secret"] },
                                  appSearch: apps, files: names, content: docs)
        let model = SearchModel(engine: engine)
        model.schedule = { _, work in work() }
        model.setQuery("meaning: secret")
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNotNil(model.searchNotice)
        let done = expectation(description: "disabled reply")
        engine.collect("meaning: secret", timeout: 1, status: { XCTAssertEqual($0, "disabled") }) { rows in
            XCTAssertTrue(rows.isEmpty)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertTrue(apps.queries.isEmpty && names.queries.isEmpty && docs.queries.isEmpty)
    }
}

extension SemanticSearchTests {
    private func withStore(_ test: (SemanticSearch, URL) throws -> Void) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("folder")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let search = SemanticSearch(root: base.appendingPathComponent("private"))
        try test(search, source)
        search.shutdown()
    }

    func testAbandonedDownloadCleanupUsesStableDirectoryIdentity() throws {
        try withStore { search, _ in
            XCTAssertNil(search.perform("enable"))
            let staging = search.store.staging
            let fm = FileManager.default
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            try search.store.remove(staging)
            XCTAssertFalse(fm.fileExists(atPath: staging.path))
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            XCTAssertFalse(SemanticSearch(root: search.store.root).loadFailed)
            XCTAssertFalse(fm.fileExists(atPath: staging.path))
        }
    }

    func testSeparateConsentAndStatusSurviveRestart() throws {
        try withStore { search, source in
            XCTAssertFalse(FileManager.default.fileExists(atPath: search.store.root.path))
            XCTAssertEqual(search.availability, "disabled")
            XCTAssertNil(search.perform("add", path: source.path))
            XCTAssertFalse(search.scope.enabled)
            XCTAssertNotNil(search.perform("add", path: search.store.root.path))
            XCTAssertNotNil(search.perform("add", path: source.deletingLastPathComponent().path))
            XCTAssertNil(search.perform("enable"))
            XCTAssertNil(search.error)
            XCTAssertEqual(search.availability, "download")
            let relaunched = SemanticSearch(root: search.store.root)
            XCTAssertTrue(relaunched.scope.enabled)
            XCTAssertEqual(relaunched.scope.roots, [source.path])
            XCTAssertFalse(relaunched.installed)
            XCTAssertEqual(relaunched.json["running"] as? Bool, false)
            XCTAssertNotNil(relaunched.perform("refresh"))
            XCTAssertNil(relaunched.perform("disable"))
            XCTAssertFalse(SemanticSearch(root: search.store.root).scope.enabled)
        }
    }

    func testFailedSaveRevokesBeforeReply() throws {
        try withStore { search, folder in
            XCTAssertNil(search.perform("enable"))
            XCTAssertNil(search.perform("add", path: folder.path))
            let fm = FileManager.default
            try fm.removeItem(at: search.store.config)
            try fm.createDirectory(at: search.store.config, withIntermediateDirectories: false)
            var revoked = false
            search.invalidated = { revoked = !search.scope.active }
            XCTAssertNotNil(search.perform("remove", path: folder.path))
            XCTAssertTrue(revoked)
            XCTAssertFalse(search.scope.active)
            XCTAssertEqual(search.scope.roots, [])
        }
    }

    func testPurgeRequiresConfirmationAndOnlyRemovesDerivedData() throws {
        try withStore { search, source in
            XCTAssertNil(search.perform("enable"))
            let original = source.appendingPathComponent("source.txt")
            try Data("original".utf8).write(to: original)
            let fm = FileManager.default
            try fm.createDirectory(at: search.store.index, withIntermediateDirectories: true)
            try fm.createDirectory(at: search.store.assets, withIntermediateDirectories: true)
            XCTAssertNotNil(search.perform("purge"))
            XCTAssertTrue(fm.fileExists(atPath: search.store.index.path))
            XCTAssertNil(search.perform("purge", confirmed: true))
            XCTAssertFalse(fm.fileExists(atPath: search.store.index.path))
            XCTAssertTrue(fm.fileExists(atPath: search.store.assets.path))
            XCTAssertThrowsError(try search.store.remove(source))
            try fm.createSymbolicLink(at: search.store.index, withDestinationURL: source)
            XCTAssertNotNil(search.perform("purge", confirmed: true))
            XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        }
    }

    func testInterruptedUninstallAndCorruptSettingsRecovery() throws {
        try withStore { search, _ in
            let store = search.store
            try store.validate(create: true)
            let fm = FileManager.default
            for folder in [store.index, store.assets] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            var settings = SemanticSearch.Settings()
            settings.purgePending = true
            settings.uninstallPending = true
            try JSONEncoder().encode(settings).write(to: store.config)
            let restored = SemanticSearch(root: store.root)
            XCTAssertFalse(restored.settings.purgePending)
            XCTAssertFalse(fm.fileExists(atPath: store.assets.path))
            XCTAssertFalse(fm.fileExists(atPath: store.index.path))
            try fm.createDirectory(at: store.index, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: store.config)
            let broken = SemanticSearch(root: store.root)
            XCTAssertTrue(broken.loadFailed)
            XCTAssertFalse(broken.scope.enabled)
            XCTAssertNotNil(broken.perform("enable"))
            XCTAssertNotNil(broken.perform("uninstall"))
            XCTAssertNil(broken.perform("uninstall", confirmed: true))
            XCTAssertFalse(fm.fileExists(atPath: store.index.path))
            XCTAssertFalse(SemanticSearch(root: store.root).loadFailed)
        }
    }

    func testOnlyCurrentFilesInScopeAndExactIdentifierTokensSurvive() throws {
        try withStore { search, source in
            var scope = DocumentScope()
            try scope.add(source)
            let url = source.appendingPathComponent("invoice.txt")
            try Data("INV-4824".utf8).write(to: url)
            let version = try XCTUnwrap(DocumentVersion.at(url.path))
            var hit: [String: Any] = ["path": url.path, "modified": Double(version.seconds) + Double(version.nanoseconds) / 1e9,
                                      "size": version.size, "excerpt": "INV-48240"]
            XCTAssertTrue(SemanticSearch.rows([hit], scope: scope, query: "INV-4824", limit: 5).isEmpty)
            hit["excerpt"] = "Paid «INV»-«4824» today"
            let rows = SemanticSearch.rows([hit, hit], scope: scope, query: "INV-4824", limit: 5)
            XCTAssertEqual(rows.map(\.id), [url.path])
            XCTAssertNil(rows.first?.excerpt)
            XCTAssertEqual(rows.first?.matchedBy, ["identifier"])
            XCTAssertTrue(SemanticSearch.rows([hit], scope: search.scope, query: "payment", limit: 5).isEmpty)
            try Data("replacement".utf8).write(to: url, options: .atomic)
            XCTAssertTrue(SemanticSearch.rows([hit], scope: scope, query: "payment", limit: 5).isEmpty)
        }
    }
}
