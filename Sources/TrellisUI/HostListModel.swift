import Foundation
import TrellisCore

/// Main-actor view state for the saved-host library. The library actor owns
/// validation and persistence; this model only mirrors its committed list.
@MainActor
public final class HostListModel: ObservableObject {
    @Published public private(set) var hosts: [SavedHost] = []
    @Published public var query = ""
    @Published public private(set) var loadFailed = false
    public let library: HostLibrary

    /// Confirms turning off a host's Touch ID requirement (FR-H07); set by the app.
    public var userPresence: (any UserPresenceGate)?

    public init(library: HostLibrary) { self.library = library }

    /// The new-host default for the post-quantum requirement (FR-H10); set by the app to follow Settings.
    public var newHostsRequirePostQuantum: () -> Bool = { false }

    /// The starting draft of a host created in the editor, through the API or by discovery.
    public func newDraft() -> HostDraft { HostDraft(requirePostQuantum: newHostsRequirePostQuantum()) }

    /// The remote helper on each host (FR-RW17); nil hides its actions.
    public var remote: RemoteHostsModel?

    /// Opens the host as a remote workspace (FR-RW01); set by the app.
    public var onOpenRemoteWorkspace: ((SavedHost) -> Void)?

    /// Opens a connection; set by the app to the workspace model.
    public var onConnect: ((SavedHost, AppWorkspaceModel.HostPlacement) -> Void)?

    /// The committed list changed after the first load (old, new); protocol 2's host events come from here.
    public var onHostsChanged: (([SavedHost], [SavedHost]) -> Void)?
    private var refreshed = false

    /// The latest committed host, read when a session spawns.
    public func host(_ id: UUID) async -> SavedHost? { await library.hosts.first { $0.id == id } }

    public var visibleHosts: [SavedHost] { SavedHost.search(hosts, query: query) }

    public func load() async {
        await library.load()
        await refresh()
        await remote?.load(hosts: loadFailed ? nil : hosts)
    }

    /// Creates when `editing` is nil, otherwise updates from the revision the editor loaded.
    public func save(_ draft: HostDraft, editing: SavedHost?) async -> Result<SavedHost, HostLibraryError> {
        let result: Result<SavedHost, HostLibraryError>
        do {
            if let editing {
                result = .success(try await library.update(id: editing.id, draft, expectedRevision: editing.revision))
            } else {
                result = .success(try await library.create(draft))
            }
        } catch {
            result = .failure(error)
        }
        await refresh()
        return result
    }

    /// Saves, replaces, re-gates or removes the host's Keychain password from the revision the editor holds.
    public func setPassword(_ host: SavedHost, _ change: HostLibrary.PasswordChange) async -> Result<SavedHost, HostLibraryError> {
        // Otherwise anyone at the unlocked Mac could switch the gate off and then connect.
        if change == .policy(requiresUserPresence: false), host.savedPassword?.requiresUserPresence == true, let userPresence,
            await !userPresence.authorize(reason: L("stop asking before using the saved password for “%@”", host.name))
        {
            return .failure(.notAuthorized)
        }
        let result: Result<SavedHost, HostLibraryError>
        do { result = .success(try await library.setPassword(id: host.id, change, expectedRevision: host.revision)) } catch { result = .failure(error) }
        await refresh()
        return result
    }

    public func delete(_ host: SavedHost) async -> HostLibraryError? {
        var failure: HostLibraryError?
        do { try await library.delete(id: host.id, expectedRevision: host.revision) } catch { failure = error }
        await refresh()
        return failure
    }

    public func resetUnreadable() async -> Bool {
        let reset = (try? await library.resetUnreadable()) != nil
        await refresh()
        return reset
    }

    private func refresh() async {
        let old = hosts, first = !refreshed
        hosts = await library.hosts
        refreshed = true
        loadFailed = await library.loadFailed
        if !first, old != hosts { onHostsChanged?(old, hosts) }
    }

    /// Injected for tests; production reads the user's ~/.ssh/config read-only.
    public var sshConfigURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
    public var readSSHConfig: @Sendable (URL) throws -> Data? = SSHConfigDiscovery.readConfig

    public func discoverAliases() async -> Result<SSHConfigDiscovery.Result, SSHConfigDiscovery.Failure> {
        let url = sshConfigURL, read = readSSHConfig
        return await Task.detached { SSHConfigDiscovery.discover(url, read: read) }.value
    }

    public func importAliases(_ aliases: [String]) async -> HostLibraryError? {
        var failure: HostLibraryError?
        do { _ = try await library.importAliases(aliases, requirePostQuantum: newHostsRequirePostQuantum()) } catch { failure = error }
        await refresh()
        return failure
    }

    public static func message(for failure: SSHConfigDiscovery.Failure) -> String {
        switch failure {
        case .missing: L("No ~/.ssh/config file was found. Add aliases manually with New Host.")
        case .unreadable(let reason):
            L("~/.ssh/config could not be read (%@). Nothing was changed. Check the file’s permissions and try again, or add aliases manually.", reason)
        }
    }

    public static func message(for error: HostLibraryError) -> String {
        switch error {
        case .invalid: L("Check the highlighted fields.")
        case .notFound: L("This host was deleted. Its saved details are no longer available.")
        case .conflict: L("This host changed since you opened it. Reselect it to see the latest details.")
        case .readOnly: L("Saved hosts could not be read, so changes are not saved. Reset the host library to continue.")
        case .io: L("Saved hosts could not be written. Check disk space and permissions, then try again.")
        case .secretStore: L("The password could not be saved in the Keychain. Unlock the login keychain or allow Trellis access, then try again.")
        case .notAuthorized: L("Touch ID or the Mac password was not confirmed, so the setting was not changed.")
        }
    }
}
