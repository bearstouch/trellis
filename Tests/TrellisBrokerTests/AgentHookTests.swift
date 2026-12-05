#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Dispatch
import Foundation
import XCTest
@testable import TrellisBroker

/// FR-AG08: the pane-scoped agent hook channel.
final class AgentHookTests: XCTestCase {
    func testDatagramsCarryOnlyAKnownEventAndAWellFormedNonce() throws {
        let nonce = AgentHook.makeNonce()
        XCTAssertTrue(AgentHook.isNonce(nonce))
        XCTAssertNotEqual(nonce, AgentHook.makeNonce())
        let datagram = try XCTUnwrap(AgentHook.encode(nonce: nonce, event: "needs-input"))
        XCTAssertEqual(String(decoding: datagram, as: UTF8.self), "TRELLIS-AGENT-1 \(nonce) needs-input")
        XCTAssertEqual(AgentHook.decode(datagram)?.nonce, nonce)
        XCTAssertEqual(AgentHook.decode(datagram)?.event, "needs-input")
        XCTAssertNil(AgentHook.encode(nonce: nonce, event: "rm -rf"))
        XCTAssertNil(AgentHook.encode(nonce: "short", event: "done"))
        XCTAssertNil(AgentHook.encode(nonce: String(repeating: "Z", count: 32), event: "done"))
        for bad in ["TRELLIS-AGENT-2 \(nonce) done", "TRELLIS-AGENT-1 \(nonce) done extra", "TRELLIS-AGENT-1 \(nonce) prompt-text", "TRELLIS-AGENT-1  done"] {
            XCTAssertNil(AgentHook.decode(Array(bad.utf8)), bad)
        }
        XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) done\u{0}".utf8)))
        XCTAssertNil(AgentHook.decode([UInt8](repeating: 0x41, count: AgentHook.datagramLimit + 1)))
    }

    /// FR-AG19: only an effort from the list and a model ID cross, in their own datagram an older receiver drops.
    func testSettingsTravelInTheirOwnDatagramWithOnlyListedValues() throws {
        let nonce = AgentHook.makeNonce()
        let datagram = try XCTUnwrap(AgentHook.encodeInfo(nonce: nonce, effort: "high", model: "claude-sonnet-5-5[1m]"))
        XCTAssertEqual(String(decoding: datagram, as: UTF8.self), "TRELLIS-AGENT-1 \(nonce) info effort=high model=claude-sonnet-5-5[1m]")
        XCTAssertEqual(AgentHook.decode(datagram)?.event, "info effort=high model=claude-sonnet-5-5[1m]")
        XCTAssertEqual(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info model=opus effort=low".utf8))?.event, "info effort=low model=opus", "Canonical order")
        XCTAssertEqual(AgentHook.encodeInfo(nonce: nonce, effort: "extreme", model: "two words").map { String(decoding: $0, as: UTF8.self) }, nil)
        XCTAssertEqual(AgentHook.infoEvent(effort: "turbo", model: "claude-opus-5-5"), "info model=claude-opus-5-5", "An unknown level is dropped, not forwarded")
        for bad in [
            "info", "info effort=turbo", "info model=a;b", "info effort=low effort=high", "info prompt=hi", "info effort=low model=x extra",
            "info model=\(String(repeating: "a", count: 65))"
        ] {
            XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) \(bad)".utf8)), bad)
        }
        XCTAssertFalse(AgentHook.events.contains(AgentHook.infoEvent), "Info never names a state")
        XCTAssertNil(AgentHook.encode(nonce: nonce, event: "info"))
    }

    func testOnlyTheEffortAndModelAreReadFromAHookPayload() throws {
        func read(_ json: String) -> (effort: String?, model: String?)? { AgentHook.settings(from: Array(json.utf8)) }
        let start = read(#"{"hook_event_name":"SessionStart","model":"claude-opus-5-5","prompt":"secret","tool_input":{"command":"rm"}}"#)
        XCTAssertEqual(start?.model, "claude-opus-5-5"); XCTAssertNil(start?.effort)
        XCTAssertEqual(read(#"{"hook_event_name":"PreToolUse","effort":{"level":"xhigh"},"tool_input":{}}"#)?.effort, "xhigh")
        XCTAssertEqual(read(#"{"hook_event_name":"PostModelSwitch","from_model":"a","to_model":"claude-haiku-5-5","model":"a"}"#)?.model, "claude-haiku-5-5")
        XCTAssertNil(read(#"{"agent_id":"sub","effort":{"level":"low"}}"#), "A subagent's hooks don't speak for the session")
        let odd = read(#"{"model":{"id":"x"},"effort":"high"}"#)
        XCTAssertNil(odd?.model); XCTAssertNil(odd?.effort)
        XCTAssertNil(read("not json"))
    }

    func testAHookStuckInALoopIsLimitedPerSession() {
        var limiter = AgentEventLimiter(limit: 3)
        XCTAssertEqual((0..<5).map { _ in limiter.allow("a", now: 10) }, [true, true, true, false, false])
        XCTAssertTrue(limiter.allow("b", now: 10.5), "Another session has its own budget")
        XCTAssertTrue(limiter.allow("a", now: 11.1), "A new second starts a new budget")
    }

    func testTheHookCommandAlwaysExitsZeroAndSendsNothingOutsideAnAgentSession() {
        XCTAssertEqual(AgentHook.main(arguments: ["trellis-broker", "agent-hook", "done"], environment: [:]), 0)
        XCTAssertEqual(AgentHook.main(arguments: ["trellis-broker", "agent-hook"], environment: [BrokerProtocol.agentSocketVariable: "/nonexistent"]), 0)
        XCTAssertEqual(
            AgentHook.main(
                arguments: ["trellis-broker", "agent-hook", "done"],
                environment: [BrokerProtocol.agentSocketVariable: "/nonexistent/agent.sock", BrokerProtocol.agentNonceVariable: AgentHook.makeNonce()]), 0)
    }

    func testTheReceiverDeliversValidDatagramsAndDropsTheRest() throws {
        let directory = try ownerOnlyDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/" + BrokerProtocol.agentSocketName
        let queue = DispatchQueue(label: "agent-hook-test")
        let received = Box()
        let receiver = AgentHookReceiver(path: path, queue: queue) { nonce, event in received.append("\(nonce.prefix(4)) \(event)") }
        try receiver.start()
        defer { receiver.stop() }
        let nonce = "abcd" + String(repeating: "0", count: 28)
        XCTAssertTrue(AgentHook.send(try XCTUnwrap(AgentHook.encode(nonce: nonce, event: "working")), to: path))
        XCTAssertTrue(AgentHook.send(Array("not a hook".utf8), to: path))
        XCTAssertTrue(AgentHook.send(try XCTUnwrap(AgentHook.encode(nonce: nonce, event: "done")), to: path))
        let deadline = Date().addingTimeInterval(3)
        while received.values.count < 2, Date() < deadline { usleep(10_000) }
        queue.sync {}
        XCTAssertEqual(received.values, ["abcd working", "abcd done"])
        // The hook command reaches it through the session's environment.
        XCTAssertEqual(
            AgentHook.main(
                arguments: ["trellis-broker", "agent-hook", "error"],
                environment: [BrokerProtocol.agentSocketVariable: path, BrokerProtocol.agentNonceVariable: nonce]), 0)
        while received.values.count < 3, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(received.values.last, "abcd error")
    }

    func testTheReceiverRefusesAFolderOthersCanWriteAndReplacesOnlyAStaleSocket() throws {
        let open = NSTemporaryDirectory() + "trellis-agent-open-\(UUID().uuidString.prefix(8))"
        XCTAssertEqual(mkdir(open, 0o755), 0)
        defer { rmdir(open) }
        XCTAssertThrowsError(try AgentHookReceiver(path: open + "/agent.sock", queue: .main) { _, _ in }.start())

        let directory = try ownerOnlyDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let file = directory + "/" + BrokerProtocol.agentSocketName
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data("keep".utf8)))
        XCTAssertThrowsError(try AgentHookReceiver(path: file, queue: .main) { _, _ in }.start(), "A regular file is never replaced")
        XCTAssertEqual(FileManager.default.contents(atPath: file), Data("keep".utf8))
    }

    func testOldBrokersAndAppsIgnoreTheNewFields() throws {
        let login = BrokerLoginRequest(sessionID: UUID(), shell: nil, directory: nil, environment: [:], integration: nil, columns: 80, rows: 24, command: "exec claude", agentHooks: true)
        let decoded = try JSONDecoder().decode(BrokerLoginRequest.self, from: JSONEncoder().encode(login))
        XCTAssertEqual(decoded, login)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(login)) as? [String: Any])
        object.removeValue(forKey: "agentHooks")
        XCTAssertNil(try JSONDecoder().decode(BrokerLoginRequest.self, from: JSONSerialization.data(withJSONObject: object)).agentHooks)
        let event = BrokerEnvelope(requestID: nil, message: .agentEvent(sessionID: UUID(), event: "done"))
        XCTAssertEqual(try JSONDecoder().decode(BrokerEnvelope.self, from: JSONEncoder().encode(event)), event)
    }

    // MARK: FR-AR01, FR-AR03: the conversation's identifier

    func testConversationSentInItsOwnInfoDatagram() throws {
        let directory = try ownerOnlyDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/" + BrokerProtocol.agentSocketName
        let queue = DispatchQueue(label: "agent-hook-conversation-test")
        let received = Box()
        let receiver = AgentHookReceiver(path: path, queue: queue) { _, event in received.append(event) }
        try receiver.start()
        defer { receiver.stop() }
        let nonce = AgentHook.makeNonce()
        let id = "019a3c2e-7b1d-7f00-8a2b-3c4d5e6f7a8b"
        let notify = #"{"type":"agent-turn-complete","thread-id":"\#(id)","input-messages":["secret prompt"],"last-assistant-message":"secret reply"}"#
        XCTAssertEqual(
            AgentHook.main(
                arguments: ["trellis-broker", "agent-hook", "done", notify], environment: [BrokerProtocol.agentSocketVariable: path, BrokerProtocol.agentNonceVariable: nonce]),
            0)
        let deadline = Date().addingTimeInterval(3)
        while received.values.count < 2, Date() < deadline { usleep(10_000) }
        queue.sync {}
        XCTAssertEqual(received.values, ["done", "info conversation=\(id)"], "The state datagram is unchanged; the ID follows on its own")
        XCTAssertFalse(received.values.joined().contains("secret"))
        let datagram = try XCTUnwrap(AgentHook.encodeConversation(nonce: nonce, conversation: id))
        XCTAssertEqual(String(decoding: datagram, as: UTF8.self), "TRELLIS-AGENT-1 \(nonce) info conversation=\(id)")
        XCTAssertNil(AgentHook.encodeConversation(nonce: nonce, conversation: "../x"))
    }

    /// Claude Code names a session at SessionStart but writes its transcript with the first prompt: only a turn reports it.
    func testConversationIsReportedOnlyFromATurn() {
        XCTAssertEqual(AgentHook.conversationEvents, ["working", "needs-input", "done", "error"])
        for event in ["start", "end", "info"] { XCTAssertFalse(AgentHook.conversationEvents.contains(event), event) }
    }

    /// One datagram may carry settings and the conversation: the broker keeps and forwards each part on its own.
    func testCombinedInfoSplitsIntoSettingsAndConversation() {
        XCTAssertTrue(AgentHook.splitInfo("info effort=high model=x conversation=c1") == ("info effort=high model=x", "info conversation=c1"))
        XCTAssertTrue(AgentHook.splitInfo("info conversation=c1") == (nil, "info conversation=c1"))
        XCTAssertTrue(AgentHook.splitInfo("info model=x") == ("info model=x", nil))
        XCTAssertTrue(AgentHook.splitInfo("done") == (nil, nil))
    }

    /// The conversation has its own rate budget: settings repeated with every tool call never crowd it out.
    func testConversationHasItsOwnRateBudget() throws {
        let directory = try ownerOnlyDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/" + BrokerProtocol.agentSocketName
        let queue = DispatchQueue(label: "agent-hook-budget-test")
        let received = Box()
        let receiver = AgentHookReceiver(path: path, queue: queue) { _, event in received.append(event) }
        try receiver.start()
        defer { receiver.stop() }
        let nonce = AgentHook.makeNonce()
        // Linux queues only ~10 datagrams on a socket (net.unix.max_dgram_qlen): a full queue is retried at once, so the
        // whole burst still lands within one second of the limiter's window.
        func deliver(_ datagram: [UInt8]) {
            let until = Date().addingTimeInterval(0.5)
            while !AgentHook.send(datagram, to: path), Date() < until { usleep(500) }
        }
        let settings = try XCTUnwrap(AgentHook.encodeInfo(nonce: nonce, effort: "high", model: nil))
        for _ in 0..<25 { deliver(settings) }
        deliver(try XCTUnwrap(AgentHook.encodeConversation(nonce: nonce, conversation: "c1")))
        let deadline = Date().addingTimeInterval(3)
        while !received.values.contains("info conversation=c1"), Date() < deadline { usleep(10_000) }
        queue.sync {}
        XCTAssertEqual(received.values.filter { $0 == "info effort=high" }.count, 20, "Settings keep their limit")
        XCTAssertTrue(received.values.contains("info conversation=c1"), "The conversation still arrives")
    }

    func testInfoDatagramAcceptsConversationAfterModel() {
        let nonce = AgentHook.makeNonce()
        let event = AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info effort=high model=claude-opus-5-5 conversation=abc-123".utf8))?.event
        XCTAssertEqual(event, "info effort=high model=claude-opus-5-5 conversation=abc-123")
        XCTAssertEqual(event.flatMap(AgentHook.conversation(inInfoEvent:)), "abc-123")
        XCTAssertNil(AgentHook.conversation(inInfoEvent: "info model=claude-opus-5-5"))
        XCTAssertNil(AgentHook.conversation(inInfoEvent: "done"))
    }

    func testConversationReadFromClaudeSessionIdOnly() {
        func read(_ json: String) -> String? { AgentHook.conversation(from: Array(json.utf8)) }
        XCTAssertEqual(
            read(#"{"hook_event_name":"UserPromptSubmit","session_id":"5f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f","prompt":"secret","transcript_path":"/Users/me/.claude/x.jsonl"}"#), "5f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f")
        XCTAssertNil(read(#"{"transcript_path":"/x/5f1c.jsonl","conversation":"abc","sessionId":"abc"}"#), "Only session_id is read")
        XCTAssertNil(read(#"{"session_id":"../../etc"}"#), "An unsafe ID is dropped whole")
        XCTAssertNil(read(#"{"session_id":42}"#))
        let settings = AgentHook.settings(from: Array(#"{"session_id":"abc","model":"claude-opus-5-5"}"#.utf8))
        XCTAssertEqual(settings?.model, "claude-opus-5-5", "The settings are read as before")
    }

    func testSubagentHookReportsNoConversation() {
        XCTAssertNil(AgentHook.conversation(from: Array(#"{"session_id":"abc","agent_id":"sub-1","hook_event_name":"PreToolUse"}"#.utf8)))
    }

    func testCodexThreadIdReadFromNotifyArgument() {
        XCTAssertEqual(AgentHook.codexConversation(from: #"{"type":"agent-turn-complete","thread-id":"ses_01JX9ABC","cwd":"/x"}"#), "ses_01JX9ABC")
        XCTAssertNil(AgentHook.codexConversation(from: #"{"thread_id":"abc","session_id":"abc"}"#), "Only thread-id is read")
        XCTAssertNil(AgentHook.codexConversation(from: #"{"thread-id":"-rf"}"#))
        XCTAssertNil(AgentHook.codexConversation(from: "not json"))
    }

    func testOversizedNotifyArgumentIsNotRead() {
        let padding = String(repeating: "x", count: AgentHook.parseLimit)
        XCTAssertNil(AgentHook.codexConversation(from: #"{"thread-id":"abc","last-assistant-message":"\#(padding)"}"#))
    }

    /// A receiver from before FR-AR01 accepted only `effort=` and `model=` fields: it drops the ID's datagram whole.
    func testOldDecoderDropsConversationDatagram() throws {
        func oldDecode(_ text: String) -> String? {
            let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3 else { return nil }
            if parts.count == 3 { return parts[2] }
            guard parts[2] == "info", (4...5).contains(parts.count) else { return nil }
            return parts.dropFirst(3).allSatisfy { $0.hasPrefix("effort=") || $0.hasPrefix("model=") } ? parts[2...].joined(separator: " ") : nil
        }
        let nonce = AgentHook.makeNonce()
        let conversation = String(decoding: try XCTUnwrap(AgentHook.encodeConversation(nonce: nonce, conversation: "abc")), as: UTF8.self)
        XCTAssertNil(oldDecode(conversation))
        XCTAssertEqual(oldDecode(String(decoding: try XCTUnwrap(AgentHook.encode(nonce: nonce, event: "done")), as: UTF8.self)), "done")
        let attachment = BrokerAttachment(
            record: BrokerSessionRecord(sessionID: UUID(), processID: 1, running: true, waitStatus: nil), nonce: nil, passwordPrompt: false, truncated: false,
            agentConversation: "info conversation=abc")
        let decoded = try JSONDecoder().decode(BrokerAttachment.self, from: JSONEncoder().encode(attachment))
        XCTAssertEqual(decoded.agentConversation, "info conversation=abc")
    }

    private func ownerOnlyDirectory() throws -> String {
        let path = NSTemporaryDirectory() + "trellis-agent-\(UUID().uuidString.prefix(8))"
        guard mkdir(path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return path
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func append(_ value: String) { lock.withLock { items.append(value) } }
        var values: [String] { lock.withLock { items } }
    }
}
