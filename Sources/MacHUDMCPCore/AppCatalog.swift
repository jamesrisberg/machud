import Foundation
import HUDKit

/// A HUD app MacHUD has discovered, as `apps` reports it (its manifest included).
public struct DiscoveredApp: Equatable, Sendable {
    public var id: String
    public var name: String
    public var health: String
    public var running: Bool
    /// Why the running app is older than its bundle on disk (relaunch to update); nil when it is not.
    public var outdated: String?
    /// The app was built against an older HUDKit contract than MacHUD's.
    public var olderContract: Bool
    public var panels: [HUDManifest.Panel]
    /// Contract 0.6 usable commands declared in the app's manifest, in manifest order.
    public var commands: [HUDCommand]
    /// Every decoded command from the manifest (including unusable ones), retained so safety
    /// checks (`agents: false`, `confirm: true`) cannot be bypassed via a bare verb even if a
    /// command has a manifest validation problem.
    public var allCommands: [HUDCommand]
    /// Present when the app declares contract 0.6 `search`.
    public var search: HUDSearchSpec?

    /// Panel verbs every app handles through `panel` (and MacHUD's `summon`/`dismiss`), not
    /// through `action`.
    public static let panelVerbs: Set<String> = ["show", "hide", "toggle", "frame", "mode"]

    public init(id: String, name: String, health: String = "notRunning", running: Bool = false,
                outdated: String? = nil, olderContract: Bool = false, panels: [HUDManifest.Panel] = [],
                commands: [HUDCommand] = [], allCommands: [HUDCommand]? = nil, search: HUDSearchSpec? = nil) {
        self.id = id
        self.name = name
        self.health = health
        self.running = running
        self.outdated = outdated
        self.olderContract = olderContract
        self.panels = panels
        self.commands = commands
        self.allCommands = allCommands ?? commands
        self.search = search
    }

    /// The panels MacHUD shows (hover and windowed), in manifest order: never widget types or
    /// kinds this HUDKit does not know.
    public var dockPanels: [HUDManifest.Panel] { panels.filter(\.kind.isDockKind) }

    /// The widget types the app serves.
    public var widgetTypes: [HUDManifest.Panel] { panels.filter { $0.kind == .widget } }

    /// The `action` verbs a panel's manifest declares, in manifest order.
    public static func actions(of panel: HUDManifest.Panel) -> [String] {
        panel.verbs.filter { !panelVerbs.contains($0) }
    }

    /// Every action verb the app declares, in manifest order without repeats.
    public var actions: [String] {
        var seen = Set<String>()
        return panels.flatMap(Self.actions(of:)).filter { seen.insert($0).inserted }
    }

    /// Usable commands agents may see (`agents: true`), in manifest order.
    public var agentCommands: [HUDCommand] {
        commands.filter(\.agents)
    }

    /// Usable commands agents may run over MCP (`agents: true` and not `trigger: .hold`).
    public var runnableAgentCommands: [HUDCommand] {
        agentCommands.filter { $0.trigger != .hold }
    }

    /// Action verbs backed by any command with `agents: false` (never listed or runnable).
    public var blockedActionVerbs: Set<String> {
        Set(allCommands.filter { !$0.agents }.compactMap(\.action))
    }

    /// Action verbs backed by any command with `confirm: true` (require `confirmed: true`).
    public var confirmActionVerbs: Set<String> {
        Set(allCommands.filter(\.confirm).compactMap(\.action))
    }

    /// Action verbs that only back `trigger: .hold` commands (not runnable over MCP).
    public var holdOnlyActionVerbs: Set<String> {
        let byAction = Dictionary(grouping: allCommands.filter { $0.action != nil }, by: { $0.action! })
        return Set(byAction.compactMap { action, cmds in
            cmds.allSatisfy { $0.trigger == .hold } ? action : nil
        })
    }

    /// Action verbs of `panel` visible to agents (excluding `agents: false` and hold-only verbs).
    public func agentActions(of panel: HUDManifest.Panel) -> [String] {
        let hidden = blockedActionVerbs.union(holdOnlyActionVerbs)
        return Self.actions(of: panel).filter { !hidden.contains($0) }
    }

    /// Every action verb visible to agents, in manifest order without repeats.
    public var agentActions: [String] {
        let hidden = blockedActionVerbs.union(holdOnlyActionVerbs)
        return actions.filter { !hidden.contains($0) }
    }

    /// Summary identifiers advertised in `app_action`'s description: runnable command ids plus
    /// any remaining unblocked, non-hold-only action verbs not already covered by a command.
    public var advertisedIdentifiers: [String] {
        guard !commands.isEmpty else { return agentActions }
        var seen = Set<String>()
        var result: [String] = []
        for command in runnableAgentCommands where seen.insert(command.id).inserted {
            result.append(command.id)
        }
        let coveredActions = Set(allCommands.compactMap(\.action))
        for verb in agentActions where !coveredActions.contains(verb) && seen.insert(verb).inserted {
            result.append(verb)
        }
        return result
    }

    /// Parses one row of MacHUD's `apps` reply. Nil without an id.
    public init?(row: [String: Any]) {
        guard let id = row["id"] as? String else { return nil }
        self.id = id
        name = row["name"] as? String ?? id
        health = row["health"] as? String ?? "notRunning"
        running = row["running"] as? Bool ?? false
        outdated = row["outdated"] as? Bool == true ? row["outdatedReason"] as? String ?? "outdated" : nil
        olderContract = (row["contract"] as? [String: Any])?["older"] as? Bool ?? false
        if let manifest = row["manifest"],
           let data = try? JSONSerialization.data(withJSONObject: manifest),
           let decoded = try? HUDManifest.decode(data) {
            panels = decoded.panels
            commands = decoded.usableCommands
            allCommands = decoded.commands
            search = decoded.search
        } else {
            panels = []
            commands = []
            allCommands = []
            search = nil
        }
    }

    public static func parse(appsReply reply: [String: Any]) -> [DiscoveredApp] {
        (reply["apps"] as? [[String: Any]] ?? []).compactMap(DiscoveredApp.init(row:))
    }
}

extension Array where Element == DiscoveredApp {
    /// By bundle id, else by name (case-insensitive), as MacHUD matches apps.
    public func matching(_ key: String) -> DiscoveredApp? {
        first { $0.id == key } ?? first { $0.id.caseInsensitiveCompare(key) == .orderedSame }
            ?? first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }
}
