import AppKit
import HUDKit
import SwiftUI

/// View model for the dedicated Search settings page: activation shortcut, built-in search
/// sources, app search providers (from manifest `search`), and apps offering palette commands.
@MainActor
final class SearchTabModel: ObservableObject {
    static let tabID = "search"

    struct Provider: Identifiable, Equatable {
        var appID: String
        var appName: String
        var symbol: String
        var bundleURL: URL?
        var title: String
        var isRunning: Bool

        var id: String { appID }
    }

    struct CommandApp: Identifiable, Equatable {
        var appID: String
        var appName: String
        var symbol: String
        var bundleURL: URL?
        var commandCount: Int

        var id: String { appID }
    }

    @Published private(set) var searchHotKey: HUDHotKey?
    @Published private(set) var tapMilliseconds: Int = Hotkeys.defaultTapMilliseconds
    @Published private(set) var providers: [Provider] = []
    @Published private(set) var commandApps: [CommandApp] = []

    private let configProvider: () -> Config
    private let sourcesProvider: () -> [SettingsSource]

    init(config: @escaping () -> Config, sources: @escaping () -> [SettingsSource]) {
        self.configProvider = config
        self.sourcesProvider = sources
    }

    func reload() {
        let config = configProvider()
        let hotkeys = config.hotkeys ?? .defaults
        searchHotKey = hotkeys.search.flatMap { $0.isNone ? nil : $0 }
        tapMilliseconds = Int((hotkeys.tapThreshold * 1000).rounded())

        let apps = sourcesProvider().filter { $0.id != "machud" }
        providers = apps.compactMap { source in
            guard let spec = source.searchSpec else { return nil }
            let label = (spec.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? source.title
            return Provider(
                appID: source.id,
                appName: source.title,
                symbol: source.symbol,
                bundleURL: source.bundleURL,
                title: label,
                isRunning: source.isRunning
            )
        }
        commandApps = apps.compactMap { source in
            let count = source.commands.filter(\.palette).count
            guard count > 0 else { return nil }
            return CommandApp(
                appID: source.id,
                appName: source.title,
                symbol: source.symbol,
                bundleURL: source.bundleURL,
                commandCount: count
            )
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = [
            "tapMilliseconds": tapMilliseconds,
            "providers": providers.map { ["app": $0.appID, "title": $0.title, "running": $0.isRunning] as [String: Any] },
            "commandApps": commandApps.map { ["app": $0.appID, "commands": $0.commandCount] as [String: Any] },
        ]
        if let hk = searchHotKey { d["hotkey"] = hk.display }
        return d
    }
}

struct SearchTabView: View {
    @ObservedObject var model: SearchTabModel
    var onSelectPage: (String) -> Void = { _ in }
    var onJumpToSearchShortcut: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Search")
                        .font(.title3.weight(.semibold))
                    Text("Launch apps, open files, apply loadouts, and run commands from the search bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider().opacity(0.35)

            Form {
                Section("Activation") {
                    LabeledContent("Search bar shortcut") {
                        HStack(spacing: 8) {
                            if let hk = model.searchHotKey {
                                KeyCapBadge(hotKey: hk)
                            } else {
                                Text("Tap radial menu key")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Edit in Shortcuts") { onJumpToSearchShortcut() }
                                .controlSize(.small)
                        }
                    }
                    LabeledContent("Quick-tap threshold") {
                        Text("\(model.tapMilliseconds) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text("Give the search bar its own shortcut (such as ⌘Space after turning Spotlight's shortcut off), or tap the radial menu key within \(model.tapMilliseconds) ms.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Built-in Sources") {
                    sourceRow(symbol: "app.badge", title: "Applications", detail: "Indexed from Applications folders and ranked by launch frequency.")
                    sourceRow(symbol: "rectangle.3.group", title: "Loadouts", detail: "Apply, preview (⌥↩), or clear and apply (⇧↩).")
                    sourceRow(symbol: "doc.text.magnifyingglass", title: "Files", detail: "Queried live from Spotlight for queries of two or more characters.")
                }

                Section("App Search Providers") {
                    if model.providers.isEmpty {
                        Text("No discovered apps currently declare live search results.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.providers) { provider in
                            HStack(spacing: 10) {
                                SettingsAppIcon(bundleURL: provider.bundleURL, symbol: provider.symbol, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(provider.title).font(.body)
                                    Text(provider.appName).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(provider.isRunning ? Color.green : Color.secondary.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(provider.isRunning ? "Live" : "When running")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Button {
                                    onSelectPage(provider.appID)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text("Only running apps are queried so typing stays fast and never launches apps in the background.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("App Commands") {
                    if model.commandApps.isEmpty {
                        Text("Discovered apps that declare manifest commands appear mixed into search results.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.commandApps) { app in
                            HStack(spacing: 10) {
                                SettingsAppIcon(bundleURL: app.bundleURL, symbol: app.symbol, size: 20)
                                Text(app.appName)
                                Spacer()
                                Text("\(app.commandCount) command\(app.commandCount == 1 ? "" : "s")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button {
                                    onSelectPage(app.appID)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    private func sourceRow(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
