import Foundation
import XCTest

@testable import TrellisLink

/// **Try the Demo**: the demo Mac answers the calls the app makes with sample data the phone's own model and splicer read,
/// and answers, typing and the stale-answer check behave as with a real Mac.
final class DemoMacTests: XCTestCase {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [LinkJSON] = []
        func append(_ item: LinkJSON) { lock.withLock { items.append(item) } }
        var all: [LinkJSON] { lock.withLock { items } }
        func of(_ type: String) -> [LinkJSON] { all.filter { $0["type"]?.string == type } }
    }

    /// Sleeps wait until released, so each test says when an agent finishes.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var open = false
        func wait() async {
            await withCheckedContinuation { continuation in
                let resume = lock.withLock { () -> Bool in
                    if open { return true }
                    waiting.append(continuation); return false
                }
                if resume { continuation.resume() }
            }
        }
        func release() {
            let all = lock.withLock {
                open = true; defer { waiting = [] }; return waiting
            }
            for continuation in all { continuation.resume() }
        }
    }

    private func demo(_ gate: Gate = Gate()) async -> (DemoMac, Events) {
        let events = Events()
        let demo = DemoMac(sleep: { _ in await gate.wait() })
        await demo.onEvent { events.append($0) }
        return (demo, events)
    }

    private func model(_ demo: DemoMac) async throws -> MobileWorkspace {
        let workspace = try await demo.call("workspace.get")
        let agents = try await demo.call("agent.list")
        let grant = try await demo.call("grant.get")
        return MobileWorkspace(workspace: workspace, agents: agents, grant: grant["grant"])
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testTheWorkspaceReadsAsAMacsWouldWithAnAgentThatNeedsYou() async throws {
        let (demo, _) = await demo()
        let model = try await model(demo)
        XCTAssertEqual(model.spaces.map(\.name), ["api-server", "web"])
        XCTAssertEqual(model.needsYou.map(\.id), ["p1"])
        XCTAssertEqual(model.pane("p1")?.agent?.name, "Claude Code")
        XCTAssertEqual(model.pane("p3")?.agent?.phase, .working)
        XCTAssertTrue(model.spaces[0].tabs[0].isSplit)
        XCTAssertEqual(model.permissions, MobileWorkspace.Permissions(capabilities: ["session.output.read", "agent.respond", "session.input"]))
        XCTAssertNotNil(model.pane("p1")?.agent?.stateSince, "answers can name the prompt")
    }

    func testTypingInAShellIsEchoedAndJoinsTheRepaintExactly() async throws {
        let (demo, events) = await demo()
        let session = DemoMac.zsh.uuidString
        let attached = try await demo.call("session.attachMirror", ["id": .string(session)])
        let repaint = try XCTUnwrap(attached["repaint"]?.string.flatMap { Data(base64Encoded: $0) })
        var splicer = MirrorSplicer()
        var screen = [UInt8](repaint)
        XCTAssertEqual(splicer.attached(cursor: try XCTUnwrap(attached["cursor"]?.string)), [])
        _ = try await demo.callIdempotent("session.sendInput", MobileAction.input(session: session, bytes: Array("lsx".utf8) + [0x7F, 0x0D]))
        for event in events.of("session.output") {
            for step in splicer.output(event["data"] ?? .null) {
                guard case .write(let bytes, _) = step else { return XCTFail("the demo's output must join without a gap: \(step)") }
                screen += bytes
            }
        }
        let text = String(decoding: screen, as: UTF8.self)
        XCTAssertTrue(text.contains("lsx\u{8} \u{8}\r\nls: this is the demo. Pair your Mac to run commands on it."), text)
        XCTAssertTrue(text.hasSuffix(DemoMac.prompt))
    }

    /// FR-MC21: the demo's scripted sessions keep their width; asking for the phone's grid answers so, as a Mac would.
    func testTheDemoKeepsItsOwnSizeWhenAskedForThePhones() async throws {
        let (demo, _) = await demo()
        let size: LinkJSON = .object(["columns": .number(40), "rows": .number(12)])
        let answer = try await demo.call("session.setViewSize", ["id": .string(DemoMac.zsh.uuidString), "size": size])
        let attached = try await demo.call("session.attachMirror", ["id": .string(DemoMac.zsh.uuidString)])
        XCTAssertEqual(answer["columns"], attached["columns"])
        XCTAssertEqual(answer["sizedFor"], .null)
    }

    func testApproveWorksThenFinishes() async throws {
        let gate = Gate()
        let (demo, events) = await demo(gate)
        let before = try await model(demo)
        let since = try XCTUnwrap(before.pane("p1")?.agent?.stateSince)
        let answer = try await demo.call("agent.respond", MobileAction.respond(session: DemoMac.claude.uuidString, .approve, stateSince: since))
        XCTAssertNotNil(answer["acceptedBytes"])
        XCTAssertEqual(events.of("agent.state").last?["data"]?["state"]?.string, "working")
        gate.release()
        let done = await eventually { events.of("agent.state").last?["data"]?["state"]?.string == "done" }
        XCTAssertTrue(done)
        let model = try await model(demo)
        XCTAssertEqual(model.pane("p1")?.agent?.phase, .done)
        XCTAssertTrue(model.needsYou.isEmpty)
    }

    func testAStaleAnswerIsRefusedAsOnAMac() async throws {
        let (demo, events) = await demo()
        let before = try await model(demo)
        let first = try XCTUnwrap(before.pane("p1")?.agent?.stateSince)
        // Reject asks again: a newer prompt in the same state.
        _ = try await demo.call("agent.respond", MobileAction.respond(session: DemoMac.claude.uuidString, .reject, stateSince: first))
        XCTAssertEqual(events.of("agent.state").last?["data"]?["state"]?.string, "needsInput")
        let outputBefore = events.of("session.output").count
        do {
            _ = try await demo.call("agent.respond", MobileAction.respond(session: DemoMac.claude.uuidString, .approve, stateSince: first))
            XCTFail("an answer to the older prompt went through")
        } catch {
            guard case .server(let code, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, "INVALID_STATE")
        }
        XCTAssertEqual(events.of("session.output").count, outputBefore, "nothing was written")
        // A shell has no agent to answer.
        do {
            _ = try await demo.call("agent.respond", MobileAction.respond(session: DemoMac.zsh.uuidString, .approve))
            XCTFail("a shell took an answer")
        } catch { XCTAssertEqual(MobileAction.failure(error, answering: true), .promptChanged) }
    }

    func testAReplyTypedInTheComposerAnswersTheAgent() async throws {
        let (demo, events) = await demo()
        let session = DemoMac.claude.uuidString
        _ = try await demo.callIdempotent("session.sendInput", MobileAction.composer(session: session, text: "use cursor pagination"))
        _ = try await demo.callIdempotent("session.sendInput", MobileAction.input(session: session, bytes: TerminalKey.enter.bytes(applicationCursor: false)))
        XCTAssertEqual(events.of("agent.state").last?["data"]?["state"]?.string, "working")
    }

    func testTheBackgroundAgentFinishesOnce() async throws {
        let gate = Gate()
        let (demo, events) = await demo(gate)
        await demo.start()
        await demo.start()
        gate.release()
        let done = await eventually { !events.of("agent.state").isEmpty }
        XCTAssertTrue(done)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(events.of("agent.state").map { $0["data"]?["paneId"]?.string }, ["p3"])
        let after = try await model(demo)
        XCTAssertEqual(after.pane("p3")?.agent?.phase, .done)
    }

    func testUnknownSessionsAndMethodsAreRefused() async {
        let (demo, _) = await demo()
        do {
            _ = try await demo.call("session.attachMirror", ["id": .string(UUID().uuidString)])
            XCTFail("attached to a session the demo doesn't have")
        } catch { XCTAssertEqual(MobileAction.failure(error, answering: false), .sessionEnded) }
        do {
            _ = try await demo.call("space.create")
            XCTFail("the demo did something it doesn't do")
        } catch {}
    }
}
