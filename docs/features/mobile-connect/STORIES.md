# Mobile connect: stories

Implementation stories for [Mobile connect](../mobile-connect.md). That page is the behavior contract and wins over this file. If a story and the page disagree, fix the page first (`docs/development/workflow.md`), then the story.

Epics follow the page's [release phases](../mobile-connect.md#release-phases): phase 1 (epics 1 to 3) is usable on its own, at home on the same network and away from home over Tailscale, with no server to run. Phase 2 (epic 4) adds notifications, which need a small push service. A relay for users without Tailscale is optional and comes later (epic 5). Story IDs are stable, so moved stories keep their numbers. Points are first estimates of complexity (Fibonacci), not commitments. Tick a box only after observing the behavior. Items marked **(manual)** stay **pending** until someone has checked them on real hardware.

## Overview

| Story | Title | Requirements | Depends on | Points |
| --- | --- | --- | --- | --- |
| **Epic 1** | **Foundations** (phase 1) | | | |
| MC-1 | Shared link code and an iOS app project | Enabler | None | 5 |
| MC-2 | End-to-end encrypted channel | FR-MC02 | MC-1 | 8 |
| MC-3 | Device keys stay on the device | FR-MC03 | MC-1 | 3 |
| MC-4 | Paired devices as automation grants | FR-MC04 | MC-2 | 8 |
| MC-5 | Check agent events for the phone | FR-MC10 | None | 1 |
| MC-6 | Mirror attach API with a repaint | FR-MC11 | None | 8 |
| **Epic 2** | **Pairing and reaching the Mac** (phase 1) | | | |
| MC-7 | Reach the Mac on the same network | FR-MC06 | MC-2, MC-4 | 5 |
| MC-28 | Reach the Mac over Tailscale | FR-MC18 | MC-2, MC-4 | 5 |
| MC-8 | Start and approve pairing on the Mac | FR-MC01 | MC-4, MC-7 or MC-28 | 5 |
| MC-9 | Scan the code on the phone | FR-MC01, FR-MC03 | MC-3, MC-8 | 5 |
| MC-19 | Choose the path and recover | FR-MC08 | MC-9, MC-28 | 5 |
| MC-10 | Manage and revoke devices | FR-MC05 | MC-8 | 3 |
| **Epic 3** | **Follow and answer** (phase 1) | | | |
| MC-11 | See spaces, tabs, panes and agent state | FR-MC09 | MC-5, MC-9 | 5 |
| MC-12 | Open a tab or pane as a live terminal | FR-MC11 | MC-6, MC-11 | 8 |
| MC-13 | Type into a terminal | App behavior | MC-12 | 3 |
| MC-14 | Answer an agent from the terminal | FR-MC12 | MC-12 | 3 |
| MC-15 | Know when the Mac can't be reached | FR-MC15 | MC-11 | 3 |
| MC-16 | Use Trellis Mobile on iPad | App behavior | MC-12, MC-14 | 5 |
| MC-27 | Bound the output sent to the phone | FR-MC17 | MC-6, MC-12 | 5 |
| MC-30 | Try the app without a Mac (demo) | FR-MC20 | MC-11, MC-12, MC-14 | 3 |
| **Epic 4** | **Notifications** (phase 2) | | | |
| MC-29 | A push service that can't read notifications | FR-MC19 | MC-2 | 5 |
| MC-20 | Register a device for pushes | FR-MC13 | MC-29, MC-9 | 3 |
| MC-21 | Push when an agent needs you | FR-MC13 | MC-5, MC-20 | 5 |
| MC-22 | Show the decrypted notification | FR-MC13 | MC-21 | 3 |
| MC-23 | Act from a notification | FR-MC14 | MC-22, MC-14 | 5 |
| **Epic 5** | **After the first release** | | | |
| MC-24 | Keep the Mac awake while agents run (done early, with phase 1) | FR-MC15 | None | 2 |
| MC-25 | Live Activity for a working agent | Known limits | MC-21 | 5 |
| MC-26 | Several Macs on one phone | Known limits | MC-19 | 5 |
| MC-17 | A relay for users without Tailscale (optional) | FR-MC16 | MC-2, MC-29 | 8 |
| MC-18 | Connect the Mac to the relay (optional) | FR-MC07, FR-MC08 | MC-17, MC-19 | 5 |

## Definition of done (every story)

- [ ] The contract page and the API docs are updated first or alongside the code, including `docs/api/methods.md` for a new method or parameter and the error table in `docs/api/index.md` for any new error code.
- [ ] Tests assert observable behavior and failure safety, with time, network, Keychain and transports injected.
- [ ] `swift format`, `swift format lint --strict`, `swift build` and `swift test` are clean. New iOS, push service and relay code passes its own build and tests.
- [ ] An independent review agent has checked the change.
- [ ] Terminal output, typed input and prompts are never logged.
- [ ] New views have VoiceOver labels, and state is never shown by color alone.
- [ ] What was verified and what remains pending is recorded, and `docs/overview/status.md`, `README.md` and `CHANGELOG.md` are updated where this applies.

---

## Epic 1: Foundations

### MC-1: Shared link code and an iOS app project

**Definition.** As a Trellis developer, I want a portable library for the link protocol and an iOS app project that builds against it, so that the Mac and the phone share one implementation of the protocol.

The link code (pairing URI, framing, message models, channel crypto) lives in a new portable target that must compile for macOS and iOS without pulling in `TrellisCore`'s resources or the askpass helper. SwiftTerm is vendored with macOS as its only platform, so enabling iOS is an engine change that needs recording.

**Acceptance criteria**

- [x] **Given** a clean checkout, **when** I run `swift build` and `swift test`, **then** both pass without warnings and the new library's tests run. (Observed: `TrellisLinkTests` run in the full suite. SwiftPM's "missing creator for mutated node … SwiftTerm_SwiftTerm.bundle" line also appears on the base commit; it isn't a source warning.)
- [x] **Given** the iOS app project, **when** I build it for an iOS 17 simulator, **then** it builds against the shared library and the vendored SwiftTerm, and launches to an empty **Macs** screen. (Observed 2026-11-30: built with `scripts/build-ios.sh` (deployment target iOS 17), installed with `simctl` on an iPhone 18 Pro simulator running iOS 27.0, launched to **Macs** with "No Macs". An iOS 17 runtime and a real device are **pending**.)
- [x] **Given** the shared library, **when** I inspect its dependencies, **then** it imports neither AppKit nor `TrellisCore`. (`LinkPortabilityTests`: Foundation only; since MC-2 and MC-3 also CryptoKit and Security, which ship on both platforms.)
- [x] **Given** SwiftTerm now declares iOS, **when** I read `ThirdParty/SwiftTerm/PATCHES.md`, **then** the change is recorded, and SwiftTerm is still imported only by `TrellisTerminal` on the Mac and by the app's terminal view module on iOS. (`LinkPortabilityTests` checks it. One earlier exception remains: `Sources/TrellisUI/WorkspaceRootView.swift` imports `class SwiftTerm.TerminalView` since MAC-16, listed by name in the test, to move behind `TrellisTerminal`.)
- [x] **Given** Linux, **when** I run `scripts/test-linux.sh`, **then** the broker-only build still passes (the new targets don't break the Linux manifest).

### MC-2: End-to-end encrypted channel

**Definition.** As a Trellis user, I want everything between my phone and my Mac encrypted and authenticated end to end, so that no network, relay or look-alike Mac can read or change my sessions.

The channel uses `Noise_XXpsk3` for pairing and `Noise_IK_25519_ChaChaPoly_SHA256` for reconnecting, over any byte stream, so the local path, Tailscale and a later relay behave the same. Security rests on this channel alone: no path, including Tailscale, is trusted.

**Acceptance criteria**

- [x] **Given** the Noise implementation, **when** the published test vectors for both patterns run, **then** every vector passes. (`NoiseVectorTests`: cacophony's vectors for both patterns, every handshake and transport message and the handshake hash.)
- [x] **Given** a paired phone and Mac over an in-memory stream, **when** they handshake, **then** both hold matching session keys and can exchange frames both ways. (`LinkChannelTests`: pairing and reconnecting, including a 200 KB message and bytes split one at a time.)
- [x] **Given** an open session, **when** a frame is modified, replayed or reordered, **then** the connection closes and no method runs for that frame. (A dropped frame too. The channel delivers no message and stays closed.)
- [x] **Given** a peer whose static key isn't paired, **when** it attempts the reconnect handshake, **then** it is refused before any method runs. (The Mac checks the key from IK's first message and throws before writing anything.)
- [x] **Given** a server presenting a key other than the pinned Mac key, **when** the phone handshakes, **then** the phone aborts and sends no application data. (Reconnecting: the impostor can't read the first message. Pairing: the phone stops before its key and hello.)
- [x] **Given** an open session, **when** 2^20 messages have been sent or an hour has passed, **then** keys rotate without closing the connection or losing frames. (The hour on a live channel with the clock injected; the message count with a small limit injected and the 2^20 constant pinned. Marked by an empty encrypted message, then Noise `Rekey()`.)
- [x] **Given** a frame over the size limit, or a malformed or truncated handshake, **when** it is received, **then** the connection closes without crashing and without allocating the declared size. (A frame can't announce more than 65,535 bytes and only arrived bytes are held; a message over 4 MB is refused chunk by chunk.)

### MC-3: Device keys stay on the device

**Definition.** As a Trellis user, I want my pairing keys kept only on my devices, so that a backup, a log or a stolen file can't be used to impersonate them.

**Acceptance criteria**

- [x] **Given** the Mac's first use of the link, **when** its keys are created, **then** they are stored in the Keychain as this-device-only, and a second launch reuses them. (`LinkIdentityStore` with `LinkKeychainPolicy.mac`, `LinkIdentityTests`, Keychain injected. The app calls it once a path is on (MC-7). An ad-hoc build keeps the item in the login Keychain: see the page's known limits.)
- [ ] **Given** the phone's first pairing, **when** its key is created, **then** it is stored as `AfterFirstUnlockThisDeviceOnly` in an access group shared with the notification extension. (Policy done and tested: `LinkKeychainPolicy.phone(accessGroup:)`. The app now creates it on its first pairing (MC-9). **Pending**: the access group needs the signed app's entitlement.)
- [x] **Given** a paired device, **when** I inspect `grants.json`, logs and diagnostics exports, **then** they contain public keys at most, and no private key or one-time secret. (`DeviceGrantTests`: the record holds the public key only. A key pair prints as its public key (`LinkChannelTests`). Nothing in the link logs, and Trellis has no diagnostics export.)
- [x] **Given** a Keychain read that fails or returns nothing, **when** the link starts, **then** it reports the error and doesn't silently create a new identity that would orphan paired devices. (Store level: a failed read, a missing key while peers are paired, and a corrupt item are each reported, and nothing is created or overwritten.)
- [ ] **Given** the phone is restored from a backup onto a new device, **when** the app opens **(manual)**, **then** the old keys are absent and the Mac must be paired again.

### MC-4: Paired devices as automation grants

**Definition.** As a Trellis user, I want a paired device limited by the same capabilities and space scopes as automation, so that a phone can do only what I allowed and there is one authorization path to trust.

Today an `AutomationGrant` requires a `tokenHash` and an `expiresAt`. This story gives a grant a principal that is either a token or a device key, which changes the `grants.json` schema.

**Acceptance criteria**

- [x] **Given** a device grant, **when** it is saved, **then** `grants.json` (0600) holds the device's public key and no token. (`DeviceGrantTests`.)
- [x] **Given** the Allow sheet's permissions, **when** a grant is created, **then** it holds exactly the protocol 2 capabilities from the page's table (`workspace.read`, `session.output.read`, `agent.respond`, `session.input`, `session.start` with `agent.control`, `session.close`), and **Notifications** is stored as a device setting, not a capability.
- [x] **Given** an authenticated device, **when** it calls a method without the needed capability, **then** the call is refused with `PERMISSION_DENIED`, as for automation. (`DeviceGrantTests`.)
- [x] **Given** a device with `agent.respond` but not `session.input`, **when** it calls `agent.respond`, **then** it works, and `session.sendInput` is refused. (`DeviceGrantTests`.)
- [x] **Given** a device scoped to some spaces, **when** it asks for a space outside the scope, **then** the answer is `NOT_FOUND`. (`DeviceGrantTests`.)
- [x] **Given** a device scoped to some spaces, **when** events are delivered, **then** none concerns a space outside the scope. (`DeviceGrantTests`.)
- [x] **Given** a local process, **when** it connects to the automation socket with a device's public key, **then** it isn't authenticated: device authentication is reachable only after the link handshake.
- [x] **Given** the existing automation socket, **when** a peer of another user connects, **then** it is still rejected, and existing token grants keep working unchanged.
- [x] **Given** a `grants.json` written by an older Trellis, **when** this version loads it, **then** every grant survives, and a file from a newer version is never overwritten. (Schema 2 loads whole and becomes schema 3 only once a device is paired; schema 4 is left untouched. `DeviceGrantTests`, `GrantStorageTests`.)
- [ ] **Given** a device grant, **when** time passes, **then** it never expires by date, and a device not seen for 90 days is revoked, with Settings → Remote Access saying so (time injected in tests). (Revocation after 90 days unseen, its reason `unseen` and the revocation observers are done and tested. **Pending**: Settings → Remote Access showing it, MC-10.)
- [x] **Given** a device's capabilities, **when** I read `session.get` through the link, **then** the same field-level rules apply as for an automation grant with those capabilities. (Compared at the projection, where field rules live, for four permission sets; the link itself comes with MC-7.)

### MC-5: Check agent events for the phone

**Definition.** As the phone, I want to follow agents through the existing `agent` event topic, so that the workspace and notifications update without polling.

The `agent` topic and `agent.state` already ship in protocol 2 (`EventsV2.swift`, `docs/api/events.md`). This story only checks what the phone relies on.

**Acceptance criteria**

- [x] **Given** a grant with `workspace.read`, **when** it subscribes to the `agent` topic, **then** it receives `agent.state` with the pane, session, agent ID, state and time. (`AgentTopicForPhoneTests`. The time is `since`, added to `agent.state`: when the run entered the state. The envelope's `at` is when it was sent.)
- [x] **Given** a subscriber whose scope excludes the space, **when** that agent's state changes, **then** it receives nothing.
- [x] **Given** any event on the topics the phone subscribes to, **when** I inspect it, **then** it carries no conversation text, prompt, command line or arguments, and a test pins this. (Field lists pinned per agent event type, and no text-like field on the other topics.)
- [x] **Given** the state-change time in `agent.state`, **when** `agent.respond` is called with it as `expectedStateSince` (MC-23), **then** it identifies that state change exactly. (`since` equals `agent.runs`' `since` for the same run, and `agent.respond` refuses any other time with `INVALID_STATE`, including a newer prompt in the same state (`AutomationV2AgentTests.testExpectedStateSinceAnswersOnlyThatStateChange`). The `agent.respond` side was brought forward from MC-23; the phone's agent bar sends it too.)

### MC-6: Mirror attach API with a repaint

**Definition.** As the phone's terminal, I want the session's size, modes and a repaint of the Mac's current screen in one answer, so that I show the same screen as the Mac without replaying everything.

`session.readOutput` with `view: "screen"` returns plain text without colors, so it can't draw the screen. The repaint is generated from the Mac's own terminal (`TrellisTerminal`): its visible cells with attributes, the cursor, and up to 256 KB of scrollback, as escape sequences.

**Acceptance criteria**

- [x] **Given** a running session and `session.output.read`, **when** the client calls `session.attachMirror`, **then** it gets the size, a mode preamble, a repaint and an output cursor. (`SessionMirrorTests`. The modes come back as `modes`, applied after the repaint.)
- [x] **Given** the answer applied to a headless terminal of that size, followed by output from the cursor, **when** I compare screens, **then** the text, colors and cursor match the Mac's terminal for the same session. (`TerminalMirrorTests`: every cell's text and attributes, the cursor and the modes, before and after more output, with a headless terminal as the source.)
- [x] **Given** output arriving while the repaint is generated, **when** the answer is built, **then** the repaint and the cursor are taken together on the terminal's parse queue, so no byte is missing or drawn twice. (Both are read in one synchronous main-actor call, where output is parsed and journaled in one callback; the test reads exactly the output that followed.)
- [x] **Given** a full-screen program last drawn more than 256 KB of output ago, **when** it is attached, **then** the screens still match.
- [x] **Given** a session using the alternate screen with mouse or bracketed-paste modes, **when** it is attached, **then** those modes are restored.
- [x] **Given** a remote workspace session, **when** it is attached, **then** the same rules apply, with its host in the grant's host scope as for `session.readOutput`. (Refused without its host, as `session.readOutput` is (`AutomationV2RemoteTests`).)
- [x] **Given** no `session.output.read`, **when** the client calls it, **then** it is refused and no output is returned.
- [x] **Given** a session outside the scope, **when** the client calls it, **then** the answer is `NOT_FOUND`.
- [x] **Given** a cursor whose output has dropped out of the journal, or an app restart, **when** the client resumes, **then** it gets a gap and can attach again, never silently missing output.
- [x] **Given** any attach or detach, **when** it completes, **then** the PTY size is unchanged and the broker's single client is unaffected. (Size and screen checked; attaching reads the engine only and never reaches the broker.)
- [x] **Given** `docs/api/methods.md`, **when** this ships, **then** it documents `session.attachMirror`, and the MCP tool list and CLI help follow from the catalog. (Also `trellis session mirror` and events.md's "Mirroring a session".)

---

## Epic 2: Pairing and reaching the Mac

### MC-7: Reach the Mac on the same network

**Definition.** As a Trellis user, I want my phone to find my Mac on the local network, so that it connects quickly and works with no internet.

**Acceptance criteria**

- [x] **Given** a fresh install, **when** Trellis runs, **then** **Allow on this network** is off, and nothing listens on a local interface and nothing is advertised. (`LinkPlanTests`, `LinkConnectionTests`: no binding, no advertisement, and the link key isn't even read.)
- [x] **Given** **Allow on this network** is on, **when** Trellis runs, **then** it listens on its local interfaces on the fixed port (default 47821) and advertises `_trellis-link._tcp` with a short hash of its key and not the key. (One listener per address, never the wildcard. Observed 2026-11-30 with `dns-sd -Z`: the real DNS-SD registration publishes the service with only `kh=<hash>` in its TXT record.)
- [x] **Given** the listener has run once, **when** Trellis restarts, **then** it uses the same port, so saved addresses keep working. (The port is a saved setting, `MobileLinkSettings`, written with the workspace; `LinkPlanTests`.)
- [x] **Given** **Allow on this network** is off and **Allow over Tailscale** is on, **when** a device connects to the Mac's Wi-Fi or Ethernet address on the port, **then** the connection is refused. (No listener is bound on a non-Tailscale address then, so the connection is refused by the system; `LinkPlanTests`.)
- [ ] **Given** a paired phone on the same network, **when** it opens the Mac, **then** it connects directly, and the app shows **Local**. (The session reaches `connected(.local)` against the real listener (`LinkConnectionTests`). **Pending**: seen in the app on a phone.)
- [ ] **Given** the phone hasn't been granted local network access, **when** it first browses, **then** iOS asks with Trellis's stated reason, and refusing shows how to enable it instead of failing silently. (`NSLocalNetworkUsageDescription` and `NSBonjourServices` are in the built app's Info.plist, and a refused browse shows "Local network access is off" with the Settings path. **Pending**: observed on a device.)
- [x] **Given** **Allow on this network** is turned off, **when** the setting changes, **then** the local listener and advertisement stop and open local connections close, and connections over Tailscale stay open. (`LinkConnectionTests`: the Tailscale connection is never dropped.)
- [x] **Given** an unpaired device on the network, **when** it connects to the listener, **then** it gets no workspace data and is refused at the handshake. (It also gets a "not paired" refusal frame, shown by the phone.)
- [x] **Given** many connections or stalled handshakes, **when** they exceed the limits, **then** extra connections are refused and the app stays responsive. (16 connections, 8 in a handshake, 10 seconds to finish; one thread per connection, off the main thread. `testStalledHandshakesAreBoundedAndTimedOut`.)
- [ ] **Given** the port is taken, **when** the listener starts, **then** Settings shows the error and Trellis keeps working. (The status says "Not listening: The port is already in use…" and pairing reports it isn't listening (`testAPortInUseIsReportedAndNothingElseBreaks`); the listener is retried every 5 seconds. **Pending**: seen in the running Settings pane.)

### MC-28: Reach the Mac over Tailscale

**Definition.** As a Trellis user away from home, I want my phone to reach my Mac over my tailnet, so that I can follow and answer agents from anywhere without a server or port forwarding.

Reuse the Tailscale discovery MCP sharing already has (`Sources/TrellisCore/Tailscale.swift`: the trusted `tailscale` CLI, `TailscaleStatus` with the MagicDNS name and addresses, `IPAddressLiteral.isTailnet`). Listen directly on the Tailscale addresses, not through `tailscale serve`: the link is raw TCP, and Noise already authenticates both ends.

**Acceptance criteria**

- [x] **Given** a fresh install, **when** Trellis runs, **then** **Allow over Tailscale** is off and nothing listens on a Tailscale address. (`LinkPlanTests`; Tailscale isn't even asked while both switches are off, `LinkCoordinatorTests`.)
- [x] **Given** **Allow over Tailscale** is on and Tailscale is running, **when** Trellis runs, **then** it listens on each of the Mac's Tailscale addresses on the fixed port, advertises nothing over Bonjour there, and adds no `tailscale serve` or Funnel entry (the serve configuration is unchanged). (`LinkPlanTests`, `LinkConnectionTests`; the link never runs `tailscale serve`: it only reads `tailscale status`.)
- [x] **Given** the Tailscale listener, **when** a connection arrives from an address outside the tailnet ranges, **then** it is closed before the handshake. (`testTheTailscaleListenerClosesPeersOutsideTheTailnetBeforeTheHandshake`: closed with no byte read or written.)
- [ ] **Given** Tailscale isn't installed, is stopped or is signed out, **when** the setting is on, **then** Settings says so (for example "Waiting for Tailscale…") and nothing listens, and when Tailscale starts, the listener comes up without user action (status injected in tests). (`LinkCoordinatorTests`: the status goes from waiting (stopped, signed out) to listening on the new address with no action. **Pending**: the wording seen in the running Settings pane.)
- [x] **Given** the Mac's Tailscale address changes, **when** Trellis notices, **then** the listener moves to the new address, and connected phones receive the new addresses. (`LinkPlanTests`, and a `link.addresses` notification in `testConnectedPhonesReceiveNewAddressesWhenTheyChange`.)
- [x] **Given** a device on the tailnet that isn't paired, **when** it connects, **then** it gets no workspace data and is refused at the handshake. (The same handshake check on every path.)
- [x] **Given** **Allow over Tailscale** is turned off, **when** the setting changes, **then** the Tailscale listener stops and connections over Tailscale close, and local connections stay open. (`testTurningAPathOffClosesOnlyThatPathsConnections`.)
- [x] **Given** many connections or stalled handshakes over Tailscale, **when** they exceed the limits, **then** extra connections are refused and the app stays responsive. (The same limits count every path.)
- [ ] **Given** I change the port in Settings, **when** I apply it, **then** Trellis asks first, warning that phones away from home can't reach the Mac until they connect once on the local network or pair again. (The confirmation is in Settings → Remote Access. **Pending**: seen in the running app.)
- [ ] **Given** a real iPhone on mobile data with Tailscale on **(manual)**, **when** I open the Mac, **then** it connects, and the app shows **Tailscale**.
- [ ] **Given** a tailnet access policy that blocks the phone from the Mac's port **(manual)**, **when** the phone connects, **then** it reports the Mac as unreachable with the Tailscale hint (MC-15), and nothing crashes.

### MC-8: Start and approve pairing on the Mac

**Definition.** As a Trellis user, I want to start pairing on my Mac and approve the device there, so that nothing gets access without my decision at the Mac.

`PairingCode` (MC-1) changes here: it gains `ts` for the Tailscale name and addresses, `lan` becomes optional, and a code must hold at least one address.

**Acceptance criteria**

- [ ] **Given** **Allow on this network** and **Allow over Tailscale** are both off, **when** I choose **Pair iPhone or iPad…**, **then** Trellis says pairing needs one, offers to turn on either, and shows no code until one is on. (No code without a path (`testNoCodeUntilAPathIsOn`); the sheet offers both switches. **Pending**: seen in the running app.)
- [ ] **Given** **Settings → Remote Access**, **when** I choose **Pair iPhone or iPad…**, **then** a QR code appears with a visible expiry of five minutes. (The code expires after 300 seconds (`LinkPairingTests`); the sheet draws it with Core Image and counts down. **Pending**: seen in the running app.)
- [x] **Given** **Allow on this network** is on, **when** the code is made, **then** it holds the Mac's local addresses in `lan`. (`LinkPairingTests`.)
- [x] **Given** **Allow over Tailscale** is on and Tailscale is running, **when** the code is made, **then** it holds the Mac's MagicDNS name and Tailscale addresses in `ts`. (`LinkPairingTests`.)
- [x] **Given** a path that is off, **when** the code is made, **then** it holds no address for that path. (`LinkPairingTests`.)
- [ ] **Given** only **Allow over Tailscale** is on and Tailscale is stopped, **when** I choose **Pair iPhone or iPad…**, **then** no code is shown, and Trellis says Tailscale isn't running. (`startPairing` fails with `tailscaleNotRunning(.stopped)`, which the sheet words as "Tailscale isn't running". **Pending**: seen in the running app.)
- [x] **Given** a pairing URI with neither `lan` nor `ts`, or with a malformed `ts`, **when** it is parsed, **then** it is refused (`TrellisLinkTests`). (`PairingCodeTailscaleTests`.)
- [ ] **Given** a valid handshake, **when** it completes, **then** the Mac asks **Allow "<device name>" to connect?** with the permissions, their defaults and the space scope. (The request reaches the app with the device's name, platform and key hash (`LinkPairingTests`). **Pending**: the sheet seen in the running app.)
- [ ] **Given** the sheet, **when** I look at Read workspace, **then** it is on and can't be turned off; View output, Answer agents, Type into sessions and Notifications are on; and Start and restart and Close are off by default. (The sheet starts from `DevicePermissions.defaults` with Notifications on. **Pending**: seen in the running app.)
- [x] **Given** the sheet, **when** I choose **Allow**, **then** a grant is created with exactly the chosen permissions and scope. (`testAllowCreatesExactlyTheChosenGrantAndThePhoneSavesTheMac`.)
- [x] **Given** the sheet, **when** I choose **Cancel** or close Settings, **then** no grant exists and the phone says it was declined. (`testDeclineLeavesNoGrantAndThePhoneSaysDeclined`, `testClosingSettingsDeclinesTheWaitingRequest`; closing the Settings window retires the code.)
- [x] **Given** a code past five minutes or already used, **when** a phone presents it, **then** the handshake fails, no sheet appears, and no grant exists. (`testAnExpiredCodeFailsWithoutASheet`, `testACodeWorksOnce`.)
- [x] **Given** a wrong secret, **when** a phone attempts pairing, **then** the handshake fails with no sheet, and repeated attempts are rate-limited. (5 failures a minute, then busy until the minute passes.)
- [x] **Given** a device name holding control characters or an extreme length, **when** the sheet shows it, **then** it is shown safely and truncated. (The request's name is already made safe (`testAHostileDeviceNameIsShownSafelyAndTruncated`).)
- [x] **Given** pairing is cancelled or fails at any step, **when** I check `grants.json`, **then** nothing has changed. (Every ending but Allow leaves the grant store without a device, `LinkPairingTests`; a late Allow after the phone left grants nothing.)

### MC-9: Scan the code on the phone

**Definition.** As a Trellis user, I want to add my Mac by scanning its code, so that I can pair without typing anything.

**Acceptance criteria**

- [ ] **Given** the **Macs** screen, **when** I tap **Add Mac**, **then** the camera opens with instructions, after iOS asks for camera access with Trellis's reason. (Built: AVFoundation scanner with instructions and `NSCameraUsageDescription`. **Pending**: a device with a camera.)
- [ ] **Given** camera access is refused, **when** the scanner opens, **then** it explains how to enable it. (**Pending**: observed on a device.)
- [ ] **Given** a valid code, **when** it is scanned, **then** the phone connects over any address in it and shows that it is waiting for approval on the Mac. (`PhonePairing` races every address and calls back once the Mac has the request (`LinkPairingTests`). **Pending**: seen in the app.)
- [ ] **Given** a code with only `ts` and a phone on mobile data with Tailscale on, **when** it is scanned, **then** pairing completes the same way.
- [ ] **Given** no address in the code answers (for example Tailscale is off on the phone), **when** it is scanned, **then** the phone says it can't reach the Mac and suggests joining the same Wi-Fi or turning on Tailscale, and nothing is saved. (`unreachable`, `testAPhoneThatCantReachAnyAddressSavesNothing`. **Pending**: the wording seen in the app.)
- [ ] **Given** a QR code that isn't `trellis-pair:v1`, is malformed, or has an unknown version, **when** it is scanned, **then** the phone says why and connects nowhere. (Parse errors tested in `PairingCodeTests`; each has words in the app. **Pending**: seen in the app.)
- [ ] **Given** the Mac approves, **when** the answer arrives, **then** the Mac is saved and the phone moves to its workspace without any further scan. (The phone gets the saved Mac with the welcome's addresses (`LinkPairingTests`) and opens its **Spaces**. **Pending**: seen in the app.)
- [ ] **Given** the Mac declines, the code expired or the handshake fails, **when** that happens, **then** the phone says which, and no record is saved. (Each is its own `PhonePairingError` (`LinkPairingTests`). **Pending**: seen in the app.)
- [ ] **Given** a saved Mac, **when** the app is relaunched, **then** it reconnects by key over any saved address, with no code or token. (`LinkSession` with the saved key (`LinkConnectionTests`). **Pending**: an app relaunch observed.)
- [x] **Given** the Mac's local or Tailscale addresses changed since pairing, **when** the phone next connects, **then** it replaces its saved addresses with the ones the Mac sends. (Every welcome replaces them (`SavedMacStoreTests`, `LinkConnectionTests`), and the app saves the record.)
- [x] **Given** **Cancel** while waiting, **when** I tap it, **then** the connection closes and nothing is saved on either device. (`testCancelOnThePhoneWhileWaitingEndsTheRequestWithNothingSaved`: the Mac's sheet closes and a late Allow grants nothing; the app cancels the pairing task.)

### MC-19: Choose the path and recover

**Definition.** As a Trellis user, I want the app to pick the best path and survive network changes, so that I don't have to think about whether I'm home or away.

Each path is its own Noise session, so moving paths means a new connection. The phone subscribes again with `afterSequence` instead of carrying subscriptions across.

**Acceptance criteria**

- [ ] **Given** the local path and Tailscale are both reachable, **when** the phone connects, **then** it tries both at once, uses the first handshake that completes, prefers **Local**, and shows the current path. (`testBothPathsReachablePrefersLocal`. **Pending**: the path seen in the app.)
- [x] **Given** the phone is on Tailscale, **when** the local path becomes reachable (I get home), **then** it opens the local connection, subscribes again with `afterSequence`, closes the Tailscale connection, and no event is delivered twice or lost. (`testOnTailscaleItMovesToTheLocalPathWhenItAppears`.)
- [x] **Given** a local connection, **when** Wi-Fi drops, **then** it reconnects over Tailscale, if the Mac was paired with a Tailscale address, with backoff. (`testWhenWiFiDropsItReconnectsOverTailscale`.)
- [x] **Given** a reconnect, **when** the events are still in the ring, **then** they resume from the last sequence. (`testAfterALostConnectionItReconnectsAndResumesFromTheLastSequence`.)
- [x] **Given** an `events.gap`, **when** it arrives, **then** the phone takes a fresh snapshot. (`testAGapAsksForAFreshSnapshot`: the session asks the app for one; the snapshot itself is MC-11.)
- [x] **Given** the Mac restarted, **when** the phone reconnects, **then** it detects the new instance and takes a fresh snapshot. (`testARestartedMacAsksForAFreshSnapshot`.)
- [x] **Given** a path change, **when** input was in flight, **then** its `idempotencyKey` keeps it from being sent twice. (`LinkSession.callIdempotent` waits for a new connection and resends with the same key; while the Mac's first run is still going, the resend's `CONFLICT` is asked again until the window ends. `LinkConnectionTests.testInputLostMidCallIsSentAgainButTypedOnce` runs the input on the real link server, drops the connection before the answer, and sees it typed once.)
- [ ] **Given** open terminals, **when** the path changes, **then** they attach again and match the Mac. (The session reports `.reconnected`, and open terminals subscribe and attach again. **Pending**: seen in the app.)
- [ ] **Given** the app goes to the background and returns, **when** it is foregrounded, **then** it reconnects and refreshes without user action. (The app stops sessions in the background and starts them in the foreground. **Pending**: observed on a device.)
- [ ] **Given** a real phone with a terminal open and Tailscale on **(manual)**, **when** I walk out of Wi-Fi range, **then** it moves to **Tailscale** and the terminal still matches the Mac.

### MC-10: Manage and revoke devices

**Definition.** As a Trellis user, I want to see and revoke my paired devices, so that I can cut off a lost phone immediately.

**Acceptance criteria**

- [ ] **Given** paired devices, **when** I open **Settings → Remote Access**, **then** each shows its name, permissions, space scope, when it was last seen and over which path (**Local** or **Tailscale**). (Built, with revocation reasons ("not seen for 90 days"). **Pending**: seen in the running app.)
- [x] **Given** a connected device, **when** I choose **Revoke**, **then** its connections and subscriptions close within a second. (`testRevokeClosesTheConnectionWithinASecondAndTheNextConnectionIsRefused`, with the app's revocation observer's steps.)
- [ ] **Given** a revoked device, **when** it tries to connect, **then** it is refused, and the phone says it's no longer paired. (The session ends in `notPaired` and stops retrying until the app comes back to the foreground, since the refusal is unauthenticated; the app shows "No longer paired". **Pending**: seen in the app.)
- [x] **Given** a revoked device with a request in flight, **when** the revoke lands, **then** the request doesn't take effect afterwards. (`testARequestAfterRevocationDoesNotRun`: the live grant check answers `AUTH_REQUIRED`.)
- [ ] **Given** **Remove** on the phone, **when** I confirm, **then** that Mac's keys and records are deleted on the phone. (`SavedMacStoreTests`; the app deletes the phone's key with the last Mac. **Pending**: observed on a device.)
- [x] **Given** a device's permissions are edited, **when** I save, **then** the new limits apply to its open connection without re-pairing. (`testEditedPermissionsApplyToTheOpenConnectionWithoutPairingAgain`: a narrowing closes the connection and the phone signs in again; a widening applies at once.)

No push reaches a revoked device: that check moved to MC-21, with pushes.

---

## Epic 3: Follow and answer

### MC-11: See spaces, tabs, panes and agent state

**Definition.** As a Trellis user away from my Mac, I want to see my spaces, their tabs and panes, with each agent's state in words, so that I know at a glance which agent needs me and can open it.

Follows the **Spaces** and **Space** screens in the mobile mockups.

**Acceptance criteria**

- [ ] **Given** a connected device, **when** **Spaces** opens, **then** it lists the spaces in scope in the Mac's sidebar order, each with its name, tab count and an agent summary in words (for example "1 needs you · 2 working"). (Spaces have no color on the Mac, so the page now says none is shown. Order and summary tested in `MobileWorkspaceTests`. **Pending**: seen in the app.)
- [ ] **Given** agent panes that need me, in any space in scope, **when** **Spaces** opens, **then** they are listed first in a **Needs you** section, and tapping one opens its terminal. (`testNeedsYouListsEveryWaitingAgentPaneAcrossSpaces`. **Pending**: seen in the app.)
- [ ] **Given** a space, **when** I open it, **then** **Space** lists its tabs in the Mac's order with their titles and leading icons, and a split tab lists its panes under it. (Order and panes from `paneIds`, `testSpacesTabsAndPanesKeepTheMacsOrder`. **Pending**: seen in the app.)
- [ ] **Given** agent tabs and panes, **when** they are listed, **then** each shows the agent's icon and **Working**, **Needs you**, **Done** or **Error** in words, never color alone. (`StateCapsule` shows the words with a symbol; words tested in `MobileWorkspaceTests`. **Pending**: seen in the app.)
- [ ] **Given** the same network, **when** a tab is renamed, a tab or pane is added or closed, or an agent's state changes on the Mac, **then** the phone shows it within a second. (An `agent.state` is applied as it arrives; anything else takes a fresh `workspace.get` 0.1 s later (`testAnAgentStateEventUpdatesThePaneAndAnythingElseAsksForASnapshot`). **Pending**: timed on a phone.)
- [ ] **Given** spaces outside the scope, **when** **Spaces** opens, **then** they don't appear in any form, including in the **Needs you** section. (The phone shows only `workspace.get`'s answer, which the grant scopes (MC-4). **Pending**: seen in the app.)
- [ ] **Given** a tab or pane is closed on the Mac while it is open on the phone, **when** the event arrives, **then** the phone returns to its space and says it closed. (Built: `AppModel.terminalClosed`. **Pending**: seen in the app.)
- [ ] **Given** an agent that needs me, **when** VoiceOver reads the row **(manual)**, **then** it says, for example, "Claude Code in api-server needs your input". (The label is `AgentWords.spoken`, tested.)

### MC-12: Open a tab or pane as a live terminal

**Definition.** As a Trellis user, I want to tap a tab or pane and see it as a live terminal, so that I see exactly what is on the Mac's screen.

**Acceptance criteria**

- [ ] **Given** `session.output.read`, **when** I tap a tab, **then** its focused pane opens as a terminal, and when I tap a pane, that pane opens. (`focusedPane` tested. **Pending**: seen in the app.)
- [ ] **Given** the terminal is open, **when** I compare it with the Mac, **then** it shows the same screen text and keeps updating. (The phone subscribes, attaches and joins output at the cursor's offset (`MirrorSplicer`, `MobileTerminalTests`: no byte missing or drawn twice). **Pending**: compared with the Mac on a phone.)
- [ ] **Given** a split tab, **when** its terminal is open, **then** a strip of its panes shows in the header, and tapping one switches to it without going back. (Built. **Pending**: seen in the app.)
- [ ] **Given** the title menu, **when** I pick another tab of the same space, **then** that tab's terminal opens. (Built. **Pending**: seen in the app.)
- [ ] **Given** the terminal, **when** I pinch, drag or double-tap, **then** it zooms, pans or fits the width, at the Mac's size. (Built: the terminal is sized to the Mac's grid inside a zooming scroll view. **Pending**: on a phone.)
- [ ] **Given** the terminal is open, **when** I rotate the phone, open it or leave it, **then** the PTY size doesn't change and the Mac's layout stays the same. (The phone sends no size; attaching changes nothing (MC-6). **Pending**: rotated on a phone.)
- [ ] **Given** the session is resized on the Mac, **when** the change arrives, **then** the mirror attaches again at the new size. (New `session.resized` event, `testLiveSourcesEmitTheirEventsWithin250Milliseconds`; the mirror attaches again on it. **Pending**: seen in the app.)
- [ ] **Given** the phone reconnects after a loss, **when** output dropped out of the journal, **then** the terminal attaches again and matches the Mac, rather than showing a corrupted screen. (A hole or a gap makes `MirrorSplicer` ask for a new attach (`testOutputOlderThanTheCursorIsDroppedAndAHoleAttachesAgain`); a new connection attaches again. **Pending**: seen in the app.)
- [ ] **Given** no `session.output.read`, **when** I tap a tab or pane, **then** the app says output isn't allowed, and shows no terminal. (Built from `grant.get`. **Pending**: seen in the app.)
- [ ] **Given** the terminal is closed or the app goes to the background, **when** I inspect the device, **then** no output was written to disk. (The mirror lives in memory only, is cleared when the terminal closes, and is covered while the app isn't in front, so the app switcher's snapshot holds none. **Pending**: inspected on a device.)
- [ ] **Given** the session shows hostile escape sequences, **when** they render, **then** they can't reach the clipboard, open links or send input without my action. (The terminal's own replies are dropped (the Mac's terminal answered them), taps aren't mouse reports, and the clipboard and link callbacks do nothing. **Pending**: tried on a device.)

### MC-13: Type into a terminal

**Definition.** As a Trellis user, I want to type into a terminal from the phone, so that I can handle anything the agent bar doesn't cover.

**Acceptance criteria**

- [ ] **Given** **Type into sessions**, **when** I tap `Esc`, `Tab`, `⌃`, an arrow or `↩` on the key bar, **then** the session receives exactly that key's bytes. (`testTheKeyBarSendsExactlyEachKeysBytes`, `testInputCarriesItsBytesAndAnIdempotencyKey`. **Pending**: seen in the app.)
- [ ] **Given** `⌃` then `C`, **when** I type them, **then** the session receives `0x03`, and the modifier clears afterwards. (`testControlThenCSendsETXAndTheModifierClears`. **Pending**: seen in the app.)
- [ ] **Given** the keyboard button, **when** I tap it, **then** the system keyboard opens, and typed text reaches the session. (Built. **Pending**: on a device.)
- [ ] **Given** a session in application cursor mode, **when** I tap an arrow, **then** the bytes match that mode. (Bytes per mode tested; the mode is the terminal's, restored by the repaint's modes. **Pending**: in `vim` on a phone.)
- [ ] **Given** no **Type into sessions**, **when** I open the terminal, **then** the key bar, keyboard and composer aren't offered. (Built: hidden, and the terminal can't take the keyboard. **Pending**: seen in the app.)
- [x] **Given** a path change while input is in flight, **when** it is retried, **then** its `idempotencyKey` keeps it from being typed twice. (Every send is `callIdempotent` with a key; `testInputLostMidCallIsSentAgainButTypedOnce`, as in MC-19.)
- [ ] **Given** the session has ended or the connection is lost, **when** I type, **then** nothing is queued for later, and the app says it wasn't sent. (A call with no connection now fails at once (`testInputWithNoConnectionFailsAtOnceAndIsNeverQueued`; it used to wait up to 8 s), and a failed send drops what waits. **Pending**: the words seen in the app.)

### MC-14: Answer an agent from the terminal

**Definition.** As a Trellis user, I want an agent bar under an agent's terminal, so that I can approve, reject or instruct it on a phone without hunting for keys.

**Acceptance criteria**

- [ ] **Given** an agent pane, **when** its terminal is open, **then** the agent bar shows the agent's icon, its state in words and how long it has been in that state, and updates without my action. (Built; durations in words tested. **Pending**: seen in the app.)
- [ ] **Given** the agent needs me and the device has **Answer agents** or **Type into sessions**, **when** I look at the bar, **then** it offers **Approve**, **Reject** and **Reply**. (Either permission answers (`testPermissionsFollowTheGrant`). **Pending**: seen in the app.)
- [ ] **Given** **Approve**, **Reject** or **Reply**, **when** I choose it, **then** the phone calls `agent.respond` with `approve`, `reject` or `reply` and `expectedState: needsInput`, and nothing else is sent. (`testAnswersCallAgentRespondOnlyWhileTheAgentNeedsYou`. **Pending**: against a real agent.)
- [ ] **Given** the agent moved on before my answer arrived, **when** the Mac answers `INVALID_STATE`, **then** nothing was sent, and the phone says the prompt changed. (`testFailuresSayWhatHappened`. **Pending**: seen in the app.)
- [ ] **Given** **Type into sessions**, **when** I send a prompt from the composer, including quotes, `$()` and new lines, **then** it arrives as typed through `session.sendInput`, with no shell or Trellis interpretation. (One `text` paste, as typed, then Return (`testTheComposerSendsTheTextAsTyped`). **Pending**: against a real agent.)
- [ ] **Given** the composer, **when** I use dictation, **then** the text appears in the composer and isn't sent until I send it. (System dictation fills the field; only **Send** sends. **Pending**: on a device.)
- [ ] **Given** **Answer agents** without **Type into sessions**, **when** I open an agent pane, **then** only **Approve**, **Reject** and **Reply** are offered; with neither, the terminal is read-only. (Built. **Pending**: seen in the app.)
- [ ] **Given** **Require Face ID to send** is on, **when** I first send after the app comes to the foreground, **then** Face ID is asked first, and a failure or cancel sends nothing. (`SendGate` before every send, reset when the app leaves the foreground; the setting is on the **Macs** screen. **Pending**: on a device with Face ID.)
- [ ] **Given** a lost connection, **when** I answer or send, **then** nothing is sent later, the message stays in the composer, and the app says it wasn't sent. (Built on the same no-queue rule as MC-13. **Pending**: seen in the app.)

### MC-15: Know when the Mac can't be reached

**Definition.** As a Trellis user, I want the app to say plainly when my Mac is unreachable, so that I never act on stale state.

**Acceptance criteria**

- [ ] **Given** the Mac can't be reached, **when** the phone gives up the current attempt, **then** it shows **Mac asleep or offline** with the last-seen time. (Built on every screen. **Pending**: seen in the app.)
- [ ] **Given** the Mac was paired with a Tailscale address and the phone isn't on the Mac's local network, **when** the Mac can't be reached, **then** the message also suggests checking that Tailscale is on. (When Bonjour doesn't find the Mac here. **Pending**: seen in the app.)
- [ ] **Given** last-known spaces and tabs are shown, **when** the Mac is offline, **then** states read as past ("Was working"), not as live capsules. (`testWhileOfflineStatesReadAsPast`. **Pending**: seen in the app.)
- [ ] **Given** the Mac is offline, **when** I look at the terminal or the agent bar, **then** sending and answering are disabled. (Built, and refused in the model too. **Pending**: seen in the app.)
- [ ] **Given** the Mac comes back, **when** the phone reconnects, **then** the state is refreshed and the offline banner goes away without my action. (A new connection refreshes and attaches open terminals again. **Pending**: seen in the app.)
- [ ] **Given** the device was revoked, **when** connecting fails for that reason, **then** the app says it's no longer paired, not that the Mac is offline. (**Pending**: seen in the app.)

### MC-16: Use Trellis Mobile on iPad

**Definition.** As a Trellis user with an iPad, I want the workspace beside the session with hardware keyboard support, so that I can work properly from a larger screen.

**Acceptance criteria**

- [ ] **Given** an iPad, **when** I open a Mac, **then** spaces and tabs are on the left and the selected tab or pane's terminal on the right. (Built: `RootView`. **Pending**: on an iPad.)
- [ ] **Given** an agent pane on iPad, **when** I select it, **then** its terminal opens with the agent bar. (**Pending**: on an iPad.)
- [ ] **Given** a hardware keyboard **(manual)**, **when** I type, including control keys and arrows, **then** the session receives the matching bytes.
- [ ] **Given** Split View or Slide Over at a narrow width, **when** the app resizes, **then** it falls back to the iPhone layout without losing the selected pane. (Both layouts read one path. **Pending**: on an iPad.)
- [ ] **Given** rotation or a window resize, **when** it happens, **then** the PTY size doesn't change. (The phone never sends a size. **Pending**: on an iPad.)

### MC-27: Bound the output sent to the phone

**Definition.** As a Trellis user, I want a busy session to stay smooth on the phone, so that a long build log never clogs the link or slows the Mac.

**Acceptance criteria**

- [x] **Given** a mirror, **when** the session prints, **then** output is sent in batches at most every 50 ms. (`OutputPacer`; `testOutputArrivesInBatchesAtMostEvery50MillisecondsAndAcknowledgedOutputKeepsFlowing` over the real link.)
- [x] **Given** more than 1 MB unacknowledged for a session, **when** more output arrives, **then** the Mac stops that session's output and sends a gap, and the phone attaches again and gets a repaint. (`link.outputAck` acknowledges; `testAFloodWithoutAcknowledgementsStopsWithOneGapAndOtherEventsStillArrive`: one gap, then silence until the attach. The phone's splicer attaches again on a gap (`MobileTerminalTests`).)
- [x] **Given** one session flooding output, **when** another session or an agent changes, **then** its events still arrive within a second on the same network. (Loopback: `agent.state` arrives within a second during a 3 MB flood; other events never wait in the pacer.)
- [ ] **Given** a phone in the background with mirrors open, **when** output keeps coming, **then** the Mac's memory for that phone stays bounded and the Mac app stays responsive. (Held output is bounded by 1 MB per subscription and output fills at most half the write queue (`OutputPacerTests`), and the app disconnects in the background. **Pending**: the Mac app watched during it.)
- [ ] **Given** `yes` running in a pane for a minute, **when** I watch the phone, **then** the app stays responsive and shows the current screen. (**Pending**: on a phone.)

---

### MC-30: Try the app without a Mac (demo)

**Definition.** As someone without Trellis on a Mac yet (or an App Store reviewer), I want to try the app with sample data, so that I can see what it does before pairing.

**Acceptance criteria**

- [x] **Given** the demo, **when** its spaces load, **then** the phone's own model reads them as a Mac's: two spaces, an agent that needs you in **Needs you**, a working agent, a split tab, and every permission. (`DemoMacTests`)
- [x] **Given** a demo shell, **when** I type and press Return, **then** the text is echoed and answered, and the output joins the repaint exactly through the phone's splicer. (`testTypingInAShellIsEchoedAndJoinsTheRepaintExactly`)
- [x] **Given** the agent that needs you, **when** I approve, **then** it works and then finishes; **when** I reject, **then** it asks again, and an answer to the older prompt is refused with nothing written. A reply from the composer answers it too. (`DemoMacTests`)
- [x] **Given** the demo's working agent, **when** its time passes, **then** it finishes once. (`testTheBackgroundAgentFinishesOnce`)
- [x] **Given** no Mac paired, **when** the **Macs** screen opens, **then** it offers **Try the Demo**, which opens the demo's spaces; the demo row says it is a demo on this device, and **End Demo** removes it without touching the Keychain. (Seen on the iPhone 18 Pro simulator, iOS 27.0, opened with `--demo` and `--demo-terminal`, 2026-11-30.)
- [ ] **Given** the demo on a device **(manual)**, **when** I approve, reject and reply, **then** the screens update as on a Mac. (**Pending**: tapped through on a device.)

---

## Epic 4: Notifications (phase 2)

### MC-29: A push service that can't read notifications

**Definition.** As a Trellis user, I want notifications without trusting a server with what they say, so that an agent can reach me while the app is closed and my sessions stay private.

Apple's push service only accepts pushes signed with the app developer's key, which can't ship in the Mac app, so one small service holds it. A Cloudflare Worker, with its configuration in the repository so it can be self-hosted. It forwards notifications only and never carries terminal traffic.

**Acceptance criteria**

- [ ] **Given** a phone registers its push token naming a paired Mac's public key, **when** the push service answers, **then** it returns an opaque handle that doesn't reveal the token.
- [ ] **Given** a push request for a handle, signed by the Mac key it was registered for, **when** the service receives it, **then** it forwards the encrypted payload to APNs with the alert "Trellis" only.
- [ ] **Given** a push request signed by another key, or a replayed signed request, **when** the service checks it, **then** it is refused.
- [ ] **Given** an unknown or retired handle, **when** a push is requested, **then** it is refused without saying whether a device exists.
- [ ] **Given** the service, **when** I review its code and logs, **then** it never parses the payload, logs no payload or push token, and uses IP addresses only for rate limiting.
- [ ] **Given** limits per handle, per Mac key and per address, **when** one is exceeded, **then** that request is refused, and other Macs and phones are unaffected.
- [ ] **Given** a fresh account, **when** I follow the self-hosting instructions, **then** a push service deploys and works with Trellis.
- [ ] **Given** the service's configuration, **when** I list its secrets, **then** the Apple push key is the only one.

### MC-20: Register a device for pushes

**Definition.** As a Trellis user, I want my phone registered for pushes without the push service knowing whose it is, so that notifications work while my privacy holds.

**Acceptance criteria**

- [ ] **Given** a paired phone with notifications allowed, **when** it registers its push token with the push service, naming the paired Mac's key, **then** it gets an opaque handle that only that Mac can push to.
- [ ] **Given** a handle, **when** the phone sends it, **then** it goes to the Mac inside the encrypted session only.
- [ ] **Given** iOS rotates the push token, **when** the app next runs, **then** it re-registers and pushes keep working.
- [ ] **Given** notification access is denied on the phone, **when** the app runs, **then** it says so and registers nothing.
- [ ] **Given** the Notifications permission is off on the Mac, **when** the phone registers, **then** the Mac stores no handle and sends no pushes.
- [ ] **Given** an invalid or retired handle, **when** a push is requested, **then** the push service refuses it, and doesn't say whether a device exists.

### MC-21: Push when an agent needs you

**Definition.** As a Trellis user, I want a push when an agent needs me, finishes or fails, so that I can leave my desk and still know when to act.

**Acceptance criteria**

- [ ] **Given** an agent in scope changes to needs you, done or error, **when** the Mac is awake and online, **then** one push is sent within five seconds.
- [ ] **Given** an agent changes to working, **when** the event fires, **then** no push is sent.
- [ ] **Given** an agent outside the device's space scope, **when** it changes state, **then** no push is sent to that device.
- [ ] **Given** the pane is open on the phone in the foreground, **when** its state changes, **then** no push is sent for it.
- [ ] **Given** many state changes in a short time, **when** a pane has had a push in the last 30 seconds or the device 20 in the last hour, **then** further pushes are held back, and both limits are covered by tests.
- [ ] **Given** a push request, **when** I inspect what reaches the push service, **then** the payload is ciphertext only, and the service learns only the Mac's key, the time and the handle.
- [ ] **Given** the push service is unavailable, **when** a push fails, **then** the failure doesn't affect the Mac app or the agent, and no output is logged.
- [ ] **Given** a revoked device or Notifications turned off, **when** an agent changes state, **then** no push is sent.

### MC-22: Show the decrypted notification

**Definition.** As a Trellis user, I want the notification to say which agent needs me, so that I can tell at a glance whether to act.

**Acceptance criteria**

- [ ] **Given** a push arrives, **when** the extension decrypts it, **then** the alert shows the agent, state and tab title, for example "Claude Code needs you · api-server".
- [ ] **Given** a payload that fails to decrypt or a key that is gone, **when** the extension runs, **then** the alert shows only "Trellis" and leaks nothing.
- [ ] **Given** a replayed or tampered payload, **when** the extension checks it, **then** it shows no sender-supplied detail.
- [ ] **Given** a phone that was restarted but not unlocked, **when** a push arrives, **then** the alert stays generic and appears without error.
- [ ] **Given** what the push service and APNs handle, **when** I inspect the request, **then** the visible alert text is only "Trellis" **(manual for APNs production)**.

### MC-23: Act from a notification

**Definition.** As a Trellis user, I want to approve, reject or reply from the notification, so that an agent doesn't sit waiting until I open the app.

Sending the wrong answer to an agent is the most dangerous failure in this feature, so the stale-state cases below matter as much as the normal path. Actions use `agent.respond`, which already refuses unless the agent needs input. This story adds `expectedStateSince` to it, so an answer can't reach a newer prompt.

**Acceptance criteria**

- [ ] **Given** a needs-you notification and a device with **Answer agents** or **Type into sessions**, **when** it opens, **then** it offers **Approve**, **Reject** and **Reply**.
- [ ] **Given** a device with neither, or a done or error notification, **when** it opens, **then** it offers no action that sends input.
- [ ] **Given** **Approve**, **Reject** or **Reply**, **when** chosen, **then** the phone reconnects to the Mac in the background, locally or over Tailscale, and calls `agent.respond` for that session only, with `expectedState: needsInput` and `expectedStateSince` from the notification.
- [x] **Given** `agent.respond` with `expectedStateSince`, **when** the run's state changed after that time, even back to needs input for a newer prompt, **then** it is refused with `INVALID_STATE` and no byte is written, and a test covers the race. (Done early, with MC-5: `testExpectedStateSinceAnswersOnlyThatStateChange`.)
- [ ] **Given** the session ended or the pane was closed, **when** I choose an action, **then** nothing is sent, and the phone says so.
- [ ] **Given** the Mac is unreachable within the time iOS allows, **when** I choose an action, **then** nothing is queued for later, and the phone says it wasn't sent.
- [ ] **Given** **Require Face ID to send** is on, **when** I choose an action, **then** Face ID is asked first, and a failure sends nothing.
- [ ] **Given** tapping the notification itself, **when** the app opens, **then** it shows that pane's terminal.
- [x] **Given** `docs/api/methods.md`, **when** this ships, **then** it documents `expectedStateSince`. (Also in the CLI as `--expected-state-since`.)
- [ ] **Given** a real device, locked, on mobile data with Tailscale on **(manual)**, **when** I approve a real Claude Code permission prompt, **then** the agent continues on the Mac.

---

## Epic 5: After the first release

### MC-24: Keep the Mac awake while agents run

**Definition.** As a Trellis user, I want my Mac to stay awake while an agent works, if I ask, so that I can leave it running and still reach it.

**Acceptance criteria**

It is **Keep this Mac awake while agents run** in Settings → Remote Access, saved with the link settings (`keepAwakeWhileAgentsWork`). It prevents idle sleep only: closing the lid still sleeps the Mac.

- [x] **Given** the setting, which is off by default, **when** it is off, **then** Trellis holds no system activity for this purpose. (`KeepAwakeTests`, with the activity injected.)
- [x] **Given** the setting is on and an agent pane is working, **when** I check the system's assertions, **then** Trellis holds an activity. (One activity however many agents work; `testTheRealActivityShowsInTheSystemsAssertions` finds it in `pmset -g assertions`, and gone after.)
- [x] **Given** no agent pane is working, **when** the last one stops, **then** the activity is released. (Also when its pane closes.)
- [x] **Given** the setting is turned off or Trellis quits while an agent works, **when** that happens, **then** the activity is released. (Turning it off is tested; on quit, `applicationWillTerminate` releases it, and the system drops it with the process anyway.)
- [ ] **Given** the toggle in Settings → Remote Access, **when** I look at it **(manual)**, **then** it reads as above, with its help text. (**Pending**: seen in the running Settings pane.)

### MC-25: Live Activity for a working agent

**Definition.** As a Trellis user, I want a working agent on the Lock Screen and in the Dynamic Island, so that I can follow it without opening the app.

**Acceptance criteria**

- [ ] **Given** an agent starts working and Live Activities are allowed, **when** the app starts one, **then** it shows the agent, state and tab title.
- [ ] **Given** the state changes, **when** the update arrives, **then** the activity shows the new state in words.
- [ ] **Given** the agent ends, the device is revoked, or the Mac stays offline, **when** that happens, **then** the activity ends or says it's out of date, and never shows stale state as live.
- [ ] **Given** an update through the push service, **when** I inspect it, **then** it reveals no more to the push service than a push does, or the story's design records the difference in the contract page first.
- [ ] **Given** Live Activities are denied, **when** an agent works, **then** nothing else in the app is affected.

### MC-26: Several Macs on one phone

**Definition.** As a Trellis user with more than one Mac, I want them all in one app, so that I can follow agents across my machines.

**Acceptance criteria**

- [ ] **Given** several paired Macs, **when** I open **Macs**, **then** each shows whether it's reachable, its path and a summary of its agents.
- [ ] **Given** two Macs, **when** I switch between them, **then** their workspaces, grants and keys stay separate.
- [ ] **Given** a push from one Mac, **when** I open it, **then** it opens that Mac's pane, and its action goes only to that Mac.
- [ ] **Given** one Mac is removed or revokes the phone, **when** that happens, **then** the other Macs are unaffected.

### MC-17: A relay for users without Tailscale (optional)

**Definition.** As a Trellis user who can't run Tailscale, I want a relay that joins my devices without being able to read or change anything, so that I can reach my Mac across NAT without trusting a server with my sessions.

Build only if users without Tailscale need it. It extends the push service (MC-29) and carries the same Noise session as every other path.

**Acceptance criteria**

- [ ] **Given** a Mac and a phone connected under one routing ID, **when** they exchange bytes, **then** the bytes arrive unchanged and in order.
- [ ] **Given** a phone connects with no Mac registered, **when** it waits, **then** it gets a clear "not available" answer and no bytes are buffered for later delivery.
- [ ] **Given** a client that can't prove the Mac's key, **when** it tries to register that routing ID, **then** it is refused, and the current Mac stays registered.
- [ ] **Given** the relay, **when** I review its code and logs, **then** it never parses forwarded bytes and logs no payloads, and IP addresses are used only for rate limiting.
- [ ] **Given** limits on streams per routing ID, connections per address, bytes per minute and idle time, **when** one is exceeded, **then** that connection is closed, and other routing IDs are unaffected.
- [ ] **Given** a registration challenge that is replayed, **when** the relay checks it, **then** it is refused.
- [ ] **Given** an instrumented hostile relay in tests that alters, replays or injects bytes, **when** the session runs through it, **then** the channel closes and no method runs.
- [ ] **Given** a fresh account, **when** I follow the self-hosting instructions, **then** a relay deploys and works with Trellis.

### MC-18: Connect the Mac to the relay (optional)

**Definition.** As a Trellis user without Tailscale, I want my Mac to stay reachable through the relay when I allow it, so that my phone can reach it from any network with no port forwarding.

**Acceptance criteria**

- [ ] **Given** **Allow through relay** is on, **when** Trellis runs, **then** it keeps one outbound connection to the relay, signed with its relay key, and new pairing codes carry `relay` and `rid`.
- [ ] **Given** a phone on another network, **when** it connects through the relay, **then** it runs the same handshake and sees the same workspace, and the app shows **Relay**.
- [ ] **Given** the setting is off, which is the default, **when** Trellis runs, **then** it makes no connection to the relay.
- [ ] **Given** the setting is turned off, **when** it changes, **then** the relay connection and all sessions over it close.
- [ ] **Given** a custom relay address, **when** I enter a valid one, **then** Trellis uses it, an address that isn't `wss` is refused, and paired phones learn the new address.
- [ ] **Given** the relay is down or the network changes, **when** the connection drops, **then** Trellis retries with backoff, Settings shows the state, and the local and Tailscale paths are unaffected.
- [ ] **Given** the phone is on the relay, **when** the local path or Tailscale becomes reachable, **then** it moves there as in MC-19, with no event delivered twice or lost.
- [ ] **Given** the Mac sleeps and wakes, **when** it wakes, **then** it reconnects without user action.
- [ ] **Given** a real device on mobile data behind NAT, without Tailscale **(manual)**, **when** I open the Mac, **then** it connects, and the app shows **Relay**.

---

## Decisions and open questions

These were open in an earlier draft. The contract page now records the decisions.

1. **Stale-answer guard (MC-14, MC-23).** Decided: answers use `agent.respond`, which already refuses unless the run's state is `needsInput`. MC-23 adds `expectedStateSince`, so an answer can't reach a newer prompt.
2. **Does Approve really send `1` `↩`?** Still open. `agent.respond` sends `1` + Return. Whether `1` alone already confirms in each agent's current menu is **pending** observation per agent (a known limit on the page). If it does, change `agent.respond` for that agent, not the phone.
3. **The 256 KB replay (MC-6).** Decided: `session.attachMirror` returns a repaint generated from the Mac's terminal, plus up to 256 KB of scrollback, so a screen drawn long ago is still exact. `session.readOutput`'s screen view is plain text and can't be used for this.
4. **Do device grants expire (MC-4)?** Decided: no expiry date. A device not seen for 90 days is revoked automatically.
5. **Is Notifications a capability (MC-4, MC-21)?** Decided: no. It is a device setting stored with the grant and needs only `workspace.read`.
6. **What the push service learns from a push (MC-20, MC-21, MC-29).** Decided: the Mac signs each push request with its key, and a handle accepts only pushes from the Mac it was registered for. The page says honestly that the push service sees the Mac's key, the time and the handle, but not the space, session, agent or text.
7. **Rate limits (MC-17, MC-21, MC-29).** Decided as starting values: one push per pane every 30 seconds and 20 per device an hour; the optional relay allows 4 phone streams per routing ID, 20 connections a minute per address, 8 MB a minute per stream and 10 minutes idle. Tune after real use.
8. **Multiple Macs in the first release (MC-26).** Decided: one Mac in the first release, and the **Macs** screen ships with room for more.
9. **Network exposure.** Decided: **Allow on this network** and **Allow over Tailscale** are separate switches, both off by default, each covering only its own interfaces (MC-7, MC-28). The optional relay adds **Allow through relay**, also off (MC-18).
10. **Agent card.** Decided: there is no separate card. Tapping a tab or pane always opens the terminal, and an agent pane adds the agent bar (MC-14).
11. **How to reach the Mac away from home.** Decided: over Tailscale in the first release, with no server to run. Security comes from the Noise channel and device grants on every path, so Tailscale is only a transport: a tailnet device still needs pairing and **Allow**. The Mac listens directly on its Tailscale addresses on a fixed port, not through `tailscale serve`. A relay of our own is optional and later (MC-17, MC-18), for users who can't run Tailscale.
12. **Notifications.** Decided: phase 2, through a small push service that holds the Apple push key and never carries terminal traffic (MC-29). Tailscale can't wake the app, and the push key can't ship in the Mac app. Until then, agent state shows only while the app is open.
