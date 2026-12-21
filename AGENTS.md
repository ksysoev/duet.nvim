# AGENTS.md

Guidance for AI agents (and humans) working on **duet.nvim**. Read this before you start an issue. The design and
roadmap live in [issue #1](https://github.com/ksysoev/duet.nvim/issues/1); each work item is a GitHub issue.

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

**duet is agent-agnostic.** Claude Code, Codex CLI, opencode, GitHub Copilot CLI, pi and Kiro CLI are the
built-in adapters; others follow. Never let agent-specific knowledge leak into core modules.

## Status

Early development, worked through GitHub issues by milestone. Before you start an issue, check that its dependencies
are merged. If the code disagrees with an `AGENTS.md` or #1, the merged code wins.

The maintainer process (releasing, CI, the site, the demo clips, how the tooling works) is in
[CONTRIBUTING.md](CONTRIBUTING.md).

## Nested AGENTS.md

Some directories have an `AGENTS.md` of their own with the map and rules of that directory. An agent that loads nested
files (Claude Code) gets one when it reads a file in that directory; one that reads only the root (Codex, from the
repo root) does not: read the nested file yourself before you change that directory.

- `bridge/AGENTS.md`: before changing `bridge/` (the MCP and hook bridges, their RPC client, the JSON-RPC protocol)
  or how duet writes JSON (`lua/duet/utf8.lua`).
- `lua/duet/AGENTS.md`: before changing the core in `lua/duet/` (sessions and the terminal, send, status, the broker,
  launch, the tools, links, logging, the registries, …; not `agents/` or `review/`).
- `lua/duet/agents/AGENTS.md`: before changing or adding an agent adapter (the contract, the registry, the screen
  readers).
- `lua/duet/review/AGENTS.md`: before changing the review (views, sources, renderers, annotations, the waiting review,
  the annotation format, explanations).
- `tests/AGENTS.md`: before writing or changing a test (helpers, acceptance tests, the fake agents, capture files) or
  running duet against a real agent CLI by hand (manual E2E with tmux).

## Editing the AGENTS.md files

- **No issue numbers or history**: say what is true now. An issue number stays only where it names a decision a
  reader must look up (#1, the design).
- **Point to the source of truth** (the code, LuaLS annotations, module headers, `doc/duet.txt`, `CONTRIBUTING.md`)
  instead of restating it; a detail worth keeping that the source lacks goes into it.
- **Area detail goes into the nearest nested `AGENTS.md`**; the root keeps what every change needs.
- **Update the nearest `AGENTS.md` in the PR** that changes what it says (a contract, a convention, a module).
- **Budgets**: the root `AGENTS.md` at most 16 KiB, each nested one at most 12 KiB; `tests/test_doc.lua` fails above
  them. Over budget, move detail out rather than raise it.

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
  `nvim -l` (no Node/Python/Go dependencies). The bridge speaks MCP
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

One line per directory or top-level module; a nested `AGENTS.md` maps its directory's modules, and a module's header
says the rest. A path marked *planned* does not exist yet; `tests/test_doc.lua` checks every `AGENTS.md`'s map (a
nested file's paths relative to its directory), so the PR that adds a module drops its marker.

```
plugin/duet.lua            -- defines :Duet and the <Plug>(duet-…) mappings; loads no duet module at startup
lua/duet/                  -- the core (map and rules: lua/duet/AGENTS.md)
  agents/                  -- the agent adapters (map and rules: lua/duet/agents/AGENTS.md)
  review/                  -- the review and explanations (map and rules: lua/duet/review/AGENTS.md)
bridge/                    -- the bridge processes, run with `nvim -l` (map and rules: bridge/AGENTS.md)
doc/duet.txt               -- the user manual (vimdoc), the source of the site's pages
scripts/selene_std.lua     -- writes selene's Neovim std (nvim.yml) from the pinned Neovim: `mise run std`
scripts/release.sh         -- the release workflow's checks: classify a tag, on main, CI succeeded
scripts/site.lua           -- builds the documentation site from doc/duet.txt and README.md (`mise run site`)
scripts/site/              -- the site generator's modules (pure, loaded with dofile()) and assets (CONTRIBUTING.md)
demo/                      -- the README's clips: tapes, scenes, pins, the API mock (CONTRIBUTING.md)
tests/                     -- unit, integration and acceptance tests (map and rules: tests/AGENTS.md)
```

## Core contracts

The main interfaces have their rules in the nearest `AGENTS.md` and their shape in the annotations of the module it
names: the agent adapter (`lua/duet/agents/`), launch, agent status, session readiness and lifecycle and the broker
(`lua/duet/`), the MCP protocol, the bridge processes and the JSON duet writes (`bridge/`), and the review's source,
renderer, annotator, session, waiting review, annotation format and questions (`lua/duet/review/`). Change them only
deliberately, and update that `AGENTS.md` when you do.

## Conventions

- **Neovim >= 0.11**. Use `vim.system`, `vim.uv`, `jobstart({ term = true })`. No hard plugin dependencies. Optional
  integrations (snacks, telescope) are detected at runtime, with a fallback to `vim.ui.*`.
- **Clear over clever.** Small modules with one responsibility. Prefer pure functions (parsing, formatting, protocol,
  launch planning) and keep UI code thin around them.
- **Errors**: functions that can fail return `nil, err` (a string with context, e.g. `"source: invalid ref 'foo': …"`).
  Throw only on programmer errors. User-facing messages go through `duet.util.notify`, debug detail through `duet.log`
  (its rules: `lua/duet/AGENTS.md`). A caught error shown to the user or returned to the agent goes through
  `util.error_line(context, err)`. Never `print` in the bridge: **stdout belongs to the MCP protocol**.
- **Don't block the editor.** Run git and other subprocesses through `vim.system` with callbacks; schedule UI work
  with `vim.schedule`. Sync wrappers are for tests only. The exceptions, each bounded by a timeout: health checks
  (e.g. `claude --version`), the terminal's BufWinLeave waiting for a just-started agent to run exec
  (`terminal/exec.lua`), `launch.agent_version()` (once per command and root, at most 1 s; a later answer is
  cached from the background for the next session), and the git of `{diff}` (`context/providers/diff.lua`, 1 s).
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
  command, option or tool goes into `doc/duet.txt` in the same PR. The site is generated from it and `README.md` (the
  one source of the features, install and quick start); keep a code span on one line of the manual, and check with
  `mise run site` (`CONTRIBUTING.md`).
- **Demo clips**: a change that breaks a clip's replay (a new or renamed MCP tool changes the requests the mock
  matches) records its fixture again (`mise run demo:record <clip>`) in the same PR (`CONTRIBUTING.md`).
- **Config**: every new option gets an entry in `config.schema` (the source of truth for allowed keys), a default in
  `config.defaults` when it has one, and a vimdoc entry (the schema's fields: `duet.config.SchemaEntry`).
  Read options with `config.get()` at call time rather than caching them. An option read only when a session (or a
  terminal, an explanation) starts, which a later `setup()` does not reach, says so in the vimdoc. `tests/test_doc.lua`
  checks each key's help tag and the vimdoc's Defaults block.
- **Tooling**: [mise](https://mise.jdx.dev) (`mise.toml`) pins the tools and defines the tasks. Run `mise trust && mise
  install` once. How the tools work: `CONTRIBUTING.md`.
- **Workflows** (`.github/`, linted by `mise run lint`): pin an action by commit SHA with the version in a comment
  (`uses: actions/checkout@<sha> # v7.0.1`); a zizmor finding that stays gets an ignore with its reason
  (`# zizmor: ignore[<audit>] <why>`); each job of `release.yml` has its own permissions; no cache in a workflow that
  deploys.
- **Formatting and lint**: StyLua and selene. Run `mise run fmt`, then `mise run lint`, before committing. Test files
  `require("mini.test")` rather than use the `MiniTest` global. `nvim.yml` is generated: never edit it; a Neovim name
  selene misses goes in `vim.yml` with a comment. A test that stubs a `vim` function (`vim.system = …`) says
  `-- selene: allow(incorrect_standard_library_use)` on the line before.
- **Type check**: `mise run typecheck` (part of `lint`) runs lua-language-server over the whole repo and fails on any
  finding. A function with any `@param` or `@return` annotates them all (an unused parameter is `_`, left out); no
  unused locals; a function that yields (`review/source.lua`'s `await`), and each caller, is `---@async`. Fix a
  finding (the annotation, a `---@cast`, an `assert()` on a helper's result in a test) rather than suppress it; a
  genuine false positive is suppressed at the line only, with its reason: `---@diagnostic disable-next-line: <code> -- <reason>`. Never file-wide, never in `.luarc.json`.
- **Convention checks**: `tests/test_conventions.lua` (part of `mise run test`) scans `lua/`, `bridge/` and `plugin/`
  line by line and fails on each violation of its rules, listed in its header: `agent-name`, `bridge-stdout`,
  `terminal-plumbing`, `load-time` and `sync-wait`. A line that must break one ends with
  `-- convention-ok: <rule>: <why>`, naming that rule, with a reason (one per line). A new rule gets a name, its
  table-driven cases (a violation caught, a marked line accepted) and a line in that header.

## Testing

How to write tests is in `tests/AGENTS.md`. Tests use `mini.test` at two levels: unit and integration tests
(`tests/**/test_*.lua` outside `tests/e2e/`, `mise run test`) and acceptance tests (`tests/e2e/**/test_*.lua`,
`mise run test:e2e`).

- **The acceptance rule**: every acceptance criterion of an issue maps to a test (an acceptance test in `tests/e2e/`
  for a feature, through user entry points), or, for a criterion that needs the real agent CLI, a "Manual E2E" note
  in the PR. A bug fix adds a regression test at the lowest level that reproduces it.
- **Commands**: `mise run check` runs lint (with the type check and the workflow lint) and both suites. The tasks use
  `nvim` on `PATH`, or `$DUET_NVIM_BIN`; never `$NVIM`, which holds the parent socket inside a Neovim terminal.
- **Part of a suite**: `mise run test tests/test_send.lua …` (or `test:e2e`, or `sh tests/run.sh unit|e2e
  [<file>...]`) runs only those files. `DUET_TEST_TIMES=1` prints each file's time and case count (`tests/runner.lua`).
- **Coverage**: `mise run coverage` (`CONTRIBUTING.md`).

## Working on an issue

1. Read #1, this file, the nested `AGENTS.md` of what you change, and the issue. Check that the dependencies listed
   in the issue are merged.
2. Branch from `main`: `feat/<issue>-<slug>` (or `fix/…`, `docs/…`, `chore/…`).
3. Keep the PR to the issue's scope. If you find necessary work outside it, note it in the PR, or open a new issue
   instead of expanding the PR.
4. Facts about external tools (Claude Code CLI flags, hook schemas, MCP spec, other agents' CLIs) change often.
   **Verify them against current docs** rather than relying on memory, and link what you used in the PR:
   - Claude Code: https://docs.anthropic.com/en/docs/claude-code/cli-reference, `…/mcp`, `…/hooks`, `…/settings`
   - MCP: https://modelcontextprotocol.io/specification
5. Before opening the PR: `mise run fmt` then `mise run check` pass, docs are updated, and the acceptance criteria are
   checked off, each with its test.
6. Commits: imperative subject (`Add broker request lifecycle`), body explaining why. Reference the issue in the PR
   (`Closes #N`). No AI attribution trailers or "generated with" lines.

## Don'ts

- Don't write to any agent's global config, or the user's dotfiles.
- Don't block the main loop waiting for the user or a subprocess (the exceptions: Conventions).
- Don't print to stdout from `bridge/*`.
- Don't add hard dependencies on other plugins.
- Don't branch on agent name in core modules.
- Don't change the annotation format away from revdiff compatibility.
