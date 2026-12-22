import Foundation

struct SemanticError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The private tree is separate from both the user's DigUp installation and Spotlight.
struct SemanticStorage: Sendable {
    let root: URL
    var assets: URL { root.appendingPathComponent("digup-0.6.2", isDirectory: true) }
    var helper: URL { assets.appendingPathComponent("digup") }
    var index: URL { root.appendingPathComponent("index", isDirectory: true) }
    var mount: URL { root.appendingPathComponent("volume", isDirectory: true) }
    var staging: URL { root.appendingPathComponent("download", isDirectory: true) }
    var config: URL { root.appendingPathComponent("settings.json") }
    private var marker: URL { root.appendingPathComponent(".machud-owned") }
    private var signature: Data { Data("MacHUD semantic storage 1".utf8) }

    func validate(create: Bool = false) throws {
        let fm = FileManager.default
        if create, !fm.fileExists(atPath: root.path) {
            try fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try signature.write(to: marker, options: .withoutOverwriting)
        }
        guard root.standardizedFileURL.resolvingSymlinksInPath().path == root.path,
              (try? Data(contentsOf: marker)) == signature,
              [index, assets, staging, mount, config, marker].allSatisfy({ !Self.isLink($0) }) else {
            throw SemanticError("Unsafe or unrecognized semantic storage. Check the MacHUD data folder.")
        }
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    func remove(_ target: URL) throws {
        try validate()
        guard target == index || target == assets || target == staging else { throw CocoaError(.fileWriteNoPermission) }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    }

    /// Mount outside staging so interrupted cleanup can never recurse into a volume.
    func detachImage() throws {
        try validate()
        guard FileManager.default.fileExists(atPath: mount.path),
              try mount.resourceValues(forKeys: [.isVolumeKey]).isVolume == true else { return }
        try SemanticAssets.verifyHelper(mount.appendingPathComponent("DigUp.app/Contents/Helpers/digup"))
        guard AppInstaller.run("/usr/bin/hdiutil", ["detach", mount.path]).0 == 0 else {
            throw SemanticError("Could not eject the DigUp disk image. Close any open files on it and retry.")
        }
    }

    var installed: Bool {
        FileManager.default.isExecutableFile(atPath: helper.path) && SemanticAssets.models.allSatisfy {
            DocumentVersion.at(assets.appendingPathComponent($0.name).path)?.size == Int64($0.bytes)
        }
    }
}

enum SemanticAssets {
    struct Part: Sendable {
        let name: String
        let bytes: Int
        let digest: String
        let url: URL
        func verify(_ file: URL) throws {
            guard !SemanticStorage.isLink(file) else { throw CocoaError(.fileReadNoPermission) }
            do { try AppInstaller.verify(file, size: bytes, sha256: digest) }
            catch { throw SemanticError("Could not verify \(name). Download again.") }
        }
    }

    static let disk = Part(name: "DigUp.dmg", bytes: 8_910_941,
                           digest: "043033bdbe0c7c5fcb56545711c19d0ccf2cb9be58798d0e47f7c35e902cc5fd",
                           url: URL(string: "https://github.com/ARahim3/DigUp/releases/download/v0.6.2/DigUp-0.6.2.dmg")!)
    static let helperDigest = "c333e259196b1a4426234716bcce0e2e1ada2660c6aba3be850074707ae3650b"
    static let modelURL = URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/bfcd298762cc34d0357ece5ebdd31791a3a374d8/")!
    static let models = [
        Part(name: "embeddinggemma-2-Q8_0.gguf", bytes: 309_855_456,
             digest: "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135",
             url: modelURL.appendingPathComponent("embeddinggemma-2-Q8_0.gguf")),
        Part(name: "mmproj-embeddinggemma-2-Q8_0.gguf", bytes: 554_821_024,
             digest: "c4a8a52691ecef40618438928bdf9e68379b854e24166f292592353db0aab64f",
             url: modelURL.appendingPathComponent("mmproj-embeddinggemma-2-Q8_0.gguf"))
    ]
    static let total = models.reduce(disk.bytes) { $0 + $1.bytes }

    static func verifyHelper(_ url: URL) throws {
        guard !SemanticStorage.isLink(url), (try? AppInstaller.sha256Hex(url)) == helperDigest else {
            throw SemanticError("The DigUp helper could not be verified. Download it again.")
        }
    }

    // Extract only the standalone signed helper and notices from the pinned, notarized release.
    static func extract(_ image: URL, into folder: URL, store: SemanticStorage) throws {
        let mount = store.mount
        let (status, _) = AppInstaller.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse",
            "-noautoopen", "-mountpoint", mount.path, image.path])
        guard status == 0 else { throw SemanticError("Could not open the verified DigUp disk image.") }
        do {
            try copyHelper(from: mount.appendingPathComponent("DigUp.app"), into: folder)
        } catch {
            try store.detachImage()
            throw error
        }
        try store.detachImage()
    }

    private static func copyHelper(from app: URL, into folder: URL) throws {
        let helper = app.appendingPathComponent("Contents/Helpers/digup")
        guard AppInstaller.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]).0 == 0,
              AppInstaller.run("/usr/bin/codesign", ["--verify", "--strict", "-R=anchor apple generic and certificate leaf[subject.OU] = \"AXJ3D85GPJ\"", helper.path]).0 == 0
        else { throw SemanticError("macOS could not verify the DigUp developer signature.") }
        try verifyHelper(helper)
        let fm = FileManager.default
        try fm.copyItem(at: helper, to: folder.appendingPathComponent("digup"))
        try fm.copyItem(at: app.appendingPathComponent("Contents/Resources/Acknowledgements.txt"),
                        to: folder.appendingPathComponent("Acknowledgements.txt"))
    }

    static func download(_ store: SemanticStorage, progress: @escaping @Sendable (Double) -> Void) async throws {
        try store.validate(create: true)
        let fm = FileManager.default
        try store.detachImage()
        let staging = store.staging
        try store.remove(staging)
        let payload = staging.appendingPathComponent("payload")
        try fm.createDirectory(at: payload, withIntermediateDirectories: true)
        defer { try? store.remove(staging) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 1800
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "MacHUD"]
        var received = 0
        for part in [disk] + models {
            try Task.checkCancellation()
            let base = received
            let target = (part.name == disk.name ? staging : payload).appendingPathComponent(part.name)
            let transfer = Transfer(part: part, target: target) { count in
                progress(Double(base + count) / Double(total))
            }
            try await transfer.run(configuration)
            try Task.checkCancellation()
            try part.verify(target)
            if part.name == disk.name { try extract(target, into: payload, store: store) }
            received += part.bytes
            progress(Double(received) / Double(total))
        }
        try Task.checkCancellation()
        try store.validate()
        try store.remove(store.assets)
        try fm.moveItem(at: payload, to: store.assets)
    }

    /// Each transfer owns one task. URLSession serializes its delegate callbacks
    /// and finishes cancellation before staging can be removed or reused.
    private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let part: Part
        let target: URL
        let report: @Sendable (Int) -> Void
        private var completion: CheckedContinuation<Void, Error>?
        private var result: Result<Void, Error>?

        init(part: Part, target: URL, report: @escaping @Sendable (Int) -> Void) {
            self.part = part
            self.target = target
            self.report = report
        }

        func run(_ configuration: URLSessionConfiguration) async throws {
            // Cancellation can arrive before the continuation has been installed.
            let callbacks = OperationQueue()
            callbacks.maxConcurrentOperationCount = 1
            callbacks.isSuspended = true
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: callbacks)
            defer { session.invalidateAndCancel() }
            let task = session.downloadTask(with: part.url)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    completion = continuation
                    task.resume()
                    callbacks.isSuspended = false
                }
            } onCancel: { task.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64,
                        totalBytesWritten count: Int64, totalBytesExpectedToWrite: Int64) {
            if count > part.bytes { downloadTask.cancel() }
            if count / 1_048_576 != (count - written) / 1_048_576 { report(Int(count)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            result = Result {
                guard let http = downloadTask.response as? HTTPURLResponse,
                      http.statusCode == 200, http.url?.scheme == "https" else {
                    throw SemanticError("Download failed for \(part.name). Check your connection and retry.")
                }
                try FileManager.default.moveItem(at: location, to: target)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { completion?.resume(throwing: error) }
            else { completion?.resume(with: result ?? .failure(SemanticError("Incomplete model download."))) }
            completion = nil
        }
    }
}
