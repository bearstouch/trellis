import Foundation
import XCTest

@testable import TrellisLink

final class LinkFramingTests: XCTestCase {
    func testFramesRoundTripAcrossArbitrarySplits() throws {
        let bodies = [Data([1]), Data(repeating: 7, count: 300), Data(repeating: 9, count: LinkFrame.maximumBody)]
        var stream = Data()
        for body in bodies { stream.append(try LinkFrame.encode(body)) }
        for split in [1, 2, 3, 1_000, stream.count] {
            var decoder = LinkFrameDecoder(), decoded: [Data] = []
            var start = 0
            while start < stream.count {
                let end = min(start + split, stream.count)
                decoded += try decoder.append(stream.subdata(in: start..<end)); start = end
            }
            XCTAssertEqual(decoded, bodies, "split \(split)")
            XCTAssertEqual(decoder.pendingByteCount, 0)
        }
    }

    func testEncodeRefusesEmptyAndOversizedBodies() {
        XCTAssertThrowsError(try LinkFrame.encode(Data())) { XCTAssertEqual($0 as? LinkFrame.Failure, .empty) }
        XCTAssertThrowsError(try LinkFrame.encode(Data(count: LinkFrame.maximumBody + 1))) { XCTAssertEqual($0 as? LinkFrame.Failure, .tooLarge) }
    }

    func testDecoderRefusesEmptyFrame() {
        var decoder = LinkFrameDecoder()
        XCTAssertThrowsError(try decoder.append(Data([0, 0]))) { XCTAssertEqual($0 as? LinkFrame.Failure, .empty) }
    }

    func testDecoderHoldsAtMostOnePartialFrame() throws {
        var decoder = LinkFrameDecoder()
        // A header announcing the largest frame, then a trickle: nothing is allocated up front, and it never grows past one frame.
        XCTAssertEqual(try decoder.append(Data([0xFF, 0xFF])), [])
        XCTAssertEqual(decoder.pendingByteCount, 2)
        XCTAssertEqual(try decoder.append(Data(repeating: 1, count: 100)), [])
        XCTAssertEqual(decoder.pendingByteCount, 102)
    }

    func testMessagesChunkAndReassemble() throws {
        for size in [1, LinkMessage.maximumChunkPayload, LinkMessage.maximumChunkPayload + 1, 200_000] {
            let message = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
            let chunks = try LinkMessage.chunks(message)
            XCTAssertEqual(chunks.count, (size + LinkMessage.maximumChunkPayload - 1) / LinkMessage.maximumChunkPayload)
            XCTAssertTrue(chunks.allSatisfy { $0.count + LinkMessage.noiseTagLength <= LinkFrame.maximumBody })
            var assembler = LinkMessageAssembler(), result: Data?
            for (index, chunk) in chunks.enumerated() {
                result = try assembler.append(chunk)
                XCTAssertEqual(result == nil, index < chunks.count - 1)
            }
            XCTAssertEqual(result, message)
            XCTAssertEqual(assembler.pendingByteCount, 0)
        }
    }

    func testChunkingRefusesEmptyAndOversizedMessages() {
        XCTAssertThrowsError(try LinkMessage.chunks(Data())) { XCTAssertEqual($0 as? LinkMessage.Failure, .empty) }
        XCTAssertThrowsError(try LinkMessage.chunks(Data(count: LinkMessage.maximumMessage + 1))) { XCTAssertEqual($0 as? LinkMessage.Failure, .tooLarge) }
    }

    func testAssemblerRefusesMalformedChunks() {
        var assembler = LinkMessageAssembler()
        XCTAssertThrowsError(try assembler.append(Data())) { XCTAssertEqual($0 as? LinkMessage.Failure, .malformedChunk) }
        XCTAssertThrowsError(try assembler.append(Data([0x02, 1]))) { XCTAssertEqual($0 as? LinkMessage.Failure, .malformedChunk) }
        XCTAssertThrowsError(try assembler.append(Data([0x00]))) { XCTAssertEqual($0 as? LinkMessage.Failure, .malformedChunk) }
        XCTAssertThrowsError(try assembler.append(Data([0x01]) + Data(count: LinkMessage.maximumChunkPayload + 1))) {
            XCTAssertEqual($0 as? LinkMessage.Failure, .malformedChunk)
        }
    }

    func testAssemblerStopsBeforeExceedingTheMessageLimit() throws {
        var assembler = LinkMessageAssembler()
        let chunk = Data([0x00]) + Data(count: LinkMessage.maximumChunkPayload)
        let fitting = LinkMessage.maximumMessage / LinkMessage.maximumChunkPayload
        for _ in 0..<fitting { XCTAssertNil(try assembler.append(chunk)) }
        let held = assembler.pendingByteCount
        XCTAssertThrowsError(try assembler.append(chunk)) { XCTAssertEqual($0 as? LinkMessage.Failure, .tooLarge) }
        XCTAssertEqual(assembler.pendingByteCount, held, "the refused chunk isn't stored")
        XCTAssertLessThanOrEqual(held, LinkMessage.maximumMessage)
    }
}
