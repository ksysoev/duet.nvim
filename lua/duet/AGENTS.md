# lua/duet/AGENTS.md

The core: the editor side of duet. It starts agent sessions in terminals, sends them text, reads their status, offers
them tools and hooks through the broker, and opens what they ask for. Read the root `AGENTS.md` first (architecture,
conventions) and, for the adapter contract, `agents/AGENTS.md`; this file holds the map and the rules of the core. The
details are in each module's header and LuaLS annotations: read them before you change one. `agents/` and `review/`
have their own `AGENTS.md`.

## Module map

Paths are relative to `lua/duet/`. `tests/test_doc.lua` checks them as it checks the root's map.

```
init.lua                   -- setup() and the public API; requires a feature module only when called
config.lua                 -- defaults, schema, merge and validation; the explanation's keys with the leaders of now
commands.lua               -- the :Duet dispatcher and subcommand registry
health.lua                 -- :checkhealth duet, with a check registry
util.lua                   -- notify, error lines, paths, git root, code windows, focus, util.poll
log.lua                    -- file logger, shared with the bridges
fsread.lua                 -- read a regular file as text without blocking; a text as a buffer's lines
buf.lua                    -- duet's own buffers: unique names, scratch buffers, word wrap, loading a file's buffer
utf8.lua                   -- UTF-8 for the JSON duet writes (pure; the bridge loads it too)
version.lua                -- duet's version, read from the install path (the bridge loads it too)
terminal.lua               -- agent sessions: spawn, show and hide, read the screen, write, stop, restart
terminal/screen.lua        -- a snapshot of the screen for the adapter's read_screen
terminal/exec.lua          -- whether a just-started job's process has run exec
terminal/exec_guard.lua    -- the guard of the agent's process until it has run exec
terminal/repaint.lua       -- make the agent redraw after a tab close took the tabline away
terminal/size.lua          -- split and float sizes, window configs (pure)
terminal/layout.lua        -- terminal windows: layout, recorded and hand sizes, re-layout on resize
terminal/lifecycle.lua     -- what open, toggle, ensure and send do in each session state (pure)
terminal/keys.lua          -- the terminal key actions: one table
terminal/exit.lua          -- the agent's exit: reason, message and hint (pure); close or keep the terminal
terminal/windows.lua       -- window and buffer plumbing: close windows, wipe a terminal buffer
send.lua                   -- send text to the agent: bracketed paste, submit, a queue per session
send/box.lua               -- decisions on the input box: holds text, paste shown, Enter taken (pure)
send/delivery.lua          -- one send as named steps, each checking the session
context/init.lua           -- context providers and the {name} renderer
context/providers/*.lua    -- the built-in providers ({file}, {this}, {selection}, …)
context/prompts.lua        -- prompt templates and :Duet ask
links.lua                  -- path:line links in terminal output: look up, open, follow, jump, highlight
links/parse.lua            -- references in text (pure)
links/resolve.lua          -- a link's path against the root, then the git root
links/find.lua             -- references in terminal rows, with the wrap rules (pure given a resolver)
links/osc8.lua             -- OSC 8 hyperlinks the agent prints
links/mouse.lua            -- open links with a mouse click; its health report
open.lua                   -- open a location in the best code window
open/plan.lua              -- the window choice over a snapshot of the tab (pure)
open/facts.lua             -- that snapshot, read from the editor
open/txn.lua               -- the tab's state, put back after a failed attempt
open/edit.lua              -- `:edit` in a window, and its outcome
watch.lua                  -- reload buffers the agent changed on disk
launch.lua                 -- what a session offers, the launch spec, the plan's check, run dir and env
broker.lua                 -- tool, prompt and hook registries; requests by id
broker/builtin.lua         -- the built-in tool, prompt and hook specs
tools/common.lua           -- helpers of the tool handlers: arguments, the session, a review spec
tools/open_file.lua        -- MCP tool open_file
tools/get_context.lua      -- MCP tool get_context
tools/show.lua             -- MCP tool show
tools/request_review.lua   -- MCP tool request_review
tools/review_document.lua  -- MCP tool review_document
tools/explain.lua          -- MCP tool explain: the tour checked against the diff
show.lua                   -- documents shown to the user, and the recent ones
status.lua                 -- agent status for a statusline and notifications
diagrams.lua               -- Mermaid diagrams rendered as text by an external CLI
title.lua                  -- the terminal title from the most urgent session
plan.lua                   -- plan review: the hook plan_review's handler
history.lua                -- review history: saved reviews, :Duet history
```

## Rules

### Launch

- **No global side effects.** Everything an agent gets (MCP config, hook settings, system prompt, skills) is made per
  session in its run dir, `stdpath("run")/duet/<session-id>/` (mode 0700, files 0600), and passed with CLI flags or
  env. Never write an agent's global config or the user's dotfiles.
- **Gated on capabilities.** `launch.options()` says what a session offers; `launch.spec()` keeps only what the
  adapter's `capabilities` allow (hooks through `HOOK_GATES`; a hook without a gate is left out) and spreads each hook
  over the adapter's `hook_events`, so agent event names stay in the adapter. The core never branches on the agent's
  name.
- **The adapter's `launch` is pure.** What it needs from the CLI comes in the spec (`spec.version`), and from the
  user's files through the adapter's `read_config` (`spec.config`; its warnings notified). `duet.launch`
  checks the plan, writes its files (and empty `dirs`), then its mirrors' links (never a file through a link), and
  adds `$NVIM`, `$DUET_SESSION`, `$DUET_LUA_DIR` and `$DUET_LOG_LEVEL`; the terminal only spawns the prepared plan.
  A feature adds its system prompt part or skill with `register_system_prompt()` or `register_skill()` at the bottom
  of `launch.lua`, describing only tools that exist.

Details: `launch.lua`.

### Agent status

- **The screen decides readiness**; the status only logs a disagreement (`check_ready`). The status is the agent's
  last report, else the lifecycle, and `exited` once the session no longer runs.
- **State lives in `duet.status`**, never on the session. Reports may arrive out of order: one older than the last
  applied is dropped. The hook's handler always answers `{ exit_code = 0 }`.
- **The screen check only ends a status**: busy or needs you to idle, with no notification, and reads the screen only
  while the status is busy or needs you. The one exception: a needs you whose dialog a read has seen turns busy once
  the screen shows the agent working (the user answered the dialog). Readers hear changes through `status.on()` or
  `User DuetStatus`.

Details: `status.lua` (header and `report`, `sent`, `hook`), `terminal.lua` (the first ready read).

### Session readiness

- **Read the screen at most once per event-loop turn**: `session:read_once()` reuses a read of this turn. One read is
  one snapshot and one adapter call; send's ready step and the box come from the same read.
- **A wait for a condition polls with `util.poll`** (or `session:poll()`, `session:when_ready()`), not a timer of its
  own; the bridge processes are the exception. Releasing a session ends its pending polls.

Details: `terminal.lua` (`read`, `read_once`, `poll`, `when_ready`), `terminal/screen.lua`, `send/delivery.lua`.

### Session lifecycle

- **`session:state()` is the one reader** of the lifecycle fields; other code asks it or `session:is_running()`.
- **Write with `session:write()`**, never `nvim_chan_send` or `chansend` on `session.job` (`terminal-plumbing`).
- **A side session** (`terminal.start_side()`, `session.side`) belongs to the feature that holds it: a lookup of
  the project's session skips it (`terminal.list({ side = false })`), it floats whatever the layout, and it is never
  restarted. What its agent may not use is off in the broker (`broker.restrict()`); it can be a read-only fork of a
  session, by the adapter's capabilities (`forked_from`).
- **A restart releases the old session in the step that registers the new one**, so a lookup never finds both. The new
  one resumes the old one's conversation by id (`spec.resume`).
- **A wipe settles the pty's writes first** (`terminal/windows.lua`): a wipe with a write pending can hang Neovim.
- **Only `duet.terminal` sets a terminal window's config or layout**; others use `session:hide_restorable()`, may
  read `terminal/layout.lua`'s sizes, and `open/txn.lua`'s rollback puts a terminal split's size back.
  The process before exec is the exec guard's, not lifecycle state.

Details: `terminal.lua`, `terminal/lifecycle.lua`, `terminal/exec_guard.lua`, `terminal/windows.lua`.

### Broker

- **Handlers never wait synchronously for the user.** A handler runs on the main loop, on the turn after `submit`,
  and settles its request now or later; `on_cancel` runs on a later turn, never inside the cancel.
- **A request settles once**: resolve, reject or cancel; a second is ignored and logged. A result of the wrong kind
  (a tool's is a string, a hook's a `HookResult`) fails the request.
- **Tools and hooks share one lifecycle**; a hook lives in its own namespace (`hook:<name>`).
- **A bridge always passes `chan`** to `submit`: the broker cancels a closed channel's requests.
- **Built-in specs** live in `broker/builtin.lua` and are registered on the registry's first use; a user's
  registration of the same name replaces them.

Details: `broker.lua` (the spec classes and `Request`), `broker/builtin.lua`, `bridge/AGENTS.md` (the caller).

### Buffers and windows

Ask one function per question, and build on it rather than copy its checks: `terminal.session_of(buf)` (a duet
terminal; only `duet.terminal` reads `b:duet_session`), `terminal.layout_of(win)` (only `terminal/layout.lua` reads
`w:duet_*` and `b:duet_hand`), `util.is_float(win)`, `util.is_code_window(win)`, `util.file_path(buf)` and
`util.path_of_name(name)` (the URI-scheme rule), and `review.ui.is_review_window(win)` (a code window that
`duet.open` never opens a file in: the `review` fact of `open/facts.lua`).

### Registries and lazy loading

Nothing under `duet.*` loads at startup, so no module may rely on registering itself when it loads. Built-in
subcommands go at the bottom of `commands.lua`, health checks at the bottom of `health.lua`, system prompt parts and
skills at the bottom of `launch.lua`, and tool, prompt and hook specs in `broker/builtin.lua`; each with a closure
that `require`s its module when it runs. `register()` stays public for runtime and third-party use.

### Subcommands

`impl(args, opts)` gets the words after the subcommand and the user-command options; `opts.rest` is the raw text
after the subcommand name, for free text such as `:Duet send`. Return `nil, err` (or `false, err`) to show an error.
Details: `commands.lua`.

### Logging

`log.lua` is shared with the bridge processes: it depends on no UI code or other duet module at load time (it
requires `duet.util` only to create a missing log directory) and never writes to stdout. `$DUET_LOG_LEVEL` overrides
`log_level`. Details: `log.lua`.

The text checks of `tests/test_conventions.lua` (`terminal-plumbing`, `load-time`, `sync-wait`, `agent-name`) are
listed in the root's "Convention checks".

## Testing

- The tests are by area, mostly `tests/test_<module>*.lua` (e.g. `test_terminal_session.lua`, `test_broker.lua`,
  `test_status.lua`); a terminal case uses `tests/terminal_helpers.lua`, a links case `tests/links_helpers.lua`.
- A change to the screen reading, the send's waits or the terminal's sizing needs an acceptance case against the
  Claude-like fake (`tests/e2e/`); see the root's Testing.
