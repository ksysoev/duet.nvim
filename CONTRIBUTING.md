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
mise trust && mise install   # once: the pinned StyLua, selene, lua-language-server, actionlint and zizmor
mise run fmt                 # format
mise run check               # lint (type check and workflow lint included) + both test suites (before a PR)
```

The header of `mise.toml` lists every task.

Tests use [mini.test](https://github.com/nvim-mini/mini.nvim), which is cloned into `.tests/` on first run. They use
the `nvim` on your `PATH`; set `DUET_NVIM_BIN` to test another binary. To try the plugin in a clean editor:
`nvim --clean -u tests/minimal_init.lua`.

## Tooling internals

The rules a change must follow when it hits these tools are in [AGENTS.md](AGENTS.md), under Conventions; this is how
the tools work.

- **selene's Neovim std**: selene knows Neovim's names, so a misspelled `vim.api.*`, `vim.fn.*` or `vim.fs.*` fails
  lint (as do the wrong number of arguments to a `vim.api` function, too many to a Lua one, and a deprecated API
  function). `nvim.yml` is generated from the pinned Neovim (the one CI's lint job installs) by
  `scripts/selene_std.lua`; never edit it. `vim.yml`, kept by hand, bases on it and adds the names it misses, such as
  one only nightly or 0.11 has, each with a comment. On a bump of the pinned Neovim, change `PIN` in the script with
  the CI pin and run `mise run std` with that nvim (`$DUET_NVIM_BIN`; the script refuses another version), then fix
  what `mise run lint` finds.
- **The type check**: `mise run typecheck` (part of `lint`) runs lua-language-server over the whole repo (plugin code
  and tests) at Hint level with `.luarc.json`, which turns on the opt-in groups `luadoc`, `strict`, `unused`, `await`
  and `conventions` (`strong`, i.e. `no-unknown`, stays off) and brings in the libraries (the Neovim runtime,
  mini.test). The runtime comes from `nvim` on `PATH`, or `$DUET_NVIM_BIN`, and the findings depend on its
  annotations: CI pins the Neovim of its lint job, so a finding may show there and not with another local Neovim.
- **The workflow lint**: `mise run lint:workflows` (part of `lint`) runs
  [actionlint](https://github.com/rhysd/actionlint) on `.github/` (syntax, `${{ }}` expressions, contexts, `needs`;
  its shellcheck and pyflakes passes off, so the result does not depend on what is on `PATH`) and
  [zizmor](https://docs.zizmor.sh) with its offline audits (template injection, unpinned actions, permissions,
  persisted credentials), failing on any finding. Dependabot (`.github/dependabot.yml`) proposes action updates
  weekly, a week after a release.
- **Coverage**: `mise run coverage` runs both suites with line coverage and writes `.tests/coverage/lcov.info` (LCOV,
  paths from the repo root) and `.tests/coverage/summary.txt` (per file and total, also printed). Its `deps:coverage`
  task installs luacov and luacov-reporter-lcov as pinned rocks into `.tests/rocks/`, with Lua 5.1 (and the luarocks
  mise installs with it) as that task's own tool, so `mise install` and the other tasks install none of it.
  `DUET_COVERAGE=1` turns coverage on in every process the tests run: the runner, each child Neovim
  (`tests/minimal_init.lua`) and each bridge (a guarded hook at the top of `bridge/boot.lua`, silent on stdout).
  Without it nothing is loaded and no stats file is written. Each process saves its own stats file under
  `.tests/coverage/stats/` on `VimLeave`, after duet's own exit handlers (a killed process loses its stats), and
  `nvim -l tests/linecov.lua report` merges them (`tests/coverage.sh`; the merge and the stats format are tested by
  `tests/test_linecov.lua`). Only `lua/`, `bridge/` and `plugin/` count, a file no process loaded with no hits; the
  lines a bridge runs before the hook (the first lines of `bridge/mcp.lua`, `bridge/hook.lua` and `bridge/boot.lua`)
  are never counted. The line hook makes a run about 1.4 times slower, so `test` and `check` leave it off. For part of
  a suite: `DUET_COVERAGE=1 mise run test <file>…` (or `test:e2e`, after `mise run deps:coverage`), then
  `nvim -l tests/linecov.lua report`; the report merges every stats file there, so `rm -rf .tests/coverage` first.

## CI

`.github/workflows/ci.yml` runs Lint & format, and the Test and E2E suites alongside it (not after it), in one of two
matrices; its header comment is the reference.

- **A PR** runs ubuntu × {v0.11.7, stable, nightly} and macOS × stable. **The full matrix**, ubuntu and macOS ×
  {v0.11.7, stable, nightly}, runs on every push to `main`, daily, on a manual run and on a PR with the `ci:full`
  label (when it is added, and on each push while it is there; a re-run of an earlier run keeps that run's matrix).
  Label a PR that touches macOS- or version-specific code.
- **Required checks**: Lint & format, and Test and E2E on ubuntu v0.11.7, ubuntu stable and macOS stable. Nightly cells
  run but are not required. A newer push cancels a PR's run; a run on `main` is never cancelled.
- **Coverage on CI**: the ubuntu stable cell of Test and E2E, and no other, runs its suite with `DUET_COVERAGE=1` and
  uploads `.tests/coverage/lcov.info` to [Codecov](https://codecov.io) with the flag `unit` or `e2e` (the
  `CODECOV_TOKEN` repo secret). A failed upload (e.g. a fork's PR without the secret), luacov install or report leaves
  the job green. `codecov.yml` keeps Codecov's statuses informational (nothing fails on coverage), declares the two
  flags, and has Codecov comment on the PR once both uploads are in.
- CI's Test jobs set `DUET_TEST_TIMES=1` (each test file's time and case count), and a failed E2E case's artifacts
  are uploaded as `e2e-artifacts-<os>-<nvim>`.

## The site

The manual's one source is `doc/duet.txt`; the site on GitHub Pages (https://ksysoev.github.io/duet.nvim/) is
generated from it, one page per numbered section, with a landing page as its index generated from `README.md`
(`scripts/site/readme.lua` parses it, `scripts/site/landing.lua` frames it). So the README is the one source of the
features, install and quick start; its own parts (badges, the early-development note, the pointers to the manual and
this guide) sit between `<!-- landing: skip -->` and `<!-- landing: end -->`.

`mise run site` builds it into `.site/` (ignored; open `.site/index.html`) with `scripts/site.lua`. The build fails,
naming the line, on a `|tag|` or `'option'` with no target (duet's tags, else Neovim's from `$VIMRUNTIME/doc/tags`,
linked to neovim.io), on a duplicate tag or anchor, on a code span the parser cannot close, on a README link to a page
or anchor of the site the build does not have, and on a README construct the landing page cannot render. The
generator's modules are pure and tested by `tests/test_site.lua`. The `Site` workflow (`.github/workflows/site.yml`,
whose header and `paths` say when) builds it on a PR and builds and deploys it on a push to `main`. It uses no cache:
a PR's run could poison the one `main` uses.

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

The clips are not committed. The `Site` workflow's job Render renders every clip that has a fixture (`mise run
demo:ci`, on Linux: `mise run demo` with vhs and ttyd pinned as tools of that task, Ubuntu's ffmpeg, and the font by
`mise run demo:font`; the fixtures are recorded on macOS, so on Linux `/private/tmp` is linked to `/tmp`, and
`demo/render.sh` refuses a replay where `/private/tmp/duet-demo` is not the scene). On `main`, the job Build puts them
in `.site/demo/<clip>.gif` before the Pages upload (`mise run site` does not render them), so they are published with
the site, at
`https://ksysoev.github.io/duet.nvim/demo/<clip>.gif`, which the README and the site's landing page show. It runs on
each push to `main` that changes duet (`lua/`, `bridge/`, `plugin/`), the demo (`demo/`), the site or the tools' pins
(`mise.toml`, `mise.lock`), so the clips follow the UI. A clip that fails to render fails the run, naming the clip,
and nothing is deployed: the site keeps its last good version. A pull request that changes those paths gets the clips
as the workflow artifact `demo-gifs`, and deploys nothing.

A change that breaks a replay (a new or renamed MCP tool changes the requests the mock matches) records the fixtures
again in the same PR. The README's hero and the feature sections' collapsed clips (each `<img>` with its width and
height) show `https://ksysoev.github.io/duet.nvim/demo/<clip>.gif` (`landing.DEMO_URL`); `tests/test_site.lua`
checks each such clip has a fixture. A clip with no fixture yet keeps its user-attachments URL and is listed in that
test's `WAITING_FOR_FIXTURE`, which it leaves with its fixture.

## Releasing

A tag is a release, and the tag is the only version: nothing in the repo holds one (the rockspec is generated, and
`duet.version` reads the install path). `.github/workflows/release.yml` runs on a pushed `v*` tag; its header and
`scripts/release.sh`'s say what each job and check does.

- **Cut a release**: `git tag vX.Y.Z <commit>` on a commit of `main` whose CI ran (CI runs on the last commit of each
  push to `main` only, so tag one of those), then `git push origin vX.Y.Z`. The rock `duet.nvim X.Y.Z` is published to
  luarocks.org ([luarocks-tag-release](https://github.com/lumen-oss/luarocks-tag-release): `lua/` as its modules,
  Neovim's runtime directories and `bridge/` copied), then a GitHub Release with generated notes.
- **A pre-release**: `vX.Y.Z-<pre>` (e.g. `v1.2.0-rc.1`) makes a GitHub pre-release only, no rock.
- **The gate** (job Check, `scripts/release.sh`, tested by `tests/test_release.lua`): the tag is SemVer, the commit is
  on `main`, and a `ci.yml` run of `main`'s own events (push, schedule, dispatch) for it passed; Check waits while
  that run is going, and nothing is published before it passes. A run passes when every job but the Neovim nightly
  cells (not required checks) succeeded, a skipped one not counting as success, so a new required job counts with no
  edit to the gate. Failed nightly cells give a warning, and still turn the run red on `main`. The gate catches
  mistakes, not abuse: a tag runs the workflow and script of its own commit, and tags are not protected. Run a check
  locally with `GH_REPO=ksysoev/duet.nvim sh scripts/release.sh on-main <sha>` (or `ci <full sha>`, `classify
  <tag>`).
- **The rockspec's description** is `.github/extra.rockspec`, the action's `template` in both jobs that run it
  (LuaRocks, Rock (test mode)): Lux takes its `description` table whole, so every field is in the file. luarocks.org
  fills a module's page from the first rockspec uploaded only and never updates it, so a change to the text reaches
  https://luarocks.org/modules/ksysoev/duet.nvim by hand: paste it from that file into the module's Edit form there.
- **The secret**: the LuaRocks job runs in the GitHub environment `luarocks`, which holds `LUX_API_KEY` (a
  luarocks.org API key of the rock's owner); no other job sees it. Each job has its own permissions (`permissions: {}`
  at the top).
- **Re-running** a release is safe: the action skips a version luarocks.org has, and Publish skips a GitHub Release
  that exists. So re-run a run that failed after the upload: the rock is out, the GitHub Release is not yet. A
  published rock version cannot be replaced: fix forward with the next patch version.
- **A PR** that changes the workflow, the script, the template or what the rock ships (the workflow's `paths`, kept in
  step with its `copy_directories`) runs the job Rock (test mode): the rock built as 0.0.0 and installed locally, no
  upload, no secret.

## Pull requests

Before opening one, run `mise run fmt` and `mise run check`, and update `doc/duet.txt` for each new command, option or
tool. The full checklist is under "Working on an issue" in [AGENTS.md](AGENTS.md).
