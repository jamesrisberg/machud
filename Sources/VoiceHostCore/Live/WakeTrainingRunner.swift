import Darwin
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
    /// Synchronously terminates any live worker during host shutdown (bounded wait + SIGKILL).
    func shutDownAndWait(timeout: TimeInterval)
}

extension WakeTrainingDriving {
    func shutDownAndWait(timeout: TimeInterval) {
        cancel()
    }
}

/// Launches `MacHUDVoice --train-wake ...` as a separate low-priority child process (`.utility`
/// QoS + `nice`) and streams JSON-line progress events from its stdout.
///
/// Supervision invariants:
/// - Each child owns its own bounded `LineBuffer` (64 KB cap per partial line) and pipe handles,
///   accessed strictly on a dedicated serial I/O queue so `readabilityHandler` and `terminationHandler`
///   never race.
/// - A parent stdin pipe is kept open for the lifetime of the child so a parent `SIGKILL` causes
///   immediate EOF cancellation in the worker.
/// - `cancel()` sends `SIGTERM`, escalates to `SIGKILL` after `killGracePeriod`, and blocks a new
///   `start()` from overlapping until the cancelled child has actually exited.
@MainActor
final class SubprocessWakeTrainingRunner: WakeTrainingDriving {
    typealias ArgumentBuilder = (_ phrase: String, _ id: String, _ isPreset: Bool, _ modelsRoot: URL) -> [String]

    /// Bounded per-process UTF-8 line accumulator; drops oversized unterminated chunks (>64 KB).
    final class LineBuffer: @unchecked Sendable {
        static let defaultMaxLineBytes = 65_536

        private let maxLineBytes: Int
        private var data = Data()
        private var droppingOversized = false

        init(maxLineBytes: Int = defaultMaxLineBytes) {
            self.maxLineBytes = maxLineBytes
        }

        func consume(_ chunk: Data) -> [String] {
            var lines: [String] = []
            let newline: UInt8 = 0x0A
            var cursor = chunk.startIndex
            while cursor < chunk.endIndex {
                if let nl = chunk[cursor...].firstIndex(of: newline) {
                    if droppingOversized {
                        droppingOversized = false
                        data.removeAll(keepingCapacity: false)
                    } else {
                        let part = chunk[cursor..<nl]
                        if data.count + part.count <= maxLineBytes {
                            data.append(part)
                            if let text = String(data: data, encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                                lines.append(text)
                            }
                        }
                        data.removeAll(keepingCapacity: false)
                    }
                    cursor = chunk.index(after: nl)
                } else {
                    let remainder = chunk[cursor...]
                    if !droppingOversized {
                        if data.count + remainder.count > maxLineBytes {
                            droppingOversized = true
                            data.removeAll(keepingCapacity: false)
                        } else {
                            data.append(remainder)
                        }
                    }
                    break
                }
            }
            return lines
        }

        func flushTrailing() -> [String] {
            defer {
                data.removeAll(keepingCapacity: false)
                droppingOversized = false
            }
            guard !droppingOversized, !data.isEmpty,
                  let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return [] }
            return [text]
        }
    }

    /// Thread-safe handle for one child process so `deinit` and `shutDownAndWait` can terminate
    /// safely without crossing `@MainActor` isolation boundaries.
    private final class ChildRun: @unchecked Sendable {
        let id = UUID()
        let process: Process
        let outputPipe: Pipe
        let stdinPipe: Pipe
        let lineBuffer: LineBuffer
        private let lock = NSLock()
        private var killTimer: DispatchWorkItem?
        private var closed = false
        /// Owned strictly by `ioQueue` to serialize reads, EOF draining, and source cancellation.
        var readSource: DispatchSourceRead?
        var ioClosed = false

        init(process: Process, outputPipe: Pipe, stdinPipe: Pipe, maxLineBytes: Int) {
            self.process = process
            self.outputPipe = outputPipe
            self.stdinPipe = stdinPipe
            self.lineBuffer = LineBuffer(maxLineBytes: maxLineBytes)
        }

        /// Drains all currently readable bytes from `outputPipe` using non-blocking POSIX `read`,
        /// avoiding Obj-C `NSException` on closed descriptors. Must be called strictly on `ioQueue`.
        func drainAvailableOnIOQueue(flushOnEOF: Bool) -> (lines: [String], hitEOF: Bool) {
            guard !ioClosed else { return ([], true) }
            let fd = outputPipe.fileHandleForReading.fileDescriptor
            guard fd >= 0 else {
                closeReadSourceOnIOQueue()
                return ([], true)
            }
            var lines: [String] = []
            var buf = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    lines.append(contentsOf: lineBuffer.consume(Data(bytes: buf, count: n)))
                } else if n == 0 {
                    if flushOnEOF { lines.append(contentsOf: lineBuffer.flushTrailing()) }
                    closeReadSourceOnIOQueue()
                    return (lines, true)
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return (lines, false)
                    }
                    if flushOnEOF { lines.append(contentsOf: lineBuffer.flushTrailing()) }
                    closeReadSourceOnIOQueue()
                    return (lines, true)
                }
            }
        }

        /// Cancels the read source (whose cancel handler closes `outputPipe.fileHandleForReading`).
        /// Must be called strictly on `ioQueue`.
        func closeReadSourceOnIOQueue() {
            guard !ioClosed else { return }
            ioClosed = true
            if let source = readSource {
                readSource = nil
                source.cancel()
            } else {
                try? outputPipe.fileHandleForReading.close()
            }
        }

        func requestTerminate(gracePeriod: TimeInterval) {
            lock.lock()
            let alreadyClosed = closed
            lock.unlock()
            guard !alreadyClosed else { return }

            closeStdin()
            if process.isRunning {
                process.terminate()
                let pid = process.processIdentifier
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.process.isRunning, pid > 0 {
                        kill(pid, SIGKILL)
                    }
                }
                lock.lock()
                killTimer?.cancel()
                killTimer = work
                lock.unlock()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + gracePeriod, execute: work)
            }
        }

        func terminateAndWait(timeout: TimeInterval) {
            closeStdin()
            guard process.isRunning else {
                markClosed()
                return
            }
            process.terminate()
            let deadline = Date().addingTimeInterval(max(0.05, timeout))
            while process.isRunning, Date() < deadline {
                usleep(10_000)
            }
            if process.isRunning, process.processIdentifier > 0 {
                kill(process.processIdentifier, SIGKILL)
                let killDeadline = Date().addingTimeInterval(0.5)
                while process.isRunning, Date() < killDeadline {
                    usleep(10_000)
                }
            }
            markClosed()
        }

        func markClosed() {
            lock.lock()
            closed = true
            killTimer?.cancel()
            killTimer = nil
            lock.unlock()
            closeStdin()
        }

        private func closeStdin() {
            try? stdinPipe.fileHandleForWriting.close()
        }
    }

    private final class LiveRunBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: ChildRun?

        func set(_ run: ChildRun?) {
            lock.lock()
            current = run
            lock.unlock()
        }

        func get() -> ChildRun? {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
    }

    private(set) var status = WakeTrainingStatus() {
        didSet {
            guard status != oldValue else { return }
            onChange?(status)
        }
    }
    var onChange: ((WakeTrainingStatus) -> Void)?

    private let executableURL: URL
    private let buildArguments: ArgumentBuilder
    private let killGracePeriod: TimeInterval
    private let maxLineBytes: Int
    private let ioQueue = DispatchQueue(label: "machud.wake-trainer.io", qos: .utility)
    private let liveRunBox = LiveRunBox()

    private var activeRun: ChildRun?
    private var cancelRequested = false
    private var finishedEventSeen = false

    nonisolated static func defaultArguments(phrase: String, id: String, isPreset: Bool, modelsRoot: URL) -> [String] {
        var args = [
            "--train-wake",
            "--models-root", modelsRoot.path,
            "--phrase", phrase,
            "--id", id,
        ]
        if isPreset { args.append("--preset") }
        return args
    }

    init(
        executableURL: URL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]),
        buildArguments: @escaping ArgumentBuilder = SubprocessWakeTrainingRunner.defaultArguments,
        killGracePeriod: TimeInterval = 2.0,
        maxLineBytes: Int = LineBuffer.defaultMaxLineBytes
    ) {
        self.executableURL = executableURL
        self.buildArguments = buildArguments
        self.killGracePeriod = killGracePeriod
        self.maxLineBytes = maxLineBytes
    }

    deinit {
        if let run = liveRunBox.get() {
            ioQueue.sync {
                run.closeReadSourceOnIOQueue()
            }
            run.terminateAndWait(timeout: 0.25)
        }
    }

    /// True while a child process is still alive (including one currently shutting down after cancel).
    var hasLiveProcess: Bool { activeRun != nil }

    func start(phrase: String, id: String, isPreset: Bool, modelsRoot: URL) -> String? {
        guard !status.isRunning else { return "Wake word training is already running." }
        if let activeRun, activeRun.process.isRunning {
            return "Previous wake word training is still shutting down. Try again in a moment."
        }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = buildArguments(phrase, id, isPreset, modelsRoot)
        proc.qualityOfService = .utility

        let outPipe = Pipe()
        let stdinPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardInput = stdinPipe
        // Drain stderr so library warnings never stall the child on a full pipe.
        proc.standardError = FileHandle.nullDevice

        let run = ChildRun(process: proc, outputPipe: outPipe, stdinPipe: stdinPipe, maxLineBytes: maxLineBytes)
        let ioQueue = self.ioQueue
        let runID = run.id

        let readHandle = outPipe.fileHandleForReading
        let readFD = readHandle.fileDescriptor
        let flags = fcntl(readFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(readFD, F_SETFL, flags | O_NONBLOCK)
        }
        let readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: ioQueue)
        readSource.setEventHandler { [weak self, weak run] in
            guard let run else { return }
            let (lines, _) = run.drainAvailableOnIOQueue(flushOnEOF: true)
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    for line in lines {
                        self?.handleLine(line, runID: runID)
                    }
                }
            }
        }
        readSource.setCancelHandler {
            try? readHandle.close()
        }
        ioQueue.sync {
            run.readSource = readSource
        }
        // Resume before `proc.run()` so `cancel()` on a launch error never touches a suspended source.
        readSource.resume()

        proc.terminationHandler = { [weak self, weak run] finished in
            ioQueue.async {
                var trailingLines: [String] = []
                if let run {
                    let (drained, hitEOF) = run.drainAvailableOnIOQueue(flushOnEOF: true)
                    trailingLines.append(contentsOf: drained)
                    if !hitEOF {
                        trailingLines.append(contentsOf: run.lineBuffer.flushTrailing())
                        run.closeReadSourceOnIOQueue()
                    }
                    run.markClosed()
                }
                let exitCode = finished.terminationStatus
                let linesCopy = trailingLines
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        self?.handleExit(runID: runID, exitCode: exitCode, trailingLines: linesCopy)
                    }
                }
            }
        }

        cancelRequested = false
        finishedEventSeen = false

        do {
            try proc.run()
        } catch {
            ioQueue.sync {
                run.closeReadSourceOnIOQueue()
            }
            try? stdinPipe.fileHandleForWriting.close()
            return "Could not start wake word trainer: \(error.localizedDescription)"
        }

        activeRun = run
        liveRunBox.set(run)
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
        guard status.isRunning || activeRun != nil else { return }
        cancelRequested = true
        activeRun?.requestTerminate(gracePeriod: killGracePeriod)
        if status.isRunning {
            var next = status
            next.state = .cancelled
            next.message = "Training cancelled."
            next.error = nil
            status = next
        }
    }

    func shutDownAndWait(timeout: TimeInterval) {
        cancelRequested = true
        guard let run = activeRun else { return }
        ioQueue.sync {
            run.closeReadSourceOnIOQueue()
        }
        run.terminateAndWait(timeout: timeout)
        activeRun = nil
        liveRunBox.set(nil)
    }

    private func handleLine(_ line: String, runID: UUID) {
        guard activeRun?.id == runID else { return }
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

    private func handleExit(runID: UUID, exitCode: Int32, trailingLines: [String]) {
        guard activeRun?.id == runID else { return }
        for line in trailingLines {
            handleLine(line, runID: runID)
        }
        activeRun = nil
        liveRunBox.set(nil)

        guard !finishedEventSeen else { return }
        if cancelRequested {
            if status.state != .cancelled {
                var next = status
                next.state = .cancelled
                next.message = "Training cancelled."
                next.error = nil
                status = next
            }
        } else if exitCode == 0 {
            var next = status
            next.state = .completed
            next.progress = 1.0
            next.message = "Wake word ready."
            status = next
        } else {
            var next = status
            next.state = .failed
            next.error = "Wake word training exited with status \(exitCode)."
            next.message = next.error
            status = next
        }
    }
}
