import Foundation
import VoiceKit

/// Coordinates locally trained wake models (`"Hey Computer"` preset + user custom phrases),
/// optional local enrolment recordings, phrase advice, and background low-priority training.
@MainActor
final class CustomWakeCoordinator {
    struct CommandError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    let modelsRoot: URL
    let store: CustomWakeStore
    let trainer: WakeTrainingDriving

    private let builtInModels: [WakePhraseModel]
    private let isKokoroInstalled: () -> Bool
    private let isFeaturesInstalled: () -> Bool

    /// Fired whenever the set of wake models or enrolment counts changes.
    /// `reloadActive` is true when training finished so an active listener reloads new weights.
    var onModelsChanged: (([WakePhraseModel], _ reloadActive: Bool) -> Void)?
    /// Fired whenever the background training status changes.
    var onTrainingChanged: ((WakeTrainingStatus) -> Void)?

    init(
        modelsRoot: URL,
        builtInModels: [WakePhraseModel],
        trainer: WakeTrainingDriving,
        isKokoroInstalled: @escaping () -> Bool,
        isFeaturesInstalled: @escaping () -> Bool
    ) {
        self.modelsRoot = modelsRoot
        self.store = CustomWakeStore(modelsRoot: modelsRoot)
        self.builtInModels = builtInModels
        self.trainer = trainer
        self.isKokoroInstalled = isKokoroInstalled
        self.isFeaturesInstalled = isFeaturesInstalled
        self.trainer.onChange = { [weak self] status in
            self?.handleTrainingChange(status)
        }
    }

    var trainingStatus: WakeTrainingStatus { trainer.status }

    /// Full ordered wake phrase catalog: `"Hey Computer"` preset, user custom models, then built-ins.
    func allWakeModels() -> [WakePhraseModel] {
        var result: [WakePhraseModel] = []
        let records = store.listRecords()
        let presetRecord = records.first { $0.id == WakeModels.heyComputerID }
        let presetCount = store.listEnrollments(forID: WakeModels.heyComputerID).count
        result.append(.trainablePreset(
            record: presetRecord,
            weightsBytes: weightsSize(forID: WakeModels.heyComputerID),
            enrollmentCount: presetCount
        ))
        for record in records where record.id != WakeModels.heyComputerID && !record.isPreset {
            result.append(.custom(record: record, weightsBytes: weightsSize(forID: record.id)))
        }
        result.append(contentsOf: builtInModels)
        return result
    }

    func statusPayload() -> [String: Any] {
        [
            "models": allWakeModels().map(\.json),
            "training": trainer.status.json,
            "prerequisites": [
                "kokoroInstalled": isKokoroInstalled(),
                "featuresInstalled": isFeaturesInstalled(),
            ],
        ]
    }

    func advice(for phrase: String) -> [String: Any] {
        let advice = WakePhraseAdvice.assess(phrase)
        let id = resolvedID(forPhrase: phrase, requestedID: nil)
        let clips = store.listEnrollments(forID: id).map(\.lastPathComponent)
        return [
            "phrase": phrase,
            "normalized": advice.normalized,
            "id": id,
            "wordCount": advice.wordCount,
            "estimatedSyllables": advice.syllableCount,
            "severity": advice.severity.rawValue,
            "isValid": advice.isValid,
            "warnings": advice.warnings,
            "enrollmentCount": clips.count,
            "enrollments": clips,
        ]
    }

    func startTraining(phrase: String, id requestedID: String? = nil, isPreset requestedPreset: Bool? = nil)
        -> Result<WakeTrainingStatus, CommandError>
    {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let advice = WakePhraseAdvice.assess(trimmed)
        guard advice.isValid else {
            return .failure(CommandError(message: advice.warnings.first ?? "Enter a valid wake phrase."))
        }
        let targetID = resolvedID(forPhrase: trimmed, requestedID: requestedID)
        if builtInModels.contains(where: { $0.id == targetID }) {
            return .failure(CommandError(message: "“\(targetID)” is a built-in wake model and cannot be overwritten."))
        }
        guard !trainer.status.isRunning else {
            return .failure(CommandError(message: "Wake word training is already running."))
        }
        guard isKokoroInstalled() else {
            return .failure(CommandError(message: "Download the Kokoro voice model before training a wake word."))
        }
        guard isFeaturesInstalled() else {
            return .failure(CommandError(message: "Download the wake feature models before training a wake word."))
        }
        let isPreset = requestedPreset ?? (targetID == WakeModels.heyComputerID)
        if let error = trainer.start(phrase: trimmed, id: targetID, isPreset: isPreset, modelsRoot: modelsRoot) {
            return .failure(CommandError(message: error))
        }
        return .success(trainer.status)
    }

    func cancelTraining() -> WakeTrainingStatus {
        trainer.cancel()
        return trainer.status
    }

    func addEnrollment(phrase: String, id requestedID: String?, sourcePath: String) -> Result<[String: Any], CommandError> {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let advice = WakePhraseAdvice.assess(trimmed)
        guard advice.isValid else {
            return .failure(CommandError(message: advice.warnings.first ?? "Enter a valid wake phrase."))
        }
        guard sourcePath.hasPrefix("/") else {
            return .failure(CommandError(message: "Enrollment path must be an absolute path to a WAV file."))
        }
        let resolvedSource = URL(fileURLWithPath: sourcePath).standardizedFileURL.resolvingSymlinksInPath()
        guard !Self.isDisallowedAudioSource(resolvedSource) else {
            return .failure(CommandError(message: "Private dictation recordings cannot be imported as wake enrollments."))
        }
        guard FileManager.default.fileExists(atPath: resolvedSource.path) else {
            return .failure(CommandError(message: "Audio file not found at \(sourcePath)."))
        }
        let targetID = resolvedID(forPhrase: trimmed, requestedID: requestedID)
        if builtInModels.contains(where: { $0.id == targetID }) {
            return .failure(CommandError(message: "Built-in model \(targetID) does not accept voice enrollments."))
        }
        let isPreset = targetID == WakeModels.heyComputerID
        do {
            let savedURL = try store.importEnrollment(from: resolvedSource, id: targetID, phrase: trimmed, isPreset: isPreset)
            let clips = store.listEnrollments(forID: targetID).map(\.lastPathComponent)
            onModelsChanged?(allWakeModels(), false)
            return .success([
                "id": targetID,
                "phrase": trimmed,
                "clip": savedURL.lastPathComponent,
                "enrollmentCount": clips.count,
                "enrollments": clips,
                "models": allWakeModels().map(\.json),
            ])
        } catch {
            return .failure(CommandError(message: "Could not import enrollment recording: \(error.localizedDescription)"))
        }
    }

    func deleteEnrollments(id: String) -> Result<[String: Any], CommandError> {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .failure(CommandError(message: "wake delete-recordings needs id=."))
        }
        guard !builtInModels.contains(where: { $0.id == cleanID }) else {
            return .failure(CommandError(message: "Built-in model \(cleanID) has no voice enrollments."))
        }
        do {
            try store.deleteEnrollments(forID: cleanID)
            let updated = allWakeModels()
            onModelsChanged?(updated, false)
            return .success([
                "id": cleanID,
                "enrollmentCount": 0,
                "models": updated.map(\.json),
            ])
        } catch {
            return .failure(CommandError(message: "Could not delete enrollment recordings: \(error.localizedDescription)"))
        }
    }

    func deleteModel(id: String) -> Result<[String: Any], CommandError> {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .failure(CommandError(message: "wake delete needs id=."))
        }
        guard !builtInModels.contains(where: { $0.id == cleanID }) else {
            return .failure(CommandError(message: "Built-in model \(cleanID) cannot be deleted."))
        }
        if trainer.status.isRunning, trainer.status.id == cleanID {
            return .failure(CommandError(message: "Cancel training before deleting \(cleanID)."))
        }
        do {
            try store.deleteModel(forID: cleanID)
            let updated = allWakeModels()
            onModelsChanged?(updated, false)
            return .success([
                "id": cleanID,
                "deleted": true,
                "models": updated.map(\.json),
            ])
        } catch {
            return .failure(CommandError(message: "Could not delete wake model: \(error.localizedDescription)"))
        }
    }

    // MARK: - Helpers

    private func handleTrainingChange(_ status: WakeTrainingStatus) {
        if status.state == .completed {
            onModelsChanged?(allWakeModels(), true)
        }
        onTrainingChanged?(status)
    }

    private func resolvedID(forPhrase phrase: String, requestedID: String?) -> String {
        if let requestedID {
            let clean = requestedID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty { return clean }
        }
        if TriggerPhrase.normalize(phrase) == TriggerPhrase.normalize(WakeModels.heyComputerPhrase) {
            return WakeModels.heyComputerID
        }
        return CustomWakeStore.id(forPhrase: phrase)
    }

    private func weightsSize(forID id: String) -> Int64 {
        let url = store.weightsURL(forID: id)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    /// Blocks importing from private dictation recording directories (`~/.config/speakfree/recordings`
    /// or `~/Library/Application Support/MacHUD/Voice/History`).
    static func isDisallowedAudioSource(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let blockedPrefixes = [
            home + "/.config/speakfree/recordings",
            home + "/Library/Application Support/MacHUD/Voice/History",
        ]
        return blockedPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
