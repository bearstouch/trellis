import Foundation
import XCTest
import TrellisCore

@testable import TrellisLinkServer

/// MC-28: the listener follows Tailscale (stopped, signed out, running, a new address) with no user action, and nothing is
/// read while the switches are off.
final class LinkCoordinatorTests: XCTestCase {
    final class FakeTailscale: @unchecked Sendable {
        private let lock = NSLock()
        private var value = TailscaleStatus(backend: .stopped)
        private(set) var reads = 0
        var status: TailscaleStatus {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
        func read() -> TailscaleStatus {
            lock.withLock {
                reads += 1; return value
            }
        }
    }

    func testTheTailscaleListenerFollowsTailscaleWithoutUserAction() async throws {
        let harness = LinkHarness()
        defer { harness.server.stop() }
        let tailscale = FakeTailscale()
        let reports = Inbox<LinkServerStatus>()
        let coordinator = LinkCoordinator(
            server: harness.server, interfaces: { [] }, tailscale: { tailscale.read() }, interval: 3600, sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            report: { reports.append($0) })
        await coordinator.apply(MobileLinkSettings())
        XCTAssertEqual(tailscale.reads, 0, "nothing is read while both switches are off")
        await coordinator.apply(MobileLinkSettings(allowTailscale: true))
        XCTAssertEqual(reports.last?.tailscale, .waiting(.tailscale(.stopped)), "Settings says it is waiting for Tailscale")
        tailscale.status = TailscaleStatus(backend: .needsLogin)
        await coordinator.refresh()
        XCTAssertEqual(reports.last?.tailscale, .waiting(.tailscale(.needsLogin)))
        // Tailscale comes up: the coordinator tries to listen on its address (not this test Mac's, so it reports why).
        tailscale.status = TailscaleStatus(backend: .connected, dnsName: "mac.tail1234.ts.net", addresses: ["100.64.0.9"])
        await coordinator.refresh()
        guard case .failed? = reports.last?.tailscale else { return XCTFail("\(String(describing: reports.last))") }
        XCTAssertEqual(reports.last?.local, .off)
        let count = reports.all.count
        await coordinator.refresh()
        XCTAssertEqual(reports.all.count, count + 1, "a failed listener is retried on the next look")
        await coordinator.stop()
    }
}
