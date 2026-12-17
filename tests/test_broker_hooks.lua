-- Unit tests of duet.broker's hooks (issue #23): the hook registry, its own namespace beside the
-- tools, and the result a hook's request is settled with ({ stdout?, exit_code }), over the same
-- request lifecycle as a tool's (tests/test_broker.lua). Each case runs in a fresh child Neovim.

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
        _G.ran, _G.cancelled = {}, {}
        -- A hook whose handler runs `body` (code with `payload` and `req`) for its return values,
        -- after keeping its request in `_G.req` and recording why it was cancelled.
        function _G.hook(name, body, extra)
          local run = assert(loadstring("local payload, req = ... " .. (body or "")))
          broker.register_hook(vim.tbl_extend("force", {
            name = name,
            handler = function(payload, req)
              table.insert(_G.ran, name)
              _G.req = req
              req:on_cancel(function(reason)
                table.insert(_G.cancelled, reason)
              end)
              return run(payload, req)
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

T["register_hook()"] = MiniTest.new_set()

T["register_hook()"]["rejects an invalid spec"] = function()
  local cases = {
    { "no spec", "nil" },
    { "no name", "{ handler = function() end }" },
    { "an empty name", "{ name = '', handler = function() end }" },
    { "a name with a colon", "{ name = 'a:b', handler = function() end }" },
    { "a name of 129 characters", "{ name = string.rep('a', 129), handler = function() end }" },
    { "no handler", "{ name = 'x' }" },
    { "a zero timeout", "{ name = 'x', handler = function() end, timeout_ms = 0 }" },
    { "a fractional timeout", "{ name = 'x', handler = function() end, timeout_ms = 1.5 }" },
    { "a timeout that is a string", "{ name = 'x', handler = function() end, timeout_ms = '5' }" },
    { "an unknown on_timeout", "{ name = 'x', handler = function() end, on_timeout = 'drop' }" },
  }
  for _, case in ipairs(cases) do
    local got = run(("local ok, err = pcall(broker.register_hook, %s); return { ok, tostring(err) }"):format(case[2]))
    eq({ case[1], got[1] }, { case[1], false })
  end
  eq(
    run("return select(2, pcall(broker.register_hook, { name = 'x', handler = function() end, timeout_ms = 0 }))"):find(
      "broker: hook x: timeout_ms must be a positive integer",
      1,
      true
    ) ~= nil,
    true
  )
  -- None was registered.
  eq(run("return { broker.submit('s', 'hook:x') }")[3], "unknown")
end

T["register_hook()"]["takes valid names; replaces a hook of the same name; unregister_hook() removes it"] = function()
  local got = run([[
    _G.hook('plan_review', 'return { exit_code = 1 }')
    _G.hook('a.b-c_2', 'return { exit_code = 0 }')
    _G.hook('plan_review', 'return { exit_code = 2 }')
    local id = broker.submit('s', 'hook:plan_review')
    _G.wait(function() return broker.poll(id).state ~= 'pending' end)
    local first = select(1, broker.submit('s', 'hook:a.b-c_2')) ~= nil
    broker.unregister_hook('a.b-c_2')
    broker.unregister_hook('never_registered')
    local _, err, kind = broker.submit('s', 'hook:a.b-c_2')
    return { first = first, err = err, kind = kind, ran = _G.ran }
  ]])
  eq(got, { first = true, err = "broker: unknown hook: a.b-c_2", kind = "unknown", ran = { "plan_review" } })
end

T["namespace"] = MiniTest.new_set()

T["namespace"]["a hook is submitted as hook:<name>, apart from a tool of the same name"] = function()
  local got = run([[
    broker.register_tool({ name = 'same', handler = function() return 'the tool' end })
    _G.hook('same', 'return { stdout = "the hook", exit_code = 0 }')
    _G.hook('only_hook', 'return { exit_code = 0 }')
    local tool_id = broker.submit('s', 'same')
    local hook_id = broker.submit('s', 'hook:same')
    _G.wait(function() return #_G.ran > 0 end)
    local names = vim.tbl_map(function(tool) return tool.name end, broker.list_tools())
    return {
      tool = broker.poll(tool_id),
      hook = broker.poll(hook_id),
      listed = { vim.tbl_contains(names, 'same'), vim.tbl_contains(names, 'only_hook'),
        vim.tbl_contains(names, 'hook:same') },
      hook_as_tool = { broker.submit('s', 'only_hook') },
      unknown = { broker.submit('s', 'hook:nope') },
      tool_as_hook = { broker.submit('s', 'hook:duet_ping') },
    }
  ]])
  eq(got.tool, { state = "done", result = "the tool" })
  eq(got.hook, { state = "done", result = { stdout = "the hook", exit_code = 0 } })
  eq(got.listed, { true, false, false })
  eq(got.hook_as_tool, { vim.NIL, "broker: unknown tool: only_hook", "unknown" })
  eq(got.unknown, { vim.NIL, "broker: unknown hook: nope", "unknown" })
  eq(got.tool_as_hook, { vim.NIL, "broker: unknown hook: duet_ping", "unknown" })
end

T["submit()"] = MiniTest.new_set()

T["submit()"]["runs the handler with the payload; the request is the hook's"] = function()
  run("_G.hook('h'); _G.id = broker.submit('s1', 'hook:h', { tool_name = 'ExitPlanMode' }, { chan = 1 })")
  wait_for("#_G.ran > 0")
  eq(run("return { _G.req.id, _G.req.session_id, _G.req.tool, _G.req.kind, _G.req.args, _G.req.state }"), {
    1,
    "s1",
    "hook:h",
    "hook",
    { tool_name = "ExitPlanMode" },
    "pending",
  })
  -- No payload (JSON null) is an empty one.
  run("_G.ran = {}; broker.submit('s1', 'hook:h', vim.NIL)")
  wait_for("#_G.ran > 0")
  eq(run("return _G.req.args"), {})
end

-- Issue #477: the hook bridge's start, so a handler can order the agent's requests.
T["submit()"]["keeps opts.started on the request; one that is not a number throws"] = function()
  run("_G.hook('h'); broker.submit('s1', 'hook:h', {}, { started = 12345 })")
  wait_for("#_G.ran > 0")
  eq(run("return _G.req.started"), 12345)
  run("_G.ran = {}; broker.submit('s1', 'hook:h', {})")
  wait_for("#_G.ran > 0")
  eq(run("return _G.req.started"), vim.NIL)
  local got = run("return { pcall(broker.submit, 's1', 'hook:h', {}, { started = 'now' }) }")
  eq({ got[1], tostring(got[2]):find("opts.started", 1, true) ~= nil }, { false, true })
end

T["submit()"]["settles the request from what the handler returns or throws"] = function()
  local NEEDS = "hook:h: the handler returned "
  local cases = {
    {
      "stdout and a code",
      "return { stdout = '{\"ok\":true}', exit_code = 2 }",
      { state = "done", result = { stdout = '{"ok":true}', exit_code = 2 } },
    },
    { "a code only", "return { exit_code = 0 }", { state = "done", result = { exit_code = 0 } } },
    -- JSON null is none, as for a tool's arguments.
    { "stdout vim.NIL", "return { stdout = vim.NIL, exit_code = 2 }", { state = "done", result = { exit_code = 2 } } },
    { "code 255", "return { exit_code = 255 }", { state = "done", result = { exit_code = 255 } } },
    {
      "other fields are dropped",
      "return { stdout = '', exit_code = 1, extra = true }",
      { state = "done", result = { stdout = "", exit_code = 1 } },
    },
    { "a string", "return 'text'", { state = "error", result = NEEDS .. "a string" } },
    { "no exit_code", "return { stdout = 'x' }", { state = "error", result = NEEDS .. "a table with exit_code nil" } },
    {
      "exit_code 256",
      "return { exit_code = 256 }",
      { state = "error", result = NEEDS .. "a table with exit_code 256" },
    },
    { "exit_code -1", "return { exit_code = -1 }", { state = "error", result = NEEDS .. "a table with exit_code -1" } },
    {
      "exit_code 1.5",
      "return { exit_code = 1.5 }",
      { state = "error", result = NEEDS .. "a table with exit_code 1.5" },
    },
    {
      "exit_code a string",
      "return { exit_code = '2' }",
      { state = "error", result = NEEDS .. 'a table with exit_code "2"' },
    },
    {
      "stdout a number",
      "return { stdout = 1, exit_code = 0 }",
      { state = "error", result = NEEDS .. "a table with stdout 1" },
    },
    { "nil and an error", "return nil, 'no plan'", { state = "error", result = "no plan" } },
    { "an error thrown", "error('boom', 0)", { state = "error", result = "hook:h: boom" } },
    {
      "nothing, then resolve()",
      "req:resolve({ stdout = 'later', exit_code = 0 })",
      { state = "done", result = { stdout = "later", exit_code = 0 } },
    },
    { "nothing, then reject()", "req:reject('bad')", { state = "error", result = "bad" } },
    { "reject() with nil", "req:reject()", { state = "error", result = "hook:h: failed" } },
  }
  for _, case in ipairs(cases) do
    run("_G.ran = {}; _G.hook('h', ...); _G.id = broker.submit('s', 'hook:h', {})", { case[2] })
    wait_for("#_G.ran > 0")
    eq({ case[1], run("return broker.poll(_G.id)") }, { case[1], case[3] })
  end
end

T["Request"] = MiniTest.new_set()

T["Request"]["resolve() with a value that is not a hook result fails the request, then raises"] = function()
  local cases = {
    { "a string", "'text'", "got a string" },
    { "no exit_code", "{ stdout = 'x' }", "got a table with exit_code nil" },
    { "exit_code 300", "{ exit_code = 300 }", "got a table with exit_code 300" },
  }
  for _, case in ipairs(cases) do
    run("_G.ran = {}; _G.hook('h'); _G.id = broker.submit('s', 'hook:h')")
    wait_for("#_G.ran > 0")
    local got = run(("local ok, err = pcall(_G.req.resolve, _G.req, %s); return { ok, err }"):format(case[2]))
    local msg = "resolve() needs { stdout?, exit_code }, " .. case[3]
    eq({ case[1], got[1], got[2]:find("broker: " .. msg, 1, true) ~= nil }, { case[1], false, true })
    -- The bridge is not left waiting.
    eq({ case[1], run("return broker.poll(_G.id)") }, { case[1], { state = "error", result = "hook:h: " .. msg } })
  end
end

T["Request"]["resolve() copies the result: changing the table later changes nothing"] = function()
  run("_G.hook('h'); _G.id = broker.submit('s', 'hook:h')")
  wait_for("#_G.ran > 0")
  eq(
    run([[
      local result = { stdout = 'a', exit_code = 1 }
      _G.req:resolve(result)
      result.stdout, result.exit_code = 'b', 2
      return broker.poll(_G.id)
    ]]),
    { state = "done", result = { stdout = "a", exit_code = 1 } }
  )
end

T["timeout_ms"] = MiniTest.new_set()

T["timeout_ms"]["ends a hook's request as on_timeout says, from a number or a function of the payload"] = function()
  local cases = {
    {
      name = "fail",
      spec = "{ timeout_ms = 50 }",
      poll = { state = "error", result = "hook:slow: timed out after 50 ms" },
    },
    {
      name = "cancel",
      spec = "{ timeout_ms = 50, on_timeout = 'cancel' }",
      poll = { state = "cancelled", result = "timeout" },
    },
    {
      name = "a function of the payload",
      spec = "{ timeout_ms = function(payload) return payload.ms end }",
      payload = { ms = 60 },
      poll = { state = "error", result = "hook:slow: timed out after 60 ms" },
    },
  }
  for _, case in ipairs(cases) do
    local got = run(
      [[
        local spec, payload = ...
        _G.cancelled = {}
        _G.hook('slow', nil, assert(loadstring('return ' .. spec))())
        local id = broker.submit('s', 'hook:slow', payload)
        _G.wait(function() return #_G.cancelled > 0 end)
        return { cancelled = _G.cancelled, poll = broker.poll(id) }
      ]],
      { case.spec, case.payload or vim.NIL }
    )
    eq({ case.name, got }, { case.name, { cancelled = { "timeout" }, poll = case.poll } })
  end
end

T["timeout_ms"]["a function that fails names the hook"] = function()
  run("_G.hook('bad', nil, { timeout_ms = function() error('oops', 0) end }); _G.id = broker.submit('s', 'hook:bad')")
  eq(run("return broker.poll(_G.id)"), { state = "error", result = "hook:bad: timeout_ms failed: oops" })
  eq(run("return _G.ran"), {})
end

T["a bridge channel that closes cancels its hook requests"] = function()
  run([[
    _G.hook('h')
    _G.bridge = vim.fn.jobstart({ "cat" })
    _G.id = broker.submit('s', 'hook:h', {}, { chan = _G.bridge })
  ]])
  wait_for("#_G.ran > 0")
  run("vim.fn.jobstop(_G.bridge)")
  -- The channels are checked once a second.
  wait_for("#_G.cancelled > 0", 5000)
  eq(run("return { _G.cancelled, broker.poll(_G.id).result }"), { { "bridge gone" }, "broker: unknown request 1" })
end

T["built-in hooks are registered on the registry's first use, and a user's replaces one"] = function()
  local got = run([[
    package.loaded["duet.broker"] = nil
    package.loaded["duet.broker.builtin"] = nil
    package.preload["duet.broker.builtin"] = function()
      return {
        tools = {},
        prompts = {},
        hooks = { { name = "bi", handler = function() return { stdout = "built in", exit_code = 3 } end } },
      }
    end
    local fresh = require("duet.broker")
    local results = {}
    -- Submit hook:bi and keep its result.
    local function call()
      local id = fresh.submit("s", "hook:bi")
      _G.wait(function()
        local poll = fresh.poll(id)
        if poll.state == "pending" then
          return false
        end
        results[#results + 1] = poll.result
        return true
      end)
    end
    call()
    fresh.register_hook({ name = "bi", handler = function() return { exit_code = 0 } end })
    call()
    package.preload["duet.broker.builtin"] = nil
    package.loaded["duet.broker.builtin"] = nil
    return results
  ]])
  eq(got, { { stdout = "built in", exit_code = 3 }, { exit_code = 0 } })
end

T["restrict()"] = function()
  run("_G.hook('h', 'return { stdout = \"x\", exit_code = 2 }')")
  -- A tool of the same name is another thing.
  run("broker.restrict('s1', { tools = { 'h' }, why = 'off' })")
  run("_G.id = broker.submit('s1', 'hook:h', {})")
  wait_for("#_G.ran == 1")
  eq(run("return broker.poll(_G.id)"), { state = "done", result = { stdout = "x", exit_code = 2 } })
  -- Off: settled at once with no decision, without its handler.
  run("broker.restrict('s1', { hooks = { 'h' }, why = 'off' })")
  eq(run("return broker.poll(broker.submit('s1', 'hook:h', {}))"), { state = "done", result = { exit_code = 0 } })
  run("_G.id = broker.submit('s2', 'hook:h', {})")
  wait_for("#_G.ran == 2")
end

return T
