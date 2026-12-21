# lua/duet/agents/AGENTS.md

The agent adapters: how duet launches an agent CLI, what the agent supports, and how duet reads its screen and its hook
payloads. Read the root `AGENTS.md` (architecture, conventions) and `lua/duet/AGENTS.md` (launch, status, broker)
first. The contract itself is the LuaLS annotations at the top of `init.lua` (`duet.Agent`, `duet.Capabilities`,
`duet.LaunchSpec`, …): read them before you change an adapter, and change the contract there. The user's side, built-in adapters and the recipe
for a new one, is the manual's `*duet-agents*` (`doc/duet.txt`): point to it rather than restate it.

## Module map

Paths are relative to `lua/duet/agents/`, checked by `tests/test_doc.lua` like the root's. An adapter's header comment
says how it maps the spec to its CLI (files, flags, env) and what it gates on `spec.version`; its `health`'s comment
says what `:checkhealth` reports.

```
init.lua                   -- the contract (annotations), registry, overrides (get), the core's wrappers, shared helpers
probe.lua                  -- runs the agent's CLI for :checkhealth (bounded), says why it gave nothing
claude.lua                 -- Claude Code: MCP config, hooks and skills as files in the run dir
claude/screen.lua          -- Claude Code's screen: line kinds, the input box, busy (pure)
codex.lua                  -- Codex CLI: every setting as a `-c` TOML override, no files
codex/screen.lua           -- Codex's screen: the composer, its input rows, dialogs, busy (pure)
copilot.lua                -- GitHub Copilot CLI: MCP config, skills, hooks and system prompt as files in the run dir
copilot/screen.lua         -- Copilot CLI's screen: the input box, its input rows, dialogs, busy (pure)
opencode.lua               -- opencode (v1 and v2): `OPENCODE_CONFIG_CONTENT`; status and v2's prompt hook in a plugin
opencode/screen.lua        -- opencode's screen: the input box, its input rows, dialogs, busy (pure)
opencode/jsonc.lua         -- JSONC (pure)
opencode/ordered.lua       -- JSON that keeps an object's key order (pure)
kiro.lua                   -- Kiro CLI: duet's agent file, based on the user's, in a session `KIRO_HOME`
kiro/screen.lua            -- Kiro CLI's screen: the input box, its input rows, dialogs, pickers, busy (pure)
kiro/agent.lua             -- Kiro: the user's agent, from the Kiro home only: which one, its file
kiro/front_matter.lua      -- Kiro: a Markdown agent's YAML front matter, a strict subset (pure)
pi.lua                     -- pi: system prompt, skills and an extension (MCP server, status and prompt hooks) in the run dir
pi/screen.lua              -- pi's screen: the input box between its rules, dialogs, busy (pure)
```

## Rules

### Agent-agnostic core

- **The core branches on `capabilities`, never on the agent's name.** A comparison with a built-in agent's name, or
  `agent.name ==`/`~=`, belongs only in that agent's adapter modules (`tests/test_conventions.lua`'s `agent-name`).
  A feature that only some agents support gets a capability (or an optional adapter function) and the core asks it.
- **The core calls adapters through `init.lua`'s wrappers** where one exists: `agents.read_screen`,
  `agents.submit_text`, `agents.read_plan`, `agents.plan_decision`, `agents.read_questions`,
  `agents.question_answer`, `agents.read_prompt`, `agents.prompt_context`, `agents.read_status`, `agents.reports`,
  `agents.reads_busy`, `agents.hook_off`, `agents.read_conversation`, `agents.read_turn`. Any other call of an adapter
  function (`launch` and `read_config` in `duet.launch`, `format_ref` in the context, `health` in `agents.health()`) is
  under pcall. The wrappers guard the call, check the result and give the core a value it can trust: an adapter that
  throws or returns nonsense is logged and fails open (no decision, the text as it was, nil and why), never an error in
  the editor or a hung agent.
- **Agent formats stay in the adapter.** Hook payloads and answers, event names, file formats and screen layouts are
  the adapter's; the core sees only duet's types (`duet.HookPlan`,
  `duet.StatusEvent`, `duet.ScreenState`, `duet.broker.HookResult`).

### Registration

- `register(adapter)` throws on a malformed adapter (programmer error): its comment in `init.lua` has the list
  (`capabilities.plan_hook` without `read_plan`, `capabilities.fork` without `read_conversation`, …). A new
  required pairing gets a check there and a case in `tests/test_agents.lua`.
- Built-ins load lazily (the `builtin` table); a user's `register()` of the same name replaces one.
- `agents.get(name)` gives a fresh instance with the user's `agents.<name>` overrides (`cmd`, `args`, `env`) applied:
  an adapter reads `self.cmd`, `.args` and `.env`, never its defaults.

### Launch

- **`launch(spec)` is pure**: no I/O (no files read or written, no processes run). What it needs from the CLI comes
  in the spec (`spec.version`), so a flag or event that depends on the CLI's version is gated on it
  (`has_stop_failure`); what it needs from the user's own files, from the optional `read_config(cwd)` as `spec.config`
  (Kiro's: the user's agent). The fields' annotations say how each is filled.
- **Per-session files only.** Every file of the plan (`files`) lives in `spec.run_dir`; `duet.launch` writes them
  and the adapter passes them with CLI flags or env. Never write to, or ask
  the user to change, an agent's global config (`~/.claude.json`, `~/.claude/settings.json`, `~/.codex/config.toml`,
  `~/.copilot/`, `~/.config/opencode/`, `~/.pi/agent/`, `~/.kiro/`) or a project's. A plan's `mirrors`
  (`duet.LaunchMirror`) are the one way to reach outside the run dir (Kiro's `KIRO_HOME`), the plan's `dirs` what a mirror
  does not link over.
  Where duet's value replaces the user's own (Codex's `developer_instructions`) or the user's own flag displaces
  duet's (Claude's `--settings`), the header comment, the adapter's health and the manual say so.
- **The spec has only what the agent can take.** `duet.launch` fills `mcp`, `hooks`, `system_prompt`, `skills` and
  `tool_timeout_ms` only when `capabilities` allow them, so an adapter handles a missing field, not a capability check.
  An adapter that declines `spec.skills` or `spec.fork` says why in the plan (`skills_off`, `fork_off`) rather than
  logging it.
- **`env`**: `vim.NIL` unsets a variable the agent would inherit. Adapters unset what would mislead the inner agent:
  an outer session of the same CLI (`SESSION_ENV`: Claude's `CLAUDECODE`, …) and tmux's variables where the CLI would
  wrap its escapes for tmux inside Neovim's terminal (`TERMINAL_ENV`); a variable the user sets in `agents.<name>.env`
  wins.
- **Side sessions** (`spec.side`, `spec.fork`, `spec.read_only`) and a restart's `spec.resume`: what each asks of the
  adapter is in its annotation in `duet.LaunchSpec`, and its capability's in `duet.Capabilities`.
- An adapter calls `init.lua`'s shared helpers (MCP config, `SKILL.md`, a `--version`'s version and its gate, flags
  in `args`) rather than copy them.

### Hooks and status

- **Hooks reach an adapter as data.** The session offers duet hooks (`duet.HookOffer`: `plan_review`, `ask_user`,
  `status`, `prompt_context`); the agent gets one when it has the hook's capability (`HOOK_GATES` in `launch.lua`) and
  its `hook_events[name]` lists the events that run it. The spec has one `duet.HookSpec` per offered hook and event, its
  `command` the hook bridge (`launch.hook_command(name)`): the adapter writes them in the agent's format, so agent event
  names never leave it.
- **`hook_off(name, version?)`** says why this instance (the user's `cmd`, `args`, `env`, and the CLI's version as
  `launch.agent_version()` gave it) cannot run a duet hook, e.g. the user passes their own `--settings` (Claude), or
  opencode v1 has no prompt hook; `launch.spec()` then leaves the hook out, `launch.options()` gives the system prompt
  the hooks left (the placeholders line), and the adapter's health says so.
- **Plan review**: `read_plan(payload)` finds the plan and `plan_decision(decision?, reason?, payload?)` answers in
  the agent's format. Both pure: no I/O (reading the editor's environment, as Copilot's `COPILOT_HOME`, is fine).
- **Questions**: `read_questions(payload)` gives the questions in the MCP tool ask_user's shape (the core
  checks them) and `question_answer(answers?, reason?, payload?)` answers, refuses or gives no decision. Pure.
- **Prompt context**: `read_prompt(payload)` finds the prompt and `prompt_context(text, payload?)` answers; both pure.
- **Status**: `capabilities.status` lists the `duet.StatusEvent`s the agent reports through the hook `status`, read
  by `read_status`, `read_conversation` and `read_turn` (their annotations). An event the
  hook cannot see (an interrupt runs no hook) comes from the screen: with `capabilities.screen_busy`, `read_screen`
  gives `busy`, and `duet.status` turns a busy or needs-you status the screen no longer shows idle.

### Screen

- **`read_screen(lines)` is pure and fast**: one call per read, on the screen's rows only, giving a
  `duet.ScreenState` (its annotation); `busy` only with `capabilities.screen_busy`, nil when it can't tell, never a
  guess. An adapter without it is ready once its start-up output has gone quiet (`Session:read()` in `terminal.lua`),
  then whenever it runs.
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
