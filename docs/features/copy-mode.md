# Copy mode

Copy mode lets you select and copy terminal text without the mouse. Press ⇧⌘C in a pane: a cursor appears on the text, you move it with vi-style keys, select, and press `y` to copy.

**Status: implemented** (FR-CM01–FR-CM07, FR-CM09–FR-CM13, P1). FR-CM08 (block selection, P2) is not implemented: ⌃V is ignored like any other unknown key. The manual checks below are pending.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-CM01 | **Edit → Copy Mode** (⇧⌘C, rebindable, a new `ShortcutAction.copyMode` in the Edit group) enters copy mode in the focused terminal pane. The menu item and the shortcut are enabled only while a terminal pane is the first responder, so the Files and Changes views keep their own ⇧⌘C (Copy Path) while their list has focus. The command palette lists it like every other shortcut action (FR-CP03). The new default yields to a chord the user had already assigned to ⇧⌘C (`laterDefaults`). | With a pane focused, ⇧⌘C shows the copy-mode cursor and the pane header reads "Copy mode". With the Files list focused, ⇧⌘C still copies the row's path. A saved map that bound ⇧⌘C to Split Top/Bottom loads with that binding kept and Copy Mode unbound. |
| FR-CM02 | While copy mode is on, no key reaches the PTY. Every key is handled by copy mode or ignored. ⌘-shortcuts that change focus, tab, space or layout leave copy mode first, then run. Paste (⌘V, Paste Escaped Path, a Finder drop) is refused while copy mode is on, and leaves the pane in copy mode. | Run `cat -v` in a pane, enter copy mode and type `hello`, Return, Ctrl-C: `cat -v` prints nothing and keeps running. ⌘V does nothing and shows no paste review. ⌘T opens a new tab and the old pane is no longer in copy mode. |
| FR-CM03 | Leave copy mode with Escape (or `q`, or the shortcut again) when nothing is selected, or with `y`, which copies and leaves. Escape with a selection clears the selection first; a second Escape leaves. Leaving restores the scroll position the pane had on entry if the cursor never moved off the visible screen, otherwise scrolls to the bottom, like typing would. Copy mode also ends when the session exits, restarts or is closed, when the pane is closed or moved to another tab, and when the screen is locked (FR-LK). | Enter, press `k` three times, press Escape: the view is where it was. Enter, press `g`, press `q`: the pane is at the bottom. `exit` in another way (for example `kill` from a second pane) while the pane is in copy mode ends the mode and shows the exit status as usual. |
| FR-CM04 | Motions move a copy-mode cursor over the pane's retained text: the main screen's scrollback and screen, or the alternate screen while it is shown (as search does, FR-S04). Motions follow the table in [Keys](#keys). A number typed before a motion repeats it (up to 9,999); `0` alone is a motion. Motions work on grapheme clusters and cell columns as FR-TX04 defines them: a wide character is one stop, and the cursor never lands on its second cell. | `seq 1 500`, enter copy mode: `k` moves one line up, `5k` five lines, `g` goes to the oldest retained line, `G` to the last line. On a line with `漢字ab`, `l` stops on `漢`, `字`, `a`, `b`. `3w` on `one two three four` lands on `four`. |
| FR-CM05 | Selections: `v` starts a character selection at the cursor, `V` a line selection; moving extends it, `o` swaps the moving end. Pressing the same key again clears it. The selection is the pane's ordinary selection, so it looks and copies like a mouse selection. Entering copy mode with an existing selection keeps it and puts the cursor at its end. | `v`, `e`: one word is highlighted. `V`, `j`: two lines. `o`, `k`: the other end moves. A mouse drag in copy mode moves the cursor to the end of the drag and keeps the mode. |
| FR-CM06 | `y` copies the selection as plain text through the same path as ⌘C (FR-C01, FR-C02): no escape sequences, soft-wrapped lines joined, trailing blanks of each line dropped. With no selection `y` does nothing and stays in the mode. `Y` copies the cursor's whole logical line (soft-wrapped rows together) and leaves. `D` copies from the cursor to the end of its logical line and leaves. Nothing else touches the clipboard, and terminal output can't trigger a copy. | `printf '\e[31mred\e[0m\n'`; select the line with `V`, `y`: the clipboard holds `red`, exactly what ⌘C copies for the same selection, with no `ESC`. A 300-column command that wraps over three rows copies as one line with `Y`. |
| FR-CM07 | `/` and `?` open the pane's find bar (FR-S04) searching forward or backward from the cursor; Return closes the bar and moves the cursor to the match, keeping copy mode. `n` and `N` repeat the last copy-mode search in the same or the opposite direction. `f`, `F`, `t`, `T` find a character on the current line; `;` and `,` repeat it. `[` and `]` jump to the previous and next prompt using shell-integration marks (FR-SI06); without integration they do nothing and the pane header briefly reads "No prompt marks". | `/error` Return lands on the next `error` below the cursor; `n` goes to the following one; `N` back. Escape in the find bar returns to copy mode at the old cursor. In a shell with integration, `[` twice goes two prompts up. |
| FR-CM08 (P2) | ⌃V starts a block (rectangular) selection; `y` copies each row's columns joined by newlines. This needs a block mode in the engine's selection service, recorded in `ThirdParty/SwiftTerm/PATCHES.md`. | `ls -l`, ⌃V over the size column of five rows, `y`: five lines of sizes. |
| FR-CM09 | Output keeps arriving while the pane is in copy mode, and the program keeps running. The view doesn't follow new output: the cursor and the selection stay on the same text (the same logical offsets, kept with `TerminalSelectionBookmark`) as lines scroll into the scrollback. If the cursor's line is evicted (the scrollback limit, 10,000 lines by default, or the 16 MiB cap), the cursor moves to the oldest retained line and the selection is cut to what remains; if the whole selection is evicted it is cleared. The pane header shows "New output" while output arrived below the view. Switching the alternate screen on or off (a program starting `vim`, or quitting it) ends copy mode. Resizing the pane or changing the font keeps the cursor on the same text after reflow. | `while true; do date; sleep 0.1; done`, enter copy mode, `v`, `k`: the highlighted text doesn't move with new lines, and `y` copies those same lines. With scrollback set to 100 lines, the selection on the oldest line is cleared after 100 more lines. Run `sleep 2; vim` and enter copy mode: when `vim` starts, the mode ends. |
| FR-CM10 | Copy mode is shown without color alone: a block cursor drawn with the theme's cursor colors, outlined when the window is inactive, and the pane header's "Copy mode" label with a symbol. With Reduce Motion the cursor doesn't blink. With several visible panes the pane keeps the focused-pane cues (FR-P05). Maximize (⇧⌘Return) keeps the mode. | Screenshots in Trellis Light and Dark show the label and the cursor. Increase Contrast: the cursor keeps a 3:1 outline against the background (ThemeContrast). |
| FR-CM11 | VoiceOver: entering announces "Copy mode", each motion announces the line under the cursor (or the character for `h`/`l`), a selection change announces "Selected" with the selected text up to 500 characters (longer reads "Selected N characters"), `y` announces "Copied", and leaving announces "Copy mode off". Announcements read the text as the terminal's accessibility text already does (`AccessibleTerminalView`); nothing is logged. | With VoiceOver on, `j` reads the next line; `V`, `y` reads "Selected …", "Copied". |
| FR-CM12 | New on-screen text ("Copy mode", "New output", "No prompt marks", the announcements, the menu title) is wrapped in `L()` and added to every localization table (FR-LN). | `scripts/localization-keys.py --check` prints nothing. Under Portuguese the header label is translated. |
| FR-CM13 | Copy mode is local to the app. It isn't exposed through the automation API, MCP or the CLI, needs no grant, and isn't saved. Automation input (`session.sendInput`, `session.execute`) to a pane in copy mode is still delivered to the PTY, as it is during paste review, because the grant authorizes it. | With a pane in copy mode, `trellis session input --session S --text ls` reaches the shell; the pane stays in copy mode and the view stays put. |

## Keys

| Keys | Action |
| --- | --- |
| `h` `j` `k` `l`, arrow keys | Left, down, up, right by one cell or line |
| `w` `b` `e`, `W` `B` `E` | Next word start, previous word start, word end; capitals use whitespace-separated words |
| `0`, `^`, `$` | Line start, first non-blank, line end (of the logical line, across soft wraps) |
| `g`, `G` | Oldest retained line, last line |
| `H`, `M`, `L` | Top, middle, bottom of the visible screen |
| ⌃U, ⌃D, ⌃B, ⌃F, Page Up, Page Down | Half page up and down, full page up and down |
| `f` `F` `t` `T` + character, `;` `,` | Find on the line, repeat, repeat backwards |
| `/`, `?`, `n`, `N` | Search forward, backward, repeat, repeat backwards |
| `[`, `]` | Previous and next prompt (shell integration) |
| `v`, `V`, ⌃V (P2) | Character, line, block selection |
| `o` | Swap the selection's moving end |
| `y`, `Y`, `D` | Copy selection; copy line; copy to end of line |
| Escape, `q` | Clear the selection, then leave |
| digits | Count for the next motion |

Word characters are letters, digits and `_`, plus the characters smart selection treats as part of a path (`/`, `.`, `-`, `~`, FR-C06), so `w` steps over `src/main.swift` as one word. Unknown keys are ignored without a beep.

## Implementation notes

- The motions, counts, selections and eviction rules live in Core (`CopyModeState` over the `CopyModeGrid` protocol, `Sources/TrellisCore/CopyMode.swift`); the terminal side (`TerminalCopyMode`, `Sources/TrellisTerminal/TerminalCopyMode.swift`) reads the engine's rows, draws the cursor and applies the effects.
- Keys are kept from the PTY by overriding the view's `keyDown`, `keyUp`, `flagsChanged` and `insertText`, so key releases and modifier changes (which the kitty keyboard protocol reports) and Character Viewer input are dropped too. SwiftTerm's `keyDown`, `keyUp` and `flagsChanged` were made `open` for this (`ThirdParty/SwiftTerm/PATCHES.md`). Terminal replies (cursor reports, device attributes) are not keys and still reach the program.
- Mouse reporting is turned off while copy mode is on, so a drag selects instead of reaching the program, and output no longer clears the selection.
- The cursor, the selection's anchor, the view's top row and the entry position are found again after output by their line objects (and the engine's trimmed-line count), which also covers rows dropped by the 16 MiB cap. A screen row a program rewrites in place keeps its row. Resizing and font changes keep logical text offsets (`TerminalTextMap`).
- On the alternate screen the scroll wheel is ignored (the engine would turn it into arrow keys), shell-integration prompt clicks are turned off, and the release of the key that left copy mode is dropped too. Mouse motion reports (mode 1003) still reach the program: SwiftTerm's `mouseMoved` can't be overridden without another engine patch.
- The program's own cursor stays drawn where the program put it; the copy-mode cursor is a separate block above the grid.
- Copy-mode search reuses the pane's find bar. While typing, the bar highlights matches as usual; Return moves the copy-mode cursor from its position (wrapping around), and Escape puts copy mode's selection back.

## Persistence and privacy

Nothing is saved. Copy mode has no setting other than its shortcut, which is stored with the other shortcuts under `keyboard.settings`. Selected text goes only to the general pasteboard, on `y`, `Y` or `D`. Text read for VoiceOver is not logged.

## Contract changes

- [Keyboard and accessibility](keyboard-accessibility.md#default-shortcuts): add **Copy mode** ⇧⌘C to the default shortcut table and to `laterDefaults`.
- FR-C03 (paste only into the focused pane): add that paste is refused while the focused pane is in copy mode.
- [Files](files.md) and [Changes](changes.md) keep their list-local ⇧⌘C; no change to them, but their pages should say the menu item is disabled while their list has focus.

## Unit tests

Motions are implemented in Core over a small text-grid protocol (rows of grapheme clusters with cell widths and a wrapped flag), so they can be tested without the engine.

| Test class | Tests | Covers |
| --- | --- | --- |
| `CopyModeTests` (TrellisCoreTests) | `testBasicMotionsMoveByCellAndLine`, `testCountRepeatsMotionAndCapsAt9999`, `testZeroIsLineStartUnlessAfterDigit`, `testWordMotionsTreatPathAsOneWord`, `testBigWordMotionsSplitOnWhitespaceOnly`, `testWideCharacterIsOneStop`, `testLineStartAndEndFollowSoftWraps`, `testScreenRelativeMotionsHML`, `testHalfAndFullPageMotions`, `testFindCharacterAndRepeatBothDirections`, `testSelectionSwapEndsWithO`, `testSameSelectionKeyTwiceClears`, `testUnknownKeysAreIgnored` | FR-CM04, FR-CM05 |
| `CopyModeReviewTests` (TrellisCoreTests) | `testCursorClampsToOldestLineWhenEvicted`, `testSelectionCutThenClearedByEviction`, `testEscapeClearsSelectionBeforeLeaving` | FR-CM03, FR-CM09 |
| `TerminalCopyModeTests` (TrellisTerminalTests) | `testNoKeyReachesPTYWhileInCopyMode`, `testYankUsesSameTextAsCommandC`, `testYankLineJoinsSoftWrappedRows`, `testCopyToEndOfLine`, `testSelectionStaysOnTextWhileOutputArrives`, `testEvictionMovesCursorAndClearsSelection`, `testAlternateScreenSwitchEndsCopyMode`, `testSessionExitEndsCopyMode`, `testReflowKeepsCursorOnSameText`, `testPromptJumpUsesIntegrationMarks`, `testPromptJumpWithoutMarksDoesNothing`, `testLeavingRestoresEntryScrollPosition`, `testEnteringKeepsSelectionAndMouseDragKeepsMode`, `testLayoutKeysAreReadFromTheEvent`, `testCopyModeAnnouncements`, `testLongSelectionAnnouncesCharacterCount`, `testCopyModeCursorIsSteadyAndOutlinesWithContrast`, `testNoWheelClickOrKeyReleaseReachesPTYAroundCopyMode` | FR-CM02–FR-CM06, FR-CM09–FR-CM11 |
| `TerminalSearchTests` | `testCopyModeSearchStartsFromCursor`, `testCopyModeRepeatSearchReverses`, `testCopyModeRepeatSearchCountWrapsAround` | FR-CM07 |
| `TerminalCopyTests` | `testCopyModeYankStripsEscapeSequences` | FR-CM06 |
| `KeyboardShortcutTests` | `testCopyModeDefaultIsShiftCommandC`, `testCopyModeYieldsToSavedShiftCommandC` | FR-CM01 |
| `WorkspacePasteTests` | `testPasteRefusedWhileFocusedPaneInCopyMode` (also: focusing another pane and locking end the mode) | FR-CM02, FR-CM03 |
| `AutomationSessionTests` | `testSendInputReachesPaneInCopyMode` | FR-CM13 |
| `LocalizationTests` | existing key check covers the new strings | FR-CM12 |

Not automated: the menu item's enabled state by first responder (Files and Changes keep ⇧⌘C), the header label's look, and the cursor under every theme; these are in the manual checks. `testBlockSelectionCopiesColumnsPerRow` waits for FR-CM08.

## Manual checks

- VoiceOver walk: enter, move, select, copy, leave (FR-CM11): **pending**.
- Non-US keyboard layouts (Portuguese, German) for `[`, `]`, `$`, `^` and `/` (they need Option or Shift there): **pending**.
- Contrast of the copy-mode cursor under every bundled theme and Increase Contrast (FR-CM10): **pending**.
- Behaviour while a 10 MiB/s flood scrolls the pane (FR-CM09): **pending**.
- ⇧⌘C in the native app: enters and leaves copy mode in a focused pane, and still copies a path with the Files or Changes list focused (FR-CM01): **pending**.
- The pane header's "Copy mode" label, "New output" and "No prompt marks" in Trellis Light and Dark, and the cursor outlined in an inactive window (FR-CM10): **pending**.

## Not included

- Copy-mode bindings other than the vi-style set, and rebinding individual copy-mode keys.
- Copying into a named register or a history of copies.
- Copy mode inside editor tabs, the scratchpad or the find bar.
- Selecting across panes.
