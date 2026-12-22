import Foundation
import HUDKit

/// What a search bar row is.
enum SearchKind: String, CaseIterable {
    case app, command, loadout, appResult, file

    /// The row's default caption.
    var label: String {
        switch self {
        case .app: "Application"
        case .command: "Command"
        case .loadout: "Loadout"
        case .appResult: "Result"
        case .file: "File"
        }
    }

    /// Between equal scores, apps come first, then commands, loadouts, app results, files.
    fileprivate var tieOrder: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// One discoverable manifest command offered in the search bar (`palette == true`).
struct CommandEntry: Equatable {
    var appID: String
    var appName: String
    var bundlePath: String
    var command: HUDCommand
    /// Effective shortcut display (e.g. `"⌃⌥S"`), or nil if unbound/disabled.
    var shortcutDisplay: String?
}

/// Target payload carried by a `.command` row or when entering inline input/confirm mode.
struct CommandTarget: Equatable {
    var appID: String
    var appName: String
    var bundlePath: String
    var command: HUDCommand
    var shortcutDisplay: String?

    init(appID: String, appName: String, bundlePath: String, command: HUDCommand, shortcutDisplay: String?) {
        self.appID = appID
        self.appName = appName
        self.bundlePath = bundlePath
        self.command = command
        self.shortcutDisplay = shortcutDisplay
    }

    init(entry: CommandEntry) {
        self.init(appID: entry.appID, appName: entry.appName, bundlePath: entry.bundlePath,
                  command: entry.command, shortcutDisplay: entry.shortcutDisplay)
    }
}

/// Target payload carried by an `.appResult` row from a running app's `search` verb.
struct AppResultPayload: Equatable {
    var appID: String
    var result: HUDSearchResult
}

/// One row of the search bar. `id` is what running it needs: the bundle or file path,
/// `<appID>/<commandID>`, the loadout's name, or `<appID>/<result.id>`.
struct SearchResult: Equatable, Identifiable {
    var kind: SearchKind
    var id: String
    var title: String
    var subtitle: String
    var score: Int
    /// Custom right-side caption (e.g. `"Snippet"`, `"Image"`, `"Pad"`); defaults to `kind.label`.
    var kindLabel: String? = nil
    /// Owning app's `.app` bundle path (for rendering the app's icon on command/appResult rows).
    var appBundlePath: String? = nil
    /// Effective shortcut badge shown on `.command` rows.
    var shortcutDisplay: String? = nil
    /// Absolute path of an image thumbnail (`.appResult` rows declaring `image`).
    var imagePath: String? = nil
    /// SF Symbol name (`.appResult` rows declaring `symbol`).
    var symbolName: String? = nil
    /// Command details for `.command` rows.
    var commandTarget: CommandTarget? = nil
    /// App result details for `.appResult` rows.
    var appResult: AppResultPayload? = nil
    /// 0-based order within the app's reply, used to preserve app order when scores tie or are absent.
    var sourceOrder: Int? = nil
    var matchedBy: [String] = []
    var excerpt: DocumentExcerpt?
    var documentVersion: DocumentVersion?
    var isSemantic: Bool { matchedBy.contains("meaning") || matchedBy.contains("identifier") }

    /// Unique across kinds.
    var key: String { "\(kind.rawValue):\(id)" }

    /// Caption shown on the right of the row.
    var displayKindLabel: String { kindLabel ?? kind.label }

    /// As `search query` reports it.
    var json: [String: Any] {
        var d: [String: Any] = ["kind": kind.rawValue, "id": id, "title": title, "subtitle": subtitle, "score": score]
        if !matchedBy.isEmpty { d["matchedBy"] = matchedBy }
        if let page = excerpt?.page { d["location"] = ["page": page] }
        if let kindLabel { d["kindLabel"] = kindLabel }
        if let shortcutDisplay, !shortcutDisplay.isEmpty { d["shortcut"] = shortcutDisplay }
        if let imagePath { d["image"] = imagePath }
        return d
    }
}

/// An application bundle the bar can launch. `name` is the name Finder shows; `fileName` is
/// the bundle's file name without `.app`, which may differ ("Code" is Visual Studio Code.app).
/// `countKey` is the path its launches are counted under (`AppIndex.canonical`).
/// `foundBySpotlight`: outside the app folders (a build folder's copy).
struct AppEntry: Equatable {
    var path: String
    var name: String
    var fileName: String
    var countKey: String
    var foundBySpotlight: Bool

    init(path: String, name: String, fileName: String, countKey: String? = nil, foundBySpotlight: Bool = false) {
        self.path = path
        self.name = name
        self.fileName = fileName
        self.countKey = countKey ?? path
        self.foundBySpotlight = foundBySpotlight
    }
}

/// A file Spotlight found by name or indexed text. `lastUsed` is when you last opened it, if ever.
struct FileHit: Equatable {
    var path: String
    var name: String
    var lastUsed: Date?
    var evidence: DocumentExcerpt?
    var version: DocumentVersion?

    init(path: String, name: String, lastUsed: Date? = nil) {
        self.path = path
        self.name = name
        self.lastUsed = lastUsed
    }
}

/// Turns each source's matches into scored rows and merges them into the bar's list: apps,
/// commands, loadouts and app-provided search results ranked together by score, then files below.
enum SearchRanking {
    /// Rows above the files.
    static let maxRanked = 8
    /// File rows.
    static let maxFiles = 5
    /// Neutral score assigned to app-provided results without an explicit `score` (0–1), so
    /// strong scored matches rank above them while unscored rows keep their app's exact order.
    static let unscoredAppResultScore = 450

    /// How much launching an app from the bar lifts it: more with every doubling of its count
    /// but always less than `FuzzyMatch.tierGap` (31 for one launch, 73 for 120, never 95).
    static func launchBoost(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        let doublings = log2(Double(count) + 1)
        return Int(95 * doublings / (doublings + 2))
    }

    /// Best first; equal scores keep their order.
    static func ranked(_ results: [SearchResult]) -> [SearchResult] {
        results.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element)
    }

    /// Of several copies of an app outside the app folders (builds, old checkouts), only the
    /// best-ranked shows: the one you launch most, else the first found. The apps in the app
    /// folders always show.
    static func apps(_ apps: [AppEntry], query: String, counts: [String: Int],
                     home: String = NSHomeDirectory()) -> [SearchResult] {
        let copies = Set(apps.filter(\.foundBySpotlight).map(\.path))
        var shownCopies = Set<String>()
        return ranked(apps.compactMap { app -> SearchResult? in
            let match = [FuzzyMatch.score(query, app.name), FuzzyMatch.score(query, app.fileName)].compactMap { $0 }.max()
            guard let match else { return nil }
            let folder = abbreviate((app.path as NSString).deletingLastPathComponent, home: home)
            return SearchResult(kind: .app, id: app.path, title: app.name, subtitle: folder,
                                score: match + launchBoost(counts[app.countKey] ?? 0))
        }).filter { r in !copies.contains(r.id) || shownCopies.insert(r.title).inserted }
    }

    /// Discovered app commands with `palette == true`, matched on title, `appName + title`,
    /// keywords, and app name (app-name-only matches are nudged slightly below an exact app hit).
    static func commands(_ entries: [CommandEntry], query: String) -> [SearchResult] {
        ranked(entries.compactMap { entry -> SearchResult? in
            guard entry.command.palette else { return nil }
            let titleScore = FuzzyMatch.score(query, entry.command.title)
            let combinedScore = FuzzyMatch.score(query, "\(entry.appName) \(entry.command.title)")
            let keywordScore = entry.command.keywords.compactMap { FuzzyMatch.score(query, $0) }.max()
            let appScore = FuzzyMatch.score(query, entry.appName).map { max(1, $0 - 60) }
            guard let best = [titleScore, combinedScore, keywordScore, appScore].compactMap({ $0 }).max() else {
                return nil
            }
            let subtitle: String
            if let help = entry.command.help, !help.isEmpty {
                subtitle = "\(entry.appName) · \(help)"
            } else {
                subtitle = entry.appName
            }
            let target = CommandTarget(entry: entry)
            return SearchResult(
                kind: .command,
                id: "\(entry.appID)/\(entry.command.id)",
                title: entry.command.title,
                subtitle: subtitle,
                score: best,
                appBundlePath: entry.bundlePath,
                shortcutDisplay: entry.shortcutDisplay,
                commandTarget: target)
        })
    }

    static func loadouts(_ names: [String], query: String) -> [SearchResult] {
        ranked(names.compactMap { name in
            FuzzyMatch.score(query, name).map { SearchResult(kind: .loadout, id: name, title: name, subtitle: "", score: $0) }
        })
    }

    /// App-provided search results (`search` verb). Rows with `score` (0–1) map onto 0...1000
    /// for cross-app ranking; rows without `score` get a uniform score and preserve app order.
    static func appResults(_ hits: [AppSearchHit]) -> [SearchResult] {
        hits.map { hit in
            let row = hit.result
            let score: Int
            if let s = row.score {
                score = Int((min(max(s, 0), 1) * 1000).rounded())
            } else {
                score = unscoredAppResultScore
            }
            let label: String
            if let rawKind = row.kind, !rawKind.isEmpty {
                label = rawKind.prefix(1).uppercased() + rawKind.dropFirst()
            } else {
                label = hit.provider.appName
            }
            let subtitle = row.subtitle ?? hit.provider.appName
            return SearchResult(
                kind: .appResult,
                id: "\(hit.provider.appID)/\(row.id)",
                title: row.title,
                subtitle: subtitle,
                score: score,
                kindLabel: label,
                appBundlePath: hit.provider.bundlePath,
                imagePath: row.image,
                symbolName: row.symbol,
                appResult: AppResultPayload(appID: hit.provider.appID, result: row),
                sourceOrder: hit.order)
        }
    }

    /// Rank the gathered window before applying the candidate or visible limit.
    static func orderedFiles(_ hits: [FileHit], query: String) -> [FileHit] {
        hits.compactMap { hit in FuzzyMatch.score(query, hit.name).map { (hit, $0) } }
            .sorted { lhs, rhs in
                let a = lhs.0, b = rhs.0
                if (a.lastUsed == nil) != (b.lastUsed == nil) { return a.lastUsed != nil }
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if let x = a.lastUsed, let y = b.lastUsed, x != y { return x > y }
                return a.path < b.path
            }.map(\.0)
    }

    static func files(_ hits: [FileHit], query: String, home: String = NSHomeDirectory(),
                      content: [FileHit] = []) -> [SearchResult] {
        var rows = orderedFiles(hits, query: query).map { hit in
            SearchResult(kind: .file, id: hit.path, title: hit.name,
                         subtitle: abbreviate((hit.path as NSString).deletingLastPathComponent, home: home),
                         score: FuzzyMatch.score(query, hit.name) ?? 0, matchedBy: ["name"])
        }
        var indexes: [String: Int] = [:]
        for (index, row) in rows.enumerated() { indexes[row.id] = index }
        for hit in content {
            if let index = indexes[hit.path] {
                if hit.evidence != nil || rows[index].excerpt == nil {
                    rows[index].excerpt = hit.evidence
                    rows[index].documentVersion = hit.version
                }
                if !rows[index].matchedBy.contains("content") { rows[index].matchedBy.append("content") }
            } else {
                indexes[hit.path] = rows.count
                let parent = abbreviate((hit.path as NSString).deletingLastPathComponent, home: home)
                rows.append(SearchResult(kind: .file, id: hit.path, title: hit.name,
                                         subtitle: "Matched document text · " + parent, score: 0,
                                         kindLabel: "Contents", matchedBy: ["content"], excerpt: hit.evidence,
                                         documentVersion: hit.version))
            }
        }
        return rows
    }

    static func merge(_ ranked: [SearchResult], files: [SearchResult]) -> [SearchResult] {
        let top = ranked.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if a.score != b.score { return a.score > b.score }
            if a.kind != b.kind { return a.kind.tieOrder < b.kind.tieOrder }
            // Preserve app-provided arrival order for equal/unscored app search results.
            if a.kind == .appResult { return lhs.offset < rhs.offset }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }.map(\.element)
        return Array(top.prefix(maxRanked)) + Array(files.prefix(maxFiles))
    }

    /// `path` with the home folder written as `~`.
    static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
