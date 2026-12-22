import AppKit
import HUDKit

/// The modifier held with Return (or a ⌘-digit, which counts as ⌘).
enum SearchModifier: Equatable {
    case plain, option, shift, command
}

enum SearchFileAction: String { case space, preview, copy, expand }

/// A key the bar handles itself; every other key goes to the text field.
enum SearchCommand: Equatable {
    case file(SearchFileAction)
    case move(Int)
    case run(SearchModifier)
    /// ⌘1–⌘9: run that row (0-based).
    case runRow(Int)
    case close
}

/// What running a row does.
enum SearchAction: Equatable {
    enum LoadoutRun: Equatable { case apply, preview, clearAndApply }

    case launch(String)
    case openFile(String)
    case reveal(String)
    case loadout(String, LoadoutRun)
    case runCommand(appID: String, command: HUDCommand, input: String?)
    case runAppResult(appID: String, result: HUDSearchResult)
}

/// The bar's keys: ↑/↓ move the selection, Return runs it (its modifier picks how), ⌘1–9 run
/// that row, Esc closes (or backs out of inline input/confirm).
enum SearchKeys {
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let escape: UInt16 = 53
    static let up: UInt16 = 126
    static let down: UInt16 = 125

    /// The bar's command for a key; nil for a key the text field should get. While an input
    /// method is `composing` (the field editor has marked text) every key is the field's:
    /// Return commits the text, Esc cancels it, the arrows pick a candidate.
    static func command(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
                        composing: Bool = false, selectedText: Bool = false) -> SearchCommand? {
        guard !composing else { return nil }
        let mods = modifiers.intersection([.command, .option, .shift, .control])
        if mods == .command {
            switch characters?.lowercased() {
            case "c" where !selectedText: return .file(.copy)
            case "o": return .file(.expand)
            case "y": return .file(.preview)
            default: break
            }
        }
        switch keyCode {
        case 49 where mods.isEmpty: return .file(.space)
        case returnKey, enter:
            if mods.contains(.command) { return .run(.command) }
            if mods.contains(.option) { return .run(.option) }
            if mods.contains(.shift) { return .run(.shift) }
            return .run(.plain)
        case escape: return .close
        case up: return .move(-1)
        case down: return .move(1)
        default:
            guard mods == .command, let c = characters, c.count == 1, let n = Int(c), (1...9).contains(n) else { return nil }
            return .runRow(n - 1)
        }
    }

    /// Return on an app launches it (⌘ reveals it in Finder); on a file opens it (⌘ reveals);
    /// on a loadout applies it (⌥ previews, ⇧ clears first); on a command runs it; on an app
    /// search result opens it via `HUDSearchResult.request()`.
    static func action(for result: SearchResult, _ modifier: SearchModifier) -> SearchAction? {
        switch result.kind {
        case .app: return modifier == .command ? .reveal(result.id) : .launch(result.id)
        case .file: return modifier == .command ? .reveal(result.id) : .openFile(result.id)
        case .loadout:
            switch modifier {
            case .option: return .loadout(result.id, .preview)
            case .shift: return .loadout(result.id, .clearAndApply)
            case .plain, .command: return .loadout(result.id, .apply)
            }
        case .command:
            guard let target = result.commandTarget else { return nil }
            return .runCommand(appID: target.appID, command: target.command, input: nil)
        case .appResult:
            guard let payload = result.appResult else { return nil }
            return .runAppResult(appID: payload.appID, result: payload.result)
        }
    }
}
