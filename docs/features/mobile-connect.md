# Mobile connect

Trellis Mobile is an iPhone and iPad app that pairs with Trellis on your Mac. From it you can follow your spaces, tabs and panes, open any tab or pane as a live terminal, see what each coding agent is doing, answer an agent that needs you, and type into any session the pairing allows. It works on the same network, and away from home over [Tailscale](https://tailscale.com). A later phase adds push notifications, so an agent that needs you can reach you while the app is closed, and you can answer from the notification.

The phone only ever talks to the Trellis app it paired with. Session brokers keep running where they already run, on this Mac and on [remote workspace](remote-workspaces.md) hosts. The Mac app stays their only client and forwards what the phone is allowed to see. The phone never reaches a broker, an SSH host or the automation socket directly.

All requirements here are P2 (draft). It ships in phases (see [Release phases](#release-phases)). So far phase 1's foundations (MC-1 to MC-6) and its pairing and connecting (MC-7 to MC-10, MC-19, MC-28) exist: Settings → Devices with **Allow on this network** and **Allow over Tailscale**, pairing with the QR code and the Allow sheet, revoking, and in Trellis Mobile the **Macs** screen, **Add Mac** and a connection that picks its path and recovers. The Spaces, Space and Terminal screens (MC-11 onwards) aren't built yet, so a paired phone connects but shows only the Mac's state.

## How it fits together

```
 Trellis Mobile ──┬── same network: Bonjour + direct TCP ─────────────┐
 (iPhone, iPad)   │                                                   ▼
                  └── away: direct TCP over Tailscale (WireGuard) ─► Trellis.app (Mac) ──► session brokers
                                                                                           (this Mac, remote hosts)
        ▲
        └──── APNs (encrypted payload) ◄── Trellis push service ◄── Mac asks for a push   (phase 2)
```

- **Security comes from the link, not the network.** Everything between the phone and the Mac runs inside one [Noise](https://noiseprotocol.org) session (`Noise_IK_25519_ChaChaPoly_SHA256`; the first pairing uses `Noise_XXpsk3`), bound to keys exchanged when you paired. It's the same on every path. A connection's first frame names which of the two it starts, and that byte is bound into the handshake, so changing it in transit fails. Each direction rotates its key with Noise's `Rekey()` after 2^20 messages or an hour, marked by an empty encrypted message, without closing the connection. A café network, a device on your tailnet and, later, a relay are all treated as untrusted transport: they can delay or drop bytes, but can't read, change or forge them.
- **Same network.** With **Allow on this network** on, the Mac advertises `_trellis-link._tcp` over Bonjour and accepts connections on its local network interfaces. The phone finds it with a browser, or dials the local addresses it saved, and connects directly.
- **Away, over Tailscale.** With **Allow over Tailscale** on, the Mac also accepts connections on its Tailscale addresses. Both devices run the Tailscale app on the same tailnet. The phone dials the Mac's MagicDNS name or `100.x` address, which stay the same on every network, so it reaches the Mac from mobile data or any Wi-Fi with no port forwarding and no server to run. Trellis reads these from the `tailscale` CLI it already uses for [MCP sharing](../api/mcp.md#connecting-agents-over-a-tailnet). Bonjour doesn't cross Tailscale, so nothing is advertised there.
- **One fixed port.** The listener uses the same port on every allowed interface and keeps it across restarts (default 47821, changeable in Settings → Devices), so a saved address keeps working.
- **Off until you turn it on.** **Allow on this network** and **Allow over Tailscale** (Settings → Devices) are both off by default. Until one is on, Trellis opens no listener and advertises nothing. The automation socket stays AF_UNIX with its same-user check either way.
- **Choosing the path.** The phone tries the local path and Tailscale at the same time, uses whichever answers first, and moves to the local path when it appears. The app shows **Local** or **Tailscale**.
- **The API.** Inside the session the phone speaks the same protocol 2 JSON-RPC as the [automation API](../api/index.md): the same methods, capabilities, space scopes, event subscriptions and limits. The only difference is how it authenticates (FR-MC04). The phone adds one method, `session.attachMirror` (FR-MC11), and one parameter on `agent.respond` (FR-MC14). Both are open to automation too.

## Pairing

1. On the Mac, open **Settings → Devices** and choose **Pair iPhone or iPad…**. If neither **Allow on this network** nor **Allow over Tailscale** is on, Trellis says pairing needs one and offers to turn either on. Trellis shows a QR code for five minutes.
2. In Trellis Mobile, tap **Add Mac** and scan it. The code carries the Mac's public key, a one-time secret, and the addresses the phone may dial: local addresses (`lan`) when **Allow on this network** is on, and the MagicDNS name and Tailscale addresses (`ts`) when **Allow over Tailscale** is on. For example: `trellis-pair:v1?k=…&s=…&lan=…&ts=…&exp=…`. A code holds at least one address.
3. The phone connects over any of those addresses and runs the pairing handshake, keyed by the one-time secret. That proves both devices saw the same code, and it gives the Mac the phone's public key and name. Pairing works the same at home and away, as long as the phone can reach one address.
4. The Mac asks **Allow "<device name>" to connect?** and lists what the phone may do (below) and which spaces it can see. Nothing is granted until you choose **Allow**.
5. The phone saves the Mac with its key and addresses. From then on it reconnects by key, with no code and no token. On every connection the Mac sends its current addresses, and the phone replaces the saved ones, so a changed local or Tailscale address doesn't need a new pairing.

What a paired device may do is an automation grant whose principal is the device's key instead of a token ([storage](../api/permissions.md#storage)). It reaches the spaces chosen on the sheet and every host, project and agent, because its capabilities already bound what it can do with them. Pairing the same device again revokes its earlier grant. The permissions are protocol 2 [capabilities](../api/permissions.md):

| Permission | Capabilities | Default | Lets the phone |
| --- | --- | --- | --- |
| View workspace | `workspace.read` | On, required | See spaces, tabs, panes, session and agent state |
| View output | `session.output.read` | On | Open tabs and panes as live terminals |
| Answer agents | `agent.respond` | On | **Approve**, **Reject** and **Reply** to an agent that needs you, and nothing else |
| Type into sessions | `session.input` | On | Use the key bar, the keyboard and the composer in any session |
| Start and restart | `session.start`, `agent.control` | Off | Start stopped sessions and restart or resume agents |
| Close | `session.close` | Off | Close panes, with the usual confirmation for running ones |

**Answer agents** is the narrow one. A phone with it but without **Type into sessions** can answer an agent's prompt through `agent.respond`, which sends fixed bytes only while the agent needs you, and can't type anything else.

**Notifications** (phase 2) is a setting on the device, not a capability: it gates no method. It is on by default and is offered only with **View workspace**. Pushes carry only what that permission already shows.

A device grant has no expiry date, because it is bound to a key that never leaves the device and can be revoked at any time. A device not seen for 90 days is revoked automatically, and Settings → Devices says so.

**Settings → Devices** lists each paired device with its permissions, its space scope, when it was last seen and over which path. **Revoke** cuts it off at once.

## What the app shows

The app is built around the Mac's own structure: spaces, then tabs, then panes. Selecting a tab or a pane opens it as a terminal.

- **Macs.** The paired Mac, whether it's reachable, and over which path (**Local**, **Tailscale**). The first release pairs one Mac; the screen leaves room for more.
- **Spaces** (home). Every space in scope, in the Mac's sidebar order, with its name, color and tab count, and a summary of its agents in words (for example "1 needs you · 2 working"). A **Needs you** section above them lists every agent pane that needs you, across spaces, so one tap opens it.
- **Space.** The space's tabs in order, each with its title, its leading icon (the agent's icon for an agent tab) and the agent's state in words: **Working**, **Needs you**, **Done**, **Error**. A tab split into panes lists its panes under it, each with its title and its own state. Tapping a tab opens its focused pane; tapping a pane opens that pane.
- **Terminal.** A live mirror of the pane, drawn by SwiftTerm at the Mac's size (pinch to zoom, drag to pan, double-tap to fit the width). The header shows the tab's title, and a strip of the tab's panes when it's split, so you can switch panes without going back. A menu in the title switches to another tab in the same space. The key bar under it holds `Esc`, `Tab`, `⌃`, arrows, `↩` and the keyboard. The phone never resizes the session: the Mac's layout is unchanged.
- **Agent bar.** On an agent pane, a bar above the key bar shows the agent's icon, its state in words and for how long. While the agent needs you, it shows **Approve**, **Reject** and **Reply**, and the last lines of the prompt are already on screen above it. A composer (with dictation) sends a prompt as input.
- **iPad.** A split view with spaces and tabs on the left and the terminal on the right. A hardware keyboard types into the terminal.

## Notifications (phase 2)

Tailscale can't wake an app on the phone, and Apple's push service only accepts pushes signed with the app developer's key, which can't ship inside the Mac app. So notifications need one small service: the **Trellis push service**. It holds the Apple push key and forwards encrypted notifications. It never carries terminal traffic. Until phase 2 ships, the phone shows agent state only while the app is open.

When an agent in a pane the device can see changes to needs you, done or error (FR-AG14's triggers), the Mac asks the push service for a push. The payload is encrypted with a key only the Mac and that phone share, so the push service and Apple see only "Trellis". On the phone, a notification extension decrypts it and shows, for example, "Claude Code needs you · api-server". A needs-you notification offers **Approve**, **Reject** and **Reply** to a device with **Answer agents** or **Type into sessions**. Each reconnects to the Mac (locally or over Tailscale) and calls `agent.respond` for that session, guarded by the state change the notification is about (FR-MC14). Tapping the notification opens the pane's terminal. A Live Activity can show a working agent on the Lock Screen and in the Dynamic Island.

The phone registers its push token with the push service, naming the paired Mac's public key, and gets back an opaque handle. It gives the handle to the Mac inside the encrypted session. A handle accepts only pushes signed by that Mac's key. The push service sees which Mac key asked for a push, when, and for which handle, but never which space, session or agent it is about, or what it says. It can be self-hosted (a Cloudflare Worker, configuration in the repository).

## Following a session

To show a terminal, the phone calls `session.attachMirror`. The Mac answers with:

- the session's size,
- a **repaint**: escape sequences generated from the Mac's own terminal that redraw its current screen with colors and attributes, and up to 256 KB of recent scrollback (the alternate screen too, when a full-screen program is using it),
- the **modes** to apply after the repaint: the scroll region, the cursor, the current colors, and the keypad, mouse, focus, bracketed-paste and cursor-visibility modes, read from the same terminal, and
- a cursor into the output stream, taken together with the repaint, so no byte is missed or drawn twice.

The `output` subscription then carries on from that cursor, so the phone's terminal reaches the same screen as the Mac's, even when a full-screen program drew it long ago. When the Mac's terminal is resized, the phone gets the new size and attaches again.

Output to the phone is bounded. The Mac sends output in batches at most every 50 ms. If more than 1 MB is sent but not yet acknowledged (a slow network, a phone in the background), the Mac stops sending that session and sends a gap. The phone then attaches again and gets one repaint instead of the backlog, so a busy build log never clogs the link.

After a reconnect, metadata subscriptions resume from the last sequence (`afterSequence`), and an `events.gap` makes the phone take a fresh snapshot. Input that was in flight carries an `idempotencyKey`, so a path change never types it twice.

Agent state reaches the phone through the existing `agent` event topic (`agent.state`, `agent.started`, `agent.ended`; see [Events](../api/events.md)).

## On the connection

These details complete the rules above; tests pin them (`TrellisLinkServerTests`, `TrellisLinkTests`).

- **One listener per address.** The Mac binds each allowed address separately, never the wildcard: **Allow on this network** covers this Mac's non-Tailscale, non-loopback addresses, and **Allow over Tailscale** covers the addresses `tailscale status` reports in Tailscale's ranges. The Tailscale listener closes a connection from outside the tailnet ranges before reading a byte. Trellis reads the interfaces, and Tailscale's status while its switch is on, every 5 seconds and moves the listeners when they change, so Tailscale starting, stopping or changing address needs no action. A listener that couldn't start (for example, the port is taken) is retried on the next look, and Settings → Devices says why.
- **Limits.** At most 16 connections, at most 8 of them still in their handshake, and 10 seconds to finish one. A connection past a limit is turned away as busy. A phone that falls more than 2 MB behind is disconnected.
- **Refusals in words.** When the Mac turns a connection away before answering its handshake, it first sends a two-byte frame (`0xFF` and a reason: not paired, code expired, code already used, busy, no code on show), which no Noise message can be. It is unauthenticated, so the phone only shows it: "not paired" never deletes the saved Mac.
- **Pairing.** A code is reserved while its handshake runs and used once it completes, whatever the person then decides. A handshake that fails with the secret (a wrong code) counts against the code: after 5 failures in a minute, pairing attempts are turned away as busy until the minute passes. Showing a new code retires the last one. The phone's hello arrives only after it has checked the Mac's key. The Mac answers with one message (`PairingResult`: approved with its welcome, declined, expired, already used, or an unsupported version) and closes; the phone then reconnects with `Noise_IK`. If the phone leaves while the sheet is up, the sheet closes and nothing is granted.
- **The welcome.** Every `Noise_IK` answer carries the Mac's welcome: its app instance, its name, and its current `lan` and `ts` addresses. The phone replaces its saved addresses with them, and when the instance changed (the Mac restarted) it takes a fresh snapshot. While a phone is connected, a change of addresses reaches it as a `link.addresses` notification with the same fields.
- **Inside the session.** Each link message carries one protocol 2 JSON-RPC object. The phone calls `auth.authenticate {protocolVersion: 2}` with no token: the session signs in with the key the handshake proved. A revoked device's next call is refused (`AUTH_REQUIRED`), and its connections close at once. A narrowed grant also closes the device's connections, so the phone signs in again under the new limits; a widened one applies to the open connection at once.
- **Choosing the path on the phone.** The phone dials every saved address and Bonjour result at once. The first handshake to finish wins, except that a winning Tailscale connection waits 0.4 seconds for a local one still under way. On Tailscale, the phone tries the local addresses alone every 15 seconds and on each network change, and moves when one answers. Reconnecting backs off from 0.5 to 30 seconds and starts again at once when the network changes or the app comes to the foreground. A mutating call made with an `idempotencyKey` is sent again once, with the same key, if its connection is lost and another opens within 8 seconds; a call made while there is no connection fails at once and is never queued.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-MC01 | Pair a phone or iPad with a single-use QR code, approved on the Mac. | **Pair iPhone or iPad…** shows a code that expires after five minutes and works once, and offers to turn on **Allow on this network** or **Allow over Tailscale** if neither is on. The code carries the addresses of every allowed path (`lan`, `ts`) and at least one. A scanned code starts the handshake over any of them. The Mac shows the device's name, the permissions and the space scope, and grants nothing until **Allow**. **Cancel**, an expired code, a code that was already used or a failed handshake leaves no grant behind, and the phone says why. |
| FR-MC02 | Encrypt and authenticate every byte between phone and Mac, end to end. | Every path uses the Noise profiles above, with the Mac's key pinned from the QR code. A frame that has been tampered with, replayed or reordered closes the connection. A peer whose key isn't paired is refused before any method runs. Keys are rotated after 2^20 messages or an hour. The Noise code passes the published Noise test vectors. |
| FR-MC03 | Store keys on the device only. | The Mac keeps its link keys in the Keychain (this device only). The phone keeps its private key and each Mac's record in the Keychain (`AfterFirstUnlockThisDeviceOnly`), shared with its notification extension through an app group. Neither leaves the device, appears in a backup or is logged. |
| FR-MC04 | A paired device is a protocol 2 automation grant bound to its key. | The device's capabilities (the table above) and space scope are checked by the same authorization as the automation API: a space outside the scope is `NOT_FOUND`, a method without its capability is `PERMISSION_DENIED`. Grants are saved in `grants.json` (0600) with the device's public key and never a token, and an older `grants.json` migrates without losing a grant. A device grant has no expiry date and is revoked after 90 days unseen. The automation socket's same-user check is unchanged, and a device key can't authenticate on the socket. |
| FR-MC05 | Revoke a device at once. | **Revoke** in Settings → Devices closes the device's connections and subscriptions within a second, stops its pushes, and its next connection is refused. Removing the Mac on the phone deletes its keys there. |
| FR-MC06 | Find and reach the Mac on the same network, only when allowed. | **Allow on this network** is off by default; while it's off there is no listener on local interfaces and no advertisement. With it on, the Mac listens on its local interfaces on the fixed port and advertises `_trellis-link._tcp` with a short hash of its key, not the key. The phone connects directly, and Trellis Mobile asks for local network access with a reason. Turning the setting off stops that listener and the advertisement and closes local connections. |
| FR-MC07 | (Later, optional) Reach the Mac through a relay, for users without Tailscale. | **Allow through relay** is off by default; while it's off Trellis makes no connection to the relay. With it on, the Mac keeps an outbound connection to the relay, signed with its relay key, and the pairing code adds `relay` and `rid`. A phone on another network connects through it with the same handshake. Only the holder of the Mac's key can register its routing ID. The relay address can be changed to a self-hosted one. Turning the setting off closes the relay connection. |
| FR-MC08 | Choose the best path and recover from network changes. | The phone tries every path it knows at once (Bonjour and the saved local addresses, the saved Tailscale name and addresses, and the relay once FR-MC07 exists), uses the first handshake that completes, prefers the local path, and moves to it when it becomes reachable. On every new connection it subscribes again with `afterSequence`, so no event is lost or delivered twice, and input in flight carries an `idempotencyKey`, so it's never typed twice. After losing the connection it reconnects with backoff, or takes a fresh snapshot after `events.gap` or when the Mac's instance changed. The app shows the current path. |
| FR-MC09 | Show spaces, tabs, panes and agent state, in words. | **Spaces** lists the spaces in scope in the Mac's order, with names, tab counts and an agent summary in words, and a **Needs you** section first. **Space** lists its tabs in order with titles and, for split tabs, their panes. Agent tabs and panes show the agent's icon and **Working**, **Needs you**, **Done** or **Error**, never color alone. Changes on the Mac show within a second on the same network. VoiceOver reads, for example, "Claude Code in api-server needs your input". |
| FR-MC10 | Agent state events carry no private text. | The phone follows agents through the existing `agent` topic (`agent.state` with the pane, session, agent ID, state and time, within the subscriber's space scope). No event on any topic the phone subscribes to carries conversation text, a prompt or a command line. |
| FR-MC11 | Open a tab or pane as a faithful terminal without changing its size. | Tapping a tab opens its focused pane, and tapping a pane opens that pane. `session.attachMirror` returns the size, the mode preamble, a repaint of the Mac's current screen with attributes and up to 256 KB of scrollback, and an output cursor taken together with the repaint. The phone's terminal then shows the same screen text as the Mac's for the same session, including a full-screen program last drawn long ago. The PTY size doesn't change when the phone attaches, detaches or rotates. A session whose output dropped out of the journal reports a gap and is attached again. |
| FR-MC12 | Answer and instruct agents from the terminal. | On an agent pane that needs you, the agent bar's **Approve**, **Reject** and **Reply** call `agent.respond`, and need **Answer agents** or **Type into sessions**. The key bar, the keyboard and the composer send exactly their bytes through `session.sendInput`, and need **Type into sessions**; without it they're hidden. Without either, the terminal is read-only. A prompt is sent as typed, with no shell or Trellis interpretation. With **Require Face ID to send** on, Face ID is asked before the first send each time the app comes to the foreground. |
| FR-MC13 | Notify when an agent needs you, finishes or fails. | With **Notifications** on, an agent state change to needs you, done or error in a pane in scope sends one push within five seconds while the Mac is awake and online. The push service and APNs see only ciphertext and a generic "Trellis" alert, and the notification extension shows the agent, state and tab title. At most one push per pane every 30 seconds and 20 per device an hour, and none while that pane is open on the phone in the foreground. |
| FR-MC14 | Act from a notification without answering a prompt that moved on. | **Approve**, **Reject** and **Reply** appear only on a needs-you notification, for a device with **Answer agents** or **Type into sessions**. Choosing one reconnects in the background and calls `agent.respond` for that session with `expectedState: needsInput` and `expectedStateSince`, the time of the state change the notification is about. If the session ended, the state changed or the agent asks something newer, the Mac refuses with `INVALID_STATE`, nothing is sent, and the phone says so. If the Mac can't be reached in time, nothing is queued and the phone says it wasn't sent. |
| FR-MC15 | Say what the Mac is doing when it can't be reached. | The phone shows **Mac asleep or offline** with the last-seen time, and it never shows stale state as live. When the Mac was paired with a Tailscale address and the phone is off the local network, the message also suggests checking that Tailscale is on. On the Mac, **Keep this Mac awake while agents run** (off by default) holds a system activity while an agent pane is working. |
| FR-MC16 | (Later, optional) Keep the relay blind and bounded. | The relay forwards bytes only after both sides connect, never parses them, and logs no payloads, push contents or IP addresses beyond rate limiting. Starting limits: 4 phone streams per routing ID, 20 connections a minute per address, 8 MB a minute per stream, 10 minutes idle. |
| FR-MC17 | Bound the output sent to the phone. | Output for a mirror is sent in batches at most every 50 ms. When more than 1 MB is unacknowledged, the Mac stops that session's output and sends a gap, and the phone attaches again and gets a repaint. A busy session never delays events or other sessions on the same link, and the Mac app stays responsive. |
| FR-MC18 | Reach the Mac from anywhere over Tailscale, only when allowed. | **Allow over Tailscale** is off by default; while it's off nothing listens on a Tailscale address. With it on, the Mac listens on its Tailscale addresses (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) on the fixed port, accepts only peers with a tailnet address there, advertises nothing, and never uses `tailscale serve` or Funnel. When Tailscale stops, starts or changes address, the listener follows without user action, and Settings shows the state ("Waiting for Tailscale…"). A phone on the same tailnet connects with the same handshake from any network, and the app shows **Tailscale**. A device on the tailnet that isn't paired is refused at the handshake. Turning the setting off stops the listener and closes connections over Tailscale. |
| FR-MC19 | Keep the push service blind and bounded. | The push service accepts a push only when it is signed by the Mac key the handle was registered for, never parses or logs the payload, and logs no push token, and no IP address beyond rate limiting. A handle reveals nothing about the push token or the device. An unknown or retired handle is refused without saying whether a device exists. Its only secret is the Apple push key. |

## Release phases

1. **Local and Tailscale.** Pairing, device grants, **Allow on this network**, **Allow over Tailscale**, choosing the path, the Spaces, Space and Terminal screens, the agent bar and typing (FR-MC01 to FR-MC06, FR-MC08 to FR-MC12, FR-MC15, FR-MC17, FR-MC18). This covers following, seeing and acting at home and from anywhere on your tailnet, with no server to run.
2. **Notifications.** The push service, pushes and notification actions (FR-MC13, FR-MC14, FR-MC19), then the Live Activity.
3. **Later, optional: a relay** (FR-MC07, FR-MC16), for users who can't run Tailscale. It would extend the push service and carry the same Noise session.

## Trust and safety

- **Nothing is exposed by default.** No listener or advertisement exists until you turn one on, and each switch covers only its own interfaces.
- **Tailscale is a transport, not a credential.** Being on your tailnet lets a device reach the port, nothing more. It still needs a paired key and your **Allow** at the Mac, so a shared node, another user's device or a compromised machine on the tailnet gets nothing. Tailscale's access controls can narrow who reaches the port, in front of Trellis.
- **The push service is untrusted.** It can delay or drop notifications, but it can't read them, push to a phone through a handle registered for another Mac, or pair itself to your Mac. Self-host it if you don't want to rely on the hosted one.
- **A lost phone.** Revoke it in Settings → Devices. Until then, it can do only what its grant allows, inside its space scope, and **Require Face ID to send** keeps input behind the device owner's face. Pairing with **Answer agents** but without **Type into sessions** limits a phone to answering prompts. Removing it from your tailnet also cuts its Tailscale path.
- **A hostile local network.** Bonjour shows only a key hash, and the connection is authenticated by key, so a look-alike Mac or a man in the middle fails the handshake.
- **The QR code** works once, for five minutes, and pairs nothing without **Allow** on the Mac. Someone who photographs it would still need you to approve their device.
- **Nothing new is stored.** Terminal output, typed input and prompts aren't saved or logged on the Mac, the push service or the phone, beyond the mirror the phone holds in memory while it's open.
- **Output is never treated as instructions** (INT-06). Notification actions send fixed bytes or your own text, and only to the session and the prompt the notification is about.

## Known limits

- The Mac has to be awake and running Trellis. A sleeping Mac can't be woken from outside the local network.
- Away from home needs the Tailscale app on both devices, signed in to the same tailnet, with the phone's Tailscale VPN on. iOS runs one VPN at a time, so another VPN on the phone turns Tailscale off. A tailnet access policy that blocks the phone from the Mac's port blocks Trellis too.
- macOS may ask once whether Trellis may accept incoming connections. Refusing blocks both paths.
- Until phase 2, there are no notifications: the phone sees agent state only while the app is open.
- The terminal mirror uses the Mac's size, so a wide terminal is small on an iPhone until you zoom. Fitting the session to the phone is planned.
- A repaint doesn't restore character sets (line drawing), tab stops, OSC 8 links, inline images, the window title or the cursor's shape; programs set those again as they need them.
- On the Mac the link key is kept in the login Keychain, marked this-device-only and never synchronized. The data protection Keychain, which keeps it out of every backup, needs a signed build with a Keychain entitlement; until release builds have one, a Time Machine backup of the login Keychain holds the key, encrypted with the login password.
- **Approve** is `agent.respond`'s `1` `↩`, which is meant to match Claude Code's and Codex's approval menus. Whether `1` alone already confirms in each agent's current menu, leaving `↩` for whatever comes next, is **pending** observation per agent. An agent whose menu differs needs the key bar.
- Pushes depend on the push service and on Apple's push service, so they can arrive late or not at all.
- Live Activities and multi-Mac use on one phone come after the first release.
- The push and relay limits are starting values, to be tuned after real use.
- Manual checks that can't run in CI stay **pending** until observed: a real device on mobile data over Tailscale, APNs production, VoiceOver, and a hardware keyboard on iPad.
