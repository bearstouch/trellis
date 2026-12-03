# Terminal sessions, copy, paste and search

All requirements here are P0.

## Sessions

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-S01 | Run configurable local shells with real PTY behavior. A local login shell gets `SHELL` set to the shell actually started, unless the pane sets its own, and bash also gets `BASH_SILENCE_DEPRECATION_WARNING=1`, so macOS's "default interactive shell is now zsh" notice doesn't appear for a shell chosen in Settings. | The default login shell, Ctrl-C, Ctrl-D, job control, resizing and process exit all work. With bash chosen in **Settings → Sessions → Shell**, a new tab shows no zsh notice and `echo $SHELL` prints `/bin/bash`, whatever the account's login shell. |
| FR-S02 | Render ordinary terminal applications reliably. | Exercise vim, less, top, colors, the alternate screen, mouse reporting and Unicode. Text styles, ligatures and Unicode widths are detailed in FR-TX01–FR-TX04. |
| FR-S03 | Show session status and exit code, and allow an explicit restart. | A process that exits with code 7 stays visible, and restarting gives a fresh session ID. |
| FR-S04 | Keep bounded scrollback and search per pane. | Search forward and backward through retained text, and say when older output has been evicted. |
| FR-S05 | Let new sessions set a working directory and environment. | Launch in a directory whose name contains spaces, with an override variable. Inaccessible paths are rejected before any process is created. |

Session states and process handling are described in [Sessions and processes](../architecture/sessions.md). Run `swift run Trellis --fixture` to see a fixed shell that exits with code 7 (FR-S03).

## Text rendering

These requirements are P1. They refine FR-S02 for text. The settings are described in [Keyboard, settings and accessibility](keyboard-accessibility.md#settings).

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-TX01 | Draw font ligatures on the cell grid, controlled by a **Ligatures** setting that is on by default. | With JetBrains Mono (the bundled font with programming ligatures), `->`, `!=` and `<=>` show joined glyphs, and text after them keeps its columns. Turning the setting off shows the separate characters, because it disables the `calt`, `liga` and `dlig` font features. It doesn't resize the grid or reset the session. Each part of a ligature keeps its own cell's colour, so colour changes and selections don't break it; a change of face (bold or italic) does. The character under a visible cursor is always drawn on its own, so the cursor never covers half a joined glyph. |
| FR-TX02 | Render SGR text styles. | Bold (1), dim (2), italic (3), underline (4, and the styles `4:0`–`4:5`: none, single, double, curly, dotted, dashed), double underline (21), underline colour (58, reset with 59), blink (5 and 6), inverse (7), concealed (8, reset with 28), strikethrough (9) and overline (53, reset with 55) all show. Dotted and dashed underlines are drawn as a solid line, like links. Underline, strikethrough and overline cover the full width of wide characters and ligatures. Concealed text hides glyphs and decorations but keeps its background; copy, search and accessibility still read the text, because it is in the buffer. |
| FR-TX03 | Let users choose how text styles are drawn. | **Bold as bright colors** draws bold text in ANSI colours 0–7 with the bright colours 8–15; explicit bright colours (SGR 90–97) stay bright with it off. **Use bold fonts** and **Use italic fonts** off draw that text with the regular face. **Allow blinking text** off draws blinking text steadily; blinking also stops while Reduce Motion is on or the app is inactive. All four are on by default and apply live. |
| FR-TX04 | Give emoji and other Unicode text stable cell widths. | Each of these takes a fixed number of cells and moves the cursor by the same amount: ZWJ sequences (`👨‍👩‍👧`, 2), emoji presentation with VS16 (`❤️`, 2) and text presentation with VS15 (`☺︎`, 1), flags (`🇵🇹`, 2), skin tones (`👍🏽`, 2), combining marks (`é` written as `e` + U+0301, 1) and CJK and Hangul (`漢`, `한`, 2 each). Each is one cluster for selection, copy and search. Colour emoji fit within their two cells. |

| FR-TX05 | Draw terminals on the GPU, controlled by a **GPU rendering (Metal)** setting in Settings → Sessions that is off by default. | With the setting on, every pane that is in a space draws with SwiftTerm's Metal renderer (`appearance.get` → `rendering.metalPanes`); turning it off switches open panes to CoreGraphics live, without resetting sessions. FR-TX01–FR-TX04 and inline images (FR-IM01–FR-IM05) look the same under both renderers: ligatures follow the setting and survive colour changes, underline, strikethrough and overline cover wide characters and ligatures, and the cursor hides concealed text, sits in the visual column of BiDi rows and draws whole graphemes. If Metal can't start, or fails again within 30 s after a recovery, the pane draws with CoreGraphics without losing content and isn't switched back until the setting is turned off and on. `--renderer metal` or `--renderer coregraphics` overrides the setting for one launch, without saving it. |
| FR-TX06 | Let users choose how fast the cursor blinks. | **Blink cursor** in Settings → Appearance offers Off (the default), Slow, Normal and Fast; each phase (shown, then hidden) lasts 1.0 s, 0.7 s and 0.4 s. Normal is the rate the cursor blinked at before this setting. Under both renderers (FR-TX05) a change applies live to every pane without restarting sessions, and a running blink restarts at the new speed. Turning blinking off keeps the chosen speed for when it's turned back on. Settings saved without a speed, or with one this build doesn't know, blink at Normal. The cursor stays steady while Reduce Motion is on, without changing the saved choice. A program's cursor-style request (DECSCUSR) chooses whether the cursor blinks; the speed still applies. |

Known limits: ligatures whose font merges several characters into one glyph take the colour of their first cell. In bidirectional rows the cursor cell isn't drawn on its own, so the cursor can cover part of a joined glyph there. The automation API doesn't expose the text-rendering settings (see [Methods](../api/methods.md)); it reports which renderer each pane uses. Each Metal pane keeps its own glyph atlas, so it uses about 5 MiB more memory than a CoreGraphics pane.

## Copy

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-C01 | Support native text selection, Cmd-C, Cmd-V, and context-menu copy and paste. | Cmd-C copies when there's a selection, and with no selection it does **not** send SIGINT. Ctrl-C still sends the terminal interrupt. |
| FR-C02 | Support plain-text copy, Select All, and word and line selection. | Unicode and multiline text copy without terminal escape sequences, and Copy All covers the whole retained buffer. |
| FR-C06 | Double-click selects the whole recognized token under the pointer (smart selection): a URL, an email address, a file path with an optional `:line[:column]` suffix, a UUID, an IPv4 address with optional port, an IPv6 address, a git hash, or a quoted string when the click lands on one of its quotes. Elsewhere it selects a word as before. | Double-clicking any part of `https://en.wikipedia.org/wiki/A_(b)).` selects the URL without the trailing `).`, `src/main.swift:12:5` and `~/notes/todo.md` are selected whole, a path that soft-wraps across rows is selected across them, and wide characters keep their columns. A clock time such as `12:34:56` is not an IPv6 address. Dragging after the double-click extends from the whole token. While a program captures the mouse (mouse reporting), the double-click goes to the program. Triple-click still selects the line. |
| FR-C09 | Let programs set the clipboard with OSC 52 only where the user allows it. **Settings → Sessions → Programs can copy to the clipboard** (saved with the appearance settings) offers **Off** (the default), **From SSH sessions** and **From any program**. An SSH session is a saved host's pane, a remote workspace's pane, a pane started as `ssh`, `mosh` or `autossh` (as in FR-SI09), or a local shell whose authenticated marks (FR-SI02) say it is running one of those programs now as the only command on its line (a line with `;`, `&`, `|`, a line break or a command substitution, such as `ssh -V; cat file`, doesn't count, because local programs run from it too). **From any program** shows a risk warning with an icon and text, not color alone. The permission is checked for each write, so changing the setting or ending `ssh` applies at once. Only valid UTF-8 text from 1 byte to 1 MiB is copied; empty writes (xterm's "clear"), larger writes and other data are dropped. The selection letter (`c`, `p`, `s`…) is ignored: everything goes to the general pasteboard. Replayed and restored output never writes. Reads (`OSC 52;c;?`) are always refused and get no reply, whatever the setting. Pasting the text back still goes through paste review (FR-C04). | With **Off**, `printf '\e]52;c;%s\a' "$(printf hi \| base64)"` changes nothing anywhere. With **From SSH sessions**, the same command in a local shell changes nothing, but in `ssh host` typed in a shell with integration, in a saved host's pane, or from Claude Code or tmux on the host, ⌘V pastes `hi`; a host reached by typing `ssh` in a shell without integration isn't recognised. With **From any program**, the local `printf` copies too, and the risk warning is shown under the picker. `printf '\e]52;c;?\a'` never prints a reply. A 2 MiB write and `\e]52;c;\a` leave the clipboard as it was. Reattaching to a kept session whose replay holds an OSC 52 write doesn't copy. Settings saved before this option existed, or naming a choice this build doesn't have, load as **Off**. |

## Clear

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-C07 | **Edit → Clear** (⌘K, also in the pane's context menu) clears the focused pane, like Terminal's ⌘K: it drops the scrollback and every row above the cursor's line, and moves that line to the top so the prompt and anything typed stay. Nothing is sent to the program. | After `seq 1 500` and typing `echo hi` without Return, ⌘K leaves only the prompt and `echo hi` at the top, Copy All copies only that line, and Return still runs `echo hi`. A command line that soft-wraps is kept whole. In `vim` or `less` (alternate screen) the program's screen stays; the shell's scrollback is still dropped. Other panes in the tab are unchanged. |

## Paste

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-C03 | Paste only into the focused pane, using bracketed paste when the shell has negotiated it. Paste (⌘V, Paste Escaped Path, a file drop) is refused while the focused pane is in [copy mode](copy-mode.md) (FR-CM02). | With two panes, only the focused pane receives the pasted bytes. Bracketed-paste start and end markers (`ESC[200~`, `ESC[201~`) inside the pasted text are removed, so the paste can't end early and run the rest as typed commands. |
| FR-C04 | Review multiline pastes and text with control characters before sending them. | The review shows the line count, invisible control characters and the target pane. A preview cut off after 8,192 characters says when the hidden rest contains escape characters. Cancelling sends zero bytes. Paste never adds a newline that wasn't in the clipboard. |
| FR-C05 | Paste file paths through an explicit action. | **Paste Escaped Path** escapes paths for the configured shell; shells it doesn't support get a quoted-path preview. Ordinary paste stays plain text. |
| FR-C08 | Drop files from Finder onto a pane to insert their paths. | Every file type behaves the same: the paths are inserted as text, in drag order and separated by spaces, under the same escaping, bracketed paste and preview rules as FR-C05. Nothing is run, opened or uploaded, and no newline is added. The pane under the pointer takes focus first, including an unfocused split, and Trellis comes to the front. A pane refuses the drop when its session isn't running, while a tab rename or the command palette owns the keyboard, and while a sheet is open on the window. Only the terminal area takes a drop, not the pane header or find bar. Text, web URLs and file promises are not accepted. A pane launched as an SSH host, remote shell or agent offers the local path after the preview; `ssh` or an agent started by hand in a shell pane gets the local path with no preview, like any other program in that pane. |

The UI paste review is mandatory. API input (`session.sendInput`) doesn't show it, because the grant itself authorizes input. See [Methods](../api/methods.md#launch-and-input-limits).

## Scrollback and search

- Each pane keeps 10,000 lines of scrollback by default, plus a 16 MiB byte cap. The oldest lines are evicted first.
- Search is per pane and runs forward and backward. It shows the current match, and says when the history it could have matched has been evicted.
- The alternate screen (vim, less, top) and the main screen's history are searched separately.

## Links

Hold ⌘ and hover to underline a link with a solid line; ⌘-click opens it. Links come from OSC 8 hyperlinks (`ls --hyperlink`, compilers, `rg`) or are detected in plain text.

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-L01 | ⌘-click opens web and mail links. | `http`, `https` and `mailto` links open in the default browser or mail app only after a ⌘-click; output alone never opens anything, and one click opens at most one link. |
| FR-L02 | ⌘-click opens local file paths and OSC 8 `file://` links in the file's default app; text files inside the pane's project open in an [editor tab](editor.md) instead (FR-ED07). | Absolute paths, `~/` paths and relative paths open; a `:line[:column]` suffix is removed before opening, and percent-encoded `file://` paths are decoded. Missing files, devices, sockets and FIFOs do nothing. |
| FR-L03 | Never launch anything from a terminal link. | Executables (any execute bit), application bundles and other packages, scripts (`.command`, `.sh`, `.py`, `.scpt`, …), installers, disk images, aliases and URL shortcut files are revealed in Finder instead of opened. A symbolic link is judged by its target. |
| FR-L04 | Open files only from local panes. | Relative paths resolve only against the directory reported by authenticated shell integration; without one they don't open. Panes connected to a saved SSH host, or started directly as `ssh` or `mosh`, never open file paths. Paths under the `/net` and `/Network` automounts are refused, so a click can't make the Mac contact a host named by output. `file://` links naming another host or a port are refused, and an OSC 8 link whose target has no scheme is refused because its visible text can differ from its target. |
| FR-L05 | Offer link actions in the context menu. | Right-clicking a web link offers **Open Link** and **Copy Link**; right-clicking a file path offers **Open**, **Show in Finder** and **Copy Path** (under FR-L03, only **Show in Finder** and **Copy Path**). Elsewhere the menu is unchanged. The menu follows the same rules as ⌘-click. |
| FR-L06 | Offer the same actions for selected text. | Right-clicking inside a selection that names a file or link offers its actions, including bare names such as `README.md` and names with spaces. Surrounding whitespace is ignored, and a name wrapped across rows counts as one name; text with a line break inside it names nothing. If the selection names nothing, or the click is outside it, the clicked cell decides. FR-L02 to FR-L04 apply unchanged. |

Known limits: a host reached by typing `ssh` inside a local shell isn't detected, so absolute paths from it open if the same path exists on this Mac, and relative paths, including a selected bare name, resolve against the last directory the local shell reported. The `:line[:column]` suffix is used only by [editor tabs](editor.md), not passed to other editors. The pointer doesn't change to a hand over links.

## Inline images

Programs can show images in the terminal with iTerm2's inline image protocol (OSC 1337): `imgcat`, `yazi`, `timg`, `chafa -f iterm` and the `viu` crate all use it. An image takes the cells it covers, scrolls with the text around it, and is kept in scrollback like a line of text.

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-IM01 | Show `File=…;inline=1:<base64>` images at the cursor. | A PNG, JPEG, GIF, BMP, TIFF, WebP or HEIC image appears where the cursor was, and the cursor moves to the line below it. `width` and `height` accept `auto`, cells (`N`, below 200), pixels (`Npx`, below 4096) and a share of the pane (`N%`); other values mean `auto`. `preserveAspectRatio=0` stretches the image to the box. An image that would be wider than the pane, or taller than 10,000 pixels at the display's scale (a side that follows from the aspect ratio can be far larger), is shrunk to fit and keeps its shape; a box with both sides given is used as is. JPEG orientation is applied. Animated GIFs show their first frame. |
| FR-IM02 | Show images sent in parts (`MultipartFile`, then `FilePart`s, then `FileEnd`), as newer `imgcat` does for large files. | The image matches the same file sent with `File=`. A transfer that another OSC 1337 command interrupts, that has bad base64, that grows past its declared `size`, or that goes over 32 MiB shows nothing, and the terminal keeps working. |
| FR-IM03 | Answer `ReportCellSize`. | The reply is `OSC 1337;ReportCellSize=<height>;<width>;<scale> ST`: the cell size in points and the display's backing scale. |
| FR-IM04 | Treat image data as untrusted. | `inline=0` (a file download) shows nothing and writes no file. Only the bitmap formats in FR-IM01 are decoded, so PDF, EPS and SVG show nothing. An image over 10,000 pixels on a side or 40 megapixels is refused from its header before any pixels are decoded. A 10,000 × 1 image asked to be ten rows tall is drawn no wider than the pane. Any OSC or APC sequence longer than 8 MiB is dropped whole, so a single `File=` image can be at most about 6 MiB. Other iTerm2 commands (`SetMark`, `SetUserVar`, `CurrentDir`, …) are ignored. |
| FR-IM05 | Tell programs the protocol is available. | Local sessions get `LC_TERMINAL=iTerm2` and `LC_TERMINAL_VERSION=3.5.0`; `TERM_PROGRAM` stays `Trellis`. |

Known limits: images are decoded on the main thread, so a very large image can pause drawing briefly. The PTY's pixel size (`TIOCGWINSZ` `ws_xpixel`/`ws_ypixel`) is reported as zero, so tools that size images from it fall back to `ReportCellSize` or their own defaults. VoiceOver doesn't announce images. SSH sessions only see `LC_TERMINAL` if the server accepts it (`AcceptEnv LC_*` is common).

## Terminal output is untrusted

Terminal output can be written by anything, so Trellis treats it as hostile:

- Programs can't read the clipboard. Clipboard writes (OSC 52) are off by default; the user can allow them from SSH sessions or from any program (FR-C09).
- Opening a link needs a user gesture (⌘-click or a context-menu choice). Only `http`, `https` and `mailto` links and existing local files open; files that could run code are only revealed in Finder (FR-L01–FR-L04). Custom schemes and automatic opening are disabled.
- Copy strips terminal control sequences.
- Program status reports (OSC 7501) are display only: they change no permission and run nothing, their text is checked and cleaned, and replayed or restored output never creates, changes or clears a record, gets a reply or notifies (FR-PS01, FR-PS08).
- Inline images never download or open files, decode only bitmap formats within pixel limits, and every OSC or APC sequence is capped at 8 MiB (FR-IM04).
- Nothing in terminal output can change permissions. That includes text that looks like instructions to an agent.

The terminal scrollbar stays hidden while idle. Hovering over its right-edge track reveals it when scrollback is available. Scrolling gestures reveal it only when the viewport moves; it fades out one second after scrolling stops or the pointer leaves the track. Incoming output alone does not reveal it, and visibility changes do not alter the terminal grid width.
