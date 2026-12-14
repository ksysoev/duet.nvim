-- Unit and integration tests of the status's screen check (issue #479, duet.status): a busy or
-- needs you that the screen no longer shows ends as idle. A fake agent (`cat`) in a child
-- Neovim whose read_screen gives scripted states and counts its calls, with the check's
-- interval (`status.screen_check_ms`) lowered. The Claude-like fake and the Claude adapter are covered by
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
-- runs (the last one again past the end; "error" throws) and counts the calls in `_G.reads`
-- (each one's vim.uv.hrtime() in `_G.read_times`); the reads before counting starts are in an
-- earlier millisecond, so read_once() reuses none of them. `_G.events` records
-- the listeners' calls (`{ event, status }`). The terminal is hidden, so a done would notify.
local PRELUDE = [[
  local project, plain, interval = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  _G.reads = 0
  _G.read_times = {}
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
      _G.read_times[_G.reads] = vim.uv.hrtime()
      local screen = _G.screens[math.min(_G.reads, #_G.screens)]
      if screen == "error" then
        error("a broken read")
      end
      return screen
    end,
  })
  require("duet").setup({ agent = "fake", status = { screen_check_ms = interval } })
  local st = require("duet.status")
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
  assert(h.next_ms())
]]

---Start the child with the prelude.
---@param plain? boolean the adapter has no `screen_busy`
---@param interval? integer the check's interval (default INTERVAL)
local function start(plain, interval)
  child.setup()
  child.lua(PRELUDE, { child.home .. "/project", plain or false, interval or INTERVAL })
end

---Report `event` with the screens the check then reads, in a later millisecond than any read
---before, so the check's read_once() reuses none: the screens change without terminal output.
---@param event string
---@param screens? (table|string)[] the screens; "error": the read throws
local function report(event, screens)
  child.lua(
    [[
    local event, screens = ...
    if screens then
      assert(h.next_ms())
      _G.screens, _G.reads = screens, 0
    end
    require("duet.status").report(_G.s, event)
  ]],
    { event, screens or vim.NIL }
  )
end

---Wait until the check has read the screen `n` times.
---@param n integer
local function wait_reads(n)
  eq(child.lua("local n = ...; return _G.wait(function() return _G.reads >= n end)", { n }), true)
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

---`n` copies of `screen`.
---@param screen table
---@param n integer
---@return table[]
local function times(screen, n)
  local list = {}
  for i = 1, n do
    list[i] = screen
  end
  return list
end

-- A needs you reported mid-turn whose dialog shows late: while the reads show the agent
-- working, the dialog stays pending however long it takes (here some 1.5 s: about 10 reads at the
-- short interval in the first second, then at the usual one), so an Esc on it later ends the
-- needs you.
T["check"]["ends a needs you whose dialog shows long after the report, while reads show work"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", vim.list_extend(times(BUSY, 20), { DIALOG, DIALOG, QUIET }))
  wait_reads(21)
  eq(status(), "needs_you")
  wait_status("idle")
  eq(child.lua_get("_G.events[#_G.events - 1]"), { "turn_ended", "idle" })
end

-- Once the wait for the dialog is over, the check reads at the usual interval, not the short one.
T["check"]["reads a pending dialog's screen at the usual interval once the wait is over"] = function()
  start(false, 400)
  report("needs_you", { BUSY })
  h.settle(1200)
  local n = reads()
  h.settle(1300)
  local more = reads() - n
  eq({ status(), more >= 1, more <= 6 }, { "needs_you", true, true })
end

-- Nor do failing reads poll at the short interval forever: a read that fails (the adapter
-- throws: Session:read gives nil, err) or a check that throws.
T["check"]["reads at the usual interval once the wait is over, while reads fail"] = MiniTest.new_set({
  parametrize = { { "a read that fails", "fails" }, { "a check that throws", "throws" } },
})

T["check"]["reads at the usual interval once the wait is over, while reads fail"]["works"] = function(_, how)
  start(false, 400)
  if how == "throws" then
    child.lua([[
      _G.s.read_once = function()
        _G.reads = _G.reads + 1
        error("a broken check")
      end
    ]])
  end
  report("needs_you", { "error" })
  h.settle(1200)
  local n = reads()
  h.settle(1300)
  local more = reads() - n
  eq({ status(), n >= 5, more >= 1, more <= 6 }, { "needs_you", true, true, true })
end

-- A needs you with no dialog (a question in the reply): the first read shows the input box and
-- no work, so it decides at once; a menu or picker the user opens within the second after the
-- report is not its dialog.
T["check"]["keeps a needs you whose first read shows no work, through a dialog right after"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { QUIET, DIALOG, QUIET })
  wait_reads(1)
  h.settle(1500)
  eq({ status(), reads() }, { "needs_you", 1 })
end

-- A screen that can't tell (busy nil) does not show the agent working: decided at once too.
T["check"]["keeps a needs you whose first read can't tell whether the agent works"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { { ready = true }, DIALOG, QUIET })
  wait_reads(1)
  h.settle(500)
  eq({ status(), reads() }, { "needs_you", 1 })
end

-- An agent may report a needs you mid-turn, before it draws its dialog: the first reads after
-- the needs you still see the input box, and the agent working.
T["check"]["ends a needs you whose dialog shows only after the report, once it has gone"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { BUSY, BUSY, BUSY, DIALOG, QUIET })
  wait_status("idle")
  eq(child.lua_get("_G.events[#_G.events - 1]"), { "turn_ended", "idle" })
end

-- The reads while the dialog is pending do not wait out `status.screen_check_ms`.
T["check"]["reads a needs you's screen at a short interval until it sees the dialog"] = function()
  start(false, 3600 * 1000)
  report("needs_you", { BUSY, BUSY, DIALOG, QUIET })
  wait_reads(3)
  h.settle(300)
  eq({ status(), reads() }, { "needs_you", 3 })
end

T["check"]["ends a needs you once its dialog has gone"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, QUIET })
  wait_status("idle")
  eq(child.lua_get("_G.events[#_G.events - 1]"), { "turn_ended", "idle" })
  eq(child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)"), { "[duet] fake: needs your input" })
end

-- A long interval: only a read on the next loop turn can see the dialog before an Esc.
T["check"]["reads at once after a needs you, while a busy's check waits out its interval"] = function()
  start(false, 3600 * 1000)
  report("busy", { BUSY })
  report("needs_you", { DIALOG, QUIET })
  wait_reads(1)
  h.settle(100)
  eq({ status(), reads() }, { "needs_you", 1 })
end

-- A busy while the needs you's dialog is pending (a tool call ended): back to the usual interval.
T["check"]["a busy after a needs you whose dialog is pending reads at the usual interval"] = function()
  start(false, 3600 * 1000)
  report("needs_you", { BUSY })
  wait_reads(1)
  report("busy", { QUIET })
  h.settle(500)
  eq({ status(), reads() }, { "busy", 0 })
end

T["check"]["reads at once after a needs you with no check running"] = function()
  start(false, 3600 * 1000)
  report("needs_you", { DIALOG })
  wait_reads(1)
end

T["check"]["a dialog before the needs you does not count for it"] = function()
  start()
  report("busy", { DIALOG })
  child.lua([[_G.wait(function() return _G.reads >= 1 end)]])
  report("needs_you", { QUIET })
  settle()
  eq(status(), "needs_you")
end

-- A needs you whose dialog a read has seen, then the agent working: the user answered the dialog,
-- and the agent runs the tool.
T["check"]["turns a needs you busy once two reads after its dialog show work"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, BUSY, BUSY })
  wait_status("busy")
  eq(reads(), 3)
  eq(child.lua_get("_G.events"), {
    { "turn_started", "busy" },
    { "changed", "busy" },
    { "changed", "needs_you" },
    { "changed", "busy" },
  })
  eq(child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)"), { "[duet] fake: needs your input" })
end

-- A needs you in no turn (the screen ended the turn before it): the busy starts one, as a busy
-- report does.
T["check"]["starts a turn when it turns a needs you in no turn busy"] = function()
  start()
  report("needs_you", { DIALOG, BUSY, BUSY })
  wait_status("busy")
  eq(child.lua_get("_G.events"), {
    { "changed", "needs_you" },
    { "turn_started", "busy" },
    { "changed", "busy" },
  })
end

T["check"]["keeps a needs you whose dialog flickers back between reads that show work"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, BUSY, DIALOG, BUSY, DIALOG, BUSY, DIALOG, BUSY, DIALOG })
  settle()
  eq(status(), "needs_you")
end

T["check"]["needs two reads in a row that show work, not one between unclear ones"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, BUSY, { ready = true }, BUSY, { ready = true } })
  settle()
  eq(status(), "needs_you")
end

T["check"]["ends the busy of an answered dialog once the screen shows no work"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { DIALOG, BUSY, BUSY, BUSY, QUIET })
  wait_status("idle")
  eq(child.lua_get("vim.list_slice(_G.events, 4)"), {
    { "changed", "busy" },
    { "turn_ended", "idle" },
    { "changed", "idle" },
  })
end

T["check"]["keeps a needs you with no dialog, though the screen shows work later"] = function()
  start()
  report("busy", { BUSY })
  report("needs_you", { QUIET, BUSY, BUSY })
  wait_reads(1)
  h.settle(500)
  eq({ status(), reads() }, { "needs_you", 1 })
end

-- Hooks that arrive after the screen turned an answered needs you busy: "before" started before
-- the needs you's report, "after" between the two reads that showed work (a new dialog).
local answered_cases = {
  { name = "drops a busy whose hook started before it", event = "busy", at = "before", want = "busy" },
  { name = "drops a needs you whose hook started before it", event = "needs_you", at = "before", want = "busy" },
  { name = "takes a needs you whose hook started after it", event = "needs_you", at = "after", want = "needs_you" },
  { name = "takes a done whose hook started before it", event = "done", at = "before", want = "done" },
}

for _, case in ipairs(answered_cases) do
  T["check"][case.name .. " (an answered dialog)"] = function()
    start()
    report("busy", { BUSY })
    child.lua([[_G.t0 = vim.uv.hrtime()]])
    report("needs_you", { DIALOG, BUSY, BUSY })
    wait_status("busy")
    child.lua(
      [[
      local event, when = ...
      local t = _G.read_times
      local at = when == "before" and _G.t0 or t[2] + (t[3] - t[2]) / 2
      require("duet.status").report(_G.s, event, { at = at })
    ]],
      { case.event, case.at }
    )
    eq(status(), case.want)
  end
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

-- Hooks that started before the screen ended the status and arrive after it.
local late_cases = {
  { name = "drops a busy", event = "busy", want = "idle", notes = {} },
  { name = "drops a needs you", event = "needs_you", want = "idle", notes = {} },
  { name = "takes a done, which notifies", event = "done", want = "done", notes = { "[duet] fake: done" } },
  { name = "takes an idle", event = "idle", want = "idle", notes = {} },
}

for _, case in ipairs(late_cases) do
  T["check"][case.name .. " whose hook started before the idle"] = function()
    start()
    child.lua([[_G.t0 = vim.uv.hrtime()]])
    report("busy", { QUIET })
    wait_status("idle")
    child.lua([[require("duet.status").report(_G.s, ..., { at = _G.t0 })]], { case.event })
    eq(status(), case.want)
    eq(child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)"), case.notes)
  end
end

-- A prompt sent between the two quiet reads that ended the status: its busy applies.
T["check"]["takes a busy whose hook started between the two quiet reads"] = function()
  start()
  report("busy", { QUIET })
  wait_status("idle")
  child.lua([[
    local t = _G.read_times
    require("duet.status").report(_G.s, "busy", { at = t[1] + (t[2] - t[1]) / 2 })
  ]])
  eq(status(), "busy")
end

T["check"]["goes on after a read that fails"] = function()
  start()
  report("busy", { "error", QUIET })
  wait_status("idle")
  eq(reads(), 3)
end

-- The poll never sees the throw: it would end with an error, logged, and start again.
T["check"]["goes on after a check that throws, without an error"] = function()
  start()
  child.lua([[
    _G.errors = {}
    local log = require("duet.log")
    local error_ = log.error
    log.error = function(...)
      table.insert(_G.errors, string.format(...))
      return error_(...)
    end
    local read_once = _G.s.read_once
    _G.s.read_once = function(self)
      self.read_once = nil
      error("a broken check")
      return read_once(self)
    end
  ]])
  report("busy", { QUIET })
  wait_status("idle")
  eq(reads(), 2)
  eq(child.lua_get("_G.errors"), {})
end

T["check"]["runs again for a busy a listener reports on the idle that ended it"] = function()
  start()
  child.lua([[
    local st = require("duet.status")
    local off
    off = st.on("changed", function(data)
      if data.status == "idle" then
        off()
        st.report(_G.s, "busy")
      end
    end)
  ]])
  report("busy", { QUIET })
  child.lua([[_G.wait(function() return _G.reads >= 2 end)]])
  -- The listener's busy, then the screen ends it again.
  wait_status("idle")
  eq(reads(), 4)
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

T["read_once()"]["reads again after a write to the agent"] = function()
  start()
  eq(
    child.lua([[
      _G.reads = 0
      _G.s:read_once()
      assert(_G.s:write("x"))
      _G.s:read_once()
      return _G.reads
    ]]),
    2
  )
end

T["read_once()"]["reads again once the terminal shows output, in the same millisecond"] = function()
  start()
  eq(
    child.lua([[
      -- The loop time stays put, as for two turns within one millisecond.
      local now = vim.uv.now
      local frozen = now()
      -- selene: allow(incorrect_standard_library_use)
      vim.uv.now = function()
        return frozen
      end
      _G.reads = 0
      _G.s:read_once()
      local tick = vim.api.nvim_buf_get_changedtick(_G.s.buf)
      -- Output the agent prints on its own (cat echoes it), not a write through the session.
      vim.fn.chansend(_G.s.job, "x")
      local changed = _G.wait(function()
        return vim.api.nvim_buf_get_changedtick(_G.s.buf) ~= tick
      end)
      _G.s:read_once()
      local after = _G.reads
      _G.s:read_once()
      -- selene: allow(incorrect_standard_library_use)
      vim.uv.now = now
      return { changed, after, _G.reads }
    ]]),
    { true, 2, 2 }
  )
end

return T
