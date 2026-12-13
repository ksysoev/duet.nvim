-- duet's MCP server, the process an agent starts: `nvim -l <plugin>/bridge/mcp.lua`.
--
-- It speaks MCP (newline-delimited JSON-RPC, bridge/protocol.lua) on stdin and stdout, and
-- serves the tools and prompts of `duet.broker` in the parent editor, over msgpack-RPC on the
-- editor's socket (bridge/rpc.lua). A tool call is submitted to the broker, which gives an id
-- at once, then polled until it is settled (bridge/call.lua), so the editor never waits for the
-- bridge. The process's start, main loop and exit are bridge/boot.lua's, with the strict policy.
-- stdin and stdout are luv pipes on fd 0 and 1; each line is handled on the main loop, in order,
-- through `client:when_idle()`, and each tool call in flight is a `duet.bridge.Call` kept by its
-- JSON-RPC id, which the agent's cancel withdraws (`call:cancel`). An unknown tool is a JSON-RPC
-- INVALID_PARAMS error, and so is a name with the hook prefix "hook:", refused before any submit:
-- hooks run through bridge/hook.lua only.
--
-- Environment:
--   NVIM            the editor's socket (duet sets it in the agent's environment); required
--   DUET_SESSION    the agent session the calls come from; required
--   DUET_LOG_LEVEL  the level of stdpath("log")/duet.log, where it logs as "bridge:<pid>"
--   DUET_LUA_DIR    the directory of duet's Lua modules, when <plugin>/lua has none (bridge/boot.lua)
--   DUET_RPC_TIMEOUT_MS  how long the editor gets to answer each RPC call (default 5000)
--
-- stdout carries the protocol only: nothing else is ever written to it. A fatal error at start
-- goes to stderr and the log, and the bridge exits 1. It exits 0 when stdin closes (the agent
-- is gone; the broker then cancels its pending requests), and 1 when the editor goes away,
-- after answering each call in flight with an error. An editor that does not answer an RPC call
-- in time fails that call ("duet: the editor is not responding"); the bridge goes on. A tool call
-- waiting for its request is the exception: a poll that times out keeps the request, and the call
-- is polled again once the editor answers, so a prompt or dialog in the editor does not end it.

-- <plugin>/bridge, absolute, so the bridge runs from any cwd.
local dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))

-- boot.lua first: it puts duet's Lua modules on package.path.
local boot = dofile(dir .. "/boot.lua")
local protocol = dofile(dir .. "/protocol.lua")
local call = dofile(dir .. "/call.lua")
local log = require("duet.log")

local M = {}

---serverInfo.version: duet's version, read from this bridge's install path ("dev" in a checkout).
M.VERSION = require("duet.version").get(dir)

local bridge = boot.start()
local client = bridge.client

local stdin = vim.uv.new_pipe(false)
local stdout = vim.uv.new_pipe(false)
-- new_pipe() fails only when out of memory.
---@cast stdin -?
---@cast stdout -?
local in_ok, in_err = stdin:open(0)
local out_ok, out_err = stdout:open(1)
if not in_ok or not out_ok then
  bridge:fail(("cannot open stdin and stdout as pipes: %s"):format(tostring(in_err or out_err)))
end

---Write one encoded line to stdout.
---@param line string
local function send(line)
  local ok, err = stdout:write(line, function(write_err)
    if write_err then
      log.error("bridge: cannot write to stdout: %s", write_err)
      vim.schedule(function()
        bridge:shutdown(1, "stdout write failed")
      end)
    end
  end)
  if not ok then
    log.error("bridge: cannot write to stdout: %s", tostring(err))
    bridge:shutdown(1, "stdout write failed")
  end
end

-- The tool calls in flight, by the key of their JSON-RPC id (`id_key`).
---@type table<string, duet.bridge.Call>
local inflight = {}

---@param id string|number
---@return string
local function id_key(id)
  return type(id) .. ":" .. tostring(id)
end

---The error of a list or prompt call the editor did not answer: a timeout as
---`call.transport_error` words it, any other error as it is.
---@param err string
---@param kind? duet.bridge.ErrKind
---@return string
local function rpc_failure(err, kind)
  return kind == "timeout" and call.transport_error(client, err, kind) or err
end

-- What the broker submits a hook as (bridge/hook.lua): this prefix and the hook's name.
local HOOK_PREFIX = "hook:"

---@type duet.mcp.ToolProvider
local tools = {
  list = function()
    local res, err, kind = client:call("list_tools")
    if not res then
      return nil, rpc_failure(err, kind)
    end
    return res[1]
  end,

  call = function(name, args, ctx, done)
    -- The broker runs a hook when it is submitted as "hook:<name>"; the agent's MCP calls
    -- reach tools only, so such a name is an unknown tool, refused before any submit.
    if vim.startswith(name, HOOK_PREFIX) then
      done(nil, protocol.rpc_error(protocol.errors.INVALID_PARAMS, "broker: unknown tool: " .. name))
      return
    end
    local key = id_key(ctx.id)
    local c, err, kind
    c, err, kind = call.submit(bridge, name, args, {
      label = key,
      on_settle = function(result, settle_err)
        if inflight[key] == c then
          inflight[key] = nil
        end
        done(result, settle_err)
      end,
    })
    if not c then
      if kind == "unknown" then
        done(nil, protocol.rpc_error(protocol.errors.INVALID_PARAMS, err))
      else
        done(nil, err)
      end
      return
    end
    inflight[key] = c
  end,

  cancel = function(id, reason)
    local key = id_key(id)
    local c = inflight[key]
    if not c then
      return
    end
    inflight[key] = nil
    c:cancel(reason)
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
    local res, err, kind = client:call("list_prompts", bridge.session_id)
    if not res then
      return nil, rpc_failure(err, kind)
    end
    return res[1]
  end,

  get = function(name, args)
    local res, err, kind = client:call("get_prompt", name, args)
    if not res then
      return nil, rpc_failure(err, kind)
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
  if bridge:finished() then
    return -- ending already: nothing more is written
  end
  local calls = vim.tbl_values(inflight)
  -- In the order they were submitted.
  table.sort(calls, function(a, b)
    return a.broker_id < b.broker_id
  end)
  for _, c in ipairs(calls) do
    c:fail("duet: the editor is gone")
  end
  -- After the lines read already (queued behind a call in progress, if any), whose calls fail
  -- at once.
  vim.schedule(function()
    client:when_idle(function()
      bridge:shutdown(1, "the editor is gone")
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
      if not bridge:finished() then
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
      bridge:shutdown(1, "stdin read failed")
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
      bridge:shutdown(0, "stdin closed")
    end)
  end
end)

if not read_ok then
  bridge:fail(("cannot read stdin: %s"):format(tostring(read_err)))
end

log.debug(
  "bridge: ready in %d ms (session %s, editor %s)",
  (vim.uv.hrtime() - bridge.started) / 1e6,
  bridge.session_id,
  client.address
)

bridge:run({
  on_end = function()
    stdin:read_stop()
  end,
  flush = stdout,
})
