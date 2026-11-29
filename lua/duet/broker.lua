---@brief The broker: MCP tools and prompts, and the tool requests the bridge has submitted.
--- The bridge (`bridge/mcp.lua`) lists tools and prompts here and runs a tool call in three
--- steps over RPC: `submit` gives it an id at once, `poll` tells it whether the request is
--- settled, and `cancel` withdraws it. A tool's handler runs on the main loop and settles its
--- request when it can, e.g. once the user has acted, so the editor never waits for it.
--- Nothing is registered when this module loads: built-in tools and prompts are registered
--- at the bottom of this file, with closures that `require` their feature module only when
--- they run, so that lazy loading keeps working. See |duet-broker|.

local log = require("duet.log")

local M = {}

-- How often the bridges' RPC channels are checked while a request has one.
local WATCH_INTERVAL_MS = 1000

---@class duet.broker.ToolSpec
---@field name string                -- no whitespace
---@field title? string
---@field description? string
---@field input_schema? table        -- JSON Schema of the arguments
---@field timeout_ms? integer        -- a request not settled by then fails ("<tool>: timed out after N ms")
---Runs on the main loop, on the turn after `submit`. Returns the result text, `nil, err` to
---fail, or nothing to settle `req` later with `req:resolve()` or `req:reject()`.
---@field handler fun(args: table, req: duet.broker.Request): string|nil, string|nil

---@class duet.broker.PromptSpec
---@field name string                -- no whitespace
---@field title? string
---@field description? string
---@field arguments? duet.mcp.PromptArgument[]
---Returns the prompt (one user message, or a whole `prompts/get` result), or `nil, err`.
---@field handler fun(args: table<string, string>): string|duet.mcp.PromptResult|nil, string|nil

---@alias duet.broker.State "pending"|"done"|"error"|"cancelled"

---@class duet.broker.PollResult
---@field state duet.broker.State
---@field result? string             -- the text when done, the message on an error, the reason when cancelled

---@class duet.broker.SubmitOpts
---@field chan? integer              -- the bridge's RPC channel: its requests are cancelled once it closes

---@class duet.broker.Request
---@field id integer
---@field session_id string
---@field tool string
---@field args table
---@field chan? integer
---@field state duet.broker.State
---@field result? string
---@field cancel_reason? string      -- why it was cancelled, or "timeout"
---@field private cancel_fns fun(reason: string)[]
---@field private timer? uv.uv_timer_t
local Request = {}
Request.__index = Request

---@type table<string, duet.broker.ToolSpec>
local tools = {}
---@type table<string, duet.broker.PromptSpec>
local prompts = {}
---@type table<integer, duet.broker.Request>
local requests = {}
local last_id = 0
---@type duet.Poll|nil
local watch

---@param id integer
---@param session_id string
---@param tool string
---@param args table
---@param chan? integer
---@return duet.broker.Request
function Request.new(id, session_id, tool, args, chan)
  return setmetatable({
    id = id,
    session_id = session_id,
    tool = tool,
    args = args,
    chan = chan,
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
local function stop_timer(req)
  local timer = req.timer
  req.timer = nil
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

---Settle the request, or log why it cannot be.
---@param req duet.broker.Request
---@param state duet.broker.State
---@param result string
---@param what string the call, for the log
---@return boolean settled
local function settle(req, state, result, what)
  if not req:pending() then
    log.warn("broker: request %d (%s) is %s already; %s ignored", req.id, req.tool, req.state, what)
    return false
  end
  req.state = state
  req.result = result
  stop_timer(req)
  log.debug("broker: request %d (%s) %s", req.id, req.tool, state)
  return true
end

---Settle the request with `text` as its result. Ignored, with a log entry, when it is no
---longer pending.
---@param text string
---@return boolean settled
function Request:resolve(text)
  if type(text) ~= "string" then
    error(("broker: resolve() needs a string, got a %s"):format(type(text)), 2)
  end
  return settle(self, "done", text, "resolve")
end

---Fail the request with `err` as its message. Ignored, with a log entry, when it is no
---longer pending.
---@param err any
---@return boolean settled
function Request:reject(err)
  return settle(self, "error", tostring(err), "reject")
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

---Call `fn(reason)` when the request is cancelled or times out (reason "timeout"). Several
---may be added. On a request cancelled already, `fn` runs on the next event-loop turn.
---@param fn fun(reason: string)
function Request:on_cancel(fn)
  vim.validate("fn", fn, "function")
  if self.cancel_reason then
    local reason = self.cancel_reason
    vim.schedule(function()
      call_cancel_fn(self, fn, reason)
    end)
    return
  end
  if self:pending() then
    table.insert(self.cancel_fns, fn)
  end
end

---End a pending request as `state` and run its on_cancel functions with `reason`. The state
---is set first, so a function that settles the request again is ignored.
---@param req duet.broker.Request
---@param state duet.broker.State
---@param result string
---@param reason string
local function abort(req, state, result, reason)
  req.state = state
  req.result = result
  req.cancel_reason = reason
  stop_timer(req)
  log.debug("broker: request %d (%s) %s: %s", req.id, req.tool, state, reason)
  local fns = req.cancel_fns
  req.cancel_fns = {}
  for _, fn in ipairs(fns) do
    call_cancel_fn(req, fn, reason)
  end
end

---@param spec table
---@param what string "tool" or "prompt"
local function validate_spec(spec, what)
  vim.validate("spec", spec, "table")
  vim.validate("spec.name", spec.name, "string")
  vim.validate("spec.title", spec.title, "string", true)
  vim.validate("spec.description", spec.description, "string", true)
  vim.validate("spec.handler", spec.handler, "function")
  if spec.name == "" or spec.name:find("%s") then
    error(("broker: invalid %s name %q"):format(what, spec.name), 3)
  end
end

---Register an MCP tool. Registering an existing name replaces it.
---@param spec duet.broker.ToolSpec
function M.register_tool(spec)
  validate_spec(spec, "tool")
  vim.validate("spec.input_schema", spec.input_schema, "table", true)
  vim.validate("spec.timeout_ms", spec.timeout_ms, "number", true)
  if spec.timeout_ms and (spec.timeout_ms <= 0 or spec.timeout_ms % 1 ~= 0) then
    error(("broker: tool %s: timeout_ms must be a positive integer"):format(spec.name), 2)
  end
  tools[spec.name] = spec
end

---Remove a tool. Removing an unknown name does nothing. Its pending requests run on.
---@param name string
function M.unregister_tool(name)
  tools[name] = nil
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
  validate_spec(spec, "prompt")
  vim.validate("spec.arguments", spec.arguments, "table", true)
  prompts[spec.name] = spec
end

---Remove a prompt. Removing an unknown name does nothing.
---@param name string
function M.unregister_prompt(name)
  prompts[name] = nil
end

---The registered prompts, sorted by name, as the MCP server lists them (copies).
---@return duet.mcp.Prompt[]
function M.list_prompts()
  return vim.tbl_map(function(name)
    local spec = prompts[name]
    return {
      name = name,
      title = spec.title,
      description = spec.description,
      arguments = vim.deepcopy(spec.arguments),
    }
  end, sorted_names(prompts))
end

---Run prompt `name` with `args`, at once.
---@param name string
---@param args? table<string, string>
---@return string|duet.mcp.PromptResult|nil prompt
---@return string|nil err e.g. "broker: unknown prompt: x", or "<name>: <why it failed>"
function M.get_prompt(name, args)
  local spec = prompts[name]
  if not spec then
    return nil, "broker: unknown prompt: " .. tostring(name)
  end
  local ok, prompt, err = pcall(spec.handler, args or {})
  if not ok then
    log.warn("broker: prompt %s failed: %s", name, tostring(prompt))
    return nil, ("%s: %s"):format(name, tostring(prompt))
  end
  if prompt == nil then
    return nil, err ~= nil and tostring(err) or ("%s: the prompt returned nothing"):format(name)
  end
  if type(prompt) ~= "string" and type(prompt) ~= "table" then
    return nil, ("%s: the prompt returned a %s"):format(name, type(prompt))
  end
  return prompt
end

---@param chan integer
---@return boolean
local function chan_open(chan)
  local ok, info = pcall(vim.api.nvim_get_chan_info, chan)
  return ok and next(info) ~= nil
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

---Cancel the requests of every closed channel. Done once no request has a channel.
---@return boolean
local function check_channels()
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
  return not any_chan()
end

-- Watch the requests' channels, unless that is already done.
local function start_watch()
  if watch and watch:pending() then
    return
  end
  watch = require("duet.util").poll(nil, check_channels, function(err)
    watch = nil
    if err then
      log.error("broker: %s", err)
    end
  end, { interval_ms = WATCH_INTERVAL_MS, later = true, name = "broker: bridge watch" })
end

---@param req duet.broker.Request
---@param timeout_ms integer
local function start_timer(req, timeout_ms)
  local timer, err = vim.uv.new_timer()
  if not timer then
    log.error("broker: request %d (%s): cannot start its timeout: %s", req.id, req.tool, tostring(err))
    return
  end
  req.timer = timer
  timer:start(
    timeout_ms,
    0,
    vim.schedule_wrap(function()
      if req:pending() then
        abort(req, "error", ("%s: timed out after %d ms"):format(req.tool, timeout_ms), "timeout")
      end
    end)
  )
end

---@param req duet.broker.Request
---@param spec duet.broker.ToolSpec
local function run_handler(req, spec)
  if not req:pending() then
    return
  end
  local ok, result, err = pcall(spec.handler, req.args, req)
  if not ok then
    log.warn("broker: tool %s failed: %s", req.tool, tostring(result))
    req:reject(("%s: %s"):format(req.tool, tostring(result)))
  elseif result ~= nil then
    if type(result) == "string" then
      req:resolve(result)
    else
      req:reject(("%s: the handler returned a %s"):format(req.tool, type(result)))
    end
  elseif err ~= nil then
    req:reject(err)
  end
end

---Submit a call of `tool`. The handler runs on the next event-loop turn; the id comes back
---at once.
---@param session_id string the agent session the call comes from
---@param tool string
---@param args? table
---@param opts? duet.broker.SubmitOpts
---@return integer|nil id
---@return string|nil err e.g. "broker: unknown tool: x"
function M.submit(session_id, tool, args, opts)
  vim.validate("session_id", session_id, "string")
  vim.validate("tool", tool, "string")
  vim.validate("args", args, "table", true)
  vim.validate("opts", opts, "table", true)
  opts = opts or {}
  vim.validate("opts.chan", opts.chan, "number", true)
  local spec = tools[tool]
  if not spec then
    return nil, "broker: unknown tool: " .. tool
  end
  last_id = last_id + 1
  local req = Request.new(last_id, session_id, tool, args or {}, opts.chan)
  requests[req.id] = req
  log.debug("broker: request %d (%s) from session %s", req.id, tool, session_id)
  if spec.timeout_ms then
    start_timer(req, spec.timeout_ms)
  end
  if req.chan then
    start_watch()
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

---Cancel request `id` and drop it: its on_cancel functions run with `reason` (default
---"cancelled"). A settled request is only dropped.
---@param id integer
---@param reason? string
---@return boolean cancelled whether the request was pending
function M.cancel(id, reason)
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

-- Built-in tools and prompts. Each is registered here with a handler that `require`s its
-- feature module only when it runs (open_file #14, get_context #14, show #15, …).

return M
