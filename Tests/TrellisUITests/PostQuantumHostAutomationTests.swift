import XCTest
import TrellisCore
@testable import TrellisUI

/// FR-H10 through protocol 2 and a real launch: the requirement reaches ssh's argv, and changing it needs session.execute.
final class PostQuantumHostAutomationTests: XCTestCase {
    @MainActor
    func testRequirementThroughTheAPIReachesSshAndInvalidatesApprovals() async throws {
        let v = try HarnessV2()
        defer { v.cleanUp() }
        try await v.grant("full")
        try await v.grant("writer", [.hostRead, .hostWrite])

        let plain = object(try await v.ok("host.create", ["name": "Plain", "destination": "plain"]), "host")
        XCTAssertEqual(plain["requirePostQuantum"] as? Bool, false)
        v.base.hosts.newHostsRequirePostQuantum = { true }
        let strict = object(try await v.ok("host.create", ["name": "Strict", "destination": "strict"]), "host")
        XCTAssertEqual(strict["requirePostQuantum"] as? Bool, true, "An omitted param takes the new-host default")
        let explicit = object(try await v.ok("host.create", ["name": "Off", "destination": "off", "requirePostQuantum": false]), "host")
        XCTAssertEqual(explicit["requirePostQuantum"] as? Bool, false, "An explicit param beats the default")

        let strictID = try XCTUnwrap(strict["id"] as? String)
        let weaken = try await v.call("host.update", ["id": strictID, "requirePostQuantum": false], as: "writer")
        XCTAssertEqual(details(weaken)?["missing"] as? [String], ["session.execute"])
        XCTAssertEqual(v.base.hosts.hosts.first { $0.id.uuidString.lowercased() == strictID }?.requirePostQuantum, true, "A refused change changes nothing")

        let off = object(try await v.ok("host.update", ["id": strictID, "requirePostQuantum": false]), "host")
        XCTAssertEqual(off["requirePostQuantum"] as? Bool, false)
        XCTAssertGreaterThan(try XCTUnwrap(off["connectionRevision"] as? Int), try XCTUnwrap(strict["connectionRevision"] as? Int))
        let on = object(try await v.ok("host.update", ["id": strictID, "requirePostQuantum": true]), "host")
        XCTAssertEqual(on["requirePostQuantum"] as? Bool, true)

        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ssh-\(UUID().uuidString)")
        try Data("#!/bin/sh\nprintf 'FAKE-SSH %s\\n' \"$*\"\nexec /bin/sleep 30\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        defer { try? FileManager.default.removeItem(at: fake) }
        v.model.sshExecutable = fake.path
        v.model.resolveHost = { [hosts = v.base.hosts] id in await hosts.host(id) }
        let space = object(try await v.ok("space.create", ["name": "Ops"]), "space")
        let connected = try await v.ok("host.connect", ["hostId": strictID, "placement": ["kind": "tab", "spaceId": try XCTUnwrap(space["id"] as? String)]])
        let pane = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(object(connected, "pane")["id"] as? String)))
        try await NativeTerminalHandle(try XCTUnwrap(v.model.terminals[pane]))
            .waitFor("FAKE-SSH -o KexAlgorithms=mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com -- strict")
    }
}
