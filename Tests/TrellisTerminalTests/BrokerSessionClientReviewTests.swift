import Darwin
import Foundation
import TrellisBroker
import XCTest
@testable import TrellisTerminal

/// Review-driven: the app's broker client against the built `trellis-broker` (FR-R03).
@MainActor
final class BrokerSessionClientReviewTests: XCTestCase {
    private var launcher: BrokerLauncher?
    private var held: BrokerConnection?

    override func tearDown() async throws {
        held?.sendStopAll()
        try? await Task.sleep(for: .milliseconds(100))
        held?.close()
        held = nil
        if let launcher {
            if let path = launcher.discovery()?.socketPath, let connection = try? BrokerConnection.connect(socketPath: path, brokerExecutable: launcher.helperPath) {
                connection.sendStopAll()
                try? await Task.sleep(for: .milliseconds(100))
                connection.close()
            }
            try? FileManager.default.removeItem(at: launcher.stateDirectory)
        }
        launcher = nil
    }

    private func makeLauncher() throws -> BrokerLauncher {
        let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent(BrokerProtocol.helperName).path
        guard FileManager.default.isExecutableFile(atPath: helper) else { throw XCTSkip("Run `swift build` first to build \(BrokerProtocol.helperName).") }
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-broker-client-\(UUID())")
        let made = BrokerLauncher(stateDirectory: state, helperPath: helper, clientPath: try XCTUnwrap(BrokerLauncher.currentExecutable()), idleExit: 5)
        launcher = made
        return made
    }

    func testABrokerThatTurnsUsAwayIsNeverReplacedByASecondOne() async throws {
        let launcher = try makeLauncher()
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        // Another client holds the broker's only slot, as a just-quit app can for a moment.
        let deadline = Date().addingTimeInterval(3)
        while held == nil, Date() < deadline {
            if let connection = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath), (try? await connection.hello()) != nil {
                held = connection
            } else {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertNotNil(held)

        let client = BrokerSessionClient(launcher: launcher)
        let ready = await client.prepare()
        XCTAssertFalse(ready, "A live broker that refused us is not ready, and no second broker is started")
        XCTAssertEqual(launcher.discovery()?.socketPath, socket, "broker.json still names the live broker, so its sessions stay reachable")
        let listing = await client.existingSessions()
        XCTAssertNil(listing)
    }

    func testABrokerFromAnotherHelperPathIsNeverReplaced() async throws {
        let launcher = try makeLauncher()
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        // The same helper at another path, as after moving the app or App Translocation.
        let moved = launcher.stateDirectory.deletingLastPathComponent().appendingPathComponent("moved-\(UUID())")
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: moved) }
        let copy = moved.appendingPathComponent(BrokerProtocol.helperName).path
        try FileManager.default.copyItem(atPath: launcher.helperPath, toPath: copy)
        let elsewhere = BrokerLauncher(stateDirectory: launcher.stateDirectory, helperPath: copy, clientPath: try XCTUnwrap(BrokerLauncher.currentExecutable()), idleExit: 2)

        let client = BrokerSessionClient(launcher: elsewhere)
        let ready = await client.prepare()
        XCTAssertFalse(ready, "A live broker we can't verify is not used, and no second broker is started")
        XCTAssertEqual(launcher.discovery()?.socketPath, socket, "broker.json still names the live broker, so its sessions stay reachable")
        let listing = await client.existingSessions()
        XCTAssertNil(listing)
    }

    /// Updating Trellis replaces the helper a kept broker runs from: it is reported as replaced (not busy), never used or
    /// replaced silently, and Stop ends it so the next session starts a broker of this version.
    func testABrokerWhoseHelperAnUpdateReplacedCanBeStopped() async throws {
        let original = try makeLauncher()
        let install = original.stateDirectory.deletingLastPathComponent().appendingPathComponent("installed-\(UUID())")
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: install) }
        let helper = install.appendingPathComponent(BrokerProtocol.helperName).path
        try FileManager.default.copyItem(atPath: original.helperPath, toPath: helper)
        let launcher = BrokerLauncher(stateDirectory: original.stateDirectory, helperPath: helper, clientPath: original.clientPath, idleExit: 5)
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        // The update removes the running broker's file. (Right after a new file lands at the same path the kernel may still
        // resolve the old process's path through it; once its name is dropped, as for brokers kept across real updates, it
        // can't. A removed file is the deterministic form of that.)
        try FileManager.default.removeItem(atPath: helper)

        let client = BrokerSessionClient(launcher: launcher)
        let status = await client.status()
        XCTAssertEqual(status, .replaced)
        let listing = await client.existingSessions()
        XCTAssertEqual(listing, .incompatible, "Launch offers to stop it, as for another protocol version")
        let ready = await client.prepare()
        XCTAssertFalse(ready, "A replaced broker is never used, and no second broker is started while it runs")
        XCTAssertEqual(launcher.discovery()?.socketPath, socket)

        await client.stopIncompatibleBroker()
        XCTAssertFalse(BrokerFiles.isOwnedSocket(socket), "The replaced broker exited")
        XCTAssertNil(launcher.discovery())
        try FileManager.default.copyItem(atPath: original.helperPath, toPath: helper)
        let started = await client.prepare()
        XCTAssertTrue(started, "The next session starts a broker from the new helper")
        guard case .connected = await client.status() else { return XCTFail("The new broker isn't connected") }
        await client.detach()
    }

    /// A Sparkle update moves the old bundle into its cache instead of deleting it, so the running broker's file still
    /// resolves, elsewhere. Started as our helper's path, it is reported as replaced (not busy) and can be stopped.
    func testABrokerWhoseHelperAnUpdateMovedAwayCanBeStopped() async throws {
        let original = try makeLauncher()
        let base = original.stateDirectory.deletingLastPathComponent()
        let install = base.appendingPathComponent("installed-\(UUID())"), cache = base.appendingPathComponent("update-cache-\(UUID())")
        for directory in [install, cache] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { for directory in [install, cache] { try? FileManager.default.removeItem(at: directory) } }
        let helper = install.appendingPathComponent(BrokerProtocol.helperName).path
        try FileManager.default.copyItem(atPath: original.helperPath, toPath: helper)
        let launcher = BrokerLauncher(stateDirectory: original.stateDirectory, helperPath: helper, clientPath: original.clientPath, idleExit: 5)
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        // The update: the old helper moves to the cache, the new one lands where it was.
        try FileManager.default.moveItem(atPath: helper, toPath: cache.appendingPathComponent(BrokerProtocol.helperName).path)
        try FileManager.default.copyItem(atPath: original.helperPath, toPath: helper)

        let client = BrokerSessionClient(launcher: launcher)
        let status = await client.status()
        XCTAssertEqual(status, .replaced)
        let listing = await client.existingSessions()
        XCTAssertEqual(listing, .incompatible, "Launch offers to stop it")
        await client.stopIncompatibleBroker()
        XCTAssertFalse(BrokerFiles.isOwnedSocket(socket), "The moved broker exited")
        let started = await client.prepare()
        XCTAssertTrue(started, "The next session starts a broker from the new helper")
        await client.detach()
    }

    /// An answering socket of another program is still left alone: neither replaced nor stopped.
    func testAPeerThatIsNotOurHelperIsNeverTreatedAsReplaced() async throws {
        let launcher = try makeLauncher()
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        let other = BrokerLauncher(stateDirectory: launcher.stateDirectory, helperPath: "/usr/bin/true", clientPath: launcher.clientPath)
        let status = await BrokerSessionClient(launcher: other).status()
        XCTAssertEqual(status, .busy)
        await BrokerSessionClient(launcher: other).stopIncompatibleBroker()
        XCTAssertTrue(BrokerFiles.isOwnedSocket(socket), "A peer that doesn't carry our helper's name is never sent stopAll")
        XCTAssertEqual(launcher.discovery()?.socketPath, socket)
    }

    /// Settings → Sessions: the status never starts a broker, names a busy one, and describes a connected one.
    func testStatusReportsWithoutStartingABroker() async throws {
        let launcher = try makeLauncher()
        let idle = BrokerSessionClient(launcher: launcher)
        let none = await idle.status()
        XCTAssertEqual(none, .notRunning)
        XCTAssertNil(launcher.discovery(), "Asking for the status started nothing")

        let client = BrokerSessionClient(launcher: launcher)
        let ready = await client.prepare()
        XCTAssertTrue(ready)
        guard case .connected(let details) = await client.status() else { return XCTFail("No status") }
        XCTAssertGreaterThan(details.processID, 0)
        XCTAssertEqual(details.protocolVersion, BrokerProtocol.version)
        XCTAssertEqual(details.running, 0)
        XCTAssertEqual(details.socketPath, launcher.discovery()?.socketPath)
        XCTAssertEqual(details.clientPath, launcher.clientPath)
        await client.detach()

        // Another client holding the broker's only slot shows as busy.
        // The broker frees the slot when it sees the detached client's socket close, so the first tries may be turned away.
        let socket = try XCTUnwrap(launcher.discovery()?.socketPath)
        let deadline = Date().addingTimeInterval(3)
        while held == nil, Date() < deadline {
            if let connection = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath), (try? await connection.hello()) != nil {
                held = connection
            } else {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertNotNil(held)
        let other = await BrokerSessionClient(launcher: launcher).status()
        XCTAssertEqual(other, .busy)
    }

    /// Stop right after another connection (a status check, a just-quit app) still held the broker's only slot: the first
    /// stop is turned away unread, so it is asked again until the broker has gone.
    func testStopIsAskedAgainWhileAnEarlierConnectionHoldsTheBroker() async throws {
        let launcher = try makeLauncher()
        let socket = try launcher.spawn()
        launcher.publish(socketPath: socket)
        let deadline = Date().addingTimeInterval(3)
        var holder: BrokerConnection?
        while holder == nil, Date() < deadline {
            if let connection = try? BrokerConnection.connect(socketPath: socket, brokerExecutable: launcher.helperPath), (try? await connection.hello()) != nil {
                holder = connection
            } else {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let busy = try XCTUnwrap(holder)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            busy.close()
        }
        let client = BrokerSessionClient(launcher: launcher)
        await client.stopIncompatibleBroker()
        XCTAssertFalse(BrokerFiles.isOwnedSocket(socket), "The broker stopped once the slot was free")
        XCTAssertNil(launcher.discovery())
    }
}
