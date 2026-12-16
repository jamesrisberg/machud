import AppKit
import Combine
import HUDKit
import SwiftUI

/// One settings source: MacHUD itself (`"machud"`) or a discovered sibling app that speaks
/// `settings get/set` over its socket and declares optional manifest `commands` and `search`.
struct SettingsSource: Equatable {
    /// "machud" (MacHUD itself) or the app's bundle id.
    var id: String
    var title: String
    var symbol: String
    var socketPath: String
    /// The schema its bundle ships, so a stopped app still shows its settings and is searchable.
    var bundleSchema: HUDSettingsSchema?
    var isRunning: Bool
    /// MacHUD itself cannot be launched from its own window.
    var canLaunch: Bool
    /// Bundle path on disk, used for showing the app's icon in the sidebar and page header.
    var bundleURL: URL? = nil
    /// Usable manifest commands declared by the app (shown above settings on the per-app page).
    var commands: [HUDCommand] = []
    /// Present when the app answers the `search` verb with rows for MacHUD's search bar.
    var searchSpec: HUDSearchSpec? = nil
}

/// Loads and saves one app's settings over its socket. Socket I/O runs off the main thread.
@MainActor
final class SettingsTabModel: ObservableObject, Identifiable {
    enum Status: Equatable {
        case loading, ready, notRunning
        case failed(String)

        var text: String {
            switch self {
            case .loading: return "loading"
            case .ready: return "ready"
            case .notRunning: return "notRunning"
            case .failed(let why): return "failed: \(why)"
            }
        }
    }

    @Published private(set) var source: SettingsSource
    @Published private(set) var form = SettingsForm(sections: [])
    @Published private(set) var status: Status = .loading
    @Published var lastError: String?
    /// Where the schema came from: "socket", "bundle" or "none".
    private(set) var schemaOrigin = "none"
    var launch: (() -> Void)?

    nonisolated var id: String { sourceID }
    private nonisolated let sourceID: String

    init(source: SettingsSource) {
        self.source = source
        sourceID = source.id
    }

    func update(_ source: SettingsSource) { self.source = source }

    /// Fetches the schema (over the socket, else the bundle's) and the current values.
    func load(completion: (() -> Void)? = nil) {
        guard source.isRunning else {
            form = SettingsForm.build(schema: source.bundleSchema, values: [:])
            schemaOrigin = source.bundleSchema == nil ? "none" : "bundle"
            status = .notRunning
            completion?()
            return
        }
        status = .loading
        let path = source.socketPath
        DispatchQueue.global(qos: .userInitiated).async {
            var client = HUDSocketClient(path: path, timeout: 3)
            client.timeout = 3
            let schemaReply = try? client.request("settings", args: ["action": "schema"])
            let result: Result<[String: Any], Error> = Result { try client.request("settings", args: ["action": "get"]) }
            let box = UncheckedBox((schemaReply, result))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let (schemaReply, result) = box.value
                    self.finishLoad(schemaReply: schemaReply, result: result)
                    completion?()
                }
            }
        }
    }

    private func finishLoad(schemaReply: [String: Any]?, result: Result<[String: Any], Error>) {
        var schema = source.bundleSchema
        schemaOrigin = schema == nil ? "none" : "bundle"
        if schemaReply?["ok"] as? Bool == true, let s = schemaReply?["schema"].flatMap(HUDSettingsSchema.init(json:)) {
            schema = s
            schemaOrigin = "socket"
        }
        switch result {
        case .success(let reply) where reply["ok"] as? Bool == true:
            form = SettingsForm.build(schema: schema, values: reply["settings"] as? [String: Any] ?? [:])
            status = .ready
        case .success(let reply):
            form = SettingsForm.build(schema: schema, values: [:])
            status = .failed(reply["error"] as? String ?? "settings get failed")
        case .failure(let error):
            form = SettingsForm.build(schema: schema, values: [:])
            status = .failed("\(error)")
        }
    }

    /// Sends one value; the app's reply (its settings after the change) refreshes the form.
    func set(_ row: SettingsForm.Row, _ value: HUDSettingValue) {
        guard let wire = SettingsForm.wireValue(value, for: row) else {
            lastError = "\(row.title): not a valid value"
            return
        }
        guard wire != row.text || row.isDefault else { return }
        let path = source.socketPath
        let key = row.key
        DispatchQueue.global(qos: .userInitiated).async {
            let client = HUDSocketClient(path: path, timeout: 3)
            let result: Result<[String: Any], Error> = Result { try client.request("settings", args: ["action": "set", key: wire]) }
            let box = UncheckedBox(result)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch box.value {
                    case .success(let reply) where reply["ok"] as? Bool == true:
                        self.lastError = nil
                        self.load()
                    case .success(let reply):
                        self.lastError = reply["error"] as? String ?? "settings set failed"
                        self.load()
                    case .failure(let error):
                        self.lastError = "\(error)"
                    }
                }
            }
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = ["id": source.id, "title": source.title, "status": status.text,
                                "schema": schemaOrigin, "sections": form.json]
        if !source.commands.isEmpty { d["commands"] = source.commands.map(\.id) }
        if let lastError { d["lastError"] = lastError }
        return d
    }
}

@MainActor
final class SettingsWindowModel: ObservableObject {
    @Published var tabs: [SettingsTabModel] = []
    @Published var selection: String = ""
    /// The "Shortcuts" page (MacHUD + every discovered app's commands).
    @Published var shortcuts: ShortcutsTabModel? {
        didSet {
            shortcutsCancellable = shortcuts?.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }
    private var shortcutsCancellable: AnyCancellable?
    /// The "Search" page (activation, built-in sources, app search providers, commands).
    @Published var searchTab: SearchTabModel?
    /// The "Apps" page (catalog installs), when the catalog is wired up.
    @Published var apps: AppsTabModel?
    /// The "Voice" and "Brain" pages, when the voice host is wired up.
    @Published var voice: VoiceSettingsModel?
    /// The "Loadouts" page, when the loadout library is wired up.
    @Published var loadouts: LoadoutsTabModel?
    /// Cross-app settings search query typed at the top of the sidebar.
    @Published var searchQuery: String = ""
    /// Currently highlighted setting or command navigated to via search.
    @Published var highlightedSetting: SettingsHighlight?

    /// Built-in sidebar page ids in sidebar order (after General/`machud`).
    var builtInTabIDs: [String] {
        (shortcuts == nil ? [] : [ShortcutsTabModel.tabID])
            + (searchTab == nil ? [] : [SearchTabModel.tabID])
            + (loadouts == nil ? [] : [LoadoutsTabModel.tabID])
            + (voice == nil ? [] : [VoiceSettingsModel.voiceTabID, VoiceSettingsModel.brainTabID])
            + (apps == nil ? [] : [AppsTabModel.tabID])
    }

    /// MacHUD's own settings tab (`"machud"`), shown as General.
    var generalTab: SettingsTabModel? { tabs.first { $0.id == "machud" } ?? tabs.first }

    /// Discovered sibling app tabs (every tab other than MacHUD).
    var appTabs: [SettingsTabModel] { tabs.filter { $0.id != "machud" } }

    /// Resolves a `settings-window show tab=<value>` argument to a sidebar page id.
    func resolveSelection(_ select: String, tabs: [SettingsTabModel]? = nil) -> String? {
        let key = select.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = key.lowercased()
        let pool = tabs ?? self.tabs
        if lower == "general" || lower == "machud" {
            return pool.first(where: { $0.id == "machud" })?.id ?? "machud"
        }
        if builtInTabIDs.contains(lower) { return lower }
        if let exact = pool.first(where: { $0.id == key }) { return exact.id }
        if let named = pool.first(where: { $0.source.title.caseInsensitiveCompare(key) == .orderedSame }) { return named.id }
        return nil
    }

    /// Live search hits across every setting of every discovered app (from static schemas) and MacHUD.
    var searchResults: [SettingsSearchItem] {
        guard !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let loadedForms = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0.form) })
        let index = SettingsSearchIndex.build(
            sources: tabs.map(\.source),
            loadedForms: loadedForms,
            hasLoadouts: loadouts != nil,
            hasVoice: voice != nil,
            hasApps: apps != nil
        )
        return index.search(searchQuery)
    }

    /// Navigates to the hit's page and highlights/scrolls to its setting or command.
    func selectSearchHit(_ hit: SettingsSearchItem) {
        selection = hit.pageID
        if hit.pageID == ShortcutsTabModel.tabID {
            highlightedSetting = nil
            shortcuts?.filterText = ""
            shortcuts?.highlightedID = hit.targetKey
            shortcuts?.reload()
        } else if let targetKey = hit.targetKey {
            highlightedSetting = SettingsHighlight(pageID: hit.pageID, targetID: targetKey)
        } else {
            highlightedSetting = nil
        }
    }

    /// Whether a search hit in the sidebar is the currently navigated target (including
    /// legacy `hotkeys.*` hits redirected to Shortcuts).
    func isSearchHitSelected(_ hit: SettingsSearchItem) -> Bool {
        guard selection == hit.pageID else { return false }
        guard let targetKey = hit.targetKey else { return true }
        if hit.pageID == ShortcutsTabModel.tabID {
            return shortcuts?.highlightedID == targetKey
        }
        return highlightedSetting?.pageID == hit.pageID && highlightedSetting?.targetID == targetKey
    }

    /// Jumps from an app's command list or Search page straight to that command in Shortcuts.
    func jumpToShortcut(appID: String, commandID: String) {
        let entryID = "\(appID)/\(commandID)"
        highlightedSetting = nil
        shortcuts?.filterText = ""
        shortcuts?.highlightedID = entryID
        shortcuts?.reload()
        selection = ShortcutsTabModel.tabID
    }
}

/// The shared settings window: a clean sidebar (General, Shortcuts, Search, Loadouts, Voice,
/// Brain, Apps, then discovered apps) with cross-app settings search. `settings-window show|hide`.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model = SettingsWindowModel()
    /// The tabs to show, MacHUD first.
    var sources: () -> [SettingsSource] = { [] }
    /// Launches the app with this id (a stopped app's page offers it).
    var launch: ((String) -> Void)?
    /// Runs each time the window is shown (the Apps page refreshes from it).
    var onShow: (() -> Void)?
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    /// Rebuilds the sources, reloads every page, and brings the window up. `completion` runs
    /// once every tab has loaded.
    func show(select: String? = nil, activate: Bool = true, completion: (() -> Void)? = nil) {
        refreshTabs()
        model.shortcuts?.refreshAndReload()
        model.searchTab?.reload()
        model.loadouts?.reload()
        onShow?()
        if let select, let resolved = model.resolveSelection(select) {
            model.selection = resolved
        }
        if model.selection.isEmpty || !(model.tabs.contains(where: { $0.id == model.selection })
                                         || model.builtInTabIDs.contains(model.selection)) {
            model.selection = model.generalTab?.id ?? model.builtInTabIDs.first ?? ""
        }
        let window = self.window ?? makeWindow()
        self.window = window
        if activate { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
        else { window.orderFrontRegardless() }
        let group = DispatchGroup()
        for tab in model.tabs {
            group.enter()
            tab.load { group.leave() }
        }
        if let voice = model.voice {
            group.enter()
            voice.load { group.leave() }
        }
        group.notify(queue: .main) { completion?() }
    }

    func hide() { window?.orderOut(nil) }

    func tab(matching key: String) -> SettingsTabModel? {
        model.tabs.first { $0.id == key }
            ?? model.tabs.first { $0.source.title.caseInsensitiveCompare(key) == .orderedSame }
    }

    var json: [String: Any] {
        var d: [String: Any] = ["visible": isVisible, "selected": model.selection, "tabs": model.tabs.map(\.json)]
        if let shortcuts = model.shortcuts { d["shortcuts"] = shortcuts.json }
        if let searchTab = model.searchTab { d["search"] = searchTab.json }
        if let apps = model.apps { d["apps"] = apps.json }
        if let loadouts = model.loadouts { d["loadouts"] = loadouts.json }
        if let voice = model.voice { d["voice"] = voice.json }
        return d
    }

    private func refreshTabs() {
        let sources = self.sources()
        model.tabs = sources.map { source in
            let tab = model.tabs.first { $0.id == source.id } ?? SettingsTabModel(source: source)
            tab.update(source)
            let id = source.id
            tab.launch = source.canLaunch ? { [weak self] in
                self?.launch?(id)
                // Look again once it has had a moment to start listening.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { self?.show(select: id) }
                }
            } : nil
            return tab
        }
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 620),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "MacHUD Settings"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.minSize = CGSize(width: 680, height: 420)
        w.identifier = NSUserInterfaceItemIdentifier("machud.settings")
        w.delegate = self
        let glass = HUDGlassView(frame: w.contentView!.bounds, style: .plain)
        glass.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: SettingsWindowView(model: model))
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.addSubview(host)
        w.contentView = glass
        w.center()
        w.setFrameAutosaveName("MacHUDSettingsWindow")
        return w
    }
}

// MARK: - Views

struct SettingsWindowView: View {
    @ObservedObject var model: SettingsWindowModel

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebarView(model: model)
                .frame(width: 224)
                .background(Color.black.opacity(0.18))
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1)
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var detailPane: some View {
        if model.selection == ShortcutsTabModel.tabID, let shortcuts = model.shortcuts {
            ShortcutsTabView(model: shortcuts)
                .padding(.top, 20)
        } else if model.selection == SearchTabModel.tabID, let searchTab = model.searchTab {
            SearchTabView(
                model: searchTab,
                onSelectPage: { pageID in
                    model.highlightedSetting = nil
                    model.selection = pageID
                },
                onJumpToSearchShortcut: {
                    model.jumpToShortcut(appID: "machud", commandID: "search")
                }
            )
            .padding(.top, 20)
        } else if model.selection == LoadoutsTabModel.tabID, let loadouts = model.loadouts {
            LoadoutsTabView(model: loadouts)
                .padding(.top, 24)
        } else if model.selection == VoiceSettingsModel.voiceTabID, let voice = model.voice {
            VoiceTabView(model: voice)
                .padding(.top, 24)
                .padding(.horizontal, 8)
        } else if model.selection == VoiceSettingsModel.brainTabID, let voice = model.voice {
            BrainTabView(model: voice)
                .padding(.top, 24)
                .padding(.horizontal, 8)
        } else if model.selection == AppsTabModel.tabID, let apps = model.apps {
            AppsTabView(model: apps)
                .padding(.top, 24)
                .padding(.horizontal, 8)
        } else if let tab = model.tabs.first(where: { $0.id == model.selection }) ?? model.generalTab {
            SettingsTabView(
                model: tab,
                isGeneral: tab.id == "machud",
                highlightedTargetID: model.highlightedSetting?.pageID == tab.id ? model.highlightedSetting?.targetID : nil,
                shortcuts: model.shortcuts,
                onJumpToShortcut: { cmdID in
                    model.jumpToShortcut(appID: tab.id, commandID: cmdID)
                },
                onOpenShortcuts: {
                    model.highlightedSetting = nil
                    model.shortcuts?.highlightedID = nil
                    model.shortcuts?.filterText = tab.id == "machud" ? "" : tab.source.title
                    model.selection = ShortcutsTabModel.tabID
                }
            )
            .padding(.top, 20)
        } else {
            Text("Select a section from the sidebar.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Sidebar

private struct SettingsSidebarView: View {
    @ObservedObject var model: SettingsWindowModel

    private var isSearching: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            searchField
                .padding(.top, 34)
                .padding(.horizontal, 12)

            if isSearching {
                searchResultsList
            } else {
                sidebarNavigationList
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Search settings…", text: $model.searchQuery)
                .textFieldStyle(.plain)
                .font(.callout)
            if !model.searchQuery.isEmpty {
                Button {
                    model.searchQuery = ""
                    model.highlightedSetting = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var sidebarNavigationList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if let general = model.generalTab {
                    SidebarRow(
                        title: "General",
                        symbol: "slider.horizontal.3",
                        isSelected: model.selection == general.id
                    ) {
                        select(general.id)
                    }
                }
                if let shortcuts = model.shortcuts {
                    ShortcutsSidebarRow(
                        shortcuts: shortcuts,
                        isSelected: model.selection == ShortcutsTabModel.tabID
                    ) {
                        select(ShortcutsTabModel.tabID)
                    }
                }
                if model.searchTab != nil {
                    SidebarRow(
                        title: "Search",
                        symbol: "magnifyingglass",
                        isSelected: model.selection == SearchTabModel.tabID
                    ) {
                        select(SearchTabModel.tabID)
                    }
                }
                if model.loadouts != nil {
                    SidebarRow(
                        title: "Loadouts",
                        symbol: "rectangle.3.group",
                        isSelected: model.selection == LoadoutsTabModel.tabID
                    ) {
                        select(LoadoutsTabModel.tabID)
                    }
                }
                if model.voice != nil {
                    SidebarRow(
                        title: "Voice",
                        symbol: "mic",
                        isSelected: model.selection == VoiceSettingsModel.voiceTabID
                    ) {
                        select(VoiceSettingsModel.voiceTabID)
                    }
                    SidebarRow(
                        title: "Brain",
                        symbol: "brain",
                        isSelected: model.selection == VoiceSettingsModel.brainTabID
                    ) {
                        select(VoiceSettingsModel.brainTabID)
                    }
                }
                if model.apps != nil {
                    SidebarRow(
                        title: "Apps",
                        symbol: "square.and.arrow.down",
                        isSelected: model.selection == AppsTabModel.tabID
                    ) {
                        select(AppsTabModel.tabID)
                    }
                }

                let apps = model.appTabs
                if !apps.isEmpty {
                    Divider()
                        .opacity(0.35)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                    Text("APPS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                    ForEach(apps) { tab in
                        SidebarRow(
                            title: tab.source.title,
                            symbol: tab.source.symbol,
                            bundleURL: tab.source.bundleURL,
                            runningDot: tab.source.isRunning,
                            isSelected: model.selection == tab.id
                        ) {
                            select(tab.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private var searchResultsList: some View {
        let hits = model.searchResults
        return Group {
            if hits.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("No matching settings")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(hits.count) RESULT\(hits.count == 1 ? "" : "S")")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                        ForEach(hits) { hit in
                            let isCurrent = model.isSearchHitSelected(hit)
                            Button {
                                model.selectSearchHit(hit)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: hit.kind == .command ? "command" : hit.pageSymbol)
                                        .font(.caption)
                                        .foregroundStyle(isCurrent ? .white : .secondary)
                                        .frame(width: 16, height: 16)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(hit.title)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(isCurrent ? .white : .primary)
                                            .lineLimit(1)
                                        Text(hit.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(isCurrent ? Color.white.opacity(0.8) : .secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(isCurrent ? Color.accentColor : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private func select(_ pageID: String) {
        model.highlightedSetting = nil
        model.selection = pageID
    }
}

private struct ShortcutsSidebarRow: View {
    @ObservedObject var shortcuts: ShortcutsTabModel
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        SidebarRow(
            title: "Shortcuts",
            symbol: "command",
            badgeCount: shortcuts.clashCount > 0 ? shortcuts.clashCount : nil,
            badgeTint: .orange,
            isSelected: isSelected,
            action: action
        )
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    var bundleURL: URL? = nil
    var runningDot: Bool = false
    var badgeCount: Int? = nil
    var badgeTint: Color = .orange
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SettingsAppIcon(bundleURL: bundleURL, symbol: symbol, size: 16,
                                tint: isSelected ? .white : .secondary)
                Text(title)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badgeCount {
                    Text("\(badgeCount)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isSelected ? .white : badgeTint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(isSelected ? Color.white.opacity(0.22) : badgeTint.opacity(0.2)))
                } else if runningDot {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.85) : Color.green.opacity(0.85))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Renders an app's bundle icon when present on disk, falling back cleanly to its SF Symbol.
struct SettingsAppIcon: View {
    let bundleURL: URL?
    let symbol: String
    var size: CGFloat = 18
    var tint: Color = .secondary

    var body: some View {
        if let bundleURL, FileManager.default.fileExists(atPath: bundleURL.path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundleURL.path))
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - General & Per-App Page

struct SettingsTabView: View {
    @ObservedObject var model: SettingsTabModel
    var isGeneral: Bool = false
    var highlightedTargetID: String? = nil
    var shortcuts: ShortcutsTabModel? = nil
    var onJumpToShortcut: ((String) -> Void)? = nil
    var onOpenShortcuts: (() -> Void)? = nil

    private var hasCommands: Bool { !isGeneral && !model.source.commands.isEmpty }
    private var displayedForm: SettingsForm {
        isGeneral ? model.form.filtering(excluding: MacHUDSettings.hiddenInGeneralUI) : model.form
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader
            Divider().opacity(0.35)
            if !hasCommands && displayedForm.sections.isEmpty {
                Spacer()
                Text(model.status == .loading ? "Loading…" : "\(model.source.title) has no settings.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    Form {
                        if hasCommands {
                            if let shortcuts {
                                LiveAppCommandsSection(
                                    appID: model.source.id,
                                    commands: model.source.commands,
                                    shortcuts: shortcuts,
                                    highlightedTargetID: highlightedTargetID,
                                    onJumpToShortcut: onJumpToShortcut,
                                    onOpenShortcuts: onOpenShortcuts
                                )
                            } else {
                                AppCommandsSectionBody(
                                    commands: model.source.commands,
                                    shortcutEntry: { _ in nil },
                                    highlightedTargetID: highlightedTargetID,
                                    onJumpToShortcut: onJumpToShortcut,
                                    onOpenShortcuts: onOpenShortcuts
                                )
                            }
                        }
                        ForEach(displayedForm.sections) { section in
                            Section {
                                ForEach(section.rows) { row in
                                    SettingsRowView(
                                        row: row,
                                        editable: model.status == .ready,
                                        isHighlighted: highlightedTargetID == row.key
                                    ) { model.set(row, $0) }
                                        .id(row.key)
                                }
                            } header: {
                                if isGeneral && section.title == "Hotkeys", let onOpenShortcuts {
                                    HStack {
                                        Text("Hotkeys")
                                        Spacer()
                                        Button("Manage in Shortcuts") { onOpenShortcuts() }
                                            .buttonStyle(.link)
                                            .font(.caption)
                                    }
                                } else {
                                    Text(section.title ?? (isGeneral ? "General" : model.source.title))
                                }
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .onAppear {
                        if let target = highlightedTargetID {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                    .onChange(of: highlightedTargetID) { _, target in
                        if let target {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 10) {
            SettingsAppIcon(
                bundleURL: model.source.bundleURL,
                symbol: isGeneral ? "slider.horizontal.3" : model.source.symbol,
                size: 24,
                tint: .accentColor
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(isGeneral ? "General" : model.source.title)
                        .font(.title3.weight(.semibold))
                    if !isGeneral {
                        statusBadge
                    }
                }
                if let subtitle = statusSubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(statusSubtitleIsError ? .red : .secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let error = model.lastError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            switch model.status {
            case .notRunning:
                if let launch = model.launch {
                    Button("Launch", action: launch)
                        .controlSize(.small)
                }
            case .failed:
                Button("Retry") { model.load() }
                    .controlSize(.small)
            case .loading:
                ProgressView().controlSize(.small)
            case .ready:
                EmptyView()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch model.status {
        case .ready:
            HStack(spacing: 4) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text("Running").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.green.opacity(0.14)))
        case .notRunning:
            HStack(spacing: 4) {
                Circle().fill(Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text("Not running").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
        case .loading:
            Text("Loading…").font(.caption2).foregroundStyle(.secondary)
        case .failed:
            Text("Unreachable").font(.caption2.weight(.medium)).foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.orange.opacity(0.16)))
        }
    }

    private var statusSubtitle: String? {
        switch model.status {
        case .notRunning:
            return isGeneral ? "Showing MacHUD defaults." : "Showing defaults from the app manifest. Launch to edit."
        case .failed(let why):
            return why
        case .loading, .ready:
            return isGeneral ? "Snapping, layout, tool dock, menu bar, and experimental behavior." : nil
        }
    }

    private var statusSubtitleIsError: Bool {
        if case .failed = model.status { return true }
        return false
    }

}

private struct LiveAppCommandsSection: View {
    let appID: String
    let commands: [HUDCommand]
    @ObservedObject var shortcuts: ShortcutsTabModel
    let highlightedTargetID: String?
    let onJumpToShortcut: ((String) -> Void)?
    let onOpenShortcuts: (() -> Void)?

    var body: some View {
        AppCommandsSectionBody(
            commands: commands,
            shortcutEntry: { cmdID in shortcuts.entry(id: "\(appID)/\(cmdID)") },
            highlightedTargetID: highlightedTargetID,
            onJumpToShortcut: onJumpToShortcut,
            onOpenShortcuts: onOpenShortcuts
        )
    }
}

private struct AppCommandsSectionBody: View {
    let commands: [HUDCommand]
    let shortcutEntry: (String) -> ShortcutEntry?
    let highlightedTargetID: String?
    let onJumpToShortcut: ((String) -> Void)?
    let onOpenShortcuts: (() -> Void)?

    var body: some View {
        Section {
            ForEach(commands, id: \.id) { command in
                let isHighlighted = highlightedTargetID == "command:\(command.id)"
                let liveEntry = shortcutEntry(command.id)
                let shortcut: HUDHotKey? = liveEntry != nil ? liveEntry?.effectiveHotKey : command.hotkey
                let isDisabled = liveEntry?.isDisabled ?? false
                let hasClash = liveEntry?.clash != nil
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(command.title).font(.body.weight(.medium))
                            if command.trigger == .hold {
                                ShortcutBadge(text: "Hold", tint: .blue)
                            }
                            if command.confirm {
                                ShortcutBadge(text: "Confirm", tint: .orange)
                            }
                            if command.input != nil {
                                ShortcutBadge(text: "Input", tint: .purple)
                            }
                            if !command.palette {
                                ShortcutBadge(text: "Shortcut only", tint: .secondary)
                            }
                        }
                        if let help = command.help, !help.isEmpty {
                            Text(help).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if let shortcut {
                        KeyCapBadge(hotKey: shortcut, isClash: hasClash)
                    } else if isDisabled {
                        Text("Disabled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No shortcut")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if let onJumpToShortcut {
                        Button {
                            onJumpToShortcut(command.id)
                        } label: {
                            Label("Shortcuts", systemImage: "arrow.up.forward.square")
                                .labelStyle(.iconOnly)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Edit “\(command.title)” in Shortcuts")
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, isHighlighted ? 6 : 0)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHighlighted ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isHighlighted ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.5)
                )
                .id("command:\(command.id)")
            }
        } header: {
            HStack {
                Text("Commands")
                Spacer()
                if let onOpenShortcuts {
                    Button("Edit in Shortcuts") { onOpenShortcuts() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        }
    }
}

struct SettingsRowView: View {
    let row: SettingsForm.Row
    let editable: Bool
    var isHighlighted: Bool = false
    let commit: (HUDSettingValue) -> Void
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            control
            if let help = row.help { Text(help).font(.caption).foregroundStyle(.secondary) }
        }
        .disabled(!editable)
        .padding(.vertical, isHighlighted ? 4 : 0)
        .padding(.horizontal, isHighlighted ? 6 : 0)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHighlighted ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isHighlighted ? Color.accentColor.opacity(0.8) : Color.clear, lineWidth: 1.5)
        )
        .onAppear { draft = row.text }
        .onChange(of: row.text) { _, new in draft = new }
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .toggle:
            Toggle(row.title, isOn: Binding(get: { row.isOn }, set: { commit(.bool($0)) }))
        case .choice(let options):
            Picker(row.title, selection: Binding(get: { row.text }, set: { commit(.string($0)) })) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
        case .readOnly:
            LabeledContent(row.title) { Text(row.text).foregroundStyle(.secondary).lineLimit(3) }
        case .number(let spec):
            LabeledContent(row.title) {
                HStack {
                    TextField(row.title, text: $draft, prompt: Text(row.isDefault ? "default" : ""))
                        .labelsHidden()
                        .onSubmit {
                            // Invalid text goes back to the current value; out of range is clamped.
                            guard let value = spec.parse(draft) else { draft = row.text; return }
                            draft = spec.format(value)
                            commit(.string(draft))
                        }
                    Stepper(row.title, onIncrement: { stepNumber(spec, by: 1) }, onDecrement: { stepNumber(spec, by: -1) })
                        .labelsHidden()
                }
            }
        case .text, .path:
            LabeledContent(row.title) {
                HStack {
                    TextField(row.title, text: $draft, prompt: Text(row.isDefault ? "default" : ""))
                        .labelsHidden()
                        .onSubmit { commit(.string(draft)) }
                    if row.control == .path {
                        Button("Choose…") { choosePath() }
                    }
                }
            }
        }
    }

    private func stepNumber(_ spec: NumberSpec, by direction: Int) {
        let current = spec.parse(draft) ?? row.value?.doubleValue
        draft = spec.format(spec.stepped(current, by: direction))
        commit(.string(draft))
    }

    private func choosePath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if !draft.isEmpty { panel.directoryURL = URL(fileURLWithPath: (draft as NSString).expandingTildeInPath) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft = url.path
        commit(.string(url.path))
    }
}
