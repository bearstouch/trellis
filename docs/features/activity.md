# Activity

When many panes work at once, the **Activity** view answers one question: what needs me now? It lists every pane in every space that needs you, is working, failed or has finished, grouped by state, and one click takes you there. The Dock icon shows how many need you, even while Trellis is in the background.

**Status: proposed (draft), not implemented.** All requirements here are P1. Activity is a view of the [right sidebar](sidebar.md); read that page and [Coding agents](agents.md) first.

## What counts

Activity shows the signals Trellis already has. It adds no new detection.

| Group | A pane is listed when | Reason shown |
| --- | --- | --- |
| **Needs you** | An agent needs input (FR-AG10); a program is `blocked` ([Program status](program-status.md), FR-PS05); a password prompt or an unseen bell or notification is waiting (FR-T06) | "Needs you", "Needs approval", "Question", "Sign-in needed", "Password", "Input" |
| **Error** | An agent reported error (FR-AG10); a program reported `error` (FR-PS05); a command watched by FR-SI08 finished out of view with a non-zero exit; a progress report is in error (FR-T09) | "Error", "Exit 2" |
| **Working** | An agent is working (FR-AG10); a program is `working` (FR-PS05); a progress report is active (FR-T09) | "Working", "40%" |
| **Done** | An agent finished its turn out of view (FR-AG10 Done); a program reported `done` (FR-PS05); a command watched by FR-SI08 finished out of view with exit 0 | "Done", "Finished" |

A pane appears once, in its most urgent group, in this order: Needs you, Error, Working, Done. The busy bar alone (FR-T05) doesn't list a pane: output is not a state.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-AI01 | Add **Activity** to the right sidebar's dock, above Files, with a tooltip, a menu item (**View → Show Activity**), a palette command and a rebindable shortcut, **⌥⌘I** by default. Like other later defaults it starts unbound when you had already assigned ⌥⌘I. Showing and hiding follow FR-SB02 and FR-SB03 (one shared sidebar, one width). Unlike the other views, Activity applies to every pane kind (local, remote workspace and SSH panes), so it is never dimmed (FR-SB04). | ⌥⌘I shows Activity; again hides it and returns focus to the terminal. In an SSH pane the icon isn't dimmed. A shortcut you had bound to ⌥⌘I keeps it. |
| FR-AI02 | List panes across every space under the four group headings, each with a count, in the order Needs you, Error, Working, Done; an empty group is hidden. Within a group, rows are ordered by when the pane entered that state, newest first. A row shows the source's icon (the agent's, else the program's `app` initial in a monogram, else the terminal icon), the tab's title, "Space › Tab" (the pane's title too when its tab has several panes), the machine (**this Mac** or the host's name, as FR-AG16), the reason in words from the table above, and how long ago it changed ("2 min ago"). The list updates live. | With an agent needing input in space A, a build at 40% in space B and a finished test run in space C, the view shows three groups with one row each, reasons "Needs you", "40%" and "Done". Finishing the build moves its row to Done. |
| FR-AI03 | Choosing a row shows that pane: it selects its space and tab, restores a maximized tab if the pane is hidden behind another one, focuses the pane and marks the row seen. Return on a selected row does the same; arrow keys move the selection. Focus stays in the list until a row is chosen. | Click the Done row in space C: space C and its tab are selected, the pane has keyboard focus, and the row leaves the list. |
| FR-AI04 | Track **seen**. Needs you and Working rows reflect live state: they leave the list only when the state ends. Error and Done rows stay until the pane is seen (shown and focused while Trellis is the key window, the same rule as FR-AG10's Done), until **Clear** on the row, or until the pane reports a newer state. **Clear All Done** removes every Done row; **Mark All as Seen** clears every Error and Done row. Neither changes the pane or its tab. | Finish a command out of view: Done appears. Show the pane: Done goes. Finish two more, then **Clear All Done**: both go, and the tabs still read as before. A Needs you row has no **Clear**. |
| FR-AI05 | Badge the dock's Activity icon with the number of Needs you rows (FR-SB05 style: a number, read by VoiceOver as "3 need you"), and hide the badge at zero. | Two agents needing input show "2" on the icon; answering one shows "1". |
| FR-AI06 | Badge the app's Dock icon (`NSDockTile.badgeLabel`) with a count chosen in **Settings → Sessions → Dock icon badge**: **Off**, **Needs you** (the default), **Needs you and errors**, or **Everything unseen** (Needs you, Error and Done). The badge is the number, or nothing at zero; it updates within a second of a change and is removed when Trellis quits. The choice is saved with the appearance settings; a saved value this build doesn't know reads as the default. | With the default, an agent needing input in a background space shows "1" on the Dock icon while another app is in front; answering it removes the badge. With **Everything unseen**, a finished command adds one. With **Off**, nothing shows. |
| FR-AI07 | Offer sounds, off by default: **Settings → Sessions → Activity sounds**: **Off**, **When something needs you**, **When something needs you or finishes**. A sound plays only with a desktop notification that FR-T08, FR-SI08, FR-AG14 or FR-PS07 would post anyway (so the same out-of-view rule, rate limit and setting apply), as that notification's sound, so macOS Focus and notification settings silence it too. With **Desktop notifications** off, no sound plays. | With **When something needs you**, an agent needing input while Trellis is in the background posts a notification with a sound; a finished command posts one without. With Focus on, nothing is heard. |
| FR-AI08 | Keep nothing. The list, seen marks and badge counts are runtime only: never persisted, journaled or logged. After a relaunch the list rebuilds from live state (agent state a kept session's broker reports, FR-AG08), so Needs you and Working come back and Done and Error don't. | Quit with a Done row and relaunch: it isn't there. An agent still waiting in a kept session shows under Needs you. |
| FR-AI09 | Keep the list bounded: at most 200 rows; past that, the oldest Done rows go first, then the oldest Error rows. Needs you and Working rows are never dropped, and the workspace's 100-pane limit bounds them. Updates for one pane are coalesced to at most one every 250 ms, except a change of group, which shows at once. | A script that flips 50 panes between working and done 20 times a second keeps the list responsive and ends with the final states. |
| FR-AI10 | Make it accessible and localized. Each group heading is a heading for VoiceOver with its count ("Needs you, 2 items"); each row reads "<tab>, <space>, <reason>, <machine>, <time>" and offers **Show**, **Clear** (where it applies) actions. Group and state are words and symbols, never color alone; no animation runs in the list, and with Reduce Motion on nothing moves. Every string uses `L()` and is in every localization table (FR-LN). | A VoiceOver walk reads every heading and row with its reason; `scripts/localization-keys.py --check` reports nothing missing. |

## Relation to other views

- The **Agents** view's Running list (FR-AG16) still lists every agent, whatever its state; Activity lists only panes with something to report, agents and everything else. Neither replaces the other.
- The dock's Agents badge (FR-SB05) keeps counting agents that need you; the Activity badge counts every source.
- The collapsed sidebar's hover card (FR-W06) and the tab capsules keep their own cues; Activity reads the same state, so all of them agree.
- Clearing a row (FR-AI04) only hides it from Activity. It doesn't mark the tab's Done as seen; showing the pane does.

## Settings

| Setting | Default | Choices | Where |
| --- | --- | --- | --- |
| Dock icon badge | Needs you | Off, Needs you, Needs you and errors, Everything unseen | Settings → Sessions |
| Activity sounds | Off | Off, When something needs you, When something needs you or finishes | Settings → Sessions |
| Toggle Activity shortcut | ⌥⌘I | Any shortcut with ⌘ | Settings → Keyboard |

Both settings apply at once, like the desktop notification toggle, and are saved with the appearance settings.

## Persistence and privacy

Nothing is persisted (FR-AI08). Rows show titles and reasons that the tab already shows; a program's `title` and `msg` (FR-PS05) appear only in the row's tooltip, under the same text cleaning as notifications.

## Contract changes

- **FR-SB01 / FR-SB07** (sidebar.md): the dock gains Activity, above Files, with its shortcut.
- **FR-SB04** (sidebar.md): Activity applies to SSH panes too.
- **FR-SB05** (sidebar.md): the Activity icon's badge.
- **Default shortcuts** (keyboard-accessibility.md): ⌥⌘I, Toggle Activity, yielding like other later defaults.
- **FR-T08** (workspace.md): notifications may carry a sound when FR-AI07 is on.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `ActivityModelTests` (new, TrellisCoreTests) | `testPaneListedOnceInMostUrgentGroup`, `testGroupOrderNeedsYouErrorWorkingDone`, `testBusyBarAloneNotListed`, `testRowsNewestFirstWithinGroup`, `testReasonWordsPerSource`, `testFailedLongCommandIsErrorAndSuccessIsDone`, `testCapAt200DropsOldestDoneThenError`, `testNeedsYouAndWorkingNeverDropped`, `testCoalescesPerPaneWithin250ms` (injected clock) | FR-AI02, FR-AI09 |
| `ActivitySeenTests` (new, TrellisCoreTests) | `testDoneClearedWhenPaneSeen`, `testClearRowLeavesTabUnchanged`, `testClearAllDone`, `testMarkAllSeenClearsErrorAndDone`, `testNeedsYouCannotBeCleared`, `testNewerStateReplacesRow` | FR-AI04 |
| `RightSidebarTests` (TrellisUITests) | `testActivityViewToggles`, `testActivityNotDimmedForSSHPane`, `testActivityBadgeCountsNeedsYou`, `testChoosingRowFocusesPaneAndRestoresMaximize` | FR-AI01, FR-AI03, FR-AI05 |
| `DockBadgeTests` (new, TrellisUITests) | `testDefaultBadgeCountsNeedsYou`, `testNeedsYouAndErrorsChoice`, `testEverythingUnseenChoice`, `testOffShowsNothing`, `testBadgeRemovedAtZero`, `testUnknownSavedChoiceReadsDefault` (injected dock tile) | FR-AI06 |
| `DesktopNotificationTests` (TrellisUITests) | `testActivitySoundOnlyWithNotification`, `testSoundOffByDefault`, `testNoSoundWithNotificationsOff` | FR-AI07 |
| `AppearanceSettingsTests` (TrellisCoreTests) | `testDockBadgeAndActivitySoundsRoundTrip`, `testSettingsWithoutNewKeysLoadDefaults` | FR-AI06, FR-AI07 |
| `KeyboardShortcutTests` (TrellisCoreTests) | `testToggleActivityDefaultIsOptionCommandI`, `testToggleActivityYieldsToSavedChord` | FR-AI01 |
| `ActivityRelaunchTests` (new, TrellisUITests) | `testRelaunchRebuildsFromKeptAgentState`, `testNothingPersisted` | FR-AI08 |
| `KeyboardAccessibilityTests` / `LocalizationTests` | `testActivityRowsAndHeadingsHaveLabels`, existing key check | FR-AI10 |

## Manual checks

- A VoiceOver walk of the Activity view, its headings, rows and actions: **pending**.
- The Dock badge with Trellis in the background and with Focus on: **pending**.
- Sounds under each choice, and silenced by Focus: **pending**.

## Not included

- A per-record view of program status (one row per pane only).
- History of past states; rows end when their state ends or is cleared.
- An API method for the list: automation already reads the same state from `pane.get`, `agent.runs` and the `attention` and `agent` events.
- Custom sounds per state.
