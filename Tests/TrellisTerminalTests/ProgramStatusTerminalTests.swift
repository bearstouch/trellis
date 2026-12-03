import AppKit
import XCTest
import TrellisCore
@testable import TrellisTerminal

/// FR-PS03, FR-PS04, FR-PS08, FR-PS09: OSC 7501 through the real parser. Replies are what the transport is sent.
final class ProgramStatusTerminalTests: XCTestCase {
    @MainActor
    private func live(replay: String = "") -> (NativeTerminal, FakeKeptTransport) {
        _ = NSApplication.shared
        let native = NativeTerminal()
        let transport = FakeKeptTransport()
        XCTAssertTrue(native.adopt(BrokerAdoption(sessionID: native.sessionID, processID: 4242, exitCode: nil, nonce: nil, replay: Data(replay.utf8), transport: transport)))
        transport.sent.removeAll()
        return (native, transport)
    }

    @MainActor private func sentText(_ transport: FakeKeptTransport) -> String { String(decoding: transport.sent.reduce(Data(), +), as: UTF8.self) }

    @MainActor
    func testOSC7501ReachesHandlerWithBELAndST() throws {
        let (native, transport) = live()
        defer { native.adapter.detach() }
        var messages: [ProgramStatusMessage] = []
        native.onProgramStatus = { messages.append($0) }
        transport.onOutput?(Data("\u{1b}]7501;state=working:id=build:progress=40\u{07}\u{1b}]7501;state=clear:id=build\u{1b}\\\u{1b}]7501;state=sleeping\u{07}".utf8))
        XCTAssertEqual(messages, [.report(ProgramStatusReport(id: "build", state: .working, progress: 40)), .clear(id: "build")])
        XCTAssertFalse(try native.adapter.read(.retainedText).contains("state="), "Reports are never printed")
        XCTAssertEqual(transport.sent, [], "A report gets no reply")
    }

    @MainActor
    func testQueryRepliesWithSameTerminator() {
        let (native, transport) = live()
        defer { native.adapter.detach() }
        var messages = 0
        native.onProgramStatus = { _ in messages += 1 }
        transport.onOutput?(Data("\u{1b}]7501;?\u{07}".utf8))
        XCTAssertEqual(sentText(transport), "\u{1b}]7501;?\u{07}")
        transport.sent.removeAll()
        transport.onOutput?(Data("\u{1b}]7501;?\u{1b}\\".utf8))
        XCTAssertEqual(sentText(transport), "\u{1b}]7501;?\u{1b}\\")
        XCTAssertEqual(messages, 0, "The query isn't a record")
    }

    @MainActor
    func testQueryReplyBeforeDeviceAttributes() {
        let (native, transport) = live()
        defer { native.adapter.detach() }
        transport.onOutput?(Data("\u{1b}]7501;?\u{07}\u{1b}[c".utf8))
        let reply = sentText(transport)
        XCTAssertTrue(reply.hasPrefix("\u{1b}]7501;?\u{07}\u{1b}["), "The protocol's reply comes first, then the DA reply: \(reply.debugDescription)")
        XCTAssertTrue(reply.hasSuffix("c"))
    }

    @MainActor
    func testReplayCreatesNoRecordAndNoReply() {
        _ = NSApplication.shared
        let native = NativeTerminal()
        defer { native.adapter.detach() }
        var messages = 0, resets = 0
        native.onProgramStatus = { _ in messages += 1 }
        native.onFullReset = { resets += 1 }
        let transport = FakeKeptTransport()
        let replay = "\u{1b}]7501;state=blocked:kind=permission\u{07}\u{1b}]7501;?\u{07}\u{1b}]7501;state=clear\u{07}\u{1b}c"
        XCTAssertTrue(native.adopt(BrokerAdoption(sessionID: native.sessionID, processID: 7, exitCode: nil, nonce: nil, replay: Data(replay.utf8), transport: transport)))
        XCTAssertEqual(transport.sent, [], "No reply to a replayed query")
        XCTAssertEqual([messages, resets], [0, 0])
        native.showRestoredOutput("\u{1b}]7501;state=error\u{07}", savedAt: Date())
        XCTAssertEqual(messages, 0)
    }

    @MainActor
    func testRISClearsRecordsDECSTRDoesNot() {
        let (native, transport) = live()
        defer { native.adapter.detach() }
        var records = PaneProgramStatus()
        native.onProgramStatus = { records.apply($0, at: Date()) }
        native.onFullReset = { records.reset() }
        transport.onOutput?(Data("\u{1b}]7501;state=done\u{07}\u{1b}[!p".utf8))
        XCTAssertEqual(records.shown?.state, .done, "A soft reset keeps the record")
        transport.onOutput?(Data("\u{1b}c".utf8))
        XCTAssertTrue(records.isEmpty, "A full reset removes it")
    }

    @MainActor
    func testRemotePassiveMarkExpiresWorking() {
        _ = NSApplication.shared
        let remote = NativeTerminal()
        defer { remote.adapter.detach() }
        remote.observeRemoteShellMarks()
        var records = PaneProgramStatus()
        remote.onProgramStatus = { records.apply($0, at: Date()) }
        remote.onShellIntegrationEvent = { if case .promptStart = $0 { records.promptStarted() } }
        remote.adapter.receive(Data("\u{1b}]7501;state=working\u{07}\u{1b}]7501;state=done:id=t\u{07}".utf8))
        XCTAssertEqual(records.shown?.state, .working, "An SSH pane's program reports too (FR-PS09)")
        remote.adapter.receive(Data("\u{1b}]133;A\u{07}".utf8))
        XCTAssertEqual(records.shown?.state, .done, "The passive prompt mark ends working; done stays")
    }

    @MainActor
    func testReplayEndingInsideASequenceKeepsItsTailReplayed() {
        let (native, transport) = live(replay: "\u{1b}]7501;state=blo")
        defer { native.adapter.detach() }
        var messages: [ProgramStatusMessage] = []
        native.onProgramStatus = { messages.append($0) }
        transport.onOutput?(Data("cked:kind=permission\u{07}\u{1b}]7501;?\u{07}\u{1b}]7501;state=done\u{07}".utf8))
        XCTAssertEqual(messages, [.report(ProgramStatusReport(state: .done))], "The replay's tail is still replayed; what follows is live")
        XCTAssertEqual(String(decoding: transport.sent.reduce(Data(), +), as: UTF8.self), "\u{1b}]7501;?\u{07}", "The live query is answered")
    }
}
