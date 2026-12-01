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
-- Every exchange has a deadline, so an editor that takes the connection but never answers
-- (stopped, or stuck) fails the call instead of hanging the bridge. `vim.rpcrequest` cannot be
-- bounded, so a call is a notification that runs the broker function in the editor, and the
-- editor answers with a notification back, waited for with `vim.wait()`. That wait runs the
-- main loop: other scheduled work can run during a call, so callers that need their work in
-- order or not nested run it through `client:when_idle()`.
--
-- It never writes to stdout: stdout belongs to the MCP protocol.

local M = {}

-- How long an exchange with the editor may take, by default.
M.TIMEOUT_MS = 5000

-- The longest deadline: `vim.wait()` takes an int.
M.MAX_TIMEOUT_MS = 0x7fffffff

-- How often `on_close` checks the channel, by default.
local CLOSE_CHECK_MS = 200

-- How often a wait for an answer checks whether the channel closed.
local WAIT_CHECK_MS = 20

-- After a call timed out, how long a later call waits for the editor to answer the ping before
-- it fails at once, rather than waiting out its own deadline.
local PING_GRACE_MS = 200

-- The answers waited for, by token, in `package.loaded`: the editor's answer is a chunk of Lua
-- run in this process (`nvim_exec_lua`), and the module may be loaded more than once
-- (`dofile`), so every copy shares one table. An answer whose token is no longer waited for (it
-- came after its deadline) goes to its `late` function if it has one (a ping, a submit to
-- withdraw), else it is dropped.
local STATE = "__duet_bridge_rpc"
---@type { next: integer, waiting: table<string, { done: boolean, ok?: boolean, value?: any }>, late: table<string, fun(ok: boolean, value: any)>, reply: fun(token: string, ok: boolean, value: any) }
local state = package.loaded[STATE]
if state == nil then
  local new = { next = 0, waiting = {}, late = {} }
  function new.reply(token, ok, value)
    local slot = new.waiting[token]
    if slot then
      slot.done, slot.ok, slot.value = true, ok, value
      return
    end
    local late = new.late[token]
    if late then
      new.late[token] = nil
      late(ok, value)
    end
  end
  package.loaded[STATE] = new
  state = new
end

---@class duet.bridge.Results        -- every value a broker function returned, nils in place
---@field n integer                  -- how many: `unpack(res, 1, res.n)`

---@alias duet.bridge.ErrKind
---| "gone"      -- the editor is gone (the channel closed or was lost)
---| "timeout"   -- the editor did not answer within the deadline
---| "closed"    -- the client was closed with close()
---| "error"     -- anything else: the function threw, an unexpected answer

---@class duet.bridge.ConnectOpts
---@field timeout_ms? integer        -- the deadline of each call (default `M.TIMEOUT_MS`), 1 to 0x7fffffff
---@field connect_timeout_ms? integer  -- the deadline of connect (default 4 × timeout_ms)

---@class duet.bridge.Client
---@field chan integer               -- the channel, in this process
---@field remote_chan integer        -- the same channel as the parent sees it (`chan` for `broker.submit`)
---@field address string
---@field timeout_ms integer         -- the deadline of each call
---@field private is_closed boolean
---@field package owner_closed boolean  -- close() was called: no more calls, no on_close
---@field package timer? uv.uv_timer_t
---@field package close_fns fun()[]
---@field package waiting integer    -- calls waiting for their answer (nested ones count too)
---@field package queue fun()[]      -- work of when_idle() waiting for the calls to end
---@field package drain_scheduled boolean
---@field private unresponsive boolean  -- a call timed out, and the editor has not answered since
---@field private pinging boolean    -- a ping is out, its answer not in yet
local Client = {}
Client.__index = Client
M.Client = Client

-- Answers the bridge: `{ token, ok, value }` to this process's reply function, on channel
-- `reply_chan`. A value that cannot be sent (e.g. a function in it) is answered as an error, so
-- the bridge does not wait for nothing. Shared by the chunks below.
local ANSWER = ([[
  local function answer(reply_chan, token, ok, value)
    local code = 'return package.loaded[%q].reply(...)'
    local sent, err = pcall(vim.rpcnotify, reply_chan, "nvim_exec_lua", code, { token, ok, value })
    if not sent then
      pcall(vim.rpcnotify, reply_chan, "nvim_exec_lua", code, { token, false, "cannot answer: " .. tostring(err) })
    end
  end
]]):format(STATE)

-- Runs in the parent: calls `require("duet.broker")[name]` with the arguments and answers with
-- every value it returned as a list, `{ count, value… }`, with `vim.NIL` for a nil (a nil would
-- end a list early), or with its error. The arguments come the same way. A call past its
-- `deadline` (hrtime, ns: one clock for every process on the machine, so the bridge and the
-- editor must share one, as duet's local socket does) is not run: the bridge has given up on
-- it. One that ends past it is not answered (the bridge would drop the answer), and a request
-- it submitted is withdrawn, since the agent was told the call failed. Without `reply_chan`
-- (vim.NIL), it is not answered: `notify()`.
local CALL = ANSWER
  .. [[
  local reply_chan, token, deadline, name, n, args = ...
  if deadline ~= vim.NIL and vim.uv.hrtime() > deadline then
    return
  end
  for i = 1, n do
    if args[i] == vim.NIL then
      args[i] = nil
    end
  end
  local ok, out = pcall(function()
    return vim.F.pack_len(require("duet.broker")[name](unpack(args, 1, n)))
  end)
  if reply_chan == vim.NIL then
    return
  end
  if deadline ~= vim.NIL and vim.uv.hrtime() > deadline then
    if ok and name == "submit" and type(out[1]) == "number" then
      pcall(require("duet.broker").cancel, out[1], "bridge: timed out")
    end
    return
  end
  if not ok then
    answer(reply_chan, token, false, tostring(out))
    return
  end
  local list = { out.n }
  for i = 1, out.n do
    if out[i] == nil then
      list[i + 1] = vim.NIL
    else
      list[i + 1] = out[i]
    end
  end
  answer(reply_chan, token, true, list)
]]

-- Runs in the parent when the bridge connects: finds the channel whose client info carries
-- `token` (set just before on the same channel, so already applied) and answers on it with its
-- id. Lua in the parent cannot see which channel a request came on, so the bridge says it.
local HELLO = ANSWER
  .. [[
  local token = ...
  for _, info in ipairs(vim.api.nvim_list_chans()) do
    local attributes = info.client and info.client.attributes
    if type(attributes) == "table" and attributes.duet_token == token then
      answer(info.id, token, true, info.id)
      return
    end
  end
]]

-- Runs in the parent: answers at once, whatever the deadline. Sent after a call timed out; its
-- answer says the editor answers again.
local PING = ANSWER .. [[
  local reply_chan, token = ...
  answer(reply_chan, token, true, true)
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

---Whether channel `chan` is closed: a closed channel's info is empty.
---@param chan integer
---@return boolean
local function chan_closed(chan)
  local ok, info = pcall(vim.api.nvim_get_chan_info, chan)
  return not ok or next(info) == nil
end

---Whether an error of `vim.rpcnotify` says the channel is lost: the peer closed it ("ch N was
---closed by the peer"), or it is gone ("Invalid channel: N").
---@param err any
---@return boolean
local function channel_lost(err)
  local text = tostring(err)
  return text:match("^ch %d+ was closed") ~= nil or text:match("^Invalid channel") ~= nil
end

---A new token, waited for.
---@return string token
---@return { done: boolean, ok?: boolean, value?: any } slot
local function new_slot()
  state.next = state.next + 1
  local token = ("%d:%d"):format(vim.fn.getpid(), state.next)
  local slot = { done = false }
  state.waiting[token] = slot
  return token, slot
end

---Send `chunk` with `args` to the editor on `chan` and wait up to `timeout_ms` for its answer,
---or until `closed()` is true. The token is forgotten either way: a later answer is dropped.
---@param chan integer
---@param chunk string
---@param args any[]
---@param token string
---@param slot table from new_slot()
---@param timeout_ms integer
---@param closed fun(): boolean
---@return "answered"|"lost"|"timeout" outcome
---@return string|nil err of the send, when lost
local function exchange(chan, chunk, args, token, slot, timeout_ms, closed)
  local sent, err = pcall(vim.rpcnotify, chan, "nvim_exec_lua", chunk, args)
  if sent then
    vim.wait(timeout_ms, function()
      return slot.done or closed()
    end, WAIT_CHECK_MS)
  end
  state.waiting[token] = nil
  if slot.done then
    return "answered"
  end
  if not sent then
    return "lost", tostring(err)
  end
  if closed() then
    return "lost"
  end
  return "timeout"
end

---Connect to the parent editor at `address`, default `$NVIM`, and learn the channel's id
---there. Call it from the main loop. An editor that takes the connection but does not answer
---within the deadline fails it.
---@param address? string
---@param opts? duet.bridge.ConnectOpts
---@return duet.bridge.Client|nil client
---@return string|nil err e.g. "rpc: $NVIM is not set; the bridge must be started by duet"
function M.connect(address, opts)
  opts = opts or {}
  local timeout_ms = opts.timeout_ms or M.TIMEOUT_MS
  -- A longer budget than a call's: a bridge that cannot connect is gone for the whole session,
  -- so an editor busy for a few seconds as the agent starts must not cost that.
  local connect_timeout_ms = opts.connect_timeout_ms or math.min(timeout_ms * 4, M.MAX_TIMEOUT_MS)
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
  local token, slot = new_slot()
  local named, name_err = pcall(
    vim.rpcnotify,
    chan,
    "nvim_set_client_info",
    "duet-bridge",
    vim.empty_dict(),
    "remote",
    vim.empty_dict(),
    { duet_token = token, pid = tostring(vim.fn.getpid()) }
  )
  local outcome, err
  if named then
    outcome, err = exchange(chan, HELLO, { token }, token, slot, connect_timeout_ms, function()
      return chan_closed(chan)
    end)
  else
    state.waiting[token] = nil
    outcome, err = "lost", tostring(name_err)
  end
  local remote_chan = slot.value
  if outcome ~= "answered" or not slot.ok or type(remote_chan) ~= "number" then
    pcall(vim.fn.chanclose, chan)
    local why = outcome == "timeout" and "the editor is not responding"
      or outcome == "lost" and ("the channel closed%s"):format(err and ": " .. err or "")
      or ("unexpected answer: %s"):format(vim.inspect(remote_chan))
    return nil, ("rpc: cannot read the channel id from %s: %s"):format(address, why)
  end
  local client = setmetatable({
    chan = chan,
    remote_chan = remote_chan,
    address = address,
    timeout_ms = timeout_ms,
    is_closed = false,
    owner_closed = false,
    close_fns = {},
    waiting = 0,
    queue = {},
    drain_scheduled = false,
    unresponsive = false,
    pinging = false,
  }, Client)
  return client
end

---Whether the channel is closed, e.g. because the parent exited. Once true, it stays true.
---@return boolean
function Client:closed()
  if not self.is_closed then
    self.is_closed = chan_closed(self.chan)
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

---Run the work of `when_idle()` on a later turn, if there is some and no drain is due.
---@param self duet.bridge.Client
local function schedule_drain(self)
  if self.drain_scheduled or #self.queue == 0 then
    return
  end
  self.drain_scheduled = true
  vim.schedule(function()
    self.drain_scheduled = false
    -- Each piece in order; one that makes a call holds the rest until it returns. A drain run
    -- during a call's wait does nothing: the call schedules another when it ends.
    while #self.queue > 0 and self.waiting == 0 and not self.owner_closed do
      local fn = table.remove(self.queue, 1)
      local ok, err = pcall(fn)
      if not ok then
        -- Raised on a later turn, as a callback's error would be, so the rest still runs.
        vim.schedule(function()
          error(err, 0)
        end)
      end
    end
  end)
end

---The arguments as a list with `vim.NIL` for each nil, and their count.
---@param ... any
---@return any[] args
---@return integer n
local function pack_args(...)
  local n = select("#", ...)
  local args = { ... }
  for i = 1, n do
    if args[i] == nil then
      args[i] = vim.NIL
    end
  end
  return args, n
end

---Call `require("duet.broker")[fn](...)` in the parent and return all its values, nils in
---place. Call it from the main loop (a scheduled callback or a timer of `vim.defer_fn`), not
---from a luv callback: it waits for the answer, at most `timeout_ms`, and the wait runs the
---main loop (see `when_idle`). On failure it returns `nil, "rpc: <fn>: <err>", kind`:
--- - `"gone"`: the channel closed or was lost, "the editor is gone"; the `on_close` functions run.
--- - `"timeout"`: no answer in time, "the editor is not responding". The editor does not run
---   the function once it is past the deadline, and an answer that comes later is dropped.
--- - `"closed"`: after `close()`, "the client is closed".
--- - `"error"`: the function threw (its error), or the answer was not a list.
---@param fn string a function of duet.broker, e.g. "submit"
---@param ... any its arguments
---@return duet.bridge.Results|nil results
---@return string|nil err
---@return duet.bridge.ErrKind|nil kind
function Client:call(fn, ...)
  if self.owner_closed then
    return nil, ("rpc: %s: the client is closed"):format(fn), "closed"
  end
  if self:closed() then
    fire_close(self)
    return nil, ("rpc: %s: the editor is gone"):format(fn), "gone"
  end
  if self.unresponsive then
    -- A call timed out and the editor has not answered since: give it a moment to answer the
    -- ping, else fail at once, so calls queued behind one that timed out do not each wait out
    -- a deadline of their own.
    vim.wait(PING_GRACE_MS, function()
      return not self.unresponsive or self:closed()
    end, WAIT_CHECK_MS)
    if self:closed() then
      fire_close(self)
      return nil, ("rpc: %s: the editor is gone"):format(fn), "gone"
    end
    if self.unresponsive then
      return nil, ("rpc: %s: the editor is not responding"):format(fn), "timeout"
    end
  end
  local args, n = pack_args(...)
  local token, slot = new_slot()
  local deadline = vim.uv.hrtime() + self.timeout_ms * 1e6
  self.waiting = self.waiting + 1
  local done, outcome, err = pcall(
    exchange,
    self.chan,
    CALL,
    { self.remote_chan, token, deadline, fn, n, args },
    token,
    slot,
    self.timeout_ms,
    function()
      return self:closed()
    end
  )
  self.waiting = self.waiting - 1
  if self.waiting == 0 then
    schedule_drain(self)
  end
  if not done then
    state.waiting[token] = nil
    error(outcome, 0)
  end
  if outcome == "lost" then
    if err == nil or channel_lost(err) then
      self.is_closed = true
    end
    if self:closed() then
      fire_close(self)
      return nil, ("rpc: %s: the editor is gone"):format(fn), "gone"
    end
    return nil, ("rpc: %s: %s"):format(fn, err), "error"
  end
  if outcome == "timeout" then
    if fn == "submit" then
      -- Answered on time but received late, the request would stay pending: withdraw it.
      state.late[token] = function(ok, list)
        if ok and type(list) == "table" and type(list[2]) == "number" then
          self:notify("cancel", list[2], "bridge: timed out")
        end
      end
    end
    self.unresponsive = true
    self:ping()
    return nil, ("rpc: %s: the editor is not responding"):format(fn), "timeout"
  end
  if not slot.ok then
    return nil, ("rpc: %s: %s"):format(fn, tostring(slot.value)), "error"
  end
  local list = slot.value
  if type(list) ~= "table" or type(list[1]) ~= "number" then
    return nil, ("rpc: %s: unexpected answer: %s"):format(fn, vim.inspect(list)), "error"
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

---Ask the editor to answer at once, unless a ping is out already; its answer clears the state
---a timeout left (see `responding`).
---@private
function Client:ping()
  if self.pinging or self.owner_closed then
    return
  end
  state.next = state.next + 1
  local token = ("%d:%d"):format(vim.fn.getpid(), state.next)
  state.late[token] = function()
    self.pinging = false
    self.unresponsive = false
  end
  local sent = pcall(vim.rpcnotify, self.chan, "nvim_exec_lua", PING, { self.remote_chan, token })
  if sent then
    self.pinging = true
  else
    state.late[token] = nil
  end
end

---Whether the editor answers: false from a call that timed out until the editor answers again
---(a ping, sent then). Meanwhile a call waits briefly for that answer, then fails at once with
---kind `"timeout"`. Asked while false with no ping out (its send failed), it pings again, so a
---caller that waits for this rather than calling still learns when the editor answers.
---@return boolean
function Client:responding()
  if self.unresponsive and not self.pinging then
    self:ping()
  end
  return not self.unresponsive
end

---Call `require("duet.broker")[fn](...)` in the parent without waiting for it: its values and
---errors are not returned, and it has no deadline. For work the bridge does not need the outcome
---of, e.g. withdrawing a request. Returns nil and why when it cannot be sent.
---@param fn string
---@param ... any
---@return true|nil sent
---@return string|nil err
function Client:notify(fn, ...)
  if self.owner_closed then
    return nil, ("rpc: %s: the client is closed"):format(fn)
  end
  if self:closed() then
    return nil, ("rpc: %s: the editor is gone"):format(fn)
  end
  local args, n = pack_args(...)
  local sent, err = pcall(vim.rpcnotify, self.chan, "nvim_exec_lua", CALL, { vim.NIL, vim.NIL, vim.NIL, fn, n, args })
  if not sent then
    return nil, ("rpc: %s: %s"):format(fn, tostring(err))
  end
  return true
end

---Run `fn` now if no call is waiting for its answer and no earlier work is queued, else once
---the calls have ended, after the work queued before it. The wait of a call runs the main loop,
---so a scheduled callback or timer can start while a call is in progress; work that must keep
---its order, or must not make a call inside another, goes through here. After `close()`,
---queued work is dropped.
---@param fn fun()
function Client:when_idle(fn)
  if self.owner_closed then
    return
  end
  if self.waiting == 0 and #self.queue == 0 then
    fn()
    return
  end
  table.insert(self.queue, fn)
  if self.waiting == 0 then
    schedule_drain(self)
  end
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
---closed", the `on_close` functions never run, and the work queued by `when_idle` is dropped.
---Safe to call more than once.
function Client:close()
  self.owner_closed = true
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
  self.close_fns = {}
  self.queue = {}
  if not self.is_closed then
    self.is_closed = true
    pcall(vim.fn.chanclose, self.chan)
  end
end

return M
