import Foundation
import XCTest

@testable import TrellisLink

/// MC-9 and MC-10 on the phone: saved Macs in the Keychain, their addresses replaced by the Mac's, and Remove.
final class SavedMacStoreTests: XCTestCase {
    private let keychain = MemoryLinkKeychain()
    private lazy var store = SavedMacStore(keychain: keychain)
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func mac(_ byte: UInt8) -> SavedMac {
        SavedMac(
            publicKey: Data(repeating: byte, count: 32), name: "Mac \(byte)", localAddresses: [LinkAddress("192.168.1.20:47821")!],
            tailscaleAddresses: [LinkAddress("mac.tail1234.ts.net:47821")!], pairedAt: date)
    }

    func testSavesReplacesAndRemoves() throws {
        XCTAssertEqual(try store.load(), [])
        try store.save(mac(1)); try store.save(mac(2))
        var updated = mac(1)
        updated.name = "Studio"
        try store.save(updated)
        XCTAssertEqual(try store.load().map(\.name), ["Studio", "Mac 2"])
        XCTAssertEqual(try store.remove(publicKey: mac(1).publicKey), 1)
        XCTAssertEqual(try store.remove(publicKey: mac(2).publicKey), 0)
        XCTAssertNil(try keychain.read(account: SavedMacStore.account), "the last Remove leaves nothing behind")
    }

    func testTheMacsAddressesReplaceTheSavedOnes() {
        var saved = mac(1)
        let welcome = LinkWelcome(
            instanceID: "a", macName: "Studio", localAddresses: [LinkAddress("192.168.7.7:47821")!], tailscaleAddresses: [LinkAddress("100.64.0.9:47821")!])
        saved.adopt(welcome, at: date, path: .tailscale)
        XCTAssertEqual(saved.localAddresses.map(\.description), ["192.168.7.7:47821"])
        XCTAssertEqual(saved.tailscaleAddresses.map(\.description), ["100.64.0.9:47821"])
        XCTAssertEqual(saved.lastPath, .tailscale)
        XCTAssertEqual(saved.candidates().map(\.path), [.local, .tailscale], "local addresses are tried first")
    }

    func testACorruptListIsReportedAndLeftAlone() throws {
        try keychain.add(Data("not json".utf8), account: SavedMacStore.account)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? SavedMacStoreError, .corrupt) }
        XCTAssertThrowsError(try store.save(mac(1)))
        XCTAssertEqual(try keychain.read(account: SavedMacStore.account), Data("not json".utf8))
    }
}
