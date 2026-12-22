import XCTest
@testable import MacHUDCore

final class FileNamePredicateTests: XCTestCase {
    func testNameCandidates() {
        let cases = [
            ("SF-Pro-Rounded-Bold.otf", ["rounded bold", "bold rounded", "rou bol", "SF-Pro-Rounded-Bold"]),
            ("SF-Compact-Text-Light.otf", ["compact light"]),
            ("SF-Compact-Text-Regular.otf", ["text regular"]),
            ("SF-Pro-Display-ThinItalic.otf", ["display italic"]),
            ("Résumé_final.pdf", ["resume\tfin", " PDF  réSumé "])
        ]
        for (name, queries) in cases {
            for q in queries {
                XCTAssertTrue(SpotlightFileSearch.predicate(q).evaluate(with: [NSMetadataItemFSNameKey: name]), q)
                XCTAssertNotNil(FuzzyMatch.score(q, name), q)
            }
        }
        XCTAssertFalse(SpotlightFileSearch.predicate("compact rounded").evaluate(with: [NSMetadataItemFSNameKey: cases[0].0]))
        XCTAssertFalse(SpotlightFileSearch.predicate("sift").evaluate(with:
            [NSMetadataItemFSNameKey: "Sift.app", "kMDItemContentType": "com.apple.application-bundle"]))
    }
}

extension FileNamePredicateTests {
    func testRankingPrecedesLimit() {
        var hits = (0..<59).map { FileHit(path: "/f\($0)", name: "extra-plan-\($0)") }
        hits.append(FileHit(path: "/plan", name: "plan"))
        XCTAssertEqual(SearchRanking.orderedFiles(hits, query: "plan").first?.path, "/plan")
    }

    @MainActor
    func testIndexedFonts() throws {
        guard ProcessInfo.processInfo.environment["MACHUD_TEST_INDEXED_FONTS"] == "1" else {
            throw XCTSkip("Opt into the installed font probe with MACHUD_TEST_INDEXED_FONTS=1")
        }
        for (name, text, expected) in [
            ("SF-Pro-Rounded-Bold.otf", "SF-Pro-Rounded-Bold", true),
            ("SF-Pro-Rounded-Bold.otf", "rounded bold", true),
            ("SF-Pro-Rounded-Bold.otf", "bold rounded", true),
            ("SF-Pro-Rounded-Bold.otf", "rou bol", true),
            ("SF-Compact-Text-Light.otf", "compact light", true),
            ("SF-Compact-Text-Regular.otf", "text regular", true),
            ("SF-Pro-Display-ThinItalic.otf", "display italic", true),
            ("SF-Pro-Rounded-Bold.otf", "compact rounded", false)
        ] {
            let query = NSMetadataQuery()
            query.searchScopes = [URL(filePath: "/Library/Fonts")]
            query.predicate = SpotlightFileSearch.predicate(text)
            query.notificationBatchingInterval = 0.1
            XCTAssertTrue(query.start())
            defer { query.stop() }
            let end = Date().addingTimeInterval(3)
            while query.isGathering && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            XCTAssertFalse(query.isGathering)
            let found = (0..<query.resultCount).contains {
                (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemFSNameKey) as? String == name
            }
            XCTAssertEqual(found, expected, text)
        }
    }
}
