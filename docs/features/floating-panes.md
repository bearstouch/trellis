# Floating panes

Float a pane above a tab's splits when you want it close at hand without reshaping your layout: a log tail, a REPL, a quick shell. Drag it where you like, tuck it into a corner, or dock it back into the splits.

**Status: proposed (draft), not implemented.** All requirements here are P2.

## Model

Today a tab holds one binary split tree (`PaneLayout`) and its active pane. With this feature a tab holds:

- `root`: the split tree, unchanged. It is the tab's **tiled** area and always has at least one pane.
- `floating`: an ordered list of floating panes, back to front. Each entry has the pane ID, a frame and a `minimized` flag.

A floating pane is an ordinary `WorkspacePane` with one session; only where it is drawn differs. Its frame is stored as fractions of the tab's canvas (`x`, `y`, `width`, `height`, each 0–1), so it keeps its place when the window or sidebars resize.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-FP01 | **Pane → New Floating Pane** opens a shell in a floating pane over the focused tab, in the focused pane's folder and on its machine (as a split does), centered, 60 % × 50 % of the canvas, and focuses it. | In a local tab after `cd ~/src`, New Floating Pane shows a pane over the splits whose shell starts in `~/src`. In a remote workspace tab, it is a remote shell on the same host. |
| FR-FP02 | **Pane → Float Pane** moves the focused tiled pane out of the tree into a floating pane, keeping its session, process and IDs; its parent split collapses as when a pane closes (FR-P03). Floating a tab's only tiled pane is refused ("A tab keeps at least one tiled pane"). | Float the right pane of a two-pane tab running `top`: the left pane fills the tab, `top` keeps running in the floating pane with the same session ID, and the pane ID is unchanged. With one tiled pane, the menu item is disabled with that tooltip. |
| FR-FP03 | **Pane → Dock Pane** puts the focused floating pane back into the tree as a split of the tiled pane that was last focused, on the side its center is closest to (left/right when its center is further sideways than up or down, else top/bottom), at ratio 0.5, keeping its session and IDs. Docking is refused if it would break a split minimum (FR-P02) or the 16-level depth, with the existing messages. | A floating pane over the right half docks as a left/right split with the new pane on the right. With the tree already 16 levels deep, Dock Pane says why and the pane stays floating. |
| FR-FP04 | Move and resize a floating pane with the pointer (dragging its header moves it, dragging an edge or corner resizes) and the keyboard (**Move Divider** actions, ⌥⇧⌘ + arrow, move the focused floating pane by 2 % of the canvas; new **Resize Floating Pane Left/Right/Up/Down** actions, unbound by default, resize it by the same step). It stays inside the canvas and at least 20 columns × 5 rows, and its frame is saved when the drag ends. | Drag a floating pane past the window's edge: it stops at the edge. Shrink it: it stops at 20 × 5. ⌥⇧⌘→ moves the focused floating pane right. |
| FR-FP05 | Minimize and restore. **Minimize Floating Pane** (and the header's minimize button) hides it to a chip in a corner of the canvas: **Bottom right** by default, set in **Settings → Appearance → Minimized floating panes**. The chip shows the pane's title and status words (exit code, Input, progress), like the tab hover card (FR-W06). Clicking the chip or its keyboard action restores the pane where it was. **Minimize All Floating Panes** toggles all of the tab's floating panes. | Minimize a pane running `sleep 60; printf '\a'`: its chip shows the title; after the bell, the chip shows "Input" with a symbol. Click the chip: the pane is back at its old frame. |
| FR-FP06 | Stack and focus. Clicking or focusing a floating pane brings it to the front. **Focus Next Floating Pane** and **Focus Previous Floating Pane** cycle through the tab's visible floating panes, then back to the last focused tiled pane. Directional focus (⌥⌘ + arrow) moves among tiled panes only. The focused floating pane is marked like a focused split (FR-P05): a focus line on its header and a semibold title, plus a shadow and border on every floating pane, so it never relies on colour alone. | With two floating panes, Focus Next cycles A → B → the tiled pane. ⌥⌘← from a floating pane focuses the tiled pane to the left of the last focused tiled pane. |
| FR-FP07 | Interaction with the rest of the tab. Maximizing a tiled pane (FR-P04) keeps floating panes on top; maximizing a floating pane fills the canvas until restored. Splitting a floating pane is refused ("Dock the pane to split it"). Floating panes don't take part in the tiled panes' 18 % dim (FR-P05) but are dimmed the same way when not focused. Switching tabs or spaces hides a tab's floating panes with it, and they come back as they were. | Maximize a tiled pane: the floating pane stays above it. ⌘D in a floating pane shows the message and changes nothing. Switch tabs and back: positions and stacking are unchanged. |
| FR-FP08 | Limits. A tab holds at most 8 floating panes, and they count toward the workspace's 100-pane limit. A failing operation leaves the workspace exactly as it was. | A ninth New Floating Pane is refused with "A tab holds at most 8 floating panes". At 100 panes, New Floating Pane is refused with the existing limit message. |
| FR-FP09 | Closing. Closing a floating pane follows the running-pane rules (FR-T03, confirmation and graceful termination). Closing a tab closes its floating panes too and the confirmation counts them. A floating pane is never the reason a tab stays open: closing the last tiled pane closes the tab, after confirming every running pane in it, floating ones included. | Close the last tiled pane while a floating pane runs `vim`: one confirmation lists both panes; accepting closes the tab. |
| FR-FP10 | Persist floating panes with the workspace and restore them stopped or adopted like any pane (FR-R01, FR-R03): same frames, stacking order and minimized state. The workspace file gains each tab's `floating` list, which needs the next workspace schema version (5 today; [Quick terminal](quick-terminal.md) also needs a bump, and whichever ships second takes the number after). A file from an older version loads with no floating panes. A file whose floating entries are invalid (unknown pane, a pane both tiled and floating, frame outside 0–1, too many) fails validation and goes to recovery, never silently dropped. A workspace without floating panes is still saved in the earlier version, so an older Trellis opens it (as agent panes did with schema 3, FR-AG05). | Relaunch with a minimized floating pane running `sleep 600` (broker on): it returns minimized, running. A file with a floating frame `width: 1.5` opens in recovery. A workspace with no floating panes saved by this build opens in the previous release without recovery. |
| FR-FP11 | Accessibility. VoiceOver reads tiled panes first, in tree order, then floating panes front to back, each with "floating" in its label ("Terminal Logs, floating, focused"); minimized chips are buttons named "Restore <title>" with their status. Every action is in the **Pane** menu, the palette and Settings → Keyboard, so nothing needs the pointer. Showing, hiding and minimizing use a short fade that Reduce Motion removes. All strings are localized (FR-LN). | With VoiceOver, navigate the tab: the floating pane comes after the tiled ones and says "floating". The chip reads "Restore Logs, Input". With Reduce Motion on, minimize has no animation. |
| FR-FP12 | Automation. `pane.get` and `pane.list` report each pane's `placement`: `tiled`, or `floating` with `frame` and `minimized`. `pane.float {id, floating: true\|false, frame?, minimized?}` floats, docks, moves or minimizes a pane under the same rules (FR-FP02–FR-FP05, FR-FP08), with workspace.write. `pane.split` on a floating pane is `INVALID_STATE` with `details.state: "floating"`. `pane.focus` with a `direction` from a floating pane behaves as FR-FP06. | `pane.float {id, floating: true}` on the only tiled pane is `INVALID_STATE` with `details.state: "lastTiled"`; on a tiled pane of two it returns the pane with `placement.kind: "floating"`. Over the limits it is `LIMIT_EXCEEDED`. |
| FR-FP13 | Layouts. `tab.get`'s `layout` and `layout.export` include a tab's `floating` list (`{key, title?, launch, agent?, frame, minimized?}` nodes) only when it has one, which makes the exported document version 4; a document without floating panes is still exported as version 3. `layout.validate`, `layout.plan` and `layout.apply` accept version 4 and versions 1–3 as before; matching by `key` covers floating panes, and a pane that moves between tiled and floating is a move, not a replace. | Export a tab with one floating pane: `"version": 4` and a `floating` array. Apply it twice: the second plan is empty. Export a tab with none: `"version": 3`, with the same members as today's export (keys are fresh on every export, so the bytes differ). |

## Contract changes

- [Domain model](../architecture/domain-model.md): `WorkspaceTab` gains `floating: [FloatingPane]` (`paneID`, `frame`, `minimized`), back to front. The structural rule "a tab has at least one pane" becomes "a tab has at least one tiled pane"; the 100-pane limit counts floating panes.
- [Persistence](../architecture/persistence.md#versions-and-migration): the next workspace schema version adds `floating`, written only when a tab has one (FR-FP10).
- [Declarative layouts](../api/layouts.md): layout version 4 adds `floating` per tab; version 3 stays the export format when no tab floats (FR-FP13).
- [Methods](../api/methods.md#panes): `placement` in the pane view; new method `pane.float`; `pane.split` refuses floating panes.
- FR-P03 (collapsing on close), FR-P04 (maximize), FR-P05 (focus marks), FR-T03 (close confirmation): extended as above.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `WorkspaceStoreTests` | `testNewFloatingPaneInheritsFolderAndMachine`, `testFloatPaneKeepsSessionAndIDs`, `testFloatCollapsesParentSplit`, `testFloatingLastTiledPaneIsRefused`, `testDockSplitsLastFocusedTiledPaneOnNearestSide`, `testDockRefusedAtDepthOrMinimumLeavesStateUnchanged`, `testFrameClampedToCanvasAndMinimum`, `testFrontmostOrderUpdatesOnFocus`, `testFloatingLimitPerTab`, `testFloatingPanesCountTowardWorkspaceLimit`, `testSplitOfFloatingPaneIsRefused`, `testClosingLastTiledPaneClosesTabWithFloatingPanes`, `testValidateRejectsPaneBothTiledAndFloating` | FR-FP01–FR-FP04, FR-FP06–FR-FP09 |
| `SessionClosureTests` | `testTabCloseConfirmationCountsFloatingPanes` | FR-FP09 |
| `WorkspacePersistenceTests` | `testFloatingPanesRoundTrip`, `testWorkspaceWithoutFloatingSavedInPreviousVersion`, `testOlderSchemaLoadsWithoutFloating`, `testInvalidFloatingFrameGoesToRecovery`, `testUnknownFloatingPaneGoesToRecovery` | FR-FP10 |
| `SessionAdoptionTests` | `testMinimizedFloatingPaneAdoptsKeptSession` | FR-FP10 |
| `FloatingPaneLayoutTests` (new, `TrellisUI`, pure geometry) | `testFractionsMapToCanvasPoints`, `testFramesFollowCanvasResize`, `testMinimizedChipsStackInChosenCorner`, `testKeyboardMoveAndResizeStepIsTwoPercent`, `testMaximizedFloatingPaneFillsCanvas` | FR-FP04, FR-FP05, FR-FP07 |
| `KeyboardAccessibilityTests` | `testFloatingPanesFollowTiledPanesInAccessibilityOrder`, `testFloatingLabelAndChipRestoreLabel`, `testFocusedFloatingPaneMarkedWithoutColourOnly`, `testReduceMotionRemovesFade` | FR-FP06, FR-FP11 |
| `KeyboardShortcutTests` | `testFloatingActionsInPaneMenuAndUnboundByDefault` | FR-FP11 |
| `CatalogV2Tests`, `AutomationV2ResourceTests` | `testPaneFloatDeclared`, `testPanePlacementReported`, `testPaneFloatLastTiledIsInvalidState`, `testPaneFloatOverLimitIsLimitExceeded`, `testPaneSplitOnFloatingIsInvalidState` | FR-FP12 |
| `LayoutVersionTests` | `testExportWithoutFloatingIsVersionThree`, `testExportWithFloatingIsVersionFour`, `testVersionFourApplyIsIdempotent`, `testTiledToFloatingIsMoveNotReplace`, `testOlderVersionsStillAccepted` | FR-FP13 |
| `LocalizationTests` | existing key check | FR-FP11 |

## Manual checks

- Dragging and resizing floating panes on Retina and non-Retina displays, and with the right sidebar shown: **pending**.
- VoiceOver order and chip restore: **pending**.
- A workspace with no floating panes saved by this build opened in the previous release: **pending**.

## Not included

- Floating panes outside the workspace window, or shared between tabs.
- Snapping floating panes to edges or to each other.
- Floating panes in the [quick terminal](quick-terminal.md) panel.
