import Foundation
import HUDKit
import XCTest
@testable import MacHUDCore

@MainActor
private final class FakeEnrollmentRecorder: WakeEnrollmentRecording {
    var isRecording = false
    var level: Double = 0
    var onLevel: ((Double) -> Void)?
    var startCount = 0
    var stopCount = 0
    var cancelCount = 0
    var nextSamples: [Float] = [Float](repeating: 0.25, count: 16_000)
    var startError: Error?

    func start() throws {
        startCount += 1
        if let startError { throw startError }
        isRecording = true
        level = 0.5
        onLevel?(0.5)
    }

    func stop() -> [Float] {
        stopCount += 1
        isRecording = false
        level = 0
        return nextSamples
    }

    func cancel() {
        cancelCount += 1
        isRecording = false
        level = 0
    }
}

@MainActor
final class WakeEnrollmentTests: XCTestCase {
    private var dir: URL!
    private var path: String!
    private var host: FakeVoiceHost!
    private var launcher: FakeVoiceLauncher!
    private var supervisor: VoiceHostSupervisor!
    private var voice: VoiceServices!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: "/tmp/mhe-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("v.sock").path
        host = FakeVoiceHost(path: path)
        registerWakeHandlers(on: host)
        XCTAssertTrue(host.server.start())
        launcher = FakeVoiceLauncher()
        supervisor = VoiceHostSupervisor(
            launcher: launcher,
            helper: { URL(fileURLWithPath: "/fake/MacHUDVoice") },
            isEnabled: { true },
            socketPath: path,
            environment: [:],
            isolated: true
        )
        voice = VoiceServices(supervisor: supervisor, socketPath: path)
    }

    override func tearDownWithError() throws {
        voice.stop()
        host.server.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private var wakeRequests: [[String: String]] = []
    private var clipsByID: [String: [String]] = [:]
    private var trainedIDs: Set<String> = []
    private var trainingState: [String: Any] = ["state": "idle", "progress": 0.0]

    private func registerWakeHandlers(on host: FakeVoiceHost) {
        host.kokoro["installed"] = true
        host.server.register("models") { [unowned self, unowned host] args, done in
            host.modelRequests.append(args)
            done([
                "ok": true,
                "kokoro": host.kokoro,
                "parakeet": host.parakeet,
                "wake-features": ["installed": true, "downloading": false, "progress": 1.0, "bytes": 1_900_000],
                "wake": self.wakeModelsList(host: host),
                "wakeTraining": self.trainingState,
            ])
        }
        host.server.register("wake") { [unowned self, unowned host] args, done in
            self.wakeRequests.append(args)
            let action = args["action"] ?? "status"
            switch action {
            case "status", "list":
                done([
                    "ok": true,
                    "models": self.wakeModelsList(host: host),
                    "training": self.trainingState,
                    "prerequisites": ["kokoroInstalled": true, "featuresInstalled": true],
                ])
            case "advice":
                let phrase = args["phrase"] ?? ""
                let words = phrase.split(separator: " ")
                let slug = phrase.lowercased().replacingOccurrences(of: " ", with: "-")
                let clips = self.clipsByID[slug] ?? []
                let isShort = words.count < 2
                done([
                    "ok": true,
                    "phrase": phrase,
                    "normalized": phrase.lowercased(),
                    "id": slug,
                    "wordCount": words.count,
                    "estimatedSyllables": isShort ? 1 : 3,
                    "severity": phrase.isEmpty ? "invalid" : (isShort ? "warning" : "ok"),
                    "isValid": !phrase.trimmingCharacters(in: .whitespaces).isEmpty,
                    "warnings": isShort ? ["Short phrases false-wake more often."] : [],
                    "enrollmentCount": clips.count,
                    "enrollments": clips,
                ])
            case "add-enrollment":
                let id = args["id"] ?? "hey-lantern"
                let path = args["path"] ?? ""
                guard FileManager.default.fileExists(atPath: path) else {
                    done(["ok": false, "error": "missing wav file"])
                    return
                }
                var clips = self.clipsByID[id] ?? []
                let name = "sample-000\(clips.count + 1).wav"
                clips.append(name)
                self.clipsByID[id] = clips
                done([
                    "ok": true,
                    "id": id,
                    "clip": name,
                    "enrollmentCount": clips.count,
                    "enrollments": clips,
                    "models": self.wakeModelsList(host: host),
                ])
            case "delete-recordings":
                let id = args["id"] ?? ""
                self.clipsByID[id] = []
                done([
                    "ok": true,
                    "id": id,
                    "enrollmentCount": 0,
                    "models": self.wakeModelsList(host: host),
                ])
            case "train":
                let id = args["id"] ?? "hey-lantern"
                let phrase = args["phrase"] ?? "Hey Lantern"
                self.trainingState = [
                    "state": "running",
                    "id": id,
                    "phrase": phrase,
                    "phase": "synthesizingPositives",
                    "progress": 0.2,
                    "message": "Synthesizing wake phrase…",
                ]
                done([
                    "ok": true,
                    "training": self.trainingState,
                    "models": self.wakeModelsList(host: host),
                ])
            case "cancel":
                self.trainingState["state"] = "cancelled"
                self.trainingState["message"] = "Training cancelled."
                done(["ok": true, "training": self.trainingState])
            case "delete":
                let id = args["id"] ?? ""
                self.trainedIDs.remove(id)
                self.clipsByID[id] = nil
                done(["ok": true, "id": id, "deleted": true, "models": self.wakeModelsList(host: host)])
            default:
                done(["ok": false, "error": "unknown wake action \(action)"])
            }
        }
    }

    private func wakeModelsList(host: FakeVoiceHost) -> [[String: Any]] {
        var list: [[String: Any]] = [[
            "id": "hey-computer",
            "phrase": "Hey Computer",
            "manifestId": "hey-computer",
            "installed": true,
            "downloading": false,
            "progress": 1.0,
            "bytes": 411_499,
            "kind": "trainablePreset",
            "canTrain": true,
            "canDelete": false,
            "enrollmentCount": clipsByID["hey-computer"]?.count ?? 0,
            "recommendedThreshold": 0.70,
            "note": "Built-in Apache-2.0 preset (Kokoro + MLX). Ready to use, or retrain with your voice.",
        ]]
        let customIDs = Set(clipsByID.keys).union(trainedIDs).subtracting(["hey-computer"])
        for id in customIDs.sorted() {
            let phrase = id.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
            list.append([
                "id": id,
                "phrase": phrase,
                "manifestId": id,
                "installed": trainedIDs.contains(id),
                "downloading": false,
                "progress": trainedIDs.contains(id) ? 1.0 : 0.0,
                "bytes": trainedIDs.contains(id) ? 410_000 : 0,
                "kind": "custom",
                "canTrain": true,
                "canDelete": true,
                "enrollmentCount": clipsByID[id]?.count ?? 0,
                "recommendedThreshold": 0.74,
                "note": "Custom phrase trained locally on this Mac.",
            ])
        }
        var builtIn = host.wake
        builtIn["recommendedThreshold"] = 0.53
        list.append(builtIn)
        return list
    }

    private func spin(until ready: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return ready()
    }

    func testEnrollmentFlowWithFakeRecorderAdviceRecordDeleteTrainAndCancel() throws {
        supervisor.start()
        let settingsModel = voice.settingsModel
        XCTAssertTrue(spin(until: { settingsModel.status == .ready && settingsModel.wakeFeatures?.installed == true }))
        let preset = try XCTUnwrap(settingsModel.wakePhrases.first { $0.id == "hey-computer" })
        XCTAssertTrue(preset.model.installed)
        XCTAssertTrue(preset.canTrain)
        XCTAssertFalse(preset.canDelete)

        let fakeRecorder = FakeEnrollmentRecorder()
        let enrollment = WakeEnrollmentModel(settingsModel: settingsModel, makeRecorder: { fakeRecorder })

        // 1. Live advice updates as user types
        enrollment.updatePhrase("Hey")
        XCTAssertTrue(spin(until: { enrollment.advice?.phrase == "Hey" }))
        XCTAssertEqual(enrollment.advice?.severity, "warning")
        XCTAssertFalse(enrollment.advice?.warnings.isEmpty ?? true)

        enrollment.updatePhrase("Hey Lantern")
        XCTAssertTrue(spin(until: { enrollment.advice?.phrase == "Hey Lantern" }))
        XCTAssertEqual(enrollment.advice?.severity, "ok")
        XCTAssertTrue(enrollment.canRecordSample)
        XCTAssertTrue(enrollment.canStartTraining)

        // 2. Record 3 optional voice samples via fakeable protocol (zero real microphone!)
        for expected in 1...3 {
            enrollment.startRecording()
            XCTAssertTrue(enrollment.isRecording)
            XCTAssertEqual(enrollment.recordingLevel, 0.5)
            var saved = false
            enrollment.stopRecordingAndSave { saved = $0 }
            XCTAssertTrue(spin(until: { saved }))
            XCTAssertEqual(enrollment.enrollmentCount, expected)
            XCTAssertEqual(enrollment.enrollmentClips.count, expected)
        }
        XCTAssertEqual(fakeRecorder.startCount, 3)
        XCTAssertEqual(fakeRecorder.stopCount, 3)

        // 3. Delete recordings clears clips cleanly
        var deletedClips = false
        enrollment.deleteRecordings { deletedClips = $0 }
        XCTAssertTrue(spin(until: { deletedClips }))
        XCTAssertEqual(enrollment.enrollmentCount, 0)
        XCTAssertTrue(enrollment.enrollmentClips.isEmpty)

        // 4. Start training, observe live progress, and cancel
        var started = false
        enrollment.startTraining { started = $0 }
        XCTAssertTrue(spin(until: { started }))
        XCTAssertTrue(settingsModel.wakeTraining.isRunning)
        XCTAssertEqual(settingsModel.wakeTraining.id, "hey-lantern")

        var cancelled = false
        enrollment.cancelTraining { cancelled = true }
        XCTAssertTrue(spin(until: { cancelled }))
        XCTAssertEqual(settingsModel.wakeTraining.state, "cancelled")

        // 5. Simulate completion + delete custom model
        trainedIDs.insert("hey-lantern")
        host.server.publish("models", payload: [
            "wake": wakeModelsList(host: host),
            "wakeTraining": ["state": "completed", "id": "hey-lantern", "phrase": "Hey Lantern", "progress": 1.0],
        ])
        XCTAssertTrue(spin(until: { settingsModel.wakePhrases.first(where: { $0.id == "hey-lantern" })?.model.installed == true }))

        var removed = false
        enrollment.deleteCustomModel(id: "hey-lantern") { removed = $0 }
        XCTAssertTrue(spin(until: { removed }))
        XCTAssertNil(settingsModel.wakePhrases.first { $0.id == "hey-lantern" })
    }

    func testVoiceCommandParsesAllWakeSubcommands() throws {
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "wake": "1"]),
                       .forward("wake", ["action": "status"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "list": "1"]),
                       .forward("wake", ["action": "status"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "advice": "1", "phrase": "Hey Lantern"]),
                       .forward("wake", ["action": "advice", "phrase": "Hey Lantern"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "select": "1", "id": "hey-computer"]),
                       .forward("wake", ["action": "select", "id": "hey-computer"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "select": "1", "phrase": "Hey Jarvis"]),
                       .forward("wake", ["action": "select", "phrase": "Hey Jarvis"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "train": "1", "phrase": "Hey Computer", "preset": "true"]),
                       .forward("wake", ["action": "train", "phrase": "Hey Computer", "preset": "true"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "cancel": "1"]),
                       .forward("wake", ["action": "cancel"]))
        XCTAssertEqual(try VoiceCommand.parse([
            "_": "wake", "add-enrollment": "1", "phrase": "Hey Lantern", "path": "/tmp/sample.wav", "id": "hey-lantern",
        ]), .forward("wake", [
            "action": "add-enrollment", "phrase": "Hey Lantern", "path": "/tmp/sample.wav", "id": "hey-lantern",
        ]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "delete-recordings": "1", "id": "hey-lantern"]),
                       .forward("wake", ["action": "delete-recordings", "id": "hey-lantern"]))
        XCTAssertEqual(try VoiceCommand.parse(["_": "wake", "delete": "1", "id": "hey-lantern"]),
                       .forward("wake", ["action": "delete", "id": "hey-lantern"]))

        XCTAssertThrowsError(try VoiceCommand.parse(["_": "wake", "select": "1"]))
        XCTAssertThrowsError(try VoiceCommand.parse(["_": "wake", "train": "1"]))
        XCTAssertThrowsError(try VoiceCommand.parse(["_": "wake", "add-enrollment": "1", "phrase": "Hey Lantern", "path": "relative.wav"]))
        XCTAssertThrowsError(try VoiceCommand.parse(["_": "wake", "delete": "1"]))
    }

    func testSettingsModelAppliesRecommendedThresholdWhenSwitchingWakePhrases() throws {
        trainedIDs.insert("hey-lantern")
        supervisor.start()
        let settingsModel = voice.settingsModel
        XCTAssertTrue(spin(until: { settingsModel.status == .ready && settingsModel.wakePhrases.count == 3 }))

        var done = false
        settingsModel.setWakePhrase("Hey Jarvis") { done = true }
        XCTAssertTrue(spin(until: { done }))
        XCTAssertEqual(settingsModel.string("voice.wakePhrase"), "Hey Jarvis")
        XCTAssertEqual(settingsModel.double("voice.wakeThreshold"), 0.53, accuracy: 1e-6)

        done = false
        settingsModel.setWakePhrase("Hey Computer") { done = true }
        XCTAssertTrue(spin(until: { done }))
        XCTAssertEqual(settingsModel.string("voice.wakePhrase"), "Hey Computer")
        XCTAssertEqual(settingsModel.double("voice.wakeThreshold"), 0.70, accuracy: 1e-6)

        done = false
        settingsModel.setWakePhrase("Hey Lantern") { done = true }
        XCTAssertTrue(spin(until: { done }))
        XCTAssertEqual(settingsModel.string("voice.wakePhrase"), "Hey Lantern")
        XCTAssertEqual(settingsModel.double("voice.wakeThreshold"), 0.74, accuracy: 1e-6)

        // Manual sensitivity slider adjustment stays intact afterward.
        done = false
        settingsModel.set("voice.wakeThreshold", 0.62) { done = true }
        XCTAssertTrue(spin(until: { done }))
        XCTAssertEqual(settingsModel.double("voice.wakeThreshold"), 0.62, accuracy: 1e-6)
    }

    func testDisconnectedSettingsModelAlwaysCallsCompletionAndCleansTempEnrollmentWAV() throws {
        // Detached settings model with services == nil.
        let detached = VoiceSettingsModel()
        var trainErr: String?
        detached.trainWakePhrase(phrase: "Hey Lantern") { trainErr = $0 }
        XCTAssertNotNil(trainErr)

        var delRecErr: String?
        detached.deleteWakeRecordings(id: "hey-lantern") { delRecErr = $0 }
        XCTAssertNotNil(delRecErr)

        var delModelErr: String?
        detached.deleteWakeModel(id: "hey-lantern") { delModelErr = $0 }
        XCTAssertNotNil(delModelErr)

        // Enrollment model recording when services drops mid-flight must delete temp WAV and clear savingSample.
        supervisor.start()
        let liveSettings = voice.settingsModel
        XCTAssertTrue(spin(until: { liveSettings.status == .ready }))
        let fakeRecorder = FakeEnrollmentRecorder()
        let enrollment = WakeEnrollmentModel(settingsModel: liveSettings, makeRecorder: { fakeRecorder })
        enrollment.updatePhrase("Hey Lantern")
        XCTAssertTrue(spin(until: { enrollment.advice?.isValid == true }))

        let tmpDir = FileManager.default.temporaryDirectory
        let beforeTemp = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? [])
            .filter { $0.hasPrefix("machud-wake-enroll-") }

        enrollment.startRecording()
        liveSettings.services = nil
        var finishedWithResult: Bool?
        enrollment.stopRecordingAndSave { finishedWithResult = $0 }
        XCTAssertEqual(finishedWithResult, false)
        XCTAssertFalse(enrollment.savingSample, "savingSample must never stay stuck true")
        XCTAssertNotNil(enrollment.errorMessage)

        let afterTemp = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? [])
            .filter { $0.hasPrefix("machud-wake-enroll-") }
        XCTAssertEqual(afterTemp, beforeTemp, "temporary enrollment WAV must always be cleaned up")
    }
}
