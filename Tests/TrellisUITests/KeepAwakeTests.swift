import AppKit
import XCTest
import TrellisCore
@testable import TrellisUI

/// MC-24: **Keep this Mac awake while agents run** holds one system activity only while it is on and an agent works.
@MainActor
final class KeepAwakeTests: XCTestCase {
    private final class Activities {
        var begun = 0, ended = 0
        var held: Int { begun - ended }
    }

    private func model() throws -> (AppWorkspaceModel, Activities) {
        _ = NSApplication.shared
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "trellis.tests.\(UUID())"))
        let model = AppWorkspaceModel(store: try WorkspaceStore(), preferences: preferences)
        let activities = Activities()
        model.keepAwake = KeepAwake(
            begin: { _ in
                activities.begun += 1; return NSObject()
            }, end: { _ in activities.ended += 1 })
        return (model, activities)
    }

    private func agent(_ signal: AgentSignal?) -> AgentStateReducer {
        var reducer = AgentStateReducer(integration: .claudeHooks)
        if let signal { reducer.apply(signal) }
        return reducer
    }

    func testOffByDefaultHoldsNothingWhileAnAgentWorks() throws {
        let (model, activities) = try model()
        XCTAssertFalse(model.mobileLink.keepAwakeWhileAgentsWork)
        model.agentStates[UUID()] = agent(.hook(.working))
        XCTAssertEqual(activities.begun, 0)
        XCTAssertFalse(model.keepAwake.isHolding)
    }

    func testOnItHoldsOneActivityWhileAnyAgentWorksAndReleasesItWhenTheLastStops() throws {
        let (model, activities) = try model()
        XCTAssertTrue(model.applyMobileLink(MobileLinkSettings(keepAwakeWhileAgentsWork: true)))
        XCTAssertEqual(activities.begun, 0, "no agent works yet")
        let first = UUID(), second = UUID()
        model.agentStates[first] = agent(.hook(.working))
        model.agentStates[second] = agent(.hook(.working))
        XCTAssertEqual(activities.held, 1)
        XCTAssertEqual(activities.begun, 1, "one activity, however many agents")
        model.agentStates[first] = agent(.hook(.needsInput))
        XCTAssertEqual(activities.held, 1, "another agent still works")
        model.agentStates[second] = agent(.hook(.done))
        XCTAssertEqual(activities.held, 0)
        XCTAssertFalse(model.keepAwake.isHolding)
        model.agentStates[second] = agent(.hook(.working))
        model.agentStates.removeValue(forKey: second)
        XCTAssertEqual(activities.held, 0, "a closed pane's agent no longer counts")
    }

    func testTurningItOffOrQuittingReleasesTheActivity() throws {
        let (model, activities) = try model()
        model.applyMobileLink(MobileLinkSettings(keepAwakeWhileAgentsWork: true))
        model.agentStates[UUID()] = agent(.hook(.working))
        XCTAssertEqual(activities.held, 1)
        model.applyMobileLink(MobileLinkSettings())
        XCTAssertEqual(activities.held, 0)
        model.applyMobileLink(MobileLinkSettings(keepAwakeWhileAgentsWork: true))
        XCTAssertEqual(activities.held, 1, "back on while the agent still works")
        // What the app does when it quits.
        model.keepAwake.release()
        XCTAssertEqual(activities.held, 0)
        model.keepAwake.release()
        XCTAssertEqual(activities.ended, 2, "released once")
    }

    func testTheSettingDoesNotMoveTheListeners() throws {
        let (model, _) = try model()
        var moved = 0
        model.onMobileLinkSettingsChanged = { _ in moved += 1 }
        model.applyMobileLink(MobileLinkSettings(keepAwakeWhileAgentsWork: true))
        XCTAssertEqual(moved, 0)
        model.applyMobileLink(MobileLinkSettings(allowLocalNetwork: true, keepAwakeWhileAgentsWork: true))
        XCTAssertEqual(moved, 1)
    }

    func testTheSettingIsSavedAndOldSettingsReadAsOff() throws {
        let on = MobileLinkSettings(allowTailscale: true, keepAwakeWhileAgentsWork: true)
        XCTAssertEqual(try JSONDecoder().decode(MobileLinkSettings.self, from: try JSONEncoder().encode(on)), on)
        let old = try JSONDecoder().decode(MobileLinkSettings.self, from: Data(#"{"allowLocalNetwork": true, "allowTailscale": false, "port": 47821}"#.utf8))
        XCTAssertFalse(old.keepAwakeWhileAgentsWork)
    }

    /// The system's own list of power assertions shows the activity while it is held, and not after.
    func testTheRealActivityShowsInTheSystemsAssertions() throws {
        func assertions() throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); process.arguments = ["-g", "assertions"]; process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // Only this test process's lines: a running Trellis may hold the same activity.
            let mine = "pid \(ProcessInfo.processInfo.processIdentifier)("
            return String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.contains(mine) }.joined(separator: "\n")
        }
        let reason = "Trellis keeps this Mac awake while an agent is working"
        let keepAwake = KeepAwake()
        keepAwake.hold(true)
        XCTAssertTrue(keepAwake.isHolding)
        XCTAssertTrue(try assertions().contains(reason))
        keepAwake.hold(false)
        XCTAssertFalse(keepAwake.isHolding)
        XCTAssertFalse(try assertions().contains(reason))
    }
}
