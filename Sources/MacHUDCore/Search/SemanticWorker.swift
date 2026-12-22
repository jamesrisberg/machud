import Foundation

/// Both DigUp services speak JSON lines over private pipes. EOF asks the child to stop
/// even if MacHUD exits. Never forward diagnostics or document text to the system log.
@MainActor
final class SemanticWorker {
    enum Role { case index, search }
    let role: Role
    private let child = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "machud.semantic.requests")
    private(set) var stopping = false
    private var deadline: Timer?
    var event: ([String: Any]) -> Void = { _ in }
    var exited: (Bool) -> Void = { _ in }
    private var failed = false

    init(role: Role) { self.role = role }

    func start(_ store: SemanticStorage, roots: [String]) throws {
        try store.validate()
        try SemanticAssets.verifyHelper(store.helper)
        guard !roots.isEmpty, roots.allSatisfy({ DocumentScope.eligibleRoot(URL(filePath: $0)) }) else {
            throw SemanticError("One or more folders are unavailable. Check your search folders.")
        }
        let command = role == .index ? ["index-service", "--backfill", "--prune", "--linger", "0"] :
            ["search-service", "--encoder-idle", "60"]
        child.executableURL = store.helper
        child.arguments = command + roots + ["--index", store.index.path, "--exclude", store.root.path,
            "--exclude", NSHomeDirectory() + "/Library"]
        child.currentDirectoryURL = store.root
        child.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": store.root.path,
                             "DIGUP_MODELS": store.assets.path, "CFFIXED_USER_HOME": store.root.path]
        child.qualityOfService = role == .index ? .utility : .userInitiated
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.run()
        resetDeadline()
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self, child] in
            var bytes = Data()
            var malformed = false
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                bytes.append(chunk)
                if bytes.count > 4 * 1024 * 1024 { malformed = true; break }
                while let end = bytes.firstIndex(of: 10) {
                    let record = bytes.prefix(upTo: end)
                    bytes.removeSubrange(...end)
                    guard let json = try? JSONSerialization.jsonObject(with: record) as? [String: Any] else {
                        malformed = true
                        break
                    }
                    DispatchQueue.main.async { self?.receive(json) }
                }
                if malformed { break }
            }
            if malformed && child.isRunning { child.terminate() }
            child.waitUntilExit()
            let success = !malformed && bytes.isEmpty && child.terminationStatus == 0
            DispatchQueue.main.async { self?.finish(success) }
        }
    }

    private func receive(_ message: [String: Any]) {
        guard !stopping else { return }
        resetDeadline()
        event(message)
    }

    private func finish(_ success: Bool) {
        deadline?.invalidate()
        exited(success && !failed)
    }

    private func resetDeadline() {
        deadline?.invalidate()
        deadline = Timer.scheduledTimer(withTimeInterval: role == .index ? 600 : 130, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop(failure: true) }
        }
    }

    func send(_ object: [String: Any]) throws {
        guard !stopping, child.isRunning else { throw SemanticError("The search helper stopped.") }
        var data = try JSONSerialization.data(withJSONObject: object)
        guard data.count < 32_768 else { throw SemanticError("Shorten the search text.") }
        data.append(10)
        let handle = input.fileHandleForWriting
        let line = data
        writer.async { [weak self] in
            do { try handle.write(contentsOf: line) }
            catch { DispatchQueue.main.async { self?.stop(failure: true) } }
        }
    }

    func stop(failure: Bool = false) {
        guard !stopping else { return }
        stopping = true
        failed = failure
        deadline?.invalidate()
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
        guard child.isRunning else { return }
        child.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [child] in
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }
}
