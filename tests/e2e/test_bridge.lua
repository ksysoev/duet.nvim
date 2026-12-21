-- Acceptance tests of the bridge (issue #12): the MCP server an agent starts,
-- `nvim -l bridge/mcp.lua`, run as a real process with the child as its editor ($NVIM). The
-- case is the agent: it writes MCP requests to the bridge's stdin and reads its stdout. Tools
-- and prompts are registered in the child with the public broker API. A slow tool does not hold
-- up a fast one; the agent cancels a call, or goes away; the editor goes away, and the bridge
-- answers what is in flight and exits. stdout carries JSON-RPC only, in every case.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality
local h = dofile("tests/helpers.lua")

local INVALID_PARAMS = -32602

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  hooks = {
    post_case = function()
      -- stdout is the protocol only, whatever the case did.
      if current then
        local bridge = current
        current = nil
        bridge:assert_clean()
      end
    end,
  },
})

---Start a bridge on the child, kept for the post_case check.
---@param opts? duet.e2e.BridgeOpts
---@return duet.e2e.Bridge
local function start(opts)
  current = e.start_bridge(child, opts)
  return current
end

---In the child: register tool `name`, whose handler keeps its request in `_G.reqs[name]`,
---records the reasons it was cancelled for in `_G.cancelled[name]`, and runs `body` (Lua code
---with `args` and `req`) for its return values.
---@param name string
---@param body? string
---@param spec? table more fields of the tool's spec (e.g. timeout_ms)
local function register_tool(name, body, spec)
  child.lua(
    [[
    local name, body, spec = ...
    body = body ~= vim.NIL and body or ""
    _G.reqs, _G.cancelled = _G.reqs or {}, _G.cancelled or {}
    local run = assert(loadstring("local args, req = ... " .. body))
    require("duet.broker").register_tool(vim.tbl_extend("force", {
      name = name,
      description = "the tool " .. name,
      input_schema = { type = "object", properties = { text = { type = "string" } } },
      handler = function(args, req)
        _G.reqs[name] = req
        req:on_cancel(function(reason)
          _G.cancelled[name] = _G.cancelled[name] or {}
          table.insert(_G.cancelled[name], reason)
        end)
        return run(args, req)
      end,
    }, spec))
  ]],
    { name, body or vim.NIL, spec or vim.empty_dict() }
  )
end

---Wait in the child until the handler of tool `name` has run.
---@param name string
local function wait_handler(name)
  child.lua("_G.name = ...", { name })
  eq(child.lua_get("_G.wait(function() return (_G.reqs or {})[_G.name] ~= nil end)"), true)
end

---Wait in the child until tool `name` was cancelled, and return the reasons.
---@param name string
---@return string[]
local function wait_cancelled(name)
  child.lua("_G.name = ...", { name })
  eq(child.lua_get("_G.wait(function() return (_G.cancelled or {})[_G.name] ~= nil end, 5000)"), true)
  return child.lua_get("_G.cancelled[_G.name]")
end

---The text result of a tools/call response: `{ text, is_error }`.
---@param response table
---@return table
local function tool_result(response)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError }
end

---@param name string
---@param args? table
---@return table params of a tools/call
local function call(name, args)
  return { name = name, arguments = args or vim.empty_dict() }
end

T["initialize, list the tools and call one: every response on stdout, JSON-RPC only"] = function()
  register_tool("echo", "return 'echo: ' .. args.text")
  local bridge = start()
  local init = bridge:initialize()
  -- A checkout's version (a rock's: tests/e2e/test_rock_layout.lua).
  eq(init.serverInfo, { name = "duet", version = "dev" })
  eq(init.protocolVersion, "2025-06-18")

  bridge:request(2, "tools/list")
  local tools = bridge:wait_response(2).result.tools
  eq(
    vim.tbl_map(function(tool)
      return tool.name
    end, tools),
    {
      "ask_user",
      "duet_ping",
      "echo",
      "explain",
      "get_context",
      "open_file",
      "request_review",
      "review_document",
      "show",
    }
  )
  -- The tool is explain only: no walkthrough (#682).
  for _, tool in ipairs(tools) do
    eq(tool.name ~= "walkthrough", true)
  end
  -- open_file and get_context: tests/e2e/test_tools.lua; show: tests/e2e/test_show.lua;
  -- request_review: tests/e2e/test_request_review.lua.
  eq({ tools[2], tools[3] }, {
    -- duet's own, built in.
    {
      name = "duet_ping",
      title = "Ping duet",
      description = "Check that duet's connection to the user's Neovim works. Returns pong and the Neovim version.",
      inputSchema = { type = "object", properties = {} },
    },
    {
      name = "echo",
      description = "the tool echo",
      inputSchema = { type = "object", properties = { text = { type = "string" } } },
    },
  })
  bridge:request(3, "tools/call", call("echo", { text = "hi" }))
  eq(tool_result(bridge:wait_response(3)), { "echo: hi", false })
  bridge:request(4, "ping")
  eq(bridge:wait_response(4).result, {})
  -- notifications/initialized got no response: one per request.
  eq(#bridge:responses(), 4)
  bridge:assert_clean()
end

T["a tool that resolves after 3 s returns, while a fast call made after it returns first"] = function()
  register_tool("slow", [[vim.defer_fn(function() req:resolve("slow done") end, 3000)]])
  register_tool("fast", "return 'fast done'")
  local bridge = start()
  bridge:initialize()
  local sent = vim.uv.hrtime()
  bridge:request(1, "tools/call", call("slow"))
  wait_handler("slow")
  bridge:request(2, "tools/call", call("fast"))
  eq(tool_result(bridge:wait_response(2)), { "fast done", false })
  eq(bridge:response(1), nil)
  eq(tool_result(bridge:wait_response(1, 3000 + e.TIMEOUT)), { "slow done", false })
  eq((vim.uv.hrtime() - sent) / 1e6 >= 3000, true)
  local ids = vim.tbl_map(function(msg)
    return msg.id
  end, bridge:responses())
  eq(ids, { "init", 2, 1 })
end

T["the editor is killed: the bridge exits within 2 s"] = function()
  local bridge = start()
  bridge:initialize()
  local pid = child.lua_get("vim.fn.getpid()")
  local killed = vim.uv.hrtime()
  vim.uv.kill(pid, "sigkill")
  eq(bridge:wait_exit() ~= 0, true)
  local elapsed = (bridge.exited_at - killed) / 1e6
  -- The bound of the issue, unscaled: the bridge checks its channel every 200 ms.
  eq({ "exit within 2000 ms", elapsed < 2000 }, { "exit within 2000 ms", true })
  eq(bridge.lines, { bridge.lines[1] }) -- the initialize response only
end

T["the editor is killed with calls in flight: each gets an error result before the bridge exits"] = function()
  register_tool("ask")
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  bridge:request(2, "tools/call", call("ask"))
  eq(child.lua_get("_G.wait(function() return _G.reqs.ask.id == 2 end)"), true)
  vim.uv.kill(child.lua_get("vim.fn.getpid()"), "sigkill")
  eq(bridge:wait_exit(), 1)
  eq(tool_result(assert(bridge:response(1))), { "duet: the editor is gone", true })
  eq(tool_result(assert(bridge:response(2))), { "duet: the editor is gone", true })
end

T["a bridge of a checkout uses the checkout's modules, whatever $DUET_LUA_DIR says"] = function()
  -- Another install's modules, as an agent's shell may have them in $DUET_LUA_DIR: any use fails.
  local other = h.tmp_dir()
  vim.fn.mkdir(other .. "/duet", "p")
  vim.fn.writefile({ 'error("the modules of $DUET_LUA_DIR")' }, other .. "/duet/log.lua")
  vim.fn.writefile({ 'error("the modules of $DUET_LUA_DIR")' }, other .. "/duet/version.lua")
  vim.fn.writefile({ 'error("the modules of $DUET_LUA_DIR")' }, other .. "/duet/utf8.lua")
  local bridge = start({ env = { DUET_LUA_DIR = other } })
  eq(bridge:initialize().serverInfo, { name = "duet", version = "dev" })
  bridge:request(2, "tools/call", call("duet_ping"))
  eq(vim.startswith(tool_result(bridge:wait_response(2))[1], "pong"), true)
  bridge:assert_clean()
end

T["a bridge started without $NVIM or $DUET_SESSION, or with a dead socket, exits 1 and says why"] = function()
  local cases = {
    { name = "no NVIM", env = { NVIM = "" }, want = "$NVIM is not set" },
    { name = "no DUET_SESSION", env = { DUET_SESSION = "" }, want = "$DUET_SESSION is not set" },
    { name = "dead socket", env = { NVIM = child.home .. "/no.sock" }, want = "cannot connect to" },
  }
  for _, case in ipairs(cases) do
    local bridge = start({ env = case.env })
    local code = bridge:wait_exit()
    eq({ case.name, code, bridge.lines }, { case.name, 1, {} })
    eq({ case.name, vim.startswith(bridge.stderr, "duet bridge: ") }, { case.name, true })
    eq({ case.name, bridge.stderr:find(case.want, 1, true) ~= nil }, { case.name, true })
  end
end

T["a fail-open bridge (bridge/boot.lua) that cannot start exits 0 with nothing on stdout"] = function()
  local command = { vim.v.progpath, "-l", vim.fn.fnamemodify("tests/e2e/fixtures/open_bridge.lua", ":p") }
  local cases = {
    { name = "no NVIM", env = { NVIM = "" }, lines = {} },
    { name = "no DUET_SESSION", env = { DUET_SESSION = "" }, lines = {} },
    { name = "dead socket", env = { NVIM = child.home .. "/no.sock" }, lines = {} },
    -- The control: the same bridge with an editor gets past its start.
    { name = "connected", env = {}, lines = { "connected" } },
  }
  for _, case in ipairs(cases) do
    local bridge = e.start_bridge(child, { command = command, env = case.env })
    local code = bridge:wait_exit()
    eq({ case.name, code, bridge.lines, bridge.stderr }, { case.name, 0, case.lines, "" })
  end
end

-- The deadline of each RPC call ($DUET_RPC_TIMEOUT_MS) in the cases with an editor that does
-- not answer.
local DEADLINE_MS = 500

---Run `fn` with the child stopped (SIGSTOP): its socket still takes connections, but it answers
---nothing. It is continued (SIGCONT) whatever `fn` does. Returns `fn`'s values.
---@param fn fun(): ...
---@return any ...
local function while_stopped(fn)
  local pid = child.lua_get("vim.fn.getpid()")
  vim.uv.kill(pid, "sigstop")
  local out = vim.F.pack_len(pcall(fn))
  vim.uv.kill(pid, "sigcont")
  assert(out[1], out[2])
  return unpack(out, 2, out.n)
end

---ms since `t0` (an hrtime).
---@param t0 number
---@return number
local function since(t0)
  return (vim.uv.hrtime() - t0) / 1e6
end

T["an editor that takes the connection but never answers: the bridge exits 1 within the deadline"] = function()
  local address = child.lua_get("vim.v.servername") -- not asked while the child is stopped
  local bridge, ms = while_stopped(function()
    local t0 = vim.uv.hrtime()
    local b = start({ address = address, env = { DUET_RPC_TIMEOUT_MS = tostring(DEADLINE_MS) } })
    b:wait_exit(DEADLINE_MS + h.timeout(3000))
    return b, since(t0)
  end)
  eq(bridge.code, 1)
  eq(bridge.lines, {})
  eq(bridge.stderr:find("the editor is not responding", 1, true) ~= nil, true)
  eq({ "after the deadline", ms >= DEADLINE_MS }, { "after the deadline", true })
end

---Whether the child's duet.log has a line of `bridge` that contains `needle`.
---@param bridge duet.e2e.Bridge
---@param needle string
---@return boolean
local function bridge_logged(bridge, needle)
  local file = io.open(child.log_dir .. "/duet.log", "rb")
  if not file then
    return false
  end
  local text = file:read("*a")
  file:close()
  local tag = ("[bridge:%d] "):format(bridge.proc.pid)
  for line in text:gmatch("[^\n]+") do
    if line:find(tag, 1, true) and line:find(needle, 1, true) then
      return true
    end
  end
  return false
end

T["the editor stops answering: a waiting call is kept, a new call gets an error result within the deadline"] = function()
  register_tool("ask")
  local bridge = start({ env = { DUET_RPC_TIMEOUT_MS = tostring(DEADLINE_MS) } })
  bridge:initialize()
  -- Call 1 is submitted while the editor answers, then polled while it does not; call 2 is
  -- submitted while it does not.
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  local polled, polled_ms, first, submitted, submitted_ms = while_stopped(function()
    local t0 = vim.uv.hrtime()
    local timed_out = h.wait(function()
      return bridge_logged(bridge, "request 1 is kept, polled again once it answers")
    end, DEADLINE_MS + 3000)
    local timed_out_ms = since(t0)
    t0 = vim.uv.hrtime()
    bridge:request(2, "tools/call", call("ask"))
    local second = bridge:wait_response(2, DEADLINE_MS + h.timeout(3000))
    return timed_out, timed_out_ms, bridge:response(1), second, since(t0)
  end)
  eq(polled, true)
  -- The waiting call got no answer while the editor did not answer.
  eq(first, nil)
  eq(tool_result(submitted), { "duet: the editor is not responding", true })
  -- Within the deadline: the poll after at most 200 ms, plus the deadline.
  eq({ "poll", polled_ms < DEADLINE_MS + 200 + h.timeout(1000) }, { "poll", true })
  -- After a timeout, a call fails at once while the editor has not answered since.
  eq({ "submit", submitted_ms < DEADLINE_MS }, { "submit", true })
  -- The editor answers again: the submit that reached it past its deadline never ran, the
  -- waiting request was not withdrawn, and its answer reaches the agent.
  bridge:request(3, "tools/list")
  eq(bridge:wait_response(3).result ~= nil, true)
  eq(child.lua_get("_G.reqs.ask.id"), 1)
  eq(child.lua_get("_G.cancelled.ask"), vim.NIL)
  child.lua([[_G.reqs.ask:resolve("answer")]])
  eq(tool_result(bridge:wait_response(1)), { "answer", false })
end

T["the editor dies during a call with a line queued behind it: the queued call gets an error result too"] = function()
  register_tool("ask")
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  local pid = child.lua_get("vim.fn.getpid()") -- not asked while the child is busy
  -- The next poll keeps the editor busy, and says so with a file.
  local busy = child.home .. "/busy"
  child.lua(
    [[
    local busy = ...
    require("duet.broker").poll = function()
      io.open(busy, "w"):close()
      vim.uv.sleep(10000) -- wait-ok: a hung editor
    end
  ]],
    { busy }
  )
  eq(
    h.wait(function()
      return vim.uv.fs_stat(busy) ~= nil
    end),
    true
  )
  -- Read while the poll waits for its answer: queued behind it.
  bridge:request(2, "tools/call", call("ask"))
  bridge:request(3, "tools/list")
  -- Time for the bridge to read the lines: nothing outside it shows that it has.
  h.settle(200)
  vim.uv.kill(pid, "sigkill")
  eq(bridge:wait_exit(), 1)
  eq(tool_result(assert(bridge:response(1))), { "duet: the editor is gone", true })
  eq(tool_result(assert(bridge:response(2))), { "duet: the editor is gone", true })
  eq(bridge:response(3).error ~= nil, true)
end

---The server socket of the bridge (its `v:servername`), from its start line in the child's
---duet.log (the bridge logs there at debug).
---@param bridge duet.e2e.Bridge
---@return string|nil
local function server_of(bridge)
  local file = io.open(child.log_dir .. "/duet.log", "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  local tag = ("[bridge:%d] bridge: start, server "):format(bridge.proc.pid)
  for line in text:gmatch("[^\n]+") do
    local at = line:find(tag, 1, true)
    if at then
      return line:sub(at + #tag)
    end
  end
  return nil
end

T["the bridge exits, 0 or 1: its own server socket is removed"] = function()
  local cases = {
    {
      name = "stdin closed",
      code = 0,
      run = function()
        local bridge = start()
        bridge:initialize()
        bridge:close_stdin()
        return bridge
      end,
    },
    {
      name = "no DUET_SESSION",
      code = 1,
      run = function()
        return start({ env = { DUET_SESSION = "" } })
      end,
    },
  }
  for _, case in ipairs(cases) do
    local bridge = case.run()
    eq({ case.name, bridge:wait_exit() }, { case.name, case.code })
    local server = server_of(bridge)
    eq({ case.name, type(server), server ~= "" }, { case.name, "string", true })
    ---@cast server string
    eq({ case.name, server, vim.uv.fs_stat(server) == nil }, { case.name, server, true })
  end
end

T["a call carries the bridge's session id"] = function()
  register_tool("who", "return req.session_id")
  local bridge = start({ session = "session-42" })
  bridge:initialize()
  bridge:request(1, "tools/call", call("who"))
  eq(tool_result(bridge:wait_response(1)), { "session-42", false })
end

T["the agent cancels a call: the handler is told, no response comes, a later call works"] = function()
  register_tool("ask")
  register_tool("echo", "return 'echo: ' .. args.text")
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "the user pressed Esc" })
  eq(wait_cancelled("ask"), { "the user pressed Esc" })
  eq(child.lua_get("_G.reqs.ask.state"), "cancelled")
  bridge:request(2, "tools/call", call("echo", { text = "after" }))
  eq(tool_result(bridge:wait_response(2)), { "echo: after", false })
  eq(bridge:response(1), nil)
end

T["the agent cancels a call and reuses its id: the new call is polled by one chain"] = function()
  register_tool("ask")
  -- Record when each request is polled.
  child.lua([[
    local broker = require("duet.broker")
    local poll = broker.poll
    _G.polls = {}
    broker.poll = function(id)
      _G.polls[id] = _G.polls[id] or {}
      table.insert(_G.polls[id], vim.uv.hrtime() / 1e6)
      return poll(id)
    end
  ]])
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  local first = child.lua_get("_G.reqs.ask.id")
  bridge:notify("notifications/cancelled", { requestId = 1 })
  eq(wait_cancelled("ask"), { "cancelled" })
  bridge:request(1, "tools/call", call("ask"))
  child.lua("_G.first = ...", { first })
  eq(child.lua_get("_G.wait(function() return _G.reqs.ask.id ~= _G.first end)"), true)
  local second = child.lua_get("_G.reqs.ask.id")
  -- One chain waits 25, 50, 100 ms, then 200 ms each time, between polls: poll i comes at
  -- least the sum of those delays after the first, however slow the runner (less the jitter
  -- of the first poll's trip). A second chain on the call polls it about twice as often.
  child.lua("_G.second = ...", { second })
  eq(child.lua_get("_G.wait(function() return #(_G.polls[_G.second] or {}) >= 10 end, 10000)"), true)
  local times = child.lua_get("_G.polls[_G.second]")
  local least, delay = 0, 25
  for i = 2, #times do
    least = least + delay
    delay = math.min(delay * 2, 200)
    local after = times[i] - times[1]
    eq({ "poll " .. i, after >= least - 150 }, { "poll " .. i, true })
  end
  bridge:request(2, "ping")
  bridge:wait_response(2)
  eq(bridge:response(1), nil)
end

T["a poll that fails while the editor runs: the call gets the error, the request is withdrawn"] = function()
  register_tool("ask")
  child.lua([[require("duet.broker").poll = function() error("poll broke", 0) end]])
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  local result = tool_result(bridge:wait_response(1))
  eq(result[2], true)
  eq(result[1]:find("poll broke", 1, true) ~= nil, true)
  eq(wait_cancelled("ask"), { "bridge: poll failed" })
  eq(child.lua_get("_G.reqs.ask.state"), "cancelled")
end

T["errors: an unknown tool, a failing handler, a call the editor cancels, a timeout"] = function()
  register_tool("refuse", "return nil, 'boom'")
  register_tool("ask", [[vim.schedule(function() req:cancel("user gave up") end)]])
  register_tool("slow", nil, { timeout_ms = 100 })
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("nope"))
  eq(bridge:wait_response(1).error, { code = INVALID_PARAMS, message = "broker: unknown tool: nope" })
  local cases = {
    { tool = "refuse", want = { "boom", true } },
    { tool = "ask", want = { "cancelled: user gave up", true } },
    { tool = "slow", want = { "slow: timed out after 100 ms", true } },
  }
  for i, case in ipairs(cases) do
    bridge:request(i + 1, "tools/call", call(case.tool))
    eq({ case.tool, tool_result(bridge:wait_response(i + 1)) }, { case.tool, case.want })
  end
end

T["prompts: list them, get one, an unknown prompt and a missing argument"] = function()
  child.lua([[
    require("duet.broker").register_prompt({
      name = "review",
      description = "review a file",
      arguments = { { name = "file", required = true } },
      handler = function(args)
        return "Review " .. args.file
      end,
    })
  ]])
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "prompts/list")
  -- The user's review replaces the built-in one; the built-in explain comes before it
  -- (tests/e2e/test_explain_prompt.lua).
  local prompts = bridge:wait_response(1).result.prompts
  eq(prompts[2], { name = "review", description = "review a file", arguments = { { name = "file", required = true } } })
  eq(#prompts, 2)
  eq(prompts[1].name, "explain")
  bridge:request(2, "prompts/get", { name = "review", arguments = { file = "a.lua" } })
  eq(bridge:wait_response(2).result.messages, {
    { role = "user", content = { type = "text", text = "Review a.lua" } },
  })
  bridge:request(3, "prompts/get", { name = "nope" })
  eq(bridge:wait_response(3).error, { code = INVALID_PARAMS, message = "broker: unknown prompt: nope" })
  bridge:request(4, "prompts/get", { name = "review" })
  eq(bridge:wait_response(4).error, { code = INVALID_PARAMS, message = "review: missing argument: file" })
end

T["the agent goes away (stdin closed) with a call pending: the bridge exits 0, the call is cancelled"] = function()
  register_tool("ask")
  local bridge = start()
  bridge:initialize()
  bridge:request(1, "tools/call", call("ask"))
  wait_handler("ask")
  bridge:close_stdin()
  eq(bridge:wait_exit(), 0)
  eq(wait_cancelled("ask"), { "bridge gone" })
  eq(bridge:response(1), nil)
end

return T
