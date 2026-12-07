import Foundation
import XCTest

@testable import TrellisLink

/// MC-11, MC-15: the spaces, tabs, panes and agent states the phone shows, in the Mac's order and in words.
final class MobileWorkspaceTests: XCTestCase {
    private func json(_ text: String) throws -> LinkJSON { try JSONDecoder().decode(LinkJSON.self, from: Data(text.utf8)) }

    /// Two spaces: "api-server" with a split tab (Claude Code needing you beside a shell) and a working Codex tab; "web" with
    /// one shell tab. The Mac lists "web" second.
    private func workspace() throws -> MobileWorkspace {
        let workspace = try json(
            """
            {"revision": 3, "spaces": [
              {"id": "s1", "name": "api-server", "tabIds": ["t1", "t2"]},
              {"id": "s2", "name": "web", "tabIds": ["t3"]}],
             "tabs": [
              {"id": "t2", "spaceId": "s1", "title": "codex · api", "paneIds": ["p3"], "activePaneId": "p3"},
              {"id": "t1", "spaceId": "s1", "title": "claude · api", "color": "blue", "paneIds": ["p1", "p2"], "activePaneId": "p2"},
              {"id": "t3", "spaceId": "s2", "title": "zsh\\u001b[31m", "paneIds": ["p4"], "activePaneId": "p4"}],
             "panes": [
              {"id": "p1", "tabId": "t1", "spaceId": "s1", "sessionId": "x1", "machine": {"kind": "local"}},
              {"id": "p2", "tabId": "t1", "spaceId": "s1", "sessionId": "x2", "title": "server", "machine": {"kind": "local"}},
              {"id": "p3", "tabId": "t2", "spaceId": "s1", "sessionId": "x3", "machine": {"kind": "local"}},
              {"id": "p4", "tabId": "t3", "spaceId": "s2", "sessionId": "x4", "machine": {"kind": "ssh"}}],
             "agentRuns": [
              {"sessionId": "x1", "paneId": "p1", "spaceId": "s1", "agentId": "trellis-claude-code", "state": "needsInput", "since": "2026-11-30T10:00:00.000Z"},
              {"sessionId": "x3", "paneId": "p3", "spaceId": "s1", "agentId": "trellis-codex", "state": "working", "since": "2026-11-30T10:01:00Z"}]}
            """)
        let agents = try json(#"{"agents": [{"id": "trellis-claude-code", "name": "Claude Code"}]}"#)
        let grant = try json(#"{"capabilities": ["workspace.read", "session.output.read", "agent.respond"]}"#)
        return MobileWorkspace(workspace: workspace, agents: agents, grant: grant)
    }

    func testSpacesTabsAndPanesKeepTheMacsOrder() throws {
        let model = try workspace()
        XCTAssertEqual(model.spaces.map(\.name), ["api-server", "web"])
        XCTAssertEqual(model.spaces[0].tabs.map(\.id), ["t1", "t2"], "the space's tabIds order, not the answer's")
        let split = model.spaces[0].tabs[0]
        XCTAssertTrue(split.isSplit)
        XCTAssertEqual(split.panes.map(\.id), ["p1", "p2"])
        XCTAssertEqual(split.focusedPane?.id, "p2", "tapping a tab opens its focused pane")
        XCTAssertEqual(split.color, "blue")
        XCTAssertEqual(model.tab("t3")?.title, "zsh[31m", "program titles lose their control characters")
    }

    func testAgentsAreNamedAndTheirStateIsSaidInWords() throws {
        let model = try workspace()
        let claude = try XCTUnwrap(model.pane("p1")?.agent)
        XCTAssertEqual(claude.name, "Claude Code")
        XCTAssertEqual(claude.phase, .needsInput)
        XCTAssertEqual(model.pane("p3")?.agent?.name, "Codex", "named from its ID when agent.list doesn't say")
        XCTAssertEqual(AgentWords.state(.needsInput), "Needs you")
        XCTAssertEqual(AgentWords.state(.working), "Working")
        XCTAssertEqual(AgentWords.state(.done), "Done")
        XCTAssertEqual(AgentWords.state(.error), "Error")
        XCTAssertEqual(AgentWords.summary(model.spaces[0].panes), "1 needs you · 1 working")
        XCTAssertNil(AgentWords.summary(model.spaces[1].panes), "no agents, no summary")
        XCTAssertEqual(AgentWords.spoken(claude, in: "api-server"), "Claude Code in api-server needs your input")
    }

    func testNeedsYouListsEveryWaitingAgentPaneAcrossSpaces() throws {
        let model = try workspace()
        XCTAssertEqual(model.needsYou.map(\.id), ["p1"])
        XCTAssertEqual(model.needsYou.first?.sessionID, "x1")
    }

    func testAnAgentStateEventUpdatesThePaneAndAnythingElseAsksForASnapshot() throws {
        var model = try workspace()
        let event = try json(
            #"{"type": "agent.state", "topic": "agent", "at": "2026-11-30T10:05:00Z", "data": {"paneId": "p3", "agentId": "trellis-codex", "state": "needsInput", "previous": "working", "since": "2026-11-30T10:04:59Z"}}"#
        )
        XCTAssertTrue(model.apply(event: event))
        XCTAssertEqual(model.pane("p3")?.agent?.phase, .needsInput)
        XCTAssertEqual(model.needsYou.map(\.id), ["p1", "p3"])
        XCTAssertEqual(model.pane("p3")?.agent?.since, MobileWorkspace.date("2026-11-30T10:04:59Z"))
        XCTAssertEqual(model.pane("p3")?.agent?.stateSince, "2026-11-30T10:04:59Z", "the Mac's text, for expectedStateSince")
        XCTAssertEqual(model.pane("p1")?.agent?.stateSince, "2026-11-30T10:00:00.000Z")
        // Without the Mac's `since`, the phone shows the envelope's time but never answers with it.
        XCTAssertTrue(model.apply(event: try json(#"{"type": "agent.state", "at": "2026-11-30T10:06:00Z", "data": {"paneId": "p3", "state": "working"}}"#)))
        XCTAssertNil(model.pane("p3")?.agent?.stateSince)
        // An agent the phone hasn't seen start, a renamed tab, a closed pane: a fresh workspace.get.
        XCTAssertFalse(model.apply(event: try json(#"{"type": "agent.state", "data": {"paneId": "p4", "state": "working"}}"#)))
        XCTAssertFalse(model.apply(event: try json(#"{"type": "tab.updated", "data": {"changed": ["title"]}}"#)))
        XCTAssertFalse(model.apply(event: try json(#"{"type": "pane.deleted", "data": {}}"#)))
        XCTAssertTrue(model.apply(event: try json(#"{"type": "tab.busy", "data": {"busy": true}}"#)))
        // A pane's agent moving to a new conversation changes nothing the phone shows: no snapshot.
        XCTAssertTrue(model.apply(event: try json(#"{"type": "agent.conversation", "data": {"paneId": "p1", "agentId": "trellis-claude-code"}}"#)))
    }

    /// AgentTopicForPhoneTests pins the fields of these topics' events. Following another (`attention` carries a program's
    /// own status title and message) needs that test to pin it first (FR-MC10).
    func testThePhoneFollowsOnlyTheTopicsWhoseFieldsArePinned() {
        XCTAssertEqual(MobileWorkspace.topics, ["workspace", "session", "agent", "grant"])
    }

    func testPermissionsFollowTheGrant() throws {
        let model = try workspace()
        XCTAssertTrue(model.permissions.viewOutput)
        XCTAssertTrue(model.permissions.answerAgents)
        XCTAssertFalse(model.permissions.typeInput)
        // Type into sessions alone also answers agents (agent.respond takes either).
        XCTAssertTrue(MobileWorkspace.Permissions(capabilities: ["session.input"]).answerAgents)
        XCTAssertFalse(MobileWorkspace.Permissions(capabilities: ["workspace.read"]).answerAgents)
    }

    // MARK: MC-15: never stale state as live

    func testWhileOfflineStatesReadAsPast() throws {
        let model = try workspace()
        XCTAssertEqual(AgentWords.state(.working, live: false), "Was working")
        XCTAssertEqual(AgentWords.state(.needsInput, live: false), "Was waiting for you")
        XCTAssertEqual(AgentWords.summary(model.spaces[0].panes, live: false), "1 was waiting · 1 was working")
        let claude = try XCTUnwrap(model.pane("p1")?.agent)
        XCTAssertEqual(AgentWords.spoken(claude, in: "api-server", live: false), "Claude Code in api-server was waiting for you")
    }

    func testTheFollowedTopicsCarryNoPrivateText() {
        // FR-MC10: the output topic is followed per terminal, never here.
        XCTAssertFalse(MobileWorkspace.topics.contains("output"))
        XCTAssertFalse(MobileWorkspace.topics.contains("shell"))
    }

    func testDurationsAreSaidInWords() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(AgentWords.duration(since: now.addingTimeInterval(-42), now: now), "for 42 s")
        XCTAssertEqual(AgentWords.duration(since: now.addingTimeInterval(-185), now: now), "for 3 min")
        XCTAssertEqual(AgentWords.duration(since: now.addingTimeInterval(-3_900), now: now), "for 1 h 5 min")
        XCTAssertNil(AgentWords.duration(since: nil, now: now))
    }
}
