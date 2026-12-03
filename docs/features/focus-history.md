# Focus history

**Go Back** and **Go Forward** move between the panes you were working in, across tabs and spaces, the way a browser moves between pages. Press ⌥⌘[ to return to the pane you were in before, and ⌥⌘] to go forward again.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-FH01 | Trellis keeps one focus history for the native window: an ordered list of pane IDs with a current position. A pane becomes a **visit** when it took keyboard focus and either kept it for at least 750 ms or received a keystroke, a paste or a click while focused. Quick hops (cycling ⇧⌘] through tabs, ⌘1–⌘9 in a row) don't add visits for the panes passed through. | Focus pane A, type `ls`, press ⇧⌘] three times quickly to reach tab D's pane and wait 1 s: Go Back returns to A, not to B or C. |
| FR-FH02 | Every way focus moves counts the same: clicking, Focus Left/Right/Up/Down, selecting a tab or space, the command palette, Jump to Directory, a desktop notification click, the collapsed sidebar's hover card, and `pane.focus`, `tab.focus`, `space.focus` from automation. Selecting a tab or space counts as focusing the pane it shows. | Focus pane A, click a notification from pane Z in another space, wait 1 s: Go Back returns to A. |
| FR-FH03 | **Go Back** (⌥⌘[, `ShortcutAction.focusBack`) moves to the previous visit, **Go Forward** (⌥⌘], `focusForward`) to the next one, selecting the space and tab that hold the pane. Going back or forward doesn't add a visit. A new visit after going back drops the forward part, as in a browser. Both are in the **Pane** menu, rebindable, listed in the palette, and disabled at the ends of the history. Both are later defaults that yield to a chord the user already chose. | A → B → C, Go Back twice: A. Go Forward: B. Focus D (wait 1 s): Go Forward is disabled and Go Back gives B. |
| FR-FH04 | Consecutive visits to the same pane are one visit. A pane that is visited again moves to the end; it isn't listed twice in a row, but it may appear again later in the list. | A → B → A → B gives four visits; A → A → B gives two. |
| FR-FH05 | Panes that no longer exist are skipped by Go Back and Go Forward and removed from the list. A pane that moved to another tab or space (pane IDs stay stable) is still a valid target, in its new place. A pane whose session is stopped or exited is still a target. Panes hidden behind a maximized pane: going to one restores the tab's layout first (as Focus does), never leaving a hidden pane focused. | A → B → C, close B, Go Back from C: A. Maximize C in its tab, Go Back to its sibling A: the tab is restored and A is focused. |
| FR-FH06 | The history holds at most 100 visits; the oldest drop first. It lives in memory only: it starts empty at launch and is not saved, exported or sent to automation. Editor tabs ([Editor](editor.md)) count as visits like panes. | After 101 visits the first can't be reached. After relaunch, Go Back is disabled. |
| FR-FH07 | Going back or forward never sends input to a pane, never starts or restarts a session, and never changes the layout (other than restoring a maximized tab under FR-FH05). While the palette, a sheet, the lock screen, a tab rename or a find bar owns the keyboard, the shortcuts do nothing. | With the palette open, ⌥⌘[ does nothing. Going back to a stopped pane shows it stopped. |
| FR-FH08 | Accessibility and localization: VoiceOver announces the destination ("Pane Server, tab Build, space api") after each move. Menu titles are in `L()` and every localization table (FR-LN). | VoiceOver reads the destination after ⌥⌘[. `scripts/localization-keys.py --check` prints nothing. |

## Persistence and privacy

Nothing is saved. The history holds only pane and editor tab IDs. It is never included in diagnostics or exposed through the API.

## Contract changes

- [Keyboard and accessibility](keyboard-accessibility.md#default-shortcuts): add **Go Back** ⌥⌘[ and **Go Forward** ⌥⌘] to the default table and to `laterDefaults`. Neither chord is used today; ⌃⌘[ and ⌃⌘] stay Previous/Next Space.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `FocusHistoryTests` (new, TrellisCoreTests; a value type with an injected clock) | `testVisitNeedsDwellOrInteraction`, `testQuickHopsAddNoVisits`, `testBackAndForwardMoveWithoutRecording`, `testNewVisitAfterBackDropsForward`, `testConsecutiveSamePaneIsOneVisit`, `testRemovedPanesAreSkippedAndPruned`, `testHistoryKeepsHundredVisits`, `testEndsDisableBackAndForward` | FR-FH01, FR-FH03–FR-FH06 |
| `PaneInteractionTests` (TrellisUITests) | `testEveryFocusPathRecordsVisit` (click, focus direction, tab, space, palette, notification, `pane.focus`), `testMovedPaneIsStillTarget`, `testBackToHiddenPaneRestoresMaximizedTab`, `testBackNeverSendsInputOrStartsSession`, `testShortcutsIgnoredWhilePaletteOrSheetOpen` | FR-FH02, FR-FH05, FR-FH07 |
| `KeyboardShortcutTests` | `testFocusBackForwardDefaults`, `testFocusBackForwardYieldToSavedChords` | FR-FH03 |
| `KeyboardAccessibilityTests` | `testGoBackAnnouncesDestination` | FR-FH08 |
| `EditorTabTests` | `testEditorTabCountsAsVisit` | FR-FH06 |

## Manual checks

- VoiceOver announcement after Go Back and Go Forward: **pending**.
- ⌥⌘[ and ⌥⌘] on Portuguese and German layouts, where `[` and `]` need Option: **pending** (the chord is layout-neutral, as for ⇧⌘[).

## Not included

- A history per space or per tab.
- Mouse back and forward buttons and trackpad swipes.
- Showing the history as a list.
