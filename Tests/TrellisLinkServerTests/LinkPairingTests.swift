import Foundation
import XCTest
import TrellisControl
import TrellisCore
import TrellisLink

@testable import TrellisLinkServer

/// MC-8 and MC-9 end to end: the Mac's `LinkServer` over loopback TCP and the phone's `PhonePairing`. A grant exists only
/// after **Allow**; every other ending leaves `grants.json` as it was.
final class LinkPairingTests: XCTestCase {
    private var harness: LinkHarness!

    override func setUp() async throws {
        harness = LinkHarness()
        await harness.start()
    }

    override func tearDown() async throws { harness.server.stop() }

    private func devices() async -> [AutomationGrant] { await harness.store.grants.filter { $0.isDevice && $0.revokedAt == nil } }

    func testNoCodeUntilAPathIsOn() throws {
        harness.server.apply(LinkPlan(settings: MobileLinkSettings(), interfaces: [], tailscale: nil))
        XCTAssertEqual(harness.server.startPairing().failure, .noPathAllowed)
        // Only Tailscale on, and Tailscale stopped: no code, and the reason names Tailscale.
        let stopped = LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: [], tailscale: TailscaleStatus(backend: .stopped))
        harness.server.apply(stopped)
        XCTAssertEqual(harness.server.startPairing().failure, .tailscaleNotRunning(.stopped))
    }

    func testTheCodeHoldsTheAddressesOfEachPathThatIsOnAndExpiresInFiveMinutes() throws {
        harness.server.apply(harness.plan(local: true))
        let local = try harness.code()
        XCTAssertEqual(local.localAddresses.map(\.description), ["127.0.0.1:\(harness.port)"])
        XCTAssertTrue(local.tailscaleAddresses.isEmpty, "a path that is off adds nothing")
        XCTAssertEqual(local.expiresAt.timeIntervalSince(harness.clock.now), 300, accuracy: 1)
        XCTAssertEqual(local.macPublicKey, harness.macKey.publicKey)

        harness.server.apply(harness.plan(local: false, tailscale: true, tailscaleName: "mac.tail1234.ts.net"))
        let tailscale = try harness.code()
        XCTAssertTrue(tailscale.localAddresses.isEmpty)
        XCTAssertEqual(tailscale.tailscaleAddresses.map(\.description), ["mac.tail1234.ts.net:\(harness.port)", "[::1]:\(harness.port)"])
        // The test's stand-in Tailscale address (::1) isn't in Tailscale's ranges, so the QR text refuses it; a real one round trips.
        XCTAssertThrowsError(try tailscale.uri()) { XCTAssertEqual($0 as? PairingCodeError, .invalid("ts")) }
        var real = tailscale
        real.tailscaleAddresses = [LinkAddress("mac.tail1234.ts.net:\(harness.port)")!, LinkAddress("100.101.102.103:\(harness.port)")!]
        XCTAssertEqual(try PairingCode.parse(try real.uri(), now: harness.clock.now), real)
    }

    func testAllowCreatesExactlyTheChosenGrantAndThePhoneSavesTheMac() async throws {
        harness.server.apply(harness.plan(local: true))
        harness.answer = .allow(permissions: [.viewOutput, .answerAgents], spaces: .spaces([StubDomain().space]), notifications: false)
        let mac = try await harness.pair(try harness.code())
        XCTAssertEqual(mac.publicKey, harness.macKey.publicKey)
        XCTAssertEqual(mac.name, "Test Mac")
        XCTAssertEqual(mac.localAddresses.map(\.description), ["127.0.0.1:\(harness.port)"])
        XCTAssertEqual(mac.lastPath, .local)
        let request = try XCTUnwrap(harness.requests.last)
        XCTAssertEqual(request.deviceName, "Test iPhone")
        XCTAssertEqual(request.platform, "iPhone")
        let grants = await devices()
        XCTAssertEqual(grants.count, 1)
        XCTAssertEqual(grants.first?.device?.publicKey, harness.phoneKey.publicKey)
        XCTAssertEqual(grants.first?.capabilitiesV2, [.workspaceRead, .sessionOutputRead, .agentRespond])
        XCTAssertEqual(grants.first?.device?.notifications, false)
        XCTAssertEqual(grants.first?.spaceScope, .spaces([StubDomain().space]))
        let ended = await eventually { self.harness.ended.all.count == 1 }
        XCTAssertTrue(ended)
        if case .approved(let id)? = harness.ended.last?.1 { XCTAssertEqual(id, grants.first?.id) } else { XCTFail("not approved") }
    }

    func testDeclineLeavesNoGrantAndThePhoneSaysDeclined() async throws {
        harness.server.apply(harness.plan())
        harness.answer = .decline
        do {
            _ = try await harness.pair(try harness.code())
            XCTFail("paired")
        } catch { XCTAssertEqual(error as? PhonePairingError, .declined) }
        let none = await devices()
        XCTAssertTrue(none.isEmpty)
    }

    func testClosingSettingsDeclinesTheWaitingRequest() async throws {
        harness.server.apply(harness.plan())
        harness.answer = nil
        let code = try harness.code()
        let harness = harness!
        let pairing = Task { try await harness.pair(code) }
        let asked = await eventually { self.harness.requests.all.count == 1 }
        XCTAssertTrue(asked)
        harness.server.cancelPairing()
        do {
            _ = try await pairing.value
            XCTFail("paired")
        } catch { XCTAssertEqual(error as? PhonePairingError, .declined) }
        let none = await devices()
        XCTAssertTrue(none.isEmpty)
    }

    func testCancelOnThePhoneWhileWaitingEndsTheRequestWithNothingSaved() async throws {
        harness.server.apply(harness.plan())
        harness.answer = nil
        let code = try harness.code()
        let harness = harness!
        let pairing = Task { try await harness.pair(code) }
        let asked = await eventually { self.harness.requests.all.count == 1 }
        XCTAssertTrue(asked)
        pairing.cancel()
        let abandoned = await eventually { self.harness.ended.last?.1 == .abandoned }
        XCTAssertTrue(abandoned, "the Mac's sheet closes when the phone leaves")
        // A late Allow grants nothing.
        if let request = harness.requests.last { harness.server.decide(request.id, .allow(permissions: .defaults, spaces: .all, notifications: true)) }
        let none = await devices()
        XCTAssertTrue(none.isEmpty)
    }

    func testAnExpiredCodeFailsWithoutASheet() async throws {
        harness.server.apply(harness.plan())
        let code = try harness.code()
        harness.clock.advance(301)
        do {
            _ = try await harness.pair(code)
            XCTFail("paired")
        } catch { XCTAssertEqual(error, .expired) }
        XCTAssertTrue(harness.requests.all.isEmpty)
        let none = await devices()
        XCTAssertTrue(none.isEmpty)
    }

    func testACodeWorksOnce() async throws {
        harness.server.apply(harness.plan())
        let code = try harness.code()
        _ = try await harness.pair(code)
        do {
            _ = try await harness.pair(code, key: NoiseKeyPair())
            XCTFail("paired twice")
        } catch { XCTAssertEqual(error, .alreadyUsed) }
        XCTAssertEqual(harness.requests.all.count, 1)
        let grants = await devices()
        XCTAssertEqual(grants.count, 1)
    }

    func testAWrongSecretFailsWithoutASheetAndRepeatedAttemptsAreLimited() async throws {
        harness.server.apply(harness.plan())
        var code = try harness.code()
        code.secret = Data(repeating: 9, count: 32)
        for _ in 0..<5 {
            do {
                _ = try await harness.pair(code, key: NoiseKeyPair())
                XCTFail("paired with a wrong secret")
            } catch { XCTAssertEqual(error, .connectionLost, "the Mac closes after the failed handshake") }
        }
        // Past five failures a minute, even the right code is turned away for now.
        let right = try harness.code()
        do {
            _ = try await harness.pair(right)
            XCTFail("not limited")
        } catch { XCTAssertEqual(error, .busy) }
        XCTAssertTrue(harness.requests.all.isEmpty)
        harness.clock.advance(61)
        _ = try await harness.pair(right)
        XCTAssertEqual(harness.requests.all.count, 1)
    }

    func testAHostileDeviceNameIsShownSafelyAndTruncated() async throws {
        harness.server.apply(harness.plan())
        let code = try harness.code()
        let hello = PairingHello(deviceName: "Evil\u{202E}enohP\u{0007}\n" + String(repeating: "x", count: 500), platform: .iPad, appVersion: "1")
        _ = try await PhonePairing(connector: harness.connector, decisionTimeout: 10, now: { [clock = harness.clock] in clock.now }).pair(
            code, phoneKey: harness.phoneKey, hello: hello
        ) { _ in }
        let name = try XCTUnwrap(harness.requests.last?.deviceName)
        XCTAssertFalse(name.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        XCTAssertLessThanOrEqual(name.count, DeviceName.maximumCharacters)
        XCTAssertTrue(name.hasPrefix("EvilenohP"))
    }

    func testAPhoneThatCantReachAnyAddressSavesNothing() async throws {
        // A code for a Mac that isn't listening (no server on this port).
        let code = PairingCode(
            macPublicKey: harness.macKey.publicKey, secret: Data(repeating: 1, count: 32), localAddresses: [LinkAddress(host: "127.0.0.1", port: freePort())!],
            expiresAt: harness.clock.now.addingTimeInterval(300))
        do {
            _ = try await harness.pair(code)
            XCTFail("paired")
        } catch { XCTAssertEqual(error, .unreachable) }
    }

    func testALookAlikeMacFailsThePairingHandshake() async throws {
        harness.server.apply(harness.plan())
        var code = try harness.code()
        code.macPublicKey = NoiseKeyPair().publicKey
        do {
            _ = try await harness.pair(code)
            XCTFail("paired")
        } catch { XCTAssertEqual(error, .handshakeFailed) }
        XCTAssertTrue(harness.requests.all.isEmpty)
    }
}

extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
