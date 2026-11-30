import Foundation

/// The link's byte-stream framing, the same on the direct path and through the relay (FR-MC02).
///
/// A frame is a 2-byte big-endian length and that many bytes. Each frame body is one Noise message (MC-2), which
/// Noise limits to 65,535 bytes, so a frame can never announce more than the decoder is willing to hold. An empty
/// frame is refused: every Noise message carries at least its 16-byte tag.
public enum LinkFrame {
    public static let maximumBody = 65_535
    public enum Failure: Error, Equatable, Sendable { case empty, tooLarge }

    public static func encode(_ body: Data) throws(Failure) -> Data {
        guard !body.isEmpty else { throw .empty }
        guard body.count <= maximumBody else { throw .tooLarge }
        var frame = Data(capacity: body.count + 2)
        frame.append(UInt8(body.count >> 8)); frame.append(UInt8(body.count & 0xFF)); frame.append(body)
        return frame
    }
}

/// Splits a byte stream into frame bodies. After a failure the stream is unusable and the connection must close.
public struct LinkFrameDecoder: Sendable {
    private var buffer = Data()
    public init() {}

    /// Bytes held for a frame that hasn't fully arrived; after `append` returns, never more than one frame and its header.
    public var pendingByteCount: Int { buffer.count }

    /// Returns every complete frame body in arrival order.
    public mutating func append(_ bytes: Data) throws(LinkFrame.Failure) -> [Data] {
        buffer.append(bytes)
        var bodies: [Data] = []
        var offset = buffer.startIndex
        // Consumed bytes are removed once at the end, so many small frames in one read cost linear time.
        while buffer.endIndex - offset >= 2 {
            let length = Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
            guard length > 0 else { throw .empty }
            guard buffer.endIndex - offset - 2 >= length else { break }
            bodies.append(Data(buffer[(offset + 2)..<(offset + 2 + length)]))
            offset += 2 + length
        }
        buffer.removeSubrange(buffer.startIndex..<offset)
        return bodies
    }
}

/// Carries one application message (a JSON-RPC request, response or notification) over one or more frames.
///
/// Each chunk is a flag byte, `0x00` for "more follows" or `0x01` for the last chunk, then up to `maximumChunkPayload`
/// bytes, sized so that the chunk plus Noise's 16-byte tag fits a frame. A message is limited to `maximumMessage`;
/// the assembler refuses a chunk that would pass it before storing it, so a peer can't make it allocate more.
public enum LinkMessage {
    public static let maximumMessage = 4 * 1_048_576
    public static let noiseTagLength = 16
    public static let maximumChunkPayload = LinkFrame.maximumBody - noiseTagLength - 1
    static let more: UInt8 = 0x00, last: UInt8 = 0x01

    public enum Failure: Error, Equatable, Sendable { case empty, tooLarge, malformedChunk }

    /// Splits a message into chunks, in order. Each chunk is the plaintext of one Noise message.
    public static func chunks(_ message: Data) throws(Failure) -> [Data] {
        guard !message.isEmpty else { throw .empty }
        guard message.count <= maximumMessage else { throw .tooLarge }
        var chunks: [Data] = []
        var start = message.startIndex
        while start < message.endIndex {
            let end = message.index(start, offsetBy: maximumChunkPayload, limitedBy: message.endIndex) ?? message.endIndex
            var chunk = Data(capacity: end - start + 1)
            chunk.append(end == message.endIndex ? last : more); chunk.append(message[start..<end])
            chunks.append(chunk)
            start = end
        }
        return chunks
    }
}

/// Rebuilds messages from chunks. After a failure the connection must close.
public struct LinkMessageAssembler: Sendable {
    private var partial = Data()
    public init() {}

    public var pendingByteCount: Int { partial.count }

    /// Adds one chunk; returns the message when this chunk completes it.
    public mutating func append(_ chunk: Data) throws(LinkMessage.Failure) -> Data? {
        guard let flag = chunk.first, flag == LinkMessage.more || flag == LinkMessage.last else { throw .malformedChunk }
        let payload = chunk.dropFirst()
        guard payload.count <= LinkMessage.maximumChunkPayload else { throw .malformedChunk }
        // An empty chunk would let a peer stream flags forever without progress; `chunks` never makes one.
        guard !payload.isEmpty else { throw .malformedChunk }
        guard partial.count + payload.count <= LinkMessage.maximumMessage else { throw .tooLarge }
        partial.append(payload)
        guard flag == LinkMessage.last else { return nil }
        defer { partial = Data() }
        return partial
    }
}
