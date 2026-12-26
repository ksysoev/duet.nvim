# lua/duet/AGENTS.md

The core: the editor side of duet. Read the root `AGENTS.md` first and, for the adapter contract,
`agents/AGENTS.md`; `agents/` and `review/` have their own `AGENTS.md`. This file holds the core's map and rules; a
module's header and LuaLS annotations hold its details: read them before you change it.

## Module map

Paths are relative to `lua/duet/`. `tests/test_doc.lua` checks them as it checks the root's map.

```
init.lua                   -- setup() and the public API; requires a feature module only when called
config.lua                 -- defaults, schema, merge and validation
commands.lua               -- the :Duet dispatcher and subcommand registry
health.lua                 -- :checkhealth duet, with a check registry
util.lua                   -- shared helpers: notify, paths, code windows, util.poll
log.lua                    -- file logger, shared with the bridges
fsread.lua                 -- read a regular file as text; a text as a buffer's lines
buf.lua                    -- duet's own buffers and their text; loading a file's buffer
utf8.lua                   -- UTF-8 for the JSON duet writes (pure; the bridge loads it too)
version.lua                -- duet's version, read from the install path (the bridge loads it too)
terminal.lua               -- agent sessions: spawn, show and hide, read the screen, write, stop, restart
terminal/screen.lua        -- a snapshot of the screen for the adapter's read_screen
terminal/exec.lua          -- whether a just-started job's process has run exec
terminal/exec_guard.lua    -- guards the agent's process until it has run exec
terminal/repaint.lua       -- make the agent redraw after a tab close took the tabline away
terminal/size.lua          -- split and float sizes, window configs (pure)
terminal/layout.lua        -- terminal windows: layout, recorded and hand sizes, re-layout on resize
terminal/lifecycle.lua     -- what open, toggle, ensure and send do in each session state (pure)
terminal/keys.lua          -- the terminal key actions: one table
terminal/exit.lua          -- the agent's exit: reason, message and hint (pure); close or keep the terminal
terminal/windows.lua       -- window and buffer plumbing: close windows, wipe a terminal buffer
terminal/passes.lua        -- throttled passes over a terminal buffer on output, scroll and show (the highlighters)
send.lua                   -- send text to the agent: bracketed paste, submit, a queue per session
send/box.lua               -- decisions on the input box: holds text, paste shown, Enter taken (pure)
send/delivery.lua          -- one send as named steps, each checking the session
context/init.lua           -- context providers and the {name} renderer
context/providers/*.lua    -- the built-in providers ({file}, {this}, {selection}, …)
context/prompts.lua        -- prompt templates and :Duet ask
context/typed.lua          -- placeholders typed in the agent's prompt: the hook prompt_context's handler
context/highlight.lua      -- placeholders typed in the agent's prompt: highlighted in its terminal
links.lua                  -- path:line links in terminal output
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
launch.lua                 -- launch planning: the spec, the plan's check, run dir and env
broker.lua                 -- tool, prompt and hook registries; requests by id
broker/builtin.lua         -- the built-in tool, prompt and hook specs
tools/common.lua           -- helpers of the tool handlers: arguments, the session, a review spec
tools/open_file.lua        -- MCP tool open_file
tools/get_context.lua      -- MCP tool get_context
tools/show.lua             -- MCP tool show
tools/request_review.lua   -- MCP tool request_review
tools/review_document.lua  -- MCP tool review_document
tools/explain.lua          -- MCP tool explain
tools/ask_user.lua         -- MCP tool ask_user
ask/init.lua               -- the agent's question that waits: one per session, the idle wait, the status, :Duet question
ask/model.lua              -- questions and answers: the tool's input, the result's text (pure)
ask/place.lua              -- where the question popup goes (pure)
ask/popup.lua              -- the question popup: its float, keys, input and key guard
ask/hook.lua               -- the hook ask_user's handler: the agent's own question tool, in the popup
show.lua                   -- documents shown to the user, and the recent ones
status.lua                 -- agent status for a statusline and notifications
diagrams.lua               -- Mermaid diagrams rendered as text by an external CLI
title.lua                  -- the terminal title from the most urgent session
plan.lua                   -- plan review: the hook plan_review's handler
history.lua                -- review history: saved reviews and notes, :Duet history
notes/init.lua             -- notes: a store per project root, :Duet note, the send and the clear
notes/draw.lua             -- notes drawn in the code windows: an annotator per root and buffer, following edits
notes/match.lua            -- where a note's saved lines are in its file now (pure)
notes/drift.lua            -- notes after their file changed on disk: moved by their text, or stale
```

## Rules

### Launch

- **No global side effects** (the root's rule): everything an agent gets, skills and env included, is made per session
  in its run dir and passed with CLI flags or env. Never write an agent's global config or the user's dotfiles.
- **Gated on capabilities.** `launch.spec()` keeps only what the adapter's `capabilities` allow (a hook without a gate
  in `HOOK_GATES` is left out) and spreads each hook over the adapter's `hook_events`, so agent event names stay in the
  adapter. The core never branches on the agent's name.
- **The adapter's `launch` is pure.** The CLI's version and what its `read_config` read from the user's files come in
  the spec (`spec.version`, `spec.config`); `duet.launch` checks the plan, writes it and adds the env, and the
  terminal only spawns the prepared plan. A feature adds its system prompt part or skill at the bottom of
  `launch.lua`, describing only tools that exist.

Details: `launch.lua` (header, `spec()`, `options()`, `prepare()`, `write()`), `terminal.lua` (header: the run dir).

### Agent status

- **The screen decides readiness**; the status only logs a disagreement (`check_ready`).
- **State lives in `duet.status`**, never on the session. The hook's handler always answers `{ exit_code = 0 }`.
- **The screen check only ends a status** (busy or needs you to idle, with no notification); its one exception turns
  the needs you of an answered dialog busy. Readers hear changes through `status.on()` or `User DuetStatus`.

Details: `status.lua` (header: reports out of order, the screen check; `get`, `report`, `sent`, `hook`),
`terminal.lua` (the first ready read).

### Session readiness

- **Read the screen at most once per event-loop turn**: `session:read_once()` reuses a read of this turn; send's
  ready step and the box come from the same read.
- **A wait for a condition polls with `util.poll`** (or `session:poll()`, `session:when_ready()`), not a timer of its
  own; the bridge processes are the exception.

Details: `terminal.lua` (`read`, `read_once`, `poll`, `when_ready`), `terminal/screen.lua`, `send/delivery.lua`.

### Session lifecycle

- **`session:state()` is the one reader** of the lifecycle fields; other code asks it or `session:is_running()`.
- **Write with `session:write()`**, never `nvim_chan_send` or `chansend` on `session.job` (`terminal-plumbing`).
- **A side session** (`terminal.start_side()`) belongs to the feature that holds it: a lookup of the project's session
  skips it and it is never restarted; what its agent may not use is off in the broker (`broker.restrict()`).
- **A restart releases the old session in the step that registers the new one** (`SessionOpts.replaces`), so a
  lookup never finds both.
- **A wipe settles the pty's writes first** (`terminal/windows.lua`): a wipe with a write pending can hang Neovim.
- **Only `duet.terminal` sets a terminal window's config or layout**; what the others may do is in its header.

Details: `terminal.lua` (header, `duet.Session`, `restart`), `terminal/lifecycle.lua`, `terminal/exec_guard.lua`.

### Broker

- **Handlers never wait synchronously for the user.** A handler runs on the main loop and settles its request now or
  later.
- **A request settles once**: resolve, reject or cancel; `Request`'s methods say what a second or a wrong result does.
- **Tools and hooks share one lifecycle**; a hook lives in its own namespace (`hook:<name>`).
- **A bridge always passes `chan`** to `submit`: the broker cancels a closed channel's requests.
- **Built-in specs** live in `broker/builtin.lua`; a user's registration of the same name replaces them.

Details: `broker.lua` (header, `submit`, `Request`), `broker/builtin.lua`, `bridge/AGENTS.md` (the caller).

### Buffers and windows

Ask one function per question, and build on it rather than copy its checks: `terminal.session_of(buf)` (a duet
terminal; only `duet.terminal` reads `b:duet_session`), `terminal.layout_of(win)` (only `terminal/layout.lua` reads
`w:duet_*` and `b:duet_hand`), `util.is_float(win)`, `util.is_code_window(win)`, `util.file_path(buf)` and
`util.path_of_name(name)` (the URI-scheme rule), `util.hidden_code()` (the file a document that took the tab's code
window hides, when `util.code_window()` finds none) and `review.ui.is_review_window(win)`.

### Registries and lazy loading

Built-ins go in the registry's built-in section (the root's Conventions), each a closure that `require`s its module
when it runs: subcommands, health checks, system prompt parts and skills at the bottom of `commands.lua`,
`health.lua` and `launch.lua`; tool, prompt and hook specs in `broker/builtin.lua`. `register()` stays public for
runtime and third-party use.

### Subcommands

`impl(args, opts)`: the words after the subcommand and the options (`duet.Subcommand`, `duet.CommandOpts` in
`commands.lua`); `opts.rest` is the raw text, for free text such as `:Duet send`. Return `nil, err` to show an error.

### Logging

`log.lua` is shared with the bridge processes: its header says what it may load, and it never writes to stdout.

The text checks of `tests/test_conventions.lua` are in the root's "Convention checks".

## Testing

- The tests are by area, mostly `tests/test_<module>*.lua` (e.g. `test_terminal_session.lua`, `test_broker.lua`,
  `test_status.lua`); a terminal case uses `tests/terminal_helpers.lua`, a links case `tests/links_helpers.lua`.
- A change to the screen reading, the send's waits or the terminal's sizing needs an acceptance case against the
  Claude-like fake (`tests/e2e/`); see the root's Testing.
