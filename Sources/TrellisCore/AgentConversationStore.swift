import Foundation

/// Which machine an agent pane's conversation lives on (FR-AR08): this Mac, or a saved host. An ID is only ever used on
/// the machine it was recorded for.
public enum AgentMachine: Hashable, Sendable {
    case local
    case host(UUID)

    public var key: String {
        switch self {
        case .local: "local"
        case .host(let id): id.uuidString
        }
    }

    public init?(key: String) {
        if key == "local" { self = .local } else if let id = UUID(uuidString: key) { self = .host(id) } else { return nil }
    }

    public init(hostID: UUID?) { self = hostID.map(Self.host) ?? .local }
}

/// One agent pane's last reported conversation (FR-AR07).
public struct AgentConversationEntry: Codable, Equatable, Sendable {
    public var paneID: UUID
    public var agentID: String
    public var machine: String
    public var conversationID: String
    public var reportedAt: Date
    /// FR-AR09: an automatic resume of this conversation failed; it isn't tried again until one by hand.
    public var autoResumeBlocked: Bool

    public init(paneID: UUID, agentID: String, machine: AgentMachine, conversationID: String, reportedAt: Date, autoResumeBlocked: Bool = false) {
        self.paneID = paneID; self.agentID = agentID; self.machine = machine.key; self.conversationID = conversationID; self.reportedAt = reportedAt
        self.autoResumeBlocked = autoResumeBlocked
    }

    public var target: AgentMachine? { AgentMachine(key: machine) }

    private enum CodingKeys: String, CodingKey {
        case paneID = "paneId", agentID = "agentId", machine, conversationID = "conversationId", reportedAt, autoResumeBlocked
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        paneID = try values.decode(UUID.self, forKey: .paneID)
        agentID = try values.decode(String.self, forKey: .agentID)
        machine = try values.decode(String.self, forKey: .machine)
        conversationID = try values.decode(String.self, forKey: .conversationID)
        reportedAt = try values.decode(Date.self, forKey: .reportedAt)
        autoResumeBlocked = try values.decodeIfPresent(Bool.self, forKey: .autoResumeBlocked) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(paneID, forKey: .paneID)
        try values.encode(agentID, forKey: .agentID)
        try values.encode(machine, forKey: .machine)
        try values.encode(conversationID, forKey: .conversationID)
        try values.encode(reportedAt, forKey: .reportedAt)
        if autoResumeBlocked { try values.encode(true, forKey: .autoResumeBlocked) }
    }
}

/// Each agent pane's conversation ID (FR-AR07), in `agent-conversations.json`, kept apart from the workspace file so
/// FR-AG05 holds for it. Follows `DirectoryHistory`: owner-only, atomic replace with a backup, an unreadable file set aside,
/// a newer one never written over, and writes batched (a conversation is reported with every hook).
public actor AgentConversationStore {
    public static let fileName = "agent-conversations.json"
    public static let backupName = "agent-conversations.backup.json"
    public static let capacity = 500
    public static let saveDelay: TimeInterval = 2
    static let byteLimit = 1_048_576
    static let unreadableName = "agent-conversations"

    private let directory: URL?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var entries: [UUID: AgentConversationEntry] = [:]
    private var loaded = false
    private var readOnly = false
    private var pendingSave: Task<Void, Never>?
    private var saveFailed = false

    private struct Document: Codable {
        var schemaVersion = 1
        var entries: [AgentConversationEntry]
    }
    private struct Version: Decodable { var schemaVersion: Int }

    public init(
        stateDirectory: URL?, now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        directory = stateDirectory; self.now = now; self.sleep = sleep
    }

    private var url: URL? { directory?.appendingPathComponent(Self.fileName) }
    private var backupURL: URL? { directory?.appendingPathComponent(Self.backupName) }

    public func all() -> [UUID: AgentConversationEntry] {
        load()
        return entries
    }

    public func entry(paneID: UUID) -> AgentConversationEntry? {
        load()
        return entries[paneID]
    }

    /// The latest valid report wins (FR-AR03). A new conversation clears an automatic-resume failure; the same one keeps
    /// it. Returns the entries when something changed.
    @discardableResult
    public func record(paneID: UUID, agentID: String, machine: AgentMachine, conversationID: String) -> [UUID: AgentConversationEntry]? {
        load()
        guard AgentConversationID.isValid(conversationID), AgentDefinitionValidator.isID(agentID) else { return nil }
        let previous = entries[paneID]
        let same = previous?.conversationID == conversationID && previous?.agentID == agentID && previous?.machine == machine.key
        entries[paneID] = AgentConversationEntry(
            paneID: paneID, agentID: agentID, machine: machine, conversationID: conversationID, reportedAt: now(), autoResumeBlocked: same && previous?.autoResumeBlocked == true)
        if !same { evict() }
        scheduleSave()
        return entries
    }

    @discardableResult
    public func setAutoResumeBlocked(paneID: UUID, _ blocked: Bool) -> [UUID: AgentConversationEntry] {
        load()
        if let entry = entries[paneID], entry.autoResumeBlocked != blocked {
            entries[paneID]?.autoResumeBlocked = blocked
            scheduleSave()
        }
        return entries
    }

    @discardableResult
    public func remove(paneIDs: some Sequence<UUID>) -> [UUID: AgentConversationEntry] {
        load()
        var changed = false
        for id in paneIDs where entries.removeValue(forKey: id) != nil { changed = true }
        if changed { scheduleSave() }
        return entries
    }

    /// Keeps only the panes that still exist (a pane or space closed while this Mac wasn't listening is dropped at launch).
    @discardableResult
    public func retain(panes: Set<UUID>) -> [UUID: AgentConversationEntry] {
        load()
        return remove(paneIDs: entries.keys.filter { !panes.contains($0) })
    }

    /// Drops entries for hosts that no longer exist (FR-AR07).
    @discardableResult
    public func retain(hosts: Set<UUID>) -> [UUID: AgentConversationEntry] {
        load()
        return remove(
            paneIDs: entries.values.filter {
                if case .host(let id) = $0.target { return !hosts.contains(id) }
                return false
            }.map(\.paneID))
    }

    /// Writes a batched change now, for quitting.
    public func flush() {
        guard pendingSave != nil || saveFailed else { return }
        pendingSave?.cancel(); pendingSave = nil
        save()
    }

    private func evict() {
        while entries.count > Self.capacity, let oldest = entries.values.min(by: Self.isOlder) { entries.removeValue(forKey: oldest.paneID) }
    }

    private static func isOlder(_ a: AgentConversationEntry, _ b: AgentConversationEntry) -> Bool {
        a.reportedAt != b.reportedAt ? a.reportedAt < b.reportedAt : a.paneID.uuidString < b.paneID.uuidString
    }

    private func scheduleSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task { [sleep] in
            await sleep(Self.saveDelay)
            guard !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    private func saveNow() {
        pendingSave = nil
        save()
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let url else { return }
        let data: Data?
        do { data = try LibraryFile.read(url, limit: Self.byteLimit) } catch { readOnly = true; return }
        guard let data else { return }
        if let version = try? Self.decoder.decode(Version.self, from: data), version.schemaVersion > 1 { readOnly = true; return }
        guard let document = Self.decode(data) else {
            if (try? LibraryFile.preserveUnreadable(url, name: Self.unreadableName)) == nil { readOnly = true }
            return
        }
        // The file is only as trustworthy as the disk: an ID from here becomes an agent's argument (FR-AR02).
        for entry in document.entries
        where AgentConversationID.isValid(entry.conversationID) && AgentDefinitionValidator.isID(entry.agentID) && entry.target != nil {
            if let kept = entries[entry.paneID], !Self.isOlder(kept, entry) { continue }
            entries[entry.paneID] = entry
        }
        evict()
    }

    private static func decode(_ data: Data) -> Document? {
        guard let document = try? decoder.decode(Document.self, from: data), document.schemaVersion == 1 else { return nil }
        return document
    }

    private func save() {
        guard let url, let backupURL, !readOnly else { return }
        // Newest first and in a fixed order, so unchanged entries encode to the same bytes.
        let document = Document(entries: entries.values.sorted { Self.isOlder($1, $0) })
        guard let data = try? Self.encoder.encode(document) else { return }
        do {
            try LibraryFile.write(data, to: url, backup: backupURL, limit: Self.byteLimit) { Self.decode($0) != nil }
            saveFailed = false
        } catch { saveFailed = true }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
