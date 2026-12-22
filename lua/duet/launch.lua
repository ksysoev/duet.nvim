---@brief Launch planning: what the core gives an adapter and what it does with the answer.
--- Builds the duet.LaunchSpec (optional parts only when the adapter's capabilities allow
--- them), asks the adapter for its duet.LaunchPlan, checks it, writes its files (mode 0600)
--- into a new run dir (mode 0700), with its empty `dirs`, then its mirrors' links
--- (duet.LaunchMirror), and adds `$NVIM`, `$DUET_SESSION`, `$DUET_LUA_DIR` and `$DUET_LOG_LEVEL`
--- to its env, which the agent's hooks inherit. The terminal spawns the plan.
--- M.options() gives what a session offers the agent: duet's MCP server (the bridge,
--- `nvim -l <bridge_dir>/mcp.lua`), the system prompt, the skills (M.register_skill()) and the
--- tool timeout, and what the adapter's `read_config` reads from the user's own files (the one
--- step of a launch that lets an adapter read files: its `launch` stays pure). M.bridge_dir() finds the bridge scripts: next to duet's Lua modules (a git
--- install), else on 'runtimepath' (a LuaRocks install, whose Lua modules live elsewhere).
--- M.hook_command() gives an adapter the command of a duet hook (`bridge/hook.lua`).
--- See |duet-agents| and |duet-launch|.

local M = {}

-- Optional spec fields and the capability each needs.
local SPEC_GATES = {
  mcp = "mcp",
  tool_timeout_ms = "mcp",
  system_prompt = "system_prompt",
  skills = "skills",
  fork = "fork",
  resume = "resume",
  read_only = "read_only",
}

-- The duet hooks a session may offer (`spec.hooks`) and the capability each needs. An offer of
-- another hook is left out.
local HOOK_GATES = {
  plan_review = "plan_hook",
  ask_user = "question_hook",
  status = "status",
  prompt_context = "prompt_hook",
}

-- How long the agent lets the hook `status` run, in seconds. It is async: an agent with background
-- hooks does not wait for it (Copilot runs it in the foreground, at most this long).
local STATUS_HOOK_TIMEOUT_S = 30

-- How long the agent lets the hook `prompt_context` run, in seconds. It is synchronous: the agent
-- waits for it before it takes the prompt.
local PROMPT_HOOK_TIMEOUT_S = 5

---Directory that holds every session's run dir.
---@return string
function M.run_root()
  return vim.fs.joinpath(vim.fn.stdpath("run") --[[@as string]], "duet")
end

---The parent's RPC address, starting a server if Neovim has none (e.g. `--headless`).
---@return string
function M.servername()
  if vim.v.servername == "" then
    vim.fn.serverstart()
  end
  return vim.v.servername
end

---Start the RPC server if needed, with an error message rather than a throw.
---@return string|nil address
---@return string|nil err
local function server()
  local ok, result = pcall(M.servername)
  if not ok then
    return nil, require("duet.util").error_line("launch: cannot start the RPC server", result)
  end
  return result
end

-- This file is <lua>/duet/launch.lua, and <lua> is <root>/lua in a git install. Made absolute
-- when the module loads: its source path can be relative (a relative 'runtimepath' entry), and a
-- later :cd would change it.
local this_file = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local lua_dir = vim.fs.dirname(vim.fs.dirname(this_file))
local root = vim.fs.dirname(lua_dir)

---The plugin's root directory, the parent of the directory of duet's Lua modules, absolute: in a
---git install, the one with `lua/` and `bridge/`.
---@return string
function M.plugin_root()
  return root
end

---The directory of duet's Lua modules, the one that holds `duet/launch.lua`, absolute: `<root>/lua`
---in a git install, the tree's `share/lua/5.1` in a LuaRocks install. The bridges get it as
---`$DUET_LUA_DIR`.
---@return string
function M.lua_dir()
  return lua_dir
end

---Whether `dir` has the bridge scripts: `mcp.lua`, `hook.lua` and `boot.lua`.
---@param dir string
---@return boolean
local function has_bridge(dir)
  for _, name in ipairs({ "mcp.lua", "hook.lua", "boot.lua" }) do
    if vim.fn.filereadable(vim.fs.joinpath(dir, name)) ~= 1 then
      return false
    end
  end
  return true
end

---The directory of the bridge scripts, absolute: `<root>/bridge` when it has them (`mcp.lua`,
---`hook.lua` and `boot.lua`: a git install; preferred, so it matches the loaded modules), else the `bridge/` of the first
---'runtimepath' entry that is duet's: one with `bridge/mcp.lua`, `bridge/hook.lua`,
---`bridge/boot.lua` and `plugin/duet.lua`, so another plugin's `bridge/mcp.lua` does not count
---(a LuaRocks install: the modules in `share/lua/5.1`, bridge/ in the rock's directory, which
---rocks.nvim links into `site/pack/luarocks/opt` and `:packadd`s), else nil.
---@return string|nil
function M.bridge_dir()
  local beside = vim.fs.joinpath(root, "bridge")
  if has_bridge(beside) then
    return beside
  end
  for _, found in ipairs(vim.api.nvim_get_runtime_file("bridge/mcp.lua", true)) do
    local dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(found, ":p")))
    local plugin = vim.fs.dirname(dir)
    if has_bridge(dir) and vim.fn.filereadable(vim.fs.joinpath(plugin, "plugin", "duet.lua")) == 1 then
      return dir
    end
  end
  return nil
end

---The bridge's script, `<bridge_dir>/mcp.lua`, or nil when there is no bridge (M.bridge_dir()).
---@return string|nil
function M.bridge_path()
  local dir = M.bridge_dir()
  return dir and vim.fs.joinpath(dir, "mcp.lua")
end

---The command that starts duet's MCP server, the bridge: this Neovim as a Lua interpreter. Nil
---when there is no bridge.
---@return string[]|nil
function M.bridge_command()
  local path = M.bridge_path()
  return path and { vim.v.progpath, "-l", path }
end

---The log level of the bridges a session of `agent` starts. A `DUET_LOG_LEVEL` in the user's
---`agents.<name>.env` is meant for the bridges too: it wins over the editor's level.
---@param agent duet.Agent
---@return string
local function bridge_log_level(agent)
  return (agent.env or {}).DUET_LOG_LEVEL or require("duet.log").level_name()
end

-- How long M.agent_version() waits for the agent's CLI to say its version, in milliseconds.
M.VERSION_TIMEOUT_MS = 1000

-- How long a probe that missed M.VERSION_TIMEOUT_MS may go on in the background before it is
-- killed and its key kept as no version, in milliseconds.
M.VERSION_LATE_TIMEOUT_MS = 10000

---What M.agent_version() knows for one key: the version once the probe said it, the reason
---there is none once it failed, or neither while the probe still runs (`proc`).
---@class duet.launch.VersionEntry
---@field ident string the agent's command, version arguments and env (M.version_misses())
---@field cwd string the root the probe runs in
---@field version? string what it printed, trimmed
---@field reason? string why there is no version: "exit 3", "printed nothing", …
---@field proc? vim.SystemObj the probe, while it runs in the background (cleared when it exits)
---@field killed? boolean the bound killed it: whatever it gives then is no answer, unless it printed
---  its version and exited cleanly before (a child of a wrapper held its output open)

-- What each agent CLI said for its version (M.agent_version()), by its command, version
-- arguments, env and directory.
---@type table<string, duet.launch.VersionEntry>
local versions = {}

-- Whether the VimLeavePre autocmd that kills the probes still running is set.
local leave_set = false

---The cache's identity of `agent`'s probe, without the root: its command, version arguments
---and env.
---@param agent duet.Agent
---@return string
local function version_ident(agent)
  return vim.inspect({ agent.cmd, agent.version_args, agent.env or {} })
end

---Kill a probe and every process it started: it runs in a process group of its own (`detach`),
---so a wrapper that runs the CLI without exec (an npm or version manager shim) leaves no child,
---which would also hold its output open and the probe's exit with it. The cost of its own session:
---no SIGHUP reaches it when the terminal goes, so an editor that dies without VimLeavePre (a
---crash, SIGKILL) leaves a probe that never exits running.
---@param proc vim.SystemObj
local function kill_probe(proc)
  if not vim.uv.kill(-proc.pid, "sigkill") then
    pcall(proc.kill, proc, "sigkill")
  end
end

---Kill each probe still running when the editor exits, so none outlives it.
local function kill_probes_on_leave()
  if leave_set then
    return
  end
  leave_set = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("duet.launch.version", { clear = true }),
    callback = function()
      for _, entry in pairs(versions) do
        if entry.proc then
          kill_probe(entry.proc)
        end
      end
    end,
  })
end

---Store what a probe gave in `entry`, once: a later call (the scheduled one after the session
---start stored it, or the exit of a probe the bound killed) changes nothing.
---@param entry duet.launch.VersionEntry
---@param result vim.SystemCompleted|nil the probe's result; nil when the bound killed it and it
---  gave none in a grace period
---@param argv string[] the probe's command, for the log
local function settle(entry, result, argv)
  if entry.version or entry.reason then
    return
  end
  entry.proc = nil
  local out = ""
  if result and result.code == 0 and result.signal == 0 then
    out = vim.trim(result.stdout or "")
  end
  if out ~= "" then
    entry.version = out
    return
  end
  if not result or entry.killed then
    entry.reason = ("no answer in %g s"):format(M.VERSION_LATE_TIMEOUT_MS / 1000)
  elseif result.code ~= 0 then
    entry.reason = ("exit %d"):format(result.code)
  elseif result.signal ~= 0 then
    entry.reason = ("killed by signal %d"):format(result.signal)
  else
    entry.reason = "printed nothing"
  end
  require("duet.log").debug("launch: no version from %s: %s", table.concat(argv, " "), entry.reason)
end

---What `agent.cmd` plus the adapter's `version_args` prints, trimmed (e.g. Claude Code's
---"2.1.337 (Claude Code)"), for `spec.version`; nil for an adapter without `version_args`, and
---when the command fails or prints nothing. It runs in `cwd`, the session's root, as the agent
---does (a version manager's shim may pick the CLI by directory), at most once per editor for a
---command, its version arguments, `agent.env` and `cwd` (the user's `args` are left out: they
---don't change the version), before the first session there starts, which waits for it at most
---M.VERSION_TIMEOUT_MS. A probe that takes longer is not killed then: that session goes without
---the version, and the probe goes on in the background, so a later session for the key gets its
---late answer without waiting (while it runs, a start neither waits nor asks again). A failure,
---early or late, or no exit within M.VERSION_LATE_TIMEOUT_MS (killed then), is kept as no
---version until Neovim exits, as an answer is; M.version_misses() lists them.
---@param agent duet.Agent
---@param cwd string the session's root
---@return string|nil version
function M.agent_version(agent, cwd)
  local version_args = agent.version_args
  if type(version_args) ~= "table" then
    return nil
  end
  local ident = version_ident(agent)
  local key = vim.inspect({ ident, cwd })
  local entry = versions[key]
  if entry then
    return entry.version
  end
  entry = { ident = ident, cwd = cwd }
  versions[key] = entry
  local argv = vim.list_extend(vim.deepcopy(agent.cmd), vim.deepcopy(version_args))
  -- The probe's result, set by its exit callback (a fast event), which ends the wait below; the
  -- entry itself is settled on the main loop.
  local exited
  local opts = { text = true, env = agent.env, cwd = cwd, detach = true }
  local ok, proc = pcall(vim.system, argv, opts, function(result)
    exited = result
    -- Reaped: nothing may signal its pid (or group) any more.
    entry.proc = nil
    vim.schedule(function()
      settle(entry, result, argv)
    end)
  end)
  if not ok then
    entry.reason = "could not run: " .. tostring(proc)
    require("duet.log").debug("launch: no version from %s: %s", table.concat(argv, " "), entry.reason)
    return nil
  end
  entry.proc = proc
  -- The session start waits once, at most M.VERSION_TIMEOUT_MS, running fast events only (as
  -- SystemObj:wait() does), and never kills the probe. A synchronous wait for a subprocess: one
  -- of the exceptions of AGENTS.md's "Don't block the editor".
  vim.wait(M.VERSION_TIMEOUT_MS, function() -- convention-ok: sync-wait: once per agent and root, 1 s at most
    return exited ~= nil
  end, nil, true)
  if exited then
    settle(entry, exited, argv)
    return entry.version
  end
  require("duet.log").debug("launch: no version from %s in time, still asking", table.concat(argv, " "))
  kill_probes_on_leave()
  vim.defer_fn(function()
    if exited then
      -- It exited just before the bound; its scheduled settle has not run yet.
      settle(entry, exited, argv)
    elseif entry.proc then
      -- Killing its group closes the output a wrapper's child held, so its exit callback settles
      -- it (with the version it printed before, if it exited cleanly); a probe that still gives
      -- nothing is settled a second later.
      entry.killed = true
      kill_probe(entry.proc)
      vim.defer_fn(function()
        settle(entry, nil, argv)
      end, 1000)
    end
  end, M.VERSION_LATE_TIMEOUT_MS)
  return nil
end

---@class duet.launch.VersionMiss
---@field cwd string the root a session started in
---@field reason string why there is no version there: "still answering after 1 s", "exit 3", …
---@field pending boolean whether the probe still runs: its answer comes to the next session

---The roots where M.agent_version() holds no version for `agent` (its command, version
---arguments and env), each with the reason, sorted by root: for `:checkhealth duet`.
---@param agent duet.Agent
---@return duet.launch.VersionMiss[]
function M.version_misses(agent)
  if type(agent.version_args) ~= "table" then
    return {}
  end
  local ident = version_ident(agent)
  local misses = {}
  for _, entry in pairs(versions) do
    if entry.ident == ident and not entry.version then
      local reason = entry.reason or ("still answering after %g s"):format(M.VERSION_TIMEOUT_MS / 1000)
      misses[#misses + 1] = { cwd = entry.cwd, reason = reason, pending = entry.reason == nil }
    end
  end
  table.sort(misses, function(a, b)
    return a.cwd < b.cwd
  end)
  return misses
end

---What the adapter's `read_config(cwd)` reads from the user's files, for `spec.config`; nil
---without one. Each warning it gives (a string; others are ignored) is notified, one line each,
---and logged at debug (the adapter logs its own detail); a throw is notified as one warning and
---logged at warn, and gives no config.
---@param agent duet.Agent
---@param cwd string the session's root
---@return any
local function read_config(agent, cwd)
  if type(agent.read_config) ~= "function" then
    return nil
  end
  local log, util = require("duet.log"), require("duet.util")
  local ok, config, warnings = pcall(agent.read_config, agent, cwd)
  if not ok then
    local msg = util.error_line(("%s: cannot read your config"):format(agent.name), config)
    log.warn("launch: %s", msg)
    util.notify(msg, vim.log.levels.WARN)
    return nil
  end
  for _, warning in ipairs(type(warnings) == "table" and warnings or {}) do
    if type(warning) == "string" then
      -- One line: a multi-line notification waits for the hit-enter prompt.
      local msg = vim.trim((warning:gsub("%s*\n%s*", " ")))
      log.debug("launch: %s", msg)
      util.notify(msg, vim.log.levels.WARN)
    end
  end
  return config
end

---The hook bridge's script, `<bridge_dir>/hook.lua`; `<root>/bridge/hook.lua` when there is no
---bridge (M.options() then offers no hooks).
---@return string
function M.hook_path()
  return vim.fs.joinpath(M.bridge_dir() or vim.fs.joinpath(root, "bridge"), "hook.lua")
end

---The command an adapter configures for the agent's hook `name`: this Neovim as a Lua
---interpreter, running the hook bridge, which submits the hook's payload (stdin) to the
---broker's hook `name`, writes its stdout and exits with its code. It reaches the editor
---through `$NVIM` and `$DUET_SESSION`, which the agent's env has (M.prepare), with
---`$DUET_LOG_LEVEL` and `$DUET_LUA_DIR`, and its hooks inherit.
---@param name string a hook registered with duet.broker.register_hook()
---@return string[]
function M.hook_command(name)
  vim.validate("name", name, "string")
  return { vim.v.progpath, "-l", M.hook_path(), name }
end

-- Parts of the built-in system prompt, in the order they were first registered.
---@type { name: string, text: string|fun(agent?: duet.Agent, hooks?: string[]): string|nil }[]
local prompt_parts = {}

---Whether `agent` runs duet's hook `name` when offered: its capability allows it, the adapter
---gives it an event, and its `hook_off` gives no reason against it, for the CLI's `version`.
---@param agent duet.Agent
---@param name string
---@param version? string what the agent's CLI printed for `version_args` (M.agent_version())
---@return boolean
local function runs_hook(agent, name, version)
  local cap = HOOK_GATES[name]
  if not cap or not (agent.capabilities or {})[cap] then
    return false
  end
  local events = (agent.hook_events or {})[name] or {}
  return #events > 0 and not require("duet.agents").hook_off(agent, name, version)
end

---Add a part to the built-in system prompt, or replace the part with the same name (it keeps
---its place). Parts are joined with a blank line, in the order they were first registered.
---A function is called when a session starts, with the session's agent (the adapter) and the
---names of duet's hooks it runs (both nil when M.system_prompt() is called without them); a nil
---or empty result (or an error, logged) leaves its part out.
---@param name string
---@param text string|fun(agent?: duet.Agent, hooks?: string[]): string|nil
function M.register_system_prompt(name, text)
  vim.validate("name", name, "string")
  vim.validate("text", text, { "string", "function" })
  for _, part in ipairs(prompt_parts) do
    if part.name == name then
      part.text = text
      return
    end
  end
  prompt_parts[#prompt_parts + 1] = { name = name, text = text }
end

---The system prompt a session starts with: the `system_prompt` option when it is a string,
---none when it is `false` or "", else the registered parts joined with a blank line (nil if
---none). A function part is called with `agent` and `hooks`.
---@param agent? duet.Agent the session's agent
---@param hooks? string[] the names of duet's hooks the session's agent runs
---@return string|nil
function M.system_prompt(agent, hooks)
  local option = require("duet.config").get().system_prompt
  if option == false or option == "" then
    return nil
  elseif type(option) == "string" then
    return option
  end
  local texts = {}
  for _, part in ipairs(prompt_parts) do
    local text = part.text ---@type unknown a function part may give anything: checked below
    if type(text) == "function" then
      local ok, result = pcall(text, agent, hooks)
      if not ok then
        require("duet.log").error("launch: system prompt part %s failed: %s", part.name, result)
        result = nil
      end
      text = result
    end
    if type(text) == "string" and text ~= "" then
      texts[#texts + 1] = text
    elseif text ~= nil and type(text) ~= "string" then
      require("duet.log").warn("launch: system prompt part %s gave a %s, not a string: left out", part.name, type(text))
    end
  end
  if #texts == 0 then
    return nil
  end
  return table.concat(texts, "\n\n")
end

-- The skills given to an agent, in the order they were first registered.
---@type { name: string, description: string, content: string|fun(): string|nil }[]
local skills = {}

-- A skill's name, as the Agent Skills format names skills (and their directories): words of
-- lowercase letters and digits joined by single `-`.
local SKILL_NAME = "^[a-z0-9]+$"

---Whether `name` is a skill's name: 1 to 64 bytes, words of `a-z` and `0-9` joined by single `-`.
---@param name any
---@return boolean
local function is_skill_name(name)
  return type(name) == "string"
    and #name <= 64
    and vim.iter(vim.split(name, "-", { plain = true })):all(function(word)
      return word:match(SKILL_NAME) ~= nil
    end)
end

---Add a skill that an agent with `capabilities.skills` gets in each session (`spec.skills`), or
---replace the skill with the same name (it keeps its place). `name` is 1 to 64 bytes: words of
---lowercase letters and digits joined by single `-`; `description` says when the agent should use it (agents
---pick a skill by it). A function `content` is called when a session starts; a nil or empty
---result (or an error, logged) leaves the skill out. Throws on a malformed skill: a programmer
---error.
---@param name string
---@param skill { description: string, content: string|fun(): string|nil }
function M.register_skill(name, skill)
  vim.validate("name", name, is_skill_name, "1 to 64 bytes: words of a-z and 0-9 joined by single -")
  vim.validate("skill", skill, "table")
  vim.validate("skill.description", skill.description, function(v)
    return type(v) == "string" and vim.trim(v) ~= ""
  end, "non-blank string")
  vim.validate("skill.content", skill.content, { "string", "function" })
  local entry = { name = name, description = skill.description, content = skill.content }
  for i, existing in ipairs(skills) do
    if existing.name == name then
      skills[i] = entry
      return
    end
  end
  skills[#skills + 1] = entry
end

---The skills a session gives its agent: none (nil) when the `skills` option is false, else the
---registered skills whose content is not empty, in order (nil if none).
---@return duet.LaunchSkill[]|nil
function M.skills()
  if not require("duet.config").get().skills then
    return nil
  end
  local out = {}
  for _, skill in ipairs(skills) do
    local content = skill.content ---@type unknown a function may give anything: checked below
    if type(content) == "function" then
      local ok, result = pcall(content)
      if not ok then
        require("duet.log").error("launch: skill %s failed: %s", skill.name, result)
        result = nil
      end
      content = result
    end
    if type(content) == "string" and content ~= "" then
      out[#out + 1] = { name = skill.name, description = skill.description, content = content }
    elseif content ~= nil and type(content) ~= "string" then
      require("duet.log").warn("launch: skill %s gave a %s, not a string: left out", skill.name, type(content))
    end
  end
  if #out == 0 then
    return nil
  end
  return out
end

---What a session offers its agent, read from the config now: duet's MCP server (the bridge,
---with the editor's socket, the session id and the editor's log level in its env), the plan
---review hook (an entry of `hooks` named `plan_review`: the hook bridge's command and
---`plan.timeout`, while `plan.enabled`), the question hook (`ask_user`: the hook bridge's command and
---`ask.timeout`, while `ask.enabled`), the status hook (`status`, async: an agent with background
---hooks does not wait for it, Copilot runs it in the foreground, at most its timeout; see
---|duet-status|), the prompt hook (`prompt_context`, synchronous, after `status`, while
---`placeholders.enabled`; see |duet-context-typed|), the system prompt, the skills, the tool timeout and the agent's version
---(M.agent_version(); none without a bridge: no hooks need it), and what the adapter's
---`read_config` reads from the user's files (`config`; its warnings notified, one each, with or
---without a bridge). M.spec() keeps the parts
---the adapter's capabilities allow; the system prompt and the skills (whose parts may be
---functions) are only built for an agent with `capabilities.system_prompt`, and with both
---`capabilities.skills` and `capabilities.mcp` (duet's skills call duet's tools). The bridge's
---env also has `$DUET_LUA_DIR` (M.lua_dir()), where it finds duet's modules.
---With no bridge found (M.bridge_dir()), it says so in a notification and the log, and offers
---no MCP server, hooks or skills, and of the system prompt only the `system_prompt` option's
---string (no registered part: they describe duet's tools): the agent still starts.
---@param agent duet.Agent
---@param session_id string
---@param cwd string
---@param hooks_off? string[] names of hooks not to offer (a side session's; see duet.terminal.start_side())
---@return duet.LaunchOpts|nil opts
---@return string|nil err the RPC server cannot start
function M.options(agent, session_id, cwd, hooks_off)
  local address, err = server()
  if not address then
    return nil, err
  end
  local caps = agent.capabilities or {}
  local log = require("duet.log")
  local config = require("duet.config").get()
  -- Found once, so the MCP server and the hooks come from the same bridge.
  local dir = M.bridge_dir()
  if not dir then
    local msg = "the MCP bridge (bridge/mcp.lua) is neither next to duet's Lua modules nor on 'runtimepath': "
      .. "the agent starts without duet's tools and hooks (see :checkhealth duet)"
    log.warn("launch: %s", msg)
    require("duet.util").notify(msg, vim.log.levels.WARN)
    local prompt = config.system_prompt
    return {
      cwd = cwd,
      session_id = session_id,
      system_prompt = caps.system_prompt and type(prompt) == "string" and prompt ~= "" and prompt or nil,
      tool_timeout_ms = config.tool_timeout_ms,
      config = read_config(agent, cwd),
    }
  end
  local level = bridge_log_level(agent)
  ---@type duet.HookOffer[]
  local hooks = {}
  local hook_script = vim.fs.joinpath(dir, "hook.lua")
  if config.plan.enabled then
    local hook = { vim.v.progpath, "-l", hook_script, "plan_review" }
    hooks[#hooks + 1] = { name = "plan_review", command = hook, timeout_s = config.plan.timeout }
  end
  if config.ask.enabled then
    local hook = { vim.v.progpath, "-l", hook_script, "ask_user" }
    hooks[#hooks + 1] = { name = "ask_user", command = hook, timeout_s = config.ask.timeout }
  end
  hooks[#hooks + 1] = {
    name = "status",
    command = { vim.v.progpath, "-l", hook_script, "status" },
    timeout_s = STATUS_HOOK_TIMEOUT_S,
    async = true,
  }
  if config.placeholders.enabled then
    hooks[#hooks + 1] = {
      name = "prompt_context",
      command = { vim.v.progpath, "-l", hook_script, "prompt_context" },
      timeout_s = PROMPT_HOOK_TIMEOUT_S,
    }
  end
  hooks = vim.tbl_filter(function(hook)
    return not vim.list_contains(hooks_off or {}, hook.name)
  end, hooks)
  -- The hooks the agent will run, for the parts of the system prompt that depend on them.
  local version = M.agent_version(agent, cwd)
  local runs = vim
    .iter(hooks)
    :filter(function(hook)
      return runs_hook(agent, hook.name, version)
    end)
    :map(function(hook)
      return hook.name
    end)
    :totable()
  return {
    cwd = cwd,
    session_id = session_id,
    mcp = {
      name = "duet",
      command = { vim.v.progpath, "-l", vim.fs.joinpath(dir, "mcp.lua") },
      env = { NVIM = address, DUET_SESSION = session_id, DUET_LOG_LEVEL = level, DUET_LUA_DIR = lua_dir },
    },
    hooks = hooks,
    system_prompt = caps.system_prompt and M.system_prompt(agent, runs) or nil,
    -- duet's skills tell the agent to call duet's tools: none for an agent without them.
    skills = caps.skills and caps.mcp and M.skills() or nil,
    tool_timeout_ms = config.tool_timeout_ms,
    version = version,
    config = read_config(agent, cwd),
  }
end

-- Segments of an argument or variable name (split on `-`, `_` and `.`, any case) that make
-- redact() hide its value. A segment that ends in "key" or "token" does too (apikey).
local SECRET_SEGMENTS = {
  key = true,
  token = true,
  secret = true,
  password = true,
  passwd = true,
  auth = true,
  authorization = true,
  credential = true,
  credentials = true,
}
-- Longer words are cut by redact(), e.g. the system prompt.
local MAX_WORD = 200
local REDACTED = "<redacted>"

---Whether a flag or variable name looks like it names a secret: one of its segments is in
---SECRET_SEGMENTS or ends in "key" or "token", and it does not start with a "no" segment
---(`--no-auth` turns something off; it takes no secret).
---@param name string
---@return boolean
local function is_secret(name)
  local segments = {}
  for segment in name:lower():gmatch("[^%-_.]+") do
    segments[#segments + 1] = segment
  end
  if segments[1] == "no" then
    return false
  end
  for _, segment in ipairs(segments) do
    if SECRET_SEGMENTS[segment] or vim.endswith(segment, "key") or vim.endswith(segment, "token") then
      return true
    end
  end
  return false
end

---Whether `word` has a secret-like name right before a `:` or `=`, as in a header
---(`Authorization: Bearer x`) or JSON (`{"GITHUB_TOKEN":"x"}`): a name of letters, digits,
---`_` and `-`, then maybe a `"` and spaces.
---@param word string
---@return boolean
local function has_secret_field(word)
  for name in word:gmatch('([%w_%-]+)"?%s*[:=]') do
    if is_secret(name) then
      return true
    end
  end
  return false
end

---The first `n` bytes of `text` or fewer, so that a UTF-8 character is never split.
---@param text string
---@param n integer
---@return string
local function cut(text, n)
  -- A continuation byte (0x80 to 0xBF) after the cut means it splits a character.
  while n > 0 and (text:byte(n + 1) or 0) >= 0x80 and (text:byte(n + 1) or 0) < 0xC0 do
    n = n - 1
  end
  return text:sub(1, n)
end

---A command line to show: values that look secret hidden, long words cut. Pure. Which names
---look secret: see is_secret(). Hidden: the word after a flag (`-x`, `--name`) with such a
---name, unless that word is a long flag (`--name`; a value may start with a single `-`); the
---value of a `--name=value` or `NAME=value` word with such a name; and any other word with
---such a name right before a `:` or `=` (a header, JSON), as a whole. A word longer than 200 bytes is cut to its first 60 or so (whole characters),
---with its length.
---@param argv string[]
---@return string[]
function M.redact(argv)
  local out = {}
  local hide_next = false
  for _, word in ipairs(argv) do
    local shown = word
    local name = word:match("^(%-*[%w_][%w_.-]*)=")
    local is_flag = word:match("^%-") ~= nil
    if hide_next and not word:match("^%-%-") then
      shown = REDACTED
      hide_next = false
    else
      hide_next = false
      if name and is_secret(name) then
        shown = name .. "=" .. REDACTED
      elseif not name and is_flag and is_secret(word) then
        hide_next = true
      elseif has_secret_field(word) then
        shown = REDACTED
      end
    end
    if #shown > MAX_WORD then
      shown = ("%s… (%d bytes)"):format(cut(shown, 60), #shown)
    end
    out[#out + 1] = shown
  end
  return out
end

---Whether `path` is strictly inside `dir`.
---@param path string
---@param dir string
---@return boolean
local function is_inside(path, dir)
  local rel, inside = require("duet.util").relpath(path, dir)
  return inside and rel ~= "."
end

---@class duet.LaunchOpts
---@field cwd string working directory of the agent
---@field session_id string duet session id, also the name of its run dir
---@field mcp? { name: string, command: string[], env: table<string, string> }
---@field hooks? duet.HookOffer[] the duet hooks offered, in order
---@field system_prompt? string
---@field skills? duet.LaunchSkill[]
---@field tool_timeout_ms? integer
---@field fork? string the conversation a side session starts with a copy of (duet.terminal.start_side())
---@field resume? string the conversation a restart resumes in place of the user's continue flag
---  (duet.Session:restart())
---@field read_only? boolean a side session's agent must not change files
---@field side? boolean a side session (duet.terminal.start_side()), for every agent
---@field version? string what the agent's CLI says its version is (M.agent_version())
---@field config? any what the adapter's `read_config` read (read_config())

---Build the launch spec for `agent`. Pure. Optional parts in `opts` are kept only when the
---adapter's capabilities allow them: `mcp` and `tool_timeout_ms` need `mcp`, the hook
---`plan_review` needs `plan_hook`, the hook `ask_user` needs `question_hook`, the hook `status` needs `status`, the hook `prompt_context` needs `prompt_hook`, `system_prompt` needs `system_prompt`, `skills` needs
---`skills`, `fork` needs `fork`, `resume` needs `resume`, `read_only` needs `read_only`, `side` nothing (it is information, not a demand), `version` an adapter with `version_args`, `config` one with `read_config`. Each offered hook the agent may run becomes one entry of `spec.hooks` per event of
---the adapter's `hook_events[name]` (none: no entry), in the order of the offers, then of the
---events; `spec.hooks` is nil when it has none. A hook the adapter's `hook_off` says this agent
---cannot run (e.g. the user's `args` override what it needs, or its `version`) is left out.
---@param agent duet.Agent
---@param opts duet.LaunchOpts
---@return duet.LaunchSpec
function M.spec(agent, opts)
  local caps = agent.capabilities or {}
  ---@type duet.LaunchSpec
  local spec = {
    cwd = opts.cwd,
    session_id = opts.session_id,
    run_dir = vim.fs.joinpath(M.run_root(), opts.session_id),
  }
  for field, cap in pairs(SPEC_GATES) do
    if opts[field] ~= nil and caps[cap] then
      spec[field] = opts[field]
    end
  end
  -- Ungated: an adapter that cannot act on it starts as it would anyway.
  spec.side = opts.side
  if opts.version ~= nil and agent.version_args ~= nil then
    spec.version = opts.version
  end
  if opts.config ~= nil and agent.read_config ~= nil then
    spec.config = opts.config
  end
  ---@type duet.HookSpec[]
  local hooks = {}
  local events_of = agent.hook_events or {}
  for _, offer in ipairs(opts.hooks or {}) do
    if runs_hook(agent, offer.name, spec.version) then
      for _, ev in ipairs(events_of[offer.name] or {}) do
        hooks[#hooks + 1] = {
          name = offer.name,
          event = ev.event,
          matcher = ev.matcher,
          command = vim.deepcopy(offer.command),
          timeout_s = offer.timeout_s,
          async = offer.async,
        }
      end
    end
  end
  if #hooks > 0 then
    spec.hooks = hooks
  end
  return spec
end

---Check a plan's files, mirrors and dirs (see M.check). Pure.
---@param plan table
---@param run_dir string
---@return string|nil err
local function check_paths(plan, run_dir)
  if plan.files ~= nil and type(plan.files) ~= "table" then
    return "launch: plan files must be a list"
  end
  for _, file in ipairs(plan.files or {}) do
    if type(file) ~= "table" or type(file.path) ~= "string" or type(file.content) ~= "string" then
      return "launch: plan has a malformed file entry"
    end
    if not is_inside(file.path, run_dir) then
      return ("launch: file '%s' is outside the run dir %s"):format(file.path, run_dir)
    end
  end
  if plan.mirrors ~= nil and type(plan.mirrors) ~= "table" then
    return "launch: plan mirrors must be a list"
  end
  for _, mirror in ipairs(plan.mirrors or {}) do
    if type(mirror) ~= "table" or type(mirror.path) ~= "string" or type(mirror.source) ~= "string" then
      return "launch: plan has a malformed mirror entry"
    end
    if not is_inside(mirror.path, run_dir) then
      return ("launch: mirror '%s' is outside the run dir %s"):format(mirror.path, run_dir)
    end
    if not vim.startswith(mirror.source, "/") then
      return ("launch: mirror source '%s' is not an absolute path"):format(mirror.source)
    end
  end
  if plan.dirs ~= nil and type(plan.dirs) ~= "table" then
    return "launch: plan dirs must be a list"
  end
  for _, dir in ipairs(plan.dirs or {}) do
    if type(dir) ~= "string" then
      return "launch: plan has a malformed dir entry"
    end
    if not is_inside(dir, run_dir) then
      return ("launch: dir '%s' is outside the run dir %s"):format(dir, run_dir)
    end
  end
  return nil
end

---Check an adapter's launch plan. Pure. Every file, mirror and dir's `path` must be strictly
---inside `run_dir`, a mirror's `source` an absolute path, and `skills_off` and `fork_off` non-empty
---strings.
---@param plan any what the adapter's `launch` returned
---@param run_dir string
---@return duet.LaunchPlan|nil plan a new plan, with `env`, `files`, `mirrors` and `dirs` defaulting
---  to `{}`
---@return string|nil err
function M.check(plan, run_dir)
  if type(plan) ~= "table" then
    return nil, "launch: adapter returned no launch plan"
  end
  if type(plan.argv) ~= "table" or #plan.argv == 0 then
    return nil, "launch: plan has an empty argv"
  end
  for _, word in ipairs(plan.argv) do
    if type(word) ~= "string" then
      return nil, "launch: plan argv must be strings"
    end
  end
  if plan.env ~= nil and type(plan.env) ~= "table" then
    return nil, "launch: plan env must be a table"
  end
  for name, value in pairs(plan.env or {}) do
    if type(name) ~= "string" or (type(value) ~= "string" and value ~= vim.NIL) then
      return nil, "launch: plan env must map names to strings or vim.NIL"
    end
  end
  local paths_err = check_paths(plan, run_dir)
  if paths_err then
    return nil, paths_err
  end
  if plan.skills_off ~= nil and (type(plan.skills_off) ~= "string" or plan.skills_off == "") then
    return nil, "launch: plan skills_off must be a string"
  end
  if plan.fork_off ~= nil and (type(plan.fork_off) ~= "string" or plan.fork_off == "") then
    return nil, "launch: plan fork_off must be a string"
  end
  return {
    argv = vim.list_extend({}, plan.argv),
    env = vim.tbl_extend("force", {}, plan.env or {}),
    files = vim.list_extend({}, plan.files or {}),
    mirrors = vim.list_extend({}, plan.mirrors or {}),
    dirs = vim.list_extend({}, plan.dirs or {}),
    skills_off = plan.skills_off,
    fork_off = plan.fork_off,
  }
end

-- The editor's variables that a terminal job does not inherit: Neovim drops them, or sets its
-- own (TERM for the pty, NVIM), unless the job's `env` gives them.
local NOT_INHERITED = {
  "COLORFGBG",
  "COLORTERM",
  "COLUMNS",
  "LINES",
  "NVIM",
  "TERM",
  "TERMCAP",
  "VIM",
  "VIMRUNTIME",
}

---The `env` and `clear_env` options of `jobstart()` for a plan's `env`. `jobstart()` passes
---`vim.NIL` on as the text "v:null", so a plan that unsets a variable the editor has gets the
---environment the job would inherit (`environ` without NOT_INHERITED, which Neovim sets or
---drops itself, and `COLORTERM=truecolor` with `truecolor`, as Neovim sets it with
---'termguicolors' only when it does not clear the env) without the unset variables and with
---the others set, and `clear_env`. Pure.
---@param env table<string, string|vim.NIL> a checked plan's env
---@param environ table<string, string> the editor's environment (`vim.fn.environ()`)
---@param truecolor? boolean the editor's 'termguicolors'
---@return table<string, string> env
---@return boolean clear_env
function M.job_env(env, environ, truecolor)
  local set, unset = {}, false
  for name, value in pairs(env) do
    if value ~= vim.NIL then
      set[name] = value
    elseif environ[name] ~= nil then
      unset = true
    end
  end
  if not unset then
    return set, false
  end
  local full = vim.tbl_extend("force", {}, environ)
  for _, name in ipairs(NOT_INHERITED) do
    full[name] = nil
  end
  if truecolor then
    full.COLORTERM = "truecolor"
  end
  for name, value in pairs(env) do
    full[name] = value ~= vim.NIL and value or nil
  end
  return full, true
end

---Link each entry of `mirror.source` in `mirror.path`, except a name `mirror.path` already holds
---(lstat: a link there counts too, and is never followed). A missing source, or one that is not a
---directory, links nothing.
---@param mirror duet.LaunchMirror
---@return boolean|nil ok
---@return string|nil err
local function link_mirror(mirror)
  local iter, scan_err, scan_code = vim.uv.fs_scandir(mirror.source)
  if not iter then
    if scan_code == "ENOENT" or scan_code == "ENOTDIR" then
      return true
    end
    return nil, ("launch: cannot link %s: %s"):format(mirror.source, scan_err)
  end
  while true do
    local name, next_err = vim.uv.fs_scandir_next(iter)
    if not name then
      if next_err then
        return nil, ("launch: cannot link %s: %s"):format(mirror.source, next_err)
      end
      break
    end
    local link = vim.fs.joinpath(mirror.path, name)
    if not vim.uv.fs_lstat(link) then
      local target = vim.fs.joinpath(mirror.source, name)
      local ok, err = vim.uv.fs_symlink(target, link)
      if not ok then
        return nil, ("launch: cannot link %s to %s: %s"):format(link, target, err)
      end
    end
  end
  return true
end

---Write `files` with mode 0600 into a new run dir (mode 0700), then make the `mirrors`' links.
---The order keeps every write inside the run dir: first the directories (the run dir, each
---mirror's, then the `dirs`, mode 0700; a mirror links nothing over one), then the files (and
---their directories), and only then the links, each where no name is yet (duet.LaunchMirror). A short write fails like a write error. On failure,
---a run dir this call created is removed again (its links, never what they point to).
---@param run_dir string
---@param files duet.LaunchFile[] checked by check()
---@param mirrors? duet.LaunchMirror[] checked by check()
---@param dirs? string[] checked by check()
---@return boolean|nil ok
---@return string|nil err
function M.write(run_dir, files, mirrors, dirs)
  local existed = vim.uv.fs_stat(run_dir) ~= nil
  local made, mkdir_err = require("duet.util").mkdir_private(run_dir)
  if not made then
    return nil, ("launch: cannot create run dir %s: %s"):format(run_dir, mkdir_err)
  end
  local function fail(msg)
    if not existed then
      vim.fn.delete(run_dir, "rf")
    end
    return nil, msg
  end
  for _, mirror in ipairs(mirrors or {}) do
    local dir_ok, dir_err = require("duet.util").mkdir_private(mirror.path)
    if not dir_ok then
      return fail(("launch: cannot create %s: %s"):format(mirror.path, dir_err))
    end
  end
  for _, dir in ipairs(dirs or {}) do
    local dir_ok, dir_err = require("duet.util").mkdir_private(dir)
    if not dir_ok then
      return fail(("launch: cannot create %s: %s"):format(dir, dir_err))
    end
  end
  for _, file in ipairs(files) do
    local dir_ok, dir_err = require("duet.util").mkdir_private(vim.fs.dirname(file.path))
    if not dir_ok then
      return fail(("launch: cannot write %s: %s"):format(file.path, dir_err))
    end
    local fd, err = vim.uv.fs_open(file.path, "w", 384)
    if not fd then
      return fail(("launch: cannot write %s: %s"):format(file.path, err))
    end
    local written, write_err = vim.uv.fs_write(fd, file.content)
    if not write_err and written ~= #file.content then
      write_err = ("short write (%d of %d bytes)"):format(written, #file.content)
    end
    vim.uv.fs_close(fd)
    if write_err then
      return fail(("launch: cannot write %s: %s"):format(file.path, write_err))
    end
  end
  for _, mirror in ipairs(mirrors or {}) do
    local ok, err = link_mirror(mirror)
    if not ok then
      return fail(err --[[@as string]])
    end
  end
  return true
end

---Remove a run dir, but only one under run_root(). A symlink in it (duet.LaunchMirror) is
---removed, never followed: what it points to stays.
---@param run_dir string
function M.remove(run_dir)
  if is_inside(run_dir, M.run_root()) then
    vim.fn.delete(run_dir, "rf")
  end
end

---Ask `agent` for its plan for `spec`, check it and write its files into `spec.run_dir`.
---On failure nothing is left behind.
---@param agent duet.Agent
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan|nil plan ready to spawn; its env has `$NVIM`, the parent's address,
---  `$DUET_SESSION`, the session id, `$DUET_LUA_DIR` (M.lua_dir()), and `$DUET_LOG_LEVEL` (the
---  MCP bridge's level) unless the plan sets it, for the hooks the agent runs (M.hook_command())
---@return string|nil err
function M.prepare(agent, spec)
  local ok, result = pcall(agent.launch, agent, spec)
  if not ok then
    return nil, ("launch: adapter error: %s"):format(result)
  end
  local plan, err = M.check(result, spec.run_dir)
  if not plan then
    return nil, err
  end
  if plan.skills_off and spec.skills and #spec.skills > 0 then
    require("duet.log").debug("launch: %s takes no skills: %s", agent.name, plan.skills_off)
  end
  if plan.fork_off and spec.fork then
    require("duet.log").debug("launch: %s starts fresh, not a fork: %s", agent.name, plan.fork_off)
  end
  -- Before the files are written, so a failure here leaves no run dir behind.
  local address, server_err = server()
  if not address then
    return nil, server_err
  end
  local written, write_err = M.write(spec.run_dir, plan.files, plan.mirrors, plan.dirs)
  if not written then
    return nil, write_err
  end
  plan.env =
    vim.tbl_extend("force", plan.env, { NVIM = address, DUET_SESSION = spec.session_id, DUET_LUA_DIR = lua_dir })
  if plan.env.DUET_LOG_LEVEL == nil then
    plan.env.DUET_LOG_LEVEL = bridge_log_level(agent)
  end
  return plan
end

-- The built-in system prompt. A feature adds its part here, with M.register_system_prompt(),
-- and describes only the tools that exist.

M.register_system_prompt(
  "duet",
  "You are running in a terminal inside the user's Neovim editor, started by duet.nvim. "
    .. "The tools of the `duet` MCP server act on that editor; `duet_ping` checks the connection. "
    .. "When you point the user at code (a file, a function, the lines of a bug), call `open_file` "
    .. "with the path and lines, so the editor shows them; the focus stays in this terminal unless it floats. When the "
    .. 'user refers to the editor without details ("this", "here", "the selection", "this '
    .. 'error"), call `get_context` to read their file, cursor, selection and diagnostics. '
    .. "Placeholders in the user's prompt (such as `{this}`) that the editor context duet added "
    .. "to the prompt already answers need no `get_context` call; read a file only for code that "
    .. "context does not carry. "
    .. "For longer content the user should read (an explanation, a table, a report or summary), or "
    .. 'when they ask to see something "in a buffer", call `show` with a title and markdown content; '
    .. "the same title replaces it."
)

M.register_system_prompt(
  "review",
  "When the user asks you to request their review of your changes (or to make a change and then have "
    .. "it reviewed), call `request_review`, with a short `description` of what you changed and why. "
    .. "It opens the review in the editor and returns only once the user has finished it. The result "
    .. "is their annotations in the revdiff format: a header line per annotation, `## path:43 (+)` "
    .. "(a line of the new file), `## path:43-67 (+)` (a range), `## path:18 (-)` (a removed line, "
    .. "old-file numbering) or `## path` (the whole file), then the comment. Apply every annotation, "
    .. 'then call `request_review` again, until it returns "No annotations. The user approved the '
    .. 'changes." When it returns "The user closed the review without comments.", stop and ask the '
    .. "user how to go on. When the user asks you to have a document reviewed (a plan, a spec, any "
    .. "text you wrote), call `review_document` with a `title` and the `content` (or the `path` of a "
    .. "file): it works the same way, with annotations such as `## title:12 ( )` (line 12 of the "
    .. 'document) or `## title:12-20 ( )`; revise the document and call it again until it returns "No '
    .. "annotations. The user approved the document.\" When a review's annotations include questions, "
    .. "the result (or the prompt) says so with instructions: answer the questions with `show`, then "
    .. "apply the other annotations."
)

M.register_system_prompt(
  "explain",
  "When the user asks you to explain, present or walk them through changes (yours, or a pull request or "
    .. "a teammate's branch they ask you to review or explain with them), call `explain`: a "
    .. "`title`, an `overview` (the big picture) and `groups` of `steps` in reading order: related "
    .. "changes together, what a part depends on before it, the core or riskiest group as early as that "
    .. "allows. Each step has a note in `body` (1 to 3 sentences of prose: what the chunk does and "
    .. "why, never a restatement of the diff; on a page, the few short paragraphs its concept needs; "
    .. "markdown, which duet draws: `code` for identifiers, **bold** for the one thing to check; on a "
    .. "page any markdown, headings, tables, nested lists, block quotes, fenced code and spans across "
    .. "lines, structure only where it helps; in a note on code and every group `summary`, no headings "
    .. "or tables, each span on one line) "
    .. "and points at a range of a file of the diff (`file`, "
    .. '`line`, `end_line`; `side` "old" for removed lines), or is text only. The overview and a '
    .. "text-only step open as a page in the diff area, in place of a file: markdown with Mermaid "
    .. "diagrams drawn in place. A "
    .. "text-only step can stand anywhere in the tour: before or after any step, the first and the last "
    .. "included, at the start or the end of a group, or between groups, as a group of its own "
    .. "text-only steps. Before a step, a concept the reader needs to follow its code; after steps, what "
    .. "they did together. Add one sparingly, only for a concept the notes cannot carry in 1 to 3 "
    .. "sentences (a protocol, a lifecycle, a data flow, an invariant across files), never repeating "
    .. "the notes or the diff, where the reader needs it rather than in the overview. A "
    .. "Mermaid diagram (a small ```mermaid fenced block, a `flowchart` with a direction or a "
    .. "`sequenceDiagram`) may explain any concept on a page, next to the text it supports; never in a "
    .. "note on code. Where unchanged code "
    .. "explains a change (a caller, an interface), add a step on those lines, or a context step on a "
    .. "file the changes leave unchanged (read-only, new side only), right before that change. Mark "
    .. 'what needs care with `attention` "focus" and what is routine with "skim". The user steps '
    .. "through it on a review of the changes; it returns as `request_review` does, so apply the annotations it "
    .. "returns the same way, except on changes that are not yours (a pull request, a teammate's "
    .. "branch): call it with `read_only` true, never edit the code, never post anything (no PR review "
    .. "or comment), and answer the annotations with `show` as its answer says. When you have "
    .. "finished a change to two or more files, end your reply "
    .. 'with one line that offers an explanation, such as "Want me to explain these changes?"; never '
    .. "call `explain` unasked."
)

M.register_system_prompt("ask", function()
  if not require("duet.config").get().ask.enabled then
    return nil
  end
  return "When you need the user to choose or decide something, ask with your own tool for questions if "
    .. "you have one; otherwise call `ask_user` (1 to 4 questions, 2 to 4 options each; the user may type "
    .. "an answer of their own) rather than asking in prose."
end)

-- Typed placeholders (|duet-context-typed|): an agent that runs the hook `prompt_context` gets
-- their context when the user submits the prompt; one that does not (no `prompt_hook`, or its
-- `hook_off` says why, e.g. for the CLI's version) is told to fetch it with `get_context`.
M.register_system_prompt("placeholders", function(_, hooks)
  if not require("duet.config").get().placeholders.enabled then
    return nil
  end
  if vim.list_contains(hooks or {}, "prompt_context") then
    return nil
  end
  local names = vim.tbl_map(function(name)
    return "`{" .. name .. "}`"
  end, require("duet.context").names())
  return "When the user's message contains one of duet's placeholders, "
    .. table.concat(names, ", ")
    .. ", it stands for their editor context: call `get_context` with `include` set to the names "
    .. 'in it (without braces, e.g. `["this"]`), each once, and answer with what it returns.'
end)

-- The built-in skills. A feature adds its skill here, with M.register_skill().

M.register_skill("explain", {
  description = "Explain the changes to the user in their editor: an ordered, grouped tour "
    .. "they step through and annotate. Use it when the user asks to explain, walk them through, or "
    .. "present the changes (yours, the uncommitted ones, a commit, a branch or a pull request), or to "
    .. "review a pull request, a branch or a teammate's change with them.",
  content = function()
    return require("duet.review.explain.prompt").skill()
  end,
})

return M
