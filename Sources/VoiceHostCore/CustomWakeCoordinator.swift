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
    private let blockedAudioDirectories: [URL]

    /// Fired whenever the set of wake models or enrolment counts changes.
    /// `reloadActive` is true when training finished so an active listener reloads new weights.
    var onModelsChanged: (([WakePhraseModel], _ reloadActive: Bool) -> Void)?
    /// Fired whenever the background training status changes.
    var onTrainingChanged: ((WakeTrainingStatus) -> Void)?

    nonisolated static func defaultBlockedAudioDirectories() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".config/speakfree/recordings", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/MacHUD/Voice/History", isDirectory: true),
        ]
    }

    init(
        modelsRoot: URL,
        builtInModels: [WakePhraseModel],
        trainer: WakeTrainingDriving,
        isKokoroInstalled: @escaping () -> Bool,
        isFeaturesInstalled: @escaping () -> Bool,
        extraBlockedAudioDirectories: [URL] = []
    ) {
        self.modelsRoot = modelsRoot
        self.store = CustomWakeStore(modelsRoot: modelsRoot)
        self.builtInModels = builtInModels
        self.trainer = trainer
        self.isKokoroInstalled = isKokoroInstalled
        self.isFeaturesInstalled = isFeaturesInstalled
        self.blockedAudioDirectories = Self.defaultBlockedAudioDirectories() + extraBlockedAudioDirectories
        self.trainer.onChange = { [weak self] status in
            self?.handleTrainingChange(status)
        }
    }

    var trainingStatus: WakeTrainingStatus { trainer.status }

    func shutDown(timeout: TimeInterval = 0.5) {
        trainer.shutDownAndWait(timeout: timeout)
    }

    /// Full ordered wake phrase catalog: `"Hey Computer"` preset, user custom models, then built-ins.
    func allWakeModels() -> [WakePhraseModel] {
        var result: [WakePhraseModel] = []
        let records = store.listRecords()
        let featuresInstalled = isFeaturesInstalled()
        let presetRecord = records.first { $0.id == WakeModels.heyComputerID }
        let presetCount = store.listEnrollments(forID: WakeModels.heyComputerID).count
        let presetIsBundled = !store.hasLocalWeights(forID: WakeModels.heyComputerID)
            && store.hasBundledPreset(forID: WakeModels.heyComputerID)
        result.append(.trainablePreset(
            record: presetRecord,
            weightsBytes: weightsSize(forID: WakeModels.heyComputerID),
            enrollmentCount: presetCount,
            isBundled: presetIsBundled,
            featuresInstalled: featuresInstalled
        ))
        for record in records where record.id != WakeModels.heyComputerID && !record.isPreset {
            result.append(.custom(
                record: record,
                weightsBytes: weightsSize(forID: record.id),
                featuresInstalled: featuresInstalled
            ))
        }
        result.append(contentsOf: builtInModels)
        return result
    }

    /// Finds a wake model by its id (`hey-computer`, `hey-jarvis`, custom slug) or phrase name.
    func wakeModel(matching idOrPhrase: String) -> WakePhraseModel? {
        let key = TriggerPhrase.normalize(idOrPhrase)
        return allWakeModels().first {
            $0.id == idOrPhrase || $0.matches(phrase: idOrPhrase) || TriggerPhrase.normalize($0.id) == key
        }
    }

    /// Recommended detection threshold for a wake model id or phrase (`0.53` for built-in models
    /// such as Hey Jarvis; `metadata.recommendedThreshold`, default `0.70`, for bundled Hey Computer
    /// and trained custom MLX models).
    func recommendedThreshold(forWakeWordID idOrPhrase: String) -> Double? {
        wakeModel(matching: idOrPhrase)?.recommendedThreshold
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
        let id = defaultID(forPhrase: phrase)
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
        let targetID: String
        switch validatedTargetID(forPhrase: trimmed, requestedID: requestedID) {
        case .success(let resolved): targetID = resolved
        case .failure(let error): return .failure(error)
        }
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
        let targetID: String
        switch validatedTargetID(forPhrase: trimmed, requestedID: requestedID) {
        case .success(let resolved): targetID = resolved
        case .failure(let error): return .failure(error)
        }
        guard sourcePath.hasPrefix("/") else {
            return .failure(CommandError(message: "Enrollment path must be an absolute path to a WAV file."))
        }
        let rawURL = URL(fileURLWithPath: sourcePath)
        guard !Self.isDisallowedAudioSource(rawURL, blockedDirectories: blockedAudioDirectories) else {
            return .failure(CommandError(message: "Private dictation recordings cannot be imported as wake enrollments."))
        }
        let resolvedSource = rawURL.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedSource.path) else {
            return .failure(CommandError(message: "Audio file not found at \(sourcePath)."))
        }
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
        guard let validID = validateExplicitID(id, verb: "wake delete-recordings") else {
            return .failure(CommandError(message: invalidIDMessage(id)))
        }
        guard !builtInModels.contains(where: { $0.id == validID }) else {
            return .failure(CommandError(message: "Built-in model \(validID) has no voice enrollments."))
        }
        if trainer.status.isRunning, trainer.status.id == validID {
            return .failure(CommandError(message: "Cancel training before deleting recordings for \(validID)."))
        }
        do {
            try store.deleteEnrollments(forID: validID)
            let updated = allWakeModels()
            onModelsChanged?(updated, false)
            return .success([
                "id": validID,
                "enrollmentCount": 0,
                "models": updated.map(\.json),
            ])
        } catch {
            return .failure(CommandError(message: "Could not delete enrollment recordings: \(error.localizedDescription)"))
        }
    }

    func deleteModel(id: String) -> Result<[String: Any], CommandError> {
        guard let validID = validateExplicitID(id, verb: "wake delete") else {
            return .failure(CommandError(message: invalidIDMessage(id)))
        }
        guard !builtInModels.contains(where: { $0.id == validID }) else {
            return .failure(CommandError(message: "Built-in model \(validID) cannot be deleted."))
        }
        guard validID != WakeModels.heyComputerID else {
            return .failure(CommandError(message: "Preset model \(validID) cannot be deleted."))
        }
        if trainer.status.isRunning, trainer.status.id == validID {
            return .failure(CommandError(message: "Cancel training before deleting \(validID)."))
        }
        do {
            try store.deleteModel(forID: validID)
            let updated = allWakeModels()
            onModelsChanged?(updated, false)
            return .success([
                "id": validID,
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

    private func defaultID(forPhrase phrase: String) -> String {
        if TriggerPhrase.normalize(phrase) == TriggerPhrase.normalize(WakeModels.heyComputerPhrase) {
            return WakeModels.heyComputerID
        }
        return CustomWakeStore.id(forPhrase: phrase)
    }

    private func validatedTargetID(forPhrase phrase: String, requestedID: String?) -> Result<String, CommandError> {
        if let requestedID {
            guard CustomWakeStore.isValidID(requestedID) else {
                return .failure(CommandError(message: invalidIDMessage(requestedID)))
            }
            return .success(requestedID)
        }
        return .success(defaultID(forPhrase: phrase))
    }

    private func validateExplicitID(_ id: String, verb: String) -> String? {
        CustomWakeStore.isValidID(id) ? id : nil
    }

    private func invalidIDMessage(_ id: String) -> String {
        "Invalid wake model id “\(id)”. Use lowercase letters, digits, hyphens, or underscores."
    }

    private func weightsSize(forID id: String) -> Int64 {
        guard let url = store.resolvedWeightsURL(forID: id) else { return 0 }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    /// Blocks importing from private dictation recording directories (`~/.config/speakfree/recordings`,
    /// `~/Library/Application Support/MacHUD/Voice/History`, and any configured overrides).
    /// Checks both standardized and symlink-resolved forms case-insensitively on macOS.
    static func isDisallowedAudioSource(_ url: URL, blockedDirectories: [URL] = defaultBlockedAudioDirectories()) -> Bool {
        func variants(of candidate: URL) -> [String] {
            let std = candidate.standardizedFileURL
            let resolved = std.resolvingSymlinksInPath()
            let parentResolved = std.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(std.lastPathComponent)
            return [std.path, resolved.path, parentResolved.path].map { path in
                let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
                return trimmed.lowercased()
            }
        }
        let sourcePaths = Set(variants(of: url))
        let blockedPrefixes = Set(blockedDirectories.flatMap { variants(of: $0) })
        for source in sourcePaths {
            for prefix in blockedPrefixes {
                if source == prefix || source.hasPrefix(prefix + "/") {
                    return true
                }
            }
        }
        return false
    }
}
