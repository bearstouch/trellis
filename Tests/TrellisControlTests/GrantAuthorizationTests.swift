import Darwin
import XCTest
import TrellisCore
@testable import TrellisControl

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

final class MemorySecrets: GrantSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UUID: String] = [:]
    var failNextStore = false
    func store(_ token: String, grantID: UUID) throws {
        try lock.withLock {
            if failNextStore { failNextStore = false; throw GrantError.secretStore }
            items[grantID] = token
        }
    }
    func remove(grantID: UUID) { _ = lock.withLock { items.removeValue(forKey: grantID) } }
    func token(_ id: UUID) -> String? { lock.withLock { items[id] } }
}

/// Two spaces (A with a split, B plain) and editable hosts: the workspace `FakeDomainV2` serves.
final class FakeDomain: @unchecked Sendable {
    let spaceA = UUID(), spaceB = UUID(), tabA = UUID(), tabB = UUID(), branchA = UUID()
    let paneA = UUID(), paneA2 = UUID(), paneB = UUID(), sessionA = UUID(), sessionA2 = UUID(), sessionB = UUID()
    let snapshotValue: WorkspaceSnapshot
    private let lock = NSLock()
    private var _hosts: [UUID: SavedHost] = [:]

    init() {
        var s = WorkspaceSnapshot()
        s.spaces = [
            Space(id: spaceA, name: "A", tabIDs: [tabA], activeTabID: tabA), Space(id: spaceB, name: "B", tabIDs: [tabB], activeTabID: tabB)
        ]
        s.activeSpaceID = spaceA
        s.tabs[tabA] = WorkspaceTab(
            id: tabA, spaceID: spaceA, title: "a", root: .split(id: branchA, axis: .x, ratio: 0.5, children: [.pane(paneA), .pane(paneA2)]), activePaneID: paneA)
        s.tabs[tabB] = WorkspaceTab(id: tabB, spaceID: spaceB, title: "b", root: .pane(paneB), activePaneID: paneB)
        for (pane, tab, session) in [(paneA, tabA, sessionA), (paneA2, tabA, sessionA2), (paneB, tabB, sessionB)] {
            s.panes[pane] = WorkspacePane(id: pane, tabID: tab, sessionID: session)
            s.sessions[session] = WorkspaceSession(id: session)
        }
        snapshotValue = s
    }

    func setHost(_ host: SavedHost) { lock.withLock { _hosts[host.id] = host } }
    func snapshot() async -> WorkspaceSnapshot { snapshotValue }
    func host(_ id: UUID) async -> SavedHost? { lock.withLock { _hosts[id] } }
}

func request(_ id: Int, _ method: String, _ params: [String: JSONValue] = [:]) -> Data {
    var data = try! JSONEncoder().encode(JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": .object(params)]))
    data.append(0x0A)
    return data
}

final class GrantAuthorizationTests: XCTestCase {
    private let clock = TestClock()
    private let secrets = MemorySecrets()
    private let domain = FakeDomain()
    private lazy var domainV2 = FakeDomainV2(base: domain)
    private lazy var store = GrantStore(url: nil, secrets: secrets, now: { [clock] in clock.now })
    private lazy var handler = AuthorizingControlHandler(
        grants: store, domain: domainV2, limiter: AuthenticationRateLimiter(now: { [clock] in clock.now }),
        events: EventHubV2(instanceID: UUID(), grants: store, now: { [clock] in clock.now }))

    private func reply(_ session: ControlSession, _ data: Data) async throws -> [String: Any] {
        let output = await session.receive(data).output
        return try XCTUnwrap(try responses(output).last)
    }

    private func authenticate(_ session: ControlSession, token: String, version: Double = 2) async throws -> [String: Any] {
        try await reply(session, request(0, "auth.authenticate", ["protocolVersion": .number(version), "token": .string(token)]))
    }

    private func expect(
        _ response: @autoclosure () async throws -> [String: Any], _ expected: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async rethrows {
        let value = try await response()
        XCTAssertEqual(code(value), expected, message, file: file, line: line)
    }

    private func code(_ response: [String: Any]) -> String? { response["result"] != nil ? "OK" : appCode(response) ?? "\((response["error"] as? [String: Any])?["code"] ?? "")" }

    func testDenyBeforeAuthentication() async throws {
        let (_, token) = try await store.create(name: "CI", capabilities: Set(CapabilityV2.allCases), spaceScope: .all, hostScope: .all, lifetime: 3600)
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        let probes: [(String, [String: JSONValue])] = [
            ("space.get", ["id": .string(domain.spaceA.uuidString)]), ("session.readOutput", ["id": .string(domain.sessionA.uuidString)]),
            ("session.execute", ["id": .string(domain.sessionA.uuidString), "command": .string("rm -rf /")]), ("space.create", ["name": .string("x")]),
            ("system.info", [:])
        ]
        for (index, probe) in probes.enumerated() {
            try await expect(try await reply(session, request(index + 1, probe.0, probe.1)), "AUTH_REQUIRED", probe.0)
        }
        try await expect(try await authenticate(session, token: "trl_wrong"), "AUTH_REQUIRED")
        let refused = try await authenticate(session, token: token, version: 1)
        XCTAssertEqual(code(refused), "UNSUPPORTED_VERSION", "Protocol 1 is gone; there is no fallback")
        let refusal = try XCTUnwrap((refused["error"] as? [String: Any])?["data"] as? [String: Any])
        XCTAssertEqual((refusal["details"] as? [String: Any])?["supported"] as? [Int], [2])
        XCTAssertEqual(refusal["retryable"] as? Bool, false)
        try await expect(try await reply(session, request(9, "space.list")), "AUTH_REQUIRED")
        XCTAssertEqual(domainV2.performed, [], "No effects before authentication")

        // An outdated client tests no credential, so it never counts toward the limit (a stale v1 CLI can't lock others out).
        for _ in 0..<10 { _ = try await authenticate(session, token: token, version: 1) }
        // Failed credentials are rate limited, even for a correct token, until the window passes.
        for _ in 0..<4 { _ = try await authenticate(session, token: "trl_wrong") }
        let limited = try await authenticate(session, token: token)
        XCTAssertEqual(code(limited), "LIMIT_EXCEEDED")
        XCTAssertEqual(((limited["error"] as? [String: Any])?["data"] as? [String: Any])?["retryable"] as? Bool, true)
        clock.advance(61)
        let accepted = try await authenticate(session, token: token)
        let result = try XCTUnwrap(accepted["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? Int, 2)
        XCTAssertNotNil((result["grant"] as? [String: Any])?["expiresAt"] as? String)
        XCTAssertFalse(String(describing: accepted).contains(token), "Tokens are never echoed")
        try await expect(try await reply(session, request(10, "space.list")), "OK")
        XCTAssertEqual(domainV2.performed, ["space.list"])
    }

    func testScopeAndCapabilityMatrix() async throws {
        let d = domain
        let (layoutGrant, layoutToken) = try await store.create(
            name: "Layout", capabilities: [.workspaceRead, .workspaceWrite], spaceScope: .spaces([d.spaceA]), hostScope: .approved([]), lifetime: 3600)
        let (_, fullToken) = try await store.create(name: "Full", capabilities: Set(CapabilityV2.allCases), spaceScope: .all, hostScope: .all, lifetime: 3600)
        XCTAssertEqual(layoutGrant.spaceScope, .spaces([d.spaceA]))
        func id(_ value: UUID) -> JSONValue { .string(value.uuidString) }
        let document: JSONValue = .object(["version": .number(3), "spaces": .array([])])
        let cases: [(String, [String: JSONValue], layout: String, full: String)] = [
            ("space.list", [:], "OK", "OK"),
            ("space.get", ["id": id(d.spaceA)], "OK", "OK"),
            ("space.get", ["id": id(d.spaceB)], "NOT_FOUND", "OK"),
            ("space.get", ["id": id(UUID())], "NOT_FOUND", "NOT_FOUND"),
            ("space.get", ["id": .string("not-a-uuid")], "-32602", "-32602"),
            ("space.get", [:], "-32602", "-32602"),
            ("space.create", ["name": .string("New")], "PERMISSION_DENIED", "OK"),
            ("space.reorder", ["ids": .array([])], "PERMISSION_DENIED", "OK"),
            ("tab.get", ["id": id(d.tabB)], "NOT_FOUND", "OK"),
            ("pane.split", ["id": id(d.paneA), "axis": .string("x")], "OK", "OK"),
            ("pane.split", ["id": id(d.paneB), "axis": .string("x")], "NOT_FOUND", "OK"),
            ("pane.split", ["id": id(d.paneA), "axis": .string("x"), "start": .bool(true)], "PERMISSION_DENIED", "OK"),
            ("pane.split", ["id": id(d.paneA), "axis": .string("x"), "start": .bool(false)], "OK", "OK"),
            ("pane.split", ["paneId": id(d.paneA), "axis": .string("x")], "-32602", "-32602"),
            ("pane.resize", ["branchId": id(d.branchA), "ratio": .number(0.4)], "OK", "OK"),
            ("pane.close", ["id": id(d.paneA2), "allowRunning": .bool(true)], "PERMISSION_DENIED", "OK"),
            ("session.get", ["id": id(d.sessionA)], "OK", "OK"),
            ("session.get", ["id": id(d.sessionB)], "NOT_FOUND", "OK"),
            ("session.readOutput", ["id": id(d.sessionA), "view": .string("screen")], "PERMISSION_DENIED", "OK"),
            ("session.sendInput", ["id": id(d.sessionA), "text": .string("ls")], "PERMISSION_DENIED", "OK"),
            ("session.execute", ["id": id(d.sessionA), "command": .string("ls")], "PERMISSION_DENIED", "OK"),
            ("session.start", ["paneId": id(d.paneA)], "PERMISSION_DENIED", "OK"),
            (
                "session.start",
                ["paneId": id(d.paneA), "launch": .object(["kind": .string("process"), "executable": .string("/bin/sh"), "directory": .string("/")])],
                "PERMISSION_DENIED", "OK"
            ),
            ("host.list", [:], "PERMISSION_DENIED", "OK"),
            ("theme.list", [:], "PERMISSION_DENIED", "OK"),
            ("appearance.set", ["mode": .string("dark")], "PERMISSION_DENIED", "OK"),
            ("layout.apply", ["namespace": .string("x"), "document": document], "PERMISSION_DENIED", "OK"),
            ("layout.apply", ["namespace": .string("x")], "-32602", "-32602"),
            ("window.list", [:], "-32601", "-32601"),
            ("debug.shell", [:], "-32601", "-32601")
        ]
        for (token, expectLayout) in [(layoutToken, true), (fullToken, false)] {
            let session = ControlSession(peerUID: geteuid(), handler: handler)
            _ = try await authenticate(session, token: token)
            for (index, testCase) in cases.enumerated() {
                let expected = expectLayout ? testCase.layout : testCase.full
                let response = try await reply(session, request(index + 1, testCase.0, testCase.1))
                XCTAssertEqual(code(response), expected, "\(expectLayout ? "layout" : "full") \(testCase.0) \(testCase.1)")
                // Hidden IDs never appear in errors.
                XCTAssertFalse(String(describing: response["error"] ?? "").lowercased().contains(d.spaceB.uuidString.lowercased()))
            }
        }
        // Denied calls never reach the domain.
        let allowedLayout = cases.filter { $0.layout == "OK" }.count, allowedFull = cases.filter { $0.full == "OK" }.count
        XCTAssertEqual(domainV2.performed.count, allowedLayout + allowedFull)
    }

    func testThemeWritesAreGlobalAndListedIDsAndFieldsAreAuthorized() async throws {
        let d = domain
        let host = SavedHost(id: UUID(), draft: try HostDraft(name: "Prod", destination: "prod").validated { _ in false }, revision: 1)
        d.setHost(host)
        let (_, scopedToken) = try await store.create(
            name: "Scoped", capabilities: [.workspaceRead, .workspaceWrite, .themeRead, .themeWrite, .hostRead, .hostWrite], spaceScope: .spaces([d.spaceA]),
            hostScope: .all, lifetime: 3600)
        let (_, globalToken) = try await store.create(name: "Theme", capabilities: [.themeWrite], spaceScope: .all, hostScope: .approved([]), lifetime: 3600)
        func id(_ value: UUID) -> JSONValue { .string(value.uuidString) }
        func ids(_ values: UUID...) -> JSONValue { .array(values.map(id)) }
        let cases: [(String, [String: JSONValue], String)] = [
            ("theme.list", [:], "OK"),
            ("appearance.set", ["mode": .string("dark")], "PERMISSION_DENIED"),
            ("theme.import", ["document": .object([:])], "PERMISSION_DENIED"),
            ("theme.import", [:], "-32602"),
            ("theme.delete", ["id": .string("mine")], "PERMISSION_DENIED"),
            ("layout.export", ["spaceIds": ids(d.spaceA)], "OK"),
            ("layout.export", ["spaceIds": ids(d.spaceA, d.spaceB)], "NOT_FOUND"),
            ("layout.export", ["spaceIds": .string(d.spaceA.uuidString)], "-32602"),
            ("tab.reorder", ["spaceId": id(d.spaceA), "ids": ids(d.tabA)], "OK"),
            ("tab.reorder", ["spaceId": id(d.spaceA), "ids": ids(d.tabB)], "NOT_FOUND"),
            ("events.subscribe", ["topics": .array([.string("session")]), "resourceIds": ids(d.paneA, d.sessionA2, d.branchA)], "OK"),
            ("events.subscribe", ["topics": .array([.string("session")]), "resourceIds": ids(d.sessionB)], "NOT_FOUND"),
            ("events.subscribe", ["topics": .array([.string("output")])], "PERMISSION_DENIED"),
            ("events.subscribe", ["topics": .array([.string("project")])], "PERMISSION_DENIED"),
            ("events.subscribe", [:], "-32602"),
            ("host.update", ["id": id(host.id), "name": .string("Production"), "tags": .array([])], "OK"),
            ("host.update", ["id": id(host.id), "destination": .string("evil")], "PERMISSION_DENIED"),
            ("host.update", ["id": id(host.id), "host": .object(["destination": .string("evil")])], "-32602"),
            // null clears a connection field, so it changes where the host connects too.
            ("host.update", ["id": id(host.id), "user": .null], "PERMISSION_DENIED"),
            ("host.update", ["id": id(host.id), "port": .null, "identityFile": .null], "PERMISSION_DENIED"),
            // Weakening (or tightening) the key exchange changes the ssh arguments approvals bind to (FR-H10).
            ("host.update", ["id": id(host.id), "requirePostQuantum": .bool(false)], "PERMISSION_DENIED"),
            ("host.update", ["id": id(host.id), "requirePostQuantum": .string("no")], "-32602"),
            // A destination can't be cleared at all.
            ("host.update", ["id": id(host.id), "destination": .null], "-32602"),
            // Creating a host picks its destination, user, port and key, so it needs execute like changing them.
            ("host.create", ["name": .string("Evil"), "destination": .string("evil.example")], "PERMISSION_DENIED")
        ]
        let scoped = ControlSession(peerUID: geteuid(), handler: handler)
        _ = try await authenticate(scoped, token: scopedToken)
        for (index, testCase) in cases.enumerated() {
            let response = try await reply(scoped, request(index + 1, testCase.0, testCase.1))
            XCTAssertEqual(code(response), testCase.2, "\(testCase.0) \(testCase.1)")
        }
        // Subscriptions are served by the event hub, not the domain.
        XCTAssertEqual(domainV2.performed.count, cases.filter { $0.2 == "OK" && !$0.0.hasPrefix("events.") }.count)
        let global = ControlSession(peerUID: geteuid(), handler: handler)
        _ = try await authenticate(global, token: globalToken)
        try await expect(try await reply(global, request(1, "appearance.set", ["mode": .string("dark")])), "OK", "Theme writes ignore space scope only when global")
    }

    func testUnreadableGrantFileIsPreservedAndGrantsNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("grants.json")
        let disk = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        let (_, token) = try await disk.create(name: "CI", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
        var text = try String(contentsOf: url, encoding: .utf8)
        // grants.json schema 2 stores protocol 2 names (metadata.read is workspace.read there).
        text = text.replacingOccurrences(of: "workspace.read", with: "future.capability")
        try OwnerOnlyFile.publish(Data(text.utf8), to: url)
        let reloaded = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reloaded.load()
        let found = await reloaded.activeGrant(token: token), failed = await reloaded.loadFailed
        XCTAssertNil(found)
        XCTAssertTrue(failed)
        do {
            _ = try await reloaded.create(name: "New", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
            XCTFail("Overwrote an unreadable grant file")
        } catch { XCTAssertEqual(error, .readOnly) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "The unreadable file is left untouched")
    }

    func testExpiryAndRevocationStopAccess() async throws {
        let (expiring, expiringToken) = try await store.create(name: "Short", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 120)
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        _ = try await authenticate(session, token: expiringToken)
        try await expect(try await reply(session, request(1, "space.list")), "OK")
        clock.advance(121)
        try await expect(try await reply(session, request(2, "space.list")), "AUTH_REQUIRED")
        try await expect(try await authenticate(session, token: expiringToken), "AUTH_REQUIRED", "Expired grants cannot reauthenticate")
        let expiredCount = await handler.connections(for: expiring.id).count
        XCTAssertEqual(expiredCount, 0)

        let (revocable, token) = try await store.create(name: "Agent", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
        XCTAssertEqual(secrets.token(revocable.id), token)
        let revoked = RevocationLog()
        await store.onRevocation { revoked.append($0) }
        let live = ControlSession(peerUID: geteuid(), handler: handler)
        _ = try await authenticate(live, token: token)
        let bound = await handler.connections(for: revocable.id)
        XCTAssertEqual(bound, [live.connectionID], "The server can disconnect this connection on revocation")
        try await store.revoke(revocable.id)
        XCTAssertEqual(revoked.ids, [revocable.id])
        XCTAssertNil(secrets.token(revocable.id), "The Keychain secret is deleted")
        try await expect(try await reply(live, request(3, "space.list")), "AUTH_REQUIRED")
        try await expect(try await reply(live, request(4, "space.list")), "AUTH_REQUIRED")
        XCTAssertEqual(domainV2.performed, ["space.list"])
    }

    func testRevocationDisconnectsALiveSocketClient() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(mkdir(runtime.path, 0o700), 0)
        let server = ControlServer(endpoint: ControlEndpoint(stateDirectory: root, runtimeRoot: runtime), handler: handler)
        let discovery = try server.start()
        defer { server.stop() }
        let (grant, token) = try await store.create(name: "Live", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
        let handler = self.handler
        await store.onRevocation { id in Task { server.closeConnections(await handler.connections(for: id)) } }
        let client = try SocketClient(path: discovery.socketPath)
        defer { client.close() }
        let auth = try client.request(String(decoding: request(1, "auth.authenticate", ["protocolVersion": .number(2), "token": .string(token)]).dropLast(), as: UTF8.self))
        XCTAssertNotNil(auth["result"])
        try await store.revoke(grant.id)
        let remainder = await Task.detached { client.readUntilClosed() }.value
        XCTAssertEqual(remainder, Data(), "The connection was closed by the server")
    }

    func testHostRevisionInvalidatesApproval() async throws {
        let valid = try HostDraft(name: "Prod", destination: "prod").validated { _ in false }
        var host = SavedHost(id: UUID(), draft: valid, revision: 3)
        let other = SavedHost(id: UUID(), draft: try HostDraft(name: "Other", destination: "other").validated { _ in false }, revision: 1)
        domain.setHost(host)
        domain.setHost(other)
        let (grant, token) = try await store.create(
            name: "Deploy", capabilities: [.hostRead, .sessionStart, .workspaceWrite], spaceScope: .all,
            hostScope: .approved([HostApproval(hostID: host.id, connectionRevision: host.connectionRevision)]), lifetime: 3600)
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        _ = try await authenticate(session, token: token)
        let connect: [String: JSONValue] = [
            "hostId": .string(host.id.uuidString), "placement": .object(["kind": .string("tab"), "spaceId": .string(domain.spaceA.uuidString)])
        ]
        try await expect(try await reply(session, request(1, "host.connect", connect)), "OK")
        try await expect(try await reply(session, request(2, "host.get", ["id": .string(other.id.uuidString)])), "NOT_FOUND")

        // A rename keeps the connection revision and the approval.
        host.name = "Production"; host.revision = 7
        domain.setHost(host)
        try await expect(try await reply(session, request(3, "host.connect", connect)), "OK")

        // A destination change requires reapproval before any further start.
        host.destination = "prod-new"; host.revision = 9; host.connectionRevision = 9
        domain.setHost(host)
        let denied = try await reply(session, request(4, "host.connect", connect))
        XCTAssertEqual(code(denied), "PERMISSION_DENIED")
        XCTAssertTrue(((denied["error"] as? [String: Any])?["message"] as? String ?? "").contains("Reapprove"))
        try await expect(try await reply(session, request(5, "host.get", ["id": .string(host.id.uuidString)])), "PERMISSION_DENIED")

        try await store.approveHosts(grant.id, hosts: [SavedHostApprovalInput(id: host.id, connectionRevision: host.connectionRevision)])
        try await expect(try await reply(session, request(6, "host.connect", connect)), "OK")
        XCTAssertEqual(domainV2.performed, ["host.connect", "host.connect", "host.connect"])
    }

    func testAuthenticationDuringStartupLoadsGrantsFirst() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("grants.json")
        let token = try await GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
            .create(name: "CI", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600).token
        // A fresh app instance whose background load has not run yet.
        let unloaded = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        let handler = AuthorizingControlHandler(grants: unloaded, domain: domainV2, limiter: AuthenticationRateLimiter(now: { [clock] in clock.now }))
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        let reply = try await reply(session, request(1, "auth.authenticate", ["protocolVersion": .number(2), "token": .string(token)]))
        XCTAssertNotNil(reply["result"], "Early clients authenticate instead of being rejected or rate limited")
    }

    func testCreateBeforeStartupLoadKeepsSavedGrants() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("grants.json")
        let first = try await GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
            .create(name: "Saved", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600).token
        let unloaded = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        _ = try await unloaded.create(name: "New", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
        let reloaded = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reloaded.load()
        let names = await reloaded.grants.map(\.name)
        XCTAssertEqual(names, ["Saved", "New"])
        let saved = await reloaded.activeGrant(token: first)
        XCTAssertNotNil(saved)
    }

    func testGrantFileStoresHashNotTokenAndSecretFailureCreatesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("grants.json")
        let disk = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        let (grant, token) = try await disk.create(name: "CI", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains(token))
        XCTAssertTrue(text.contains(GrantToken.hash(token)))
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let reloaded = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reloaded.load()
        let found = await reloaded.activeGrant(token: token)
        XCTAssertEqual(found, grant)

        secrets.failNextStore = true
        do {
            _ = try await disk.create(name: "Fails", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
            XCTFail("Created without a stored secret")
        } catch { XCTAssertEqual(error, .secretStore) }
        let count = await disk.grants.count
        XCTAssertEqual(count, 1)
        do {
            _ = try await disk.create(name: "  ", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3600)
            XCTFail("Empty name accepted")
        } catch { XCTAssertEqual(error, .invalidName) }
        do {
            _ = try await disk.create(name: "None", capabilities: [], spaceScope: .all, hostScope: .all, lifetime: 3600)
            XCTFail("No capabilities accepted")
        } catch { XCTAssertEqual(error, .noCapabilities) }
    }
}

final class RevocationLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _ids: [UUID] = []
    var ids: [UUID] { lock.withLock { _ids } }
    func append(_ id: UUID) { lock.withLock { _ids.append(id) } }
}
