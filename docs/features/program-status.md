# Program status

Any program can tell Trellis what it is doing: working, waiting for an approval, finished or failed. A build, a deploy script or a test runner shows its state on its tab the way a coding agent does, without a hook or a plugin, by writing one escape sequence.

**Status: implemented.** All requirements here are P1. The manual checks below are pending.

Trellis implements the **Program Status Protocol** (OSC 7501), revision 0.4 (2026-10-10), an open escape-sequence spec for structured program state. This page defines how Trellis reads it and what it shows; where the two differ, the protocol's limits win and this page's display rules apply.

## The sequence

```text
report:   ESC ] 7501 ; key=value:key=value… ST
query:    ESC ] 7501 ; ? ST
reply:    ESC ] 7501 ; ? ST
```

`ST` is `ESC \` or `BEL`. Pairs are separated by `:`, and each pair is `key=value`.

| Key | Value | Rules |
| --- | --- | --- |
| `state` | `idle`, `working`, `done`, `blocked`, `error`, `clear` | Required. An unknown state discards the whole report. |
| `id` | A path such as `build/test` | Segments of `A–Z a–z 0–9 _ - .`, at most 32 bytes each, at most 8 levels, at most 128 bytes in all. No `id` means the root record. |
| `kind` | `permission`, `question`, `auth` | Only with `blocked`; otherwise the report is discarded. |
| `progress` | `0`–`100` | Only with `working` or `blocked`; absent means indeterminate. |
| `app` | An identifier such as `cargo` | At most 32 bytes of `A–Z a–z 0–9 _ - .`. A record without one inherits its nearest parent's. |
| `title` | Base64 of UTF-8 text | At most 192 bytes once decoded (256 encoded). Padding may be left out. |
| `msg` | Base64 of UTF-8 text | At most 2,048 bytes once decoded (2,732 encoded). Padding may be left out. |

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-PS01 | Parse OSC 7501 reports into per-pane **records**, keyed by `id`. Each valid report replaces its record entirely. A report is discarded whole when: the sequence (after `ESC ]`) is over 4,096 bytes; `state` is missing, unknown or given twice; any key is repeated, longer than 16 bytes, or is a known key with an invalid value; `kind` appears without `blocked`; `progress` appears with another state or outside 0–100; an `id` or `app` breaks its limits; `title` or `msg` isn't valid base64, isn't valid UTF-8, is over its limit or decodes to text with a C0, C1 or DEL character. Unknown keys within the length limit are ignored. | `printf '\e]7501;state=working:id=build:progress=40\a'` creates record `build` at 40%. `printf '\e]7501;state=sleeping\a'`, `printf '\e]7501;state=done:kind=auth\a'`, `printf '\e]7501;state=working:progress=101\a'` and a 5,000-byte report change nothing. `printf '\e]7501;state=done:future=1\a'` is accepted. |
| FR-PS02 | `state=clear` removes the addressed record and all its descendants; with no `id` it removes every record in the pane. A pane keeps at most 256 records; a report that would create the 257th is discarded, and updates to existing records still apply. | After `build`, `build/test` and `lint`, `printf '\e]7501;state=clear:id=build\a'` leaves only `lint`; `printf '\e]7501;state=clear\a'` leaves none. A loop creating 300 records keeps 256. |
| FR-PS03 | Expire records as the protocol says. `working`, `blocked` and `idle` records are removed when the session exits or restarts (no prompt will follow to end an `idle`), and `working` and `blocked` records at the shell's next prompt: an authenticated prompt mark (OSC 133 `A`, FR-SI02) or, in an SSH pane, a passive remote mark (FR-SI09). `done` and `error` records survive both and stay until replaced, cleared or reset. `idle` records are removed at the next prompt. A full reset (RIS, `ESC c`) removes every record; a soft reset (DECSTR, `CSI ! p`) doesn't. Nothing needs a heartbeat. | With shell integration, `printf '\e]7501;state=working\a'` shows Working until the next prompt, then clears. `printf '\e]7501;state=done\a'; printf '\ec'` clears it. `printf '\e[!p'` keeps it. |
| FR-PS04 | Answer the query. `ESC ] 7501 ; ? ST` gets exactly `ESC ] 7501 ; ? ST` back, ended with the same terminator the query used, and nothing else; the default state and kind lists apply, so no `states=` or `kinds=` is sent. A record's contents are never written back to the program. A query in replayed or restored output gets no reply. | `printf '\e]7501;?\a'; read -rs -t1 r; printf %q "$r"` shows `$'\E]7501;?\a'`. A program that sends `CSI c` after the query sees the device-attributes reply after it, as the protocol's detection expects. |
| FR-PS05 | Show a pane's status on its tab and pane header, merged with the existing cues. A pane's **shown status** is its most urgent record: `blocked`, then `error`, then `working`, then `done`, then `idle` (ties go to the most recently updated). On the tab: `blocked` shows a capsule with a symbol and words, **Needs approval** (`permission`), **Question** (`question`), **Sign-in needed** (`auth`) or **Needs you** (no kind), shown while it lasts even when the tab is selected; `error` shows **Error** and `done` shows **Done** until the pane has been seen (shown and focused while Trellis is key), as an agent's Done (FR-AG10); `working` draws the moving top edge an agent uses (FR-AG10), or, with a `progress`, a bar filled to that percentage with the percent in words, as FR-T09. The pane header shows the state word and the record's `title` when it has one. Across panes, a tab shows the most urgent: needs you of any source (agent, program, password, attention), then error, then progress or working, then done; ties between programs go to the most recently updated, then to the pane that comes first in the tab. Progress in any pane (OSC 9;4 or a record) hides a **Done** capsule, as working does, and the top edge moves while any pane's program is working, even when another pane's status is the one in the capsule. | `printf '\e]7501;state=blocked:kind=permission:title=%s\a' "$(printf 'Deploy prod' \| base64)"` in a background tab shows **Needs approval**; the header shows "Needs approval · Deploy prod". After `state=done`, switching to the tab clears **Done**. With Reduce Motion on, working is a static full bar. |
| FR-PS06 | Keep one source of truth per pane. In an agent pane whose hooks have spoken (FR-AG08), hook state wins over program status, as it wins over the terminal's own signals (FR-AG11). An OSC 9;4 report (FR-T09) and a `working` record with `progress` both feed the tab's top edge; when both are present in one pane, the more recently updated one is shown. Program status never sets the generic **Input** capsule (FR-T06), and a bell or password prompt still does. | In Claude Code (hooks on), `printf '\e]7501;state=error\a'` from a tool it runs doesn't change the tab from **Working**. In a shell, `printf '\e]9;4;1;20\a'; printf '\e]7501;state=working:progress=70\a'` shows 70%. |
| FR-PS07 | Post a desktop notification when a pane's shown status becomes `blocked`, `error` or `done` while the pane isn't in view, under FR-T08's rules: the same **Desktop notifications** setting, the same "Space › Tab · program" subtitle, the same per-pane limit of 5 per 10 s and the same text cleaning (control and bidi-override characters become spaces). The title is the record's `title`, else its `app`, else the pane's title; the body is its `msg`, else the state in words. A report that keeps the same state and record doesn't notify again. Nothing is posted while the shell, with integration, is at its own prompt. | `sleep 3; printf '\e]7501;state=done:title=%s:msg=%s\a' "$(printf Tests \| base64)" "$(printf '212 passed' \| base64)"`, then switch apps: a notification "Tests" / "212 passed" appears; clicking it shows the pane. Sending the same report twice notifies once. |
| FR-PS08 | Treat every record as untrusted output. Replayed or restored output (FR-R03, FR-R04) never creates, changes or clears a record, never replies and never notifies, as for OSC 52 (FR-C09) and OSC 9/777/99. A replay that ends inside a control string makes the live bytes that finish it part of the replay: that one sequence is dropped (for OSC 52, 9, 777, 99 and 7501 alike). Records are runtime-only: never persisted, journaled, logged or included in diagnostics. `title` and `msg` are shown only in the pane header, tooltips, VoiceOver and notifications, truncated to one line of at most 80 characters in the header. | Reattaching to a kept session whose replay holds a `blocked` report shows no capsule. A diagnostics export holds no record text. |
| FR-PS09 | Accept reports from every pane kind: local shells, SSH host panes, remote workspace panes and agent panes (subject to FR-PS06). A remote program's status is display only, like its passive marks. | `ssh host 'printf "\e]7501;state=working\a"; sleep 5'` shows Working on the tab. |
| FR-PS10 | Report program status to automation. `pane.get` gains `attention.programStatus`: the shown status (`state`, `kind?`, `progress?`, `app?`, `recordId?`) for grants with workspace.read, and `title` and `msg` only for grants that may also read output (session.output.read). `pane.list` and the tab's `status` (resources.md) carry the shown state. As on the tab, an agent pane whose hooks have spoken reports no program status (FR-PS06); a `pane.programStatus` event says so when its hooks first speak, and reports the status again when the agent ends. A new `pane.programStatus` event (topic `attention`) reports changes to the shown status, with the same capability split and the 250 ms coalescing of live status events; replayed output produces none. | A workspace.read grant sees `{"state": "blocked", "kind": "permission", "app": "deploy"}` without `title`. An Observer grant (which has session.output.read) sees `title` too. A burst of 100 progress reports within 250 ms yields at most two events, the last at the final value. |
| FR-PS11 | Make every cue accessible and localized. Each state has words and a symbol, never color alone; VoiceOver reads the tab as, for example, "Build, needs approval: Deploy prod" or "progress 40 percent", and the pane as "Terminal Server, error". Every new string uses `L()` and is in every localization table (FR-LN). The protocol's own values (`blocked`, `permission`) stay English in the API. | `scripts/localization-keys.py --check` reports nothing missing; a VoiceOver pass reads every state (manual, pending). |

## Where it is handled

- `NativeTerminal` registers an OSC 7501 handler next to OSC 9, 777 and 99 (`observeNotifications`), drops it while `isReplaying`, and answers the query with `sendResponse`. The engine parses the sequence; a registered handler isn't told which terminator ended it, so the parser records it (`Terminal.oscTerminator`) for the query's reply.
- Full reset: SwiftTerm's `cmdReset` (RIS) calls `Terminal.onFullReset` so `NativeTerminal` can clear the records. Both engine changes are recorded in `ThirdParty/SwiftTerm/PATCHES.md`, with `trellis.patch` regenerated. `softReset` (DECSTR) gets no hook.
- `AppWorkspaceModel+ProgramStatus.swift` keeps each pane's records, publishes its shown status (coalesced as in FR-T09), clears Done and Error from the tab once seen, and posts the notifications.
- `ProgramStatus.swift` in TrellisCore holds the parser and the per-pane record tree as pure, `Sendable` value types (as `TerminalProgress` and `TerminalNotification` do). The UI reads the shown status through `AppWorkspaceModel` like progress (FR-T09).
- The SwiftTerm OSC payload cap (8 MiB) still applies first; the 4,096-byte limit is enforced in the handler.

## API and CLI

| Change | Where |
| --- | --- |
| `attention.programStatus` on panes; the shown state on tab `status` | [Resources](../api/resources.md) |
| `pane.programStatus` event, topic `attention` | [Events](../api/events.md) |

No new method. `trellis pane get` and `trellis events poll` show the new members.

## Persistence and privacy

Nothing is persisted. Records live in memory per session and end with it.

## Security

- A program can only describe itself: records change no permission, open nothing, run nothing and read nothing.
- Text is decoded, checked for control characters and cleaned of bidi overrides before it is shown; the whole report is refused on any error (FR-PS01).
- The query reply carries no information beyond support for the protocol (FR-PS04).
- Rate: a pane may post at most 5 notifications per 10 s (FR-PS07); UI updates for one pane are coalesced to at most one every 250 ms, except a change of state, which shows at once (as FR-T09).

## Contract changes

- **FR-T09** (workspace.md): the tab's top edge can also be filled by an OSC 7501 `working` record with `progress` (FR-PS06).
- **FR-AG10 / FR-AG11** (agents.md): program status is another terminal signal that hook events override.
- **FR-T08** (workspace.md): OSC 7501 transitions are another notification source under the same setting and limits.
- **Terminal output is untrusted** (terminal.md): add OSC 7501 to the list of sequences that are display only and silent in replay.
- **API**: `attention.programStatus`, the tab status member and the `pane.programStatus` event (resources.md, events.md).
- **SwiftTerm**: the RIS hook, the OSC terminator and the control-string state (PATCHES.md).

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `ProgramStatusTests` (new, TrellisCoreTests) | `testWorkingReportCreatesRecord`, `testReportReplacesRecordEntirely`, `testUnknownStateDiscardsReport`, `testMissingStateDiscards`, `testDuplicateKeyDiscards`, `testKindOnlyWithBlocked`, `testProgressOnlyWithWorkingOrBlocked`, `testProgressBounds0And100`, `testIdSegmentAndDepthLimits`, `testAppInheritedFromParent`, `testTitleAndMsgBase64Utf8Limits`, `testControlCharacterInTextDiscards`, `testUnknownKeyIgnored`, `testSequenceOver4096Discards`, `testClearRemovesSubtree`, `testClearWithoutIdRemovesAll`, `testRecordCapAt256`, `testShownStatusPrecedence` | FR-PS01, FR-PS02, FR-PS05 |
| `ProgramStatusLifetimeTests` (new, TrellisCoreTests) | `testPromptMarkDropsWorkingAndBlocked`, `testDoneAndErrorSurvivePrompt`, `testIdleDroppedAtPrompt`, `testSessionExitDropsLiveRecords`, `testResetClearsAll` | FR-PS03 |
| `ProgramStatusTerminalTests` (new, TrellisTerminalTests) | `testOSC7501ReachesHandlerWithBELAndST`, `testQueryRepliesWithSameTerminator`, `testQueryReplyBeforeDeviceAttributes`, `testReplayCreatesNoRecordAndNoReply`, `testRISClearsRecordsDECSTRDoesNot`, `testRemotePassiveMarkExpiresWorking`, `testReplayEndingInsideASequenceKeepsItsTailReplayed` | FR-PS03, FR-PS04, FR-PS08, FR-PS09 |
| `AgentTabIndicatorTests` (TrellisUITests) | `testBlockedPermissionShowsNeedsApproval`, `testDoneClearsWhenSeen`, `testHookStateOverridesProgramStatus`, `testTabMostUrgentAcrossPanesAndSources`, `testProgramStatusNeverSetsInputCapsule`, `testReduceMotionStaticWorkingBar`, `testProgramProgressAndOSC94ShowTheMoreRecent`, `testWorkingEdgeAndTiesAcrossPanes` | FR-PS05, FR-PS06, FR-PS11 |
| `TerminalProgressTests` (TrellisCoreTests) | `testMostRecentOfOSC94AndRecordProgressShown`, `testPaneAccessibilityValueSpeaksProgramStatus` | FR-PS06, FR-PS11 |
| `DesktopNotificationTests` (TrellisUITests) | `testBlockedOutOfViewNotifiesOnce`, `testSameStateDoesNotRenotify`, `testNotificationTitleFallbacks`, `testRateLimitShared`, `testBidiAndControlCleaned`, `testSettingOffPostsNothing` | FR-PS07 |
| `AutomationV2EventTests` / `AutomationV2ResourceTests` | `testProgramStatusTitleNeedsOutputRead`, `testProgramStatusTitleNeedsOutputReadInEvents`, `testProgramStatusEventCoalesced`, `testReplayProducesNoProgramStatusEvent`, `testTabStatusCarriesProgramState` | FR-PS10 |
| `DiagnosticsExportTests` (TrellisUITests) | `testDiagnosticsOmitProgramStatusText` | FR-PS08 |

Parser tests feed bytes, not a PTY; terminal tests use `NativeTerminal` with an in-memory transport; timers are injected.

## Manual checks

- A real long-running script reporting `working` → `blocked` → `done` in a background tab, with notifications: **pending**.
- Over a real SSH host (FR-PS09): **pending**.
- VoiceOver reading of every state on tabs, headers and the hover card (FR-W06): **pending**.

## Not included

- Programs reporting extra `states=` or `kinds=` lists: Trellis supports exactly the protocol's defaults.
- A tree view of all of a pane's records; the [Activity](activity.md) view lists panes, not records.
- Mapping OSC 9;4 into a record (the protocol allows it); the two stay separate sources (FR-PS06).
