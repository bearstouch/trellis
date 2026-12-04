import XCTest
@testable import TrellisCore

/// FR-H10: a saved host can require post-quantum hybrid key exchange.
final class PostQuantumHostTests: XCTestCase {
    private let secret = Data("s3cret-PASSWORD-VALUE".utf8)
    private let kexOption = "KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com"

    private func library() async throws -> (HostLibrary, MemoryHostStorage, MemoryHostSecrets, SavedHost) {
        let storage = MemoryHostStorage(), secrets = MemoryHostSecrets()
        let library = HostLibrary(storage: storage, secrets: secrets)
        let host = try await library.create(HostDraft(name: "Prod", destination: "prod", user: "deploy"))
        return (library, storage, secrets, try await library.setPassword(id: host.id, .save(secret, requiresUserPresence: false), expectedRevision: host.revision))
    }

    func testRequirementAddsOnlyHybridKexBeforeDestination() throws {
        let draft = HostDraft(name: "Prod", destination: "prod-api", user: "deploy", port: "2222", requirePostQuantum: true)
        let host = SavedHost(id: UUID(), draft: try draft.validated(isRegularFile: { _ in false }), revision: 1)
        XCTAssertEqual(
            host.connectionLaunch, .process(executable: "/usr/bin/ssh", arguments: ["-p", "2222", "-l", "deploy", "-o", kexOption, "--", "prod-api"], directory: nil))
        XCTAssertEqual(host.sshOptions.suffix(2), ["-o", kexOption], "Remote-workspace links share these options")
        // Only hybrid post-quantum algorithms: no classical fallback.
        XCTAssertTrue(SavedHost.postQuantumKexAlgorithms.allSatisfy { $0.hasPrefix("mlkem") || $0.hasPrefix("sntrup") })
        var off = draft
        off.requirePostQuantum = false
        XCTAssertEqual(
            SavedHost(id: UUID(), draft: try off.validated(isRegularFile: { _ in false }), revision: 1).sshOptions, ["-p", "2222", "-l", "deploy"],
            "Off leaves the arguments exactly as before")
    }

    func testToggleAdvancesConnectionRevisionButKeepsPassword() async throws {
        let (library, _, secrets, saved) = try await library()
        let on = try await library.update(
            id: saved.id, HostDraft(name: "Prod", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
        XCTAssertTrue(on.requirePostQuantum)
        XCTAssertGreaterThan(on.connectionRevision, saved.connectionRevision, "Approvals bind to the new arguments")
        XCTAssertEqual(on.savedPassword, saved.savedPassword, "The server is the same, so the password stays")
        XCTAssertEqual(secrets[saved.id], secret)
        let stale = await library.password(hostID: saved.id, connectionRevision: saved.connectionRevision, gate: FixedGate(allow: true))
        XCTAssertNil(stale, "A session started before the change can't read the password")
        let current = await library.password(hostID: saved.id, connectionRevision: on.connectionRevision, gate: FixedGate(allow: true))
        XCTAssertEqual(current, secret)

        let off = try await library.update(id: saved.id, HostDraft(name: "Prod", destination: "prod", user: "deploy"), expectedRevision: on.revision)
        XCTAssertGreaterThan(off.connectionRevision, on.connectionRevision, "Turning it off advances the revision too")
        XCTAssertNotNil(off.savedPassword)
    }

    func testToggleWithServerChangeStillDropsPassword() async throws {
        let (library, _, secrets, saved) = try await library()
        let moved = try await library.update(
            id: saved.id, HostDraft(name: "Prod", destination: "elsewhere", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
        XCTAssertNil(moved.savedPassword)
        XCTAssertNil(secrets[saved.id])
    }

    func testRenameWithRequirementKeepsConnectionRevision() async throws {
        let (library, _, _, saved) = try await library()
        let on = try await library.update(
            id: saved.id, HostDraft(name: "Prod", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
        let renamed = try await library.update(
            id: saved.id, HostDraft(name: "Prod API", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: on.revision)
        XCTAssertEqual(renamed.connectionRevision, on.connectionRevision)
    }

    func testImportReplacementTogglingRequirementKeepsPassword() async throws {
        let (library, _, secrets, saved) = try await library()
        var changes = HostLibrary.ImportChanges()
        changes.replacements = [
            (id: saved.id, draft: HostDraft(name: "Prod", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
        ]
        _ = try await library.applyImport(changes)
        let first = await library.hosts.first
        let imported = try XCTUnwrap(first)
        XCTAssertTrue(imported.requirePostQuantum)
        XCTAssertNotNil(imported.savedPassword)
        XCTAssertEqual(secrets[saved.id], secret)
        XCTAssertGreaterThan(imported.connectionRevision, saved.connectionRevision)
    }

    func testFailedWriteKeepsPreviousHost() async throws {
        let (library, storage, _, saved) = try await library()
        storage.failWrites = true
        do {
            _ = try await library.update(
                id: saved.id, HostDraft(name: "Prod", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
            XCTFail("Write failure ignored")
        } catch {}
        let hosts = await library.hosts
        XCTAssertEqual(hosts, [saved])
    }

    func testHostFileOmitsKeyWhenOffAndRoundTripsWhenOn() async throws {
        let (library, storage, _, saved) = try await library()
        let before = try XCTUnwrap(storage.data)
        XCTAssertNil(before.range(of: Data("requirePostQuantum".utf8)), "Hosts without the requirement are written as before")
        XCTAssertFalse(try HostLibraryCodec.decode(before).hosts[0].requirePostQuantum)
        _ = try await library.update(
            id: saved.id, HostDraft(name: "Prod", destination: "prod", user: "deploy", requirePostQuantum: true), expectedRevision: saved.revision)
        let after = try XCTUnwrap(storage.data)
        XCTAssertTrue(try HostLibraryCodec.decode(after).hosts[0].requirePostQuantum)
        let reloaded = HostLibrary(storage: storage)
        let loaded = await reloaded.load()
        XCTAssertTrue(loaded)
        let hosts = await reloaded.hosts
        XCTAssertEqual(hosts.first?.requirePostQuantum, true)
    }

    func testAliasImportUsesNewHostDefault() async throws {
        let library = HostLibrary(storage: MemoryHostStorage())
        let strict = try await library.importAliases(["a"], requirePostQuantum: true)
        let plain = try await library.importAliases(["b"])
        XCTAssertEqual(strict.map(\.requirePostQuantum), [true])
        XCTAssertEqual(plain.map(\.requirePostQuantum), [false])
    }

    func testSettingsDefaultIsOffAndOlderSettingsDecode() throws {
        XCTAssertFalse(AppearanceSettings().newHostsRequirePostQuantum)
        var settings = AppearanceSettings()
        settings.newHostsRequirePostQuantum = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(try JSONDecoder().decode(AppearanceSettings.self, from: data).newHostsRequirePostQuantum)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "newHostsRequirePostQuantum")
        let older = try JSONSerialization.data(withJSONObject: object)
        XCTAssertFalse(try JSONDecoder().decode(AppearanceSettings.self, from: older).newHostsRequirePostQuantum)
        XCTAssertFalse(settings.terminalRenderingDiffers(from: AppearanceSettings()), "The default never redraws terminals")
    }

    func testNoSharedKeyExchangeStopsAutomaticAttempts() {
        let output = "Unable to negotiate with 10.0.0.2 port 22: no matching key exchange method found. Their offer: curve25519-sha256,ecdh-sha2-nistp256\n"
        guard case .needsInput(_, let reason) = RemoteSSHDiagnosis.classify(exitCode: 255, output: output) else { return XCTFail("Retried on its own") }
        XCTAssertEqual(reason, .keyExchangeUnsupported)
    }
}
