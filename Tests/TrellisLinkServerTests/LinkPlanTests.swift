import Foundation
import XCTest
import TrellisControl
import TrellisCore

@testable import TrellisLinkServer

/// MC-7 and MC-28: which addresses each switch covers, with Tailscale's status injected.
final class LinkPlanTests: XCTestCase {
    private let interfaces = [
        NetworkInterfaceAddress(interface: "en0", address: "192.168.1.20"), NetworkInterfaceAddress(interface: "en0", address: "2001:db8::20"),
        NetworkInterfaceAddress(interface: "utun4", address: "100.101.102.103"), NetworkInterfaceAddress(interface: "utun4", address: "fd7a:115c:a1e0::1")
    ]
    private let connected = TailscaleStatus(backend: .connected, dnsName: "mac.tail1234.ts.net", addresses: ["100.101.102.103", "fd7a:115c:a1e0::1"])

    private func addresses(_ plan: LinkPlan, _ path: DevicePath) -> [String] { plan.bindings.filter { $0.path == path }.map(\.address) }

    func testBothSwitchesAreOffByDefaultAndNothingIsBound() {
        let plan = LinkPlan(settings: MobileLinkSettings(), interfaces: interfaces, tailscale: connected)
        XCTAssertTrue(plan.bindings.isEmpty)
        XCTAssertNil(plan.localWaiting); XCTAssertNil(plan.tailscaleWaiting)
        XCTAssertEqual(MobileLinkSettings().port, 47_821)
    }

    func testTheLocalSwitchCoversLocalInterfacesButNeverTailscaleOnes() {
        let plan = LinkPlan(settings: MobileLinkSettings(allowLocalNetwork: true), interfaces: interfaces, tailscale: connected)
        XCTAssertEqual(addresses(plan, .local), ["192.168.1.20", "2001:db8::20"])
        XCTAssertTrue(addresses(plan, .tailscale).isEmpty)
        XCTAssertTrue(plan.bindings.allSatisfy { $0.port == 47_821 })
    }

    func testTheTailscaleSwitchCoversTailscaleAddressesOnlyAndNeverAWiFiAddress() {
        let plan = LinkPlan(settings: MobileLinkSettings(allowTailscale: true, port: 50_000), interfaces: interfaces, tailscale: connected)
        XCTAssertEqual(addresses(plan, .tailscale), ["100.101.102.103", "fd7a:115c:a1e0::1"])
        XCTAssertTrue(addresses(plan, .local).isEmpty, "with only Tailscale on, the Wi-Fi address has no listener")
        XCTAssertEqual(plan.tailscaleName, "mac.tail1234.ts.net")
        XCTAssertTrue(plan.bindings.allSatisfy { $0.port == 50_000 })
    }

    func testTailscaleNotRunningWaitsWithNothingBound() {
        for backend in [TailscaleBackend.notInstalled, .stopped, .needsLogin] {
            let plan = LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: interfaces, tailscale: TailscaleStatus(backend: backend))
            XCTAssertTrue(plan.bindings.isEmpty)
            XCTAssertEqual(plan.tailscaleWaiting, .tailscale(backend))
        }
        // Unknown status counts as not running.
        XCTAssertEqual(LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: [], tailscale: nil).tailscaleWaiting, .tailscale(.notInstalled))
    }

    func testATailscaleAddressChangeMovesTheBinding() {
        var moved = connected
        moved.addresses = ["100.64.0.9"]
        let before = LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: interfaces, tailscale: connected)
        let after = LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: interfaces, tailscale: moved)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(addresses(after, .tailscale), ["100.64.0.9"])
    }

    func testAddressesOutsideTailscalesRangesReportedByStatusAreIgnored() {
        var odd = connected
        odd.addresses = ["192.168.1.20"]
        let plan = LinkPlan(settings: MobileLinkSettings(allowTailscale: true), interfaces: interfaces, tailscale: odd)
        XCTAssertTrue(plan.bindings.isEmpty)
        XCTAssertEqual(plan.tailscaleWaiting, .noNetwork)
    }

    func testNoNetworkWaitsForOne() {
        let plan = LinkPlan(settings: MobileLinkSettings(allowLocalNetwork: true), interfaces: [], tailscale: nil)
        XCTAssertEqual(plan.localWaiting, .noNetwork)
    }

    func testSettingsDecodeWithDefaultsAndRefuseABadPort() throws {
        let decoded = try JSONDecoder().decode(MobileLinkSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, MobileLinkSettings())
        XCTAssertFalse(MobileLinkSettings(port: 80).isValid)
        // An older workspace file without the key, and a newer one with it, both load.
        var settings = WorkspaceSettings()
        let plain = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("mobileLink"), "unchanged settings aren't written")
        settings.mobileLink = MobileLinkSettings(allowTailscale: true, port: 50_001)
        let round = try JSONDecoder().decode(WorkspaceSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertEqual(round.mobileLink, settings.mobileLink)
    }
}
