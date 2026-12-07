import Foundation
import TrellisLink

/// Bounds the output a device connection receives (FR-MC17, MC-27). `session.output` events are held per subscription and
/// session and sent in batches at most every `interval`, consecutive chunks merged into one event. Other events never wait
/// here, so a busy session can't delay them.
///
/// A session stops when more than `limit` bytes are sent but not acknowledged (`acknowledge`), or when its batch would push
/// the connection's write queue past `queueLimit`: what is held is dropped, one `gap: true` event is sent, and nothing more
/// of that session goes out until the phone attaches again (`resume`). Memory per connection stays bounded by `limit` per
/// subscription. Not thread-safe: `LinkConnection` holds it under its lock.
struct OutputPacer {
    struct Batch {
        var envelope: [String: LinkJSON]
        var data: Data
        var cursor: String
        var nextCursor: String
        var gap: Bool
    }

    let interval: TimeInterval
    let limit: Int
    private(set) var pending: [String: Batch] = [:]
    private var order: [String] = []
    /// Per key: the offset sent up to, and the offset the phone acknowledged.
    private var sent: [String: UInt64] = [:]
    private var acked: [String: UInt64] = [:]
    private(set) var paused: Set<String> = []
    private(set) var lastFlush: Date?

    init(interval: TimeInterval = LinkOutput.batchInterval, limit: Int = LinkOutput.unacknowledgedLimit) { self.interval = interval; self.limit = limit }

    /// `params` of a hub `session.output` notification, decoded. Returns false when it isn't one (send it as it is).
    mutating func add(_ params: [String: LinkJSON]) -> Bool {
        guard let session = params["resource"]?["id"]?.string, let data = params["data"], let base64 = data["base64"]?.string, let bytes = Data(base64Encoded: base64),
            let cursor = data["cursor"]?.string, let nextCursor = data["nextCursor"]?.string
        else { return false }
        let key = Self.key(session: session, subscription: params["subscriptionId"]?.string)
        guard !paused.contains(key) else { return true }
        let gap = data["gap"] == .bool(true)
        if var batch = pending[key] {
            // A chunk that doesn't follow the last one means output was skipped on the way: the phone attaches again.
            batch.gap = batch.gap || gap || cursor != batch.nextCursor
            batch.data.append(bytes); batch.nextCursor = nextCursor
            pending[key] = batch
        } else {
            pending[key] = Batch(envelope: params, data: bytes, cursor: cursor, nextCursor: nextCursor, gap: gap)
            order.append(key)
        }
        // Held output alone past the limit can't be sent anyway: stop now rather than hold more.
        if pending[key]!.data.count > limit { pause(key) }
        return true
    }

    /// When the held output should go out: at once if the last batch left at least `interval` ago.
    func due(now: Date) -> Date? {
        guard !pending.isEmpty else { return nil }
        guard let lastFlush else { return now }
        return max(now, lastFlush.addingTimeInterval(interval))
    }

    /// The events to send now, in the order their sessions first printed. `queued` is the connection's write queue in bytes.
    mutating func flush(now: Date, queued: Int, queueLimit: Int) -> [LinkJSON] {
        guard !pending.isEmpty else { return [] }
        lastFlush = now
        var out: [LinkJSON] = []
        var queued = queued
        let keys = order
        order = []
        for key in keys {
            guard let batch = pending.removeValue(forKey: key) else { continue }
            if paused.contains(key) {
                // Paused while held: its gap goes out once, now.
                out.append(Self.event(batch, data: Data(), gap: true))
                continue
            }
            let start = LinkOutputCursor(token: batch.cursor)?.offset ?? 0
            let end = LinkOutputCursor(token: batch.nextCursor)?.offset ?? start
            let acknowledged = acked[key] ?? start
            let unacknowledged = Int(clamping: (sent[key] ?? start) &- acknowledged) + batch.data.count
            // Base64 and the envelope: about 4/3 of the bytes plus a little.
            let size = batch.data.count * 4 / 3 + 512
            guard unacknowledged <= limit, queued + size <= queueLimit else {
                paused.insert(key)
                out.append(Self.event(batch, data: Data(), gap: true))
                continue
            }
            if acked[key] == nil { acked[key] = start }
            sent[key] = end
            queued += size
            out.append(Self.event(batch, data: batch.data, gap: batch.gap))
        }
        return out
    }

    /// The phone drew a session's output up to `cursor`.
    mutating func acknowledge(session: String, cursor: String) {
        guard let offset = LinkOutputCursor(token: cursor)?.offset else { return }
        for key in sent.keys where key.hasSuffix("|" + session.lowercased()) {
            // Never past what was sent, never backwards.
            acked[key] = min(sent[key] ?? offset, max(acked[key] ?? 0, offset))
        }
    }

    /// The phone attaches to the session again: its output starts afresh from the new repaint's cursor.
    mutating func resume(session: String) {
        let suffix = "|" + session.lowercased()
        for key in paused where key.hasSuffix(suffix) {
            // Its gap, if not sent yet, is moot: the phone is attaching already.
            paused.remove(key); pending[key] = nil; order.removeAll { $0 == key }
        }
        for key in Array(sent.keys) where key.hasSuffix(suffix) { sent[key] = nil; acked[key] = nil }
    }

    private mutating func pause(_ key: String) {
        paused.insert(key)
        pending[key]?.data = Data(); pending[key]?.gap = true
    }

    static func key(session: String, subscription: String?) -> String { (subscription ?? "") + "|" + session.lowercased() }

    private static func event(_ batch: Batch, data: Data, gap: Bool) -> LinkJSON {
        var params = batch.envelope
        params["data"] = .object([
            "base64": .string(data.base64EncodedString()), "cursor": .string(batch.cursor), "nextCursor": .string(batch.nextCursor), "gap": .bool(gap)
        ])
        return .object(["jsonrpc": .string("2.0"), "method": .string("events.event"), "params": .object(params)])
    }
}
