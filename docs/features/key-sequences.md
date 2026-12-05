# Key sequences and modes

Bind an action to a short sequence of keys, such as ⌃⌘B then C, so you get more shortcuts without twisting your hand into four-modifier chords. A **key mode**, such as Resize, lets plain keys like the arrows move dividers until you press Escape.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## Terms

| Term | Meaning |
| --- | --- |
| Chord | One key with its modifiers, as today (`KeyChord`): `⌃⌘B`, `C`, `⇧←`. |
| Sequence | Two to four chords pressed one after another, written with a space: `⌃⌘B C`. The first chord is the **prefix**. |
| Pending | The state after a prefix (or any non-final chord of a sequence) and before the sequence completes or is cancelled. |
| Mode | A named set of bindings that is active until it is left. While a mode is active its bindings take keys before anything else. |
| Exclusive mode | A mode in which keys it doesn't bind do nothing, instead of reaching the terminal. |
| One-shot mode | A mode that is left automatically after one of its bindings runs. |

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-KS01 | Bind any rebindable action (`ShortcutAction`) to a sequence instead of, or as well as, a chord. **Settings → Keyboard** records a sequence by pressing its chords in turn; **Done** or a 1.5 s pause after the last chord ends recording. A sequence has 2–4 chords. | Record `⌃⌘B` `C` for **New Tab**: pressing ⌃⌘B, then C opens a tab. Each action shows at most one chord and at most one sequence. Recording a fifth chord is refused with "Sequences have at most four keys." The menu item keeps its chord as its key equivalent, and its title gets no change; the palette row and Settings show the sequence as `⌃⌘B C`. |
| FR-KS02 | The first chord of a sequence must include ⌘ and must not be reserved; later chords may be any supported key, with or without modifiers. | Recording `⌃B C` is refused with the existing `requiresCommand` message. Recording `⌘C X` is refused with the `reserved` message naming Copy. `⌃⌘B C`, `⌃⌘B ⇧C` and `⌃⌘B ←` are accepted. |
| FR-KS03 | A chord either runs an action or starts sequences, never both, and no sequence is a prefix of another. Conflicts are rejected before saving, naming every action involved. | With ⌃⌘B bound to **Toggle Sidebar**, recording `⌃⌘B C` is refused: "⌃⌘B already runs Toggle Sidebar, so it can't start a sequence." With `⌃⌘B C` saved, binding ⌃⌘B as a chord is refused the same way, as are `⌃⌘B C X` (extends a sequence) and a second action on `⌃⌘B C`. A saved settings value that breaks these rules (edited by hand or from a newer build) loads with the offending sequences dropped and named once in Settings, never with a partly working map. |
| FR-KS04 | While a sequence is pending, no key reaches a pane, a menu or the find bar. | Press ⌃⌘B in a shell: nothing is written to the PTY. Press C: only the action runs; `cat -v` shows no `c`. Press ⌃⌘B, then Z (bound to nothing): the sequence ends, nothing is written, and the hint says "No shortcut for ⌃⌘B Z" for 1.5 s. Ctrl-C while pending cancels the sequence and is **not** sent (FR-KS13 covers modes). |
| FR-KS05 | Escape cancels a pending sequence, and so does the **sequence timeout**. **Settings → Keyboard → Sequence timeout** offers 1, 2, 3 (the default) and 5 seconds and **Wait until I press a key**. Time is measured from the last chord pressed. | With 3 s, ⌃⌘B then nothing for 3 s ends the sequence; C pressed afterwards types `c`. With **Wait until I press a key**, the same C runs the action after a minute. Escape ends it at once and is not sent. Settings saved without the value, or with one this build doesn't know, read as 3 s. |
| FR-KS06 | Show what can follow. 0.4 s after a prefix (at once with **Show sequence hints immediately**), a hint panel over the focused pane lists each next chord and the action or group it leads to, in key order, and the chords pressed so far. It disappears when the sequence completes or is cancelled. | After ⌃⌘B with `⌃⌘B C` (New Tab) and `⌃⌘B X` (Close Pane) bound, the panel lists `C New Tab` and `X Close Pane`. A sequence that continues shows its next chord with "…". The panel never takes keyboard focus and never resizes a pane. With Reduce Motion on, it appears without a fade. Its text is localized (FR-LN) and follows the chrome theme with at least 4.5:1 contrast. |
| FR-KS07 | Announce sequences and modes to VoiceOver. | With VoiceOver on, a prefix announces "⌃⌘B, 2 choices"; the hint panel is readable as a list; an unknown key announces "No shortcut for ⌃⌘B Z"; entering and leaving a mode announces "Resize mode" and "Left Resize mode". Announcements use the localized action titles. |
| FR-KS08 | Define named key modes in **Settings → Keyboard → Modes**: a name (1–40 characters, unique ignoring case), its bindings (chords or sequences, any modifiers, including plain keys), an **Exclusive** switch (off by default) and a **Leave after one action** switch (one-shot, off by default). A mode is entered by its **Enter <name> Mode** action, which is rebindable like any other action and is listed in the palette. At most 16 modes, each with at most 64 bindings. | Create *Window* with `H` → Focus Left and `L` → Focus Right, bind **Enter Window Mode** to `⌃⌘W`. Press ⌃⌘W, then H and L: focus moves; typing other letters still reaches the shell. A seventeenth mode or sixty-fifth binding is refused with the limit in the message. |
| FR-KS09 | Ship one built-in mode, **Resize**, entered by **Enter Resize Mode** (unbound by default, in **Pane** menu and the palette). Its bindings: ← → ↑ ↓ move the focused pane's divider by one step (the same step as Move Divider), ⇧ with an arrow by five steps, `=` runs **Balance Splits** when that action exists (see [Pane arrangement](pane-arrangement.md)), Return and Escape leave. Resize is exclusive. Its bindings can be changed; **Restore Defaults** brings them back. | Enter Resize mode in a three-pane tab: ← moves the divider left by one step, ⇧← by five, ratios persist like a drag (FR-P02) and never pass 0.1–0.9 or the 20 × 5 minimum. Typing `x` does nothing and writes nothing. Return leaves. A tab with one pane: arrows do nothing and the hint says "Nothing to resize". |
| FR-KS10 | Show the active mode. While a mode is active, the status bar shows its name in a capsule with a keyboard symbol and text (never colour alone), and the focused pane's header shows the same name. Hovering it shows the mode's bindings. The hint panel (FR-KS06) can be opened with `?` in any mode that doesn't bind `?`. | Enter Resize: "Resize" appears in the status bar and pane header. VoiceOver reads it with the pane ("Terminal Server, Resize mode, focused"). Leaving removes both. |
| FR-KS11 | Leave a mode with Escape (unless the mode binds Escape to something else), with a binding to **Leave Mode**, after one action in a one-shot mode, and automatically when: the window stops being key, the command palette or a sheet opens, a text field (tab rename, find bar, Settings) takes focus, the workspace locks (FR-LK01), or the focused pane's tab closes. Modes nest: entering a mode from a mode stacks it, and leaving returns to the one below; **Leave All Modes** clears the stack. The stack is at most 4 deep. | In Resize, ⌘Tab to another app and back: no mode is active. Enter *Window* then Resize, Escape: back in *Window*; Escape again: no mode. Entering a fifth mode is refused with a hint. A pending sequence is cancelled by the same events. |
| FR-KS12 | Keys in an active mode are matched before chords and sequences outside it; a key the mode doesn't bind is handled as if no mode were active (a non-exclusive mode) or ignored (an exclusive mode). Within a mode, the FR-KS03 rules apply to its own bindings; a mode binding may shadow an outside chord, and Settings says which ones it shadows. | In non-exclusive *Window*, ⌘T still opens a tab and `x` types `x`. In exclusive Resize, ⌘T still works (chords with ⌘ outside the mode are not blocked), but `x` is dropped. Settings shows "Shadows: Focus Left (⌥⌘←)" for a mode that binds ⌥⌘←. |
| FR-KS13 | Terminal control keys stay safe. ⌃C, ⌃D, ⌃Z and ⌃\ can't be bound in a mode or as a later chord of a sequence. In a mode they leave every mode and still go to the terminal. Cmd-C, Cmd-V and the other reserved chords (`ShortcutMap.reserved`) keep their native meaning in every mode. | Recording ⌃C as a Resize binding is refused: "⌃C always reaches the terminal." In Resize, ⌃C leaves the mode and interrupts `sleep 100`. ⌘V in a mode pastes (with paste review, FR-C04). |
| FR-KS14 | Match keys the way chords match today: by the character the current keyboard layout produces without modifiers (`charactersIgnoringModifiers`) or a named key, so `⌃⌘B Ç` works on a Portuguese layout. A dead key pressed while a sequence is pending or in a mode matches as its own character and never starts a composition; IME marked text is never started, committed or cancelled by a sequence. Option as Meta (off by default) doesn't change matching: `⌥X` in a sequence matches Option with X either way. | Portuguese layout: `⌃⌘B ´` (the dead key) runs its action and nothing is composed in the shell. With a Japanese IME composing in a pane, pressing a sequence prefix commits nothing and the composition continues after the sequence. With Option as Meta on, a sequence `⌃⌘B ⌥X` still matches. |
| FR-KS15 | Store sequences and modes with the keyboard settings (`keyboard.settings`), as differences from the defaults, like chords today. Unknown action names and fields from a newer build are ignored and kept intact on the next save. | Bind a sequence and a mode, relaunch: both work. Downgrade test: settings written with a future action name load, the unknown binding is ignored, and saving again keeps it in the stored value. |
| FR-KS16 | Sequences and modes act on the workspace window only. The lock screen (FR-LK03), screensaver dismissal (FR-SS), Settings, Hosts and Projects sheets, the welcome tour and editor tabs' text fields don't start sequences or enter modes; the command palette runs **Enter … Mode** actions after it closes. | While locked, ⌃⌘B C does nothing. The key that dismisses the screensaver never starts a sequence. Choosing **Enter Resize Mode** in the palette closes the palette, then enters the mode on the focused pane. |
| FR-KS17 | Expose nothing new to automation. Keyboard settings stay out of the API, MCP and CLI. | `appearance.get` shows no key bindings; no method can read or change them. |

## Matching order

For each key-down in the workspace window, Trellis checks in this order, and stops at the first match:

1. A reserved chord (Copy, Paste, Quit… — `ShortcutMap.reserved`) or a terminal control key (⌃C, ⌃D, ⌃Z, ⌃\): handled natively; in a mode, a control key also leaves every mode (FR-KS13).
2. Escape while a sequence is pending: cancel.
3. The top mode's bindings, then the modes below it in the stack.
4. A pending sequence: the next chord continues it, completes it or cancels it (FR-KS04).
5. A chord that starts a sequence.
6. A chord bound to an action (the menu key equivalent, as today).
7. In an exclusive mode: drop the key. Otherwise: the focused responder (pane, field) gets it as before.

Matching runs in the app's key path next to `performShortcut`, never in a global event monitor or event tap.

## Persistence and privacy

- `keyboard.settings` gains `sequences` (action name → list of chords) and `modes` (list of `{id, name, exclusive, oneShot, bindings}`), version 2 of its encoding. Today's value, which has no version, reads as version 1, unchanged; a value from a newer version keeps its unknown parts (FR-KS15).
- Nothing about keys pressed is logged or persisted; recording a sequence stores only the chords the user saved.

## Contract changes

- [Keyboard, settings and accessibility](keyboard-accessibility.md), rule "Every configurable shortcut must include ⌘": amend to "Every configurable chord, and the first chord of every sequence, must include ⌘. Later chords of a sequence and bindings inside a key mode may be plain keys; they only act while a sequence is pending or a mode is active (FR-KS02, FR-KS08)."
- FR-U01 (conflict warnings): extended by FR-KS03 and FR-KS12 to cover sequences, prefixes and mode shadowing.
- `keyboard.settings` decoding: today an override for an unknown action name is ignored and dropped at the next save (`KeyboardSettings.encode` writes only known actions); FR-KS15 keeps it.
- FR-CP03 (palette items): palette rows show a bound sequence next to the chord, and each **Enter <name> Mode** action is an item.
- Extensions draft, [EX-15](extensions/EX-15-keybindings.md): extension commands may also be bound to sequences and mode bindings once both exist; a `suggested` binding stays a ⌘ chord.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `KeyboardShortcutTests` | `testSequenceFirstChordRequiresCommand`, `testSequenceFirstChordCannotBeReserved`, `testSequenceLaterChordsMayBePlain`, `testSequenceLongerThanFourChordsIsRejected`, `testChordThatStartsSequenceCannotRunAction`, `testSequenceCannotExtendAnotherSequence`, `testDuplicateSequenceNamesEveryAction`, `testControlKeysCannotBeLaterChords`, `testModeBindingCannotUseControlKeys`, `testModeShadowsReportsOutsideChords`, `testModeAndBindingLimits` | FR-KS01–FR-KS03, FR-KS08, FR-KS12, FR-KS13 |
| `KeySequenceMatcherTests` (new, `TrellisCore`, injected clock) | `testPrefixThenFinalChordRunsAction`, `testUnknownChordCancelsAndConsumesKey`, `testEscapeCancelsPendingSequence`, `testTimeoutCancelsAfterChosenInterval`, `testTimeoutCountsFromLastChord`, `testWaitUntilKeyNeverTimesOut`, `testControlCCancelsPendingAndIsNotForwarded`, `testModeBindingsWinOverOutsideSequences`, `testNonExclusiveModePassesUnboundKeys`, `testExclusiveModeDropsUnboundKeys`, `testOneShotModeLeavesAfterOneAction`, `testNestedModesLeaveInOrder`, `testModeStackLimitedToFour`, `testMatchingUsesCharactersIgnoringModifiers`, `testDeadKeyMatchesItsOwnCharacter`, `testOptionAsMetaDoesNotChangeMatching` | FR-KS04, FR-KS05, FR-KS11–FR-KS14 |
| `KeyboardSettingsCodecTests` (new) | `testVersionOneSettingsLoadUnchanged`, `testSequencesAndModesRoundTrip`, `testUnknownActionsAndFieldsSurviveSave`, `testInvalidSavedSequenceIsDroppedAndReported`, `testUnknownTimeoutReadsAsThreeSeconds` | FR-KS03, FR-KS05, FR-KS15 |
| `KeyboardAccessibilityTests` | `testHintPanelListsNextChordsInKeyOrder`, `testHintPanelAppearsAfterDelayOrImmediately`, `testPrefixAnnouncementCountsChoices`, `testModeEntryAndExitAnnounced`, `testModeCapsuleHasTextAndSymbol`, `testHintTextIsLocalized` | FR-KS06, FR-KS07, FR-KS10 |
| `AppShellTests` | `testPendingSequenceWritesNothingToPane`, `testWindowResignCancelsSequenceAndModes`, `testPaletteSheetAndRenameLeaveModes`, `testLockLeavesModesAndBlocksSequences`, `testScreensaverDismissKeyDoesNotStartSequence`, `testPaletteRunsEnterModeAfterClosing`, `testResizeModeMovesDividerWithinLimits`, `testResizeModeSingletonPaneShowsHint` | FR-KS04, FR-KS09, FR-KS11, FR-KS16 |
| `KeyboardInputTests` (`TrellisTerminalTests`) | `testSequenceKeysNeverReachPTY`, `testControlCInModeLeavesModeAndInterrupts`, `testIMECompositionSurvivesSequence` | FR-KS04, FR-KS13, FR-KS14 |
| `CatalogV2Tests` | `testNoMethodReadsOrWritesKeyBindings` | FR-KS17 |
| `LocalizationTests` | existing key check covers the new strings | FR-LN |

## Manual checks

- Sequences and modes on the US and Portuguese layouts, with dead keys and a Japanese IME: **pending**.
- VoiceOver announcements of prefixes, hints and modes: **pending**.
- Resize mode with a trackpad drag in progress and on a small window (MAC-06): **pending**.

## Not included

- A keybindings file. Settings → Keyboard is the only editor, as it is for chords today; a file would need its own trust and reload rules for no gain while bindings only name built-in actions and [user actions](user-actions.md).
- Physical-key (scan code) bindings. Keys follow the layout, as chords do.
- Sequences or modes in other apps (see [Quick terminal](quick-terminal.md) for the only global hotkey).
- Repeat counts (`3 ←`) and key-held repeat inside modes; holding an arrow repeats through normal key repeat only.
