import Foundation
import XCTest
import TrellisControl
import TrellisCore
import TrellisLink

@testable import TrellisLinkServer

/// Review-driven checks for the link's pairing reservation, the phone's path race and its session restart.
final class LinkServerReviewTests: XCTestCase {
    private var harness: LinkHarness!

    override func setUp() async throws {
        harness = LinkHarness()
        await harness.start()
    }

    override func tearDown() async throws { harness.server.stop() }

    func testAPairingHandshakeLeftUnfinishedGivesTheCodeBack() async throws {
        harness.server.apply(harness.plan())
        let code = try harness.code()
        // Anyone on the network can start a pairing handshake (the secret is checked in its last message), then leave.
        let stream = try await NWLinkDialer().dial(LinkAddress(host: "127.0.0.1", port: harness.port)!, timeout: 2)
        var initiator = try LinkInitiator(kind: .pair, staticKey: NoiseKeyPair(), macPublicKey: code.macPublicKey, secret: code.secret, payload: try harness.hello.encoded())
        stream.send(try initiator.start())
        _ = try await stream.receive()
        stream.close()
        let gone = await eventually { self.harness.server.connectionCount == 0 }
        XCTAssertTrue(gone)
        let mac = try await harness.pair(code)
        XCTAssertEqual(mac.publicKey, harness.macKey.publicKey, "the real phone still pairs with the same code")
    }

    func testASecondTailscaleAnswerAfterTheLocalPathFailedStillConnects() async throws {
        let macKey = NoiseKeyPair(), phoneKey = NoiseKeyPair()
        let connector = LinkConnector(dialer: MemoryMacDialer(macKey: macKey), dialTimeout: 1, handshakeTimeout: 2, localGrace: 30)
        let candidates = [
            LinkCandidate(LinkAddress("192.168.1.20:47821")!, path: .local), LinkCandidate(LinkAddress("100.64.0.1:47821")!, path: .tailscale),
            LinkCandidate(LinkAddress("mac.tail1234.ts.net:47821")!, path: .tailscale)
        ]
        let established = try await connector.connect(candidates) { () throws(LinkChannelError) in
            try LinkInitiator(kind: .connect, staticKey: phoneKey, macPublicKey: macKey.publicKey)
        }
        XCTAssertEqual(established.candidate.path, .tailscale)
        established.stream.close()
    }

    func testAPhoneToldItIsNotPairedTriesAgainWhenStartedAgain() async throws {
        harness.server.apply(harness.plan(local: true))
        let code = try harness.code()
        let mac = SavedMac(
            publicKey: harness.macKey.publicKey, name: "Mac", localAddresses: code.localAddresses, tailscaleAddresses: [], pairedAt: harness.clock.now)
        let session = harness.session(mac)
        await session.start()
        let refused = await session.waitForState { $0 == .notPaired }
        XCTAssertTrue(refused)
        // The refusal is unauthenticated: coming back to the foreground tries again, and now this phone is paired.
        _ = try await harness.pair(code)
        await session.start()
        let connected = await session.waitForState { $0 == .connected(.local) }
        XCTAssertTrue(connected)
        await session.stop()
    }
}

/// Every dial reaches an in-memory Mac that answers `.connect` handshakes; local addresses (192.168.*) don't answer.
private struct MemoryMacDialer: LinkDialer {
    let macKey: NoiseKeyPair

    func dial(_ address: LinkAddress, timeout: TimeInterval) async throws -> any LinkStream {
        if address.host.hasPrefix("192.168.") { throw LinkTransportError.unreachable }
        let (phone, mac) = LinkMemoryStream.pair()
        let key = macKey
        Task {
            var responder = LinkResponder(staticKey: key, pairingSecret: { nil }, isPaired: { _ in true })
            while let bytes = try? await mac.receive() {
                guard let step = try? responder.receive(bytes, now: Date()) else { mac.close(); return }
                switch step {
                case .needMore: continue
                case .send(let out): mac.send(out)
                case .established(_, _, _, let out):
                    mac.send(out)
                    // Stay open until the phone closes.
                    while (try? await mac.receive()) != nil {}
                    return
                }
            }
        }
        return phone
    }
}
