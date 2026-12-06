-- Unit and integration tests of the status's screen check (issue #479, duet.status): a busy or
-- needs you that the screen no longer shows ends as idle. A fake agent (`cat`) in a child
-- Neovim whose read_screen gives scripted states and counts its calls, with the check's
-- interval lowered. The Claude-like fake and the Claude adapter are covered by
-- tests/e2e/test_status.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()

-- The interval of the check in these tests, in ms.
local INTERVAL = 50

-- In the child: a session of the fake agent (`_G.s`) with `capabilities.status` and, unless
-- `plain`, `screen_busy`; its read_screen gives `_G.screens[i]` on its i-th call while the check
-- runs (the last one again past the end) and counts the calls in `_G.reads`; `_G.events` records
-- the listeners' calls (`{ event, status }`). The terminal is hidden, so a done would notify.
local PRELUDE = [[
  local project, plain, interval = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  _G.reads = 0
  _G.counting = false
  _G.screens = { { ready = true, busy = true } }
  h.fake_agent({
    script = "cat",
    capabilities = {
      mcp = false,
      plan_hook = false,
      system_prompt = false,
      status = { "busy", "done", "needs_you", "idle" },
      screen_busy = not plain or nil,
    },
    read_screen = function()
      if not _G.counting then
        return { ready = true, busy = false }
      end
      _G.reads = _G.reads + 1
      return _G.screens[math.min(_G.reads, #_G.screens)]
    end,
  })
  require("duet").setup({ agent = "fake" })
  local st = require("duet.status")
  st.SCREEN_CHECK_MS = interval
  _G.s = assert(require("duet.terminal").open())
  assert(_G.wait(function()
    return st.get(_G.s) == "running"
  end))
  _G.s:hide()
  _G.events = {}
  for _, event in ipairs({ "changed", "turn_started", "turn_ended" }) do
    st.on(event, function(data)
      table.insert(_G.events, { event, data.status })
    end)
  end
  _G.counting = true
]]

---Start the child with the prelude.
---@param plain? boolean the adapter has no `screen_busy`
local function start(plain)
  child.setup()
  child.lua(PRELUDE, { child.home .. "/project", plain or false, INTERVAL })
end

---Report `event` with the screens the check then reads.
---@param event string
---@param screens? table[]
local function report(event, screens)
  child.lua(
    [[
    local event, screens = ...
    if screens then
      _G.screens, _G.reads = screens, 0
    end
    require("duet.status").report(_G.s, event)
  ]],
    { event, screens or vim.NIL }
  )
end

local function status()
  return child.lua_get([[require("duet.status").get(_G.s)]])
end

local function wait_status(want)
  local ok = child.lua(
    [[
    local want, ms = ...
    return _G.wait(function()
      return require("duet.status").get(_G.s) == want
    end, ms)
  ]],
    { want, 3000 }
  )
  eq({ ok, status() }, { true, want })
end

local function reads()
  return child.lua_get("_G.reads")
end

-- Let several intervals of the check pass.
local function settle()
  h.settle(INTERVAL * 8)
end

local QUIET = { ready = true, busy = false }
local BUSY = { ready = true, busy = true }
local DIALOG = { ready = false, reason = "a dialog" }

T["check"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

T["check"]["ends a busy the screen no longer shows: idle, the turn ends, no notification"] = function()
  start()
  report("busy", { QUIET })
  wait_status("idle")
  eq(reads(), 2)
  eq(child.lua_get("_G.events"), {
    { "turn_started", "busy" },
    { "changed", "busy" },
    { "turn_ended", "idle" },
    { "changed", "idle" },
  })
  eq(child.lua_get("_G.notes"), {})
end

T["check"]["keeps a busy the screen shows, however long"] = function()
  start()
  report("busy", { BUSY })
  settle()
  eq(status(), "busy")
  eq(reads() >= 3, true)
end

T["check"]["needs two quiet reads in a row"] = function()
  start()
  report("busy", { QUIET, BUSY, QUIET, BUSY, QUIET, BUSY, QUIET, BUSY, QUIET, BUSY, QUIET, BUSY, QUIET, BUSY })
  settle()
  eq(status(), "busy")
end

T["check"]["a screen it can't read (busy nil) is not quiet"] = function()
  start()
  report("busy", { { ready = true } })
  settle()
  eq(status(), "busy")
end

T["check"]["keeps a needs you whose dialog no read has seen"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { QUIET })
  settle()
  eq(status(), "needs_you")
end

T["check"]["ends a needs you once its dialog has gone"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, QUIET })
  wait_status("idle")
  eq(child.lua_get("_G.events[#_G.events - 1]"), { "turn_ended", "idle" })
  eq(child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)"), { "[duet] fake: needs your input" })
end

T["check"]["a dialog before the needs you does not count for it"] = function()
  start()
  report("busy", { DIALOG })
  child.lua([[_G.wait(function() return _G.reads >= 1 end)]])
  report("needs_you", { QUIET })
  settle()
  eq(status(), "needs_you")
end

-- No read while the status is anything but busy or needs you.
local quiet_cases = {
  { name = "running (no report)", steps = {}, want = "running" },
  { name = "idle", steps = { "busy", "idle" }, want = "idle" },
  { name = "done", steps = { "busy", "done" }, want = "done" },
}

for _, case in ipairs(quiet_cases) do
  T["check"]["reads nothing while " .. case.name] = function()
    start()
    for _, event in ipairs(case.steps) do
      report(event, { BUSY })
    end
    settle()
    eq({ status(), reads() }, { case.want, 0 })
  end
end

T["check"]["reads nothing once the agent exited"] = function()
  start()
  report("busy", { BUSY })
  child.lua([[_G.wait(function() return _G.reads >= 1 end)]])
  child.lua([[_G.s:stop()]])
  local before = reads()
  settle()
  eq({ status(), reads() }, { "exited", before })
end

T["check"]["reads nothing for an adapter without screen_busy"] = function()
  start(true)
  report("busy", { QUIET })
  settle()
  eq({ status(), reads() }, { "busy", 0 })
end

T["check"]["a later report applies, and starts a new turn"] = function()
  start()
  report("busy", { QUIET })
  wait_status("idle")
  report("busy", { BUSY })
  eq(status(), "busy")
  eq(child.lua_get("_G.events[#_G.events - 1]"), { "turn_started", "busy" })
end

T["check"]["drops a report whose hook started before the idle"] = function()
  start()
  child.lua([[_G.t0 = vim.uv.hrtime()]])
  report("busy", { QUIET })
  wait_status("idle")
  child.lua([[require("duet.status").report(_G.s, "done", { at = _G.t0 })]])
  eq(status(), "idle")
end

T["read_once()"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

T["read_once()"]["reads the screen at most once per loop turn"] = function()
  start()
  eq(
    child.lua([[
      _G.reads = 0
      local a = _G.s:read_once()
      local b = _G.s:read_once()
      return { a == b, _G.reads }
    ]]),
    { true, 1 }
  )
end

return T
