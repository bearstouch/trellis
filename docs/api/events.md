# Events

Events report changes to the workspace and the live state the UI shows, so an orchestrator can wait for "agent needs you", "command finished" or "task done" instead of polling a terminal. Events are delivered by subscription on the socket, and by `events.poll` on any transport, including MCP.

## Envelope

```json
{"sequence": 4182, "instanceId": "…", "type": "agent.state", "topic": "agent", "at": "2026-11-11T14:02:11.402Z",
 "resource": {"kind": "session", "id": "…"}, "spaceId": "…",
 "data": {"paneId": "…", "agentId": "trellis-claude-code", "state": "needsInput", "previous": "working"}}
```

`data` holds typed JSON (numbers as numbers). Events never carry terminal output (except the `output` topic), typed input, command text, environment values or secrets. `resource.id` is a lowercase UUID, an agent or task ID, or absent where there is no single resource (`space.reordered`: `{"kind": "workspace"}`; `appearance.changed`). `spaceId` is present on every event whose resource lives in a space. A pushed event also carries its `subscriptionId`.

The stream has its own `sequence` (from 1 per app instance) and a replay ring of the last **2,000** events. Protocol 1's topics, aliases and string `data` are gone ([Migration](migration.md#methods)).

## Topics and types

| Topic | Types | `data` | Needs |
| --- | --- | --- | --- |
| `workspace` | `space.created/updated/deleted/reordered`, `tab.created/updated/deleted/reordered/layoutChanged`, `pane.created/updated/deleted` | `revision` (spaces and tabs; `space.reordered`: the workspace's); `changed: [field names]` on updates (space: `name`, `tabIds`, `activeTabId`, `project`, `machine`; tab: `title`, `color`, `activePaneId`, `projectKey`; pane: `title`, `sessionId`, `focused`, `maximized`); panes carry `tabId` (and `sessionId` when created). `tab.reordered`'s resource is the space | workspace.read |
| `selection` | `selection.space/tab/pane` | resource is the selected one; `selection.pane` has `tabId` | workspace.read |
| `session` | `session.state` (`state`, `previous`), `session.exited` (`state`, `exitCode`), `session.replaced` (restart: `previousId`), `session.launchChanged` (`launch.kind`), `session.resized` (`columns`, `rows`: the app's terminal grid changed; a [mirror](#mirroring-a-session) attaches again) | all carry `paneId` | workspace.read |
| `attention` | `pane.needsInput` (`reason`: `password` or `attention`, or `cleared: true`; a bell is `attention`, FR-T06), `pane.progress` (`state`, `percent?`, or `cleared: true`), `pane.programStatus` (`state`, `kind?`, `progress?`, `app?`, `recordId?`, and `title?`, `msg?` with session.output.read; or `cleared: true`; FR-PS10), `tab.busy` (`busy`) | pane events carry `sessionId` | workspace.read |
| `shell` | `command.started`, `command.finished` (`exitCode?`, `durationMs`), `folder.changed` (`path`, which needs session.execute) | resource is the session; `paneId` | workspace.read |
| `agent` | `agent.state` (`state`, `previous`, `since`: when the run entered `state`, as `agent.runs` reports it; `conversationId` with session.execute only, FR-AR10), `agent.settings` (`model?`, `effort?`), `agent.conversation` (`conversationId`, with session.execute only; FR-AR10), `agent.started`, `agent.ended`, `agent.availability` (`status`: installed, missing, checking or unknown; `hostId` for a host) | `agentId`; pane-level ones are about the session and carry `paneId` | workspace.read (+ the host's rules for a host's availability) |
| `remote` | `remote.link` (`state`, `attempt?`, `nextAttemptAt?`, `reason?` for `needsInput` and `disconnected`: a [reason code](resources.md#remote-link-reasons)), `remote.helper` (`status`: current, outdated, missing, unsupported or unknown) | resource is the host | host.read, host in scope at its current connection |
| `project` | `project.created/updated/deleted` (`revision`, `changed?`), `project.launched` (`spaceId`, `target.kind`, `hostId?`, `folder?`) | — Changes and launches made in the app and through `project.*` alike | project.read, project in scope |
| `task` | `task.run` (`phase`: submitted, running, finished or cancelled; `exitCode?`, `durationMs?`) | resource is the task ID (`file:<name>` or `detected:<name>`); `paneId`, `sessionId`. Runs started in the app and through `task.run` alike | task.read |
| `host` | `host.created/updated/deleted` (`connectionRevision`, `revision`, `changed?`) | — | host.read, host approved |
| `appearance` | `appearance.changed` | `mode`, `lightThemeId`, `darkThemeId`, `effectiveThemeId`, `revision` | theme.read |
| `grant` | `grant.changed` (the subscriber's own grant was edited) | `revision` | none |
| `output` | `session.output` (`base64`, `cursor`, `nextCursor`, `gap`) — not in the replay ring, no `sequence` | — | session.output.read |

## Delivery and redaction (API2-07b)

Every delivery (push, replay or poll) re-reads the grant and checks the event against it, so revocation, expiry and a narrowing edit apply to the very next event.

- **Topic capability:** the topic's capability in the table above.
- **Space scope:** every event whose resource lives in a space carries `spaceId` and is delivered only to grants that can see that space, including a `created` scope's own spaces (scoped grants get `space.*` events for their own spaces); a closed space's events, its `space.deleted` included, stay visible in polls and replays to the grant that created it after the space left its scope). `space.reordered` reveals every space's place, so it needs all-spaces scope.
- **Host scope:** `remote.*` and a host's `agent.availability` need host.read and the host approved **at its current connection revision**; `host.*` needs host.read and the host approved at all, so a grant learns that its approval went stale.
- **Project scope:** `project.*` needs project.read and the project in project scope.
- **Fields:** `folder.changed`'s `path` and `project.launched`'s `folder` need session.execute; `project.launched`'s `hostId` needs the host in scope. Without them the field is omitted and the event is still delivered.
- **Never sent:** command lines, program names, task commands, project commands and folders in `project.updated` (only the names of changed fields), environment values, the path an agent was found at, and the words the app shows for a remote link (only the [reason code](resources.md#remote-link-reasons) is sent).
- **Volume:** live status — `pane.needsInput`, `pane.progress`, `pane.programStatus`, `tab.busy`, `agent.state`, `agent.settings`, `agent.conversation` and `session.resized` — is coalesced per resource and type: the first change goes out at once, later ones within **250 ms** wait, and only the latest is sent when the window ends (the final state is never dropped, and it goes out before an event that ends its resource — `pane.deleted`, `tab.deleted`, `space.deleted`, `session.replaced`, `session.exited`, `agent.ended`; a change back to what was last sent is nothing). `agent.state`'s `previous` is the state clients were last told; a return to that same state with a newer `since` (a new prompt within the window) is still sent, with `previous` equal to `state`, so an answer's `expectedStateSince` can name it (FR-MC14). Shell events are one per mark, never coalesced and never per output chunk. Marks replayed from a kept session (FR-R03) describe commands that ran while Trellis was closed and produce no events.

## Subscribing (socket)

`events.subscribe {topics, resourceIds?, spaceIds?, afterSequence?, instanceId?}` returns `{subscriptionId, sequence, instanceId}`; events then arrive as `events.event` notifications. It needs each requested topic's capability (`PERMISSION_DENIED` with `details.missing` otherwise) and is socket-only: MCP follows events with `events_poll`.

Replayed events (from `afterSequence`) are pushed **before** the `events.subscribe` reply, so a client may see `events.event` notifications carrying a `subscriptionId` it hasn't been told yet. Buffer them until the reply arrives, then match on `subscriptionId`.

- `resourceIds` names spaces, tabs, panes or sessions in scope and matches the event's resource, its pane, session or tab, or its space. `spaceIds` matches the event's space; events without one (hosts, projects, appearance, grant, this Mac's agent availability) never match a space filter.
- Up to 16 subscriptions per connection. With `afterSequence`, retained matching events after it are replayed first (each once); a client too far behind gets `events.gap {subscriptionId, instanceId, oldestSequence, action: "resnapshot"}` and should call `workspace.get`. An `afterSequence` newer than the stream, or an `instanceId` from another app instance, is `INVALID_CURSOR`.
- `events.unsubscribe {subscriptionId}` returns `{deleted: {kind: "subscription", id}}`; another connection's subscription is `NOT_FOUND`.
- A slow client whose outbound queue passes 1 MiB is disconnected and loses its subscriptions.
- When the grant is edited, `grant.changed` reaches its own subscribers first; then, for a narrowing edit, subscriptions whose topics the grant may no longer follow end. Others stay and are filtered per event.

## Polling (any transport)

`events.poll {topics, spaceIds?, afterSequence?, instanceId?, timeoutMs?, limit?}` returns `{events, nextSequence, instanceId, gap?}`. It waits up to `timeoutMs` (0–25,000, default 0) for the first matching event the grant may see, then returns everything available up to `limit` (1–500, default 100). Without `afterSequence` it starts from now.

- `nextSequence` is what to pass as `afterSequence` next: the last returned event, or the newest event scanned (events the filter skipped are never scanned again).
- A stale `afterSequence` (evicted from the ring) returns no events, `gap: {oldestSequence, action: "resnapshot"}` and `nextSequence` at the stream's end: read `workspace.get`, then poll from there. A changed `instanceId` (the app restarted) is `INVALID_CURSOR` with `details.instanceId`: start over from `workspace.get`.
- It never returns `output` events (`topics: ["output"]` is `-32602`) — use [`session.readOutput`](#reading-output) with a cursor.
- A waiting poll suspends only itself: on the socket it is answered out of order (JSON-RPC replies carry their `id`) while the connection keeps serving later frames, and it never holds the main actor. At most **4** polls may wait per grant at once; more is `LIMIT_EXCEEDED` (retryable). Revocation ends a waiting poll with `AUTH_REQUIRED`, and closing the connection cancels it.

This is how MCP clients follow live state: the `events_poll` tool.

## Reading output

`session.readOutput {id, view, cursor?, maxBytes?}` (API-05) needs session.output.read (and, for a remote workspace session, its host in scope). `view` is required:

| View | Returns | Notes |
| --- | --- | --- |
| `screen` | `{view, text, capturedAt, truncated, historyNotice}` | Plain text of the visible screen, terminal controls stripped |
| `scrollback` | Same as `screen` | Plain text of the retained history; if it's too long, the newest text is kept up to `maxBytes` |
| `stream` | `{view, base64, nextCursor, truncated, gap, capturedAt}` | Raw PTY bytes, base64-encoded, from an opaque cursor |

- `maxBytes` defaults to 64 KiB and can go up to 256 KiB. Only `stream` takes a `cursor`.
- `screen` and `scrollback` are display snapshots; they can't reconstruct every byte the process wrote.
- `stream` bytes are raw and untrusted. Escape sequences are the caller's problem, and so is a UTF-8 character split across two reads.
- Stream cursors belong to one session and one app instance. A cursor from another session or instance is `INVALID_CURSOR`, and a restart invalidates every cursor. A session with no output yet returns an empty read with a cursor at offset 0.
- When output older than the cursor has been evicted, the read sets `gap: true`.

The journal behind `stream` is an in-memory ring with a global budget of **8 MiB** shared by all sessions; the oldest output is evicted first, and it is never persisted. Output replayed from the session broker when a kept session is reattached (FR-R03), and text restored from the scrollback file (FR-R04), are display only: they never enter the journal and are never streamed. A reattached session's journal starts with its first live output.

### The output topic

`events.subscribe {topics: ["output"]}` (socket only, needs session.output.read) pushes `session.output` events with `base64`, `cursor`, `nextCursor` and `gap`; they have no `sequence` and aren't replayed. At most 8 MiB of output is in flight to clients at once: output beyond it is dropped, and the session's next output event has `gap: true`; read the missed bytes with `session.readOutput` from the last `nextCursor`. Each connection has a 1 MiB outbound queue, and a client that falls further behind is disconnected.

### Mirroring a session

`session.attachMirror {id}` (FR-MC11, needs session.output.read, and for a remote workspace session its host in scope) answers what a client needs to show the same screen as the app: `columns` and `rows`, `repaint` (base64 escape sequences: a reset, the normal screen with up to 256 KiB of its scrollback, and the alternate screen when one is in use, with colors and attributes), `modes` (the scroll region, cursor, pen, keypad, mouse, focus, bracketed-paste and cursor-visibility modes), `scrollbackTruncated`, and `cursor`, a `stream` cursor. Write `repaint` and then `modes` into a fresh terminal of that size, then the output from `cursor` (`session.readOutput` or the output topic).

- The repaint is generated from the app's own terminal, not replayed from the journal, so a screen a full-screen program drew long ago is still exact. The repaint and the cursor are read at one moment on the main thread, where output is parsed and journaled together, so no byte is missing or drawn twice.
- Over [mobile connect](../features/mobile-connect.md#on-the-connection) the link paces a mirror's output and the phone acknowledges it with `link.outputAck`, a link-level notification that never reaches protocol 2; the socket and MCP are unchanged.
- Attaching changes nothing: not the session's size, not its PTY, not the session broker's client. When the app's terminal is resized, a `session.resized` event (the `session` topic) gives the new `columns` and `rows`: attach again. A client that wants the session at its own size asks for it with `session.setViewSize` (below).
- The cursor follows the `stream` rules: a gap means output was evicted (attach again), and after an app restart it's `INVALID_CURSOR` (attach again).
- Not restored: character sets (line drawing), tab stops, OSC 8 hyperlinks, inline images, the window title and the cursor's shape. Programs redraw them as they need them.

### Sizing a session for a viewer

`session.setViewSize {id, size: {columns, rows}}` (FR-MC21, needs session.output.read, and for a remote workspace session its host in scope) asks the app to give the session that grid while the caller views it, so a small screen shows text at a readable size instead of shrinking the app's grid. The app's terminal for the session then uses at most that many columns and rows: fewer when its pane is smaller, never more. The rest of the pane is left empty, and a strip at the top of the pane names the grant that sized it, with **Use This Mac's Size**. The result gives the grid the session has now (`columns`, `rows`) and `sizedFor`: `"you"`, `"another"` (another connection's size applies, which is never named), or `null` (the app's own size).

- The program sees an ordinary resize (`SIGWINCH`), and `session.resized` reports it, as for any resize in the app. While the size applies the app's window and pane can change without another resize, unless the pane becomes smaller than the size.
- A size lasts while the connection that set it is open and signed in: closing the connection, or calling again without `size`, gives it back. So does the end of its authentication while the connection stays open: the grant was narrowed (at once), it expired or was revoked (`AUTH_REQUIRED` on the next call at the latest), or the connection signed in again. With several, the latest call's applies, and the one before it applies again when it's given back.
- **Use This Mac's Size** in the app gives back every size set for that session; a later call sets one again. A session that ends drops its sizes; its restarted session starts at the app's size.
- It is not saved: a size never outlives the connection or the app.

Subscriptions and polls aren't a lossless audit log. A correct client detects gaps and resynchronizes (`workspace.get`, then poll or read from there), and never assumes it has seen the complete history (FR-A05).

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| API2-07a | Live-state events are emitted by their sources. | Agent hook events, shell-integration marks, OSC 9;4, input waits, remote link changes, task run phases and project launches each produce their event within 250 ms in tests with fakes. |
| API2-07b | Events are redacted by scope and capability. | A grant without host.read gets no `remote.*`; a `created`-scope grant gets no events from other spaces; `folder.changed` has no path without session.execute; no event contains command text. |
| API2-07c | `events.poll` works on the socket and MCP. | With `timeoutMs: 2000` and an agent state change after 500 ms, the call returns that event; with none it returns empty after 2 s; a stale `afterSequence` returns `gap`. |
| API2-07d | Restarts and launch changes are visible. | `session.restart` emits `session.replaced` with `previousId`; reconfiguring a stopped pane (agent restart, host connect) emits `session.launchChanged`. |
