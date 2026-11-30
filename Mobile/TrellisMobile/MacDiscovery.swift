import Foundation
import Network
import TrellisLink
import dnssd

/// Finds paired Macs advertising `_trellis-link._tcp` on this network (FR-MC06, MC-7) and resolves each match to an address
/// a session can dial. A result is matched by the TXT record's short key hash; the handshake still proves the key itself.
/// All state lives on `queue`; the app hears about it through `events`, in order.
final class MacDiscovery: @unchecked Sendable {
    enum Event: Sendable {
        case browsing
        /// iOS refused local network access (MC-7): say how to turn it on instead of failing silently.
        case denied
        /// A saved Mac (by key hash) resolved to a new address: worth trying the local path now.
        case found(String)
    }

    /// Resolving opens a TCP connection to the service, so it's bounded in count and time.
    static let maximumResults = 8
    static let resolveTimeout: TimeInterval = 4

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "Trellis Mobile discovery")
    private var browser: NWBrowser?
    private var wanted: Set<String> = []
    private var found: [NWEndpoint: (keyHash: String, address: LinkAddress?)] = [:]
    private var resolving: [NWEndpoint: NWConnection] = [:]

    init() { (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16)) }

    /// Browses for the Macs with these key hashes (`SavedMac.id`); calling again only updates the set.
    func start(keyHashes: Set<String>) {
        queue.async { [self] in
            wanted = keyHashes
            found = found.filter { keyHashes.contains($0.value.keyHash) }
            guard browser == nil else { return }
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let next = NWBrowser(for: .bonjourWithTXTRecord(type: LinkProtocol.bonjourService, domain: nil), using: parameters)
            next.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
            next.browseResultsChangedHandler = { [weak self] results, _ in self?.resultsChanged(results) }
            browser = next
            next.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            browser?.cancel(); browser = nil
            for connection in resolving.values { connection.cancel() }
            resolving = [:]; found = [:]
        }
    }

    /// The resolved local addresses of the Mac with this key hash, for `LinkSession`'s `discovered`.
    func addresses(for keyHash: String) async -> [LinkAddress] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: found.values.filter { $0.keyHash == keyHash }.compactMap(\.address)) }
        }
    }

    private func stateChanged(_ state: NWBrowser.State) {
        switch state {
        case .ready: continuation.yield(.browsing)
        case .waiting(let error):
            if Self.isPolicyDenied(error) { continuation.yield(.denied) }
        case .failed(let error):
            if Self.isPolicyDenied(error) { continuation.yield(.denied) }
            // Started again on the next foreground or saved-Mac change.
            browser?.cancel(); browser = nil
        default: break
        }
    }

    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    private func resultsChanged(_ results: Set<NWBrowser.Result>) {
        var matched: [NWEndpoint: String] = [:]
        for result in results {
            guard matched.count < Self.maximumResults, case .bonjour(let record) = result.metadata, let keyHash = record[LinkProtocol.bonjourKeyHashKey],
                wanted.contains(keyHash)
            else { continue }
            matched[result.endpoint] = keyHash
        }
        for endpoint in found.keys where matched[endpoint] == nil {
            found[endpoint] = nil
            resolving.removeValue(forKey: endpoint)?.cancel()
        }
        for (endpoint, keyHash) in matched where found[endpoint] == nil {
            found[endpoint] = (keyHash, nil)
            resolve(endpoint, keyHash: keyHash)
        }
    }

    /// Bonjour results name a service, not an address: connect once and read where the connection went.
    private func resolve(_ endpoint: NWEndpoint, keyHash: String) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        resolving[endpoint] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint, let address = Self.address(host, port), found[endpoint] != nil {
                    found[endpoint]?.address = address
                    continuation.yield(.found(keyHash))
                }
                finish(endpoint, connection)
            case .waiting, .failed: finish(endpoint, connection)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.resolveTimeout) { [weak self, weak connection] in
            guard let self, let connection else { return }
            finish(endpoint, connection)
        }
    }

    private func finish(_ endpoint: NWEndpoint, _ connection: NWConnection) {
        connection.cancel()
        if resolving[endpoint] === connection { resolving[endpoint] = nil }
    }

    private static func address(_ host: NWEndpoint.Host, _ port: NWEndpoint.Port) -> LinkAddress? {
        switch host {
        case .ipv4(let ip): LinkAddress(host: "\(ip)", port: port.rawValue)
        case .ipv6(let ip): LinkAddress(host: "\(ip)", port: port.rawValue)
        case .name(let name, _): LinkAddress(host: name, port: port.rawValue)
        @unknown default: nil
        }
    }
}
