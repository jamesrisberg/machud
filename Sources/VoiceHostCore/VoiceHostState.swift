import Foundation

/// What the voice host is doing, as the orb, MacHUD and the `machud-voice` socket see it.
/// The controller is the only writer; the UI renders it and never keeps state of its own.
public struct VoiceHostState: Codable, Equatable, Sendable {
    public var phase: VoicePhase
    /// Microphone level while listening, 0...1, for the waveform and the orb's pulse.
    public var inputLevel: Double
    /// Shown while the recorder is waiting for usable microphone audio during a take.
    public var microphoneProblem: String?
    /// Words heard so far in the current take.
    public var partialTranscript: String
    /// The reply card: present from the first agent turn until dismissed.
    public var card: VoiceCard?
    /// The frontmost app is full screen on the orb's screen; the orb hides, the gestures still work.
    public var hiddenForFullScreen: Bool
    /// The brain service is running, reachable and able to take a turn.
    public var brainAvailable: Bool
    /// Why the brain cannot take a turn, in words for the user ("Choose a workspace folder for
    /// the agent.", "Codex is not installed."); nil once it can.
    public var brainProblem: String?
    /// The brain's current session, when its runtime drives one other apps also show (the
    /// runtime's own key, BrainKit's `sessionKey`); `openSession` asks MacHUD to show it.
    public var sessionKey: String?
    /// The app MacHUD opens agent sessions in (the `agent-sessions` provider), once known.
    public var sessionProvider: String?
    /// The runtime the brain companion reports running (`codex`, `claude`, …); nil while none
    /// is connected. It differs from the chosen `brain.runtime` until a switch lands.
    public var activeRuntime: String?
    /// The wake word is armed and listening.
    public var wakeListening: Bool
    /// Why the wake word is on but not listening, in words for the user ("Download the Hey
    /// Jarvis model to use the wake word."); nil while it listens, and while it is off or muted.
    public var wakeProblem: String?
    /// The user muted the voice host: no fn gestures, no wake word, no spoken replies.
    public var muted: Bool
    /// An fn press began a take and the gesture is not decided yet: a second press could still
    /// move it to the agent. True from the press until the double-tap window lapses, the press
    /// outlasts a tap, the second press arrives, or the take ends. The orb shows a neutral
    /// armed look meanwhile, so it never morphs into the waveform only to turn back.
    public var gesturePending: Bool
    /// How much of the conversation the card under the orb shows.
    public var cardMode: VoiceCardMode
    /// How the latest hands-free take ended, what started it and what the endpointer measured;
    /// nil until one has.
    public var lastTakeEnd: VoiceTakeEnd?

    public init(phase: VoicePhase = .idle, inputLevel: Double = 0, partialTranscript: String = "",
                card: VoiceCard? = nil, hiddenForFullScreen: Bool = false, brainAvailable: Bool = false,
                brainProblem: String? = nil, sessionKey: String? = nil, sessionProvider: String? = nil,
                activeRuntime: String? = nil,
                wakeListening: Bool = false, wakeProblem: String? = nil, muted: Bool = false,
                gesturePending: Bool = false, cardMode: VoiceCardMode = .peek,
                lastTakeEnd: VoiceTakeEnd? = nil) {
        self.phase = phase
        self.inputLevel = inputLevel
        self.partialTranscript = partialTranscript
        self.card = card
        self.hiddenForFullScreen = hiddenForFullScreen
        self.brainAvailable = brainAvailable
        self.brainProblem = brainProblem
        self.sessionKey = sessionKey
        self.sessionProvider = sessionProvider
        self.activeRuntime = activeRuntime
        self.wakeListening = wakeListening
        self.wakeProblem = wakeProblem
        self.muted = muted
        self.gesturePending = gesturePending
        self.cardMode = cardMode
        self.lastTakeEnd = lastTakeEnd
    }
}

/// Why a take ended and what started it, for diagnosing takes that end too soon or too late
/// and takes nobody meant to start. Logged for every take; `lastTakeEnd` keeps the latest
/// hands-free one.
public struct VoiceTakeEnd: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Equatable, Sendable {
        /// The pause after speech (automatic end of turn).
        case pause
        /// The take reached the endpointer's maximum length.
        case maximum
        /// No speech was heard 10 s into an automatic take: it is thrown away, not sent.
        case nothingHeard
        /// A tap: the orb, the fn key or `action stop`.
        case stop
        /// Thrown away: `action cancel`, mute, a discarded fn tap or a change to the fn key setup.
        case cancelled
        /// The dictation failed (no speech model, too short to transcribe, an audio error).
        case failed
        /// The dictation ended the take by itself.
        case dictation
    }

    public var reason: Reason
    /// The take's length, from its start to its end.
    public var seconds: TimeInterval
    /// Quiet measured since the last speech; nil while speech was still going on, or before any.
    public var quietMs: Int?
    /// The noise floor and the speech threshold at the end, on SpeakFree's level scale (0...1,
    /// RMS / 0.15); nil once no level arrived.
    public var floor: Double?
    public var threshold: Double?
    /// The pause the take needed to end on its own, grace included; nil when silence never
    /// ends it (end of turn "manual").
    public var pause: TimeInterval?
    /// The latest words read as an unfinished sentence, so the pause carried the grace.
    public var grace: Bool
    /// What started the take; nil from a voice host that does not report it.
    public var trigger: VoiceTakeTrigger?

    public init(reason: Reason, seconds: TimeInterval, quietMs: Int? = nil, floor: Double? = nil,
                threshold: Double? = nil, pause: TimeInterval? = nil, grace: Bool = false,
                trigger: VoiceTakeTrigger? = nil) {
        self.reason = reason
        self.seconds = seconds
        self.quietMs = quietMs
        self.floor = floor
        self.threshold = threshold
        self.pause = pause
        self.grace = grace
        self.trigger = trigger
    }

    /// The log line: `pause after 2050 ms quiet (floor 0.021, threshold 0.050, pause 3.5 s with
    /// grace), take 6.4 s, started by wake word "Hey Jarvis" (score 0.973)`. A take with no
    /// endpointer (one held on the fn key) has neither levels nor a pause.
    public var summary: String {
        var details: [String] = []
        if let floor, let threshold {
            details.append(String(format: "floor %.3f, threshold %.3f", floor, threshold))
        }
        if let pause {
            details.append(String(format: "pause %.1f s", pause) + (grace ? " with grace" : ""))
        } else {
            details.append("ends on a tap")
        }
        let quiet = quietMs.map { " after \($0) ms quiet" } ?? ""
        let started = trigger.map { ", started by \($0.summary)" } ?? ""
        return "\(reason.rawValue)\(quiet) (\(details.joined(separator: ", "))), take "
            + String(format: "%.1f s", seconds) + started
    }
}

/// What started a take. On the wire it is `{"source": …}` plus the fields of its source:
/// `{"source": "wake", "score": 0.973, "phrase": "Hey Jarvis", "frames": 2, "peak": 0.991,
/// "confirmed": true, "confirmMs": 142}`, `{"source": "orb"}`, `{"source": "socket", "action":
/// "ask"}`, `{"source": "key", "gesture": "primary", "retargeted": false}`.
public enum VoiceTakeTrigger: Equatable, Sendable {
    /// The wake word: the score of the frame that completed the detection (0...1, at or above the
    /// threshold), the phrase its model listens for, and the run it completed: how many frames in
    /// a row and the highest score among them (a trigger journaled before the run was recorded
    /// has neither). `confirmed` says whether the speech model heard the phrase in what woke the
    /// listener (false also when it could not tell) and `confirmMs` how long that took; both are
    /// nil when no answer was had: confirmation off, or the wake refused before one.
    case wake(score: Double, phrase: String, frames: Int? = nil, peak: Double? = nil, confirmed: Bool? = nil,
              confirmMs: Int? = nil)
    /// A click on the orb, or the orb pressed through accessibility (they reach the host as the
    /// same action).
    case orb
    /// The socket's `action name=` that started it: `ask`, `click` or `dictate`.
    case socket(action: String)
    /// The fn key: the gesture that began the take, and whether a later gesture moved it to the
    /// other target (to the agent, or back to the cursor).
    case key(KeyGesture, retargeted: Bool)
    /// A source this voice host does not know (a newer one wrote it): every field, `source`
    /// included, as it was, so a conversation saved again keeps it unchanged.
    case unrecognized([String: Field])

    /// A JSON value, for the fields of an unrecognized trigger.
    public indirect enum Field: Codable, Equatable, Sendable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([Field])
        case object([String: Field])

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
            } else if let value = try? c.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? c.decode(Double.self) {
                self = .number(value)
            } else if let value = try? c.decode(String.self) {
                self = .string(value)
            } else if let value = try? c.decode([Field].self) {
                self = .array(value)
            } else {
                self = .object(try c.decode([String: Field].self))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let value): try c.encode(value)
            case .number(let value): try c.encode(value)
            case .string(let value): try c.encode(value)
            case .array(let value): try c.encode(value)
            case .object(let value): try c.encode(value)
            }
        }
    }

    public enum KeyGesture: String, Codable, Equatable, Sendable {
        /// A press: dictation at the cursor.
        case primary
        /// The agent gesture.
        case alternate
    }

    /// `wake`, `orb`, `socket` or `key`, or an unrecognized trigger's own.
    public var source: String {
        switch self {
        case .wake: "wake"
        case .orb: "orb"
        case .socket: "socket"
        case .key: "key"
        case .unrecognized(let fields):
            if case .string(let source)? = fields["source"] { source } else { "" }
        }
    }

    /// For the log: `wake word "Hey Jarvis" (score 0.973, 2 frames, peak 0.991)`, `orb`,
    /// `socket action ask`, `key primary, retargeted`.
    public var summary: String {
        switch self {
        case .wake(let score, let phrase, let frames, let peak, let confirmed, let confirmMs):
            "wake word \"\(phrase)\" (\(Self.wakeDetails(score, frames, peak, confirmed, confirmMs)))"
        case .orb: "orb"
        case .socket(let action): "socket action \(action)"
        case .key(let gesture, let retargeted): "key \(gesture.rawValue)" + (retargeted ? ", retargeted" : "")
        case .unrecognized: source
        }
    }

    /// `score 0.973, 2 frames, peak 0.991, confirmed in 142 ms`, leaving out what the trigger
    /// does not have.
    private static func wakeDetails(_ score: Double, _ frames: Int?, _ peak: Double?, _ confirmed: Bool?,
                                    _ confirmMs: Int?) -> String {
        var details = [String(format: "score %.3f", score)]
        if let frames { details.append("\(frames) frame\(frames == 1 ? "" : "s")") }
        if let peak { details.append(String(format: "peak %.3f", peak)) }
        if let confirmed {
            details.append((confirmed ? "confirmed" : "not confirmed") + (confirmMs.map { " in \($0) ms" } ?? ""))
        }
        return details.joined(separator: ", ")
    }

    /// A wake trigger with what its confirmation found and how long it took; others unchanged.
    func confirming(_ confirmed: Bool, ms: Int) -> VoiceTakeTrigger {
        guard case .wake(let score, let phrase, let frames, let peak, _, _) = self else { return self }
        return .wake(score: score, phrase: phrase, frames: frames, peak: peak, confirmed: confirmed, confirmMs: ms)
    }

    /// The same trigger, marked as moved by a later fn gesture; other triggers are unchanged.
    var retargeted: VoiceTakeTrigger {
        guard case .key(let gesture, _) = self else { return self }
        return .key(gesture, retargeted: true)
    }
}

extension VoiceTakeTrigger: Codable {
    private enum CodingKeys: String, CodingKey {
        case source, score, phrase, frames, peak, confirmed, confirmMs, action, gesture, retargeted
    }

    public func encode(to encoder: Encoder) throws {
        if case .unrecognized(let fields) = self {
            var c = encoder.singleValueContainer()
            return try c.encode(fields)
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        switch self {
        case .wake(let score, let phrase, let frames, let peak, let confirmed, let confirmMs):
            try c.encode(score, forKey: .score)
            try c.encode(phrase, forKey: .phrase)
            try c.encodeIfPresent(frames, forKey: .frames)
            try c.encodeIfPresent(peak, forKey: .peak)
            try c.encodeIfPresent(confirmed, forKey: .confirmed)
            try c.encodeIfPresent(confirmMs, forKey: .confirmMs)
        case .orb:
            break
        case .socket(let action):
            try c.encode(action, forKey: .action)
        case .key(let gesture, let retargeted):
            try c.encode(gesture, forKey: .gesture)
            try c.encode(retargeted, forKey: .retargeted)
        case .unrecognized:
            break
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let source = try c.decode(String.self, forKey: .source)
        switch source {
        case "wake":
            self = .wake(score: try c.decode(Double.self, forKey: .score),
                         phrase: (try? c.decode(String.self, forKey: .phrase)) ?? "",
                         frames: (try? c.decodeIfPresent(Int.self, forKey: .frames)) ?? nil,
                         peak: (try? c.decodeIfPresent(Double.self, forKey: .peak)) ?? nil,
                         confirmed: (try? c.decodeIfPresent(Bool.self, forKey: .confirmed)) ?? nil,
                         confirmMs: (try? c.decodeIfPresent(Int.self, forKey: .confirmMs)) ?? nil)
        case "orb":
            self = .orb
        case "socket":
            self = .socket(action: (try? c.decode(String.self, forKey: .action)) ?? "")
        case "key":
            self = .key(try c.decode(KeyGesture.self, forKey: .gesture),
                        retargeted: (try? c.decode(Bool.self, forKey: .retargeted)) ?? false)
        default:
            self = .unrecognized(try decoder.singleValueContainer().decode([String: Field].self))
        }
    }
}

/// The card under the orb, from a glance to a conversation.
public enum VoiceCardMode: String, Codable, Equatable, Sendable {
    /// The latest exchange, while a turn runs, for a while after, and while the orb is hovered.
    case peek
    /// The pointer is over the card: it stays open and shows the whole conversation, scrollable.
    case pinned
    /// The card was clicked: a larger panel over a scrim, with a field for typing to the agent.
    case expanded
}

/// Where a take's words go.
public enum VoiceMode: String, Codable, Equatable, Sendable {
    /// Pasted at the cursor (SpeakFree dictation).
    case dictation
    /// Sent to the brain as an agent turn.
    case agent
}

public enum VoicePhase: Codable, Equatable, Sendable {
    /// The resting orb.
    case idle
    /// Recording. Dictation shows the waveform; agent shows the pulsing orb.
    case listening(VoiceMode)
    /// Recording ended; the take is being transcribed (and, for dictation, pasted).
    case transcribing(VoiceMode)
    /// The brain is working on a turn.
    case working
    /// The brain is waiting on an approval shown in the card.
    case awaitingApproval
    /// A reply is being spoken aloud.
    case speaking
    /// Something failed; the message is short and user-facing.
    case failed(String)
    /// A brief informational confirmation under the resting orb.
    case notice(String)

    /// On the wire a phase is `{"name": …}`, plus `"mode"` for listening and transcribing and
    /// `"message"` for failed and notice, so socket clients read it without Swift's enum encoding.
    private enum CodingKeys: String, CodingKey { case name, mode, message }

    public var name: String {
        switch self {
        case .idle: "idle"
        case .listening: "listening"
        case .transcribing: "transcribing"
        case .working: "working"
        case .awaitingApproval: "awaitingApproval"
        case .speaking: "speaking"
        case .failed: "failed"
        case .notice: "notice"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        switch self {
        case .listening(let mode), .transcribing(let mode): try c.encode(mode, forKey: .mode)
        case .failed(let message), .notice(let message): try c.encode(message, forKey: .message)
        default: break
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        switch name {
        case "idle": self = .idle
        case "listening": self = .listening(try c.decode(VoiceMode.self, forKey: .mode))
        case "transcribing": self = .transcribing(try c.decode(VoiceMode.self, forKey: .mode))
        case "working": self = .working
        case "awaitingApproval": self = .awaitingApproval
        case "speaking": self = .speaking
        case "failed": self = .failed((try? c.decode(String.self, forKey: .message)) ?? "")
        case "notice": self = .notice(try c.decode(String.self, forKey: .message))
        default:
            throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "Unknown phase \(name)")
        }
    }
}

/// The reply card under the orb.
public struct VoiceCard: Codable, Equatable, Sendable {
    /// What the user asked, as transcribed.
    public var prompt: String
    /// The reply so far (streams in).
    public var reply: String
    /// Short progress lines from tools, newest last.
    public var progress: [String]
    /// An approval the brain is waiting on.
    public var approval: VoiceApproval?
    /// While the reply is spoken, how much of it the card shows: up to the end of the chunk
    /// playing, in `Character`s of `reply`; nil shows all of it.
    public var spokenUpTo: Int?

    public init(prompt: String = "", reply: String = "", progress: [String] = [], approval: VoiceApproval? = nil,
                spokenUpTo: Int? = nil) {
        self.prompt = prompt
        self.reply = reply
        self.progress = progress
        self.approval = approval
        self.spokenUpTo = spokenUpTo
    }

    /// The reply as the card shows it: in step with the voice while it is spoken.
    public var shownReply: String {
        spokenUpTo.map { String(reply.prefix($0)) } ?? reply
    }
}

public struct VoiceApproval: Codable, Equatable, Sendable {
    public var id: String
    /// One line: what the brain wants to do.
    public var summary: String
    /// Optional detail (a command, a path), shown smaller.
    public var detail: String

    public init(id: String, summary: String, detail: String = "") {
        self.id = id
        self.summary = summary
        self.detail = detail
    }
}

/// What the UI and the socket can ask the controller to do.
public enum VoiceHostAction: Codable, Equatable, Sendable {
    /// The orb was clicked: start an agent take, or stop the current take, or dismiss.
    case orbClicked
    /// Start a take directly (the socket's `ask` and `dictate`).
    case start(VoiceMode)
    /// Transcribe one local audio file and copy its text to the clipboard.
    case transcribeAudio(URL)
    /// Stop recording and send the take on.
    case stop
    /// Throw away the current take, cancel file transcription delivery or interrupt the brain.
    case cancel
    case approve(id: String)
    case deny(id: String)
    case dismissCard
    case setMuted(Bool)
    /// Show the brain's current session (`sessionKey`) in the app MacHUD opens sessions in.
    case openSession
    /// The pointer entered or left the card (pins it while over it).
    case cardHovered(Bool)
    /// The card was clicked (expands it).
    case cardClicked
    /// Sets the card's mode directly: Esc or the scrim collapse to `peek`; the socket's `card`.
    case setCardMode(VoiceCardMode)
}

/// The UI's way back into the controller.
@MainActor
public protocol VoiceHostActing: AnyObject {
    func perform(_ action: VoiceHostAction)
    /// Sends `text` to the agent as a typed turn. Nil once it is on its way, else why not.
    func send(typed text: String) -> String?
}

/// Draws the voice host. The controller calls `render` on every state change and
/// `renderConversation` on every change of the conversation; the presenter sends user input
/// back through the `VoiceHostActing` it was given.
@MainActor
public protocol VoiceHostPresenting: AnyObject {
    var intendsToTuckOrb: Bool { get }
    func setOrbInsideNotch(_ inside: Bool)
    func render(_ state: VoiceHostState)
    func renderConversation(_ rows: [ConversationRow])
    /// The window that made the orb's screen full screen, given before the state that hides the
    /// orb is rendered; nil when the orb is not hidden.
    func renderFullScreenEvidence(_ evidence: VoiceFullScreenEvidence?)
    /// The orb's window as AppKit has it now, for `state`'s `orb`; nil from a presenter that
    /// puts no orb on screen.
    func orbWindowReport() -> VoiceOrbWindowReport?
}

extension VoiceHostPresenting {
    public var intendsToTuckOrb: Bool { false }
    public func setOrbInsideNotch(_ inside: Bool) {}
    /// A presenter that shows no conversation ignores it.
    public func renderConversation(_ rows: [ConversationRow]) {}
    public func renderFullScreenEvidence(_ evidence: VoiceFullScreenEvidence?) {}
    public func orbWindowReport() -> VoiceOrbWindowReport? { nil }
}

/// What `state` says about the orb, built when asked rather than published with
/// `VoiceHostState` (the window's frame and alpha change on every frame): what the host intends,
/// the window that hid the orb, and the orb's window as AppKit has it.
public struct VoiceOrbReport: Codable, Equatable, Sendable {
    public enum Intent: String, Codable, Sendable {
        case shown
        case tuckedInsideNotch
        /// `VoiceHostState.hiddenForFullScreen`.
        case hiddenForFullScreen
    }

    public var intended: Intent
    /// While hidden for full screen, the window that made the orb's screen full screen; absent
    /// when the full-screen check named none.
    public var hiddenBy: VoiceFullScreenEvidence?
    /// Absent where no orb is drawn (a headless voice host).
    public var window: VoiceOrbWindowReport?

    public init(intended: Intent, hiddenBy: VoiceFullScreenEvidence? = nil, window: VoiceOrbWindowReport? = nil) {
        self.intended = intended
        self.hiddenBy = hiddenBy
        self.window = window
    }
}

/// The window that satisfied HUDKit's full-screen check for the orb's screen
/// (`HUDFullscreenObserver.evidence(screenID:)`): a drawn layer-0 window of the frontmost app
/// whose bounds equal the screen's frame.
public struct VoiceFullScreenEvidence: Codable, Equatable, Sendable {
    /// The window server's window number.
    public var id: UInt32
    /// The process that owns the window.
    public var pid: Int32
    /// That process's app name; nil when it is not known.
    public var app: String?
    /// The window's bounds in AppKit screen coordinates.
    public var frame: VoiceRect
    /// The window's level (`kCGWindowLayer`).
    public var layer: Int

    public init(id: UInt32, pid: Int32, app: String?, frame: VoiceRect, layer: Int) {
        self.id = id
        self.pid = pid
        self.app = app
        self.frame = frame
        self.layer = layer
    }
}

/// The orb's window as AppKit has it.
public struct VoiceOrbWindowReport: Codable, Equatable, Sendable {
    /// The display the orb is anchored to.
    public struct Screen: Codable, Equatable, Sendable {
        /// The display id (`NSScreenNumber`); nil when it is not known.
        public var id: Int?
        public var frame: VoiceRect
        public var hasNotch: Bool

        public init(id: Int?, frame: VoiceRect, hasNotch: Bool) {
            self.id = id
            self.frame = frame
            self.hasNotch = hasNotch
        }
    }

    /// The window number, as the window server lists it and HUDKit's presence log names it (`#n`).
    public var number: Int
    /// Ordered in.
    public var isVisible: Bool
    public var isOnActiveSpace: Bool
    public var alpha: Double
    public var frame: VoiceRect
    public var level: Int
    public var screen: Screen

    public init(number: Int, isVisible: Bool, isOnActiveSpace: Bool, alpha: Double, frame: VoiceRect, level: Int,
                screen: Screen) {
        self.number = number
        self.isVisible = isVisible
        self.isOnActiveSpace = isOnActiveSpace
        self.alpha = alpha
        self.frame = frame
        self.level = level
        self.screen = screen
    }
}

/// A rectangle on the socket: `{x, y, w, h}` in points, AppKit screen coordinates (origin at
/// the bottom left of the primary screen), as `machud diagnose` writes them.
public struct VoiceRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(_ rect: CGRect) {
        x = Double(rect.minX)
        y = Double(rect.minY)
        w = Double(rect.width)
        h = Double(rect.height)
    }
}
