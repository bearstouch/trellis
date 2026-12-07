import Darwin
import XCTest
import TrellisCore
@testable import TrellisControl

/// MC-4 (FR-MC04): a paired device is a protocol 2 grant whose principal is its public key. It is authorized exactly as
/// an automation grant with the same capabilities and scope, is saved without any token, and can't be used on the
/// automation socket.
final class DeviceGrantTests: XCTestCase {
    private let clock = TestClock()
    private let secrets = MemorySecrets()
    private let domain = FakeDomain()
    private lazy var domainV2 = FakeDomainV2(base: domain)
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("grants.json") }
    private lazy var store = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
    private lazy var hub = EventHubV2(instanceID: UUID(), grants: store, now: { [clock] in clock.now })
    private lazy var handler = AuthorizingControlHandler(grants: store, domain: domainV2, limiter: AuthenticationRateLimiter(now: { [clock] in clock.now }), events: hub)
    private let key = Data((0..<32).map { UInt8($0 &* 7 &+ 1) })

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DeviceGrantTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func pair(_ permissions: DevicePermissions = .defaults, spaces: SpaceScope = .all, key: Data? = nil) async throws -> AutomationGrant {
        try await store.createDevice(name: "Helder's iPhone", publicKey: key ?? self.key, platform: "iPhone", permissions: permissions, spaces: spaces, notifications: true)
    }

    private func signIn(_ key: Data? = nil, path: DevicePath = .local) async throws -> ControlIdentity {
        guard case .success(let (identity, _)) = await handler.authenticate(deviceKey: key ?? self.key, connectionID: UUID(), path: path) else {
            throw DeviceDidNotAuthenticate(reason: "device didn't authenticate")
        }
        return identity
    }

    private func call(_ identity: ControlIdentity, _ method: String, _ params: [String: JSONValue] = [:]) async -> String {
        switch await handler.dispatch(method, params: .object(params), identity: identity) {
        case .success: "OK"
        case .failure(let error): error.appCode ?? String(error.code)
        }
    }

    private func id(_ value: UUID) -> JSONValue { .string(value.uuidString) }

    // MARK: Storage

    func testADeviceGrantIsSavedOwnerOnlyWithItsPublicKeyAndNoToken() async throws {
        let grant = try await pair()
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 3)
        let record = try XCTUnwrap((json["grants"] as? [[String: Any]])?.first)
        XCTAssertNil(record["tokenHash"]); XCTAssertNil(record["expiresAt"])
        let device = try XCTUnwrap(record["device"] as? [String: Any])
        XCTAssertEqual(device["publicKey"] as? String, AutomationGrant.base64URL(key))
        XCTAssertEqual(device["notifications"] as? Bool, true)
        XCTAssertNil(secrets.token(grant.id), "nothing goes to the token Keychain")
        XCTAssertNil(grant.tokenHash)
        // Only what a public key and settings hold: no other key-sized secret appears anywhere in the file.
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("trl_")); XCTAssertFalse(text.contains("sha256:"))
    }

    func testTheGrantHoldsExactlyThePermissionTablesCapabilities() async throws {
        let defaults = try await pair()
        XCTAssertEqual(defaults.capabilitiesV2, [.workspaceRead, .sessionOutputRead, .agentRespond, .sessionInput])
        XCTAssertEqual(DevicePermissions([]).capabilities, [.workspaceRead], "View workspace is always held")
        XCTAssertEqual(DevicePermissions.startAndRestart.capabilities, [.workspaceRead, .sessionStart, .agentControl])
        XCTAssertEqual(DevicePermissions.close.capabilities, [.workspaceRead, .sessionClose])
        XCTAssertEqual(
            DevicePermissions.all.capabilities, [.workspaceRead, .sessionOutputRead, .agentRespond, .sessionInput, .sessionStart, .agentControl, .sessionClose])
        XCTAssertEqual(DevicePermissions(capabilities: defaults.capabilitiesV2), .defaults)
        // Notifications is a device setting, never a capability.
        XCTAssertEqual(defaults.device?.notifications, true)
        let quiet = try await store.createDevice(name: "iPad", publicKey: Data(repeating: 3, count: 32), platform: "iPad", permissions: .defaults, spaces: .all, notifications: false)
        XCTAssertEqual(quiet.capabilitiesV2, defaults.capabilitiesV2)
        XCTAssertEqual(quiet.device?.notifications, false)
    }

    func testABadKeyIsRefusedAndNothingIsSaved() async throws {
        do {
            _ = try await pair(key: Data(count: 31))
            XCTFail("a 31-byte key was accepted")
        } catch {
            XCTAssertEqual(error as? GrantError, .invalidKey)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Authorization

    func testAMethodWithoutItsCapabilityIsPermissionDenied() async throws {
        _ = try await pair([])
        let identity = try await signIn()
        let outcome = await call(identity, "session.sendInput", ["id": id(domain.sessionA), "text": .string("ls\n")])
        XCTAssertEqual(outcome, "PERMISSION_DENIED")
        expectEqual(await call(identity, "space.get", ["id": id(domain.spaceA)]), "OK")
        XCTAssertFalse(domainV2.performed.contains("session.sendInput"))
    }

    func testAnswerAgentsWithoutTypingAllowsAgentRespondOnly() async throws {
        _ = try await pair([.answerAgents])
        let identity = try await signIn()
        expectEqual(await call(identity, "agent.respond", ["sessionId": id(domain.sessionA), "action": .string("approve")]), "OK")
        expectEqual(await call(identity, "session.sendInput", ["id": id(domain.sessionA), "text": .string("y")]), "PERMISSION_DENIED")
        XCTAssertEqual(domainV2.performed, ["agent.respond"])
    }

    func testASpaceOutsideTheScopeIsNotFound() async throws {
        _ = try await pair(.all, spaces: .spaces([domain.spaceA]))
        let identity = try await signIn()
        expectEqual(await call(identity, "space.get", ["id": id(domain.spaceA)]), "OK")
        expectEqual(await call(identity, "space.get", ["id": id(domain.spaceB)]), "NOT_FOUND")
        expectEqual(await call(identity, "session.get", ["id": id(domain.sessionB)]), "NOT_FOUND")
        expectEqual(await call(identity, "session.sendInput", ["id": id(domain.sessionB), "text": .string("x")]), "NOT_FOUND")
    }

    func testEventsOutsideTheScopeNeverReachTheDevice() async throws {
        let grant = try await pair(.defaults, spaces: .spaces([domain.spaceA]))
        let sink = DeliverySink()
        await hub.setDelivery { connection, data in
            sink.append(connection, data); return true
        }
        let connection = UUID()
        _ = await hub.subscribe(connectionID: connection, grant: grant, filter: EventFilterV2(topics: [.workspace, .agent, .output]), afterSequence: nil, instanceID: nil)
        await hub.publish([
            EventDraftV2("tab.updated", kind: "tab", id: domain.tabB, spaceID: domain.spaceB),
            EventDraftV2("agent.state", kind: "session", id: domain.sessionB, spaceID: domain.spaceB)
        ])
        await hub.publishOutput(
            session: domain.sessionB, spaceID: domain.spaceB, data: Data("secret".utf8), next: OutputCursor(instanceID: UUID(), sessionID: domain.sessionB, offset: 6))
        XCTAssertEqual(sink.count(connection), 0)
        await hub.publish([EventDraftV2("tab.updated", kind: "tab", id: domain.tabA, spaceID: domain.spaceA)])
        XCTAssertEqual(sink.count(connection), 1, "the same subscription gets its own space's events")
    }

    /// Field-level rules live in the projection, which reads only the grant's capabilities and scopes: a device's
    /// projection is the same as a token grant's with the same ones, for every permission set.
    func testSessionGetFollowsTheSameFieldRulesAsATokenGrantWithTheSameCapabilities() async throws {
        let snapshot = await domain.snapshot()
        for (index, permissions) in [DevicePermissions([]), .viewOutput, .defaults, .all].enumerated() {
            let device = try await pair(permissions, spaces: .spaces([domain.spaceA]), key: Data(repeating: UInt8(index + 1), count: 32))
            let token = AutomationGrant(id: UUID(), tokenHash: "sha256:x", settings: device.settings, createdAt: clock.now, expiresAt: clock.now.addingTimeInterval(60))
            let fromDevice = ProjectionV2(snapshot: snapshot, runtime: RuntimeV2(), hosts: [:], grant: device)
            let fromToken = ProjectionV2(snapshot: snapshot, runtime: RuntimeV2(), hosts: [:], grant: token)
            for pane in [domain.paneA, domain.paneA2] {
                let session = try XCTUnwrap(snapshot.panes[pane]).sessionID
                XCTAssertEqual(
                    fromDevice.session(try XCTUnwrap(snapshot.sessions[session]), paneID: pane), fromToken.session(try XCTUnwrap(snapshot.sessions[session]), paneID: pane))
                XCTAssertEqual(fromDevice.pane(try XCTUnwrap(snapshot.panes[pane])), fromToken.pane(try XCTUnwrap(snapshot.panes[pane])))
            }
        }
    }

    // MARK: The automation socket

    func testADeviceKeyNeverAuthenticatesOnTheAutomationSocket() async throws {
        _ = try await pair(.all)
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        for presented in [AutomationGrant.base64URL(key), key.base64EncodedString(), key.map { String(format: "%02x", $0) }.joined()] {
            let reply = try await lastReply(session, request(1, "auth.authenticate", ["protocolVersion": .number(2), "token": .string(presented)]))
            XCTAssertEqual(appCode(reply), "AUTH_REQUIRED", presented)
        }
        let withKey = try await lastReply(
            session, request(2, "auth.authenticate", ["protocolVersion": .number(2), "publicKey": .string(AutomationGrant.base64URL(key))]))
        XCTAssertEqual(appCode(withKey), "AUTH_REQUIRED")
        expectEqual(await handler.authenticate(bearer: AutomationGrant.base64URL(key), connectionID: UUID()).failureCode, "AUTH_REQUIRED", "MCP too")
        XCTAssertEqual(domainV2.performed, [])
    }

    func testOtherUsersAreStillRejectedAndTokenGrantsKeepWorking() async throws {
        _ = try await pair()
        let (_, token) = try await store.create(name: "CI", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3_600)
        let stranger = ControlSession(peerUID: geteuid() &+ 1, handler: handler)
        let refused = await stranger.receive(request(1, "auth.authenticate", ["protocolVersion": .number(2), "token": .string(token)]))
        XCTAssertTrue(refused.close, "another user's peer is dropped before parsing")
        XCTAssertEqual(refused.output, Data())
        let session = ControlSession(peerUID: geteuid(), handler: handler)
        let accepted = try await lastReply(session, request(1, "auth.authenticate", ["protocolVersion": .number(2), "token": .string(token)]))
        XCTAssertNotNil(accepted["result"])
        XCTAssertNotNil(((accepted["result"] as? [String: Any])?["grant"] as? [String: Any])?["expiresAt"])
        let listed = try await lastReply(session, request(2, "space.list")); XCTAssertNotNil(listed["result"])
    }

    func testAnUnknownOrRevokedDeviceIsRefused() async throws {
        expectEqual(await handler.authenticate(deviceKey: key, connectionID: UUID(), path: .local).failureCode, "AUTH_REQUIRED")
        let grant = try await pair()
        let identity = try await signIn()
        try await store.revoke(grant.id)
        expectEqual(await handler.authenticate(deviceKey: key, connectionID: UUID(), path: .local).failureCode, "AUTH_REQUIRED")
        expectEqual(await call(identity, "space.list"), "AUTH_REQUIRED", "an open connection stops at its next call")
    }

    func testPairingTheSameDeviceAgainReplacesItsGrant() async throws {
        let first = try await pair([.viewOutput])
        let second = try await pair(.all)
        let grants = await store.grants
        XCTAssertEqual(grants.first { $0.id == first.id }?.revocationReason, .repaired)
        XCTAssertNotNil(grants.first { $0.id == first.id }?.revokedAt)
        expectEqual(await store.activeGrant(deviceKey: key)?.id, second.id)
    }

    // MARK: Migration

    func testAnOlderGrantsFileLoadsEveryGrantAndBecomesSchemaThreeOnlyWithADevice() async throws {
        let older = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        let (a, tokenA) = try await older.create(name: "A", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3_600)
        let (b, _) = try await older.create(name: "B", capabilities: [.sessionInput], spaceScope: .created, hostScope: .approved([]), lifetime: 3_600)
        older.recordCreatedSpace(domain.spaceA, grant: b.id)
        try await older.revoke(a.id)
        _ = try await older.create(name: "C", capabilities: [.themeRead], spaceScope: .all, hostScope: .all, lifetime: 3_600)
        let written = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(written["schemaVersion"] as? Int, 2, "no device, so older builds can still read it")
        let before = await older.grants

        await store.load()
        expectEqual(await store.grants, before)
        _ = try await pair()
        let after = await store.grants
        XCTAssertEqual(Array(after.prefix(3)), before)
        expectEqual(await store.activeGrant(token: tokenA), nil, "the revoked token grant stays revoked")
        XCTAssertEqual(after.first { $0.id == b.id }?.createdSpaces, [domain.spaceA])

        let reread = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reread.load()
        expectEqual(await reread.grants, after)
        expectFalse(await reread.loadFailed)
    }

    func testANewerFileIsNeverOverwritten() async throws {
        let newer = Data(#"{"schemaVersion": 4, "grants": [{"principal": "something new"}]}"#.utf8)
        try OwnerOnlyFile.publish(newer, to: url)
        await store.load()
        expectTrue(await store.loadFailed)
        do {
            _ = try await pair()
            XCTFail("a device was saved over a newer file")
        } catch {
            XCTAssertEqual(error as? GrantError, .readOnly)
        }
        XCTAssertEqual(try Data(contentsOf: url), newer)
    }

    func testASchemaTwoFileClaimingDevicesIsRefusedUntouched() async throws {
        _ = try await pair()
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["schemaVersion"] = 2
        let forged = try JSONSerialization.data(withJSONObject: json)
        try OwnerOnlyFile.publish(forged, to: url)
        let reread = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reread.load()
        expectTrue(await reread.loadFailed)
        XCTAssertEqual(try Data(contentsOf: url), forged)
    }

    /// The settings UI offers only device permissions, and the store enforces it too: a device grant edited to hold
    /// session.execute (which would show it `conversationId` and `folder`) is refused and stays as it was (FR-MC10).
    func testADeviceGrantNeverHoldsACapabilityBeyondItsPermissions() async throws {
        let grant = try await pair()
        var widened = grant.settings
        widened.capabilities.insert(.sessionExecute)
        do {
            try await store.update(grant.id, to: widened, expectedRevision: grant.revision, confirmedWidening: true)
            XCTFail("a device grant was given session.execute")
        } catch { XCTAssertEqual(error, .notADeviceCapability) }
        expectEqual(await store.activeGrant(deviceKey: key)?.settings.capabilities, DevicePermissions.defaults.capabilities)
        var all = grant.settings
        all.capabilities = DevicePermissions.all.capabilities
        let updated = try await store.update(grant.id, to: all, expectedRevision: grant.revision, confirmedWidening: true)
        XCTAssertEqual(updated.settings.capabilities, DevicePermissions.all.capabilities)
    }

    // MARK: Expiry

    func testADeviceNeverExpiresByDateButIsRevokedAfterNinetyDaysUnseen() async throws {
        let grant = try await pair()
        XCTAssertEqual(grant.expiresAt, .distantFuture)
        do {
            try await store.update(grant.id, to: grant.settings, lifetime: 3_600, expectedRevision: grant.revision, confirmedWidening: true)
            XCTFail("a device grant was given an expiry")
        } catch { XCTAssertEqual(error as? GrantError, .invalidExpiry) }
        // Seen every 89 days for years: still paired.
        for _ in 0..<20 {
            clock.advance(89 * 86_400)
            _ = try await signIn(path: .tailscale)
        }
        expectEqual(await store.activeGrant(deviceKey: key)?.device?.lastPath, .tailscale)
        let revoked = LockedIDs()
        await store.onRevocation { revoked.insert($0) }
        clock.advance(90 * 86_400)
        expectNil(await store.activeGrant(deviceKey: key))
        let stored = await store.grants.first { $0.id == grant.id }
        XCTAssertEqual(stored?.revocationReason, .unseen, "Settings → Remote Access can say why")
        XCTAssertEqual(revoked.ids, [grant.id], "open connections are told, as for any revocation")
        // It's saved, so a relaunch keeps it revoked.
        let reread = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await reread.load()
        expectEqual(await reread.grants.first?.revocationReason, .unseen)
    }

    func testAnUnseenDeviceIsRevokedWhenTheStoreFirstLoads() async throws {
        let grant = try await pair()
        clock.advance(91 * 86_400)
        let later = GrantStore(url: url, secrets: secrets, now: { [clock] in clock.now })
        await later.ensureLoaded()
        expectEqual(await later.grants.first { $0.id == grant.id }?.revocationReason, .unseen)
    }

    func testTheAutomationListLeavesDevicesToSettingsDevices() async throws {
        _ = try await pair()
        let (token, _) = try await store.create(name: "CI", capabilities: [.workspaceRead], spaceScope: .all, hostScope: .all, lifetime: 3_600)
        expectEqual(await store.grants.filter { !$0.isDevice }.map(\.id), [token.id])
    }
}

/// XCTest's assertions take autoclosures, which can't await; these take values.
private func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, message, file: file, line: line)
}
private func expectNil<T>(_ a: T?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) { XCTAssertNil(a, message, file: file, line: line) }
private func expectTrue(_ a: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(a, message, file: file, line: line) }
private func expectFalse(_ a: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) { XCTAssertFalse(a, message, file: file, line: line) }

private final class LockedIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [UUID] = []
    func insert(_ id: UUID) { lock.withLock { stored.append(id) } }
    var ids: [UUID] { lock.withLock { stored } }
}

extension Result {
    fileprivate var failureCode: String? {
        guard case .failure(let error) = self, let error = error as? ControlError else { return nil }
        return error.appCode ?? String(error.code)
    }
}

/// Fails the test (a skip would hide the failure).
private struct DeviceDidNotAuthenticate: Error { let reason: String }
