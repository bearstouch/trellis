import Foundation
import Security

/// Where and how link keys are kept in the Keychain (FR-MC03). Items are never synchronizable, and always
/// "this device only", so they're left out of backups and iCloud Keychain and a restored device has to pair again.
public struct LinkKeychainPolicy: Equatable, Sendable {
    public enum Accessibility: Equatable, Sendable {
        /// Readable once the device has been unlocked after boot. The Mac signs push requests and the phone's
        /// notification extension decrypts pushes while the screen is locked (phase 2), so both need this.
        case afterFirstUnlockThisDeviceOnly
        case whenUnlockedThisDeviceOnly

        var attribute: CFString {
            switch self {
            case .afterFirstUnlockThisDeviceOnly: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            case .whenUnlockedThisDeviceOnly: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }
    }

    public var service: String
    public var accessibility: Accessibility
    /// The phone shares its items with its notification extension through a Keychain access group.
    public var accessGroup: String?
    /// The data protection Keychain. Always on iOS; on the Mac it needs a signed app with a Keychain entitlement, so an
    /// ad-hoc build keeps the item in the login Keychain (still this-device-only and never synchronized).
    public var dataProtectionKeychain: Bool

    public init(service: String, accessibility: Accessibility, accessGroup: String? = nil, dataProtectionKeychain: Bool) {
        self.service = service; self.accessibility = accessibility; self.accessGroup = accessGroup; self.dataProtectionKeychain = dataProtectionKeychain
    }

    /// The Mac's link keys.
    public static let mac = LinkKeychainPolicy(service: "Trellis Link", accessibility: .afterFirstUnlockThisDeviceOnly, dataProtectionKeychain: false)

    /// The phone's key and its paired Macs, shared with the notification extension (`group` is the full access group,
    /// team prefix included).
    public static func phone(accessGroup: String?) -> LinkKeychainPolicy {
        LinkKeychainPolicy(service: "Trellis Link", accessibility: .afterFirstUnlockThisDeviceOnly, accessGroup: accessGroup, dataProtectionKeychain: true)
    }

    /// The attributes every query and new item carries.
    public func attributes(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        if dataProtectionKeychain { query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any }
        return query
    }
}

public enum LinkKeychainError: Error, Equatable, Sendable {
    /// The Keychain answered with this status (locked, denied, missing entitlement…).
    case status(Int32)
    case duplicate
}

/// Generic-password storage, injected so tests never touch the real Keychain.
public protocol LinkKeychain: Sendable {
    /// The item's data, or nil when there's no such item. Any other failure throws: "can't read" is never "absent".
    func read(account: String) throws(LinkKeychainError) -> Data?
    func add(_ data: Data, account: String) throws(LinkKeychainError)
    func delete(account: String) throws(LinkKeychainError)
}

/// The system Keychain with one policy.
public struct SystemLinkKeychain: LinkKeychain {
    public let policy: LinkKeychainPolicy
    public init(policy: LinkKeychainPolicy) { self.policy = policy }

    public func read(account: String) throws(LinkKeychainError) -> Data? {
        var query = policy.attributes(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw .status(status == errSecSuccess ? errSecDecode : status) }
        return data
    }

    public func add(_ data: Data, account: String) throws(LinkKeychainError) {
        var item = policy.attributes(account: account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = policy.accessibility.attribute
        item[kSecAttrLabel as String] = "Trellis link key"
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { throw .duplicate }
        guard status == errSecSuccess else { throw .status(status) }
    }

    public func delete(account: String) throws(LinkKeychainError) {
        let status = SecItemDelete(policy.attributes(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .status(status) }
    }
}

public enum LinkIdentityError: Error, Equatable, Sendable {
    /// The Keychain couldn't be read or written; nothing was created.
    case keychain(LinkKeychainError)
    /// There's no key, but devices are paired with the old one: a new key would orphan them, so none is made.
    case missing
    /// The stored item isn't a key; it's left as it is.
    case corrupt
}

/// This side's long-term link key (FR-MC03). It's created once, on first use, and read back on every later launch.
/// Only the public key ever leaves this type: the private key goes from the Keychain into the handshake and nowhere else.
public struct LinkIdentityStore: Sendable {
    public static let account = "identity"
    private let keychain: any LinkKeychain

    public init(keychain: any LinkKeychain) { self.keychain = keychain }

    /// The key, created only when none exists and nothing depends on one. `hasPairedPeers` is whether this side already
    /// holds pairings (device grants on the Mac, saved Macs on the phone): a key missing then is a failure, never a
    /// reason to start over.
    public func loadOrCreate(hasPairedPeers: Bool) throws(LinkIdentityError) -> NoiseKeyPair {
        if let stored = try read() { return try Self.key(stored) }
        guard !hasPairedPeers else { throw .missing }
        let key = NoiseKeyPair()
        do {
            try keychain.add(key.privateKeyData, account: Self.account)
        } catch .duplicate {
            // Another launch created it first: use that one.
            guard let stored = try read() else { throw .missing }
            return try Self.key(stored)
        } catch {
            throw .keychain(error)
        }
        return key
    }

    /// Forgets the key (removing the last pairing on the phone; never automatic on the Mac).
    public func delete() throws(LinkIdentityError) {
        do { try keychain.delete(account: Self.account) } catch { throw .keychain(error) }
    }

    private func read() throws(LinkIdentityError) -> Data? {
        do { return try keychain.read(account: Self.account) } catch { throw .keychain(error) }
    }

    private static func key(_ data: Data) throws(LinkIdentityError) -> NoiseKeyPair {
        do { return try NoiseKeyPair(privateKey: data) } catch { throw .corrupt }
    }
}
