import Foundation
import Security
import TrellisLink

/// The app's words for link states and failures (MC-9, MC-10, MC-19): every state is said in text, never by color alone.
enum LinkWords {
    static func name(_ mac: SavedMac) -> String { mac.name.isEmpty ? "Mac" : mac.name }

    static func path(_ path: LinkPath) -> String {
        switch path {
        case .local: "Local"
        case .tailscale: "Tailscale"
        }
    }

    static func state(_ state: LinkSession.State) -> String {
        switch state {
        case .idle: "Not connected"
        case .connecting: "Connecting…"
        case .connected(let path): "Connected · \(Self.path(path))"
        case .offline(.refused(.notPaired), _), .offline(.handshake(.notPaired), _), .notPaired: "No longer paired"
        case .offline: "Mac asleep or offline"
        }
    }

    static func symbol(_ state: LinkSession.State) -> String {
        switch state {
        case .idle: "laptopcomputer"
        case .connecting: "arrow.triangle.2.circlepath"
        case .connected(.local): "wifi"
        case .connected(.tailscale): "network"
        case .offline(.refused(.notPaired), _), .offline(.handshake(.notPaired), _), .notPaired: "xmark.circle"
        case .offline: "moon.zzz"
        }
    }

    /// A second line: when the Mac was last seen and what to try (MC-15). `onLocalNetwork`: Bonjour finds the Mac here now.
    static func detail(_ state: LinkSession.State, mac: SavedMac, onLocalNetwork: Bool = false, now: Date = Date()) -> String? {
        switch state {
        case .notPaired, .offline(.refused(.notPaired), _), .offline(.handshake(.notPaired), _):
            return "This Mac no longer allows this device. Remove it here and pair again."
        case .offline(let error, _):
            let seen = lastSeen(mac, now: now)
            guard let hint = hint(error, mac: mac, onLocalNetwork: onLocalNetwork) else { return seen }
            return seen + ". " + hint
        case .idle, .connecting, .connected: return nil
        }
    }

    static func lastSeen(_ mac: SavedMac, now: Date = Date()) -> String {
        guard let seen = mac.lastSeenAt else { return "Not seen since pairing" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Last seen " + formatter.localizedString(for: seen, relativeTo: max(now, seen))
    }

    private static func hint(_ error: LinkClientError, mac: SavedMac, onLocalNetwork: Bool) -> String? {
        switch error {
        case .unreachable, .timedOut, .noAddresses, .closed:
            if onLocalNetwork {
                "Your Mac is on this network but isn't answering. It may be asleep, or Trellis isn't running on it."
            } else if mac.hasTailscale {
                "Check that Tailscale is on on this device, or join the same Wi-Fi as your Mac."
            } else {
                "Join the same Wi-Fi as your Mac."
            }
        case .refused(.busy): "Your Mac is busy; trying again shortly."
        case .handshake(.wrongMacKey): "A different device answered at your Mac's address."
        case .refused, .handshake: nil
        }
    }

    /// The banner over a Mac's spaces and terminals while it isn't live (MC-15): nil when connected.
    static func banner(_ entry: AppModel.Entry, now: Date = Date()) -> (title: String, detail: String?)? {
        switch entry.state {
        case .connected: return nil
        case .idle, .connecting: return ("Connecting…", lastSeen(entry.mac, now: now))
        case .notPaired, .offline(.refused(.notPaired), _), .offline(.handshake(.notPaired), _):
            return ("No longer paired", detail(entry.state, mac: entry.mac, now: now))
        case .offline: return ("Mac asleep or offline", detail(entry.state, mac: entry.mac, onLocalNetwork: entry.onLocalNetwork, now: now))
        }
    }

    static func code(_ error: PairingCodeError) -> String {
        switch error {
        case .notTrellisCode: "This isn't a Trellis pairing code. On your Mac, open Settings → Remote Access and choose Pair iPhone or iPad…"
        case .unsupportedVersion: "This code needs a newer version of Trellis. Update Trellis on this device, then scan again."
        case .expired: "This code expired. Show a new code on your Mac."
        case .noAddress:
            "This code holds no way to reach your Mac. On your Mac, turn on Allow on this network or Allow over Tailscale, then show a new code."
        case .tooLong, .missing, .invalid, .duplicate: "This pairing code is damaged or incomplete. Show a new code on your Mac and scan it again."
        }
    }

    static func pairing(_ error: PhonePairingError) -> String {
        switch error {
        case .unreachable: "Can't reach your Mac. Join the same Wi-Fi as your Mac, or turn on Tailscale on this device."
        case .declined: "Pairing was declined on the Mac."
        case .expired: "This code expired. Show a new code on your Mac."
        case .alreadyUsed: "This code was already used. Show a new code on your Mac."
        case .busy: "Your Mac is busy with another pairing. Try again in a moment."
        case .handshakeFailed, .connectionLost: "Pairing didn't complete. Show a new code on your Mac and try again."
        case .unsupportedVersion: "Your Mac and this app don't speak the same link version. Update Trellis on both, then pair again."
        }
    }

    static func identity(_ error: LinkIdentityError) -> String {
        switch error {
        case .keychain(let failure): keychain(failure)
        case .missing: "This device's link key is missing from the Keychain, so it can't connect to your paired Macs. Remove them and pair again."
        case .corrupt: "This device's link key in the Keychain can't be read. Remove your Macs and pair again."
        }
    }

    static func store(_ error: SavedMacStoreError) -> String {
        switch error {
        case .keychain(let failure): keychain(failure)
        case .corrupt: "The list of paired Macs in the Keychain can't be read. It was left as it is."
        }
    }

    static func keychain(_ error: LinkKeychainError) -> String {
        switch error {
        case .status(errSecInteractionNotAllowed):
            "Trellis can't read its keys while this device is locked. Unlock it and open Trellis again; nothing was changed."
        case .status(errSecMissingEntitlement):
            "This build of Trellis isn't signed with Keychain access, so it can't keep its keys. Install a signed build; nothing was changed."
        case .status(let status): "Trellis couldn't use the Keychain (error \(status)). Open Trellis again; nothing was changed."
        case .duplicate: "Trellis found an unexpected item in the Keychain; nothing was changed."
        }
    }
}
