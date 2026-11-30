import Foundation
import XCTest

@testable import TrellisLink

/// MC-2: the end-to-end encrypted channel over an in-memory byte stream.
final class LinkChannelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let mac = NoiseKeyPair(), phone = NoiseKeyPair()
    private let secret = Data((0..<32).map { UInt8($0) })

    private struct Pair {
        var phone: LinkChannel
        var mac: LinkChannel
        var hello: Data
    }

    /// Runs a whole handshake; `phoneKey`/`macKey`/`pinned` let a test swap in the wrong ones.
    private func establish(
        _ kind: LinkHandshakeKind, phoneKey: NoiseKeyPair? = nil, macKey: NoiseKeyPair? = nil, pinned: Data? = nil, secret phoneSecret: Data? = nil,
        offered: Data?? = nil, paired: @escaping @Sendable (Data) -> Bool = { _ in true }, hello: Data = Data("hello".utf8)
    ) throws -> Pair {
        let offeredSecret = offered ?? secret
        var initiator = try LinkInitiator(
            kind: kind, staticKey: phoneKey ?? phone, macPublicKey: pinned ?? mac.publicKey, secret: phoneSecret ?? secret, payload: kind == .pair ? hello : Data())
        var responder = LinkResponder(staticKey: macKey ?? mac, pairingSecret: { offeredSecret }, isPaired: paired, welcome: { _ in Data("welcome".utf8) })
        var toMac = try initiator.start()
        var phoneChannel: LinkChannel?
        for _ in 0..<4 {
            switch try responder.receive(toMac, now: now) {
            case .send(let bytes):
                guard case .established(let channel, let out, let payload) = try initiator.receive(bytes, now: now) else { XCTFail("phone not done"); continue }
                XCTAssertEqual(payload, Data())
                phoneChannel = channel; toMac = out
            case .established(let channel, let established, let payload, let bytes):
                XCTAssertEqual(established, kind)
                if kind == .connect {
                    guard case .established(let phoneSide, let out, let welcome) = try initiator.receive(bytes, now: now) else { throw HandshakeDidNotFinish(reason: "unreachable") }
                    XCTAssertEqual(welcome, Data("welcome".utf8)); XCTAssertTrue(out.isEmpty)
                    phoneChannel = phoneSide
                }
                return Pair(phone: phoneChannel!, mac: channel, hello: payload)
            case .needMore: XCTFail("Mac waits for nothing")
            }
        }
        throw HandshakeDidNotFinish(reason: "handshake didn't finish")
    }

    private func roundTrip(_ pair: inout Pair) throws {
        let small = Data("{\"jsonrpc\":\"2.0\"}".utf8)
        let large = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        XCTAssertEqual(try pair.mac.receive(try pair.phone.send(small, now: now)), [small])
        XCTAssertEqual(try pair.phone.receive(try pair.mac.send(large, now: now)), [large])
        XCTAssertEqual(try pair.mac.receive(try pair.phone.send(large, now: now)), [large])
    }

    func testPairingHandshakeSharesKeysAndCarriesTheHelloBothWays() throws {
        var pair = try establish(.pair)
        XCTAssertEqual(pair.phone.handshakeHash, pair.mac.handshakeHash)
        XCTAssertEqual(pair.mac.peerKey, phone.publicKey, "the Mac learns the phone's key")
        XCTAssertEqual(pair.phone.peerKey, mac.publicKey)
        XCTAssertEqual(pair.hello, Data("hello".utf8))
        try roundTrip(&pair)
    }

    func testReconnectHandshakeSharesKeysAndExchangesFramesBothWays() throws {
        var pair = try establish(.connect)
        XCTAssertEqual(pair.phone.handshakeHash, pair.mac.handshakeHash)
        XCTAssertEqual(pair.mac.peerKey, phone.publicKey)
        try roundTrip(&pair)
    }

    func testBytesSplitAtEveryBoundaryStillArriveWhole() throws {
        var pair = try establish(.connect)
        let message = Data(repeating: 0x41, count: 70_000)
        let bytes = try pair.phone.send(message, now: now) + (try pair.phone.send(Data("b".utf8), now: now))
        var received: [Data] = []
        for byte in bytes { received += try pair.mac.receive(Data([byte])) }
        XCTAssertEqual(received, [message, Data("b".utf8)])
    }

    // MARK: Tampering

    private func frames(_ bytes: Data) throws -> [Data] {
        var decoder = LinkFrameDecoder()
        return try decoder.append(bytes).map { try LinkFrame.encode($0) }
    }

    func testAModifiedFrameClosesTheChannelAndDeliversNothing() throws {
        var pair = try establish(.connect)
        var bytes = try pair.phone.send(Data("session.sendInput".utf8), now: now)
        bytes[bytes.count / 2] ^= 0x01
        XCTAssertThrowsError(try pair.mac.receive(bytes)) { XCTAssertEqual($0 as? LinkChannelError, .noise(.decryptFailed)) }
        // Closed: even a genuine frame now gets nothing through.
        XCTAssertThrowsError(try pair.mac.receive(try pair.phone.send(Data("x".utf8), now: now)))
    }

    func testAReplayedFrameClosesTheChannel() throws {
        var pair = try establish(.connect)
        let first = try pair.phone.send(Data("approve".utf8), now: now)
        XCTAssertEqual(try pair.mac.receive(first), [Data("approve".utf8)])
        XCTAssertThrowsError(try pair.mac.receive(first)) { XCTAssertEqual($0 as? LinkChannelError, .noise(.decryptFailed)) }
    }

    func testReorderedFramesCloseTheChannelBeforeEitherIsDelivered() throws {
        var pair = try establish(.connect)
        let a = try pair.phone.send(Data("first".utf8), now: now), b = try pair.phone.send(Data("second".utf8), now: now)
        XCTAssertThrowsError(try pair.mac.receive(b + a))
        // A dropped frame is the same failure: the next one is out of sequence.
        var other = try establish(.connect)
        _ = try other.phone.send(Data("lost".utf8), now: now)
        XCTAssertThrowsError(try other.mac.receive(try other.phone.send(Data("next".utf8), now: now)))
    }

    // MARK: Keys

    func testAnUnpairedDeviceIsRefusedBeforeTheMacAnswers() throws {
        var initiator = try LinkInitiator(kind: .connect, staticKey: NoiseKeyPair(), macPublicKey: mac.publicKey)
        let known = phone.publicKey
        var responder = LinkResponder(staticKey: mac, pairingSecret: { nil }, isPaired: { $0 == known })
        XCTAssertThrowsError(try responder.receive(try initiator.start(), now: now)) { XCTAssertEqual($0 as? LinkChannelError, .notPaired) }
        // The responder is finished: nothing more is read from that connection.
        XCTAssertThrowsError(try responder.receive(Data([0, 1, 0]), now: now)) { XCTAssertEqual($0 as? LinkChannelError, .unexpectedData) }
    }

    func testTheIsPairedCheckSeesTheConnectingDevicesKey() throws {
        let seen = LockedBox<Data?>(nil)
        _ = try establish(
            .connect,
            paired: {
                seen.value = $0; return true
            })
        XCTAssertEqual(seen.value, phone.publicKey)
    }

    func testAMacPresentingAnotherKeyFailsTheReconnectAndThePhoneSendsNothing() throws {
        let impostor = NoiseKeyPair()
        var initiator = try LinkInitiator(kind: .connect, staticKey: phone, macPublicKey: mac.publicKey)
        var responder = LinkResponder(staticKey: impostor, pairingSecret: { nil }, isPaired: { _ in true })
        // The impostor can't even read the phone's first message, which was encrypted to the pinned key.
        XCTAssertThrowsError(try responder.receive(try initiator.start(), now: now)) { XCTAssertEqual($0 as? LinkChannelError, .noise(.decryptFailed)) }
    }

    func testAMacPresentingAnotherKeyWhilePairingStopsThePhoneBeforeItsHello() throws {
        let impostor = NoiseKeyPair()
        var initiator = try LinkInitiator(kind: .pair, staticKey: phone, macPublicKey: mac.publicKey, secret: secret, payload: Data("hello".utf8))
        var responder = LinkResponder(staticKey: impostor, pairingSecret: { [secret] in secret }, isPaired: { _ in true })
        guard case .send(let reply) = try responder.receive(try initiator.start(), now: now) else { return XCTFail("the impostor answers") }
        XCTAssertThrowsError(try initiator.receive(reply, now: now)) { XCTAssertEqual($0 as? LinkChannelError, .wrongMacKey) }
        XCTAssertThrowsError(try initiator.receive(Data(), now: now), "the phone is finished; it never writes its key or hello")
    }

    func testAWrongPairingSecretFailsTheHandshakeAtTheMac() throws {
        XCTAssertThrowsError(try establish(.pair, secret: Data(repeating: 9, count: 32))) { XCTAssertEqual($0 as? LinkChannelError, .noise(.decryptFailed)) }
    }

    func testPairingIsRefusedWhenNoCodeIsOnShow() throws {
        XCTAssertThrowsError(try establish(.pair, offered: .some(nil))) { XCTAssertEqual($0 as? LinkChannelError, .unexpectedHandshake) }
    }

    func testAChangedHandshakeKindFailsBecauseThePrologueBindsIt() throws {
        var initiator = try LinkInitiator(kind: .connect, staticKey: phone, macPublicKey: mac.publicKey)
        var first = try initiator.start()
        first[2] = LinkHandshakeKind.pair.rawValue
        var responder = LinkResponder(staticKey: mac, pairingSecret: { [secret] in secret }, isPaired: { _ in true })
        XCTAssertThrowsError(try responder.receive(first, now: now))
    }

    // MARK: Rekeying

    func testKeysRotateAfterTheMessageLimitWithoutLosingFrames() throws {
        XCTAssertEqual(LinkSecureSession.rekeyMessages, 1 << 20)
        XCTAssertEqual(LinkSecureSession.rekeyInterval, 3_600)
        let a = try handshakeCiphers()
        var sender = LinkSecureSession(send: a.initiator.send, receive: a.initiator.receive, now: now, rekeyMessages: 3)
        var receiver = LinkSecureSession(send: a.responder.send, receive: a.responder.receive, now: now, rekeyMessages: 3)
        var delivered: [Data] = []
        for index in 0..<10 {
            for body in try sender.seal(Data("m\(index)".utf8), now: now) { if let m = try receiver.open(body) { delivered.append(m) } }
        }
        XCTAssertEqual(delivered, (0..<10).map { Data("m\($0)".utf8) })
        XCTAssertEqual(sender.sendRekeys, 3)
        XCTAssertEqual(receiver.receiveRekeys, 3)
        // A sender that never rotated is refused at the same nonce: the receiver's key really changed.
        var stale = LinkSecureSession(send: a.initiator.send, receive: a.initiator.receive, now: now, rekeyMessages: .max)
        for _ in 0..<13 { _ = try stale.seal(Data("x".utf8), now: now) }
        XCTAssertThrowsError(try receiver.open(try stale.seal(Data("late".utf8), now: now)[0]))
    }

    func testKeysRotateAfterAnHourOnTheChannelWithoutClosingIt() throws {
        var pair = try establish(.connect)
        XCTAssertEqual(try pair.mac.receive(try pair.phone.send(Data("before".utf8), now: now)), [Data("before".utf8)])
        let later = now.addingTimeInterval(3_600)
        XCTAssertEqual(try pair.mac.receive(try pair.phone.send(Data("after".utf8), now: later)), [Data("after".utf8)])
        XCTAssertEqual(try pair.phone.receive(try pair.mac.send(Data("reply".utf8), now: later)), [Data("reply".utf8)])
        XCTAssertEqual(pair.phone.sendRekeys, 1); XCTAssertEqual(pair.mac.receiveRekeys, 1)
        XCTAssertEqual(pair.mac.sendRekeys, 1); XCTAssertEqual(pair.phone.receiveRekeys, 1)
        XCTAssertEqual(try pair.mac.receive(try pair.phone.send(Data("still".utf8), now: later.addingTimeInterval(1))), [Data("still".utf8)])
        XCTAssertEqual(pair.phone.sendRekeys, 1, "the next rotation waits for the next hour")
    }

    private func handshakeCiphers() throws -> (initiator: (send: NoiseCipher, receive: NoiseCipher), responder: (send: NoiseCipher, receive: NoiseCipher)) {
        var i = try NoiseHandshake(pattern: .ik, role: .initiator, prologue: Data(), staticKey: phone, remoteStaticKey: mac.publicKey)
        var r = try NoiseHandshake(pattern: .ik, role: .responder, prologue: Data(), staticKey: mac)
        _ = try r.readMessage(try i.writeMessage())
        _ = try i.readMessage(try r.writeMessage())
        return (try i.split(), try r.split())
    }

    // MARK: Hostile input

    func testAnOversizedMessageIsRefusedWithoutAllocatingIt() throws {
        var pair = try establish(.connect)
        XCTAssertThrowsError(try pair.phone.send(Data(count: LinkMessage.maximumMessage + 1), now: now)) {
            XCTAssertEqual($0 as? LinkChannelError, .message(.tooLarge))
        }
        // A peer streaming "more follows" chunks past the message limit is cut off at the limit.
        var other = try establish(.connect)
        let chunk = Data([0x00]) + Data(repeating: 1, count: LinkMessage.maximumChunkPayload)
        var thrown: Error?
        for _ in 0..<(LinkMessage.maximumMessage / LinkMessage.maximumChunkPayload + 2) {
            do { _ = try other.mac.receive(try rawFrame(&other.phone, chunk)) } catch { thrown = error; break }
        }
        XCTAssertEqual(thrown as? LinkChannelError, .message(.tooLarge))
        XCTAssertLessThanOrEqual(other.mac.pendingByteCount, LinkMessage.maximumMessage)
    }

    func testADeclaredFrameLengthIsNeverAllocatedBeforeItsBytesArrive() throws {
        var pair = try establish(.connect)
        XCTAssertEqual(try pair.mac.receive(Data([0xFF, 0xFF, 0x01])), [])
        XCTAssertEqual(pair.mac.pendingByteCount, 3, "only what arrived is held")
    }

    func testMalformedOrTruncatedHandshakesFailWithoutCrashing() throws {
        let inputs: [Data] = [
            Data([0x00, 0x01, 0x07]),  // unknown kind
            Data([0x00, 0x00]),  // empty frame
            try LinkFrame.encode(Data([LinkHandshakeKind.connect.rawValue])),  // no Noise message
            try LinkFrame.encode(Data([LinkHandshakeKind.connect.rawValue]) + Data(repeating: 0xAB, count: 40)),  // too short for IK
            try LinkFrame.encode(Data([LinkHandshakeKind.connect.rawValue]) + Data(repeating: 0xAB, count: 300)),  // garbage of a plausible size
            try LinkFrame.encode(Data([LinkHandshakeKind.pair.rawValue]) + Data(repeating: 0, count: 10))  // too short for XX
        ]
        for input in inputs {
            var responder = LinkResponder(staticKey: mac, pairingSecret: { [secret] in secret }, isPaired: { _ in true })
            XCTAssertThrowsError(try responder.receive(input, now: now), "\(input as NSData)")
        }
        var initiator = try LinkInitiator(kind: .connect, staticKey: phone, macPublicKey: mac.publicKey)
        let first = try initiator.start()
        var responder = LinkResponder(staticKey: mac, pairingSecret: { nil }, isPaired: { _ in true })
        guard case .needMore = try responder.receive(first.prefix(first.count / 2), now: now) else { return XCTFail("a truncated message waits") }
        // The phone side too: a garbage reply fails cleanly.
        XCTAssertThrowsError(try initiator.receive(try LinkFrame.encode(Data(repeating: 7, count: 48)), now: now))
    }

    func testCorruptPrivateKeysAreRefused() {
        XCTAssertThrowsError(try NoiseKeyPair(privateKey: Data(count: 31)))
        XCTAssertThrowsError(try LinkInitiator(kind: .connect, staticKey: phone, macPublicKey: Data(count: 5)))
    }

    func testAKeyPairNeverPrintsItsPrivateKey() {
        let key = NoiseKeyPair()
        let printed = "\(key) \(String(reflecting: key)) \(String(describing: Mirror(reflecting: key).children.map(\.value)))"
        XCTAssertFalse(printed.contains(Base64URL.encode(key.privateKeyData)))
        XCTAssertFalse(printed.contains(key.privateKeyData.base64EncodedString()))
        XCTAssertTrue(printed.contains(Base64URL.encode(key.publicKey)))
    }

    // MARK: Helpers

    /// Seals `chunk` as-is (bypassing message chunking) through the phone channel's own session, for hostile-peer tests.
    private func rawFrame(_ channel: inout LinkChannel, _ chunk: Data) throws -> Data {
        try channel.sendRawChunkForTesting(chunk, now: now)
    }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Fails the test (a skip would hide the failure).
private struct HandshakeDidNotFinish: Error { let reason: String }
