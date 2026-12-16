# lua/duet/agents/AGENTS.md

The agent adapters: how duet launches an agent CLI, what the agent supports, and how duet reads its screen and its hook
payloads. Read the root `AGENTS.md` (architecture, conventions) and `lua/duet/AGENTS.md` (launch, status, broker)
first. The contract itself is the LuaLS annotations at the top of `init.lua` (`duet.Agent`, `duet.Capabilities`,
`duet.LaunchSpec`, `duet.LaunchPlan`, `duet.HookEvent`, `duet.HookSpec`, `duet.HookPlan`, `duet.ScreenState`, …): read
them before you change an adapter, and change the contract there. Each adapter's header comment says what it verified
against its CLI (versions, flags, file formats, docs). The user's side, built-in adapters and the recipe for a new one,
is the manual's `*duet-agents*` (`doc/duet.txt`): point to it rather than restate it.

## Module map

Paths are relative to `lua/duet/agents/`, checked by `tests/test_doc.lua` as the root's map is.

```
init.lua                   -- the adapter contract (annotations), registry, user overrides (get), the wrappers the
                           --   core calls (read_screen, read_plan, plan_decision, read_status, hook_off, …);
                           --   mcp_json, skill_md, skill_file (pure: files several adapters write)
claude.lua                 -- Claude Code: MCP config, hooks and skills as files in the run dir; plan hook; status
                           --   hooks gated on spec.version; health (sign-in, plugin dir, other plan hooks)
claude/screen.lua          -- Claude Code's screen: line kinds, the input box, busy (pure)
codex.lua                  -- Codex CLI: every setting as a `-c` TOML override, no files; status through `notify`
                           --   and Codex hooks (`-c hooks.<Event>`, gated on spec.version, run once trusted);
                           --   health (sign-in, hooks)
codex/screen.lua           -- Codex's screen: the composer, its input rows, dialogs, busy (pure)
copilot.lua                -- GitHub Copilot CLI: MCP config, skills, hooks (the plugin's hooks.json) and
                           --   system prompt as files in the run dir; plan hook; status and plan hooks gated
                           --   on spec.version; health (version, other plan hooks)
copilot/screen.lua         -- Copilot CLI's screen: the input box, its input rows, dialogs, busy (pure)
opencode.lua               -- opencode: MCP server, system prompt file and skills dir in
                           --   `OPENCODE_CONFIG_CONTENT`, `skills` shaped by spec.version (v1 or v2); status
                           --   through a plugin in the run dir that runs the status hook (v1:
                           --   `plugin/duet-nvim-status.js`, v2: `plugins/duet-nvim-status/`); v2 run
                           --   `--standalone`; health (product, version, the user's config files and value)
opencode/screen.lua        -- opencode's screen: the input box, its input rows, dialogs, busy (pure)
opencode/jsonc.lua         -- JSONC (pure)
kiro.lua                   -- Kiro CLI: duet's agent file (MCP server, prompt, skills, status hooks), based
                           --   on the user's agent (`read_config`), in a session `KIRO_HOME` that mirrors the
                           --   user's Kiro home (`mirrors`); PermissionRequest gated on spec.version;
                           --   health (version, sign-in, agent)
kiro/screen.lua            -- Kiro CLI's screen: the input box, its input rows, dialogs, pickers, busy (pure)
kiro/agent.lua             -- Kiro: the user's agent, from the Kiro home only: which one, its file
kiro/front_matter.lua      -- Kiro: a Markdown agent's YAML front matter, a strict subset (pure)
pi.lua                     -- pi: system prompt, skills and an extension that registers the MCP server
                           --   (`pi.registerMcpServer`) and runs the status hooks (spawned on pi's events,
                           --   gated on spec.version) as files in the run dir; health (version,
                           --   MCP from 0.99, status from 0.84.4)
pi/screen.lua              -- pi's screen: the input box between its rules, dialogs, busy (pure)
```

## Rules

### Agent-agnostic core

- **The core branches on `capabilities`, never on the agent's name.** A comparison with a built-in agent's name, or
  `agent.name ==`/`~=`, belongs only in that agent's adapter modules (`tests/test_conventions.lua`'s `agent-name`).
  A feature that only some agents support gets a capability (or an optional adapter function) and the core asks it.
- **The core calls adapters through `init.lua`'s wrappers** where one exists: `agents.read_screen`,
  `agents.submit_text`, `agents.read_plan`, `agents.plan_decision`, `agents.read_status`, `agents.reports`,
  `agents.reads_busy`, `agents.hook_off`, `agents.read_conversation`, `agents.read_turn`. Any other call of an adapter function
  (`launch` and `read_config` in `duet.launch`, `format_ref` in the context, `health` in `agents.health()`) is under pcall. The wrappers guard the call,
  check the result and give the core a value it can trust: an adapter that throws or returns nonsense is logged and fails open (no
  decision, the text as it was, nil and why), never an error in the editor or a hung agent.
- **Agent formats stay in the adapter.** Hook payloads and answers, event names, file formats and screen layouts are
  the adapter's; the core (`plan.lua`, `status.lua`, `send.lua`) sees only duet's types (`duet.HookPlan`,
  `duet.StatusEvent`, `duet.ScreenState`, `duet.broker.HookResult`).

### Registration

- `register(adapter)` throws on a malformed adapter (a programmer error): see its comment in `init.lua` for the list
  (`is_ready`/`read_input` instead of `read_screen`, `capabilities.plan_hook` without `read_plan`, `plan_decision`
  and `hook_events.plan_review`, `capabilities.status` without `read_status` and `hook_events.status`,
  `capabilities.screen_busy` without `read_screen`, …). A new required pairing gets a check there and a case in
  `tests/test_agents.lua`.
- Built-in adapters load lazily (the `builtin` table); a user's `register()` of the same name replaces one.
- `agents.get(name)` gives a fresh instance with the user's `agents.<name>` overrides (`cmd`, `args`, `env`) applied:
  an adapter reads `self.cmd`, `self.args` and `self.env`, never its defaults.

### Launch

- **`launch(spec)` is pure**: no I/O (no files read or written, no processes run). What it needs from the CLI comes
  in the spec: `spec.version` is what `cmd` plus the adapter's `version_args` printed (run by
  `duet.launch.agent_version()`), so a flag or event that depends on the CLI's version is gated on it (Claude's
  StopFailure and PostToolUseFailure events: `has_stop_failure`, `has_post_tool_use_failure`). What it needs from
  the user's own files comes from the optional `read_config(cwd)` (files only, quick; warnings one line each,
  never a throw for the user's content) as `spec.config` (Kiro's: the user's agent).
- **Per-session files only.** Every file of the plan (`files`) lives in `spec.run_dir`; `duet.launch` writes them
  (0600, run dir 0700) and the adapter passes them with CLI flags or environment variables. Never write to, or ask
  the user to change, an agent's global config (`~/.claude.json`, `~/.claude/settings.json`, `~/.codex/config.toml`,
  `~/.copilot/`, `~/.config/opencode/`, `~/.pi/agent/`, `~/.kiro/`) or a project's. A plan's `mirrors`
  (`duet.LaunchMirror`) are the one way to reach outside the run dir: a directory of links to another directory's
  entries, made after the files, so the agent finds the user's own config next to duet's files (Kiro's `KIRO_HOME`);
  a plan's `dirs` are empty directories a mirror does not link over (Kiro's `session-relationships/`).
  Where duet's value replaces the user's own (Codex's `developer_instructions`) or the user's own flag displaces
  duet's (Claude's `--settings`), the header comment, the adapter's health and the manual say so.
- **The spec has only what the agent can take.** `duet.launch` fills `mcp`, `hooks`, `system_prompt`, `skills` and
  `tool_timeout_ms` only when `capabilities` allow them, so an adapter handles a missing field, not a capability check.
  An adapter that gives the agent none of `spec.skills` (its version takes none) says why in the plan's `skills_off`
  rather than logging it: `duet.launch` logs it and the session records no skills, so their MCP prompts stay listed.
- **`env`**: `vim.NIL` unsets a variable the agent would inherit. Adapters unset what would mislead the inner agent:
  an outer session of the same CLI (`SESSION_ENV`: Claude's `CLAUDECODE`, …) and tmux's variables where the CLI would
  wrap its escapes for tmux inside Neovim's terminal (`TERMINAL_ENV`); a variable the user sets in `agents.<name>.env`
  wins.
- An adapter that writes the MCP server as the common `mcpServers` JSON uses `agents.mcp_json(spec)`, and skills as
  `SKILL.md` files `agents.skill_file(adapter, dir, skill)`, so the formats stay in one place.

### Hooks and status

- **Hooks reach an adapter as data.** The session offers duet hooks (`duet.HookOffer`: `plan_review`, `status`); the
  agent gets one when it has the hook's capability (`HOOK_GATES` in `launch.lua`) and its `hook_events[name]` lists
  the events that run it. The spec has one `duet.HookSpec` per offered hook and event, its `command` the hook bridge
  (`launch.hook_command(name)`): the adapter writes them in the agent's format, so agent event names never leave it.
- **`hook_off(name)`** says why this instance (the user's `cmd`, `args`, `env`) cannot run a duet hook, e.g. the user
  passes their own `--settings` (Claude), or `-c notify` with duet's hooks turned off (Codex); `launch.spec()` then
  leaves the hook out, and the adapter's health says so.
- **Plan review**: `read_plan(payload)` finds the plan (`{ text }` or `{ path }`) and `plan_decision(decision?,
  reason?, payload?)` answers in the agent's format (allow, deny with the reason, or nil: no decision). Both pure:
  no I/O (reading the editor's environment, as Copilot's `COPILOT_HOME`, is fine).
- **Status**: `capabilities.status` lists the `duet.StatusEvent`s the agent reports through the hook `status`;
  `read_status(payload)` maps a payload to one, `read_conversation(payload)` gives its conversation id and
  `read_turn(payload)` its turn (one done per turn for an agent that reports a turn's end twice). An agent whose
  busy needs the user's trust (`capabilities.status_trust`: Codex's hooks) is busy from a send until one comes. An event the
  hook cannot see (an interrupt runs no hook) comes from the screen: with `capabilities.screen_busy`, `read_screen`
  gives `busy`, and `duet.status` turns a busy or needs-you status the screen no longer shows idle.

### Screen

- **`read_screen(lines)` is pure and fast**: one call per read, on the rows of the screen only. It gives `ready` (the
  TUI's prompt, not a dialog), `input` (the typed text, "" when empty or a placeholder: a submit waits for "";
  nil if unread) and `reason` when not ready;
  `busy` only with `capabilities.screen_busy` (nil: cannot tell, never a guess). An adapter without it is ready
  once its start-up output has gone quiet (`Session:read()` in `terminal.lua`), then whenever it runs.
- **Screen parsing lives in `<agent>/screen.lua`**, with no I/O and no other duet modules, so the adapter tests
  can load it on its own.
- **Tested against captures.** `tests/captures/<agent>/*.screen` hold real screens (and hand-built variants) with
  what the adapter must read; `tests/test_agents_<agent>.lua` (Claude, Codex, opencode, Copilot, Kiro, pi) runs every
  one of its agent. A change to how the CLI draws a screen comes with a capture of it (`tests/AGENTS.md`, "Capture
  files"), and a change to the Claude, opencode, Copilot, Kiro or pi reading with the fake's mode updated to match
  (Claude-like: `tests/e2e/fixtures/claude_screen.lua`; the others: their modes in
  `tests/e2e/fixtures/fake_agent.lua`).

### External facts

- CLI flags, hook schemas and config formats change often. Verify them against the CLI's current docs or source and
  the installed version, and update the header comment's note of the versions and sources it was checked against in the same PR.
