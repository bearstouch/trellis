# CLAUDE.md

Guidance for Claude Code working in this repository.

## Project

**Trellis** (formerly uTerm) is a native Swift terminal for macOS: "Native calm" chrome (dark by default, with Light and System modes),
themed terminal panes, bundled JetBrains Mono terminal font, spaces (loaded projects plus temporary tabs) in a left sidebar, per-space renameable tabs,
and nested splits, plus saved SSH hosts and a local CLI/automation API. The MVP is implemented;
remaining qualification work is tracked in `docs/overview/status.md`.

- Behavior contract: `docs/` (MkDocs site, nav in `mkdocs.yml`): overview, architecture,
  features, automation API/CLI, integrations, macOS support, development rules. The docs win over
  assumptions; if a page is ambiguous, resolve it in the page — never invent conflicting behavior.
  Requirement IDs (`FR-`, `API-`, `INT-`, `MAC-`) are stable. Backlog: `docs/project/roadmap.md`.
- Contract fixtures read by tests:
  `docs/api/example-layout.json`, `docs/themes/*.json` (must match bundled theme copies),
  `.trellis/launch.json` (this repo's own tasks file; must re-encode to identical bytes) and the examples in
  `docs/features/tasks.md`.

## Toolchain and commands

Requires Xcode 26 / Swift 6.2 (Swift 6 language mode, strict concurrency), macOS 14+.

```sh
swift build                                    # build (must be warning-free)
swift test                                     # full XCTest suite (~190 tests, ~20s)
swift test --filter TrellisUITests.TabManagementTests   # one test class
swift format -i -r Sources Tests               # format (config: .swift-format)
swift format lint --strict -r Sources Tests    # lint: must print nothing
swift run Trellis                              # run the app
swift run Trellis --fixture                    # isolated fixed-shell demo workspace
swift run Trellis --state-directory /abs/path  # separate dev workspace + theme library
scripts/run-feasibility.sh [--build-only]      # assemble, ad-hoc sign, verify (and open) .app
python3 scripts/test-feasibility-launcher.py "$(swift build --configuration debug --show-bin-path)"
python3 scripts/qualify.py [--quick]        # release qualification (~5 min, opens isolated app windows; report in .build/)
python3 scripts/bench-renderer.py [--quick] # Metal vs CoreGraphics benchmarks (FR-TX05; keep its windows visible)
scripts/build-public-docs.sh                # public docs subset (mkdocs.public.yml) → site-public/, for bearstouch.com/trellis/docs
scripts/package-release.sh                  # Universal 2 DMG; ad-hoc unless TRELLIS_SIGN_IDENTITY / TRELLIS_NOTARY_PROFILE
scripts/test-linux.sh                       # trellis-broker build + tests on Linux (Docker); the manifest is broker-only there
scripts/build-ios.sh                        # Trellis Mobile (Mobile/) for the iOS Simulator, unsigned; needs xcodegen
scripts/build-remote-helpers.sh [OUT]       # static Linux remote helpers, gzipped, with remote-helpers.json (Docker)
scripts/test-remote-docker.sh               # remote-link tests against a disposable sshd container (Docker)
scripts/verify-remote-projects.sh [--keep]  # guided manual check of remote workspaces + project library (Docker; report in .build/manual-verify)
```

There is no SwiftLint/SwiftFormat binary; use the toolchain's `swift format` with the repo
`.swift-format` (4-space indent, 220 columns, semicolons and multi-variable `let` allowed).
Always run format + lint + build + test before committing.

## Package layout (`Package.swift`)

| Target | Role |
| --- | --- |
| `TrellisCore` | Engine-independent domain: `WorkspaceStore` (actor, authoritative model), `WorkspaceCommandService` (single mutation path), persistence (`WorkspacePersistence` actor), session lifecycle/closure policy, paste review, themes (`ThemeDocument`, `ThemeJSON`, `ThemeLibrary` actor), appearance settings. Bundled `Resources/Themes`. |
| `TrellisPOSIX` | Small C target (`spawn.c`) for PTY/process-group spawning. |
| `TrellisBroker` / `TrellisBrokerMain` | `trellis-broker` helper (FR-R03, FR-R07), on by default: owns the PTYs of sessions kept after quit, their replay ring and the owner-only AF_UNIX protocol. Depends only on `TrellisPOSIX`. |
| `TrellisTerminal` | SwiftTerm-specific code only: `NativeTerminal`, `AccessibleTerminalView`, `PTYProcess`, scrollback, search, selection bookmarks, terminal appearance. |
| `TrellisUI` | SwiftUI/AppKit views and `AppWorkspaceModel` (`@MainActor` `ObservableObject` bridging store ↔ views ↔ terminals). |
| `TrellisControl` | Local automation (protocol 2 only): AF_UNIX JSON-RPC server, framing, endpoint/discovery safety, the method catalog (`V2/MethodCatalogV2*`) that drives validation, authorization, MCP tools and CLI help, `DispatcherV2`, projections and the typed event hub (`EventHubV2`). |
| `TrellisMCP` | Optional MCP server (Streamable HTTP, off by default): TCP listener, HTTP parser, MCP sessions, tool table over `AuthorizingControlHandler`. Settings → Remote Access. |
| `TrellisApp` | `AppMain.swift`: app entry, menus/commands, launch arguments. |
| `TrellisLink` | Mobile connect link protocol (FR-MC): pairing code (`lan`, `ts`), framing, pairing messages and the welcome, the Noise channel (`Noise`, `LinkChannel`: XXpsk3 to pair, IK to reconnect, rekeying, refusal frames), Keychain-held link keys (`LinkIdentity`), and the phone's side: transports (`LinkTransport`, Network.framework), path racing (`LinkConnector`), `PhonePairing`, `LinkRPCConnection`, `LinkSession` (reconnect, `afterSequence`, move to the local path) and `SavedMacStore`. Foundation, CryptoKit, Security and Network only; builds for macOS and iOS and is shared with Trellis Mobile (`Mobile/`, an xcodegen project). |
| `TrellisLinkServer` | The Mac's end of mobile connect: `LinkPlan` (which addresses each switch covers), per-address listeners, `LinkServer` (limits, pairing offers, device sessions over `ControlSession`), Bonjour (`BonjourLinkAdvertiser`) and `LinkCoordinator` (follows interfaces and Tailscale). Settings → Remote Access is `DevicesModel`/`DevicesSettingsView` in TrellisUI. |
| `TrellisRelease` | Release manifest checks, user-local CLI link planner, uninstall allow-list, release checklist. |
| `TrellisCLI` / `TrellisCLIMain` | `trellis-cli` (installed as `trellis`): injected-effect CLI over the control socket; no token argv, no retries. |
| Tests | `TrellisCoreTests`, `TrellisTerminalTests`, `TrellisUITests`, `TrellisControlTests`, `TrellisMCPTests`, `TrellisCLITests`, `TrellisLinkTests`, `TrellisLinkServerTests` (XCTest; the latter runs the real link server against the phone's code over loopback TCP). |

`ThirdParty/SwiftTerm` is a vendored SwiftTerm 1.20.0 with small patches. Record any engine
change in `ThirdParty/SwiftTerm/PATCHES.md` and regenerate its `trellis.patch`. Never import SwiftTerm outside `TrellisTerminal` (on iOS, outside
`Mobile/TrellisMobileTerminal`); `LinkPortabilityTests` checks this. The package declares iOS 17 for Trellis Mobile, so engine
changes must still compile for iOS (`scripts/build-ios.sh`).

## Architecture rules

- One authoritative mutation path: UI (and future CLI/automation) go through the command
  service; tree invariants and lifecycle rules are enforced there, not in views.
- Domain: Space (formerly Window) → ordered Tabs → binary `SplitNode` tree (axis x|y, ratio = first child share)
  → Pane → Session. UUIDs stay stable across saves and stopped restore.
- Session states: `stopped → starting → running → exited|failed`; `running → closing → exited`.
  Restart creates a new session UUID in the same pane. Restored workspaces start **stopped**;
  never replay typed input (opt-in exception: FR-AR09 resumes agent panes' own conversations).
- Closing a running pane needs confirmation; graceful group termination, 2 s wait, then explicit
  force. Never signal a reused PID.
- PTY I/O and parsing off the main thread; view updates on `@MainActor`. Bound large output.
- Persistence: versioned Codable JSON, atomic replace, last-known-good backup, owner-only
  permissions (files 0600, dirs 0700), single writer. Never persist terminal output, typed
  input, secrets, or environment secret values — except the opt-in, redacted scrollback file
  (FR-R04/FR-R05). Corrupt/newer state → recovery, never overwrite.
- Terminal output and typed input are never logged.
- Inject time, filesystem, process, clipboard, Keychain and transport dependencies so tests are
  deterministic (see `SessionClosureCoordinator(now:sleep:)` for the pattern).

## Code style

- Match the surrounding code: compact, dense Swift; short `guard … else { …; return }` bodies and
  `;`-joined trivial statements are normal here. Comments are sparse and explain *why*.
- `public` APIs across module boundaries; `Sendable`/`Equatable` value types in Core.
- `@MainActor` for UI and terminal-facing classes; actors for stores/persistence/library.
- Error codes are SCREAMING_SNAKE strings (e.g. `CONFIRMATION_REQUIRED`) shared with the API docs (the error table in `docs/api/index.md`; the one list is `APIErrorCode`).
- Keep accessibility in mind for every view: labels, roles, selected state, text not color-only.

## Tests

- XCTest, one class per area. Use descriptive test names; keep existing names stable.
  Review-driven extras go in `*ReviewTests.swift`.
- Assert observable behavior and failure safety (previous state retained on error).
- Integration tests may spawn real PTYs; keep them isolated (temp dirs, `--state-directory`).

## Change workflow (see `docs/development/workflow.md`)

1. Read the relevant docs pages. For behavior changes or new (P1/P2) features, update the
   contract page first or alongside the code, adding new requirement IDs with acceptance checks.
2. Implement with tests (observable behavior + failure safety).
3. Format, lint, build, test — all clean.
4. Launch an independent review agent (fresh eyes; correctness, acceptance gaps, security, data
   loss, races, leaks, regressions, test gaps). It fixes crucial issues, then formats, lints,
   builds and tests again.
5. Record what was verified and what remains pending (in the PR/commit). Closing a pending check
   or changing a known limit updates `docs/overview/status.md`. Update `README.md` /
   `CHANGELOG.md` if user-visible, and the matching end-user guide page in `docs-public/pages/` (see `docs-public/README.md`).
6. Commit on `master` (repo convention) with Conventional Commits: `feat(<scope>): …` / `fix(<scope>): …`, using a module or
   area as scope.

Honesty rules: acceptance checkboxes stay unchecked unless actually observed. Manual checks that
cannot be performed here (VoiceOver, real IME, keyboard layouts, older macOS/Intel, notarization)
are recorded as **pending**, never as passed. Document blockers instead of faking results.

## Gotchas

- Product renamed uTerm → Trellis; migration copies the old Application Support data and the
  `trellis-` theme-ID prefix is reserved for built-ins. Don't reintroduce `UTerm*` names.
- Managed windows were renamed Spaces (workspace schema 4). A few stored names keep the old spelling on purpose
  (`newWindow`… shortcut raw values, a schema 1 grant's `windowScope` read by the migration, the `trellis-window` project
  binding key). Protocol 2 has no `window.*`/`windowId`/`--window` aliases. "Window" still means the native NSWindow and the macOS Window menu.
- Automation is protocol 2 only (docs/api/, migration in `docs/api/migration.md`): add a method by declaring it in the
  catalog (`MethodCatalogV2+*.swift`) and implementing it in `Sources/TrellisUI/Automation/V2/`; MCP tools and CLI help follow.
  The `*V2` type names are historical (they grew beside protocol 1).
- `--fixture` runs a fixed shell that exits with code 7; the window stays inspectable.
- `scripts/run-feasibility.sh` copies the SwiftPM resource bundles (`SwiftTerm_SwiftTerm`,
  `Trellis_TrellisCore`) into the app; a new target with resources must be added there too.
  It also copies and signs the bundled helpers (`trellis-askpass`, `trellis-broker`); a new helper
  goes there, in both packaging scripts and in `release/manifest.json`.
- `trellis-broker` also runs on remote Linux/macOS hosts (remote workspaces, FR-RW): keep `TrellisPOSIX` and
  `TrellisBroker` portable (`#if canImport(Darwin)`/`Glibc`/`Musl`, FoundationEssentials, no NSString paths) and check
  with `scripts/test-linux.sh`. Protocol changes must stay readable by a running older broker (version ranges in `hello`).
- UI text is localized (FR-LN, `docs/features/localization.md`): wrap anything shown on screen in `L("English text")` /
  `L("Open %d tabs", n)` with one plain literal as the key, and add the key to every table in
  `Sources/TrellisCore/Resources/Localizations/` (`scripts/localization-keys.py --check` lists what is missing). API, CLI, MCP,
  persisted and terminal-written text stays English; `Localization.$sourceTextOnly` forces English for shared code paths.
- Settings/theme preview state is never persisted; cancelling must restore exact prior state.
