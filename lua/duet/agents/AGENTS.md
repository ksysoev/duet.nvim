# lua/duet/agents/AGENTS.md

The agent adapters: how duet launches an agent CLI, what the agent supports, and how duet reads its screen and its hook
payloads. Read the root `AGENTS.md` (architecture, conventions) and `lua/duet/AGENTS.md` (launch, status, broker)
first. The contract itself is the LuaLS annotations at the top of `init.lua` (`duet.Agent`, `duet.Capabilities`,
`duet.LaunchSpec`, …): read them before you change an adapter, and change the contract there. The user's side, built-in adapters and the recipe
for a new one, is the manual's `*duet-agents*` (`doc/duet.txt`): point to it rather than restate it.

## Module map

Paths are relative to `lua/duet/agents/`, checked by `tests/test_doc.lua` like the root's.

```
init.lua                   -- the adapter contract (annotations), registry, user overrides (get), the wrappers the
                           --   core calls (read_screen, read_plan, plan_decision, read_status, hook_off, …);
                           --   mcp_json, skill_md, skill_file (pure: files several adapters write); parse_version,
                           --   version_at_least (pure: a `--version`'s version, a gate); drop_flags (pure)
probe.lua                  -- runs the agent's CLI for :checkhealth (bounded), says why it gave nothing
claude.lua                 -- Claude Code: MCP config, hooks and skills as files in the run dir; plan hook; status
                           --   hooks gated on spec.version; fork, read-only; health (sign-in, plugin dir, hooks)
claude/screen.lua          -- Claude Code's screen: line kinds, the input box, busy (pure)
codex.lua                  -- Codex CLI: every setting as a `-c` TOML override, no files; status through `notify`
                           --   and Codex hooks (`-c hooks.<Event>`, gated on spec.version, run once trusted);
                           --   fork, read-only; health (sign-in, hooks)
codex/screen.lua           -- Codex's screen: the composer, its input rows, dialogs, busy (pure)
copilot.lua                -- GitHub Copilot CLI: MCP config, skills, hooks (the plugin's hooks.json) and
                           --   system prompt as files in the run dir; plan hook; status and plan hooks gated
                           --   on spec.version; read-only; health (version, other plan hooks)
copilot/screen.lua         -- Copilot CLI's screen: the input box, its input rows, dialogs, busy (pure)
opencode.lua               -- opencode: MCP server, system prompt file and skills dir in
                           --   `OPENCODE_CONFIG_CONTENT`, `skills` shaped by spec.version (v1 or v2); status
                           --   through a plugin in the run dir that runs the status hook (v1:
                           --   `plugin/duet-nvim-status.js`, v2: `plugins/duet-nvim-status/`); v2 run
                           --   `--standalone`; fork (v1), read-only; health (product, version, user config)
opencode/screen.lua        -- opencode's screen: the input box, its input rows, dialogs, busy (pure)
opencode/jsonc.lua         -- JSONC (pure)
opencode/ordered.lua       -- JSON that keeps an object's key order (pure)
kiro.lua                   -- Kiro CLI: duet's agent file (MCP server, prompt, skills, status hooks), based
                           --   on the user's agent (`read_config`), in a session `KIRO_HOME` that mirrors the
                           --   user's Kiro home (`mirrors`); PermissionRequest gated on spec.version;
                           --   read-only; health (version, sign-in, agent)
kiro/screen.lua            -- Kiro CLI's screen: the input box, its input rows, dialogs, pickers, busy (pure)
kiro/agent.lua             -- Kiro: the user's agent, from the Kiro home only: which one, its file
kiro/front_matter.lua      -- Kiro: a Markdown agent's YAML front matter, a strict subset (pure)
pi.lua                     -- pi: system prompt, skills and an extension that registers the MCP server
                           --   (`pi.registerMcpServer`) and runs the status hooks (spawned on pi's events,
                           --   gated on spec.version) as files in the run dir; fork, read-only; health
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
  the adapter's; the core sees only duet's types (`duet.HookPlan`,
  `duet.StatusEvent`, `duet.ScreenState`, `duet.broker.HookResult`).

### Registration

- `register(adapter)` throws on a malformed adapter (programmer error): its comment in `init.lua` has the list
  (`capabilities.plan_hook` without `read_plan`, `capabilities.fork` without `read_conversation`, …). A new
  required pairing gets a check there and a case in `tests/test_agents.lua`.
- Built-in adapters load lazily (the `builtin` table); a user's `register()` of the same name replaces one.
- `agents.get(name)` gives a fresh instance with the user's `agents.<name>` overrides (`cmd`, `args`, `env`) applied:
  an adapter reads `self.cmd`, `.args` and `.env`, never its defaults.

### Launch

- **`launch(spec)` is pure**: no I/O (no files read or written, no processes run). What it needs from the CLI comes
  in the spec: `spec.version` is what `cmd` plus the adapter's `version_args` printed (run by
  `duet.launch.agent_version()`), so a flag or event that depends on the CLI's version is gated on it
  (`has_stop_failure`). What it needs from the user's own files comes from the optional `read_config(cwd)` (files only, quick; warnings one line each,
  never a throw for the user's content) as `spec.config` (Kiro's: the user's agent).
- **Per-session files only.** Every file of the plan (`files`) lives in `spec.run_dir`; `duet.launch` writes them
  and the adapter passes them with CLI flags or env. Never write to, or ask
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
- **Side sessions**: `spec.side` (ungated: drop the `args` that pick a conversation), `spec.fork`
  (`capabilities.fork`: a copy, the original undisturbed (tool calls too); the plan's `fork_off` declines)
  and `spec.read_only` (`capabilities.read_only`: its own edit tools refused on every path, over the user's
  `args`, less what conflicts; tools kept listed where the CLI can, so a fork reuses the prompt cache). A
  restart's `spec.resume` (`capabilities.resume`) replaces a continue flag in `args`.
- An adapter calls `init.lua`'s shared helpers (the map) rather than copy them.

### Hooks and status

- **Hooks reach an adapter as data.** The session offers duet hooks (`duet.HookOffer`: `plan_review`, `status`); the
  agent gets one when it has the hook's capability (`HOOK_GATES` in `launch.lua`) and its `hook_events[name]` lists
  the events that run it. The spec has one `duet.HookSpec` per offered hook and event, its `command` the hook bridge
  (`launch.hook_command(name)`): the adapter writes them in the agent's format, so agent event names never leave it.
- **`hook_off(name)`** says why this instance (the user's `cmd`, `args`, `env`) cannot run a duet hook, e.g. the user
  passes their own `--settings` (Claude); `launch.spec()` then leaves the hook out, and the adapter's health says so.
- **Plan review**: `read_plan(payload)` finds the plan (`{ text }` or `{ path }`) and `plan_decision(decision?,
  reason?, payload?)` answers in the agent's format (allow, deny with the reason, or nil: no decision). Both pure:
  no I/O (reading the editor's environment, as Copilot's `COPILOT_HOME`, is fine).
- **Status**: `capabilities.status` lists the `duet.StatusEvent`s the agent reports through the hook `status`;
  `read_status(payload)` maps a payload to one, `read_conversation(payload)` its conversation id (and if empty) and
  `read_turn(payload)` its turn (one done per turn for an agent that reports a turn's end twice). An agent whose
  busy needs the user's trust (`capabilities.status_trust`: Codex's hooks) is busy from a send until one comes. An event the
  hook cannot see (an interrupt runs no hook) comes from the screen: with `capabilities.screen_busy`, `read_screen`
  gives `busy`, and `duet.status` turns a busy or needs-you status the screen no longer shows idle.

### Screen

- **`read_screen(lines)` is pure and fast**: one call per read, on the screen's rows only. It gives `ready` (the
  TUI's prompt, not a dialog), `input` (the typed text, "" if empty or a placeholder, which a submit waits for; nil
  if unread), `reason` when not ready; `busy` only with `capabilities.screen_busy` (nil: can't tell, never a guess).
  An adapter without it is ready once its start-up output has gone quiet (`Session:read()` in `terminal.lua`), then
  whenever it runs.
- **Screen parsing lives in `<agent>/screen.lua`**, with no I/O and no other duet modules, so the adapter tests
  can load it alone.
- **Tested against captures.** `tests/captures/<agent>/*.screen` hold real screens (and hand-built variants) with
  what the adapter must read; `tests/test_agents_<agent>.lua` runs every one of its agent. A change to how the CLI
  draws a screen comes with a capture of it (`tests/AGENTS.md`, "Capture files"), and a change to an agent's
  reading with the fake's mode updated to match (Claude-like:
  `tests/e2e/fixtures/claude_screen.lua`; the others: their modes in `tests/e2e/fixtures/fake_agent.lua`).

### External facts

- CLI flags, hook schemas and config formats change often: verify them against the CLI's docs or source and the
  installed version. Each adapter's header comment says what it was checked against (versions, flags,
  formats, docs): update it in the PR.
