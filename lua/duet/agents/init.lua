---@brief Agent adapter registry and user overrides.
--- Adapters describe how to launch an agent CLI and what it supports. The core only talks
--- to adapters, and branches on `capabilities`, never on the agent's name. Built-in
--- adapters load lazily the first time `get()` asks for them. See |duet-agents|.

local M = {}

---@class duet.LaunchSpec
---@field cwd string working directory of the agent
---@field session_id string duet session id
---@field run_dir string absolute per-session directory; every file in the plan must live in it
---@field mcp? { name: string, command: string[], env: table<string, string> } bridge server to attach
---@field hooks? { plan_review?: duet.HookSpec } hook commands the agent should run
---@field system_prompt? string text added to the agent's system prompt
---@field tool_timeout_ms? integer how long the agent waits for a tool call

---@class duet.HookSpec
---@field command string[] argv of the hook command
---@field timeout_s? integer how long the agent waits for the hook, in seconds

---@class duet.LaunchFile
---@field path string absolute path inside `spec.run_dir`
---@field content string

---@class duet.LaunchPlan
---@field argv string[]
---@field env? table<string, string|vim.NIL> environment for the agent, over the editor's; `vim.NIL`
---  unsets a variable the agent would inherit. Missing means none
---@field files? duet.LaunchFile[] written by the core (mode 0600) before spawning; missing means none

---@class duet.Capabilities
---@field mcp boolean the agent can attach duet's MCP server
---@field plan_hook boolean the agent can run a hook before it leaves plan mode
---@field system_prompt boolean the agent accepts extra system prompt text

---@class duet.Agent
---@field name string
---@field cmd string[] command line, before any arguments duet adds
---@field args? string[] extra arguments, after `cmd` (from `agents.<name>.args`)
---@field env? table<string, string> extra environment (from `agents.<name>.env`)
---@field capabilities duet.Capabilities
---@field launch fun(self: duet.Agent, spec: duet.LaunchSpec): duet.LaunchPlan pure: no I/O
---@field read_screen? fun(self: duet.Agent, lines: string[]): duet.ScreenState the TUI's state on its screen
---@field is_ready? fun(self: duet.Agent, lines: string[]): boolean deprecated: use read_screen. The TUI accepts input
---@field read_input? fun(self: duet.Agent, lines: string[]): string|nil deprecated: use read_screen. The input box
---  as shown, nil if none
---@field format_ref? fun(self: duet.Agent, path: string, range?: integer[]): string file reference
---@field submit_text? fun(self: duet.Agent, text: string): string the text to paste before Enter, so the
---  TUI takes Enter as submit (Claude Code: no `\` at the end)
---@field health? fun(self: duet.Agent) extra :checkhealth reports (vim.health.*)

---What the adapter's read_screen tells from the terminal's screen.
---@class duet.ScreenState
---@field ready boolean the TUI accepts input: its input prompt is on screen, not a dialog
---@field input? string the input box as shown, nil if none (or the adapter can't read it)
---@field reason? string why it is not ready, for the log
---@field input_err? string set by the core only: the deprecated read_input failed, so `input` is nil

---Built-in adapters, loaded on first use.
---@type table<string, string>
local builtin = {
  claude = "duet.agents.claude",
}

---@type table<string, duet.Agent>
local registry = {}

local function is_string_list(v)
  if type(v) ~= "table" or not vim.islist(v) then
    return false
  end
  for _, item in ipairs(v) do
    if type(item) ~= "string" then
      return false
    end
  end
  return true
end

---Register an adapter, replacing any adapter with the same name (built-ins included).
---Throws on a malformed adapter: that is a programmer error.
---@param adapter duet.Agent
function M.register(adapter)
  vim.validate("adapter", adapter, "table")
  vim.validate("adapter.name", adapter.name, "string")
  vim.validate("adapter.cmd", adapter.cmd, function(v)
    return is_string_list(v) and #v > 0
  end, "non-empty list of strings")
  vim.validate("adapter.capabilities", adapter.capabilities, "table")
  vim.validate("adapter.launch", adapter.launch, "function")
  vim.validate("adapter.read_screen", adapter.read_screen, "function", true)
  vim.validate("adapter.is_ready", adapter.is_ready, "function", true)
  vim.validate("adapter.read_input", adapter.read_input, "function", true)
  vim.validate("adapter.format_ref", adapter.format_ref, "function", true)
  vim.validate("adapter.submit_text", adapter.submit_text, "function", true)
  vim.validate("adapter.health", adapter.health, "function", true)
  if adapter.name == "" then
    error("agents: adapter name must not be empty", 2)
  end
  registry[adapter.name] = adapter
end

---Find the base adapter for `name`, loading a built-in on first use.
---@param name string
---@return duet.Agent|nil
---@return string|nil err
local function base(name)
  if registry[name] then
    return registry[name]
  end
  local module = builtin[name]
  if not module then
    return nil, ("agents: unknown agent '%s' (available: %s)"):format(name, table.concat(M.list(), ", "))
  end
  local ok, adapter = pcall(require, module)
  if not ok then
    return nil, ("agents: failed to load '%s': %s"):format(name, adapter)
  end
  M.register(adapter)
  return adapter
end

---Get an adapter with the user's overrides from `agents.<name>` applied.
---Each call returns a new instance built from the current config, so changing the
---instance does not affect the adapter or later calls.
---@param name? string agent name (default: the `agent` option)
---@return duet.Agent|nil agent
---@return string|nil err
function M.get(name)
  local config = require("duet.config").get()
  name = name or config.agent
  local adapter, err = base(name)
  if not adapter then
    return nil, err
  end
  local override = config.agents[name] or {}
  local agent = setmetatable({}, { __index = adapter })
  agent.cmd = vim.deepcopy(override.cmd or adapter.cmd)
  agent.args = vim.deepcopy(override.args or adapter.args or {})
  agent.env = vim.tbl_extend("force", vim.deepcopy(adapter.env or {}), vim.deepcopy(override.env or {}))
  agent.capabilities = vim.deepcopy(adapter.capabilities)
  return agent
end

---Names of all known adapters (built-in and registered), sorted.
---@return string[]
function M.list()
  local names = {}
  for name in pairs(builtin) do
    names[name] = true
  end
  for name in pairs(registry) do
    names[name] = true
  end
  local list = vim.tbl_keys(names)
  table.sort(list)
  return list
end

---Adapter names that start with `arglead`, for command completion.
---@param arglead string
---@return string[]
function M.complete_names(arglead)
  return vim.tbl_filter(function(name)
    return vim.startswith(name, arglead)
  end, M.list())
end

---Whether the agent's adapter reads its input box from the screen: it has `read_screen`, or
---the deprecated `read_input`.
---@param agent duet.Agent
---@return boolean
function M.reads_input(agent)
  return agent.read_screen ~= nil or agent.read_input ~= nil
end

---The text to paste before Enter submits it: the adapter's `submit_text` of `text`, or `text`
---for an adapter without it. One that fails, or returns no string or a blank one, leaves `text` as it is (the
---error is logged): the send goes on.
---@param agent duet.Agent
---@param text string sanitized text
---@return string
function M.submit_text(agent, text)
  if not agent.submit_text then
    return text
  end
  local ok, result = pcall(agent.submit_text, agent, text)
  if not ok then
    require("duet.log").error("agents: %s submit_text failed: %s", agent.name, result)
    return text
  elseif type(result) ~= "string" then
    require("duet.log").error("agents: %s submit_text returned %s, not a string", agent.name, type(result))
    return text
  elseif vim.trim(result) == "" then
    require("duet.log").error("agents: %s submit_text returned blank text", agent.name)
    return text
  end
  return result
end

---Read the agent's state from its terminal's screen: one `read_screen` call, or for an
---adapter without it the deprecated `is_ready` (ready if it has none) and `read_input`, on the
---same lines.
---The result is normalised: `ready` is a boolean, `input` and `reason` strings or nil.
---@param agent duet.Agent
---@param lines string[] the terminal's screen (see duet.terminal.screen)
---@return duet.ScreenState|nil state
---@return string|nil err read_screen or is_ready failed, or read_screen returned no table
---@return string|nil input_err the deprecated read_input failed: `state.input` is nil
function M.read_screen(agent, lines)
  if agent.read_screen then
    local ok, result = pcall(agent.read_screen, agent, lines)
    if not ok then
      return nil, ("%s read_screen failed: %s"):format(agent.name, result)
    elseif type(result) ~= "table" then
      return nil, ("%s read_screen returned %s, not a table"):format(agent.name, type(result))
    end
    local ready = result.ready == true
    return {
      ready = ready,
      input = type(result.input) == "string" and result.input or nil,
      reason = not ready and type(result.reason) == "string" and result.reason or nil,
    }
  end
  local state = { ready = true }
  if agent.is_ready then
    local ok, result = pcall(agent.is_ready, agent, lines)
    if not ok then
      return nil, ("%s is_ready failed: %s"):format(agent.name, result)
    end
    state.ready = result == true
    if not state.ready then
      state.reason = "is_ready returned false"
    end
  end
  if agent.read_input then
    local ok, result = pcall(agent.read_input, agent, lines)
    if not ok then
      return state, nil, ("%s read_input failed: %s"):format(agent.name, result)
    end
    state.input = type(result) == "string" and result or nil
  end
  return state
end

local FEATURES = {
  { key = "mcp", desc = "agent → editor tools (MCP)" },
  { key = "plan_hook", desc = "plan review" },
  { key = "system_prompt", desc = "system prompt" },
}

---Report one agent: its binary, its own checks and its capabilities.
---@param name string
---@param is_default boolean
local function check_agent(name, is_default)
  local agent, err = M.get(name)
  if not agent then
    -- An unknown default agent breaks :Duet; overrides for an unknown agent are only unused.
    local report = is_default and vim.health.error or vim.health.warn
    report(err --[[@as string]])
    return
  end
  local label = is_default and (name .. " (default)") or name
  local bin = agent.cmd[1]
  if vim.fn.executable(bin) == 1 then
    -- Show the resolved file, so a wrong binary earlier on PATH is easy to spot.
    vim.health.ok(("%s: `%s` → %s"):format(label, bin, vim.fn.exepath(bin)))
  elseif bin:find("/", 1, true) then
    vim.health.error(
      ("%s: `%s` is not an executable file"):format(label, bin),
      { ("Check `agents.%s.cmd`"):format(name) }
    )
    return
  else
    vim.health.error(
      ("%s: `%s` not found on PATH"):format(label, bin),
      { ("Install it, or set `agents.%s.cmd` to the full path"):format(name) }
    )
    return
  end
  if agent.health then
    local ok, msg = pcall(agent.health, agent)
    if not ok then
      vim.health.error(("%s: check failed: %s"):format(name, msg))
    end
  end
  local missing = {}
  for _, feature in ipairs(FEATURES) do
    if not agent.capabilities[feature.key] then
      missing[#missing + 1] = feature.desc
    end
  end
  if #missing > 0 then
    vim.health.info(("%s: not supported, so disabled: %s"):format(name, table.concat(missing, ", ")))
  end
end

---Report on the default agent and every agent configured under `agents`.
---Used by :checkhealth duet.
function M.health()
  local config = require("duet.config").get()
  local names = { config.agent }
  local configured = vim.tbl_keys(config.agents)
  table.sort(configured)
  for _, name in ipairs(configured) do
    if name ~= config.agent then
      names[#names + 1] = name
    end
  end
  for _, name in ipairs(names) do
    check_agent(name, name == config.agent)
  end
end

return M
