-- duet's MCP server, the process an agent starts: `nvim -l <plugin>/bridge/mcp.lua`.
--
-- It speaks MCP (newline-delimited JSON-RPC, bridge/protocol.lua) on stdin and stdout, and
-- serves the tools and prompts of `duet.broker` in the parent editor, over msgpack-RPC on the
-- editor's socket (bridge/rpc.lua). A tool call is submitted to the broker, which gives an id
-- at once, then polled until it is settled, so the editor never waits for the bridge.
--
-- Environment:
--   NVIM            the editor's socket (duet sets it in the agent's environment); required
--   DUET_SESSION    the agent session the calls come from; required
--   DUET_LOG_LEVEL  the level of stdpath("log")/duet.log, where it logs as "bridge:<pid>"
--   DUET_RPC_TIMEOUT_MS  how long the editor gets to answer each RPC call (default 5000)
--
-- stdout carries the protocol only: nothing else is ever written to it. A fatal error at start
-- goes to stderr and the log, and the bridge exits 1. It exits 0 when stdin closes (the agent
-- is gone; the broker then cancels its pending requests), and 1 when the editor goes away,
-- after answering each call in flight with an error. An editor that does not answer an RPC call
-- in time fails that call ("duet: the editor is not responding"); the bridge goes on. A tool call
-- waiting for its request is the exception: a poll that times out keeps the request, and the call
-- is polled again once the editor answers, so a prompt or dialog in the editor does not end it.

local started = vim.uv.hrtime()

-- <plugin>/bridge/mcp.lua, absolute, so the bridge runs from any cwd; root is <plugin>.
local script = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(vim.fs.dirname(script))
package.path = ("%s/lua/?.lua;%s/lua/?/init.lua;%s"):format(root, root, package.path)

local protocol = dofile(root .. "/bridge/protocol.lua")
local rpc = dofile(root .. "/bridge/rpc.lua")
-- The one duet module the bridge requires. With $DUET_LOG_LEVEL unset, it loads duet.config for
-- the level, which is then the default one: setup() never runs here.
local log = require("duet.log")

local M = {}

---serverInfo.version.
M.VERSION = "0.1.0"

-- The backoff of a call's polls: the first after POLL_FIRST_MS, then twice as long each time,
-- up to POLL_MAX_MS.
local POLL_FIRST_MS = 25
local POLL_MAX_MS = 200

-- One round of the main loop's wait.
local WAIT_ROUND_MS = 0x7fffffff

-- How long the queued writes to stdout get to flush before exit.
local FLUSH_MS = 1000

log.set_tag("bridge:" .. vim.fn.getpid())
log.debug("bridge: start, server %s", vim.v.servername)

local exit_code = 0
local finished = false

---End the main loop with `code`; the first call wins.
---@param code integer
---@param why string for the log
local function shutdown(code, why)
  if finished then
    return
  end
  finished = true
  exit_code = code
  log.debug("bridge: exit %d: %s", code, why)
end

---Exit with `code` the way Neovim quits, so it removes its own server socket (`v:servername`,
---which `nvim -l` listens on too) and its temp dir; `os.exit()` would leave both behind.
---@param code integer
local function exit(code)
  vim.cmd("cquit " .. code)
end

---A fatal error at start: say it on stderr and in the log, and exit 1.
---@param msg string
local function fail(msg)
  log.error("bridge: %s", msg)
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("duet bridge: " .. msg .. "\n")
  exit(1)
end

local session_id = os.getenv("DUET_SESSION")
if session_id == nil or session_id == "" then
  fail("$DUET_SESSION is not set; the bridge must be started by duet")
end
---@cast session_id string

---The deadline of each RPC call: `$DUET_RPC_TIMEOUT_MS`, else rpc's default.
---@return integer
local function rpc_timeout()
  local text = os.getenv("DUET_RPC_TIMEOUT_MS")
  if text == nil or text == "" then
    return rpc.TIMEOUT_MS
  end
  local ms = tonumber(text)
  if ms == nil or ms < 1 or ms > rpc.MAX_TIMEOUT_MS or ms ~= math.floor(ms) then
    log.warn(
      "bridge: $DUET_RPC_TIMEOUT_MS is not an integer from 1 to %d: %s; using %d",
      rpc.MAX_TIMEOUT_MS,
      text,
      rpc.TIMEOUT_MS
    )
    return rpc.TIMEOUT_MS
  end
  return ms
end

local client, connect_err = rpc.connect(nil, { timeout_ms = rpc_timeout() })
if not client then
  fail(connect_err)
end
---@cast client duet.bridge.Client

local stdin = vim.uv.new_pipe(false)
local stdout = vim.uv.new_pipe(false)
-- new_pipe() fails only when out of memory.
---@cast stdin -?
---@cast stdout -?
local in_ok, in_err = stdin:open(0)
local out_ok, out_err = stdout:open(1)
if not in_ok or not out_ok then
  fail(("cannot open stdin and stdout as pipes: %s"):format(tostring(in_err or out_err)))
end

---Write one encoded line to stdout.
---@param line string
local function send(line)
  local ok, err = stdout:write(line, function(write_err)
    if write_err then
      log.error("bridge: cannot write to stdout: %s", write_err)
      vim.schedule(function()
        shutdown(1, "stdout write failed")
      end)
    end
  end)
  if not ok then
    log.error("bridge: cannot write to stdout: %s", tostring(err))
    shutdown(1, "stdout write failed")
  end
end

---@class duet.bridge.Call       -- a tool call in flight
---@field key string             -- of its JSON-RPC id (`id_key`)
---@field broker_id integer
---@field tool string
---@field done duet.mcp.Done
---@field delay integer          -- before the next poll, ms

---@type table<string, duet.bridge.Call>
local inflight = {}

---@param id string|number
---@return string
local function id_key(id)
  return type(id) .. ":" .. tostring(id)
end

---Settle call `key` with `done(result, err)` and forget it.
---@param key string
---@param result? string
---@param err? string|duet.mcp.Error
local function settle(key, result, err)
  local call = inflight[key]
  if not call then
    return
  end
  inflight[key] = nil
  log.debug("bridge: call %s (%s, request %d) settled%s", key, call.tool, call.broker_id, err and ": error" or "")
  call.done(result, err)
end

---Whether `call` is still the one in flight with its id: not settled or cancelled since (a
---later call may have its id), and the bridge is not ending.
---@param call duet.bridge.Call
---@return boolean
local function current(call)
  return not finished and inflight[call.key] == call
end

---The error a tool call gets when the editor could not be asked: "duet: the editor is gone"
---once it is, as `on_close` answers the calls in flight; "duet: the editor is not responding"
---when it did not answer in time; else the RPC error.
---@param err string|nil the error of a call that gave no results, which always has one
---@param kind? duet.bridge.ErrKind
---@return string
local function transport_error(err, kind)
  ---@cast err string
  log.warn("bridge: %s", err)
  if client:closed() then
    return "duet: the editor is gone"
  end
  if kind == "timeout" then
    return "duet: the editor is not responding"
  end
  return "duet: " .. err
end

local poll

---Poll `call` once its delay is over; again after a longer delay while it is pending, or while
---the editor does not answer. Each call has its own chain, which ends once the call is no
---longer current.
---@param call duet.bridge.Call
local function schedule_poll(call)
  if not current(call) then
    return
  end
  local delay = call.delay
  call.delay = math.min(delay * 2, POLL_MAX_MS)
  vim.defer_fn(function()
    -- After the call in progress, if any: the wait for its answer runs timers like this one.
    client:when_idle(function()
      poll(call)
    end)
  end, delay)
end

---Poll `call` once. While the editor does not answer (a call timed out, `responding()`), the
---poll waits for it rather than calling: the request stays pending in the editor, and a poll
---that timed out is tried again, so a blocked editor (a prompt, a dialog) does not end the call.
---@param call duet.bridge.Call
poll = function(call)
  if not current(call) then
    return -- cancelled, answered since (the editor went away), or the bridge is ending
  end
  if not client:closed() and not client:responding() then
    schedule_poll(call)
    return
  end
  local key = call.key
  local res, err, kind = client:call("poll", call.broker_id)
  if not current(call) then
    return
  end
  if not res and kind == "timeout" and not client:closed() then
    log.warn("bridge: %s; request %d is kept, polled again once it answers", err, call.broker_id)
    schedule_poll(call)
    return
  end
  if not res then
    if not client:closed() then
      -- The editor is still there: withdraw the request, so it does not stay pending. Not
      -- waited for: an editor that did not answer the poll may not answer this either.
      local _, cancel_err = client:notify("cancel", call.broker_id, "bridge: poll failed")
      if cancel_err then
        log.warn("bridge: cancel of request %d failed: %s", call.broker_id, cancel_err)
      end
    end
    settle(key, nil, transport_error(err, kind))
    return
  end
  local answer = res[1] or {}
  if answer.state == "pending" then
    schedule_poll(call)
  elseif answer.state == "done" then
    settle(key, answer.result)
  elseif answer.state == "cancelled" then
    settle(key, nil, "cancelled: " .. (answer.result or "cancelled"))
  else
    settle(key, nil, answer.result or (call.tool .. ": failed"))
  end
end

---@type duet.mcp.ToolProvider
local tools = {
  list = function()
    local res, err, kind = client:call("list_tools")
    if not res then
      return nil, kind == "timeout" and transport_error(err, kind) or err
    end
    return res[1]
  end,

  call = function(name, args, ctx, done)
    local res, err, kind = client:call("submit", session_id, name, args, { chan = client.remote_chan })
    if not res then
      done(nil, transport_error(err, kind))
      return
    end
    local broker_id = res[1]
    if broker_id == nil then
      if res[3] == "unknown" then
        done(nil, protocol.rpc_error(protocol.errors.INVALID_PARAMS, res[2]))
      else
        done(nil, res[2] or (name .. ": failed"))
      end
      return
    end
    local key = id_key(ctx.id)
    log.debug("bridge: call %s (%s) is request %d", key, name, broker_id)
    local call = { key = key, broker_id = broker_id, tool = name, done = done, delay = POLL_FIRST_MS }
    inflight[key] = call
    schedule_poll(call)
  end,

  cancel = function(id, reason)
    local key = id_key(id)
    local call = inflight[key]
    if not call then
      return
    end
    inflight[key] = nil
    log.debug("bridge: call %s (%s, request %d) cancelled by the agent", key, call.tool, call.broker_id)
    -- Not waited for: past a deadline the editor would skip it, and the request would stay.
    local _, err = client:notify("cancel", call.broker_id, reason)
    if err then
      log.warn("bridge: cancel of request %d failed: %s", call.broker_id, err)
    end
  end,
}

---A broker error of `get_prompt` as the protocol takes it: the kinds "unknown" and
---"invalid_params" are JSON-RPC INVALID_PARAMS errors, any other an internal error.
---@param err? string
---@param kind? string
---@return string|duet.mcp.Error
local function prompt_error(err, kind)
  err = err or "the prompt failed"
  if kind == "unknown" or kind == "invalid_params" then
    return protocol.rpc_error(protocol.errors.INVALID_PARAMS, err)
  end
  return err
end

---@type duet.mcp.PromptProvider
local prompts = {
  list = function()
    local res, err, kind = client:call("list_prompts")
    if not res then
      return nil, kind == "timeout" and transport_error(err, kind) or err
    end
    return res[1]
  end,

  get = function(name, args)
    local res, err, kind = client:call("get_prompt", name, args)
    if not res then
      return nil, kind == "timeout" and transport_error(err, kind) or err
    end
    if res[1] == nil then
      return nil, prompt_error(res[2], res[3])
    end
    return res[1]
  end,
}

local server = protocol.Server.new({ name = "duet", version = M.VERSION, tools = tools, prompts = prompts })

-- The editor went away: answer every call in flight (fail open toward the agent), then exit.
-- The exit waits a turn, so lines read already are still handled: their calls fail at once.
client:on_close(function()
  if finished then
    return -- ending already: nothing more is written
  end
  local keys = vim.tbl_keys(inflight)
  -- In the order they were submitted.
  table.sort(keys, function(a, b)
    return inflight[a].broker_id < inflight[b].broker_id
  end)
  for _, key in ipairs(keys) do
    settle(key, nil, "duet: the editor is gone")
  end
  -- After the lines read already (queued behind a call in progress, if any), whose calls fail
  -- at once.
  vim.schedule(function()
    client:when_idle(function()
      shutdown(1, "the editor is gone")
    end)
  end)
end)

---Handle one line from stdin on the main loop, unless the bridge is ending. Lines are handled
---in the order they came, each after the RPC call in progress (`when_idle`): the wait for an
---answer runs scheduled callbacks like this one.
---@param line string
local function handle(line)
  vim.schedule(function()
    client:when_idle(function()
      if not finished then
        server:handle_line(line, send)
      end
    end)
  end)
end

-- The pieces of a line read so far, its newline not yet: each chunk is searched once.
local partial = {}
local read_ok, read_err = stdin:read_start(function(err, data)
  if err then
    log.error("bridge: cannot read stdin: %s", err)
    vim.schedule(function()
      shutdown(1, "stdin read failed")
    end)
  elseif data then
    local from = 1
    while true do
      local nl = data:find("\n", from, true)
      if not nl then
        break
      end
      partial[#partial + 1] = data:sub(from, nl - 1)
      handle(table.concat(partial))
      partial = {}
      from = nl + 1
    end
    if from <= #data then
      partial[#partial + 1] = data:sub(from)
    end
  else
    if #partial > 0 then
      handle(table.concat(partial))
      partial = {}
    end
    vim.schedule(function()
      shutdown(0, "stdin closed")
    end)
  end
end)

if not read_ok then
  fail(("cannot read stdin: %s"):format(tostring(read_err)))
end

log.debug(
  "bridge: ready in %d ms (session %s, editor %s)",
  (vim.uv.hrtime() - started) / 1e6,
  session_id,
  client.address
)

-- vim.wait() takes a timeout that fits in an int (math.huge does not on every build), so wait
-- in long rounds.
while not finished do
  vim.wait(WAIT_ROUND_MS, function()
    return finished
  end, 50)
end

stdin:read_stop()
local flushed = false
stdout:shutdown(function()
  flushed = true
end)
vim.wait(FLUSH_MS, function()
  return flushed
end, 10)
client:close()
exit(exit_code)
