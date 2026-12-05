import XCTest

@testable import TrellisCore

/// FR-AR02, FR-AR03, FR-AR07, FR-AR11: each agent pane's conversation ID, and that its file fails safe.
final class AgentConversationStoreTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private var scratch: URL!
    private let clock = Clock()
    private let pane = UUID(), other = UUID(), host = UUID()

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-ac-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: scratch) }

    private var file: URL { scratch.appendingPathComponent(AgentConversationStore.fileName) }
    private var backup: URL { scratch.appendingPathComponent(AgentConversationStore.backupName) }

    /// Writes only on `flush()`, unless a test passes its own `sleep`.
    private func makeStore(sleep: @escaping @Sendable (TimeInterval) async -> Void = { _ in try? await Task.sleep(for: .seconds(3600)) }) -> AgentConversationStore {
        let clock = clock
        return AgentConversationStore(stateDirectory: scratch, now: { clock.now }, sleep: sleep)
    }

    private func entryJSON(pane: UUID, id: String, machine: String = "local", agent: String = "trellis-claude-code", at time: String = "2027-01-01T00:00:00Z") -> String {
        #"{"paneId":"\#(pane.uuidString)","agentId":"\#(agent)","machine":"\#(machine)","conversationId":"\#(id)","reportedAt":"\#(time)"}"#
    }

    func testLatestReportWins() async {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "first")
        clock.now += 10
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "after-clear")
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "../../x")
        let entry = await store.entry(paneID: pane)
        XCTAssertEqual(entry?.conversationID, "after-clear", "An invalid report leaves the ID it had")
        XCTAssertEqual(entry?.reportedAt, clock.now)
        let refused = await store.record(paneID: other, agentID: "Bad ID", machine: .local, conversationID: "abc")
        XCTAssertNil(refused)
    }

    func testEntriesSurviveReload() async throws {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "conv-a")
        await store.record(paneID: other, agentID: "trellis-codex", machine: .host(host), conversationID: "conv-b")
        await store.flush()
        let reloaded = await makeStore().all()
        XCTAssertEqual(reloaded[pane]?.conversationID, "conv-a")
        XCTAssertEqual(reloaded[pane]?.target, .local)
        XCTAssertEqual(reloaded[other]?.target, .host(host))
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(#""schemaVersion" : 1"#))
        XCTAssertFalse(text.contains("autoResumeBlocked"), "Written only when set")
    }

    func testFileIsOwnerOnlyAndAtomic() async throws {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "one")
        await store.flush()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "two")
        await store.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(try String(contentsOf: backup, encoding: .utf8).contains("one"), "The previous version is kept as the backup")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testCorruptFileSetAsideReadsEmpty() async throws {
        try Data("{not json".utf8).write(to: file)
        let store = makeStore()
        let all = await store.all()
        XCTAssertTrue(all.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("agent-conversations.unreadable.") && $0.hasSuffix(".json") })
        XCTAssertFalse(names.contains(AgentConversationStore.fileName))
    }

    func testNewerVersionNeverOverwritten() async throws {
        let newer = Data(#"{"schemaVersion":2,"entries":[],"future":true}"#.utf8)
        try newer.write(to: file)
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "abc")
        let kept = await store.entry(paneID: pane)?.conversationID
        XCTAssertEqual(kept, "abc", "Usable until quit")
        await store.flush()
        XCTAssertEqual(try Data(contentsOf: file), newer)
    }

    func testWritesBatchedEveryTwoSeconds() async throws {
        let (delays, continuation) = AsyncStream<TimeInterval>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let store = makeStore(sleep: { seconds in
            continuation.yield(seconds)
            for await _ in gate.stream { return }
        })
        for index in 0..<5 { await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "c\(index)") }
        var iterator = delays.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, AgentConversationStore.saveDelay)
        XCTAssertEqual(AgentConversationStore.saveDelay, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Nothing is written before the delay")
        gate.continuation.yield()
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("c4"), "Five reports, one write with the latest")
    }

    func testClosingPaneRemovesEntry() async {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "a")
        await store.record(paneID: other, agentID: "trellis-claude-code", machine: .local, conversationID: "b")
        await store.remove(paneIDs: [pane])
        await store.retain(panes: [other])
        await store.flush()
        let reloaded = await makeStore().all()
        XCTAssertEqual(Set(reloaded.keys), [other])
        let pruned = await makeStore().retain(panes: [])
        XCTAssertTrue(pruned.isEmpty, "A store that hasn't read its file yet still drops the panes that are gone")
        let stillThere = await makeStore().entry(paneID: other)
        XCTAssertNotNil(stillThere, "Retaining writes only after the delay or at quit")
    }

    func testDeletedHostRemovesEntries() async {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .host(host), conversationID: "a")
        await store.record(paneID: other, agentID: "trellis-claude-code", machine: .local, conversationID: "b")
        let kept = await store.retain(hosts: [])
        XCTAssertEqual(Set(kept.keys), [other], "This Mac's entries stay")
    }

    func testEvictsLeastRecentPast500() async {
        let store = makeStore()
        let first = UUID()
        await store.record(paneID: first, agentID: "trellis-claude-code", machine: .local, conversationID: "oldest")
        for index in 0..<AgentConversationStore.capacity {
            clock.now += 1
            await store.record(paneID: UUID(), agentID: "trellis-claude-code", machine: .local, conversationID: "c\(index)")
        }
        let all = await store.all()
        XCTAssertEqual(all.count, AgentConversationStore.capacity)
        XCTAssertNil(all[first])
    }

    func testInvalidIdInFileDropped() async throws {
        let entries = [
            entryJSON(pane: pane, id: "good-1"), entryJSON(pane: other, id: "-rf"), entryJSON(pane: UUID(), id: "a b"), entryJSON(pane: UUID(), id: "ok", machine: "elsewhere"),
            entryJSON(pane: UUID(), id: "ok", agent: "../x")
        ]
        try Data(#"{"schemaVersion":1,"entries":[\#(entries.joined(separator: ","))]}"#.utf8).write(to: file)
        let all = await makeStore().all()
        XCTAssertEqual(Array(all.keys), [pane])
    }

    func testAutoResumeBlockIsKeptForTheSameConversationOnly() async {
        let store = makeStore()
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "a")
        await store.setAutoResumeBlocked(paneID: pane, true)
        await store.flush()
        let blockedAfterReload = await makeStore().entry(paneID: pane)?.autoResumeBlocked
        XCTAssertEqual(blockedAfterReload, true, "Kept across launches")
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "a")
        let sameConversation = await store.entry(paneID: pane)?.autoResumeBlocked
        XCTAssertEqual(sameConversation, true)
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "b")
        let newConversation = await store.entry(paneID: pane)?.autoResumeBlocked
        XCTAssertEqual(newConversation, false, "A new conversation gets a new chance")
    }

    func testWithoutAStateDirectoryNothingIsWritten() async {
        let store = AgentConversationStore(stateDirectory: nil)
        await store.record(paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "a")
        await store.flush()
        let inMemory = await store.entry(paneID: pane)?.conversationID
        XCTAssertEqual(inMemory, "a")
    }

    /// The same list `AgentHookReviewTests` checks the broker's rule against.
    func testCoreAndBrokerAgreeOnWhatIsAConversationID() {
        let rejected = ["", "../../x", "-rf", ".hidden", "a b", "a\u{0}b", "a\u{7}b", "a\nb", "a/b", "a;b", "a$b", "é", "a=b", String(repeating: "a", count: 129)]
        let accepted = ["ses_01JX9ABCDEF", "5f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f", "a", "A.b_c-1", String(repeating: "a", count: 128)]
        for value in rejected { XCTAssertFalse(AgentConversationID.isValid(value), value.debugDescription) }
        for value in accepted { XCTAssertTrue(AgentConversationID.isValid(value), value) }
        XCTAssertEqual(AgentConversationID.fromInfoEvent("info conversation=abc"), "abc")
        XCTAssertEqual(AgentConversationID.fromInfoEvent("info model=x conversation=abc"), "abc")
        XCTAssertNil(AgentConversationID.fromInfoEvent("info model=x"))
        XCTAssertNil(AgentConversationID.fromInfoEvent("done"))
        XCTAssertNil(AgentConversationID.fromInfoEvent("info conversation=-rf"))
    }
}
