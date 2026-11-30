import Foundation
import TrellisCore

/// **Keep this Mac awake while agents run** (FR-MC15, MC-24): one system activity, held only while the setting is on and
/// an agent pane is working, so a phone can still reach the Mac. It keeps idle sleep away, not a closed lid.
@MainActor
public final class KeepAwake {
    public typealias Begin = @MainActor (String) -> any NSObjectProtocol
    public typealias End = @MainActor (any NSObjectProtocol) -> Void

    private let begin: Begin
    private let end: End
    private var activity: (any NSObjectProtocol)?

    public init(
        begin: @escaping Begin = { ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: $0) },
        end: @escaping End = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.begin = begin; self.end = end
    }

    public var isHolding: Bool { activity != nil }

    /// Holds the activity when `wanted`, releases it otherwise; repeated calls change nothing.
    public func hold(_ wanted: Bool) {
        if wanted, activity == nil {
            activity = begin("Trellis keeps this Mac awake while an agent is working, so your phone can reach it.")
        } else if !wanted {
            release()
        }
    }

    public func release() {
        guard let activity else { return }
        self.activity = nil
        end(activity)
    }
}

extension AppWorkspaceModel {
    /// Called when agent states or the setting change.
    func updateKeepAwake() {
        keepAwake.hold(mobileLink.keepAwakeWhileAgentsWork && agentStates.values.contains { $0.state == .working })
    }
}
