import BrainKit
import Foundation
import VoiceKit
import XCTest
@testable import VoiceHostCore

@MainActor
private final class FakeWakeTrainingRunner: WakeTrainingDriving {
    var status = WakeTrainingStatus() {
        didSet { onChange?(status) }
    }
    var onChange: ((WakeTrainingStatus) -> Void)?
    var started: [(phrase: String, id: String, isPreset: Bool, modelsRoot: URL)] = []
    var cancels = 0
    var startFailure: String?

    func start(phrase: String, id: String, isPreset: Bool, modelsRoot: URL) -> String? {
        if let startFailure { return startFailure }
        guard !status.isRunning else { return "Wake word training is already running." }
        started.append((phrase, id, isPreset, modelsRoot))
        status = WakeTrainingStatus(
            state: .running,
            id: id,
            phrase: phrase,
            phase: "preparing",
            progress: 0.05,
            message: "Starting training for “\(phrase)”…",
            error: nil
        )
        return nil
    }

    func cancel() {
        cancels += 1
        guard status.isRunning else { return }
        var next = status
        next.state = .cancelled
        next.message = "Training cancelled."
        status = next
    }

    func emitProgress(phase: String, progress: Double, message: String) {
        var next = status
        next.phase = phase
        next.progress = progress
        next.message = message
        status = next
    }

    func complete(id: String, phrase: String) {
        status = WakeTrainingStatus(
            state: .completed,
            id: id,
            phrase: phrase,
            phase: "done",
            progress: 1.0,
            message: "Wake word ready.",
            error: nil
        )
    }
}

private actor StubWakeEngine: WakeScoringEngine {
    func reset() async throws {}
    func score(_ frame: [Float]) async throws -> Float { 0 }
}

@MainActor
private final class StubWakeAudioSource: WakeAudioSource {
    var onSamples: (([Float]) -> Void)?
    var started = 0
    var stopped = 0

    func start() async throws { started += 1 }
    func stop() { stopped += 1 }
}

@MainActor
final class CustomWakeHostTests: XCTestCase {
    private var root: URL!
    private var modelsRoot: URL!
    private var trainer: FakeWakeTrainingRunner!
    private var kokoro: FakeModels!
    private var features: FakeModels!
    private var jarvis: FakeModels!
    private var coordinator: CustomWakeCoordinator!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-wake-host-\(UUID().uuidString)")
        modelsRoot = root.appendingPathComponent("Models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsRoot, withIntermediateDirectories: true)
        trainer = FakeWakeTrainingRunner()
        kokoro = FakeModels.wake(installed: true)
        features = FakeModels.wake(installed: true)
        jarvis = FakeModels.wake(installed: false)
        coordinator = CustomWakeCoordinator(
            modelsRoot: modelsRoot,
            builtInModels: [WakePhraseModel(model: WakeModels.heyJarvis, store: jarvis)],
            trainer: trainer,
            isKokoroInstalled: { [unowned self] in self.kokoro.status.installed },
            isFeaturesInstalled: { [unowned self] in self.features.status.installed }
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeTinyWeights(id: String, phrase: String, isPreset: Bool = false) throws -> CustomWakeRecord {
        let store = CustomWakeStore(modelsRoot: modelsRoot)
        let weights = try WakeMLPWeights(
            phrase: phrase,
            inputDim: 4,
            hiddenDim: 2,
            recommendedThreshold: 0.72,
            fc1Weight: [Float](repeating: 0.1, count: 8),
            fc1Bias: [0, 0],
            ln1Weight: [1, 1],
            ln1Bias: [0, 0],
            fc2Weight: [Float](repeating: 0.1, count: 4),
            fc2Bias: [0, 0],
            ln2Weight: [1, 1],
            ln2Bias: [0, 0],
            fc3Weight: [0.5, 0.5],
            fc3Bias: 0
        )
        return try store.saveTrainedModel(id: id, phrase: phrase, isPreset: isPreset, weights: weights)
    }

    private func writeSampleWAV(name: String = "clip.wav") throws -> URL {
        let url = root.appendingPathComponent(name)
        let samples = (0..<8_000).map { Float(sin(Double($0) * 0.05)) * 0.2 }
        try CustomWakeStore.encodePCM16WAV(samples).write(to: url)
        return url
    }

    // MARK: - WakeTrainerCLI parsing & events

    func testTrainerCLIArgumentParsing() throws {
        XCTAssertTrue(WakeTrainerCLI.isTrainerInvocation(["MacHUDVoice", "--train-wake", "--phrase", "Hey Lantern"]))
        XCTAssertFalse(WakeTrainerCLI.isTrainerInvocation(["MacHUDVoice"]))

        let parsed = try WakeTrainerCLI.parse([
            "/Applications/MacHUD.app/Contents/Helpers/MacHUDVoice",
            "--train-wake",
            "--models-root", "/tmp/models",
            "--phrase", "Hey Computer",
            "--id", "hey-computer",
            "--preset",
            "--hidden-dim", "32",
            "--pass1-epochs", "10",
            "--pass2-epochs", "8",
        ])
        XCTAssertEqual(parsed.modelsRoot.path, "/tmp/models")
        XCTAssertEqual(parsed.phrase, "Hey Computer")
        XCTAssertEqual(parsed.id, "hey-computer")
        XCTAssertTrue(parsed.isPreset)
        XCTAssertEqual(parsed.hiddenDim, 32)
        XCTAssertEqual(parsed.pass1Epochs, 10)
        XCTAssertEqual(parsed.pass2Epochs, 8)

        XCTAssertThrowsError(try WakeTrainerCLI.parse(["--train-wake", "--phrase", "Hey Lantern"]))
        XCTAssertThrowsError(try WakeTrainerCLI.parse(["--train-wake", "--models-root", "/tmp"]))
        XCTAssertThrowsError(try WakeTrainerCLI.parse(["--train-wake", "--models-root", "/tmp", "--phrase", "Hi", "--bogus"]))
    }

    func testTrainerCLIEventRoundTrip() {
        let progress = WakeTrainerCLI.Event(
            event: "progress",
            phase: "trainingModel",
            progress: 0.75,
            message: "Training classifier…"
        )
        let line = WakeTrainerCLI.encodeEvent(progress)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(WakeTrainerCLI.decodeEvent(from: line), progress)

        let done = WakeTrainerCLI.Event(
            event: "done",
            progress: 1.0,
            message: "Wake word ready.",
            id: "hey-lantern",
            phrase: "Hey Lantern",
            recommendedThreshold: 0.70,
            enrollmentCount: 3
        )
        XCTAssertEqual(WakeTrainerCLI.decodeEvent(from: WakeTrainerCLI.encodeEvent(done)), done)
    }

    // MARK: - Socket verbs & coordinator

    func testWakeStatusAdviceTrainCancelEnrollmentAndDelete() throws {
        let controller = VoiceHostController(
            settings: VoiceHostSettings(),
            dictation: FakeDictation(),
            keys: nil,
            brain: nil,
            speaker: nil,
            wake: nil,
            wakeModels: coordinator.allWakeModels(),
            brainStateRoot: root,
            schedule: { _, _ in }
        )
        coordinator.onModelsChanged = { [weak controller] updated, reload in
            controller?.updateWakeModels(updated, reloadActive: reload)
        }
        coordinator.onTrainingChanged = { [weak controller] status in
            controller?.wakeTrainingChanged(status)
        }
        controller.start()

        let commands = VoiceHostCommands(
            controller: controller,
            store: VoiceHostSettingsStore(directory: root),
            secrets: InMemoryVoiceSecretStore(),
            version: "0.6.3",
            models: ["kokoro": kokoro, "wake-features": features],
            customWake: coordinator
        )

        // 1. Status lists Hey Computer (bundled trainablePreset) + Hey Jarvis (builtIn)
        let status = commands.handle("wake", ["action": "status"])
        XCTAssertEqual(status["ok"] as? Bool, true)
        let models = try XCTUnwrap(status["models"] as? [[String: Any]])
        XCTAssertEqual(models.map { $0["id"] as? String }, ["hey-computer", "hey-jarvis"])
        XCTAssertEqual(models[0]["kind"] as? String, "trainablePreset")
        XCTAssertEqual(models[0]["canTrain"] as? Bool, true)
        XCTAssertEqual(models[0]["canDelete"] as? Bool, false)
        XCTAssertEqual(models[0]["installed"] as? Bool, true)
        XCTAssertGreaterThan((models[0]["bytes"] as? NSNumber)?.int64Value ?? 0, 100_000)
        XCTAssertEqual(models[1]["kind"] as? String, "builtIn")
        XCTAssertEqual(models[1]["canTrain"] as? Bool, false)

        // When wake-features isn't downloaded yet, prerequisite state surfaces clearly while
        // Hey Computer weights remain bundled & installed.
        features.update { $0.installed = false }
        let statusNoFeatures = commands.handle("wake", ["action": "status"])
        let prereqsNoFeatures = try XCTUnwrap(statusNoFeatures["prerequisites"] as? [String: Any])
        XCTAssertEqual(prereqsNoFeatures["featuresInstalled"] as? Bool, false)
        let modelsNoFeatures = try XCTUnwrap(statusNoFeatures["models"] as? [[String: Any]])
        XCTAssertEqual(modelsNoFeatures[0]["installed"] as? Bool, true)
        XCTAssertTrue((modelsNoFeatures[0]["note"] as? String ?? "").contains("wake features"))
        features.update { $0.installed = true }

        // Downloading hey-computer is refused with helpful guidance.
        let dlPreset = commands.handle("models", ["action": "download", "id": "hey-computer"])
        XCTAssertEqual(dlPreset["ok"] as? Bool, false)
        XCTAssertTrue((dlPreset["error"] as? String ?? "").contains("wake train"))

        // 2. Advice warns on short phrases and approves multi-syllable phrases
        let shortAdvice = commands.handle("wake", ["action": "advice", "phrase": "Hey"])
        XCTAssertEqual(shortAdvice["severity"] as? String, "warning")
        XCTAssertFalse((shortAdvice["warnings"] as? [String] ?? []).isEmpty)

        let goodAdvice = commands.handle("wake", ["action": "advice", "phrase": "Hey Lantern"])
        XCTAssertEqual(goodAdvice["severity"] as? String, "ok")
        XCTAssertEqual(goodAdvice["id"] as? String, "hey-lantern")

        // 3. Add enrollment clip + guard against private dictation recordings folder
        let sampleURL = try writeSampleWAV()
        let added = commands.handle("wake", [
            "action": "add-enrollment",
            "phrase": "Hey Lantern",
            "path": sampleURL.path,
        ])
        XCTAssertEqual(added["ok"] as? Bool, true, "\(added)")
        XCTAssertEqual(added["enrollmentCount"] as? Int, 1)

        let speakFreePath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/speakfree/recordings/sample.wav").path
        let refusedPrivate = commands.handle("wake", [
            "action": "add-enrollment",
            "phrase": "Hey Lantern",
            "path": speakFreePath,
        ])
        XCTAssertEqual(refusedPrivate["ok"] as? Bool, false)
        XCTAssertTrue((refusedPrivate["error"] as? String ?? "").contains("Private dictation"))

        // 4. Missing prerequisites refuse training
        kokoro.update { $0.installed = false }
        let noKokoro = commands.handle("wake", ["action": "train", "phrase": "Hey Lantern"])
        XCTAssertEqual(noKokoro["ok"] as? Bool, false)
        XCTAssertTrue((noKokoro["error"] as? String ?? "").contains("Kokoro"))
        kokoro.update { $0.installed = true }

        features.update { $0.installed = false }
        let noFeatures = commands.handle("wake", ["action": "train", "phrase": "Hey Lantern"])
        XCTAssertEqual(noFeatures["ok"] as? Bool, false)
        XCTAssertTrue((noFeatures["error"] as? String ?? "").contains("feature"))
        features.update { $0.installed = true }

        // 5. Train + cancel
        let started = commands.handle("wake", ["action": "train", "phrase": "Hey Lantern"])
        XCTAssertEqual(started["ok"] as? Bool, true, "\(started)")
        XCTAssertEqual(trainer.started.last?.id, "hey-lantern")
        XCTAssertEqual(trainer.started.last?.isPreset, false)

        let secondWhileRunning = commands.handle("wake", ["action": "train", "phrase": "Hey Computer"])
        XCTAssertEqual(secondWhileRunning["ok"] as? Bool, false)

        let cancelled = commands.handle("wake", ["action": "cancel"])
        XCTAssertEqual(cancelled["ok"] as? Bool, true)
        XCTAssertEqual((cancelled["training"] as? [String: Any])?["state"] as? String, "cancelled")

        // 6. Train again, write weights, complete -> model becomes installed
        let restarted = commands.handle("wake", ["action": "train", "phrase": "Hey Lantern"])
        XCTAssertEqual(restarted["ok"] as? Bool, true)
        _ = try writeTinyWeights(id: "hey-lantern", phrase: "Hey Lantern")
        trainer.complete(id: "hey-lantern", phrase: "Hey Lantern")

        let lantern = controller.wakeModels.first { $0.id == "hey-lantern" }
        XCTAssertEqual(lantern?.store.status.installed, true)
        XCTAssertEqual(lantern?.enrollmentCount, 1)

        // 7. Delete recordings keeps trained weights intact
        let deletedClips = commands.handle("wake", ["action": "delete-recordings", "id": "hey-lantern"])
        XCTAssertEqual(deletedClips["ok"] as? Bool, true)
        XCTAssertEqual(deletedClips["enrollmentCount"] as? Int, 0)
        let afterClipDelete = controller.wakeModels.first { $0.id == "hey-lantern" }
        XCTAssertEqual(afterClipDelete?.store.status.installed, true, "weights must survive deleting recordings")
        XCTAssertEqual(afterClipDelete?.enrollmentCount, 0)

        // 8. Delete custom model removes it; deleting built-in hey-jarvis or preset hey-computer is refused
        let refusedBuiltIn = commands.handle("wake", ["action": "delete", "id": "hey-jarvis"])
        XCTAssertEqual(refusedBuiltIn["ok"] as? Bool, false)

        let refusedPreset = commands.handle("wake", ["action": "delete", "id": "hey-computer"])
        XCTAssertEqual(refusedPreset["ok"] as? Bool, false)
        XCTAssertTrue((refusedPreset["error"] as? String ?? "").contains("cannot be deleted"))

        let deletedModel = commands.handle("wake", ["action": "delete", "id": "hey-lantern"])
        XCTAssertEqual(deletedModel["ok"] as? Bool, true)
        XCTAssertNil(controller.wakeModels.first { $0.id == "hey-lantern" })
    }

    func testRecommendedThresholdAutoAppliesWhenSwitchingWakePhrasesAndAllowsManualOverride() throws {
        _ = try writeTinyWeights(id: "hey-lantern", phrase: "Hey Lantern")
        let controller = VoiceHostController(
            settings: VoiceHostSettings(),
            dictation: FakeDictation(),
            keys: nil,
            brain: nil,
            speaker: nil,
            wake: nil,
            wakeModels: coordinator.allWakeModels(),
            brainStateRoot: root,
            schedule: { _, _ in }
        )
        controller.start()
        let commands = VoiceHostCommands(
            controller: controller,
            store: VoiceHostSettingsStore(directory: root),
            secrets: InMemoryVoiceSecretStore(),
            version: "0.6.3",
            models: ["kokoro": kokoro, "wake-features": features],
            customWake: coordinator
        )

        // Single-source-of-truth helper reports calibrated threshold for each model kind.
        XCTAssertEqual(coordinator.recommendedThreshold(forWakeWordID: "hey-jarvis") ?? -1, 0.53, accuracy: 1e-6)
        XCTAssertEqual(coordinator.recommendedThreshold(forWakeWordID: "hey-computer") ?? -1, 0.70, accuracy: 1e-6)
        XCTAssertEqual(coordinator.recommendedThreshold(forWakeWordID: "hey-lantern") ?? -1, 0.72, accuracy: 1e-6)
        XCTAssertNil(coordinator.recommendedThreshold(forWakeWordID: "unknown-phrase"))

        // 1. `wake select` switches phrase and applies recommended threshold.
        let selectJarvis = commands.handle("wake", ["action": "select", "id": "hey-jarvis"])
        XCTAssertEqual(selectJarvis["ok"] as? Bool, true, "\(selectJarvis)")
        XCTAssertEqual(controller.settings.voice.wakePhrase, "Hey Jarvis")
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.53, accuracy: 1e-6)

        let selectComputer = commands.handle("wake", ["action": "select", "id": "hey-computer"])
        XCTAssertEqual(selectComputer["ok"] as? Bool, true, "\(selectComputer)")
        XCTAssertEqual(controller.settings.voice.wakePhrase, "Hey Computer")
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.70, accuracy: 1e-6)

        let selectCustom = commands.handle("wake", ["action": "select", "phrase": "Hey Lantern"])
        XCTAssertEqual(selectCustom["ok"] as? Bool, true, "\(selectCustom)")
        XCTAssertEqual(controller.settings.voice.wakePhrase, "Hey Lantern")
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.72, accuracy: 1e-6)

        let selectUnknown = commands.handle("wake", ["action": "select", "id": "nope"])
        XCTAssertEqual(selectUnknown["ok"] as? Bool, false)

        // 2. Manual Sensitivity adjustment on the same phrase is preserved.
        let manualAdjust = commands.handle("settings", [
            "action": "set",
            "settings": #"{"voice":{"wakePhrase":"Hey Lantern","wakeThreshold":0.61}}"#,
        ])
        XCTAssertEqual(manualAdjust["ok"] as? Bool, true)
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.61, accuracy: 1e-6)

        // 3. `settings set` switching phrase without changing threshold auto-applies target's recommended threshold.
        let switchViaSettings = commands.handle("settings", [
            "action": "set",
            "settings": #"{"voice":{"wakePhrase":"Hey Jarvis","wakeThreshold":0.61}}"#,
        ])
        XCTAssertEqual(switchViaSettings["ok"] as? Bool, true)
        XCTAssertEqual(controller.settings.voice.wakePhrase, "Hey Jarvis")
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.53, accuracy: 1e-6)

        // 4. Explicit threshold supplied alongside a phrase switch is respected.
        let explicitSwitch = commands.handle("settings", [
            "action": "set",
            "settings": #"{"voice":{"wakePhrase":"Hey Computer","wakeThreshold":0.65}}"#,
        ])
        XCTAssertEqual(explicitSwitch["ok"] as? Bool, true)
        XCTAssertEqual(controller.settings.voice.wakePhrase, "Hey Computer")
        XCTAssertEqual(controller.settings.voice.wakeThreshold, 0.65, accuracy: 1e-6)
    }

    // MARK: - WakeWordListener + Stage-2 Parakeet Confirmation

    func testWakeWordListenerLoadsCustomModelAndRetrainingReloadsRevision() throws {
        let featuresDir = root.appendingPathComponent("features", isDirectory: true)
        try FileManager.default.createDirectory(at: featuresDir, withIntermediateDirectories: true)

        var featuresAvailable = false
        var builtRecords: [(record: CustomWakeRecord, weightsURL: URL)] = []
        var problems: [WakeFailure] = []
        let source = StubWakeAudioSource()

        let listener = WakeWordListener(
            modelsRoot: modelsRoot,
            makeCustomDetector: { record, _, weightsURL in
                builtRecords.append((record, weightsURL))
                return InProcessWakeDetector(engine: StubWakeEngine(), phrase: record.phrase, model: record.id)
            },
            makeSource: { source },
            resolveFeatures: { _ in featuresAvailable ? featuresDir : nil }
        )
        listener.onProblem = { problems.append($0) }

        var settings = VoiceSettings()
        settings.wakeWordEnabled = true
        settings.wakePhrase = "Hey Computer"

        // Bundled Hey Computer without wake-features installed surfaces a clear prerequisite message.
        listener.start(settings)
        XCTAssertEqual(problems.last?.reason, "Download the wake feature models to use “Hey Computer”.")
        XCTAssertEqual(problems.last?.retryable, false)
        XCTAssertTrue(builtRecords.isEmpty)

        // Once wake-features are present, bundled Hey Computer loads immediately with zero training.
        featuresAvailable = true
        listener.start(settings)
        XCTAssertEqual(builtRecords.count, 1)
        XCTAssertEqual(builtRecords.last?.record.id, "hey-computer")
        XCTAssertTrue(builtRecords.last?.weightsURL.path.contains(CustomWakeStore.resourceBundleName) == true)

        // Retraining writes a local override -> listener reloads with local weights.
        _ = try writeTinyWeights(id: WakeModels.heyComputerID, phrase: "Hey Computer", isPreset: true)
        listener.start(settings)
        XCTAssertEqual(builtRecords.count, 2, "local override must replace bundled preset")
        XCTAssertEqual(builtRecords.last?.weightsURL, CustomWakeStore(modelsRoot: modelsRoot).weightsURL(forID: WakeModels.heyComputerID))

        // Retraining again updates updatedAt -> listener rebuilds with fresh weights.
        Thread.sleep(forTimeInterval: 0.02)
        _ = try writeTinyWeights(id: WakeModels.heyComputerID, phrase: "Hey Computer", isPreset: true)
        listener.start(settings)
        XCTAssertEqual(builtRecords.count, 3, "retraining must reload the detector with new weights")
    }

    func testCustomWakeStillRequiresStageTwoParakeetConfirmation() throws {
        _ = try writeTinyWeights(id: "hey-lantern", phrase: "Hey Lantern")
        let dictation = FakeDictation()
        let brain = FakeBrain()
        let wake = FakeWake()
        let confirmer = FakeWakeConfirmer()
        confirmer.immediate = nil
        let clock = ManualClock()

        var settings = VoiceHostSettings()
        settings.voice.wakeWordEnabled = true
        settings.voice.wakePhrase = "Hey Lantern"
        settings.wakeConfirm = true

        let controller = VoiceHostController(
            settings: settings,
            dictation: dictation,
            keys: nil,
            brain: brain,
            speaker: nil,
            wake: wake,
            wakeModels: coordinator.allWakeModels(),
            wakeConfirmer: confirmer,
            brainStateRoot: root,
            detectRuntimes: FakeRuntimes.detect(),
            now: { clock.now },
            schedule: { clock.schedule($0, $1) }
        )
        controller.start()
        XCTAssertEqual(wake.starts.map(\.wakePhrase), ["Hey Lantern"])

        // Unconfirmed speech does NOT start an agent take (wake-word-guard invariant).
        wake.detect(score: 0.91, phrase: "Hey Lantern", audio: [Float](repeating: 0.1, count: 1600))
        confirmer.answer(.success("turn on the lamp"))
        XCTAssertTrue(dictation.starts.isEmpty, "false wake must be rejected by Parakeet stage-2 guard")
        XCTAssertEqual(wake.rearms.count, 1)

        // Confirmed "Hey Lantern" starts an agent take.
        wake.detect(score: 0.94, phrase: "Hey Lantern", audio: [Float](repeating: 0.1, count: 1600))
        confirmer.answer(.success("hey lantern what time is it"))
        XCTAssertEqual(dictation.starts, [.caller])
    }

    // MARK: - Review Security & Supervision Regressions

    func testCoordinatorRejectsTraversalIDsAndSymlinkBypassToBlockedDirectories() throws {
        // Seed a `custom` model and `hey-computer` so we can prove traversal never touches them.
        _ = try writeTinyWeights(id: "custom", phrase: "Hey Custom")
        _ = try writeTinyWeights(id: WakeModels.heyComputerID, phrase: "Hey Computer", isPreset: true)

        let customHistory = root.appendingPathComponent("CustomHistory", isDirectory: true)
        let customSpeakFreeRec = root.appendingPathComponent("CustomSpeakFree/recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: customHistory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customSpeakFreeRec, withIntermediateDirectories: true)

        let guarded = CustomWakeCoordinator(
            modelsRoot: modelsRoot,
            builtInModels: [WakePhraseModel(model: WakeModels.heyJarvis, store: jarvis)],
            trainer: trainer,
            isKokoroInstalled: { true },
            isFeaturesInstalled: { true },
            extraBlockedAudioDirectories: [customHistory, customSpeakFreeRec]
        )

        let sampleURL = try writeSampleWAV()
        for badID in ["..", "../", "../hey-jarvis", "../hey-computer", "../../etc", "a/b", ".hidden"] {
            if case .success = guarded.startTraining(phrase: "Hey Lantern", id: badID) {
                XCTFail("startTraining should reject \(badID)")
            }
            if case .success = guarded.addEnrollment(phrase: "Hey Lantern", id: badID, sourcePath: sampleURL.path) {
                XCTFail("addEnrollment should reject \(badID)")
            }
            if case .success = guarded.deleteEnrollments(id: badID) {
                XCTFail("deleteEnrollments should reject \(badID)")
            }
            if case .success = guarded.deleteModel(id: badID) {
                XCTFail("deleteModel should reject \(badID)")
            }
        }
        // Existing models remain completely untouched.
        XCTAssertNotNil(guarded.store.loadRecord(id: "custom"))
        XCTAssertNotNil(guarded.store.loadRecord(id: WakeModels.heyComputerID))

        // Symlink bypass and case-variant bypass against configured blocked directories.
        let secretWav = customSpeakFreeRec.appendingPathComponent("private.wav")
        try FileManager.default.copyItem(at: sampleURL, to: secretWav)
        let symlinkWav = root.appendingPathComponent("innocent-link.wav")
        try FileManager.default.createSymbolicLink(at: symlinkWav, withDestinationURL: secretWav)

        if case .success = guarded.addEnrollment(phrase: "Hey Lantern", id: "hey-lantern", sourcePath: secretWav.path) {
            XCTFail("direct custom SpeakFree recording must be refused")
        }
        if case .success = guarded.addEnrollment(phrase: "Hey Lantern", id: "hey-lantern", sourcePath: symlinkWav.path) {
            XCTFail("symlink pointing into blocked recordings directory must be refused")
        }
        let historyWav = customHistory.appendingPathComponent("take.wav")
        try FileManager.default.copyItem(at: sampleURL, to: historyWav)
        let upperHistoryPath = historyWav.path.replacingOccurrences(of: "CustomHistory", with: "CUSTOMHISTORY")
        XCTAssertTrue(CustomWakeCoordinator.isDisallowedAudioSource(
            URL(fileURLWithPath: upperHistoryPath),
            blockedDirectories: [customHistory]
        ))
    }

    private func spinMain(until ready: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return ready()
    }

    func testSubprocessRunnerStreamsPartialChunksDropsOversizedLinesAndCompletes() {
        let script = """
        printf '{"event":"progress","phase":"synthesizingPositives",'
        printf '"progress":0.42,"message":"Halfway"}\\n'
        python3 -c 'import sys; sys.stdout.write("X" * 2048 + "\\n")' 2>/dev/null || printf '%02048d\\n' 0
        printf '{"event":"done","id":"hey-lantern","phrase":"Hey Lantern","progress":1.0,"message":"Done"}\\n'
        """
        let runner = SubprocessWakeTrainingRunner(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            buildArguments: { _, _, _, _ in ["-c", script] },
            maxLineBytes: 512
        )
        var seenPhases: [String] = []
        runner.onChange = { status in
            if let phase = status.phase { seenPhases.append(phase) }
        }
        XCTAssertNil(runner.start(phrase: "Hey Lantern", id: "hey-lantern", isPreset: false, modelsRoot: modelsRoot))
        XCTAssertTrue(spinMain(until: { runner.status.state == .completed && !runner.hasLiveProcess }))
        XCTAssertTrue(seenPhases.contains("synthesizingPositives"))
        XCTAssertEqual(runner.status.progress, 1.0)
        XCTAssertEqual(runner.status.id, "hey-lantern")
    }

    func testSubprocessRunnerReportsNonZeroExitFailure() {
        let runner = SubprocessWakeTrainingRunner(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            buildArguments: { _, _, _, _ in ["-c", "exit 7"] }
        )
        XCTAssertNil(runner.start(phrase: "Hey Lantern", id: "hey-lantern", isPreset: false, modelsRoot: modelsRoot))
        XCTAssertTrue(spinMain(until: { runner.status.state == .failed && !runner.hasLiveProcess }))
        XCTAssertTrue(runner.status.error?.contains("7") == true)
    }

    func testSubprocessRunnerPreventsOverlapAndEscalatesSigtermToSigkill() {
        // Child traps SIGTERM so only SIGKILL escalation ends it.
        let trapScript = "trap '' TERM; while true; do sleep 1; done"
        let runner = SubprocessWakeTrainingRunner(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            buildArguments: { _, _, _, _ in ["-c", trapScript] },
            killGracePeriod: 0.25
        )
        XCTAssertNil(runner.start(phrase: "Hey Lantern", id: "hey-lantern", isPreset: false, modelsRoot: modelsRoot))
        // Give the shell a moment to install its SIGTERM trap.
        _ = spinMain(until: { false }, timeout: 0.08)

        runner.cancel()
        XCTAssertEqual(runner.status.state, .cancelled)
        // Overlapping start while cancelled child is still shutting down must be refused.
        let overlapErr = runner.start(phrase: "Hey Computer", id: "hey-computer", isPreset: true, modelsRoot: modelsRoot)
        XCTAssertNotNil(overlapErr)

        // SIGKILL escalation terminates the trapped child promptly.
        XCTAssertTrue(spinMain(until: { !runner.hasLiveProcess }, timeout: 3.0))
    }

    func testSubprocessRunnerShutDownAndWaitKillsTrappingChild() {
        let trapScript = "trap '' TERM; while true; do sleep 1; done"
        let runner = SubprocessWakeTrainingRunner(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            buildArguments: { _, _, _, _ in ["-c", trapScript] }
        )
        XCTAssertNil(runner.start(phrase: "Hey Lantern", id: "hey-lantern", isPreset: false, modelsRoot: modelsRoot))
        _ = spinMain(until: { false }, timeout: 0.08)
        runner.shutDownAndWait(timeout: 0.1)
        XCTAssertFalse(runner.hasLiveProcess)
    }
}
