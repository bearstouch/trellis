import Foundation
import XCTest

@testable import TrellisLink

/// MC-2: the published Noise test vectors (cacophony) for the two patterns the link uses. Each vector runs both sides
/// with its fixed keys and checks every handshake and transport ciphertext, the handshake hash, and that each side reads
/// back the other's payloads.
final class NoiseVectorTests: XCTestCase {
    private struct Vector: Decodable {
        let protocol_name: String
        let init_prologue: String
        let init_static: String
        let init_ephemeral: String
        let init_remote_static: String?
        let init_psks: [String]?
        let resp_prologue: String
        let resp_static: String
        let resp_ephemeral: String
        let resp_psks: [String]?
        let handshake_hash: String
        let messages: [Message]
        struct Message: Decodable {
            let payload: String
            let ciphertext: String
        }
    }

    private func vectors() throws -> [Vector] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/noise-vectors.json")
        struct File: Decodable { let vectors: [Vector] }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).vectors
    }

    func testEveryPublishedVectorForBothPatternsPasses() throws {
        let all = try vectors()
        XCTAssertEqual(Set(all.map(\.protocol_name)), [NoisePattern.ik.protocolName, NoisePattern.xxPSK3.protocolName])
        for vector in all { try run(vector) }
    }

    private func run(_ v: Vector) throws {
        let pattern: NoisePattern = v.protocol_name == NoisePattern.ik.protocolName ? .ik : .xxPSK3
        var initiator = try NoiseHandshake(
            pattern: pattern, role: .initiator, prologue: hex(v.init_prologue), staticKey: NoiseKeyPair(privateKey: hex(v.init_static)),
            remoteStaticKey: v.init_remote_static.map(hex), psk: v.init_psks?.first.map(hex), ephemeral: NoiseKeyPair(privateKey: hex(v.init_ephemeral)))
        var responder = try NoiseHandshake(
            pattern: pattern, role: .responder, prologue: hex(v.resp_prologue), staticKey: NoiseKeyPair(privateKey: hex(v.resp_static)),
            psk: v.resp_psks?.first.map(hex), ephemeral: NoiseKeyPair(privateKey: hex(v.resp_ephemeral)))

        var index = 0
        while !initiator.isComplete {
            let message = v.messages[index]
            let initiatorWrites = initiator.isMyTurn
            let ciphertext = initiatorWrites ? try initiator.writeMessage(payload: hex(message.payload)) : try responder.writeMessage(payload: hex(message.payload))
            XCTAssertEqual(ciphertext, hex(message.ciphertext), "\(v.protocol_name) handshake message \(index)")
            let read = initiatorWrites ? try responder.readMessage(ciphertext) : try initiator.readMessage(ciphertext)
            XCTAssertEqual(read, hex(message.payload))
            index += 1
        }
        XCTAssertTrue(responder.isComplete)
        XCTAssertEqual(initiator.handshakeHash, hex(v.handshake_hash), v.protocol_name)
        XCTAssertEqual(responder.handshakeHash, hex(v.handshake_hash))

        var (iSend, iReceive) = try initiator.split()
        var (rSend, rReceive) = try responder.split()
        // Senders keep alternating after the handshake: message i comes from the initiator when i is even.
        for (offset, message) in v.messages.dropFirst(index).enumerated() {
            let fromInitiator = (index + offset) % 2 == 0
            let ciphertext = fromInitiator ? try iSend.encrypt(hex(message.payload), ad: Data()) : try rSend.encrypt(hex(message.payload), ad: Data())
            XCTAssertEqual(ciphertext, hex(message.ciphertext), "\(v.protocol_name) transport message \(index + offset)")
            let plaintext = fromInitiator ? try rReceive.decrypt(ciphertext, ad: Data()) : try iReceive.decrypt(ciphertext, ad: Data())
            XCTAssertEqual(plaintext, hex(message.payload))
        }
    }

    private func hex(_ text: String) -> Data {
        var data = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }
}
