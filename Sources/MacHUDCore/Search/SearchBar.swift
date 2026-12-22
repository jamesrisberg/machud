import AppKit
import HUDKit

/// MacHUD's search bar: a keyable glass panel centred on the screen with the pointer, its text
/// field focused at once, that launches apps, runs app commands (with inline input and confirm),
/// opens files, applies loadouts, and opens app-provided search results. It never activates
/// MacHUD (a non-activating panel takes the keyboard without that), so the app you were in stays
/// frontmost. Closes on Esc, when it loses the keyboard, and before a row runs.
@MainActor
final class SearchBar: NSObject, SearchBarPresenting, NSWindowDelegate, NSTextFieldDelegate {
    let model: SearchModel
    private var window: SearchPanelWindow?
    private var content: SearchBarContentView?
    private let preview = SearchPreview()
    var pasteboard: () -> NSPasteboard = { .general }
    private(set) var session = 0
    var expand: (String, String?, @escaping (String?) -> Void) -> Void = { _, _, done in done("Sift is unavailable") }
    /// The top edge stays put as the rows come and go.
    private var top: CGFloat = 0

    init(model: SearchModel) {
        self.model = model
        super.init()
        model.fileAction = { [weak self] action in self?.performFileAction(action) }
        model.closePreview = { [weak self] in self?.preview.close() ?? false }
        model.refreshPreview = { [weak self] in
            guard let self, self.preview.isVisible else { return }
            if self.model.selected?.kind == .file { _ = self.showPreview() }
            else { _ = self.preview.close() }
        }
        model.onHide = { [weak self] in self?.hide() }
        model.onResultsChange = { [weak self] in self?.fitHeight() }
        model.onModeChange = { [weak self] in self?.syncFieldForMode() }
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var query: String { model.query }

    /// Opens the bar on the screen with the pointer, with `query` typed (empty when nil), or
    /// brings it back with that query if it is open.
    func show(query: String? = nil) { show(query: query, restoring: nil) }

    func show(query: String?, restoring path: String?) {
        session += 1
        model.engine.apps.refreshIfStale()
        let window = window ?? makeWindow()
        let text = query ?? ""
        model.setQuery(text, restoring: path)
        syncFieldForMode()
        if !window.isVisible { place(window) }
        fitHeight()
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(content?.field)
        content?.field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    /// Opens the bar directly at a `confirm` or `input` command (called when a user-bound
    /// shortcut fires for one).
    func show(command target: CommandTarget) {
        session += 1
        let window = window ?? makeWindow()
        model.openCommand(target)
        syncFieldForMode()
        if !window.isVisible { place(window) }
        fitHeight()
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        if case .input = model.mode {
            window.makeFirstResponder(content?.field)
            content?.field.currentEditor()?.selectedRange = NSRange(location: 0, length: 0)
        } else {
            window.makeFirstResponder(window)
        }
    }

    func hide() {
        session += 1
        guard let window, window.isVisible else { return }
        window.orderOut(nil)
        model.stop()
    }

    private func syncFieldForMode() {
        guard let content else { return }
        content.applyMode(model.mode, query: model.query, inputText: model.inputText)
        if let window, window.isVisible {
            switch model.mode {
            case .search:
                window.makeFirstResponder(content.field)
                let len = (model.query as NSString).length
                content.field.currentEditor()?.selectedRange = NSRange(location: len, length: 0)
            case .input:
                window.makeFirstResponder(content.field)
                let len = (model.inputText as NSString).length
                content.field.currentEditor()?.selectedRange = NSRange(location: len, length: 0)
            case .confirm:
                window.makeFirstResponder(window)
            }
        }
    }

    // MARK: Window

    private func makeWindow() -> SearchPanelWindow {
        let size = CGSize(width: SearchBarMetrics.width, height: SearchBarMetrics.maxHeight)
        let w = SearchPanelWindow(contentRect: CGRect(origin: .zero, size: size), keyable: true, level: .floating)
        // Over other floating HUD panels (the tool dock, sibling apps' panels).
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        w.identifier = NSUserInterfaceItemIdentifier("machud.search")
        w.isMovableByWindowBackground = false
        w.delegate = self
        w.onEdit = { [weak self] in self?.model.resumeTyping() }
        w.onCommand = { [weak self] command in self?.model.handle(command) ?? false }
        let glass = HUDGlassView(frame: CGRect(origin: .zero, size: size), style: .panel)
        glass.autoresizingMask = [.width, .height]
        let content = SearchBarContentView(model: model, frame: glass.bounds)
        content.autoresizingMask = [.width, .height]
        content.field.delegate = self
        w.field = content.field
        glass.addSubview(content)
        w.contentView = glass
        self.window = w
        self.content = content
        return w
    }

    /// Centred on the screen with the pointer, placed so the bar at its tallest is centred.
    private func place(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        top = visible.midY + SearchBarMetrics.maxHeight / 2
        window.setFrame(frame(rows: model.displayRowCount, centredIn: visible), display: false)
    }

    private func frame(rows: Int, centredIn visible: CGRect? = nil) -> CGRect {
        let height = SearchBarMetrics.height(rows: rows)
        let midX = visible?.midX ?? window?.frame.midX ?? 0
        return CGRect(x: (midX - SearchBarMetrics.width / 2).rounded(), y: top - height,
                      width: SearchBarMetrics.width, height: height)
    }

    private func fitHeight() {
        guard let window else { return }
        let target = frame(rows: model.displayRowCount)
        if target != window.frame { window.setFrame(target, display: window.isVisible) }
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    func controlTextDidChange(_ note: Notification) {
        guard let field = content?.field else { return }
        switch model.mode {
        case .search:
            model.setQuery(field.stringValue)
        case .input:
            model.setInputText(field.stringValue)
        case .confirm:
            break
        }
    }

    var selectedFile: String? { model.mode == .search && model.selected?.kind == .file ? model.selected?.id : nil }

    func expandSearch(done: @escaping (String?) -> Void) {
        guard isVisible, model.mode == .search, !model.request.text.isEmpty else { done("Enter a search first"); return }
        expand(query, selectedFile, done)
    }
    var previewVisible: Bool { preview.isVisible }

    static func copyFile(_ url: URL, to board: NSPasteboard) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        board.clearContents()
        return board.writeObjects([url as NSURL])
    }

    func performFileAction(_ action: SearchFileAction) -> String? {
        guard isVisible, model.mode == .search else { return "Open the search bar first" }
        if action == .expand {
            guard !SearchEngine.isEmpty(query) else { return "Enter a search first" }
            expandSearch { error in
                if let error { Toast.show("Could not open Sift", detail: error, seconds: 4) }
            }
            return nil
        }
        guard let path = selectedFile, let row = model.selected, model.validTarget(row) else { return "Select a file first" }
        if action == .copy {
            guard Self.copyFile(URL(filePath: path), to: pasteboard()) else { return "Could not copy the file" }
            Toast.show("File copied", seconds: 1)
            return nil
        }
        return preview.close() ? nil : showPreview()
    }

    private func showPreview() -> String? {
        guard let window, let path = selectedFile, let row = model.selected, model.validTarget(row),
              FileManager.default.fileExists(atPath: path) else {
            _ = preview.close()
            return "File unavailable"
        }
        model.pinSelection()
        preview.show(URL(filePath: path), page: row.excerpt?.page, beside: window)
        return nil
    }

    // MARK: Snapshot

    func writeSnapshot(to url: URL, query: String, results: [SearchResult]) throws {
        try SearchBarSnapshot.write(query: query, results: results, to: url)
    }
}

/// The bar's window: a HUD panel that gives the bar's keys (arrows, Return, ⌘1–9, Esc) to the
/// bar before the text field sees them, unless an input method is composing; every other key
/// edits the field.
final class SearchPanelWindow: HUDPanelWindow {
    weak var field: NSTextField?
    var onEdit: (() -> Void)?
    var onCommand: ((SearchCommand) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let field,
           field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { onEdit?() }
        if event.type == .keyDown,
           let command = SearchKeys.command(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                            modifiers: event.modifierFlags,
                                            composing: (firstResponder as? NSTextView)?.hasMarkedText() ?? false,
                                            selectedText: ((firstResponder as? NSTextView)?.selectedRange.length ?? 0) > 0),
           onCommand?(command) == true {
            return
        }
        super.sendEvent(event)
    }
}

/// Runs what the bar's rows do.
@MainActor
final class SearchPerformer {
    /// Applies, previews or clears and applies a loadout by name (the loadout menu's own paths).
    var loadout: (String, SearchAction.LoadoutRun) -> Void = { _, _ in }
    /// Sends a `HUDCommand.Request` (from a command or app search result) to an app with
    /// `yieldActivation`; calls `done` with the app's reply.
    var sendAppRequest: ((String, HUDCommand.Request, @escaping ([String: Any]) -> Void) -> Void)?

    func perform(_ action: SearchAction) {
        switch action {
        case .launch(let path):
            let url = URL(fileURLWithPath: path)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            // A running app is activated rather than launched again.
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                guard let error else { return }
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    Toast.show("Could not open \(url.deletingPathExtension().lastPathComponent)", detail: message, seconds: 4)
                }
            }
        case .openFile(let path):
            if !NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
                Toast.show("Could not open \((path as NSString).lastPathComponent)", seconds: 4)
            }
        case .reveal(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .loadout(let name, let run):
            loadout(name, run)
        case .runCommand(let appID, let command, let input):
            do {
                let request = try command.request(origin: .palette, input: input)
                sendAppRequest?(appID, request) { reply in
                    guard let problem = AppSearchClient.problem(in: reply) else { return }
                    Toast.show("\(command.title) failed", detail: problem, seconds: 4)
                }
            } catch {
                Toast.show("\(command.title) failed", detail: "\(error)", seconds: 4)
            }
        case .runAppResult(let appID, let result):
            do {
                let request = try result.request()
                sendAppRequest?(appID, request) { reply in
                    guard let problem = AppSearchClient.problem(in: reply) else { return }
                    Toast.show("Could not open \(result.title)", detail: problem, seconds: 4)
                }
            } catch {
                Toast.show("Could not open \(result.title)", detail: "\(error)", seconds: 4)
            }
        }
    }
}

/// The bar rendered offscreen, for review: in a window that is never ordered in, over a dark
/// stand-in for the glass (the live blur cannot render offscreen).
@MainActor
enum SearchBarSnapshot {
    static func render(query: String, results: [SearchResult], selection: Int = 0,
                       mode: SearchModel.Mode = .search, inputText: String = "") -> NSBitmapImageRep? {
        let model = SearchModel(engine: SearchEngine(apps: NoApps(), counts: { [:] }, loadouts: { [] },
                                                     commands: { [] }, appSearch: nil, files: nil))
        model.present(query: query, results: results, selection: selection, mode: mode, inputText: inputText)
        let size = CGSize(width: SearchBarMetrics.width, height: SearchBarMetrics.height(rows: model.displayRowCount))
        let host = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.appearance = NSAppearance(named: .darkAqua)
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor
        root.layer?.cornerRadius = SearchBarMetrics.cornerRadius
        root.appearance = NSAppearance(named: .darkAqua)
        let content = SearchBarContentView(model: model, frame: root.bounds)
        content.applyMode(mode, query: query, inputText: inputText)
        root.addSubview(content)
        host.contentView = root
        for _ in 0..<4 {
            root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: rep)
        host.contentView = nil
        host.close()
        return rep
    }

    @discardableResult
    static func write(query: String, results: [SearchResult], selection: Int = 0,
                      mode: SearchModel.Mode = .search, inputText: String = "", to url: URL) throws -> URL {
        guard let rep = render(query: query, results: results, selection: selection, mode: mode, inputText: inputText),
              let data = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    @MainActor
    private final class NoApps: AppSource {
        var apps: [AppEntry] { [] }
        func refreshIfStale() {}
    }
}
