import Foundation

/// How output reaches a phone's mirror (FR-MC17, MC-27). The Mac sends a session's output in batches at most every
/// `batchInterval`; the phone acknowledges what it drew with an `ackNotification` (`{sessionId, cursor}`, the batch's
/// `nextCursor`). When more than `unacknowledgedLimit` bytes of one session are sent but not acknowledged, the Mac stops
/// that session's output and sends one `session.output` with `gap: true`; the phone attaches again
/// (`session.attachMirror`), which starts the session's output afresh.
public enum LinkOutput {
    /// A link-level JSON-RPC notification from the phone, handled by the Mac's link and never by protocol 2.
    public static let ackNotification = "link.outputAck"
    public static let batchInterval: TimeInterval = 0.05
    public static let unacknowledgedLimit = 1_048_576
}

/// A protocol 2 `stream` cursor read by the link's own two ends (docs/api/events.md: opaque to other clients). The phone
/// reads the offset to join live output onto a repaint exactly (MC-12), and the Mac to count what the phone acknowledged.
/// The format is `OutputCursor.token`'s; a test on the Mac side pins that the two agree.
public struct LinkOutputCursor: Equatable, Sendable {
    public let sessionID: UUID
    public let offset: UInt64

    public init?(token: String) {
        guard token.hasPrefix("oc1_"), token.utf8.count <= 64 else { return nil }
        var text = String(token.dropFirst(4)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), data.count == 40 else { return nil }
        let bytes = [UInt8](data)
        sessionID = UUID(
            uuid: (
                bytes[16], bytes[17], bytes[18], bytes[19], bytes[20], bytes[21], bytes[22], bytes[23], bytes[24], bytes[25], bytes[26], bytes[27], bytes[28],
                bytes[29], bytes[30], bytes[31]
            ))
        offset = bytes[32...].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
