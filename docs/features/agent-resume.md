# Resuming agent conversations

When you resume an agent pane, Trellis continues the conversation that pane was having, not just the newest one in the folder. Two Claude Code panes in the same repository each come back to their own conversation, after a relaunch, a logout or a restart of the Mac.

**Status: implemented; the manual checks below are pending.** All requirements here are P1. They extend [Coding agents](agents.md) (FR-AG01–FR-AG23); read that page first.

## Why

Today **Resume** starts an agent with its definition's `resumeArguments` (`--continue`, `resume --last`), which pick the most recent conversation in the folder (FR-AG06). With two agent panes in one folder, both resume the same conversation. The session broker keeps agents running across quit and crash (FR-R03, FR-R07), but not across logout or a restart, so after either every agent pane comes back stopped.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-AR01 | Learn each agent pane's conversation ID from the agent's own hooks, through the existing pane-scoped channel (FR-AG08). An `info` datagram gains an optional `conversation=<id>` field, sent in an `info` datagram of its own (never with `effort=` or `model=`, see [Datagram](#datagram)) and read from a fixed payload field per integration (see [Where the ID comes from](#where-the-id-comes-from)) and nothing else. A subagent's hook (`agent_id`, FR-AG19) never reports one. A receiver that predates FR-AR01 drops the datagram as malformed, as for FR-AG19, and the state datagram is unchanged. A conversation reported while a remote link was down reaches the app when the link is back: the host's helper forwards only a change, so the pane takes it from the reply to its re-attach. | Start Claude Code from the Agents view and send one prompt: `agent.runs` (with session.execute) reports the same `conversationId` as the `session_id` in Claude Code's own transcript file name under `~/.claude/projects/`. A subagent's tool call doesn't change it. An old broker still shows **Working** and **Done**. |
| FR-AR02 | Accept only a conversation ID that is safe as one argument: 1–128 bytes of ASCII letters, digits, `_`, `-` and `.`, not starting with `-` or `.`. Anything else is dropped whole, and the pane keeps the ID it had. | `conversation=../../x`, `conversation=-rf`, `conversation=a b`, an ID of 129 bytes and one with a control byte each leave the recorded ID unchanged. `conversation=ses_01JX9…` and a UUID are accepted. |
| FR-AR03 | Follow the conversation as it changes. The latest valid ID reported in a session wins: a `/clear`, a `/resume` inside the agent or a new session in the same process replaces it. An ID is never taken from terminal output, the window title or typed input. | In Claude Code, run `/clear` and send a prompt: the reported ID changes to the new conversation. `printf 'conversation=abc'` in the pane changes nothing. |
| FR-AR04 | A definition can say how to resume one conversation: `resumeConversationArguments`, up to 32 single-line arguments, exactly one of which is the whole word `{conversation}`. The placeholder is replaced by the ID as one argument, never spliced into a longer word and never passed through a shell unquoted (the line is built as in [How an agent starts](agents.md#how-an-agent-starts), each word single-quoted). A definition using the key must have `"version": 2`; version 1 definitions keep loading unchanged. Trellis reads definitions of version 1 and 2; any other version is refused as unsupported. A version 2 definition with no placeholder, two placeholders, a placeholder inside a word (`--resume={conversation}`) or more than 32 arguments is refused like any malformed definition (FR-AG02), and so is a version 1 definition that has the key (other unknown keys are still ignored, as today). | The built-in Claude Code definition has `"resumeConversationArguments": ["--resume", "{conversation}"]`. A user definition with `["--session={conversation}"]` appears in Settings → Agents as refused, with the reason "{conversation} must be a whole argument". A version 1 file with the new key is refused ("resumeConversationArguments needs version 2") and listed under **Files that couldn't be used**, as FR-AG02 does. A version 3 file is refused as unsupported. |
| FR-AR05 | **Resume** uses the pane's conversation when it knows one. A stopped agent pane with a recorded ID shows **Start <agent>** and **Resume Conversation**; one without shows **Resume Last Conversation** and uses `resumeArguments` as before. An exited agent pane's header shows **Restart** and, in place of **Resume**, **Resume Conversation** or **Resume Last Conversation** by the same rule. A definition without `resumeConversationArguments` always uses `resumeArguments`. | Two Claude Code panes in one folder, each with its own conversation: quit Trellis with **Stop sessions when Trellis quits** on, relaunch, and press **Resume Conversation** in each: each pane continues its own conversation. A Codex definition without the key shows **Resume Last Conversation**. |
| FR-AR06 | Fall back safely when the conversation can't be resumed. If the agent exits non-zero within 10 seconds of a conversation resume and before any hook event, the pane shows "Couldn't resume that conversation" with **Resume Last Conversation** and **Start New** (which starts the agent without resume arguments; these two buttons appear only in this state), and the recorded ID is kept until one of them is chosen. Exit 127 still opens the installer sheet (FR-AG12). Nothing is retried on its own. Only an exit the agent made itself counts: one Trellis caused (closing or stopping the session, `session.stop`, quitting) is no failed resume. The message is about that session, so it goes away when the pane gets a new one by any route (**Restart**, an agent opened with **This Pane**, `session.restart`). | Delete the conversation's transcript, then Resume: Claude Code exits, the pane shows the message and both buttons, and nothing restarts by itself. |
| FR-AR07 | Remember each agent pane's conversation ID across relaunch, logout and restart, in its own file, `agent-conversations.json`, keyed by pane UUID: the pane's agent ID, the machine (`local` or the host UUID), the conversation ID, when it was last reported and whether an automatic resume of it failed (FR-AR09). Owner-only, replaced atomically, with a last-known-good backup; an unreadable file is set aside as `agent-conversations.unreadable.<uuid>.json` and reads as empty; one from a newer version is never written over. Writes are batched, at most one every 2 seconds, done in the order they were asked for, and flushed at quit after the last one; the same conversation reported again refreshes its time at most every 10 minutes. An entry is removed when its pane closes or its space closes (at the next write), replaced when **Start New** is chosen and the new conversation reports its own ID, and removed at the next launch when its host has been deleted (as the directory history does, FR-DJ08). At most 500 entries are kept; past that, the least recently reported goes. | After a Mac restart, an agent pane shows **Resume Conversation**. The file is `0600` in a `0700` folder. Closing the pane removes its entry at the next write. A corrupt file is set aside, and the panes show **Resume Last Conversation**. |
| FR-AR08 | Resume agents on remote workspaces the same way. The host's broker forwards the `info` datagram over the existing link (FR-RW06), and the ID is stored on this Mac under the host's UUID. Resuming runs the agent on that host, through its helper, with the ID as one argument. An ID recorded for one host is never used on another machine. | Start Claude Code in a remote workspace, send a prompt, quit Trellis with **Stop sessions when Trellis quits** on and relaunch: once the host reconnects, **Resume Conversation** continues the same conversation on the host. (Closing the workspace's space removes its panes' entries under FR-AR07.) Point the space at another host: the pane shows **Resume Last Conversation**. |
| FR-AR09 | **Settings → Agents → Resume agent conversations when Trellis restores them**, off by default. When on, an agent pane that comes back stopped (the broker didn't keep its session, for example after a restart) and has a recorded conversation is started with **Resume Conversation** once the workspace has loaded, at most 4 at a time, in sidebar order. It applies only to panes whose session is `launch.kind: "agent"` (never to an agent typed in a shell, FR-AG15, and never to a shell, task or host pane), only on this Mac or on a remote workspace that is already connected (it never opens a connection by itself), never while the workspace is in recovery, and never while the [lock screen](lock-screen.md) shows (it waits for unlock). A pane whose session the local broker still runs, or may still run (the adoption failed, or the broker is incompatible or busy and was left running), is never resumed beside it; after **Recover Backup** the recovered panes first adopt the sessions the broker kept. A pane whose automatic resume failed under FR-AR06 isn't resumed automatically again, at this or any later launch, until it has been resumed by hand (the mark is kept in `agent-conversations.json`). The caption says that agents start without your gesture and may use your subscription. | With the setting on, restart the Mac with two Claude Code panes and one shell pane: after login and launch, both agent panes resume their own conversations and the shell pane stays stopped. With the setting off (the default) nothing starts. With six agent panes, no more than four are starting at once. |
| FR-AR10 | Report the conversation to automation. `agent.runs`, `pane.get` (its `agent` member) and `agent.state` events include `conversationId` only for grants with session.execute, and only the conversation the pane's current agent recorded on its machine (not one left by another agent the pane ran before) (the capability that already reads launch details and folders); other grants never see it. `agent.restart` and `agent.start` (with a `pane` placement on a pane that has a record) take `resume: "conversation"` as well as `resume: true` (the last conversation); `"conversation"` on a pane with no recorded ID is `INVALID_STATE` with `details.state: "noConversation"`. A new `agent.conversation` event (topic `agent`) reports `conversationId` changes, with the same scope rule, coalesced like `agent.settings`. The CLI gets `trellis agent restart --session SESSION --resume conversation`. | A grant without session.execute reads `agent.runs` with no `conversationId`. `trellis agent restart --session S --resume conversation` continues that pane's conversation. On a pane with no ID it exits with the `INVALID_STATE` status and prints `noConversation`. |
| FR-AR11 | Keep the agent wiring unchanged and the conversation private. The ID is an identifier, not content: no prompt, reply, title or file path from the conversation is read or stored. It isn't included in diagnostics, in **Export Projects & Hosts**, in layouts (`layout.export`), in the workspace file or in logs. | `grep -r <conversation id>` over the state directory finds only `agent-conversations.json` and its backup. A diagnostics export doesn't contain it. |
| FR-AR12 | Localize every new string (FR-LN): **Resume Conversation**, **Resume Last Conversation**, **Start New**, "Couldn't resume that conversation", the setting and its caption, and the refusal reasons. VoiceOver reads the buttons with the agent's name ("Resume Claude Code conversation"). | `scripts/localization-keys.py --check` reports nothing missing. |

## Where the ID comes from

| Agent | Source | Resume one conversation | Verified |
| --- | --- | --- | --- |
| Claude Code | `session_id` in the input of a turn's hooks (`UserPromptSubmit`, tool use, `PermissionRequest`, `Stop`, `StopFailure`), never `SessionStart`, `SessionEnd` or `PostModelSwitch`: Claude Code names a session as it opens, and again after `/clear`, but writes its transcript only with the first prompt, so an ID from those could name a conversation `--resume` can't find (seen 2026-12-04 in the app: a pane opened and closed without a prompt showed "No conversation found"). The broker forwards only a change. | `--resume {conversation}` | Observed (2026-12-04, Claude Code 2.1.336, `claude -p` with Trellis's hook settings and `trellis-broker agent-hook`, a stand-in receiver): two conversations in one folder each reported their own `session_id` (the name of its transcript under `~/.claude/projects/`), `--resume <that id>` continued each with its own context, and an unknown ID exited 1 within a second with "No conversation found" (FR-AR06's case). Ships with the key. |
| Codex | `thread-id` in the JSON argument `notify` appends to `agent-hook done` | `resume {conversation}` | Flag in `codex resume --help` (0.165.0); the `thread-id` match: **pending**. Ships without the key. |
| OpenCode (2.x) | The root session's `sessionID` on `session.execution.started`, sent by the bundled plugin as `session_id` with that turn's `working` event (subagent sessions are skipped as today) | `--session {conversation}` | Flag in `opencode --help` (2.3.2), which *creates* a session when the ID is unknown, so FR-AR06's fallback would not show; **pending**. Ships without the key. |
| pi | The session ID from the extension's `session_start` event, if pi exposes one | `--session {conversation}`, if pi accepts an ID | **pending**; without it pi keeps `--continue` |

Each row is checked against the agent's released version before its definition gains the key; a row that can't be verified ships without it and keeps **Resume Last Conversation**.

The hook helper still reads only its fixed fields. For Codex, which passes its payload as an argument rather than on standard input, the helper reads only the `thread-id` member of that one argument, at most 256 KB, and discards the rest.

## Datagram

```text
TRELLIS-AGENT-1 <nonce> info [effort=<level>] [model=<id>] [conversation=<id>]
```

The hook sends it only for a turn's events (`working`, `needs-input`, `done`, `error`), never for `start`, `end` or a bare `info`. Each field appears at most once; the hook sends them in this order, and a receiver accepts `effort=` and `model=` in either order, as it did before. The broker keeps the last conversation apart from the last effort and model (FR-AG19), and replays both when the app re-attaches, so a later `model=` datagram never hides the conversation. Only an app that announces the `agentConversation` feature in `hello` is sent it; an older app is not. The hook sends `conversation=` in an `info` datagram of its own: with Trellis's 32-character nonce, `TRELLIS-AGENT-1 <nonce> info conversation=<128-byte id>` is 195 bytes, within the 256-byte limit (`AgentHook.datagramLimit`), while a 128-byte ID together with a 64-byte model and an effort level would not fit. A receiver still accepts all three fields in one datagram when it fits; the broker then keeps, compares and forwards the settings and the conversation apart, each with its own rate budget, and the app applies both.

## Resuming after a restart

```text
stopped agent pane (restored)
  ├─ recorded conversation, definition has resumeConversationArguments → "Resume Conversation"
  │     └─ auto-resume setting on, local or connected host, not locked → started once, ≤ 4 at a time
  └─ otherwise → "Resume Last Conversation" (resumeArguments), as FR-AG06
```

Automatic resume is the one exception to "restored workspaces start stopped" (see [Contract changes](#contract-changes)): it is off by default, limited to agent panes, never replays typed input, and starts the agent exactly as the **Resume Conversation** button would.

## API and CLI

| Change | Where |
| --- | --- |
| `conversationId` (session.execute only) on agent runs | `agent.runs`, `pane.get` → `agent`, `agent.state` |
| `resume: true \| "conversation"` | `agent.restart`, `agent.start` (pane placement) |
| `agent.conversation` event, topic `agent` | [Events](../api/events.md), coalesced per resource within 250 ms |
| `INVALID_STATE` `details.state: "noConversation"` | `agent.restart`, `agent.start` |
| `--resume conversation` | `trellis agent restart`, `trellis agent start` |

The methods are declared in `MethodCatalogV2+Agents` (no new method; new parameter values and result members), so MCP tools and CLI help follow.

## Persistence and privacy

- `agent-conversations.json`, schema 1: `{"schemaVersion": 1, "entries": [{"paneId", "agentId", "machine", "conversationId", "reportedAt", "autoResumeBlocked"}]}` (`autoResumeBlocked` is omitted when false). Single writer, atomic replace, backup, `0600`/`0700`, recovery for unreadable or newer files, as every other state file ([Persistence](../architecture/persistence.md)).
- The workspace file is unchanged, so FR-AG05 still holds for it and an older Trellis opens the workspace as before; it just doesn't know the IDs.
- A conversation ID lets someone with access to your account resume that conversation, which the agent's own files already allow. It is treated like a folder path: shown only to grants with session.execute, never logged or exported.

## Security

- The ID comes only from the nonce-authenticated hook channel, never from terminal output (INT-06).
- It is validated (FR-AR02) before it is stored and again when the file is read, and it is always one argv element (rules: "Build processes from an executable plus an argument array").
- Automatic resume (FR-AR09) never starts anything the user didn't start before in that pane, with the same agent definition, on the same machine.

## Contract changes

Applied with the implementation: agents.md, workspace.md (FR-R01), rules.md, CLAUDE.md and the API pages say what follows.

- **FR-AG05** (agents.md): the workspace still stores only the agent's ID, host and folder, but the conversation ID is now persisted beside it, in `agent-conversations.json`. Update FR-AG05 to say so and link here.
- **FR-AG06** (agents.md): the restored pane's button is **Resume Conversation** when a conversation is recorded; **Resume Last Conversation** otherwise.
- **FR-AG08 / FR-AG19** (agents.md, "How state reaches the tab"): the `info` datagram gains `conversation=`; the hook reads `session_id` (Claude Code) and `thread-id` (Codex) as well.
- **Agents Trust and safety** ("Nothing from the conversation reaches Trellis", and "the socket accepts nothing but an event name and … a model ID"): add that the conversation's identifier does, and nothing else.
- **Architecture rule "Restored workspaces start stopped"** (rules.md, CLAUDE.md) and **FR-R01**: add the FR-AR09 exception, opt-in, for agent panes only.
- **Agent definition schema**: version 2 with `resumeConversationArguments` (agents.md, "Agent definitions" table).
- **API**: `agent.restart`/`agent.start` `resume` values, the `conversationId` member and the `agent.conversation` event (methods.md, events.md, resources.md).

## Unit tests

| Test class | Tests | Covers |
| --- | --- | --- |
| `AgentHookTests` (TrellisBrokerTests) | `testConversationSentInItsOwnInfoDatagram`, `testInfoDatagramAcceptsConversationAfterModel`, `testConversationReadFromClaudeSessionIdOnly`, `testSubagentHookReportsNoConversation`, `testCodexThreadIdReadFromNotifyArgument`, `testOversizedNotifyArgumentIsNotRead`, `testOldDecoderDropsConversationDatagram` | FR-AR01, FR-AR03 |
| `AgentHookReviewTests` (new, TrellisBrokerTests) | `testConversationIdRejectsTraversalLeadingDashSpacesAndControlBytes`, `testConversationIdLengthBoundary128`, `testDuplicateConversationFieldRejected`, `testLongestConversationDatagramFitsLimit` | FR-AR02 |
| `AgentTests` (TrellisCoreTests, catalog and command classes) | `testVersion2DefinitionWithConversationPlaceholderLoads`, `testPlaceholderMustBeWholeArgument`, `testTwoPlaceholdersRefused`, `testVersion1WithNewKeyRefused`, `testVersion3Refused`, `testResumeLineSubstitutesOneQuotedArgument` | FR-AR04 |
| `AgentConversationStoreTests` (new, TrellisCoreTests) | `testLatestReportWins`, `testEntriesSurviveReload`, `testFileIsOwnerOnlyAndAtomic`, `testCorruptFileSetAsideReadsEmpty`, `testNewerVersionNeverOverwritten`, `testWritesBatchedEveryTwoSeconds` (injected clock), `testClosingPaneRemovesEntry`, `testDeletedHostRemovesEntries`, `testEvictsLeastRecentPast500`, `testInvalidIdInFileDropped` | FR-AR02, FR-AR03, FR-AR07, FR-AR11 |
| `AgentLaunchFlowTests` (TrellisUITests) | `testStoppedPaneWithConversationOffersResumeConversation`, `testPaneWithoutConversationOffersResumeLast`, `testDefinitionWithoutKeyUsesResumeArguments`, `testFastFailedResumeShowsFallbackAndKeepsId`, `testExit127StillOpensInstaller`, `testStartNewReplacesIdAfterFirstReport` | FR-AR05, FR-AR06 |
| `BrokerTransportReviewTests` (TrellisTerminalTests) | `testResumeHandsOverTheConversationTheLinkMissed` | FR-AR01 |
| `AgentAutoResumeTests` (new, TrellisUITests) | `testOffByDefaultStartsNothing`, `testResumesOnlyAgentPanesWithConversation`, `testAtMostFourStartingAtOnce`, `testSkipsDisconnectedRemoteWorkspace`, `testWaitsForUnlock`, `testSkipsWorkspaceInRecovery`, `testFailedAutoResumeNotRepeatedNextLaunch`, `testShellTypedAgentNeverAutoResumed`, `testPaneWhoseSessionTheBrokerStillRunsIsNotResumed`, `testUnlistedBrokerLeftRunningResumesNoLocalPane`, `testRecoverBackupAdoptsKeptSessionInsteadOfResuming`, `testAgentStoppedByTrellisIsNoFailedResume`, `testReplacedSessionAnswersTheFallback` | FR-AR06, FR-AR09 |
| `AutomationV2AgentTests` (TrellisUITests) | `testConversationIdHiddenWithoutSessionExecute`, `testRestartResumeConversation`, `testRestartResumeConversationWithoutIdIsInvalidState`, `testConversationEventScopedAndCoalesced` | FR-AR10 |
| `CatalogV2Tests` / `CLIHelpTests` | `testAgentRestartResumeAcceptsConversation`, `testCLIResumeConversationFlag` | FR-AR10 |
| `BrokerEndToEndTests` / `AgentAutoResumeTests` | `testConversationSurvivesReattachAfterLaterModelInfo`; `testSkipsDisconnectedRemoteWorkspace` (an ID recorded for this Mac is never used on the host; nothing resumes before the host's kept sessions are reconciled). Forwarding over a real remote link has no automated test: **pending** with the remote manual check. | FR-AR08 |
| `DiagnosticsTests` | `testDiagnosticsOmitConversationIds` | FR-AR11 |
| `LocalizationTests` | existing key check covers the new strings | FR-AR12 |

The store tests inject the clock and the file system; the UI and automation tests run small fake agent scripts in real PTYs. None starts a real agent.

## Manual checks

- Claude Code reports an ID that `--resume` accepts: observed with 2.1.336 (`claude -p`, see the table above). Codex, OpenCode and pi: **pending**. An interactive Claude Code in the app's panes: **pending**.
- Two Claude Code panes in one folder resume their own conversations after a real Mac restart, with FR-AR09 on and off: **pending**.
- A remote workspace agent resumes after the host reboots: **pending**.
- VoiceOver reads the resume buttons with the agent's name: **pending**.

## Not included

- Resuming programs other than agent definitions (editors, `ssh`, dev servers). A restored shell pane starts in its last directory (FR-SI07) and nothing more.
- Choosing an older conversation from a list; the agent's own picker (`claude --resume` without an ID) does that.
- Resuming an agent typed in a shell (FR-AG15): its session is a shell, and it isn't saved as an agent pane.
- Restoring the agent's flags (`--model`, permission modes) from the original launch: the definition's arguments are used, as today.
