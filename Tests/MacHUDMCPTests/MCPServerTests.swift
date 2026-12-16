import XCTest
import HUDKit
@testable import MacHUDMCPCore

@MainActor
final class MCPServerTests: XCTestCase {
    private var fake: FakeMacHUD!
    private var output: Output!
    private var tools: MacHUDTools!
    private var server: MCPServer!
    private var nextID = 0

    override func setUp() {
        fake = FakeMacHUD()
        fake.start()
        output = Output()
        tools = MacHUDTools(transport: SocketTransport(path: fake.path, timeout: 5))
        let output = output!
        server = MCPServer(tools: tools, version: "9.9.9") { output.append($0) }
    }

    override func tearDown() {
        fake.cleanUp()
    }

    // MARK: - Helpers

    /// Sends a request and waits for its response.
    @discardableResult
    private func request(_ method: String, _ params: [String: Any]? = nil, file: StaticString = #filePath,
                         line: UInt = #line) -> [String: Any] {
        nextID += 1
        let id = nextID
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        server.receive(line: JSONLine.string(message))
        XCTAssertTrue(spin(until: { self.output.response(id: id) != nil }), "no reply to \(method)", file: file, line: line)
        return output.response(id: id) ?? [:]
    }

    @discardableResult
    private func call(_ tool: String, _ arguments: [String: Any] = [:], file: StaticString = #filePath,
                      line: UInt = #line) -> [String: Any] {
        let reply = request("tools/call", ["name": tool, "arguments": arguments], file: file, line: line)
        return reply["result"] as? [String: Any] ?? ["noResult": reply]
    }

    private func text(_ result: [String: Any]) -> String {
        ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }

    /// Runs `body` off the main thread (the fake MacHUD answers on it) and waits for it.
    private func offMain(_ body: @escaping @Sendable () -> Void) {
        let done = Output()
        DispatchQueue.global().async { body(); done.append("{}") }
        XCTAssertTrue(spin(until: { !done.all.isEmpty }))
    }

    private func loadApps() {
        let tools = tools!
        offMain { _ = try? tools.refreshApps() }
        XCTAssertFalse(tools.apps.isEmpty)
    }

    // MARK: - Lifecycle

    func testInitializeNegotiatesALegacyVersion() throws {
        let reply = request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                           "clientInfo": ["name": "test", "version": "1"]])
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((result["capabilities"] as? [String: Any])?["tools"] as? [String: Bool], ["listChanged": true])
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "machud")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["version"] as? String, "9.9.9")
        XCTAssertNotNil(result["instructions"] as? String)

        let other = request("initialize", ["protocolVersion": "2099-01-01", "capabilities": [:]])
        XCTAssertEqual((other["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25",
                       "an unknown version gets the latest legacy one")
    }

    func testDiscoverAndPerRequestVersions() throws {
        let meta: [String: Any] = ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]
        let discover = try XCTUnwrap(request("server/discover", meta)["result"] as? [String: Any])
        XCTAssertEqual(discover["supportedVersions"] as? [String], ["2026-07-28"])
        XCTAssertEqual(discover["resultType"] as? String, "complete")
        XCTAssertNotNil((discover["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"])

        let list = try XCTUnwrap(request("tools/list", meta)["result"] as? [String: Any])
        XCTAssertEqual(list["resultType"] as? String, "complete")

        let bad = request("tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]])
        let error = try XCTUnwrap(bad["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32022)
        XCTAssertEqual((error["data"] as? [String: Any])?["requested"] as? String, "1900-01-01")
    }

    func testProtocolErrors() {
        server.receive(line: "{not json")
        XCTAssertTrue(spin(until: { self.output.all.contains { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 } }))
        XCTAssertEqual((request("resources/list")["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual((request("tools/call", ["name": "no_such_tool"])["error"] as? [String: Any])?["code"] as? Int, -32602)
        XCTAssertNotNil(request("ping")["result"] as? [String: Any])
        // Notifications get no reply.
        let before = output.all.count
        server.receive(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(output.all.count, before)
    }

    // MARK: - tools/list

    func testToolListNamesTheDiscoveredApps() throws {
        loadApps()
        let result = try XCTUnwrap(request("tools/list")["result"] as? [String: Any])
        let list = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(list.compactMap { $0["name"] as? String }, [
            "machud_status", "machud_diagnose", "list_loadouts", "apply_loadout", "capture_loadout", "show_panel", "hide_panel",
            "toggle_panel", "list_app_actions", "app_action", "tool_dock", "park_window", "unpark",
            "open_session", "feed_add", "say", "list_widgets", "add_widget", "change_widget", "widget_mode",
        ])
        for tool in list {
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any], "\(tool["name"] ?? "")")
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
        }
        let action = try XCTUnwrap(list.first { $0["name"] as? String == "app_action" })
        let app = ((action["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["app"] as? [String: Any]
        XCTAssertEqual(app?["enum"] as? [String], ["xyz.machud.scratch", "xyz.example.sessions"])
        let description = action["description"] as? String ?? ""
        XCTAssertTrue(description.contains("Scratch (xyz.machud.scratch): append, new, clear"), description)
        XCTAssertTrue(description.contains("open-session, approve, deny"), description)
    }

    // MARK: - Each tool

    func testLoadoutTools() throws {
        fake.replies["loadouts"] = { _ in
            ["ok": true, "startup": "Desk", "loadouts": [
                ["name": "Desk", "layout": "", "slots": [], "hud": ["dock": ["position": "bottom"]]],
                ["name": "Work", "layout": "Thirds", "slots": [["regionID": "a"], ["regionID": "b"]], "hotkey": ["key": "1"]],
            ], "heldBack": 1, "heldBackNote": "1 loadout spans several desktops or displays…"]
        }
        fake.replies["status"] = { _ in ["ok": true, "activeLoadout": "Work", "regions": []] }
        let list = call("list_loadouts")
        XCTAssertEqual(list["isError"] as? Bool, false)
        let loadouts = try XCTUnwrap((list["structuredContent"] as? [String: Any])?["loadouts"] as? [[String: Any]])
        XCTAssertEqual(loadouts.map { $0["name"] as? String }, ["Desk", "Work"])
        XCTAssertEqual(loadouts[0]["startup"] as? Bool, true)
        XCTAssertEqual(loadouts[0]["hud"] as? Bool, true)
        XCTAssertEqual(loadouts[1]["lastApplied"] as? Bool, true)
        XCTAssertEqual(loadouts[1]["windows"] as? Int, 2)
        XCTAssertEqual(loadouts[1]["layout"] as? String, "Thirds")
        // The loadouts MacHUD holds back while multi-desktop loadouts are off are counted, not listed.
        XCTAssertEqual((list["structuredContent"] as? [String: Any])?["heldBack"] as? Int, 1)
        XCTAssertEqual((list["structuredContent"] as? [String: Any])?["heldBackNote"] as? String,
                       "1 loadout spans several desktops or displays…")

        fake.replies["apply"] = { _ in ["ok": true, "placed": ["a"], "failed": [:]] }
        let applied = call("apply_loadout", ["name": "Work", "clear": true, "screen": "main"])
        XCTAssertEqual((applied["structuredContent"] as? [String: Any])?["placed"] as? [String], ["a"])
        XCTAssertNil((applied["structuredContent"] as? [String: Any])?["ok"], "ok is not part of the result")
        XCTAssertEqual(fake.requests("apply").last, ["loadout": "Work", "clear": "1", "screen": "main"])
        call("apply_loadout", ["name": "Work", "dry_run": true])
        XCTAssertEqual(fake.requests("apply").last, ["loadout": "Work", "plan": "1"])

        call("capture_loadout", ["name": "New"])
        XCTAssertEqual(fake.requests("capture").last, ["name": "New"])
        call("capture_loadout", ["name": "All", "all_screens": true, "hud": "include"])
        XCTAssertEqual(fake.requests("capture").last, ["name": "All", "screens": "all", "hud": "1"])
        call("capture_loadout", ["name": "H", "hud": "only", "screen": "builtin"])
        XCTAssertEqual(fake.requests("capture").last, ["name": "H", "screen": "builtin", "hud": "only"])
    }

    func testPanelTools() {
        loadApps()
        call("show_panel", ["app": "Scratch"])
        XCTAssertEqual(fake.requests("summon").last, ["id": "xyz.machud.scratch/pad", "reason": "hover"],
                       "showing a panel from MCP must not steal keyboard focus")
        call("hide_panel", ["app": "xyz.example.sessions", "panel": "dashboard"])
        XCTAssertEqual(fake.requests("dismiss").last, ["id": "xyz.example.sessions/dashboard"])

        fake.replies["panels"] = { _ in ["ok": true, "panels": [["id": "xyz.machud.scratch/pad", "visible": true]]] }
        call("toggle_panel", ["app": "xyz.machud.scratch"])
        XCTAssertEqual(fake.requests("dismiss").last, ["id": "xyz.machud.scratch/pad"], "visible: toggling hides it")
        fake.replies["panels"] = { _ in ["ok": true, "panels": [["id": "xyz.machud.scratch/pad", "visible": false]]] }
        let summonsBefore = fake.requests("summon").count
        call("toggle_panel", ["app": "xyz.machud.scratch"])
        XCTAssertEqual(fake.requests("summon").count, summonsBefore + 1)
        XCTAssertEqual(fake.requests("summon").last, ["id": "xyz.machud.scratch/pad", "reason": "hover"],
                       "toggle_panel showing a panel sends reason=hover")

        let missing = call("show_panel", ["app": "Scratch", "panel": "nope"])
        XCTAssertEqual(missing["isError"] as? Bool, true)
        XCTAssertEqual(text(missing), "Scratch has no panel nope; its panels: pad")
        let noApp = call("show_panel", ["app": "Nothing"])
        XCTAssertEqual(noApp["isError"] as? Bool, true)
        XCTAssertTrue(text(noApp).hasPrefix("No app Nothing. Apps: Scratch (xyz.machud.scratch)"), text(noApp))
    }

    func testAppActionIsValidatedAgainstTheManifest() throws {
        loadApps()
        let listed = call("list_app_actions", ["app": "Scratch"])
        let content = try XCTUnwrap(listed["structuredContent"] as? [String: Any])
        XCTAssertEqual(content["actions"] as? [String], ["append", "new", "clear"])
        XCTAssertEqual((content["panels"] as? [[String: Any]])?.first?["capabilities"] as? [String], ["acceptsFileDrop"])

        fake.replies["apps"] = { [apps = [FakeMacHUD.pad, FakeMacHUD.dashboard]] args in
            args["action"] == "perform" ? ["ok": true, "app": "xyz.machud.scratch", "count": 2] : ["ok": true, "apps": apps]
        }
        let ran = call("app_action", ["app": "Scratch", "verb": "append", "args": ["text": "hi", "line": 3, "top": true]])
        XCTAssertEqual(ran["isError"] as? Bool, false, text(ran))
        XCTAssertEqual((ran["structuredContent"] as? [String: Any])?["count"] as? Int, 2)
        XCTAssertEqual(fake.requests("apps").last, ["action": "perform", "app": "xyz.machud.scratch", "verb": "append",
                                                    "text": "hi", "line": "3", "top": "true"])

        let performs = fake.requests("apps").filter { $0["action"] == "perform" }.count
        let undeclared = call("app_action", ["app": "Scratch", "verb": "paste"])
        XCTAssertEqual(undeclared["isError"] as? Bool, true)
        XCTAssertEqual(text(undeclared), "Scratch has no action paste; it declares append, new, clear")
        let panelVerb = call("app_action", ["app": "Scratch", "verb": "show"])
        XCTAssertEqual(panelVerb["isError"] as? Bool, true, "panel verbs go through show_panel")
        let reserved = call("app_action", ["app": "Scratch", "verb": "new", "args": ["app": "x"]])
        XCTAssertEqual(text(reserved), "args may not use the key app (MacHUD's own)")
        XCTAssertEqual(fake.requests("apps").filter { $0["action"] == "perform" }.count, performs,
                       "nothing invalid reaches MacHUD")
    }

    func testAppListRefreshesForAnAppDiscoveredSinceTheLastRead() {
        loadApps()
        fake.setApps([FakeMacHUD.pad, FakeMacHUD.dashboard, FakeMacHUD.stash])
        let shown = call("show_panel", ["app": "Stash"])
        XCTAssertEqual(shown["isError"] as? Bool, false, text(shown))
        XCTAssertEqual(fake.requests("summon").last, ["id": "xyz.machud.stash/history", "reason": "hover"])
    }

    // MARK: - Contract 0.6 commands

    func testListAppActionsReturnsContract06CommandsAndFiltersUnsafeOnes() throws {
        fake.setApps([FakeMacHUD.pad, FakeMacHUD.tally])
        loadApps()

        // Legacy app without commands preserves legacy verb listing and omits `commands`.
        let legacy = try XCTUnwrap(call("list_app_actions", ["app": "Scratch"])["structuredContent"] as? [String: Any])
        XCTAssertNil(legacy["commands"])
        XCTAssertEqual(legacy["actions"] as? [String], ["append", "new", "clear"])

        // Contract 0.6 app lists usableCommands with agents: true, marks hold not runnable,
        // excludes agents: false and unusable commands, and hides blocked/hold-only verbs.
        let listed = try XCTUnwrap(call("list_app_actions", ["app": "TallyHUD"])["structuredContent"] as? [String: Any])
        let commands = try XCTUnwrap(listed["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.compactMap { $0["id"] as? String }, ["toggle", "say", "reset", "quick-wheel"])

        let toggle = commands[0]
        XCTAssertEqual(toggle["title"] as? String, "Show TallyHUD")
        XCTAssertEqual(toggle["help"] as? String, "Opens the counter panel.")
        XCTAssertEqual(toggle["confirm"] as? Bool, false)
        XCTAssertEqual(toggle["trigger"] as? String, "press")
        XCTAssertEqual(toggle["palette"] as? Bool, true)
        XCTAssertEqual(toggle["runnable"] as? Bool, true)
        XCTAssertNil(toggle["input"])

        let say = commands[1]
        XCTAssertEqual(say["title"] as? String, "Say something")
        XCTAssertEqual(say["input"] as? [String: String], ["arg": "text", "placeholder": "What to say"])
        XCTAssertEqual(say["runnable"] as? Bool, true)

        let reset = commands[2]
        XCTAssertEqual(reset["help"] as? String, "Sets the count back to zero.")
        XCTAssertEqual(reset["confirm"] as? Bool, true)
        XCTAssertEqual(reset["runnable"] as? Bool, true)

        let wheel = commands[3]
        XCTAssertEqual(wheel["trigger"] as? String, "hold")
        XCTAssertEqual(wheel["palette"] as? Bool, false)
        XCTAssertEqual(wheel["runnable"] as? Bool, false)
        XCTAssertNotNil(wheel["notRunnableReason"] as? String)

        // Blocked (`exec`) and hold-only (`wheel`) verbs do not appear in actions or panel actions.
        XCTAssertEqual(listed["actions"] as? [String], ["bump", "say", "reset"])
        XCTAssertEqual((listed["panels"] as? [[String: Any]])?.first?["actions"] as? [String], ["bump", "say", "reset"])

        // tools/list description advertises runnable commands and extra unblocked actions, never agents: false or hold.
        let toolList = try XCTUnwrap((request("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let appAction = try XCTUnwrap(toolList.first { $0["name"] as? String == "app_action" })
        let desc = appAction["description"] as? String ?? ""
        XCTAssertTrue(desc.contains("TallyHUD (xyz.machud.tallyhud): toggle, say, reset, bump"), desc)
        XCTAssertFalse(desc.contains("run-shell"), desc)
        XCTAssertFalse(desc.contains("exec"), desc)
        XCTAssertFalse(desc.contains("quick-wheel"), desc)
        XCTAssertFalse(desc.contains("wheel"), desc)

        // machud_status also carries the filtered commands and actions.
        let status = try XCTUnwrap(call("machud_status")["structuredContent"] as? [String: Any])
        let statusApps = try XCTUnwrap(status["apps"] as? [[String: Any]])
        let tallyStatus = try XCTUnwrap(statusApps.first { $0["app"] as? String == "xyz.machud.tallyhud" })
        XCTAssertEqual((tallyStatus["commands"] as? [[String: Any]])?.compactMap { $0["id"] as? String },
                       ["toggle", "say", "reset", "quick-wheel"])
        XCTAssertEqual(tallyStatus["actions"] as? [String], ["bump", "say", "reset"])
    }

    func testAppActionRoutesCommandIDsAndPanelCommandsWithoutStealingFocus() throws {
        fake.setApps([FakeMacHUD.tally])
        fake.replies["apps"] = { args in
            args["action"] == "perform" ? ["ok": true, "app": args["app"] ?? "", "verb": args["verb"] ?? ""]
                : ["ok": true, "apps": [FakeMacHUD.tally]]
        }
        loadApps()

        // Action command with fixed args + input arg.
        let said = call("app_action", ["app": "TallyHUD", "verb": "say", "args": ["text": "hello"]])
        XCTAssertEqual(said["isError"] as? Bool, false, text(said))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.tallyhud", "verb": "say", "prefix": "Note", "text": "hello",
        ])

        // Input is optional when omitted; fixed args still go out.
        let saidEmpty = call("app_action", ["app": "TallyHUD", "verb": "say"])
        XCTAssertEqual(saidEmpty["isError"] as? Bool, false, text(saidEmpty))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.tallyhud", "verb": "say", "prefix": "Note",
        ])

        // Extra / overriding args on a command id are refused.
        let performsBefore = fake.requests("apps").filter { $0["action"] == "perform" }.count
        let badArg = call("app_action", ["app": "TallyHUD", "verb": "say", "args": ["prefix": "spoof"]])
        XCTAssertEqual(badArg["isError"] as? Bool, true)
        XCTAssertTrue(text(badArg).contains("only accepts the argument text"), text(badArg))
        XCTAssertEqual(fake.requests("apps").filter { $0["action"] == "perform" }.count, performsBefore)

        // Panel command routes via HUDCommand.request(origin: .palette) -> summon with reason=hover.
        let shown = call("app_action", ["app": "TallyHUD", "verb": "toggle"])
        XCTAssertEqual(shown["isError"] as? Bool, false, text(shown))
        XCTAssertEqual(fake.requests("summon").last, ["id": "xyz.machud.tallyhud/main", "reason": "hover"])

        // Panel command rejects unexpected args.
        let badPanelArg = call("app_action", ["app": "TallyHUD", "verb": "toggle", "args": ["x": "1"]])
        XCTAssertEqual(badPanelArg["isError"] as? Bool, true)

        // Hold command refused by command id and by bare verb.
        let holdByID = call("app_action", ["app": "TallyHUD", "verb": "quick-wheel"])
        XCTAssertEqual(holdByID["isError"] as? Bool, true)
        XCTAssertTrue(text(holdByID).contains("hold"), text(holdByID))
        let holdByVerb = call("app_action", ["app": "TallyHUD", "verb": "wheel"])
        XCTAssertEqual(holdByVerb["isError"] as? Bool, true)
        XCTAssertTrue(text(holdByVerb).contains("hold"), text(holdByVerb))

        // Bare action verb not covered by a command still works.
        let bumped = call("app_action", ["app": "TallyHUD", "verb": "bump", "args": ["by": 2]])
        XCTAssertEqual(bumped["isError"] as? Bool, false, text(bumped))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.tallyhud", "verb": "bump", "by": "2",
        ])
    }

    func testAppActionRefusesAgentsFalseByCommandIDAndBareVerb() {
        fake.setApps([FakeMacHUD.tally, FakeMacHUD.servers])
        fake.replies["apps"] = { args in
            args["action"] == "perform" ? ["ok": true] : ["ok": true, "apps": [FakeMacHUD.tally, FakeMacHUD.servers]]
        }
        loadApps()
        let performsBefore = fake.requests("apps").filter { $0["action"] == "perform" }.count
        let summonsBefore = fake.requests("summon").count

        // By command id (action command).
        let byID = call("app_action", ["app": "TallyHUD", "verb": "run-shell", "args": ["text": "ls"]])
        XCTAssertEqual(byID["isError"] as? Bool, true)
        XCTAssertTrue(text(byID).contains("not available to agents"), text(byID))

        // By backing bare verb (cannot bypass agents: false).
        let byVerb = call("app_action", ["app": "TallyHUD", "verb": "exec", "args": ["text": "ls"]])
        XCTAssertEqual(byVerb["isError"] as? Bool, true)
        XCTAssertTrue(text(byVerb).contains("not available to agents"), text(byVerb))

        // By command id (panel command with agents: false).
        let panelByID = call("app_action", ["app": "serversHUD", "verb": "hidden-panel"])
        XCTAssertEqual(panelByID["isError"] as? Bool, true)
        XCTAssertTrue(text(panelByID).contains("not available to agents"), text(panelByID))

        // Unusable command with agents: false still blocks its command id and backing bare verb.
        let unusableByID = call("app_action", ["app": "serversHUD", "verb": "bad-danger", "confirmed": true])
        XCTAssertEqual(unusableByID["isError"] as? Bool, true)
        XCTAssertTrue(text(unusableByID).contains("not available to agents"), text(unusableByID))
        let unusableByVerb = call("app_action", ["app": "serversHUD", "verb": "danger", "confirmed": true])
        XCTAssertEqual(unusableByVerb["isError"] as? Bool, true)
        XCTAssertTrue(text(unusableByVerb).contains("not available to agents"), text(unusableByVerb))

        // Unknown action error never leaks agents: false commands or verbs.
        let unknown = call("app_action", ["app": "TallyHUD", "verb": "nope"])
        XCTAssertEqual(unknown["isError"] as? Bool, true)
        XCTAssertFalse(text(unknown).contains("run-shell"), text(unknown))
        XCTAssertFalse(text(unknown).contains("exec"), text(unknown))

        XCTAssertEqual(fake.requests("apps").filter { $0["action"] == "perform" }.count, performsBefore,
                       "no agents: false command or backing verb reaches MacHUD")
        XCTAssertEqual(fake.requests("summon").count, summonsBefore)
    }

    func testAppActionEnforcesConfirmByCommandIDAndBareVerb() {
        fake.setApps([FakeMacHUD.tally, FakeMacHUD.servers])
        fake.replies["apps"] = { args in
            args["action"] == "perform" ? ["ok": true] : ["ok": true, "apps": [FakeMacHUD.tally, FakeMacHUD.servers]]
        }
        loadApps()
        let performsBefore = fake.requests("apps").filter { $0["action"] == "perform" }.count

        // Confirm command refused without confirmed, and with confirmed: false.
        let unconfirmed = call("app_action", ["app": "TallyHUD", "verb": "reset"])
        XCTAssertEqual(unconfirmed["isError"] as? Bool, true)
        XCTAssertTrue(text(unconfirmed).contains("confirmed"), text(unconfirmed))
        let explicitlyFalse = call("app_action", ["app": "TallyHUD", "verb": "reset", "confirmed": false])
        XCTAssertEqual(explicitlyFalse["isError"] as? Bool, true)
        XCTAssertEqual(fake.requests("apps").filter { $0["action"] == "perform" }.count, performsBefore)

        // Succeeds with confirmed: true and sends fixed args from HUDCommand.request.
        let confirmedReset = call("app_action", ["app": "TallyHUD", "verb": "reset", "confirmed": true])
        XCTAssertEqual(confirmedReset["isError"] as? Bool, false, text(confirmedReset))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.tallyhud", "verb": "reset", "to": "0",
        ])

        // Bare verb backing a confirm: true command cannot bypass confirmation.
        let performsAfterReset = fake.requests("apps").filter { $0["action"] == "perform" }.count
        let bareKill = call("app_action", ["app": "serversHUD", "verb": "kill", "args": ["all": "1"]])
        XCTAssertEqual(bareKill["isError"] as? Bool, true)
        XCTAssertTrue(text(bareKill).contains("confirmed"), text(bareKill))
        XCTAssertEqual(fake.requests("apps").filter { $0["action"] == "perform" }.count, performsAfterReset)

        // Bare verb succeeds once confirmed: true is given.
        let confirmedBareKill = call("app_action", ["app": "serversHUD", "verb": "kill",
                                                    "args": ["all": "1"], "confirmed": true])
        XCTAssertEqual(confirmedBareKill["isError"] as? Bool, false, text(confirmedBareKill))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.servershud", "verb": "kill", "all": "1",
        ])

        // A sibling safe command id (`kill-one`) runs without confirmation and cannot be given `all: 1`.
        let safeCommand = call("app_action", ["app": "serversHUD", "verb": "kill-one"])
        XCTAssertEqual(safeCommand["isError"] as? Bool, false, text(safeCommand))
        XCTAssertEqual(fake.requests("apps").last, [
            "action": "perform", "app": "xyz.machud.servershud", "verb": "kill", "id": "1",
        ])
        let smuggledArg = call("app_action", ["app": "serversHUD", "verb": "kill-one", "args": ["all": "1"]])
        XCTAssertEqual(smuggledArg["isError"] as? Bool, true)

        // Confirm panel command requires confirmed: true, then sends summon with reason=hover.
        let summonsBefore = fake.requests("summon").count
        let unconfirmedPanel = call("app_action", ["app": "serversHUD", "verb": "confirm-show"])
        XCTAssertEqual(unconfirmedPanel["isError"] as? Bool, true)
        XCTAssertTrue(text(unconfirmedPanel).contains("confirmed"), text(unconfirmedPanel))
        XCTAssertEqual(fake.requests("summon").count, summonsBefore)

        let confirmedPanel = call("app_action", ["app": "serversHUD", "verb": "confirm-show", "confirmed": true])
        XCTAssertEqual(confirmedPanel["isError"] as? Bool, false, text(confirmedPanel))
        XCTAssertEqual(fake.requests("summon").last, ["id": "xyz.machud.servershud/main", "reason": "hover"])
    }

    func testWidgetTools() {
        fake.replies["widgets"] = { args in
            args["action"] == "types" ? ["ok": true, "types": [["type": "clock"]]]
                : ["ok": true, "editing": false, "revealed": false, "instances": [["instance": "A", "type": "clock"]]]
        }
        let listed = call("list_widgets")
        let content = listed["structuredContent"] as? [String: Any]
        XCTAssertEqual((content?["types"] as? [[String: Any]])?.first?["type"] as? String, "clock")
        XCTAssertEqual((content?["instances"] as? [[String: Any]])?.count, 1)

        call("add_widget", ["type": "clock", "size": "medium", "col": 2, "row": 1, "settings": ["zone": "UTC", "seconds": true]])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "add", "type": "clock", "size": "medium", "col": "2", "row": "1",
                                                       "settings": #"{"seconds":true,"zone":"UTC"}"#])
        XCTAssertEqual(text(call("add_widget", ["type": "clock", "col": 2])), "give both col and row, or neither")
        call("add_widget", ["type": "clock", "x": 0.5, "y": 0])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "add", "type": "clock", "x": "0.5", "y": "0"])
        XCTAssertEqual(text(call("add_widget", ["type": "clock", "x": 0.5])), "give both x and y, or neither")
        XCTAssertEqual(text(call("add_widget", ["type": "clock", "x": 0.5, "y": 0, "col": 1, "row": 1])),
                       "give x and y or col and row, not both")
        call("change_widget", ["instance": "A", "action": "move", "col": 0, "row": 3, "screen": "builtin"])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "move", "instance": "A", "col": "0", "row": "3", "screen": "builtin"])
        call("change_widget", ["instance": "A", "action": "move", "col": 84.67, "row": 0])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "move", "instance": "A", "col": "84.67", "row": "0"])
        call("change_widget", ["instance": "A", "action": "move", "x": 0.125, "y": 0.5])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "move", "instance": "A", "x": "0.125", "y": "0.5"])
        XCTAssertEqual(text(call("change_widget", ["instance": "A", "action": "move"])), "move needs x and y or col and row")
        call("change_widget", ["instance": "A", "action": "layer", "layer": "float"])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "layer", "instance": "A", "layer": "float"])
        call("change_widget", ["instance": "A", "action": "remove"])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "remove", "instance": "A"])
        XCTAssertEqual(text(call("change_widget", ["instance": "A", "action": "resize"])), "size is required")
        call("widget_mode", ["mode": "reveal", "state": "on"])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "reveal", "state": "on"])
        call("widget_mode", ["mode": "edit"])
        XCTAssertEqual(fake.requests("widgets").last, ["action": "edit", "state": "toggle"])
    }

    func testPanelToolsSkipWidgetTypes() {
        fake.setApps([["id": "xyz.machud.widgethud", "name": "widgetHUD", "health": "running", "running": true,
                       "manifest": ["id": "xyz.machud.widgethud", "name": "widgetHUD", "socket": "widgethud",
                                    "panels": [["id": "clock", "title": "Clock", "kind": "widget"]]]]])
        loadApps()
        XCTAssertEqual(text(call("show_panel", ["app": "widgetHUD"])), "widgetHUD serves only widgets (see list_widgets)")
        let show = tools.definitions.first { $0["name"] as? String == "show_panel" }
        XCTAssertFalse((show?["description"] as? String ?? "").contains("widgetHUD"), "a widget-only app has no panel to show")
    }

    func testDockParkingSessionsFeedAndVoiceTools() {
        call("tool_dock")
        XCTAssertEqual(fake.requests("tooldock").last, ["action": "state"])
        call("tool_dock", ["action": "hide"])
        XCTAssertEqual(fake.requests("tooldock").last, ["action": "hide"])
        call("tool_dock", ["action": "position", "position": "topLeft"])
        XCTAssertEqual(fake.requests("tooldock").last, ["action": "position", "position": "topLeft"])
        XCTAssertEqual(call("tool_dock", ["action": "position"])["isError"] as? Bool, true)

        call("park_window", ["app": "com.apple.Safari", "title": "Docs", "edge": "right", "peek": 12])
        XCTAssertEqual(fake.requests("park").last, ["app": "com.apple.Safari", "title": "Docs", "edge": "right", "peek": "12"])
        call("park_window", ["window": 4711])
        XCTAssertEqual(fake.requests("park").last, ["window": "4711"])
        call("park_window", ["region": "left"])
        XCTAssertEqual(fake.requests("park").last, ["id": "left"])
        let two = call("park_window", ["region": "left", "window": 1])
        XCTAssertEqual(text(two), "park_window needs exactly one of region, window or app")
        call("unpark", ["id": "left"])
        XCTAssertEqual(fake.requests("unpark").last, ["id": "left"])
        call("unpark")
        XCTAssertEqual(fake.requests("unpark").last, [:])

        call("open_session", ["id": "claude:abc"])
        XCTAssertEqual(fake.requests("sessions").last, ["action": "open", "id": "claude:abc"])
        call("feed_add", ["text": "hello"])
        XCTAssertEqual(fake.requests("feed").last, ["action": "add", "text": "hello", "source": "Agent"])
        call("feed_add", ["text": "t", "source": "Brain", "title": "T"])
        XCTAssertEqual(fake.requests("feed").last, ["action": "add", "text": "t", "source": "Brain", "title": "T"])
        call("say", ["text": "Done."])
        XCTAssertEqual(fake.requests("voice").last, ["_": "action", "name": "say", "text": "Done."])
        XCTAssertEqual(text(call("say")), "text is required")
    }

    func testMacHUDsRefusalIsAToolError() {
        fake.replies["apply"] = { _ in ["ok": false, "error": "no loadout Nope"] }
        let result = call("apply_loadout", ["name": "Nope"])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(text(result), "no loadout Nope")
    }

    /// With multi-desktop loadouts off MacHUD refuses the every-screen capture; the tool passes
    /// its words on unchanged.
    func testEveryScreenCaptureRefusalIsPassedOn() {
        let refusal = "Capturing every screen is experimental. Turn on Multi-desktop loadouts under Experimental in MacHUD's settings to use it."
        fake.replies["capture"] = { args in args["screens"] == "all" ? ["ok": false, "error": refusal] : ["ok": true] }
        let result = call("capture_loadout", ["name": "All", "all_screens": true])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(text(result), refusal)
        XCTAssertEqual(call("capture_loadout", ["name": "Here"])["isError"] as? Bool, false)
    }

    /// An agent reads that a loadout is one screen, and that spanning ones are experimental.
    func testLoadoutToolsSayALoadoutIsOneScreen() throws {
        let list = try XCTUnwrap(request("tools/list")["result"] as? [String: Any])["tools"] as? [[String: Any]] ?? []
        func description(_ name: String) -> String {
            list.first { $0["name"] as? String == name }?["description"] as? String ?? ""
        }
        for name in ["apply_loadout", "capture_loadout"] {
            let text = description(name)
            XCTAssertTrue(text.contains("the display the pointer is on"), "\(name): \(text)")
            XCTAssertTrue(text.contains("the desktop showing"), "\(name): \(text)")
            XCTAssertTrue(text.contains("experimental Multi-desktop loadouts setting"), "\(name): \(text)")
        }
        XCTAssertTrue(description("apply_loadout").contains("switches desktops only to fetch the window of an app that has a single window"),
                      description("apply_loadout"))
        XCTAssertTrue(description("list_loadouts").contains("experimental Multi-desktop loadouts setting"),
                      description("list_loadouts"))
    }

    func testMacHUDNotRunningIsAToolError() {
        fake.stop()
        let result = call("list_loadouts")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertTrue(text(result).hasPrefix("MacHUD is not running (no socket at \(fake.path))"), text(result))
        let status = call("machud_status")
        XCTAssertEqual(status["isError"] as? Bool, true)
    }

    func testStatusGathersTheDesktop() throws {
        fake.replies["screens"] = { _ in ["ok": true, "screens": [["index": 0, "name": "Built-in", "main": true, "builtin": true,
                                                                    "w": 1512, "h": 982, "spaces": 3, "currentSpace": 1,
                                                                    "persistentID": "x"]]] }
        fake.replies["loadouts"] = { _ in ["ok": true, "startup": "", "loadouts": [["name": "Work", "layout": "Halves", "slots": []]],
                                           "heldBack": 2, "heldBackNote": "2 loadouts span…"] }
        fake.replies["status"] = { _ in ["ok": true, "activeLoadout": "Work"] }
        fake.replies["tooldock"] = { _ in ["ok": true, "enabled": true, "position": "bottom", "visible": true, "buttons": []] }
        fake.replies["panels"] = { _ in ["ok": true, "panels": [["id": "xyz.machud.scratch/pad", "visible": true]]] }
        fake.replies["park"] = { _ in ["ok": true, "parked": [["id": "left", "label": "Safari"]], "orbs": []] }
        fake.replies["voice"] = { args in
            args["_"] == "status" ? ["ok": true, "status": "running", "connected": true, "pid": 12]
                : ["ok": true, "state": ["phase": ["name": "idle"], "brainAvailable": true, "inputLevel": 0.2]]
        }
        let result = call("machud_status")
        XCTAssertEqual(result["isError"] as? Bool, false, text(result))
        let status = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        XCTAssertNil(status["unavailable"])
        XCTAssertEqual((status["screens"] as? [[String: Any]])?.first?["spaces"] as? Int, 3)
        XCTAssertNil((status["screens"] as? [[String: Any]])?.first?["persistentID"])
        XCTAssertEqual((status["loadouts"] as? [[String: Any]])?.first?["lastApplied"] as? Bool, true)
        XCTAssertEqual(status["loadoutsHeldBack"] as? Int, 2)
        XCTAssertEqual(status["loadoutsHeldBackNote"] as? String, "2 loadouts span…")
        XCTAssertEqual((status["toolDock"] as? [String: Any])?["position"] as? String, "bottom")
        XCTAssertNil((status["toolDock"] as? [String: Any])?["buttons"])
        XCTAssertEqual((status["parked"] as? [[String: Any]])?.first?["label"] as? String, "Safari")
        let voice = try XCTUnwrap(status["voice"] as? [String: Any])
        XCTAssertEqual(voice["status"] as? String, "running")
        XCTAssertEqual(voice["brainAvailable"] as? Bool, true)
        XCTAssertNil(voice["inputLevel"])
        let apps = try XCTUnwrap(status["apps"] as? [[String: Any]])
        XCTAssertEqual(apps.map { $0["app"] as? String }, ["xyz.machud.scratch", "xyz.example.sessions"])
        XCTAssertEqual((apps[0]["panels"] as? [[String: Any]])?.first?["visible"] as? Bool, true)
        XCTAssertEqual(apps[1]["actions"] as? [String], ["open-session", "approve", "deny"])
        XCTAssertEqual(apps[0]["outdated"] as? Bool, true)
        XCTAssertEqual(apps[0]["outdatedReason"] as? String, "rebuilt after it started")
        XCTAssertEqual(apps[0]["olderContract"] as? Bool, true)
        XCTAssertEqual(apps[1]["outdated"] as? Bool, false)
        XCTAssertEqual(apps[1]["olderContract"] as? Bool, false)
    }

    func testDiagnoseSavesASnapshotAndReturnsItsPathAndAnomalies() throws {
        fake.replies["diagnose"] = { _ in
            ["ok": true, "path": "/Users/me/Library/Logs/MacHUD/diagnose-20261003-181500.json",
             "anomalies": ["MacHUDVoice window #812 is on desktop 3 of 4 on DELL but not the one showing (desktop 1)"]]
        }
        let result = call("machud_diagnose")
        XCTAssertEqual(result["isError"] as? Bool, false, text(result))
        let content = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        XCTAssertEqual(content["path"] as? String, "/Users/me/Library/Logs/MacHUD/diagnose-20261003-181500.json")
        XCTAssertEqual((content["anomalies"] as? [String])?.count, 1)
        XCTAssertNil(content["ok"], "the reply is the tool's result without ok")
        XCTAssertEqual(fake.requests("diagnose"), [[:]], "no arguments reach MacHUD")
    }

    func testDiagnoseTakesNoArgumentsAndSaysItChangesNothingOnScreen() throws {
        loadApps()
        let result = try XCTUnwrap(request("tools/list")["result"] as? [String: Any])
        let list = try XCTUnwrap(result["tools"] as? [[String: Any]])
        let tool = try XCTUnwrap(list.first { $0["name"] as? String == "machud_diagnose" })
        let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
        XCTAssertEqual((schema["properties"] as? [String: Any])?.count, 0)
        XCTAssertNil(schema["required"])
        let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any])
        XCTAssertEqual(annotations["destructiveHint"] as? Bool, false)
        XCTAssertEqual(annotations["openWorldHint"] as? Bool, false)
        let description = tool["description"] as? String ?? ""
        XCTAssertTrue(description.contains("changes nothing on screen"), description)
        XCTAssertTrue(description.contains("before restarting"), "the point is to capture the state before a relaunch clears it")
    }

    func testDiagnoseRefusedIsAToolError() {
        fake.replies["diagnose"] = { _ in ["ok": false, "error": "could not write /nope/diagnose.json"] }
        let result = call("machud_diagnose")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(text(result), "could not write /nope/diagnose.json")
    }

    func testStatusReportsAMissingPartWithoutFailing() throws {
        fake.replies["voice"] = { _ in ["ok": false, "error": "the voice host is not running"] }
        let status = try XCTUnwrap(call("machud_status")["structuredContent"] as? [String: Any])
        XCTAssertEqual((status["unavailable"] as? [String: String])?["voice"], "the voice host is not running")
        XCTAssertNotNil(status["apps"])
    }

    // MARK: - list_changed

    func testLegacyClientIsToldWhenTheAppsChange() throws {
        request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:]])
        let server = server!
        let watcher = AppWatcher(tools: tools, retryInterval: 0.2, settle: 0.05) { server.toolsMayHaveChanged() }
        offMain { watcher.start() }
        defer { watcher.stop() }
        request("tools/list")
        // Subscribing happens on a background thread; wait until MacHUD has the subscriber.
        XCTAssertTrue(spin(until: { self.fake.server.subscriberCount == 1 }))

        fake.pushState()   // a panel change: same apps, nothing to tell
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(output.notifications("notifications/tools/list_changed").isEmpty)

        fake.setApps([FakeMacHUD.pad, FakeMacHUD.dashboard, FakeMacHUD.stash])
        fake.pushState()
        XCTAssertTrue(spin(until: { self.output.notifications("notifications/tools/list_changed").count == 1 }))
        XCTAssertNil(output.notifications("notifications/tools/list_changed")[0]["params"])
        let list = try XCTUnwrap((request("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let show = try XCTUnwrap(list.first { $0["name"] as? String == "show_panel" })
        XCTAssertTrue((show["description"] as? String ?? "").contains("Stash (xyz.machud.stash)"))
    }

    func testModernSubscriptionCarriesItsIdAndEndsOnCancel() throws {
        let server = server!
        let watcher = AppWatcher(tools: tools, retryInterval: 0.2, settle: 0.05) { server.toolsMayHaveChanged() }
        offMain { watcher.start() }
        defer { watcher.stop() }
        let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]
        request("tools/list", ["_meta": meta])
        server.receive(line: JSONLine.string(["jsonrpc": "2.0", "id": "sub-1", "method": "subscriptions/listen",
                                              "params": ["_meta": meta, "notifications": ["toolsListChanged": true]]]))
        XCTAssertTrue(spin(until: { self.fake.server.subscriberCount == 1 }))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        fake.setApps([FakeMacHUD.pad])
        fake.pushState()
        XCTAssertTrue(spin(until: { !self.output.notifications("notifications/tools/list_changed").isEmpty }))
        let note = output.notifications("notifications/tools/list_changed")[0]
        XCTAssertEqual(((note["params"] as? [String: Any])?["_meta"] as? [String: Any])?["io.modelcontextprotocol/subscriptionId"] as? String,
                       "sub-1")

        server.receive(line: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"sub-1"}}"#)
        XCTAssertTrue(spin(until: { self.output.all.contains { $0["id"] as? String == "sub-1" } }))
        let end = try XCTUnwrap(output.all.first { $0["id"] as? String == "sub-1" }?["result"] as? [String: Any])
        XCTAssertEqual(end["resultType"] as? String, "complete")
    }

    func testWatcherReconnectsWhenMacHUDComesBack() {
        fake.stop()
        let changed = Output()
        let watcher = AppWatcher(tools: tools, retryInterval: 0.1, settle: 0.05) { changed.append("{}") }
        offMain { watcher.start() }
        defer { watcher.stop() }
        XCTAssertTrue(tools.apps.isEmpty)
        let restarted = HUDSocketServer(path: fake.path, label: "machud-mcp.test.restarted")
        restarted.register("apps") { _, done in done(["ok": true, "apps": [FakeMacHUD.pad]]) }
        XCTAssertTrue(restarted.start())
        defer { restarted.stop() }
        XCTAssertTrue(spin(until: { self.tools.apps.map(\.id) == ["xyz.machud.scratch"] }))
        XCTAssertTrue(spin(until: { changed.all.count == 1 }))
        XCTAssertTrue(spin(until: { restarted.subscriberCount == 1 }), "subscribed again")
    }
}
