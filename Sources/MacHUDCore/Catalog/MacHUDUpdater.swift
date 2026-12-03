import AppKit
import Sparkle

/// Sparkle owns updates to the running umbrella app. Sibling apps use the catalog installer.
@MainActor
final class MacHUDUpdater: NSObject, SPUStandardUserDriverDelegate {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    private var pendingVersion: String?

    override init() {
        super.init()
        controller.startUpdater()
    }

    func check() -> Bool {
        guard controller.updater.canCheckForUpdates else { return false }
        controller.checkForUpdates(nil)
        return true
    }

    func menuItem() -> NSMenuItem {
        let title = pendingVersion.map { "MacHUD \($0) Available…" } ?? "Check for Updates…"
        let item = NSMenuItem(title: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        item.target = controller
        return item
    }

    func automaticChecksItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Automatically Check for MacHUD Updates",
                              action: #selector(toggleAutomaticChecks), keyEquivalent: "")
        item.target = self
        item.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
        return item
    }

    @objc private func toggleAutomaticChecks() {
        controller.updater.automaticallyChecksForUpdates.toggle()
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !state.userInitiated {
            MainActor.assumeIsolated { pendingVersion = update.displayVersionString }
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { pendingVersion = nil }
    }
}
