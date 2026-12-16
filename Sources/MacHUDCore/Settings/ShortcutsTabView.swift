import AppKit
import HUDKit
import SwiftUI

/// The unified Shortcuts page: MacHUD's own hotkeys and every discovered app's commands,
/// with search/filter, key recorder, clash badges, reset-to-default, and disable controls.
struct ShortcutsTabView: View {
    @ObservedObject var model: ShortcutsTabModel
    @StateObject private var keyCapture = ShortcutKeyCapture()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.35)
            if let error = model.lastError {
                errorBanner(error)
            }
            content
        }
        .onChange(of: model.recordingID) { _, newID in
            if let id = newID {
                keyCapture.start(onCapture: { hotKey in
                    model.assign(hotKey, to: id)
                }, onCancel: {
                    model.recordingID = nil
                })
            } else {
                keyCapture.stop()
            }
        }
        .onDisappear {
            model.recordingID = nil
            keyCapture.stop()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Shortcuts")
                        .font(.title3.weight(.semibold))
                    Text("\(model.totalCount)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    if model.clashCount > 0 {
                        Label("\(model.clashCount) clash\(model.clashCount == 1 ? "" : "es")",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                    }
                }
                Text("MacHUD owns every family shortcut. Click a shortcut to record a new chord.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter shortcuts…", text: $model.filterText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(width: 170)
                if !model.filterText.isEmpty {
                    Button {
                        model.filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(error)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") { model.lastError = nil }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }

    @ViewBuilder
    private var content: some View {
        let groups = model.filteredGroups
        if groups.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "command")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(model.filterText.isEmpty ? "No shortcuts registered." : "No shortcuts match “\(model.filterText)”.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                groupHeader(group)
                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                        ShortcutEntryRow(
                                            entry: entry,
                                            isRecording: model.recordingID == entry.id,
                                            isHighlighted: model.highlightedID == entry.id,
                                            onStartRecord: {
                                                model.lastError = nil
                                                model.recordingID = (model.recordingID == entry.id) ? nil : entry.id
                                            },
                                            onReset: { model.reset(entry.id) },
                                            onDisable: { model.disable(entry.id) }
                                        )
                                        .id(entry.id)
                                        if index < group.entries.count - 1 {
                                            Divider().opacity(0.25).padding(.leading, 12)
                                        }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                            }
                        }
                    }
                    .padding(18)
                }
                .onAppear {
                    if let target = model.highlightedID {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onChange(of: model.highlightedID) { _, target in
                    if let target {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func groupHeader(_ group: ShortcutGroup) -> some View {
        HStack(spacing: 7) {
            SettingsAppIcon(bundleURL: group.bundleURL, symbol: group.symbol, size: 16)
            Text(group.title)
                .font(.subheadline.weight(.semibold))
            Text("\(group.entries.count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }
}

private struct ShortcutEntryRow: View {
    let entry: ShortcutEntry
    let isRecording: Bool
    let isHighlighted: Bool
    let onStartRecord: () -> Void
    let onReset: () -> Void
    let onDisable: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(entry.isDisabled || entry.isInactiveMacHUDDefault ? .secondary : .primary)
                    if entry.trigger == .hold {
                        ShortcutBadge(text: "Hold", tint: .blue)
                    }
                    if entry.confirm {
                        ShortcutBadge(text: "Confirm", tint: .orange)
                    }
                    if entry.hasInput {
                        ShortcutBadge(text: "Input", tint: .purple)
                    }
                    if entry.isOverridden && !entry.isDisabled {
                        ShortcutBadge(text: "Custom", tint: .accentColor)
                    }
                    statusBadge
                }
                if let help = entry.help, !help.isEmpty {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let reason = entry.inactiveReason {
                    Text("Inactive — \(reason.lowercased()).")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                if let clash = entry.clash {
                    Label(clash.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button(action: onStartRecord) {
                    recorderLabel
                }
                .buttonStyle(.plain)
                .help(isRecording ? "Press a key combination, or Escape to cancel" : "Click to record a shortcut")

                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(entry.isOverridden ? .primary : .tertiary)
                .disabled(!entry.isOverridden)
                .help(entry.defaultHotKey.map { "Reset to default (\($0.display))" } ?? "Reset to default (none)")

                Button(action: onDisable) {
                    Image(systemName: "nosign")
                        .font(.caption)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(entry.effectiveHotKey != nil ? .secondary : .tertiary)
                .disabled(entry.effectiveHotKey == nil)
                .help("Disable this shortcut")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isHighlighted ? Color.accentColor.opacity(0.14) : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isHighlighted ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1.5)
                .padding(2)
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        if entry.isInactiveMacHUDDefault {
            ShortcutBadge(text: "Inactive", tint: .secondary)
        } else {
            switch entry.status {
            case .appManaged:
                ShortcutBadge(text: "App-managed", tint: .secondary)
            case .awaitingAck:
                ShortcutBadge(text: "Handing off", tint: .secondary)
            case .failed:
                ShortcutBadge(text: "Failed", tint: .red)
            case .hostingOff where entry.effectiveHotKey != nil:
                ShortcutBadge(text: "Hosting off", tint: .secondary)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var recorderLabel: some View {
        if isRecording {
            Text("Type shortcut…")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1.5))
        } else if let hk = entry.effectiveHotKey {
            KeyCapBadge(hotKey: hk, isClash: entry.clash != nil, isMuted: entry.isInactiveMacHUDDefault)
        } else if entry.isDisabled {
            Text("Disabled")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        } else {
            Text("Record…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
    }
}

/// Crisp macOS-style shortcut keycap pill (`⌃⌥G`, `⌘SPACE`).
struct KeyCapBadge: View {
    let hotKey: HUDHotKey
    var isClash: Bool = false
    var isMuted: Bool = false

    var body: some View {
        Text(Self.formatted(hotKey))
            .font(.system(.caption, design: .rounded).weight(.semibold))
            .foregroundStyle(isClash ? .orange : (isMuted ? .secondary : .primary))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isClash ? Color.orange.opacity(0.16) : Color.primary.opacity(isMuted ? 0.06 : 0.1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isClash ? Color.orange.opacity(0.7) : Color.primary.opacity(isMuted ? 0.1 : 0.16), lineWidth: 1)
            )
    }

    static func formatted(_ hotKey: HUDHotKey) -> String {
        let canonical = hotKey.canonical
        let mods = canonical.modifiers.map { mod -> String in
            switch mod {
            case "control": return "⌃"
            case "option": return "⌥"
            case "shift": return "⇧"
            case "command": return "⌘"
            default: return mod
            }
        }.joined()
        let key: String
        switch canonical.key {
        case "space": key = "Space"
        case "return": key = "↩"
        case "tab": key = "⇥"
        case "delete": key = "⌫"
        case "escape": key = "⎋"
        case "up": key = "↑"
        case "down": key = "↓"
        case "left": key = "←"
        case "right": key = "→"
        default: key = canonical.key.uppercased()
        }
        return mods + key
    }
}

struct ShortcutBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tint.opacity(0.15)))
    }
}

/// Local AppKit keyDown monitor active only while a Shortcuts row is recording.
@MainActor
private final class ShortcutKeyCapture: ObservableObject {
    private var monitor: Any?

    func start(onCapture: @escaping (HUDHotKey) -> Void, onCancel: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let hotKey = KeyRecorderConverter.hotKey(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
                onCapture(hotKey)
            } else {
                onCancel()
            }
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
