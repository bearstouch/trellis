# Keyboard, settings and accessibility

## Requirements

| ID | Requirement | Acceptance check |
| --- | --- | --- |
| FR-U01 | Discoverable, configurable keyboard shortcuts with conflict warnings. | Menus show the shortcuts. A conflict can't silently disable a critical command. |
| FR-U02 | Readable terminal settings. | JetBrains Mono, bundled with the app, is the default terminal font; Roboto Mono, Cascadia Mono NF (with Nerd Font prompt glyphs), IBM Plex Mono, Iosevka Fixed and Atkinson Hyperlegible Mono are bundled alternatives. A missing or non-monospaced saved font falls back to Menlo or the system monospace font with a visible notice. Font family and size, the light/dark application theme, cursor style and scrollback limit all update predictably, and font zoom works. Terminal backgrounds follow the theme: white under Trellis Light and dark under Trellis Dark. |

## Default shortcuts

The defaults are defined in `ShortcutAction.defaultChord` (`Sources/TrellisCore/KeyboardShortcuts.swift`), and the menus are built from the current bindings in `AppDelegate.buildMenus`.

| Action | Default |
| --- | --- |
| New space / new tab | ⌘N / ⌘T |
| Close pane (closes a one-pane tab) / close tab | ⌘W / ⇧⌘W |
| Split Left/Right / Split Top/Bottom | ⌘D / ⇧⌘D |
| Focus pane left, right, up, down | ⌥⌘ + arrow |
| Move divider | ⌥⇧⌘ + arrow |
| Maximize / restore pane | ⇧⌘Return |
| Select tab 1–9 | ⌘1 – ⌘9 |
| Next / previous tab | ⇧⌘] / ⇧⌘[ |
| Next / previous space | ⌃⌘] / ⌃⌘[ |
| Find in pane / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Previous / next prompt (shell integration) | ⌘↑ / ⌘↓ |
| Clear the focused pane (FR-C07) | ⌘K |
| [Copy mode](copy-mode.md) in the focused pane (only while the pane has the keyboard) | ⇧⌘C |
| Zoom in / out / actual size | ⌘+ (⌘= also works) / ⌘- / ⌘0 |
| Save workspace | ⌘S |
| Projects ([FR-PL01](project-library.md)) | ⌘O |
| Hide / show sidebar | ⌃⌘S |
| Show / hide [files](files.md) in the [right sidebar](sidebar.md) | ⌥⌘F |
| Show / hide the [command scratchpad](scratchpad.md) | ⌥⌘E |
| Show / hide [tasks](tasks.md) in the [right sidebar](sidebar.md) | ⌥⌘T |
| Show / hide [agents](agents.md) in the right sidebar | ⌥⌘A |
| Open / close the [command palette](command-palette.md) | ⇧⌘P |
| [Jump to Directory…](directory-jump.md) | ⌘J |
| [Lock Trellis](lock-screen.md) | ⌃⌘L |
| Rename tab, rename space, delete space, show hosts | Unbound by default |

These standard items can't be rebound: Settings (⌘,), Hide (⌘H), Quit (⌘Q), Undo and Redo, Cut, Copy, Paste, Select All, and Minimize (⌘M).

Rules for shortcuts:

- Every configurable shortcut must include ⌘, so terminal key combinations (Ctrl-C, Option sequences) always reach the shell.
- Conflicts are rejected before they're saved. Previous/Next Prompt (added with shell integration) yield to a shortcut you had already assigned to ⌘↑ or ⌘↓, Clear yields to one you had assigned to ⌘K, Projects yields to one you had assigned to ⌘O, Toggle Scratchpad, Toggle Tasks and Toggle Agents yield to one you had assigned to ⌥⌘E, ⌥⌘T or ⌥⌘A, Command Palette yields to one you had assigned to ⇧⌘P, Jump to Directory yields to one you had assigned to ⌘J, and Copy Mode yields to one you had assigned to ⇧⌘C: that action starts unbound instead of discarding your saved shortcuts.
- Settings are stored under the `keyboard.settings` user default.
- **Option as Meta** is a terminal setting and is off by default.
- Cmd-C and Cmd-V are always native copy and paste, and Ctrl-C always sends the terminal interrupt. Clipboard actions and terminal input must not fight over the responder chain.

## Settings

| Setting | Default | Range |
| --- | --- | --- |
| Chrome mode | Light | System, Dark, Light |
| Terminal font | JetBrains Mono 13 (bundled) | Sizes 8–48, with zoom |
| Cursor | Block | Block, Underline, Bar |
| Blink cursor | Off | Off, Slow, Normal, Fast (FR-TX06); always steady under Reduce Motion |
| Scrollback | 10,000 lines | 0–50,000, plus a 16 MiB cap |
| Ligatures | On | On, Off (FR-TX01); visible only with fonts that have them, such as JetBrains Mono |
| Bold as bright colors | On | On, Off (FR-TX03) |
| Use bold fonts / Use italic fonts | On / On | On, Off (FR-TX03) |
| Allow blinking text | On | On, Off (FR-TX03); always steady under Reduce Motion |
| GPU rendering (Metal) | Off | On, Off (FR-TX05); CoreGraphics is used when Metal isn't available |
| Light / dark theme | `trellis-light` / `trellis-dark` | Any installed theme for that appearance |
| Remote Control: MCP server | Off, `127.0.0.1`, port 7777 | Interface IP literal, port 1024–65535 ([MCP server](../api/mcp.md#settings), FR-RC01–FR-RC03) |

Scrollback, desktop notifications, command-finished notifications and GPU rendering are in **Settings → Sessions** (the toggles and the notification picker apply at once; scrollback is saved with **Save**); the font, cursor, theme and text-rendering settings are in **Settings → Appearance**. Changes apply live, without restarting sessions. Settings saved by an earlier version, which have no text-rendering or GPU rendering values, load with these defaults.

## Accessibility

- Every primary operation can be done from the keyboard, and the focus location stays visible in the terminal, tabs, sidebar and dialogs.
- VoiceOver can identify sidebar items, tabs, terminal panes, their status, and action labels. `WorkspaceAccessibility` provides them, for example "Space Project, 2 tabs, new output", "Tab Build, 1 of 2", and "Terminal Server, Exited (7), focused".
- Selection is shown by shape and weight as well as color: a semibold pane title and a tab underline. Terminal panes have no surrounding focus border; with several panes visible, the focused pane's header is marked and the others dimmed (FR-P05). Stopped, exited and failed panes show a text status. **Color is never the only signal.**
- Trellis honors the system appearance, increased contrast, reduced motion and native text input.
- While a tab name is being edited, terminal input is suspended, so keystrokes can't leak into a shell.
- Trellis never requests Accessibility, event-tap or global-monitor permissions.

Rules for new views:

- Give every control a label and a role, and expose selected state.
- Never rely on color alone.
- Keep focus visible.

The full input matrix still has to be checked by hand: US and Portuguese layouts, dead keys, Option behavior, emoji, combining marks, wide CJK characters, and IME composition. That check and VoiceOver terminal reading are still **pending**. See [Status](../overview/status.md).
