# User actions

Turn something you do often into one command: open a tab in a folder and run a command there, split and start a watcher, connect to a host, or switch theme. You describe the steps in a small file; the action then appears in the command palette and can have its own shortcut or [key sequence](key-sequences.md). Actions are data, not code.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## An action

Actions live in `actions.json` in the Trellis state directory (**Settings → Actions → Reveal Actions File** creates it with an example if it's missing).

```json
{
  "version": 1,
  "actions": [
    {
      "id": "api-logs",
      "title": "API Logs",
      "subtitle": "Tail the API log in a split",
      "keywords": ["log", "tail"],
      "steps": [
        { "split": { "axis": "x", "directory": "~/src/api", "command": "tail -f log/development.log" } }
      ]
    },
    {
      "id": "deploy",
      "title": "Deploy…",
      "arguments": [
        { "name": "env", "type": "choice", "title": "Environment", "choices": ["staging", "production"] },
        { "name": "note", "type": "text", "title": "Release note", "optional": true }
      ],
      "steps": [
        { "newTab": { "title": "Deploy ${env}", "directory": "~/src/api", "command": "./bin/deploy ${env} ${note}" } }
      ]
    }
  ]
}
```

### Fields

| Field | Rules |
| --- | --- |
| `version` | `1`. Another number is refused with that number (FR-UA03). |
| `id` | 1–40 characters: lowercase letters, digits and `-`, starting with a letter. Unique in the file. The `trellis-` prefix is reserved. |
| `title` | 1–80 characters, one line. Shown in the palette and Settings. Not translated: it's yours. |
| `subtitle`, `keywords` | Optional. A line of up to 120 characters; up to 8 keywords of up to 24 characters. |
| `arguments` | Optional, up to 4. Each has `name` (letters and digits, starting with a letter), `title`, `type` `text` or `choice`, `choices` (1–50 single-line strings, required for `choice`), `default?` and `optional?` (default false). |
| `steps` | 1–8 steps, run in order. Exactly one key per step, from the table below. |

### Steps

| Step | Parameters | Does |
| --- | --- | --- |
| `action` | `name`: a `ShortcutAction` raw name (`newTab`, `splitLeftRight`, `toggleFiles`…; the Space actions keep their stored names, so New Space is `newWindow`, as in `keyboard.settings`) | Runs the built-in action exactly as its menu item would, including its own confirmations. |
| `newTab` | `title?`, `directory?`, `command?`, `color?` (FR-T04 names) | Opens a tab in the current space, like ⌘T. |
| `split` | `axis` `x`/`y`, `directory?`, `command?` | Splits the focused pane, like ⌘D / ⇧⌘D. |
| `newSpace` | `name`, `directory?`, `command?` | Opens a space, like ⌘N. |
| `runTask` | `name`: a task name from the focused pane's `launch.json` | Runs it in the focused pane, under FR-TK05 and task trust (FR-TK06). |
| `sendText` | `text`: one line, no control characters | Types the line and Return into the focused pane, only when its shell is verified idle at a prompt (FR-UA06). |
| `connectHost` | `host`: a saved host's name, `placement?` `tab`/`space`/`split` | Connects like **Hosts → Connect** (FR-H). |
| `useTheme` | `light?`, `dark?`: installed theme IDs | Selects themes like Settings → Appearance, saved. |
| `focus` | `tab?`: a title in the current space, `space?`: a space name | Selects the first match by exact name. |

`directory` is absolute or starts with `~/`, and is resolved on the focused pane's machine: on this Mac for a local pane, on the host for a remote workspace pane (FR-RW). `command` is one line, typed at the new shell's first prompt as a library project's commands are (FR-PL08), never run another way. `${name}` in `title`, `directory`, `command`, `text` and `name` is replaced by the argument's value; a value is a single line with no control characters, and in `command` and `text` it is quoted for the pane's shell (FR-C05 escaping) so it can't add commands.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-UA01 | Load `actions.json` from the state directory, strictly. Unknown fields, wrong types, a missing or duplicate `id`, a reserved `trellis-` ID, an unknown step or `ShortcutAction` name, a multi-line or control-character string, a `${name}` that isn't a declared argument, more than 100 actions, or a file over 64 KB, a symbolic link or not owned by the user, is reported in **Settings → Actions** under **Problems** with the action's `id` (or the file) and the reason. A problem in one action disables only that action; a file-level problem (JSON syntax, version, size, link, owner) disables all. | A file with one action using `"step": "rm"` lists "deploy: unknown step `rm`" and the other actions still run. A file with a syntax error shows its line and column and no actions run. A link to a file elsewhere is refused. |
| FR-UA02 | Keep the last good set. The file is read at launch, when **Settings → Actions → Reload** is pressed, and when the palette opens if its modification date or size changed. If a reload finds a file-level problem, the actions from the last good read stay available until quit and Settings says the file couldn't be read; nothing is written to the file by Trellis except creating the example. | Break the JSON while the app runs: the palette still lists the previous actions, and Settings shows the error. Fix it: the next palette open uses the new file. |
| FR-UA03 | Refuse an unknown `version`, and degrade unknown optional parts. | `"version": 2` is reported as "Version 2 isn't supported by this Trellis". Within version 1 nothing is optional-and-unknown: unknown fields are errors (FR-UA01). |
| FR-UA04 | Show actions in the command palette, in an **Actions** section and in general search, ranked like other items (FR-CP04, `title` then `keywords` then `subtitle`), and in **Window → Actions ▸** in file order. Recents (FR-CP05) include them as `user:<id>`. | Typing `logs` finds **API Logs**. Running it puts it in **Recent**. Removing it from the file removes it from recents at the next palette open. |
| FR-UA05 | Bind an action to a chord, a sequence (FR-KS01) or a mode binding (FR-KS08) in **Settings → Keyboard → Actions**, with the same rules and conflict checks as built-in actions. A binding to an action that no longer exists is kept but inactive, and Settings marks it "Action not found". | Bind **API Logs** to `⌃⌘B L`: the sequence runs it. Rename its `id`: the binding shows "Action not found" and does nothing; restoring the `id` brings it back. |
| FR-UA06 | `sendText` types only into a local or remote-workspace shell with authenticated integration (FR-SI02, FR-RW05) that is running, not replaying, idle at its prompt and not running a task, the same condition as tasks (FR-TK05) and directory jumps (FR-DJ06). Half-typed input at that prompt is cleared first. Otherwise the action stops at that step and says why. | With `vim` open, an action with `sendText` stops: "The focused pane isn't at a shell prompt." Nothing is typed into `vim`. In an SSH pane (FR-SI09) it stops the same way. |
| FR-UA07 | Ask for arguments before running. An action with `arguments` opens a sheet over the workspace with one field per argument: a text field for `text`, a list for `choice` (filterable when it has more than 8). **Run** is enabled once every required argument has a value; Esc or **Cancel** runs nothing. The sheet suspends terminal input like the palette (FR-CP02). | **Deploy…** asks for Environment and Release note; choosing `production` and leaving the note empty runs `./bin/deploy production ''` (zsh escaping). A note containing `; rm -rf ~` is typed as one quoted argument. Cancel types nothing. VoiceOver reads each field's title and whether it's required. |
| FR-UA08 | Run steps in order through the same paths as the UI, stopping at the first step that fails or is refused. Each step acts on the focus left by the step before it (a `split` focuses the new pane, so a following `sendText` targets it once its shell reaches its prompt, waiting up to 10 s). A stopped run shows which step stopped and why in a notice over the workspace; steps that already ran are not undone. | `split` then `sendText "make test"`: the new pane runs `make test` after its first prompt. With the pane limit reached (100 panes), `split` stops the run with the limit message and `sendText` never runs. |
| FR-UA09 | Trust, as for tasks. An action whose steps type or run anything (`command`, `sendText`, `runTask`, `connectHost`) runs only after you approve it once in Settings → Actions or at the first run, in a sheet that shows its steps with every command in full. The approval is for that action's exact definition (a SHA-256 of its normalized JSON), stored in the state directory; any change to the action asks again. Actions with only `action`, `focus` and `useTheme` steps need no approval. | Add **API Logs**: the first run shows its `tail -f …` command and **Allow and Run** / **Cancel**. Edit the command: the next run asks again. An action with only `useTheme` runs at once. |
| FR-UA10 | Actions are never run by terminal output, links or files other than `actions.json`, and never on launch. | Printing an action's ID or title in a pane runs nothing. Restoring a workspace runs nothing. |
| FR-UA11 | Automation can list actions and, with a separate capability, run approved ones (see [API and CLI](#api-and-cli)). | A grant with workspace.read sees `action.list`; `action.run` without `action.run` capability is `PERMISSION_DENIED`; an unapproved action is `ACTION_UNTRUSTED`. |
| FR-UA12 | Accessibility and localization. Settings → Actions lists each action with its title, binding, approval state and problems as text; problems use a warning symbol with text, never colour alone. All of Trellis's own strings are localized (FR-LN); action titles and argument titles are shown as written. | VoiceOver reads "API Logs, ⌃⌘B L, approved". The Problems list is reachable from the keyboard. |

## API and CLI

| Method | Params | Result | Caps |
| --- | --- | --- | --- |
| `action.list` | `limit?`, `cursor?` | `actions`: `id`, `title`, `subtitle?`, `arguments` (name, title, type, choices, optional), `approved`, `stepKinds`, `problem?`; `nextCursor?` | workspace.read |
| `action.run` | `id`, `paneId?` (the pane to act from; default the focused pane), `arguments?` (object of name → string) | `completedSteps`, `createdPaneIds`, `createdTabIds`, `createdSpaceIds` | action.run, plus the capabilities of its steps (workspace.write; session.start for `newTab`/`split`/`newSpace`; session.input for `command`, `sendText`, `runTask`; task.run for `runTask`; host scope for `connectHost`; theme.write for `useTheme`) |

- `action.run` never opens the argument sheet: a missing required argument, or a value that isn't one of the `choices`, is `-32602` naming it. A step that would open a confirmation in the UI (closing running panes through an `action` step) is `CONFIRMATION_REQUIRED` and the run stops there.
- An action that isn't approved (FR-UA09) is `ACTION_UNTRUSTED` (new code in `APIErrorCode`, not retryable, CLI exit 4 like `TASK_UNTRUSTED`): approval is only given in the app. An action with a problem is `INVALID_STATE` with `details.state: "invalid"`. A `sendText` step whose pane isn't idle is `INVALID_STATE` with `details.state: "busy"`, as for `session.execute`.
- `action.run` is a new capability, `action.run`, off in every preset except **Full control**, and listed in the grant sheet with the warning "Can run your approved actions, including their commands."
- CLI: `trellis action list` and `trellis action run <id> [--pane ID] [--arg name=value]…`, generated from the catalog. MCP: `action_list` and `action_run`, from the same catalog entries.

## Relationship to extensions

The [Extensions draft](extensions/SPEC.md) adds commands with JavaScript handlers (tier 0, [EX-14](extensions/EX-14-commands.md)), run in a separate host process with declared permissions. User actions are a much smaller thing that needs none of that: a fixed list of steps that Trellis itself performs through its existing paths, so there is no runtime, no permission prompt beyond trust, and nothing to install. Both coexist:

- Palette sections stay separate (**Actions** and **Extensions**), and their recents keys can't collide (`user:` and `ext:`).
- Once extensions ship, an extension can't read, write or run user actions, and a user action can't call an extension command; this keeps `actions.json` free of anything that runs code.
- If extensions later offer a declarative command form, it should reuse this step set and validation rather than add a second one.

## Persistence and privacy

- `actions.json` is the user's file. Trellis creates it only from **Reveal Actions File** (mode 0600 in the 0700 state directory) and never rewrites it. It is not part of **Export Projects & Hosts** (FR-R02) or diagnostics.
- Approvals are stored in `action-trust.json` (0600, atomic, with a backup): action IDs and definition hashes only, no commands.
- Argument values are used for one run and never stored or logged; recents keep only the action ID.

## Security

- No step runs a process directly: commands are typed into shells, under the same rules as library project commands (FR-PL08) and tasks (FR-TK05), so the user sees them in the terminal.
- Argument substitution quotes values for the target shell; a value can't end the command or add another (FR-UA07).
- Approval binds to the exact definition (FR-UA09), so another program that edits `actions.json` can't make an approved action run something new without the user seeing it.
- Paths and hosts resolve on the focused pane's machine only, like directory jumps (FR-DJ07).

## Contract changes

- FR-CP03 and FR-CP06: the palette gains an **Actions** section and general-search items.
- [Permissions](../api/permissions.md): new capability `action.run`; [Errors](../api/index.md#errors-api2-03): new code `ACTION_UNTRUSTED`.
- [Methods](../api/methods.md) and [CLI](../api/cli.md): `action.list`, `action.run`, `trellis action …`.
- [Persistence](../architecture/persistence.md): new files `actions.json` (user-owned, read-only to Trellis) and `action-trust.json`.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `UserActionDocumentTests` (new, `TrellisCore`) | `testExampleFileParses`, `testUnknownFieldIsReportedWithActionID`, `testUnknownStepDisablesOnlyThatAction`, `testDuplicateIDIsReported`, `testReservedPrefixIsRefused`, `testUndeclaredPlaceholderIsReported`, `testMultilineCommandIsRefused`, `testLimitsOnActionsStepsArgumentsAndSize`, `testUnknownVersionIsRefusedWithNumber`, `testSymlinkAndForeignOwnerAreRefused`, `testRelativeDirectoryIsRefused` | FR-UA01, FR-UA03 |
| `UserActionLibraryTests` (new, actor with injected file system and clock) | `testReloadOnlyWhenModificationDateOrSizeChanges`, `testFileLevelErrorKeepsLastGoodSet`, `testRevealCreatesExampleWithOwnerOnlyMode`, `testTrellisNeverRewritesActionsFile` | FR-UA02 |
| `UserActionTrustTests` (new) | `testCommandStepsNeedApproval`, `testThemeAndFocusOnlyActionsNeedNone`, `testEditingDefinitionRevokesApproval`, `testHashIgnoresKeyOrderAndWhitespace`, `testTrustFileStoresNoCommands` | FR-UA09 |
| `UserActionRunnerTests` (new, `TrellisUI`, fake command service and shell state) | `testStepsRunInOrderThroughCommandService`, `testFailingStepStopsRunAndReportsIt`, `testSplitThenSendTextWaitsForFirstPrompt`, `testSendTextRefusedWhenNotIdle`, `testSendTextClearsHalfTypedInput`, `testArgumentsAreShellQuoted`, `testRemotePaneResolvesDirectoryOnHost`, `testNothingRunsOnRestore` | FR-UA06, FR-UA08, FR-UA10 |
| `CommandPaletteTests` | `testUserActionsAppearInActionsSection`, `testUserActionRankingUsesKeywords`, `testRemovedActionDropsFromRecents`, `testUserAndExtensionRecentsKeysDiffer` | FR-UA04 |
| `KeyboardShortcutTests` | `testUserActionBindingUsesSameConflictRules`, `testBindingToMissingActionIsKeptInactive` | FR-UA05 |
| `KeyboardAccessibilityTests` | `testArgumentSheetLabelsAndRequiredState`, `testSettingsRowReadsTitleBindingAndApproval` | FR-UA07, FR-UA12 |
| `CatalogV2Tests`, `AutomationV2ResourceTests`, `AutomationV2PermissionTests` | `testActionMethodsDeclared`, `testActionListNeedsWorkspaceRead`, `testActionRunNeedsActionRunAndStepCapabilities`, `testUnapprovedActionIsActionUntrusted`, `testMissingArgumentIsInvalidParams`, `testConfirmationStepIsConfirmationRequired` | FR-UA11 |
| `CLIHelpTests`, `MCPToolsTests` | `testActionCommandsInHelp`, `testActionToolsListed` | FR-UA11 |
| `LocalizationTests` | existing key check | FR-UA12 |

## Manual checks

- Argument sheet and Settings → Actions with VoiceOver: **pending**.
- An action that splits a remote workspace pane and types a command on a real host: **pending**.
- Editing `actions.json` in an external editor that writes through a temporary file and rename: **pending**.

## Not included

- Conditions, loops, waiting on output, or reading results between steps. Those need code, which belongs to extensions.
- Running an action from terminal output, a link, a project launch or a schedule.
- Per-project action files in the repository; a project's own commands stay in the project library and `.trellis/launch.json` tasks.
