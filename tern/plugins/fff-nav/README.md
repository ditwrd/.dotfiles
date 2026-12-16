<div align="center">

# fff-nav

Fuzzy-jump to any terminal pane by its working directory, across every Tern session.

[![CI](https://img.shields.io/github/actions/workflow/status/ditwrd/tern-fff/ci.yml?style=for-the-badge&branch=main)](https://github.com/ditwrd/tern-fff/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/ditwrd/tern-fff?style=for-the-badge)](https://github.com/ditwrd/tern-fff/releases)
[![Stars](https://img.shields.io/github/stars/ditwrd/tern-fff?style=for-the-badge)](https://github.com/ditwrd/tern-fff/stargazers)

</div>

## What is this?

`fff-nav` is a [Tern](https://docs.stencil.so/tern) plugin. It opens a live fuzzy picker over every terminal pane and matches on working directory, session (space), tab, program and title.

What it adds over Tern's built-in navigator:

- **Grouped as a tree.** Each space is a root line. Its tabs sit under it, and each tab lists its panes, so you can see how panes are laid out inside a space. The current space and tab are marked.
- **Recency first.** Every focus change is recorded, including native ones (click, key, tab or space switch). Recently used panes and spaces rank higher. With an empty query, the previous pane is selected, so Enter jumps back.
- **All machines.** Panes on remote Tern hosts are listed under `<host> · <space>`, and focus works across hosts.
- **Directories.** Queries also search directories under configured roots and open a match in a new tab.
- **Pin and jump back.** Pinned panes rank first. One command toggles between the last two panes.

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

Then run **Go to terminal (by cwd)...** from the palette, or bind it. The plugin also provides the `jump-back` and `toggle-pin` commands.

## Usage

**Live query.** Rows re-rank and re-highlight on every keystroke. Up/Down move over rows (group headers are skipped). Enter goes to the pane or opens the directory. In the picker, Ctrl+B pins or unpins the selected terminal.

**Query syntax.** Plain words fuzzy-match the whole row. Tokens with a prefix are substring filters on one field:

- `@space`: matches the space name. For remote panes, it also matches the host name.
- `!program`: matches the running program.
- `/path`: matches the working directory.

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
├── helper/
│   ├── src/
│   ├── tests/
│   ├── Cargo.lock
│   ├── Cargo.toml
│   └── build.sh
├── lib/
│   ├── collect.luau
│   ├── dirs.luau
│   ├── focus.luau
│   ├── helper.luau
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

## Contributing

Issues and pull requests are welcome. Pull requests run CI: Luau tests and analysis on Linux, and Rust format and clippy checks on Linux and macOS.

<a href="https://github.com/ditwrd/tern-fff/graphs/contributors">
 <img src="https://contrib.rocks/image?repo=ditwrd/tern-fff" />
</a>

## Star History

<a href="https://star-history.com/#ditwrd/tern-fff&Date">
 <img src="https://api.star-history.com/svg?repos=ditwrd/tern-fff&type=Date" alt="Star History Chart" />
</a>
