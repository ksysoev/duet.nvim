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
---@return duet.bridge.Client
local function connect()
  local err
  client, err = rpc.connect(child.lua_get("vim.v.servername"))
  assert(client, err)
  return client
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
  local res, err = c:call("submit", 1, "x")
  eq(res, nil)
  eq(vim.startswith(err, "rpc: submit: "), true)
  eq(err:find("session_id", 1, true) ~= nil, true)
  eq(c:closed(), false)
  eq(c:call("list_prompts"), { n = 1, [1] = {} })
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
  local res, err = c:call("list_tools")
  eq(res, nil)
  eq(err, "rpc: list_tools: the editor is gone")
  vim.wait(h.timeout(100))
  eq(fired, 1)
end

T["the editor dies during a call: the call says the editor is gone, on_close runs at once"] = function()
  local c = connect()
  local fired = 0
  c:on_close(function()
    fired = fired + 1
  end, 60000) -- the watch's check comes too late: the failed call must find it
  -- A broker function that keeps the editor busy, killed while the call waits for it.
  child.lua("require('duet.broker').busy = function() vim.uv.sleep(10000) end")
  local pid = child.lua_get("vim.fn.getpid()")
  vim.system({ "sh", "-c", "sleep 0.3; kill -9 " .. pid })
  local res, err = c:call("busy")
  eq({ res, err }, { nil, "rpc: busy: the editor is gone" })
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
  eq({ c:call("list_tools") }, { nil, "rpc: list_tools: the client is closed" })
  c:on_close(function()
    fired = fired + 1
  end, 20)
  vim.wait(h.timeout(100))
  eq(fired, 0)
end

return T
