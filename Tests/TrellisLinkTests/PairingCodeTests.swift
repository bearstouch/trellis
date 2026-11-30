import Foundation
import XCTest

@testable import TrellisLink

final class PairingCodeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = Data((0..<32).map { UInt8($0) })
    private let secret = Data((0..<32).map { UInt8(255 - $0) })

    private func code(relay: PairingCode.Relay? = nil, addresses: [String] = ["192.168.1.20:52100", "[fe80::1%en0]:52100"]) -> PairingCode {
        PairingCode(macPublicKey: key, secret: secret, localAddresses: addresses.compactMap(LinkAddress.init), relay: relay, expiresAt: now.addingTimeInterval(300))
    }

    func testRoundTripsWithoutRelay() throws {
        let original = code()
        let text = try original.uri()
        XCTAssertTrue(text.hasPrefix("trellis-pair:v1?k="))
        XCTAssertFalse(text.contains("relay="))
        XCTAssertEqual(try PairingCode.parse(text, now: now), original)
    }

    func testRoundTripsWithRelayAndEscapesQueryCharacters() throws {
        let relay = PairingCode.Relay(url: URL(string: "wss://relay.example.com/v1?region=eu&x=1")!, routingID: Data([1, 2, 3, 250]))
        let original = code(relay: relay)
        let text = try original.uri()
        XCTAssertFalse(text.contains("region=eu&x"), "a relay URL's & and = must be escaped")
        let parsed = try PairingCode.parse(text, now: now)
        XCTAssertEqual(parsed, original)
        XCTAssertEqual(parsed.localAddresses.map(\.description), ["192.168.1.20:52100", "[fe80::1%en0]:52100"])
    }

    func testExpiryUsesInjectedTimeAndIsExclusive() throws {
        let text = try code().uri()
        XCTAssertNoThrow(try PairingCode.parse(text, now: now.addingTimeInterval(299)))
        XCTAssertThrowsError(try PairingCode.parse(text, now: now.addingTimeInterval(300))) { XCTAssertEqual($0 as? PairingCodeError, .expired) }
    }

    func testRefusesOtherCodesAndVersions() {
        XCTAssertEqual(parseError("https://example.com"), .notTrellisCode)
        XCTAssertEqual(parseError("trellis-pair:"), .notTrellisCode)
        XCTAssertEqual(parseError("trellis-pair:v2?k=AA"), .unsupportedVersion("v2"))
        XCTAssertEqual(parseError("trellis-pair:v1"), .missing("k"))
    }

    func testRefusesMalformedFields() throws {
        let valid = try code().uri()
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "k=\(Base64URL.encode(key))", with: "k=\(Base64URL.encode(key.prefix(31)))")), .invalid("k"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "s=\(Base64URL.encode(secret))", with: "s=not*base64")), .invalid("s"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "192.168.1.20:52100", with: "192.168.1.20:0")), .invalid("lan"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "192.168.1.20:52100", with: "192.168.1.20")), .invalid("lan"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "&exp=", with: "&exp=-")), .invalid("exp"))
        XCTAssertEqual(parseError(valid.replacingOccurrences(of: "&exp=\(Int64(now.timeIntervalSince1970) + 300)", with: "&exp=\(Int64.max)")), .invalid("exp"))
        XCTAssertThrowsError(try PairingCode(macPublicKey: key, secret: secret, localAddresses: code().localAddresses, expiresAt: Date(timeIntervalSince1970: 1e19)).uri()) {
            XCTAssertEqual($0 as? PairingCodeError, .invalid("exp"))
        }
        XCTAssertEqual(parseError(valid + "&k=\(Base64URL.encode(key))"), .duplicate("k"))
        XCTAssertEqual(parseError(valid + "&rid=AQID"), .missing("relay"))
        XCTAssertEqual(parseError(String(repeating: "a", count: PairingCode.maximumLength + 1)), .tooLong)
    }

    func testRefusesRelayThatIsNotWSS() throws {
        let valid = try code().uri()
        XCTAssertEqual(parseError(valid + "&relay=ws://relay.example.com&rid=AQID"), .invalid("relay"))
        XCTAssertEqual(parseError(valid + "&relay=wss://user:pw@relay.example.com&rid=AQID"), .invalid("relay"))
        let insecure = code(relay: PairingCode.Relay(url: URL(string: "https://relay.example.com")!, routingID: Data([1])))
        XCTAssertThrowsError(try insecure.uri()) { XCTAssertEqual($0 as? PairingCodeError, .invalid("relay")) }
    }

    func testIgnoresUnknownParametersAndSurroundingWhitespace() throws {
        let original = code()
        let parsed = try PairingCode.parse("  \(try original.uri())&future=1\n", now: now)
        XCTAssertEqual(parsed, original)
    }

    func testEncodingRefusesCodesItCouldNotReadBack() {
        XCTAssertThrowsError(try code(addresses: []).uri()) { XCTAssertEqual($0 as? PairingCodeError, .missing("lan")) }
        let many = (1...9).map { "10.0.0.\($0):52100" }
        XCTAssertThrowsError(try code(addresses: many).uri()) { XCTAssertEqual($0 as? PairingCodeError, .invalid("lan")) }
    }

    func testLinkAddressParsing() {
        XCTAssertEqual(LinkAddress("mac.local:52100")?.host, "mac.local")
        XCTAssertEqual(LinkAddress("[::1]:1")?.description, "[::1]:1")
        XCTAssertNil(LinkAddress("::1:80"), "IPv6 needs brackets")
        XCTAssertNil(LinkAddress("[]:80"))
        XCTAssertNil(LinkAddress("host:65536"))
        XCTAssertNil(LinkAddress("host:+80"))
        XCTAssertNil(LinkAddress("ho st:80"))
        XCTAssertNil(LinkAddress("host/x:80"))
    }

    func testBase64URLIsCanonical() {
        let data = Data([0xFB, 0xFF, 0x00])
        XCTAssertEqual(Base64URL.encode(data), "-_8A")
        XCTAssertEqual(Base64URL.decode("-_8A"), data)
        XCTAssertNil(Base64URL.decode("+/8A"), "standard alphabet is refused")
        XCTAssertNil(Base64URL.decode("-_8A=="), "padding is refused")
        XCTAssertNil(Base64URL.decode("AB"), "non-canonical trailing bits are refused")
        XCTAssertNil(Base64URL.decode(""))
    }

    private func parseError(_ text: String) -> PairingCodeError? {
        do { _ = try PairingCode.parse(text, now: now); return nil } catch { return error }
    }
}
