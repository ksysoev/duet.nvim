---@brief The broker: MCP tools and prompts, agent hooks, and the requests the bridges have
--- submitted. The MCP bridge (`bridge/mcp.lua`) lists tools and prompts here and runs a tool call
--- in three steps over RPC: `submit` gives it an id at once, `poll` tells it whether the request
--- is settled, and `cancel` withdraws it. The hook bridge (`bridge/hook.lua`) runs a hook the same
--- way, submitted as "hook:<name>". Tools and hooks share that request lifecycle and differ in
--- their registry and the result their handler gives: a tool's is a string, a hook's a
--- duet.broker.HookResult. A handler runs on the main loop and settles its request when it can,
--- e.g. once the user has acted, so the editor never waits for it.
--- Nothing is registered when this module loads: the built-in tools, prompts and hooks, whose specs
--- live in duet.broker.builtin with handlers that `require` their feature module only when
--- they run, are registered the first time the registry is used (at the bottom of this file),
--- so that lazy loading keeps working: a registration of the same name, made before or after that,
--- replaces the built-in one. Arguments, payloads and cancel reasons given as `vim.NIL` (JSON null)
--- count as none. See |duet-broker|.

local log = require("duet.log")

local M = {}

-- How often the bridges' RPC channels are checked while a request has one.
local WATCH_INTERVAL_MS = 1000

---@class duet.broker.ToolSpec
---@field name string                -- 1 to 128 of A-Z a-z 0-9 _ - . (MCP tool names)
---@field title? string
---@field description? string
---@field input_schema? table        -- JSON Schema of the arguments
---A request not settled by then times out, as `on_timeout` says: an integer, or a function of
---the call's arguments that returns one, or nil for no timeout (called when the call is submitted).
---Counted from `submit`, before the handler runs.
---@field timeout_ms? integer|fun(args: table): integer|nil
---What a timeout does: "fail" (the default) fails the request ("<tool>: timed out after N ms");
---"cancel" cancels it with the reason "timeout", so the handler's `on_cancel` can answer.
---@field on_timeout? duet.broker.OnTimeout
---Runs on the main loop, on the turn after `submit`. Returns the result text, `nil, err` to
---fail, or nothing to settle `req` later with `req:resolve()` or `req:reject()`. A throw fails
---the request: "<tool>: <msg>" (an error table's `message`), else "<tool>: failed". It must never
---wait synchronously for the user.
---@field handler fun(args: table, req: duet.broker.Request): string|nil, string|nil

---@class duet.broker.HookSpec
---@field name string                -- 1 to 128 of A-Z a-z 0-9 _ - . (as tool names)
---@field title? string
---@field description? string
---As a tool's: an integer, or a function of the payload that returns one, or nil for none.
---@field timeout_ms? integer|fun(payload: table): integer|nil
---@field on_timeout? duet.broker.OnTimeout
---Runs on the main loop, on the turn after `submit`, with the hook's JSON payload. Returns the
---result, `nil, err` to fail, or nothing to settle `req` later with `req:resolve()` or
---`req:reject()`. A hook that fails, is cancelled or times out lets the agent go on (the hook
---bridge exits 0 with no output).
---@field handler fun(payload: table, req: duet.broker.Request): duet.broker.HookResult|nil, string|nil

---What a hook gives the agent: the hook process writes `stdout` (if any) and exits with
---`exit_code`.
---@class duet.broker.HookResult
---@field stdout? string
---@field exit_code integer          -- 0 to 255

---@alias duet.broker.Kind "tool"|"hook"

---@class duet.broker.PromptSpec
---@field name string                -- 1 to 128 of A-Z a-z 0-9 _ - . (MCP tool names)
---@field title? string
---@field description? string
---@field arguments? duet.mcp.PromptArgument[]
---Returns the prompt (one user message, or a whole `prompts/get` result), or `nil, err, kind?`
---(kind "unknown" or "invalid_params", for the JSON-RPC error).
---@field handler fun(args: table<string, string>): string|duet.mcp.PromptResult|nil, string|nil, duet.broker.ErrorKind|nil

---@alias duet.broker.State "pending"|"done"|"error"|"cancelled"

---@alias duet.broker.OnTimeout "fail"|"cancel"

---@class duet.broker.PollResult
---@field state duet.broker.State
---The result when done (a tool's text, a hook's duet.broker.HookResult), the message on an
---error, the reason when cancelled.
---@field result? string|duet.broker.HookResult

---What a failed `submit` or `get_prompt` was about, so the bridge can answer with the right
---JSON-RPC error: "unknown" (no such tool or prompt), "invalid_params" (a required prompt
---argument missing, or one that is not a string: the handler does not run), either of those
---when a prompt handler returned it as its third value, or nil (the prompt itself failed).
---@alias duet.broker.ErrorKind "unknown"|"invalid_params"

---@class duet.broker.SubmitOpts
---A bridge passes its RPC channel: its requests are cancelled and dropped once it closes.
---Without it, a request stays until it is polled after settling, or cancelled.
---@field chan? integer
---When the caller started (vim.uv.hrtime(), ns, the editor's clock: one machine): the hook bridge
---passes the event's time ($DUET_HOOK_TIME, bridge/hook_time.lua) or else its process's start, so
---a handler can tell which of two requests the agent made first.
---@field started? number

---@class duet.broker.Request
---@field id integer
---@field session_id string
---@field tool string                -- what was submitted: a tool's name, or "hook:<name>"
---@field kind duet.broker.Kind
---@field args table                  -- a tool's arguments, or a hook's payload
---@field chan? integer
---@field started? number            -- the submit's opts.started
---@field state duet.broker.State
---@field result? string|duet.broker.HookResult
---@field cancel_reason? string      -- why it was cancelled, or "timeout"
---@field package cancel_fns fun(reason: string)[]
---@field package timeout? duet.Poll
local Request = {}
Request.__index = Request

---@type table<string, duet.broker.ToolSpec>
local tools = {}
---@type table<string, duet.broker.HookSpec>
local hooks = {}
---@type table<string, duet.broker.PromptSpec>
local prompts = {}
---@type table<integer, duet.broker.Request>
local requests = {}
local last_id = 0
-- What each session may not call, by session id (M.restrict()). Kept for the editor's life: ids are
-- never used again, and an agent being stopped may still call.
---@type table<string, { tools: table<string, true>, hooks: table<string, true>, why: string }>
local restricted = {}
-- Registers the built-in tools and prompts once; defined at the bottom of this file.
local load_builtin
---@type duet.Poll|nil
local watch

---@param id integer
---@param session_id string
---@param tool string
---@param kind duet.broker.Kind
---@param args table
---@param chan? integer
---@param started? number
---@return duet.broker.Request
function Request.new(id, session_id, tool, kind, args, chan, started)
  return setmetatable({
    id = id,
    session_id = session_id,
    tool = tool,
    kind = kind,
    args = args,
    chan = chan,
    started = started,
    state = "pending",
    cancel_fns = {},
  }, Request)
end

---Whether the request is still waiting for its handler.
---@return boolean
function Request:pending()
  return self.state == "pending"
end

---@param req duet.broker.Request
local function stop_timeout(req)
  local timeout = req.timeout
  req.timeout = nil
  if timeout then
    timeout:cancel()
  end
end

---The message of an error value: a string as it is, a table's string `message`; nil for nil
---or a table without one (the caller then says what failed).
---@param err any
---@return string|nil
local function error_text(err)
  if type(err) == "string" then
    return err
  elseif type(err) == "table" then
    return type(err.message) == "string" and err.message or nil
  elseif err == nil then
    return nil
  end
  return tostring(err)
end

---Settle the request, or log why it cannot be.
---@param req duet.broker.Request
---@param state duet.broker.State
---@param result string|duet.broker.HookResult
---@param what string the call, for the log
---@return boolean settled
local function settle(req, state, result, what)
  if not req:pending() then
    log.warn("broker: request %d (%s) is %s already; %s ignored", req.id, req.tool, req.state, what)
    return false
  end
  req.state = state
  req.result = result
  stop_timeout(req)
  log.debug("broker: request %d (%s) %s", req.id, req.tool, state)
  return true
end

-- What each kind of request is settled with, for the error of a wrong one.
local RESULT_NEEDS = {
  tool = "a string",
  hook = "{ stdout?, exit_code }",
}

---The result of a request of `kind` from `value`, or nil and what is wrong with it ("a
---<type>", or for a hook's table the field that is wrong). A tool's is a string; a hook's a
---table with an integer `exit_code` from 0 to 255 and an optional string `stdout`, copied.
---@param kind duet.broker.Kind
---@param value any
---@return string|duet.broker.HookResult|nil result
---@return string|nil why
local function result_of(kind, value)
  if kind == "tool" then
    if type(value) ~= "string" then
      return nil, "a " .. type(value)
    end
    return value
  end
  if type(value) ~= "table" then
    return nil, "a " .. type(value)
  end
  local code = value.exit_code
  if type(code) ~= "number" or code % 1 ~= 0 or code < 0 or code > 255 then
    return nil, "a table with exit_code " .. vim.inspect(code)
  end
  -- vim.NIL (JSON null) is no stdout, as a JSON null argument is none.
  local stdout = value.stdout ~= vim.NIL and value.stdout or nil
  if stdout ~= nil and type(stdout) ~= "string" then
    return nil, "a table with stdout " .. vim.inspect(stdout)
  end
  return { stdout = stdout, exit_code = code }
end

---Settle the request with `value` as its result: a tool's text, or a hook's
---duet.broker.HookResult. Ignored, with a log entry, when it is no longer pending. A `value`
---of the wrong kind is a programmer error: the request fails ("<tool>: resolve() needs a
---string, got a <type>"; a hook's "needs { stdout?, exit_code }") so the bridge is not left
---waiting, and the error is raised.
---@param value string|duet.broker.HookResult
---@return boolean settled
function Request:resolve(value)
  local result, why = result_of(self.kind, value)
  if result == nil then
    local msg = ("resolve() needs %s, got %s"):format(RESULT_NEEDS[self.kind], why)
    settle(self, "error", ("%s: %s"):format(self.tool, msg), "resolve")
    error("broker: " .. msg, 2)
  end
  return settle(self, "done", result, "resolve")
end

---Fail the request with `err` as its message (a string, or a table with a string `message`;
---nil is "<tool>: failed"). Ignored, with a log entry, when it is no longer pending.
---@param err any
---@return boolean settled
function Request:reject(err)
  return settle(self, "error", error_text(err) or (self.tool .. ": failed"), "reject")
end

---@param req duet.broker.Request
---@param fn fun(reason: string)
---@param reason string
local function call_cancel_fn(req, fn, reason)
  local ok, err = pcall(fn, reason)
  if not ok then
    log.error("broker: request %d (%s): on_cancel failed: %s", req.id, req.tool, tostring(err))
  end
end

---Call `fn(reason)` on the event-loop turn after the request is cancelled or times out
---(reason "timeout"). Several may be added. On a request cancelled already, `fn` runs on the
---next turn.
---@param fn fun(reason: string)
function Request:on_cancel(fn)
  vim.validate("fn", fn, "function")
  local reason = self.cancel_reason
  if reason then
    vim.schedule(function()
      call_cancel_fn(self, fn, reason)
    end)
    return
  end
  if self:pending() then
    table.insert(self.cancel_fns, fn)
  end
end

---End a pending request as `state` now, and run its on_cancel functions with `reason` on
---the next turn, in order, so a caller over RPC (the bridge's cancel) gets its answer first.
---@param req duet.broker.Request
---@param state duet.broker.State
---@param result string
---@param reason string
local function abort(req, state, result, reason)
  req.state = state
  req.result = result
  req.cancel_reason = reason
  stop_timeout(req)
  log.debug("broker: request %d (%s) %s: %s", req.id, req.tool, state, reason)
  local fns = req.cancel_fns
  req.cancel_fns = {}
  if #fns > 0 then
    vim.schedule(function()
      for _, fn in ipairs(fns) do
        call_cancel_fn(req, fn, reason)
      end
    end)
  end
end

---A cancel reason as given over RPC: a string, or nil (`vim.NIL`, JSON null, is nil).
---@param reason any
---@return string|nil
local function reason_arg(reason)
  if reason == vim.NIL then
    return nil
  end
  vim.validate("reason", reason, "string", true)
  return reason
end

---Cancel the request from the editor's side, e.g. when the user gives up on it: its
---on_cancel functions run with `reason` (default "cancelled"), and the bridge's next poll
---gets the state "cancelled" with `reason` as the result. Ignored, with a log entry, when it
---is no longer pending.
---@param reason? string
---@return boolean cancelled
function Request:cancel(reason)
  reason = reason_arg(reason)
  if not self:pending() then
    log.warn("broker: request %d (%s) is %s already; cancel ignored", self.id, self.tool, self.state)
    return false
  end
  reason = reason or "cancelled"
  abort(self, "cancelled", reason, reason)
  return true
end

-- MCP's rule for tool names, which duet applies to prompt names too: 1 to 128 ASCII
-- letters, digits, `_`, `-` and `.`.
local MAX_NAME = 128

---@param spec table
---@param what string "tool", "prompt" or "hook"
local function validate_spec(spec, what)
  vim.validate("spec", spec, "table")
  vim.validate("spec.name", spec.name, "string")
  vim.validate("spec.title", spec.title, "string", true)
  vim.validate("spec.description", spec.description, "string", true)
  vim.validate("spec.handler", spec.handler, "function")
  if not spec.name:match("^[%w_.-]+$") or #spec.name > MAX_NAME then
    error(("broker: invalid %s name %q: use 1 to %d of A-Z a-z 0-9 _ - ."):format(what, spec.name, MAX_NAME), 3)
  end
end

---Whether `ms` is a timeout: a positive integer.
---@param ms any
---@return boolean
local function valid_timeout(ms)
  return type(ms) == "number" and ms > 0 and ms % 1 == 0 and ms < math.huge
end

---Check a spec's `timeout_ms` and `on_timeout`.
---@param spec table
---@param what string "tool" or "hook"
local function validate_timeout(spec, what)
  vim.validate("spec.timeout_ms", spec.timeout_ms, { "number", "function" }, true)
  if type(spec.timeout_ms) == "number" and not valid_timeout(spec.timeout_ms) then
    error(("broker: %s %s: timeout_ms must be a positive integer"):format(what, spec.name), 3)
  end
  vim.validate("spec.on_timeout", spec.on_timeout, "string", true)
  if spec.on_timeout and spec.on_timeout ~= "fail" and spec.on_timeout ~= "cancel" then
    error(('broker: %s %s: on_timeout must be "fail" or "cancel"'):format(what, spec.name), 3)
  end
end

---Register an MCP tool. Registering an existing name replaces it.
---@param spec duet.broker.ToolSpec
function M.register_tool(spec)
  load_builtin()
  validate_spec(spec, "tool")
  vim.validate("spec.input_schema", spec.input_schema, "table", true)
  validate_timeout(spec, "tool")
  -- A copy, so the caller changing its table later changes nothing here.
  tools[spec.name] = {
    name = spec.name,
    title = spec.title,
    description = spec.description,
    input_schema = vim.deepcopy(spec.input_schema),
    timeout_ms = spec.timeout_ms,
    on_timeout = spec.on_timeout or "fail",
    handler = spec.handler,
  }
end

---Remove a tool. Removing an unknown name does nothing. Its pending requests run on.
---@param name string
function M.unregister_tool(name)
  load_builtin()
  tools[name] = nil
end

---Register an agent hook, run by the hook bridge (`nvim -l bridge/hook.lua <name>`) as
---"hook:<name>". Its own namespace: a tool of the same name is another thing, and
---`list_tools()` does not list hooks. Registering an existing name replaces it.
---@param spec duet.broker.HookSpec
function M.register_hook(spec)
  load_builtin()
  validate_spec(spec, "hook")
  validate_timeout(spec, "hook")
  hooks[spec.name] = {
    name = spec.name,
    title = spec.title,
    description = spec.description,
    timeout_ms = spec.timeout_ms,
    on_timeout = spec.on_timeout or "fail",
    handler = spec.handler,
  }
end

---Remove a hook. Removing an unknown name does nothing. Its pending requests run on.
---@param name string
function M.unregister_hook(name)
  load_builtin()
  hooks[name] = nil
end

---@param registry table<string, table>
---@return string[]
local function sorted_names(registry)
  local names = vim.tbl_keys(registry)
  table.sort(names)
  return names
end

---The registered tools, sorted by name, as the MCP server lists them (copies).
---@return duet.mcp.Tool[]
function M.list_tools()
  load_builtin()
  return vim.tbl_map(function(name)
    local spec = tools[name]
    return {
      name = name,
      title = spec.title,
      description = spec.description,
      input_schema = vim.deepcopy(spec.input_schema),
    }
  end, sorted_names(tools))
end

---Register an MCP prompt. Registering an existing name replaces it.
---@param spec duet.broker.PromptSpec
function M.register_prompt(spec)
  load_builtin()
  validate_spec(spec, "prompt")
  vim.validate("spec.arguments", spec.arguments, "table", true)
  for i, arg in ipairs(spec.arguments or {}) do
    local field = ("spec.arguments[%d]"):format(i)
    vim.validate(field, arg, "table")
    vim.validate(field .. ".name", arg.name, "string")
    vim.validate(field .. ".description", arg.description, "string", true)
    vim.validate(field .. ".required", arg.required, "boolean", true)
    if arg.name == "" then
      error(("broker: prompt %s: %s.name is empty"):format(spec.name, field), 2)
    end
  end
  prompts[spec.name] = {
    name = spec.name,
    title = spec.title,
    description = spec.description,
    arguments = vim.deepcopy(spec.arguments),
    handler = spec.handler,
  }
end

---Remove a prompt. Removing an unknown name does nothing.
---@param name string
function M.unregister_prompt(name)
  load_builtin()
  prompts[name] = nil
end

---The names of the skills session `session_id`'s agent was given, as a set: a prompt of the same
---name is left out of its listing. None for no session id or a session duet does not know.
---@param session_id? string
---@return table<string, true>
local function skills_of(session_id)
  local set = {}
  local session = session_id and require("duet.terminal").get(session_id)
  for _, name in ipairs(session and session.skills or {}) do
    set[name] = true
  end
  return set
end

---The registered prompts, sorted by name, as the MCP server lists them (copies). With
---`session_id`, the prompts named like a skill that session's agent was given are left out: the
---agent has the protocol as a skill already (Claude Code would list both). get_prompt() still
---runs them.
---@param session_id? string the session the listing is for (the bridge's `$DUET_SESSION`)
---@return duet.mcp.Prompt[]
function M.list_prompts(session_id)
  if session_id == vim.NIL then
    session_id = nil
  end
  vim.validate("session_id", session_id, "string", true)
  load_builtin()
  local skills = skills_of(session_id)
  local listed = vim.tbl_filter(function(name)
    return not skills[name]
  end, sorted_names(prompts))
  return vim.tbl_map(function(name)
    local spec = prompts[name]
    return {
      name = name,
      title = spec.title,
      description = spec.description,
      arguments = vim.deepcopy(spec.arguments),
    }
  end, listed)
end

---Run prompt `name` with `args`, at once.
---@param name string
---@param args? table<string, string>
---@return string|duet.mcp.PromptResult|nil prompt
---@return string|nil err e.g. "broker: unknown prompt: x", "x: missing argument: file", or
---  "<name>: <why it failed>"
---@return duet.broker.ErrorKind|nil kind "unknown" or "invalid_params": from the broker (the
---  handler did not run), or from the handler's third return value
function M.get_prompt(name, args)
  if args == vim.NIL then
    args = nil
  end
  vim.validate("args", args, "table", true)
  load_builtin()
  local spec = prompts[name]
  if not spec then
    return nil, "broker: unknown prompt: " .. tostring(name), "unknown"
  end
  -- MCP prompt arguments are strings; a JSON null is one not given.
  local given = {}
  for key, value in pairs(args or {}) do
    if value ~= vim.NIL then
      if type(value) ~= "string" then
        return nil, ("%s: argument %s must be a string"):format(name, tostring(key)), "invalid_params"
      end
      given[key] = value
    end
  end
  args = given
  for _, arg in ipairs(spec.arguments or {}) do
    if arg.required and args[arg.name] == nil then
      return nil, ("%s: missing argument: %s"):format(name, arg.name), "invalid_params"
    end
  end
  local ok, prompt, err, kind = pcall(spec.handler, args)
  if not ok then
    log.warn("broker: prompt %s failed: %s", name, tostring(prompt))
    return nil, ("%s: %s"):format(name, error_text(prompt) or "failed")
  end
  if prompt == nil then
    if kind ~= "unknown" and kind ~= "invalid_params" then
      kind = nil
    end
    return nil, error_text(err) or ("%s: the prompt returned nothing"):format(name), kind
  end
  if type(prompt) ~= "string" and type(prompt) ~= "table" then
    return nil, ("%s: the prompt returned a %s"):format(name, type(prompt))
  end
  return prompt
end

---Whether channel `chan` is open: a closed one's info is empty. An error is not taken for a
---closed channel: check_channels() logs it and checks again on the next tick.
---@param chan integer
---@return boolean
local function chan_open(chan)
  return next(vim.api.nvim_get_chan_info(chan)) ~= nil
end

---Whether the bridge that submitted the request is still there to take its result: true for a
---pending request without a channel, or whose channel is open. Its channel closed (e.g. the
---agent killed a hook past its timeout), the channel's requests are cancelled now ("bridge
---gone"), as the channel watch would do within a second, and it is false; so is a request no
---longer pending. A failed check counts as open, as for the watch.
---@return boolean
function Request:connected()
  if not self:pending() then
    return false
  end
  if not self.chan then
    return true
  end
  local ok, open = pcall(chan_open, self.chan)
  if not ok or open then
    return true
  end
  M.cancel_channel(self.chan, "bridge gone")
  return false
end

---@return boolean
local function any_chan()
  for _, req in pairs(requests) do
    if req.chan then
      return true
    end
  end
  return false
end

---Cancel the requests of every closed channel. Done once no request has a channel. An
---error is logged and the watch goes on: a check that threw would end it.
---@return boolean
local function check_channels()
  local ok, err = pcall(function()
    local seen = {}
    for _, req in pairs(requests) do
      if req.chan and seen[req.chan] == nil then
        seen[req.chan] = chan_open(req.chan)
      end
    end
    for chan, open in pairs(seen) do
      if not open then
        M.cancel_channel(chan, "bridge gone")
      end
    end
  end)
  if not ok then
    log.error("broker: bridge watch: %s", tostring(err))
    return false
  end
  return not any_chan()
end

-- Watch the requests' channels, unless that is already done.
local function start_watch()
  if watch and watch:pending() then
    return
  end
  watch = require("duet.util").poll(nil, check_channels, function()
    watch = nil
  end, { interval_ms = WATCH_INTERVAL_MS, later = true, name = "broker: bridge watch" })
end

---The timeout of a call of `spec` with `args`: the spec's number, or what its function returns
---(nil: none).
---@param spec duet.broker.ToolSpec|duet.broker.HookSpec
---@param args table
---@param key string what was submitted, for the error: the tool's name or "hook:<name>"
---@return integer|nil timeout_ms
---@return string|nil err why a function gave no valid timeout
local function timeout_of(spec, args, key)
  local timeout_ms = spec.timeout_ms
  if type(timeout_ms) ~= "function" then
    return timeout_ms
  end
  local ok, ms = pcall(timeout_ms, args)
  if not ok then
    return nil, ("%s: timeout_ms failed: %s"):format(key, error_text(ms) or "error")
  end
  if ms ~= nil and not valid_timeout(ms) then
    return nil, ("%s: timeout_ms returned %s, not a positive integer"):format(key, vim.inspect(ms))
  end
  return ms
end

---@param req duet.broker.Request
---@param timeout_ms integer
---@param on_timeout duet.broker.OnTimeout
local function start_timeout(req, timeout_ms, on_timeout)
  local handle = require("duet.util").poll(timeout_ms, function()
    return not req:pending()
  end, function(err, timed_out)
    req.timeout = nil
    if err then
      log.error("broker: request %d (%s): its timeout failed: %s", req.id, req.tool, err)
    elseif timed_out and req:pending() then
      if on_timeout == "cancel" then
        abort(req, "cancelled", "timeout", "timeout")
      else
        abort(req, "error", ("%s: timed out after %d ms"):format(req.tool, timeout_ms), "timeout")
      end
    end
  end, { later = true, interval_ms = timeout_ms, name = ("broker: request %d (%s) timeout"):format(req.id, req.tool) })
  -- A poll that ended at once (no timer) has called back already.
  req.timeout = handle:pending() and handle or nil
end

---@param req duet.broker.Request
---@param spec duet.broker.ToolSpec|duet.broker.HookSpec
local function run_handler(req, spec)
  if not req:pending() then
    return
  end
  local ok, result, err = pcall(spec.handler, req.args, req)
  if not ok then
    log.warn("broker: tool %s failed: %s", req.tool, tostring(result))
    -- A handler that settled its request before it threw (e.g. a resolve() with a
    -- non-string, which fails it first) keeps that state.
    if req:pending() then
      req:reject(("%s: %s"):format(req.tool, error_text(result) or "failed"))
    end
  elseif result ~= nil then
    local value, why = result_of(req.kind, result)
    if value ~= nil then
      req:resolve(value)
    else
      req:reject(("%s: the handler returned %s"):format(req.tool, why))
    end
  elseif err ~= nil then
    req:reject(err)
  end
end

-- What a hook is submitted as: this prefix and its name.
local HOOK_PREFIX = "hook:"

---The spec and kind of what `key` names: "hook:<name>" a hook, anything else a tool. Nil and
---the error when there is none.
---@param key string
---@return duet.broker.ToolSpec|duet.broker.HookSpec|nil spec
---@return string kind_or_err the duet.broker.Kind, or the error
local function lookup(key)
  if vim.startswith(key, HOOK_PREFIX) then
    local name = key:sub(#HOOK_PREFIX + 1)
    local spec = hooks[name]
    if not spec then
      return nil, "broker: unknown hook: " .. name
    end
    return spec, "hook"
  end
  local spec = tools[key]
  if not spec then
    return nil, "broker: unknown tool: " .. key
  end
  return spec, "tool"
end

---A set of `names`.
---@param names string[]|nil
---@return table<string, true>
local function name_set(names)
  local set = {}
  for _, name in ipairs(names or {}) do
    set[name] = true
  end
  return set
end

---@class duet.broker.Restriction
---@field tools? string[] names of the tools that are off
---@field hooks? string[] names of the hooks that are off
---@field why string after "<tool>: ", what a refused call is told, e.g. "turned off in this session"

---Turn tools and hooks off for session `session_id`, from now on: submit() refuses a call of such
---a tool, saying why, and settles such a hook with no decision. The others, and other sessions,
---are as before; the tools stay listed. A second call replaces the first.
---@param session_id string
---@param restriction duet.broker.Restriction
function M.restrict(session_id, restriction)
  vim.validate("session_id", session_id, "string")
  vim.validate("restriction", restriction, "table")
  vim.validate("restriction.tools", restriction.tools, "table", true)
  vim.validate("restriction.hooks", restriction.hooks, "table", true)
  vim.validate("restriction.why", restriction.why, "string")
  restricted[session_id] = {
    tools = name_set(restriction.tools),
    hooks = name_set(restriction.hooks),
    why = restriction.why,
  }
end

---Submit a call of `tool`, or of a hook as "hook:<name>" with its payload as `args`. The
---handler runs on the next event-loop turn; the id comes back at once.
---@param session_id string the agent session the call comes from
---@param tool string a tool's name, or "hook:<name>"
---@param args? table
---@param opts? duet.broker.SubmitOpts
---@return integer|nil id
---@return string|nil err e.g. "broker: unknown tool: x", "broker: unknown hook: x", or why the tool is
---  off in this session (M.restrict(); no kind)
---@return duet.broker.ErrorKind|nil kind "unknown" for an unknown tool or hook
function M.submit(session_id, tool, args, opts)
  vim.validate("session_id", session_id, "string")
  vim.validate("tool", tool, "string")
  if args == vim.NIL then
    args = nil
  end
  vim.validate("args", args, "table", true)
  vim.validate("opts", opts, "table", true)
  opts = opts or {}
  vim.validate("opts.chan", opts.chan, "number", true)
  if opts.chan and (opts.chan <= 0 or opts.chan % 1 ~= 0) then
    error(("broker: opts.chan must be a positive integer, got %s"):format(opts.chan), 2)
  end
  vim.validate("opts.started", opts.started, "number", true)
  load_builtin()
  local spec, kind = lookup(tool)
  if not spec then
    return nil, kind, "unknown"
  end
  ---@cast kind duet.broker.Kind
  local off = restricted[session_id]
  if off and kind == "tool" and off.tools[spec.name] then
    log.debug("broker: %s from session %s refused: %s", tool, session_id, off.why)
    return nil, ("%s: %s"):format(tool, off.why)
  end
  last_id = last_id + 1
  local req = Request.new(last_id, session_id, tool, kind, args or {}, opts.chan, opts.started)
  requests[req.id] = req
  log.debug("broker: request %d (%s) from session %s", req.id, tool, session_id)
  if req.chan then
    start_watch()
  end
  if off and kind == "hook" and off.hooks[spec.name] then
    req:resolve({ exit_code = 0 })
    return req.id
  end
  local timeout_ms, timeout_err = timeout_of(spec, req.args, tool)
  if timeout_err then
    -- A programmer error in the spec: the call fails rather than wait with no timeout.
    log.error("broker: request %d: %s", req.id, timeout_err)
    req:reject(timeout_err)
    return req.id
  end
  if timeout_ms then
    start_timeout(req, timeout_ms, spec.on_timeout)
  end
  vim.schedule(function()
    run_handler(req, spec)
  end)
  return req.id
end

---The state of request `id`. A settled result is given once: the request is then dropped.
---@param id integer
---@return duet.broker.PollResult
function M.poll(id)
  local req = requests[id]
  if not req then
    return { state = "error", result = ("broker: unknown request %s"):format(tostring(id)) }
  end
  if req:pending() then
    return { state = "pending" }
  end
  requests[id] = nil
  return { state = req.state, result = req.result }
end

---Withdraw request `id` (the bridge no longer wants it) and drop it: its on_cancel
---functions run with `reason` (default "cancelled") on the next turn. A settled request is
---only dropped.
---@param id integer
---@param reason? string
---@return boolean cancelled whether the request was pending
function M.cancel(id, reason)
  reason = reason_arg(reason)
  local req = requests[id]
  if not req then
    return false
  end
  requests[id] = nil
  if not req:pending() then
    return false
  end
  reason = reason or "cancelled"
  abort(req, "cancelled", reason, reason)
  return true
end

---Cancel and drop every request submitted with RPC channel `chan`, e.g. when the bridge on it
---exits. duet does this by itself once the channel closes.
---@param chan integer
---@param reason? string default "bridge gone"
---@return integer count how many requests were dropped
function M.cancel_channel(chan, reason)
  reason = reason_arg(reason)
  local ids = {}
  for id, req in pairs(requests) do
    if req.chan == chan then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    M.cancel(id, reason or "bridge gone")
  end
  return #ids
end

-- Built-in tools, prompts and hooks: their specs are in duet.broker.builtin, each with a handler that
-- `require`s its feature module only when it runs. They are registered the first time the
-- registry is used, before anything else touches it (a later registration of the same name
-- replaces them).
local builtin_loaded = false
function load_builtin()
  if builtin_loaded then
    return
  end
  -- Set first: the registrations below call back here.
  builtin_loaded = true
  local ok, err = pcall(function()
    local builtin = require("duet.broker.builtin")
    for _, spec in ipairs(builtin.tools) do
      M.register_tool(spec)
    end
    for _, spec in ipairs(builtin.prompts) do
      M.register_prompt(spec)
    end
    for _, spec in ipairs(builtin.hooks or {}) do
      M.register_hook(spec)
    end
  end)
  if not ok then
    -- Tried again on the next use, rather than run on without (some of) the built-in tools.
    builtin_loaded = false
    log.error("broker: cannot load the built-in tools: %s", tostring(err))
    error(err, 0)
  end
end

return M
