import Combine
import Foundation
import VoiceKit

/// A VoiceKit model's files through its `ModelStore` (the Kokoro reply voice, a wake model):
/// pinned by size and SHA-256, each verified before it is installed, readiness marked only
/// after the whole set passes. `ReplySpeaker` picks Kokoro up for the next reply, and the wake
/// word listens, once the files are in place.
@MainActor
final class ManifestModelStore: VoiceModelProviding {
    var onChange: (() -> Void)?
    private let store: ModelStore
    private var observation: AnyCancellable?

    init(manifest: ModelManifest, directory: URL,
         downloader: ModelStore.Downloader? = nil) {
        store = downloader.map { ModelStore(manifest: manifest, directory: directory, downloader: $0) }
            ?? ModelStore(manifest: manifest, directory: directory)
        // `objectWillChange` fires before the change lands; report it once it has.
        observation = store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.onChange?() } }
    }

    var status: VoiceModelStatus {
        VoiceModelStatus(installed: store.isReady, downloading: store.isDownloading,
                         progress: store.isReady ? 1 : store.progress, bytes: store.manifest.totalBytes,
                         error: store.error.isEmpty ? nil : store.error)
    }

    func download() {
        guard !store.isReady, !store.isDownloading else { return }
        store.download()
    }
}

/// Shared openWakeWord feature-extraction models (`melspectrogram.onnx` + `embedding_model.onnx`)
/// needed for `"Hey Computer"` and custom wake words.
///
/// Reuses already-installed built-in wake model files (e.g. Hey Jarvis) when present so users
/// never download duplicate feature ONNX files; otherwise downloads only `WakeModels.featuresManifest`.
@MainActor
final class WakeFeaturesModelStore: VoiceModelProviding {
    var onChange: (() -> Void)? {
        didSet { inner.onChange = onChange }
    }
    private let modelsRoot: URL
    private let inner: ManifestModelStore

    init(modelsRoot: URL, downloader: ModelStore.Downloader? = nil) {
        self.modelsRoot = modelsRoot
        self.inner = ManifestModelStore(
            manifest: WakeModels.featuresManifest,
            directory: WakeModels.featuresDirectory(in: modelsRoot),
            downloader: downloader
        )
    }

    var status: VoiceModelStatus {
        if WakeModels.resolvedFeaturesDirectory(in: modelsRoot) != nil {
            return VoiceModelStatus(
                installed: true,
                downloading: false,
                progress: 1,
                bytes: WakeModels.featuresManifest.totalBytes,
                error: nil
            )
        }
        return inner.status
    }

    func download() {
        guard WakeModels.resolvedFeaturesDirectory(in: modelsRoot) == nil else { return }
        inner.download()
    }
}
