import XCTest
import TrellisCore
@testable import TrellisControl

/// Review-driven checks of protocol 2 events: a closed `created` space's last events and the order of live status.
final class EventsV2ReviewTests: XCTestCase {
    private let secrets = MemorySecrets()
    private lazy var store = GrantStore(url: nil, secrets: secrets)

    private func types(_ result: Result<JSONValue, ControlError>) throws -> [String] {
        guard case .object(let object) = try result.get(), case .array(let items)? = object["events"] else { throw ControlError.internalError }
        return items.compactMap { if case .object(let event) = $0, case .string(let type)? = event["type"] { type } else { nil } }
    }

    /// The space leaves the grant's `created` scope right after its `space.deleted` is published (events.md), yet a poll
    /// made afterwards still returns that space's last events to the grant that created it, and to no other.
    func testACreatedScopeGrantStillPollsItsClosedSpacesLastEvents() async throws {
        let created = try await store.create(GrantSettings(name: "Bot", capabilities: Set(CapabilityV2.allCases), scope: GrantScope(spaces: .created)), lifetime: 3600).grant
        let other = try await store.create(GrantSettings(name: "Other", capabilities: Set(CapabilityV2.allCases), scope: GrantScope(spaces: .created)), lifetime: 3600).grant
        let space = UUID(), pane = PaneRefV2(pane: UUID(), session: UUID(), tab: UUID(), space: space)
        store.createdSpaceLedger.record(space, grant: created.id)
        let hub = EventHubV2(instanceID: UUID(), grants: store)
        await hub.publish([.commandStarted(pane), EventDraftV2("pane.deleted", kind: "pane", id: pane.pane, spaceID: space), EventDraftV2("space.deleted", kind: "space", id: space, spaceID: space)])
        await store.forgetCreatedSpaces([space])
        let filter = EventFilterV2(topics: [.workspace, .shell])
        let mine = try types(await hub.poll(grantID: created.id, filter: filter, afterSequence: 0, instanceID: nil, timeoutMs: 0, limit: 10))
        XCTAssertEqual(mine, ["command.started", "pane.deleted", "space.deleted"])
        let theirs = try types(await hub.poll(grantID: other.id, filter: filter, afterSequence: 0, instanceID: nil, timeoutMs: 0, limit: 10))
        XCTAssertEqual(theirs, [])
        // A later event in a space the grant no longer has (a stale ID) isn't shown.
        await hub.publish([.commandStarted(pane)])
        let later = try types(await hub.poll(grantID: created.id, filter: filter, afterSequence: 3, instanceID: nil, timeoutMs: 0, limit: 10))
        XCTAssertEqual(later, [])
    }

    /// Live status waiting for its window goes out before the event that ends its resource, never after it.
    func testPendingLiveStatusPrecedesTheEventThatEndsItsResource() async throws {
        let grant = try await store.create(GrantSettings(name: "Bot", capabilities: Set(CapabilityV2.allCases)), lifetime: 3600).grant
        let hub = EventHubV2(instanceID: UUID(), grants: store, coalesceWindow: .seconds(30))
        let pane = PaneRefV2(pane: UUID(), session: UUID(), tab: UUID(), space: UUID())
        await hub.publish([.agentState(pane, agentID: "a", state: .working, previous: .ready)])
        await hub.publish([.agentState(pane, agentID: "a", state: .done, previous: .working)])
        await hub.publish([.needsInput(pane, reason: .attention)])
        await hub.publish([.needsInput(pane, reason: nil)])
        await hub.publish([.agentEnded(pane, agentID: "a")])
        await hub.publish([EventDraftV2("pane.deleted", kind: "pane", id: pane.pane, spaceID: pane.space, related: [pane.session, pane.tab])])
        let all = try types(
            await hub.poll(grantID: grant.id, filter: EventFilterV2(topics: [.agent, .attention, .workspace]), afterSequence: 0, instanceID: nil, timeoutMs: 0, limit: 20))
        XCTAssertEqual(all, ["agent.state", "pane.needsInput", "agent.state", "pane.needsInput", "agent.ended", "pane.deleted"])
    }

    /// needsInput, working and a newer needsInput inside one window: the newer prompt still goes out, as a self-transition
    /// with its own `since`, so a client answering with `expectedStateSince` names the prompt actually shown (FR-MC14).
    func testANewPromptInTheSameStateWithinTheWindowStillReachesClients() async throws {
        let grant = try await store.create(GrantSettings(name: "Bot", capabilities: Set(CapabilityV2.allCases)), lifetime: 3600).grant
        let hub = EventHubV2(instanceID: UUID(), grants: store, coalesceWindow: .seconds(30))
        let pane = PaneRefV2(pane: UUID(), session: UUID(), tab: UUID(), space: UUID())
        let first = Date(timeIntervalSince1970: 1_800_000_000), second = first.addingTimeInterval(0.1), third = first.addingTimeInterval(0.2)
        await hub.publish([.agentState(pane, agentID: "a", state: .needsInput, previous: .working, since: first)])
        await hub.publish([.agentState(pane, agentID: "a", state: .working, previous: .needsInput, since: second)])
        await hub.publish([.agentState(pane, agentID: "a", state: .needsInput, previous: .working, since: third)])
        await hub.publish([.agentEnded(pane, agentID: "a")])
        // The same state and the same `since` again is nothing.
        await hub.publish([.agentState(pane, agentID: "a", state: .needsInput, previous: .needsInput, since: third)])
        let result = try await hub.poll(grantID: grant.id, filter: EventFilterV2(topics: [.agent]), afterSequence: 0, instanceID: nil, timeoutMs: 0, limit: 20).get()
        guard case .object(let object) = result, case .array(let items)? = object["events"] else { return XCTFail("no events") }
        let events = items.compactMap { item -> (String, [String: JSONValue])? in
            guard case .object(let event) = item, case .string(let type)? = event["type"], case .object(let data)? = event["data"] else { return nil }
            return (type, data)
        }
        XCTAssertEqual(events.map(\.0), ["agent.state", "agent.state", "agent.ended"])
        XCTAssertEqual(events[0].1["since"], .string(ConventionsV2.timestamp(first)))
        XCTAssertEqual(events[1].1["state"], .string("needsInput"))
        XCTAssertEqual(events[1].1["previous"], .string("needsInput"), "previous is what clients were last told")
        XCTAssertEqual(events[1].1["since"], .string(ConventionsV2.timestamp(third)))
    }
}
