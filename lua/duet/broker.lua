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
---@field name string                -- 1 to 128 of A-Z a-z 0-9 _ - . (MCP tool names)
---@field title? string
---@field description? string
---@field input_schema? table        -- JSON Schema of the arguments
---@field timeout_ms? integer        -- a request not settled by then fails ("<tool>: timed out after N ms")
---Runs on the main loop, on the turn after `submit`. Returns the result text, `nil, err` to
---fail, or nothing to settle `req` later with `req:resolve()` or `req:reject()`.
---@field handler fun(args: table, req: duet.broker.Request): string|nil, string|nil

---@class duet.broker.PromptSpec
---@field name string                -- 1 to 128 of A-Z a-z 0-9 _ - . (MCP tool names)
---@field title? string
---@field description? string
---@field arguments? duet.mcp.PromptArgument[]
---Returns the prompt (one user message, or a whole `prompts/get` result), or `nil, err, kind?`
---(kind "unknown" or "invalid_params", for the JSON-RPC error).
---@field handler fun(args: table<string, string>): string|duet.mcp.PromptResult|nil, string|nil, duet.broker.ErrorKind|nil

---@alias duet.broker.State "pending"|"done"|"error"|"cancelled"

---@class duet.broker.PollResult
---@field state duet.broker.State
---@field result? string             -- the text when done, the message on an error, the reason when cancelled

---What a failed `submit` or `get_prompt` was about, so the bridge can answer with the right
---JSON-RPC error: "unknown" (no such tool or prompt), "invalid_params" (a required prompt
---argument missing), or nil (the prompt itself failed).
---@alias duet.broker.ErrorKind "unknown"|"invalid_params"

---@class duet.broker.SubmitOpts
---A bridge passes its RPC channel: its requests are cancelled and dropped once it closes.
---Without it, a request stays until it is polled after settling, or cancelled.
---@field chan? integer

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
---@field private timeout? duet.Poll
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
  stop_timeout(req)
  log.debug("broker: request %d (%s) %s", req.id, req.tool, state)
  return true
end

---Settle the request with `text` as its result. Ignored, with a log entry, when it is no
---longer pending. A `text` that is not a string is a programmer error: the request fails
---("<tool>: resolve() needs a string, got a <type>") so the bridge is not left waiting, and
---the error is raised.
---@param text string
---@return boolean settled
function Request:resolve(text)
  if type(text) ~= "string" then
    local msg = ("resolve() needs a string, got a %s"):format(type(text))
    settle(self, "error", ("%s: %s"):format(self.tool, msg), "resolve")
    error("broker: " .. msg, 2)
  end
  return settle(self, "done", text, "resolve")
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
---@param what string "tool" or "prompt"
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

---Register an MCP tool. Registering an existing name replaces it.
---@param spec duet.broker.ToolSpec
function M.register_tool(spec)
  validate_spec(spec, "tool")
  vim.validate("spec.input_schema", spec.input_schema, "table", true)
  vim.validate("spec.timeout_ms", spec.timeout_ms, "number", true)
  if spec.timeout_ms and (spec.timeout_ms <= 0 or spec.timeout_ms % 1 ~= 0) then
    error(("broker: tool %s: timeout_ms must be a positive integer"):format(spec.name), 2)
  end
  -- A copy, so the caller changing its table later changes nothing here.
  tools[spec.name] = {
    name = spec.name,
    title = spec.title,
    description = spec.description,
    input_schema = vim.deepcopy(spec.input_schema),
    timeout_ms = spec.timeout_ms,
    handler = spec.handler,
  }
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
---@return string|nil err e.g. "broker: unknown prompt: x", "x: missing argument: file", or
---  "<name>: <why it failed>"
---@return duet.broker.ErrorKind|nil kind "unknown" or "invalid_params": from the broker (the
---  handler did not run), or from the handler's third return value
function M.get_prompt(name, args)
  if args == vim.NIL then
    args = nil
  end
  vim.validate("args", args, "table", true)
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

---@param req duet.broker.Request
---@param timeout_ms integer
local function start_timeout(req, timeout_ms)
  local handle = require("duet.util").poll(timeout_ms, function()
    return not req:pending()
  end, function(err, timed_out)
    req.timeout = nil
    if err then
      log.error("broker: request %d (%s): its timeout failed: %s", req.id, req.tool, err)
    elseif timed_out and req:pending() then
      abort(req, "error", ("%s: timed out after %d ms"):format(req.tool, timeout_ms), "timeout")
    end
  end, { later = true, interval_ms = timeout_ms, name = ("broker: request %d (%s) timeout"):format(req.id, req.tool) })
  -- A poll that ended at once (no timer) has called back already.
  req.timeout = handle:pending() and handle or nil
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
    -- A handler that settled its request before it threw (e.g. a resolve() with a
    -- non-string, which fails it first) keeps that state.
    if req:pending() then
      req:reject(("%s: %s"):format(req.tool, error_text(result) or "failed"))
    end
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
---@return duet.broker.ErrorKind|nil kind "unknown" for an unknown tool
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
  local spec = tools[tool]
  if not spec then
    return nil, "broker: unknown tool: " .. tool, "unknown"
  end
  last_id = last_id + 1
  local req = Request.new(last_id, session_id, tool, args or {}, opts.chan)
  requests[req.id] = req
  log.debug("broker: request %d (%s) from session %s", req.id, tool, session_id)
  if spec.timeout_ms then
    start_timeout(req, spec.timeout_ms)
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

-- Built-in tools and prompts. Each is registered here with a handler that `require`s its
-- feature module only when it runs (open_file #14, get_context #14, show #15,
-- request_review #21, …).

M.register_tool({
  name = "duet_ping",
  title = "Ping duet",
  description = "Check that duet's connection to the user's Neovim works. Returns pong and the Neovim version.",
  handler = function()
    return ("pong (Neovim %s)"):format(tostring(vim.version()))
  end,
})

M.register_tool({
  name = "open_file",
  title = "Open a file in the editor",
  description = "Show the user a file, or lines of it, in their Neovim editor. Call it when you point the "
    .. 'user at code ("the bug is here", "this is the function that handles X") so they see it '
    .. "without searching. The file opens in their code window with the cursor on `line`; "
    .. "`line`..`end_line` is highlighted for a few seconds. The user's focus stays where it was "
    .. "(e.g. in this terminal) unless `focus` is true; but when this terminal floats over the "
    .. "editor, it is hidden so the file can be seen, and the focus goes to the file (the user "
    .. "opens the terminal again to reply). `path` is relative to the project root, "
    .. "or absolute (a file outside the project opens too). Returns what was opened, e.g. "
    .. '"opened src/main.lua:10-20" (the lines clamped to the file), or an error for a missing '
    .. "file or a directory.",
  input_schema = {
    type = "object",
    properties = {
      path = { type = "string", description = "The file: relative to the project root, or absolute." },
      line = { type = "integer", minimum = 1, description = "1-based line to put the cursor on." },
      end_line = {
        type = "integer",
        minimum = 1,
        description = "Last line of the range to highlight (at least `line`; needs `line`).",
      },
      focus = {
        type = "boolean",
        description = "Move the user's focus to the file. Default false: only when they asked to go there.",
      },
    },
    required = { "path" },
  },
  handler = function(args, req)
    return require("duet.tools.open_file").call(args, req)
  end,
})

M.register_tool({
  name = "get_context",
  title = "Read the editor's context",
  description = "Read what the user is looking at in their Neovim editor: the file and cursor line of their "
    .. "code window, their selection and its file's diagnostics. Call it when the user refers to "
    .. 'the editor without details ("this", "here", "this function", "the selection", "fix '
    .. 'this error"). The selection is the one shown now, else the last one they made in that file, '
    .. "which may be old: check it fits what they ask. Returns one section per `include` name, "
    .. 'e.g. "this: src/main.lua:L42", "selection:" with a path:L10-L20 line and a code block, '
    .. '"diagnostics:" with one line each; "(none)" when a section is empty. Paths are relative '
    .. "to the project root.",
  input_schema = {
    type = "object",
    properties = {
      include = {
        type = "array",
        items = { type = "string" },
        description = 'What to read (default ["this", "selection", "diagnostics"]): this (file '
          .. "and cursor line), file, selection, diagnostics (the file's), diagnostics_all (every "
          .. "buffer's), quickfix, buffers (the open files).",
      },
    },
  },
  handler = function(args, req)
    return require("duet.tools.get_context").call(args, req)
  end,
})

M.register_tool({
  name = "show",
  title = "Show a document in the editor",
  description = "Show the user a document in a buffer of their Neovim editor, next to their code. Call it "
    .. "for longer content they should read in the editor rather than in this terminal: explanations, "
    .. 'tables, reports, summaries, or when they ask to see something "in a buffer". `content` is '
    .. "markdown by default (set `filetype` for another kind). A call with the same `title` replaces "
    .. "the document shown under it (unless `reuse` is false). Or give `path` instead of `content` to "
    .. "show a file read-only (relative to the project root, or absolute). The user's focus stays "
    .. 'where it was unless `focus` is true. Returns "shown" at once, or an error for bad '
    .. "arguments or a missing file. The user can reopen recent documents later.",
  input_schema = {
    type = "object",
    properties = {
      title = { type = "string", description = "The document's name, one line: the same title replaces it." },
      content = { type = "string", description = "The text to show (give content or path, not both)." },
      path = {
        type = "string",
        description = "A file to show read-only instead: relative to the project root, or absolute.",
      },
      filetype = { type = "string", description = 'Filetype of `content` (default "markdown").' },
      reuse = {
        type = "boolean",
        description = "Replace the document with the same title (default true); false opens another.",
      },
      focus = {
        type = "boolean",
        description = "Move the user's focus to the document. Default false: only when they asked to go there.",
      },
    },
    required = { "title" },
  },
  handler = function(args, req)
    return require("duet.tools.show").call(args, req)
  end,
})

M.register_tool({
  name = "request_review",
  title = "Ask the user to review changes",
  description = "Ask the user to review your changes in their Neovim editor, and wait for their "
    .. "review. Call it when the user asks you to request their review (or to make a change and "
    .. "then have it reviewed). A review of the changes opens in a new tab and the call blocks "
    .. "until the user submits it, which may take many minutes. By default the review shows the "
    .. "uncommitted changes, untracked files included; `base` (and `against`) or `staged` choose "
    .. "other changes, as git diff does. Returns the user's annotations in the revdiff format: "
    .. "each starts with a header line, `## path:43 (+)` for a line of the new file, `## path:43-67 "
    .. "(+)` for a range, `## path:18 (-)` for a removed line (old-file numbering) or `## path` for "
    .. "the whole file, followed by the comment. Apply every annotation, then call request_review "
    .. 'again, until it returns "No annotations. The user approved the changes." A result of '
    .. '"The user closed the review without comments." means they ended the review: stop and '
    .. "ask them how to go on. Only one review per session at a time: a second call while "
    .. "one is open is an error.",
  input_schema = {
    type = "object",
    properties = {
      description = {
        type = "string",
        description = "What you changed and why, in a line or a few: shown at the top of the review.",
      },
      base = {
        type = "string",
        description = 'Review against this ref instead of the uncommitted changes: a ref, "A..B" or '
          .. '"A...B"; "default" is the default branch.',
      },
      against = { type = "string", description = "The second ref, with `base` (default: the worktree)." },
      staged = { type = "boolean", description = "Review the staged changes (the index) instead." },
      untracked = {
        type = "boolean",
        description = "Include untracked files when the worktree is reviewed (default true).",
      },
      files = {
        type = "array",
        items = { type = "string" },
        description = "Only these paths, relative to the project root.",
      },
    },
  },
  handler = function(args, req)
    return require("duet.tools.request_review").call(args, req)
  end,
})

M.register_prompt({
  name = "review",
  title = "Review loop",
  description = "Ask for the user's review of the current changes and apply it until they approve.",
  handler = function()
    return "Call request_review for the current changes, apply every annotation, then call it again until "
      .. "there are none. If the user closes the review without comments, stop and ask them how to go on."
  end,
})

return M
