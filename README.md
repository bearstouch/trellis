# Trellis

[![CI](https://github.com/bearstouch/trellis/actions/workflows/ci.yml/badge.svg)](https://github.com/bearstouch/trellis/actions/workflows/ci.yml)

A native Swift terminal for macOS. "Native calm" chrome (dark by default, or light or following macOS), themed terminal panes in bundled JetBrains Mono, a sidebar of spaces (one per project, plus temporary tabs), renameable tabs per space, and nested splits, plus saved SSH hosts and a local automation API with a `trellis` CLI.

![Trellis with the spaces sidebar collapsed to its icon rail, color-labeled tabs, Claude Code working in a tab and the Changes sidebar listing the files it edited](docs/images/trellis-workspace.png)

## Features

- **Workspace:** spaces in a sidebar, each usually a loaded project, renameable color-labeled tabs and nested splits, with busy and input indicators and desktop notifications. Sessions can optionally keep running after quit.
- **Terminal:** built on a vendored [SwiftTerm](ThirdParty/SwiftTerm/PATCHES.md), with search, a keyboard [copy mode](docs/features/copy-mode.md) (⇧⌘C), safe paste review, links, ligatures, inline images and an optional Metal renderer.
- **Shell integration:** zsh, bash and fish report their directory and exit status with no dotfile edits; jump between prompts with ⌘↑/⌘↓.
- **Themes:** 10 editor-inspired families plus a JSON theme library, with separate light and dark slots and live preview, and an optional translucent, blurred pane background.
- **Idle screensaver:** an optional animation (Digital Rain, Game of Life, Brian's Brain, Hex Spirals or ASCII Plasma) covers the focused pane after a delay you choose with no input or output; any key brings it back. See [Idle screensaver](docs/features/screensaver.md).
- **Lock screen:** one click (or ⌃⌘L) covers the window with an animated lock screen while sessions keep running; Touch ID or your Mac password unlocks it. See [Lock screen](docs/features/lock-screen.md).
- **SSH hosts:** a saved host library and `~/.ssh/config` discovery, using `/usr/bin/ssh`, optional Keychain-stored passwords, and an optional per-host post-quantum key exchange requirement.
- **Remote workspaces (preview):** open a saved Linux or macOS host as a sidebar space whose sessions run under a small Trellis helper on the host. They keep running when you quit or lose the connection, reconnect on their own, and splits open where you are on the host; tasks work there too. See [Remote workspaces](docs/features/remote-workspaces.md).
- **Projects and tasks:** define projects (tabs, splits, commands and git repositories) in the **Projects** library and launch them on this Mac or a saved host, cloning what's missing; run `.trellis/launch.json` tasks from a pane header.
- **Coding agents (preview):** the right sidebar's **Agents** view opens Claude Code, pi, Codex or OpenCode in a new tab (or beside the focused pane) and lists every running agent, on this Mac or a remote workspace's host. The tab shows the agent's icon and whether it's working, needs you or is done, from the agent's own hooks. A missing agent offers its vendor's installer, and you can add your own agents as JSON. It can also show how much of your Claude Code and Codex plans' session and weekly limits you have used (off until you turn it on). See [Coding agents](docs/features/agents.md).
- **Files:** the right sidebar's **Files** view (⌥⌘F) shows the focused pane's project as a searchable tree; open a file in Finder or your editor, or copy or insert its path. In a remote workspace it shows the host's project and opens files read-only. Drag files between Files and Finder to copy them either way, on this Mac or a host. See [Files](docs/features/files.md).
- **Editor tabs:** open a project file from Files, or ⌘-click a path the terminal printed (`file.swift:12:5`), and it opens in an editor tab of the current space with line numbers, syntax highlighting in your theme's colors, find and ⌘S. See [Editor tabs](docs/features/editor.md).
- **Changes:** the right sidebar's **Changes** view (⌥⌘G) lists the focused pane's uncommitted git changes as a tree with lines added and removed; review a file's diff in a Review tab and stage or unstage it. See [Changes](docs/features/changes.md).
- **Languages:** English, Portuguese (Portugal), French and Spanish, following your Mac or chosen in **Settings → Appearance**. See [Languages](docs/features/localization.md).
- **Command palette:** ⇧⌘P opens one searchable list of every action, space, tab, pane, saved host, task and theme.
- **Directory jump:** ⌘J lists the directories your shells have recently and frequently been in, on this Mac and in remote workspaces. Return goes there in the current pane, or in a new tab if it's busy.
- **Command scratchpad:** write a script beside your panes with syntax highlighting, check it, run it in the focused pane, or save it as a task.
- **Automation:** a local JSON-RPC API ([protocol 2](docs/api/index.md)) with scoped grants and presets: spaces, tabs and panes, sessions, agents (start, answer, install), remote workspaces, projects and tasks, live-state events with long polling, and declarative layouts; the `trellis` CLI; and an optional [MCP server](docs/api/mcp.md) for agents, which can be shared to your tailnet over HTTPS with Tailscale.
- **Keyboard and accessibility:** rebindable shortcuts, Option-as-Meta and accessibility labels throughout.
- **Updates:** **Trellis → Check for Updates…** installs signed updates in place. Automatic checks and beta versions are opt-in.
- **Privacy:** no telemetry; terminal output and typed input are never logged. The only network request Trellis makes by itself is the update check you start or turn on.

New to Trellis? Read the [user guide](website/docs/index.html). The [feature docs](docs/features/workspace.md) are the full behavior contract.

## Quick start

```sh
git clone https://github.com/bearstouch/trellis.git
cd trellis
swift build
swift run Trellis --state-directory "$PWD/.build/dev-state"
```

`--state-directory` keeps your development workspace and themes separate from your real `~/Library/Application Support/com.bearstouch.trellis/` data. Use it whenever you hack on Trellis.

## Development setup

### Prerequisites

| Requirement | Version | Notes |
| --- | --- | --- |
| macOS | 14 Sonoma or later | Development is done on recent macOS on Apple silicon |
| Xcode | 26 | Provides Swift 6.2 and `swift format`. Run `sudo xcode-select -s /Applications/Xcode.app` if `xcode-select -p` points at the Command Line Tools |
| Python 3 | Any recent version | Only for `scripts/qualify.py` and the launcher test |
| `librsvg` | Optional | `brew install librsvg`, only to regenerate app icons |

Check your toolchain:

```sh
swift --version        # Apple Swift version 6.2 or later
swift format --version
```

You don't need an Apple Developer account, Homebrew packages, or a package manager bootstrap. SwiftTerm is vendored under `ThirdParty/SwiftTerm`, so `swift build` works offline.

### Editors

- **Xcode:** `open Package.swift`. Choose the `Trellis` scheme to run the app and `Trellis-Package` to run tests. To pass launch arguments such as `--state-directory /abs/path`, edit the scheme (Product → Scheme → Edit Scheme… → Arguments).
- **VS Code / Cursor:** install the [Swift extension](https://marketplace.visualstudio.com/items?itemName=swiftlang.swift-vscode). It reads `Package.swift` directly and uses SourceKit-LSP.

### Everyday commands

```sh
swift build                                   # build (must stay warning-free)
swift test                                    # full XCTest suite, about 20 s
swift test --filter TrellisUITests.TabManagementTests   # one test class
swift format -i -r Sources Tests              # format in place
swift format lint --strict -r Sources Tests   # lint: must print nothing
```

Before every commit, run this one-liner:

```sh
swift format -i -r Sources Tests && swift format lint --strict -r Sources Tests && swift build && swift test
```

Formatting uses the toolchain's `swift format` with the repo [`.swift-format`](.swift-format) (4-space indent, 220 columns). The repo has no SwiftLint or SwiftFormat dependency.

### Running the app

| Command | What it does |
| --- | --- |
| `swift run Trellis` | Runs against your **real** workspace in Application Support |
| `swift run Trellis --state-directory /abs/path` | Uses a separate workspace and theme library (recommended for development) |
| `swift run Trellis --fixture` | Starts an isolated, fixed-shell demo window whose child exits with code 7. The window stays open for inspection |
| `swift run Trellis --no-mcp` | Never starts the MCP server or touches Tailscale for this launch, whatever Settings → Remote Control says. `--fixture` implies it. |
| `scripts/run-feasibility.sh` | Assembles `.build/Trellis.app`, ad-hoc signs and verifies it, then opens it. Use this when you need a real bundle (icon, Info.plist, resources) |
| `scripts/run-feasibility.sh --build-only` | Same as above without opening a window |

An ordinary new workspace starts a login shell. Use Quit to close live sessions with confirmation.

### Using the CLI against a dev build

1. Run the app, open **Settings → Automation**, and create a grant from a preset (Observer, Operator, Agent orchestrator, Full control or Custom). The token is shown only once; grants can be edited later without a new token.
2. Save the token to a file that only you can read, for example `.build/token.txt`. Never pass a token as an argument.
3. Call the CLI:

   ```sh
   swift run trellis-cli workspace get --include tabs,panes --token-stdin --json < .build/token.txt
   swift run trellis-cli                      # prints the available nouns
   ```

The packaged app ships this binary as `trellis` (see the [release guide](docs/release/README.md)). Credentials come from standard input (`--token-stdin`) or the Keychain (`--keychain-grant <grant-uuid>`), never from an argument. A few examples:

```sh
trellis workspace get --include tabs,panes --keychain-grant <grant-uuid>
trellis space create --name Build --start --keychain-grant <grant-uuid>
trellis session execute --session <uuid> --command 'swift test' --wait --keychain-grant <grant-uuid>   # exits with the command's exit code
trellis agent start --agent trellis-claude-code --space Build --keychain-grant <grant-uuid>
trellis events poll --topics agent,attention --timeout-ms 20000 --keychain-grant <grant-uuid>
trellis layout apply ./layout.json --namespace project --expected-revision 12 --keychain-grant <grant-uuid>
```

The protocol is documented in [`docs/api`](docs/api/index.md) and the CLI in [`docs/api/cli.md`](docs/api/cli.md). Protocol 2 replaced protocol 1 in a clean break: the `window` noun, `--window` and `space focus --activate` are gone, pane verbs take `--pane`, and an older `trellis` binary gets `UNSUPPORTED_VERSION` until it's re-linked with `trellis cli install-link`; see [Migration](docs/api/migration.md).

### Other scripts

```sh
python3 scripts/test-feasibility-launcher.py "$(swift build --configuration debug --show-bin-path)"  # launcher regression, no windows
python3 scripts/qualify.py [--quick] [--renderer metal|coregraphics]  # release qualification, about 5 min; opens isolated app windows
python3 scripts/bench-renderer.py [--quick] [--only NAMES]  # Metal vs CoreGraphics benchmarks, about 25 min; keep its windows visible
scripts/package-release.sh                    # Universal 2 app + DMG (ad-hoc unless TRELLIS_SIGN_IDENTITY / TRELLIS_NOTARY_PROFILE)
scripts/generate-app-icon.sh                  # regenerate icons from Design/AppIcon/*.svg (needs rsvg-convert)
```

### CI and releases

- [`ci.yml`](.github/workflows/ci.yml) runs lint, build (no new warnings in project sources), the full test suite and the launcher regression on `macos-26` with Xcode 26. It runs for every pull request to `master` or `develop`, and for every push to those branches.
- [`release.yml`](.github/workflows/release.yml) runs when you push a tag `vX.Y.Z` that matches `release/manifest.json`. It tests, packages the Universal 2 DMG, and publishes a GitHub release whose notes come from the matching `CHANGELOG.md` section. Without signing secrets the build is ad-hoc signed and published as a pre-release. The secrets it uses are listed at the top of the workflow. A manual run builds the DMG as a workflow artifact without publishing anything.

To cut a release, bump `release/manifest.json`, add the `CHANGELOG.md` section, commit, then run `git tag vX.Y.Z && git push --tags`.

## Documentation

The [`docs/`](docs/index.md) folder is the behavior contract and contributor guide: product overview, architecture, features, the automation API and CLI, integrations, macOS support, and development rules. It's plain Markdown, laid out for [MkDocs Material](https://squidfunk.github.io/mkdocs-material/):

```sh
python3 -m venv .venv-docs && .venv-docs/bin/pip install mkdocs-material
.venv-docs/bin/mkdocs serve    # http://127.0.0.1:8000
```

Good starting points:

- [Architecture](docs/architecture/index.md) and the [repository layout](docs/development/getting-started.md#repository-layout)
- [Persistence](docs/architecture/persistence.md): where data lives, recovery and migration from uTerm
- [macOS support](docs/platform/macos.md), including app instances and development builds
- [Themes](docs/features/themes.md) and [Terminal](docs/features/terminal.md): fonts, text rendering, GPU rendering and inline images
- [CONTRIBUTING.md](CONTRIBUTING.md): the rules contributors must follow

## Troubleshooting

- **`swift format` not found:** `xcode-select -p` points at the Command Line Tools. Switch it to Xcode 26.
- **Concurrency errors on build:** you're on an older toolchain. The package requires Swift 6.2 in Swift 6 language mode.
- **The app opens my real workspace:** pass `--state-directory /absolute/path` (the path must be absolute).
- **The ad-hoc `.app` is blocked by Gatekeeper when copied to another Mac:** this is expected. Only Developer ID–signed, notarized builds can be distributed.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the workflow, code style, test conventions and how to report security issues.

## License

Trellis is released under the [MIT License](LICENSE). The vendored SwiftTerm is also MIT-licensed. Its license, provenance and patch set are in [`ThirdParty/SwiftTerm`](ThirdParty/SwiftTerm/PATCHES.md).
