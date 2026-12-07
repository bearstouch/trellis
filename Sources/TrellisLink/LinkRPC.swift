import Foundation

/// A JSON value, for the protocol 2 messages the phone sends and reads inside the link (the Mac's `JSONValue` lives in
/// TrellisControl, which the phone doesn't build).
public enum LinkJSON: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([LinkJSON])
    case object([String: LinkJSON])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([LinkJSON].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: LinkJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(key: String) -> LinkJSON? { if case .object(let object) = self { object[key] } else { nil } }
    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var array: [LinkJSON]? { if case .array(let v) = self { v } else { nil } }
}

public enum LinkRPCError: Error, Equatable, Sendable {
    /// The connection ended before the answer arrived: the call may or may not have run.
    case connectionLost
    /// The Mac answered with an error; `code` is the protocol 2 application code (`AUTH_REQUIRED`, …) when there is one.
    case server(code: String?, message: String)
    case malformed
}

/// Protocol 2 JSON-RPC over an established link channel (FR-MC04): one JSON object per link message, each way. Requests
/// are matched to answers by id; notifications (`events.event`, `events.gap`) go to `notifications`.
public actor LinkRPCConnection {
    public nonisolated let candidate: LinkCandidate
    public nonisolated let welcome: LinkWelcome?
    private let stream: any LinkStream
    private var channel: LinkChannel
    private let now: @Sendable () -> Date
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Result<LinkJSON, LinkRPCError>, Never>] = [:]
    private var notify: @Sendable (String, LinkJSON) -> Void = { _, _ in }
    private var ended: @Sendable () -> Void = {}
    private var closed = false
    private var reader: Task<Void, Never>?

    public init(_ established: LinkEstablished, now: @escaping @Sendable () -> Date = { Date() }) {
        candidate = established.candidate; stream = established.stream; channel = established.channel; self.now = now
        welcome = try? LinkWelcome.decode(established.payload)
    }

    public var isClosed: Bool { closed }

    /// Starts reading. `notification` gets each method and its params; `closed` runs once when the connection ends.
    public func start(notification: @escaping @Sendable (String, LinkJSON) -> Void, closed: @escaping @Sendable () -> Void) {
        notify = notification; ended = closed
        reader = Task { await self.readLoop() }
    }

    public func call(_ method: String, _ params: [String: LinkJSON] = [:]) async throws(LinkRPCError) -> LinkJSON {
        guard !closed else { throw .connectionLost }
        let id = nextID
        nextID += 1
        let request: LinkJSON = .object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params)])
        guard let body = try? Self.encoder.encode(request) else { throw .malformed }
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<LinkJSON, LinkRPCError>, Never>) in
            pending[id] = continuation
            // Encrypt and queue in one step on the actor, so messages leave in nonce order.
            do { stream.send(try channel.send(body, now: now())) } catch { fail() }
        }
        return try result.get()
    }

    /// A JSON-RPC notification (no id, no answer), such as `LinkOutput.ackNotification`. Dropped once closed.
    public func notify(_ method: String, _ params: [String: LinkJSON] = [:]) {
        guard !closed else { return }
        let message: LinkJSON = .object(["jsonrpc": .string("2.0"), "method": .string(method), "params": .object(params)])
        guard let body = try? Self.encoder.encode(message) else { return }
        do { stream.send(try channel.send(body, now: now())) } catch { fail() }
    }

    public func close() { fail() }

    private func readLoop() async {
        while !closed {
            let bytes: Data
            do { bytes = try await stream.receive() } catch { break }
            let messages: [Data]
            do { messages = try channel.receive(bytes) } catch { break }
            for message in messages { handle(message) }
        }
        fail()
    }

    private func handle(_ message: Data) {
        guard let value = try? JSONDecoder().decode(LinkJSON.self, from: message) else { return }
        if case .number(let raw)? = value["id"], let id = Int(exactly: raw), let continuation = pending.removeValue(forKey: id) {
            if let result = value["result"] {
                continuation.resume(returning: .success(result))
            } else {
                let data = value["error"]?["data"]
                continuation.resume(returning: .failure(.server(code: data?["code"]?.string, message: value["error"]?["message"]?.string ?? "")))
            }
        } else if let method = value["method"]?.string {
            notify(method, value["params"] ?? .null)
        }
    }

    private func fail() {
        guard !closed else { return }
        closed = true
        stream.close()
        reader?.cancel()
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(returning: .failure(.connectionLost)) }
        ended()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
