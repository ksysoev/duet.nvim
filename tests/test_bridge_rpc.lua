-- Tests of bridge/rpc.lua, the bridge's RPC client of the editor. The test runner is the
-- client (it is a Neovim too) and a child Neovim with the plugin is the editor.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local rpc = dofile("bridge/rpc.lua")

local child = h.new_child()
---@type duet.bridge.Client|nil
local client

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
    end,
    post_case = function()
      if client then
        client:close()
        client = nil
      end
      child.stop()
    end,
    post_once = child.stop,
  },
})

---Connect to the child.
---@param opts? duet.bridge.ConnectOpts
---@return duet.bridge.Client
local function connect(opts)
  local err
  client, err = rpc.connect(child.lua_get("vim.v.servername"), opts)
  assert(client, err)
  return client
end

-- The deadline of the cases with an editor that does not answer.
local DEADLINE_MS = 300

---Run `fn` with the child stopped (SIGSTOP): it keeps its socket, which takes connections, but
---answers nothing. It is continued (SIGCONT) whatever `fn` does. Returns how long `fn` took,
---in ms, and its values.
---@param fn fun(): ...
---@return number ms
---@return any ...
local function while_stopped(fn)
  local pid = child.lua_get("vim.fn.getpid()")
  vim.uv.kill(pid, "sigstop")
  local start = vim.uv.hrtime()
  local out = vim.F.pack_len(pcall(fn))
  local ms = (vim.uv.hrtime() - start) / 1e6
  vim.uv.kill(pid, "sigcont")
  assert(out[1], out[2])
  return ms, unpack(out, 2, out.n)
end

---Whether `ms` is within the deadline: not before it, and not much after it.
---@param ms number
---@return boolean
local function within_deadline(ms)
  return ms >= DEADLINE_MS and ms < DEADLINE_MS + h.timeout(1000)
end

T["connect() without an address, or to a dead socket, fails and says why"] = function()
  local saved = vim.env.NVIM
  local cases = {
    { name = "NVIM unset", env = nil, want = "rpc: $NVIM is not set; the bridge must be started by duet" },
    { name = "NVIM empty", env = "", want = "rpc: $NVIM is not set; the bridge must be started by duet" },
  }
  for _, case in ipairs(cases) do
    vim.env.NVIM = case.env
    local ok, got, err = pcall(rpc.connect)
    vim.env.NVIM = saved
    eq({ case.name, ok, got, err }, { case.name, true, nil, case.want })
  end
  local dead = child.home .. "/no.sock"
  local got, err = rpc.connect(dead)
  eq(got, nil)
  ---@cast err string
  eq(vim.startswith(err, "rpc: cannot connect to " .. dead .. ": "), true)
end

T["connect() reads the channel id the editor gave it"] = function()
  local c = connect()
  eq(type(c.remote_chan), "number")
  child.lua("_G.chan = ...", { c.remote_chan })
  eq(child.lua_get("vim.api.nvim_get_chan_info(_G.chan).id"), c.remote_chan)
end

T["call() returns every value of the broker function, nils in place"] = function()
  local c = connect()
  child.lua([[
    require("duet.broker").register_prompt({ name = "p", handler = function() return "text of p" end })
  ]])
  -- duet's built-in tools, as the editor lists them.
  local tools = child.lua_get("require('duet.broker').list_tools()")
  eq(#tools > 0, true)
  local cases = {
    {
      name = "an unknown tool",
      fn = "submit",
      args = { "s1", "nope" },
      want = { n = 3, [2] = "broker: unknown tool: nope", [3] = "unknown" },
    },
    { name = "the tools", fn = "list_tools", args = {}, want = { n = 1, [1] = tools } },
    { name = "a nil argument", fn = "cancel", args = { 99, nil }, n = 2, want = { n = 1, [1] = false } },
    { name = "a prompt, nil args", fn = "get_prompt", args = { "p", nil }, n = 2, want = { n = 1, [1] = "text of p" } },
  }
  for _, case in ipairs(cases) do
    local res, err = c:call(case.fn, unpack(case.args, 1, case.n or #case.args))
    eq({ case.name, res, err }, { case.name, case.want, nil })
  end
end

T["call() of a function that throws fails with its error; the client stays open"] = function()
  local c = connect()
  local res, err, kind = c:call("submit", 1, "x")
  eq(res, nil)
  eq(kind, "error")
  ---@cast err string
  eq(vim.startswith(err, "rpc: submit: "), true)
  eq(err:find("session_id", 1, true) ~= nil, true)
  eq(c:closed(), false)
  eq(c:call("list_prompts"), { n = 1, [1] = child.lua("return require('duet.broker').list_prompts()") })
end

T["the editor exits: closed() turns true, on_close runs once, call() fails"] = function()
  local c = connect()
  local fired = 0
  c:on_close(function()
    fired = fired + 1
  end, 20)
  eq(c:closed(), false)
  child.stop()
  eq(
    h.wait(function()
      return fired > 0
    end),
    true
  )
  eq(c:closed(), true)
  local res, err, kind = c:call("list_tools")
  eq(res, nil)
  eq(err, "rpc: list_tools: the editor is gone")
  eq(kind, "gone")
  h.settle(100)
  eq(fired, 1)
end

T["the editor dies during a call: the call says the editor is gone, on_close runs at once"] = function()
  local c = connect()
  local fired = 0
  c:on_close(function()
    fired = fired + 1
  end, 60000) -- the watch's check comes too late: the failed call must find it
  -- A broker function that keeps the editor busy, killed while the call waits for it.
  child.lua("require('duet.broker').busy = function() vim.uv.sleep(10000) end") -- wait-ok: a hung editor
  local pid = child.lua_get("vim.fn.getpid()")
  vim.system({ "sh", "-c", "sleep 0.3; kill -9 " .. pid })
  local res, err, kind = c:call("busy")
  eq({ res, err, kind }, { nil, "rpc: busy: the editor is gone", "gone" })
  eq(fired, 1)
  eq(c:closed(), true)
end

T["close() closes the channel and stops the watch; later calls say the client is closed"] = function()
  local c = connect()
  local fired = 0
  c:on_close(function()
    fired = fired + 1
  end, 20)
  local remote = c.remote_chan
  c:close()
  c:close()
  eq(c:closed(), true)
  child.lua("_G.chan = ...", { remote })
  eq(child.lua_get("_G.wait(function() return next(vim.api.nvim_get_chan_info(_G.chan)) == nil end)"), true)
  -- The client closed it: calls say so, and the editor is not taken for gone.
  eq({ c:call("list_tools") }, { nil, "rpc: list_tools: the client is closed", "closed" })
  eq({ c:notify("list_tools") }, { nil, "rpc: list_tools: the client is closed" })
  c:on_close(function()
    fired = fired + 1
  end, 20)
  h.settle(100)
  eq(fired, 0)
end

T["an editor that takes the connection but never answers: connect() fails within the deadline"] = function()
  local address = child.lua_get("vim.v.servername")
  local ms, got, err = while_stopped(function()
    return rpc.connect(address, { connect_timeout_ms = DEADLINE_MS })
  end)
  eq({ got, err }, { nil, "rpc: cannot read the channel id from " .. address .. ": the editor is not responding" })
  eq({ "within the deadline", within_deadline(ms) }, { "within the deadline", true })
  -- The editor answers again: a new connection works.
  eq(type(connect().remote_chan), "number")
end

T["an editor that stops answering: call() fails within the deadline, and the call never runs there"] = function()
  local c = connect({ timeout_ms = DEADLINE_MS })
  eq(c.timeout_ms, DEADLINE_MS)
  child.lua("_G.ran = 0; require('duet.broker').count = function() _G.ran = _G.ran + 1; return _G.ran end")
  eq(c:call("count"), { n = 1, [1] = 1 })
  local _, first, second = while_stopped(function()
    local t0 = vim.uv.hrtime()
    local a = vim.F.pack_len(c:call("count"))
    a.ms = (vim.uv.hrtime() - t0) / 1e6
    -- A call after it, the editor still stopped, fails at once: it does not wait out a deadline.
    t0 = vim.uv.hrtime()
    local b = vim.F.pack_len(c:call("count"))
    b.ms = (vim.uv.hrtime() - t0) / 1e6
    return a, b
  end)
  eq({ first[1], first[2], first[3] }, { nil, "rpc: count: the editor is not responding", "timeout" })
  eq({ "within the deadline", within_deadline(first.ms) }, { "within the deadline", true })
  eq({ second[1], second[2], second[3] }, { nil, "rpc: count: the editor is not responding", "timeout" })
  eq({ "at once", second.ms < DEADLINE_MS }, { "at once", true })
  eq(c:responding(), false)
  -- The editor answers again: the ping says so; the call past its deadline was dropped there.
  eq(
    h.wait(function()
      return c:responding()
    end),
    true
  )
  eq(c:closed(), false)
  eq(c:call("count"), { n = 1, [1] = 2 })
  eq(child.lua_get("_G.ran"), 2)
end

T["responding() pings again when no ping is out: it turns true once the editor answers"] = function()
  local c = connect({ timeout_ms = DEADLINE_MS })
  while_stopped(function()
    eq({ c:call("list_prompts") }, { nil, "rpc: list_prompts: the editor is not responding", "timeout" })
    -- As if the ping sent on the timeout never went out: its answer is not waited for.
    package.loaded["__duet_bridge_rpc"].late = {}
    ---@diagnostic disable-next-line: invisible -- the case sets the client's ping state
    c.pinging = false
  end)
  eq(
    h.wait(function()
      return c:responding()
    end),
    true
  )
end

T["a busy editor answers after the deadline: the call fails, the late answer is dropped"] = function()
  local c = connect({ timeout_ms = DEADLINE_MS })
  local slow = "require('duet.broker').slow = function() vim.uv.sleep(%d) return 'late' end" -- wait-ok: a busy editor
  child.lua(slow:format(DEADLINE_MS * 2))
  local start = vim.uv.hrtime()
  eq({ c:call("slow") }, { nil, "rpc: slow: the editor is not responding", "timeout" })
  eq({ "within the deadline", within_deadline((vim.uv.hrtime() - start) / 1e6) }, { "within the deadline", true })
  -- Once the editor answers again, the next call gets its own answer, not the late one.
  eq(
    h.wait(function()
      return c:responding()
    end),
    true
  )
  eq(c:call("list_prompts"), { n = 1, [1] = child.lua("return require('duet.broker').list_prompts()") })
end

T["a submit that ends past its deadline is not answered, and its request is withdrawn"] = function()
  local c = connect({ timeout_ms = DEADLINE_MS })
  child.lua([[
    local broker = require("duet.broker")
    broker.register_tool({ name = "t", handler = function() end })
    local submit = broker.submit
    broker.submit = function(...)
      vim.uv.sleep(...) -- wait-ok: a busy editor
      local id = submit(select(2, ...))
      _G.sid = id
      return id
    end
  ]])
  -- The first argument is the sleep, the rest goes to the broker's submit.
  eq(
    { c:call("submit", DEADLINE_MS * 2, "s1", "t", {}) },
    { nil, "rpc: submit: the editor is not responding", "timeout" }
  )
  eq(child.lua_get("type(_G.sid)"), "number")
  eq(child.lua_get("require('duet.broker').poll(_G.sid).state"), "error") -- unknown: withdrawn
  eq(
    h.wait(function()
      return c:responding()
    end),
    true
  )
  eq(c:call("list_prompts"), { n = 1, [1] = child.lua("return require('duet.broker').list_prompts()") })
end

T["a value the editor cannot send back fails the call at once, not at the deadline"] = function()
  local c = connect({ timeout_ms = 10000 })
  child.lua("require('duet.broker').fn = function() return { f = function() end } end")
  local start = vim.uv.hrtime()
  local res, err, kind = c:call("fn")
  eq({ res, kind }, { nil, "error" })
  ---@cast err string
  eq(vim.startswith(err, "rpc: fn: cannot answer: "), true)
  eq((vim.uv.hrtime() - start) / 1e6 < 5000, true)
end

T["notify() runs the function in the editor without waiting for it"] = function()
  local c = connect()
  child.lua("require('duet.broker').set = function(v, w) _G.got = { v, w } end")
  eq({ c:notify("set", nil, "b") }, { true })
  eq(child.lua_get("_G.wait(function() return _G.got ~= nil end)"), true)
  eq(child.lua_get("_G.got"), { vim.NIL, "b" })
end

T["when_idle() runs work at once when idle, else after the call in progress, in order"] = function()
  local c = connect()
  local order = {}
  c:when_idle(function()
    table.insert(order, "idle")
  end)
  eq(order, { "idle" })
  child.lua("require('duet.broker').busy = function() vim.uv.sleep(200) return 'done' end") -- wait-ok: a busy editor
  -- Callbacks that run during the call's wait for its answer.
  for _, name in ipairs({ "a", "b" }) do
    vim.schedule(function()
      c:when_idle(function()
        table.insert(order, name)
      end)
    end)
  end
  eq(c:call("busy"), { n = 1, [1] = "done" })
  table.insert(order, "call")
  -- Idle, but earlier work is queued: it goes after it.
  c:when_idle(function()
    table.insert(order, "c")
  end)
  eq(
    h.wait(function()
      return #order == 5
    end),
    true
  )
  eq(order, { "idle", "call", "a", "b", "c" })
end

return T
