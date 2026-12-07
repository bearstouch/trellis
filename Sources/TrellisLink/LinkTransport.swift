import Foundation
import Network

/// The path a connection took, shown by the app (**Local**, **Tailscale**; FR-MC08).
public enum LinkPath: String, Codable, Equatable, Hashable, Sendable {
    case local, tailscale
}

public enum LinkTransportError: Error, Equatable, Sendable {
    /// The stream ended or failed.
    case closed
    case timedOut
    /// Nothing answered at this address (no route, refused, DNS failure).
    case unreachable
}

/// One connected byte stream (a TCP connection).
///
/// `send` only queues: bytes go out in the order `send` was called, which the Noise channel relies on (each message's
/// nonce follows the previous one). A failed write surfaces as `receive` throwing.
public protocol LinkStream: AnyObject, Sendable {
    func send(_ data: Data)
    /// The next bytes to arrive; throws `LinkTransportError.closed` at the end of the stream.
    func receive() async throws -> Data
    func close()
}

/// Opens streams to addresses; injected so tests use in-memory pipes or loopback.
public protocol LinkDialer: Sendable {
    func dial(_ address: LinkAddress, timeout: TimeInterval) async throws -> any LinkStream
}

/// TCP through Network.framework, which follows iOS's VPN routes, so Tailscale addresses work while its VPN is on.
public struct NWLinkDialer: LinkDialer {
    public init() {}

    public func dial(_ address: LinkAddress, timeout: TimeInterval) async throws -> any LinkStream {
        guard let port = NWEndpoint.Port(rawValue: address.port) else { throw LinkTransportError.unreachable }
        let options = NWProtocolTCP.Options()
        options.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        options.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: NWParameters(tls: nil, tcp: options))
        let stream = NWLinkStream(connection)
        try await withTaskCancellationHandler {
            try await stream.open(timeout: timeout)
        } onCancel: {
            stream.close()
        }
        return stream
    }
}

final class NWLinkStream: LinkStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "Trellis link stream")
    private let lock = NSLock()
    private var failed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func open(timeout: TimeInterval) async throws {
        let once = LinkOnce()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                case .waiting, .failed:
                    // `.waiting` means no route now (Tailscale off, no Wi-Fi): fail fast so another path can win.
                    self?.close()
                    if once.claim() { continuation.resume(throwing: LinkTransportError.unreachable) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: LinkTransportError.closed) }
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard once.claim() else { return }
                self?.close()
                continuation.resume(throwing: LinkTransportError.timedOut)
            }
        }
    }

    func send(_ data: Data) {
        guard !data.isEmpty else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in if error != nil { self?.close() } })
    }

    func receive() async throws -> Data {
        guard !lock.withLock({ failed }) else { throw LinkTransportError.closed }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if complete || error != nil {
                    continuation.resume(throwing: LinkTransportError.closed)
                } else {
                    continuation.resume(throwing: LinkTransportError.closed)
                }
            }
        }
    }

    func close() {
        lock.withLock { failed = true }
        connection.cancel()
    }
}

/// Runs a closure's work at most once across threads.
final class LinkOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

/// An in-memory stream pair, for tests of either side.
public final class LinkMemoryStream: LinkStream, @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [Data] = []
    private var waiters: [CheckedContinuation<Data, any Error>] = []
    private var closed = false
    fileprivate weak var peer: LinkMemoryStream?

    public static func pair() -> (LinkMemoryStream, LinkMemoryStream) {
        let a = LinkMemoryStream(), b = LinkMemoryStream()
        a.peer = b; b.peer = a
        return (a, b)
    }

    public func send(_ data: Data) {
        guard !data.isEmpty, !lock.withLock({ closed }) else { return }
        peer?.deliver(data)
    }

    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<Data, any Error>? = lock.withLock {
                if !buffered.isEmpty { return .success(buffered.removeFirst()) }
                if closed { return .failure(LinkTransportError.closed) }
                waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    public func close() {
        end()
        peer?.end()
    }

    private func deliver(_ data: Data) {
        let waiter: CheckedContinuation<Data, any Error>? = lock.withLock {
            guard !closed else { return nil }
            if waiters.isEmpty { buffered.append(data); return nil }
            return waiters.removeFirst()
        }
        waiter?.resume(returning: data)
    }

    private func end() {
        let pending: [CheckedContinuation<Data, any Error>] = lock.withLock {
            closed = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in pending { waiter.resume(throwing: LinkTransportError.closed) }
    }
}
