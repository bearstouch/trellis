import Foundation
import XCTest
import TrellisControl
import TrellisLink

@testable import TrellisLinkServer

/// MC-27: output to a phone in batches at most every 50 ms, bounded by what the phone acknowledged.
final class OutputPacerTests: XCTestCase {
    private let instance = UUID()
    private let session = UUID()
    private let start = Date(timeIntervalSince1970: 1_900_000_000)

    private func token(_ offset: UInt64) -> String { OutputCursor(instanceID: instance, sessionID: session, offset: offset).token }

    /// A hub `session.output` event's params for `count` bytes starting at `offset`.
    private func chunk(_ offset: UInt64, _ count: Int, gap: Bool = false, subscription: String = "sub-1") -> [String: LinkJSON] {
        [
            "subscriptionId": .string(subscription), "type": .string("session.output"), "topic": .string("output"),
            "resource": .object(["kind": .string("session"), "id": .string(session.uuidString.lowercased())]),
            "data": .object([
                "base64": .string(Data(repeating: 0x61, count: count).base64EncodedString()), "cursor": .string(token(offset)),
                "nextCursor": .string(token(offset + UInt64(count))), "gap": .bool(gap)
            ])
        ]
    }

    private func data(_ event: LinkJSON) -> (bytes: Int, cursor: String?, next: String?, gap: Bool) {
        let data = event["params"]?["data"]
        return (Data(base64Encoded: data?["base64"]?.string ?? "")?.count ?? -1, data?["cursor"]?.string, data?["nextCursor"]?.string, data?["gap"] == .bool(true))
    }

    func testThePhoneReadsTheMacsCursorOffsets() throws {
        let cursor = try XCTUnwrap(LinkOutputCursor(token: token(123_456_789_012)))
        XCTAssertEqual(cursor.offset, 123_456_789_012)
        XCTAssertEqual(cursor.sessionID, session)
        XCTAssertNil(LinkOutputCursor(token: "oc1_short"))
        XCTAssertNil(LinkOutputCursor(token: "nope"))
    }

    func testChunksAreMergedIntoOneBatchAtMostEvery50Milliseconds() {
        var pacer = OutputPacer()
        XCTAssertNil(pacer.due(now: start))
        XCTAssertTrue(pacer.add(chunk(0, 10)))
        XCTAssertEqual(pacer.due(now: start), start, "the first batch goes at once")
        XCTAssertTrue(pacer.add(chunk(10, 5)))
        let first = pacer.flush(now: start, queued: 0, queueLimit: 1 << 20)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(data(first[0]).bytes, 15)
        XCTAssertEqual(data(first[0]).cursor, token(0))
        XCTAssertEqual(data(first[0]).next, token(15))
        XCTAssertFalse(data(first[0]).gap)
        XCTAssertEqual(first[0]["params"]?["subscriptionId"], .string("sub-1"), "the hub's envelope is kept")
        // The next batch waits out the interval.
        XCTAssertTrue(pacer.add(chunk(15, 1)))
        XCTAssertEqual(pacer.due(now: start.addingTimeInterval(0.01)), start.addingTimeInterval(LinkOutput.batchInterval))
        XCTAssertEqual(pacer.due(now: start.addingTimeInterval(0.2)), start.addingTimeInterval(0.2))
    }

    func testOtherEventsAreNotHeld() {
        var pacer = OutputPacer()
        XCTAssertFalse(pacer.add(["type": .string("agent.state"), "data": .object(["state": .string("working")])]))
        XCTAssertNil(pacer.due(now: start))
    }

    func testASkippedChunkMarksTheBatchAsAGap() {
        var pacer = OutputPacer()
        _ = pacer.add(chunk(0, 10))
        _ = pacer.add(chunk(20, 10))
        XCTAssertTrue(data(pacer.flush(now: start, queued: 0, queueLimit: 1 << 20)[0]).gap)
    }

    func testMoreThanTheLimitUnacknowledgedStopsTheSessionWithOneGapUntilItAttachesAgain() {
        var pacer = OutputPacer(limit: 100)
        var at = start
        func flush() -> [LinkJSON] {
            at.addTimeInterval(1)
            return pacer.flush(now: at, queued: 0, queueLimit: 1 << 20)
        }
        _ = pacer.add(chunk(0, 60))
        XCTAssertEqual(data(flush()[0]).bytes, 60)
        // Acknowledged up to 40: 20 outstanding, so 70 more is 90, within the limit.
        pacer.acknowledge(session: session.uuidString, cursor: token(40))
        _ = pacer.add(chunk(60, 70))
        XCTAssertEqual(data(flush()[0]).bytes, 70)
        // 90 outstanding: 20 more would be 110.
        _ = pacer.add(chunk(130, 20))
        let stopped = flush()
        XCTAssertEqual(stopped.count, 1)
        XCTAssertTrue(data(stopped[0]).gap)
        XCTAssertEqual(data(stopped[0]).bytes, 0, "the held output is dropped, not sent")
        // Nothing more of that session, whatever arrives, until it attaches again.
        _ = pacer.add(chunk(150, 5))
        XCTAssertTrue(flush().isEmpty)
        pacer.acknowledge(session: session.uuidString, cursor: token(130))
        _ = pacer.add(chunk(155, 5))
        XCTAssertTrue(flush().isEmpty, "an acknowledgement doesn't restart a stopped session")
        pacer.resume(session: session.uuidString.uppercased())
        _ = pacer.add(chunk(900, 50))
        let resumed = flush()
        XCTAssertEqual(data(resumed[0]).bytes, 50)
        XCTAssertFalse(data(resumed[0]).gap)
    }

    func testHeldOutputPastTheLimitStopsAtOnceAndHoldsNoMore() {
        var pacer = OutputPacer(limit: 100)
        for index in 0..<50 { _ = pacer.add(chunk(UInt64(index * 10), 10)) }
        XCTAssertEqual(pacer.pending.values.map(\.data.count).reduce(0, +), 0, "memory stays bounded")
        let out = pacer.flush(now: start, queued: 0, queueLimit: 1 << 20)
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(data(out[0]).gap)
    }

    func testAFullWriteQueueStopsOutputInsteadOfDisconnecting() {
        var pacer = OutputPacer()
        _ = pacer.add(chunk(0, 600))
        let out = pacer.flush(now: start, queued: 1_000, queueLimit: 1_500)
        XCTAssertTrue(data(out[0]).gap)
        XCTAssertEqual(data(out[0]).bytes, 0)
    }

    func testAnAcknowledgementNeverRunsAheadOfWhatWasSent() {
        var pacer = OutputPacer(limit: 100)
        _ = pacer.add(chunk(0, 50))
        _ = pacer.flush(now: start, queued: 0, queueLimit: 1 << 20)
        // A forged acknowledgement far ahead would otherwise let unlimited output through.
        pacer.acknowledge(session: session.uuidString, cursor: token(1_000_000))
        _ = pacer.add(chunk(50, 60))
        XCTAssertFalse(data(pacer.flush(now: start.addingTimeInterval(1), queued: 0, queueLimit: 1 << 20)[0]).gap)
        _ = pacer.add(chunk(110, 50))
        XCTAssertTrue(data(pacer.flush(now: start.addingTimeInterval(2), queued: 0, queueLimit: 1 << 20)[0]).gap)
    }
}
