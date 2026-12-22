import Foundation
import HUDKit

/// Identifies a specific setting row or command on a settings page so selecting a search hit
/// can navigate to that page, scroll to the row, and highlight it.
struct SettingsHighlight: Equatable {
    var pageID: String
    /// Setting key (e.g. `"autosaveDelay"`), `"command:<id>"`, or shortcut id.
    var targetID: String
}

/// One searchable item across MacHUD and every discovered app's static manifest/schema.
struct SettingsSearchItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case setting
        case command
        case page
    }

    var id: String
    var kind: Kind
    var pageID: String
    var pageTitle: String
    var pageSymbol: String
    /// Setting key or `"command:<id>"` to scroll to and highlight; nil for a whole page.
    var targetKey: String?
    var title: String
    var subtitle: String
    var help: String?
    var keywords: [String]
}

/// Pure, static cross-app settings search index. Indexes MacHUD's schema, every discovered app's
/// static `bundleSchema` and `commands` (no app launches needed), plus static entries for Voice,
/// Brain, Search, Shortcuts, Loadouts, and Apps.
struct SettingsSearchIndex: Equatable {
    let items: [SettingsSearchItem]

    @MainActor
    static func build(
        sources: [SettingsSource],
        loadedForms: [String: SettingsForm] = [:],
        hasLoadouts: Bool,
        hasVoice: Bool,
        hasApps: Bool
    ) -> SettingsSearchIndex {
        var items: [SettingsSearchItem] = []

        // Built-in pages
        items.append(SettingsSearchItem(
            id: "page:machud", kind: .page, pageID: "machud", pageTitle: "General",
            pageSymbol: "slider.horizontal.3", targetKey: nil,
            title: "General", subtitle: "MacHUD Settings",
            help: "Snapping, layout, parking, tool dock, menu bar, and experimental settings.",
            keywords: ["machud", "general", "preferences", "snapping", "dock"]
        ))
        items.append(SettingsSearchItem(
            id: "page:\(ShortcutsTabModel.tabID)", kind: .page,
            pageID: ShortcutsTabModel.tabID, pageTitle: "Shortcuts",
            pageSymbol: "command", targetKey: nil,
            title: "Shortcuts", subtitle: "MacHUD & App Shortcuts",
            help: "View and customize keyboard shortcuts across MacHUD and every discovered app.",
            keywords: ["hotkeys", "keybindings", "keyboard", "shortcuts", "chords"]
        ))
        items.append(SettingsSearchItem(
            id: "page:\(SearchTabModel.tabID)", kind: .page,
            pageID: SearchTabModel.tabID, pageTitle: "Search",
            pageSymbol: "magnifyingglass", targetKey: nil,
            title: "Search", subtitle: "Search Bar & Sources",
            help: "Search bar shortcuts, document folders, experimental semantic search, app providers and commands.",
            keywords: ["search", "spotlight", "palette", "launcher", "command palette", "semantic search",
                       "meaning", "DigUp", "model", "indexing", "document contents", "experimental"]
        ))
        if hasLoadouts {
            items.append(SettingsSearchItem(
                id: "page:\(LoadoutsTabModel.tabID)", kind: .page,
                pageID: LoadoutsTabModel.tabID, pageTitle: "Loadouts",
                pageSymbol: "rectangle.3.group", targetKey: nil,
                title: "Loadouts", subtitle: "Window & HUD Arrangements",
                help: "Manage, preview, rename, duplicate, and set a startup loadout.",
                keywords: ["loadouts", "layouts", "windows", "startup", "workspaces"]
            ))
        }
        if hasVoice {
            items.append(contentsOf: voiceAndBrainItems())
        }
        if hasApps {
            items.append(SettingsSearchItem(
                id: "page:\(AppsTabModel.tabID)", kind: .page,
                pageID: AppsTabModel.tabID, pageTitle: "Apps",
                pageSymbol: "square.and.arrow.down", targetKey: nil,
                title: "Apps", subtitle: "MacHUD App Catalog",
                help: "Install, update, and remove MacHUD family apps.",
                keywords: ["catalog", "install", "updates", "apps", "bundled"]
            ))
        }

        // Settings & commands from every source (MacHUD + discovered apps, purely static when stopped)
        for source in sources {
            let isGeneral = source.id == "machud"
            let pageTitle = isGeneral ? "General" : source.title
            let pageSymbol = isGeneral ? "slider.horizontal.3" : source.symbol

            if !isGeneral {
                items.append(SettingsSearchItem(
                    id: "page:\(source.id)", kind: .page,
                    pageID: source.id, pageTitle: pageTitle, pageSymbol: pageSymbol,
                    targetKey: nil, title: source.title, subtitle: "App Settings",
                    help: nil, keywords: [source.id, source.title]
                ))
            }

            // Commands from static manifest
            for command in source.commands {
                var keywords = command.keywords + [command.id, source.title]
                if let action = command.action { keywords.append(action) }
                if let panel = command.panel { keywords.append(panel) }
                if let hotkey = command.hotkey { keywords.append(hotkey.display) }
                if command.trigger == .hold { keywords.append("hold") }
                if command.confirm { keywords.append("confirm") }
                items.append(SettingsSearchItem(
                    id: "command:\(source.id):\(command.id)",
                    kind: .command,
                    pageID: source.id,
                    pageTitle: pageTitle,
                    pageSymbol: pageSymbol,
                    targetKey: "command:\(command.id)",
                    title: command.title,
                    subtitle: "\(pageTitle) · Command",
                    help: command.help,
                    keywords: keywords
                ))
            }

            // Schema-driven settings (static bundleSchema, no launch required)
            var indexedKeys = Set<String>()
            if let schema = source.bundleSchema {
                for field in schema.settings {
                    indexedKeys.insert(field.key)
                    if isGeneral, let shortcutID = MacHUDSettings.hotKeyEntryIDs[field.key] {
                        // Legacy hotkey chord rows are hidden in General UI; route search hits to Shortcuts.
                        items.append(SettingsSearchItem(
                            id: "setting:\(ShortcutsTabModel.tabID):\(field.key)",
                            kind: .setting,
                            pageID: ShortcutsTabModel.tabID,
                            pageTitle: "Shortcuts",
                            pageSymbol: "command",
                            targetKey: shortcutID,
                            title: field.title,
                            subtitle: "Shortcuts · MacHUD",
                            help: field.help,
                            keywords: [field.key, shortcutID, "hotkey", "shortcut", "MacHUD"]
                        ))
                        continue
                    }
                    let groupTitle = field.group ?? pageTitle
                    var keywords = [field.key, groupTitle, pageTitle]
                    keywords += field.options.flatMap { [$0.title, $0.value] }
                    items.append(SettingsSearchItem(
                        id: "setting:\(source.id):\(field.key)",
                        kind: .setting,
                        pageID: source.id,
                        pageTitle: pageTitle,
                        pageSymbol: pageSymbol,
                        targetKey: field.key,
                        title: field.title,
                        subtitle: field.group.map { "\(pageTitle) · \($0)" } ?? pageTitle,
                        help: field.help,
                        keywords: keywords
                    ))
                }
            }

            // Any extra live rows reported by a running app without a schema entry
            if let form = loadedForms[source.id] {
                for section in form.sections {
                    for row in section.rows where !indexedKeys.contains(row.key) {
                        indexedKeys.insert(row.key)
                        let groupTitle = section.title
                        items.append(SettingsSearchItem(
                            id: "setting:\(source.id):\(row.key)",
                            kind: .setting,
                            pageID: source.id,
                            pageTitle: pageTitle,
                            pageSymbol: pageSymbol,
                            targetKey: row.key,
                            title: row.title,
                            subtitle: groupTitle.map { "\(pageTitle) · \($0)" } ?? pageTitle,
                            help: row.help,
                            keywords: [row.key, pageTitle, groupTitle ?? ""]
                        ))
                    }
                }
            }
        }

        return SettingsSearchIndex(items: items)
    }

    func search(_ query: String, limit: Int = 40) -> [SettingsSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let normalizedQuery = trimmed.lowercased()
        let tokens = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(item: SettingsSearchItem, score: Int, order: Int)] = []
        for (idx, item) in items.enumerated() {
            if let score = score(item, fullQuery: normalizedQuery, tokens: tokens) {
                scored.append((item, score, idx))
            }
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.order < b.order
        }
        return Array(scored.prefix(limit).map(\.item))
    }

    private func score(_ item: SettingsSearchItem, fullQuery: String, tokens: [String]) -> Int? {
        let title = item.title.lowercased()
        let page = item.pageTitle.lowercased()
        let subtitle = item.subtitle.lowercased()
        let target = (item.targetKey ?? "").lowercased()
        let help = (item.help ?? "").lowercased()
        let keywordText = item.keywords.joined(separator: " ").lowercased()
        let haystack = "\(title) \(page) \(subtitle) \(target) \(help) \(keywordText)"

        for token in tokens where !haystack.contains(token) {
            return nil
        }

        var score = 0
        if title == fullQuery {
            score += 1000
        } else if title.hasPrefix(fullQuery) {
            score += 850
        } else if target == fullQuery {
            score += 750
        } else if target.hasPrefix(fullQuery) {
            score += 600
        } else if title.contains(fullQuery) {
            score += 500
        } else if target.contains(fullQuery) {
            score += 450
        }

        for token in tokens {
            if title.hasPrefix(token) { score += 160 }
            else if wordMatch(token, in: title) { score += 130 }
            else if title.contains(token) { score += 90 }
            else if target.contains(token) { score += 80 }
            else if page.hasPrefix(token) { score += 60 }
            else if subtitle.contains(token) { score += 45 }
            else if keywordText.contains(token) { score += 35 }
            else if help.contains(token) { score += 20 }
        }

        // Slightly prefer concrete settings & commands over generic page entries when tied.
        switch item.kind {
        case .setting: score += 15
        case .command: score += 12
        case .page: break
        }
        return score
    }

    private func wordMatch(_ token: String, in text: String) -> Bool {
        text.split { !$0.isLetter && !$0.isNumber }.contains { $0.hasPrefix(token) }
    }

    /// Static entries for Voice and Brain so cross-app search reaches them without touching
    /// Voice tab internals or requiring the voice host to be running.
    @MainActor
    private static func voiceAndBrainItems() -> [SettingsSearchItem] {
        let voiceEntries: [(key: String, title: String, section: String, help: String, keywords: [String])] = [
            ("enabled", "Voice on", "Voice", "The fn key gestures, the orb and the wake word.", ["voice", "fn", "orb"]),
            ("keyMode", "fn key", "Voice", "Hold to dictate or tap to dictate.", ["dictation", "globe", "hold", "tap"]),
            ("agentGesture", "Talk to the agent with fn", "Voice", "Gesture for starting an agent request with fn.", ["agent", "fn"]),
            ("parakeet", "Speech model (Parakeet)", "Voice", "On-Mac speech-to-text model for dictation.", ["parakeet", "transcription", "stt"]),
            ("history", "Keep dictation history", "Dictation history", "Off, text only, or text and audio; share with SpeakFree.", ["recordings", "speakfree", "history"]),
            ("feedTranscripts", "Send dictations to the text feed", "Text feed", "Send dictation transcripts to apps with a text feed.", ["stash", "feed"]),
            ("handsFree.endOfTurn", "End of turn", "Hands-free", "Automatically send after a pause or manually on tap.", ["pause", "sensitivity", "microphone"]),
            ("voice.wakeWordEnabled", "Listen for the wake word", "Wake word", "Keeps the microphone open for the wake phrase.", ["wake", "hey", "microphone", "sensitivity"]),
            ("voice.wakeConfirm", "Confirm the wake phrase before listening", "Wake word", "Speech model verifies the wake phrase on this Mac.", ["confirm", "false wake"]),
            ("voice.replyVoice", "Reply voice", "Replies", "Kokoro (on this Mac), System voice, or Grok.", ["kokoro", "tts", "speak", "grok", "api key"]),
            ("voice.speakReplies", "Speak replies", "Replies", "Read agent replies aloud.", ["audio", "speech", "typed"]),
        ]
        let brainEntries: [(key: String, title: String, section: String, help: String, keywords: [String])] = [
            ("brainEnabled", "Brain on", "Brain", "Enable or disable the voice agent brain.", ["agent", "ai", "brain"]),
            ("brain.runtime", "Runtime", "Brain", "Choose Codex, Hermes, Claude, or a runtime plugin.", ["codex", "claude", "hermes", "runtime"]),
            ("brain.workspacePath", "Workspace", "Brain", "The folder the agent works in.", ["folder", "directory", "home"]),
            ("brain.assistantName", "Assistant name", "Brain", "Name used by the assistant.", ["name", "persona"]),
            ("brain.machudTools", "Let the brain use MacHUD", "MacHUD tools", "Expose MacHUD MCP tools and approval gating to the brain.", ["mcp", "tools", "approval"]),
            ("brain.nodePath", "Runtime executable paths", "Runtimes", "Custom node, codex, claude, or plugin executable paths.", ["node", "path", "executable"]),
        ]

        var out: [SettingsSearchItem] = [
            SettingsSearchItem(
                id: "page:\(VoiceSettingsModel.voiceTabID)", kind: .page,
                pageID: VoiceSettingsModel.voiceTabID, pageTitle: "Voice",
                pageSymbol: "mic", targetKey: nil,
                title: "Voice", subtitle: "Dictation, Wake Word & Replies",
                help: "Configure fn key dictation, wake word, speech models, and reply voice.",
                keywords: ["voice", "dictation", "mic", "microphone", "wake word", "kokoro", "parakeet"]
            ),
            SettingsSearchItem(
                id: "page:\(VoiceSettingsModel.brainTabID)", kind: .page,
                pageID: VoiceSettingsModel.brainTabID, pageTitle: "Brain",
                pageSymbol: "brain", targetKey: nil,
                title: "Brain", subtitle: "Agent Runtime & Workspace",
                help: "Configure the agent runtime, workspace folder, and MacHUD tools.",
                keywords: ["brain", "agent", "codex", "claude", "hermes", "mcp"]
            ),
        ]
        for entry in voiceEntries {
            out.append(SettingsSearchItem(
                id: "setting:\(VoiceSettingsModel.voiceTabID):\(entry.key)",
                kind: .setting,
                pageID: VoiceSettingsModel.voiceTabID,
                pageTitle: "Voice",
                pageSymbol: "mic",
                targetKey: entry.key,
                title: entry.title,
                subtitle: "Voice · \(entry.section)",
                help: entry.help,
                keywords: entry.keywords + [entry.key, entry.section]
            ))
        }
        for entry in brainEntries {
            out.append(SettingsSearchItem(
                id: "setting:\(VoiceSettingsModel.brainTabID):\(entry.key)",
                kind: .setting,
                pageID: VoiceSettingsModel.brainTabID,
                pageTitle: "Brain",
                pageSymbol: "brain",
                targetKey: entry.key,
                title: entry.title,
                subtitle: "Brain · \(entry.section)",
                help: entry.help,
                keywords: entry.keywords + [entry.key, entry.section]
            ))
        }
        return out
    }
}
