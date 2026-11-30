import Foundation
import Security
import XCTest

@testable import TrellisLink

/// MC-3: link keys live only in the Keychain, this device only, and a failed read never mints a replacement identity.
final class LinkIdentityTests: XCTestCase {
    final class FakeKeychain: LinkKeychain, @unchecked Sendable {
        private let lock = NSLock()
        var items: [String: Data] = [:]
        var readFailure: LinkKeychainError?
        var addFailure: LinkKeychainError?
        var adds = 0

        func read(account: String) throws(LinkKeychainError) -> Data? {
            lock.lock(); defer { lock.unlock() }
            if let readFailure { throw readFailure }
            return items[account]
        }
        func add(_ data: Data, account: String) throws(LinkKeychainError) {
            lock.lock(); defer { lock.unlock() }
            if let addFailure { throw addFailure }
            guard items[account] == nil else { throw .duplicate }
            items[account] = data; adds += 1
        }
        func delete(account: String) throws(LinkKeychainError) { _ = lock.withLock { items.removeValue(forKey: account) } }
    }

    func testFirstUseCreatesAKeyAndALaterLaunchReusesIt() throws {
        let keychain = FakeKeychain()
        let first = try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: false)
        let second = try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: true)
        XCTAssertEqual(first.publicKey, second.publicKey)
        XCTAssertEqual(keychain.adds, 1)
        XCTAssertEqual(keychain.items[LinkIdentityStore.account], first.privateKeyData, "the Keychain item is the only copy of the private key")
    }

    func testAFailedReadReportsTheErrorAndCreatesNothing() {
        let keychain = FakeKeychain()
        keychain.readFailure = .status(errSecInteractionNotAllowed)
        for paired in [false, true] {
            XCTAssertThrowsError(try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: paired)) {
                XCTAssertEqual($0 as? LinkIdentityError, .keychain(.status(errSecInteractionNotAllowed)))
            }
        }
        XCTAssertEqual(keychain.adds, 0)
    }

    func testAMissingKeyWithPairedDevicesIsAnErrorNotANewIdentity() {
        let keychain = FakeKeychain()
        XCTAssertThrowsError(try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: true)) { XCTAssertEqual($0 as? LinkIdentityError, .missing) }
        XCTAssertEqual(keychain.adds, 0)
    }

    func testACorruptItemIsReportedAndLeftAlone() {
        let keychain = FakeKeychain()
        keychain.items[LinkIdentityStore.account] = Data("not a key".utf8)
        XCTAssertThrowsError(try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: false)) { XCTAssertEqual($0 as? LinkIdentityError, .corrupt) }
        XCTAssertEqual(keychain.items[LinkIdentityStore.account], Data("not a key".utf8))
    }

    func testAFailedWriteReportsTheError() {
        let keychain = FakeKeychain()
        keychain.addFailure = .status(errSecNotAvailable)
        XCTAssertThrowsError(try LinkIdentityStore(keychain: keychain).loadOrCreate(hasPairedPeers: false)) {
            XCTAssertEqual($0 as? LinkIdentityError, .keychain(.status(errSecNotAvailable)))
        }
    }

    func testTheMacsItemsAreThisDeviceOnlyAndNeverSynchronized() {
        let policy = LinkKeychainPolicy.mac
        XCTAssertEqual(policy.accessibility, .afterFirstUnlockThisDeviceOnly)
        XCTAssertEqual(policy.accessibility.attribute, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        let query = policy.attributes(account: "identity")
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertNil(query[kSecAttrAccessGroup as String])
    }

    func testThePhonesItemsAreAfterFirstUnlockThisDeviceOnlyInTheSharedGroup() {
        let policy = LinkKeychainPolicy.phone(accessGroup: "TEAMID.com.bearstouch.trellis.mobile.shared")
        XCTAssertEqual(policy.accessibility.attribute, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        let query = policy.attributes(account: "identity")
        XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, "TEAMID.com.bearstouch.trellis.mobile.shared")
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(query[kSecUseDataProtectionKeychain as String] as? Bool, true)
    }
}
