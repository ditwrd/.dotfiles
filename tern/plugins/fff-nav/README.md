<div align="center">

<img src="assets/logo.svg" alt="fff-nav" width="144" />

Fuzzy-jump to any terminal pane by its working directory, across every Tern session.

[![CI](https://img.shields.io/github/actions/workflow/status/ditwrd/tern-fff/ci.yml?style=for-the-badge&branch=main)](https://github.com/ditwrd/tern-fff/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/ditwrd/tern-fff?style=for-the-badge)](https://github.com/ditwrd/tern-fff/releases)
[![Stars](https://img.shields.io/github/stars/ditwrd/tern-fff?style=for-the-badge)](https://github.com/ditwrd/tern-fff/stargazers)

</div>

<div align="center">
  <img src="assets/screenshots/panes.png" alt="The picker lists panes as a tree of space, tab and pane, with a mode bar for panes, worktrunk, prs and jira" width="680" />
</div>

## What is this?

`fff-nav` is a [Tern](https://docs.stencil.so/tern) plugin. It opens a live fuzzy picker over every terminal pane and matches on working directory, session (space), tab, program and title.

What it adds over Tern's built-in navigator:

- **Grouped as a tree.** Each space is a root line. Its tabs sit under it, and each tab lists its panes, so you can see how panes are laid out inside a space. The current space and tab are marked.
- **Recency first.** Every focus change is recorded, including native ones (click, key, tab or space switch). Recently used panes and spaces rank higher. With an empty query, the previous pane is selected, so Enter jumps back.
- **All machines.** Panes on remote Tern hosts are listed under `<host> · <space>`, and focus works across hosts.
- **Directories.** Queries also search directories under configured roots and open a match in a new tab.
- **Pin and jump back.** Pinned panes rank first. One command toggles between the last two panes.
- **Jira.** Browse your open Jira issues and turn one into a worktree branch.

```mermaid
graph LR
  Tern[Tern panes and sessions] --> Collect[collect.luau]
  Collect --> Match[match.luau: filter and rank]
  State[state.luau: recency and pins] --> Match
  Helper[helper.luau: fff-nav-match or Luau fallback] -.-> Match
  Helper -.-> Dirs[dirs.luau: directory search]
  Dirs --> Match
  Match --> UI[ui.luau: grouped picker]
  UI -->|pane| Focus[focus.luau: go to pane]
  UI -->|directory| Open[dirs.open: new tab]
```

## Quick Start

```sh
tern plugin install github.com/ditwrd/tern-fff
```

Then run **Go to terminal (by cwd)...** from the palette, or bind it. The plugin also provides the `jump-back` and `toggle-pin` commands, and **Worktrunk and PRs...** (`ctrl+alt+shift+r`) for switching worktrees and pull requests.

## Usage

The bar at the top shows the four modes and their keys: panes (`Ctrl+G`), worktrunk (`Ctrl+T`), PRs (`Ctrl+P`) and Jira (`Ctrl+J`).

<img src="assets/screenshots/search.png" alt="Typing api filters the panes to a flat list with the matched characters highlighted" width="560" />

**Live query.** Rows re-rank and re-highlight on every keystroke. Up/Down move over rows (group headers are skipped). Enter goes to the pane or opens the directory. In the picker, Ctrl+B pins or unpins the selected terminal.

**Query syntax.** Plain words fuzzy-match the whole row. Tokens with a prefix are substring filters on one field:

- `@space`: matches the space name. For remote panes, it also matches the host name.
- `!program`: matches the running program.
- `/path`: matches the working directory.

## Worktrunk and PRs

Run **Worktrunk and PRs...** to list the git worktrees and open pull requests of the repo that holds the focused pane. It needs [worktrunk](https://worktrunk.dev) (`wt`). Pull requests also need `gh`. Worktrees show at once, pull requests stream in when `gh` answers. A pull request whose branch already has a worktree shows as one row.

<img src="assets/screenshots/worktrunk.png" alt="Worktrunk mode lists the repo's worktrees with their branch and pull request title" width="560" />

<img src="assets/screenshots/prs.png" alt="PR mode lists open pull requests with number, branch and title" width="560" />

| Key | Action |
|-----|--------|
| Enter | Switch the focused pane to the row. It types `wt switch <branch>` (or `wt switch pr:N`) at the prompt. A busy pane, such as an editor, opens a new space instead. |
| Shift+Enter | Open the row in a new space. |
| Ctrl+N / Ctrl+Shift+N | Create the branch named by the query, here or in a new space. |
| Ctrl+X | Remove the selected worktree. Enter confirms, any other key cancels. The main worktree cannot be removed. |
| Ctrl+B | In PR mode, open the pull request in the browser. In pane mode, pin. |
| Ctrl+G / Ctrl+T / Ctrl+P | Switch between panes, worktrunk and pull request modes. |
| `:command` | Run any `wt` command, for example `:merge`. |
| `#query` | In worktrunk mode, search open pull requests by number, title, branch or author. Enter switches to the PR. |

Typed names follow git rules: spaces become `-`, characters git forbids are dropped.

## Jira

Press **Ctrl+J** in any picker mode. The command palette also has **Jira issues...** (no key bound).

Jira mode needs `twg`, the Atlassian Teamwork Graph CLI, on `PATH`. Log in once with `twg login` (browser OAuth). The plugin stores no token and never runs `twg login` itself. When you are logged out, the list shows one row: `Not logged in. Press Enter to run twg login`. Enter types `twg login` into the focused pane, so you finish the browser login there. A busy pane opens a new space instead.

The default list is your open issues: assigned to you, not Done, newest update first, up to 50 rows. Typing filters that list locally. The last list stays in memory for the session. It shows at once and refreshes in the background. Nothing is written to disk.

<img src="assets/screenshots/jira.png" alt="Jira mode lists open issues, and the footer shows the branch that Enter creates" width="560" />

| Key | Action |
|-----|--------|
| Enter | Switch to the worktree whose branch contains the issue key. If there is none, create `type/KEY-slug` with `wt switch -c` in the focused pane. A busy pane opens a new space instead. |
| Shift+Enter | Same as Enter, in a new space. |
| Ctrl+Y | Cycle the branch type for the selected issue: feat, fix, hotfix, chore. Refused once a worktree holds the key. |
| Ctrl+B | Open the selected issue in the browser. |
| Ctrl+R | Refresh the list. |
| `/text` | Search Jira on the server for `text`: 20 rows, after a 0.4 s pause. |
| `KEY-123` | Fetch one issue by key when it is not in the list. |

Branch names look like `fix/PLAT-123-login-redirect`: the type, the issue key, then the summary as a lowercase slug of at most 40 characters. The type comes from the issue type: Bug gives `fix`, Hotfix gives `hotfix`, anything else gives `feat`. The footer bar shows the action and branch Enter will use, for example `↵ create feat/PLAT-123-...`.

Jira mode works for the repo that holds the focused pane, as worktrunk mode does. `wt` runs on this machine, so a pane on a remote host has no repo here. On such a pane, Enter does nothing.

## Helper binary

The matcher is a Rust helper, `fff-nav-match`. It is not in the repository.

On first use, the plugin downloads the helper for your machine from the GitHub Release that matches the plugin version (`v<version>`). It checks the tarball's SHA-256 against the digest pinned in `lib/helper.luau`. The release's `SHA256SUMS` file is informational only. The plugin then extracts the helper and caches it in the plugin data directory (`tern.plugin.data`). While the download runs, the picker uses the built-in scorer. A toast reports when the helper is installed or the download fails.

A dev build at `bin/fff-nav-match` takes precedence over the cached download.

Supported platforms: macOS (arm64, x86_64) and Linux (x86_64, arm64, glibc). On other platforms, or when offline, the plugin uses the built-in scorer, and directory search is off.

Local build:

```sh
bash helper/build.sh   # writes bin/fff-nav-match
```

## Config

Optional `config.json` in the plugin data directory (`tern.plugin.data`):

```json
{ "roots": ["~/projects"], "max_depth": 4, "group": true }
```

- `roots`: directories searched by the directory search. Defaults to `~/projects`.
- `max_depth`: how deep the directory search descends.
- `group`: set to `false` to flatten the tree into a plain list.

## Project Structure

```
tern-fff/
├── .github/
│   ├── workflows/
│   ├── CODEOWNERS
│   └── dependabot.yml
├── assets/
│   └── logo.svg
├── helper/
│   ├── src/
│   ├── tests/
│   ├── Cargo.lock
│   ├── Cargo.toml
│   └── build.sh
├── lib/
│   ├── branch.luau
│   ├── collect.luau
│   ├── dirs.luau
│   ├── focus.luau
│   ├── helper.luau
│   ├── issue.luau
│   ├── jira.luau
│   ├── match.luau
│   ├── model.luau
│   └── state.luau
├── tests/
│   ├── dirs_test.luau
│   ├── helper_test.luau
│   ├── match_test.luau
│   ├── model_test.luau
│   └── tern_stub.d.luau
├── .gitignore
├── mise.toml
├── plugin.toml
├── ui.css
├── ui.luau
└── window.luau
```

## Documentation

| Resource | Description |
|----------|-------------|
| [plugin.toml](plugin.toml) | Plugin manifest: id, version, window and UI entry points. |
| [window.luau](window.luau) | Picker window: state, query handling and commands. |
| [lib/helper.luau](lib/helper.luau) | Helper lookup, download and SHA-256 pins. |
| [helper/build.sh](helper/build.sh) | Local release build of `fff-nav-match` into `bin/`. |
| [.github/workflows/release.yml](.github/workflows/release.yml) | Helper release pipeline, with approval gate and attestations. |
| [mise.toml](mise.toml) | Pinned development tool versions. |

## Develop

Tools come from [mise](https://mise.jdx.dev): `mise install`.

```sh
mise exec -- luau tests/helper_test.luau        # also match_test, model_test, dirs_test
mise exec -- luau-lsp analyze --definitions=tests/tern_stub.d.luau window.luau ui.luau lib/*.luau
bash helper/build.sh                            # build bin/fff-nav-match for local use
```

## Releasing (maintainers)

1. Bump `version` in `helper/Cargo.toml`.
2. Tag `vX.Y.Z` and push the tag. The build jobs run, and publishing waits for approval.
3. Approve the `release` environment deployment.
4. Run `gh attestation verify` on each tarball of the release.
5. Commit the new `HELPER_VERSION` and `PINS` in `lib/helper.luau`, copied from the release's `SHA256SUMS`. A release cannot contain its own hashes, so this commit comes after the release.

## Limits

- The picker shows at most 200 rows. The rest shows as `N more...`.
- The built-in scorer works on ASCII only, with no typo tolerance and no directory search.
- Directory search runs on this machine only, not on remote hosts.
- Remote pane `cwd` is empty until that pane's shell reports it.
- Jira mode shows one site, the one `twg` is logged into. It needs `twg` on `PATH`.

## Acknowledgements

`fff-nav` is a small plugin that stands on other people's work. Thank you to:

- **[Tern](https://docs.stencil.so/tern)** by Stencil. The terminal multiplexer, its Luau plugin API and its native palette are the host and the design reference. The picker follows the palette's look so it scales with the UI font and the theme.
- **[fff](https://github.com/dmtrKovalenko/fff)** by Dmitriy Kovalenko. Its `fff-search` crate (MIT) powers directory search. Its fuzzy matching, which is tuned for file names and paths, is the model for how queries are scored here. The helper pins `fff-search` to an exact version.
- **[frizbee](https://github.com/saghen/frizbee)** by saghen, and its `neo_frizbee` crate (MIT). It is the SIMD typo-tolerant matcher behind the ranking.
- **[herdr-navigator](https://github.com/thanhdat77/herdr-navigator)** by thanhdat77. It is the reference for the ranking behaviour: every word must match (AND) and the whole row is one haystack. `fff-nav` copies that behaviour, not its code.
- **[Luau](https://luau.org)**, **[Rust](https://www.rust-lang.org)** and **[mise](https://mise.jdx.dev)**. The language, the helper and the tooling.

The logo is original artwork for this project. It does not use the marks of any project above.

## Contributing

Issues and pull requests are welcome. Pull requests run CI: Luau tests and analysis on Linux, and Rust format and clippy checks on Linux and macOS.

<a href="https://github.com/ditwrd/tern-fff/graphs/contributors">
 <img src="https://contrib.rocks/image?repo=ditwrd/tern-fff" />
</a>

## Star History

<a href="https://star-history.com/#ditwrd/tern-fff&Date">
 <img src="https://api.star-history.com/svg?repos=ditwrd/tern-fff&type=Date" alt="Star History Chart" />
</a>
