import Foundation

/// A program's state as it reported it through the Program Status Protocol, OSC 7501 (FR-PS). Runtime only, never persisted.
public enum ProgramStatusState: String, CaseIterable, Sendable {
    case idle, working, done, blocked, error

    /// Most urgent first (FR-PS05): blocked, error, working, done, idle.
    public var urgency: Int {
        switch self {
        case .blocked: 0
        case .error: 1
        case .working: 2
        case .done: 3
        case .idle: 4
        }
    }
}

/// Why a `blocked` program waits.
public enum ProgramStatusKind: String, CaseIterable, Sendable { case permission, question, auth }

/// One valid report: it replaces the record at `id` entirely (FR-PS01).
public struct ProgramStatusReport: Equatable, Sendable {
    /// A `/`-separated path; empty for the root record.
    public var id: String
    public var state: ProgramStatusState
    public var kind: ProgramStatusKind?
    public var progress: Int?
    public var app: String?
    /// Decoded, checked text: untrusted output, shown only in the header, tooltips, VoiceOver and notifications (FR-PS08).
    public var title: String?
    public var message: String?
    public init(
        id: String = "", state: ProgramStatusState, kind: ProgramStatusKind? = nil, progress: Int? = nil, app: String? = nil, title: String? = nil, message: String? = nil
    ) {
        self.id = id; self.state = state; self.kind = kind; self.progress = progress; self.app = app; self.title = title; self.message = message
    }
}

/// What one OSC 7501 sequence asks for. Anything invalid parses to nil and changes nothing.
public enum ProgramStatusMessage: Equatable, Sendable {
    /// `ESC ] 7501 ; ? ST`: is the protocol supported (FR-PS04)?
    case query
    case report(ProgramStatusReport)
    /// `state=clear`: the record at `id` and its descendants; every record when `id` is empty (FR-PS02).
    case clear(id: String)

    /// The whole sequence after `ESC ]`, terminator excluded.
    public static let maxSequenceBytes = 4_096
    static let prefixBytes = "7501;".utf8.count
    static let maxKeyBytes = 16
    static let maxSegmentBytes = 32, maxDepth = 8, maxIDBytes = 128, maxAppBytes = 32
    static let maxTitleBytes = 192, maxTitleEncoded = 256, maxMessageBytes = 2_048, maxMessageEncoded = 2_732

    /// The reply to a query: exactly the query, ended with the terminator it used (`BEL`, else `ESC \`).
    public static func queryReply(bel: Bool) -> String { "\u{1b}]7501;?" + (bel ? "\u{07}" : "\u{1b}\\") }

    /// Parses an OSC 7501 payload (the bytes after `7501;`). Every rule of FR-PS01 discards the whole report.
    public static func parse(_ payload: some Collection<UInt8>) -> ProgramStatusMessage? {
        guard payload.count + prefixBytes <= maxSequenceBytes, !payload.isEmpty else { return nil }
        let bytes = Array(payload)
        if bytes == [UInt8(ascii: "?")] { return .query }
        var fields: [String: [UInt8]] = [:]
        for pair in bytes.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false) {
            guard let equals = pair.firstIndex(of: UInt8(ascii: "=")) else { return nil }
            let key = pair[pair.startIndex..<equals], value = pair[(equals + 1)...]
            guard !key.isEmpty, key.count <= maxKeyBytes, let name = String(bytes: key, encoding: .utf8), fields[name] == nil else { return nil }
            fields[name] = Array(value)
        }
        func text(_ key: String) -> String? { fields[key].flatMap { String(bytes: $0, encoding: .utf8) } }
        guard let stateText = text("state") else { return nil }
        let clear = stateText == "clear"
        guard clear || ProgramStatusState(rawValue: stateText) != nil else { return nil }
        let state = ProgramStatusState(rawValue: stateText)

        var id = ""
        if let value = fields["id"] {
            guard let path = validID(value) else { return nil }
            id = path
        }
        var kind: ProgramStatusKind?
        if fields["kind"] != nil {
            guard state == .blocked, let value = text("kind").flatMap(ProgramStatusKind.init(rawValue:)) else { return nil }
            kind = value
        }
        var progress: Int?
        if let value = fields["progress"] {
            guard state == .working || state == .blocked, (1...3).contains(value.count), value.allSatisfy({ (0x30...0x39).contains($0) }),
                let number = Int(String(decoding: value, as: UTF8.self)), number <= 100
            else { return nil }
            progress = number
        }
        var app: String?
        if let value = fields["app"] {
            guard (1...maxAppBytes).contains(value.count), value.allSatisfy(isIdentifierByte) else { return nil }
            app = String(decoding: value, as: UTF8.self)
        }
        var title: String?, message: String?
        if let value = fields["title"] {
            guard let decoded = decodedText(value, encodedLimit: maxTitleEncoded, decodedLimit: maxTitleBytes) else { return nil }
            title = decoded
        }
        if let value = fields["msg"] {
            guard let decoded = decodedText(value, encodedLimit: maxMessageEncoded, decodedLimit: maxMessageBytes) else { return nil }
            message = decoded
        }
        guard let state else { return .clear(id: id) }
        return .report(ProgramStatusReport(id: id, state: state, kind: kind, progress: progress, app: app, title: title, message: message))
    }

    static func isIdentifierByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "."): true
        default: false
        }
    }

    /// Segments of identifier bytes, at most 32 bytes each, 8 levels and 128 bytes in all.
    static func validID(_ bytes: [UInt8]) -> String? {
        guard (1...maxIDBytes).contains(bytes.count) else { return nil }
        let segments = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard segments.count <= maxDepth, segments.allSatisfy({ (1...maxSegmentBytes).contains($0.count) && $0.allSatisfy(isIdentifierByte) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Base64 of UTF-8 with no C0, C1 or DEL character; nil when any check fails. Empty text is no text.
    static func decodedText(_ encoded: [UInt8], encodedLimit: Int, decodedLimit: Int) -> String?? {
        guard encoded.count <= encodedLimit else { return nil }
        if encoded.isEmpty { return .some(nil) }
        // Unpadded base64 is accepted too: padding is added back before decoding (a length of 4n+1 is never valid).
        var padded = encoded
        if padded.count % 4 != 0 { padded += Array(repeating: UInt8(ascii: "="), count: 4 - padded.count % 4) }
        guard let data = Data(base64Encoded: Data(padded)), data.count <= decodedLimit, let text = String(data: data, encoding: .utf8) else { return nil }
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }) else { return nil }
        return .some(text.isEmpty ? nil : text)
    }
}

/// One record of a pane (FR-PS01), as the program last reported it.
public struct ProgramStatusRecord: Equatable, Sendable {
    public var report: ProgramStatusReport
    /// Orders records updated at the same instant: ties go to the most recently updated (FR-PS05).
    public var sequence: UInt64
    public var updatedAt: Date
}

/// What a pane shows for its program (FR-PS05): its most urgent record, with the app it inherits.
public struct ProgramStatusShown: Equatable, Sendable {
    public var state: ProgramStatusState
    public var kind: ProgramStatusKind?
    public var progress: Int?
    /// The record's own app, else its nearest ancestor's.
    public var app: String?
    /// Empty for the root record.
    public var recordID: String
    public var title: String?
    public var message: String?
    public var updatedAt: Date

    public init(
        state: ProgramStatusState, kind: ProgramStatusKind? = nil, progress: Int? = nil, app: String? = nil, recordID: String = "", title: String? = nil, message: String? = nil,
        updatedAt: Date = .distantPast
    ) {
        self.state = state; self.kind = kind; self.progress = progress; self.app = app; self.recordID = recordID; self.title = title; self.message = message
        self.updatedAt = updatedAt
    }

    /// The same record in the same state and kind: only its progress or text changed (FR-PS07 doesn't notify again).
    public func isSameStatus(as other: ProgramStatusShown?) -> Bool { other.map { $0.state == state && $0.kind == kind && $0.recordID == recordID } ?? false }

    /// The state in words, as the tab's capsule and the pane header show it.
    public var label: String {
        switch state {
        case .blocked:
            switch kind {
            case .permission?: L("Needs approval")
            case .question?: L("Question")
            case .auth?: L("Sign-in needed")
            case nil: L("Needs you")
            }
        case .error: L("Error")
        case .working: L("Working")
        case .done: L("Done")
        case .idle: L("Idle")
        }
    }

    /// The words VoiceOver reads, lowercase, after the tab's or pane's name.
    public var spokenState: String {
        switch state {
        case .blocked:
            switch kind {
            case .permission?: L("needs approval")
            case .question?: L("has a question")
            case .auth?: L("sign-in needed")
            case nil: L("needs you")
            }
        case .error: L("error")
        case .working: progress.map { L("progress %d percent", $0) } ?? L("working")
        case .done: L("done")
        case .idle: L("idle")
        }
    }

    public var symbol: String {
        switch state {
        case .blocked:
            switch kind {
            case .permission?: "hand.raised.fill"
            case .question?: "questionmark.bubble.fill"
            case .auth?: "key.fill"
            case nil: "hand.raised.fill"
            }
        case .error: "exclamationmark.triangle.fill"
        case .working: "circle.dotted"
        case .done: "checkmark.circle.fill"
        case .idle: "pause.circle"
        }
    }

    /// The title cleaned for one line: bidi overrides and controls become spaces, at most `limit` characters (FR-PS08).
    public func cleanedTitle(limit: Int = 80) -> String? { title.map { TerminalNotification.sanitized($0, limit: limit) }.flatMap { $0.isEmpty ? nil : $0 } }

    /// The pane header: the state word, its percentage when working, then the title, on one line of at most 80 characters.
    public var headerText: String {
        var text = label
        if state == .working, let progress { text += " \(progress)%" }
        if let title = cleanedTitle() { text += " · " + title }
        return text.count > 80 ? String(text.prefix(79)) + "…" : text
    }

    /// VoiceOver: "needs approval: Deploy prod".
    public var spokenText: String { cleanedTitle().map { "\(spokenState): \($0)" } ?? spokenState }

    /// Progress for the tab's top edge (FR-PS06): only a `working` record with a percentage feeds it.
    public var terminalProgress: TerminalProgress? { state == .working ? progress.map { TerminalProgress(state: .normal, percent: $0) } : nil }
}

/// A pane's records, keyed by `id` (FR-PS01–FR-PS03). Pure value: the terminal feeds it messages, the shell its prompts.
public struct PaneProgramStatus: Equatable, Sendable {
    public static let recordLimit = 256
    public private(set) var records: [String: ProgramStatusRecord] = [:]
    private var sequence: UInt64 = 0
    public init() {}

    public var isEmpty: Bool { records.isEmpty }

    /// Returns whether any record changed. A new record past the limit is discarded; updates still apply (FR-PS02).
    @discardableResult
    public mutating func apply(_ message: ProgramStatusMessage, at now: Date) -> Bool {
        switch message {
        case .query: return false
        case .clear(let id):
            let before = records.count
            if id.isEmpty { records.removeAll() } else { records = records.filter { !Self.isSelfOrDescendant($0.key, of: id) } }
            return records.count != before
        case .report(let report):
            guard records[report.id] != nil || records.count < Self.recordLimit else { return false }
            sequence += 1
            records[report.id] = ProgramStatusRecord(report: report, sequence: sequence, updatedAt: now)
            return true
        }
    }

    /// The shell is back at its prompt: `working`, `blocked` and `idle` end; `done` and `error` stay (FR-PS03).
    @discardableResult
    public mutating func promptStarted() -> Bool { drop([.working, .blocked, .idle]) }

    /// The session exited or restarted: nothing is working or waiting any more, and no prompt will come to end `idle`.
    @discardableResult
    public mutating func sessionEnded() -> Bool { drop([.working, .blocked, .idle]) }

    /// A full reset (RIS) removes every record; a soft reset removes none.
    @discardableResult
    public mutating func reset() -> Bool {
        guard !records.isEmpty else { return false }
        records.removeAll()
        return true
    }

    private mutating func drop(_ states: Set<ProgramStatusState>) -> Bool {
        let before = records.count
        records = records.filter { !states.contains($0.value.report.state) }
        return records.count != before
    }

    /// The record's own app, else the nearest ancestor's that has one.
    public func app(for id: String) -> String? {
        var path = id
        while true {
            if let app = records[path]?.report.app { return app }
            guard !path.isEmpty else { return nil }
            path = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        }
    }

    /// The most urgent record: blocked, error, working, done, idle; ties go to the most recently updated.
    public var shown: ProgramStatusShown? {
        guard let record = records.values.min(by: { ($0.report.state.urgency, UInt64.max - $0.sequence) < ($1.report.state.urgency, UInt64.max - $1.sequence) }) else {
            return nil
        }
        let report = record.report
        return ProgramStatusShown(
            state: report.state, kind: report.kind, progress: report.progress, app: app(for: report.id), recordID: report.id, title: report.title, message: report.message,
            updatedAt: record.updatedAt)
    }

    static func isSelfOrDescendant(_ key: String, of id: String) -> Bool { key == id || key.hasPrefix(id + "/") }
}

extension TerminalProgress {
    /// FR-PS06: a pane's OSC 9;4 progress and its program's `working` progress feed one top edge; the more recently
    /// updated wins.
    public static func latest(osc: (progress: TerminalProgress, at: Date)?, record: (progress: TerminalProgress, at: Date)?) -> TerminalProgress? {
        guard let osc else { return record?.progress }
        guard let record else { return osc.progress }
        return record.at > osc.at ? record.progress : osc.progress
    }
}
