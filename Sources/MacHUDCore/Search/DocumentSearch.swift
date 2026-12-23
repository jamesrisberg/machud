import Foundation
import HUDFileSearch
import PDFKit

struct SearchRequest {
    enum Mode: String { case mixed, name, content, meaning }
    let mode: Mode
    let text: String
    var searchesNames: Bool { mode == .mixed || mode == .name }
    var searchesContent: Bool { (mode == .mixed || mode == .content) && text.count >= (mode == .mixed ? 3 : 1) }

    func snapshot(active: Bool) -> Bool { mode == .meaning || mode == .content || (searchesContent && active) }

    init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("meaning:") {
            mode = .meaning
            text = trimmed.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if trimmed.hasPrefix("mixed:") {
            mode = .mixed
            text = trimmed.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let prefix = ["in:", "name:"].first(where: { trimmed.hasPrefix($0) }) {
            mode = prefix == "in:" ? .content : .name
            text = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            mode = .mixed
            text = trimmed
        }
    }

    static func field(_ text: String, mode: Mode?) -> String {
        switch mode {
        case .name: "name: " + text
        case .content: "in: " + text
        case .meaning: "meaning: " + text
        case .mixed: "mixed: " + text
        case nil: text
        }
    }
}

/// User-selected, local directories. Store canonical paths so replacing a root with a link
/// cannot silently authorize a different tree.
struct DocumentScope: Codable, Equatable, Sendable {
    var enabled = false
    var roots: [String] = []
    var active: Bool { enabled && !roots.isEmpty }

    static func eligibleRoot(_ url: URL) -> Bool {
        guard url.isFileURL, url.path != "/", FileNameQuery.includes(url.path),
              url.resolvingSymlinksInPath().path == url.path,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey, .volumeIsLocalKey,
                                                              .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isReadable == true && values.volumeIsLocal == true &&
            values.isPackage != true
    }

    mutating func add(_ url: URL) throws {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        guard Self.eligibleRoot(root) else { throw CocoaError(.fileReadNoPermission) }
        if !roots.contains(root.path) { roots.append(root.path) }
        enabled = true
    }

    func allows(_ path: String) -> Bool {
        guard active, path.hasPrefix("/"), FileNameQuery.includes(path),
              roots.contains(where: { path.hasPrefix($0 + "/") }) else { return false }
        let url = URL(filePath: path)
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == path,
              !path.lowercased().contains(".app/"),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .isHiddenKey,
                                                              .volumeIsLocalKey, .ubiquitousItemDownloadingStatusKey]),
              values.isRegularFile == true, values.isReadable == true, values.isHidden != true,
              values.volumeIsLocal == true, values.ubiquitousItemDownloadingStatus != .notDownloaded else { return false }
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_flags & UInt32(SF_DATALESS)) == 0
    }
}

/// Bind a passage to a single revision, even when another file replaces the same path.
struct DocumentVersion: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ info: stat) {
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    static func at(_ path: String) -> Self? {
        var info = stat()
        return lstat(path, &info) == 0 ? Self(info) : nil
    }
}

struct DocumentExcerpt: Equatable, Sendable {
    let text: String
    let page: Int?

    /// Read through a no-follow descriptor. Never pull in remote placeholders or hand
    /// PDFKit a path that may have been exchanged after the scope check.
    static func read(_ url: URL, query: String, scope: DocumentScope, version: DocumentVersion? = nil) -> Self? {
        guard !Task.isCancelled else { return nil }
        let ext = url.pathExtension.lowercased()
        guard ["txt", "md", "markdown", "csv", "log", "pdf"].contains(ext), scope.allows(url.path) else { return nil }
        // Foundation abbreviates /private/var to /var even after resolving symlinks.
        guard let physical = realpath(url.path, nil) else { return nil }
        defer { free(physical) }
        let canonical = String(cString: physical)
        guard canonical == url.path || (["/var/", "/tmp/"].contains { url.path.hasPrefix($0) }
            && canonical == "/private" + url.path) else { return nil }
        let fd = open(physical, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, let opened = DocumentVersion(info), info.st_size > 0,
              version == nil || version == opened else { return nil }
        let pdf = ext == "pdf"
        let budget = (pdf ? 16 : 1) * 1024 * 1024
        guard !Task.isCancelled, !pdf || info.st_size <= budget,
              let data = try? file.read(upToCount: budget), !Task.isCancelled,
              fstat(fd, &info) == 0, DocumentVersion(info) == opened,
              DocumentVersion.at(url.path) == opened else { return nil }
        func excerpt(_ source: String, page: Int? = nil) -> Self? {
            var remaining = source.startIndex..<source.endIndex
            var match: Range<String.Index>?
            let identifier = query.contains(where: \.isNumber)
            while !remaining.isEmpty, !query.isEmpty, !Task.isCancelled,
                  let candidate = source.range(of: query, options: [.diacriticInsensitive, .caseInsensitive], range: remaining) {
                let before = candidate.lowerBound > source.startIndex ? source[source.index(before: candidate.lowerBound)] : nil
                let after = candidate.upperBound < source.endIndex ? source[candidate.upperBound] : nil
                if !identifier || ![before, after].compactMap({ $0 }).contains(where: { $0.isNumber || $0.isLetter }) {
                    match = candidate
                    break
                }
                remaining = candidate.upperBound..<source.endIndex
            }
            guard let range = match else { return nil }
            let start = source.index(range.lowerBound, offsetBy: -48, limitedBy: source.startIndex) ?? source.startIndex
            let text = source[start...].prefix(160).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Self(text: text, page: page)
        }
        if !pdf { return String(data: data, encoding: .utf8).flatMap { excerpt($0) } }
        guard let document = PDFDocument(data: data), !document.isLocked else { return nil }
        for i in 0..<min(24, document.pageCount) {
            if Task.isCancelled { return nil }
            if let text = document.page(at: i)?.string, let hit = excerpt(text, page: i + 1) { return hit }
        }
        return nil
    }
}

/// Each actor runs at most one synchronous reader across the UI and concurrent socket calls.
private actor DocumentReader {
    static let pair = [DocumentReader(), DocumentReader()]

    func check(_ hits: [FileHit], query: String, scope: DocumentScope) -> [FileHit] {
        var output: [FileHit] = []
        for (index, hit) in hits.enumerated() {
            if Task.isCancelled { break }
            var checked = hit
            if index < 10 {
                checked.evidence = DocumentExcerpt.read(URL(filePath: hit.path), query: query, scope: scope,
                                                        version: hit.version)
            }
            if hit.version == DocumentVersion.at(hit.path) { output.append(checked) }
        }
        return output
    }
}

@MainActor
final class DocumentSearch: FileSearching {
    let scope: () -> DocumentScope
    private let requests = NSHashTable<DocumentRequest>.weakObjects()
    init(scope: @escaping () -> DocumentScope) { self.scope = scope }

    func invalidate() {
        for request in requests.allObjects { request.finish("changed", []) }
    }

    static func predicate(_ text: String) -> NSPredicate {
        all(FileNameQuery.terms(text).map { NSPredicate(format: "%K CONTAINS[cd] %@", "kMDItemTextContent", $0) })
    }

    /// `NSMetadataQuery` raises an exception when it starts with a compound predicate of one
    /// part, so a single part stands alone.
    private nonisolated static func all(_ parts: [NSPredicate]) -> NSPredicate {
        parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    /// Matches only where a word starts, which Spotlight answers from its index in well under a
    /// tenth of the time `predicate` takes to look inside every word. Nil when the text holds a
    /// character `LIKE` reads as a pattern.
    nonisolated static func wordStartPredicate(_ text: String) -> NSPredicate? {
        let terms = FileNameQuery.terms(text)
        guard !terms.isEmpty, !text.contains(where: { "*?\\".contains($0) }) else { return nil }
        return all(terms.map { NSPredicate(format: "%K LIKE[cd] %@", "kMDItemTextContent", $0 + "*") })
    }

    /// The full query's hits, completed with the word-start hits it had not reached when it
    /// timed out.
    nonisolated static func completing(_ hits: [FileHit], outcome: String, with early: [FileHit], limit: Int) -> [FileHit] {
        guard outcome == "timeout" else { return hits }
        let found = Set(hits.map(\.path))
        return Array((hits + early.filter { !found.contains($0.path) }).prefix(limit))
    }

    func search(_ query: String, limit: Int, completion: @escaping ([FileHit]) -> Void) -> SearchCancellable {
        let current = scope()
        let request = DocumentRequest(completion)
        requests.add(request)
        request.work = Task { [weak request, scope] in
            let roots = await Task.detached(priority: .userInitiated) {
                current.roots.map { URL(filePath: $0) }.filter(DocumentScope.eligibleRoot)
            }.value
            guard let request, !Task.isCancelled else { return }
            guard current.active, !roots.isEmpty, scope() == current, !SearchEngine.isEmpty(query) else {
                request.finish("unavailable", [])
                return
            }
            let task = SpotlightFileSearch.Query(query: query, limit: limit, timeout: 1.5, roots: roots) {
                [weak request] found in
                guard let request else { return }
                let outcome = request.metadata?.outcome ?? "complete"
                let hits = Self.completing(found, outcome: outcome, with: request.early, limit: limit)
                request.wordStart?.cancel()
                request.work = Task { [weak request] in
                    guard !Task.isCancelled, current == scope() else { request?.finish("changed", []); return }
                    let allowed = await Task.detached(priority: .userInitiated) {
                        hits.compactMap { hit -> FileHit? in
                            guard current.allows(hit.path), let version = DocumentVersion.at(hit.path) else { return nil }
                            var safe = hit
                            safe.version = version
                            return safe
                        }
                    }.value
                    guard !Task.isCancelled, current == scope() else { request?.finish("changed", []); return }
                    // Keep validated paths available if a PDF takes the rest of the deadline.
                    request?.fallback = Self.ranked(allowed)
                    let checked = await withTaskGroup(of: [FileHit].self) { group in
                        for (i, reader) in DocumentReader.pair.enumerated() {
                            let batch = allowed.enumerated().compactMap { $0.offset % 2 == i ? $0.element : nil }
                            group.addTask { await reader.check(batch, query: query, scope: current) }
                        }
                        var all: [FileHit] = []
                        for await batch in group { all += batch }
                        return all
                    }
                    guard !Task.isCancelled, current == scope() else { request?.finish("changed", []); return }
                    request?.finish(outcome, Self.ranked(checked))
                }
            }
            request.metadata = task
            if let predicate = Self.wordStartPredicate(query) {
                let early = SpotlightFileSearch.Query(query: query, limit: limit, timeout: 1.5, roots: roots,
                                                      predicate: predicate) { [weak request] in request?.early = $0 }
                request.wordStart = early
                early.start()
            }
            task.start()
        }
        return request
    }

    static func ranked(_ hits: [FileHit]) -> [FileHit] {
        hits.sorted {
            if ($0.evidence == nil) != ($1.evidence == nil) { return $0.evidence != nil }
            let a = $0.lastUsed ?? .distantPast, b = $1.lastUsed ?? .distantPast
            return a == b ? $0.path < $1.path : a > b
        }
    }

    final class DocumentRequest: SearchCancellable {
        var fallback: [FileHit] = []
        /// Hits of the word-start query, for when the full one times out.
        var early: [FileHit] = []
        var wordStart: SearchCancellable?
        var metadata: SearchCancellable?
        var work: Task<Void, Never>?
        var outcome = "complete"
        private var reply: (([FileHit]) -> Void)?
        private var deadline: Timer?

        init(_ reply: @escaping ([FileHit]) -> Void, timeout: TimeInterval = 1.9) {
            self.reply = reply
            deadline = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.finish("timeout", self.fallback.filter { $0.version == nil || $0.version == DocumentVersion.at($0.path) })
                }
            }
        }

        func finish(_ outcome: String, _ hits: [FileHit]) {
            guard let reply else { return }
            self.outcome = outcome
            cancel()
            reply(hits)
        }

        func cancel() {
            reply = nil
            fallback = []
            deadline?.invalidate()
            wordStart?.cancel()
            early = []
            metadata?.cancel()
            work?.cancel()
        }
    }
}
