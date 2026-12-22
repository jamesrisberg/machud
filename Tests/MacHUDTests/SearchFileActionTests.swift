import AppKit
import XCTest
@testable import MacHUDCore

@MainActor
final class SearchFileActionTests: XCTestCase {
    func testTypingSelectionAndPreview() {
        let model = SearchModel(engine: SearchEngine(apps: FakeAppSource([]), counts: { [:] }, loadouts: { [] }))
        let row = SearchResult(kind: .file, id: #filePath, title: "fixture", subtitle: "", score: 1)
        model.present(query: "fi", results: [row])
        XCTAssertFalse(model.handle(.file(.space)))
        var actions: [SearchFileAction] = []
        model.fileAction = { actions.append($0); return nil }
        model.handle(.move(1))
        XCTAssertTrue(model.handle(.file(.space)))
        XCTAssertEqual(actions, [.preview])
        model.resumeTyping()
        XCTAssertFalse(model.handle(.file(.space)))
        XCTAssertTrue(model.handle(.file(.preview)))
        XCTAssertTrue(model.handle(.file(.copy)))
        XCTAssertEqual(actions, [.preview, .preview, .copy])
        XCTAssertNil(SearchKeys.command(keyCode: 8, characters: "c", modifiers: .command, composing: true))
        XCTAssertNil(SearchKeys.command(keyCode: 8, characters: "c", modifiers: .command, selectedText: true))
    }

    func testFileCopyUsesURLAndRejectsMissingPathBeforeClearing() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = URL(filePath: #filePath)
        XCTAssertTrue(SearchBar.copyFile(url, to: board))
        XCTAssertFalse(SearchBar.copyFile(url.appendingPathComponent("missing"), to: board))
        XCTAssertEqual((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, url)
    }
}
