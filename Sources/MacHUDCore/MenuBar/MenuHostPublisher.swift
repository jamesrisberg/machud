import AppKit
import HUDKit

/// Keeps `host.json` (HUDKit's `HUDMenuHost`) saying whether this MacHUD hosts the sibling
/// apps' menus (`hostsMenus`, so `HUDStatusItemPolicy` hides or shows their status items) and
/// command shortcuts (`hostsHotkeys`, so `HUDCommandHotKeys` releases or reclaims their default
/// chords): written at launch and every `refreshInterval`, rewritten when either flag changes,
/// removed on quit (only if it is still ours).
@MainActor
final class MenuHostPublisher {
    static let refreshInterval: TimeInterval = 60

    /// `MACHUD_HOST_FILE`, else `host.json` beside an isolated instance's config (`Env.configURL`:
    /// its `MACHUD_CONFIG`, or the folder beside its `MACHUD_SOCKET`), else the shared
    /// `HUDMenuHost.defaultURL`: an isolated instance never tells the real siblings to hide
    /// their icons.
    nonisolated static var fileURL: URL {
        if let path = Env.value("HOST_FILE"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        if let config = Env.configURL { return config.deletingLastPathComponent().appendingPathComponent("host.json") }
        return HUDMenuHost.defaultURL
    }

    let url: URL
    let bundleID: String
    let pid: Int32
    private(set) var hostsMenus = false
    private(set) var hostsHotkeys = false
    private(set) var isPublished = false
    private var timer: Timer?

    init(url: URL = MenuHostPublisher.fileURL,
         bundleID: String = Bundle.main.bundleIdentifier ?? ExternalAppCatalog.ownBundleID,
         pid: Int32 = getpid()) {
        self.url = url
        self.bundleID = bundleID
        self.pid = pid
    }

    /// Publishes now with `hostsMenus` (and optional `hostsHotkeys`) and keeps refreshing it.
    func start(hostsMenus: Bool, hostsHotkeys: Bool = false) {
        self.hostsMenus = hostsMenus
        self.hostsHotkeys = hostsHotkeys
        write()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.write() }
        }
        timer?.tolerance = 5
    }

    /// Follows a menu-hosting config change; writes only when the flag changed.
    func update(hostsMenus: Bool) {
        guard hostsMenus != self.hostsMenus || !isPublished else { return }
        self.hostsMenus = hostsMenus
        write()
    }

    /// Follows a shortcut-hosting change; writes synchronously when the flag changed.
    func update(hostsHotkeys: Bool) {
        guard hostsHotkeys != self.hostsHotkeys || !isPublished else { return }
        self.hostsHotkeys = hostsHotkeys
        write()
    }

    /// Removes the file (quit). The siblings see it vanish and restore their icons and shortcuts.
    func withdraw() {
        timer?.invalidate()
        timer = nil
        HUDMenuHost.remove(at: url, ifOwnedBy: pid)
        isPublished = false
        hostsHotkeys = false
    }

    func write() {
        do {
            try HUDMenuHost(pid: pid, bundleID: bundleID, hostsMenus: hostsMenus,
                            hostsHotkeys: hostsHotkeys).write(to: url)
            isPublished = true
        } catch {
            NSLog("MacHUD: could not write %@: %@", url.path, "\(error)")
        }
    }

    var json: [String: Any] {
        ["file": url.path, "hostsMenus": hostsMenus, "hostsHotkeys": hostsHotkeys, "published": isPublished]
    }
}
