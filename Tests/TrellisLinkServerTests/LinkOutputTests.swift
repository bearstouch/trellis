import Foundation
import XCTest
import TrellisControl
import TrellisCore
import TrellisLink

@testable import TrellisLinkServer

/// MC-27 end to end: the real `LinkServer` paces a flooding session's output to the phone's `LinkSession`, stops it with a
/// gap when the phone doesn't acknowledge, keeps other events on time, and never disconnects the phone for it.
final class LinkOutputTests: XCTestCase {
    private var harness: LinkHarness!
    private let session = UUID()

    override func setUp() async throws {
        harness = LinkHarness()
        await harness.start()
        harness.server.apply(harness.plan(local: true))
    }

    override func tearDown() async throws { harness.server.stop() }

    private func connected() async throws -> (LinkSession, Inbox<LinkSession.Update>) {
        let mac = try await harness.pair(try harness.code())
        let link = harness.session(mac)
        let inbox = Inbox<LinkSession.Update>()
        await link.observe { inbox.append($0) }
        await link.follow(topics: ["agent"])
        await link.start()
        let up = await link.waitForState { if case .connected = $0 { true } else { false } }
        XCTAssertTrue(up)
        _ = try await link.call("events.subscribe", ["topics": .array([.string("output")]), "resourceIds": .array([.string(StubDomain().space.uuidString.lowercased())])])
        return (link, inbox)
    }

    private func outputs(_ inbox: Inbox<LinkSession.Update>) -> [(bytes: Int, gap: Bool, next: String?)] {
        inbox.all.compactMap { update in
            guard case .event(let params) = update, params["type"]?.string == "session.output", let data = params["data"] else { return nil }
            return (Data(base64Encoded: data["base64"]?.string ?? "")?.count ?? 0, data["gap"] == .bool(true), data["nextCursor"]?.string)
        }
    }

    private func publish(_ count: Int, endingAt end: UInt64) async {
        let next = OutputCursor(instanceID: harness.instanceID, sessionID: session, offset: end)
        await harness.hub.publishOutput(session: session, spaceID: StubDomain().space, data: Data(repeating: 0x79, count: count), next: next)
    }

    func testAFloodWithoutAcknowledgementsStopsWithOneGapAndOtherEventsStillArrive() async throws {
        let (link, inbox) = try await connected()
        // 3 MB in 4 KB chunks, faster than any phone reads: more than the 1 MB the phone may leave unacknowledged.
        let (hub, instance, session, space) = (harness.hub, harness.instanceID, session, StubDomain().space)
        let flood = Task {
            for index in 1...768 {
                let next = OutputCursor(instanceID: instance, sessionID: session, offset: UInt64(index * 4_096))
                await hub.publishOutput(session: session, spaceID: space, data: Data(repeating: 0x79, count: 4_096), next: next)
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        // An agent changes while the session floods: its event still arrives within a second.
        let domain = StubDomain()
        let sent = Date()
        await harness.hub.publish([.agentState(PaneRefV2(pane: domain.pane, session: UUID(), tab: domain.tab, space: domain.space), agentID: "claude", state: .needsInput, previous: nil)])
        let arrived = await eventually(1) { inbox.all.contains { if case .event(let p) = $0 { p["type"]?.string == "agent.state" } else { false } } }
        XCTAssertTrue(arrived)
        XCTAssertLessThan(Date().timeIntervalSince(sent), 1)
        await flood.value
        let stopped = await eventually(3) { self.outputs(inbox).contains { $0.gap } }
        XCTAssertTrue(stopped, "the Mac sends a gap once the phone is too far behind")
        try await Task.sleep(for: .milliseconds(200))
        let received = outputs(inbox)
        XCTAssertLessThanOrEqual(received.map(\.bytes).reduce(0, +), LinkOutput.unacknowledgedLimit, "never more than 1 MB unacknowledged")
        XCTAssertEqual(received.filter(\.gap).count, 1, "one gap, then silence")
        XCTAssertEqual(received.last?.gap, true)
        let state = await link.state
        XCTAssertEqual(state, .connected(.local), "the phone is never disconnected for it")
        // Attaching again starts the session's output afresh.
        _ = try? await link.call("session.attachMirror", ["id": .string(session.uuidString)])
        await publish(10, endingAt: 768 * 4_096 + 10)
        let resumed = await eventually(2) { self.outputs(inbox).last.map { !$0.gap && $0.bytes == 10 } ?? false }
        XCTAssertTrue(resumed)
        await link.stop()
    }

    func testOutputArrivesInBatchesAtMostEvery50MillisecondsAndAcknowledgedOutputKeepsFlowing() async throws {
        let (link, inbox) = try await connected()
        var offset: UInt64 = 0
        let began = Date()
        // 2.5 MB over about a second, acknowledged as it arrives: never stopped.
        var acknowledged = 0
        for round in 0..<20 {
            for _ in 0..<32 {
                offset += 4_096
                await publish(4_096, endingAt: offset)
            }
            try await Task.sleep(for: .milliseconds(50))
            let received = outputs(inbox)
            for event in received.dropFirst(acknowledged) {
                if let next = event.next { await link.notify(LinkOutput.ackNotification, ["sessionId": .string(session.uuidString.lowercased()), "cursor": .string(next)]) }
            }
            acknowledged = received.count
            _ = round
        }
        let all = await eventually(3) { self.outputs(inbox).map(\.bytes).reduce(0, +) == 20 * 32 * 4_096 }
        XCTAssertTrue(all, "acknowledged output is never stopped")
        let received = outputs(inbox)
        XCTAssertFalse(received.contains { $0.gap })
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertLessThanOrEqual(Double(received.count), elapsed / LinkOutput.batchInterval + 2, "at most one batch per 50 ms")
        XCTAssertLessThan(received.count, 20 * 32, "chunks are merged into batches")
        await link.stop()
    }
}

/// MC-13, MC-14: input is never queued for later.
final class LinkInputTests: XCTestCase {
    func testInputWithNoConnectionFailsAtOnceAndIsNeverQueued() async throws {
        let harness = LinkHarness()
        await harness.start()
        harness.server.apply(harness.plan(local: true))
        defer { harness.server.stop() }
        let mac = try await harness.pair(try harness.code())
        // Not started: there is no connection.
        let link = harness.session(mac)
        let began = Date()
        do {
            _ = try await link.callIdempotent("session.sendInput", MobileAction.input(session: UUID().uuidString, bytes: [0x61]))
            XCTFail("sent without a connection")
        } catch {
            XCTAssertEqual(error, .connectionLost)
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.5, "it fails at once instead of waiting for a connection")
    }
}
