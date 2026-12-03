import AppKit
import HUDKit

@MainActor
protocol DisplayReapplyPrompting: AnyObject {
    func present(_ request: DisplayLoadoutReapply.Request, completion: @escaping (Bool) -> Void)
    func dismiss()
}

/// A display change can suggest reapplying a loadout, but only an answer to the current
/// suggestion can move windows. The loadout and attached displays must still match when answered.
@MainActor
final class DisplayLoadoutReapply {
    struct Context: Equatable {
        var loadout: Loadout
        var displays: [String]
        var configuration: Config = .defaults
    }

    struct Target: Equatable {
        var id: String
        var name: String
    }

    struct Request: Equatable {
        let id = UUID()
        var context: Context
        var target: Target
    }

    private let context: () -> Context?
    private let target: () -> Target?
    private let prompt: DisplayReapplyPrompting
    private let apply: (Request) -> Void
    private var pending: Request?

    init(context: @escaping () -> Context?, target: @escaping () -> Target?,
         prompt: DisplayReapplyPrompting, apply: @escaping (Request) -> Void) {
        self.context = context
        self.target = target
        self.prompt = prompt
        self.apply = apply
    }

    func displaysChanged() {
        cancel()
        guard let context = context(), let target = target(), context.displays.contains(target.id) else { return }
        let request = Request(context: context, target: target)
        pending = request
        prompt.present(request) { [weak self] yes in _ = self?.respond(id: request.id, reapply: yes) }
    }

    /// Turning the setting off, editing/deleting the loadout, or changing displays invalidates it.
    func contextChanged() {
        if let pending, context() != pending.context { cancel() }
    }

    func cancel() {
        guard pending != nil else { return }
        pending = nil
        prompt.dismiss()
    }

    @discardableResult
    private func respond(id: UUID, reapply: Bool) -> Bool {
        guard let request = pending, request.id == id else { return false }
        pending = nil
        prompt.dismiss()
        guard !reapply || context() == request.context else { return false }
        if reapply { apply(request) }
        return true
    }

    func register(on server: HUDSocketServer) {
        server.register("display-reapply") { [weak self] args, done in
            done(self?.handle(args) ?? ["ok": false, "error": "app stopping"])
        }
    }

    /// The same explicit decision as the popup, tied to a particular prompt so a stale
    /// script or agent response cannot approve a later display change.
    func handle(_ args: [String: String]) -> [String: Any] {
        let action = args["action"] ?? args["_"] ?? "status"
        switch action {
        case "status":
            let request: Any = pending.map {
                ["id": $0.id.uuidString, "loadout": $0.context.loadout.name,
                 "screen": $0.target.name, "screenID": $0.target.id]
            } ?? NSNull()
            return ["ok": true, "pending": request]
        case "accept", "dismiss":
            guard let text = args["id"], let id = UUID(uuidString: text),
                  respond(id: id, reapply: action == "accept") else {
                return ["ok": false, "error": "No matching current display-change prompt"]
            }
            return ["ok": true, "reapplying": action == "accept"]
        default:
            return ["ok": false, "error": "display-reapply takes status, accept or dismiss"]
        }
    }
}
