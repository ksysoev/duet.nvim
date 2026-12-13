# Contributing to duet.nvim

Read [AGENTS.md](AGENTS.md) first: the architecture, the conventions, and how to work on an issue.

Some directories have an `AGENTS.md` of their own, e.g. [bridge/AGENTS.md](bridge/AGENTS.md); the root one lists
them. Claude Code 2.1.277 and later reads `AGENTS.md` files natively: the root one at start, a nested one when it reads
a file in that directory. It skips them all when the project (or a directory above it) has a `CLAUDE.md` or
`CLAUDE.local.md`, so don't add one (or set "Project instructions" in `/config` to read both). Codex reads the
`AGENTS.md` files from the repo root down to its working directory.

## Development

Tooling is managed with [mise](https://mise.jdx.dev):

```sh
mise trust && mise install   # once: installs the pinned StyLua, selene and lua-language-server
mise run fmt                 # format
mise run check               # lint (with the type check) + tests (run before opening a PR)
```

Tests use [mini.test](https://github.com/nvim-mini/mini.nvim), which is cloned into `.tests/` on first run. They use
the `nvim` on your `PATH`; set `DUET_NVIM_BIN` to test another binary. To try the plugin in a clean editor:
`nvim --clean -u tests/minimal_init.lua`.

## Demo clips

The README's demo clips are rendered from the [VHS](https://github.com/charmbracelet/vhs) tapes in `demo/` by replaying
a recorded Claude Code session: the real Claude Code CLI (an exact version, pinned in `demo/deps.sh` and installed by
the task into `.tests/demo/`, never the `claude` on your `PATH`) runs in duet's terminal with a Claude home of its own,
and talks to a local mock of the Messages API (`demo/mock.lua`, run with `nvim -l`) instead of Anthropic's. The mock
answers each model request with the next reply recorded in `demo/fixtures/<clip>/`. Claude Code's own screens and tool
calls (duet's MCP tools, the plan hook, edits, Bash) run as in a real session; only the model's replies are canned.
In plan mode Claude Code names its plan file at random, so replay gives a reply that writes the recorded plan file
the take's name instead. The PR review clip's `gh` is a fake (`demo/gh.lua`): a recording runs your `gh` for each read
Claude asks for and saves its output in `demo/fixtures/review-pr/gh.json`, which a replay prints again, with no `gh`
login and no network. It refuses anything but a read (a review, a comment, any POST) in both modes, and the take fails.

- **Replay**: `mise run demo` renders every clip that has a fixture into `demo/out/<clip>.gif` (`mise run demo
  review` renders one). It needs no login and makes no model call. A take that asks for a reply the fixture does not
  have (Claude Code or duet now behaves differently) stops with an error that names the clip and the request: record
  the clip again. Replay warns when a fixture was recorded with another Claude Code version.
- **Record**: `mise run demo:record review` runs the same take against the real API with your credentials:
  `ANTHROPIC_API_KEY`, or `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token`. The mock passes each request on with
  them (curl) and writes the replies, the Claude Code version and the scene's commit to `demo/fixtures/review/`; the
  take's Claude Code never sees them, and the fixture never holds them: the mock replaces them with `<redacted>` in
  what it saves, and the task refuses a recording that still has them. Watch `demo/out/review.gif`, record again until
  the take reads well, and commit the fixture.

Both need `vhs` (`brew install vhs`), `npm` (to install the pinned Claude Code once), `curl` (to download the pinned
mmdflux once, for the walkthrough) and the demo's font (`mise run demo:font` once: JetBrainsMono Nerd Font, into
`~/Library/Fonts` on macOS or `$XDG_DATA_HOME/fonts`, by default `~/.local/share/fonts`, on Linux). Each take runs in
a scratch project at `/tmp/duet-demo` (`demo/project.sh`; each scene is duet.nvim itself before a PR, with that PR's
change uncommitted: #502 for the walkthrough, #554 for the review clip; the plan clip's is duet.nvim before issue
#453, which Claude plans; the PR review clip's is duet.nvim at the base of PR #572, which Claude reviews, its `origin`
a local repository that serves the PR's head as GitHub would). The demo's editor has Tokyo Night, nvim-web-devicons
and lualine, which the task fetches into the demo's own Neovim data directory (`NVIM_APPNAME=duet-demo`), and renders
the walkthrough's Mermaid diagram with [mmdflux](https://github.com/kevinswiber/mmdflux), which the task downloads into
`.tests/demo/` (macOS, and Linux on x86-64); their commits and the font's and mmdflux's releases are pinned in
`demo/deps.sh`.

The clips are not committed. The `Site` workflow renders every clip that has a fixture (`mise run demo:ci`, on Linux:
`mise run demo` with vhs and ttyd pinned as tools of that task; the fixtures are recorded on macOS, so on Linux
`/private/tmp` is linked to `/tmp`) and publishes them with the site, at
`https://ksysoev.github.io/duet.nvim/demo/<clip>.gif`, which the README and the site's landing page show. It runs on
each push to `main` that changes duet (`lua/`, `bridge/`, `plugin/`), the demo (`demo/`), the site or the tools' pins
(`mise.toml`, `mise.lock`), so the clips follow the UI. A clip that fails to render fails the run, naming the clip,
and nothing is deployed: the site keeps its last good version. A pull request that changes those paths gets the clips
as the workflow artifact `demo-gifs`, and deploys nothing.

## Pull requests

Before opening one, run `mise run fmt` and `mise run check`, and update `doc/duet.txt` for each new command, option or
tool. The full checklist is under "Working on an issue" in [AGENTS.md](AGENTS.md).
