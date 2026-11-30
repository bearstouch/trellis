import Foundation

/// How a connection starts (FR-MC02): the first frame's first byte, also bound into the Noise prologue, so changing it
/// in transit fails the handshake.
public enum LinkHandshakeKind: UInt8, Sendable {
    /// First pairing, `Noise_XXpsk3` keyed by the QR code's one-time secret.
    case pair = 0x01
    /// Every later connection, `Noise_IK` with the Mac's key pinned.
    case connect = 0x02

    var pattern: NoisePattern { self == .pair ? .xxPSK3 : .ik }
    var prologue: Data { Data("trellis-link/\(LinkProtocol.version)".utf8) + [rawValue] }
}

public enum LinkChannelError: Error, Equatable, Sendable {
    case noise(NoiseError)
    case frame(LinkFrame.Failure)
    case message(LinkMessage.Failure)
    /// The first frame names no handshake this side accepts (or pairing isn't open).
    case unexpectedHandshake
    /// The Mac's key isn't the one the phone pinned.
    case wrongMacKey
    /// The Mac doesn't know this device's key (not paired, or revoked).
    case notPaired
    /// Bytes arrived when none were expected, or after the channel failed.
    case unexpectedData
    /// A handshake payload over its limit.
    case payloadTooLarge
    /// The Mac declined before answering the handshake, saying why (`LinkRefusal`).
    case refused(LinkRefusal)
}

/// Why a Mac turned a connection away before its handshake answer (MC-8, MC-10). It is sent in the clear, as a two-byte
/// frame (`0xFF`, reason) that no Noise message can be (each carries at least a 32-byte key and a 16-byte tag), so the
/// phone can say what happened. It is unauthenticated: the phone only shows it, and never acts on it beyond that (a
/// "not paired" refusal never deletes the saved Mac).
public enum LinkRefusal: UInt8, Codable, Equatable, Sendable {
    /// The device key has no active grant (never paired, or revoked).
    case notPaired = 1
    /// The pairing code on show expired.
    case codeExpired = 2
    /// The pairing code was already used.
    case codeUsed = 3
    /// Too many connections or attempts; try again later.
    case busy = 4
    /// No pairing code is on show.
    case noPairing = 5

    static let marker: UInt8 = 0xFF

    /// The framed bytes the Mac writes before closing.
    public var frame: Data { Data([0x00, 0x02, Self.marker, rawValue]) }

    /// The refusal a frame body carries, if it is one.
    static func parse(_ body: Data) -> LinkRefusal? {
        guard body.count == 2, body.first == marker else { return nil }
        return LinkRefusal(rawValue: body[body.startIndex + 1])
    }
}

/// An established Noise transport (FR-MC02). Each direction rotates its key with Noise's `Rekey()` after
/// `rekeyMessages` messages or `rekeyInterval`, whichever comes first, without closing the connection: the sender seals an
/// empty message under the old key and then rotates, and the receiver rotates when it opens one. Application messages are
/// never empty (each chunk starts with its flag), so the marker can't be confused with data.
public struct LinkSecureSession: Sendable {
    public static let rekeyMessages: UInt64 = 1 << 20
    public static let rekeyInterval: TimeInterval = 3_600

    private var send: NoiseCipher
    private var receive: NoiseCipher
    private var sentSinceRekey: UInt64 = 0
    private var lastRekey: Date
    private let rekeyMessages: UInt64
    private let rekeyInterval: TimeInterval
    public private(set) var sendRekeys = 0
    public private(set) var receiveRekeys = 0

    public init(send: NoiseCipher, receive: NoiseCipher, now: Date, rekeyMessages: UInt64 = Self.rekeyMessages, rekeyInterval: TimeInterval = Self.rekeyInterval) {
        self.send = send; self.receive = receive; lastRekey = now; self.rekeyMessages = rekeyMessages; self.rekeyInterval = rekeyInterval
    }

    /// The Noise messages (frame bodies) for one plaintext, led by a rekey marker when one is due.
    public mutating func seal(_ plaintext: Data, now: Date) throws(NoiseError) -> [Data] {
        var out: [Data] = []
        if sentSinceRekey >= rekeyMessages || now.timeIntervalSince(lastRekey) >= rekeyInterval {
            out.append(try send.encrypt(Data(), ad: Data()))
            send.rekey()
            sentSinceRekey = 0; lastRekey = now; sendRekeys += 1
        }
        out.append(try send.encrypt(plaintext, ad: Data()))
        sentSinceRekey += 1
        return out
    }

    /// The plaintext of one Noise message, or nil for a rekey marker.
    public mutating func open(_ message: Data) throws(NoiseError) -> Data? {
        let plaintext = try receive.decrypt(message, ad: Data())
        guard !plaintext.isEmpty else {
            receive.rekey(); receiveRekeys += 1
            return nil
        }
        return plaintext
    }
}

/// An established link connection: application messages in and out, as framed bytes (sans-IO). After any thrown error
/// the channel is unusable and the connection must close; no method may run for the failing bytes.
///
/// Bytes that arrived with the handshake's last message are kept; call `receive(Data())` once after establishing.
public struct LinkChannel: Sendable {
    public let peerKey: Data
    /// The handshake hash both sides share.
    public let handshakeHash: Data
    private var session: LinkSecureSession
    private var frames: LinkFrameDecoder
    private var pendingBodies: [Data]
    private var assembler = LinkMessageAssembler()
    private var failed = false

    init(peerKey: Data, handshakeHash: Data, session: LinkSecureSession, frames: LinkFrameDecoder, pendingBodies: [Data]) {
        self.peerKey = peerKey; self.handshakeHash = handshakeHash; self.session = session; self.frames = frames; self.pendingBodies = pendingBodies
    }

    public var sendRekeys: Int { session.sendRekeys }
    public var receiveRekeys: Int { session.receiveRekeys }
    /// Bytes held for a message or frame that hasn't fully arrived.
    public var pendingByteCount: Int { frames.pendingByteCount + assembler.pendingByteCount }

    /// The bytes to write for one application message.
    public mutating func send(_ message: Data, now: Date) throws(LinkChannelError) -> Data {
        guard !failed else { throw .unexpectedData }
        do { return try seal(message, now: now) } catch {
            failed = true
            throw error
        }
    }

    /// Every complete application message in `bytes` (and in what came with the handshake), in order.
    public mutating func receive(_ bytes: Data) throws(LinkChannelError) -> [Data] {
        guard !failed else { throw .unexpectedData }
        do { return try unseal(bytes) } catch {
            failed = true
            throw error
        }
    }

    private mutating func seal(_ message: Data, now: Date) throws(LinkChannelError) -> Data {
        let chunks: [Data]
        do { chunks = try LinkMessage.chunks(message) } catch { throw .message(error) }
        var out = Data()
        for chunk in chunks {
            let bodies: [Data]
            do { bodies = try session.seal(chunk, now: now) } catch { throw .noise(error) }
            for body in bodies { out += try Self.frame(body) }
        }
        return out
    }

    private mutating func unseal(_ bytes: Data) throws(LinkChannelError) -> [Data] {
        var bodies = pendingBodies
        pendingBodies = []
        do { bodies += try frames.append(bytes) } catch { throw .frame(error) }
        var messages: [Data] = []
        for body in bodies {
            let chunk: Data?
            do { chunk = try session.open(body) } catch { throw .noise(error) }
            guard let chunk else { continue }
            do { if let message = try assembler.append(chunk) { messages.append(message) } } catch { throw .message(error) }
        }
        return messages
    }

    static func frame(_ body: Data) throws(LinkChannelError) -> Data {
        do { return try LinkFrame.encode(body) } catch { throw .frame(error) }
    }

    /// Seals one chunk as given, skipping `LinkMessage.chunks`: lets tests play a peer that breaks the chunk rules.
    mutating func sendRawChunkForTesting(_ chunk: Data, now: Date) throws(LinkChannelError) -> Data {
        let bodies: [Data]
        do { bodies = try session.seal(chunk, now: now) } catch { throw .noise(error) }
        var out = Data()
        for body in bodies { out += try Self.frame(body) }
        return out
    }
}

/// The largest handshake payload either side accepts (the pairing hello and the Mac's welcome).
public enum LinkHandshakeLimits {
    public static let maximumPayload = 8_192
}

/// The phone's side of a handshake. It knows the Mac's key from the QR code (pairing) or from its saved record
/// (connecting), and aborts before sending anything of its own if the Mac presents another key.
public struct LinkInitiator: Sendable {
    public enum Step: Sendable {
        /// Write these bytes and wait for more.
        case send(Data)
        /// Wait for more bytes.
        case needMore
        /// The handshake is done: write `bytes` (possibly empty), then use the channel. `payload` is the Mac's handshake
        /// payload.
        case established(LinkChannel, bytes: Data, payload: Data)
    }

    public let kind: LinkHandshakeKind
    private var handshake: NoiseHandshake
    private let pinnedMacKey: Data
    private let payload: Data
    private var frames = LinkFrameDecoder()
    private var started = false
    private var failed = false

    /// - Parameters:
    ///   - secret: the QR code's one-time secret, for `.pair`.
    ///   - payload: what the phone tells the Mac: the pairing hello, or nothing when connecting.
    public init(kind: LinkHandshakeKind, staticKey: NoiseKeyPair, macPublicKey: Data, secret: Data? = nil, payload: Data = Data()) throws(LinkChannelError) {
        guard payload.count <= LinkHandshakeLimits.maximumPayload else { throw .payloadTooLarge }
        guard macPublicKey.count == NoiseKeyPair.keyLength else { throw .noise(.invalidKey) }
        self.kind = kind; pinnedMacKey = macPublicKey; self.payload = payload
        do {
            handshake = try NoiseHandshake(
                pattern: kind.pattern, role: .initiator, prologue: kind.prologue, staticKey: staticKey, remoteStaticKey: kind == .connect ? macPublicKey : nil,
                psk: kind == .pair ? secret : nil)
        } catch { throw .noise(error) }
    }

    /// The first bytes to write.
    public mutating func start() throws(LinkChannelError) -> Data {
        guard !started, !failed else { throw .unexpectedData }
        started = true
        // Pairing sends its hello only in the last message, once the Mac's key has been checked.
        let first = try write(kind == .connect ? payload : Data())
        return try LinkChannel.frame(Data([kind.rawValue]) + first)
    }

    public mutating func receive(_ bytes: Data, now: Date) throws(LinkChannelError) -> Step {
        guard started, !failed else { throw .unexpectedData }
        do { return try step(bytes, now: now) } catch {
            failed = true
            throw error
        }
    }

    private mutating func step(_ bytes: Data, now: Date) throws(LinkChannelError) -> Step {
        var bodies: [Data]
        do { bodies = try frames.append(bytes) } catch { throw .frame(error) }
        guard !bodies.isEmpty else { return .needMore }
        if let refusal = LinkRefusal.parse(bodies[0]) { throw .refused(refusal) }
        // The Mac's handshake message is one frame; anything after it is already transport data.
        let macPayload = try read(bodies.removeFirst())
        // Pairing: the Mac's key arrives in its message; the phone stops here, before sending its own key and hello.
        guard handshake.remoteStaticKey == pinnedMacKey else { throw .wrongMacKey }
        let out = kind == .pair ? try LinkChannel.frame(try write(payload)) : Data()
        let ciphers: (send: NoiseCipher, receive: NoiseCipher)
        do { ciphers = try handshake.split() } catch { throw .noise(error) }
        let channel = LinkChannel(
            peerKey: pinnedMacKey, handshakeHash: handshake.handshakeHash, session: LinkSecureSession(send: ciphers.send, receive: ciphers.receive, now: now),
            frames: frames, pendingBodies: bodies)
        return .established(channel, bytes: out, payload: macPayload)
    }

    private mutating func write(_ payload: Data) throws(LinkChannelError) -> Data {
        do { return try handshake.writeMessage(payload: payload) } catch { throw .noise(error) }
    }
    private mutating func read(_ message: Data) throws(LinkChannelError) -> Data {
        let payload: Data
        do { payload = try handshake.readMessage(message) } catch { throw .noise(error) }
        guard payload.count <= LinkHandshakeLimits.maximumPayload else { throw .payloadTooLarge }
        return payload
    }
}

/// The Mac's side of a handshake. It reads the first frame's kind, then either pairs (only while a pairing secret is on
/// offer) or connects a device it already knows. An unknown device is refused before the Mac writes anything, so no
/// method can run for it.
public struct LinkResponder: Sendable {
    public enum Step: Sendable {
        case send(Data)
        case needMore
        /// The handshake is done. For `.pair`, `payload` is the phone's hello and nothing is granted yet: the Mac asks the
        /// user (FR-MC01). For `.connect`, the device's key has passed `isPaired`.
        case established(LinkChannel, kind: LinkHandshakeKind, payload: Data, bytes: Data)
    }

    private let staticKey: NoiseKeyPair
    private let pairingSecret: @Sendable () -> Data?
    private let isPaired: @Sendable (Data) -> Bool
    private let welcome: @Sendable (Data) -> Data
    private var handshake: NoiseHandshake?
    private var frames = LinkFrameDecoder()
    private var failed = false

    /// - Parameters:
    ///   - pairingSecret: the secret of the pairing code on show, or nil when none is (pairing is then refused).
    ///   - isPaired: whether a device key holds an active grant; checked before the Mac answers a `.connect`.
    ///   - welcome: the Mac's handshake payload for a connecting device (its current addresses, MC-9).
    public init(
        staticKey: NoiseKeyPair, pairingSecret: @escaping @Sendable () -> Data?, isPaired: @escaping @Sendable (Data) -> Bool,
        welcome: @escaping @Sendable (Data) -> Data = { _ in Data() }
    ) {
        self.staticKey = staticKey; self.pairingSecret = pairingSecret; self.isPaired = isPaired; self.welcome = welcome
    }

    public mutating func receive(_ bytes: Data, now: Date) throws(LinkChannelError) -> Step {
        guard !failed else { throw .unexpectedData }
        do { return try step(bytes, now: now) } catch {
            failed = true
            throw error
        }
    }

    private mutating func step(_ bytes: Data, now: Date) throws(LinkChannelError) -> Step {
        let bodies: [Data]
        do { bodies = try frames.append(bytes) } catch { throw .frame(error) }
        var out = Data()
        for (position, body) in bodies.enumerated() {
            if handshake == nil {
                guard let first = body.first, let kind = LinkHandshakeKind(rawValue: first) else { throw .unexpectedHandshake }
                var secret: Data?
                if kind == .pair {
                    guard let offered = pairingSecret() else { throw .unexpectedHandshake }
                    secret = offered
                }
                do {
                    handshake = try NoiseHandshake(pattern: kind.pattern, role: .responder, prologue: kind.prologue, staticKey: staticKey, psk: secret)
                } catch { throw .noise(error) }
                let payload = try read(Data(body.dropFirst()))
                if kind == .connect {
                    // IK's first message carries the device's key: refuse an unknown one before answering.
                    guard let key = handshake?.remoteStaticKey, isPaired(key) else { throw .notPaired }
                    out += try LinkChannel.frame(try write(welcome(key)))
                    return .established(try channel(pending: Array(bodies.dropFirst(position + 1)), now: now), kind: kind, payload: payload, bytes: out)
                }
                out += try LinkChannel.frame(try write(Data()))
            } else {
                let payload = try read(body)
                return .established(try channel(pending: Array(bodies.dropFirst(position + 1)), now: now), kind: .pair, payload: payload, bytes: out)
            }
        }
        return out.isEmpty ? .needMore : .send(out)
    }

    private mutating func write(_ payload: Data) throws(LinkChannelError) -> Data {
        do { return try handshake!.writeMessage(payload: payload) } catch { throw .noise(error) }
    }
    private mutating func read(_ message: Data) throws(LinkChannelError) -> Data {
        let payload: Data
        do { payload = try handshake!.readMessage(message) } catch { throw .noise(error) }
        guard payload.count <= LinkHandshakeLimits.maximumPayload else { throw .payloadTooLarge }
        return payload
    }
    private func channel(pending: [Data], now: Date) throws(LinkChannelError) -> LinkChannel {
        guard let handshake, let key = handshake.remoteStaticKey else { throw .noise(.invalidKey) }
        let ciphers: (send: NoiseCipher, receive: NoiseCipher)
        do { ciphers = try handshake.split() } catch { throw .noise(error) }
        return LinkChannel(
            peerKey: key, handshakeHash: handshake.handshakeHash, session: LinkSecureSession(send: ciphers.send, receive: ciphers.receive, now: now),
            frames: frames, pendingBodies: pending)
    }
}
