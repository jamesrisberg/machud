import AppKit
import BrainKit
import HUDKit
import VoiceKit

/// Process entry for the voice host.
public enum VoiceHostMain {
    /// Keychain service the voice secrets (the Grok key) are stored under.
    public static let secretsService = "com.jrisberg.machud.voice"

    /// Builds the host from the process environment (`VoiceHostEnvironment`), serves the
    /// `machud-voice` socket and runs the app loop. `makePresenter` draws the state and sends
    /// the user's input back through the `VoiceHostActing` it is given.
    @MainActor
    public static func run(makePresenter: @escaping @MainActor (VoiceHostActing) -> VoiceHostPresenting) -> Never {
        // SpeakFree's developer marker would keep every recording; retention follows the history setting.
        setenv("SPEAKFREE_DEV_MODE", "0", 1)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let host = VoiceHost(environment: VoiceHostEnvironment())
        host.start(presenter: makePresenter(host.controller))
        withExtendedLifetime(host) { app.run() }
        exit(0)
    }
}

/// A presenter that draws nothing.
@MainActor
public final class HeadlessVoicePresenter: VoiceHostPresenting {
    public init() {}
    public func render(_ state: VoiceHostState) {}
}

/// Everything one voice host process runs.
@MainActor
final class VoiceHost {
    let environment: VoiceHostEnvironment
    let controller: VoiceHostController
    private let server: HUDSocketServer
    private let commands: VoiceHostCommands
    private let brain: BrainConnection?
    private let dictation: DictationDriving
    private let models: [String: VoiceModelProviding]
    private let builtInWakeModels: [WakePhraseModel]
    private let customWake: CustomWakeCoordinator
    private let fullscreen = HUDFullscreenObserver()
    private var terminationSource: DispatchSourceSignal?

    init(environment: VoiceHostEnvironment) {
        self.environment = environment
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacHUD")
        let voiceRoot = support.appendingPathComponent("Voice")
        let modelsRoot = environment.modelsDirectory ?? voiceRoot.appendingPathComponent("Models")
        let secrets = KeychainVoiceSecretStore(service: environment.keychainService)
        let store = VoiceHostSettingsStore(directory: environment.configDirectory)

        let history = DictationHistoryLocator.live(
            machudFolder: environment.historyDirectory ?? voiceRoot.appendingPathComponent("History", isDirectory: true),
            speakFreeConfigDirectory: environment.speakFreeConfigDirectory)
        let speakFree = environment.noMicrophone
            ? nil : SpeakFreeDictation(directory: voiceRoot.appendingPathComponent("Dictation"), historyLocator: history)
        dictation = speakFree ?? SimulatedDictation()
        brain = environment.noBrain ? nil : BrainConnection()
        let kokoroDirectory = KokoroModels.directory(in: modelsRoot)
        let kokoroStore = ManifestModelStore(manifest: KokoroModels.manifest, directory: kokoroDirectory)
        let featuresStore = WakeFeaturesModelStore(modelsRoot: modelsRoot)
        models = ["kokoro": kokoroStore,
                  "parakeet": ParakeetModelStore(),
                  "wake-features": featuresStore]
        // Built-in wake models download into the same models folder the listener reads.
        let builtInWake = WakeModels.all.map { model in
            WakePhraseModel(model: model, store: ManifestModelStore(manifest: model.manifest,
                                                                    directory: model.directory(in: modelsRoot)))
        }
        self.builtInWakeModels = builtInWake
        var extraBlockedDirs: [URL] = [
            environment.speakFreeConfigDirectory.appendingPathComponent("recordings", isDirectory: true),
        ]
        if let historyDir = environment.historyDirectory {
            extraBlockedDirs.append(historyDir)
        }
        let customWake = CustomWakeCoordinator(
            modelsRoot: modelsRoot,
            builtInModels: builtInWake,
            trainer: SubprocessWakeTrainingRunner(),
            isKokoroInstalled: { kokoroStore.status.installed },
            isFeaturesInstalled: { featuresStore.status.installed },
            extraBlockedAudioDirectories: extraBlockedDirs
        )
        self.customWake = customWake
        let wakeModels = customWake.allWakeModels()
        // A wake word already on with a phrase no model detects moves to one that has a model.
        let loaded = store.load()
        let settings = loaded.resolvingWakePhrase(available: wakeModels.map(\.phrase))
        if settings != loaded {
            do { try store.save(settings) } catch {
                NSLog("MacHUDVoice: could not save the wake phrase: %@", error.localizedDescription)
            }
        }
        let conversationFile = environment.conversationFile ?? voiceRoot.appendingPathComponent("conversation.json")
        controller = VoiceHostController(
            settings: settings, dictation: dictation,
            keys: environment.noHotkeys ? nil : FnKeySource(), brain: brain,
            speaker: environment.noSpeech
                ? SilentSpeaker() : ReplySpeaker(kokoroDirectory: kokoroDirectory, secrets: secrets),
            wake: environment.noMicrophone ? nil : WakeWordListener(modelsRoot: modelsRoot),
            wakeModels: wakeModels,
            // The wake phrase is confirmed with the dictation's speech model.
            wakeConfirmer: speakFree,
            audioFiles: speakFree,
            copyTranscript: { text in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                return pasteboard.setString(text, forType: .string)
            },
            brainStateRoot: support.appendingPathComponent("Brain"),
            // The conversation is the brain's: kept only where a brain can run.
            conversationStore: environment.noBrain ? nil : ConversationFile(url: conversationFile),
            sessions: MacHUDSessions(socketPath: environment.machudSocketPath),
            feed: MacHUDFeed(socketPath: environment.machudSocketPath),
            machudTools: MacHUDToolServer.locate(
                beside: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]),
                machudSocket: environment.machudSocketPath),
            machudStatus: MacHUDStatus(socketPath: environment.machudSocketPath),
            // Every take is journaled, brain or not, beside the conversation (an isolated host's
            // beside its own socket).
            takeJournal: TakeJournalFile(url: TakeJournalFile.url(besideConversation: conversationFile)))
        server = HUDSocketServer(path: environment.socketPath, label: "machud-voice")
        commands = VoiceHostCommands(controller: controller, store: store, secrets: secrets,
                                     version: Self.version(), models: models, history: history,
                                     customWake: customWake)
    }

    func start(presenter: VoiceHostPresenting) {
        let server = self.server
        controller.onStateChange = { VoiceHostCommands.publish($0, on: server) }
        for (id, model) in models {
            model.onChange = { [weak self] in
                guard let self else { return }
                if id == "wake-features", model.status.installed {
                    controller.updateWakeModels(customWake.allWakeModels())
                }
                VoiceHostCommands.publishModels(models, wake: controller.wakeModels,
                                                wakeTraining: customWake.trainingStatus, on: server)
                // Dictation uses a newly installed speech model from the next take.
                if id == "parakeet", model.status.installed { dictation.prepareEngine() }
            }
        }
        for wake in builtInWakeModels {
            wake.store.onChange = { [weak self] in
                guard let self else { return }
                // The wake word listens as soon as its model is installed, and shared features
                // inside a built-in wake model also satisfy local presets/custom phrases.
                controller.updateWakeModels(customWake.allWakeModels())
                VoiceHostCommands.publishModels(models, wake: controller.wakeModels,
                                                wakeTraining: customWake.trainingStatus, on: server)
            }
        }
        customWake.onModelsChanged = { [weak self] updated, reloadActive in
            guard let self else { return }
            controller.updateWakeModels(updated, reloadActive: reloadActive)
            VoiceHostCommands.publishModels(models, wake: updated,
                                            wakeTraining: customWake.trainingStatus, on: server)
        }
        customWake.onTrainingChanged = { [weak self] status in
            guard let self else { return }
            controller.wakeTrainingChanged(status)
            VoiceHostCommands.publishModels(models, wake: controller.wakeModels,
                                            wakeTraining: status, on: server)
        }
        controller.presenter = presenter
        commands.onQuit = { [weak self] in self?.shutDown() }
        commands.install(on: server)
        guard server.start() else {
            NSLog("MacHUDVoice: cannot listen on %@ (in use by another voice host, or unusable)", server.path)
            exit(1)
        }
        controller.start()
        fullscreen.onChange = { [weak self] _ in self?.updateFullScreen() }
        fullscreen.start()
        updateFullScreen()
        if environment.parentPipe { watchParentPipe() }
        handleTermination()
    }

    /// Journals the takes still in flight as cancelled, throws away a take being recorded, saves
    /// the conversation, stops the socket and the brain, then exits.
    func shutDown() -> Never {
        customWake.shutDown(timeout: 0.5)
        controller.prepareToQuit()
        dictation.cancel()
        controller.flushConversation()
        server.stop()
        brain?.configure(nil)
        exit(0)
    }

    /// SIGTERM (MacHUD stopping the host) shuts down the same way as `quit`.
    private func handleTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            // Explicitly Void: `shutDown` returns Never, which Swift 6.3 cannot infer against.
            MainActor.assumeIsolated { () -> Void in
                guard let self else { return }
                self.shutDown()
            }
        }
        source.resume()
        terminationSource = source
    }

    /// The orb sits on the primary (menu-bar) screen; see `VoiceOrbScreen`. The window that made
    /// that screen full screen goes with the hide.
    private func updateFullScreen() {
        let screenID = VoiceOrbScreen.current().map(HUDScreenSnapshot.id(for:))
        let hidden = screenID.map { fullscreen.isFullScreen(screenID: $0) } ?? false
        let window = hidden ? screenID.flatMap { fullscreen.evidence(screenID: $0) } : nil
        controller.setHiddenForFullScreen(hidden, evidence: window.map {
            VoiceFullScreenEvidence($0, app: NSRunningApplication(processIdentifier: $0.ownerPID)?.localizedName)
        })
    }

    /// MacHUD holds our stdin open; end-of-file means it is gone, so the host goes too.
    private func watchParentPipe() {
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 256)
            while read(STDIN_FILENO, &buffer, buffer.count) > 0 {}
            DispatchQueue.main.async {
                MainActor.assumeIsolated { () -> Void in
                    let host = self
                    host.shutDown()
                }
            }
        }
    }

    /// The enclosing MacHUD's version (`Contents/Helpers/MacHUDVoice` → `Contents/Info.plist`),
    /// or "dev" outside an app bundle.
    static func version() -> String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            return version
        }
        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath()
        let plist = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String ?? "dev"
    }
}

extension VoiceFullScreenEvidence {
    /// The full-screen observer's window, with its owner's app name.
    init(_ window: HUDWindowSnapshot, app: String?) {
        self.init(id: window.windowID, pid: window.ownerPID, app: app, frame: VoiceRect(window.bounds), layer: window.layer)
    }
}
