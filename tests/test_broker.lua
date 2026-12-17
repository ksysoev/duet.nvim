-- Unit tests of duet.broker: the tool and prompt registry, and the lifecycle of a request
-- (submit, pending, settled, polled, cancelled, timed out, its bridge gone). Each case runs
-- in a fresh child Neovim, so its log is the case's own. The built-in tools and prompts are taken out
-- first, so the broker starts empty; tests/test_broker_builtin.lua checks them.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua([[
        _G.broker = require("duet.broker")
        for _, tool in ipairs(broker.list_tools()) do
          broker.unregister_tool(tool.name)
        end
        for _, prompt in ipairs(broker.list_prompts()) do
          broker.unregister_prompt(prompt.name)
        end
        _G.ran, _G.cancelled = {}, {}
        -- A tool whose handler runs `body` (code with `args` and `req`) for its return values,
        -- after keeping its request in `_G.req` and recording why it was cancelled.
        function _G.tool(name, body, extra)
          local run = assert(loadstring("local args, req = ... " .. (body or "")))
          broker.register_tool(vim.tbl_extend("force", {
            name = name,
            handler = function(args, req)
              table.insert(_G.ran, name)
              _G.req = req
              req:on_cancel(function(reason)
                table.insert(_G.cancelled, reason)
              end)
              return run(args, req)
            end,
          }, extra or {}))
        end
      ]])
    end,
    post_once = child.stop,
  },
})

---Run `code` in the child and return its value.
---@param code string
---@param args? any[]
---@return any
local function run(code, args)
  return child.lua(code, args)
end

---Wait in the child until `expr` (Lua) is true.
---@param expr string
---@param ms? integer
local function wait_for(expr, ms)
  eq({ expr, run(("return _G.wait(function() return %s end, %d)"):format(expr, ms or h.TIMEOUT)) }, { expr, true })
end

---The lines of the child's duet.log.
---@return string
local function log_text()
  return table.concat(run("return vim.fn.readfile(require('duet.log').path())"), "\n")
end

T["register_tool()"] = MiniTest.new_set()

T["register_tool()"]["rejects an invalid spec"] = function()
  local cases = {
    { "no spec", "nil" },
    { "no name", "{ handler = function() end }" },
    { "an empty name", "{ name = '', handler = function() end }" },
    { "a name with a space", "{ name = 'a b', handler = function() end }" },
    { "no handler", "{ name = 'x' }" },
    { "a schema that is not a table", "{ name = 'x', handler = function() end, input_schema = 'object' }" },
    { "a zero timeout", "{ name = 'x', handler = function() end, timeout_ms = 0 }" },
    { "a fractional timeout", "{ name = 'x', handler = function() end, timeout_ms = 1.5 }" },
  }
  for _, case in ipairs(cases) do
    local ok = run(("return pcall(broker.register_tool, %s)"):format(case[2]))
    eq({ case[1], ok }, { case[1], false })
  end
  eq(run("return broker.list_tools()"), {})
end

-- MCP's rule for tool names (1 to 128 of A-Z a-z 0-9 _ - .), for tools and prompts alike.
T["names"] = MiniTest.new_set({
  parametrize = {
    { "letters and digits", "getUser", true },
    { "underscores", "DATA_EXPORT_v2", true },
    { "dots", "admin.tools.list", true },
    { "a hyphen", "open-file", true },
    { "128 characters", string.rep("a", 128), true },
    { "empty", "", false },
    { "129 characters", string.rep("a", 129), false },
    { "a space", "a b", false },
    { "a comma", "a,b", false },
    { "a slash", "a/b", false },
    { "a non-ASCII letter", "t\195\182ol", false },
  },
})

T["names"]["%s"] = function(_, name, valid)
  local got = run(
    [[
    local name = ...
    local tool = pcall(broker.register_tool, { name = name, handler = function() end })
    local prompt = pcall(broker.register_prompt, { name = name, handler = function() end })
    return { tool, prompt }
  ]],
    { name }
  )
  eq(got, { valid, valid })
end

T["register_tool()"]["keeps a copy of the spec"] = function()
  run([[
    _G.spec = {
      name = "t",
      description = "first",
      input_schema = { type = "object" },
      handler = function() return "first" end,
    }
    broker.register_tool(_G.spec)
    _G.spec.description = "changed"
    _G.spec.input_schema.type = "changed"
    _G.spec.handler = function() return "changed" end
    _G.pspec = { name = "p", arguments = { { name = "a" } }, handler = function() return "first" end }
    broker.register_prompt(_G.pspec)
    _G.pspec.arguments[1].name = "changed"
    _G.pspec.handler = function() return "changed" end
    _G.id = broker.submit("s", "t")
    vim.schedule(function() _G.after = true end)
  ]])
  wait_for("_G.after")
  eq(run("return broker.list_tools()"), { { name = "t", description = "first", input_schema = { type = "object" } } })
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "first" })
  eq(run("return broker.list_prompts()"), { { name = "p", arguments = { { name = "a" } } } })
  eq(run("return broker.get_prompt('p')"), "first")
end

T["register_tool()"]["lists the tools sorted by name, as copies"] = function()
  run([[
    _G.tool("b", nil, { title = "B", description = "the b tool", input_schema = { type = "object" } })
    _G.tool("a")
    _G.tool("c")
    broker.unregister_tool("c")
    broker.list_tools()[2].input_schema.type = "changed"
  ]])
  eq(run("return broker.list_tools()"), {
    { name = "a" },
    { name = "b", title = "B", description = "the b tool", input_schema = { type = "object" } },
  })
end

T["register_tool()"]["replaces a tool registered under the same name"] = function()
  run([[
    _G.tool("t", "return 'first'")
    _G.tool("t", "return 'second'", { description = "second" })
    _G.id = broker.submit("s", "t")
  ]])
  eq(run("return broker.list_tools()"), { { name = "t", description = "second" } })
  wait_for("#_G.ran > 0")
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "second" })
end

T["submit()"] = MiniTest.new_set()

T["submit()"]["rejects a channel that is not a positive integer, and arguments that are not a table"] = function()
  run("_G.tool('t')")
  local cases = {
    { "a fractional channel", "{}, { chan = 1.5 }" },
    { "a zero channel", "{}, { chan = 0 }" },
    { "a negative channel", "{}, { chan = -3 }" },
    { "a string channel", "{}, { chan = '3' }" },
    { "string arguments", "'x'" },
  }
  for _, case in ipairs(cases) do
    local ok = run(("return pcall(broker.submit, 's', 't', %s)"):format(case[2]))
    eq({ case[1], ok }, { case[1], false })
  end
  eq(run("return broker.poll(1)"), { state = "error", result = "broker: unknown request 1" })
end

T["submit()"]["takes JSON null arguments as none"] = function()
  run("_G.tool('t', 'return vim.inspect(args)'); _G.id = broker.submit('s', 't', vim.NIL)")
  wait_for("#_G.ran > 0")
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "{}" })
end

T["submit()"]["returns an id at once and runs the handler on a later turn"] = function()
  run("_G.tool('t')")
  eq(run("local id = broker.submit('s', 't', { x = 1 }); return { id, #_G.ran, broker.poll(id) }"), {
    1,
    0,
    { state = "pending" },
  })
  wait_for("#_G.ran > 0")
  eq(run("return { _G.req.id, _G.req.session_id, _G.req.tool, _G.req.args, _G.req.state }"), {
    1,
    "s",
    "t",
    { x = 1 },
    "pending",
  })
  eq(run("return { broker.submit('s', 't'), broker.submit('s', 't') }"), { 2, 3 })
end

T["submit()"]["fails for an unknown tool"] = function()
  eq(run("local id, err, kind = broker.submit('s', 'nope', {}); return { id = id, err = err, kind = kind }"), {
    err = "broker: unknown tool: nope",
    kind = "unknown",
  })
end

T["submit()"]["settles the request from what the handler returns or throws"] = function()
  local cases = {
    { "a value", "return 'hello ' .. args.who", { state = "done", result = "hello you" } },
    { "nil and an error", "return nil, 'no file'", { state = "error", result = "no file" } },
    { "an error thrown", "error('boom', 0)", { state = "error", result = "t: boom" } },
    { "not a string", "return 42", { state = "error", result = "t: the handler returned a number" } },
    { "nothing, then resolve()", "req:resolve('later')", { state = "done", result = "later" } },
    { "nothing, then reject()", "req:reject('bad')", { state = "error", result = "bad" } },
    { "nil and an error table", "return nil, { message = 'no access' }", { state = "error", result = "no access" } },
    { "an error table thrown", "error({ message = 'bad args' })", { state = "error", result = "t: bad args" } },
    { "reject() with a table", "req:reject({ message = 'denied' })", { state = "error", result = "denied" } },
    { "reject() with nil", "req:reject()", { state = "error", result = "t: failed" } },
    {
      "reject() with a table without a message",
      "req:reject({ code = 1 })",
      { state = "error", result = "t: failed" },
    },
    { "nil and a table without a message", "return nil, {}", { state = "error", result = "t: failed" } },
    { "a table without a message thrown", "error({ code = 1 })", { state = "error", result = "t: failed" } },
    { "reject() with a number", "req:reject(42)", { state = "error", result = "42" } },
  }
  for _, case in ipairs(cases) do
    run("_G.ran = {}; _G.tool('t', ...); _G.id = broker.submit('s', 't', { who = 'you' })", { case[2] })
    wait_for("#_G.ran > 0")
    eq({ case[1], run("return broker.poll(_G.id)") }, { case[1], case[3] })
  end
end

T["poll()"] = MiniTest.new_set()

T["poll()"]["gives a settled result once, then forgets the request"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  eq(run("return broker.poll(_G.id)"), { state = "pending" })
  eq(run("return broker.poll(_G.id)"), { state = "pending" })
  eq(run("return _G.req:resolve('ok')"), true)
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "ok" })
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "broker: unknown request 1" })
  eq(run("return broker.poll(99)"), { state = "error", result = "broker: unknown request 99" })
end

T["Request"] = MiniTest.new_set()

T["Request"]["ignores a second resolve or reject, with a log entry"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  eq(run("return { _G.req:resolve('first'), _G.req:resolve('second'), _G.req:reject('late') }"), { true, false, false })
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "first" })
  local text = log_text()
  eq(text:find("broker: request 1 (t) is done already; resolve ignored", 1, true) ~= nil, true)
  eq(text:find("broker: request 1 (t) is done already; reject ignored", 1, true) ~= nil, true)
end

T["Request"]["resolve() with a non-string in the handler itself: one failure, one log entry"] = function()
  run("_G.tool('t', 'req:resolve(42)'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "t: resolve() needs a string, got a number" })
  local text = log_text()
  eq(text:find("already", 1, true), nil)
  eq(text:find("broker: tool t failed: ", 1, true) ~= nil, true)
end

T["Request"]["resolve() with a non-string fails the request, then raises"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  local got = run("local ok, err = pcall(_G.req.resolve, _G.req, { 1 }); return { ok, err }")
  eq(got[1], false)
  eq(got[2]:find("broker: resolve() needs a string, got a table", 1, true) ~= nil, true)
  -- The bridge is not left waiting.
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "t: resolve() needs a string, got a table" })
end

T["Request"]["cancel() from the editor: kept until polled as cancelled, with the reason"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  eq(run("return { _G.req:cancel('user gave up'), #_G.cancelled, _G.req.state }"), { true, 0, "cancelled" })
  wait_for("#_G.cancelled > 0")
  eq(run("return _G.cancelled"), { "user gave up" })
  eq(run("return broker.poll(_G.id)"), { state = "cancelled", result = "user gave up" })
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "broker: unknown request 1" })
end

T["Request"]["cancel() gives the default reason, and is ignored on a settled request"] = function()
  run("_G.tool('t'); _G.a = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  run("_G.first = _G.req; _G.b = broker.submit('s', 't')")
  wait_for("#_G.ran > 1")
  eq(run("return { _G.first:cancel(), _G.req:resolve('ok'), _G.req:cancel(), _G.first:cancel() }"), {
    true,
    true,
    false,
    false,
  })
  eq(run("return { broker.poll(_G.a), broker.poll(_G.b) }"), {
    { state = "cancelled", result = "cancelled" },
    { state = "done", result = "ok" },
  })
  eq(log_text():find("broker: request 2 (t) is done already; cancel ignored", 1, true) ~= nil, true)
end

T["cancel()"] = MiniTest.new_set()

T["cancel()"]["runs on_cancel with the reason and forgets the request"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  -- on_cancel runs after the call has returned (to the bridge, over RPC), not inside it.
  eq(run("return { broker.cancel(_G.id, 'user left'), #_G.cancelled, _G.req.state, _G.req:pending() }"), {
    true,
    0,
    "cancelled",
    false,
  })
  wait_for("#_G.cancelled > 0")
  eq(run("return _G.cancelled"), { "user left" })
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "broker: unknown request 1" })
  -- A handler that settles it afterwards is ignored; a second cancel finds nothing.
  eq(run("return { _G.req:resolve('too late'), broker.cancel(_G.id) }"), { false, false })
  eq(run("return _G.cancelled"), { "user left" })
end

T["cancel()"]["gives the default reason; an on_cancel added later runs on the next turn"] = function()
  run("_G.tool('t'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  run("broker.cancel(_G.id)")
  eq(run("_G.req:on_cancel(function(r) table.insert(_G.cancelled, 'late ' .. r) end); return _G.cancelled"), {
    "cancelled",
  })
  wait_for("#_G.cancelled == 2")
  eq(run("return _G.cancelled"), { "cancelled", "late cancelled" })
end

T["cancel()"]["before the handler ran: the handler never runs"] = function()
  run([[
    _G.tool('t')
    local id = broker.submit('s', 't')
    _G.result = broker.cancel(id)
    -- Scheduled after the handler's run, so it runs once that turn is over.
    vim.schedule(function() _G.after = true end)
  ]])
  wait_for("_G.after")
  eq(run("return { _G.result, _G.ran }"), { true, {} })
end

T["cancel()"]["of a settled request only forgets it"] = function()
  run("_G.tool('t', 'return \"ok\"'); _G.id = broker.submit('s', 't')")
  wait_for("#_G.ran > 0")
  eq(run("return broker.cancel(_G.id)"), false)
  eq(run("return { _G.cancelled, broker.poll(_G.id).result }"), { {}, "broker: unknown request 1" })
end

T["a handler that waits for the user does not block the editor"] = function()
  -- The handler returns at once; a timer settles the request once the "user" has answered.
  run([[
    _G.tool("ask", [=[
      local timer = vim.uv.new_timer()
      timer:start(20, 20, vim.schedule_wrap(function()
        if _G.answer then
          timer:close()
          req:resolve(_G.answer)
        end
      end))
    ]=])
    _G.id = broker.submit("s", "ask")
  ]])
  wait_for("#_G.ran > 0")
  -- The editor answers other requests while the tool waits.
  eq(child.lua_get("1 + 1"), 2)
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "typed meanwhile" })
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), { "typed meanwhile" })
  eq(run("return broker.poll(_G.id)"), { state = "pending" })
  run("_G.answer = 'yes'")
  wait_for("_G.req.state == 'done'")
  eq(run("return broker.poll(_G.id)"), { state = "done", result = "yes" })
end

T["timeout_ms"] = MiniTest.new_set()

T["timeout_ms"]["fails a request not settled in time and tells the handler"] = function()
  run("_G.tool('slow', nil, { timeout_ms = 50 }); _G.id = broker.submit('s', 'slow')")
  wait_for("#_G.cancelled > 0")
  eq(run("return { _G.cancelled, _G.req:resolve('late') }"), { { "timeout" }, false })
  -- Kept until the bridge polls it.
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "slow: timed out after 50 ms" })
end

T["timeout_ms"]["is a util.poll, cancelled once the request settles"] = function()
  run([[
    local util = require("duet.util")
    local poll = util.poll
    _G.polls = {}
    util.poll = function(timeout_ms, check, cb, opts)
      local handle = poll(timeout_ms, check, cb, opts)
      table.insert(_G.polls, { name = opts.name, timeout_ms = timeout_ms, handle = handle })
      return handle
    end
    _G.tool('quick', nil, { timeout_ms = 5000 })
    _G.id = broker.submit('s', 'quick')
  ]])
  wait_for("#_G.ran > 0")
  eq(run("return { _G.polls[1].name, _G.polls[1].timeout_ms, _G.polls[1].handle:pending() }"), {
    "broker: request 1 (quick) timeout",
    5000,
    true,
  })
  run("_G.req:resolve('ok')")
  eq(run("return _G.polls[1].handle:pending()"), false)
end

T["timeout_ms"]["does not touch a request settled in time"] = function()
  run([[
    _G.tool('quick', 'if args.slow then return end return "fast"', { timeout_ms = 50 })
    _G.id = broker.submit('s', 'quick')
    -- A second request on the same tool, which times out: by then the first one's
    -- timeout is long due.
    _G.slow = broker.submit('s', 'quick', { slow = true })
  ]])
  wait_for("#_G.cancelled > 0")
  eq(run("return { _G.cancelled, broker.poll(_G.id) }"), { { "timeout" }, { state = "done", result = "fast" } })
  eq(run("return broker.poll(_G.slow)"), { state = "error", result = "quick: timed out after 50 ms" })
end

-- How a request that its handler leaves pending ends, by the tool's timeout_ms and on_timeout
-- (Lua code for the spec fields) and the call's arguments.
local TIMEOUT_CASES = {
  {
    name = "fails by default",
    spec = "{ timeout_ms = 50 }",
    poll = { state = "error", result = "slow: timed out after 50 ms" },
  },
  {
    name = "fails with on_timeout fail",
    spec = "{ timeout_ms = 50, on_timeout = 'fail' }",
    poll = { state = "error", result = "slow: timed out after 50 ms" },
  },
  {
    name = "is cancelled with on_timeout cancel",
    spec = "{ timeout_ms = 50, on_timeout = 'cancel' }",
    poll = { state = "cancelled", result = "timeout" },
  },
  {
    name = "a function of the arguments fails",
    spec = "{ timeout_ms = function(args) return args.ms end }",
    args = { ms = 40 },
    poll = { state = "error", result = "slow: timed out after 40 ms" },
  },
  {
    name = "a function of the arguments with on_timeout cancel",
    spec = "{ timeout_ms = function(args) return args.ms * 2 end, on_timeout = 'cancel' }",
    args = { ms = 20 },
    poll = { state = "cancelled", result = "timeout" },
  },
}

T["timeout_ms"]["ends a request as on_timeout says, from a number or a function"] = function()
  for _, case in ipairs(TIMEOUT_CASES) do
    local got = run(
      [[
        local spec, args = ...
        _G.cancelled = {}
        _G.tool('slow', nil, assert(loadstring('return ' .. spec))())
        local id = broker.submit('s', 'slow', args)
        _G.wait(function() return #_G.cancelled > 0 end)
        -- Settled by the timeout: a late answer is ignored.
        local late = _G.req:resolve('late')
        return { cancelled = _G.cancelled, late = late, poll = broker.poll(id) }
      ]],
      { case.spec, case.args or vim.NIL }
    )
    eq({ case.name, got }, { case.name, { cancelled = { "timeout" }, late = false, poll = case.poll } })
  end
end

T["timeout_ms"]["a function that gives nil sets no timeout"] = function()
  run([[
    local util = require("duet.util")
    local poll = util.poll
    _G.polls = {}
    util.poll = function(timeout_ms, check, cb, opts)
      table.insert(_G.polls, opts.name)
      return poll(timeout_ms, check, cb, opts)
    end
    _G.tool('open', nil, { timeout_ms = function() return nil end, on_timeout = 'cancel' })
    _G.id = broker.submit('s', 'open')
  ]])
  wait_for("#_G.ran > 0")
  eq(run("return { _G.polls, broker.poll(_G.id) }"), { {}, { state = "pending" } })
end

T["timeout_ms"]["a function that fails or gives no timeout fails the call before the handler runs"] = function()
  local cases = {
    { "throws", "function() error('boom', 0) end", "bad: timeout_ms failed: boom" },
    { "gives zero", "function() return 0 end", "bad: timeout_ms returned 0, not a positive integer" },
    { "gives a fraction", "function() return 1.5 end", "bad: timeout_ms returned 1.5, not a positive integer" },
    { "gives a string", "function() return '50' end", 'bad: timeout_ms returned "50", not a positive integer' },
  }
  for _, case in ipairs(cases) do
    local got = run(
      [[
        _G.ran = {}
        _G.tool('bad', nil, { timeout_ms = assert(loadstring('return ' .. ...))() })
        local id = broker.submit('s', 'bad')
        local polled = broker.poll(id)
        -- The handler must not run on a later turn either.
        _G.h.settle(50)
        return { polled, _G.ran }
      ]],
      { case[2] }
    )
    eq({ case[1], got }, { case[1], { { state = "error", result = case[3] }, {} } })
  end
  eq(log_text():find("bad: timeout_ms failed: boom", 1, true) ~= nil, true)
end

T["timeout_ms"]["a request settled just before its timeout fires keeps its result"] = function()
  for _, on_timeout in ipairs({ "fail", "cancel" }) do
    local got = run(
      [[
        local on_timeout = ...
        local util = require("duet.util")
        local poll = util.poll
        _G.cancelled = {}
        -- The timeout's callback, to fire it by hand once the request has settled, as a timer
        -- tick queued in the same turn would.
        local fire
        util.poll = function(timeout_ms, check, cb, opts)
          fire = cb
          return poll(timeout_ms, check, cb, opts)
        end
        _G.tool('edge', nil, { timeout_ms = 5000, on_timeout = on_timeout })
        local id = broker.submit('s', 'edge')
        util.poll = poll
        _G.wait(function() return _G.req ~= nil and _G.req.tool == 'edge' and _G.req.id == id end)
        _G.req:resolve('in time')
        fire(nil, true)
        return { broker.poll(id), _G.cancelled }
      ]],
      { on_timeout }
    )
    eq({ on_timeout, got }, { on_timeout, { { state = "done", result = "in time" }, {} } })
  end
end

T["register_tool()"]["rejects an invalid on_timeout or timeout_ms type"] = function()
  local cases = {
    { "an unknown on_timeout", "{ name = 'x', handler = function() end, timeout_ms = 10, on_timeout = 'drop' }" },
    { "an on_timeout that is not a string", "{ name = 'x', handler = function() end, on_timeout = true }" },
    { "a timeout that is a string", "{ name = 'x', handler = function() end, timeout_ms = '10' }" },
  }
  for _, case in ipairs(cases) do
    local ok = run(("return (pcall(broker.register_tool, %s))"):format(case[2]))
    eq({ case[1], ok }, { case[1], false })
  end
end

T["bridge channel"] = MiniTest.new_set()

T["bridge channel"]["closed: its requests are cancelled and forgotten, others kept"] = function()
  run([[
    _G.tool('t')
    _G.tool('done', 'return "unread"')
    _G.bridge = vim.fn.jobstart({ "cat" })
    _G.other = vim.fn.jobstart({ "cat" })
    _G.pending_id = broker.submit('s', 't', {}, { chan = _G.bridge })
    _G.unread_id = broker.submit('s', 'done', {}, { chan = _G.bridge })
    _G.other_id = broker.submit('s', 't', {}, { chan = _G.other })
    _G.plain_id = broker.submit('s', 't')
  ]])
  wait_for("#_G.ran == 4")
  run("vim.fn.jobstop(_G.bridge)")
  -- The channels are checked once a second.
  wait_for("#_G.cancelled > 0", 5000)
  eq(run("return _G.cancelled"), { "bridge gone" })
  eq(run("return { broker.poll(_G.pending_id).result, broker.poll(_G.unread_id).result }"), {
    "broker: unknown request 1",
    "broker: unknown request 2",
  })
  eq(run("return { broker.poll(_G.other_id), broker.poll(_G.plain_id) }"), {
    { state = "pending" },
    { state = "pending" },
  })
  run("vim.fn.jobstop(_G.other)")
end

T["bridge channel"]["closed: a call its timeout_ms failed is forgotten too"] = function()
  run([[
    _G.tool('bad', nil, { timeout_ms = function() return 0 end })
    _G.bridge = vim.fn.jobstart({ "cat" })
    _G.id = broker.submit('s', 'bad', {}, { chan = _G.bridge })
    vim.fn.jobstop(_G.bridge)
  ]])
  -- The channels are checked once a second.
  wait_for("broker.poll(_G.id).result == 'broker: unknown request ' .. _G.id", 5000)
end

T["bridge channel"]["connected(): open or none is true; closed cancels the channel's requests at once"] = function()
  local got = run([[
    _G.reqs = {}
    _G.tool("keep", "_G.reqs[req.id] = req")
    local bridge = vim.fn.jobstart({ "cat" })
    local id = broker.submit("s", "keep", {}, { chan = bridge })
    local sibling = broker.submit("s", "keep", {}, { chan = bridge })
    local plain = broker.submit("s", "keep")
    assert(_G.wait(function() return #_G.ran == 3 end))
    local out = { open = _G.reqs[id]:connected(), plain = _G.reqs[plain]:connected() }
    vim.fn.jobstop(bridge)
    vim.fn.jobwait({ bridge })
    assert(_G.wait(function() return next(vim.api.nvim_get_chan_info(bridge)) == nil end))
    -- Before the watch's next check: still pending.
    out.before = broker.poll(id).state
    out.closed = _G.reqs[id]:connected()
    out.states = { _G.reqs[id].state, _G.reqs[sibling].state, _G.reqs[plain].state }
    out.again = _G.reqs[id]:connected()
    return out
  ]])
  eq(got, {
    open = true,
    plain = true,
    before = "pending",
    closed = false,
    states = { "cancelled", "cancelled", "pending" },
    again = false,
  })
  wait_for("#_G.cancelled == 2")
  eq(run("return _G.cancelled"), { "bridge gone", "bridge gone" })
end

T["a built-in spec module that fails to load is reported on each use"] = function()
  local got = run([[
    package.loaded["duet.broker"] = nil
    package.loaded["duet.broker.builtin"] = nil
    package.preload["duet.broker.builtin"] = function()
      error("broken spec")
    end
    local fresh = require("duet.broker")
    local first = { pcall(fresh.list_tools) }
    local second = { pcall(fresh.list_tools) }
    package.preload["duet.broker.builtin"] = nil
    package.loaded["duet.broker.builtin"] = nil
    return { first[1], tostring(first[2]):find("broken spec", 1, true) ~= nil, second[1],
      #fresh.list_tools() > 0 }
  ]])
  eq(got, { false, true, false, true })
  eq(log_text():find("cannot load the built-in tools", 1, true) ~= nil, true)
end

T["a built-in spec that fails to register is reported on each use"] = function()
  local got = run([[
    package.loaded["duet.broker"] = nil
    package.loaded["duet.broker.builtin"] = nil
    package.preload["duet.broker.builtin"] = function()
      return {
        tools = { { name = "ok", handler = function() end }, { name = "bad", on_timeout = "drop", handler = function() end } },
        prompts = {},
      }
    end
    local fresh = require("duet.broker")
    local first = pcall(fresh.list_tools)
    local second = pcall(fresh.list_tools)
    package.preload["duet.broker.builtin"] = nil
    package.loaded["duet.broker.builtin"] = nil
    return { first, second }
  ]])
  eq(got, { false, false })
end

T["bridge channel"]["a check that fails: the watch keeps going"] = function()
  run([[
    _G.tool('t')
    _G.bridge = vim.fn.jobstart({ "cat" })
    _G.id = broker.submit('s', 't', {}, { chan = _G.bridge })
    -- The first check throws; the later ones see the channel as it is.
    local get_chan_info = vim.api.nvim_get_chan_info
    _G.checks = 0
    vim.api.nvim_get_chan_info = function(chan)
      _G.checks = _G.checks + 1
      if _G.checks == 1 then
        error("stub failure")
      end
      return get_chan_info(chan)
    end
  ]])
  wait_for("_G.checks >= 1", 5000)
  eq(run("return broker.poll(_G.id)"), { state = "pending" })
  run("vim.fn.jobstop(_G.bridge)")
  -- Checked again on the next tick.
  wait_for("#_G.cancelled > 0", 5000)
  eq(run("return _G.cancelled"), { "bridge gone" })
  local text = log_text()
  eq(text:find("broker: bridge watch: ", 1, true) ~= nil and text:find("stub failure", 1, true) ~= nil, true)
  eq(text:find("check failed", 1, true), nil)
end

T["bridge channel"]["cancel_channel() cancels that channel's requests"] = function()
  run([[
    _G.tool('t')
    -- Open channels, so the watch leaves them alone.
    _G.one = vim.fn.jobstart({ "cat" })
    _G.two = vim.fn.jobstart({ "cat" })
    _G.a = broker.submit('s', 't', {}, { chan = _G.one })
    _G.b = broker.submit('s', 't', {}, { chan = _G.one })
    _G.c = broker.submit('s', 't', {}, { chan = _G.two })
  ]])
  wait_for("#_G.ran == 3")
  eq(run("return { broker.cancel_channel(_G.one, 'bridge exited'), #_G.cancelled }"), { 2, 0 })
  wait_for("#_G.cancelled == 2")
  eq(run("return _G.cancelled"), { "bridge exited", "bridge exited" })
  eq(run("return broker.poll(_G.c)"), { state = "pending" })
  eq(run("return broker.cancel_channel(_G.one)"), 0)
  run("vim.fn.jobstop(_G.one); vim.fn.jobstop(_G.two)")
end

T["bridge channel"]["a reason must be a string; JSON null is none"] = function()
  run([[
    _G.tool('t')
    _G.a = broker.submit('s', 't')
    _G.b = broker.submit('s', 't')
  ]])
  wait_for("#_G.ran == 2")
  eq(run("return { pcall(broker.cancel, _G.a, 1) }")[1], false)
  eq(run("return { pcall(broker.cancel_channel, 5, {}) }")[1], false)
  eq(run("return { pcall(_G.req.cancel, _G.req, true) }")[1], false)
  eq(run("return { broker.poll(_G.a), broker.poll(_G.b) }"), { { state = "pending" }, { state = "pending" } })
  eq(run("return { broker.cancel(_G.a, vim.NIL), _G.req:cancel(vim.NIL), broker.cancel_channel(5, vim.NIL) }"), {
    true,
    true,
    0,
  })
  wait_for("#_G.cancelled == 2")
  eq(run("return { _G.cancelled, broker.poll(_G.b) }"), {
    { "cancelled", "cancelled" },
    { state = "cancelled", result = "cancelled" },
  })
end

T["prompts"] = MiniTest.new_set()

T["prompts"]["lists and gets the registered prompts"] = function()
  run([[
    broker.register_prompt({ name = "z", handler = function() return "zed" end })
    broker.register_prompt({
      name = "review",
      title = "Review",
      description = "review a file",
      arguments = { { name = "file", required = true } },
      handler = function(args) return "Review " .. args.file end,
    })
    broker.register_prompt({ name = "gone", handler = function() end })
    broker.unregister_prompt("gone")
  ]])
  eq(run("return broker.list_prompts()"), {
    {
      name = "review",
      title = "Review",
      description = "review a file",
      arguments = { { name = "file", required = true } },
    },
    { name = "z" },
  })
  eq(run("return broker.get_prompt('review', { file = 'a.lua' })"), "Review a.lua")
end

-- A session's listing leaves out the prompts named like a skill its agent was given (#441).
T["prompts"]["list_prompts(session_id) leaves out the session's skills"] = function()
  run([[
    for _, name in ipairs({ "review", "explain", "other" }) do
      broker.register_prompt({ name = name, handler = function() return name end })
    end
    local sessions = {
      skills = { skills = { "explain" } },
      none = { skills = {} },
    }
    require("duet.terminal").get = function(id)
      return sessions[id]
    end
  ]])
  local cases = {
    { name = "no session id", args = {}, listed = { "explain", "other", "review" } },
    { name = "JSON null", args = { vim.NIL }, listed = { "explain", "other", "review" } },
    { name = "unknown session", args = { "gone" }, listed = { "explain", "other", "review" } },
    { name = "a session without skills", args = { "none" }, listed = { "explain", "other", "review" } },
    { name = "a session with skills", args = { "skills" }, listed = { "other", "review" } },
  }
  for _, case in ipairs(cases) do
    local names = run("return vim.tbl_map(function(p) return p.name end, broker.list_prompts(...))", case.args)
    eq({ case.name, names }, { case.name, case.listed })
  end
  -- A hidden prompt still runs.
  eq(run("return broker.get_prompt('explain')"), "explain")
end

T["prompts"]["get_prompt() gives the prompt or an error"] = function()
  run([[
    local results = {
      table = { messages = { { role = "user", content = { type = "text", text = "hi" } } } },
    }
    for name, body in pairs({
      table = function() return results.table end,
      throws = function() error("boom", 0) end,
      refuses = function() return nil, "refuses: no file" end,
      empty = function() end,
      number = function() return 1 end,
      table_err = function() return nil, { message = "no access" } end,
      no_message = function() return nil, { code = 1 } end,
      with_kind = function() return nil, "with_kind: no such file", "invalid_params" end,
      bad_kind = function() return nil, "bad_kind: odd", "weird" end,
    }) do
      broker.register_prompt({ name = name, handler = body })
    end
    _G.prompt_ran = false
    broker.register_prompt({
      name = "needs",
      arguments = { { name = "file", required = true }, { name = "note" } },
      handler = function(args)
        _G.prompt_ran = true
        return "file " .. args.file
      end,
    })
  ]])
  local cases = {
    { "table", {}, { prompt = { messages = { { role = "user", content = { type = "text", text = "hi" } } } } } },
    { "throws", {}, { err = "throws: boom" } },
    { "refuses", {}, { err = "refuses: no file" } },
    { "empty", {}, { err = "empty: the prompt returned nothing" } },
    { "number", {}, { err = "number: the prompt returned a number" } },
    { "table_err", {}, { err = "no access" } },
    { "no_message", {}, { err = "no_message: the prompt returned nothing" } },
    { "with_kind", {}, { err = "with_kind: no such file", kind = "invalid_params" } },
    { "bad_kind", {}, { err = "bad_kind: odd" } },
    { "unknown", {}, { err = "broker: unknown prompt: unknown", kind = "unknown" } },
    { "needs", { note = "x" }, { err = "needs: missing argument: file", kind = "invalid_params" } },
    { "needs", { file = vim.NIL }, { err = "needs: missing argument: file", kind = "invalid_params" } },
    { "needs", { file = 3 }, { err = "needs: argument file must be a string", kind = "invalid_params" } },
    {
      "needs",
      { file = "a", note = true },
      { err = "needs: argument note must be a string", kind = "invalid_params" },
    },
  }
  for _, case in ipairs(cases) do
    local got = run(
      "local prompt, err, kind = broker.get_prompt(...); return { prompt = prompt, err = err, kind = kind }",
      { case[1], case[2] }
    )
    eq({ case[1], got }, { case[1], case[3] })
  end
  -- A required argument missing: the handler did not run.
  eq(run("return _G.prompt_ran"), false)
  eq(run("return broker.get_prompt('needs', { file = 'a.lua' })"), "file a.lua")
  -- JSON null arguments are none; arguments that are not a table are a programmer error.
  eq(
    run("local prompt, err, kind = broker.get_prompt('needs', vim.NIL); return { err = err, kind = kind }"),
    { err = "needs: missing argument: file", kind = "invalid_params" }
  )
  eq(run("return pcall(broker.get_prompt, 'needs', 'file')"), false)
end

T["prompts"]["register_prompt() rejects an invalid spec"] = function()
  local cases = {
    { "no name", "{ handler = function() end }" },
    { "no handler", "{ name = 'x' }" },
    { "arguments that are not a table", "{ name = 'x', handler = function() end, arguments = 'file' }" },
    { "an argument that is not a table", "{ name = 'x', handler = function() end, arguments = { 'file' } }" },
    { "an argument without a name", "{ name = 'x', handler = function() end, arguments = { {} } }" },
    { "an argument with an empty name", "{ name = 'x', handler = function() end, arguments = { { name = '' } } }" },
    {
      "required that is not a boolean",
      "{ name = 'x', handler = function() end, arguments = { { name = 'a', required = 'yes' } } }",
    },
    {
      "a description that is not a string",
      "{ name = 'x', handler = function() end, arguments = { { name = 'a', description = 1 } } }",
    },
  }
  for _, case in ipairs(cases) do
    eq({ case[1], run(("return pcall(broker.register_prompt, %s)"):format(case[2])) }, { case[1], false })
  end
end

T["restrict()"] = MiniTest.new_set()

T["restrict()"]["refuses a tool that is off in the session, and only there"] = function()
  run("_G.tool('off', 'return \"ran\"'); _G.tool('on', 'return \"ran\"')")
  run("broker.restrict('s1', { tools = { 'off' }, why = 'turned off here' })")
  -- No kind: the bridge answers an error result, not a JSON-RPC error.
  eq(run("return { select('#', broker.submit('s1', 'off')), broker.submit('s1', 'off') }"), {
    2,
    vim.NIL,
    "off: turned off here",
  })
  run("_G.ids = { broker.submit('s1', 'on'), (broker.submit('s2', 'off')) }")
  wait_for("#_G.ran == 2")
  eq(run("return { broker.poll(_G.ids[1]).result, broker.poll(_G.ids[2]).result }"), { "ran", "ran" })
  eq(run("return _G.ran"), { "on", "off" })
  -- Still listed; a second restriction replaces the first.
  eq(run("return #broker.list_tools()"), 2)
  run("broker.restrict('s1', { why = 'nothing' })")
  eq(type(run("return (broker.submit('s1', 'off'))")), "number")
end

T["restrict()"]["throws without a reason"] = function()
  eq(run("return (pcall(broker.restrict, 's1', { tools = { 'off' } }))"), false)
end

return T
