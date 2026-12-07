import Foundation

enum OrbForm: Equatable {
    /// The round orb (resting, agent, working, speaking).
    case orb
    /// Stretched sideways into the dictation waveform body.
    case waveform
}

enum OrbTint: Equatable, CaseIterable {
    case resting, muted, armed, dictation, agent, working, approval, speaking, failed
}

enum OrbMotion: Equatable {
    case none
    /// Waveform bars from the level history.
    case bars
    /// SpeakFree's transcribing spinner inside the waveform body.
    case spinner
    /// The orb grows with the input level.
    case pulse
    /// A highlight circles the rim.
    case spin
    /// A slow glow.
    case breathe
    /// Resting: a soft halo breathing slowly and a gentle float below the rest position.
    case idle
    /// The fn gesture is undecided: the orb swells a little and a soft ring follows the level.
    case armed
}

/// What the orb and card show for one moment: the state mapped through the presenter's
/// few display rules (failure display time, card linger, hover peek).
struct OrbScene: Equatable {
    var hidden: Bool
    /// The idle orb has a place inside the camera housing.
    var tucked = false
    var form: OrbForm
    var tint: OrbTint
    var motion: OrbMotion
    /// VoiceOver value for the orb.
    var accessibilityStatus: String
    /// The card to show, nil when it is folded away.
    var card: VoiceCard?
    /// A failure or informational message shown under the orb.
    var errorMessage: String?
    /// The card's "Open in …" button title, when the brain's session can be shown elsewhere.
    var sessionLink: String?
    var muted = false
    /// How much of the conversation the card shows.
    var cardMode: VoiceCardMode = .peek

    /// The pinned or expanded conversation is on screen in place of the card's peek.
    var showsConversation: Bool { !hidden && cardMode != .peek }

    init(hidden: Bool, form: OrbForm, tint: OrbTint, motion: OrbMotion, accessibilityStatus: String,
         card: VoiceCard? = nil, errorMessage: String? = nil, sessionLink: String? = nil, muted: Bool = false) {
        self.hidden = hidden
        self.form = form
        self.tint = tint
        self.motion = motion
        self.accessibilityStatus = accessibilityStatus
        self.card = card
        self.errorMessage = errorMessage
        self.sessionLink = sessionLink
        self.muted = muted
    }
}

/// Maps `VoiceHostState` to an `OrbScene`. The controller owns every piece of voice state; the
/// tracker only keeps the display timing the state cannot carry: when a message appeared (it
/// shows for `failureDisplay`), when an agent turn ended (the card lingers for `cardLinger`),
/// and whether the pointer is over the orb or card (hover peeks the last card). Those timings
/// govern the peek; a pinned or expanded card stays until the controller changes its mode.
struct OrbSceneTracker {
    static let failureDisplay: TimeInterval = 3
    static let cardLinger: TimeInterval = 8
    static let hoverGrace: TimeInterval = 0.4

    private(set) var state = VoiceHostState()
    private var messageShownAt: Date?
    private var cardLingerUntil: Date?
    private var hovering = false
    private var hoverGraceUntil: Date?

    mutating func ingest(_ new: VoiceHostState, now: Date) {
        let old = state
        state = new
        switch new.phase {
        case .failed, .notice:
            if new.phase != old.phase { messageShownAt = now }
        default:
            messageShownAt = nil
        }
        if new.card == nil || Self.isTake(new.phase) {
            cardLingerUntil = nil
        } else if Self.isTurn(new.phase) {
            cardLingerUntil = nil
        } else if Self.isTurn(old.phase) {
            cardLingerUntil = now.addingTimeInterval(Self.cardLinger)
        }
    }

    mutating func setHovering(_ hovering: Bool, now: Date) {
        if self.hovering && !hovering { hoverGraceUntil = now.addingTimeInterval(Self.hoverGrace) }
        if hovering { hoverGraceUntil = nil }
        self.hovering = hovering
    }

    func scene(now: Date, tuckWhenIdle: Bool = false) -> OrbScene {
        var phase = state.phase
        var errorMessage: String?
        switch phase {
        case .failed(let message), .notice(let message):
            if let shown = messageShownAt, now.timeIntervalSince(shown) < Self.failureDisplay {
                errorMessage = message
            } else {
                phase = .idle
            }
        default: break
        }
        var scene = Self.map(phase, muted: state.muted, gesturePending: state.gesturePending)
        scene.errorMessage = errorMessage
        if case .listening = phase, let problem = state.microphoneProblem {
            scene.errorMessage = problem
            scene.accessibilityStatus = problem
            scene.tint = .failed
        }
        scene.muted = state.muted
        if state.hiddenForFullScreen {
            scene.hidden = true
            scene.errorMessage = nil
            return scene
        }
        scene.cardMode = state.cardMode
        scene.card = scene.showsConversation || showsCard(phase: phase, now: now) ? state.card : nil
        let hoverKeepsOpen = hovering || (hoverGraceUntil.map { now < $0 } ?? false)
        scene.tucked = tuckWhenIdle && phase == .idle && !state.gesturePending && !hoverKeepsOpen
            && scene.card == nil && !scene.showsConversation
        if scene.card != nil, state.sessionKey != nil { scene.sessionLink = Self.sessionLink(provider: state.sessionProvider) }
        return scene
    }

    /// "Open in <app>", or a plain title until MacHUD has named the app.
    static func sessionLink(provider: String?) -> String {
        guard let provider, !provider.isEmpty else { return "Open Session" }
        return "Open in \(provider)"
    }

    /// The next moment the scene changes without a new state (a message or linger expiring,
    /// hover grace ending), so the presenter can re-render then.
    func nextDeadline(now: Date) -> Date? {
        var deadlines: [Date] = []
        if let shown = messageShownAt { deadlines.append(shown.addingTimeInterval(Self.failureDisplay)) }
        if state.card != nil, let linger = cardLingerUntil { deadlines.append(linger) }
        if let grace = hoverGraceUntil { deadlines.append(grace) }
        return deadlines.filter { $0 > now }.min()
    }

    private func showsCard(phase: VoicePhase, now: Date) -> Bool {
        guard state.card != nil, !Self.isTake(phase) else { return false }
        if Self.isTurn(phase) { return true }
        if let linger = cardLingerUntil, now < linger { return true }
        if hovering { return true }
        if let grace = hoverGraceUntil, now < grace { return true }
        return false
    }

    /// Recording or transcribing a new take: the old card folds away.
    private static func isTake(_ phase: VoicePhase) -> Bool {
        switch phase {
        case .listening, .transcribing: return true
        default: return false
        }
    }

    /// The brain is on a turn: the card is open.
    private static func isTurn(_ phase: VoicePhase) -> Bool {
        switch phase {
        case .working, .awaitingApproval, .speaking: return true
        default: return false
        }
    }

    /// - Parameter gesturePending: an fn take whose gesture is undecided shows the armed orb
    ///   until it commits to the waveform (dictation) or the agent's pulse.
    static func map(_ phase: VoicePhase, muted: Bool, gesturePending: Bool = false) -> OrbScene {
        func s(_ form: OrbForm, _ tint: OrbTint, _ motion: OrbMotion, _ status: String) -> OrbScene {
            OrbScene(hidden: false, form: form, tint: tint, motion: motion, accessibilityStatus: status)
        }
        if gesturePending, phase == .idle || phase == .listening(.dictation) {
            return s(.orb, .armed, .armed, "Listening")
        }
        switch phase {
        case .idle: return muted ? s(.orb, .muted, .none, "Muted") : s(.orb, .resting, .idle, "Ready")
        case .listening(.dictation): return s(.waveform, .dictation, .bars, "Dictating")
        case .transcribing(.dictation): return s(.waveform, .dictation, .spinner, "Transcribing")
        case .listening(.agent): return s(.orb, .agent, .pulse, "Listening")
        case .transcribing(.agent): return s(.orb, .agent, .spin, "Transcribing")
        case .working: return s(.orb, .working, .spin, "Working")
        case .awaitingApproval: return s(.orb, .approval, .breathe, "Waiting for approval")
        case .speaking: return s(.orb, .speaking, .breathe, "Speaking")
        case .failed(let message): return s(.orb, .failed, .none, "Error: \(message)")
        case .notice(let message): return s(.orb, .resting, .idle, message)
        }
    }
}

/// Fixed-length history of input levels for the waveform, oldest first.
struct LevelHistory: Equatable {
    private(set) var values: [Double]

    init(capacity: Int = OrbLayout.barCount) {
        values = Array(repeating: 0, count: capacity)
    }

    /// A non-finite level is skipped (clamping would pass NaN through to the bars).
    mutating func append(_ level: Double) {
        guard !values.isEmpty, level.isFinite else { return }
        values.removeFirst()
        values.append(min(max(level, 0), 1))
    }

    mutating func reset() {
        values = Array(repeating: 0, count: values.count)
    }
}

/// Text trimming for the card, which has a fixed height budget.
enum OrbCardText {
    static let replyLimit = 900
    static let progressLimit = 3

    /// The end of a long reply (the part being spoken or streamed), led by an ellipsis.
    static func replyTail(_ reply: String, limit: Int = replyLimit) -> String {
        guard reply.count > limit else { return reply }
        var tail = String(reply.suffix(limit))
        if let space = tail.firstIndex(of: " "), tail.distance(from: tail.startIndex, to: space) < 40 {
            tail = String(tail[tail.index(after: space)...])
        }
        return "…" + tail
    }

    static func progressTail(_ lines: [String], limit: Int = progressLimit) -> [String] {
        Array(lines.suffix(limit))
    }
}
