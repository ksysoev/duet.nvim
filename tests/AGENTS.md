# tests/AGENTS.md

How to write duet's tests and where their tools are. Read the root `AGENTS.md` first. It has the commands (`mise run
test`, `test:e2e`, `check`, running part of a suite) and the conventions the tests follow too. This file has the rules
the tests' code cannot state. For the API of a helper, read its header and annotations, which this file does not repeat.

## Module map

Paths are relative to `tests/`. `tests/test_doc.lua` checks them as it checks the root's map.

```
run.sh                     -- runs a suite or some of its files (tests/runner.lua: files, times); isolates the run
runner.lua                 -- the runner's logic (tested by test_runner.lua)
minimal_init.lua           -- the init of the runner and of every child Neovim: mini.test, the rtp
helpers.lua                -- shared helpers of the runner and the children (`h`): child Neovims, waits, fake
                           --   adapters, terminal text, git fixtures
terminal_helpers.lua       -- child set-up of the terminal tests
links_helpers.lua          -- child set-up of the links tests
review_ui_helpers.lua      -- child set-up of the review view tests (`_G.open_view`)
linecov.lua                -- line coverage with DUET_COVERAGE=1: stats per process, the merge, the report
coverage.sh                -- both suites with coverage, then the report (`mise run coverage`)
captures/                  -- agent screens, one per file
  load.lua                 -- the loader; its header is the capture format
  capture.lua              -- writes a capture from a live session (manual E2E)
e2e/                       -- acceptance tests
  helpers.lua              -- the e2e helpers (`e`), on top of helpers.lua
  coverage.lua             -- the coverage map: each user-facing name and its case
  test_coverage.lua        -- checks the coverage map
  test_journeys.lua        -- cross-feature journeys, one case each
  fixtures/fake_agent.lua  -- the fake agent TUI: generic, Claude-like, Codex-like, opencode-like,
                           --   Copilot-like, Kiro-like and pi-like; its header lists its knobs
  fixtures/claude_screen.lua -- the Claude-like fake's rows, taken from captures
test_conventions.lua       -- the convention checks over lua/, bridge/ and plugin/ (rules: its header)
test_waits.lua             -- fails on a fixed sleep or an unscaled timeout in tests/
test_doc.lua               -- the manual's tags and defaults, every AGENTS.md map and size budget
```

## Two levels

- **Unit and integration tests**, `tests/**/test_*.lua` outside `tests/e2e/` (`mise run test`): modules and their
  seams, in process or in a child Neovim.
- **Acceptance tests**, `tests/e2e/**/test_*.lua` (`mise run test:e2e`): a feature walked the way a user does it, from
  `:Duet` through the agent's terminal and back.

Both use `mini.test`, bootstrapped by `minimal_init.lua`.

## Writing tests

- **Helpers**: use `tests/helpers.lua` (`local h = dofile("tests/helpers.lua")`) rather than helpers of your own; the
  child set-up several files of one area share goes into that area's `*_helpers.lua`. Only `test_agents.lua`, whose
  subject is the registry, registers adapters itself; the others use `h.fake_agent`.
- **Isolation**: make every child Neovim with `h.new_child()`: its HOME and XDG dirs are its own, so tests never touch
  the real stdpaths. Other subprocesses get `h.isolated_env()`. `tests/run.sh` drops the variables duet gives an agent,
  so a test that needs one sets it.
- **Never touch the developer's real repo**: git tests make temporary repositories with `h.git_repo` (e2e:
  `{ root = child.project }`), `h.write_file`, `h.git` and `h.commit`.
- **Public state only**: read a module's state through its public queries, not `_`-prefixed test hooks; a value a test
  must control is an option.
- **Table-driven** tests for pure logic (parsers, formatters, protocol, launch plans), each case named.
- **No real agent, no network**: agents are fakes (`h.fake_agent`, the fake agent TUI), and the bridge is the real one
  with a headless parent.
- **File size**: keep a test file under about 1500 lines. Split a larger one by the source module its sets test (e.g.
  `test_terminal_session.lua`, `test_terminal_session_layout.lua`), set and case names unchanged.

## Flakes

No fixed sleeps. Every wait polls a condition (`h.wait`, or `vim.wait(h.timeout(ms), fn)`) with a timeout scaled by
`$DUET_TEST_TIMEOUT_SCALE` (CI sets 3). A check that nothing happens lets time pass with `h.settle(ms)`, after a wait
for what shows the trigger was handled where there is one, and never stands in for a wait. `tests/test_waits.lua`
enforces it; a line that must keep a plain sleep ends with `-- wait-ok: <why>`. `n_retry` may be set on e2e sets only.

## Acceptance tests

- **When one is required**: every acceptance criterion of a feature issue maps to an acceptance test in `tests/e2e/`,
  written through user entry points; a feature PR without them is not mergeable. A bug fix adds a regression test at
  the lowest level that reproduces the bug. A criterion that needs the real agent CLI goes under "Manual E2E" in the
  PR (below).
- **Entry points only**: a case drives duet through what a user has: `:Duet …`, mapped keys, mouse clicks, `setup()`
  and the documented API. Reading state for assertions through the API is fine. Assert on terminal text, buffers,
  window layout and notifications; no reference screenshots (they drift across Neovim versions).
- **The coverage map**, `e2e/coverage.lua`, gives each user-facing name (subcommand, option, default key,
  placeholder, prompt template, health section, `<Plug>` mapping) its case or a `reason`. Update it in the PR that
  adds, renames or removes one; `e2e/test_coverage.lua` fails until it is. A case outside `tests/e2e/` needs
  `note = "lower level because …"`.
- **Journeys**, `e2e/test_journeys.lua`: a few paths through several features, one case each. A change that breaks a
  path a user takes through several features should fail one of them; add one for a new such path.
- **The fakes**: `e2e/fixtures/fake_agent.lua` is the agent of every e2e case, scripted with `FAKE_AGENT_*`
  (its header). With `e.new_set({ claude = true })` it draws Claude Code's screens and the real Claude adapter reads
  them; with `{ codex = true }`, Codex's screens and the Codex adapter; with `{ opencode = true }`, opencode's;
  `FAKE_AGENT_MODE=copilot` draws Copilot CLI's (`e2e/test_copilot.lua`), `FAKE_AGENT_MODE=kiro` Kiro CLI's
  (`e2e/test_kiro.lua`), `FAKE_AGENT_MODE=pi` pi's (`e2e/test_pi.lua`). A change to an adapter's `read_screen`, to
  the waits in `send.lua` or to the terminal's sizing needs an acceptance case against the Claude-like fake. When
  Claude Code, opencode, Copilot CLI, Kiro CLI or pi draws a screen differently, capture it from the real CLI and
  change the fake (`claude_screen.lua`, or the mode of `fake_agent.lua`) in the same PR. The fake's slow knobs (its
  header) stand for a late agent and are off by default. The fakes do not replace the manual run against the real CLI.
- **Helpers**: `tests/e2e/helpers.lua` (`local e = dofile("tests/e2e/helpers.lua")`); `e.new_set(opts?)` gives a set
  and a child that starts fresh before each case.
- **Failure artifacts**: a failed case leaves its screen, terminal, log, notes, messages, the agent's bytes and its
  state in `$DUET_E2E_ARTIFACTS/<case>/` (default `.tests/e2e-artifacts/`; the list: `e.artifacts_dir` and the dump in
  `tests/e2e/helpers.lua`). CI uploads them as `e2e-artifacts-<os>-<nvim>`.

## Capture files

`captures/<agent>/<slug>.screen`: a screen of an agent CLI and what its adapter must read from it, run through the
adapter by its tests. The format is the header of `captures/load.lua`. Prefer a capture of the real CLI (`source:
capture`) to a hand-built `variant`. Add one from a manual run with `captures/capture.lua` (its header): check what it
wrote by eye (it is the adapter's current reading, and it becomes the expectation), and replace personal paths with a
neutral one of the same length before committing.

## Manual E2E with tmux

The suites use fake agents. For a change to the terminal, sending, links, mouse clicks or an adapter's screen
reading, also run duet against the **real agent CLI** in tmux, where the real TUI draws the screen: field runs have
found bugs that tests and reviews missed.

- **Setup**: a scratch git repo outside this one, and an init file that loads this checkout:

  ```lua
  vim.opt.rtp:prepend("/path/to/duet.nvim")
  vim.env.DUET_LOG_LEVEL = "debug"
  require("duet").setup({})
  ```

- **Start**: `tmux new-session -d -s duet-e2e -x 200 -y 50 -c <repo> "nvim -n -u <init> --listen <sock>"`. Use `-n`
  and no file argument: a swap file's ATTENTION prompt blocks remote calls. Inside a Claude Code session there is
  nothing to unset (the adapter drops the outer session's variables, its `SESSION_ENV`); if the inner input box's top
  rule shows the outer session's name, add the variable that leaked to `SESSION_ENV`. For mouse tests, `tmux set -t duet-e2e mouse on`
  (never `-g`). Open the agent with `nvim --server <sock> --remote-send ':Duet<CR>'`.
- **Drive it over `--listen`**: put Lua in script files and run them with `nvim --server <sock> --remote-expr
  "luaeval('dofile(\"<file>\")(_A)', '<arg>')"` (inline Lua breaks the shell quoting; the argument is `_A`). Write to
  the agent with `vim.fn.chansend(session.job, …)`. A remote call that hangs usually means a hit-enter prompt: look
  with `tmux capture-pane -p`, then `tmux send-keys Enter`.
- **Read the terminal buffer**, not the pane (`nvim_buf_get_lines(session.buf, …)`): tmux shows Claude Code's NBSP
  (U+00A0, after `❯` or `⎿`) as a space. Match the text around it with separate `find`s.
- **Claude Code**: a new repo shows the folder-trust dialog: accept with `\27[B` then `\r`. Print a file reference
  without a model call in bash mode: `!`, `echo a.lua:2`, `\r`. `\27[Z` (shift+tab) cycles the permission modes.
- **Keys and the mouse**: `tmux send-keys -t duet-e2e g f`. A click is raw SGR bytes with `tmux send-keys -H <hex>`:
  `\e[<0;<col>;<row>M` presses the left button, `…m` releases it, add 16 for CTRL; the position from
  `vim.fn.screenpos()` (1-based). Not `send-keys -l` nor `paste-buffer` (it turns ESC into `^[`). To see what Neovim
  read, record `vim.fn.keytrans(typed)` in a `vim.on_key()` callback.
- **Compare with `main`** in the same session: load the old module with `package.loaded["duet.links"] =
  dofile(<copy of git show main:…>)`, or delete the mapping the change adds. A facade such as `duet.links` copies its
  sub-modules' functions when it loads: set the old sub-module, then clear `package.loaded["duet.links"]`.
- **Logs**: grep `stdpath("log")/duet.log` for timeouts and errors; messages shown with `notify` are in
  `--remote-expr 'execute("messages")'`.
- **Capture** a screen you want the tests to read (above). **Clean up** with `tmux kill-session -t duet-e2e`.
- **In the PR**, under "Manual E2E": the agent CLI version, the steps, what you saw, and what `main` did with the same
  steps.
