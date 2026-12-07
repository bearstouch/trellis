import CryptoKit
import Darwin
import Foundation
import Security

/// A protocol 1 capability name, read only when migrating a schema 1 `grants.json` (migration.md, Capabilities).
enum CapabilityV1: String, Decodable, Sendable {
    case metadataRead = "metadata.read"
    case layoutWrite = "layout.write"
    case sessionStart = "session.start"
    case sessionInput = "session.input"
    case sessionExecute = "session.execute"
    case sessionOutputRead = "session.output.read"
    case sessionClose = "session.close"
    case themeRead = "theme.read"
    case themeWrite = "theme.write"
    case hostRead = "host.read"
    case hostWrite = "host.write"
}

/// The spaces a grant reaches (permissions.md#scopes), and with them their tabs, panes and sessions.
public enum SpaceScope: Equatable, Sendable {
    case all
    /// Only the spaces this grant created through protocol 2 (`AutomationGrant.createdSpaces`). Protocol 1 treats it as
    /// that set of spaces, so it can't create spaces (that needs all spaces there).
    case created
    case spaces(Set<UUID>)
}

public enum ProjectScope: Equatable, Sendable {
    case all
    case projects(Set<UUID>)
}

/// Agent definition IDs (`trellis-claude-code`). Limits starting and installing; runs of other agents stay readable.
public enum AgentScope: Equatable, Sendable {
    case all
    case agents(Set<String>)
}

/// A host approved for this grant at a specific connection revision.
public struct HostApproval: Codable, Equatable, Hashable, Sendable {
    public let hostID: UUID
    public let connectionRevision: UInt64
    public init(hostID: UUID, connectionRevision: UInt64) { self.hostID = hostID; self.connectionRevision = connectionRevision }
}

public enum HostScope: Equatable, Sendable {
    case all
    case approved(Set<HostApproval>)
}

public struct GrantScope: Equatable, Sendable {
    public var spaces: SpaceScope
    public var projects: ProjectScope
    public var hosts: HostScope
    public var agents: AgentScope
    public init(spaces: SpaceScope = .all, projects: ProjectScope = .all, hosts: HostScope = .all, agents: AgentScope = .all) {
        self.spaces = spaces; self.projects = projects; self.hosts = hosts; self.agents = agents
    }
}

/// The grant sheet's presets (permissions.md#presets). A grant stores its capabilities, which are what is enforced, and
/// the preset they came from, for display; changing a capability makes it Custom.
public enum GrantPreset: String, Codable, CaseIterable, Sendable {
    case observer, `operator`, agentOrchestrator, fullControl, custom

    /// Exactly the preset's capabilities; nil for Custom.
    public var capabilities: Set<CapabilityV2>? {
        switch self {
        case .observer: [.workspaceRead, .sessionOutputRead, .hostRead, .projectRead, .taskRead, .themeRead]
        case .operator: Self.observer.capabilities!.union([.workspaceWrite, .sessionStart, .sessionInput, .sessionClose, .taskRun])
        case .agentOrchestrator: Self.operator.capabilities!.union([.agentControl, .agentRespond, .projectLaunch, .remoteConnect])
        case .fullControl: Set(CapabilityV2.allCases)
        case .custom: nil
        }
    }

    /// The scope the sheet starts from. Host access stays opt-in (approved hosts) wherever the preset can start sessions,
    /// except Full control; an orchestrator sees only the spaces it creates.
    public var defaultScope: GrantScope {
        switch self {
        case .observer, .fullControl, .custom: GrantScope()
        case .operator: GrantScope(hosts: .approved([]))
        case .agentOrchestrator: GrantScope(spaces: .created, hosts: .approved([]))
        }
    }
}

/// Everything the user chooses for a grant: all but its token, times and runtime state.
public struct GrantSettings: Equatable, Sendable {
    public var name: String
    public var preset: GrantPreset
    public var capabilities: Set<CapabilityV2>
    public var scope: GrantScope
    public init(name: String, preset: GrantPreset = .custom, capabilities: Set<CapabilityV2>, scope: GrantScope = GrantScope()) {
        self.name = name; self.preset = preset; self.capabilities = capabilities; self.scope = scope
    }
}

/// Where a paired device last connected from (FR-MC10, shown in Settings → Remote Access).
public enum DevicePath: String, Codable, Equatable, Sendable { case local, tailscale, relay }

/// Why a grant was revoked when Trellis did it, not the user.
public enum GrantRevocationReason: String, Codable, Equatable, Sendable {
    /// A paired device not seen for `DeviceGrant.unseenLimit` (FR-MC04).
    case unseen
    /// The same device paired again; its new grant replaced this one.
    case repaired
}

/// A paired phone or iPad (FR-MC04): the device's Curve25519 public key is the credential, proven by the link's Noise
/// handshake. Only the public key is stored, never a private key or a pairing secret.
public struct DeviceGrant: Equatable, Sendable {
    /// A device not seen for this long is revoked (no expiry date otherwise).
    public static let unseenLimit: TimeInterval = 90 * 86_400
    public static let publicKeyLength = 32

    public let publicKey: Data
    /// `iPhone` or `iPad`, as the device said when it paired; shown only.
    public var platform: String?
    /// The device setting **Notifications** (phase 2). Not a capability: it gates no method.
    public var notifications: Bool
    public var lastSeenAt: Date
    public var lastPath: DevicePath?

    public init(publicKey: Data, platform: String? = nil, notifications: Bool = true, lastSeenAt: Date, lastPath: DevicePath? = nil) {
        self.publicKey = publicKey; self.platform = platform; self.notifications = notifications; self.lastSeenAt = lastSeenAt; self.lastPath = lastPath
    }

    /// When the device is revoked for not being seen.
    public var unseenDeadline: Date { lastSeenAt.addingTimeInterval(Self.unseenLimit) }
}

/// What a grant authenticates with: an automation token (by its hash) or a paired device's key.
public enum GrantPrincipal: Equatable, Sendable {
    case token(hash: String)
    case device(DeviceGrant)
}

/// The Allow sheet's permissions for a paired device (docs/features/mobile-connect.md#pairing), each a set of protocol 2
/// capabilities. View workspace (`workspace.read`) is always held.
public struct DevicePermissions: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let viewOutput = DevicePermissions(rawValue: 1 << 0)
    public static let answerAgents = DevicePermissions(rawValue: 1 << 1)
    public static let typeIntoSessions = DevicePermissions(rawValue: 1 << 2)
    public static let startAndRestart = DevicePermissions(rawValue: 1 << 3)
    public static let close = DevicePermissions(rawValue: 1 << 4)

    /// The sheet's defaults: View output, Answer agents and Type into sessions on; Start and restart and Close off.
    public static let defaults: DevicePermissions = [.viewOutput, .answerAgents, .typeIntoSessions]
    public static let all: DevicePermissions = [.viewOutput, .answerAgents, .typeIntoSessions, .startAndRestart, .close]

    /// Exactly the capabilities the table names, and never any other.
    public var capabilities: Set<CapabilityV2> {
        var set: Set<CapabilityV2> = [.workspaceRead]
        if contains(.viewOutput) { set.insert(.sessionOutputRead) }
        if contains(.answerAgents) { set.insert(.agentRespond) }
        if contains(.typeIntoSessions) { set.insert(.sessionInput) }
        if contains(.startAndRestart) { set.formUnion([.sessionStart, .agentControl]) }
        if contains(.close) { set.insert(.sessionClose) }
        return set
    }

    /// The permissions a capability set holds in full (for display).
    public init(capabilities: Set<CapabilityV2>) {
        self = Self.all.elements.reduce(into: []) { result, permission in
            if permission.capabilities.isSubset(of: capabilities) { result.insert(permission) }
        }
    }

    var elements: [DevicePermissions] { [.viewOutput, .answerAgents, .typeIntoSessions, .startAndRestart, .close] }
}

/// Grant metadata, stored as a `grants.json` record. A token grant stores only its token's SHA-256; a device grant only
/// its device's public key.
public struct AutomationGrant: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public let principal: GrantPrincipal
    public var preset: GrantPreset
    /// Increases on every edit (permissions.md#editing-grants).
    public var revision: UInt64
    /// Protocol 2 capabilities: what is enforced. Protocol 1 sees them through `capabilities`.
    public var capabilitiesV2: Set<CapabilityV2>
    public var spaceScope: SpaceScope
    public var hostScope: HostScope
    public var projectScope: ProjectScope
    public var agentScope: AgentScope
    /// Spaces this grant created through protocol 2: the members of the `created` scope. Kept whatever the scope, so a
    /// grant narrowed to `created` keeps what it made; IDs of closed spaces are pruned and grant nothing anyway.
    public var createdSpaces: Set<UUID>
    public let createdAt: Date
    /// A token grant's expiry. A device grant has no expiry date (`distantFuture`); it ends when revoked or unseen.
    public var expiresAt: Date
    public var revokedAt: Date?
    public var revocationReason: GrantRevocationReason?
    /// Connections that authenticated at an older revision must authenticate again. Raised by an edit that narrows the
    /// grant; never stored, since no connection outlives the app.
    public var reauthenticateBelow: UInt64 = 0

    public init(
        id: UUID, tokenHash: String, settings: GrantSettings, createdAt: Date, expiresAt: Date, revision: UInt64 = 1, createdSpaces: Set<UUID> = [],
        revokedAt: Date? = nil
    ) {
        self.init(id: id, principal: .token(hash: tokenHash), settings: settings, createdAt: createdAt, expiresAt: expiresAt, revision: revision, createdSpaces: createdSpaces, revokedAt: revokedAt)
    }

    public init(
        id: UUID, principal: GrantPrincipal, settings: GrantSettings, createdAt: Date, expiresAt: Date, revision: UInt64 = 1, createdSpaces: Set<UUID> = [],
        revokedAt: Date? = nil, revocationReason: GrantRevocationReason? = nil
    ) {
        self.id = id; name = settings.name; self.principal = principal; preset = settings.preset; self.revision = revision
        capabilitiesV2 = settings.capabilities; spaceScope = settings.scope.spaces; hostScope = settings.scope.hosts; projectScope = settings.scope.projects
        agentScope = settings.scope.agents; self.createdSpaces = createdSpaces; self.createdAt = createdAt; self.revokedAt = revokedAt
        self.revocationReason = revocationReason
        if case .device = principal { self.expiresAt = .distantFuture } else { self.expiresAt = expiresAt }
    }

    public var scope: GrantScope { GrantScope(spaces: spaceScope, projects: projectScope, hosts: hostScope, agents: agentScope) }
    public var settings: GrantSettings { GrantSettings(name: name, preset: preset, capabilities: capabilitiesV2, scope: scope) }

    /// The token's hash; nil for a device grant, so no token can ever match one.
    public var tokenHash: String? { if case .token(let hash) = principal { hash } else { nil } }
    public var device: DeviceGrant? { if case .device(let device) = principal { device } else { nil } }
    public var isDevice: Bool { device != nil }

    /// The same grant with another principal (a device's last-seen time changes; nothing else does).
    func replacingPrincipal(_ principal: GrantPrincipal) -> AutomationGrant {
        var copy = AutomationGrant(
            id: id, principal: principal, settings: settings, createdAt: createdAt, expiresAt: expiresAt, revision: revision, createdSpaces: createdSpaces,
            revokedAt: revokedAt, revocationReason: revocationReason)
        copy.reauthenticateBelow = reauthenticateBelow
        return copy
    }

    /// A device grant is active until revoked, or until it has gone unseen for `DeviceGrant.unseenLimit` (the store then
    /// records the revocation; until it does, the grant is already inactive).
    public func isActive(at now: Date) -> Bool {
        guard revokedAt == nil else { return false }
        if let device { return now < device.unseenDeadline }
        return now < expiresAt
    }
    public func holds(_ capability: CapabilityV2) -> Bool { capabilitiesV2.contains(capability) }

    /// Whether the space scope includes this space ID (existence is the caller's check).
    public func reaches(space id: UUID) -> Bool {
        switch spaceScope {
        case .all: true
        case .created: createdSpaces.contains(id)
        case .spaces(let ids): ids.contains(id)
        }
    }

    /// Creating a top-level space needs `all` or `created` space scope; with `created` the new space joins it.
    public var mayCreateSpaces: Bool { spaceScope == .all || spaceScope == .created }

    // MARK: Schema 2 record

    private enum CodingKeys: String, CodingKey {
        case id, name, tokenHash, device, preset, revision, capabilities, scope, createdSpaces, createdAt, expiresAt, revokedAt, revokedReason
    }
    private enum ScopeKeys: String, CodingKey { case spaces, projects, hosts, agents }
    /// Schema 3's device record. The key is base64url, as in the pairing code.
    private struct DeviceRecord: Codable {
        let publicKey: String
        let platform: String?
        let notifications: Bool
        let lastSeenAt: Date
        let lastPath: DevicePath?
    }
    private struct HostRecord: Codable {
        let hostId: UUID
        let connectionRevision: UInt64
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        if let record = try c.decodeIfPresent(DeviceRecord.self, forKey: .device) {
            guard let key = Self.base64URL(record.publicKey), key.count == DeviceGrant.publicKeyLength else {
                throw DecodingError.dataCorruptedError(forKey: .device, in: c, debugDescription: "Not a device key")
            }
            principal = .device(DeviceGrant(publicKey: key, platform: record.platform, notifications: record.notifications, lastSeenAt: record.lastSeenAt, lastPath: record.lastPath))
        } else {
            principal = .token(hash: try c.decode(String.self, forKey: .tokenHash))
        }
        preset = try c.decode(GrantPreset.self, forKey: .preset)
        revision = try c.decode(UInt64.self, forKey: .revision)
        // An unknown capability (from a newer build) fails the load, so nothing is overwritten.
        capabilitiesV2 = try c.decode(Set<CapabilityV2>.self, forKey: .capabilities)
        let s = try c.nestedContainer(keyedBy: ScopeKeys.self, forKey: .scope)
        spaceScope = try Self.scope(s, .spaces, words: ["all": .all, "created": .created]) { .spaces(Set(try $0.map(Self.uuid))) }
        projectScope = try Self.scope(s, .projects, words: ["all": .all]) { .projects(Set(try $0.map(Self.uuid))) }
        agentScope = try Self.scope(s, .agents, words: ["all": .all]) { .agents(Set($0)) }
        if (try? s.decode(String.self, forKey: .hosts)) == "all" {
            hostScope = .all
        } else {
            hostScope = .approved(Set(try s.decode([HostRecord].self, forKey: .hosts).map { HostApproval(hostID: $0.hostId, connectionRevision: $0.connectionRevision) }))
        }
        createdSpaces = try c.decodeIfPresent(Set<UUID>.self, forKey: .createdSpaces) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        if case .token = principal { expiresAt = try c.decode(Date.self, forKey: .expiresAt) } else { expiresAt = .distantFuture }
        revokedAt = try c.decodeIfPresent(Date.self, forKey: .revokedAt)
        revocationReason = try c.decodeIfPresent(GrantRevocationReason.self, forKey: .revokedReason)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        switch principal {
        case .token(let hash): try c.encode(hash, forKey: .tokenHash)
        case .device(let device):
            try c.encode(
                DeviceRecord(
                    publicKey: Self.base64URL(device.publicKey), platform: device.platform, notifications: device.notifications, lastSeenAt: device.lastSeenAt,
                    lastPath: device.lastPath), forKey: .device)
        }
        try c.encode(preset, forKey: .preset)
        try c.encode(revision, forKey: .revision)
        try c.encode(capabilitiesV2.sorted(), forKey: .capabilities)
        var s = c.nestedContainer(keyedBy: ScopeKeys.self, forKey: .scope)
        switch spaceScope {
        case .all: try s.encode("all", forKey: .spaces)
        case .created: try s.encode("created", forKey: .spaces)
        case .spaces(let ids): try s.encode(Self.sorted(ids), forKey: .spaces)
        }
        switch projectScope {
        case .all: try s.encode("all", forKey: .projects)
        case .projects(let ids): try s.encode(Self.sorted(ids), forKey: .projects)
        }
        switch hostScope {
        case .all: try s.encode("all", forKey: .hosts)
        case .approved(let approvals):
            try s.encode(
                approvals.sorted { $0.hostID.uuidString < $1.hostID.uuidString }.map { HostRecord(hostId: $0.hostID, connectionRevision: $0.connectionRevision) },
                forKey: .hosts)
        }
        switch agentScope {
        case .all: try s.encode("all", forKey: .agents)
        case .agents(let ids): try s.encode(ids.sorted(), forKey: .agents)
        }
        if !createdSpaces.isEmpty { try c.encode(Self.sorted(createdSpaces), forKey: .createdSpaces) }
        try c.encode(createdAt, forKey: .createdAt)
        if !isDevice { try c.encode(expiresAt, forKey: .expiresAt) }
        try c.encodeIfPresent(revokedAt, forKey: .revokedAt)
        try c.encodeIfPresent(revocationReason, forKey: .revokedReason)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func base64URL(_ text: String) -> Data? {
        guard text.utf8.allSatisfy({ $0 != UInt8(ascii: "=") }) else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), base64URL(data) == text else { return nil }
        return data
    }

    private static func sorted(_ ids: Set<UUID>) -> [String] { ids.map { $0.uuidString.lowercased() }.sorted() }

    private static func uuid(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not a UUID")) }
        return id
    }

    /// A scope stored as a word (`all`, `created`) or a list of IDs.
    private static func scope<T>(_ c: KeyedDecodingContainer<ScopeKeys>, _ key: ScopeKeys, words: [String: T], list: ([String]) throws -> T) throws -> T {
        if let word = try? c.decode(String.self, forKey: key) {
            guard let value = words[word] else { throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Unknown scope") }
            return value
        }
        return try list(try c.decode([String].self, forKey: key))
    }
}

/// A `grants.json` record as protocol 1 builds wrote it (schema 1: a bare array). Read once, by the migration; its
/// `windowScope`/`windows` names are never written again.
struct LegacyGrantV1: Decodable {
    enum SpaceScopeV1: Decodable {
        case all
        case spaces(Set<UUID>)
        private enum CodingKeys: String, CodingKey { case all, spaces = "windows" }
    }
    enum HostScopeV1: Decodable {
        case all
        case approved(Set<HostApproval>)
    }
    let id: UUID
    let name: String
    let tokenHash: String
    let capabilities: Set<CapabilityV1>
    let windowScope: SpaceScopeV1
    let hostScope: HostScopeV1
    let createdAt: Date
    let expiresAt: Date
    let revokedAt: Date?

    /// Exactly the mapped capabilities, never more (migration.md); Custom, with every project and agent.
    var migrated: AutomationGrant {
        let spaces: SpaceScope =
            switch windowScope {
            case .all: .all
            case .spaces(let ids): .spaces(ids)
            }
        let hosts: HostScope =
            switch hostScope {
            case .all: .all
            case .approved(let approvals): .approved(approvals)
            }
        return AutomationGrant(
            id: id, tokenHash: tokenHash,
            settings: GrantSettings(name: name, capabilities: Set(capabilities.map(CapabilityV2.init)), scope: GrantScope(spaces: spaces, hosts: hosts)),
            createdAt: createdAt, expiresAt: expiresAt, revokedAt: revokedAt)
    }
}

/// How an edit changes what a grant reaches. Widening (a capability or scope added, a later expiry) needs the user's
/// confirmation; narrowing applies at once and makes open connections authenticate again. An edit can do both.
public struct GrantChange: Equatable, Sendable {
    public var widens = false
    public var narrows = false
    public init(widens: Bool = false, narrows: Bool = false) { self.widens = widens; self.narrows = narrows }

    public init(from old: AutomationGrant, to settings: GrantSettings, expiresAt: Date) {
        func add(_ change: (widens: Bool, narrows: Bool)) { widens = widens || change.widens; narrows = narrows || change.narrows }
        add((!settings.capabilities.isSubset(of: old.capabilitiesV2), !old.capabilitiesV2.isSubset(of: settings.capabilities)))
        add(Self.compare(old.spaceScope, settings.scope.spaces, created: old.createdSpaces))
        add(Self.compare(old.projectScope.ids, settings.scope.projects.ids))
        add(Self.compare(old.agentScope.ids, settings.scope.agents.ids))
        add(Self.compare(old.hostScope, settings.scope.hosts))
        add((expiresAt > old.expiresAt, expiresAt < old.expiresAt))
    }

    /// nil means all.
    static func compare<T>(_ old: Set<T>?, _ new: Set<T>?) -> (widens: Bool, narrows: Bool) {
        switch (old, new) {
        case (nil, nil): (false, false)
        case (nil, _?): (false, true)
        case (_?, nil): (true, false)
        case (let old?, let new?): (!new.isSubset(of: old), !old.isSubset(of: new))
        }
    }

    /// `created` reaches the spaces created so far and may create more, so moving to it from a set widens.
    static func compare(_ old: SpaceScope, _ new: SpaceScope, created: Set<UUID>) -> (widens: Bool, narrows: Bool) {
        switch (old, new) {
        case (.all, .all), (.created, .created): (false, false)
        case (.all, _): (false, true)
        case (_, .all): (true, false)
        case (.created, .spaces(let ids)): (!ids.isSubset(of: created), true)
        case (.spaces(let ids), .created): (true, !ids.isSubset(of: created))
        case (.spaces(let old), .spaces(let new)): compare(Optional(old), Optional(new))
        }
    }

    /// Approvals compare by host; approving a host at a newer connection revision widens (it was unusable before).
    static func compare(_ old: HostScope, _ new: HostScope) -> (widens: Bool, narrows: Bool) {
        switch (old, new) {
        case (.all, .all): return (false, false)
        case (.all, .approved): return (false, true)
        case (.approved, .all): return (true, false)
        case (.approved(let old), .approved(let new)):
            let before = Dictionary(old.map { ($0.hostID, $0.connectionRevision) }, uniquingKeysWith: max)
            let after = Dictionary(new.map { ($0.hostID, $0.connectionRevision) }, uniquingKeysWith: max)
            return (after.contains { before[$0.key] != $0.value }, before.keys.contains { after[$0] == nil })
        }
    }
}

extension ProjectScope {
    var ids: Set<UUID>? { if case .projects(let ids) = self { ids } else { nil } }
}

extension AgentScope {
    var ids: Set<String>? { if case .agents(let ids) = self { ids } else { nil } }
}

/// The identity and connection revision of a host being approved.
public struct SavedHostApprovalInput: Sendable {
    public let id: UUID
    public let connectionRevision: UInt64
    public init(id: UUID, connectionRevision: UInt64) { self.id = id; self.connectionRevision = connectionRevision }
}

public enum GrantError: Error, Equatable, Sendable {
    case invalidName, noCapabilities, invalidExpiry, notFound, io, secretStore
    /// A device key that isn't a 32-byte Curve25519 key.
    case invalidKey
    /// A paired device's grant given a capability no device permission holds (session.execute, say); nothing changed.
    case notADeviceCapability
    /// `grants.json` exists but is unreadable or newer; it is preserved, not overwritten.
    case readOnly
    /// The edit widens the grant and wasn't confirmed; nothing changed.
    case confirmationRequired
    /// The grant changed since the edit started; nothing changed.
    case conflict
}

/// Where the token secret lives so the CLI can use a Keychain credential reference.
public protocol GrantSecretStore: Sendable {
    func store(_ token: String, grantID: UUID) throws
    func remove(grantID: UUID)
}

/// Generic-password items in the login Keychain, one per grant.
public struct KeychainGrantSecretStore: GrantSecretStore {
    public static let service = "Trellis Automation"
    public init() {}

    public func store(_ token: String, grantID: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
            kSecAttrAccount as String: grantID.uuidString, kSecValueData as String: Data(token.utf8),
            kSecAttrLabel as String: "Trellis automation grant", kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw GrantError.secretStore }
    }

    public func remove(grantID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: grantID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public enum GrantToken {
    /// 256 random bits, URL-safe, with a recognizable prefix for leak scanning.
    public static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        arc4random_buf(&bytes, bytes.count)
        return "trl_"
            + Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func hash(_ token: String) -> String {
        "sha256:" + SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Compares every byte regardless of where the first difference is.
    static func matches(_ token: String, hash expected: String) -> Bool {
        let actual = Array(hash(token).utf8), wanted = Array(expected.utf8)
        guard actual.count == wanted.count else { return false }
        return zip(actual, wanted).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Bounded no-follow reads and fsync + rename publication with mode 0600.
public enum OwnerOnlyFile {
    public static func read(_ url: URL, limit: Int) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw POSIXError(.EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_size <= limit else { throw POSIXError(.EINVAL) }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { return result }
            if count < 0 { if errno == EINTR { continue }; throw POSIXError(.EIO) }
            result.append(contentsOf: buffer.prefix(count))
            guard result.count <= limit else { throw POSIXError(.EFBIG) }
        }
    }

    public static func publish(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var ok = true
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { ok = false; return }
                offset += written
            }
        }
        ok = ok && fsync(fd) == 0
        ok = close(fd) == 0 && ok
        guard ok, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            throw POSIXError(.EIO)
        }
    }
}
