import Foundation
import XCTest

@testable import TrellisLink

/// MC-8: the pairing code carries Tailscale addresses in `ts`, `lan` becomes optional, and a code holds at least one address.
final class PairingCodeTailscaleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = Data(repeating: 1, count: 32), secret = Data(repeating: 2, count: 32)

    private func code(lan: [String] = [], ts: [String] = []) -> PairingCode {
        PairingCode(
            macPublicKey: key, secret: secret, localAddresses: lan.compactMap(LinkAddress.init), tailscaleAddresses: ts.compactMap(LinkAddress.init),
            expiresAt: now.addingTimeInterval(300))
    }

    private func parseError(_ text: String) -> PairingCodeError? {
        do {
            _ = try PairingCode.parse(text, now: now)
            return nil
        } catch { return error }
    }

    func testATailscaleOnlyCodeRoundTrips() throws {
        let original = code(ts: ["mac.tail1234.ts.net:47821", "100.101.102.103:47821", "[fd7a:115c:a1e0::1]:47821"])
        let text = try original.uri()
        XCTAssertFalse(text.contains("lan="))
        XCTAssertEqual(try PairingCode.parse(text, now: now), original)
    }

    func testBothListsRoundTrip() throws {
        let original = code(lan: ["192.168.1.20:47821"], ts: ["mac.tail1234.ts.net:47821"])
        XCTAssertEqual(try PairingCode.parse(try original.uri(), now: now), original)
    }

    func testACodeWithNoAddressIsRefused() throws {
        XCTAssertThrowsError(try code().uri()) { XCTAssertEqual($0 as? PairingCodeError, .noAddress) }
        let text = try code(lan: ["192.168.1.20:47821"]).uri().replacingOccurrences(of: "&lan=192.168.1.20:47821", with: "")
        XCTAssertEqual(parseError(text), .noAddress)
    }

    func testAMalformedTsIsRefused() throws {
        let valid = try code(ts: ["100.101.102.103:47821"]).uri()
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "100.101.102.103:47821", with: "100.101.102.103")), .invalid("ts"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "100.101.102.103:47821", with: "192.168.1.20:47821")), .invalid("ts"), "a LAN address in ts")
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "100.101.102.103:47821", with: "[fe80::1]:47821")), .invalid("ts"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "100.101.102.103:47821", with: "1.2.3:47821")), .invalid("ts"), "numeric, not a name")
        XCTAssertEqual(parseError(valid + "&ts=x:1"), .duplicate("ts"))
    }

    func testTheAddressLimitCountsBothLists() {
        let many = (1...6).map { "192.168.1.\($0):47821" }
        XCTAssertThrowsError(try code(lan: many, ts: ["100.64.0.1:1", "100.64.0.2:1", "100.64.0.3:1"]).uri()) {
            XCTAssertEqual($0 as? PairingCodeError, .invalid("ts"))
        }
    }

    func testTailnetRanges() {
        XCTAssertTrue(LinkIPAddress("100.64.0.1")!.isTailnet); XCTAssertTrue(LinkIPAddress("100.127.255.255")!.isTailnet)
        XCTAssertFalse(LinkIPAddress("100.128.0.1")!.isTailnet); XCTAssertFalse(LinkIPAddress("100.63.255.255")!.isTailnet)
        XCTAssertTrue(LinkIPAddress("fd7a:115c:a1e0:ab12::1")!.isTailnet); XCTAssertFalse(LinkIPAddress("fd7a:115c:a1e1::1")!.isTailnet)
        XCTAssertNil(LinkIPAddress("fe80::1%en0"))
    }

    func testTheKeyHashIsShortAndIsntTheKey() {
        let hash = LinkKeyHash.short(key)
        XCTAssertEqual(hash.count, 11)
        XCTAssertFalse(Base64URL.encode(key).contains(hash))
        XCTAssertNotEqual(hash, LinkKeyHash.short(secret))
    }

    func testARefusalFrameIsNeverANoiseMessageAndThePhoneReadsIt() throws {
        var phone = try LinkInitiator(kind: .connect, staticKey: NoiseKeyPair(), macPublicKey: key)
        _ = try phone.start()
        XCTAssertThrowsError(try phone.receive(LinkRefusal.notPaired.frame, now: now)) { XCTAssertEqual($0 as? LinkChannelError, .refused(.notPaired)) }
    }
}
