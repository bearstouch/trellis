# Pane and tab preferences

Small settings that change how panes and tabs feel day to day: copying as you select, focusing a pane by pointing at it, how much unfocused panes dim, how much room text gets, previewing a file named in the output, and keeping a noisy tab quiet or marking one to come back to.

**Status: proposed (draft), not implemented.** All requirements here are P1 unless marked P2.

Every setting here is off or at today's value by default, is saved with the appearance settings (`AppearanceSettings`), applies live to every pane without restarting sessions, and loads a missing or unknown value as its default (as earlier settings do).

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-PP01 | **Settings → Sessions → Copy on select** (off by default). When on, finishing a selection with the mouse (a drag, double-click smart selection FR-C06, triple-click) copies it to the general pasteboard as ⌘C would: plain text, no escape sequences (FR-C02). Select All, a find match and a selection made by the API don't copy. A selection identical to the previous copy doesn't write again. While a program captures the mouse (mouse reporting), clicks go to the program and nothing is selected or copied, unless the user holds ⌥ to select, which then copies. It is a user gesture, so it doesn't depend on the OSC 52 setting (FR-C09), and terminal output can never cause a copy. | With it on, drag over `hello`: ⌘V elsewhere pastes `hello`. Double-click a URL: the URL is copied. Select All copies nothing. In `vim` with mouse on, dragging copies nothing; ⌥-dragging copies. With it off, nothing changes from today. |
| FR-PP02 | **Settings → Sessions → Focus follows mouse** (off by default). When on, resting the pointer over another terminal pane of the selected tab for 150 ms, after it has moved at least 2 points, focuses that pane through the same command as a click, without clicking into it (no selection, no mouse report to the program). It never applies: while Trellis isn't the active app or the window isn't key; while a mouse button is down; while a sheet, menu, the command palette, a tab rename or a find field is open; to the sidebar, the right sidebar, editor tabs or pane headers; across tabs or spaces. Scrolling and output that move content under a still pointer don't count as movement. | With it on and two splits, rest the pointer on the right pane: it becomes focused (header ring, FR-P05) and typing goes there. With the palette open, moving over panes changes nothing. Moving the pointer across a pane in under 150 ms doesn't focus it. |
| FR-PP03 | **Settings → Appearance → Dim unfocused panes** sets the dim of FR-P05 from 0 % to 40 % in steps of 5; the default is 18 % (today's value). 0 % turns the dim off and keeps the header cues. Increase Contrast and an inactive window still dim nothing, Reduce Motion still removes the fade, and an open find bar is still not dimmed (all as FR-P05). | Set 30 %: unfocused panes are visibly dimmer, the grid size doesn't change. Set 0 %: no pane dims, the focused header still has its ring and semibold title. With Increase Contrast on, nothing dims at any value. |
| FR-PP04 | **Settings → Appearance → Pane padding** sets the margin between a pane's edge and its terminal grid from 0 to 24 points in steps of 2; the default is 8 points (today's margin, FR-TH10). The margin is filled with the terminal background at the window's opacity. Changing it recomputes each pane's grid and tells programs the new size (as resizing does); the minimum pane size (20 × 5 cells, FR-P02) is counted without the padding. | Set 0: text reaches the pane edge, and `tput cols` grows. Set 24 and back to 8: the grid returns to its original size. A pane at its minimum size keeps 20 × 5 cells at any padding. |
| FR-PP05 | **Quick Look** previews a file named in a pane: **File → Quick Look** (⌘Y, rebindable), a **Quick Look** item in the context menu of a file path and of a selection naming a file (FR-L05, FR-L06), and Space while the Quick Look panel is open closes it. It previews the file named by the selection if it names one, otherwise by the path under the pointer. It follows the link rules: local panes only, absolute, `~/` or (with authenticated shell integration) relative paths, no `/net`, `/Network` or other-host `file://` paths, missing files, devices, sockets and FIFOs do nothing (FR-L02, FR-L04). Unlike opening, previewing never runs anything, so executables and scripts can be previewed (their text or icon); application bundles and packages show their icon only. | Select `README.md` in a shell inside the repo and press ⌘Y: the Quick Look panel shows it. In a saved host's pane, ⌘Y does nothing. A path to a FIFO does nothing. `./build.sh` previews as text and is not executed. |
| FR-PP06 | **Mute** a tab from its context menu (**Mute Tab** / **Unmute Tab**), the command palette, `tab.update {muted}` or `trellis tab mute --tab T [--off]`. A muted tab's panes play no bell sound and show no visual flash (FR-T07), and post no desktop notifications: program notifications (FR-T08), command-finished (FR-SI08), agent notifications (FR-AG14) and program status notifications ([Program status](program-status.md), FR-PS07). State is still shown: the **Input** capsule (FR-T06), progress (FR-T09), the busy bar (FR-T05) and agent badges (FR-AG10) stay. The tab shows a speaker-with-slash symbol; its tooltip and VoiceOver say "muted". Muting is saved with the tab, survives relaunch and is copied by Duplicate. | Mute tab B, then `sleep 3; printf '\a'; printf '\e]9;Done\a'` in it while tab A is selected: no sound, no notification, but tab B gets its Input capsule. Unmute and repeat: both happen. VoiceOver reads "Tab B, 2 of 3, muted". Relaunch: B is still muted. |
| FR-PP07 | Mark tabs with **new output**. A tab that isn't selected shows a small dot and VoiceOver reads "new output" when one of its panes printed output since the tab was last shown, using the busy bar's rules (FR-T05): echo within 0.15 s of a keystroke and, with shell integration, output at the prompt don't count. The dot clears when the tab is shown. **Mark as Unread** (context menu and palette; ⌥⌘U, rebindable) sets the dot on a tab until it is next shown after being left, so you can flag a tab to come back to. Muted tabs show the dot too. The marker is runtime only, never persisted, and matches the space row's existing "new output" (FR-W02). | Run `sleep 2; echo hi` in tab B and switch to A: after 2 s, B shows the dot. Select B: it clears. Mark A as unread, switch to B and back to A: it clears on return. Relaunch: no dots. |
| FR-PP08 | All new controls are labelled, their state is never colour alone (symbols plus text, as above), and all UI text goes through `L(…)` (FR-LN). | VoiceOver reads each new setting with its value ("Dim unfocused panes, 18 percent"). |

## API and CLI

- `tab.get`/`tab.list` report `muted` (boolean, omitted when false) and `newOutput` (boolean, omitted when false). `tab.update` accepts `muted`; it needs workspace.write, like the tab's colour (FR-T04). `newOutput` is read-only; **Mark as Unread** is UI only.
- `trellis tab mute --tab T [--off]` calls `tab.update {muted}`.
- Copy on select, focus follows mouse, dimming and padding are UI preferences and aren't in the API, like the other text-rendering settings ([Methods](../api/methods.md#themes-and-appearance)).
- Quick Look has no API: it is a gesture on this Mac.

## Persistence and privacy

- FR-PP01–FR-PP04 are saved with the appearance settings, per state directory; padding and dimming are numbers with defaults 8 and 18.
- Muting is an optional `muted` field on the tab in `workspace.json`. If the current decoder tolerates an unknown tab key, the schema version stays the same; if it doesn't, the field needs a schema bump and migration under the persistence rules. Implementation must check this first (`testOlderDecoderIgnoresMutedKey`). A saved value of anything but `true` loads as not muted.
- New-output marks and Quick Look selections are never persisted or logged.

## Contract changes

- FR-P05: the 18 % dim becomes the default of FR-PP03.
- FR-TH10: the fixed "8 pt margin" becomes the default of FR-PP04.
- FR-T07, FR-T08, FR-SI08, FR-AG14 (and FR-PS07 once it ships): a muted tab suppresses sound, flash and notifications (FR-PP06).
- FR-L05/FR-L06: the context menus gain **Quick Look** for file paths.
- [Resources → Tab](../api/resources.md) gains `muted` and `newOutput`; [Methods](../api/methods.md) `tab.update` gains `muted`; [CLI](../api/cli.md#commands) gains `tab mute`.
- [Default shortcuts](keyboard-accessibility.md#default-shortcuts): Quick Look ⌘Y and Mark as Unread ⌥⌘U, each starting unbound if the chord was already assigned (the rule for later defaults).

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `AppearanceSettingsTests` | `testNewSettingsDefaults`, `testDimClampedTo0Through40InStepsOf5`, `testPaddingClampedTo0Through24InStepsOf2`, `testUnknownOrMissingValuesLoadDefaults`, `testOldSettingsFileLoadsWithTodayBehaviour` | FR-PP01–FR-PP04 |
| `TerminalCopyTests` (TrellisTerminalTests) | `testCopyOnSelectCopiesPlainTextAfterDrag`, `testCopyOnSelectAfterSmartSelection`, `testSelectAllAndFindMatchDoNotCopy`, `testUnchangedSelectionDoesNotRewrite`, `testMouseReportingBlocksCopyUnlessOptionHeld`, `testCopyOnSelectOffChangesNothing` | FR-PP01 |
| `FocusFollowsMouseTests` (new, TrellisUITests) | `testRestingOverPaneFocusesAfterDelay`, `testQuickPassDoesNotFocus`, `testContentMovingUnderStillPointerDoesNotFocus`, `testNoFocusWhileSheetPaletteRenameOrFindOpen`, `testNoFocusWhenAppInactiveOrButtonDown`, `testNeverSwitchesTabOrSpace`, `testFocusDoesNotSendMouseReport` | FR-PP02 |
| `PaneFocusStyleTests` (TrellisUITests) | `testDimAmountAppliesAndZeroKeepsHeaderCues`, `testIncreaseContrastOverridesDim` | FR-PP03 |
| `PaneInteractionTests` (TrellisUITests) | `testPaddingChangesGridButNotMinimumCells`, `testPaddingChangeReportsNewSizeToProgram` | FR-PP04 |
| `FileLinkPolicyTests` | `testQuickLookFollowsLinkLocationRules`, `testQuickLookAllowsExecutablesWithoutOpening`, `testQuickLookRefusesDevicesFIFOsAndNetworkPaths`, `testQuickLookRefusedInSSHPanes` | FR-PP05 |
| `DesktopNotificationTests` (TrellisUITests) | `testMutedTabPostsNoNotifications`, `testMutedTabKeepsInputCapsuleAndProgress`, `testMutedTabSkipsBellSoundAndFlash` | FR-PP06 |
| `WorkspacePersistenceTests` | `testMutedRoundTripsAndOldFilesLoadUnmuted`, `testOlderDecoderIgnoresMutedKey`, `testDuplicateKeepsMuted` | FR-PP06 |
| `AutomationV2ResourceTests` | `testTabReportsMutedAndNewOutput`, `testTabUpdateMutedNeedsWorkspaceWrite` | API |
| `CLITests` | `testTabMuteAndOff` | CLI |
| `PaneOutputActivityTests` (TrellisUITests) | `testOutputInUnselectedTabSetsNewOutput`, `testTypingEchoAndPromptOutputDoNotCount`, `testShowingTabClears`, `testMarkAsUnreadClearsOnNextReturn`, `testNewOutputNotPersisted` | FR-PP07 |
| `KeyboardShortcutTests` | `testQuickLookAndMarkUnreadDefaultsYieldToSavedChords` | Shortcuts |
| `LocalizationTests` | the new keys are in every table | FR-PP08 |

Time is injected for the 150 ms focus delay and the new-output rules, so no test sleeps.

## Manual checks

- Focus follows mouse with a trackpad and a mouse, across a three-pane layout, while typing: **pending**.
- Quick Look of images, PDFs and source files from `ls` and `rg` output: **pending**.
- VoiceOver for muted and new-output tabs: **pending**.

## Not included

- Copying on select to a separate "selection" pasteboard: macOS has one general pasteboard.
- Focus follows mouse for the sidebar, editor tabs or between windows.
- Per-side padding, or padding per pane or per theme.
- Muting per pane or per space; a tab is the unit, as for colour labels.
