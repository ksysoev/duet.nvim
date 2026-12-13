# AGENTS.md

Guidance for AI agents (and humans) working on **duet.nvim**. Read this before you start an issue.
The full design and roadmap live in [issue #1](https://github.com/ksysoev/duet.nvim/issues/1). Each work item is a
GitHub issue with scope, interfaces, acceptance criteria and dependencies.

## What duet is

A Neovim plugin for pairing with AI coding agents. It combines three things:

1. **Agent terminal + context** (like [sidekick.nvim](https://github.com/folke/sidekick.nvim)): run the agent CLI in a
   Neovim terminal and send it the current file, selection, diagnostics or prompt templates.
2. **Agent → editor channel**: the agent can open files, show documents in buffers, and read editor context, through an
   MCP server that duet provides.
3. **Review loop** (like [revdiff](https://github.com/umputun/revdiff)): a diff/document review UI with line
   annotations. The output uses the revdiff annotation format. A review is started by the user (results are sent as a
   prompt) or by the agent (a blocking tool call that returns the annotations). Plan review hooks into the agent's plan
   mode.

**duet is agent-agnostic.** Claude Code, Codex CLI, opencode and GitHub Copilot CLI are the built-in adapters; others
follow. Never let agent-specific knowledge leak into core modules.

## Status

Early development. Work through the issues in milestone order: M0, M1, M1.5 Stability (tracked in #95), then M2 to
M5. Before you start an issue, check that its dependencies are merged. If the code disagrees with this file or #1, the
merged code wins. Update this file in the same PR when you change architecture or conventions.

The maintainer process (releasing, CI and its required checks, the site and the demo clips, and how the tooling
works) is in [CONTRIBUTING.md](CONTRIBUTING.md).

## Nested AGENTS.md

Some directories have an `AGENTS.md` of their own with the map and rules of that directory. An agent that loads nested
files (Claude Code) gets one when it reads a file in that directory; one that reads only the root (Codex, from the
repo root) does not: read the nested file yourself before you change that directory. Update the nearest `AGENTS.md`
in the PR that changes what it says.

- Before changing `bridge/` (the MCP and hook bridge processes, the RPC client of the editor, the JSON-RPC protocol)
  or how duet writes JSON (`lua/duet/utf8.lua`): read `bridge/AGENTS.md`.
- Before changing the core in `lua/duet/` (sessions and the terminal, send, status, the broker, launch, the tools,
  links, open, context, …; not `agents/` or `review/`): read `lua/duet/AGENTS.md`.
- Before changing an agent adapter or adding one (`lua/duet/agents/`: the adapter contract, the registry, the
  adapters and their screen readers): read `lua/duet/agents/AGENTS.md`.
- Before changing `lua/duet/review/` (the review view and session, sources, renderers, annotations and pads, the
  waiting review, the annotation format, walkthroughs): read `lua/duet/review/AGENTS.md`.
- Before writing or changing a test (`tests/`: helpers, acceptance tests, the fake agents, capture files) or running
  duet against a real agent CLI by hand (manual E2E with tmux): read `tests/AGENTS.md`.

## Architecture

```
┌──────────────────────── Neovim (parent) ────────────────────────┐
│ terminal  send  context  links  show  review/*  plan            │
│      │ chansend (bracketed paste)                               │
│      ▼                                                          │
│  [agent TUI]            broker: pending requests by id          │
│      │                     ▲   (resolved when the user acts)    │
│      │                     │ msgpack-RPC over $NVIM socket      │
└──────┼─────────────────────┼────────────────────────────────────┘
       │ stdio MCP           │                    hook (stdin JSON)
       ▼                     │                          │
  nvim -l bridge/mcp.lua ────┘     nvim -l bridge/hook.lua ◄── agent hooks
```

- **Editor → agent**: text is written to the agent's terminal job with bracketed paste (`send.lua`).
- **Agent → editor**: duet starts the agent with a **per-session MCP config** pointing at `bridge/mcp.lua`, run with
  `nvim -l` (Neovim as a Lua interpreter, so there are no Node/Python/Go dependencies). The bridge speaks MCP
  (newline-delimited JSON-RPC) on stdio and talks to the parent editor through `$NVIM`, which duet sets in the agent's
  environment.
- **Blocking calls never block the editor.** The bridge submits a request to `duet.broker`, which returns an id at
  once. The handler resolves it later, e.g. when the user submits a review, and the bridge polls or is notified. The
  agent's tool timeout is raised through the adapter's env.
- **Hooks** (plan review) use the same RPC/broker path through `bridge/hook.lua`.
- **No global side effects**: all agent config (MCP config, hook settings, system prompt) is generated per session in
  `stdpath("run")/duet/<session-id>/` (dir 0700, files 0600) and passed with CLI flags. Never write to the user's
  `~/.claude.json`, `~/.claude/settings.json`, or any other agent's global config.

## Module map

A module marked *planned* does not exist yet: the marker gives the milestone and the issue that add it. Every other
path below exists. `tests/test_doc.lua` checks both, in the map of every `AGENTS.md` (a nested file's paths are
relative to its directory), so the PR that adds a module drops its marker.

```
plugin/duet.lua            -- defines :Duet and the <Plug>(duet-…) mappings; loads no duet module at startup
lua/duet/
  AGENTS.md                -- the core's map and rules: every module of lua/duet/ but agents/ and review/
  agents/                  -- the agent adapters (map and rules: lua/duet/agents/AGENTS.md)
  review/                  -- the review: views, sources, renderers, annotations, walkthroughs (map and rules:
                           --   lua/duet/review/AGENTS.md)
bridge/                    -- the bridge processes, run with `nvim -l` (map and rules: bridge/AGENTS.md)
doc/duet.txt
scripts/selene_std.lua     -- writes selene's Neovim std (nvim.yml) from the pinned Neovim: `mise run std`
scripts/release.sh         -- the release workflow's checks (POSIX sh): classify a tag, on main, CI succeeded (waits)
scripts/site.lua           -- builds the documentation site from doc/duet.txt and README.md (`mise run site`, into
                           --   .site/): reads the manual, the README and $VIMRUNTIME/doc/tags, writes the pages; the
                           --   link check's errors and the README's: exit 1
scripts/site/              -- the site generator's modules (pure) and assets, loaded with dofile()
  vimdoc.lua               -- the manual parsed (vimdoc tree-sitter) into sections, blocks and inline runs; the
                           --   parser's problems (a code span wrapped onto the next line: unclosed)
  tags.lua                 -- the tag index (page, anchor id: neovim.io's encoding), links resolved (duet's anchors,
                           --   else neovim.io), the link check (no target, duplicate tag or anchor)
  html.lua                 -- the pages: index (the landing page), one per section (sidebar, previous/next),
                           --   relative links
  readme.lua               -- the README parsed (markdown and markdown_inline tree-sitter) into the landing page's
                           --   content as HTML: title, tagline (a bold paragraph), hero clip (the first `<img>`),
                           --   caption (a `<sub>` paragraph), intro, the `##`/`###` sections (a `<details>`'s
                           --   `<img>`: the clip); `<!-- landing: skip -->` … `<!-- landing: end -->` left out;
                           --   anything else it cannot render, an error naming the README line
  landing.lua              -- the landing page: the README's content in its frame (buttons, the hero, a feature
                           --   per `###` beside its clip, the `##` sections, Read on, footer); link (a README link:
                           --   a site page made relative, checked against the build's pages and anchors; a repo
                           --   file on GitHub)
  search.lua               -- the search index (sections, headings, tags) as search-index.js; find: search.js's
                           --   ranking in Lua, for the tests (keep the two alike)
  style.css  search.js     -- the stylesheet (light and dark) and the search box (no other JS)
demo/                      -- the README's clips (replay and record them: CONTRIBUTING.md): VHS tapes
                           --   (<clip>.tape), the editor's config (init.lua), the scenes (project.sh: duet.nvim before
                           --   a PR, its change uncommitted; the plan clip's: before an issue, Claude Code's
                           --   plansDirectory in it; the review-pr clip's: at a PR's base, a local origin with its
                           --   head, the fake gh first on the PATH of Claude's commands through a SessionStart hook),
                           --   the pins (deps.sh: plugins, font, Claude Code's version, mmdflux: the walkthrough's
                           --   diagrams)
  render.sh                -- mise run demo [<clip>] (replay; demo:ci: every clip with a fixture, vhs and ttyd
                           --   pinned, the Site workflow's) and demo:record <clip>: the pinned Claude
                           --   Code, a seeded Claude home, the mock, vhs; a failed take stops, naming the clip
                           --   (and the request; on GitHub Actions an error annotation too)
  mock.lua                 -- the mock of the Messages API (`nvim -l`, vim.uv TCP): replay a fixture
                           --   (demo/fixtures/<clip>/), or record one through the real API (curl)
  mock/http.lua            -- its HTTP/1.1: request parser, responses (pure)
  mock/fixture.lua         -- fixtures: parse, load, encode; request signatures; the replay's order per kind
                           --   and its errors; SSE events; a request's plan file and a reply retargeted to the
                           --   take's (plan mode names it at random; a block's cut deltas joined) (pure but for
                           --   reading files)
  gh.lua                   -- the fake gh of a take (`nvim -l`): record runs the real gh for a read and saves
                           --   its output (demo/fixtures/<clip>/gh.json), replay prints it again; anything else
                           --   (a write) refused, failing the take; check: every recorded call replayed
  gh/calls.lua             -- the reads it lets through (check), a call's lookup, gh.json parse/encode (pure)
tests/                     -- unit, integration and acceptance tests (map and rules: tests/AGENTS.md)
```

## Core contracts

These are the main interfaces. Change them only deliberately, and update #1 and this file when you do.

**Agent adapter** (`lua/duet/agents/*.lua`): the contract is the annotations in `lua/duet/agents/init.lua`
(`duet.Agent`, `duet.Capabilities`, `duet.LaunchSpec`, `duet.LaunchPlan`, …), and its rules are in
`lua/duet/agents/AGENTS.md`: the core branches on `capabilities`, never on the agent's name, calls adapters through
the `agents.*` wrappers where one exists, and `launch` stays pure.

**Launch**: what `duet.launch` builds, offers and writes for a session is in `lua/duet/AGENTS.md` (Launch)
and `launch.lua`.

**Agent status, session readiness and lifecycle, broker**: the rules are in `lua/duet/AGENTS.md`, the details in
`status.lua`, `terminal.lua` and `broker.lua`.

**MCP protocol, bridge processes, JSON files**: the MCP protocol (`bridge/protocol.lua`), the bridge processes (their
RPC client of the editor, start, failure policy and exit) and the UTF-8 rule of the JSON duet writes
(`lua/duet/utf8.lua`) are in `bridge/AGENTS.md`.

**Review source, renderer, annotator, review session, waiting review, annotation format, questions**: the
review's contracts are in `lua/duet/review/AGENTS.md`.

## Conventions

- **Neovim >= 0.11**. Use `vim.system`, `vim.uv`, `jobstart({ term = true })`. No hard plugin dependencies. Optional
  integrations (snacks, telescope) are detected at runtime, with a fallback to `vim.ui.*`.
- **Clear over clever.** Small modules with one responsibility. Prefer pure functions (parsing, formatting, protocol,
  launch planning) and keep UI code thin around them.
- **Errors**: functions that can fail return `nil, err` (a string with context, e.g. `"source: invalid ref 'foo': …"`).
  Throw only on programmer errors. User-facing messages go through `duet.util.notify`. Debug detail goes through
  `duet.log` to `stdpath("log")/duet.log`. A caught error (pcall) shown to the user or returned to the agent goes
  through `util.error_line(context, err)`: `context: <one line>` (`util.error_message()`, no stack traceback), with
  the full error logged. Never `print` in the bridge: **stdout belongs to the MCP protocol**, so
  diagnostics go to stderr or the log.
- **Don't block the editor.** Run git and other subprocesses through `vim.system` with callbacks. Schedule UI work
  with `vim.schedule`. Sync wrappers are for tests only. The exceptions: health checks, which may run short
  synchronous subprocesses with a timeout (e.g. `claude --version`), the terminal's BufWinLeave, which waits at
  most 500 ms (`terminal/exec.lua` `wait()`) for a just-started agent to run exec before Neovim can hang it up,
  and `launch.agent_version()`, which runs an adapter's `cmd` plus `version_args` once per editor (per command,
  version arguments, env and session root, in that root, cached) before the first session there, 1 s at most (#478).
- **Registries and lazy loading.** Nothing under `duet.*` loads at startup, so never rely on a module registering
  itself when it loads: built-ins are registered from a registry's built-in section (`lua/duet/AGENTS.md`).
- **Buffers, windows and subcommands**: ask the one function for each question about a buffer or window, and give a
  subcommand the `impl(args, opts)` shape; both in `lua/duet/AGENTS.md`.
- **Fail open toward the agent.** If duet breaks (parent gone, bad payload), a hook exits 0 with no output, and a tool
  returns an `isError` result instead of hanging.
- **Naming**: module tables are `M`; classes are `PascalCase` with `Class.new`; private helpers are `local function`.
  Highlight groups are `Duet*`, linked to standard groups with `default = true`. Filetypes are `duet_*`. Buffer names
  are `duet://…`.
- **Docs**: LuaLS annotations (`---@class`, `---@param`, `---@return`) on every public function and type. Each new
  command, option or tool goes into `doc/duet.txt` in the same PR.
- **Config**: every new option gets an entry in `config.schema` (the source of truth for allowed keys), a default in
  `config.defaults` when it has one, and a vimdoc entry. In the schema, mark maps keyed by the user with
  `open = true`, use `*` for per-entry fields (`["agents.*.cmd"]`), and `optional = true` for options with no default.
  Read options with `config.get()` at call time rather than caching them. Some options set something up when a session
  starts, and a later `setup()` does not reach sessions already running: `terminal.keys` (the terminal's own
  mappings), `links.highlight` (the highlighter), `watch.enabled` (read when a session starts or ends),
  `watch.autoread` (read when watching starts, i.e. when a session starts while none runs), `tool_timeout_ms`,
  `system_prompt`, `skills` and `log_level` (given to the agent and its bridge when its session starts), and `plan.enabled` and
  `plan.timeout` (the plan hook and its timeout in the agent's settings, written when its session starts), and
`review.walkthrough` (a walkthrough's keys, read when it opens; on the file's own buffer, when a review first shows
it; checked at `setup()` and again then, with the leaders of that moment: `config.walkthrough_keys()` leaves out a key
that clashes, and the walkthrough warns once). Their vimdoc entries say
  so; a new option of this kind does too.
  `tests/test_doc.lua` checks that every schema key has a help tag (`duet-config-<path>`, `*` segments dropped, `.`
  as `-`) and that the vimdoc's Defaults block equals `config.defaults`.
- **Logging**: `log.lua` loads in the bridges too; its rules are in `lua/duet/AGENTS.md`.
- **Site and demo**: the site is generated from `doc/duet.txt` and, for its landing page, `README.md`, so the README
  is the one source of the features, install and quick start; its own parts (badges, notes, pointers) stay between
  `<!-- landing: skip -->` and `<!-- landing: end -->`. `mise run site` fails on a `|tag|` or `'option'` with no
  target, a duplicate tag or anchor, a README link to a site page or anchor that does not exist, a README construct
  the landing page cannot render, and a code span the parser cannot close: keep a code span on one line of the
  manual. A change that breaks a demo clip's replay (a new or renamed MCP tool changes the requests the mock matches)
  records its fixture again (`mise run demo:record <clip>`) in the same PR. How the site and the clips are built:
  `CONTRIBUTING.md`.
- **Tooling**: [mise](https://mise.jdx.dev) (`mise.toml`) pins the tools and defines the tasks. Run `mise trust && mise
  install` once.
- **Workflows**: `mise run lint` lints `.github/` (actionlint, zizmor) and fails on any finding. Pin an action by
  commit SHA with the version in a comment (`uses: actions/checkout@<sha> # v7.0.1`). A zizmor finding that stays gets
  an ignore with its reason, inline (`# zizmor: ignore[<audit>] <why>`) or in a `zizmor.yml`. Give each job of
  `release.yml` its own permissions (`permissions: {}` at the top). No cache in a workflow that deploys: a PR's run
  could poison the one `main` uses.
- **Formatting and lint**: StyLua (`stylua.toml`) and selene (`selene.toml` + `vim.yml`). Run `mise run fmt`, then
  `mise run lint`, before committing. Test files `require("mini.test")` instead of using the `MiniTest` global.
  selene knows Neovim's names (`nvim.yml`, generated: never edit it; a name it misses goes in `vim.yml` with a
  comment; on a bump of the pinned Neovim, `mise run std`: see `CONTRIBUTING.md`). A test that stubs a `vim`
  function (`vim.system = …`) says `-- selene: allow(incorrect_standard_library_use)` on the line before.
- **Type check**: `mise run typecheck` runs lua-language-server over the whole repo (plugin code and tests) and
  fails on any finding; `mise run lint` runs it, so `check` and CI's lint job do too. A function with any `@param` or
  `@return` annotates every parameter and return value (`incomplete-signature-doc`; an unused parameter is `_`, left
  out of the annotations), no unused locals, and a function that yields through `coroutine.yield`
  (`review/source.lua`'s `await`), and each one that calls it, is `---@async`. Fix a finding (the annotation, a `---@cast`, an `assert()` on a helper's result in a test)
  rather than suppress it; a genuine false positive is suppressed at the line only, with its reason:
  `---@diagnostic disable-next-line: <code> -- <reason>`. Never file-wide, never in `.luarc.json`.
- **Convention checks**: `tests/test_conventions.lua` (part of `mise run test`) scans `lua/`, `bridge/` and `plugin/`
  as text, line by line (comments and the inner lines of long strings left out), and fails with the file, the line
  and the rule on each violation of: `agent-name` (a comparison with a built-in agent's name outside that agent's
  adapter modules, or `agent.name ==`/`~=` outside the adapter modules), `bridge-stdout` (`print(`, `io.write(` or
  `io.stdout:write(` in `bridge/`), `terminal-plumbing` (`nvim_chan_send`/`chansend` outside `duet.terminal`;
  `b:duet_session` outside `duet.terminal`, `b:duet_hand` and `w:duet_*` outside `duet.terminal.layout`, through
  `vim.b`/`vim.w`, `b:`/`w:`, the `nvim_*_var` API or `getbufvar`/`getwinvar`), `load-time` (a registry call,
  `register…(` or through `pcall`, on a module's top level: an unindented line, or one in a top-level block outside a
  function, as StyLua indents them; allowed after the built-in section's header comment of `commands.lua`,
  `health.lua` and `launch.lua`, which the test checks is there) and `sync-wait` (any `:wait(`, `fn.system`,
  `systemlist`, `jobwait`, `io.popen`, `os.execute` outside `health.lua` and `terminal/exec.lua`). A line that must
  break one ends with the comment `-- convention-ok: <rule>: <why>`, naming that rule (one per line); a marker for
  another rule, or without a reason, does not count. Text matching misses aliases (`local f = vim.fn.chansend`), which
  review still catches. A new rule gets a name, its table-driven cases (a violation caught, a marked line accepted)
  and a line here.

## Testing

How to write tests (helpers, flakes, acceptance tests, capture files, the fake agents, manual E2E against the real
agent CLI in tmux) is in `tests/AGENTS.md`. Tests use `mini.test`, bootstrapped by `tests/minimal_init.lua`, at two
levels: unit and integration tests (`tests/**/test_*.lua` outside `tests/e2e/`, `mise run test`) and acceptance tests
(`tests/e2e/**/test_*.lua`, `mise run test:e2e`).

- **The acceptance rule**: every acceptance criterion of an issue maps to a test (an acceptance test in `tests/e2e/`
  for a feature, through user entry points), or, for a criterion that needs the real agent CLI, a "Manual E2E" note
  in the PR. A bug fix adds a regression test at the lowest level that reproduces it.
- **Commands**: `mise run check` runs lint (with the type check and the workflow lint) and both suites. The tasks use
  `nvim` on `PATH`, or `$DUET_NVIM_BIN`; never `$NVIM`, which holds the parent socket inside a Neovim terminal. CI runs
  lint and both suites on each PR; its matrix, required checks and coverage are in `CONTRIBUTING.md`.
- **Running part of a suite**: `mise run test tests/test_send.lua …` (or `test:e2e`, or `sh tests/run.sh unit|e2e
  [<file>...]`) runs only those files, each a test file of the suite. `DUET_TEST_TIMES=1` prints each file's time
  and case count after the run (CI's Test jobs set it); a path ending in `.lua` writes them there as well, as a Lua
  table (a later run updates the entries of the files it ran). The logic is in `tests/runner.lua`, tested by `tests/test_runner.lua`.
- **Coverage**: `mise run coverage` runs both suites with line coverage; for part of a suite and how it works, see
  `CONTRIBUTING.md`.

## Working on an issue

1. Read #1, this file, and the issue. Check that the dependencies listed in the issue are merged.
2. Branch from `main`: `feat/<issue>-<slug>` (or `fix/…`, `docs/…`, `chore/…`).
3. Keep the PR to the issue's scope. If you find necessary work outside it, note it in the PR, or open a new issue
   instead of expanding the PR.
4. Facts about external tools (Claude Code CLI flags, hook schemas, MCP spec, other agents' CLIs) change often.
   **Verify them against current docs** rather than relying on memory, and link what you used in the PR:
   - Claude Code: https://docs.anthropic.com/en/docs/claude-code/cli-reference, `…/mcp`, `…/hooks`, `…/settings`
   - MCP: https://modelcontextprotocol.io/specification
5. Before opening the PR: `mise run fmt` then `mise run check` pass (it runs `mise run lint`, `mise run test` and
   `mise run test:e2e`), docs are updated, and the acceptance criteria are checked off, each with its test (see
   "Acceptance tests" in `tests/AGENTS.md`).
6. Commits: imperative subject (`Add broker request lifecycle`), body explaining why. Reference the issue in the PR
   (`Closes #N`). No AI attribution trailers or "generated with" lines.

## Don'ts

- Don't write to any agent's global config, or the user's dotfiles.
- Don't block the main loop waiting for the user or a subprocess (the exceptions are listed under "Don't block the
  editor" in Conventions).
- Don't print to stdout from `bridge/*`.
- Don't add hard dependencies on other plugins.
- Don't branch on agent name in core modules.
- Don't change the annotation format away from revdiff compatibility.
