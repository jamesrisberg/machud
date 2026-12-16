import Foundation
import HUDKit

/// The result of one tool call, in MCP's `CallToolResult` shape.
public struct ToolResult {
    public var text: String
    public var structured: [String: Any]?
    public var isError: Bool

    public static func ok(_ object: [String: Any]) -> ToolResult {
        ToolResult(text: JSONLine.string(object), structured: object, isError: false)
    }

    public static func error(_ message: String) -> ToolResult {
        ToolResult(text: message, structured: nil, isError: true)
    }

    public var json: [String: Any] {
        var d: [String: Any] = ["content": [["type": "text", "text": text]], "isError": isError]
        if let structured { d["structuredContent"] = structured }
        return d
    }
}

/// A tool name the server does not have (a protocol error, not a tool error).
public struct UnknownTool: Error, CustomStringConvertible {
    public let name: String
    public var description: String { "Unknown tool: \(name)" }
}

/// MacHUD's tools for an agent: their definitions (regenerated from the discovered apps) and
/// what each call sends over MacHUD's control socket.
public final class MacHUDTools: @unchecked Sendable {
    let transport: MacHUDTransport
    private let lock = NSLock()
    private var knownApps: [DiscoveredApp]

    public init(transport: MacHUDTransport, apps: [DiscoveredApp] = []) {
        self.transport = transport
        knownApps = apps
    }

    public var apps: [DiscoveredApp] {
        get { lock.lock(); defer { lock.unlock() }; return knownApps }
        set { lock.lock(); knownApps = newValue; lock.unlock() }
    }

    /// Reads the discovered apps from MacHUD. Throws when MacHUD cannot be reached.
    @discardableResult
    public func refreshApps() throws -> [DiscoveredApp] {
        let reply = try transport.request("apps", [:])
        let parsed = DiscoveredApp.parse(appsReply: reply)
        apps = parsed
        return parsed
    }

    // MARK: - Definitions

    static let edges = ["left", "right", "top", "bottom"]

    /// Every tool, as `tools/list` returns them. The app enums and descriptions list the apps
    /// MacHUD has discovered, so the list changes when they do.
    public var definitions: [[String: Any]] {
        let apps = self.apps
        let appIDs = apps.map(\.id)
        func appProperty(_ what: String) -> [String: Any] {
            var p: [String: Any] = ["type": "string",
                                    "description": "\(what): the app's bundle id (a name also works)."]
            if !appIDs.isEmpty { p["enum"] = appIDs }
            return p
        }
        let panelProperty: [String: Any] = [
            "type": "string",
            "description": "The panel id within the app (list_app_actions shows them). Default: the app's first panel.",
        ]
        let panelApps = apps.filter { !$0.dockPanels.isEmpty }
        let panelAppList = panelApps.isEmpty
            ? "No HUD app with panels is discovered right now (call machud_status)."
            : "Apps: " + panelApps.map { "\($0.name) (\($0.id))" }.joined(separator: ", ") + "."
        let appList = apps.isEmpty
            ? "No HUD apps are discovered right now (call machud_status)."
            : "Apps: " + apps.map { "\($0.name) (\($0.id))" }.joined(separator: ", ") + "."
        let actionList = apps.compactMap { app -> String? in
            let ids = app.advertisedIdentifiers
            guard !ids.isEmpty else { return nil }
            return "\(app.name) (\(app.id)): \(ids.joined(separator: ", "))"
        }
        let actionsText = actionList.isEmpty ? "No app declares actions right now." : "Declared actions: "
            + actionList.joined(separator: "; ") + "."

        return [
            tool("machud_status",
                 "Read the whole MacHUD desktop: displays and desktops, saved loadouts (which one applies at "
                 + "startup and which was applied last), the tool dock, every installed HUD app with its panels, "
                 + "action verbs and whether it runs, parked windows, and the voice host's state. Start here.",
                 properties: [:], readOnly: true),
            tool("machud_diagnose",
                 "Save a snapshot of where every MacHUD window really is, for when something on the HUD (the voice "
                 + "orb, the tool dock, a widget) is missing, flickers or sits on the wrong desktop: the window "
                 + "server's and AppKit's view of each MacHUD-family window (level, alpha, on screen, frame, "
                 + "desktops), the displays and desktops, any full-screen window, and the tool dock's, widgets' and "
                 + "voice host's own state, with no dictated or reply text. Returns the file's path and a short "
                 + "list of anomalies. Call it before restarting anything: a restart clears the evidence. It "
                 + "changes nothing on screen and in no setting; it writes one file and keeps the newest 20.",
                 properties: [:]),
            tool("list_loadouts",
                 "List saved loadouts (window arrangements plus HUD setup): name, layout, how many windows, "
                 + "whether it holds a HUD part, its hotkey, and which is the startup and the last applied one. "
                 + "Loadouts that span several displays or desktops are only counted (heldBack) unless the "
                 + "experimental Multi-desktop loadouts setting is on.",
                 properties: [:], readOnly: true),
            tool("apply_loadout",
                 "Apply a saved loadout to one screen, the display the pointer is on (or `screen`) on the desktop "
                 + "showing; it switches desktops only to fetch the window of an app that has a single window and "
                 + "cannot open another. Launches or finds each app and moves its windows into "
                 + "place, then its HUD part. Visible to the user. Use dry_run first for an unfamiliar loadout; "
                 + "the reply lists each slot's result. A loadout that spans several displays or desktops needs "
                 + "the experimental Multi-desktop loadouts setting.",
                 properties: [
                     "name": ["type": "string", "description": "The loadout's name (list_loadouts)."],
                     "clear": ["type": "boolean", "description": "First minimise the other windows on the screens it covers. Default false."],
                     "screen": ["type": "string", "description": "The display to arrange: display name, main, builtin or index. Default: the display under the pointer."],
                     "dry_run": ["type": "boolean", "description": "Only return the placement plan; nothing moves. Default false."],
                 ], required: ["name"], destructive: false),
            tool("capture_loadout",
                 "Save the screen the user is looking at as a loadout named `name` (replacing one of that name): "
                 + "the windows on the display the pointer is on (or `screen`) as they are on the desktop showing, "
                 + "and optionally the HUD (tool dock position and running apps' panels). all_screens needs the "
                 + "experimental Multi-desktop loadouts setting.",
                 properties: [
                     "name": ["type": "string", "description": "The loadout's name."],
                     "all_screens": ["type": "boolean", "description": "Capture every display into one loadout (experimental Multi-desktop loadouts only). Default false."],
                     "screen": ["type": "string", "description": "The display to capture: display name, main, builtin or index. Default: the display under the pointer."],
                     "hud": ["type": "string", "enum": ["none", "include", "only"],
                             "description": "none: windows only (default); include: windows and the HUD; only: just the HUD."],
                 ], required: ["name"], destructive: true),
            tool("show_panel",
                 "Show an app's panel where the user last had it without taking keyboard focus (launching the app if needed). " + panelAppList,
                 properties: ["app": appProperty("The app"), "panel": panelProperty], required: ["app"], idempotent: true),
            tool("hide_panel",
                 "Hide an app's panel, remembering where it was. An app that is not running is left alone. " + panelAppList,
                 properties: ["app": appProperty("The app"), "panel": panelProperty], required: ["app"], idempotent: true),
            tool("toggle_panel",
                 "Show an app's panel if it is hidden (without taking keyboard focus), hide it if it shows. " + panelAppList,
                 properties: ["app": appProperty("The app"), "panel": panelProperty], required: ["app"]),
            tool("list_app_actions",
                 "List an app's panels, capabilities, commands (id, title, help, input, confirm, trigger, palette, "
                 + "runnable) and action verbs its manifest declares (for app_action), and whether it runs. " + appList,
                 properties: ["app": appProperty("The app")], required: ["app"], readOnly: true),
            tool("app_action",
                 "Run one of an app's commands (by command id) or action verbs (launching the app if needed). "
                 + "Commands marked confirm: true (and bare verbs that back them) require confirmed: true after asking the user. "
                 + "Hold commands and commands with agents: false cannot be run over MCP. "
                 + "Arguments are key/value pairs (for a command with input, pass its input.arg key in args). " + actionsText,
                 properties: [
                     "app": appProperty("The app"),
                     "verb": ["type": "string", "description": "A command id or action verb the app declares (list_app_actions)."],
                     // One `type` per schema: some clients (Codex) convert tool schemas into a
                     // subset of JSON Schema without type unions. Numbers and booleans still work.
                     "args": ["type": "object", "description": "Arguments as key/value string pairs (for a command with input, pass its input.arg key here).",
                              "additionalProperties": ["type": "string"]],
                     "confirmed": ["type": "boolean", "description": "Set to true to run a destructive command marked confirm: true (or a bare verb backing one). Ask the user first. Default false."],
                 ], required: ["app", "verb"]),
            tool("tool_dock",
                 "The MacHUD tool dock (a strip of the HUD apps' buttons): read its state, show or hide it, or move it.",
                 properties: [
                     "action": ["type": "string", "enum": ["state", "show", "hide", "position"],
                                "description": "state (default) reads it; position moves it."],
                     "position": ["type": "string", "enum": HUDDockPosition.allCases.map(\.rawValue),
                                  "description": "For position: bottom, top, left, right (a row or column) or a corner (an L)."],
                     "screen": ["type": "string", "description": "For position: the display name (empty: the main display)."],
                 ], idempotent: true),
            tool("park_window",
                 "Park a window at a screen edge behind an orb (hovering the orb brings it back). Name exactly one "
                 + "of region, window or app.",
                 properties: [
                     "region": ["type": "string", "description": "A region of the active layout (id, name or index): parks what sits in it."],
                     "window": ["type": "integer", "description": "A window number (MacHUD's `windows`)."],
                     "app": ["type": "string", "description": "An app's bundle id or name: parks its first window."],
                     "title": ["type": "string", "description": "With app: a regular expression the window title must match."],
                     "edge": ["type": "string", "enum": Self.edges, "description": "The edge to park at. Default: the nearest."],
                     "peek": ["type": "number", "description": "Points of the window left showing. Default 0."],
                 ]),
            tool("unpark",
                 "Put a parked window back for good (without id: every parked window). machud_status lists parked windows.",
                 properties: ["id": ["type": "string", "description": "The parked entry's id. Omit to unpark all."]]),
            tool("open_session",
                 "Show an agent session in the app that shows agent sessions, launching it if needed.",
                 properties: ["id": ["type": "string", "description": "The session key, e.g. claude:<sessionId>."]],
                 required: ["id"]),
            tool("feed_add",
                 "Add text to the running apps that keep a text feed (Stash's history), without touching the clipboard.",
                 properties: [
                     "text": ["type": "string", "description": "The text."],
                     "source": ["type": "string", "description": "A short label for where it came from. Default Agent."],
                     "title": ["type": "string", "description": "An optional title."],
                 ], required: ["text"]),
            tool("say",
                 "Speak text aloud with the voice host's reply voice, replacing anything being said.",
                 properties: ["text": ["type": "string", "description": "What to say."]], required: ["text"]),
            tool("list_widgets",
                 "List the desktop widgets: every placed widget (id, app, type, size, position on the layout grid, display, frame, "
                 + "layer, settings, and problems such as a type its app no longer serves), every widget type the "
                 + "apps serve (sizes, whether it can be placed more than once, its settings schema), and whether "
                 + "edit or reveal mode is on.",
                 properties: [:], readOnly: true),
            tool("add_widget",
                 "Place a desktop widget (launching its app if needed). Widgets keep a fixed size and snap to the "
                 + "layout grid (the one regions use). Without a position it takes the first free spot down the left "
                 + "edge; with x/y or col/row, the free spot nearest it. list_widgets shows the types.",
                 properties: [
                     "type": ["type": "string", "description": "The widget type (e.g. clock)."],
                     "app": ["type": "string", "description": "The serving app's bundle id or name; needed only when two apps serve the type."],
                     "size": ["type": "string", "enum": HUDWidgetSize.allCases.map(\.rawValue),
                              "description": "One of the type's sizes. Default: its default size."],
                     "screen": ["type": "string", "description": "Display name, main, builtin or index. Default: the main display."],
                     "x": ["type": "number", "description": "Left edge as a fraction (0-1) of the display's visible width, from the left."],
                     "y": ["type": "number", "description": "Top edge as a fraction (0-1) of the display's visible height, from the top."],
                     "col": ["type": "number", "description": "Left edge as a layout-grid line index (0 to the grid's columns); instead of x/y."],
                     "row": ["type": "number", "description": "Top edge as a layout-grid line index (0 to the grid's rows)."],
                     "layer": ["type": "string", "enum": ["desktop", "float"],
                               "description": "desktop (under windows, the default) or float (above windows)."],
                     "settings": ["type": "object", "description": "The widget's own settings (its type's schema)."],
                 ], required: ["type"]),
            tool("change_widget",
                 "Change or remove one placed widget: remove it, move it on the layout grid, resize it, float it above "
                 + "windows or put it back on the desktop, or merge settings into its own.",
                 properties: [
                     "instance": ["type": "string", "description": "The widget's id (list_widgets)."],
                     "action": ["type": "string", "enum": ["remove", "move", "resize", "layer", "settings"],
                                "description": "What to do."],
                     "x": ["type": "number", "description": "For move: left edge as a fraction (0-1) of the visible width."],
                     "y": ["type": "number", "description": "For move: top edge as a fraction (0-1) of the visible height."],
                     "col": ["type": "number", "description": "For move: left edge as a layout-grid line index; instead of x/y."],
                     "row": ["type": "number", "description": "For move: top edge as a layout-grid line index."],
                     "screen": ["type": "string", "description": "For move: another display (name, main, builtin or index)."],
                     "size": ["type": "string", "enum": HUDWidgetSize.allCases.map(\.rawValue), "description": "For resize."],
                     "layer": ["type": "string", "enum": ["desktop", "float"], "description": "For layer."],
                     "settings": ["type": "object", "description": "For settings: keys to set (null removes one)."],
                 ], required: ["instance", "action"], destructive: true),
            tool("widget_mode",
                 "Turn widget edit mode (widgets unlocked, a gallery to add more) or reveal mode (desktop widgets "
                 + "raised above windows) on or off. Visible to the user.",
                 properties: [
                     "mode": ["type": "string", "enum": ["edit", "reveal"], "description": "Which mode."],
                     "state": ["type": "string", "enum": ["on", "off", "toggle"], "description": "Default toggle."],
                 ], required: ["mode"]),
        ]
    }

    private func tool(_ name: String, _ description: String, properties: [String: Any], required: [String] = [],
                      readOnly: Bool = false, destructive: Bool? = nil, idempotent: Bool? = nil) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        var annotations: [String: Any] = ["readOnlyHint": readOnly, "openWorldHint": false]
        if !readOnly { annotations["destructiveHint"] = destructive ?? false }
        if let idempotent { annotations["idempotentHint"] = idempotent }
        if readOnly { annotations["idempotentHint"] = true }
        return ["name": name, "description": description, "inputSchema": schema, "annotations": annotations]
    }

    public var names: [String] { definitions.compactMap { $0["name"] as? String } }

    // MARK: - Calls

    /// Runs a tool. Throws `UnknownTool` for a name the server does not have; everything else
    /// (bad arguments, MacHUD unreachable, MacHUD's `ok: false`) is a tool error in the result.
    public func call(_ name: String, arguments: [String: Any]) throws -> ToolResult {
        let args = Arguments(arguments)
        do {
            switch name {
            case "machud_status": return try status()
            case "machud_diagnose": return try machud("diagnose", [:])
            case "list_loadouts": return .ok(try loadouts())
            case "apply_loadout": return try applyLoadout(args)
            case "capture_loadout": return try captureLoadout(args)
            case "show_panel": return try panel(args, show: true)
            case "hide_panel": return try panel(args, show: false)
            case "toggle_panel": return try panel(args, show: nil)
            case "list_app_actions": return try listActions(args)
            case "app_action": return try appAction(args)
            case "tool_dock": return try toolDock(args)
            case "park_window": return try park(args)
            case "unpark":
                var a: [String: String] = [:]
                if let id = try args.string("id") { a["id"] = id }
                return try machud("unpark", a)
            case "open_session": return try machud("sessions", ["action": "open", "id": try args.required("id")])
            case "feed_add":
                var a = ["action": "add", "text": try args.required("text"), "source": try args.string("source") ?? "Agent"]
                if let title = try args.string("title") { a["title"] = title }
                return try machud("feed", a)
            case "say": return try machud("voice", ["_": "action", "name": "say", "text": try args.required("text")])
            case "list_widgets":
                var list = try send("widgets", ["action": "list"])
                list["types"] = try send("widgets", ["action": "types"])["types"]
                list["ok"] = nil
                return .ok(list)
            case "add_widget": return try addWidget(args)
            case "change_widget": return try changeWidget(args)
            case "widget_mode":
                let mode = try args.required("mode")
                guard ["edit", "reveal"].contains(mode) else { throw InvalidArgument("mode must be edit or reveal") }
                let state = try args.string("state") ?? "toggle"
                guard ["on", "off", "toggle"].contains(state) else { throw InvalidArgument("state must be on, off or toggle") }
                return try machud("widgets", ["action": mode, "state": state])
            default: throw UnknownTool(name: name)
            }
        } catch let error as UnknownTool {
            throw error
        } catch let error as InvalidArgument {
            return .error(error.description)
        } catch let error as MacHUDUnreachable {
            return .error(error.description)
        } catch let error as MacHUDRefused {
            return .error(error.message)
        }
    }

    /// MacHUD answered `ok: false`.
    struct MacHUDRefused: Error { let message: String }

    /// Sends a command and returns the reply, throwing `MacHUDRefused` on `ok: false`.
    private func send(_ command: String, _ args: [String: String]) throws -> [String: Any] {
        let reply = try transport.request(command, args)
        if reply["ok"] as? Bool == false {
            throw MacHUDRefused(message: reply["error"] as? String ?? "MacHUD refused \(command)")
        }
        return reply
    }

    /// A command whose reply (without `ok`) is the tool's result.
    private func machud(_ command: String, _ args: [String: String]) throws -> ToolResult {
        var reply = try send(command, args)
        reply["ok"] = nil
        return .ok(reply)
    }

    /// `loadouts` (one entry per loadout MacHUD offers) and, when MacHUD holds some back while
    /// multi-desktop loadouts are off, `heldBack` and `heldBackNote`.
    private func loadouts() throws -> [String: Any] {
        let reply = try send("loadouts", [:])
        let startup = reply["startup"] as? String ?? ""
        let active = (try? send("status", [:]))?["activeLoadout"] as? String
        var out: [String: Any] = [:]
        for key in ["heldBack", "heldBackNote"] { out[key] = reply[key] }
        out["loadouts"] = (reply["loadouts"] as? [[String: Any]] ?? []).map { loadout in
            let name = loadout["name"] as? String ?? ""
            let slots = (loadout["slots"] as? [Any])?.count ?? 0
            let screens = loadout["screens"] as? [[String: Any]] ?? []
            var d: [String: Any] = [
                "name": name,
                "windows": slots + screens.reduce(0) { $0 + (($1["slots"] as? [Any])?.count ?? 0) },
                "hud": loadout["hud"] != nil && !(loadout["hud"] is NSNull),
                "startup": name == startup,
                "lastApplied": name == active,
            ]
            if let layout = loadout["layout"] as? String, !layout.isEmpty { d["layout"] = layout }
            if !screens.isEmpty { d["screens"] = screens.count }
            if let hotkey = loadout["hotkey"], !(hotkey is NSNull) { d["hotkey"] = hotkey }
            return d
        }
        return out
    }

    private func applyLoadout(_ args: Arguments) throws -> ToolResult {
        var a = ["loadout": try args.required("name")]
        if try args.bool("clear") == true { a["clear"] = "1" }
        if let screen = try args.string("screen") { a["screen"] = screen }
        if try args.bool("dry_run") == true { a["plan"] = "1" }
        return try machud("apply", a)
    }

    private func captureLoadout(_ args: Arguments) throws -> ToolResult {
        var a = ["name": try args.required("name")]
        if try args.bool("all_screens") == true { a["screens"] = "all" }
        else if let screen = try args.string("screen") { a["screen"] = screen }
        switch try args.string("hud") ?? "none" {
        case "none": break
        case "include": a["hud"] = "1"
        case "only": a["hud"] = "only"
        case let other: throw InvalidArgument("hud must be none, include or only, not \(other)")
        }
        return try machud("capture", a)
    }

    /// The app named by `app` (refreshing the list once when it is not known yet).
    private func app(_ args: Arguments) throws -> DiscoveredApp {
        let key = try args.required("app")
        if let app = apps.matching(key) { return app }
        if let app = try refreshApps().matching(key) { return app }
        let known = apps.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
        throw InvalidArgument("No app \(key). " + (known.isEmpty ? "MacHUD has discovered no apps." : "Apps: \(known)."))
    }

    private func panelID(_ app: DiscoveredApp, _ args: Arguments) throws -> String {
        let panels = app.dockPanels
        guard let first = panels.first else {
            throw InvalidArgument(app.widgetTypes.isEmpty ? "\(app.name) has no panels" : "\(app.name) serves only widgets (see list_widgets)")
        }
        guard let key = try args.string("panel") else { return "\(app.id)/\(first.id)" }
        let short = key.hasPrefix(app.id + "/") ? String(key.dropFirst(app.id.count + 1)) : key
        guard let panel = panels.first(where: { $0.id == short })
                ?? panels.first(where: { $0.title.caseInsensitiveCompare(short) == .orderedSame }) else {
            throw InvalidArgument("\(app.name) has no panel \(key); its panels: \(panels.map(\.id).joined(separator: ", "))")
        }
        return "\(app.id)/\(panel.id)"
    }

    /// `summon`/`dismiss` (the tool dock's own show and hide: remembered frames, hover panels
    /// placed by their button). `show == nil` toggles by the panel's current visibility.
    private func panel(_ args: Arguments, show: Bool?) throws -> ToolResult {
        let app = try app(args)
        let id = try panelID(app, args)
        var summon = show
        if summon == nil {
            let panels = try send("panels", [:])["panels"] as? [[String: Any]] ?? []
            let visible = panels.first { $0["id"] as? String == id }?["visible"] as? Bool ?? false
            summon = !visible
        }
        return try summon! ? summonPanel(id) : machud("dismiss", ["id": id])
    }

    /// Shows a panel without taking keyboard focus (`reason=hover` suppresses activation in
    /// `HUDPanelWindow.activateOnShow`).
    private func summonPanel(_ id: String) throws -> ToolResult {
        try machud("summon", ["id": id, "reason": HUDPanelTransition.Reason.hover.rawValue])
    }

    private func listActions(_ args: Arguments) throws -> ToolResult {
        let app = try app(args)
        return .ok(Self.describe(app))
    }

    static func describe(_ app: DiscoveredApp) -> [String: Any] {
        var d: [String: Any] = [
            "app": app.id, "name": app.name, "health": app.health, "running": app.running,
            "outdated": app.outdated != nil, "olderContract": app.olderContract,
            "actions": app.agentActions,
            "panels": app.dockPanels.map { panel -> [String: Any] in
                ["id": panel.id, "title": panel.title, "kind": panel.kind.rawValue,
                 "capabilities": panel.capabilities, "actions": app.agentActions(of: panel)]
            },
        ]
        if !app.commands.isEmpty {
            d["commands"] = app.agentCommands.map(Self.describeCommand)
        }
        if !app.widgetTypes.isEmpty { d["widgets"] = app.widgetTypes.map(\.id) }
        if let reason = app.outdated { d["outdatedReason"] = reason }
        return d
    }

    static func describeCommand(_ command: HUDCommand) -> [String: Any] {
        var d: [String: Any] = [
            "id": command.id,
            "title": command.title,
            "confirm": command.confirm,
            "trigger": command.trigger.rawValue,
            "palette": command.palette,
            "runnable": command.trigger != .hold,
        ]
        if let help = command.help { d["help"] = help }
        if let input = command.input {
            var i: [String: Any] = ["arg": input.arg]
            if let placeholder = input.placeholder { i["placeholder"] = placeholder }
            d["input"] = i
        }
        if command.trigger == .hold {
            d["notRunnableReason"] = "Hold commands require key press and release and cannot be run over MCP."
        }
        return d
    }

    /// Argument names MacHUD's `apps perform` keeps for itself, and `name` (the verb).
    static let reservedActionKeys: Set<String> = ["action", "_", "perform", "app", "verb", "name"]

    private func appAction(_ args: Arguments) throws -> ToolResult {
        let app = try app(args)
        let verb = try args.required("verb")
        let confirmed = try args.bool("confirmed") ?? false
        let rawArgs = try args.object("args")

        if let command = app.commands.first(where: { $0.id == verb }) {
            return try runCommand(command, on: app, rawArgs: rawArgs, confirmed: confirmed)
        }
        if let unusable = app.allCommands.first(where: { $0.id == verb && !$0.agents }) {
            throw InvalidArgument("\(app.name) command \(unusable.id) is not available to agents")
        }

        if app.blockedActionVerbs.contains(verb) {
            throw InvalidArgument("\(app.name) action \(verb) is not available to agents")
        }
        if app.holdOnlyActionVerbs.contains(verb) {
            throw InvalidArgument("\(app.name) action \(verb) is a hold command (requires key press and release) and cannot be run over MCP")
        }
        guard app.agentActions.contains(verb) else {
            let available = app.advertisedIdentifiers
            let declared = available.isEmpty ? "it declares none" : "it declares \(available.joined(separator: ", "))"
            throw InvalidArgument("\(app.name) has no action \(verb); \(declared)")
        }
        if app.confirmActionVerbs.contains(verb), !confirmed {
            let backing = app.allCommands.first { $0.action == verb && $0.confirm }
            let detail = backing.map { "command \($0.id) (\($0.title))" } ?? "a destructive command"
            throw InvalidArgument("\(app.name) action \(verb) backs \(detail) and requires confirmation; ask the user and re-run with confirmed: true")
        }
        var a = ["action": "perform", "app": app.id, "verb": verb]
        for (key, value) in rawArgs {
            guard !Self.reservedActionKeys.contains(key) else {
                throw InvalidArgument("args may not use the key \(key) (MacHUD's own)")
            }
            a[key] = Arguments.stringify(value)
        }
        return try machud("apps", a)
    }

    private func runCommand(_ command: HUDCommand, on app: DiscoveredApp,
                            rawArgs: [String: Any], confirmed: Bool) throws -> ToolResult {
        guard command.agents else {
            throw InvalidArgument("\(app.name) command \(command.id) is not available to agents")
        }
        guard command.trigger != .hold else {
            throw InvalidArgument("\(app.name) command \(command.id) is a hold command (requires key press and release) and cannot be run over MCP")
        }
        if command.confirm, !confirmed {
            throw InvalidArgument("\(app.name) command \(command.id) (\(command.title)) requires confirmation; ask the user and re-run with confirmed: true")
        }

        let inputValue: String?
        if let input = command.input {
            let unknown = rawArgs.keys.filter { $0 != input.arg }.sorted()
            guard unknown.isEmpty else {
                throw InvalidArgument("\(app.name) command \(command.id) only accepts the argument \(input.arg)")
            }
            if let value = rawArgs[input.arg], !(value is NSNull) {
                inputValue = Arguments.stringify(value)
            } else {
                inputValue = nil
            }
        } else {
            guard rawArgs.isEmpty else {
                throw InvalidArgument("\(app.name) command \(command.id) takes no arguments")
            }
            inputValue = nil
        }

        let request: HUDCommand.Request
        do {
            request = try command.request(origin: .palette, input: inputValue)
        } catch {
            throw InvalidArgument("\(error)")
        }

        switch request.verb {
        case "panel":
            guard let panel = request.args["id"], !panel.isEmpty else {
                throw InvalidArgument("\(app.name) command \(command.id) has no panel id")
            }
            // `HUDCommand.request(origin: .palette)` sets `reason=summon` for the interactive
            // search bar; MCP overrides to `reason=hover` so showing a panel never takes focus.
            return try summonPanel("\(app.id)/\(panel)")
        case "action":
            guard let actionVerb = request.args["name"], !actionVerb.isEmpty else {
                throw InvalidArgument("\(app.name) command \(command.id) has no action verb")
            }
            var a = ["action": "perform", "app": app.id, "verb": actionVerb]
            for (key, value) in request.args where key != "name" {
                guard !Self.reservedActionKeys.contains(key) else {
                    throw InvalidArgument("args may not use the key \(key) (MacHUD's own)")
                }
                a[key] = value
            }
            return try machud("apps", a)
        default:
            throw InvalidArgument("unsupported command request verb \(request.verb)")
        }
    }

    private func addWidget(_ args: Arguments) throws -> ToolResult {
        var a = ["action": "add", "type": try args.required("type")]
        for key in ["app", "size", "screen", "layer"] { if let v = try args.string(key) { a[key] = v } }
        a.merge(try widgetPosition(args)) { $1 }
        let settings = try args.object("settings")
        if !settings.isEmpty { a["settings"] = Arguments.stringify(settings) }
        return try machud("widgets", a)
    }

    private func changeWidget(_ args: Arguments) throws -> ToolResult {
        let action = try args.required("action")
        var a = ["action": action, "instance": try args.required("instance")]
        switch action {
        case "remove":
            break
        case "move":
            let position = try widgetPosition(args)
            guard !position.isEmpty else { throw InvalidArgument("move needs x and y or col and row") }
            a.merge(position) { $1 }
            if let screen = try args.string("screen") { a["screen"] = screen }
        case "resize":
            a["size"] = try args.required("size")
        case "layer":
            a["layer"] = try args.required("layer")
        case "settings":
            let settings = try args.object("settings")
            guard !settings.isEmpty else { throw InvalidArgument("settings needs settings") }
            a["settings"] = Arguments.stringify(settings)
        default:
            throw InvalidArgument("action must be remove, move, resize, layer or settings, not \(action)")
        }
        return try machud("widgets", a)
    }

    /// A widget position for `widgets add|move`: `x`/`y` (fractions) or `col`/`row` (grid
    /// lines), each pair both or neither, never both pairs; empty when none is given.
    private func widgetPosition(_ args: Arguments) throws -> [String: String] {
        func text(_ d: Double) -> String { d == d.rounded() && abs(d) < 1e9 ? String(Int(d)) : String(d) }
        var out: [String: String] = [:]
        for (a, b) in [("x", "y"), ("col", "row")] {
            let first = try args.number(a), second = try args.number(b)
            guard (first == nil) == (second == nil) else { throw InvalidArgument("give both \(a) and \(b), or neither") }
            if let first, let second { out[a] = text(first); out[b] = text(second) }
        }
        guard out.count < 4 else { throw InvalidArgument("give x and y or col and row, not both") }
        return out
    }

    private func toolDock(_ args: Arguments) throws -> ToolResult {
        let action = try args.string("action") ?? "state"
        switch action {
        case "state", "show", "hide":
            return try machud("tooldock", ["action": action])
        case "position":
            var a = ["action": "position"]
            if let position = try args.string("position") { a["position"] = position }
            if let screen = try args.string("screen") { a["screen"] = screen }
            guard a.count > 1 else { throw InvalidArgument("tool_dock position needs position or screen") }
            return try machud("tooldock", a)
        default:
            throw InvalidArgument("tool_dock action must be state, show, hide or position, not \(action)")
        }
    }

    private func park(_ args: Arguments) throws -> ToolResult {
        var a: [String: String] = [:]
        let region = try args.string("region"), window = try args.int("window"), app = try args.string("app")
        guard [region != nil, window != nil, app != nil].filter({ $0 }).count == 1 else {
            throw InvalidArgument("park_window needs exactly one of region, window or app")
        }
        if let region { a["id"] = region }
        if let window { a["window"] = String(window) }
        if let app {
            a["app"] = app
            if let title = try args.string("title") { a["title"] = title }
        }
        if let edge = try args.string("edge") {
            guard Self.edges.contains(edge) else { throw InvalidArgument("edge must be left, right, top or bottom") }
            a["edge"] = edge
        }
        if let peek = try args.number("peek") { a["peek"] = Arguments.stringify(peek) }
        return try machud("park", a)
    }

    // MARK: - Status

    /// Everything an agent needs to orient itself, from several read-only MacHUD commands. A
    /// part MacHUD cannot give is reported under `unavailable` rather than failing the whole.
    private func status() throws -> ToolResult {
        var out: [String: Any] = [:]
        var unavailable: [String: String] = [:]
        func part(_ key: String, _ body: () throws -> Any) {
            do { out[key] = try body() } catch let e as MacHUDRefused { unavailable[key] = e.message }
            catch { unavailable[key] = "\(error)" }
        }
        // The first call tells whether MacHUD is there at all.
        let appsReply = try transport.request("apps", [:])
        let apps = DiscoveredApp.parse(appsReply: appsReply)
        self.apps = apps
        let panelStates = ((try? send("panels", [:]))?["panels"] as? [[String: Any]] ?? [])
            .reduce(into: [String: Bool]()) { d, p in
                if let id = p["id"] as? String { d[id] = p["visible"] as? Bool ?? false }
            }
        out["apps"] = apps.map { app -> [String: Any] in
            var d = Self.describe(app)
            d["panels"] = app.dockPanels.map { panel -> [String: Any] in
                ["id": panel.id, "title": panel.title, "kind": panel.kind.rawValue,
                 "visible": panelStates["\(app.id)/\(panel.id)"] ?? false,
                 "capabilities": panel.capabilities, "actions": app.agentActions(of: panel)]
            }
            return d
        }
        part("screens") {
            (try send("screens", [:])["screens"] as? [[String: Any]] ?? []).map { s in
                s.filter { ["index", "name", "main", "builtin", "w", "h", "spaces", "currentSpace"].contains($0.key) }
            }
        }
        var heldBack: [String: Any] = [:]
        part("loadouts") {
            let reply = try loadouts()
            heldBack = reply.filter { $0.key != "loadouts" }
            return reply["loadouts"] ?? []
        }
        if let count = heldBack["heldBack"] {
            out["loadoutsHeldBack"] = count
            out["loadoutsHeldBackNote"] = heldBack["heldBackNote"]
        }
        part("widgets") {
            let reply = try send("widgets", ["action": "list"])
            let instances = reply["instances"] as? [[String: Any]] ?? []
            return ["editing": reply["editing"] ?? false, "revealed": reply["revealed"] ?? false,
                    "placed": instances.map { w in w.filter { ["instance", "app", "type", "size", "display", "layer", "missingType", "problem"].contains($0.key) } }]
        }
        part("toolDock") {
            try send("tooldock", ["action": "state"]).filter {
                ["enabled", "position", "visible", "autoHide", "screenName"].contains($0.key)
            }
        }
        part("parked") {
            let reply = try send("park", ["list": "1"])
            return reply["parked"] ?? []
        }
        part("voice") {
            var voice = try send("voice", ["_": "status"]).filter { ["status", "connected", "muted", "error"].contains($0.key) }
            if voice["status"] as? String == "running",
               let state = (try? send("voice", ["_": "state"]))?["state"] as? [String: Any] {
                for key in ["phase", "brainAvailable", "brainProblem", "sessionKey", "sessionProvider", "wakeListening"] {
                    if let value = state[key] { voice[key] = value }
                }
            }
            return voice
        }
        if !unavailable.isEmpty { out["unavailable"] = unavailable }
        return .ok(out)
    }
}

/// A tool argument was missing or had the wrong type.
struct InvalidArgument: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Typed reads of a tool call's `arguments`, lenient where a model is likely to be (a number
/// given as a string, a boolean as "true").
struct Arguments {
    let values: [String: Any]
    init(_ values: [String: Any]) { self.values = values }

    private func present(_ key: String) -> Any? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        return value
    }

    func string(_ key: String) throws -> String? {
        guard let value = present(key) else { return nil }
        if let s = value as? String { return s.isEmpty ? nil : s }
        if value is NSNumber { return Self.stringify(value) }
        throw InvalidArgument("\(key) must be a string")
    }

    func required(_ key: String) throws -> String {
        guard let value = try string(key) else { throw InvalidArgument("\(key) is required") }
        return value
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = present(key) else { return nil }
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
        if let s = value as? String {
            switch s.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: break
            }
        }
        throw InvalidArgument("\(key) must be true or false")
    }

    func number(_ key: String) throws -> Double? {
        guard let value = present(key) else { return nil }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = value as? String, let d = Double(s) { return d }
        throw InvalidArgument("\(key) must be a number")
    }

    func int(_ key: String) throws -> Int? {
        guard let d = try number(key) else { return nil }
        guard d == d.rounded() else { throw InvalidArgument("\(key) must be a whole number") }
        return Int(d)
    }

    func object(_ key: String) throws -> [String: Any] {
        guard let value = present(key) else { return [:] }
        guard let d = value as? [String: Any] else { throw InvalidArgument("\(key) must be an object") }
        return d
    }

    /// A JSON value as MacHUD's `key=value` string: booleans as true/false, whole numbers
    /// without a decimal point, anything else as compact JSON.
    static func stringify(_ value: Any) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        case let d as Double:
            return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        default: return JSONLine.string(value)
        }
    }
}

/// One-line JSON, as MCP's stdio transport requires (no embedded newlines).
public enum JSONLine {
    public static func string(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value) || value is String || value is NSNumber,
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }
}
