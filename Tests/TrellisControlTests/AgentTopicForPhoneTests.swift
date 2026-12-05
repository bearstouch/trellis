import Foundation
import XCTest
import TrellisCore
@testable import TrellisControl

/// MC-5 (FR-MC10): what the phone relies on from the existing `agent` topic. A grant with workspace.read receives
/// `agent.state` with the pane, session, agent, state and when that state began, within its space scope, and no event on
/// a topic the phone follows carries conversation text, a prompt, a command line or arguments.
final class AgentTopicForPhoneTests: XCTestCase {
    private let clock = TestClock()
    private let domain = FakeDomain()
    private lazy var store = GrantStore(url: nil, secrets: MemorySecrets(), now: { [clock] in clock.now })
    private lazy var hub = EventHubV2(instanceID: UUID(), grants: store, now: { [clock] in clock.now })

    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [UUID: [[String: Any]]] = [:]
        func append(_ connection: UUID, _ data: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let params = json["params"] as? [String: Any] else { return }
            lock.withLock { stored[connection, default: []].append(params) }
        }
        func events(_ connection: UUID) -> [[String: Any]] { lock.withLock { stored[connection] ?? [] } }
    }

    private func subscribe(_ grant: AutomationGrant, topics: Set<EventTopicV2>) async -> (UUID, Captured) {
        let captured = Captured()
        await hub.setDelivery { connection, data in
            captured.append(connection, data); return true
        }
        let connection = UUID()
        _ = await hub.subscribe(connectionID: connection, grant: grant, filter: EventFilterV2(topics: topics), afterSequence: nil, instanceID: nil)
        return (connection, captured)
    }

    private var refA: PaneRefV2 { PaneRefV2(pane: domain.paneA, session: domain.sessionA, tab: domain.tabA, space: domain.spaceA) }
    private var refB: PaneRefV2 { PaneRefV2(pane: domain.paneB, session: domain.sessionB, tab: domain.tabB, space: domain.spaceB) }

    func testWorkspaceReadReceivesAgentStateWithPaneSessionAgentStateAndTime() async throws {
        let (grant, _) = try await store.create(name: "Phone", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3_600)
        let (connection, captured) = await subscribe(grant, topics: [.agent])
        let changed = Date(timeIntervalSince1970: 1_800_000_000.123)
        await hub.publish([.agentState(refA, agentID: "trellis-claude-code", state: .needsInput, previous: .working, since: changed)])
        let event = try XCTUnwrap(captured.events(connection).first)
        XCTAssertEqual(event["type"] as? String, "agent.state")
        XCTAssertEqual(event["topic"] as? String, "agent")
        XCTAssertNotNil(event["at"] as? String)
        XCTAssertEqual((event["resource"] as? [String: Any])?["id"] as? String, domain.sessionA.uuidString.lowercased(), "the session")
        let data = try XCTUnwrap(event["data"] as? [String: Any])
        XCTAssertEqual(data["paneId"] as? String, domain.paneA.uuidString.lowercased())
        XCTAssertEqual(data["agentId"] as? String, "trellis-claude-code")
        XCTAssertEqual(data["state"] as? String, "needsInput")
        XCTAssertEqual(data["previous"] as? String, "working")
        XCTAssertEqual(data["since"] as? String, ConventionsV2.timestamp(changed), "the state change's own time, as agent.runs reports it")
        XCTAssertEqual(data["since"] as? String, "2027-01-15T08:00:00.123Z")
    }

    func testASubscriberWhoseScopeExcludesTheSpaceGetsNothing() async throws {
        let (grant, _) = try await store.create(name: "Phone", capabilities: [.workspaceRead], spaceScope: .spaces([domain.spaceA]), hostScope: .all, lifetime: 3_600)
        let (connection, captured) = await subscribe(grant, topics: [.agent, .workspace, .attention, .session])
        await hub.publish([
            .agentStarted(refB, agentID: "trellis-codex"), .agentState(refB, agentID: "trellis-codex", state: .needsInput, previous: .working, since: clock.now),
            .agentSettings(refB, agentID: "trellis-codex", settings: AgentSettings()), .agentEnded(refB, agentID: "trellis-codex")
        ])
        XCTAssertTrue(captured.events(connection).isEmpty)
        await hub.publish([.agentState(refA, agentID: "trellis-codex", state: .done, previous: .working, since: clock.now)])
        XCTAssertEqual(captured.events(connection).count, 1)
    }

    /// Pinned field lists for every agent event type (the phone follows workspace, session, agent and grant; see
    /// `MobileWorkspaceTests.testThePhoneFollowsOnlyTheTopicsWhoseFieldsArePinned`): adding a field to one of them fails
    /// here until someone checks it carries no private text. Session events and, should the phone ever follow them,
    /// attention and shell events are checked for text-bearing keys below.
    func testEventsOnThePhonesTopicsCarryOnlyPinnedFields() throws {
        let allowed: [String: Set<String>] = [
            // conversationId is an opaque identifier, sent only with session.execute (FR-AR10), never conversation text.
            "agent.state": ["agentId", "state", "previous", "since", "conversationId", "paneId"],
            "agent.conversation": ["agentId", "conversationId", "paneId"],
            "agent.started": ["agentId", "paneId"],
            "agent.ended": ["agentId", "paneId"],
            // The model name and effort level the agent reported: identifiers, never conversation text.
            "agent.settings": ["agentId", "paneId", "model", "effort"],
            "agent.availability": ["status", "hostId"]
        ]
        let sample: [EventDraftV2] = [
            .agentState(refA, agentID: "a", state: .needsInput, previous: .working, since: clock.now, conversationID: "c"),
            .agentConversation(refA, agentID: "a", conversationID: "c"), .agentStarted(refA, agentID: "a"), .agentEnded(refA, agentID: "a"),
            .agentSettings(refA, agentID: "a", settings: AgentSettings(model: "opus", effort: "high")), .agentAvailability(agentID: "a", status: "installed")
        ]
        XCTAssertEqual(Set(sample.map(\.type)), Set(EventTopicV2.types.filter { $0.value == .agent }.keys), "every agent event type is pinned")
        for event in sample {
            let keys = Set(event.data.keys)
            XCTAssertTrue(keys.isSubset(of: allowed[event.type] ?? []), "\(event.type) carries \(keys.subtracting(allowed[event.type] ?? []).sorted())")
        }
        // Session events (followed), attention and shell events (not followed): no field that could hold typed text, a prompt,
        // a command line or a program-set title or message.
        let forbidden: Set<String> = [
            "text", "prompt", "command", "commandLine", "arguments", "args", "input", "message", "msg", "title", "conversation", "output", "base64"
        ]
        let others: [EventDraftV2] = [
            .needsInput(refA, reason: .password), .progress(refA, TerminalProgress(state: .normal, percent: 40)), .tabBusy(tab: domain.tabA, space: domain.spaceA, busy: true),
            .commandStarted(refA), .commandFinished(refA, exitCode: 0, duration: 1), .sessionResized(refA, columns: 80, rows: 24)
        ]
        for event in sample + others { XCTAssertTrue(Set(event.data.keys).isDisjoint(with: forbidden), "\(event.type)") }
    }
}
