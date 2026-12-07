import Foundation
import TrellisLink
import dnssd

/// Advertises the link on the local network (FR-MC06); injected so tests never touch mDNS.
public protocol LinkAdvertising: AnyObject, Sendable {
    /// Starts or updates the advertisement. Only `LinkKeyHash.short` of the Mac's key is published, never the key.
    func advertise(port: UInt16, keyHash: String)
    func stopAdvertising()
}

/// `_trellis-link._tcp` through the system's DNS-SD, under the Mac's computer name, with a `kh` TXT entry. Tailscale's
/// interfaces carry no multicast, so the advertisement never reaches the tailnet; it exists only while **Allow on this
/// network** is on and listening.
public final class BonjourLinkAdvertiser: LinkAdvertising, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "Trellis link Bonjour")
    private var service: DNSServiceRef?
    private var current: (port: UInt16, keyHash: String)?

    public init() {}

    public func advertise(port: UInt16, keyHash: String) {
        lock.withLock {
            if let current, current.port == port, current.keyHash == keyHash, service != nil { return }
            stopLocked()
            let entry = Array("\(LinkProtocol.bonjourKeyHashKey)=\(keyHash)".utf8)
            let txt = [UInt8(entry.count)] + entry
            var ref: DNSServiceRef?
            let type = LinkProtocol.bonjourService
            let status = txt.withUnsafeBytes { bytes in
                DNSServiceRegister(&ref, 0, 0, nil, type, nil, nil, port.bigEndian, UInt16(bytes.count), bytes.baseAddress, nil, nil)
            }
            guard status == kDNSServiceErr_NoError, let ref else { return }
            guard DNSServiceSetDispatchQueue(ref, queue) == kDNSServiceErr_NoError else {
                DNSServiceRefDeallocate(ref)
                return
            }
            service = ref; current = (port, keyHash)
        }
    }

    public func stopAdvertising() { lock.withLock { stopLocked() } }

    /// A reference served on a dispatch queue is deallocated on that queue (DNS-SD's rule); no callback takes `lock`.
    private func stopLocked() {
        if let service { queue.sync { DNSServiceRefDeallocate(service) } }
        service = nil; current = nil
    }

    deinit { stopLocked() }
}
