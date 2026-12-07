import CryptoKit
import Foundation

/// The Noise Protocol Framework (revision 34) for the two handshakes the link uses (FR-MC02): `Noise_XXpsk3` to pair
/// and `Noise_IK` to reconnect, both over 25519, ChaChaPoly and SHA-256. Sans-IO: callers move the bytes. Every failure
/// means the connection must close; nothing here retries or falls back.
public enum NoisePattern: Sendable {
    /// `-> e; <- e, ee, s, es; -> s, se, psk`: neither side knows the other's key; both know the one-time secret.
    case xxPSK3
    /// `<- s; ...; -> e, es, s, ss; <- e, ee, se`: the phone already pinned the Mac's key.
    case ik

    public var protocolName: String {
        switch self {
        case .xxPSK3: "Noise_XXpsk3_25519_ChaChaPoly_SHA256"
        case .ik: "Noise_IK_25519_ChaChaPoly_SHA256"
        }
    }

    fileprivate enum Token { case e, s, ee, es, se, ss, psk }

    fileprivate var messages: [[Token]] {
        switch self {
        case .xxPSK3: [[.e], [.e, .ee, .s, .es], [.s, .se, .psk]]
        case .ik: [[.e, .es, .s, .ss], [.e, .ee, .se]]
        }
    }

    fileprivate var usesPSK: Bool { self == .xxPSK3 }
}

public enum NoiseError: Error, Equatable, Sendable {
    /// A message failed authentication: tampered, replayed, reordered, or made with other keys.
    case decryptFailed
    /// A message is too short for its tokens, or too long for Noise.
    case malformed
    /// A message was written or read out of turn, or after the handshake ended.
    case outOfTurn
    /// A key is missing or isn't a valid Curve25519 key.
    case invalidKey
    /// The nonce space is used up; the session must end.
    case nonceExhausted
}

/// A Curve25519 key pair. The private key never leaves `TrellisLink`'s callers' Keychain (FR-MC03).
public struct NoiseKeyPair: Sendable {
    public static let keyLength = 32
    let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }
    /// The private key's bytes, only to store it in the Keychain.
    public var privateKeyData: Data { privateKey.rawRepresentation }

    public init() { privateKey = Curve25519.KeyAgreement.PrivateKey() }

    public init(privateKey data: Data) throws(NoiseError) {
        guard data.count == Self.keyLength, let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) else { throw .invalidKey }
        privateKey = key
    }

    func agree(_ publicKey: Data) throws(NoiseError) -> Data {
        guard publicKey.count == Self.keyLength, let remote = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey),
            let secret = try? privateKey.sharedSecretFromKeyAgreement(with: remote)
        else { throw .invalidKey }
        return secret.withUnsafeBytes { Data($0) }
    }
}

/// Noise's CipherState: ChaChaPoly with a 64-bit counter nonce. A message must be opened with exactly the nonce it was
/// sealed with, so a dropped, replayed or reordered message fails to decrypt.
public struct NoiseCipher: Sendable {
    static let tagLength = 16
    private static let maximumNonce = UInt64.max
    private var key: SymmetricKey?
    public private(set) var nonce: UInt64 = 0

    init(key: Data? = nil) { self.key = key.map { SymmetricKey(data: $0) } }

    var hasKey: Bool { key != nil }

    private static func nonceData(_ n: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(repeating: 0, count: 4)
        withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)  // Always 12 bytes.
    }

    mutating func encrypt(_ plaintext: Data, ad: Data) throws(NoiseError) -> Data {
        guard let key else { return plaintext }
        guard nonce < Self.maximumNonce else { throw .nonceExhausted }
        guard let box = try? ChaChaPoly.seal(plaintext, using: key, nonce: Self.nonceData(nonce), authenticating: ad) else { throw .invalidKey }
        nonce += 1
        return box.ciphertext + box.tag
    }

    mutating func decrypt(_ ciphertext: Data, ad: Data) throws(NoiseError) -> Data {
        guard let key else { return ciphertext }
        guard nonce < Self.maximumNonce else { throw .nonceExhausted }
        guard ciphertext.count >= Self.tagLength else { throw .decryptFailed }
        let split = ciphertext.endIndex - Self.tagLength
        guard let box = try? ChaChaPoly.SealedBox(nonce: Self.nonceData(nonce), ciphertext: ciphertext[..<split], tag: ciphertext[split...]),
            let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: ad)
        else { throw .decryptFailed }
        // The nonce advances only on success; the caller closes the connection on failure anyway.
        nonce += 1
        return plaintext
    }

    /// Noise's `Rekey()`: the next key is the current one encrypting 32 zero bytes at the maximum nonce. The counter
    /// carries on, so both sides stay in step without exchanging anything but the moment.
    mutating func rekey() {
        guard let key else { return }
        guard let box = try? ChaChaPoly.seal(Data(repeating: 0, count: 32), using: key, nonce: Self.nonceData(Self.maximumNonce), authenticating: Data())
        else { return }
        self.key = SymmetricKey(data: box.ciphertext.prefix(32))
    }
}

/// Noise's SymmetricState (chaining key, handshake hash and the current cipher).
struct NoiseSymmetricState: Sendable {
    private(set) var ck: Data
    private(set) var h: Data
    var cipher = NoiseCipher()

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        h = name.count <= 32 ? name + Data(repeating: 0, count: 32 - name.count) : Data(SHA256.hash(data: name))
        ck = h
    }

    mutating func mixHash(_ data: Data) { h = Data(SHA256.hash(data: h + data)) }

    mutating func mixKey(_ ikm: Data) {
        let out = Self.hkdf(ck, ikm, count: 2)
        ck = out[0]; cipher = NoiseCipher(key: out[1])
    }

    mutating func mixKeyAndHash(_ ikm: Data) {
        let out = Self.hkdf(ck, ikm, count: 3)
        ck = out[0]; mixHash(out[1]); cipher = NoiseCipher(key: out[2])
    }

    mutating func encryptAndHash(_ plaintext: Data) throws(NoiseError) -> Data {
        let ciphertext = try cipher.encrypt(plaintext, ad: h)
        mixHash(ciphertext)
        return ciphertext
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws(NoiseError) -> Data {
        let plaintext = try cipher.decrypt(ciphertext, ad: h)
        mixHash(ciphertext)
        return plaintext
    }

    func split() -> (NoiseCipher, NoiseCipher) {
        let out = Self.hkdf(ck, Data(), count: 2)
        return (NoiseCipher(key: out[0]), NoiseCipher(key: out[1]))
    }

    /// Noise's HKDF over HMAC-SHA256.
    static func hkdf(_ chainingKey: Data, _ ikm: Data, count: Int) -> [Data] {
        let temp = Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: chainingKey)))
        let tempKey = SymmetricKey(data: temp)
        var outputs: [Data] = []
        var previous = Data()
        for index in 1...count {
            previous = Data(HMAC<SHA256>.authenticationCode(for: previous + [UInt8(index)], using: tempKey))
            outputs.append(previous)
        }
        return outputs
    }
}

/// Noise's HandshakeState for one side of one handshake.
public struct NoiseHandshake: Sendable {
    public enum Role: Sendable { case initiator, responder }
    /// Noise's limit for any message.
    public static let maximumMessage = 65_535

    public let pattern: NoisePattern
    public let role: Role
    private var symmetric: NoiseSymmetricState
    private let s: NoiseKeyPair
    private var e: NoiseKeyPair?
    private let fixedEphemeral: NoiseKeyPair?
    public private(set) var remoteStaticKey: Data?
    private var re: Data?
    private let psk: Data?
    private var index = 0

    /// - Parameters:
    ///   - remoteStaticKey: the responder's key, which an `ik` initiator must know in advance.
    ///   - psk: the 32-byte pre-shared key `xxPSK3` needs.
    public init(pattern: NoisePattern, role: Role, prologue: Data, staticKey: NoiseKeyPair, remoteStaticKey: Data? = nil, psk: Data? = nil) throws(NoiseError) {
        try self.init(pattern: pattern, role: role, prologue: prologue, staticKey: staticKey, remoteStaticKey: remoteStaticKey, psk: psk, ephemeral: nil)
    }

    /// `ephemeral` fixes the ephemeral key, which only the published test vectors may do; internal so no caller can.
    init(
        pattern: NoisePattern, role: Role, prologue: Data, staticKey: NoiseKeyPair, remoteStaticKey: Data? = nil, psk: Data? = nil, ephemeral: NoiseKeyPair?
    ) throws(NoiseError) {
        guard !pattern.usesPSK || psk?.count == 32 else { throw .invalidKey }
        self.pattern = pattern; self.role = role; s = staticKey; self.psk = psk; fixedEphemeral = ephemeral
        symmetric = NoiseSymmetricState(protocolName: pattern.protocolName)
        symmetric.mixHash(prologue)
        if pattern == .ik {
            // The pre-message `<- s`: the responder's static key.
            if role == .initiator {
                guard let remoteStaticKey, remoteStaticKey.count == NoiseKeyPair.keyLength else { throw .invalidKey }
                self.remoteStaticKey = remoteStaticKey
                symmetric.mixHash(remoteStaticKey)
            } else {
                symmetric.mixHash(staticKey.publicKey)
            }
        }
    }

    public var isComplete: Bool { index >= pattern.messages.count }
    /// Whether the next message is this side's to write.
    public var isMyTurn: Bool { !isComplete && (index % 2 == 0) == (role == .initiator) }
    /// The handshake hash, which both sides share once the handshake completes (channel binding).
    public var handshakeHash: Data { symmetric.h }

    public mutating func writeMessage(payload: Data = Data()) throws(NoiseError) -> Data {
        guard isMyTurn else { throw .outOfTurn }
        var out = Data()
        for token in pattern.messages[index] {
            switch token {
            case .e:
                let key = fixedEphemeral ?? NoiseKeyPair()
                e = key
                out += key.publicKey
                symmetric.mixHash(key.publicKey)
                if pattern.usesPSK { symmetric.mixKey(key.publicKey) }
            case .s: out += try symmetric.encryptAndHash(s.publicKey)
            case .psk: symmetric.mixKeyAndHash(psk ?? Data())
            default: symmetric.mixKey(try dh(token))
            }
        }
        out += try symmetric.encryptAndHash(payload)
        guard out.count <= Self.maximumMessage else { throw .malformed }
        index += 1
        return out
    }

    /// Returns the message's payload. Lengths are checked before anything is decrypted.
    public mutating func readMessage(_ message: Data) throws(NoiseError) -> Data {
        guard !isComplete, !isMyTurn else { throw .outOfTurn }
        guard message.count <= Self.maximumMessage else { throw .malformed }
        var rest = message[...]
        func take(_ count: Int) throws(NoiseError) -> Data {
            guard rest.count >= count else { throw .malformed }
            defer { rest = rest.dropFirst(count) }
            return Data(rest.prefix(count))
        }
        for token in pattern.messages[index] {
            switch token {
            case .e:
                let key = try take(NoiseKeyPair.keyLength)
                re = key
                symmetric.mixHash(key)
                if pattern.usesPSK { symmetric.mixKey(key) }
            case .s:
                let length = NoiseKeyPair.keyLength + (symmetric.cipher.hasKey ? NoiseCipher.tagLength : 0)
                let key = try symmetric.decryptAndHash(try take(length))
                remoteStaticKey = key
            case .psk: symmetric.mixKeyAndHash(psk ?? Data())
            default: symmetric.mixKey(try dh(token))
            }
        }
        if symmetric.cipher.hasKey, rest.count < NoiseCipher.tagLength { throw .malformed }
        let payload = try symmetric.decryptAndHash(Data(rest))
        index += 1
        return payload
    }

    /// The transport ciphers once the handshake is complete: what this side sends with, and what it receives with.
    public func split() throws(NoiseError) -> (send: NoiseCipher, receive: NoiseCipher) {
        guard isComplete else { throw .outOfTurn }
        let (first, second) = symmetric.split()
        return role == .initiator ? (first, second) : (second, first)
    }

    private func dh(_ token: NoisePattern.Token) throws(NoiseError) -> Data {
        // es/se name the initiator's key first; ee and ss are symmetric.
        let initiator = role == .initiator
        switch token {
        case .ee: return try require(e).agree(try require(re))
        case .ss: return try s.agree(try require(remoteStaticKey))
        case .es: return initiator ? try require(e).agree(try require(remoteStaticKey)) : try s.agree(try require(re))
        case .se: return initiator ? try s.agree(try require(re)) : try require(e).agree(try require(remoteStaticKey))
        default: throw .malformed
        }
    }

    private func require<T>(_ value: T?) throws(NoiseError) -> T {
        guard let value else { throw .invalidKey }
        return value
    }
}

/// A key pair prints as its public key only, so string interpolation or a debugger dump never shows the private key.
extension NoiseKeyPair: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "NoiseKeyPair(public: \(Base64URL.encode(publicKey)))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["publicKey": Base64URL.encode(publicKey)]) }
}
