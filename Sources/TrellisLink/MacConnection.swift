import Foundation

/// What the phone's screens need from a Mac: protocol 2 calls, input that is never typed twice, and output
/// acknowledgements. `LinkSession` is the real one; `DemoMac` answers on the device, so the app can be tried (and
/// reviewed) without a Mac.
public protocol MacConnection: Sendable {
    func call(_ method: String, _ params: [String: LinkJSON]) async throws(LinkRPCError) -> LinkJSON
    func callIdempotent(_ method: String, _ params: [String: LinkJSON], window: TimeInterval) async throws(LinkRPCError) -> LinkJSON
    func notify(_ method: String, _ params: [String: LinkJSON]) async
}

extension MacConnection {
    public func call(_ method: String) async throws(LinkRPCError) -> LinkJSON { try await call(method, [:]) }
    public func callIdempotent(_ method: String, _ params: [String: LinkJSON]) async throws(LinkRPCError) -> LinkJSON {
        try await callIdempotent(method, params, window: 8)
    }
}

extension LinkSession: MacConnection {}
