import AppKit
import Carbon
import HUDKit

/// Reads known enabled macOS shortcuts from `com.apple.symbolichotkeys` (such as Spotlight's
/// ⌘Space) so MacHUD can surface and refuse clashes with them.
///
/// Carbon's `RegisterEventHotKey` succeeds even when another app holds a chord, so MacHUD
/// does not claim to detect arbitrary outside-app shortcuts — only family shortcuts and known
/// enabled macOS symbolic hotkeys.
enum SystemShortcuts {
    /// Well-known `AppleSymbolicHotKeys` IDs and their user-facing labels.
    static let knownLabels: [Int: String] = [
        64: "Show Spotlight search",
        65: "Show Finder search window",
        60: "Select previous input source",
        61: "Select next input source",
        28: "Save picture of screen as a file",
        29: "Copy picture of screen to clipboard",
        30: "Save picture of selected area as a file",
        31: "Copy picture of selected area to clipboard",
        184: "Screenshot and recording options",
        32: "Mission Control",
        33: "Application windows",
        36: "Show Desktop",
        79: "Move left a space",
        81: "Move right a space",
        118: "Switch to Desktop 1",
        119: "Switch to Desktop 2",
        120: "Switch to Desktop 3",
        121: "Switch to Desktop 4",
        122: "Switch to Desktop 5",
        123: "Switch to Desktop 6",
        124: "Switch to Desktop 7",
        125: "Switch to Desktop 8",
        126: "Switch to Desktop 9",
        127: "Switch to Desktop 10",
    ]

    /// Spotlight defaults to enabled on ⌘Space on a fresh macOS account when key 64 is absent.
    static let defaultSpotlight = HUDHotKey(key: "space", modifiers: ["command"]).canonical

    /// Reads the live `com.apple.symbolichotkeys` domain and returns enabled shortcuts keyed by
    /// canonical `HUDHotKey`. When the domain is absent (fresh macOS account), delegates to
    /// `parse(plist: [:])` so default Spotlight ⌘Space is still reported.
    static func current() -> [HUDHotKey: String] {
        parse(plist: Spaces.readDomain("com.apple.symbolichotkeys") ?? [:])
    }

    /// Parses a decoded `com.apple.symbolichotkeys` plist into enabled canonical chords → label.
    static func parse(plist: [String: Any]) -> [HUDHotKey: String] {
        let table = (plist["AppleSymbolicHotKeys"] as? [String: Any]) ?? plist
        var result: [HUDHotKey: String] = [:]

        // Spotlight (key 64) defaults to enabled on ⌘Space unless explicitly present and disabled.
        if table["64"] == nil {
            result[defaultSpotlight] = knownLabels[64] ?? "Show Spotlight search"
        }

        for (id, label) in knownLabels.sorted(by: { $0.key < $1.key }) {
            guard let shortcut = Spaces.shortcut(from: table, key: id), shortcut.enabled,
                  let chord = hotKey(from: shortcut) else { continue }
            result[chord] = label
        }
        return result
    }

    /// Converts a `Spaces.Shortcut` (virtual key code + NSEvent modifier mask) to a canonical
    /// `HUDHotKey`, or nil if the key code is not one `HUDHotKeyCenter` knows.
    static func hotKey(from shortcut: Spaces.Shortcut) -> HUDHotKey? {
        guard let keyName = keyName(for: shortcut.keyCode) else { return nil }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(shortcut.modifiers))
        var mods: [String] = []
        if flags.contains(.control) { mods.append("control") }
        if flags.contains(.option) { mods.append("option") }
        if flags.contains(.shift) { mods.append("shift") }
        if flags.contains(.command) { mods.append("command") }
        return HUDHotKey(key: keyName, modifiers: mods).canonical
    }

    /// Reverse mapping of `HUDHotKeyCenter.keyCode(for:)`.
    static func keyName(for keyCode: Int) -> String? {
        keyNames[keyCode]
    }

    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_Space: "space", kVK_Tab: "tab", kVK_Return: "return", kVK_Escape: "escape",
        kVK_Delete: "delete", kVK_UpArrow: "up", kVK_DownArrow: "down", kVK_LeftArrow: "left", kVK_RightArrow: "right",
        kVK_ANSI_Grave: "`", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_F1: "f1", kVK_F2: "f2", kVK_F3: "f3", kVK_F4: "f4", kVK_F5: "f5", kVK_F6: "f6",
        kVK_F7: "f7", kVK_F8: "f8", kVK_F9: "f9", kVK_F10: "f10", kVK_F11: "f11", kVK_F12: "f12",
    ]
}
