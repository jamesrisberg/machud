import Foundation
import SpeakFreeLib
import UniformTypeIdentifiers

/// File transcription shares the dictation model. The controller reserves it until completion,
/// including after cancellation, since an inference already running may still need to finish.
@MainActor
protocol AudioFileTranscribing: AnyObject {
    func transcribeFile(at url: URL, completion: @escaping @MainActor (Result<String, Error>) -> Void)
    func cancelFileTranscription()
}

enum AudioFileTranscriptionError: LocalizedError {
    case noModel

    var errorDescription: String? { VoiceHostController.modelMissing }
}

enum AudioFileType {
    static func accepts(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
        guard values?.isDirectory != true else { return false }
        return values?.contentType?.conforms(to: .audio) == true
            || UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
    }
}

enum FileAudioTranscription {
    /// File decoding and inference stay off the main actor. Cancellation is checked by
    /// SpeakFree between chunks; the caller keeps the model reserved until this task returns.
    static func start(at url: URL, with transcriber: Transcriber) -> Task<Result<String, Error>, Never> {
        Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try await transcriber.transcribeFile(
                    url: url, progressHandler: { _, _, _ in }, isCancelled: { Task.isCancelled })
                return .success(text)
            } catch {
                return .failure(error)
            }
        }
    }
}
