# Quick terminal

Press one hotkey from any app and a terminal slides down over your screen; press it again and it slides away, with its shell still running. It's for the quick command you don't want to switch windows for.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## How it works

The quick terminal is a panel of its own, separate from the workspace window. It shows one **quick space**: an ordinary space with its own tabs and splits that isn't listed in the sidebar. Its sessions run in the broker like any other (FR-R07), so hiding the panel, closing the workspace window or quitting Trellis doesn't stop them (unless **Stop sessions when Trellis quits** is on, FR-R03).

The hotkey works while Trellis is running, including with the workspace window closed (it's hidden, MAC-04). It doesn't start Trellis.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-QT01 | Show and hide the quick terminal with a **global hotkey**, set in **Settings → Quick Terminal → Hotkey** (unbound by default) and registered with the system hotkey service (`RegisterEventHotKey`), which needs no Accessibility, Input Monitoring or other permission. The hotkey must include ⌘, ⌃ or ⌥ together with a key, and can't be a reserved chord (`ShortcutMap.reserved`) or a chord Trellis already uses. If the system refuses the hotkey because another app holds it, Settings says so and keeps the previous one. | Set ⌃\`: from Safari, ⌃\` shows the panel with the pane focused; ⌃\` again hides it and returns focus to Safari. No permission prompt appears, and **System Settings → Privacy & Security** lists Trellis under neither Accessibility nor Input Monitoring. Choosing a hotkey another app has registered shows "Another app is using ⌃\`" and the old hotkey still works. |
| FR-QT02 | **Window → Quick Terminal** and the command palette's **Toggle Quick Terminal** do the same from inside Trellis. The menu item shows the global hotkey as its key equivalent while one is set. | With no hotkey, the menu item still toggles the panel. |
| FR-QT03 | Slide the panel in from a chosen screen edge: **Top** (the default), **Bottom**, **Left** or **Right**, sized as a share of that screen's visible frame: 20–100 % along each side, defaults 100 % wide and 40 % tall for top and bottom (40 % wide and 100 % tall for left and right), centered on the edge. Dragging the panel's inner edge resizes it and saves the share. The terminal grid follows the panel's size; a size below 20 columns × 5 rows is refused like a split (FR-P02). | Choose Right at 30 %: the panel comes in from the right edge, a third of the screen wide, full height below the menu bar. Drag its left edge: the new share is used the next time. |
| FR-QT04 | Choose the screen: **Screen with the pointer** (the default), **Screen with the active window**, or **Main screen**. The frame is recomputed every time the panel shows, so display changes, Dock moves and resolution changes are picked up. If the saved screen no longer exists, the main screen is used. | With two displays and the pointer on the second, the hotkey shows the panel there. Unplug the second display while the panel is hidden: the next show is on the remaining display, with no part off screen. |
| FR-QT05 | Show over full-screen apps and on the current macOS Space. The panel joins all Spaces and can appear over a full-screen app's Space, above normal windows and below system UI (menu bar, Notification Center, screen saver). | With Xcode in full screen, the hotkey shows the panel over it; switching Spaces while it's visible keeps it on the Space you went to. |
| FR-QT06 | Hide on focus loss, optionally. **Hide when another app is active** (on by default) hides the panel when you click another app or window, or switch apps. With it off, the panel stays until the hotkey, **Hide**, or Escape twice within 0.5 s while no program has the mouse (Escape once still goes to the terminal). A **Pin** button in the panel's header keeps it shown regardless, until unpinned. | With the option on, clicking the desktop hides the panel. With it off, the panel stays while you use another app. Pressing Escape once in `vim` in the panel reaches `vim`. |
| FR-QT07 | Animate briefly and respect Reduce Motion. Showing and hiding slide over 0.18 s; with Reduce Motion on, the panel appears and disappears without sliding. Toggling the hotkey during the animation reverses it. | Press the hotkey twice quickly: the panel ends hidden. With Reduce Motion on, no slide is visible. |
| FR-QT08 | Give the quick space its own sessions, persisted and restored like any space. The first show creates it with one tab and a shell on the chosen machine (FR-QT09) in the default folder. It may hold tabs and splits, with the same keyboard actions as the workspace. Closing its last pane closes the quick space; the next show creates a new one. | Run `sleep 600` in the quick terminal, hide it, quit Trellis (default settings) and relaunch: the hotkey shows the same session running. With **Stop sessions when Trellis quits** on, it comes back stopped like other panes (FR-R01). |
| FR-QT09 | Run on **This Mac** (the default) or a saved host's remote workspace (FR-RW01), chosen in **Settings → Quick Terminal → Machine**. Changing the machine affects new quick spaces only; a running one is kept. A remote quick terminal that can't connect shows the connection console (FR-RW) in the panel. | Choose a saved host, close the quick space's last pane, show the panel: it opens a remote shell on that host. Disconnect the network: the panel shows the reconnect state, not an empty view. |
| FR-QT10 | Keep the quick space apart from the workspace. It isn't listed in the sidebar or the collapsed rail, isn't reached by Next/Previous Space, Go to Space or ⌘1–⌘9 in the workspace window, and its tabs aren't in the workspace tab bar. Its panes are in **Go to Pane** and **Go to Tab** under a **Quick Terminal** heading; choosing one shows the panel. Its agent and task badges count in the dock (FR-SB05) only while the panel is shown. Desktop notifications from it (FR-T08) say "Quick Terminal › <tab>", and clicking one shows the panel. | Run `printf '\e]9;done\a'` in a hidden quick terminal: the notification reads "Quick Terminal › Terminal"; clicking it shows the panel with that pane focused. The sidebar never lists the quick space. |
| FR-QT11 | Locking covers the panel too. While Trellis is locked (FR-LK01), the panel can show, but only with the lock screen over it (FR-LK02, FR-LK03); unlocking it (FR-LK04) unlocks Trellis. Locking while the panel is shown covers it at once. The idle screensaver (FR-SS) can start in a quick-terminal pane like any pane. | Lock Trellis, press the hotkey: the panel shows the lock screen and no pane content; keys reach nothing. Authenticate: both the panel and the workspace window unlock. |
| FR-QT12 | **Hide from screen sharing and screenshots** (off by default) excludes the panel from screen capture, recording and sharing (`NSWindow.sharingType = .none`); the setting's caption says it also hides the panel from your own screenshots. | With the option on, a screen recording taken while the panel is shown doesn't contain it. With it off, it does. |
| FR-QT13 | Keep it accessible. The panel is a window titled "Quick Terminal" for VoiceOver; showing it moves VoiceOver and keyboard focus to its focused pane, and hiding returns focus to the app that had it. The header's Pin, Hide and Settings buttons have labels and tooltips; pinned state is shown as a filled pin with "Pinned" text for VoiceOver, never by colour alone. All strings are localized (FR-LN). | With VoiceOver on, the hotkey announces "Quick Terminal, Terminal, focused". Tab moves through the header buttons; Pin reads "Pin, off" / "Pin, on". |
| FR-QT14 | Expose the quick space to automation like any space, marked as such. `space.list` and `space.get` report `quick: true` for it; `space.create` can't make one, and `space.reorder` refuses its ID with `-32602` naming `ids` (it isn't in the sidebar order). `space.focus` on it shows the panel. Grants with a `created` space scope never see it unless they created it, which they can't. | `space.list` from a Full control grant lists the quick space with `quick: true`. `space.reorder` with its ID is `-32602` naming `ids`. `space.focus` shows the panel. |

## Settings

**Settings → Quick Terminal** holds: Hotkey (unbound), Machine (This Mac), Edge (Top), Size (100 % × 40 %), Screen (Screen with the pointer), Hide when another app is active (on), Hide from screen sharing and screenshots (off). They are saved with the appearance settings and apply the next time the panel shows; a hotkey change applies at once.

## Persistence and privacy

- The quick space is saved in `workspace.json` with the other spaces, with a space `role: "quick"`. That is a new field, so it needs the next workspace schema version (5 today; [Floating panes](floating-panes.md) also needs a bump, and whichever ships second takes the number after; see [Persistence](../architecture/persistence.md#versions-and-migration)); a file from an older version has no quick space and loads unchanged. An older build opening the new version goes to read-only recovery as usual.
- At most one quick space exists. A second one in a hand-edited file is a validation error that sends the workspace to recovery, like any invalid file.
- The hotkey is stored as a chord in the keyboard settings; nothing typed is recorded.

## Security

- The hotkey is registered with `RegisterEventHotKey`, which delivers only that one key combination to Trellis. Trellis still installs no event tap or global event monitor and asks for no Accessibility or Input Monitoring permission (MAC-08).
- The panel never opens by itself: only the hotkey, the menu item, the palette, a notification click or `space.focus` show it.

## Contract changes

- [Keyboard, settings and accessibility](keyboard-accessibility.md#accessibility), "Trellis never requests Accessibility, event-tap or global-monitor permissions": add "The optional quick-terminal hotkey (FR-QT01) is registered with the system hotkey service, which needs none of them."
- [Keyboard, settings and accessibility](keyboard-accessibility.md#default-shortcuts), rule "Every configurable shortcut must include ⌘": the global hotkey may use ⌃ or ⌥ instead of ⌘ (FR-QT01), since it only acts while it's the registered system hotkey.
- [Product overview](../overview/product.md#vocabulary) and [Domain model](../architecture/domain-model.md): a space gains a `role` (`normal`, `quick`); the quick space is excluded from the sidebar order. The rule "The MVP has one terminal-bearing native window" gains the exception of the quick-terminal panel (not a second workspace window; MAC-13 stays deferred).
- [Persistence](../architecture/persistence.md#versions-and-migration): the next workspace schema version adds a space's `role`.
- FR-W01 (sidebar), FR-CP06 (Go to Space…), FR-T08 (notification subtitle): the quick space is excluded or labelled as above.
- [Methods](../api/methods.md#spaces): `quick` in the space view; `space.reorder` refuses it.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `QuickTerminalGeometryTests` (new, `TrellisCore`, pure) | `testTopEdgeDefaultFrame`, `testLeftAndRightEdgesUseWidthShare`, `testShareClampedToTwentyToHundred`, `testFrameFollowsVisibleFrameNotFullScreen`, `testMinimumGridIsEnforced`, `testScreenWithPointerChosen`, `testMissingScreenFallsBackToMain`, `testFrameNeverOffScreenAfterDisplayChange` | FR-QT03, FR-QT04 |
| `QuickTerminalSettingsTests` (new) | `testDefaults`, `testRoundTrip`, `testUnknownValuesReadAsDefaults`, `testHotkeyMustHaveModifierAndNotBeReserved`, `testHotkeyCannotDuplicateTrellisChord` | FR-QT01, FR-QT06, FR-QT12 |
| `QuickTerminalControllerTests` (new, `TrellisUI`, fake hotkey registrar and app-activation source) | `testHotkeyTogglesPanel`, `testMenuAndPaletteToggleWithoutHotkey`, `testMenuItemShowsHotkeyAsKeyEquivalent`, `testPanelJoinsAllSpacesAndFullScreenApps`, `testRegistrationFailureKeepsPreviousHotkey`, `testHideOnAppDeactivationWhenOptionOn`, `testStaysWhenOptionOffOrPinned`, `testSingleEscapeReachesTerminal`, `testDoubleEscapeHidesWhenOptionOff`, `testToggleDuringAnimationReverses`, `testReduceMotionSkipsSlide`, `testFocusReturnsToPreviousApp`, `testLockedPanelShowsLockScreenOnly`, `testSharingTypeFollowsSetting` | FR-QT01, FR-QT02, FR-QT05–FR-QT07, FR-QT11–FR-QT13 |
| `WorkspaceStoreTests` | `testQuickSpaceCreatedOnFirstShow`, `testOnlyOneQuickSpace`, `testQuickSpaceExcludedFromSpaceOrderAndCycling`, `testClosingLastQuickPaneRemovesQuickSpace`, `testQuickSpaceUsesChosenMachine` | FR-QT08–FR-QT10 |
| `WorkspacePersistenceTests` | `testQuickSpaceRoleRoundTrips`, `testOlderSchemaLoadsWithoutQuickSpace`, `testSecondQuickSpaceGoesToRecovery` | Persistence |
| `CommandPaletteTests` | `testQuickPanesListedUnderQuickTerminalHeading`, `testGoToSpaceExcludesQuickSpace` | FR-QT10 |
| `DesktopNotificationTests` | `testQuickTerminalNotificationSubtitle`, `testClickShowsPanelAndFocusesPane` | FR-QT10 |
| `AutomationV2ResourceTests` | `testSpaceListMarksQuickSpace`, `testSpaceReorderRefusesQuickSpace`, `testSpaceFocusShowsPanel` | FR-QT14 |
| `SessionAdoptionTests` | `testQuickSpaceSessionReattachesAfterRelaunch` | FR-QT08 |
| `LocalizationTests` | existing key check | FR-QT13 |

## Manual checks

- The hotkey from other apps, over a full-screen app, across macOS Spaces and on two displays (one non-Retina): **pending**.
- No Accessibility or Input Monitoring entry appears in System Settings on a clean Mac: **pending**.
- Screen recording and screen sharing with **Hide from screen sharing** on and off: **pending**.
- VoiceOver focus moving into and out of the panel: **pending**.
- A remote quick terminal across sleep, wake and network changes: **pending**.

## Not included

- Starting Trellis from the hotkey, a menu-bar-only mode or a login item (MAC-08 keeps the broker and app as user processes started by you).
- More than one quick terminal, or one per display.
- Showing the quick terminal over the login window or the system lock screen.
