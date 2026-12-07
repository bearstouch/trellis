import Network
import Observation
import SwiftUI
import TrellisLink

/// The app's state (MC-9 to MC-19): the phone's key and paired Macs from the Keychain, one `LinkSession` per Mac with its
/// `MacWorkspace`, and where the app is (`path`). Sessions run while the app is in the foreground and stop in the
/// background; returning reconnects and refreshes without user action. The first release pairs one Mac; the list keeps
/// room for more (MC-26).
@MainActor @Observable
final class AppModel {
    struct Entry: Identifiable {
        var mac: SavedMac
        var state: LinkSession.State
        /// Bonjour finds the Mac on this network now; when it doesn't, an unreachable Mac suggests Tailscale (MC-15).
        var onLocalNetwork = false
        /// **Try the Demo**: sample spaces answered on this device; nothing is saved or sent.
        var demo = false
        var id: String { mac.id }
    }

    private(set) var entries: [Entry] = []
    /// A Keychain failure in words. While it stands no key is created, so paired Macs are never orphaned.
    private(set) var keychainProblem: String?
    private(set) var localNetworkDenied = false
    /// Add Mac is open: browse so a local network refusal shows up there too.
    var pairing = false { didSet { updateDiscovery() } }
    /// The navigation path, shared by the iPhone stack and the iPad split view (MC-16).
    var path: [Route] = []
    let gate = SendGate()
    private(set) var workspaces: [String: MacWorkspace] = [:]

    @ObservationIgnored private let macStore: SavedMacStore
    @ObservationIgnored private let identityStore: LinkIdentityStore
    @ObservationIgnored private let discovery = MacDiscovery()
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var phoneKey: NoiseKeyPair?
    @ObservationIgnored private var sessions: [String: LinkSession] = [:]
    @ObservationIgnored private var feeds: [String: (task: Task<Void, Never>, end: AsyncStream<LinkSession.Update>.Continuation)] = [:]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var sawFirstPath = false
    @ObservationIgnored private var demoMac: DemoMac?
    /// Paired Macs, without the demo.
    var paired: [Entry] { entries.filter { !$0.demo } }

    init(keychain: any LinkKeychain = SystemLinkKeychain(policy: .phone(accessGroup: nil)), monitorNetwork: Bool = true) {
        macStore = SavedMacStore(keychain: keychain)
        identityStore = LinkIdentityStore(keychain: keychain)
        let events = discovery.events
        Task { [weak self] in
            for await event in events { self?.discovered(event) }
        }
        if monitorNetwork {
            pathMonitor.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.networkChanged() } }
            pathMonitor.start(queue: DispatchQueue(label: "Trellis Mobile network"))
        }
        load()
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    /// Reads the saved Macs and, when there are any, the key they were paired with. A missing key with saved Macs is a
    /// failure to report, never a reason to make a new one.
    func load() {
        let macs: [SavedMac]
        do { macs = try macStore.load() } catch {
            keychainProblem = LinkWords.store(error); return
        }
        keychainProblem = nil
        if !macs.isEmpty && phoneKey == nil {
            do { phoneKey = try identityStore.loadOrCreate(hasPairedPeers: true) } catch { keychainProblem = LinkWords.identity(error) }
        }
        for mac in macs {
            if entry(mac.id) == nil { entries.append(Entry(mac: mac, state: .idle)) }
            if sessions[mac.id] == nil { startSession(mac) }
        }
        updateDiscovery()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            guard !active else { return }
            active = true
            // A locked device can refuse the Keychain at launch; try again now that it's in use.
            if keychainProblem != nil { load() }
            for session in sessions.values { Task { await session.start() } }
            updateDiscovery()
        case .background:
            guard active else { return }
            active = false
            gate.lock()
            for session in sessions.values { Task { await session.stop() } }
            updateDiscovery()
        case .inactive: break
        @unknown default: break
        }
    }

    // MARK: Pairing and removing

    /// The phone's key for a new pairing: the existing one, or a new one when nothing is paired yet.
    func pairingKey() throws(LinkIdentityError) -> NoiseKeyPair {
        if let phoneKey { return phoneKey }
        let key = try identityStore.loadOrCreate(hasPairedPeers: !paired.isEmpty)
        phoneKey = key
        return key
    }

    /// Saves a Mac the person approved on the Mac (MC-9) and connects to it. Returns the failure in words.
    func add(_ mac: SavedMac) -> String? {
        do { try macStore.save(mac) } catch { return LinkWords.store(error) }
        endSession(mac.id)
        if let index = entries.firstIndex(where: { $0.id == mac.id }) { entries[index] = Entry(mac: mac, state: .idle) } else { entries.append(Entry(mac: mac, state: .idle)) }
        startSession(mac)
        updateDiscovery()
        return nil
    }

    /// **Remove** (MC-10): deletes the Mac's record and, with the last Mac, the phone's own key. Returns the failure in words.
    func remove(_ id: String) -> String? {
        guard let entry = entry(id) else { return nil }
        if entry.demo { endDemo(); return nil }
        let remaining: Int
        do { remaining = try macStore.remove(publicKey: entry.mac.publicKey) } catch { return LinkWords.store(error) }
        entries.removeAll { $0.id == id }
        endSession(id)
        path.removeAll { route in
            switch route {
            case .mac(let mac), .macInfo(let mac), .space(let mac, _), .terminal(let mac, _): mac == id
            }
        }
        updateDiscovery()
        guard remaining == 0 else { return nil }
        phoneKey = nil
        do { try identityStore.delete() } catch {
            return "\(LinkWords.name(entry.mac)) was removed, but this device's link key couldn't be deleted. \(LinkWords.identity(error))"
        }
        return nil
    }

    // MARK: Demo

    /// **Try the Demo**: a Mac answered on this device, listed with the paired ones until it ends or the app quits.
    /// Returns its ID, to open it.
    func startDemo() -> String {
        let id = DemoMac.id
        guard entry(id) == nil else { return id }
        let demo = DemoMac()
        demoMac = demo
        entries.append(Entry(mac: DemoMac.savedMac, state: .connected(.local), demo: true))
        let workspace = MacWorkspace(macID: id, session: demo)
        workspace.gate = gate
        workspaces[id] = workspace
        Task { [weak workspace] in
            await demo.onEvent { params in Task { @MainActor in workspace?.handle(.event(params)) } }
            await demo.start()
            workspace?.handle(.reconnected(.local))
        }
        return id
    }

    private func endDemo() {
        let id = DemoMac.id
        entries.removeAll { $0.id == id }
        workspaces[id] = nil
        demoMac = nil
        path.removeAll { route in
            switch route {
            case .mac(let mac), .macInfo(let mac), .space(let mac, _), .terminal(let mac, _): mac == id
            }
        }
    }

    // MARK: Sessions

    private func startSession(_ mac: SavedMac) {
        guard let phoneKey else { return }
        let id = mac.id
        let session = LinkSession(mac: mac, phoneKey: phoneKey, discovered: { [discovery] in await discovery.addresses(for: id) })
        sessions[id] = session
        let workspace = MacWorkspace(macID: id, session: session)
        workspace.gate = gate
        workspaces[id] = workspace
        // One ordered stream per session: updates reach the model in the order the session sent them.
        let (updates, continuation) = AsyncStream<LinkSession.Update>.makeStream()
        let task = Task { [weak self] in
            await session.observe { continuation.yield($0) }
            await session.follow(topics: MobileWorkspace.topics)
            if self?.active == true { await session.start() }
            for await update in updates { self?.apply(update, to: id) }
        }
        feeds[id] = (task, continuation)
    }

    private func endSession(_ id: String) {
        if let session = sessions.removeValue(forKey: id) { Task { await session.stop() } }
        workspaces[id] = nil
        if let feed = feeds.removeValue(forKey: id) { feed.end.finish(); feed.task.cancel() }
    }

    private func apply(_ update: LinkSession.Update, to id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        workspaces[id]?.handle(update)
        switch update {
        case .state(let state):
            entries[index].state = state
            if case .offline = state { checkLocalNetwork(id) }
        case .mac(let mac):
            entries[index].mac = mac
            // Best effort: the Mac sends its addresses again on the next connection.
            try? macStore.save(mac)
        case .resnapshot, .event, .reconnected: break  // The Mac's workspace handles these.
        }
    }

    // MARK: Navigation

    func workspace(_ id: String) -> MacWorkspace? { workspaces[id] }

    /// Opens a pane's terminal: pushed on iPhone, shown beside the list on iPad. Another terminal open is replaced.
    func openTerminal(mac: String, pane: String) {
        var next = path.filter { !$0.isTerminal }
        if next.first != .mac(mac) { next = [.mac(mac)] }
        if let space = workspaces[mac]?.model?.pane(pane)?.spaceID, !next.contains(.space(mac: mac, space: space)) { next.append(.space(mac: mac, space: space)) }
        next.append(.terminal(mac: mac, pane: pane))
        path = next
    }

    /// The pane closed on the Mac: back to its space, which says so (MC-11).
    func terminalClosed(mac: String, notice: String) {
        workspaces[mac]?.notice = notice
        path.removeAll(where: \.isTerminal)
    }

    private func checkLocalNetwork(_ id: String) {
        Task { [discovery] in
            let local = await discovery.addresses(for: id)
            if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].onLocalNetwork = !local.isEmpty }
        }
    }

    // MARK: Network

    private func networkChanged() {
        // The monitor reports the current path once at start; only later changes matter.
        guard sawFirstPath else { sawFirstPath = true; return }
        guard active else { return }
        for session in sessions.values { Task { await session.networkChanged() } }
    }

    private func updateDiscovery() {
        if active && (!paired.isEmpty || pairing) { discovery.start(keyHashes: Set(paired.map(\.id))) } else { discovery.stop() }
    }

    private func discovered(_ event: MacDiscovery.Event) {
        switch event {
        case .browsing: localNetworkDenied = false
        case .denied: localNetworkDenied = true
        case .found(let keyHash):
            guard active, let session = sessions[keyHash] else { return }
            Task { await session.networkChanged() }
        }
    }
}
