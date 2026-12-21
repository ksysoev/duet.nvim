-- Acceptance tests of the hook bridge (issue #23): the command an agent runs for a hook,
-- `nvim -l bridge/hook.lua <name>`, run as a real process with the child as its editor ($NVIM).
-- The case is the agent: it writes the hook's JSON payload to the hook's stdin, closes it, and
-- reads its stdout and exit code. Hooks are registered in the child with the public broker API
-- (`register_hook`). A handler's result is the hook's stdout and exit code; anything that goes
-- wrong fails open: exit 0, nothing on stdout or stderr. The agent's environment carries what a
-- hook needs to reach the editor.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T, child = e.new_set()

---In the child: register hook `name`, whose handler keeps its request in `_G.reqs[name]` and its
---payload in `_G.payloads[name]`, records the reasons it was cancelled for in
---`_G.cancelled[name]`, and runs `body` (Lua code with `payload` and `req`) for its return values.
---@param name string
---@param body? string
---@param spec? table more fields of the hook's spec (e.g. timeout_ms)
local function register_hook(name, body, spec)
  child.lua(
    [[
    local name, body, spec = ...
    body = body ~= vim.NIL and body or ""
    _G.reqs, _G.payloads, _G.cancelled = _G.reqs or {}, _G.payloads or {}, _G.cancelled or {}
    local run = assert(loadstring("local payload, req = ... " .. body))
    require("duet.broker").register_hook(vim.tbl_extend("force", {
      name = name,
      handler = function(payload, req)
        _G.reqs[name] = req
        _G.payloads[name] = payload
        req:on_cancel(function(reason)
          _G.cancelled[name] = _G.cancelled[name] or {}
          table.insert(_G.cancelled[name], reason)
        end)
        return run(payload, req)
      end,
    }, spec))
  ]],
    { name, body or vim.NIL, spec or vim.empty_dict() }
  )
end

---Wait in the child until the handler of hook `name` has run.
---@param name string
local function wait_handler(name)
  child.lua("_G.name = ...", { name })
  eq(child.lua_get("_G.wait(function() return (_G.reqs or {})[_G.name] ~= nil end)"), true)
end

---The hook's exit code, stdout and stderr once it has exited.
---@param hook duet.e2e.Bridge
---@return table
local function outcome(hook)
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

-- What a hook that fails open gives the agent.
local FAIL_OPEN = { code = 0, stdout = "", stderr = "" }

T["a handler that resolves after 1 s: the hook writes its stdout and exits with its code"] = function()
  register_hook("test", [[vim.defer_fn(function() req:resolve({ stdout = '{"ok":true}', exit_code = 2 }) end, 1000)]])
  local started = vim.uv.hrtime()
  local hook = e.start_hook(child, "test", '{"tool_name":"ExitPlanMode","tool_input":{"plan":"# Plan"}}')
  eq(outcome(hook), { code = 2, stdout = '{"ok":true}', stderr = "" })
  eq((vim.uv.hrtime() - started) / 1e6 >= 1000, true)
  -- The handler got the payload, and the session the hook came from.
  eq(child.lua_get("_G.payloads.test"), { tool_name = "ExitPlanMode", tool_input = { plan = "# Plan" } })
  eq(child.lua_get("_G.reqs.test.session_id"), "test-session")
end

T["a handler that returns at once; no payload; exit 0 with output, or a code with none"] = function()
  register_hook("quick", "return { stdout = 'line 1\\nline 2\\n', exit_code = 0 }")
  register_hook("block", "return { exit_code = 2 }")
  eq(outcome(e.start_hook(child, "quick", "")), { code = 0, stdout = "line 1\nline 2\n", stderr = "" })
  eq(child.lua_get("_G.payloads.quick"), {})
  eq(outcome(e.start_hook(child, "block", "{}")), { code = 2, stdout = "", stderr = "" })
end

T["a payload with JSON nulls and empty objects and arrays reaches the handler"] = function()
  register_hook("shape", "return { exit_code = 0 }")
  local input = '{"a":null,"b":{},"c":[],"d":{"e":null,"f":[1,null,{}]},"g":"x"}'
  eq(outcome(e.start_hook(child, "shape", input)), { code = 0, stdout = "", stderr = "" })
  -- A JSON null is vim.NIL (as in a tool's arguments); an empty object or array an empty table.
  eq(
    child.lua_get([[(function(p)
      return {
        a = p.a == vim.NIL,
        b = type(p.b) == "table" and next(p.b) == nil,
        c = type(p.c) == "table" and next(p.c) == nil,
        e = p.d.e == vim.NIL,
        f = { p.d.f[1], p.d.f[2] == vim.NIL, type(p.d.f[3]) == "table" and next(p.d.f[3]) == nil, #p.d.f },
        g = p.g,
      }
    end)(_G.payloads.shape)]]),
    { a = true, b = true, c = true, e = true, f = { 1, true, true, 3 }, g = "x" }
  )
end

T["a payload as the last argument (Codex's notify) reaches the handler; stdin is not read"] = function()
  register_hook("argv", "return { stdout = 'ok', exit_code = 0 }")
  local payload = '{"type":"agent-turn-complete","thread-id":"T1"}'
  -- Another payload on stdin, which the hook must not take.
  local hook = e.start_hook(child, nil, '{"from":"stdin"}', {
    command = { vim.v.progpath, "-l", e.HOOK, "argv", payload },
  })
  eq(outcome(hook), { code = 0, stdout = "ok", stderr = "" })
  eq(child.lua_get("_G.payloads.argv"), { type = "agent-turn-complete", ["thread-id"] = "T1" })
end

T["fails open: a payload argument that is not a JSON object"] = function()
  register_hook("argv_bad", "return { stdout = 'ran', exit_code = 0 }")
  for _, payload in ipairs({ "{not json", "[1,2]" }) do
    local hook = e.start_hook(child, nil, "{}", {
      command = { vim.v.progpath, "-l", e.HOOK, "argv_bad", payload },
    })
    eq({ payload, outcome(hook) }, { payload, FAIL_OPEN })
  end
  eq(child.lua_get("_G.reqs.argv_bad"), vim.NIL)
end

-- #798: the hook prompt_context runs on every prompt, and the agent waits for it.
T["prompt_context with no {word} in the payload exits 0 at once, without asking the editor"] = function()
  register_hook("prompt_context", "return { stdout = 'added', exit_code = 0 }")
  for _, payload in ipairs({ '{"prompt":"what does this do?"}', '{"prompt":"a { b } {}"}', "" }) do
    eq({ payload, outcome(e.start_hook(child, "prompt_context", payload)) }, { payload, FAIL_OPEN })
  end
  eq(child.lua_get("_G.reqs.prompt_context"), vim.NIL)
  -- With one, the editor's handler answers.
  local hook = e.start_hook(child, "prompt_context", '{"prompt":"what does {this} do?"}')
  eq(outcome(hook), { code = 0, stdout = "added", stderr = "" })
  eq(child.lua_get("_G.payloads.prompt_context"), { prompt = "what does {this} do?" })
end

T["an MCP tools/call of a hook's key is an unknown tool: the hook does not run"] = function()
  register_hook("probe", "return { stdout = 'ran', exit_code = 0 }")
  local bridge = e.start_bridge(child)
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "hook:probe", arguments = {} })
  eq(bridge:wait_response(1).error, { code = -32602, message = "broker: unknown tool: hook:probe" })
  -- A ping answered after it: the bridge goes on, and nothing was submitted.
  bridge:request(2, "ping")
  bridge:wait_response(2)
  h.settle(200)
  eq(child.lua_get("_G.reqs.probe"), vim.NIL)
  -- The control: the hook bridge runs it.
  eq(outcome(e.start_hook(child, "probe", "{}")), { code = 0, stdout = "ran", stderr = "" })
end

T["no editor: without $NVIM or with a dead socket, the hook exits 0 with nothing on stdout"] = function()
  local cases = {
    { name = "no NVIM", env = { NVIM = "" } },
    { name = "dead socket", env = { NVIM = child.home .. "/no.sock" } },
    { name = "no DUET_SESSION", env = { DUET_SESSION = "" } },
  }
  for _, case in ipairs(cases) do
    local hook = e.start_hook(child, "test", '{"a":1}', { env = case.env })
    eq({ case.name, outcome(hook) }, { case.name, FAIL_OPEN })
  end
end

T["fails open: an unknown hook, a failing handler, a bad payload, no hook name"] = function()
  register_hook("reject", "vim.schedule(function() req:reject('no') end)")
  register_hook("error", "return nil, 'it failed'")
  register_hook("throw", "error('boom')")
  register_hook("bad_result", "return { stdout = 'x', exit_code = 256 }")
  register_hook("ok", "return { stdout = 'ok', exit_code = 0 }")
  local cases = {
    { name = "unknown hook", hook = "nope", input = "{}" },
    { name = "a tool's name", hook = "duet_ping", input = "{}" },
    { name = "rejected", hook = "reject", input = "{}" },
    { name = "handler error", hook = "error", input = "{}" },
    { name = "handler throws", hook = "throw", input = "{}" },
    { name = "invalid result", hook = "bad_result", input = "{}" },
    { name = "invalid JSON", hook = "ok", input = "{not json" },
    { name = "not an object", hook = "ok", input = "[1,2]" },
    { name = "no hook name", hook = nil, input = "{}" },
    { name = "empty hook name", hook = "", input = "{}" },
  }
  for _, case in ipairs(cases) do
    local hook = e.start_hook(child, case.hook, case.input)
    eq({ case.name, outcome(hook) }, { case.name, FAIL_OPEN })
  end
  -- The control: the same payload handling with a valid one.
  eq(outcome(e.start_hook(child, "ok", "{}")), { code = 0, stdout = "ok", stderr = "" })
end

T["fails open: the editor cancels the request, or it times out"] = function()
  register_hook("cancel", "vim.defer_fn(function() req:cancel('the user closed it') end, 100)")
  register_hook("slow", nil, { timeout_ms = 200 })
  register_hook("slow_cancel", nil, { timeout_ms = 200, on_timeout = "cancel" })
  for _, name in ipairs({ "cancel", "slow", "slow_cancel" }) do
    eq({ name, outcome(e.start_hook(child, name, "{}")) }, { name, FAIL_OPEN })
  end
  eq(child.lua_get("_G.cancelled"), {
    cancel = { "the user closed it" },
    slow = { "timeout" },
    slow_cancel = { "timeout" },
  })
end

T["the editor is killed while the hook waits: the hook exits 0 with nothing on stdout"] = function()
  register_hook("wait")
  local hook = e.start_hook(child, "wait", "{}")
  wait_handler("wait")
  vim.uv.kill(child.lua_get("vim.fn.getpid()"), "sigkill")
  eq(outcome(hook), FAIL_OPEN)
end

T["the hook is killed while it waits: the handler is told the bridge is gone"] = function()
  register_hook("wait")
  local hook = e.start_hook(child, "wait", "{}")
  wait_handler("wait")
  hook:kill()
  eq(child.lua_get("_G.wait(function() return _G.cancelled.wait ~= nil end, 5000)"), true)
  eq(child.lua_get("_G.cancelled.wait"), { "bridge gone" })
end

-- Issue #477: async hooks may reach the editor out of order; the start orders them.
T["the request carries the hook's start: after the agent ran it, before the handler"] = function()
  register_hook("probe", "_G.handled_at = vim.uv.hrtime(); return { exit_code = 0 }")
  local before = vim.uv.hrtime()
  eq(outcome(e.start_hook(child, "probe", "{}")), FAIL_OPEN)
  local started = child.lua_get("_G.reqs.probe.started")
  eq(type(started), "number")
  -- One machine, one clock: the case's and the child's hrtime compare.
  eq({ started > before, started < child.lua_get("_G.handled_at") }, { true, true })
end

-- $DUET_HOOK_TIME, the event's time from a spawner duet writes, is the request's `started` when
-- it is valid; anything else leaves the hook's own start, with a debug line in the log.
local hook_time_cases = {
  { name = "a time before the hook started: used", value = "before", used = true },
  { name = "unset: the hook's start", value = nil },
  { name = "empty: the hook's start", value = "", log = "is empty" },
  { name = "not an integer: the hook's start", value = "12.5", log = "not a decimal integer" },
  { name = "later than the hook's start: the hook's start", value = "later", log = "later than the bridge's start" },
}

for _, case in ipairs(hook_time_cases) do
  T["$DUET_HOOK_TIME: " .. case.name] = function()
    register_hook("probe", "return { exit_code = 0 }")
    local before = vim.uv.hrtime()
    local value = case.value
    if value == "before" then
      value = ("%d"):format(before - 1e9)
    elseif value == "later" then
      value = ("%d"):format(before + 3600 * 1e9)
    end
    local env = value and { DUET_HOOK_TIME = value } or nil
    eq(outcome(e.start_hook(child, "probe", "{}", { env = env })), FAIL_OPEN)
    local started = child.lua_get("_G.reqs.probe.started")
    if case.used then
      eq(("%d"):format(started), value)
    else
      eq(started > before, true)
    end
    local log = table.concat(vim.fn.readfile(child.lua_get("require('duet.log').path()")), "\n")
    if case.log then
      local line = log:match("[^\n]*hook:probe: %$DUET_HOOK_TIME[^\n]*") or ""
      eq({ line:find(case.log, 1, true) ~= nil, line:find("the bridge's start orders it", 1, true) ~= nil }, {
        true,
        true,
      })
    else
      eq(log:find("$DUET_HOOK_TIME", 1, true), nil)
    end
  end
end

T["the agent's environment reaches the editor: hook_command() run with it gets to the handler"] = function()
  register_hook("probe", "return { stdout = req.session_id, exit_code = 0 }")
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local env = e.wait_for_info(child).env
  -- duet sets them in the agent's environment; the hooks it runs inherit it, and log at the
  -- editor's level.
  eq(
    { env.NVIM, env.DUET_SESSION, env.DUET_LOG_LEVEL },
    { child.lua_get("vim.v.servername"), session.id, child.lua_get("require('duet.log').level_name()") }
  )
  local hook = e.start_hook(child, nil, "{}", {
    command = child.lua_get("require('duet.launch').hook_command('probe')"),
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION },
  })
  eq(outcome(hook), { code = 0, stdout = session.id, stderr = "" })
  eq(child.lua_get("_G.reqs.probe.session_id"), session.id)
end

return T
