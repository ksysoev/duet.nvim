-- The bridge's RPC client of the parent editor: a msgpack-RPC channel on the editor's socket
-- ($NVIM, which duet sets in the agent's environment), and calls of `duet.broker` over it.
--
-- Shared by the bridge processes (bridge/mcp.lua, and bridge/hook.lua later), which run with
-- `nvim -l` and load it with `dofile`:
--
--   local rpc = dofile(".../bridge/rpc.lua")
--   local client, err = rpc.connect()          -- $NVIM
--   local res = client:call("submit", session_id, "open_file", args, { chan = client.remote_chan })
--   -- res = { n = 3, nil, "broker: unknown tool: open_file", "unknown" }
--
-- It never writes to stdout: stdout belongs to the MCP protocol.

local M = {}

-- How often `on_close` checks the channel, by default.
local CLOSE_CHECK_MS = 200

---@class duet.bridge.Results        -- every value a broker function returned, nils in place
---@field n integer                  -- how many: `unpack(res, 1, res.n)`

---@class duet.bridge.Client
---@field chan integer               -- the channel, in this process
---@field remote_chan integer        -- the same channel as the parent sees it (`chan` for `broker.submit`)
---@field address string
---@field private is_closed boolean
---@field private owner_closed boolean  -- close() was called: no more calls, no on_close
---@field private timer? uv.uv_timer_t
---@field private close_fns fun()[]
local Client = {}
Client.__index = Client
M.Client = Client

-- Runs in the parent: calls `require("duet.broker")[name]` with the arguments and returns every
-- value it returned as a list, `{ count, value… }`, with `vim.NIL` for a nil (nvim_exec_lua
-- gives back one value, and a nil would end a list early). The arguments come the same way.
local CALL = [[
  local name, n, args = ...
  for i = 1, n do
    if args[i] == vim.NIL then
      args[i] = nil
    end
  end
  local out = vim.F.pack_len(require("duet.broker")[name](unpack(args, 1, n)))
  local list = { out.n }
  for i = 1, out.n do
    if out[i] == nil then
      list[i + 1] = vim.NIL
    else
      list[i + 1] = out[i]
    end
  end
  return list
]]

---The socket mode of an address: "tcp" for `host:port`, else "pipe" (a Unix socket or a
---Windows named pipe).
---@param address string
---@return "tcp"|"pipe"
local function mode_of(address)
  if address:match("^[^/\\].*:%d+$") then
    return "tcp"
  end
  return "pipe"
end

---Connect to the parent editor at `address`, default `$NVIM`. Call it from the main loop.
---@param address? string
---@return duet.bridge.Client|nil client
---@return string|nil err e.g. "rpc: $NVIM is not set; the bridge must be started by duet"
function M.connect(address)
  if address == nil then
    address = os.getenv("NVIM")
  end
  if address == nil or address == "" then
    return nil, "rpc: $NVIM is not set; the bridge must be started by duet"
  end
  local ok, chan = pcall(vim.fn.sockconnect, mode_of(address), address, { rpc = true })
  if not ok or type(chan) ~= "number" or chan <= 0 then
    return nil, ("rpc: cannot connect to %s: %s"):format(address, ok and "no channel" or tostring(chan))
  end
  local info_ok, info = pcall(vim.rpcrequest, chan, "nvim_get_api_info")
  if not info_ok or type(info) ~= "table" or type(info[1]) ~= "number" then
    pcall(vim.fn.chanclose, chan)
    return nil, ("rpc: cannot read the channel id from %s: %s"):format(address, tostring(info))
  end
  return setmetatable({
    chan = chan,
    remote_chan = info[1],
    address = address,
    is_closed = false,
    owner_closed = false,
    close_fns = {},
  }, Client)
end

---Whether the channel is closed, e.g. because the parent exited. Once true, it stays true.
---@return boolean
function Client:closed()
  if not self.is_closed then
    local ok, info = pcall(vim.api.nvim_get_chan_info, self.chan)
    -- A closed channel's info is empty.
    self.is_closed = not ok or next(info) == nil
  end
  return self.is_closed
end

---Run the `on_close` functions once, and stop watching.
---@param self duet.bridge.Client
local function fire_close(self)
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
  local fns = self.close_fns
  self.close_fns = {}
  for _, fn in ipairs(fns) do
    fn()
  end
end

---Whether an error of `vim.rpcrequest` says the channel is lost: the peer closed it during the
---request ("ch N was closed by the peer"), or it is gone ("Invalid channel: N"). The channel's
---info can still be listed for a while after the first, so `closed()` alone misses it.
---@param err any
---@return boolean
local function channel_lost(err)
  local text = tostring(err)
  return text:match("^ch %d+ was closed") ~= nil or text:match("^Invalid channel") ~= nil
end

---Call `require("duet.broker")[fn](...)` in the parent and return all its values, nils in
---place. Call it from the main loop (a scheduled callback or a timer of `vim.defer_fn`), not
---from a luv callback: it waits for the answer. A transport failure (the parent is gone, the
---function threw) returns `nil, "rpc: <fn>: <err>"`; a lost channel (see `channel_lost`) or a
---closed one is `nil, "rpc: <fn>: the editor is gone"`, and the `on_close` functions run.
---@param fn string a function of duet.broker, e.g. "submit"
---@param ... any its arguments
---@return duet.bridge.Results|nil results
---@return string|nil err
function Client:call(fn, ...)
  if self.owner_closed then
    return nil, ("rpc: %s: the client is closed"):format(fn)
  end
  if self:closed() then
    fire_close(self)
    return nil, ("rpc: %s: the editor is gone"):format(fn)
  end
  local n = select("#", ...)
  local args = { ... }
  for i = 1, n do
    if args[i] == nil then
      args[i] = vim.NIL
    end
  end
  local ok, list = pcall(vim.rpcrequest, self.chan, "nvim_exec_lua", CALL, { fn, n, args })
  if not ok then
    if channel_lost(list) then
      self.is_closed = true
    end
    if self:closed() then
      fire_close(self)
      return nil, ("rpc: %s: the editor is gone"):format(fn)
    end
    return nil, ("rpc: %s: %s"):format(fn, tostring(list))
  end
  if type(list) ~= "table" or type(list[1]) ~= "number" then
    return nil, ("rpc: %s: unexpected answer: %s"):format(fn, vim.inspect(list))
  end
  local results = { n = list[1] }
  for i = 1, results.n do
    local value = list[i + 1]
    if value ~= vim.NIL then
      results[i] = value
    end
  end
  return results
end

---Call `fn()` once the channel closes, checked every `interval_ms` (default 200) on the main
---loop, or found by a failed `call`. On a client closed already, `fn` runs on the next check;
---after `close()`, never (the channel was not lost).
---@param fn fun()
---@param interval_ms? integer
function Client:on_close(fn, interval_ms)
  if self.owner_closed then
    return
  end
  table.insert(self.close_fns, fn)
  if self.timer then
    return
  end
  local timer = assert(vim.uv.new_timer())
  self.timer = timer
  local interval = interval_ms or CLOSE_CHECK_MS
  timer:start(interval, interval, function()
    vim.schedule(function()
      if self.timer == timer and self:closed() then
        fire_close(self)
      end
    end)
  end)
end

---Stop watching and close the channel: later calls fail with "rpc: <fn>: the client is
---closed", and the `on_close` functions never run. Safe to call more than once.
function Client:close()
  self.owner_closed = true
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
  self.close_fns = {}
  if not self.is_closed then
    self.is_closed = true
    pcall(vim.fn.chanclose, self.chan)
  end
end

return M
