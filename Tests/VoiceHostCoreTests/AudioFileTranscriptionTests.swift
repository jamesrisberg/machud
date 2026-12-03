import AppKit
import AVFoundation
import Foundation
import SpeakFreeLib
import VoiceKit
import XCTest
@testable import VoiceHostCore

@MainActor
final class AudioFileTranscriptionTests: XCTestCase {
    private let audio = URL(fileURLWithPath: "/tmp/meeting.m4a")
    private var files: FakeAudioFiles!
    private var dictation: FakeDictation!
    private var copied: [String] = []
    private var copySucceeds = true

    private func controller(settings: VoiceHostSettings = VoiceHostSettings(), wake: FakeWake? = nil,
                            confirmer: FakeWakeConfirmer? = nil) -> VoiceHostController {
        files = FakeAudioFiles()
        dictation = FakeDictation()
        copied = []
        let controller = VoiceHostController(
            settings: settings, dictation: dictation, keys: nil, brain: nil,
            speaker: nil, wake: wake,
            wakeModels: [WakePhraseModel(model: WakeModels.heyJarvis, store: FakeModels.wake(installed: true))],
            wakeConfirmer: confirmer, audioFiles: files,
            copyTranscript: { [weak self] text in
                guard let self, copySucceeds else { return false }
                copied.append(text)
                return true
            },
            brainStateRoot: URL(fileURLWithPath: "/tmp/audio-file-tests"),
            schedule: { _, _ in })
        controller.start()
        return controller
    }

    func testAudioDropUsesFileTranscriptionAndCopiesWithoutTypingOrAnAgent() {
        let host = controller()
        host.perform(.transcribeAudio(audio))
        XCTAssertEqual(files.urls, [audio])
        XCTAssertEqual(host.state.phase, .transcribing(.agent))
        XCTAssertTrue(copied.isEmpty)
        files.finish(.success("  Meeting notes.\nSecond paragraph.\n"))
        XCTAssertEqual(copied, ["Meeting notes.\nSecond paragraph."])
        XCTAssertTrue(dictation.starts.isEmpty)
        XCTAssertTrue(dictation.inserted.isEmpty)
        XCTAssertEqual(host.state.phase, .notice("Transcript copied to clipboard"))
    }

    func testFailuresAndEmptyTranscriptsLeaveTheClipboardAlone() {
        let host = controller()
        XCTAssertNil(host.transcribeAudioFile(audio))
        files.finish(.failure(AudioFileTranscriptionError.noModel))
        XCTAssertTrue(copied.isEmpty)
        XCTAssertEqual(host.state.phase, .failed(VoiceHostController.modelMissing))
        XCTAssertNil(host.transcribeAudioFile(audio))
        files.finish(.success(" \n "))
        XCTAssertTrue(copied.isEmpty)
        XCTAssertEqual(host.state.phase, .failed("No speech found in the audio file"))
    }

    func testOnlyOneFileOrDictationCanUseTheModelAtOnce() {
        let host = controller()
        XCTAssertNil(host.transcribeAudioFile(audio))
        XCTAssertNotNil(host.transcribeAudioFile(audio))
        host.perform(.start(.dictation))
        XCTAssertTrue(dictation.starts.isEmpty)
        XCTAssertEqual(host.state.phase, .transcribing(.agent))
        files.finish(.success("Done"))
        host.perform(.start(.dictation))
        XCTAssertEqual(dictation.starts.count, 1)
        XCTAssertNotNil(host.transcribeAudioFile(audio))
        dictation.stop()
        XCTAssertNotNil(host.transcribeAudioFile(audio), "a take still transcribing owns the model")
        XCTAssertEqual(host.state.phase, .transcribing(.dictation), "a refusal keeps the live transcription visible")
        XCTAssertEqual(files.urls.count, 1)
    }

    func testCancelWaitsForTheEngineAndNeverCopiesItsLateAnswer() {
        let host = controller()
        XCTAssertNil(host.transcribeAudioFile(audio))
        host.perform(.cancel)
        XCTAssertEqual(files.cancels, 1)
        XCTAssertNotNil(host.transcribeAudioFile(audio), "cancellation does not release a running engine")
        files.finish(.success("Late answer"))
        XCTAssertTrue(copied.isEmpty)
        XCTAssertNil(host.transcribeAudioFile(audio))
    }

    func testQuittingNeverCopiesALateAnswer() {
        let host = controller()
        XCTAssertNil(host.transcribeAudioFile(audio))
        host.prepareToQuit()
        XCTAssertEqual(files.cancels, 1)
        files.finish(.success("Late answer"))
        XCTAssertTrue(copied.isEmpty)
    }

    func testExplicitFileTranscriptionWorksWhileMuted() {
        let host = controller()
        host.perform(.setMuted(true))
        XCTAssertNil(host.transcribeAudioFile(audio))
        files.finish(.success("A quiet transcript"))
        XCTAssertEqual(copied, ["A quiet transcript"])
        XCTAssertTrue(host.state.muted)
    }

    func testClipboardWriteFailureIsVisible() {
        let host = controller()
        copySucceeds = false
        XCTAssertNil(host.transcribeAudioFile(audio))
        files.finish(.success("Some text"))
        XCTAssertEqual(host.state.phase, .failed("Could not copy transcript to clipboard"))
    }

    func testWakeListeningPausesForTheFileAndResumesAfterFailure() {
        var settings = VoiceHostSettings()
        settings.voice.wakeWordEnabled = true
        let wake = FakeWake()
        let host = controller(settings: settings, wake: wake)
        XCTAssertEqual(wake.starts.count, 1)
        XCTAssertNil(host.transcribeAudioFile(audio))
        XCTAssertEqual(wake.stops, 1)
        files.finish(.failure(AudioFileTranscriptionError.noModel))
        XCTAssertEqual(wake.starts.count, 2)
    }

    func testAFileWaitsUntilAWakeConfirmationHasReleasedTheModel() {
        var settings = VoiceHostSettings()
        settings.voice.wakeWordEnabled = true
        settings.wakeConfirm = true
        let wake = FakeWake()
        let confirmer = FakeWakeConfirmer()
        confirmer.immediate = nil
        let host = controller(settings: settings, wake: wake, confirmer: confirmer)
        wake.detect(audio: [0.2])
        XCTAssertEqual(confirmer.heard.count, 1)
        XCTAssertNotNil(host.transcribeAudioFile(audio))
        XCTAssertTrue(files.urls.isEmpty)
        confirmer.answer("Hey Jarvis")
        XCTAssertNil(host.transcribeAudioFile(audio))
    }

    func testSocketStartsTheSameClipboardWorkflowAndRejectsInvalidPaths() {
        let host = controller()
        let commands = VoiceHostCommands(controller: host,
                                         store: VoiceHostSettingsStore(directory: URL(fileURLWithPath: "/tmp/audio-file-tests")),
                                         secrets: InMemoryVoiceSecretStore(), version: "test")
        XCTAssertEqual(commands.handle("transcribe", [:])["ok"] as? Bool, false)
        XCTAssertEqual(commands.handle("transcribe", ["path": "relative.wav"])["ok"] as? Bool, false)
        XCTAssertEqual(commands.handle("transcribe", ["path": audio.path])["ok"] as? Bool, true)
        XCTAssertEqual(files.urls, [audio])
        XCTAssertEqual(commands.handle("transcribe", ["path": audio.path])["ok"] as? Bool, false)
        files.finish(.success("From the socket"))
        XCTAssertEqual(copied, ["From the socket"])
    }

    func testNonAudioAndMultipleFilesAreNotAcceptedByTheOrb() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([audio as NSURL])
        XCTAssertEqual(OrbView.audioFile(on: board), audio)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/document.pdf") as NSURL])
        XCTAssertNil(OrbView.audioFile(on: board))
        board.clearContents()
        board.writeObjects([audio as NSURL, URL(fileURLWithPath: "/tmp/second.wav") as NSURL])
        XCTAssertNil(OrbView.audioFile(on: board))
        XCTAssertFalse(AudioFileType.accepts(URL(string: "https://example.com/audio.mp3")!))
        XCTAssertFalse(AudioFileType.accepts(FileManager.default.temporaryDirectory))
    }

    func testFileTranscriptionLoadsTheModelAndDecodesStereoAudioWithoutAMicrophone() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("file-transcription-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        buffer.frameLength = 24_000
        for channel in 0..<2 {
            for frame in 0..<24_000 {
                buffer.floatChannelData![channel][frame] = 0.1 * sin(Float(frame) * 0.05)
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let engine = FileTranscriptionEngine()
        let transcriber = Transcriber(engine: engine, modelID: "test-model", language: "en")
        let task = FileAudioTranscription.start(at: url, with: transcriber)
        let result = await task.value
        XCTAssertEqual(try result.get(), "A local transcript.")
        XCTAssertEqual(engine.loads, ["test-model"])
        XCTAssertEqual(engine.sampleCount, 8_000, accuracy: 50, "SpeakFree converts to 16 kHz mono")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the source file remains")
    }

    func testUnreadableAudioReturnsAnError() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bad-audio-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not audio".utf8).write(to: url)
        let task = FileAudioTranscription.start(at: url,
                                               with: Transcriber(engine: FileTranscriptionEngine(), modelID: "test", language: "en"))
        if case .success = await task.value { XCTFail("malformed audio must fail") }
    }

    /// Opt-in smoke check of the installed model using speech made for this test, never recordings.
    func testTranscribesSyntheticSpeechWithInstalledModel() async throws {
        guard ProcessInfo.processInfo.environment["MACHUD_AUDIO_FILE_MODEL_TEST"] == "1" else {
            throw XCTSkip("MACHUD_AUDIO_FILE_MODEL_TEST is not set")
        }
        guard let model = SpeakFreeDictation.parakeetModels.first(where: { ParakeetModelManager.shared.isModelDownloaded($0) }) else {
            throw XCTSkip("No installed Parakeet model")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-speech-\(UUID()).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "The meeting starts tomorrow morning at nine. Please bring your notes."]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)
        let transcriber = Transcriber(engine: ParakeetEngine(), modelID: model, language: "en")
        let result = await FileAudioTranscription.start(at: url, with: transcriber).value
        let text = try result.get().lowercased()
        for word in ["meeting", "tomorrow", "morning", "notes"] { XCTAssertTrue(text.contains(word), text) }
    }
}

@MainActor
private final class FakeAudioFiles: AudioFileTranscribing {
    var urls: [URL] = []
    var cancels = 0
    private var completion: (@MainActor (Result<String, Error>) -> Void)?

    func transcribeFile(at url: URL, completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        urls.append(url)
        self.completion = completion
    }

    func cancelFileTranscription() { cancels += 1 }

    func finish(_ result: Result<String, Error>) {
        let done = completion
        completion = nil
        done?(result)
    }
}

private final class FileTranscriptionEngine: TranscriptionEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var loadedModels: [String] = []
    private var samples = 0
    var loads: [String] { lock.withLock { loadedModels } }
    var sampleCount: Int { lock.withLock { samples } }
    var engineID: String { "parakeet" }
    var isLoaded: Bool { lock.withLock { loaded } }
    var supportsStreaming: Bool { false }
    var supportsPrompt: Bool { false }
    var keepModelLoaded = "auto"
    func loadModel(modelID: String) async throws {
        lock.withLock { loadedModels.append(modelID); loaded = true }
    }
    func unloadModel() async {}
    func startMemoryPressureMonitoring() {}
    func transcribe(samples: [Float], language: String, prompt: String?, suppressRegex: String?) async throws -> String {
        lock.withLock { self.samples = samples.count }
        return "A local transcript."
    }
    func transcribeStreaming(samples: [Float], language: String, prompt: String?, suppressRegex: String?,
                             onPartialResult: @escaping (String) -> Void) async throws -> String {
        throw TranscriptionEngineError.streamingUnsupported
    }
}
