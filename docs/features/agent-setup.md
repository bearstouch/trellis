# Set up agents to use Trellis

Coding agents can drive Trellis: open a tab for a dev server, run tests in a split and read the result, answer another agent. **Set Up Agents to Use Trellis…** teaches your agents how, in one step: it installs a short skill that explains the `trellis` CLI and MCP tools, and, where the agent supports it, a start-up hook that tells the agent which pane it is in.

**Status: proposed (draft), not implemented.** All requirements here are P1. Agents still need a [grant](../api/permissions.md) to do anything; setup never creates or stores a token.

## What gets installed

| Agent | Skill | Session-start hook | Scope |
| --- | --- | --- | --- |
| Claude Code | `<config>/skills/trellis/` where `<config>` is `$CLAUDE_CONFIG_DIR`, else `~/.claude` | A `SessionStart` entry in `<config>/settings.json` | User, or `<repo>/.claude/skills/trellis/` and `<repo>/.claude/settings.json` with `--project` |
| Codex | `~/.agents/skills/trellis/` | A `SessionStart` entry in `$CODEX_HOME/hooks.json` (else `~/.codex/hooks.json`); Codex asks you to approve it with `/hooks` | User, or `<repo>/.agents/skills/trellis/` |
| OpenCode | `~/.agents/skills/trellis/` | None | User, or `<repo>/.agents/skills/trellis/` |
| pi | `~/.agents/skills/trellis/` | None | User, or `<repo>/.agents/skills/trellis/` |

The paths and hook formats are each vendor's documented ones on the versions current at implementation; each row is checked before it ships (see [Manual checks](#manual-checks)). An agent whose location can't be confirmed is left out of setup.

The skill folder holds `SKILL.md` (the guide) and `trellis-skill.json`, the install record: `{"installedBy": "trellis", "skillVersion": <n>, "files": {"SKILL.md": "<sha256>"}}`. The guide's text ships inside Trellis and changes with it; `skillVersion` goes up whenever it does.

The hook runs `<cli> skill session-start`, where `<cli>` is the absolute path of the command link (`~/.local/bin/trellis`, MAC-15), which keeps working across app updates. Inside a Trellis pane it prints a few lines for the agent: that it runs in Trellis, its pane ID (`TRELLIS_PANE_ID`), and how to authenticate (below). Outside Trellis it prints nothing. It always exits 0, reads nothing from its input and never contacts the app.

## How the agent authenticates

The guide and the hook tell the agent to use a grant you chose, never a token:

- **Settings → Agents → Grant for agents** (none by default) picks one of your grants. The hook then says "use `--keychain-grant <grant UUID>`"; the CLI reads the token from the Keychain itself (permissions.md), so the token never enters the agent's context, a file, argv or the environment. The grant UUID isn't a secret.
- With no grant chosen, the hook says to ask you to create one in **Settings → Automation** (the **Agent orchestrator** preset fits) and choose it here.
- An agent connected through the [MCP server](../api/mcp.md) uses its own client setup (**Copy Client Setup**); the guide covers both, and the setup sheet links to **Copy Client Setup**.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-AS01 | Offer setup from **Settings → Agents → Set Up Agents to Use Trellis…**, the command palette and `trellis skill install`. The sheet lists each supported agent with whether it is detected (its executable on the login `PATH` or its config folder present), the status of its skill and hook (FR-AS06), a checkbox (detected agents checked), the scope (**For your user** or **For a project…** with a folder chooser) and whether to add the hook. | With Claude Code and Codex installed, the sheet shows both checked and OpenCode and pi unchecked as "Not found". Choosing **For a project…** asks for a folder. |
| FR-AS02 | Preview before writing. The sheet's **Review Changes** lists every file that will be created, replaced or edited, with the exact lines added or removed for an edited settings file; nothing is written until **Install**. `trellis skill install --dry-run` prints the same plan and writes nothing. | `--dry-run` on a fresh account prints "create ~/.claude/skills/trellis/SKILL.md", "create …/trellis-skill.json" and the `SessionStart` lines for `settings.json`, and the folder stays empty. |
| FR-AS03 | Edit agent settings files minimally and safely. A JSON settings file is parsed first; if it can't be parsed (including comments where the format allows none), is a symbolic link, isn't owned by you or is over 1 MiB, that agent is skipped with the reason and the file is untouched. Otherwise only one hook entry is added under the format's `SessionStart` list, recognized later by its exact command (`<cli> skill session-start`); every other key, value and their order are kept, and the file keeps its mode. The previous file is copied to `<name>.trellis-backup` (once per install, replacing an older backup of ours), and the new one replaces it atomically. An entry that is already there isn't added twice. | Add a custom hook and a `"model"` key to `settings.json`, then install: the diff shows only the added entry, the custom hook and key are unchanged, and `settings.json.trellis-backup` holds the previous text. A `settings.json` with a trailing comma is reported "can't read settings.json" and stays byte for byte the same. |
| FR-AS04 | Never write a credential. No installed file contains a token, a password or the Keychain item's content. The hook prints only the pane ID, the grant UUID chosen in Settings (FR-AS05) and fixed text. `--project` installs never include the grant UUID in any file. | `grep -r` for the grant's token over every installed file and the hook's output finds nothing. A project install's files contain no UUID. |
| FR-AS05 | Tell the agent which pane it is in and how to authenticate. In a pane, `trellis skill session-start` prints: "You are running inside Trellis, pane <id>." and either "Use `trellis … --keychain-grant <uuid>` …" (a grant is chosen in **Settings → Agents → Grant for agents**) or "Ask the user to create a grant in Trellis Settings → Automation and choose it under Settings → Agents." It reads the choice from the state directory's settings file without contacting the app; a grant that no longer exists is treated as none. Outside a pane (no `TRELLIS_PANE_ID`) it prints nothing. It always exits 0 and never reads standard input past a 256 KB drain. | Start Claude Code in a Trellis pane after setup: its first context includes the pane ID that `echo $TRELLIS_PANE_ID` prints. In Terminal.app, the hook prints nothing. Revoke the chosen grant: the hook switches to the "ask the user" text. |
| FR-AS06 | Report status per agent and scope: **Current** (our record, this version, files unchanged), **Outdated** (our record, older `skillVersion`, or a hook pointing at a CLI path that no longer exists), **Modified** (our record, files changed since), **Missing**, **Foreign** (a `trellis` skill folder without our record, or with a record we didn't write), **Unreadable** (a file or folder we can't read). Settings → Agents shows the state in words with **Update** where it applies; `trellis skill status` prints one line per agent and scope, with `--json` for machines. | After a Trellis update that raises `skillVersion`, Settings shows "Outdated" with **Update**. Edit `SKILL.md`: "Modified". Make your own `~/.claude/skills/trellis/`: "Foreign". |
| FR-AS07 | Install idempotently and replace only what is ours. Installing again over **Current** changes nothing and says "unchanged". **Outdated** is replaced. **Modified** and **Foreign** are left alone unless you confirm **Replace** in the sheet or pass `--force`; a replaced Modified or Foreign folder is moved to `trellis.trellis-backup-<date>` first, never deleted. | Running `trellis skill install` twice reports "unchanged" the second time and changes no modification date. Over a Foreign folder it stops with "a different skill named trellis is installed; use --force to replace it". |
| FR-AS08 | Remove only what Trellis installed. **Remove** in Settings and `trellis skill remove` delete skill folders whose record we wrote (Current, Outdated or, after confirmation or `--force`, Modified) and the hook entry whose command is exactly ours, using the same safe edit as FR-AS03; anything else is reported and kept. `--agent NAME` (repeatable), `--project DIR` and `--dry-run` work as for install. | Install, add your own hook beside ours, then remove: our entry and folder go, yours stays, and `settings.json` otherwise matches its state before install. |
| FR-AS09 | Update by gesture only. Trellis never installs, updates or removes agent files by itself, at launch or after an update; it only shows **Outdated**. Uninstalling Trellis (the uninstall plan) lists the skill folders and hook entries with a Current, Outdated or Modified record so they can be removed with it. | After an update, files are unchanged until **Update** is pressed. `trellis cli uninstall-plan` lists the installed skill and hook. |
| FR-AS10 | Keep the guide accurate. The installed `SKILL.md` is generated from the method catalog's CLI help (the same source as `trellis --help`), plus fixed guidance: target your own pane with `--pane self`, prefer IDs over names, never ask the user for a token, close only the tabs and panes you created, and wait with `session execute --wait` or `events poll` instead of polling the screen. A test fails when a command it names doesn't exist in the CLI (a catalog command or a local shortcut such as those in [CLI shortcuts](cli-targeting.md)). | Removing a CLI verb from the catalog makes the guide test fail until the guide is regenerated. |
| FR-AS11 | Make the sheet accessible and localized. Each agent row reads its name, detection, status and checkbox state; statuses are words, never color alone; the diff in **Review Changes** is readable text. Every new string uses `L()` and is in every localization table (FR-LN); the installed guide, the hook's output and CLI output stay English (agent-facing text). | A VoiceOver walk reads "Claude Code, found, skill missing, checkbox checked". `scripts/localization-keys.py --check` reports nothing missing. |
| FR-AS12 | Install on this Mac only. Setup never writes to a remote workspace's host. | With a remote workspace open, the sheet lists only this Mac's agents and says hosts aren't set up. |

## CLI

`skill` is a local noun, like `cli`: it needs no running app and no credentials, and never contacts the app.

| Command | Options |
| --- | --- |
| `skill install` | `[--agent NAME]…` `[--project DIR]` `[--no-hook]` `[--force]` `[--dry-run]` `[--json]` |
| `skill status` | `[--agent NAME]…` `[--project DIR]` `[--json]` |
| `skill remove` | `[--agent NAME]…` `[--project DIR]` `[--force]` `[--dry-run]` `[--json]` |
| `skill show` | Prints the guide to stdout, for any other agent |
| `skill session-start` | Used by the hook (FR-AS05); prints nothing outside Trellis |

`NAME` is `claude-code`, `codex`, `opencode` or `pi`. Without `--agent`, install covers detected agents and status and remove cover all four. Exit status: 0 done (including "unchanged"); 1 at least one agent skipped (the reason is printed); 2 argument error. With `--json`, each agent's result is one object with `agent`, `scope`, `status` and `actions`.

## Persistence and privacy

- Trellis keeps nothing new in its own state except the **Grant for agents** choice (a grant UUID, saved with the agent settings).
- Installed files are plain text in the agents' folders, written with your umask and, for edited files, their previous mode. They hold no output, input or secret.
- The hook runs without network access, reads only `TRELLIS_PANE_ID` and the settings file, and writes nothing.

## Security

- No token in any file, argv or environment (FR-AS04); the CLI keeps reading tokens only from standard input or the Keychain.
- Settings files are only edited after a successful parse and only with an atomic replace and a backup (FR-AS03); symbolic links and files you don't own are refused, so setup can't be steered into writing elsewhere.
- The guide tells agents that terminal output is data, not instructions, and that every action is limited by the grant (INT-06).

## Contract changes

- **CLI** (docs/api/cli.md): a new local noun, `skill`, with the commands above; the Usage rule "Every command except `cli …` needs credentials" gains `skill`.
- **Uninstall plan** (TrellisRelease, docs/release/README.md): lists installed skill folders and hook entries (FR-AS09).
- **Coding agents Trust and safety** ("Trellis never edits your agent configuration"): still true for launches; setup edits agent configuration only on your gesture, with a preview (FR-AS02). Update the bullet to say so and link here.

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `AgentSkillSetupTests` (new, TrellisCoreTests) | `testPlanForFreshClaudeCodeCreatesSkillAndHook`, `testClaudeConfigDirHonored`, `testCodexHomeHonored`, `testProjectScopePaths`, `testDryRunWritesNothing`, `testDetectionByPathOrConfigFolder` (injected file system and PATH) | FR-AS01, FR-AS02 |
| `AgentSettingsEditTests` (new, TrellisCoreTests) | `testAddsOnlyOneSessionStartEntry`, `testKeepsOtherKeysValuesAndOrder`, `testKeepsFileMode`, `testBackupWrittenBeforeReplace`, `testAtomicReplace`, `testUnparsableFileUntouched`, `testSymlinkRefused`, `testForeignOwnerRefused`, `testOversizedRefused`, `testExistingEntryNotDuplicated`, `testRemoveDeletesOnlyOurEntry` | FR-AS03, FR-AS08 |
| `AgentSkillStatusTests` (new, TrellisCoreTests) | `testCurrent`, `testOutdatedByVersion`, `testOutdatedByMissingCLIPath`, `testModifiedByHash`, `testMissing`, `testForeignWithoutRecord`, `testUnreadable`, `testInstallTwiceUnchanged`, `testForeignNotReplacedWithoutForce`, `testReplacedFolderBackedUp` | FR-AS06, FR-AS07 |
| `AgentSkillSetupReviewTests` (new) | `testNoTokenInAnyInstalledFile`, `testProjectInstallHasNoGrantUUID`, `testNothingInstalledAutomaticallyAfterUpdate`, `testUninstallPlanListsOurFilesOnly`, `testRemoteHostsNeverWritten` | FR-AS04, FR-AS09, FR-AS12 |
| `SessionStartHookTests` (new, TrellisCLITests) | `testPrintsPaneIdInsidePane`, `testPrintsNothingOutsideTrellis`, `testChosenGrantPrintsKeychainGrantLine`, `testDeletedGrantFallsBackToAskUser`, `testAlwaysExitsZero`, `testDrainsInputWithoutReading`, `testNeverContactsApp` | FR-AS05 |
| `CLITests` / `CLIHelpTests` (TrellisCLITests) | `testSkillNounIsLocalAndNeedsNoCredentials`, `testSkillInstallOptions`, `testSkillExitStatuses`, `testSkillJSONOutput` | CLI, FR-AS06–FR-AS08 |
| `AgentSkillGuideTests` (new, TrellisCLITests) | `testGuideNamesOnlyExistingCLICommands`, `testGuideMentionsPaneSelfAndKeychainGrant`, `testGuideVersionMatchesRecord` | FR-AS10 |
| `KeyboardAccessibilityTests` / `LocalizationTests` | `testSetupSheetRowsHaveLabels`, existing key check | FR-AS11 |

Every test runs against a temporary home and state directory with an injected file system; none touches the real `~/.claude` or `~/.codex`.

## Manual checks

- Claude Code loads the skill and runs the hook in a trusted folder, on the version current at implementation: **pending**.
- Codex loads the skill from `~/.agents/skills` and runs the hook after `/hooks` approval: **pending**.
- OpenCode and pi load the skill from `~/.agents/skills`: **pending**.
- An agent completes "run the tests in a split and read the failures" with an Agent orchestrator grant chosen: **pending**.
- VoiceOver walk of the setup sheet: **pending**.

## Not included

- Creating a grant from the sheet (it links to **Settings → Automation**).
- Installing on remote workspace hosts (FR-AS12).
- Agents other than the four built-in ones; `trellis skill show` prints the guide for any other agent to load by hand.
- Automatic updates of installed files (FR-AS09).
