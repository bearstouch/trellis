import Foundation

/// **Try the Demo** (docs/features/mobile-connect.md, "Demo"): a Mac that lives on the device, so the app can be tried, and
/// reviewed, without pairing. It answers the same protocol 2 calls a real Mac does, from sample spaces: an agent that
/// needs you, one that is working and finishes, and two shells. Answers and typing behave as they would on a Mac, within
/// the demo's script. Nothing leaves the device and nothing is stored.
public actor DemoMac: MacConnection {
    /// The demo's saved Mac: a fixed, made-up key, so its ID never matches a real Mac's.
    public static let savedMac = SavedMac(
        publicKey: Data((0..<32).map { UInt8(0xD0 + $0 % 16) }), name: "Demo Mac", localAddresses: [], tailscaleAddresses: [], pairedAt: Date(timeIntervalSince1970: 0))
    public static var id: String { savedMac.id }

    /// How long an agent works after an answer, and how long the demo's second agent takes to finish.
    public struct Timing: Sendable {
        public var answer: TimeInterval
        public var background: TimeInterval
        public init(answer: TimeInterval = 3, background: TimeInterval = 20) { self.answer = answer; self.background = background }
    }

    struct Session {
        let id: UUID
        let paneID: String
        var output: [UInt8]
        let shell: Bool
        /// What has been typed on the current line (shells), or since the last Return (agents).
        var line: [UInt8] = []
    }

    struct Run {
        let agentID: String
        var state: String
        var since: Date
    }

    private var sessions: [UUID: Session] = [:]
    private var runs: [String: Run] = [:]
    private var subscriptions = 0
    private var events: (@Sendable (LinkJSON) -> Void)?
    private var started = false
    private let timing: Timing
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void

    public init(
        timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.timing = timing; self.now = now; self.sleep = sleep
        let start = now()
        for (paneID, session, text, shell) in Self.script {
            sessions[session] = Session(id: session, paneID: paneID, output: Array(text.utf8), shell: shell)
        }
        runs["p1"] = Run(agentID: "trellis-claude-code", state: "needsInput", since: start.addingTimeInterval(-42))
        runs["p3"] = Run(agentID: "trellis-codex", state: "working", since: start.addingTimeInterval(-95))
    }

    /// Where `events.event` params go: the phone's workspace, as a real Mac's events would.
    public func onEvent(_ handler: @escaping @Sendable (LinkJSON) -> Void) { events = handler }

    /// Starts the demo's background agent, which finishes after `timing.background`. Once.
    public func start() {
        guard !started else { return }
        started = true
        Task { [timing, sleep] in
            await sleep(timing.background)
            self.finishBackgroundAgent()
        }
    }

    // MARK: MacConnection

    public func call(_ method: String, _ params: [String: LinkJSON]) async throws(LinkRPCError) -> LinkJSON {
        switch method {
        case "workspace.get": return workspace()
        case "agent.list":
            return .object(["agents": .array([Self.agent("trellis-claude-code", "Claude Code"), Self.agent("trellis-codex", "Codex")])])
        case "grant.get":
            return .object([
                "grant": .object([
                    "name": .string("Demo"), "capabilities": .array(["workspace.read", "session.output.read", "agent.respond", "session.input"].map(LinkJSON.string))
                ])
            ])
        case "events.subscribe":
            subscriptions += 1
            return .object(["subscriptionId": .string("demo-\(subscriptions)")])
        case "events.unsubscribe": return .object([:])
        case "session.attachMirror": return try attach(params)
        // The demo's sessions are scripted at one width: they keep it (FR-MC21's answer for the app's own size).
        case "session.setViewSize":
            _ = try session(params, key: "id")
            return .object(["columns": .number(Double(Self.columns)), "rows": .number(24), "sizedFor": .null])
        case "session.sendInput": return try input(params)
        case "agent.respond": return try respond(params)
        default: throw .server(code: "METHOD_NOT_FOUND", message: "The demo doesn't do \(method).")
        }
    }

    public func callIdempotent(_ method: String, _ params: [String: LinkJSON], window: TimeInterval) async throws(LinkRPCError) -> LinkJSON {
        try await call(method, params)
    }

    public func notify(_ method: String, _ params: [String: LinkJSON]) async {}

    // MARK: Workspace

    private func workspace() -> LinkJSON {
        func pane(_ id: String, tab: String, space: String, session: UUID, title: String? = nil) -> LinkJSON {
            var object: [String: LinkJSON] = [
                "id": .string(id), "tabId": .string(tab), "spaceId": .string(space), "sessionId": .string(session.uuidString), "machine": .object(["kind": .string("local")])
            ]
            if let title { object["title"] = .string(title) }
            return .object(object)
        }
        func tab(_ id: String, space: String, title: String, panes: [String], active: String) -> LinkJSON {
            .object(["id": .string(id), "spaceId": .string(space), "title": .string(title), "paneIds": .array(panes.map(LinkJSON.string)), "activePaneId": .string(active)])
        }
        let agentRuns: [LinkJSON] = runs.sorted { $0.key < $1.key }.compactMap { paneID, run in
            guard let session = sessions.values.first(where: { $0.paneID == paneID }) else { return nil }
            return .object([
                "sessionId": .string(session.id.uuidString), "paneId": .string(paneID), "spaceId": .string("s1"), "agentId": .string(run.agentID),
                "state": .string(run.state), "since": .string(Self.timestamp(run.since))
            ])
        }
        return .object([
            "revision": .number(1),
            "spaces": .array([
                .object(["id": .string("s1"), "name": .string("api-server"), "tabIds": .array([.string("t1"), .string("t2")])]),
                .object(["id": .string("s2"), "name": .string("web"), "tabIds": .array([.string("t3")])])
            ]),
            "tabs": .array([
                tab("t1", space: "s1", title: "claude · api", panes: ["p1", "p2"], active: "p1"),
                tab("t2", space: "s1", title: "codex · tests", panes: ["p3"], active: "p3"),
                tab("t3", space: "s2", title: "zsh", panes: ["p4"], active: "p4")
            ]),
            "panes": .array([
                pane("p1", tab: "t1", space: "s1", session: Self.claude), pane("p2", tab: "t1", space: "s1", session: Self.server, title: "server"),
                pane("p3", tab: "t2", space: "s1", session: Self.codex), pane("p4", tab: "t3", space: "s2", session: Self.zsh)
            ]),
            "agentRuns": .array(agentRuns)
        ])
    }

    private static func agent(_ id: String, _ name: String) -> LinkJSON { .object(["id": .string(id), "name": .string(name)]) }

    // MARK: Output

    private func session(_ params: [String: LinkJSON], key: String) throws(LinkRPCError) -> Session {
        guard let text = params[key]?.string, let id = UUID(uuidString: text), let session = sessions[id] else {
            throw .server(code: "NOT_FOUND", message: "No such session in the demo.")
        }
        return session
    }

    private func attach(_ params: [String: LinkJSON]) throws(LinkRPCError) -> LinkJSON {
        let session = try session(params, key: "id")
        return .object([
            "columns": .number(Double(Self.columns)), "rows": .number(24), "repaint": .string(Data(session.output).base64EncodedString()), "modes": .string(""),
            "cursor": .string(Self.cursor(session.id, offset: session.output.count))
        ])
    }

    /// Appends to a session's output and sends it as a `session.output` event, joined exactly by the phone's splicer.
    private func write(_ text: String, to id: UUID) {
        guard var session = sessions[id], !text.isEmpty else { return }
        let bytes = Array(text.utf8)
        let start = session.output.count
        session.output += bytes
        sessions[id] = session
        events?(
            .object([
                "type": .string("session.output"), "topic": .string("output"), "at": .string(Self.timestamp(now())),
                "resource": .object(["type": .string("session"), "id": .string(id.uuidString)]),
                "data": .object([
                    "base64": .string(Data(bytes).base64EncodedString()), "cursor": .string(Self.cursor(id, offset: start)),
                    "nextCursor": .string(Self.cursor(id, offset: start + bytes.count))
                ])
            ]))
    }

    // MARK: Typing

    private func input(_ params: [String: LinkJSON]) throws(LinkRPCError) -> LinkJSON {
        var session = try session(params, key: "id")
        let bytes: [UInt8]
        if let base64 = params["base64"]?.string, let data = Data(base64Encoded: base64) {
            bytes = [UInt8](data)
        } else if let text = params["text"]?.string {
            bytes = Array(text.utf8)
        } else {
            throw .server(code: "INVALID_PARAMS", message: "Send text or base64.")
        }
        var echo: [UInt8] = []
        var entered: [[UInt8]] = []
        for byte in bytes {
            switch byte {
            case 0x0D, 0x0A:
                echo += Array("\r\n".utf8)
                entered.append(session.line)
                session.line = []
            case 0x7F, 0x08:
                if !session.line.isEmpty { session.line.removeLast(); echo += [0x08, 0x20, 0x08] }
            case 0x03:
                echo += Array("^C\r\n".utf8)
                session.line = []
                if session.shell { echo += Array(Self.prompt.utf8) }
            case 0x20...0x7E, 0x80...0xFF:
                session.line.append(byte); echo.append(byte)
            default: break  // Escape sequences and other controls: the demo's programs ignore them.
            }
        }
        sessions[session.id] = session
        write(String(decoding: echo, as: UTF8.self), to: session.id)
        for line in entered { enter(String(decoding: line, as: UTF8.self), in: session) }
        return .object(["acceptedBytes": .number(Double(bytes.count))])
    }

    /// A line entered with Return: a shell explains the demo; an agent that needs you takes it as a reply.
    private func enter(_ line: String, in session: Session) {
        if session.shell {
            let command = line.trimmingCharacters(in: .whitespaces)
            let answer = command.isEmpty ? "" : "\(command): this is the demo. Pair your Mac to run commands on it.\r\n"
            write(answer + Self.prompt, to: session.id)
        } else if runs[session.paneID]?.state == "needsInput", !line.trimmingCharacters(in: .whitespaces).isEmpty {
            answered(session, action: "reply", text: line)
        }
    }

    // MARK: Agents

    private func respond(_ params: [String: LinkJSON]) throws(LinkRPCError) -> LinkJSON {
        let session = try session(params, key: "sessionId")
        guard let run = runs[session.paneID] else { throw .server(code: "INVALID_STATE", message: "This session isn't running an agent.") }
        let expected = params["expectedState"]?.string ?? "needsInput"
        guard run.state == expected else { throw .server(code: "INVALID_STATE", message: "The agent is \(run.state), not \(expected), so nothing was sent.") }
        if let since = params["expectedStateSince"]?.string, since != Self.timestamp(run.since) {
            throw .server(code: "INVALID_STATE", message: "The agent's state changed after \(since), so nothing was sent.")
        }
        let action = params["action"]?.string ?? ""
        let text = params["text"]?.string
        guard ["approve", "reject", "reply"].contains(action), (action == "reply") == (text?.isEmpty == false) else {
            throw .server(code: "INVALID_PARAMS", message: "approve, reject, or reply with text.")
        }
        answered(session, action: action, text: text)
        return .object(["acceptedBytes": .number(Double((text?.utf8.count ?? 1) + 1))])
    }

    private func answered(_ session: Session, action: String, text: String?) {
        switch action {
        case "approve":
            write("\r\n\u{1B}[32m✓ Approved\u{1B}[0m\r\n● Running npm test\r\n", to: session.id)
            setState("working", pane: session.paneID)
            finish(session, after: timing.answer, with: "  \u{1B}[32m42 passed\u{1B}[0m\r\n● Pagination added to GET /users. Tests pass.\r\n\r\n> ")
        case "reject":
            write("\r\n\u{1B}[31m✗ Not applied\u{1B}[0m\r\n● Stopped. What should I do instead?\r\n\r\n> ", to: session.id)
            setState("needsInput", pane: session.paneID)
        default:
            write("\r\n> \(text ?? "")\r\n● Working on it…\r\n", to: session.id)
            setState("working", pane: session.paneID)
            finish(session, after: timing.answer, with: "● Done. The change is in src/routes/users.ts.\r\n\r\n> ")
        }
    }

    private func finish(_ session: Session, after delay: TimeInterval, with text: String) {
        let id = session.id, pane = session.paneID
        Task { [sleep] in
            await sleep(delay)
            self.finished(id, pane: pane, text: text)
        }
    }

    private func finished(_ id: UUID, pane: String, text: String) {
        guard runs[pane]?.state == "working" else { return }
        write(text, to: id)
        setState("done", pane: pane)
    }

    private func finishBackgroundAgent() {
        finished(Self.codex, pane: "p3", text: "  ✓ orders.spec.ts (8)\r\n  ✓ payments.spec.ts (15)\r\nAll 35 tests passed.\r\n")
    }

    private func setState(_ state: String, pane: String) {
        guard var run = runs[pane] else { return }
        let previous = run.state
        run.state = state
        run.since = max(now(), run.since.addingTimeInterval(0.001))
        runs[pane] = run
        guard let session = sessions.values.first(where: { $0.paneID == pane }) else { return }
        events?(
            .object([
                "type": .string("agent.state"), "topic": .string("agent"), "at": .string(Self.timestamp(now())),
                "resource": .object(["type": .string("session"), "id": .string(session.id.uuidString)]),
                "data": .object([
                    "paneId": .string(pane), "sessionId": .string(session.id.uuidString), "agentId": .string(run.agentID), "state": .string(state),
                    "previous": .string(previous), "since": .string(Self.timestamp(run.since))
                ])
            ]))
    }

    // MARK: The script

    static let columns = 60
    static let prompt = "\u{1B}[32mdemo\u{1B}[0m:\u{1B}[34m~/api-server\u{1B}[0m$ "
    static let claude = UUID(uuidString: "DE000000-0000-4000-8000-000000000001")!
    static let server = UUID(uuidString: "DE000000-0000-4000-8000-000000000002")!
    static let codex = UUID(uuidString: "DE000000-0000-4000-8000-000000000003")!
    static let zsh = UUID(uuidString: "DE000000-0000-4000-8000-000000000004")!

    static let script: [(pane: String, session: UUID, text: String, shell: Bool)] = [
        (
            "p1", claude,
            "\u{1B}[2m~/code/api-server\u{1B}[0m\r\n\r\n> Add pagination to GET /users\r\n\r\n● Reading src/routes/users.ts\r\n● Editing src/routes/users.ts\r\n"
                + "\u{1B}[32m  + const page = Number(req.query.page ?? 1)\r\n  + const limit = Math.min(req.query.limit ?? 20, 100)\u{1B}[0m\r\n\r\n"
                + "\u{1B}[33mAllow this edit to src/routes/users.ts?\u{1B}[0m\r\n  1. Yes\r\n  2. No, and tell it what to do differently\r\n",
            false
        ),
        (
            "p2", server,
            prompt + "npm run dev\r\n\r\n> api-server@1.4.0 dev\r\n\r\nServer listening on http://localhost:3000\r\n"
                + "GET /users 200 12 ms\r\nGET /users?page=2 200 9 ms\r\nGET /health 200 1 ms\r\n",
            false
        ),
        ("p3", codex, "Running the test suite…\r\n  ✓ users.spec.ts (12)\r\n", false),
        ("p4", zsh, "Last login: today on ttys004\r\n" + prompt, true)
    ]

    /// RFC 3339 UTC with milliseconds, as the Mac writes `since`.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// An output cursor in the Mac's format (`oc1_`, 40 bytes: 16 unused, the session, the offset), so the phone's
    /// splicer joins the demo's output as it joins a real Mac's.
    static func cursor(_ session: UUID, offset: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: session.uuid) { bytes += $0 }
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: UInt64(offset) >> UInt64(shift))) }
        let base64 = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "oc1_" + base64
    }
}
