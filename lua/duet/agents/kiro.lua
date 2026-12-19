---@brief Kiro CLI adapter.
--- Maps a duet.LaunchSpec to Kiro CLI's command line: `kiro-cli chat --v3 --agent duet-nvim`, with
--- `KIRO_HOME` a session home in the run dir that mirrors the user's Kiro home through symlinks,
--- so duet writes nothing to `~/.kiro` or a project's `.kiro/`.
--- From Kiro's docs (https://kiro.dev/docs/cli/v3/, https://kiro.dev/docs/configuration/,
--- https://kiro.dev/docs/custom-agents/configuration-reference/, https://kiro.dev/docs/mcp/configuration/)
--- and checked against `kiro-cli` 3.10.2:
--- - Why a session home: `--agent` takes only an agent's name, never a file (kirodotdev/Kiro#12820),
---   and Kiro finds agents in `<KIRO_HOME>/agents/` and a project's `.kiro/agents/`. `KIRO_HOME`
---   (default `~/.kiro`; a relative path, `/`, the home dir or one of its ancestors is ignored) holds
---   all of Kiro's own state but the sign-in. So the session's `KIRO_HOME` is `kiro-home/` in the run
---   dir, a link to each entry of the user's Kiro home (`agents.kiro.env.KIRO_HOME`, else the
---   editor's `$KIRO_HOME`, else `~/.kiro`), with a real `agents/`: duet's agent file
---   `duet-nvim.json` and a link to each of the user's agents (a user agent named `duet-nvim` does
---   not replace duet's; a project's `.kiro/agents/duet-nvim.json` would, as Kiro prefers a
---   workspace agent of the same name). The links are the plan's `mirrors`, made by duet.launch
---   after the files. Kiro's own writes (sessions, settings, history) go through the links into the
---   user's home, so `kiro-cli chat --v3 --resume` finds a duet session later. A top-level entry
---   that the user's home did not have when the session started (`sessions/` on a first-ever run)
---   is made in the run dir and lost at exit, and so is an agent created during the session
---   (`/agent create`, `kiro-cli agent create`): it is saved in the session's `agents/`.
---   `session-relationships/` is a real, empty directory too (the plan's `dirs`): Kiro opens its
---   index there without following links (ENOTDIR for a linked directory, ELOOP for a linked
---   `.lock`), so what Kiro puts there is lost at exit. A subagent's parent is in its own session
---   file (`parentSessionId`, in `sessions/`), which is linked.
---   An edit to one of the user's agents during the session (`/agent edit`) may not reach their
---   file either, if Kiro saves it by replacing the link rather than writing through it.
--- - The agent's env also has `DUET_KIRO_HOME`, the user's Kiro home the session mirrors. A Neovim
---   started in the agent's terminal inherits both; when its `KIRO_HOME` is shaped like a session
---   home (`…/duet/<id>/kiro-home`, under any run root) and `DUET_KIRO_HOME` is a valid Kiro home,
---   its sessions mirror `DUET_KIRO_HOME`, not the outer session's home. The shape alone changes
---   nothing.
--- - Which agent duet's is based on, the user's agent (M:read_config(), before launch; the reading
---   is duet.agents.kiro.agent's): the one `--agent <name>` (or `--agent=<name>`) in the user's
---   `args` names, which duet takes out of the command line (Kiro takes one `--agent`); else the
---   default agent the user set (`chat.defaultAgent` of the Kiro home's `settings/cli.json`);
---   else Kiro's built-in default agent (`kiro_default`, or `default`). Only the Kiro home is
---   read: a project's agents and settings (`.kiro/agents/`, `.kiro/settings/cli.json`) load in
---   Kiro only once the user trusts the folder, and a copy would skip that prompt. An agent duet
---   cannot use (not found in the Kiro home, a file it cannot read or parse, a `file://` prompt
---   it cannot read or that is absolute, which Kiro refuses, a number JSON cannot hold, a
---   `tools` or `resources` not a list or an `mcpServers` not an object, which duet cannot add
---   to, Kiro's other built-in agents, which have no file, or one named `duet-nvim`) is a
---   warning (a short line notified, the whole of it logged and in health), and the built-in
---   default it is.
--- - duet's agent file from the user's agent: a copy of its fields (JSON; a Markdown agent's front
---   matter, its body as `prompt`), so their prompt, tools, model, permissions, hooks and
---   resources apply. A V2 agent is copied as it is: Kiro upgrades the copy on load, never the
---   user's file. Left out of the copy: `kiroUpgrade` (it fingerprints the user's file),
---   `keyboardShortcut` (Kiro warns about two agents with one shortcut) and every top-level null
---   field (a Markdown agent's empty `hooks:`; Kiro refuses an agent with one). duet sets `name`,
---   puts its system prompt after the agent's `prompt` (Kiro's base system prompt still applies),
---   adds its bridge to `mcpServers`, `@duet` (all of duet's tools) to a `tools` list without `*`
---   (an agent without `tools` has none: `["@duet"]`) and its skills to `resources`, unless the
---   agent has a server named `duet` (a warning; theirs stays, and duet adds none of these: its
---   skills call its tools); its own `description` when the agent has none.
--- - duet's agent file from the built-in default agent (V3 format, no V2-only `toolsSettings`,
---   `allowedTools`, `toolAliases` or object `hooks`, which V3 would migrate): `prompt` duet's
---   system prompt; `mcpServers` duet's bridge; then what Kiro's built-in default agent has
---   (`kiro-cli agent create x --from kiro_default`): `tools = ["*"]`, `includeMcpJson = true` (the
---   user's and the project's MCP servers), its `resources` (the steering files and skills), and
---   its `permissions` (read the project). Not its long Kiro-specific `prompt`. No tool is
---   pre-approved: Kiro asks, as with its default agent.
--- - duet's bridge in `mcpServers`: `command`, `args`, `env`; Kiro passes its own environment to a
---   stdio server, plus `env`, and expands `${VAR}` in its values, which duet's have none of. Each
---   duet skill is a `skill://` resource, `skills/<name>/SKILL.md` in the run dir.
--- - MCP tool calls in V3 have a fixed 24 h timeout (kirodotdev/Kiro#12781); an entry's `timeout`
---   is the handshake only, so `tool_timeout_ms` is not passed.
--- - The user's `args` but their `--agent` go after duet's (`chat --v3 --agent duet-nvim <args>`):
---   `kiro-cli [OPTIONS] chat [OPTIONS]`, and the options a user passes (`--model`, `--resume`) are
---   chat's.
--- - `--trust-workspace` is not passed: Kiro asks to trust a folder as it does on its own.
--- - `kiro-cli --version` prints `kiro-cli 3.10.2`. `kiro-cli whoami` prints `Logged in with
---   <method>` and the account's email, exit 0; a non-zero exit (not signed in, or another
---   failure: its output then is undocumented) means the sign-in could not be confirmed.
--- - Status hooks (|duet-status|), from Kiro's docs (https://kiro.dev/docs/hooks/types/,
---   https://kiro.dev/docs/hooks/actions/, https://kiro.dev/docs/cli/v3/hooks-migration/) and
---   checked against 3.10.2 with an agent whose hooks dumped their input and environment: a V3
---   agent's `hooks` is a list of `{ name, trigger = <PascalCase event>, matcher?, timeout?
---   (seconds, default 60), action = { type = "command", command = <shell string> } }`. Kiro runs
---   the command with a shell, its JSON input on stdin, in Kiro's own environment, which has duet's
---   variables (`NVIM`, `DUET_SESSION`, …): an entry has no `env`. Kiro documents no background
---   hook: a hook `async` in the spec runs like the others, at most its `timeout`. The input has
---   `hook_event_name` and `session_id`. UserPromptSubmit (busy), PermissionRequest (needs you;
---   from 3.4.0, so left out when `spec.version`, what `kiro-cli --version` printed, is before it,
---   and kept when the version is unknown; with no output Kiro asks the user as usual),
---   PostToolUse (busy again once a tool call has ended: after the user allows a permission,
---   needs you stays until the tool has run, or the screen shows Kiro working: duet.status), Stop
---   (done; none while `running_jobs` lists a
---   subagent: Kiro resumes the main agent's turn once the subagent ends, and Stops again with
---   none). No idle: SessionStart runs at the first prompt, not at start-up, and again for each
---   subagent. A subagent runs the agent's hooks with its own `session_id` and nothing that marks
---   it: its prompt and tool calls report busy, its permission requests needs you. Its end runs
---   SubagentStop and SessionEnd, not Stop (seen with 3.10.2), so it reports no done. So the
---   session's conversation id is a Stop's `session_id` only (M:read_conversation()). Esc or
---   Ctrl+C mid-turn runs no Stop, an Esc on a permission prompt runs PostToolUse (the call
---   cancelled) and no Stop, and an Esc while an allowed command runs runs no hook: the screen
---   ends the busy or needs you they leave (`capabilities.screen_busy`). PermissionRequest runs
---   before Kiro draws the permission dialog (the screen still shows the box and `Kiro is
---   working`): duet.status waits for the dialog while the screen shows the agent working.
---   Hooks run only once the user trusts the folder (Kiro asks first). duet's hooks go after the
---   user's agent's when those are a list (`kiro-cli agent upgrade` keeps such a list in a V2
---   agent); an agent with V2 hooks (an object of camelCase events) keeps them, and duet adds none
---   rather than mix the two formats in one field.
--- - No plan hook (|duet-plan|): no hook of duet's agent sees a plan. Checked against 3.10.2 with
---   an agent whose hooks dumped every event, and the session's `messages.jsonl`: `/plan` (or
---   Shift+Tab) switches the session to Kiro's built-in Plan agent (`kiro_planner`, agent type
---   `plan`), which runs none of the session agent's hooks (no UserPromptSubmit, PreToolUse or
---   Stop). Its hand-off of an approved plan is its own tool call `switch_to_execution`
---   (`{ plan = <text> }`), and the session then runs on Kiro's bundled default agent (agent type
---   `default-v2`), not the agent it started with, even with `chat.defaultAgent` naming that
---   agent; it runs none of that agent's hooks either (no PermissionRequest), and has none of its
---   MCP servers, prompt or resources. Leaving Plan before a hand-off (Shift+Tab) returns to the
---   session's agent, and so does `/agent` and picking it. Kiro documents no plan hook
---   (https://kiro.dev/docs/hooks/types/; the hand-off to the default agent:
---   https://kiro.dev/docs/custom-agents/built-in/).
--- - No fork at launch (`kiro-cli chat --help` of 3.10.2: only `--resume`, `--resume-id`,
---   `--resume-picker`, which reopen a session; https://kiro.dev/docs/cli/chat/session-management/:
---   a copy only from inside a session, `/chat save` then `/chat load`, or `/tangent`). A side
---   session starts fresh, and leaves the user's `-r`/`--resume`, `--resume-id <id>` and
---   `--resume-picker` out of `args` (M.SIDE_FLAGS): with them it would open the user's conversation.
--- - Resume (`spec.resume`, a restart; `kiro-cli chat --help` of 3.10.2): with `-r`/`--resume` in
---   `args` (M.CONTINUE_FLAGS), which would open the most recent conversation of the folder, maybe
---   a review's side conversation, duet leaves it out and adds `--resume-id <id>` after the `args`
---   (before their `--`), the id a Stop gave (a turn's end). Without one, `args` stay as they are.
---   Seen with 3.10.2 under duet: a restart that resumes (by id or the user's `--resume`) about 2 s
---   after the start exits 1 with "The session's lock is held by a running process (PID …)"; one
---   15 s after works. Kiro's tree is `kiro-cli` (duet's job) → `bun tui.js` → `node acp-server.js`,
---   the last in its own process group: the stopped session's, orphaned by a stop that soon after
---   the start (likely duet's early-stop kill, |:Duet-close|), holds the lock 2–3 s more and exits on
---   its own. Not worked around (waiting on the job wouldn't help: the holder is outside it); the
---   manual says to press `i` a few seconds later (|duet-agents-kiro-lock|).
--- - Read-only (`spec.read_only`), in duet's agent file (M.agent_config(); the main session's is
---   unchanged): M.WRITE_TOOLS added to its `excludedTools`, which hides them
---   (https://kiro.dev/docs/custom-agents/configuration-reference/), and the permission rule
---   M.WRITE_DENY (`fs_write` of `**` denied) last in its `permissions.rules`
---   (https://kiro.dev/docs/cli/permissions/: a deny wins across every scope and over
---   `--trust-all-tools`). The tool ids are the docs' (tools page); with 3.10.2 in tmux, a side
---   session listed none of `fs_write` and `str_replace` (the main one lists both) and Kiro warned
---   of nothing. The deny is what refuses a write, the exclusion only hides the tools. A user agent's
---   `excludedTools` or `permissions.rules` that is not a list (`permissions` not an object) is
---   replaced: duet cannot add to it. A user agent in the V2 format (e.g. `toolsSettings`,
---   `allowedTools`) gets both fields too, which Kiro's upgrade of the copy on load must keep:
---   not checked. Kiro's plan mode (`/plan`, Shift+Tab: its built-in Plan agent) and the default
---   agent an approved plan hands over to run without duet's agent file (the plan hook bullet), so
---   without its read-only. A shell command can still write.
--- - The screen (M:read_screen, duet.agents.kiro.screen; 3.10.2 in tmux): a send waits for the
---   input box, not Kiro's start-up (`Initializing`), a dialog that replaces the box (the folder
---   trust, a permission request) nor a picker under it (`/model`, `/agent`); `busy`
---   (`capabilities.screen_busy`) from the prompt row's `Kiro is working`, a running tool or
---   `Thinking...` above the box (the prompt row's idle placeholder and a turn's end right above
---   the box win over stale rows); nil with typed text, no turn's end above it and no work shown.
---   `input` is "" while the prompt row shows a placeholder (the working one's seconds tick).
---   `KIRO_SCREEN_READER=1` draws the same screen. File references are plain paths.

local screen = require("duet.agents.kiro.screen")
local utf8 = require("duet.utf8")

local util = require("duet.util")

local M = {}

M.name = "kiro"
M.cmd = { "kiro-cli" }
-- duet.launch runs `kiro-cli --version` once and gives its output as `spec.version`: the
-- PermissionRequest hook is left out of a Kiro that does not have it.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
  status = { "busy", "done", "needs_you" },
  screen_busy = true,
  -- No fork: Kiro CLI copies a session only from inside one (`/chat save`, `/chat load`).
  resume = true,
  read_only = true,
}

-- The Kiro CLI events that run each duet hook (see M:read_status). No matchers.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  status = {
    { event = "UserPromptSubmit" },
    { event = "Stop" },
    { event = "PermissionRequest" },
    -- After a tool call, whatever the tool: busy again once the user has granted a permission.
    { event = "PostToolUse" },
    -- No SessionStart (idle): Kiro runs it at the first prompt, and for each subagent.
  },
}

-- The first Kiro CLI with the V3 harness by default, the agent format duet writes.
M.MIN_VERSION = "3.0.0"
-- The first Kiro CLI with the PermissionRequest hook: before it, no needs you.
M.PERMISSION_VERSION = "3.4.0"

-- Under the run dir: the session's Kiro home, duet's agent in it, and the skills (outside the
-- Kiro home, so no link of the user's can take their place).
M.HOME_DIR = "kiro-home"
-- Not `duet`, a name a project's own agent may well have: a workspace agent wins over a global one.
M.AGENT_NAME = "duet-nvim"
M.AGENT_FILE = "kiro-home/agents/duet-nvim.json"
M.SKILLS_DIR = "skills"
-- Under the session's Kiro home: a directory of its own, never the user's (M:launch()).
M.RELATIONSHIPS_DIR = "session-relationships"
-- In the agent's environment: the user's Kiro home the session home mirrors, so that a duet
-- session started in the agent's terminal mirrors it too, not this session's home.
M.MARKER = "DUET_KIRO_HOME"

-- What a read-only session's agent file adds: Kiro's tools that write files, left out of the
-- agent (`excludedTools`), and a permission rule that denies writing any file.
M.WRITE_TOOLS = { "fs_write", "fs_append", "str_replace", "delete_file" }
M.WRITE_DENY = { capability = "fs_write", match = { "**" }, effect = "deny" }

local DESCRIPTION = "duet.nvim: the Neovim this Kiro runs in: open files, show documents, ask for reviews"

-- The name duet.launch gives duet's MCP server (|duet-launch|): a user's agent with a server of
-- that name keeps theirs.
local SERVER = "duet"

-- The end of a warning about the user's agent, and where its short line points for the rest.
local FALLBACK = "duet uses Kiro's default agent"
local HEALTH = " (:checkhealth duet)"

-- What Kiro's built-in default agent loads: the project's steering files and the skills of the
-- project and of the Kiro home (the last added by M.agent_config()).
local RESOURCES = {
  "file://AmazonQ.md",
  "file://AGENTS.md",
  "file://README.md",
  "skill://.kiro/skills/*/SKILL.md",
}

---Whether `path` has the shape of a duet session's Kiro home, `…/duet/<session id>/kiro-home`:
---one of any Neovim's run root, not only this one's.
---@param path string normalized
---@return boolean
local function is_session_home(path)
  local run_dir = vim.fs.dirname(path)
  return vim.fs.basename(path) == M.HOME_DIR and vim.fs.basename(vim.fs.dirname(run_dir)) == "duet"
end

---`kiro_home` under Kiro's rules: an absolute path other than `/`, the home dir or one of its
---ancestors, normalized; else nil.
---@param kiro_home? string
---@param home string the home dir, normalized
---@return string|nil
local function valid_home(kiro_home, home)
  if type(kiro_home) ~= "string" or not vim.startswith(kiro_home, "/") then
    return nil
  end
  local path = vim.fs.normalize(kiro_home, { expand_env = false })
  local _, contains_home = util.relpath(home, path)
  if contains_home then
    return nil
  end
  return path
end

---The user's Kiro home, as Kiro finds it: `kiro_home` when it is an absolute path other than
---`/`, the home dir or one of its ancestors, else `~/.kiro`. When `kiro_home` is shaped like a
---session home (`…/duet/<id>/kiro-home`) and `marker` (`DUET_KIRO_HOME`, which a session gives
---its agent: the user's home it mirrors) is a valid Kiro home, `kiro_home` is that of an outer
---duet session (an agent's terminal inherits its environment, and its Neovim may have another run
---root): `marker` instead. Without the marker, the shape alone changes nothing. Pure: reads no
---file.
---@param kiro_home? string the `KIRO_HOME` the user gives Kiro
---@param marker? string the `DUET_KIRO_HOME` the user gives Kiro
---@return string
function M.user_home(kiro_home, marker)
  local home = vim.fs.normalize(vim.uv.os_homedir() or "/", { expand_env = false })
  local path = valid_home(kiro_home, home)
  if not path then
    return vim.fs.joinpath(home, ".kiro")
  end
  local outer = valid_home(marker, home)
  if outer and is_session_home(path) then
    return outer
  end
  return path
end

---The `KIRO_HOME` and `DUET_KIRO_HOME` this adapter's instance gives Kiro: each its `env`'s, else
---the editor's.
---@param env? table<string, string>
---@return string|nil kiro_home
---@return string|nil marker
local function given_home(env)
  env = env or {}
  return env.KIRO_HOME or vim.env.KIRO_HOME, env[M.MARKER] or vim.env[M.MARKER]
end

---The JSON text of `value`. A string in it that is not valid UTF-8 (which JSON text must be) is
---refused rather than repaired: it throws, and duet.launch reports it.
---@param value any
---@return string
local function json(value)
  local bad = utf8.find_invalid(value)
  if bad then
    error(
      ("kiro: cannot write %s: '%s' is not valid UTF-8, which it must be"):format(M.AGENT_FILE, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

-- What `kiro-cli --version` prints before its version, on the version's line.
local VERSION_PREFIX = "kiro-cli "

-- The first Kiro CLI that runs each hook event a Kiro from M.MIN_VERSION may not.
local EVENT_SINCE = {
  PermissionRequest = M.PERMISSION_VERSION,
}

---Whether the Kiro whose `--version` printed `version` runs the hook event `event`: not when the
---version parses and is before the event's (EVENT_SINCE); yes when it is unknown or does not
---parse.
---@param event string
---@param version string|nil what `kiro-cli --version` printed (`spec.version`)
---@return boolean
local function runs_event(event, version)
  local since = EVENT_SINCE[event]
  return not since or require("duet.agents").version_at_least(version, since, VERSION_PREFIX)
end

---The agent's `hooks` entry of each hook of the spec that this Kiro runs (runs_event()), in its
---order: named `duet-<hook>-<event>`, its command the hook command quoted for the shell, its
---timeout the hook's (Kiro's default without one). No `env`: Kiro runs a hook in its own
---environment, which has duet's variables.
---@param spec duet.LaunchSpec
---@return table[]
local function hook_entries(spec)
  local out = {}
  for _, hook in ipairs(spec.hooks or {}) do
    if runs_event(hook.event, spec.version) then
      out[#out + 1] = {
        name = ("duet-%s-%s"):format(hook.name, hook.event),
        trigger = hook.event,
        matcher = hook.matcher,
        timeout = hook.timeout_s,
        action = { type = "command", command = util.shell_join(hook.command) },
      }
    end
  end
  return out
end

---duet's MCP server as an entry of the agent's `mcpServers`.
---@param mcp { name: string, command: string[], env: table<string, string> }
---@return table
local function server_entry(mcp)
  local env = mcp.env or {}
  return {
    command = mcp.command[1],
    -- An array even when empty (a one-word command): vim.json.encode() writes an empty table
    -- that is not vim.empty_dict() as `[]`.
    args = vim.list_slice(mcp.command, 2),
    -- An object even when empty: `[]` is not one.
    env = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
  }
end

---The `skill://` resource of each of duet's skills.
---@param spec duet.LaunchSpec
---@return string[]
local function skill_resources(spec)
  local out = {}
  for _, skill in ipairs(spec.skills or {}) do
    out[#out + 1] = ("skill://%s/%s/%s/SKILL.md"):format(spec.run_dir, M.SKILLS_DIR, skill.name)
  end
  return out
end

---`agent` (duet's agent file, its fields) unable to write files, for a read-only session:
---M.WRITE_TOOLS added to its `excludedTools` (those it has not already), and M.WRITE_DENY last in
---its `permissions.rules`. A value of either that is not a list (`permissions` not an object) is
---replaced: duet cannot add to it. Pure.
---@param agent table
---@return table agent
local function read_only(agent)
  local excluded = agent.excludedTools
  excluded = (type(excluded) == "table" and vim.islist(excluded)) and excluded or {}
  for _, tool in ipairs(M.WRITE_TOOLS) do
    if not vim.list_contains(excluded, tool) then
      excluded[#excluded + 1] = tool
    end
  end
  agent.excludedTools = excluded
  local permissions = agent.permissions
  permissions = (type(permissions) == "table" and not vim.islist(permissions)) and permissions or {}
  local rules = permissions.rules
  rules = (type(rules) == "table" and vim.islist(rules)) and rules or {}
  rules[#rules + 1] = vim.deepcopy(M.WRITE_DENY)
  permissions.rules = rules
  agent.permissions = permissions
  return agent
end

---duet's agent based on the user's agent `user` (its fields, decoded): theirs kept, duet's added
---(the header).
---@param spec duet.LaunchSpec
---@param user table
---@return table
local function based_on(spec, user)
  local agent = vim.deepcopy(user)
  -- A null field is an unset one (a Markdown agent's empty `hooks:`): Kiro refuses a null.
  for key, value in pairs(agent) do
    if value == vim.NIL then
      agent[key] = nil
    end
  end
  -- It fingerprints the user's file, not this one.
  agent.kiroUpgrade = nil
  -- Theirs already: Kiro warns about two agents with one shortcut.
  agent.keyboardShortcut = nil
  agent.name = M.AGENT_NAME
  if type(agent.description) ~= "string" or agent.description == "" then
    agent.description = DESCRIPTION
  end
  local prompts = {}
  if type(user.prompt) == "string" and user.prompt ~= "" then
    prompts[#prompts + 1] = user.prompt
  end
  prompts[#prompts + 1] = spec.system_prompt
  agent.prompt = #prompts > 0 and table.concat(prompts, "\n\n") or nil
  local servers = type(agent.mcpServers) == "table" and agent.mcpServers or vim.empty_dict()
  agent.mcpServers = servers
  -- Only with duet's own server: duet's skills call its tools, which a server of the user's
  -- named like it does not have.
  if spec.mcp and servers[spec.mcp.name] == nil then
    servers[spec.mcp.name] = server_entry(spec.mcp)
    local tool = "@" .. spec.mcp.name
    if agent.tools == nil then
      agent.tools = { tool }
    elseif
      type(agent.tools) == "table"
      and not vim.tbl_contains(agent.tools, "*")
      and not vim.tbl_contains(agent.tools, tool)
    then
      agent.tools[#agent.tools + 1] = tool
    end
    agent.resources = type(agent.resources) == "table" and agent.resources or {}
    vim.list_extend(agent.resources, skill_resources(spec))
  end
  -- After theirs when theirs are a list (V3); V2 hooks (an object) stay theirs alone (the header).
  local hooks = hook_entries(spec)
  if #hooks > 0 then
    if agent.hooks == nil or (type(agent.hooks) == "table" and next(agent.hooks) == nil) then
      agent.hooks = hooks
    elseif type(agent.hooks) == "table" and vim.islist(agent.hooks) then
      vim.list_extend(agent.hooks, hooks)
    end
  end
  return agent
end

---duet's agent, as a main session has it (M.agent_config()). Pure.
---@param spec duet.LaunchSpec
---@param user_home string the user's Kiro home (M.user_home())
---@return table
local function base_config(spec, user_home)
  local config = spec.config
  if type(config) == "table" and type(config.agent) == "table" then
    return based_on(spec, config.agent)
  end
  local servers = vim.empty_dict()
  if spec.mcp then
    servers = { [spec.mcp.name] = server_entry(spec.mcp) }
  end
  local resources = vim.list_extend({}, RESOURCES)
  resources[#resources + 1] = ("skill://%s/skills/*/SKILL.md"):format(user_home)
  vim.list_extend(resources, skill_resources(spec))
  local hooks = hook_entries(spec)
  return {
    name = M.AGENT_NAME,
    description = DESCRIPTION,
    prompt = spec.system_prompt,
    mcpServers = servers,
    tools = { "*" },
    includeMcpJson = true,
    resources = resources,
    permissions = { rules = { { capability = "fs_read", match = { "./**" }, effect = "allow" } } },
    hooks = #hooks > 0 and hooks or nil,
  }
end

---duet's agent: its MCP server, prompt, skills and hooks, added to the user's agent (`spec.config`,
---M:read_config()), else to what Kiro's default agent has; for a read-only session (spec.read_only)
---unable to write files (read_only()). Pure.
---@param spec duet.LaunchSpec
---@param user_home string the user's Kiro home (M.user_home())
---@return table
function M.agent_config(spec, user_home)
  local agent = base_config(spec, user_home)
  return spec.read_only and read_only(agent) or agent
end

---The agent name an `--agent <name>` or `--agent=<name>` in `args` gives (the last one), and
---`args` without them. An `--agent` with no name after it (nothing, or a word that starts with
---`-`) names nothing and stays, for Kiro to report. Stops at `--`. Pure.
---@param args string[]
---@return string|nil name
---@return string[] rest
function M.split_agent_arg(args)
  local name, rest = nil, {}
  local i = 1
  while i <= #args do
    local arg = args[i]
    local value = args[i + 1]
    if arg == "--" then
      vim.list_extend(rest, args, i)
      break
    elseif arg == "--agent" and value ~= nil and value ~= "" and not vim.startswith(value, "-") then
      name = value
      i = i + 2
    else
      if vim.startswith(arg, "--agent=") and arg ~= "--agent=" then
        name = arg:sub(#"--agent=" + 1)
      else
        rest[#rest + 1] = arg
      end
      i = i + 1
    end
  end
  return name, rest
end

---Whether `value` is a JSON list: an empty table one only without the metatable of a decoded `{}`.
---@param value any
---@return boolean
local function is_list(value)
  return type(value) == "table" and vim.islist(value) and (next(value) ~= nil or getmetatable(value) == nil)
end

---Whether `value` is a JSON object: string keys, or the empty one a decoded `{}` is.
---@param value any
---@return boolean
local function is_object(value)
  if type(value) ~= "table" then
    return false
  end
  return next(value) == nil and getmetatable(value) ~= nil or next(value) ~= nil and not vim.islist(value)
end

-- The fields of a user's agent duet adds to, and what each must be (unset or null: none).
local FIELD_KINDS = {
  { name = "tools", check = is_list, kind = "a list" },
  { name = "resources", check = is_list, kind = "a list" },
  { name = "mcpServers", check = is_object, kind = "an object" },
}

---Why a field duet adds to has a type it cannot add to, or nil.
---@param agent table
---@return string|nil
local function wrong_field(agent)
  for _, field in ipairs(FIELD_KINDS) do
    local value = agent[field.name]
    if value ~= nil and value ~= vim.NIL and not field.check(value) then
      return ("its %s is not %s"):format(field.name, field.kind)
    end
  end
  return nil
end

---Whether `value` holds a number JSON cannot write (an infinity or NaN, e.g. `1e999`), which
---json() would throw on.
---@param value any
---@return boolean
local function has_nonfinite(value)
  if type(value) == "number" then
    return value ~= value or value == math.huge or value == -math.huge
  elseif type(value) == "table" then
    for _, item in pairs(value) do
      if has_nonfinite(item) then
        return true
      end
    end
  end
  return false
end

---A problem with the user's agent: a short line to notify, and the whole of it (paths, the parse
---error, why) for the log and :checkhealth.
---@class duet.kiro.Warning
---@field short string one line, well under 100 characters for a usual agent name
---@field full string

---The user's agent that duet's is based on (the header: `--agent` in `args`, else the default
---agent the user set, else Kiro's built-in default), read from their files; nil for the built-in
---default. A warning for each thing in the way. Never throws for their content. Reads only the
---user's Kiro home, never the session's root (the header: Kiro's folder trust).
---@return duet.kiro.UserAgent|nil agent
---@return duet.kiro.Warning[] warnings
function M:read_agent()
  local reader = require("duet.agents.kiro.agent")
  local user_home = M.user_home(given_home(self.env))
  ---@type duet.kiro.Warning[]
  local warnings = {}
  local name = M.split_agent_arg(self.args or {})
  if not name then
    local default, setting_warnings = reader.default_name(user_home)
    for _, full in ipairs(setting_warnings) do
      warnings[#warnings + 1] = {
        short = "kiro: cannot read your Kiro settings: " .. FALLBACK .. HEALTH,
        full = full .. "; " .. FALLBACK,
      }
    end
    name = default
  end
  if not name or reader.DEFAULT_NAMES[name] then
    return nil, warnings
  end
  ---@param short string
  ---@param full string
  ---@return nil
  ---@return duet.kiro.Warning[]
  local function fallback(short, full)
    warnings[#warnings + 1] = {
      -- Pointing to :checkhealth only where it says more.
      short = ("kiro: %s: %s%s"):format(short, FALLBACK, short == full and "" or HEALTH),
      full = ("kiro: %s; %s"):format(full, FALLBACK),
    }
    return nil, warnings
  end
  if name == M.AGENT_NAME then
    local why = ("your agent '%s' has the name of duet's own"):format(name)
    return fallback(why, why)
  elseif reader.OTHER_BUILTINS[name] then
    local why = ("Kiro's built-in agent '%s' has no file to copy"):format(name)
    return fallback(why, why)
  end
  local home_agents = vim.fs.joinpath(user_home, "agents")
  local found, err, path = reader.find(name, { home_agents })
  local cannot = ("cannot read your agent '%s'"):format(name)
  if not found then
    if not err then
      return fallback(
        ("your agent '%s' is not found"):format(name),
        ("your agent '%s' is not found in %s (a project's .kiro/agents are not copied: they would skip Kiro's folder trust)"):format(
          name,
          home_agents
        )
      )
    end
    return fallback(cannot, ("%s (%s): %s"):format(cannot, path, err))
  end
  if has_nonfinite(found.agent) then
    return fallback(cannot, ("%s (%s): a number in it is too large for JSON"):format(cannot, found.path))
  end
  local wrong = wrong_field(found.agent)
  if wrong then
    return fallback(cannot, ("%s (%s): %s"):format(cannot, found.path, wrong))
  end
  local bad = utf8.find_invalid(found.agent)
  if bad then
    return fallback(cannot, ("%s (%s): '%s' is not valid UTF-8"):format(cannot, found.path, utf8.repair(bad)))
  end
  local servers = found.agent.mcpServers
  if type(servers) == "table" and servers[SERVER] ~= nil then
    local why = ("kiro: your agent '%s' has an MCP server named '%s'"):format(name, SERVER)
    warnings[#warnings + 1] = {
      short = why .. ": duet's tools are not in the session",
      full = why .. ": it stays, and duet's tools are not in the session",
    }
  end
  return found, warnings
end

---The user's agent that duet's is based on (M:read_agent()), for `spec.config`; nil for Kiro's
---built-in default. Each warning's whole text goes to the log, and its short line is returned to
---be notified (a long one would wrap into a hit-enter prompt).
---@return duet.kiro.UserAgent|nil config
---@return string[] warnings
function M:read_config()
  local log = require("duet.log")
  local found, warnings = self:read_agent()
  local shorts = {}
  for _, warning in ipairs(warnings) do
    log.warn("%s", warning.full)
    shorts[#shorts + 1] = warning.short
  end
  if found then
    log.debug("kiro: duet's agent is based on your agent '%s' (%s)", found.name, found.path)
  end
  return found, shorts
end

-- The user's flags a side session leaves out of `args` (duet.agents.drop_flags()): each reopens
-- a conversation.
---@type table<string, duet.agents.FlagKind>
M.SIDE_FLAGS = {
  ["-r"] = "switch",
  ["--resume"] = "switch",
  ["--resume-id"] = "value",
  ["--resume-picker"] = "switch",
}

-- The user's flags that continue the most recent conversation, which a restart resumes by id
-- instead (`spec.resume`).
---@type table<string, duet.agents.FlagKind>
M.CONTINUE_FLAGS = { ["-r"] = "switch", ["--resume"] = "switch" }

---Build the command line, environment, files and mirrors for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "chat", "--v3", "--agent", M.AGENT_NAME })
  -- Their --agent names the agent duet's is based on (spec.config): Kiro takes one.
  local _, args = M.split_agent_arg(self.args or {})
  if spec.side then
    args = require("duet.agents").drop_flags(args, M.SIDE_FLAGS)
  elseif spec.resume then
    local agents = require("duet.agents")
    local kept = agents.drop_flags(args, M.CONTINUE_FLAGS)
    if #kept < #args then
      args = agents.insert_flags(kept, { "--resume-id", spec.resume })
    end
  end
  vim.list_extend(argv, args)
  local user_home = M.user_home(given_home(self.env))
  local session_home = vim.fs.joinpath(spec.run_dir, M.HOME_DIR)
  -- duet's KIRO_HOME wins over the user's, which is the mirror's source, and the marker says
  -- which home that is (M.user_home()).
  local env = vim.tbl_extend("force", {}, self.env or {}, { KIRO_HOME = session_home, [M.MARKER] = user_home })
  local files = {
    { path = vim.fs.joinpath(spec.run_dir, M.AGENT_FILE), content = json(M.agent_config(spec, user_home)) },
  }
  for _, skill in ipairs(spec.skills or {}) do
    files[#files + 1] = {
      path = vim.fs.joinpath(spec.run_dir, M.SKILLS_DIR, skill.name, "SKILL.md"),
      content = require("duet.agents").skill_file("kiro", M.SKILLS_DIR, skill),
    }
  end
  -- The session home first: its `agents/` is a real directory (duet's agent file is in it), so it
  -- is not linked, and the user's agents are linked in it.
  local mirrors = {
    { path = session_home, source = user_home },
    { path = vim.fs.joinpath(session_home, "agents"), source = vim.fs.joinpath(user_home, "agents") },
  }
  -- Kiro refuses a link for its session-relationships index (the directory or its `.lock`).
  local dirs = { vim.fs.joinpath(session_home, M.RELATIONSHIPS_DIR) }
  return { argv = argv, env = env, files = files, mirrors = mirrors, dirs = dirs }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  if not range then
    return path
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(path, range[1])
  end
  return ("%s (lines %d-%d)"):format(path, range[1], range[2])
end

---The TUI's state on its screen, in one read: ready while its input box is live (see
---duet.agents.kiro.screen); not ready while it starts up, shows a dialog (the folder trust, a
---permission request) or a picker, with the reason. `input` is the box's input rows as shown,
---without the `›` margin, "" for a placeholder (the box is empty). `busy` (a ready screen only)
---is whether the screen shows a turn running (duet.agents.kiro.screen.busy); nil when it can't
---tell.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.rule then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
end

-- The status event of each hook event the hook `status` runs on.
local EVENT_STATUS = {
  UserPromptSubmit = "busy",
  PermissionRequest = "needs_you",
  PostToolUse = "busy",
  Stop = "done",
}

---Whether a Stop's input lists a subagent that still runs (`running_jobs`): Kiro then resumes the
---main agent's turn once the subagent ends, and Stops again with none.
---@param payload table
---@return boolean
local function runs_subagent(payload)
  local jobs = payload.running_jobs
  if type(jobs) ~= "table" then
    return false
  end
  for _, job in ipairs(jobs) do
    if type(job) == "table" and job.kind == "subagent" then
      return true
    end
  end
  return false
end

---The status event in the input of a hook `status` (see M.hook_events): its `hook_event_name`.
---A Stop while a subagent still runs has none. Pure.
---@param payload any the hook's input
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local name = payload.hook_event_name
  if name == "Stop" and runs_subagent(payload) then
    return nil, "status: Stop with a subagent still running"
  end
  local event = EVENT_STATUS[name]
  if not event then
    return nil, ("status: no status for the hook event %s"):format(vim.inspect(name ~= vim.NIL and name or nil))
  end
  return event
end

---The session id in a payload of the hook `status`: `session_id` of a Stop, nil without one or for
---another event. Only Stop is the main agent's alone: a subagent runs the other hooks with its own
---`session_id`, and ends with SubagentStop. Pure.
---@param payload any the hook's input
---@return string|nil
function M:read_conversation(payload)
  if type(payload) ~= "table" or payload.hook_event_name ~= "Stop" then
    return nil
  end
  local id = payload.session_id
  if type(id) == "string" and id ~= "" then
    return id
  end
  return nil
end

---The version in what `kiro-cli --version` printed (`kiro-cli 3.10.2`): agents.parse_version()'s,
---after the prefix `kiro-cli `. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  return require("duet.agents").parse_version(output, VERSION_PREFIX)
end

---Say whether Kiro is signed in, from what `kiro-cli whoami` gave (3.10.2: `Logged in with
---<method>` then the account's email, exit 0). A non-zero exit, most likely not signed in but not
---only, is a warning that the sign-in could not be confirmed, with the exit code and stderr's first
---line. Shows the method only (letters, digits and spaces), never the account. Pure.
---@param result vim.SystemCompleted|string|nil what the command gave, why it could not run, or
---  nil when it did not answer in time
---@return duet.agents.AuthReport
function M.auth_report(result)
  local function unknown(detail)
    return { level = "info", message = "could not tell whether kiro-cli is signed in: " .. detail }
  end
  if result == nil or (type(result) == "table" and result.code == 124 and result.signal == 9) then
    return unknown("`kiro-cli whoami` did not answer in time")
  end
  if type(result) ~= "table" then
    return unknown(util.first_line(tostring(result)) or "the command failed")
  end
  if result.code ~= 0 then
    -- Never its stdout, which may name the account: stderr's first line.
    local detail = util.first_line(result.stderr)
    return {
      level = "warn",
      message = ("could not confirm the Kiro sign-in (`kiro-cli whoami` exited with %d%s)"):format(
        result.code,
        detail and (": " .. detail) or ""
      ),
      advice = { "Run `kiro-cli login`" },
    }
  end
  local method = (util.first_line(result.stdout) or ""):match("^Logged in with (.+)$")
  method = method and vim.trim(method)
  if method and (method == "" or method:find("[^%w ]")) then
    method = nil
  end
  return { level = "ok", message = "kiro-cli: signed in" .. (method and (" (" .. method .. ")") or "") }
end

---Report the CLI version: the whole `cmd` plus `--version`, with a short timeout, in the
---environment a session's agent gets (the editor's, with `env`); a version before M.MIN_VERSION
---is a warning, one before M.PERMISSION_VERSION a note (no needs you). Then whether Kiro is
---signed in (`cmd` plus `whoami`, M.auth_report()), the Kiro home a session mirrors, and the agent
---duet's is based on (M:read_config()), with its warnings, and a note when its hooks are in the V2
---format (duet adds none to them).
function M:health()
  self:health_cli()
  local home = M.user_home(given_home(self.env))
  if vim.uv.fs_stat(home) then
    vim.health.info(("sessions mirror your Kiro home %s"):format(home))
  else
    vim.health.info(("your Kiro home %s does not exist yet: sessions start with duet's agent only"):format(home))
  end
  local read_ok, config, warnings = pcall(self.read_agent, self)
  if not read_ok then
    vim.health.warn(util.error_line("kiro: cannot read your agent", config))
    return
  end
  for _, warning in ipairs(warnings or {}) do
    vim.health.warn(warning.full)
  end
  if config then
    vim.health.info(("sessions base duet's agent on your agent '%s' (%s)"):format(config.name, config.path))
    local hooks = config.agent.hooks
    if type(hooks) == "table" and next(hooks) ~= nil and not vim.islist(hooks) then
      vim.health.info(
        ("your agent '%s' has hooks in the V2 format: duet adds no status hooks to it"):format(config.name)
      )
    end
  else
    vim.health.info("sessions base duet's agent on Kiro's default agent")
  end
end

---The CLI's part of M:health(): its version, then, when it gave one, the sign-in.
function M:health_cli()
  local cli = require("duet.agents.probe").new(self)
  local probed = cli:version()
  if not probed.out then
    return
  end
  local version = M.parse_version(probed.out)
  if not version then
    vim.health.warn(probed.label .. " printed no version")
    return
  end
  vim.health.ok("kiro-cli version: " .. version)
  local parsed = vim.version.parse(version)
  if parsed and vim.version.lt(parsed, M.MIN_VERSION) then
    vim.health.warn(
      ("kiro-cli %s is older than %s: duet's agent file is in the V3 format"):format(version, M.MIN_VERSION),
      { "Update Kiro CLI (`kiro-cli update`)" }
    )
  elseif parsed and vim.version.lt(parsed, M.PERMISSION_VERSION) then
    vim.health.info(
      ("kiro-cli %s reports no needs you (its PermissionRequest hook is from %s)"):format(version, M.PERMISSION_VERSION)
    )
  end
  local report = M.auth_report(cli:run({ "whoami" }).result)
  vim.health[report.level](report.message, report.advice)
end

return M
