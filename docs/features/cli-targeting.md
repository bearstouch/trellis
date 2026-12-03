# CLI shortcuts for scripts and agents

The `trellis` CLI maps one command to one API method, which keeps it exact but wordy for everyday scripting: running a test in a split, waiting for it and reading what it printed takes several calls and full UUIDs. These shortcuts make the common cases one command each, with short references to panes, and they describe the API to whoever is calling it.

**Status: proposed (draft), not implemented.** All requirements here are P1.

Nothing here adds a privilege. Every shortcut is made of existing [methods](../api/methods.md) and needs the capabilities and scope those methods need. The [CLI rules](../api/cli.md#usage) still hold: credentials only from `--token-stdin` or `--keychain-grant`, no token in argv, no retries, `--json` envelopes and the [exit codes](../api/cli.md#exit-codes).

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-CT01 | `--pane` and `--session` accept short references, resolved in this order, the first rule that matches deciding: (1) a full UUID; (2) `self` (today's rule, from `TRELLIS_PANE_ID`); (3) a pane title (`pane.list` `title`), exact first, then case-insensitive; (4) a position `1`–`100`, counting the panes of a tab in tab order (as `pane.list` returns them); (5) a hexadecimal prefix of 4 or more characters of a UUID. A session reference is resolved through its pane (`pane.get` `sessionId`) except for a full UUID or prefix of a session ID. | `--pane 2` with `--tab Build` names Build's second pane. `--pane server` names the pane titled "Server". `--pane 3fa8` names the one pane whose ID starts `3fa8`. `--pane 3fa8` when the space also holds a pane *titled* "3fa8" names the titled one (rule 3 before 5). |
| FR-CT02 | Positions and titles are counted in a scope: `--tab` when given; else the tab holding `self` when the CLI runs in a Trellis pane; else the selected tab of the selected space (`workspace.get`, which needs workspace.read). Prefixes and UUIDs are looked up in every space in the grant's scope. | Inside a pane, `trellis pane focus --pane 1` focuses the first pane of the CLI's own tab, not the selected one. |
| FR-CT03 | `--space` and `--tab` names gain the same ladder after today's exact match: case-insensitive name, then position (`--space 2` is the second space in sidebar order; `--tab 2` the second tab of the space), then ID prefix. A space or tab *named* `2` still wins over position 2. | `--space api` finds the space "API" when no space is named exactly "api". `--tab 3 --space API` names its third tab. |
| FR-CT04 | A reference that matches more than one resource at the deciding rule changes nothing and exits with 2, as names do today. The message lists up to 10 candidates as `<short id>  <kind>  <title>  (<space> › <tab>)`; with `--json`, `error.details.candidates` holds them with full IDs. A reference matching nothing exits with 3. A lookup the grant may not make keeps exit 4. All lookups run before the command's own call (today's rule). | Two panes titled "logs": `trellis session output --pane logs` prints both candidates and exits 2, and no output is read. `--pane ffff` with no such prefix exits 3. |
| FR-CT05 | `trellis run` starts a program in a new tab or split and prints where it runs. Synopsis: `trellis run [--tab \| --split right\|down] [--pane P] [--space S] [--name T] [--directory DIR] [--env K=V]… [--focus] [--wait [--timeout-ms N]] -- PROGRAM [ARG…]`. Everything after `--` is the argument vector, never joined into a shell line. `--tab` (the default) opens a tab in `--space`, else in the space of `--pane`/`self`, else the selected space; `--split` splits `--pane` (default `self`). `--name` titles the tab. `--directory` defaults to the CLI's working directory. `PROGRAM` without a `/` is looked up on the CLI's own `PATH`, and the absolute path is sent. Without `--focus` the new tab or pane doesn't take focus. It prints `paneId` and `sessionId` (one per line, or `{paneId, sessionId, tabId}` with `--json`). | `trellis run --split down --name tests -- make test` opens a bottom split titled "tests" running `/usr/bin/make test` in the current directory, while focus stays in the calling pane. `trellis run -- 'a b'` runs a program literally named `a b`, not `a` with argument `b`. |
| FR-CT06 | `trellis run` is made of `tab.create` or `pane.split` (without `start`), then `session.start` with `launch.kind: "process"`; it needs workspace.write, session.start and session.execute in the target space, the same as those calls. If `session.start` fails, the CLI closes the tab or pane it just created (it is stopped, so no confirmation is needed) and exits with the start's error; the workspace is as it was before. A space that is a remote workspace refuses `run` before anything is created (`INVALID_STATE`, exit 5, "remote workspaces accept only shells"), as the API does for process launches. | With a grant lacking session.execute, `run` exits 4 and creates nothing. With a program that doesn't exist on `PATH`, it exits 2 before connecting. With a program whose launch fails, no empty tab is left. |
| FR-CT07 | `--wait` on `run`, and `trellis wait`, wait for a session to end and exit with its status. `trellis wait [--pane P \| --session S] [--until exit\|command] [--timeout-ms N]` (pane default `self`). `--until exit` (the default) waits for `session.exited` and exits with its `exitCode`; a session ended by signal N exits with 128+N; an already exited session returns at once with its code. `--until command` waits for the pane's next `command.finished` event (shell integration) and exits with that command's code. Without `--timeout-ms` the wait has no limit; with it, the CLI exits 124 when it runs out and the program keeps running. If the pane closes, the session is replaced (restart) or the link ends first, it exits 125 (`SESSION_ENDED`). Ctrl-C ends the wait with 130 and leaves the program alone. Waiting reads events only (workspace.read); it never reads output. | `trellis run --wait -- sh -c 'exit 3'` exits 3. `trellis wait --pane tests --timeout-ms 100` on a long build exits 124 and the build continues. Closing the pane during `trellis wait` exits 125. `kill -TERM` of the program exits 143. |
| FR-CT08 | `trellis read` prints a pane's text: `trellis read [--pane P \| --session S] [--scrollback] [--lines N] [--max-bytes N] [--follow]`, pane default `self`. It calls `session.readOutput` with `view: screen`, or `scrollback` with `--scrollback`, and the method's own bounds (`--max-bytes` default and limit are the method's). `--lines N` (1–10,000) keeps the last N lines after reading. `--follow` reads `view: stream` with the cursor, printing new text until the session ends (exit as FR-CT07) or Ctrl-C (130); escape sequences are removed unless `--raw` is given. A `gap` (output dropped between reads) prints `[… output skipped …]` on stderr. It needs session.output.read. | `trellis read --pane tests --lines 20` prints the last 20 lines of the screen. `--follow` on `seq 1 100000` prints every number or a gap notice, never a partial escape sequence. |
| FR-CT09 | `trellis api list` prints every method in the catalog with its summary, whether it mutates, and its capabilities. `trellis api describe METHOD` prints the summary, capabilities and scope, the parameters as a JSON Schema (the same `inputSchema` the MCP tools publish, generated from `MethodCatalogV2`), the result fields where the catalog declares them, the errors it can return, and the CLI command that calls it. Both are local: they read the catalog compiled into the CLI, need no app or credentials, and exit 0 like help. With `--json`, the result is `{methods: […]}` or the method's `{name, summary, mutating, capabilities, scope, inputSchema, errors, command}`. An unknown method exits 3. | `trellis api describe session.readOutput --json \| jq .inputSchema.properties.view.enum` prints `["screen","scrollback","stream"]`. `trellis api list` with the app quit still works. The schema equals `tools/list`'s for the same method (one generator). |
| FR-CT10 | Document the new commands in the generated help and keep the exit table. `run`, `wait`, `read` and `api` appear in `trellis --help` under "Shortcuts"; their help names the methods they call and the capabilities those need. The exit table gains 130 (interrupted) for every command that waits, and 128+N for `wait`/`run --wait`. | `CLIHelpTests` finds every shortcut in the top-level help and every method each one calls in its own help. |

## Exit codes

The [existing table](../api/cli.md#exit-codes) keeps every code it has. The shortcuts use it, and add:

| Exit | Meaning |
| --- | --- |
| *the program's code* | `run --wait` and `wait`: the session or command ended with that code (0–255) |
| 128 + N | `run --wait` and `wait`: the program was ended by signal N |
| 124 | the wait's `--timeout-ms` ran out; the program keeps running (as `session execute --wait`) |
| 125 | the session ended without an exit status: pane closed, session replaced, link lost |
| 130 | interrupted by Ctrl-C (SIGINT) while waiting or following; nothing is stopped |

As with `session execute --wait`, a program's own exit code can coincide with a CLI code (a program exiting 124 or 3). Scripts that need to tell them apart use `--json`: a finished program is `{"ok": true, "result": {"exitCode": N, …}}`, and every CLI failure is `{"ok": false, …}`.

## Examples

```sh
t() { trellis "$@" --keychain-grant "$GRANT"; }

# Run the tests beside me, wait, and show the failures
t run --split down --name tests --wait -- make test || t read --pane tests --lines 40

# Start a dev server in a background tab, then wait until it prints its URL
t run --name web -- npm run dev
until t read --pane web | grep -q 'localhost:'; do sleep 1; done

# What does this method take?
trellis api describe pane.split
```

## Contract changes

- [CLI → Names](../api/cli.md#names): panes and sessions are no longer "always UUIDs"; titles, positions and ID prefixes are added (FR-CT01–FR-CT03), and the candidate list is added to the ambiguity error (FR-CT04). Existing exact-name behaviour is unchanged, so scripts that worked keep working, except a script that relied on `--space 2` meaning "the space named 2" when none is: that was exit 3 and is now position 2.
- [CLI → Commands](../api/cli.md#commands) gains `run`, `wait`, `read` and `api`; [CLI → Usage](../api/cli.md#usage) says the `api` commands, like `cli` and help, need no connection or credentials, and its rule "Each command calls one method" gains the exception of these shortcuts, which call several in a fixed order (FR-CT06, FR-CT07).
- [CLI → Exit codes](../api/cli.md#exit-codes) gains 128+N and 130.
- `CLIHelpTests`' rule that every catalog method has a command still holds; the shortcuts are extra commands, not methods. No catalog change.

## Security

- No new capability, method or token handling. A shortcut that would need a capability the grant lacks fails at the first call that needs it, and `run` undoes its own creation (FR-CT06).
- `run` never builds a shell command line: the argument vector goes to `session.start` as `arguments`, which the app spawns without a shell (API launch limits apply: 256 arguments, 64 KiB each).
- `read --follow` strips escape sequences by default so a hostile program can't drive the caller's terminal; `--raw` is an explicit opt-in.
- `PATH` lookup for `run` happens in the CLI, as the user who runs it; the app receives an absolute path and checks it as it does for any process launch.

## Unit tests

The CLI already takes its effects injected (connection, environment, stdin, clock); the tests below use the same fake transport and record the calls made.

| Test class | Tests | Covers |
| --- | --- | --- |
| `CLITests` | `testPaneReferenceResolutionOrder`, `testTitleExactBeforeCaseInsensitive`, `testPositionCountsPanesInTabOrder`, `testPrefixNeedsFourHexCharacters`, `testSessionReferenceResolvesThroughPane` | FR-CT01 |
| | `testPositionScopeIsExplicitTabThenSelfThenSelected` | FR-CT02 |
| | `testSpaceAndTabNameLadderKeepsExactNameFirst`, `testSpaceNamedTwoBeatsPositionTwo` | FR-CT03 |
| | `testAmbiguousReferenceListsCandidatesAndSendsNothing`, `testAmbiguousJsonCarriesCandidateDetails`, `testNoMatchExitsThree`, `testForbiddenLookupKeepsExitFour` | FR-CT04 |
| | `testRunSendsArgvWithoutShell`, `testRunResolvesProgramOnPathBeforeConnecting`, `testRunMissingProgramExitsTwoBeforeConnecting`, `testRunDefaultsToNewTabInSelfSpaceWithoutFocus`, `testRunSplitDownUsesAxisY`, `testRunPrintsPaneAndSessionIds` | FR-CT05 |
| | `testRunClosesCreatedTabWhenStartFails`, `testRunRefusesRemoteWorkspaceBeforeCreating`, `testRunWithoutSessionExecuteCreatesNothing` | FR-CT06 |
| | `testWaitExitsWithSessionExitCode`, `testWaitSignalExitIs128PlusSignal`, `testWaitReturnsAtOnceForExitedSession`, `testWaitTimeoutExits124AndStopsNothing`, `testWaitPaneClosedExits125`, `testWaitSessionReplacedExits125`, `testWaitInterruptExits130`, `testWaitUntilCommandUsesCommandFinished`, `testWaitReadsNoOutput` | FR-CT07 |
| | `testReadScreenAndScrollbackViews`, `testReadLinesKeepsLastN`, `testFollowAdvancesCursorAndStripsEscapes`, `testFollowRawKeepsBytes`, `testFollowGapNoticeOnStderr` | FR-CT08 |
| | `testApiListWorksWithoutConnection`, `testApiDescribeSchemaEqualsMCPInputSchema`, `testApiDescribeUnknownMethodExitsThree`, `testApiDescribeJsonShape` | FR-CT09 |
| `CLIHelpTests` | `testShortcutsListedInTopLevelHelp`, `testShortcutHelpNamesMethodsAndCapabilities`, `testExitTableListsInterruptAndSignalCodes`, `testHelpStaysWithin80Columns` | FR-CT10 |
| `MCPToolsTests` | `testInputSchemaGeneratorIsSharedWithCLI` | FR-CT09 |

## Manual checks

- From a Claude Code pane: run tests in a split, wait, read the failures, using only the shortcuts: **pending**.
- `read --follow` against a full-screen program (`htop`) for a minute: **pending**.

## Not included

- Typing into a pane by reference (`trellis send`): `session input --pane …` with short references already covers it.
- Waiting on screen text (`--until-text REGEX`): scripts poll `read` (see the example); a server-side matcher would read output on the caller's behalf and needs its own review.
- `--split left|up`: `pane.split` places the new pane right or below; see [Pane arrangement](pane-arrangement.md) for a placement parameter.
- Labels separate from titles: the pane's title is its label.
