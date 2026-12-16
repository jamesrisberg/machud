import XCTest
import HUDKit
@testable import MacHUDMCPCore

/// A stand-in MacHUD control socket (HUDKit's socket server on a temp path): answers the
/// commands the tool server sends from `replies`, records every request, and pushes `state`
/// events to subscribers. It never reaches the real MacHUD.
@MainActor
final class FakeMacHUD {
    let dir: URL
    let path: String
    let server: HUDSocketServer
    /// Replies by command (default `{"ok": true}`); a closure sees the args.
    var replies: [String: ([String: String]) -> [String: Any]] = [:]
    private(set) var requests: [(command: String, args: [String: String])] = []

    static let commands = ["apps", "panels", "loadouts", "status", "screens", "tooldock", "park", "unpark", "voice",
                           "sessions", "feed", "summon", "dismiss", "apply", "capture", "widgets", "diagnose"]

    init() {
        dir = URL(fileURLWithPath: "/tmp/mcp-\(getpid())-\(Int.random(in: 0..<100_000))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("m.sock").path
        server = HUDSocketServer(path: path, label: "machud-mcp.test.fake")
        for command in Self.commands {
            server.register(command) { [unowned self] args, done in
                self.requests.append((command, args))
                done(self.replies[command]?(args) ?? ["ok": true])
            }
        }
        setApps([Self.pad, Self.dashboard])
    }

    func start() { XCTAssertTrue(server.start()) }

    func stop() { server.stop() }

    func cleanUp() {
        server.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    func requests(_ command: String) -> [[String: String]] {
        requests.filter { $0.command == command }.map(\.args)
    }

    /// Pushes a `state` event to every subscriber (what MacHUD does when apps change).
    func pushState() { server.publish("state", payload: ["panels": []]) }

    func setApps(_ apps: [[String: Any]]) {
        replies["apps"] = { _ in ["ok": true, "apps": apps] }
    }

    static let pad: [String: Any] = [
        "id": "xyz.machud.scratch", "name": "Scratch", "health": "running", "running": true,
        "outdated": true, "outdatedReason": "rebuilt after it started",
        "contract": ["app": "0.1", "machud": "0.2", "older": true],
        "panels": ["xyz.machud.scratch/pad"],
        "manifest": ["id": "xyz.machud.scratch", "name": "Scratch", "socket": "scratch",
                     "panels": [["id": "pad", "title": "Scratch", "kind": "hover", "capabilities": ["acceptsFileDrop"],
                                 "verbs": ["show", "hide", "toggle", "frame", "mode", "append", "new", "clear"]]]],
    ]
    static let dashboard: [String: Any] = [
        "id": "xyz.example.sessions", "name": "Sessions", "health": "notRunning", "running": false,
        "panels": ["xyz.example.sessions/dashboard"],
        "manifest": ["id": "xyz.example.sessions", "name": "Sessions", "socket": "sessions",
                     "panels": [["id": "dashboard", "title": "Dashboard", "kind": "windowed",
                                 "capabilities": ["agent-sessions"],
                                 "verbs": ["show", "hide", "frame", "open-session", "approve", "deny"]]]],
    ]
    static let stash: [String: Any] = [
        "id": "xyz.machud.stash", "name": "Stash", "health": "running", "running": true,
        "panels": ["xyz.machud.stash/history"],
        "manifest": ["id": "xyz.machud.stash", "name": "Stash", "socket": "stash",
                     "panels": [["id": "history", "title": "Stash", "kind": "hover", "capabilities": ["text-feed"],
                                 "verbs": ["show", "hide", "paste"]]]],
    ]
    static let tally: [String: Any] = [
        "id": "xyz.machud.tallyhud", "name": "TallyHUD", "health": "running", "running": true,
        "panels": ["xyz.machud.tallyhud/main"],
        "manifest": [
            "id": "xyz.machud.tallyhud", "name": "TallyHUD", "socket": "tallyhud",
            "panels": [[
                "id": "main", "title": "TallyHUD", "kind": "hover",
                "capabilities": ["acceptsFileDrop"],
                "verbs": ["show", "hide", "toggle", "frame", "mode", "bump", "say", "reset", "wheel", "exec"],
            ]],
            "commands": [
                ["id": "toggle", "title": "Show TallyHUD", "help": "Opens the counter panel.",
                 "panel": "main", "hotkey": ["key": "h", "modifiers": ["control", "option"]]],
                ["id": "say", "title": "Say something", "action": "say", "args": ["prefix": "Note"],
                 "input": ["arg": "text", "placeholder": "What to say"]],
                ["id": "reset", "title": "Reset the count", "help": "Sets the count back to zero.",
                 "action": "reset", "args": ["to": "0"], "confirm": true],
                ["id": "quick-wheel", "title": "Quick wheel", "action": "wheel",
                 "trigger": "hold", "palette": false,
                 "hotkey": ["key": "g", "modifiers": ["control", "option"]]],
                ["id": "run-shell", "title": "Run command", "action": "exec",
                 "input": ["arg": "text", "placeholder": "Command"], "agents": false],
                ["id": "broken", "title": "Broken command", "action": "not-in-verbs"],
            ],
        ],
    ]
    static let servers: [String: Any] = [
        "id": "xyz.machud.servershud", "name": "serversHUD", "health": "running", "running": true,
        "panels": ["xyz.machud.servershud/main"],
        "manifest": [
            "id": "xyz.machud.servershud", "name": "serversHUD", "socket": "servershud",
            "panels": [[
                "id": "main", "title": "Servers", "kind": "hover",
                "verbs": ["show", "hide", "toggle", "kill", "restart", "danger"],
            ]],
            "commands": [
                ["id": "kill-one", "title": "Stop server 1", "action": "kill", "args": ["id": "1"]],
                ["id": "kill-all", "title": "Stop all dev servers", "action": "kill",
                 "args": ["all": "1"], "confirm": true],
                ["id": "confirm-show", "title": "Confirm panel show", "panel": "main", "confirm": true],
                ["id": "hidden-panel", "title": "Hidden panel show", "panel": "main", "agents": false],
                // Unusable command (invalid default hotkey on confirm) that also sets agents: false.
                ["id": "bad-danger", "title": "Dangerous", "action": "danger",
                 "agents": false, "confirm": true,
                 "hotkey": ["key": "d", "modifiers": ["control", "option"]]],
            ],
        ],
    ]
}

/// Collects what the MCP server writes, one parsed JSON object per line.
final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [[String: Any]] = []

    func append(_ line: String) {
        XCTAssertFalse(line.contains("\n"), "stdio messages must not contain newlines")
        let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? ["unparsed": line]
        lock.lock(); lines.append(object); lock.unlock()
    }

    var all: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return lines }

    func response(id: Int) -> [String: Any]? {
        all.first { ($0["id"] as? Int) == id }
    }

    func notifications(_ method: String) -> [[String: Any]] {
        all.filter { $0["method"] as? String == method }
    }
}

@MainActor
func spin(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return condition()
}
