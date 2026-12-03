# Pasting images into a pane

Coding agents read screenshots and diagrams from files. When the clipboard holds an image, pasting into a pane saves it as a PNG file and inserts that file's path, so you can take a screenshot and hand it to an agent with ⌘V. In a remote workspace, the image is copied to the host first and the host's path is inserted.

**Status: proposed (draft), not implemented.** All requirements here are P1.

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-IP01 | Paste an image when the clipboard holds one and no text. ⌘V, **Edit → Paste** and the pane's context-menu Paste check the general pasteboard: if it has plain text, today's text paste runs (FR-C03, FR-C04) whatever else it holds; if it has no text but has image data (PNG, TIFF, JPEG, HEIC, GIF, BMP or WebP), the image paste runs. File URLs (files copied in Finder) are unchanged by this page. **Edit → Paste Image** (unbound by default, rebindable) runs the image paste even when text is present too. | Take a screenshot to the clipboard (⌃⇧⌘4) and press ⌘V in a shell: a path is inserted. Copy text and an image together from a web page: ⌘V pastes the text; **Paste Image** pastes the image. An empty clipboard does nothing, as today. |
| FR-IP02 | Decode within limits, then write a clean PNG. The image is decoded with the same limits as inline images (FR-IM04: at most 10,000 pixels a side and 40 megapixels, checked from the header before decoding), converted to sRGB, and written as PNG containing only pixels and an sRGB profile: EXIF, GPS, XMP, comments and every other metadata are dropped. Animated images keep their first frame. A PNG over 25 MiB is refused with its size; nothing is written. | A JPEG with GPS EXIF pastes as a PNG in which `mdls`/`exiftool` find no GPS, camera or date tags. A 12,000-pixel-wide image is refused with "Images can be at most 10,000 pixels wide". |
| FR-IP03 | Review before writing, unless turned off. The image paste opens a sheet on the pane with a thumbnail, the pixel size and file size, the target pane (as the paste review names it, FR-C04), where the file will be saved (this Mac or the host's name) and the exact text that will be inserted. **Paste** writes the file and inserts the path; **Cancel** or Esc writes nothing and sends zero bytes. **Settings → Sessions → Review pasted images** (on by default) skips the sheet when off; size and pixel limits still apply and still show an error. | Cancel leaves no file in the paste folder and nothing typed. With the setting off, ⌘V inserts the path at once. |
| FR-IP04 | Save local pastes privately and briefly. Files go to a folder under the user's temporary directory, `com.bearstouch.trellis/pasted-images/<state-dir id>/` (one per [state directory](../architecture/persistence.md), so development instances don't share), created `0700`; each file is `0600`, named `trellis-paste-<yyyyMMdd-HHmmss>-<6 random hex>.png`, written atomically. Files older than 24 hours are deleted at launch and before each paste; above 200 files or 500 MB the oldest are deleted first. Nothing else deletes them early, so an agent can still read a path pasted before Trellis quit, while kept sessions run (FR-R03). | Two pastes in the same second get different names. A file dated 25 hours ago is gone after the next paste. `ls -l` shows `-rw-------`. |
| FR-IP05 | Insert the path through the path route. The inserted text is the file's path as **Paste Escaped Path** produces it for the pane's shell (FR-C05), sent with bracketed paste where negotiated (FR-C03), with no newline. In an agent pane (FR-AG04, FR-AG15) and a process pane the path is inserted unquoted when it has no character the shell route would escape, which is always true of the names in FR-IP04. Nothing is run or opened. | In zsh, ⌘V inserts `/var/folders/…/trellis-paste-20261203-101500-a1b2c3.png ` without running it. In a Claude Code pane the same path appears in the prompt and Claude Code reads the image. |
| FR-IP06 | Paste into a remote workspace pane on its host. In a pane of a [remote workspace](remote-workspaces.md), the PNG is copied to the host through the remote helper's file transfer (the channel FR-FB10 uses), into `~/.trellis/paste/` (created `0700`, file `0600`, same name rule), and the host's absolute path is inserted. The sheet shows "Copying to <host>…" with progress and a Cancel that deletes the partial file on the host. A link that is down refuses with "<host> isn't connected" and writes nothing anywhere. On the host, files there older than 24 hours are deleted before each new paste. | In a remote workspace on `devbox`, ⌘V inserts `/home/me/.trellis/paste/trellis-paste-….png`, and `ls -l` on the host shows it `0600`. Disconnecting during the copy leaves no file in `~/.trellis/paste/`. |
| FR-IP07 | Refuse where the path couldn't be read. A plain SSH pane (a saved host's pane, or a pane started straight into `ssh`, `mosh` or `autossh`, as FR-SI09 defines it) refuses an image paste with "Images can only be pasted into panes on this Mac or in a remote workspace", and offers nothing to send. The image paste is also refused, like a file drop (FR-C08), when the pane's session isn't running, while a tab rename or the command palette owns the keyboard, and while another sheet is open on the window. | ⌘V with an image in a saved host's pane shows the message and sends zero bytes. In a stopped pane it does nothing. |
| FR-IP08 | Keep the image out of logs and state. Image bytes, thumbnails and paths of pasted images are never logged, never written to the workspace, diagnostics or the scrollback file other than as text the pane itself shows, and never sent anywhere but the pane's own host. | Export diagnostics after a paste: no `trellis-paste` name appears. |
| FR-IP09 | Make it accessible and localised. The sheet's thumbnail is described ("Image, 1440 by 900 pixels, 312 KB"); **Paste** is the default button; errors are text with a symbol. All UI text goes through `L(…)` (FR-LN). | VoiceOver reads the description, the destination and the path before **Paste**. |

## Where the image goes

| Pane | Saved to | Inserted |
| --- | --- | --- |
| Local shell, process or agent pane | this Mac, FR-IP04 folder | local path, shell-escaped for shells (FR-C05) |
| Remote workspace pane (shell or agent) | the host, `~/.trellis/paste/` | the host's path |
| Saved host or `ssh`/`mosh`/`autossh` pane | — | refused (FR-IP07) |
| A local shell in which `ssh` was typed by hand | this Mac | the local path (see known limits) |

## Persistence and privacy

- Pasted images are temporary files, not Trellis state: no index of them is kept, and they're deleted by age and count (FR-IP04, FR-IP06), not when a pane closes, because the program that received the path may outlive the pane.
- Metadata is stripped before anything is written (FR-IP02), so a phone photo's location never reaches the disk or a host.
- The remote copy reaches only the workspace's own host, through the helper channel already authenticated for that host (FR-RW); no other network connection is made.

## Security

- The clipboard is read only on the user's paste gesture. Terminal output can't trigger an image paste, and programs still can't read the clipboard (FR-C09).
- Decoding uses the inline-image path's limits and bitmap-only decoders (FR-IM04); a crafted image is refused before decoding.
- The file name is generated by Trellis, never taken from the clipboard, so no path from the pasteboard is ever written to or inserted.
- The host folder is created by the helper with `0700`, refusing to follow a symbolic link at `~/.trellis/paste`.

## Contract changes

- FR-C01/FR-C03: ⌘V with an image-only clipboard pastes the image's path instead of nothing.
- [Roadmap → Not planned](../project/roadmap.md#deferred-scope-p1p2): the list of the only transfers gains "a pasted image copied to a remote workspace's host (FR-IP06)"; the same sentence should also name the Files view copies (FR-FB10–FR-FB14), which it currently omits.
- `remote.helper.remove` / **Remove Helper…** ([Methods → remote](../api/methods.md)) also deletes `~/.trellis/paste` on the host.
- [Keyboard shortcuts](keyboard-accessibility.md#default-shortcuts): **Paste Image**, unbound by default.

## Unit tests

The pasteboard, the temporary directory, the clock and the transfer destination are injected; tests never touch the real clipboard or `$TMPDIR`.

| Test class | Tests | Covers |
| --- | --- | --- |
| `ImagePasteTests` (new, TrellisCoreTests) | `testTextWinsOverImageOnPlainPaste`, `testImageOnlyClipboardChoosesImagePaste`, `testPasteImageActionIgnoresText`, `testEmptyClipboardDoesNothing`, `testFileURLsAreUnchanged` | FR-IP01 |
| | `testRefusesOversizedDimensionsFromHeader`, `testWritesPNGWithoutEXIFGPSXMP`, `testConvertsToSRGB`, `testAnimatedImageKeepsFirstFrame`, `testRefusesPNGOver25MiB` | FR-IP02 |
| | `testFolderAndFilePermissions`, `testNamesAreUniqueWithinOneSecond`, `testDeletesFilesOlderThan24Hours`, `testEvictsOldestOverCountAndSize`, `testFolderIsPerStateDirectory`, `testAtomicWriteLeavesNoPartialFile` | FR-IP04 |
| | `testRemoteCopyUsesHelperDestinationAndHostPath`, `testRemoteCancelDeletesPartialFile`, `testRemoteDisconnectedWritesNothing`, `testRemoteCleanupDeletesOldFilesBeforePaste` | FR-IP06 |
| `TerminalPasteTests` (TrellisCoreTests) | `testImagePathUsesEscapedPathRouteForShell`, `testImagePathInAgentPaneIsUnquoted`, `testImagePathHasNoTrailingNewline` | FR-IP05 |
| `ImagePasteReviewTests` (new) | fuzzed and truncated PNG/JPEG/HEIC/WebP headers never crash and write nothing; a symbolic link at the paste folder is refused | FR-IP02, Security |
| `NativeTerminalPasteTests` (TrellisTerminalTests) | `testImagePasteSendsBracketedPathOnlyToFocusedPane` | FR-IP05 |
| `WorkspacePasteTests` (TrellisUITests) | `testImagePasteCancelSendsZeroBytesAndWritesNoFile`, `testImagePasteRefusedLikeFileDrop` (rename, palette, sheet, stopped pane; shares the rules of `TerminalFileDropTests`) | FR-IP03, FR-IP07 |
| `ImagePasteFlowTests` (new, TrellisUITests) | `testReviewSheetShowsDestinationAndText`, `testReviewOffInsertsImmediately`, `testSSHPaneRefusesWithMessage`, `testStoppedPaneAndOpenSheetRefuse`, `testRemoteWorkspaceInsertsHostPath` | FR-IP03, FR-IP06, FR-IP07 |
| `DiagnosticsExportTests` | `testPastedImageNamesNotInDiagnostics` | FR-IP08 |
| `KeyboardShortcutTests` | `testPasteImageIsUnboundByDefaultAndRebindable` | FR-IP01 |
| `BrokerRemoteWriteTests` | `testPasteFolderCreatedOwnerOnlyAndRefusesSymlink`, `testHelperRemoveDeletesPasteFolder` | FR-IP06, Contract changes |
| `LocalizationTests` | the new keys are in every table | FR-IP09 |

## Manual checks

- Screenshot to clipboard, ⌘V into Claude Code, Codex and OpenCode panes on this Mac; the agent reads the image: **pending**.
- The same into a remote workspace on a real Linux host: **pending**.
- VoiceOver walk of the sheet: **pending**.

## Not included

- Pasting images into plain SSH panes (no way to deliver the file), or as inline image data typed into the terminal.
- Dragging images from other apps (only Finder file drops exist, FR-C08), and pasting several images at once.
- Keeping pasted images beyond the clean-up rules, or a history of them.

Known limit: a host reached by typing `ssh` in a local shell isn't detected, so the image is saved on this Mac and its local path is inserted, which the host can't read (as FR-C08 does for dropped files).
