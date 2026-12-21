-- Unit and integration tests of agent status (issue #446, duet.status): the statusline text, the
-- adapter's read_status through duet.agents, and the status of a session of a fake agent (`cat`)
-- with `capabilities.status` in a child Neovim: reports, turns, notifications by visibility, the
-- hook `status` through the broker, sends. The hook bridge and Claude's payloads are covered by
-- tests/e2e/test_status.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

-- text() -------------------------------------------------------------------------------------

T["text()"] = MiniTest.new_set()

local text_cases = {
  { name = "busy with the icon", status = "busy", want = "󰚩 busy", hl = "DuetStatusBusy" },
  { name = "needs you", status = "needs_you", want = "󰚩 needs you", hl = "DuetStatusNeedsYou" },
  { name = "no icon", status = "done", opts = { icons = false }, want = "done", hl = "DuetStatusDone" },
  {
    name = "highlighted for 'statusline'",
    status = "idle",
    opts = { highlight = true },
    want = "%#DuetStatusIdle#󰚩 idle%*",
    hl = "DuetStatusIdle",
  },
  {
    name = "highlighted, no icon",
    status = "exited",
    opts = { highlight = true, icons = false },
    want = "%#DuetStatusExited#exited%*",
    hl = "DuetStatusExited",
  },
  { name = "starting", status = "starting", want = "󰚩 starting", hl = "DuetStatusStarting" },
  { name = "running", status = "running", want = "󰚩 running", hl = "DuetStatusRunning" },
}

for _, case in ipairs(text_cases) do
  T["text()"][case.name] = function()
    local text, hl = require("duet.status").text(case.status, case.opts)
    eq({ text, hl }, { case.want, case.hl })
  end
end

T["text()"]["each group links by default"] = function()
  local status = require("duet.status")
  for _, group in pairs(status.HL) do
    local hl = vim.api.nvim_get_hl(0, { name = group })
    eq({ group, type(hl.link) }, { group, "string" })
  end
end

-- on() ---------------------------------------------------------------------------------------

T["on()"] = MiniTest.new_set()

T["on()"]["throws on an unknown event"] = function()
  local ok, err = pcall(require("duet.status").on, "nope", function() end)
  eq(ok, false)
  eq(tostring(err):find('status: unknown event "nope"', 1, true) ~= nil, true)
end

-- agents.read_status() -----------------------------------------------------------------------

T["agents.read_status()"] = MiniTest.new_set()

local function adapter(read_status)
  return { name = "x", capabilities = { status = { "busy", "done" } }, read_status = read_status }
end

local read_status_cases = {
  {
    name = "the adapter's event",
    agent = adapter(function()
      return "busy"
    end),
    want = { "busy" },
  },
  {
    name = "no read_status",
    agent = { name = "x", capabilities = {} },
    want = { nil, "status: x has no read_status" },
  },
  {
    name = "a throw",
    agent = adapter(function()
      error("boom", 0)
    end),
    want = { nil, "status: x read_status failed: boom" },
  },
  {
    name = "nil and why",
    agent = adapter(function()
      return nil, "status: nothing"
    end),
    want = { nil, "status: nothing" },
  },
  {
    name = "nil without why",
    agent = adapter(function() end),
    want = { nil, "status: x found no status in the payload" },
  },
  {
    name = "an event it does not report",
    agent = adapter(function()
      return "idle"
    end),
    want = { nil, 'status: x read_status returned "idle", which it does not report' },
  },
  {
    name = "not a string",
    agent = adapter(function()
      return 1
    end),
    want = { nil, "status: x read_status returned 1, which it does not report" },
  },
}

for _, case in ipairs(read_status_cases) do
  T["agents.read_status()"][case.name] = function()
    eq({ require("duet.agents").read_status(case.agent, {}) }, case.want)
  end
end

-- Sessions in a child ------------------------------------------------------------------------

local child = h.new_child()

local ALL = { "busy", "done", "needs_you", "idle" }

-- In the child: a project, a session of the fake agent with `capabilities.status` (`_G.s`),
-- `_G.events` (every listener call: `{ event, status, source }`), `_G.step(event, hidden)` (the
-- terminal hidden or shown, then the event reported; gives the status) and `_G.hook(payload,
-- session_id)` (the hook `status` through the broker; gives its settled poll).
local PRELUDE = [[
  local project, status = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  -- Each draws a line at start: an adapter without read_screen is ready once its output goes quiet.
  h.fake_agent({
    script = "echo READY; exec cat",
    capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = status },
  })
  h.fake_agent({ name = "plain", script = "echo READY; exec cat" })
  require("duet").setup({ agent = "fake" })
  _G.s = assert(require("duet.terminal").open())
  local st = require("duet.status")
  -- The session's first ready read (at start, no send) is a change, on a later turn: let it
  -- pass before the case.
  assert(_G.wait(function()
    return st.get(_G.s) == "running"
  end))
  _G.flush = function()
    local flushed = false
    vim.schedule(function()
      flushed = true
    end)
    assert(_G.wait(function()
      return flushed
    end))
  end
  _G.flush()
  _G.events = {}
  for _, event in ipairs({ "changed", "turn_started", "turn_ended" }) do
    st.on(event, function(data)
      table.insert(_G.events, { event, data.status, data.source })
    end)
  end
  _G.step = function(event, hidden)
    if hidden and _G.s:is_visible() then
      _G.s:hide()
    elseif not hidden and not _G.s:is_visible() then
      _G.s:show()
    end
    st.report(_G.s, event)
    return st.get(_G.s)
  end
  local broker = require("duet.broker")
  _G.hook = function(payload, session_id, started)
    local id = assert(broker.submit(session_id or _G.s.id, "hook:status", payload, { started = started }))
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
]]

---Start the child with the prelude; the fake agent reports `status` (default all four).
---@param status? string[]
local function start(status)
  child.setup()
  child.lua(PRELUDE, { child.home .. "/project", status or ALL })
end

T["report()"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

-- Each step: the event, and whether the terminal is hidden then. `want`: the status after each
-- step, the listeners' calls and the notifications.
local report_cases = {
  {
    name = "busy then done, hidden: done, one notification",
    steps = { { "busy", true }, { "done", true }, { "done", true } },
    want = { "busy", "done", "done" },
    events = {
      { "turn_started", "busy", "agent" },
      { "changed", "busy" },
      { "turn_ended", "done" },
      { "changed", "done" },
    },
    notes = { "[duet] fake: done" },
  },
  {
    name = "done while shown: idle at once, no notification",
    steps = { { "busy", false }, { "done", false } },
    want = { "busy", "idle" },
    events = {
      { "turn_started", "busy", "agent" },
      { "changed", "busy" },
      { "turn_ended", "idle" },
      { "changed", "idle" },
    },
    notes = {},
  },
  {
    -- Each is a new question (review round 3, finding 3).
    name = "each needs you while hidden notifies; it stays in the turn",
    steps = { { "busy", true }, { "needs_you", true }, { "needs_you", true } },
    want = { "busy", "needs_you", "needs_you" },
    events = { { "turn_started", "busy", "agent" }, { "changed", "busy" }, { "changed", "needs_you" } },
    notes = { "[duet] fake: needs your input", "[duet] fake: needs your input" },
  },
  {
    name = "needs you while shown: no notification",
    steps = { { "busy", false }, { "needs_you", false } },
    want = { "busy", "needs_you" },
    events = { { "turn_started", "busy", "agent" }, { "changed", "busy" }, { "changed", "needs_you" } },
    notes = {},
  },
  {
    name = "idle ends the turn",
    steps = { { "busy", true }, { "busy", true }, { "idle", true } },
    want = { "busy", "busy", "idle" },
    events = {
      { "turn_started", "busy", "agent" },
      { "changed", "busy" },
      { "turn_ended", "idle" },
      { "changed", "idle" },
    },
    notes = {},
  },
}

for _, case in ipairs(report_cases) do
  T["report()"][case.name] = function()
    start()
    local got = child.lua(
      [[
      local steps = ...
      local statuses = {}
      for _, step in ipairs(steps) do
        statuses[#statuses + 1] = _G.step(step[1], step[2])
      end
      return {
        statuses,
        _G.events,
        vim.tbl_map(function(note)
          return note.msg
        end, _G.notes),
      }
    ]],
      { case.steps }
    )
    eq(got, { case.want, case.events, case.notes })
  end
end

-- Review finding 3: Claude's idle_prompt comes about a minute after a done.
T["report()"]["an idle keeps a done not seen yet, and ends the turn; seen, it is idle"] = function()
  start()
  local got = child.lua([[
    local statuses = { _G.step("busy", true), _G.step("done", true), _G.step("idle", true) }
    local events = vim.deepcopy(_G.events)
    _G.events = {}
    statuses[#statuses + 1] = _G.step("busy", true)
    statuses[#statuses + 1] = _G.step("idle", true)
    return { statuses, events, _G.events, #_G.notes }
  ]])
  eq(got, {
    { "busy", "done", "done", "busy", "idle" },
    { { "turn_started", "busy", "agent" }, { "changed", "busy" }, { "turn_ended", "done" }, { "changed", "done" } },
    { { "turn_started", "busy", "agent" }, { "changed", "busy" }, { "turn_ended", "idle" }, { "changed", "idle" } },
    1,
  })
end

T["report()"]["a done turns idle once the terminal is shown"] = function()
  start()
  child.lua("_G.step('busy', true); _G.step('done', true); _G.s:show()")
  eq(child.lua_get("_G.wait(function() return require('duet.status').get(_G.s) == 'idle' end)"), true)
  eq(child.lua_get("_G.events[#_G.events]"), { "changed", "idle" })
end

-- Issue #534: a done is seen once the terminal is shown in the current tab and Neovim has focus.
-- With no focus events, a done shown is idle at once: "done while shown: idle at once" above.
T["report()"]["focus"] = MiniTest.new_set()

T["report()"]["focus"]["a done shown while unfocused stays done and notifies; a FocusGained makes it idle"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.user = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetStatus",
      callback = function(args)
        table.insert(_G.user, args.data.status)
      end,
    })
    _G.step("busy", false)
    vim.api.nvim_exec_autocmds("FocusLost", {})
    local out = { done = _G.step("done", false), text = require("duet").status() }
    -- A window entered meanwhile does not make it seen.
    vim.cmd("wincmd p")
    vim.cmd("wincmd p")
    _G.flush()
    out.entered = st.get(_G.s)
    _G.events = {}
    vim.api.nvim_exec_autocmds("FocusGained", {})
    _G.wait(function() return st.get(_G.s) == "idle" end)
    out.gained = st.get(_G.s)
    out.events = _G.events
    out.user = _G.user
    out.notes = vim.tbl_map(function(note) return note.msg end, _G.notes)
    return out
  ]])
  eq(got, {
    done = "done",
    text = "󰚩 done",
    entered = "done",
    gained = "idle",
    events = { { "changed", "idle" } },
    user = { "busy", "done", "idle" },
    notes = { "[duet] fake: done" },
  })
end

T["report()"]["focus"]["a FocusGained while the terminal is not shown leaves a done"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.step("busy", true)
    vim.api.nvim_exec_autocmds("FocusLost", {})
    _G.step("done", true)
    _G.events = {}
    vim.api.nvim_exec_autocmds("FocusGained", {})
    _G.flush()
    local out = { st.get(_G.s), #_G.events, #_G.notes }
    -- Shown later, with focus: seen.
    _G.s:show()
    _G.wait(function() return st.get(_G.s) == "idle" end)
    out[#out + 1] = st.get(_G.s)
    return out
  ]])
  eq(got, { "done", 0, 1, "idle" })
end

T["report()"]["focus"]["a needs you shown while unfocused does not notify"] = function()
  start()
  local got = child.lua([[
    vim.api.nvim_exec_autocmds("FocusLost", {})
    return { _G.step("busy", false), _G.step("needs_you", false), #_G.notes }
  ]])
  eq(got, { "busy", "needs_you", 0 })
end

-- Issue #477: each hook runs in a process of its own, so a report can arrive after a later one.
T["report()"]["a report from a hook started before the last applied one is dropped"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.s:hide()
    local out = {}
    st.report(_G.s, "busy", { at = 100 })
    st.report(_G.s, "done", { at = 300 })
    local events = #_G.events
    -- A busy that started before the done arrives after it: dropped, no turn, no change.
    st.report(_G.s, "busy", { at = 200 })
    out.late = { st.get(_G.s), #_G.events - events }
    -- A report without a start is applied; the last start still orders the next ones.
    st.report(_G.s, "needs_you")
    out.no_at = st.get(_G.s)
    st.report(_G.s, "busy", { at = 250 })
    out.older = st.get(_G.s)
    st.report(_G.s, "busy", { at = 300 })
    out.same = st.get(_G.s)
    st.report(_G.s, "done", { at = 400 })
    out.newer = st.get(_G.s)
    out.notes = #_G.notes
    return out
  ]])
  eq(got, { late = { "done", 0 }, no_at = "needs_you", older = "needs_you", same = "busy", newer = "done", notes = 3 })
end

T["report()"]["an event the agent does not report is ignored"] = function()
  start({ "busy" })
  eq(child.lua_get("{ _G.step('busy', true), _G.step('done', true), #_G.events }"), { "busy", "busy", 2 })
end

T["report()"]["runs User DuetStatus with the data on a change"] = function()
  start()
  local got = child.lua([[
    local got = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetStatus",
      callback = function(ev)
        table.insert(got, { ev.data.status, ev.data.session_id == _G.s.id, ev.data.agent })
      end,
    })
    _G.step("busy", true)
    _G.step("busy", true)
    return got
  ]])
  eq(got, { { "busy", true, "fake" } })
end

T["report()"]["a listener that fails is logged; the others run; off() stops one"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local calls = 0
    st.on("changed", function()
      error("boom")
    end)
    local off = st.on("changed", function()
      calls = calls + 1
    end)
    _G.step("busy", true)
    off()
    _G.step("needs_you", true)
    return { calls, #_G.events }
  ]])
  eq(got, { 1, 3 })
end

T["get()"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

-- Review finding 2.
T["get()"]["the first ready read, an exit and a release run changed; an exit ends a turn"] = function()
  start()
  local got = child.lua([[
    local autocmds = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetStatus",
      callback = function(ev)
        table.insert(autocmds, ev.data.status)
      end,
    })
    local plain = assert(require("duet.terminal").open("plain"))
    assert(_G.wait(function()
      return #_G.events > 0
    end))
    local ready = vim.deepcopy(_G.events)
    _G.events = {}
    _G.step("busy", true)
    _G.s:stop()
    assert(_G.wait(function()
      return #_G.events >= 4
    end))
    return { ready, _G.events, autocmds }
  ]])
  eq(got[1], { { "changed", "running" } })
  eq(got[2], {
    { "turn_started", "busy", "agent" },
    { "changed", "busy" },
    { "turn_ended", "exited" },
    { "changed", "exited" },
  })
  eq(got[3], { "running", "busy", "exited" })
end

-- Review round 2, finding 1: an agent that reports nothing is running without a send.
T["get()"]["an agent is running once ready, without a send"] = function()
  start()
  local got = child.lua([[
    local plain = assert(require("duet.terminal").open("plain"))
    local before = require("duet.status").get(plain)
    assert(_G.wait(function()
      return require("duet.status").get(plain) == "running"
    end))
    return { before, _G.events, h.terminal_text(plain.buf) }
  ]])
  eq({ got[1], got[2] }, { "starting", { { "changed", "running" } } })
end

-- Review round 3, finding 2: a dialog at start (the folder trust) outlasts the start-up poll.
T["get()"]["an agent ready only after the start-up poll's timeout is running"] = function()
  start()
  local got = child.lua([[
    h.fake_agent({
      name = "late",
      script = "cat",
      read_screen = function()
        return { ready = _G.late_ready == true, reason = "a dialog" }
      end,
    })
    require("duet").setup({ agent = "fake", send = { ready_timeout_ms = 100 } })
    local late = assert(require("duet.terminal").open("late"))
    h.settle(400)
    local before = require("duet.status").get(late)
    _G.late_ready = true
    local ok = _G.wait(function()
      return require("duet.status").get(late) == "running"
    end)
    return { before, ok }
  ]])
  eq(got, { "starting", true })
end

-- Review round 2, finding 8: not inside the read (a send's ready step).
T["get()"]["the first ready read's change runs on a later turn"] = function()
  start()
  local got = child.lua([[
    -- An adapter that reads the screen as ready: its first read is ready (one without
    -- read_screen waits for its output to go quiet first).
    h.fake_agent({
      name = "screen",
      script = "cat",
      read_screen = function()
        return { ready = true }
      end,
    })
    local plain = assert(require("duet.terminal").open("screen"))
    assert(plain:read().ready)
    local now = #_G.events
    assert(_G.wait(function()
      return #_G.events > 0
    end))
    return { now, _G.events }
  ]])
  eq(got, { 0, { { "changed", "running" } } })
end

-- Review round 2, finding 7.
T["get()"]["status() finds the project's session again after a cd"] = function()
  start()
  local got = child.lua([[
    local other = vim.fn.getcwd() .. "/../other"
    vim.fn.mkdir(other, "p")
    _G.s:hide()
    local duet = require("duet")
    local out = { (duet.status({ icons = false })) }
    vim.cmd.cd(other)
    out[#out + 1] = duet.status({ icons = false })
    vim.cmd.cd("-")
    out[#out + 1] = duet.status({ icons = false })
    return out
  ]])
  eq(got, { "running", "", "running" })
end

T["get()"]["is the lifecycle without reports, and exited once stopped"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local plain = assert(require("duet.terminal").open("plain"))
    local before = st.get(plain)
    assert(_G.wait(function()
      return plain:is_ready()
    end))
    local ready = st.get(plain)
    _G.step("busy", true)
    _G.s:stop()
    return { before == "starting" or before == "running", ready, st.get(_G.s) }
  ]])
  eq(got, { true, "running", "exited" })
end

T["hook"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

T["hook"]["the payload's event, read by the adapter; exit 0 always"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local out = {}
    out.busy = { _G.hook({ status = "busy" }), st.get(_G.s) }
    out.none = { _G.hook({ other = 1 }), st.get(_G.s) }
    out.unknown = { _G.hook({ status = "done" }, "no-such-session"), st.get(_G.s) }
    out.notes = _G.notes
    return out
  ]])
  local done = { state = "done", result = { exit_code = 0 } }
  eq(got.busy, { done, "busy" })
  eq(got.none, { done, "busy" })
  eq(got.unknown, { done, "busy" })
  eq(got.notes, {})
end

-- #702: an agent that reports a turn's end twice (Codex's Stop hook, then its notify) gives both
-- the same turn: one done, one notification.
T["report()"]["a done of the turn whose done applied last is dropped; another turn's applies"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local function notes()
      return #_G.notes
    end
    local out = {}
    _G.s:hide()
    st.report(_G.s, "busy")
    st.report(_G.s, "done", { turn = "t1" })
    out.first = { st.get(_G.s), notes() }
    local events = #_G.events
    st.report(_G.s, "done", { turn = "t1" })
    out.again = { st.get(_G.s), notes(), #_G.events - events }
    -- Seen, it is idle; the late done of the same turn does not bring it back.
    _G.s:show()
    assert(_G.wait(function()
      return st.get(_G.s) == "idle"
    end))
    _G.s:hide()
    st.report(_G.s, "done", { turn = "t1" })
    out.seen = { st.get(_G.s), notes() }
    -- The next turn's done applies, and so does one with no turn.
    st.report(_G.s, "busy")
    st.report(_G.s, "done", { turn = "t2" })
    out.next = { st.get(_G.s), notes() }
    st.report(_G.s, "busy")
    st.report(_G.s, "done")
    out.no_turn = { st.get(_G.s), notes() }
    return out
  ]])
  eq(got, {
    first = { "done", 1 },
    again = { "done", 1, 0 },
    seen = { "idle", 1 },
    next = { "done", 2 },
    no_turn = { "done", 3 },
  })
end

T["report()"]["a done of the turn whose done applied last applies again after a busy or a needs you"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local out = {}
    _G.s:hide()
    st.report(_G.s, "busy")
    st.report(_G.s, "done", { turn = "t1" })
    -- The turn goes on (a busy or a needs you of the same turn after its done): its next done
    -- is no repeat.
    st.report(_G.s, "busy", { turn = "t1" })
    st.report(_G.s, "done", { turn = "t1" })
    out.busy = { st.get(_G.s), #_G.notes }
    st.report(_G.s, "needs_you", { turn = "t1" })
    local notes = #_G.notes
    st.report(_G.s, "done", { turn = "t1" })
    out.needs_you = { st.get(_G.s), #_G.notes - notes }
    -- Another turn's needs you (a sub-agent's late approval) leaves the last done's turn: the
    -- same turn's done after it (its notify) is still a repeat.
    st.report(_G.s, "needs_you", { turn = "sub" })
    notes = #_G.notes
    st.report(_G.s, "done", { turn = "t1" })
    out.other = { st.get(_G.s), #_G.notes - notes }
    return out
  ]])
  eq(got, { busy = { "done", 2 }, needs_you = { "done", 1 }, other = { "needs_you", 0 } })
end

T["hook"]["passes the payload's turn: a done of the same turn twice notifies once"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.s:hide()
    _G.hook({ status = "busy", turn = "t1" })
    _G.hook({ status = "done", turn = "t1" })
    _G.hook({ status = "done", turn = "t1" })
    local first = { st.get(_G.s), #_G.notes }
    _G.hook({ status = "busy", turn = "t2" })
    _G.hook({ status = "done", turn = "t2" })
    return { first, { st.get(_G.s), #_G.notes } }
  ]])
  eq(got, { { "done", 1 }, { "done", 2 } })
end

-- Issue #477: the hook passes the bridge's start (the request's started) as the report's.
T["hook"]["a status from a hook started before the last one's is dropped"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.s:hide()
    _G.hook({ status = "done" }, nil, 300)
    _G.hook({ status = "busy" }, nil, 200)
    local late = st.get(_G.s)
    _G.hook({ status = "busy" }, nil, 400)
    return { late, st.get(_G.s) }
  ]])
  eq(got, { "done", "busy" })
end

T["hook"]["a released session is ignored"] = function()
  start()
  local got = child.lua([[
    local id = _G.s.id
    _G.s:stop()
    -- The release is a change of the status: exited.
    assert(_G.wait(function()
      return #_G.events > 0
    end))
    _G.events = {}
    return { _G.hook({ status = "busy" }, id), #_G.events, _G.notes }
  ]])
  eq(got, { { state = "done", result = { exit_code = 0 } }, 0, {} })
end

T["hook"]["keeps the payload's conversation id on the session, the last one; :Duet info shows it"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local out = { before = _G.s.conversation_id }
    _G.hook({ status = "busy", conversation = "c1" })
    out.first = { _G.s.conversation_id, st.get(_G.s) }
    -- A payload with no status still gives its id.
    _G.hook({ conversation = "c2" })
    out.second = { _G.s.conversation_id, st.get(_G.s) }
    -- One without an id keeps the last.
    _G.hook({ status = "done" })
    out.third = _G.s.conversation_id
    return out
  ]])
  eq(got, { first = { "c1", "busy" }, second = { "c2", "busy" }, third = "c2" })
  eq(vim.tbl_contains(vim.split(child.cmd_capture("Duet info"), "\n"), "conv id: c2"), true)
end

-- #751: the hooks run in processes of their own, so the one of a `/clear` may be overtaken.
T["hook"]["a conversation id from a hook started before the last one's is dropped"] = function()
  start()
  local got = child.lua([[
    _G.hook({ status = "idle", conversation = "new", empty = true }, nil, 300)
    _G.hook({ status = "done", conversation = "old" }, nil, 200)
    local late = { _G.s.conversation_id, _G.s.conversation_empty }
    _G.hook({ status = "busy", conversation = "new", empty = false }, nil, 400)
    return { late, { _G.s.conversation_id, _G.s.conversation_empty } }
  ]])
  eq(got, { { "new", true }, { "new", false } })
end

-- A payload that says nothing of a turn (empty nil: Claude's idle_prompt Notification, which
-- can come before any prompt) keeps what the last one said of the same id; of a new id: a turn.
T["hook"]["a payload with no word on a turn keeps the conversation's emptiness"] = function()
  start()
  local got = child.lua([[
    local function now()
      return { _G.s.conversation_id, _G.s.conversation_empty }
    end
    local out = {}
    _G.hook({ status = "idle", conversation = "c1", empty = true })
    _G.hook({ status = "idle", conversation = "c1" })
    out.unknown = now()
    _G.hook({ status = "busy", conversation = "c1", empty = false })
    out.prompt = now()
    _G.hook({ status = "done", conversation = "c1" })
    out.after = now()
    _G.hook({ status = "idle", conversation = "c2", empty = true })
    _G.hook({ status = "idle", conversation = "c3" })
    out.new_id = now()
    return out
  ]])
  eq(got, { unknown = { "c1", true }, prompt = { "c1", false }, after = { "c1", false }, new_id = { "c3", false } })
end

T["send"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

-- In the child: `_G.sent(agent, text)` sends and waits for the send's turn_started.
local SENT = [[
  _G.sent = function(agent, text)
    local function turns()
      return #vim.tbl_filter(function(ev)
        return ev[1] == "turn_started"
      end, _G.events)
    end
    local before = turns()
    assert(require("duet.send").send(text, { agent = agent }))
    assert(_G.wait(function()
      return turns() > before
    end))
  end
]]

T["send"]["starts a turn once, before the agent's busy; an agent without status on every send"] = function()
  start()
  child.lua(SENT)
  local got = child.lua([[
    _G.step("idle", false)
    _G.events = {}
    _G.sent(nil, "one")
    _G.step("busy", false)
    _G.step("done", false)
    local status = vim.deepcopy(_G.events)
    _G.events = {}
    _G.sent("plain", "a")
    _G.sent("plain", "b")
    return { status, _G.events }
  ]])
  eq(got[1], {
    { "turn_started", "idle", "send" },
    { "changed", "busy" },
    { "turn_ended", "idle" },
    { "changed", "idle" },
  })
  -- The plain agent's first ready read (the first send) is a change of its lifecycle.
  eq(got[2], {
    { "changed", "running" },
    { "turn_started", "running", "send" },
    { "turn_ended", "running" },
    { "turn_started", "running", "send" },
  })
end

-- Review round 2, finding 3b: the first send before Claude's first report (its hooks unseen yet).
T["send"]["a send before the agent's first report, then its busy: one turn"] = function()
  start()
  child.lua(SENT)
  local got = child.lua([[
    _G.sent(nil, "one")
    _G.step("busy", false)
    _G.step("done", false)
    return _G.events
  ]])
  eq(got, {
    { "turn_started", "running", "send" },
    { "changed", "busy" },
    { "turn_ended", "idle" },
    { "changed", "idle" },
  })
end

-- Review round 2, finding 4.
T["send"]["the turn of a send to an agent without reports ends on its exit"] = function()
  start()
  child.lua(SENT)
  local got = child.lua([[
    _G.sent("plain", "a")
    local plain = assert(require("duet.terminal").find("plain", _G.s.root))
    _G.events = {}
    plain:stop()
    assert(_G.wait(function()
      return #_G.events >= 2
    end))
    return _G.events
  ]])
  eq(got, { { "turn_ended", "exited" }, { "changed", "exited" } })
end

-- #447 with #481: a send's busy counts as a report applied at the send.
T["send"]["a done whose hook started before a send's busy is dropped; a later one applies"] = function()
  start({ "done" })
  child.lua(SENT)
  local got = child.lua([[
    local st = require("duet.status")
    local before = vim.uv.hrtime()
    _G.sent(nil, "one")
    _G.s:hide()
    st.report(_G.s, "done", { at = before })
    local late = st.get(_G.s)
    st.report(_G.s, "done", { at = vim.uv.hrtime() })
    return { late, st.get(_G.s) }
  ]])
  eq(got, { "busy", "done" })
end

-- #447 review round 2: sent() runs a loop turn after Enter, when the agent may have exited.
T["send"]["a send's turn after the agent's exit starts no turn"] = function()
  start({ "done" })
  local got = child.lua([[
    _G.s:stop()
    assert(_G.wait(function()
      return not _G.s:is_running()
    end))
    _G.flush()
    _G.events = {}
    require("duet.status").sent(_G.s)
    _G.flush()
    return { _G.events, require("duet.status").get(_G.s) }
  ]])
  eq(got, { {}, "exited" })
end

-- Review finding 1: with its hooks off, an agent that can report never does.
T["send"]["an agent that has reported nothing yet starts a turn on every send"] = function()
  start()
  child.lua(SENT)
  local got = child.lua([[
    _G.sent(nil, "one")
    _G.sent(nil, "two")
    return _G.events
  ]])
  eq(got, {
    { "turn_started", "running", "send" },
    { "turn_ended", "running" },
    { "turn_started", "running", "send" },
  })
end

T["send"]["an agent that reports done only, its hook wired: busy from a send until its done"] = function()
  start({ "done" })
  child.lua(SENT)
  local got = child.lua([[
    local st = require("duet.status")
    local out = { hooks = _G.s.hooks }
    _G.sent(nil, "one")
    out.first = vim.deepcopy(_G.events)
    _G.events = {}
    -- A second send in the turn: still busy, no other turn.
    assert(require("duet.send").send("two"))
    assert(h.wait_for_text(_G.s.buf, "two"))
    _G.flush()
    out.second = { vim.deepcopy(_G.events), st.get(_G.s) }
    _G.step("done", true)
    out.done = { _G.events, st.get(_G.s) }
    return out
  ]])
  eq(got.hooks, { "status" })
  eq(got.first, { { "turn_started", "busy", "send" }, { "changed", "busy" } })
  eq(got.second, { {}, "busy" })
  eq(got.done, { { { "turn_ended", "done" }, { "changed", "done" } }, "done" })
end

-- #702: Codex's hooks (its busy) run only once the user trusts them; its notify (done) always.
T["send"]["an agent whose busy needs trust: busy from a send until a busy of its own"] = function()
  start({ "done" })
  child.lua(SENT)
  local got = child.lua([[
    h.fake_agent({
      name = "trust",
      script = "echo READY; exec cat",
      capabilities = {
        mcp = false,
        plan_hook = false,
        system_prompt = false,
        status = { "busy", "done", "needs_you", "idle" },
        status_trust = true,
      },
    })
    local st = require("duet.status")
    local out = {}
    _G.sent("trust", "one")
    local s = assert(require("duet.terminal").find("trust", _G.s.root))
    out.hooks = s.hooks
    -- No busy of its own yet (its hooks not trusted): busy from the send, ended by its done
    -- (seen: the terminal is shown, so idle).
    out.first = st.get(s)
    st.report(s, "done", { at = vim.uv.hrtime() })
    out.done = st.get(s)
    -- A busy of its own: from now on the status is the agent's.
    st.report(s, "busy", { at = vim.uv.hrtime() })
    st.report(s, "idle", { at = vim.uv.hrtime() })
    _G.events = {}
    _G.sent("trust", "two")
    out.second = { st.get(s), _G.events }
    return out
  ]])
  eq(got.hooks, { "status" })
  eq(got.first, "busy")
  eq(got.done, "idle")
  -- The send starts a turn, and leaves the status to the agent.
  eq(got.second, { "idle", { { "turn_started", "idle", "send" } } })
end

-- #702: the user may trust some of Codex's hooks only (PostToolUse, not UserPromptSubmit).
T["send"]["an agent whose busy needs trust: a busy within a send's turn leaves the send's busy on"] = function()
  start({ "done" })
  child.lua(SENT)
  local got = child.lua([[
    h.fake_agent({
      name = "partial",
      script = "echo READY; exec cat",
      capabilities = {
        mcp = false,
        plan_hook = false,
        system_prompt = false,
        status = { "busy", "done", "needs_you", "idle" },
        status_trust = true,
      },
    })
    local st = require("duet.status")
    local out = {}
    _G.sent("partial", "one")
    local s = assert(require("duet.terminal").find("partial", _G.s.root))
    out.first = st.get(s)
    -- A tool's busy within the turn the send started (no prompt hook ran), then its end.
    st.report(s, "busy", { at = vim.uv.hrtime() })
    st.report(s, "done", { at = vim.uv.hrtime() })
    out.done = st.get(s)
    _G.sent("partial", "two")
    out.second = st.get(s)
    return out
  ]])
  eq(got.first, "busy")
  eq(got.done, "idle")
  -- No busy of its own has started a turn: the send's busy still applies.
  eq(got.second, "busy")
end

T["send"]["an agent that reports done only, its hook off: a send leaves the status"] = function()
  start({ "done" })
  child.lua(SENT)
  local got = child.lua([[
    h.fake_agent({
      name = "off",
      script = "echo READY; exec cat",
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = { "done" } },
      hook_off = function(_, name)
        return name == "status" and "off" or nil
      end,
    })
    _G.sent("off", "a")
    local off = assert(require("duet.terminal").find("off", _G.s.root))
    return { off.hooks, require("duet.status").get(off), _G.events }
  ]])
  eq(got, {
    {},
    "running",
    { { "changed", "running" }, { "turn_started", "running", "send" } },
  })
end

T["send"]["a status that disagrees with the screen is logged at debug level; the send goes on"] = function()
  start()
  local got = child.lua([[
    local log = require("duet.log")
    local lines = {}
    local debug = log.debug
    log.debug = function(fmt, ...)
      table.insert(lines, fmt:format(...))
      return debug(fmt, ...)
    end
    _G.step("busy", false)
    assert(require("duet.send").send("hello"))
    assert(h.wait_for_text(_G.s.buf, "hello"))
    log.debug = debug
    return vim.tbl_filter(function(line)
      return line:find("status busy, screen ready=true", 1, true) ~= nil
    end, lines)
  ]])
  eq(#got, 1)
end

-- ask() ---------------------------------------------------------------------------------------

T["ask()"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

T["ask()"]["needs you while held, whatever the agent reports; back to the agent's status after"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local out = { _G.step("busy", false) }
    local release = st.ask(_G.s)
    out[#out + 1] = st.get(_G.s)
    -- The agent's reports go on underneath: its done and its idle do not end the mask.
    out[#out + 1] = _G.step("done", false)
    out[#out + 1] = _G.step("busy", false)
    release()
    out[#out + 1] = st.get(_G.s)
    -- Once only.
    release()
    out[#out + 1] = st.get(_G.s)
    return { out, _G.events, #_G.notes }
  ]])
  eq(got, {
    { "busy", "needs_you", "needs_you", "needs_you", "busy", "busy" },
    {
      { "turn_started", "busy", "agent" },
      { "changed", "busy" },
      { "changed", "needs_you" },
      { "turn_ended", "needs_you" },
      { "turn_started", "needs_you", "agent" },
      { "changed", "busy" },
    },
    0,
  })
end

T["ask()"]["notifies when the terminal is not in view; two holds end with the last"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    _G.s:hide()
    local one = st.ask(_G.s)
    local two = st.ask(_G.s)
    local held = st.get(_G.s)
    one()
    local after_one = st.get(_G.s)
    two()
    return {
      held,
      after_one,
      st.get(_G.s),
      vim.tbl_map(function(note)
        return note.msg
      end, _G.notes),
    }
  ]])
  eq(got, { "needs_you", "needs_you", "running", { "[duet] fake: needs your input" } })
end

T["ask()"]["an agent without the status capability needs you too"] = function()
  start()
  local got = child.lua([[
    local st = require("duet.status")
    local plain = assert(require("duet.terminal").open("plain"))
    assert(_G.wait(function()
      return st.get(plain) == "running"
    end))
    local release = st.ask(plain)
    local held = st.get(plain)
    release()
    return { held, st.get(plain) }
  ]])
  eq(got, { "needs_you", "running" })
end

return T
