import Foundation

/// A paired Mac as the phone keeps it (FR-MC03, MC-9): its pinned key and the addresses it last sent. Kept in the Keychain
/// beside the phone's own key, this-device-only, so a restored phone has to pair again.
public struct SavedMac: Codable, Equatable, Identifiable, Sendable {
    /// The Mac's public key; also its identity on the phone.
    public let publicKey: Data
    public var name: String
    public var localAddresses: [LinkAddress]
    public var tailscaleAddresses: [LinkAddress]
    public var pairedAt: Date
    public var lastSeenAt: Date?
    public var lastPath: LinkPath?

    public init(
        publicKey: Data, name: String, localAddresses: [LinkAddress], tailscaleAddresses: [LinkAddress], pairedAt: Date, lastSeenAt: Date? = nil,
        lastPath: LinkPath? = nil
    ) {
        self.publicKey = publicKey; self.name = name; self.localAddresses = localAddresses; self.tailscaleAddresses = tailscaleAddresses
        self.pairedAt = pairedAt; self.lastSeenAt = lastSeenAt; self.lastPath = lastPath
    }

    public var id: String { LinkKeyHash.short(publicKey) }
    /// Paired with a Tailscale address, so Tailscale is worth suggesting when the Mac can't be reached (MC-15).
    public var hasTailscale: Bool { !tailscaleAddresses.isEmpty }

    /// Saved addresses as candidates, local first. `discovered` are the Mac's Bonjour results on this network (local).
    public func candidates(discovered: [LinkAddress] = []) -> [LinkCandidate] {
        (discovered + localAddresses).map { LinkCandidate($0, path: .local) } + tailscaleAddresses.map { LinkCandidate($0, path: .tailscale) }
    }

    /// Replaces the saved addresses with the ones the Mac just sent (MC-9). An empty list from the Mac means that path is
    /// off now; it is still replaced, so the phone stops dialing it.
    public mutating func adopt(_ welcome: LinkWelcome, at date: Date, path: LinkPath) {
        localAddresses = welcome.localAddresses; tailscaleAddresses = welcome.tailscaleAddresses
        if !welcome.macName.isEmpty { name = welcome.macName }
        lastSeenAt = date; lastPath = path
    }

    private enum CodingKeys: String, CodingKey { case publicKey, name, localAddresses = "lan", tailscaleAddresses = "ts", pairedAt, lastSeenAt, lastPath }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = Base64URL.decode(try c.decode(String.self, forKey: .publicKey)), key.count == PairingCode.keyLength else {
            throw DecodingError.dataCorruptedError(forKey: .publicKey, in: c, debugDescription: "not a key")
        }
        publicKey = key
        name = try c.decode(String.self, forKey: .name)
        localAddresses = try c.decode([String].self, forKey: .localAddresses).compactMap(LinkAddress.init)
        tailscaleAddresses = try c.decode([String].self, forKey: .tailscaleAddresses).compactMap(LinkAddress.init)
        pairedAt = try c.decode(Date.self, forKey: .pairedAt)
        lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        lastPath = try c.decodeIfPresent(LinkPath.self, forKey: .lastPath)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Base64URL.encode(publicKey), forKey: .publicKey); try c.encode(name, forKey: .name)
        try c.encode(localAddresses.map(\.description), forKey: .localAddresses); try c.encode(tailscaleAddresses.map(\.description), forKey: .tailscaleAddresses)
        try c.encode(pairedAt, forKey: .pairedAt); try c.encodeIfPresent(lastSeenAt, forKey: .lastSeenAt); try c.encodeIfPresent(lastPath, forKey: .lastPath)
    }
}

public enum SavedMacStoreError: Error, Equatable, Sendable {
    case keychain(LinkKeychainError)
    /// The stored list can't be read; it is left as it is.
    case corrupt
}

/// The phone's paired Macs, one Keychain item holding the list (MC-9, MC-10). The first release pairs one Mac; the list
/// has room for more (MC-26).
public struct SavedMacStore: Sendable {
    public static let account = "macs"
    private let keychain: any LinkKeychain

    public init(keychain: any LinkKeychain) { self.keychain = keychain }

    public func load() throws(SavedMacStoreError) -> [SavedMac] {
        let data: Data?
        do { data = try keychain.read(account: Self.account) } catch { throw .keychain(error) }
        guard let data else { return [] }
        guard let macs = try? Self.decoder.decode([SavedMac].self, from: data) else { throw .corrupt }
        return macs
    }

    /// Adds or replaces the Mac with the same key.
    public func save(_ mac: SavedMac) throws(SavedMacStoreError) {
        var macs = try load()
        if let index = macs.firstIndex(where: { $0.publicKey == mac.publicKey }) { macs[index] = mac } else { macs.append(mac) }
        try write(macs)
    }

    /// Forgets a Mac (**Remove**, MC-10). Returns how many remain, so the caller can delete the phone's own key with the last.
    @discardableResult
    public func remove(publicKey: Data) throws(SavedMacStoreError) -> Int {
        let macs = try load().filter { $0.publicKey != publicKey }
        try write(macs)
        return macs.count
    }

    /// The Keychain has no in-place update here: the old item is put back if adding the new one fails, so a failed save
    /// never loses the saved Macs.
    private func write(_ macs: [SavedMac]) throws(SavedMacStoreError) {
        guard let data = try? Self.encoder.encode(macs) else { throw .corrupt }
        let old: Data?
        do { old = try keychain.read(account: Self.account) } catch { throw .keychain(error) }
        do { try keychain.delete(account: Self.account) } catch { throw .keychain(error) }
        guard !macs.isEmpty else { return }
        do { try keychain.add(data, account: Self.account) } catch {
            if let old { try? keychain.add(old, account: Self.account) }
            throw .keychain(error)
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// An in-memory Keychain, for tests and previews.
public final class MemoryLinkKeychain: LinkKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    public init() {}
    public func read(account: String) throws(LinkKeychainError) -> Data? { lock.withLock { items[account] } }
    public func add(_ data: Data, account: String) throws(LinkKeychainError) {
        let added = lock.withLock { () -> Bool in
            guard items[account] == nil else { return false }
            items[account] = data
            return true
        }
        guard added else { throw .duplicate }
    }
    public func delete(account: String) throws(LinkKeychainError) { _ = lock.withLock { items.removeValue(forKey: account) } }
}
