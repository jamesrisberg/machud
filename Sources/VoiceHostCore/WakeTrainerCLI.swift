import Darwin
import Foundation
import VoiceKit

/// Separate low-priority CLI mode for `MacHUDVoice --train-wake ...`.
///
/// Running Kokoro synthesis + MLX training in a short-lived `.utility` / `nice` child process
/// ensures all Kokoro + MLX Metal buffers are 100% reclaimed by macOS when training finishes
/// and cancellation (`SIGTERM`) never disturbs live dictation or the orb.
public enum WakeTrainerCLI {
    public struct Arguments: Equatable, Sendable {
        public var modelsRoot: URL
        public var phrase: String
        public var id: String?
        public var isPreset: Bool
        public var hiddenDim: Int
        public var pass1Epochs: Int
        public var pass2Epochs: Int

        public init(
            modelsRoot: URL,
            phrase: String,
            id: String? = nil,
            isPreset: Bool = false,
            hiddenDim: Int = CustomWakeTrainer.Configuration.standard.hiddenDim,
            pass1Epochs: Int = CustomWakeTrainer.Configuration.standard.pass1Epochs,
            pass2Epochs: Int = CustomWakeTrainer.Configuration.standard.pass2Epochs
        ) {
            self.modelsRoot = modelsRoot
            self.phrase = phrase
            self.id = id
            self.isPreset = isPreset
            self.hiddenDim = hiddenDim
            self.pass1Epochs = pass1Epochs
            self.pass2Epochs = pass2Epochs
        }
    }

    public struct Event: Codable, Equatable, Sendable {
        public var event: String
        public var phase: String?
        public var progress: Double?
        public var message: String?
        public var id: String?
        public var phrase: String?
        public var recommendedThreshold: Double?
        public var enrollmentCount: Int?
        public var error: String?

        public init(
            event: String,
            phase: String? = nil,
            progress: Double? = nil,
            message: String? = nil,
            id: String? = nil,
            phrase: String? = nil,
            recommendedThreshold: Double? = nil,
            enrollmentCount: Int? = nil,
            error: String? = nil
        ) {
            self.event = event
            self.phase = phase
            self.progress = progress
            self.message = message
            self.id = id
            self.phrase = phrase
            self.recommendedThreshold = recommendedThreshold
            self.enrollmentCount = enrollmentCount
            self.error = error
        }
    }

    public enum ParseError: LocalizedError, Equatable {
        case missingFlag(String)
        case invalidValue(flag: String, value: String)
        case unknownFlag(String)

        public var errorDescription: String? {
            switch self {
            case .missingFlag(let flag): return "Missing required argument \(flag)."
            case .invalidValue(let flag, let value): return "Invalid value '\(value)' for \(flag)."
            case .unknownFlag(let flag): return "Unknown argument \(flag)."
            }
        }
    }

    public static func isTrainerInvocation(_ arguments: [String]) -> Bool {
        arguments.contains("--train-wake")
    }

    /// Parses CLI arguments after the executable name (accepts either full `CommandLine.arguments`
    /// or just the flag slice).
    public static func parse(_ arguments: [String]) throws -> Arguments {
        var modelsRootPath: String?
        var phrase: String?
        var id: String?
        var isPreset = false
        var hiddenDim = CustomWakeTrainer.Configuration.standard.hiddenDim
        var pass1Epochs = CustomWakeTrainer.Configuration.standard.pass1Epochs
        var pass2Epochs = CustomWakeTrainer.Configuration.standard.pass2Epochs

        var index = 0
        if let first = arguments.first, !first.hasPrefix("-") {
            index = 1
        }
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--train-wake":
                index += 1
            case "--preset":
                isPreset = true
                index += 1
            case "--models-root":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--models-root") }
                modelsRootPath = arguments[index + 1]
                index += 2
            case "--phrase":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--phrase") }
                phrase = arguments[index + 1]
                index += 2
            case "--id":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--id") }
                id = arguments[index + 1]
                index += 2
            case "--hidden-dim":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--hidden-dim") }
                let raw = arguments[index + 1]
                guard let value = Int(raw), value >= 8, value <= 512 else {
                    throw ParseError.invalidValue(flag: "--hidden-dim", value: raw)
                }
                hiddenDim = value
                index += 2
            case "--pass1-epochs":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--pass1-epochs") }
                let raw = arguments[index + 1]
                guard let value = Int(raw), value >= 1, value <= 200 else {
                    throw ParseError.invalidValue(flag: "--pass1-epochs", value: raw)
                }
                pass1Epochs = value
                index += 2
            case "--pass2-epochs":
                guard index + 1 < arguments.count else { throw ParseError.missingFlag("--pass2-epochs") }
                let raw = arguments[index + 1]
                guard let value = Int(raw), value >= 1, value <= 200 else {
                    throw ParseError.invalidValue(flag: "--pass2-epochs", value: raw)
                }
                pass2Epochs = value
                index += 2
            default:
                throw ParseError.unknownFlag(arg)
            }
        }

        guard let modelsRootPath, !modelsRootPath.isEmpty else { throw ParseError.missingFlag("--models-root") }
        guard let phrase, !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ParseError.missingFlag("--phrase")
        }
        return Arguments(
            modelsRoot: URL(fileURLWithPath: modelsRootPath, isDirectory: true),
            phrase: phrase,
            id: id,
            isPreset: isPreset,
            hiddenDim: hiddenDim,
            pass1Epochs: pass1Epochs,
            pass2Epochs: pass2Epochs
        )
    }

    /// Encodes one progress/completion/error event as a single-line JSON string.
    public static func encodeEvent(_ event: Event) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(event),
              let line = String(data: data, encoding: .utf8) else {
            return #"{"event":"error","error":"failed to encode trainer event"}"#
        }
        return line
    }

    public static func decodeEvent(from line: String) -> Event? {
        guard let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Event.self, from: data)
    }

    private static let stdoutLock = NSLock()

    private static func emit(_ event: Event) {
        let line = encodeEvent(event) + "\n"
        stdoutLock.lock()
        if let data = line.data(using: .utf8) {
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
        fflush(stdout)
        stdoutLock.unlock()
    }

    /// Runs the low-priority training job to completion (or SIGTERM cancellation) and exits.
    public static func run(arguments: [String]) -> Never {
        // Lower CPU scheduling priority so training never starves live dictation or UI.
        setpriority(PRIO_PROCESS, 0, 10)

        let parsed: Arguments
        do {
            parsed = try parse(arguments)
        } catch {
            emit(Event(event: "error", error: error.localizedDescription))
            exit(2)
        }

        let kokoroDir = KokoroModels.directory(in: parsed.modelsRoot)
        guard ModelStore.isInstalled(KokoroModels.manifest, in: kokoroDir) else {
            emit(Event(event: "error", error: "Download the Kokoro voice model before training a wake word."))
            exit(1)
        }
        guard let featuresDir = WakeModels.resolvedFeaturesDirectory(in: parsed.modelsRoot) else {
            emit(Event(event: "error", error: "Download the wake feature models before training a wake word."))
            exit(1)
        }

        let store = CustomWakeStore(modelsRoot: parsed.modelsRoot)
        var config = CustomWakeTrainer.Configuration.standard
        config.hiddenDim = parsed.hiddenDim
        config.pass1Epochs = parsed.pass1Epochs
        config.pass2Epochs = parsed.pass2Epochs

        let doneSemaphore = DispatchSemaphore(value: 0)
        var exitCode: Int32 = 0

        let task = Task(priority: .utility) {
            do {
                let trainer = try CustomWakeTrainer(
                    kokoroDirectory: kokoroDir,
                    featuresDirectory: featuresDir,
                    store: store,
                    configuration: config
                )
                let record = try await trainer.train(
                    id: parsed.id,
                    phrase: parsed.phrase,
                    isPreset: parsed.isPreset
                ) { progress in
                    emit(Event(
                        event: "progress",
                        phase: progress.phase.rawValue,
                        progress: progress.progress,
                        message: progress.message
                    ))
                }
                emit(Event(
                    event: "done",
                    progress: 1.0,
                    message: "Wake word ready.",
                    id: record.id,
                    phrase: record.phrase,
                    recommendedThreshold: record.recommendedThreshold,
                    enrollmentCount: record.enrollmentCount
                ))
                exitCode = 0
            } catch is CancellationError {
                emit(Event(event: "error", error: "Training cancelled."))
                exitCode = 143
            } catch {
                emit(Event(event: "error", error: error.localizedDescription))
                exitCode = 1
            }
            doneSemaphore.signal()
        }

        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .utility))
        let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global(qos: .utility))
        sigTerm.setEventHandler { task.cancel() }
        sigInt.setEventHandler { task.cancel() }
        sigTerm.resume()
        sigInt.resume()

        // If launched by MacHUDVoice with a parent stdin FIFO pipe, cancel on EOF so a SIGKILL of
        // the parent never orphans a background trainer process. Ignores terminals and /dev/null.
        var stdinStat = stat()
        if fstat(STDIN_FILENO, &stdinStat) == 0, (stdinStat.st_mode & S_IFMT) == S_IFIFO {
            Thread.detachNewThread {
                var buf = [UInt8](repeating: 0, count: 64)
                while read(STDIN_FILENO, &buf, buf.count) > 0 {}
                task.cancel()
            }
        }

        doneSemaphore.wait()
        sigTerm.cancel()
        sigInt.cancel()
        exit(exitCode)
    }
}
