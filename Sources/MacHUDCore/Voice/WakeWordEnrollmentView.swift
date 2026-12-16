@preconcurrency import AVFoundation
import Foundation
import SwiftUI

/// Captures one short 16 kHz mono voice sample for custom wake-word enrolment.
///
/// Unit tests inject a fake conforming to this protocol so the real microphone is never opened
/// during automated runs.
@MainActor
protocol WakeEnrollmentRecording: AnyObject {
    var isRecording: Bool { get }
    var level: Double { get }
    var onLevel: ((Double) -> Void)? { get set }
    func start() throws
    func stop() -> [Float]
    func cancel()
}

/// Live `AVAudioEngine` recorder capturing 16 kHz mono float32 samples into memory (up to 5 s).
@MainActor
final class MicrophoneEnrollmentRecorder: WakeEnrollmentRecording {
    struct StartFailed: LocalizedError {
        var errorDescription: String? { "Could not start the microphone for voice enrolment." }
    }

    struct MicrophonePermissionPending: LocalizedError {
        var errorDescription: String? {
            "macOS is asking for Microphone access. Allow it, then click Record sample again."
        }
    }

    struct MicrophoneDenied: LocalizedError {
        var errorDescription: String? {
            "MacHUD cannot use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
        }
    }

    private static let maxSamples = 16_000 * 5

    private(set) var isRecording = false
    private(set) var level: Double = 0
    var onLevel: ((Double) -> Void)?

    private var engine: AVAudioEngine?
    private let sampleLock = NSLock()
    private var samples: [Float] = []

    func start() throws {
        guard !isRecording else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            // Prompt asynchronously and let the user retry once permission is granted.
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            throw MicrophonePermissionPending()
        default:
            throw MicrophoneDenied()
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else { throw StartFailed() }

        sampleLock.lock()
        samples.removeAll(keepingCapacity: true)
        sampleLock.unlock()

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inputFormat.sampleRate / 10), format: inputFormat) {
            [weak self] buffer, _ in
            guard let self else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let channel = converted.floatChannelData?[0], converted.frameLength > 0 else { return }
            let count = Int(converted.frameLength)
            let chunk = Array(UnsafeBufferPointer(start: channel, count: count))

            var sumSq: Double = 0
            for s in chunk { sumSq += Double(s * s) }
            let rms = sqrt(sumSq / Double(max(1, count)))
            let normalizedLevel = min(1.0, rms * 6.0)

            self.sampleLock.lock()
            let remaining = Self.maxSamples - self.samples.count
            if remaining > 0 {
                self.samples.append(contentsOf: chunk.prefix(remaining))
            }
            self.sampleLock.unlock()

            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, self.isRecording else { return }
                    self.level = normalizedLevel
                    self.onLevel?(normalizedLevel)
                }
            }
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        isRecording = true
        level = 0
    }

    func stop() -> [Float] {
        teardownEngine()
        sampleLock.lock()
        let out = samples
        samples.removeAll(keepingCapacity: false)
        sampleLock.unlock()
        return out
    }

    func cancel() {
        teardownEngine()
        sampleLock.lock()
        samples.removeAll(keepingCapacity: false)
        sampleLock.unlock()
    }

    private func teardownEngine() {
        isRecording = false
        level = 0
        guard let engine else { return }
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Minimal 16-bit PCM WAV encoder for handing a recorded enrolment clip to `MacHUDVoice`.
enum WakeEnrollmentWAV {
    static func encodePCM16(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        let numSamples = samples.count
        let dataBytes = numSamples * 2
        let riffSize = UInt32(36 + dataBytes)
        var data = Data(capacity: 44 + dataBytes)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(UInt16(1)) // mono
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        data.append(contentsOf: "data".utf8)
        appendLE(UInt32(dataBytes))
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample.isFinite ? sample : 0))
            appendLE(Int16((clamped * 32767.0).rounded()))
        }
        return data
    }
}

/// View-model driving `WakeWordEnrollmentView`: live `WakePhraseAdvice`, optional local voice
/// enrolment recording (via `WakeEnrollmentRecording`), training progress & cancellation, and
/// custom wake-word management.
@MainActor
final class WakeEnrollmentModel: ObservableObject {
    static let recommendedMinSamples = 3
    static let recommendedMaxSamples = 5

    let settingsModel: VoiceSettingsModel
    private let makeRecorder: @MainActor () -> WakeEnrollmentRecording
    private var recorder: WakeEnrollmentRecording?
    private var adviceRequestGeneration = 0

    @Published var phrase: String = ""
    @Published private(set) var advice: VoiceSettingsModel.WakeAdviceInfo?
    @Published private(set) var isRecording = false
    @Published private(set) var recordingLevel: Double = 0
    @Published private(set) var savingSample = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    init(
        settingsModel: VoiceSettingsModel,
        initialPhrase: String = "",
        makeRecorder: @escaping @MainActor () -> WakeEnrollmentRecording = { MicrophoneEnrollmentRecorder() }
    ) {
        self.settingsModel = settingsModel
        self.makeRecorder = makeRecorder
        self.phrase = initialPhrase
        if !initialPhrase.isEmpty {
            refreshAdvice()
        }
    }

    var trimmedPhrase: String {
        phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var targetID: String {
        advice?.id ?? VoiceSettingsModel.WakePhrase.normalize(trimmedPhrase).replacingOccurrences(of: " ", with: "-")
    }

    var enrollmentCount: Int {
        if let matching = settingsModel.wakePhrases.first(where: { $0.id == targetID }) {
            return matching.enrollmentCount
        }
        return advice?.enrollmentCount ?? 0
    }

    var enrollmentClips: [String] {
        advice?.enrollments ?? []
    }

    var kokoroInstalled: Bool { settingsModel.kokoro?.installed == true }
    var featuresInstalled: Bool { settingsModel.wakeFeatures?.installed == true }
    var prerequisitesReady: Bool { kokoroInstalled && featuresInstalled }

    var isTraining: Bool { settingsModel.wakeTraining.isRunning }

    var canRecordSample: Bool {
        !trimmedPhrase.isEmpty && (advice?.isValid ?? false) && !isTraining && !savingSample
            && enrollmentCount < Self.recommendedMaxSamples
    }

    var canStartTraining: Bool {
        !trimmedPhrase.isEmpty && (advice?.isValid ?? false) && prerequisitesReady && !isTraining && !isRecording
    }

    var trainablePhrases: [VoiceSettingsModel.WakePhrase] {
        settingsModel.wakePhrases.filter(\.canTrain)
    }

    func updatePhrase(_ next: String) {
        phrase = next
        errorMessage = nil
        statusMessage = nil
        refreshAdvice()
    }

    func refreshAdvice(completion: (() -> Void)? = nil) {
        let candidate = trimmedPhrase
        adviceRequestGeneration += 1
        let gen = adviceRequestGeneration
        guard !candidate.isEmpty else {
            advice = nil
            completion?()
            return
        }
        settingsModel.fetchWakeAdvice(phrase: candidate) { [weak self] info in
            guard let self, self.adviceRequestGeneration == gen else { completion?(); return }
            self.advice = info
            completion?()
        }
    }

    func startRecording() {
        guard !isRecording else { return }
        guard advice?.isValid == true else {
            errorMessage = advice?.warnings.first ?? "Enter a valid wake phrase before recording samples."
            return
        }
        errorMessage = nil
        statusMessage = nil
        let activeRecorder = recorder ?? makeRecorder()
        recorder = activeRecorder
        activeRecorder.onLevel = { [weak self] level in
            self?.recordingLevel = level
        }
        do {
            recordingLevel = 0
            try activeRecorder.start()
            isRecording = true
            statusMessage = "Say “\(trimmedPhrase)” clearly, then click Stop."
        } catch {
            isRecording = false
            recordingLevel = 0
            errorMessage = error.localizedDescription
        }
    }

    func stopRecordingAndSave(completion: ((Bool) -> Void)? = nil) {
        guard isRecording, let activeRecorder = recorder else {
            completion?(false)
            return
        }
        let samples = activeRecorder.stop()
        isRecording = false
        recordingLevel = 0

        // Require at least 0.25 s of audio at 16 kHz.
        guard samples.count >= 4_000 else {
            errorMessage = "Sample was too short. Hold or wait a moment while saying the phrase."
            completion?(false)
            return
        }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("machud-wake-enroll-\(UUID().uuidString).wav")
        do {
            let wavData = WakeEnrollmentWAV.encodePCM16(samples)
            let created = FileManager.default.createFile(
                atPath: tmpURL.path,
                contents: wavData,
                attributes: [.posixPermissions: 0o600]
            )
            if !created {
                try wavData.write(to: tmpURL, options: .atomic)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            errorMessage = "Could not prepare sample audio: \(error.localizedDescription)"
            completion?(false)
            return
        }

        savingSample = true
        let targetPhrase = trimmedPhrase
        let id = targetID.isEmpty ? nil : targetID
        settingsModel.addWakeEnrollment(phrase: targetPhrase, id: id, wavURL: tmpURL) { [weak self] result in
            // Always remove the temporary WAV even if `self` or `settingsModel` was deallocated.
            try? FileManager.default.removeItem(at: tmpURL)
            guard let self else { completion?(false); return }
            self.savingSample = false
            switch result {
            case .success(let count):
                self.errorMessage = nil
                self.statusMessage = "Saved voice sample \(count) of \(Self.recommendedMaxSamples)."
                self.refreshAdvice { completion?(true) }
            case .failure(let error):
                self.errorMessage = error.localizedDescription
                completion?(false)
            }
        }
    }

    func cancelRecording() {
        recorder?.cancel()
        isRecording = false
        recordingLevel = 0
        statusMessage = nil
    }

    func deleteRecordings(id: String? = nil, completion: ((Bool) -> Void)? = nil) {
        let resolvedID = id ?? targetID
        guard !resolvedID.isEmpty else { completion?(false); return }
        settingsModel.deleteWakeRecordings(id: resolvedID) { [weak self] error in
            guard let self else { completion?(false); return }
            if let error {
                self.errorMessage = error
                completion?(false)
            } else {
                self.errorMessage = nil
                self.statusMessage = "Deleted enrolment recordings."
                self.refreshAdvice { completion?(true) }
            }
        }
    }

    func startTraining(completion: ((Bool) -> Void)? = nil) {
        guard canStartTraining else {
            completion?(false)
            return
        }
        errorMessage = nil
        statusMessage = nil
        let isPreset = targetID == "hey-computer"
        settingsModel.trainWakePhrase(phrase: trimmedPhrase, id: targetID, isPreset: isPreset) { [weak self] error in
            guard let self else { completion?(false); return }
            if let error {
                self.errorMessage = error
                completion?(false)
            } else {
                self.statusMessage = "Training “\(self.trimmedPhrase)” in the background…"
                completion?(true)
            }
        }
    }

    func cancelTraining(completion: (() -> Void)? = nil) {
        settingsModel.cancelWakeTraining { [weak self] in
            self?.statusMessage = "Training cancelled."
            completion?()
        }
    }

    func selectPhrase(_ phrase: String) {
        settingsModel.setWakePhrase(phrase)
    }

    func deleteCustomModel(id: String, completion: ((Bool) -> Void)? = nil) {
        settingsModel.deleteWakeModel(id: id) { [weak self] error in
            guard let self else { completion?(false); return }
            if let error {
                self.errorMessage = error
                completion?(false)
            } else {
                self.errorMessage = nil
                self.statusMessage = "Removed wake word."
                self.refreshAdvice { completion?(true) }
            }
        }
    }
}

/// Sheet for creating, enrolling, training, and managing custom wake words on this Mac.
struct WakeWordEnrollmentView: View {
    @ObservedObject var settingsModel: VoiceSettingsModel
    @StateObject private var enrollment: WakeEnrollmentModel
    @Environment(\.dismiss) private var dismiss

    init(settingsModel: VoiceSettingsModel, initialPhrase: String = "") {
        self.settingsModel = settingsModel
        _enrollment = StateObject(wrappedValue: WakeEnrollmentModel(
            settingsModel: settingsModel,
            initialPhrase: initialPhrase
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Wake Word").font(.title3.weight(.semibold))
                    Text("Train a wake phrase locally on this Mac using Kokoro and MLX.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    enrollment.cancelRecording()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    phraseSection
                    samplesSection
                    prerequisitesSection
                    trainingSection
                    savedWordsSection
                }
                .padding(.trailing, 4)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .onDisappear { enrollment.cancelRecording() }
    }

    private var phraseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("1. Choose a phrase").font(.headline)
            TextField("e.g. Hey Lantern", text: Binding(
                get: { enrollment.phrase },
                set: { enrollment.updatePhrase($0) }
            ))
            .textFieldStyle(.roundedBorder)
            .disabled(enrollment.isTraining || enrollment.isRecording)

            if let advice = enrollment.advice {
                HStack(spacing: 6) {
                    Image(systemName: adviceIcon(for: advice.severity))
                        .foregroundStyle(adviceColor(for: advice.severity))
                    Text(adviceSummary(for: advice))
                        .font(.caption)
                        .foregroundStyle(adviceColor(for: advice.severity))
                }
                ForEach(advice.warnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Aim for 2–4 distinct words (at least 3 syllables) so everyday speech rarely sounds like it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var samplesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("2. Optional voice samples (3–5 recommended)").font(.headline)
                Spacer()
                Text("\(enrollment.enrollmentCount) / \(WakeEnrollmentModel.recommendedMaxSamples)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Recording a few samples helps the detector adapt to your voice. Recordings are stored only in this wake word’s local folder for training and can be deleted anytime.")
                .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 10) {
                if enrollment.isRecording {
                    Button("Stop & Save") { enrollment.stopRecordingAndSave() }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { enrollment.cancelRecording() }
                    ProgressView(value: enrollment.recordingLevel)
                        .frame(maxWidth: 140)
                } else {
                    Button("Record sample") { enrollment.startRecording() }
                        .disabled(!enrollment.canRecordSample)
                    if enrollment.enrollmentCount > 0 {
                        Button("Delete recordings") { enrollment.deleteRecordings() }
                            .disabled(enrollment.isTraining)
                    }
                }
            }

            if !enrollment.enrollmentClips.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(enrollment.enrollmentClips, id: \.self) { clip in
                        Label(clip, systemImage: "waveform")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var prerequisitesSection: some View {
        if !enrollment.prerequisitesReady {
            VStack(alignment: .leading, spacing: 8) {
                Text("Required models").font(.headline)
                HStack(spacing: 12) {
                    if !enrollment.kokoroInstalled {
                        if settingsModel.kokoro?.downloading == true {
                            ProgressView(value: settingsModel.kokoro?.progress ?? 0) {
                                Text("Downloading Kokoro \(Int((settingsModel.kokoro?.progress ?? 0) * 100))%")
                                    .font(.caption)
                            }
                            .frame(maxWidth: 200)
                        } else {
                            Button("Download Kokoro voice") { settingsModel.downloadKokoro() }
                        }
                    }
                    if !enrollment.featuresInstalled {
                        if settingsModel.wakeFeatures?.downloading == true {
                            ProgressView(value: settingsModel.wakeFeatures?.progress ?? 0) {
                                Text("Downloading features \(Int((settingsModel.wakeFeatures?.progress ?? 0) * 100))%")
                                    .font(.caption)
                            }
                            .frame(maxWidth: 200)
                        } else {
                            Button("Download wake features (\(settingsModel.wakeFeatures?.size ?? "2.4 MB"))") {
                                settingsModel.downloadWakeFeatures()
                            }
                        }
                    }
                }
            }
        }
    }

    private var trainingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("3. Train on this Mac").font(.headline)
            let training = settingsModel.wakeTraining
            if training.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: training.progress)
                        .frame(maxWidth: .infinity)
                    Text(training.message ?? "Training \(training.phrase ?? "")…")
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("\(Int(training.progress * 100))% — runs at low priority in a separate process")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Cancel training") { enrollment.cancelTraining() }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Button("Train wake word") { enrollment.startTraining() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!enrollment.canStartTraining)
                    if training.state == "completed", let trainedPhrase = training.phrase {
                        Button("Use “\(trainedPhrase)”") { enrollment.selectPhrase(trainedPhrase) }
                    }
                }
            }

            if let error = enrollment.errorMessage ?? (training.state == "failed" ? training.error : nil) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let status = enrollment.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var savedWordsSection: some View {
        let items = enrollment.trainablePhrases
        if !items.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Local wake words").font(.headline)
                ForEach(items) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.phrase).font(.body.weight(.medium))
                                if item.model.installed {
                                    Text("Ready")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(.green.opacity(0.16), in: Capsule())
                                        .foregroundStyle(.green)
                                } else {
                                    Text("Not trained")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(item.enrollmentCount > 0
                                 ? "\(item.enrollmentCount) saved voice sample\(item.enrollmentCount == 1 ? "" : "s")"
                                 : "No voice samples stored")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.model.installed {
                            Button(settingsModel.wakePhrase?.id == item.id ? "Selected" : "Select") {
                                enrollment.selectPhrase(item.phrase)
                            }
                            .disabled(settingsModel.wakePhrase?.id == item.id)
                            .controlSize(.small)
                        }
                        if item.enrollmentCount > 0 {
                            Button("Delete recordings") { enrollment.deleteRecordings(id: item.id) }
                                .controlSize(.small)
                                .disabled(enrollment.isTraining)
                        }
                        if item.canDelete {
                            Button(item.kind == "trainablePreset" ? "Reset" : "Delete", role: .destructive) {
                                enrollment.deleteCustomModel(id: item.id)
                            }
                            .controlSize(.small)
                            .disabled(enrollment.isTraining && settingsModel.wakeTraining.id == item.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func adviceIcon(for severity: String) -> String {
        switch severity {
        case "ok": return "checkmark.circle.fill"
        case "warning": return "exclamationmark.triangle.fill"
        default: return "xmark.octagon.fill"
        }
    }

    private func adviceColor(for severity: String) -> Color {
        switch severity {
        case "ok": return .green
        case "warning": return .orange
        default: return .red
        }
    }

    private func adviceSummary(for advice: VoiceSettingsModel.WakeAdviceInfo) -> String {
        switch advice.severity {
        case "ok":
            return "Good wake phrase (\(advice.estimatedSyllables) syllables)."
        case "warning":
            return "Usable, with caveats (\(advice.estimatedSyllables) syllables)."
        default:
            return "Not a valid wake phrase."
        }
    }
}
