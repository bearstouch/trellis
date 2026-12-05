# Reopen closed panes and tabs

Closed a pane or tab by mistake? **File → Reopen Closed Pane** (⇧⌘T) brings back the last thing you closed: in the same place and with the same launch settings. With **Keep closed sessions** on, the same running process returns too.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## How it works

Every successful close of a pane, tab or space pushes an entry onto a **reopen list**: its structure (split shape, ratios, titles, colors, pane titles), each pane's launch settings (as Duplicate Tab copies them, FR-T01), and where it was. Reopening pops the newest entry.

What comes back depends on what the closed session was doing and on **Settings → Sessions → Keep closed sessions**:

| Closed session | Keep closed sessions **Off** (default) | Keep closed sessions **On** (10 s, 30 s or 2 min) |
| --- | --- | --- |
| Running | Ended as today (SIGHUP, 2 s, Force). Reopen starts a **new** session with the same launch, as Duplicate does. | Detached and **held** running in the broker for the chosen time. Reopen within that time brings back the **same** session, with its replay. After the time, the broker ends it as today. |
| Stopped, exited or failed | Reopen starts a new session with the same launch. | Same. |
| Agent pane | Reopen shows the agent pane stopped with **Start** and **Resume Last Conversation** (FR-AG06), or **Resume Conversation** when its conversation is recorded ([Resuming agent conversations](agent-resume.md), FR-AR05); nothing starts on its own. | A held agent session returns running; otherwise as Off. |
| SSH host pane | Reopen shows it stopped with **Connect**; nothing connects on its own. | A held `ssh` returns running; otherwise as Off. |

A pane whose launch is a `process` (from a layout or the API) comes back stopped with **Start**, so reopening never re-runs a command by itself. Only plain local shells start on their own, as a new tab does.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-UC01 | Each close that completes (FR-T03, FR-P03), from the UI, the command palette or the API, pushes one entry: a closed pane, a closed tab (all its panes), or a deleted space (all its tabs). Closing a pane that closes its tab or space pushes the tab or space entry, not three. A close that is cancelled, refused or still pending pushes nothing. | Close a split pane, then a tab, then a space: the list holds three entries, newest first. Cancel a close confirmation: nothing is added. |
| FR-UC02 | **File → Reopen Closed Pane / Tab / Space** (⇧⌘T, rebindable, new `ShortcutAction.reopenClosed`, a later default) reopens the newest entry; its title names what it will reopen. It is disabled when the list is empty or a sheet is open. The palette lists it, and a **Reopen Closed…** scope lists every entry (kind, title, space, how long ago) so an older one can be chosen. | Close tab *Build*: the menu reads **Reopen Closed Tab** and ⇧⌘T brings *Build* back. With an empty list the item is disabled. In the palette's scope, choosing the second entry reopens it and leaves the first. |
| FR-UC03 | A reopened **pane** returns into its old tab if that tab exists: as the sibling of the pane (or subtree) it used to sit beside, on the same side, axis and ratio, when that sibling still exists; otherwise by splitting the tab's active pane along the recorded axis. If that tab is gone, it opens as a new tab in its old space; if the space is gone, in the active space; with no space, in a new space. A split that would break the size rules (FR-P02) or the 16-level or 100-pane limits falls back to a new tab; the 100-pane limit refuses the reopen with a message and keeps the entry. | Split A into A│B at 0.3, close B: ⇧⌘T gives A│B at 0.3 with B on the right. Close B, then close A's tab: reopening B opens a new tab in the same space. |
| FR-UC04 | A reopened **tab** returns at its old index in its old space (clamped to the end), with its title, color, split shape and ratios, pane titles and the active pane. A reopened **space** returns at its old index with its name, tabs and active tab. A space linked to a project gets the link back only if the project still exists (FR-W08); a reopened tab is a project tab only if its project key is still defined and no other tab in the space holds it, otherwise it is temporary. | Close tab 2 of 3: it returns as tab 2. Delete space *api* (from project *api*), delete the project, reopen: the space returns with no project link and no temporary tabs. |
| FR-UC05 | Reopened panes, tabs and spaces get **new IDs**. A pane, tab or space ID once reported `deleted` is never reused, so automation clients never see a deleted ID come back. A held session keeps its **session ID** (FR-UC07); every other reopened pane gets a new session ID, as Duplicate does. | `pane.get` on the old pane ID is `NOT_FOUND` after reopening; the reopened pane has a new ID; `tab.created`, `pane.created` events are sent as for any new tab or pane. |
| FR-UC06 | Reopening never sends input and never replays typed input. A new session starts only for a plain local shell; `process`, agent and SSH host launches come back stopped (see the table above). A reopened pane in a remote workspace is a stopped shell on the same host, started with **Start** (FR-RW). | Close a pane started by `layout.apply` as `/usr/bin/top`: reopening shows it stopped with **Start** and `top` is not running. Close a shell with `echo hi` typed but not entered: the reopened shell's line is empty. |
| FR-UC07 | **Settings → Sessions → Keep closed sessions**: Off (default), 10 s, 30 s, 2 min, saved per state directory as `closedSessionHoldSeconds`. While it is on, a confirmed close of a running local or SSH host pane doesn't signal the process: the app releases the session in the broker and asks the broker to end it at the deadline (`hold(sessionID, until)`, a new broker message in the next protocol version, 7). At the deadline the broker sends SIGHUP, waits 2 s, then SIGKILL, with the same process-identity checks as any signal (FR-R08). Reopening before the deadline cancels it and adopts the same session (`adoptRunningSession`) with its replay (FR-R03). The confirmation dialog says the processes will be ended after the chosen time unless reopened. | With 30 s, run `sleep 600` in a pane, close it, confirm: `ps` still shows `sleep`; ⇧⌘T within 30 s shows the same pane output and `sleep` still running with the same PID. Wait 31 s without reopening: `sleep` is gone. A process that ignores SIGHUP is killed 2 s after the deadline. |
| FR-UC08 | Holding never hides a process from the user. Quitting Trellis (with **Stop sessions when Trellis quits** on or off) ends every held session at once with SIGHUP, because the user already chose to close it. If the app crashes, the broker still ends held sessions at their deadline. A broker that doesn't support `hold` (older protocol, or no broker) gets no hold: the close ends the session as today and the confirmation says so. Panes in remote workspaces are never held in the first version. | Hold a `sleep 600`, quit: `sleep` is gone. Hold it and `kill -9` Trellis: `sleep` is gone at the deadline and the next launch shows no **Stop Them / Leave Running** prompt for it. With an older broker kept running, closing a running pane ends it as before. |
| FR-UC09 | The list holds at most 20 entries and only entries younger than 1 hour; older ones drop off the end. An entry with a held session also drops when that session ends (deadline, crash of the program, or the broker going away), and becomes a plain entry if its launch can still start. The list lives in memory only. | Close 21 panes: the oldest can't be reopened. A held `sleep 5` that ends on its own while held: the entry reopens as a new shell pane in the same place. |
| FR-UC10 | A reopen is one command through `WorkspaceCommandService` (`reopenClosed(entryID:)`), validated as a whole: if any part fails (size rules, limits, a missing host for an SSH pane), nothing is created and the entry stays. Reopening keeps the workspace valid under every store invariant. | Fill a workspace to 99 panes and reopen a three-pane tab: the error says the 100-pane limit would be exceeded, no pane is added, and the entry is still listed. |
| FR-UC11 | Accessibility and localization: the menu titles, palette rows, confirmation text and setting are in `L()` and in every localization table (FR-LN). The palette scope's rows say what kind of item each is in words. VoiceOver announces "Reopened tab Build" after a reopen. | `scripts/localization-keys.py --check` prints nothing; VoiceOver reads each scope row's kind, title and space. |

## API and CLI

No new method in this version. Automation closes with `pane.close`, `tab.close` and `space.close` push entries like any close (FR-UC01), so a user can undo an agent's close from the app. Reopening is a user action only; it can't be triggered through the API or MCP. A `pane.reopen` method can be added later if a client needs it; it would need **workspace.write**, plus **session.start** to start a shell, and could only reopen entries whose resources were in the caller's scope.

## Persistence and privacy

- The reopen list is never written to disk, never exported, and not shown through the API. It holds structure and launch settings only: no output, no typed input. Environment overrides in a launch stay in memory, as they already do for running panes.
- A held session's replay stays in the broker's bounded replay buffer (4 MiB), as for a kept session; nothing new is stored.
- `closedSessionHoldSeconds` is saved with the other per-state-directory session settings; an unknown value reads as Off.

## Contract changes

- **Closing a running pane** ([Development rules](../development/rules.md#architecture), [Sessions](../architecture/sessions.md#closing-sessionclosurecoordinator), CLAUDE.md): with **Keep closed sessions** on, a confirmed close detaches the session and the broker ends it at the deadline instead of at once. The graceful-then-force sequence, the 2 s wait and the identity check are unchanged; only their start is delayed. With the setting Off (the default) nothing changes. The rule text should say: "Termination starts at once, or after the user's chosen hold time (FR-UC07)."
- **Broker protocol**: new `hold` and `cancelHold` messages, protocol version 7. An older broker is detected from the `hello` version range and gets no hold (FR-UC08).
- **FR-R03**: a held session is not an unclaimed kept session; the launch prompt never lists it.
- [Keyboard and accessibility](keyboard-accessibility.md#default-shortcuts): add **Reopen Closed** ⇧⌘T.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `ReopenClosedTests` (new, TrellisCoreTests) | `testClosingPaneTabSpacePushesOneEntryEach`, `testCancelledRefusedOrPendingClosePushesNothing`, `testPaneReturnsBesideOldSiblingWithSideAxisAndRatio`, `testPaneFallsBackToSplittingActivePaneWhenSiblingGone`, `testPaneFallsBackToNewTabWhenTabGoneOrNoRoom`, `testTabReturnsAtClampedIndexWithTitleColorAndLayout`, `testSpaceReturnsWithoutProjectLinkWhenProjectDeleted`, `testProjectTabBecomesTemporaryWhenKeyTaken`, `testReopenedResourcesGetNewIDs`, `testDeletedIDIsNeverReused`, `testListKeepsTwentyEntriesAndDropsAfterOneHour` (injected clock), `testFailedReopenCreatesNothingAndKeepsEntry`, `testReopenAtPaneLimitIsLimitExceeded` | FR-UC01, FR-UC03–FR-UC05, FR-UC09, FR-UC10 |
| `SessionClosureTests` | `testHeldCloseSendsNoSignalUntilDeadline`, `testHoldDeadlineUsesGracefulThenForceWithIdentityCheck` (injected `now`/`sleep`), `testReopenBeforeDeadlineCancelsHold` | FR-UC07 |
| `BrokerProtocolTests` (TrellisBrokerTests) | `testHoldAndCancelHoldRoundTrip`, `testOlderBrokerVersionGetsNoHold` | FR-UC07, FR-UC08 |
| `BrokerEndToEndTests` | `testHeldSessionEndsAtDeadlineWithoutApp`, `testReopenAdoptsSameSessionWithReplay` | FR-UC07, FR-UC08 |
| `SessionKeepAliveTests` (TrellisUITests) | `testQuitEndsHeldSessions`, `testHeldSessionIsNotOfferedAsUnclaimedAtLaunch` | FR-UC08, FR-R03 |
| `TabManagementTests` | `testReopenClosedTabMenuTitleNamesKind`, `testReopenDisabledWhenListEmpty` | FR-UC02 |
| `SessionLaunchReviewTests` | `testReopenedProcessAgentAndSSHPanesComeBackStopped`, `testReopenNeverSendsInput` | FR-UC06 |
| `CommandPaletteTests` (TrellisUITests) | `testReopenScopeListsEntriesNewestFirst`, `testChoosingOlderEntryKeepsNewer` | FR-UC02 |
| `KeyboardShortcutTests` | `testReopenClosedDefaultYieldsToSavedShiftCommandT` | FR-UC02 |
| `AutomationV2ResourceTests` | `testAPICloseIsReopenableFromApp`, `testReopenEmitsCreatedEventsWithNewIDs` | FR-UC01, FR-UC05 |
| `KeyboardAccessibilityTests` / `LocalizationTests` | `testReopenAnnouncesKindAndTitle`, `testReopenScopeRowsNameKindInWords`, existing key check | FR-UC11 |

All timing (the one-hour age, hold deadlines) uses injected clocks; no test sleeps for real hold times.

## Manual checks

- Hold a running `vim` and a Claude Code session, reopen within 30 s: both redraw and keep working: **pending**.
- Crash Trellis with a held session and relaunch after the deadline: no prompt, process gone: **pending**.
- VoiceOver walk of the **Reopen Closed…** scope: **pending**.

## Not included

- Reopening across a quit or relaunch (the list isn't saved).
- Holding sessions of remote workspaces.
- Undoing other changes (renames, resizes, moves); ⌘Z stays text undo.
- An API to reopen.
