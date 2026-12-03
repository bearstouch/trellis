# Rearranging panes and tabs

Reorganize a workspace without restarting anything: swap a pane with its neighbor, move a pane into its own tab or into another tab, move a tab to another space, even out split sizes, and choose which side a new split opens on. Running programs keep running through every move.

**Status: proposed (draft), not implemented.** All requirements here are P1, except FR-MV11 (dragging pane headers), which is P2.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-MV01 | **Swap Pane Left/Right/Up/Down** (⌃⌘ + arrow, rebindable, later defaults; new `ShortcutAction.swapLeft`…`swapDown` in the Pane group) exchanges the focused pane with its neighbor on that side, chosen as Focus Left/Right/Up/Down chooses it (FR-P04). The two leaves trade places in the split tree; the tree's shape, branch IDs and ratios don't change. Focus stays on the moved pane. No neighbor on that side does nothing and shows no error. | Tab A│B with A focused at 0.3: Swap Pane Right gives B│A at 0.3, A focused, both sessions still running with the same PIDs. In a one-pane tab the command is disabled. |
| FR-MV02 | **Move Pane to New Tab** takes the focused pane out of its tree (its parent branch collapses as on close, FR-P03) and opens it as the only pane of a new tab right after the current tab, in the same space, then focuses it. The tab's title is the pane's title or automatic title. It is disabled for a tab's only pane. | Tab *Build* with A│B: Move Pane to New Tab on B leaves *Build* with A filling it and a new tab after *Build* holding B, running. |
| FR-MV03 | **Move Pane to Tab…** opens a command palette scope listing every other tab the pane can go to (FR-MV07), grouped by space. Choosing one splits that tab's active pane along its longer side (FR-MV09) and puts the moved pane second, focused, with ratio 0.5. If the split wouldn't fit (FR-P02 sizes, 16 levels, the target tab's canvas), nothing changes and an error names the reason. Moving a tab's last pane closes the now-empty tab; if that empties its space, the space closes too (FR-P03). | Move B from *Build* to *Logs* (one pane C): *Logs* shows C│B, *Build* shows only A. Move the only pane of a space's only tab: the pane arrives, and the old space is gone. Move into a tab already split to the minimum: an error says the pane wouldn't fit, and both tabs are unchanged. |
| FR-MV04 | **Move Tab to Space…** opens a palette scope listing the other spaces the tab can go to (FR-MV07); the tab moves to the end of that space's tab bar and is selected there, with all its panes, ratios and sessions. Moving a space's last tab closes the now-empty space. Dragging a tab from the tab bar onto a space in the sidebar (expanded or collapsed) does the same, with the accent bar on the space as in FR-W07. | Drag tab *Logs* from space *api* onto space *ops*: *Logs* is the last tab of *ops*, selected, its program still running. Drag the only tab of a space onto another: the source space closes. |
| FR-MV05 | **Balance Splits** (Pane menu, unbound by default) sets every ratio in the focused pane's tab so that panes side by side on the same axis get equal shares: a branch's ratio is the first child's span along the branch's axis over the total span, where a leaf spans 1, a branch on the same axis spans the sum of its children, and a branch on the other axis spans the largest of its children. Ratios are clamped to 0.1–0.9; if the result would break the 20-column by 5-row minimum, the ratios closest to it are kept as they were. | Tab A│(B│C) with ratios 0.5 and 0.5: Balance Splits gives 0.333… and 0.5, so A, B and C are equally wide. A│(B over C): 0.5 and 0.5 stay. Run it twice: the second run changes nothing (no revision bump). |
| FR-MV06 | **Split Left/Right, New Pane on Left** and **Split Top/Bottom, New Pane on Top** (Pane menu, unbound by default) split like FR-P01 but put the new pane first; the ratio is still the first child's share, 0.5. **Split Best Fit** (unbound by default) splits along the focused pane's longer side in points (left/right when its width is at least its height, otherwise top/bottom); if that side lacks room but the other has it, it splits along the other; if neither, it fails as Split does today. | A, New Pane on Left: N│A with N focused, in A's folder (FR-SI03). A wide pane, Split Best Fit: left/right; a tall one: top/bottom. |
| FR-MV07 | Moves keep each pane on its own machine. A local pane (a shell, a process, an agent, or an SSH host pane, all of which run on this Mac) can move to any tab of a local space. A pane of a remote workspace can move only to tabs of a remote workspace on the same host (FR-RW). Targets that break this are not listed, and the API refuses them with `INVALID_STATE` (`details.state: "machineMismatch"`). | From a remote workspace on *db1*, **Move Pane to Tab…** lists only *db1* tabs. Dragging a local tab onto a remote space shows no drop bar and changes nothing. |
| FR-MV08 | Every move goes through `WorkspaceCommandService` as one command (`swapPanes`, `movePane`, `moveTab`, `balanceSplits`, and `splitPane` with a `side`), validated before commit: the result satisfies every tree invariant (ratios 0.1–0.9, 20×5 minimum, 16 levels, 100 panes, the active pane inside its tab) or the command throws and the workspace is unchanged. Moves never stop, start, restart or signal a session; pane, tab, space and session IDs stay the same; output keeps arriving in the moved pane; its terminal is resized to its new frame (`TIOCSWINSZ`). While the tab involved has a maximized pane, swap, move and the new splits are refused (`INVALID_STATE`), as `pane.split` is. | A failed move into a full tab leaves both tabs byte-for-byte equal in `workspace.get`. During `seq 1 10000000`, moving the pane to a new tab loses no line. After any move, `pane.get` shows the same pane and session IDs. |
| FR-MV09 | Project roles (FR-W08). A pane or tab that leaves a project space for another space, or a tab created by Move Pane to New Tab, is temporary there. A project tab moved within its own space stays a project tab. A tab moved into a project space is temporary. A moved pane keeps no project key of its own. Moves never change the project. | Move project tab *API* to another space: it reads in italics there. Re-launch the project: *API* is added back to the project space (FR-PL08), and the moved copy stays where it is, temporary. |
| FR-MV10 | Accessibility and localization: the new menu items, palette scopes and errors are in `L()` and every localization table (FR-LN). VoiceOver announces the result ("Pane moved to tab Logs", "Splits balanced"). The tab drag onto a space offers VoiceOver a **Move to Space…** action on each tab. Drop bars follow FR-W07, static under Reduce Motion. | VoiceOver on a tab offers **Move to Space…** and reads the announcement after the move. `scripts/localization-keys.py --check` prints nothing. |
| FR-MV11 (P2) | Drag a pane by its header onto another pane (an edge highlight shows the side: drop splits that pane on that side) or onto a tab in the tab bar (moves it there, as FR-MV03). Escape or a drop elsewhere cancels. The same rules as FR-MV03, FR-MV07 and FR-MV08 apply. | Drag B's header onto the left edge of C: B sits left of C. Drop on the tab bar's empty area: nothing changes. |

## API and CLI

New protocol-2 methods, declared in `MethodCatalogV2+Core.swift` beside `pane.split` (so MCP tools and CLI help follow), all **workspace.write** and subject to the grant's space scope: a target outside the scope is `NOT_FOUND`, as is a source. With a `created` space scope, both spaces must be ones the grant created.

| Method | Params | Result | Caps |
| --- | --- | --- | --- |
| `pane.swap` | `id`, `direction` `left`/`right`/`up`/`down` | `pane`, `tab` | workspace.write |
| `pane.move` | `id`, and exactly one of `tabId` (split that tab's active pane, best fit) or `newTab: {spaceId?, index?}` | `pane`, `tab` (destination), `deleted?` (the source tab or space if it closed) | workspace.write |
| `tab.move` | `id`, `spaceId`, `index?` | `tab`, `deleted?` (the source space if it closed) | workspace.write |
| `tab.balance` | `id` | `tab` | workspace.write |
| `pane.split` (extended) | adds `side?` `after` (default) / `before`, and `axis` may be `auto` (best fit) | as today | as today |

- `expectedRevision` is the pane's for `pane.swap` and `pane.move`, the tab's for `tab.move` and `tab.balance`, as for `pane.resize` and `tab.update`.
- No neighbor is `INVALID_STATE` with `details.state: "noNeighbor"` (as `pane.focus`); a tab's only pane for `newTab` is `details.state: "onlyPane"`; no room is `details.state: "tooSmall"`; a maximized pane is `details.state: "maximized"`; the 100-pane limit doesn't apply (no pane is created).
- Events: `pane.moved` and `tab.moved` (workspace topic), with `fromTabId`/`tabId` or `fromSpaceId`/`spaceId`, plus `tab.layoutChanged` for each tab whose tree changed and `tab.deleted`/`space.deleted` for a container that closed. A grant that can see only the source space gets `pane.deleted` or `tab.deleted` instead; one that sees only the destination gets `pane.created` or `tab.created`. Events never carry output.
- CLI: `trellis pane swap --pane P --direction left|right|up|down`, `trellis pane move --pane P (--tab T | --new-tab [--space S] [--index N])`, `trellis tab move --tab T --space S [--index N]`, `trellis tab balance --tab T`, and `trellis pane split … --side before` and `--axis auto`.

## Persistence and privacy

Moves change only the saved workspace structure (`workspace.json`, schema unchanged): which tab a pane belongs to, which space a tab belongs to, and the tree. Nothing about output or input is saved.

## Contract changes

- **FR-W07**: "Dropping a tab … on a space … changes nothing" becomes: dropping a tab on a space moves it there (FR-MV04). Dropping text from another app still changes nothing. `TabDragReorderTests.testDropOnItselfUnknownOrOtherSpaceTabChangesNothing` keeps its name and behaviour (it covers a tab dropped on another space's *tab*, which still changes nothing); the drop on a sidebar space gets its own tests.
- **[Roadmap](../project/roadmap.md)**: "dragging tabs between spaces" (P1, product scope) is specified here.
- **[Methods](../api/methods.md)**: add the methods above; `pane.split` gains `side` and `axis: auto`.
- **[Events](../api/events.md)**: add `pane.moved` and `tab.moved` to the workspace topic.
- [Keyboard and accessibility](keyboard-accessibility.md#default-shortcuts): add Swap Pane ⌃⌘ + arrow; the rest start unbound.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `PaneArrangementTests` (new, TrellisCoreTests; pure `PaneLayout` operations) | `testSwapExchangesLeavesKeepingShapeAndRatios`, `testSwapPicksNeighborLikeFocusDirection`, `testMoveOutCollapsesParentBranch`, `testInsertBestFitPutsMovedPaneSecond`, `testBalanceGivesEqualSharesAlongAxis`, `testBalanceIsIdempotent`, `testBalanceKeepsRatiosThatWouldBreakMinimum`, `testSplitBeforePutsNewPaneFirst`, `testBestFitChoosesLongerSideThenFallsBack` | FR-MV01, FR-MV02, FR-MV03, FR-MV05, FR-MV06 |
| `WorkspaceStoreTests` | `testMovePaneToNewTabKeepsIDsAndSessions`, `testMovePaneToTabClosesEmptyTabAndSpace`, `testMoveTabToSpaceClosesEmptySpace`, `testFailedMoveLeavesWorkspaceUnchanged`, `testMoveRefusedAcrossMachines`, `testMoveRefusedWhileMaximized`, `testMovesNeverChangeSessionState`, `testBalanceUnchangedDoesNotBumpRevision` | FR-MV02–FR-MV05, FR-MV07, FR-MV08 |
| `SpaceProjectLinkTests` (TrellisUITests) | `testTabMovedOutOfProjectSpaceIsTemporary`, `testProjectTabMovedWithinSpaceStaysProjectTab`, `testPaneMovedToNewTabIsTemporary` | FR-MV09 |
| `SplitManagementTests` (TrellisUITests) | `testSwapCommandKeepsFocusOnMovedPane`, `testSplitNewPaneOnLeftStartsInSameFolder`, `testMovedPaneTerminalIsResized` | FR-MV01, FR-MV06, FR-MV08 |
| `PaneHeaderDragTests` (new, TrellisUITests; P2) | `testHeaderDropOnPaneEdgeSplitsOnThatSide`, `testHeaderDropOnTabMovesPane`, `testHeaderDropElsewhereOrEscapeChangesNothing` | FR-MV11 |
| `TabDragReorderTests` | `testDropTabOnOtherSpaceMovesIt`, `testDropTabOnRemoteSpaceFromLocalChangesNothing`, `testDropTextOnSpaceStillChangesNothing` | FR-MV04, FR-MV07 |
| `AutomationV2ResourceTests` | `testPaneSwapAndMoveKeepIDs`, `testTabMoveAndBalance`, `testPaneSplitSideBeforeAndAxisAuto`, `testMoveErrorsCarryDetailsState`, `testMoveOutOfScopeIsNotFound` | API |
| `AutomationV2EventTests` | `testPaneMovedAndTabMovedEvents`, `testScopedGrantSeesDeletedOrCreatedForMove` | API |
| `CatalogV2Tests` | `testArrangementMethodsDeclaredWithWorkspaceWrite` | API |
| `CLITests` / `CLIHelpTests` | `testPaneMoveRequiresExactlyOneTarget`, `testTabMoveAndBalanceParams`, `testHelpListsArrangementCommands` | CLI |
| `KeyboardShortcutTests` | `testSwapPaneDefaultsAreLaterDefaults` | FR-MV01 |
| `LocalizationTests` | existing key check covers the new strings | FR-MV10 |

## Manual checks

- Moving a pane running `vim`, `htop` and Claude Code between tabs and spaces: the program redraws at the new size: **pending**.
- VoiceOver **Move to Space…** action and announcements: **pending**.
- ⌃⌘ + arrow against system and input-method shortcuts on a clean Mac: **pending**.

## Not included

- Moving panes or tabs between native windows (needs multiple native windows, MAC-13).
- Rotating a split's axis, and swapping whole subtrees.
- Moving a pane between a local space and a remote workspace.
- Undoing a move (see [Reopen closed panes and tabs](undo-close.md) for closes only).
