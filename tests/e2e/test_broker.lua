-- Acceptance tests of the broker (issue #11): a tool registered with the public API is called
-- by a bridge, a real RPC client process (tests/e2e/fixtures/fake_bridge.lua), the way
-- bridge/mcp.lua will (#12). The bridge gets an id at once and polls; a tool that waits for
-- the user stays pending while the editor works on, and the bridge gets the user's answer, a
-- handler's error or a timeout. A request the user gives up on is polled as cancelled. A
-- bridge that cancels, or exits, cancels its requests. The bridge lists the tools and
-- prompts and gets a prompt, with the kind of error for an unknown one or a missing argument.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local FIXTURE = vim.fs.joinpath(vim.fn.getcwd(), "tests/e2e/fixtures/fake_bridge.lua")

---@type vim.SystemObj[]
local bridges = {}

local T, child = e.new_set({
  hooks = {
    post_case = function()
      for _, proc in ipairs(bridges) do
        if not proc:is_closing() then
          proc:kill("sigterm")
        end
      end
      bridges = {}
    end,
  },
})

---@class duet.test.Bridge
---@field proc vim.SystemObj
---@field answers table[]  -- the bridge's answers, in order
---@field chan integer     -- its channel id in the child

---Start a fake bridge connected to the child, and wait for its channel id.
---@return duet.test.Bridge
local function start_bridge()
  local bridge = { answers = {} }
  local pending = ""
  bridge.proc = vim.system({ vim.v.progpath, "--clean", "-l", FIXTURE, child.lua_get("vim.v.servername") }, {
    stdin = true,
    env = h.isolated_env(child.home .. "/bridge"),
    stdout = function(_, data)
      pending = pending .. (data or "")
      while pending:find("\n") do
        local line, rest = pending:match("^([^\n]*)\n(.*)$")
        pending = rest
        table.insert(bridge.answers, vim.json.decode(line))
      end
    end,
  })
  table.insert(bridges, bridge.proc)
  assert(
    h.wait(function()
      return #bridge.answers > 0
    end, 5000),
    "the bridge did not connect"
  )
  bridge.chan = bridge.answers[1].chan
  return bridge
end

---Send `cmd` to the bridge and wait for its answer.
---@param bridge duet.test.Bridge
---@param cmd table
---@return table answer
local function request(bridge, cmd)
  local n = #bridge.answers
  bridge.proc:write(vim.json.encode(cmd) .. "\n")
  assert(
    h.wait(function()
      return #bridge.answers > n
    end),
    "no answer from the bridge to " .. vim.inspect(cmd)
  )
  return bridge.answers[n + 1]
end

---Poll request `id` through the bridge until it is no longer pending.
---@param bridge duet.test.Bridge
---@param id integer
---@return table answer the first answer that is not pending
local function settled(bridge, id)
  local deadline = vim.uv.now() + h.timeout()
  while true do
    local answer = request(bridge, { op = "poll", id = id })
    if answer.state ~= "pending" then
      return answer
    end
    assert(vim.uv.now() < deadline, "request " .. id .. " is still pending")
    h.settle(20) -- between polls
  end
end

---In the child: register tool `name`, whose handler keeps its request in `_G.reqs[name]`,
---records the reasons it was cancelled for in `_G.cancelled`, and runs `body` (Lua code with
---`args` and `req`) for its return values.
---@param name string
---@param body? string
---@param timeout_ms? integer
local function register_waiting_tool(name, body, timeout_ms)
  child.lua(
    [[
    local name, body, timeout_ms = ...
    body = body ~= vim.NIL and body or nil
    timeout_ms = timeout_ms ~= vim.NIL and timeout_ms or nil
    _G.reqs, _G.cancelled = _G.reqs or {}, _G.cancelled or {}
    local run = assert(loadstring("local args, req = ... " .. (body or "")))
    require("duet.broker").register_tool({
      name = name,
      description = "a tool of the test",
      input_schema = { type = "object" },
      timeout_ms = timeout_ms,
      handler = function(args, req)
        _G.reqs[name] = req
        req:on_cancel(function(reason)
          table.insert(_G.cancelled, reason)
        end)
        return run(args, req)
      end,
    })
  ]],
    { name, body or vim.NIL, timeout_ms or vim.NIL }
  )
end

---Wait in the child until the handler of tool `name` has run.
---@param name string
local function wait_handler(name)
  child.lua("_G.name = ...", { name })
  eq(child.lua_get("_G.wait(function() return _G.reqs[_G.name] ~= nil end)"), true)
end

T["a tool that waits for the user: the bridge polls while the editor works on, then gets the answer"] = function()
  -- The handler returns nothing: it settles its request when the user runs :Answer.
  register_waiting_tool(
    "ask",
    [[vim.api.nvim_create_user_command("Answer", function(o) req:resolve(o.args .. " to " .. args.q) end, { nargs = 1 })]]
  )
  local bridge = start_bridge()
  local submitted = request(bridge, { op = "submit", tool = "ask", args = { q = "the plan" } })
  eq(type(submitted.id), "number")
  wait_handler("ask")
  eq(request(bridge, { op = "poll", id = submitted.id }), { state = "pending" })

  -- The editor answers the user meanwhile.
  e.edit(child, "notes.txt", { "draft" })
  e.type(child, "ccedited<Esc>")
  eq(e.buffer_lines(child, "notes.txt"), { "edited" })
  eq(request(bridge, { op = "poll", id = submitted.id }), { state = "pending" })

  e.cmd(child, "Answer yes")
  eq(request(bridge, { op = "poll", id = submitted.id }), { state = "done", result = "yes to the plan" })
  -- The result is read once.
  eq(
    request(bridge, { op = "poll", id = submitted.id }),
    { state = "error", result = "broker: unknown request " .. submitted.id }
  )
end

T["a handler that returns a value or fails: the bridge gets the result or the error"] = function()
  register_waiting_tool("echo", "return 'echo: ' .. args.text")
  register_waiting_tool("fail", "error('boom', 0)")
  register_waiting_tool("refuse", "return nil, 'refuse: not now'")
  local bridge = start_bridge()
  local cases = {
    { tool = "echo", args = { text = "hi" }, want = { state = "done", result = "echo: hi" } },
    { tool = "fail", want = { state = "error", result = "fail: boom" } },
    { tool = "refuse", want = { state = "error", result = "refuse: not now" } },
  }
  for _, case in ipairs(cases) do
    local submitted = request(bridge, { op = "submit", tool = case.tool, args = case.args })
    eq({ case.tool, settled(bridge, submitted.id) }, { case.tool, case.want })
  end
  eq(request(bridge, { op = "submit", tool = "nope" }), { err = "broker: unknown tool: nope", kind = "unknown" })
end

T["a tool that times out: the bridge gets the timeout and the handler is told"] = function()
  register_waiting_tool("slow", nil, 100)
  local bridge = start_bridge()
  local submitted = request(bridge, { op = "submit", tool = "slow" })
  eq(settled(bridge, submitted.id), { state = "error", result = "slow: timed out after 100 ms" })
  eq(child.lua_get("_G.cancelled"), { "timeout" })
end

T["the user gives up on a request: the bridge polls it as cancelled, with the reason"] = function()
  register_waiting_tool(
    "ask",
    [[vim.api.nvim_create_user_command("GiveUp", function(o) req:cancel(o.args) end, { nargs = 1 })]]
  )
  local bridge = start_bridge()
  local submitted = request(bridge, { op = "submit", tool = "ask" })
  wait_handler("ask")
  eq(request(bridge, { op = "poll", id = submitted.id }), { state = "pending" })
  e.cmd(child, "GiveUp not now")
  eq(request(bridge, { op = "poll", id = submitted.id }), { state = "cancelled", result = "not now" })
  eq(child.lua_get("_G.wait(function() return #_G.cancelled > 0 end)"), true)
  eq(child.lua_get("_G.cancelled"), { "not now" })
  eq(
    request(bridge, { op = "poll", id = submitted.id }),
    { state = "error", result = "broker: unknown request " .. submitted.id }
  )
end

T["a bridge that cancels a request: the handler is told and the request is gone"] = function()
  register_waiting_tool("ask")
  local bridge = start_bridge()
  local submitted = request(bridge, { op = "submit", tool = "ask" })
  wait_handler("ask")
  eq(request(bridge, { op = "cancel", id = submitted.id }), { cancelled = true })
  eq(child.lua_get("_G.wait(function() return #_G.cancelled > 0 end)"), true)
  eq(child.lua_get("_G.cancelled"), { "cancelled" })
  eq(child.lua_get("_G.reqs.ask.state"), "cancelled")
  eq(
    request(bridge, { op = "poll", id = submitted.id }),
    { state = "error", result = "broker: unknown request " .. submitted.id }
  )
end

T["a bridge that exits: its pending requests are cancelled, another bridge's are not"] = function()
  register_waiting_tool("ask")
  local gone, other = start_bridge(), start_bridge()
  local first = request(gone, { op = "submit", tool = "ask" })
  wait_handler("ask")
  local second = request(other, { op = "submit", tool = "ask" })
  child.lua("_G.second = ...", { second.id })
  eq(child.lua_get("_G.wait(function() return _G.reqs.ask.id == _G.second end)"), true)
  gone.proc:write(vim.json.encode({ op = "exit" }) .. "\n")
  gone.proc:wait(h.timeout())
  eq(child.lua_get("_G.wait(function() return #_G.cancelled > 0 end, 5000)"), true)
  eq(child.lua_get("_G.cancelled"), { "bridge gone" })
  eq(
    child.lua_get("require('duet.broker').poll(...)", { first.id }),
    { state = "error", result = "broker: unknown request " .. first.id }
  )
  eq(request(other, { op = "poll", id = second.id }), { state = "pending" })
end

T["the bridge lists the tools and prompts and gets a prompt"] = function()
  register_waiting_tool("b_tool")
  register_waiting_tool("a_tool")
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
  local bridge = start_bridge()
  local tool = { description = "a tool of the test", input_schema = { type = "object" } }
  local tools = request(bridge, { op = "tools" }).tools
  eq(
    vim.tbl_map(function(spec)
      return spec.name
    end, tools),
    {
      "a_tool",
      "b_tool",
      "duet_ping",
      "get_context",
      "open_file",
      "request_review",
      "review_document",
      "show",
      "walkthrough",
    }
  )
  -- duet's own after them, built in (open_file and get_context: tests/e2e/test_tools.lua; show:
  -- tests/e2e/test_show.lua; request_review: tests/e2e/test_request_review.lua).
  eq({ tools[1], tools[2], tools[3] }, {
    vim.tbl_extend("force", tool, { name = "a_tool" }),
    vim.tbl_extend("force", tool, { name = "b_tool" }),
    {
      name = "duet_ping",
      title = "Ping duet",
      description = "Check that duet's connection to the user's Neovim works. Returns pong and the Neovim version.",
    },
  })
  -- The user's review replaces the built-in one; the built-in review-pr and walkthrough follow it
  -- (tests/e2e/test_walkthrough_prompt.lua, tests/e2e/test_review_pr.lua).
  local prompts = request(bridge, { op = "prompts" }).prompts
  eq(prompts[1], { name = "review", description = "review a file", arguments = { { name = "file", required = true } } })
  eq(#prompts, 3)
  eq({ prompts[2].name, prompts[3].name }, { "review-pr", "walkthrough" })
  eq(request(bridge, { op = "prompt", name = "review", args = { file = "a.lua" } }), { prompt = "Review a.lua" })
  eq(request(bridge, { op = "prompt", name = "nope" }), { err = "broker: unknown prompt: nope", kind = "unknown" })
  eq(
    request(bridge, { op = "prompt", name = "review" }),
    { err = "review: missing argument: file", kind = "invalid_params" }
  )
end

return T
