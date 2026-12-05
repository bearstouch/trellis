#if canImport(Darwin)
    // The app-side `BrokerConnection` runs on the main actor; the remote paths are covered portably by BrokerBridgeTests.
    import Darwin
    import Foundation
    import XCTest
    @testable import TrellisBroker

    /// Drives the built `trellis-broker`, detached as the app starts it. The test runner stands in for the app.
    @MainActor
    final class BrokerEndToEndTests: XCTestCase {
        private var launchers: [BrokerLauncher] = []
        private var connections: [BrokerConnection] = []

        private func launcher(client: String? = nil, idleExit: Int = 5) throws -> BrokerLauncher {
            let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent(BrokerProtocol.helperName).path
            guard FileManager.default.isExecutableFile(atPath: helper) else { throw XCTSkip("Run `swift build` first to build \(BrokerProtocol.helperName).") }
            let state = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-broker-state-\(UUID())")
            let me = try XCTUnwrap(BrokerLauncher.currentExecutable())
            let launcher = BrokerLauncher(stateDirectory: state, helperPath: helper, clientPath: client ?? me, idleExit: idleExit)
            launchers.append(launcher)
            return launcher
        }

        override func tearDown() async throws {
            // Never leave a broker or its sessions behind: a broker refuses a second client, so stop it through ours first.
            for connection in connections where connection.isOpen { connection.sendStopAll() }
            try? await Task.sleep(for: .milliseconds(100))
            connections.forEach { $0.close() }
            connections = []
            for launcher in launchers {
                if let path = launcher.discovery()?.socketPath, let connection = try? BrokerConnection.connect(socketPath: path, brokerExecutable: launcher.helperPath) {
                    connection.sendStopAll()
                    try? await Task.sleep(for: .milliseconds(100))
                    connection.close()
                }
                try? FileManager.default.removeItem(at: launcher.stateDirectory)
            }
            launchers = []
        }

        private func connect(_ launcher: BrokerLauncher, socket: String) async throws -> BrokerConnection {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                // A just-closed client may not have been noticed yet; the broker then refuses as busy.
                if let connection = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath), (try? await connection.hello()) != nil {
                    connections.append(connection)
                    return connection
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw BrokerClientError.timedOut
        }

        private func start(_ launcher: BrokerLauncher) async throws -> (String, BrokerConnection) {
            let socket = try launcher.spawn()
            launcher.publish(socketPath: socket)
            return (socket, try await connect(launcher, socket: socket))
        }

        private func spawn(_ connection: BrokerConnection, _ script: String, sink: Sink) async throws -> UUID {
            let id = UUID()
            connection.register(sink, sessionID: id)
            let reply = try await connection.request(
                .spawn(BrokerSpawnRequest(sessionID: id, executable: "/bin/sh", arguments: ["/bin/sh", "-c", script], environment: ["PATH=/usr/bin:/bin"], directory: "/", columns: 80, rows: 24)))
            guard case .spawned(_, let pid) = reply else { XCTFail("\(reply)"); return id }
            XCTAssertGreaterThan(pid, 0)
            return id
        }

        private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                guard Date() < deadline else { XCTFail("Timed out"); return }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func testSessionSurvivesDisconnectThenReplaysAndTakesInput() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            let sink = Sink()
            let id = try await spawn(first, "printf 'ready\\n'; read line; printf 'got:%s\\n' \"$line\"; exec sleep 600", sink: sink)
            try await waitFor { sink.text.contains("ready") }
            first.close()

            let second = try await connect(launcher, socket: socket)
            guard case .sessions(let records) = try await second.request(.list) else { return XCTFail("No listing") }
            XCTAssertEqual(records.map(\.sessionID), [id])
            XCTAssertEqual(records.first?.running, true)
            let adopted = Sink()
            second.register(adopted, sessionID: id)
            guard case .attached(let attachment) = try await second.request(.attach(sessionID: id, columns: 100, rows: 30)) else { return XCTFail("Not attached") }
            XCTAssertTrue(attachment.record.running)
            XCTAssertTrue(String(decoding: adopted.replay, as: UTF8.self).contains("ready"), "Output from before the disconnect is replayed")
            try second.sendInput(Data("hello\n".utf8), sessionID: id)
            try await waitFor { adopted.text.contains("got:hello") }

            let r1 = try await second.request(.signal(sessionID: id, signal: SIGHUP))

            XCTAssertEqual(r1, .ok)
            try await waitFor { adopted.exit != nil }
            XCTAssertEqual(adopted.exit.map(BrokerSessionRecord.exitCode), 128 + SIGHUP)
            let r2 = try await second.request(.release(sessionID: id))

            XCTAssertEqual(r2, .ok)
            guard case .sessions(let after) = try await second.request(.list) else { return XCTFail("No listing") }
            XCTAssertTrue(after.isEmpty)
        }

        /// FR-AG08: a session's own `agent-hook` reaches the app, only for its nonce, and a re-attach gets the last event.
        func testAgentHooksReachTheAppThroughTheBrokerAndSurviveReattach() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            var events: [(UUID, String)] = []
            first.onAgentEvent = { events.append(($0, $1)) }
            let agentSocket = BrokerFiles.parent(socket) + "/" + BrokerProtocol.agentSocketName
            let nonce = AgentHook.makeNonce(), other = AgentHook.makeNonce()
            let id = UUID()
            let sink = Sink()
            first.register(sink, sessionID: id)
            let script = """
                "$HELPER" agent-hook working; TRELLIS_AGENT_NONCE=\(other) "$HELPER" agent-hook error; printf 'sent\\n'; exec sleep 600
                """
            let reply = try await first.request(
                .spawn(
                    BrokerSpawnRequest(
                        sessionID: id, executable: "/bin/sh", arguments: ["/bin/sh", "-c", script],
                        environment: [
                            "PATH=/usr/bin:/bin", "HELPER=\(launcher.helperPath)", "\(BrokerProtocol.agentSocketVariable)=\(agentSocket)",
                            "\(BrokerProtocol.agentNonceVariable)=\(nonce)"
                        ], directory: "/", columns: 80, rows: 24)))
            guard case .spawned = reply else { return XCTFail("\(reply)") }
            try await waitFor { sink.text.contains("sent") && !events.isEmpty }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(events.map(\.0), [id], "Another nonce names no session")
            XCTAssertEqual(events.map(\.1), ["working"])
            first.close()

            let second = try await connect(launcher, socket: socket)
            let adopted = Sink()
            second.register(adopted, sessionID: id)
            guard case .attached(let attachment) = try await second.request(.attach(sessionID: id, columns: 80, rows: 24)) else { return XCTFail("No attach") }
            XCTAssertEqual(attachment.agentEvent, "working")
        }

        /// FR-AG19: the model and effort in a hook's payload reach the app once per change, beside the state, and a
        /// re-attach gets the last ones; a subagent's payload says nothing.
        func testAgentSettingsReachTheAppOncePerChangeAndSurviveReattach() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            var events: [String] = []
            first.onAgentEvent = { events.append($1) }
            let agentSocket = BrokerFiles.parent(socket) + "/" + BrokerProtocol.agentSocketName
            let id = UUID()
            let sink = Sink()
            first.register(sink, sessionID: id)
            let script = """
                printf '%s' '{"model":"claude-opus-5-5","prompt":"secret"}' | "$HELPER" agent-hook start
                printf '%s' '{"effort":{"level":"high"}}' | "$HELPER" agent-hook working
                printf '%s' '{"effort":{"level":"high"}}' | "$HELPER" agent-hook working
                printf '%s' '{"agent_id":"a1","effort":{"level":"low"}}' | "$HELPER" agent-hook working
                printf '%s' '{"to_model":"claude-sonnet-5-5"}' | "$HELPER" agent-hook info
                printf '%s' '{}' | "$HELPER" agent-hook end
                printf '%s' '{"model":"claude-sonnet-5-5"}' | "$HELPER" agent-hook start
                printf 'sent\n'; exec sleep 600
                """
            let reply = try await first.request(
                .spawn(
                    BrokerSpawnRequest(
                        sessionID: id, executable: "/bin/sh", arguments: ["/bin/sh", "-c", script],
                        environment: [
                            "PATH=/usr/bin:/bin", "HELPER=\(launcher.helperPath)", "\(BrokerProtocol.agentSocketVariable)=\(agentSocket)",
                            "\(BrokerProtocol.agentNonceVariable)=\(AgentHook.makeNonce())"
                        ], directory: "/", columns: 80, rows: 24)))
            guard case .spawned = reply else { return XCTFail("\(reply)") }
            try await waitFor { sink.text.contains("sent") && events.count >= 10 }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(
                events,
                [
                    "start", "info model=claude-opus-5-5", "working", "info effort=high", "working", "working",
                    "info model=claude-sonnet-5-5", "end", "start", "info model=claude-sonnet-5-5"
                ], "A new run's settings reach the app even when they repeat the last run's")
            first.close()

            let second = try await connect(launcher, socket: socket)
            second.register(Sink(), sessionID: id)
            guard case .attached(let attachment) = try await second.request(.attach(sessionID: id, columns: 80, rows: 24)) else { return XCTFail("No attach") }
            XCTAssertEqual(attachment.agentEvent, "start", "Settings never replace the state")
            XCTAssertEqual(attachment.agentInfo, "info model=claude-sonnet-5-5")
        }

        /// FR-AR01: the conversation reaches the app once per change, apart from the settings, and a re-attach gets it even
        /// when a model report came after it; a subagent's payload names none.
        func testConversationSurvivesReattachAfterLaterModelInfo() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            var events: [String] = []
            first.onAgentEvent = { events.append($1) }
            let agentSocket = BrokerFiles.parent(socket) + "/" + BrokerProtocol.agentSocketName
            let id = UUID()
            let sink = Sink()
            first.register(sink, sessionID: id)
            let script = """
                printf '%s' '{"session_id":"conv-1","prompt":"secret"}' | "$HELPER" agent-hook start
                printf '%s' '{"session_id":"conv-1"}' | "$HELPER" agent-hook working
                printf '%s' '{"session_id":"sub","agent_id":"a1"}' | "$HELPER" agent-hook working
                printf '%s' '{"session_id":"conv-2"}' | "$HELPER" agent-hook start
                printf '%s' '{"session_id":"conv-2"}' | "$HELPER" agent-hook working
                printf '%s' '{"to_model":"claude-sonnet-5-5","session_id":"conv-3"}' | "$HELPER" agent-hook info
                printf 'sent\n'; exec sleep 600
                """
            let reply = try await first.request(
                .spawn(
                    BrokerSpawnRequest(
                        sessionID: id, executable: "/bin/sh", arguments: ["/bin/sh", "-c", script],
                        environment: [
                            "PATH=/usr/bin:/bin", "HELPER=\(launcher.helperPath)", "\(BrokerProtocol.agentSocketVariable)=\(agentSocket)",
                            "\(BrokerProtocol.agentNonceVariable)=\(AgentHook.makeNonce())"
                        ], directory: "/", columns: 80, rows: 24)))
            guard case .spawned = reply else { return XCTFail("\(reply)") }
            try await waitFor { sink.text.contains("sent") && events.count >= 8 }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(
                events, ["start", "working", "info conversation=conv-1", "working", "start", "working", "info conversation=conv-2", "info model=claude-sonnet-5-5"],
                "Only a turn names the conversation (a start or model switch may name one with no transcript yet); a repeated ID is sent once; a subagent's names none")
            first.close()

            let second = try await connect(launcher, socket: socket)
            second.register(Sink(), sessionID: id)
            guard case .attached(let attachment) = try await second.request(.attach(sessionID: id, columns: 80, rows: 24)) else { return XCTFail("No attach") }
            XCTAssertEqual(attachment.agentInfo, "info model=claude-sonnet-5-5")
            XCTAssertEqual(attachment.agentConversation, "info conversation=conv-2", "A later model report never hides the conversation")
        }

        func testInputOverTheLimitIsReportedNotDroppedSilently() async throws {
            let launcher = try launcher()
            let (_, connection) = try await start(launcher)
            let sink = Sink()
            // A program that never reads: input piles up in the broker. Raw mode, because a canonical-mode tty discards a line
            // past its buffer instead of blocking the writer, and then whether a backlog builds depends on timing (CI lost it).
            let id = try await spawn(connection, "stty raw -echo; printf 'ready\\n'; exec sleep 600", sink: sink)
            try await waitFor { sink.text.contains("ready") }
            let chunk = Data(repeating: UInt8(ascii: "x"), count: 512 * 1024)
            for _ in 0..<4 { try connection.sendInput(chunk, sessionID: id) }
            try await waitFor { sink.rejected > 0 }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(sink.rejected, 1, "One report per overflow, not one per chunk")
        }

        func testAClientThatDidNotAskIsNeverSentInputRejected() async throws {
            let launcher = try launcher()
            let socket = try launcher.spawn()
            launcher.publish(socketPath: socket)
            // An older app: its hello lists no features, and it would drop the connection on an event it can't decode.
            var connection: BrokerConnection?
            let deadline = Date().addingTimeInterval(3)
            while connection == nil, Date() < deadline {
                if let candidate = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath),
                    case .welcome? = try? await candidate.request(.hello(protocolVersion: 1))
                {
                    connection = candidate
                } else {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let old = try XCTUnwrap(connection)
            connections.append(old)
            let sink = Sink()
            let id = try await spawn(old, "printf 'ready\\n'; exec sleep 600", sink: sink)
            try await waitFor { sink.text.contains("ready") }
            for _ in 0..<4 { try old.sendInput(Data(repeating: UInt8(ascii: "x"), count: 512 * 1024), sessionID: id) }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(sink.rejected, 0)
            XCTAssertTrue(old.isOpen, "The connection stays up")
            XCTAssertFalse(sink.disconnected)
        }

        func testAnInputTooLargeForTheOutboxSendsNothing() async throws {
            let launcher = try launcher()
            let (_, connection) = try await start(launcher)
            let sink = Sink()
            let id = try await spawn(connection, "exec sleep 600", sink: sink)
            XCTAssertThrowsError(try connection.sendInput(Data(count: BrokerConnection.outboxLimit + 1), sessionID: id)) {
                XCTAssertEqual($0 as? BrokerClientError, .queueFull)
            }
            // Nothing was queued, so a normal input still fits whole.
            XCTAssertNoThrow(try connection.sendInput(Data(count: BrokerConnection.outboxLimit / 2), sessionID: id))
        }

        func testExitStatusIsReportedAndRefusedSignalsAreNotSent() async throws {
            let launcher = try launcher()
            let (_, connection) = try await start(launcher)
            let sink = Sink()
            let id = try await spawn(connection, "exit 3", sink: sink)
            try await waitFor { sink.exit != nil }
            XCTAssertEqual(sink.exit.map(BrokerSessionRecord.exitCode), 3)
            let r3 = try await connection.request(.signal(sessionID: id, signal: SIGHUP))

            XCTAssertEqual(r3, .failed(code: "SIGNAL_REFUSED", errno: 0), "An ended session's PID is never signalled")
            let other = try await spawn(connection, "exec sleep 600", sink: Sink())
            let r4 = try await connection.request(.signal(sessionID: other, signal: SIGSTOP))

            XCTAssertEqual(r4, .failed(code: "SIGNAL_REFUSED", errno: 0))
            let r5 = try await connection.request(.release(sessionID: other))

            XCTAssertEqual(r5, .failed(code: "SESSION_RUNNING", errno: 0))
        }

        /// Review: the app reads one chunk at a time (bounded UI backlog); a large burst must still arrive whole and in order.
        func testLargeOutputArrivesWholeWithOneReadInFlight() async throws {
            let launcher = try launcher()
            let (_, connection) = try await start(launcher)
            let sink = Sink()
            _ = try await spawn(connection, "stty -opost; head -c 3000000 /dev/zero | tr '\\0' a; printf END", sink: sink)
            try await waitFor(20) { sink.output.count >= 3_000_003 }
            XCTAssertEqual(sink.output.count, 3_000_003)
            XCTAssertTrue(sink.text.hasSuffix("aEND"))
        }

        func testOnlyTheNamedClientMayConnect() async throws {
            let launcher = try launcher(client: "/usr/bin/true")
            let socket = try launcher.spawn()
            let deadline = Date().addingTimeInterval(3)
            var refused = false
            while Date() < deadline, !refused {
                if let connection = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath) {
                    do { try await connection.hello() } catch { refused = true }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(refused, "A peer that isn't the --client executable is disconnected before any request")
            // The broker has no session and no client, so it exits by itself.
            try await waitFor(10) { !FileManager.default.fileExists(atPath: socket) }
        }

        func testTheAppRefusesAListenerThatIsNotTheBroker() throws {
            let launcher = try launcher()
            XCTAssertThrowsError(try BrokerConnection.connect(socketPath: "/nonexistent/s", brokerExecutable: launcher.helperPath)) {
                XCTAssertEqual($0 as? BrokerClientError, .unavailable)
            }
        }

        private func record(_ connection: BrokerConnection, _ id: UUID) async throws -> BrokerSessionRecord? {
            guard case .sessions(let records) = try await connection.request(.list) else { XCTFail("No listing"); return nil }
            return records.first { $0.sessionID == id }
        }

        /// FR-R08: only a session nobody shows that prints nothing is ended; one that ignores the hangup is killed.
        func testAnUnattachedSilentSessionIsEndedAfterTheConfiguredTime() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            XCTAssertEqual(first.protocolVersion, BrokerProtocol.version)
            XCTAssertTrue(first.configure(sessionIdleTimeout: 1))
            let sink = Sink()
            let quiet = try await spawn(first, "printf 'ready\\n'; exec sleep 600", sink: sink)
            let chatty = try await spawn(first, "while :; do printf 'tick\\n'; sleep 0.2; done", sink: Sink())
            let stubborn = try await spawn(first, "trap '' HUP; printf 'ready\\n'; while :; do sleep 600; done", sink: Sink())
            try await waitFor { sink.text.contains("ready") }
            try await Task.sleep(for: .milliseconds(2500))
            for id in [quiet, chatty, stubborn] {
                let shown = try await record(first, id)
                XCTAssertEqual(shown?.running, true, "A session shown in a pane is never ended, however quiet")
            }
            first.close()

            let second = try await connect(launcher, socket: socket)
            var ended: [UUID: Int32] = [:]
            let deadline = Date().addingTimeInterval(10)
            while ended.count < 2, Date() < deadline {
                for id in [quiet, stubborn] {
                    if let found = try await record(second, id), !found.running { ended[id] = found.exitCode }
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(ended[quiet], 128 + SIGHUP)
            XCTAssertEqual(ended[stubborn], 128 + SIGKILL, "Ignoring the hangup doesn't keep it")
            let printing = try await record(second, chatty)
            XCTAssertEqual(printing?.running, true, "Output keeps a session")
        }

        /// A limit set on connecting must not end a session that was already silent for longer before its pane attaches.
        func testAChangedTimeoutCountsFromTheChange() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            let sink = Sink()
            let id = try await spawn(first, "printf 'ready\\n'; exec sleep 600", sink: sink)
            try await waitFor { sink.text.contains("ready") }
            first.close()
            try await Task.sleep(for: .milliseconds(2200))

            let second = try await connect(launcher, socket: socket)
            XCTAssertTrue(second.configure(sessionIdleTimeout: 2))
            try await Task.sleep(for: .milliseconds(1300))
            let kept = try await record(second, id)
            XCTAssertEqual(kept?.running, true, "Silent for longer than the new limit, but the limit is younger than that")
        }

        func testNoTimeoutKeepsASilentSessionAndOlderClientsCannotConfigure() async throws {
            let launcher = try launcher()
            let (socket, first) = try await start(launcher)
            first.configure(sessionIdleTimeout: 1)
            let reply = try await first.request(.configure(sessionIdleTimeout: 0))
            XCTAssertEqual(reply, .ok)
            let sink = Sink()
            let id = try await spawn(first, "printf 'ready\\n'; exec sleep 600", sink: sink)
            try await waitFor { sink.text.contains("ready") }
            first.close()
            try await Task.sleep(for: .milliseconds(2500))

            // An app from before v4: the broker answers its version and refuses a message that version doesn't have.
            var connection: BrokerConnection?
            let deadline = Date().addingTimeInterval(3)
            while connection == nil, Date() < deadline {
                if let candidate = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath),
                    case .welcome(3, _, _)? = try? await candidate.request(.hello(protocolVersion: 1, maximumVersion: 3))
                {
                    connection = candidate
                } else {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let old = try XCTUnwrap(connection)
            connections.append(old)
            XCTAssertFalse(old.configure(sessionIdleTimeout: 1), "Never sent to a connection that didn't negotiate v4")
            let refused = try await old.request(.configure(sessionIdleTimeout: 1))
            XCTAssertEqual(refused, .failed(code: "UNSUPPORTED", errno: 0))
            try await Task.sleep(for: .milliseconds(2500))
            let kept = try await record(old, id)
            XCTAssertEqual(kept?.running, true, "No timeout keeps it, and the refused request changed nothing")
        }

        func testIdleBrokerExitsAndRemovesItsSocket() async throws {
            let launcher = try launcher(idleExit: 1)
            let (socket, connection) = try await start(launcher)
            let sink = Sink()
            _ = try await spawn(connection, "exit 0", sink: sink)
            try await waitFor { sink.exit != nil }
            connection.close()
            try await waitFor(10) { !FileManager.default.fileExists(atPath: socket) }
            // The socket is unlinked just before its directory; give the broker the moment between them.
            try await waitFor(2) { !FileManager.default.fileExists(atPath: (socket as NSString).deletingLastPathComponent) }
        }
    }

    @MainActor
    private final class Sink: BrokerSessionSink {
        var output = Data(), replay = Data(), exit: Int32?, disconnected = false, rejected = 0
        var text: String { String(decoding: output, as: UTF8.self) }
        func brokerOutput(_ data: Data) { output.append(data) }
        func brokerReplay(_ data: Data) { replay.append(data) }
        func brokerExited(waitStatus: Int32) { exit = waitStatus }
        func brokerPrompt(_ active: Bool) {}
        func brokerDisconnected() { disconnected = true }
        func brokerInputRejected() { rejected += 1 }
    }
#endif
