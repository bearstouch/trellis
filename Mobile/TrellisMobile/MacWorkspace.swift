import LocalAuthentication
import Observation
import SwiftUI
import TrellisLink
import TrellisMobileTerminal

/// Where the app is (MC-11, MC-12, MC-16): the same path drives the iPhone's stack and the iPad's sidebar and detail, so a
/// narrow iPad window falls back to the iPhone layout without losing the selected pane.
enum Route: Hashable {
    case mac(String)
    case macInfo(String)
    case space(mac: String, space: String)
    case terminal(mac: String, pane: String)

    var isTerminal: Bool { if case .terminal = self { true } else { false } }
}

/// One Mac's spaces, tabs, panes and agents (FR-MC09, MC-11), kept current from the `workspace`, `session`, `agent` and
/// `grant` topics. An agent's state is applied as it arrives; any other change takes a fresh `workspace.get`, at most a
/// tenth of a second later, so the Mac's changes show within a second on the same network. While the Mac can't be reached
/// the last snapshot stays, read as past (MC-15).
@MainActor @Observable
final class MacWorkspace {
    let macID: String
    private(set) var model: MobileWorkspace?
    /// Connected and refreshed since: states read as live only then.
    private(set) var live = false
    private(set) var loadProblem: String?
    /// "That tab closed on your Mac." shown once on the space it returned to.
    var notice: String?

    /// The Mac: a `LinkSession`, or the on-device `DemoMac`.
    @ObservationIgnored let session: any MacConnection
    /// **Require Face ID to send**, shared by every Mac.
    @ObservationIgnored var gate: SendGate?
    @ObservationIgnored private var agents: LinkJSON?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var mirrors: [ObjectIdentifier: WeakMirror] = [:]

    init(macID: String, session: any MacConnection) { self.macID = macID; self.session = session }

    func handle(_ update: LinkSession.Update) {
        switch update {
        case .state(.connected): break  // Live once refreshed (`.reconnected` follows).
        case .state:
            live = false
            refreshTask?.cancel(); refreshTask = nil
        case .reconnected:
            refresh(after: 0)
            for mirror in activeMirrors { mirror.reconnected() }
        case .resnapshot: refresh(after: 0)
        case .event(let params): event(params)
        case .mac: break
        }
    }

    private func event(_ params: LinkJSON) {
        switch params["type"]?.string {
        case "session.output":
            let session = params["resource"]?["id"]?.string
            for mirror in activeMirrors where mirror.sessionID == session { mirror.output(params["data"] ?? .null) }
        case "session.resized":
            // The Mac's terminal has a new grid: its mirror attaches again at that size (MC-12).
            let session = params["resource"]?["id"]?.string
            for mirror in activeMirrors where mirror.sessionID == session { mirror.reattach() }
            return
        default:
            guard var current = model else { refresh(after: 0); return }
            if current.apply(event: params) { model = current } else { refresh(after: 0.1) }
        }
    }

    /// A fresh snapshot after `delay`; calls in the meantime share it.
    func refresh(after delay: TimeInterval = 0) {
        // One is under way: its answer may predate this change, so it loads once more.
        guard refreshTask == nil else { if refreshing { again = true }; return }
        refreshTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }

    private func load() async {
        defer { refreshTask = nil }
        guard !refreshing else { again = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            again = false
            do {
                let workspace = try await session.call("workspace.get", ["include": .array([.string("tabs"), .string("panes"), .string("agents")])])
                if agents == nil { agents = try? await session.call("agent.list") }
                let grant = try? await session.call("grant.get")
                model = MobileWorkspace(workspace: workspace, agents: agents, grant: grant.map { $0["grant"] ?? $0 })
                loadProblem = nil
                live = true
            } catch .connectionLost {
                live = false
            } catch {
                loadProblem = "Your Mac didn't send its spaces. Pull to try again."
            }
        } while again
    }

    // MARK: Mirrors

    func mirror(pane: String) -> MirrorController {
        let mirror = MirrorController(paneID: pane, workspace: self)
        mirrors[ObjectIdentifier(mirror)] = WeakMirror(value: mirror)
        return mirror
    }

    private var activeMirrors: [MirrorController] {
        mirrors = mirrors.filter { $0.value.value != nil }
        return mirrors.values.compactMap(\.value)
    }

    private struct WeakMirror { weak var value: MirrorController? }
}

/// A pane's live terminal (FR-MC11, MC-12 to MC-14). It subscribes to the session's output, then attaches, and joins the
/// two exactly (`MirrorSplicer`); a gap, a hole, a resize or a new connection attaches again. Input goes out in order, one
/// call at a time with an `idempotencyKey`; whatever can't be sent now is dropped and said, never queued for later.
@MainActor @Observable
final class MirrorController {
    enum Phase: Equatable {
        case attaching
        case live
        case ended
        case notAllowed
    }

    let paneID: String
    private(set) var sessionID: String?
    private(set) var phase: Phase = .attaching
    /// A failure in words ("Not sent: …"), until the next action.
    var notice: String?
    private(set) var controlArmed = false

    @ObservationIgnored let feed = MirrorFeed(columns: 80, rows: 24)
    @ObservationIgnored private weak var workspace: MacWorkspace?
    @ObservationIgnored private var splicer = MirrorSplicer()
    @ObservationIgnored private var latch = ControlLatch()
    @ObservationIgnored private var subscriptionID: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attaching = false
    @ObservationIgnored private var attachAgain = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var pending: [UInt8] = []
    @ObservationIgnored private var sending = false
    /// FR-MC21: ask the Mac for the phone's grid before the next attach. Set on opening, reconnecting (the Mac gave the
    /// old connection's size back), a width change and **Fit to Screen**; not on every attach, so the Mac's **Use This
    /// Mac's Size** holds until one of those.
    @ObservationIgnored private var wantsSize = true
    /// The session this phone's size was set for, to give back on close.
    @ObservationIgnored private var sizedSession: String?

    init(paneID: String, workspace: MacWorkspace) {
        self.paneID = paneID; self.workspace = workspace
        feed.onInput = { [weak self] bytes in self?.typed(bytes) }
        feed.onFittingColumnsChanged = { [weak self] in self?.fitToScreen() }
    }

    /// Asks the Mac to give the session the phone's grid again, then attaches at it.
    func fitToScreen() {
        wantsSize = true
        reattach()
    }

    private var session: (any MacConnection)? { workspace?.session }

    // MARK: Attaching

    /// Follows `session`, or the pane's new session after a restart.
    func open(session id: String?) {
        guard id != sessionID || phase == .ended || closed else { return }
        let previous = subscriptionID
        sessionID = id; subscriptionID = nil; closed = false
        generation += 1
        if let previous, let session { Task { _ = try? await session.call("events.unsubscribe", ["subscriptionId": .string(previous)]) } }
        guard id != nil else { phase = .ended; return }
        wantsSize = true
        reattach()
    }

    /// The connection changed: its subscriptions are gone, so subscribe and attach again.
    func reconnected() {
        // An attach under way may still answer from the old connection: its generation is over.
        subscriptionID = nil; generation += 1
        wantsSize = true
        reattach()
    }

    func reattach() {
        guard !closed else { return }
        guard attaching == false else { attachAgain = true; return }
        attaching = true
        generation += 1
        let mine = generation
        Task {
            defer {
                attaching = false
                if attachAgain { attachAgain = false; reattach() }
            }
            await attach(mine)
        }
    }

    private func attach(_ mine: Int) async {
        guard let session, let id = sessionID, !closed else { return }
        splicer.reset()
        if phase != .ended { phase = .attaching }
        do {
            if subscriptionID == nil {
                // Subscribed first, so no output after the attach cursor is missed.
                let answer = try await session.call("events.subscribe", ["topics": .array([.string("output")]), "resourceIds": .array([.string(id)])])
                let subscription = answer["subscriptionId"]?.string
                // Closed, switched to another session or reconnected meanwhile: the subscription is no one's, so it can't
                // pile up against the Mac's 16 per connection.
                guard mine == generation, id == sessionID else {
                    if let subscription { _ = try? await session.call("events.unsubscribe", ["subscriptionId": .string(subscription)]) }
                    return
                }
                subscriptionID = subscription
            }
            if wantsSize, let grid = feed.fittingGrid {
                wantsSize = false
                // Applied on the Mac before it answers, so the attach below is already at this size. A refusal leaves the
                // Mac's size, which still shows (zoomed).
                let size: LinkJSON = .object(["columns": .number(Double(grid.columns)), "rows": .number(Double(grid.rows))])
                if (try? await session.call("session.setViewSize", ["id": .string(id), "size": size])) != nil {
                    // Closed, or on another session, while the Mac answered: `close` had nothing to give back yet, and
                    // nothing here views this session, so it's given back now.
                    if closed || id != sessionID { _ = try? await session.call("session.setViewSize", ["id": .string(id)]) } else { sizedSession = id }
                }
                guard mine == generation, id == sessionID else { return }
            }
            let mirror = try await session.call("session.attachMirror", ["id": .string(id)])
            guard mine == generation, id == sessionID else { return }
            guard let columns = mirror["columns"]?.number, let rows = mirror["rows"]?.number, let cursor = mirror["cursor"]?.string else { phase = .ended; return }
            feed.reset(columns: Int(columns), rows: Int(rows))
            for part in ["repaint", "modes"] {
                if let bytes = mirror[part]?.string.flatMap({ Data(base64Encoded: $0) }) { feed.write([UInt8](bytes)) }
            }
            phase = .live
            // Output before the cursor is in the repaint: acknowledge it, so the Mac doesn't count it against the 1 MB.
            Task { await session.notify(LinkOutput.ackNotification, ["sessionId": .string(id), "cursor": .string(cursor)]) }
            run(splicer.attached(cursor: cursor))
        } catch .server(code: "PERMISSION_DENIED", _) {
            phase = .notAllowed
        } catch .server(code: let code, _) where code == "NOT_FOUND" || code == "INVALID_STATE" {
            phase = .ended
        } catch {
            // The connection went: `reconnected` attaches again.
        }
    }

    func output(_ data: LinkJSON) {
        guard phase != .ended, !closed else { return }
        run(splicer.output(data))
    }

    private func run(_ steps: [MirrorSplicer.Step]) {
        for step in steps {
            switch step {
            case .write(let bytes, let cursor):
                feed.write(bytes)
                guard let session, let id = sessionID else { continue }
                Task { await session.notify(LinkOutput.ackNotification, ["sessionId": .string(id), "cursor": .string(cursor)]) }
            case .reattach:
                reattach()
                return
            }
        }
    }

    /// The terminal closed: stop following, and let go of what it showed. (In the background the session stops and the screen is covered.)
    func close() {
        closed = true; attachAgain = false
        generation += 1
        // Give the Mac its own size back (closing the connection would too).
        if let sized = sizedSession, let session { Task { _ = try? await session.call("session.setViewSize", ["id": .string(sized)]) } }
        sizedSession = nil
        if let subscriptionID, let session { Task { _ = try? await session.call("events.unsubscribe", ["subscriptionId": .string(subscriptionID)]) } }
        subscriptionID = nil
        splicer.reset()
        feed.clear()
    }

    // MARK: Typing (MC-13)

    func toggleControl() {
        latch.toggle()
        controlArmed = latch.armed
    }

    func press(_ key: TerminalKey) {
        send(key.bytes(applicationCursor: feed.applicationCursor))
    }

    private func typed(_ bytes: [UInt8]) {
        let out = latch.apply(bytes)
        controlArmed = latch.armed
        send(out)
    }

    /// Bytes go out in order; a batch waits only for the one before it, and a failure drops what waits.
    func send(_ bytes: [UInt8]) {
        guard let workspace, workspace.live, let id = sessionID, phase == .live else {
            notice = MobileAction.words(.notSent)
            return
        }
        notice = nil
        pending += bytes
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            guard await workspace.gate?.authorize() ?? true else {
                pending = []
                notice = Self.notConfirmed
                return
            }
            while !pending.isEmpty {
                let batch = pending
                pending = []
                do throws(LinkRPCError) {
                    _ = try await workspace.session.callIdempotent("session.sendInput", MobileAction.input(session: id, bytes: batch))
                } catch {
                    pending = []
                    notice = MobileAction.words(MobileAction.failure(error, answering: false))
                    return
                }
            }
        }
    }

    static let notConfirmed = "Not sent: Face ID didn't confirm it's you."

    // MARK: Answering (MC-14)

    /// Returns the failure in words, or nil once the Mac took it.
    func answer(_ answer: MobileAction.Answer, text: String? = nil, stateSince: String? = nil) async -> String? {
        guard let workspace, workspace.live, let id = sessionID else { return MobileAction.words(.notSent) }
        guard await workspace.gate?.authorize() ?? true else { return Self.notConfirmed }
        do {
            _ = try await workspace.session.callIdempotent("agent.respond", MobileAction.respond(session: id, answer, text: text, stateSince: stateSince))
            return nil
        } catch {
            let failure = MobileAction.failure(error, answering: true)
            // The agent moved on: show its current prompt (and `since`) rather than wait for the next event.
            if failure == .promptChanged { workspace.refresh() }
            return MobileAction.words(failure)
        }
    }

    /// The composer's text as typed, then Return. Nothing goes later: on failure the text stays in the composer.
    func sendPrompt(_ text: String) async -> String? {
        guard let workspace, workspace.live, let id = sessionID, phase == .live else { return MobileAction.words(.notSent) }
        guard await workspace.gate?.authorize() ?? true else { return Self.notConfirmed }
        do {
            _ = try await workspace.session.callIdempotent("session.sendInput", MobileAction.composer(session: id, text: text))
            _ = try await workspace.session.callIdempotent("session.sendInput", MobileAction.input(session: id, bytes: TerminalKey.enter.bytes(applicationCursor: false)))
            return nil
        } catch {
            return MobileAction.words(MobileAction.failure(error, answering: false))
        }
    }
}

/// **Require Face ID to send** (FR-MC12): before the first send each time the app comes to the foreground. A failure or a
/// cancel sends nothing. The setting is a preference on this device, not a secret.
@MainActor @Observable
final class SendGate {
    var required: Bool {
        didSet { UserDefaults.standard.set(required, forKey: Self.key) }
    }
    private var unlocked = false
    private static let key = "requireFaceIDToSend"

    init() { required = UserDefaults.standard.bool(forKey: Self.key) }

    /// The app left the foreground: the next send asks again.
    func lock() { unlocked = false }

    func authorize() async -> Bool {
        guard required, !unlocked else { return true }
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Confirm it's you before sending to your Mac.")
            unlocked = ok
            return ok
        } catch {
            return false
        }
    }
}
