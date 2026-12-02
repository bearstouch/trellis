# macOS support

## Supported platform

- **MAC-01 (P0):** macOS only. The minimum is macOS 14, and every later public major version is supported through the current stable release. Each release publishes the matrix that was actually tested. Beta OS releases are best-effort.
- **MAC-02 (P0):** a native Swift app, built as Universal 2. The arm64 and x86_64 slices are built natively and combined with `lipo`. Running under Rosetta doesn't count as native Apple silicon or Intel qualification.
- **MAC-03 (P0):** SwiftUI for the application chrome and AppKit for terminal interaction. No Electron, browser runtime or web-hosted terminal UI.

## Native behavior

- **MAC-04:**
    - Trellis integrates with the menu bar, Settings, the Dock, standard hide, minimize and full-screen, standard dialogs, the system appearance, the clipboard, font selection and the keyboard responder chain.
    - Closing the native window hides it; sessions keep running and the Dock icon reopens it. With **Stop sessions when Trellis quits** on (FR-R03), closing it while sessions are live asks once whether to end them instead. Accepting ends the sessions and hides the window but keeps spaces, tabs and splits as stopped panes, so the saved workspace is never emptied by closing the window; reopening the main window shows the same layout. Sessions in [remote workspaces](../features/remote-workspaces.md) are detached instead of ended, and keep running on their host (FR-RW06).
    - Quitting has its own running-session confirmation. With the default settings (FR-R03, FR-R07) it quits without asking when every running session is in the broker, and offers **Keep Running** (the default button), **Stop Sessions** and **Cancel** when some aren't; Keep Running sends no signal, and sessions outside the broker still close. With **Stop sessions when Trellis quits** on, it asks the usual confirmation. Remote workspace sessions are always detached on quit, without a signal, whatever this setting says (FR-RW06). At launch, kept sessions no restored pane claims get **Stop Them** / **Leave Running**.
- **MAC-16 (compact title bar):** the window has no separate title bar. The close, minimize and zoom buttons are the system's own, centered in the 40-point tab-bar row, over the left sidebar. The collapsed rail is too narrow for three, so it shows close and minimize only and the tabs still start at the sidebar's edge; zoom stays in the **Window** menu, on ⌃⌘F for full screen, and on a double-click of the tab row, and expanding the sidebar shows it again. (Should the buttons ever overhang the rail, the tabs start after them and the rail's top corner takes the tab bar's fill and bottom line, so the buttons sit on one surface.) Dragging the empty part of the tab row, or the sidebar's top strip, moves the window, while a drag that begins anywhere on a tab, its upper half included, drags the tab; double-clicking it does what **System Settings → Desktop & Dock → Double-click a window's title bar to** says (zoom by default, minimize, or nothing). The window keeps its title "Trellis" for the Window menu, Mission Control and VoiceOver. In full screen the buttons are hidden and the tabs start at the left edge. Acceptance: the window's top edge is the tab row; clicking a tab, **New Tab** and the sidebar's **New Space** all work right under the buttons; dragging and double-clicking the empty tab row moves and zooms the window; dragging a tab by its upper half reorders it and does not move the window; the buttons, their hover glyphs and the zoom button's tiling menu work; collapsing the sidebar hides zoom and lines the first tab up with the rail's edge, and expanding it brings zoom back; entering and leaving full screen moves the tabs left and back; with **Background opacity** below 100 % (FR-TH10) the top strip shows the desktop like the rest of the chrome, with no seam under it.
- **MAC-05:** Trellis's tabs aren't macOS automatic space tabbing, which is disabled. Every workspace tab belongs to Trellis's model and can be controlled through the API.
- **MAC-06:**
    - Trellis supports Retina scaling, monitor changes and full-screen layouts. Restored window geometry is constrained to the displays available, and terminal cell sizing is consistent.
    - When the window gets too small, the tree and its ratios are kept in a scrollable, minimum-sized canvas. Trellis never silently deletes panes or shrinks them below their minimum.
- **MAC-07:** Six terminal typefaces (JetBrains Mono, Roboto Mono, Cascadia Mono NF, IBM Plex Mono, Iosevka Fixed, Atkinson Hyperlegible Mono, each in Regular, Bold, Italic and Bold Italic) are bundled with the app and registered for the Trellis process only. JetBrains Mono is the default terminal font, with a monospace fallback and a notice, while the chrome uses system fonts. IME composition, dead keys, layout differences and the configurable Option-as-Meta setting are all respected. Cmd-C and Cmd-V stay native copy and paste, and Ctrl-C stays the terminal interrupt.

## App instances

Trellis runs one app instance per signed-in user. Opening it again brings the existing window forward, including when it's launched directly or with a different state directory. Quitting or a crash releases the instance lock automatically.

The installed app (`com.bearstouch.trellis`) and development builds are separate identities. Development builds are `swift run`, an unbundled release binary, and the `Trellis Dev` bundle from `scripts/run-feasibility.sh`, all `com.bearstouch.trellis.dev`. Each identity has its own instance lock, activation notification, [state directory](../architecture/persistence.md#what-is-saved-and-where) and control socket, so an installed Trellis and a development instance can run at the same time. A launch with `--state-directory` is its own instance as well: it runs beside one using another workspace, and only a second launch for the same folder activates the running one instead. The `trellis` CLI targets the installed app unless you pass `--state-directory`.

## Files, credentials and permissions

- Durable configuration goes in Application Support, and disposable data in Caches or the runtime directory. The control socket, and the session broker's socket (FR-R03), live in owner-only directories in the per-user `$TMPDIR`.
- Preferences use native settings storage. Automation credentials (service `Trellis Automation`) and optional saved-host passwords (service `Trellis SSH Host`, [FR-H06](../features/ssh-hosts.md#saved-passwords)) use the login Keychain, accessible when unlocked, this device only. Private-key contents are never stored. Ad-hoc builds may ask for Keychain access again after a rebuild, because the item's access list names the previous signature.
- **MAC-08:** shells and SSH run as the current user, with no root helper. The optional `trellis-broker` (FR-R03) is a user process started by the app, not a launchd agent or login item; it doesn't survive logout. Trellis never asks at launch for blanket Accessibility, Screen Recording or Full Disk Access permission. If macOS denies a directory operation, Trellis explains it in context instead of requesting unrelated privileges.
- **MAC-09:** Trellis is distributed directly, not through the Mac App Store, and without App Sandbox, so that it can run ordinary developer shells. The app and the bundled helpers (`trellis`, `trellis-askpass`, `trellis-broker`) are signed with the hardened runtime and no entitlements, notarized and stapled. Gatekeeper is verified on a clean machine. A sandboxed build would need its own feasibility decision.

## Installation, upgrades and removal

- **MAC-10:** the app ships as a signed DMG with the `trellis` executable in `Contents/Helpers`. Installing a user-local CLI link is always an explicit choice: the user runs `trellis cli install-link` or accepts it in the app (MAC-15). A DMG can't run anything during install. Trellis never silently edits shell startup files or writes to system directories.
- **MAC-11:** upgrades are signed, either from a downloaded DMG or in place through **Check for Updates…** (MAC-14). Persisted state is versioned and migrated safely, a last-known-good backup is kept, and newer formats are rejected without being overwritten. Downgrading has known limits.
- **MAC-12:** uninstalling removes the app and the optional CLI link. First quit Trellis with **Stop Sessions**, so no kept session or `trellis-broker` keeps running (`trellis cli uninstall-plan` says so in its `first` field). `trellis cli uninstall-plan` lists the app-owned files, which include saved scrollback and `broker.json`, and both Keychain services. It never touches SSH keys, SSH configuration, known-hosts files or shell history. Deleting a host deletes its metadata and its saved password, if any.
- **MAC-15 (P1): installing the CLI from the app.** **Trellis → Install Command Line Tool…** and a one-time offer both install the `trellis` link in `~/.local/bin`, with the same rules as `install-link`. Acceptance checks:
    - The first launch of an installed build in `/Applications` or `~/Applications` asks once, in a sheet, with **Install** and **Not Now**. Either answer is remembered, so it's never asked again; the menu item stays available. **Not Now** creates nothing.
    - When the [welcome tour](../features/welcome-tour.md) opens at launch, it takes the sheet's place. Reaching its last step, where the same offer has a row, counts as an answer, even with **Install** left unpressed or if Trellis quits there. Skipping before that step shows the sheet when the tour closes. Replaying the tour never asks.
    - No offer appears, and no answer is recorded, when the app runs from the DMG, a translocated copy or another folder, when something that isn't a Trellis link is at the link path, or while another sheet or workspace recovery is showing. A link to this app in `~/.local/bin` or `~/bin` counts as an answer, so removing it later doesn't bring the offer back.
    - Development builds, `--fixture` and `--state-directory` launches never show the offer. Development builds have no menu item.
    - The menu item, from the DMG or a translocated copy, creates nothing and says to move Trellis to Applications. Elsewhere it installs, or repairs a link to another Trellis copy. An unrelated file at the link path is left alone and named in the error.
    - After installing, Trellis reads `PATH` once from the shell it opens new panes with, started as a login shell (4 s limit), keeping only that value, and says whether `trellis` is ready, whether `~/.local/bin` needs adding (with a command to copy, which Trellis never runs), whether a different `trellis` comes first, or that it couldn't tell.
- **MAC-14 (P1): software updates.** Distributed builds check for and install updates with [Sparkle 2](https://sparkle-project.org). It's the only network request Trellis makes on its own, and it stays under the user's control:
    - **Trellis → Check for Updates…** and **Settings → Updates → Check Now** check once, on that gesture.
    - Automatic daily checks are **off** by default. **Settings → Updates → Automatically check for updates** turns them on. Trellis never asks at launch.
    - A check is one HTTPS `GET` of the appcast (`SUFeedURL`, `https://raw.githubusercontent.com/bearstouch/trellis/appcast/appcast.xml`). System profiling is off (`SUEnableSystemProfiling` = false), and no identifier, workspace data or usage data is sent.
    - An update installs only when its EdDSA signature matches the bundled `SUPublicEDKey` and its Developer ID signature verifies. The appcast lists only notarized Universal 2 DMGs, so a single-architecture install updates to Universal 2.
    - **Install and Relaunch** quits through the normal path. Running sessions ask for confirmation, and **Keep Running** leaves broker sessions alive (FR-R03). Cancelling the quit postpones the install.
    - The stable channel is the default. Pre-releases are published on the `beta` channel, and **Include beta versions** opts in. It is on by default when the running build is itself a pre-release.
    - Builds without a feed (`swift run`, `scripts/run-feasibility.sh`, ad-hoc `package-release.sh` builds without a key) and `--fixture` launches have no updater. They show no menu item or Updates section, and never contact the network.

    Acceptance: a manual check of an older build offers the newer version, installs it and relaunches into it. A tampered DMG is rejected. With automatic checks off, launching and using the app makes no network request. A pre-release appears only with **Include beta versions** on.

The step-by-step procedures are in the [release guide](../release/README.md).

## Release verification matrix

| Area | Required evidence |
| --- | --- |
| OS and architecture | Cold launch and the daily-use scenario on the minimum and current macOS, on both CPU architectures |
| Terminal | PTY, job control, resize, alternate screen, Unicode, mouse modes, long output and process cleanup |
| Input | US and Portuguese layouts, an IME, dead keys, Option/Meta, shortcuts, copy and paste, multiline preview |
| Accessibility | VoiceOver navigation and terminal reading, keyboard-only operation, contrast and focus indicators |
| Lifecycle | Close and quit confirmation, crash recovery, stopped restoration, backup migration, launching the app from the CLI |
| Displays | Retina and non-Retina where available, monitor disconnect, full screen, small windows |
| Security | Gatekeeper, signing and notarization, protected paths, token revocation, same-user socket ownership, malformed clients |
| Hosts | Known, unknown and changed host keys; agent authentication; passphrase and password prompts; saved passwords with and without Touch ID; alias configuration; dropped networks |

[Status](../overview/status.md) shows which rows are still pending.

## Deferred: multiple native windows

**MAC-13 (P1):** multiple native windows could each show independent managed workspaces. A running pane must have exactly one authoritative native host view, and detaching or moving it must keep its PTY, process and IDs. Before building this, decide whether a managed space maps one-to-one to a native window. Trellis won't be an OS-level window tiling manager.
