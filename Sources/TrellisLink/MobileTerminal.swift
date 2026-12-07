import Foundation

/// Joins a session's live output onto `session.attachMirror`'s repaint exactly (FR-MC11, MC-12). The phone subscribes to
/// the session's output first, then attaches; events that arrive before the answer wait here. From the attach cursor on,
/// each event's bytes are written once: what came before the cursor is dropped, an event straddling it is cut, and a hole
/// (or the Mac's `gap`) asks for a new attach instead of drawing a corrupted screen.
public struct MirrorSplicer: Sendable {
    public enum Step: Equatable, Sendable {
        /// Bytes for the terminal, then the cursor to acknowledge (`LinkOutput.ackNotification`).
        case write([UInt8], acknowledge: String)
        /// Output is missing: attach again for a fresh repaint.
        case reattach
    }

    private struct Held: Sendable {
        var bytes: Data
        var cursor: String
        var nextCursor: String
        var gap: Bool
    }

    /// The offset written up to; nil until attached.
    public private(set) var position: UInt64?
    private var held: [Held] = []
    private var heldBytes = 0
    private var overflowed = false
    /// Output held before the attach answer arrives; more than this attaches again.
    public static let holdLimit = 4 * 1_048_576

    public init() {}

    /// The attach answered with `cursor`: everything held is applied from there.
    public mutating func attached(cursor: String) -> [Step] {
        guard let offset = LinkOutputCursor(token: cursor)?.offset else { return [.reattach] }
        position = offset
        let waiting = held
        held = []; heldBytes = 0
        if overflowed {
            overflowed = false
            return [.reattach]
        }
        var steps: [Step] = []
        for item in waiting {
            let next = apply(item)
            steps += next
            if next.contains(.reattach) { break }
        }
        return steps
    }

    /// One `session.output` event's `data`.
    public mutating func output(_ data: LinkJSON) -> [Step] {
        guard let base64 = data["base64"]?.string, let bytes = Data(base64Encoded: base64), let cursor = data["cursor"]?.string,
            let nextCursor = data["nextCursor"]?.string
        else { return [] }
        let item = Held(bytes: bytes, cursor: cursor, nextCursor: nextCursor, gap: data["gap"] == .bool(true))
        guard position != nil else {
            heldBytes += bytes.count
            if heldBytes > Self.holdLimit { overflowed = true; held = [] } else if !overflowed { held.append(item) }
            return []
        }
        return apply(item)
    }

    /// Forgets the attach: a new one starts holding again.
    public mutating func reset() {
        position = nil; held = []; heldBytes = 0; overflowed = false
    }

    private mutating func apply(_ item: Held) -> [Step] {
        guard let position, let start = LinkOutputCursor(token: item.cursor)?.offset, let end = LinkOutputCursor(token: item.nextCursor)?.offset,
            end >= start
        else { return [.reattach] }
        // Already in the repaint (a gap the attach answered, too).
        if end <= position { return [] }
        // A gap past the cursor, or a hole before this event: bytes we need are gone.
        guard !item.gap, start <= position else {
            self.position = nil
            return [.reattach]
        }
        let skip = Int(position - start)
        guard skip <= item.bytes.count else { return [.reattach] }
        self.position = end
        return [.write([UInt8](item.bytes.dropFirst(skip)), acknowledge: item.nextCursor)]
    }
}

/// The key bar's keys and the bytes each sends (MC-13). Arrows follow the terminal's cursor-key mode, which the repaint's
/// modes restore, so a full-screen program gets what it asked for.
public enum TerminalKey: Equatable, Sendable {
    case escape, tab, enter, up, down, left, right

    public func bytes(applicationCursor: Bool) -> [UInt8] {
        let lead: UInt8 = applicationCursor ? 0x4F : 0x5B  // ESC O … or ESC [ …
        switch self {
        case .escape: return [0x1B]
        case .tab: return [0x09]
        case .enter: return [0x0D]
        case .up: return [0x1B, lead, 0x41]
        case .down: return [0x1B, lead, 0x42]
        case .right: return [0x1B, lead, 0x43]
        case .left: return [0x1B, lead, 0x44]
        }
    }

    /// The control byte for a character typed after `⌃`: letters, and `@ [ \ ] ^ _ ? space`. Nil when there is none.
    public static func control(_ character: Character) -> UInt8? {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, scalar.isASCII else { return nil }
        let value = UInt8(scalar.value)
        switch value {
        case 0x61...0x7A: return value - 0x60  // a–z
        case 0x40...0x5F: return value - 0x40  // @ A–Z [ \ ] ^ _
        case 0x3F: return 0x7F  // ?
        case 0x20: return 0x00  // space
        default: return nil
        }
    }
}

/// `⌃` on the key bar: armed, it turns the next character typed into its control byte, then clears (MC-13).
public struct ControlLatch: Equatable, Sendable {
    public private(set) var armed = false
    public init() {}
    public mutating func toggle() { armed.toggle() }

    /// The bytes to send for what was typed, applying and clearing the latch on its first character.
    public mutating func apply(_ bytes: [UInt8]) -> [UInt8] {
        guard armed, let first = bytes.first else { return bytes }
        armed = false
        let text = String(decoding: [first], as: UTF8.self)
        guard first < 0x80, let character = text.first, let control = TerminalKey.control(character) else { return bytes }
        return [control] + bytes.dropFirst()
    }
}

/// The calls the phone makes to act on a session (FR-MC12), and what a failure means in words. Every one carries an
/// `idempotencyKey`, so a path change never sends it twice (FR-MC08), and none is ever queued for later.
public enum MobileAction {
    public enum Answer: String, Sendable { case approve, reject, reply }

    public enum Failure: Error, Equatable, Sendable {
        /// The connection was lost or there was none: nothing was sent, or it can't be told.
        case notSent
        /// `INVALID_STATE` for an answer: the agent moved on before it arrived; nothing was sent.
        case promptChanged
        /// The session ended or the pane closed.
        case sessionEnded
        case notAllowed
        case refused(String)
    }

    /// Raw bytes for `session.sendInput`: the key bar, the keyboard, a hardware keyboard.
    public static func input(session: String, bytes: [UInt8], key: String = UUID().uuidString) -> [String: LinkJSON] {
        ["id": .string(session), "base64": .string(Data(bytes).base64EncodedString()), "idempotencyKey": .string(key)]
    }

    /// The composer's text, sent as typed: one paste (bracketed only when the program asked), with no shell or Trellis
    /// interpretation. Return is a separate `input` of `\r` (`TerminalKey.enter`).
    public static func composer(session: String, text: String, key: String = UUID().uuidString) -> [String: LinkJSON] {
        ["id": .string(session), "text": .string(text), "mode": .string("paste"), "idempotencyKey": .string(key)]
    }

    /// `agent.respond` for the agent bar: only while the agent needs you (MC-14), and with `stateSince`, only for the
    /// prompt the phone showed, not a newer one (MC-5).
    public static func respond(session: String, _ answer: Answer, text: String? = nil, stateSince: String? = nil, key: String = UUID().uuidString) -> [String: LinkJSON] {
        var params: [String: LinkJSON] = ["sessionId": .string(session), "action": .string(answer.rawValue), "expectedState": .string("needsInput"), "idempotencyKey": .string(key)]
        if let stateSince { params["expectedStateSince"] = .string(stateSince) }
        if answer == .reply, let text { params["text"] = .string(text) }
        return params
    }

    public static func failure(_ error: LinkRPCError, answering: Bool) -> Failure {
        switch error {
        case .connectionLost, .malformed: return .notSent
        case .server(let code, let message):
            switch code {
            case "INVALID_STATE": return answering ? .promptChanged : .sessionEnded
            case "NOT_FOUND": return .sessionEnded
            case "PERMISSION_DENIED", "AUTH_REQUIRED": return .notAllowed
            default: return .refused(message)
            }
        }
    }

    public static func words(_ failure: Failure) -> String {
        switch failure {
        case .notSent: "Not sent: the connection to your Mac was lost. Nothing is sent later."
        case .promptChanged: "Not sent: the prompt changed before your answer arrived."
        case .sessionEnded: "Not sent: this session has ended."
        case .notAllowed: "Not sent: this device isn't allowed to do that."
        case .refused(let message): "Not sent: \(message)"
        }
    }
}
