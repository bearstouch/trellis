/// FR-AR02: a conversation ID an agent's hooks reported, accepted only when it is safe as one argument. The broker's
/// `AgentHook.isConversationID` applies the same rule (TrellisCore doesn't link the broker); both are tested against one list.
public enum AgentConversationID {
    public static let maximumBytes = 128

    /// 1–128 ASCII letters, digits, `_`, `-` and `.`, not starting with `-` or `.`.
    public static func isValid(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (1...maximumBytes).contains(bytes.count), bytes[0] != 0x2d, bytes[0] != 0x2e else { return false }
        return bytes.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [0x2d, 0x2e, 0x5f].contains($0) }
    }

    /// The ID in the hook channel's `info conversation=<id>` event; nil for any other event or an unsafe ID.
    public static func fromInfoEvent(_ event: String) -> String? {
        let parts = event.split(separator: " ")
        guard parts.first == "info" else { return nil }
        guard let field = parts.dropFirst().first(where: { $0.hasPrefix("conversation=") }) else { return nil }
        let id = String(field.dropFirst(13))
        return isValid(id) ? id : nil
    }
}
