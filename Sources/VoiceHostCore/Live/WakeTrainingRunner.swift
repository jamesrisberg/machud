import Foundation

/// Live state of an on-Mac custom wake-word training job.
struct WakeTrainingStatus: Codable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case idle
        case running
        case completed
        case failed
        case cancelled
    }

    var state: State = .idle
    var id: String?
    var phrase: String?
    var phase: String?
    var progress: Double = 0
    var message: String?
    var error: String?

    var isRunning: Bool { state == .running }

    var json: [String: Any] {
        var out: [String: Any] = [
            "state": state.rawValue,
            "progress": progress,
        ]
        if let id { out["id"] = id }
        if let phrase { out["phrase"] = phrase }
        if let phase { out["phase"] = phase }
        if let message { out["message"] = message }
        if let error { out["error"] = error }
        return out
    }
}

/// Runs custom wake-word training in the background and reports structured progress.
@MainActor
protocol WakeTrainingDriving: AnyObject {
    var status: WakeTrainingStatus { get }
    var onChange: ((WakeTrainingStatus) -> Void)? { get set }
    /// Starts training `phrase` (under `id`). Returns an error message if it could not start.
    func start(phrase: String, id: String, isPreset: Bool, modelsRoot: URL) -> String?
    func cancel()
}

/// Launches `MacHUDVoice --train-wake ...` as a separate low-priority child process (`.utility`
/// QoS + `nice`) and streams JSON-line progress events from its stdout.
@MainActor
final class SubprocessWakeTrainingRunner: WakeTrainingDriving {
    private(set) var status = WakeTrainingStatus() {
        didSet {
            guard status != oldValue else { return }
            onChange?(status)
        }
    }
    var onChange: ((WakeTrainingStatus) -> Void)?

    private final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func reset() {
            lock.lock()
            data.removeAll(keepingCapacity: false)
            lock.unlock()
        }

        func consume(_ chunk: Data) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            data.append(chunk)
            var lines: [String] = []
            let newline: UInt8 = 0x0A
            while let idx = data.firstIndex(of: newline) {
                let lineData = data[data.startIndex..<idx]
                data.removeSubrange(data.startIndex...idx)
                if let text = String(data: lineData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    lines.append(text)
                }
            }
            return lines
        }
    }

    private let executableURL: URL
    private var process: Process?
    private var outputPipe: Pipe?
    private var cancelRequested = false
    private var finishedEventSeen = false
    private let lineBuffer = LineBuffer()

    init(executableURL: URL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])) {
        self.executableURL = executableURL
    }

    func start(phrase: String, id: String, isPreset: Bool, modelsRoot: URL) -> String? {
        guard !status.isRunning else { return "Wake word training is already running." }
        let proc = Process()
        proc.executableURL = executableURL
        var args = [
            "--train-wake",
            "--models-root", modelsRoot.path,
            "--phrase", phrase,
            "--id", id,
        ]
        if isPreset { args.append("--preset") }
        proc.arguments = args
        proc.qualityOfService = .utility

        let pipe = Pipe()
        proc.standardOutput = pipe
        // Drain stderr so a verbose library warning can never stall the child on a full pipe.
        proc.standardError = FileHandle.nullDevice

        cancelRequested = false
        finishedEventSeen = false
        let lineBuffer = self.lineBuffer
        lineBuffer.reset()

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let lines = lineBuffer.consume(chunk)
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    for line in lines {
                        self?.handleLine(line)
                    }
                }
            }
        }

        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    self?.handleExit(process: finished)
                }
            }
        }

        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return "Could not start wake word trainer: \(error.localizedDescription)"
        }

        process = proc
        outputPipe = pipe
        status = WakeTrainingStatus(
            state: .running,
            id: id,
            phrase: phrase,
            phase: "preparing",
            progress: 0.01,
            message: "Starting training for “\(phrase)”…",
            error: nil
        )
        return nil
    }

    func cancel() {
        guard status.isRunning else { return }
        cancelRequested = true
        process?.terminate()
        var next = status
        next.state = .cancelled
        next.message = "Training cancelled."
        next.error = nil
        status = next
    }

    private func handleLine(_ line: String) {
        guard let event = WakeTrainerCLI.decodeEvent(from: line) else { return }
        switch event.event {
        case "progress":
            guard status.isRunning, !cancelRequested else { return }
            var next = status
            next.phase = event.phase ?? next.phase
            if let p = event.progress { next.progress = min(max(p, 0), 1) }
            if let m = event.message { next.message = m }
            status = next
        case "done":
            finishedEventSeen = true
            guard !cancelRequested else { return }
            status = WakeTrainingStatus(
                state: .completed,
                id: event.id ?? status.id,
                phrase: event.phrase ?? status.phrase,
                phase: "done",
                progress: 1.0,
                message: event.message ?? "Wake word ready.",
                error: nil
            )
        case "error":
            finishedEventSeen = true
            if cancelRequested {
                var next = status
                next.state = .cancelled
                next.message = "Training cancelled."
                next.error = nil
                status = next
            } else {
                var next = status
                next.state = .failed
                next.error = event.error ?? "Training failed."
                next.message = event.error ?? "Training failed."
                status = next
            }
        default:
            break
        }
    }

    private func handleExit(process finished: Process) {
        guard self.process === finished else { return }
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        if let remainder = try? outputPipe?.fileHandleForReading.readToEnd(), !remainder.isEmpty {
            let trailing = lineBuffer.consume(remainder)
            for line in trailing { handleLine(line) }
        }
        outputPipe = nil
        self.process = nil

        guard !finishedEventSeen else { return }
        if cancelRequested {
            if status.state != .cancelled {
                var next = status
                next.state = .cancelled
                next.message = "Training cancelled."
                status = next
            }
        } else if finished.terminationStatus == 0 {
            var next = status
            next.state = .completed
            next.progress = 1.0
            next.message = "Wake word ready."
            status = next
        } else {
            var next = status
            next.state = .failed
            next.error = "Wake word training exited with status \(finished.terminationStatus)."
            next.message = next.error
            status = next
        }
    }
}
