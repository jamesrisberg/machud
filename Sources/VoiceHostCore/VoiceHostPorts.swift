import BrainKit
import Foundation
import SpeakFreeLib
import VoiceKit

// The controller's collaborators. Each has a live implementation in `Live/` and a fake in the
// tests, so the controller's behavior is tested without a microphone, an event tap, a brain
// process or a speaker.

/// A take's progress, as the controller needs it.
enum DictationUpdate: Equatable {
    /// Capture is running for this destination.
    case recording(DictationDestination)
    case retargeted(DictationDestination)
    /// Microphone level, 0...1.
    case level(Double)
    /// The recorder stopped receiving usable input, or the signal returned.
    case audioStalled, audioRecovered
    /// Live-preview text; empty clears it.
    case partial(String)
    /// Capture ended; the take is being transcribed.
    case transcribing
    /// The take's text: typed at the cursor already, or returned for the caller. `transcript`
    /// is the words as spoken (punctuation and glossary applied, no styling), for the text feed.
    case finished(text: String, destination: DictationDestination, transcript: String)
    case failed(DictationFailure)
}

/// One dictation take at a time: capture, transcription and (for `.cursor`) delivery.
@MainActor
protocol DictationDriving: AnyObject {
    /// Updates for the take with this id, on the main actor.
    var onUpdate: ((UUID, DictationUpdate) -> Void)? { get set }
    /// True from start until the take's transcription begins.
    var isCapturing: Bool { get }
    func start(_ destination: DictationDestination) -> DictationStartOutcome
    func retarget(_ destination: DictationDestination)
    /// End the take and send it on.
    func stop()
    /// Throw the capturing take away.
    func cancel()
    /// Types `text` at the cursor (a take the agent could not take).
    func insert(_ text: String)
    /// Finished takes are kept (or not) as `history` says from now on.
    func setHistory(_ history: DictationHistorySettings?)
    /// The speech model may have been installed: use it from the next take.
    func prepareEngine()
}

extension DictationDriving {
    /// A capture path that writes no recordings keeps no history.
    func setHistory(_ history: DictationHistorySettings?) {}
    func prepareEngine() {}
}

/// The fn key's gestures (`KeyGestureRecognizer` intents), recognized with the configuration
/// the controller times its own gesture window with.
@MainActor
protocol VoiceKeySource: AnyObject {
    /// - Parameter onRelease: the key came up (reported before the recognizer handles it).
    func start(mode: KeyGestureRecognizer.Mode, configuration: KeyGestureRecognizer.Configuration,
               isSessionActive: @escaping () -> Bool,
               onIntent: @escaping (KeyGestureRecognizer.Intent) -> Void,
               onRelease: @escaping () -> Void)
    func stop()
}

/// The brain companion as the voice host sees it.
enum BrainHealth: Equatable {
    case stopped
    case starting
    /// Running; the client is not connected yet.
    case connecting
    /// Running with a connected client: turns can go to it.
    case ready
    /// Cannot start as configured (no workspace, no Node.js); the reason is user-facing.
    case unavailable(String)
    /// It exited and is being started again.
    case restarting(String)
    /// It kept failing and was given up on until the configuration changes.
    case failed(String)
}

/// The brain process and the client for it.
@MainActor
protocol BrainDriving: AnyObject {
    var onHealthChanged: ((BrainHealth) -> Void)? { get set }
    var onSnapshot: ((AgentSessionSnapshot) -> Void)? { get set }
    /// The companion that was running stopped or is restarting: any turn it was running is
    /// gone. A first start, or a start that never came up, is not a stop.
    var onStopped: (() -> Void)? { get set }
    /// Run the companion as configured; nil stops it. A change of runtime alone reaches the
    /// running companion without a restart.
    func configure(_ configuration: BrainServiceConfiguration?)
    func submit(_ text: String, requestId: String) async throws
    func approve(id: String, allow: Bool) async throws
    func cancel() async throws
}

/// Speaks a reply that arrives in pieces.
@MainActor
protocol ReplySpeaking: AnyObject {
    /// True while a sentence is speaking or queued.
    var isSpeaking: Bool { get }
    /// Everything appended and finished has been said (or speech failed).
    var onFinished: (() -> Void)? { get set }
    /// A chunk of the reply starts playing; its `rawRange` counts `Character`s of everything
    /// appended for the reply.
    var onChunkStarted: ((SpeechChunk) -> Void)? { get set }
    /// The speaker reports chunks as they play, so the card can follow it; a silent one does not.
    var reportsChunks: Bool { get }
    /// The voice for the next reply.
    func configure(_ voice: VoiceSettings)
    /// Gets the voice ready for a reply that is coming (loads the model); never plays.
    func warmUp()
    func append(_ text: String)
    func finish()
    func stop()
}

/// A downloadable model's state, as `models status` reports it.
struct VoiceModelStatus: Equatable, Sendable {
    var installed: Bool
    var downloading: Bool
    /// 0...1 while downloading; 1 once installed.
    var progress: Double
    /// The whole download's size.
    var bytes: Int64
    /// Why the last download failed, in words for the user.
    var error: String?
    /// The model's own id, where one family has several (Parakeet's English or multilingual).
    var id: String?
}

/// A downloadable model's files (the Kokoro reply voice, the Parakeet speech model, a wake model).
@MainActor
protocol VoiceModelProviding: AnyObject {
    var status: VoiceModelStatus { get }
    /// After every change of `status`.
    var onChange: (() -> Void)? { get set }
    /// Downloads and verifies the files; a download under way continues.
    func download()
}

/// A static model status adapter for locally trained wake models that are not downloaded.
@MainActor
final class StaticModelStatusStore: VoiceModelProviding {
    var status: VoiceModelStatus
    var onChange: (() -> Void)?

    init(status: VoiceModelStatus) {
        self.status = status
    }

    func download() {}
}

/// A wake phrase the host can listen for: the model that detects it and that model's files.
/// Built-in openWakeWord models are downloaded on request; `"Hey Computer"` ships as a bundled
/// Apache-2.0 preset (retrainable locally), and custom phrases are trained locally on this Mac
/// using Kokoro + MLX.
@MainActor
struct WakePhraseModel {
    enum Kind: String, Equatable, Sendable {
        /// Pre-trained openWakeWord model downloaded on request (e.g. Hey Jarvis).
        case builtIn
        /// Built-in Apache-2.0 preset bundled in VoiceKit and retrainable on this Mac (Hey Computer).
        case trainablePreset
        /// User-created custom phrase trained locally on this Mac.
        case custom
    }

    /// Recommended threshold for built-in openWakeWord classifiers (e.g. Hey Jarvis).
    static let builtInRecommendedThreshold: Double = 0.53
    /// Default recommended threshold for local MLX classifiers (Hey Computer and custom phrases).
    static let defaultCustomRecommendedThreshold: Double = 0.70

    /// The socket's id for it (`hey-jarvis`, `hey-computer`, or a custom slug).
    let id: String
    let phrase: String
    /// VoiceKit's manifest id (`openwakeword-hey-jarvis-v0.1`) or custom model id.
    let manifestID: String
    /// The model's licence as its manifest states it.
    let licence: String
    /// The terms in a few words, shown beside the phrase.
    let note: String
    /// False: the model is downloaded on request, never bundled.
    let redistributable: Bool
    let kind: Kind
    /// Number of local user enrolment WAV clips stored inside this model's folder.
    let enrollmentCount: Int
    /// Recommended detection threshold for locally trained models; nil for built-ins.
    let recommendedThreshold: Double?
    let store: VoiceModelProviding

    var canTrain: Bool { kind != .builtIn }
    var canDelete: Bool {
        switch kind {
        case .builtIn, .trainablePreset: return false
        case .custom: return true
        }
    }

    init(model: WakeModel, store: VoiceModelProviding) {
        self.init(id: Self.id(for: model.phrase), phrase: model.phrase, manifestID: model.manifest.id,
                  licence: model.manifest.licence, redistributable: model.manifest.redistributable,
                  recommendedThreshold: Self.builtInRecommendedThreshold, store: store)
    }

    init(id: String, phrase: String, manifestID: String, licence: String, redistributable: Bool,
         kind: Kind = .builtIn, enrollmentCount: Int = 0, recommendedThreshold: Double? = nil,
         note: String? = nil, store: VoiceModelProviding) {
        self.id = id
        self.phrase = phrase
        self.manifestID = manifestID
        self.licence = licence
        self.redistributable = redistributable
        self.kind = kind
        self.enrollmentCount = enrollmentCount
        self.recommendedThreshold = recommendedThreshold
        self.note = note ?? (redistributable
            ? "Downloaded when you ask."
            : "Personal, non-commercial use only. Downloaded when you ask, never bundled with MacHUD.")
        self.store = store
    }

    /// The pure Apache-2.0 `"Hey Computer"` preset bundled in VoiceKit (and retrainable locally on
    /// this Mac using Kokoro + MLX).
    static func trainablePreset(
        record: CustomWakeRecord?,
        weightsBytes: Int64,
        enrollmentCount: Int,
        isBundled: Bool = false,
        featuresInstalled: Bool = true
    ) -> WakePhraseModel {
        let installed = record?.trained == true
        let status = VoiceModelStatus(
            installed: installed, downloading: false, progress: installed ? 1 : 0, bytes: weightsBytes, error: nil
        )
        let sampleNote = enrollmentCount > 0
            ? " (\(enrollmentCount) voice sample\(enrollmentCount == 1 ? "" : "s"))"
            : ""
        let note: String
        if installed {
            if isBundled {
                note = featuresInstalled
                    ? "Built-in Apache-2.0 preset (Kokoro + MLX)\(sampleNote). Ready to use, or retrain with your voice."
                    : "Built-in Apache-2.0 preset (Kokoro + MLX)\(sampleNote). Download wake features (2.4 MB) to listen."
            } else {
                note = featuresInstalled
                    ? "Trained locally on this Mac using Kokoro and MLX\(sampleNote)."
                    : "Trained locally on this Mac\(sampleNote). Download wake features (2.4 MB) to listen."
            }
        } else {
            note = "Permitted-licence preset trained locally on this Mac using Kokoro and MLX."
        }
        return WakePhraseModel(
            id: WakeModels.heyComputerID,
            phrase: WakeModels.heyComputerPhrase,
            manifestID: WakeModels.heyComputerID,
            licence: "Apache-2.0 (Kokoro-82M + local MLX classifier)",
            redistributable: true,
            kind: .trainablePreset,
            enrollmentCount: enrollmentCount,
            recommendedThreshold: record?.recommendedThreshold ?? Self.defaultCustomRecommendedThreshold,
            note: note,
            store: StaticModelStatusStore(status: status)
        )
    }

    /// A user-created custom wake phrase stored in `CustomWakeStore`.
    static func custom(record: CustomWakeRecord, weightsBytes: Int64, featuresInstalled: Bool = true) -> WakePhraseModel {
        let status = VoiceModelStatus(
            installed: record.trained, downloading: false, progress: record.trained ? 1 : 0,
            bytes: weightsBytes, error: nil
        )
        let sampleNote = record.enrollmentCount > 0
            ? " (\(record.enrollmentCount) voice sample\(record.enrollmentCount == 1 ? "" : "s"))"
            : ""
        let note: String
        if record.trained {
            note = featuresInstalled
                ? "Custom phrase trained locally on this Mac\(sampleNote)."
                : "Custom phrase trained locally on this Mac\(sampleNote). Download wake features (2.4 MB) to listen."
        } else {
            note = "Custom phrase ready to train on this Mac\(sampleNote)."
        }
        return WakePhraseModel(
            id: record.id,
            phrase: record.phrase,
            manifestID: record.id,
            licence: "Custom (trained locally on this Mac)",
            redistributable: true,
            kind: .custom,
            enrollmentCount: record.enrollmentCount,
            recommendedThreshold: record.recommendedThreshold,
            note: note,
            store: StaticModelStatusStore(status: status)
        )
    }

    /// "Hey Jarvis" → `hey-jarvis`.
    static func id(for phrase: String) -> String {
        TriggerPhrase.normalize(phrase).replacingOccurrences(of: " ", with: "-")
    }

    /// `models status`'s entry for it.
    var json: [String: Any] {
        let status = store.status
        var entry: [String: Any] = [
            "id": id, "phrase": phrase, "manifestId": manifestID, "licence": licence, "note": note,
            "redistributable": redistributable, "installed": status.installed,
            "downloading": status.downloading, "progress": status.progress, "bytes": status.bytes,
            "kind": kind.rawValue, "canTrain": canTrain, "canDelete": canDelete,
            "enrollmentCount": enrollmentCount,
        ]
        if let recommendedThreshold { entry["recommendedThreshold"] = recommendedThreshold }
        if let error = status.error { entry["error"] = error }
        return entry
    }

    func matches(phrase other: String) -> Bool {
        TriggerPhrase.normalize(other) == TriggerPhrase.normalize(phrase)
    }
}

/// The wake word listener: one per wake model and settings, kept while it is stopped.
@MainActor
protocol WakeDriving: AnyObject {
    /// A detection, and whether it came from the listener running now (false: it was on its way
    /// when its listener was stopped or replaced). The listener stays quiet until re-armed or
    /// started again.
    var onWake: ((WakeDetection, _ current: Bool) -> Void)? { get set }
    var onListeningChanged: ((Bool) -> Void)? { get set }
    /// Listening could not start or stopped by itself. Nothing reports it again until the next
    /// start.
    var onProblem: ((WakeFailure) -> Void)? { get set }
    /// Listen for `settings.wakePhrase`: the listener kept for the same model, threshold and
    /// frames starts again (also after it failed), other settings replace it.
    func start(_ settings: VoiceSettings)
    /// Stops listening (the microphone closes); the listener is kept for the next `start`.
    func stop()
    /// Listens again after a wake that started nothing, dropping what it hears for `quietFor`
    /// seconds. Nothing happens while it is stopped.
    func rearm(quietFor: TimeInterval)
}

/// Why the words of a wake could not be had.
enum WakeConfirmFailure: Error, Equatable {
    /// No speech model is installed.
    case noModel
    /// The speech model is installed and not loaded yet.
    case loading
    /// The speech model failed on the audio.
    case failed
}

/// Transcribes the audio a wake handed over, on this Mac, so the host can confirm the phrase.
@MainActor
protocol WakeConfirming: AnyObject {
    /// The words in `audio` (16 kHz mono), or why they cannot be had, given once on the main actor.
    /// On a false wake `audio` is speech in the room nobody meant for the assistant: it is used for
    /// this and let go, never kept, written, logged or sent, and so are the words.
    func transcribe(_ audio: [Float], completion: @escaping @MainActor (Result<String, WakeConfirmFailure>) -> Void)
}

/// Why the wake listener could not start or stopped by itself.
struct WakeFailure: Equatable {
    /// In words for the user.
    var reason: String
    /// Starting it again as it is may work: the audio stopped, the microphone was refused or the
    /// detector fell behind. False for a phrase without a model or a model that will not load,
    /// which only a model or settings change fixes.
    var retryable: Bool
}

/// MacHUD's `agent-sessions` broker (`sessions` on MacHUD's control socket).
protocol SessionOpening: Sendable {
    /// Shows the session in the first running provider (MacHUD launches one if none runs);
    /// the provider app's name, or why not.
    func open(id: String) async -> Result<String, SessionOpenError>
    /// The app sessions open in: the first running provider, else the first installed one.
    func providerName() async -> String?
}

struct SessionOpenError: Error, Equatable {
    let message: String
}

/// MacHUD's `text-feed` broker (`feed add` on MacHUD's control socket), which hands text to the
/// apps that keep a feed (Stash's history). Fire-and-forget: never blocks or fails a take.
protocol TextFeeding: Sendable {
    /// `source` is a short label ("Dictation", "Agent").
    func add(text: String, source: String, title: String?)
}

/// Runs work on the main actor after a delay (a manual clock in tests).
typealias VoiceScheduler = (TimeInterval, @escaping @Sendable @MainActor () -> Void) -> Void

let mainQueueScheduler: VoiceScheduler = { delay, work in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
}

/// MacHUD's installed apps and loadouts, for the brain's host context.
protocol MacHUDStatusReading: Sendable {
    /// Nil when MacHUD does not answer.
    func snapshot() async -> MacHUDSnapshot?
}
