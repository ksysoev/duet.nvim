-- Unit and integration tests of plan review (issue #24, duet.plan): the hook result and the plan
-- of a payload, through an adapter with formats of its own (issue #300; Claude's are tested in
-- tests/test_agents_claude.lua), and the built-in hook `plan_review` through the broker (submit
-- "hook:plan_review", then poll) in a child Neovim, with a fake agent (`cat`) in the terminal so
-- the hook comes from a real session. The hook bridge and the keys are covered by
-- tests/e2e/test_plan.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."

-- The JSON a deny or allow writes on stdout, decoded (Claude's format).
local function decision(kind, reason)
  return {
    hookSpecificOutput = { hookEventName = "PreToolUse", permissionDecision = kind, permissionDecisionReason = reason },
  }
end

-- An adapter of an agent with formats of its own (not Claude's): the payload is the plan (`{ text }`
-- or `{ path }`), and a decision is "<decision>: <reason>" on stdout.
local OTHER = {
  name = "other",
  read_plan = function(_, payload)
    if type(payload) ~= "table" then
      return nil, "plan: other: no plan"
    end
    return payload
  end,
  plan_decision = function(_, kind, reason)
    if not kind then
      return { exit_code = 0 }
    end
    return { exit_code = 0, stdout = kind .. ": " .. reason }
  end,
}

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

-- result(), deny(), approved(): in the agent's format ---------------------------------------

T["result()"] = MiniTest.new_set()

T["result()"]["is the adapter's plan_decision"] = function()
  local plan = require("duet.plan")
  eq(plan.result(OTHER, nil), { exit_code = 0 })
  eq(plan.result(OTHER, "deny", "fix step 2"), { exit_code = 0, stdout = "deny: fix step 2" })
  eq(plan.result(OTHER, "allow", "ok"), { exit_code = 0, stdout = "allow: ok" })
end

T["result()"]["no decision when the adapter fails"] = function()
  local broken = vim.tbl_extend("force", OTHER, {
    plan_decision = function()
      error("boom")
    end,
  })
  eq(require("duet.plan").result(broken, "deny", "x"), { exit_code = 0 })
end

T["deny()"] = MiniTest.new_set()

local deny_cases = {
  { name = "the review.header option, a blank line, the annotations", want = HEADER .. "\n\n## plan.md:2 ( )\nwhy?\n" },
  {
    name = "a custom header",
    config = { review = { header = "Revise:" } },
    want = "Revise:\n\n## plan.md:2 ( )\nwhy?\n",
  },
  { name = "no header", config = { review = { header = "" } }, want = "## plan.md:2 ( )\nwhy?\n" },
}

for _, case in ipairs(deny_cases) do
  T["deny()"][case.name] = function()
    require("duet.config").setup(case.config or {})
    local got = require("duet.plan").deny(OTHER, "## plan.md:2 ( )\nwhy?\n")
    eq(got, { exit_code = 0, stdout = "deny: " .. case.want })
  end
end

T["approved()"] = MiniTest.new_set()

T["approved()"]["no decision by default, an allow with plan.approve = 'allow'"] = function()
  local plan = require("duet.plan")
  eq(plan.approved(OTHER), { exit_code = 0 })
  require("duet.config").setup({ plan = { approve = "allow" } })
  eq(plan.approved(OTHER), { exit_code = 0, stdout = "allow: " .. plan.APPROVED })
end

T["approved()"]["gives the hook's payload to the adapter"] = function()
  local seen
  local agent = vim.tbl_extend("force", OTHER, {
    plan_decision = function(_, kind, reason, payload)
      seen = { kind, reason, payload }
      return { exit_code = 0 }
    end,
  })
  require("duet.config").setup({ plan = { approve = "allow" } })
  require("duet.plan").approved(agent, { tool_input = { plan = "x" } })
  eq(seen, { "allow", require("duet.plan").APPROVED, { tool_input = { plan = "x" } } })
end

-- plan_text() -------------------------------------------------------------------------------

T["plan_text()"] = MiniTest.new_set()

local plan_cases = {
  { name = "a text", payload = { text = "# Plan\n\n1. a\n" }, want = { "# Plan", "", "1. a" } },
  { name = "dos line ends", payload = { text = "# Plan\r\n1. a\r\n" }, want = { "# Plan", "1. a" } },
  { name = "a file, relative", payload = { path = "plan.md" }, want = { "# From file", "step" } },
  { name = "a file, absolute", payload = { path = "<root>/plan.md" }, want = { "# From file", "step" } },
  { name = "a missing file", payload = { path = "nope.md" }, err = "plan: no such file: <root>/nope.md" },
  { name = "the adapter's error", payload = vim.NIL, err = "plan: other: no plan" },
  {
    name = "neither a text nor a path",
    payload = { text = "" },
    err = "plan: other read_plan returned neither a text nor a path",
  },
}

for _, case in ipairs(plan_cases) do
  T["plan_text()"][case.name] = function()
    local root = h.tmp_dir()
    vim.fn.writefile({ "# From file", "step" }, root .. "/plan.md")
    local payload = case.payload
    if type(payload) == "table" and payload.path then
      payload = { path = (payload.path:gsub("<root>", root)) }
    end
    local lines, err = require("duet.plan").plan_text(OTHER, payload, root)
    if case.err then
      eq({ lines, err }, { nil, (case.err:gsub("<root>", root)) })
    else
      eq({ lines, err }, { case.want, nil })
    end
  end
end

-- The hook through the broker -----------------------------------------------------------

local child = h.new_child()

-- In the child: a project, a session of the fake agent (`_G.s`), `_G.hook(payload)`, which
-- submits the hook `plan_review` from that session and waits for its review to show the plan
-- or for the request to settle, and returns the request id, and `_G.poll_of(id)`.
local PRELUDE = [[
  local project, config = ...
  vim.fn.mkdir(project, "p")
  vim.fn.writefile({ "# Plan from a file", "1. step" }, project .. "/plan.md")
  vim.cmd.cd(project)
  -- Claude's payload and decision format, so the hook's results are Claude's.
  local claude = require("duet.agents.claude")
  -- It draws a line at start: an adapter without read_screen is ready once its output goes quiet.
  h.fake_agent({
    script = "echo READY; exec cat",
    read_plan = claude.read_plan,
    plan_decision = claude.plan_decision,
  })
  require("duet").setup(vim.tbl_deep_extend("force", { agent = "fake", review = { key_guard_ms = 0 } }, config))
  _G.s = assert(require("duet.terminal").open())
  local broker = require("duet.broker")
  -- A settled poll, kept: the broker gives a settled result once.
  _G.settled = {}
  _G.poll_of = function(id)
    if _G.settled[id] then
      return _G.settled[id]
    end
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
  _G.hook = function(payload, session_id)
    local before = require("duet.review.session").current()
    local id = assert(broker.submit(session_id or _G.s.id, "hook:plan_review", payload))
    local review
    assert(_G.wait(function()
      review = require("duet.review.session").current()
      if review ~= nil and review ~= before and review.view.shown ~= nil then
        return true
      end
      local poll = broker.poll(id)
      if poll.state ~= "pending" then
        _G.settled[id] = poll
        return true
      end
      return false
    end))
    return id
  end
  _G.review = function()
    return require("duet.review.session").current()
  end
]]

---Start the child with the prelude, `config` over the test's setup.
---@param config? table
local function start(config)
  child.setup()
  child.lua(PRELUDE, { child.home .. "/project", config or vim.empty_dict() })
end

T["hook"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

local PAYLOAD = {
  hook_event_name = "PreToolUse",
  tool_name = "ExitPlanMode",
  tool_input = { plan = "# Plan\n\n1. Read the config\n2. Parse it\n" },
}

T["hook"]["opens the plan; q with annotations denies with them, a clean q gives no decision, Q too"] = function()
  start()
  local got = child.lua(
    [[
    local payload = ...
    local out = {}
    local id = _G.hook(payload)
    local review = _G.review()
    local buf = vim.api.nvim_get_current_buf()
    out.buffer = { vim.api.nvim_buf_get_name(buf), vim.bo[buf].filetype, vim.api.nvim_buf_get_lines(buf, 0, -1, false) }
    out.header = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(review.view:header_window()), 0, -1, false)
    out.state = require("duet.review.waiting").state()
    assert(review.view.store:add({ file = "plan.md", side = " ", start_line = 4, text = "which parser?" }))
    review:submit()
    out.annotated = _G.poll_of(id)
    id = _G.hook(payload)
    _G.review():submit()
    out.clean = _G.poll_of(id)
    id = _G.hook(payload)
    _G.review():discard()
    out.discarded = _G.poll_of(id)
    id = _G.hook(payload)
    vim.cmd.tabclose()
    out.tab_closed = _G.poll_of(id)
    out.tabs = #vim.api.nvim_list_tabpages()
    return out
  ]],
    { PAYLOAD }
  )
  eq(got.buffer, { "duet://doc/plan.md", "markdown", { "# Plan", "", "1. Read the config", "2. Parse it" } })
  eq(vim.tbl_contains(got.header, require("duet.plan").HEADER), true)
  eq(got.state, { pending = { child.lua_get("_G.s.id") }, prompting = {} })
  eq(got.annotated.state, "done")
  eq(got.annotated.result.exit_code, 0)
  eq(vim.json.decode(got.annotated.result.stdout), decision("deny", HEADER .. "\n\n## plan.md:4 ( )\nwhich parser?\n"))
  eq(got.clean, { state = "done", result = { exit_code = 0 } })
  eq(got.discarded, { state = "done", result = { exit_code = 0 } })
  eq(got.tab_closed, { state = "done", result = { exit_code = 0 } })
  eq(got.tabs, 1)
end

T["hook"]["plan.approve = 'allow': a clean q allows; Q still gives no decision"] = function()
  start({ plan = { approve = "allow" } })
  local got = child.lua(
    [[
    local payload = ...
    local id = _G.hook(payload)
    _G.review():submit()
    local clean = _G.poll_of(id)
    id = _G.hook(payload)
    _G.review():discard()
    return { clean, _G.poll_of(id) }
  ]],
    { PAYLOAD }
  )
  eq(got[1].state, "done")
  -- Claude's allow echoes the tool's input: without it, Claude Code asks again.
  local want = decision("allow", "The user approved the plan in duet.")
  want.hookSpecificOutput.updatedInput = PAYLOAD.tool_input
  eq(vim.json.decode(got[1].result.stdout), want)
  eq(got[2], { state = "done", result = { exit_code = 0 } })
end

T["hook"]["the plan from planFilePath"] = function()
  start()
  local got = child.lua([[
    local id = _G.hook({ tool_input = { planFilePath = "plan.md" } })
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    _G.review():submit()
    return { lines, _G.poll_of(id) }
  ]])
  eq(got, { { "# Plan from a file", "1. step" }, { state = "done", result = { exit_code = 0 } } })
end

T["hook"]["no decision at once: no plan, an unknown session, a session that waits for a review"] = function()
  start()
  local got = child.lua(
    [[
    local payload = ...
    local out = {}
    out.no_plan = _G.poll_of(_G.hook({ tool_input = {} }))
    out.unknown = _G.poll_of(_G.hook(payload, "nope"))
    out.tabs = #vim.api.nvim_list_tabpages()
    local id = _G.hook(payload)
    -- The agent asks again while it waits (a second ExitPlanMode in parallel).
    out.busy = _G.poll_of(require("duet.broker").submit(_G.s.id, "hook:plan_review", payload))
    out.busy_notes = vim.tbl_map(function(n) return n.msg end, _G.notes)
    out.busy_tabs = #vim.api.nvim_list_tabpages()
    _G.review():submit()
    out.first = _G.poll_of(id)
    return out
  ]],
    { PAYLOAD }
  )
  local none = { state = "done", result = { exit_code = 0 } }
  eq({ got.no_plan, got.unknown, got.tabs }, { none, none, 1 })
  eq(got.busy, none)
  eq(got.busy_tabs, 2)
  local warned = vim.tbl_filter(function(msg)
    return msg:find("plan: a review is already open for this session", 1, true) ~= nil
  end, got.busy_notes)
  eq(#warned, 1)
  eq(got.first, none)
end

T["hook"]["no timeout of its own: plan.timeout set later does not end a running session's review"] = function()
  start()
  -- A setup() after the session started does not reach it: Claude's hook timeout is in the
  -- settings the session started with, and duet adds none when the plan comes.
  child.lua("require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))", {
    { plan = { timeout = 1 } },
  })
  local id = child.lua("return _G.hook(...)", { PAYLOAD })
  h.settle(1500)
  eq(child.lua_get("require('duet.broker').poll(...).state", { id }), "pending")
  eq(child.lua_get("require('duet.review.waiting').state().prompting"), {})
end

T["hook"]["the hook process gone (Claude's timeout): the review stays open, q sends a prompt"] = function()
  start()
  local got = child.lua(
    [[
    local payload = ...
    local id = _G.hook(payload)
    -- What the broker does once the hook bridge's channel closes.
    require("duet.broker").cancel(id, "bridge gone")
    assert(_G.wait(function()
      return #require("duet.review.waiting").state().prompting == 1
    end))
    return { require("duet.broker").poll(id), #vim.api.nvim_list_tabpages() }
  ]],
    { PAYLOAD }
  )
  eq(got[2], 2)
  eq(got[1].state ~= "pending", true)
end

T["hook"]["q right after the hook's bridge went, before the channel watch: a prompt, not lost"] = function()
  start()
  local got = child.lua(
    [[
    local payload = ...
    local broker = require("duet.broker")
    -- A channel that stands for the hook bridge's: open at submit, closed before q.
    local chan = vim.fn.jobstart({ "sleep", "30" })
    local before = require("duet.review.session").current()
    local id = assert(broker.submit(_G.s.id, "hook:plan_review", payload, { chan = chan }))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end))
    local review = _G.review()
    assert(review.view.store:add({ file = "plan.md", side = " ", start_line = 4, text = "which parser?" }))
    vim.fn.jobstop(chan)
    vim.fn.jobwait({ chan })
    -- Freed on a later turn of the event loop, as a bridge's socket is once it closes.
    assert(_G.wait(function()
      return next(vim.api.nvim_get_chan_info(chan)) == nil
    end, 1000))
    -- The watch (every second) has usually not seen it yet, so q finds the request still pending.
    -- Not asserted: a watch that ran in between gives the same outcome.
    review:submit()
    return { poll = broker.poll(id) }
  ]],
    { PAYLOAD }
  )
  -- Cancelled and dropped, not answered to a bridge that is gone.
  eq(got.poll.state, "error")
  eq(got.poll.result:find("unknown request", 1, true) ~= nil, true)
  -- The annotations went to the agent as a prompt.
  eq(child.lua_get("h.wait_for_text(_G.s.buf, 'which parser?')"), true)
end

T["hook"]["the next plan right after the hook's bridge went: its review opens, not skipped as busy"] = function()
  start()
  local got = child.lua(
    [[
    local payload = ...
    local broker = require("duet.broker")
    local chan = vim.fn.jobstart({ "sleep", "30" })
    local before = require("duet.review.session").current()
    local first = assert(broker.submit(_G.s.id, "hook:plan_review", payload, { chan = chan }))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end))
    local first_review = _G.review()
    vim.fn.jobstop(chan)
    vim.fn.jobwait({ chan })
    assert(_G.wait(function()
      return next(vim.api.nvim_get_chan_info(chan)) == nil
    end, 1000))
    -- Claude revised the plan and calls ExitPlanMode again, before the watch saw the old hook go.
    local second = _G.hook(payload)
    local out = { first = broker.poll(first), opened = _G.review() ~= first_review, second = broker.poll(second) }
    _G.review():submit()
    out.answered = _G.poll_of(second)
    return out
  ]],
    { PAYLOAD }
  )
  eq(got.first.state, "error")
  eq(got.opened, true)
  eq(got.second, { state = "pending" })
  eq(got.answered, { state = "done", result = { exit_code = 0 } })
end

T["hook"]["reads and answers in the format of the session's agent"] = function()
  start()
  local got = child.lua([[
    -- Another agent, with formats of its own: the plan is the payload, a decision a line of text.
    h.fake_agent({
      name = "other",
      script = "cat",
      capabilities = { mcp = false, plan_hook = true, system_prompt = false },
      read_plan = function(_, payload)
        return { text = payload.the_plan }
      end,
      plan_decision = function(_, kind, reason)
        return kind and { exit_code = 0, stdout = kind .. ": " .. reason } or { exit_code = 0 }
      end,
    })
    local other = assert(require("duet.terminal").open("other"))
    local id = _G.hook({ the_plan = "# Other plan" }, other.id)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert(_G.review().view.store:add({ file = "plan.md", side = " ", start_line = 1, text = "why?" }))
    _G.review():submit()
    return { lines, _G.poll_of(id) }
  ]])
  eq(got[1], { "# Other plan" })
  local reason = HEADER .. "\n\n## plan.md:1 ( )\nwhy?\n"
  eq(got[2], { state = "done", result = { exit_code = 0, stdout = "deny: " .. reason } })
end

T["hook"]["no decision and no review for an agent that cannot read a plan"] = function()
  start()
  local got = child.lua(
    [[
    -- An agent without plan_hook (so without read_plan) whose hook runs anyway.
    h.fake_agent({ name = "plain", script = "cat" })
    local plain = assert(require("duet.terminal").open("plain"))
    local poll = _G.poll_of(_G.hook(..., plain.id))
    return { poll, #vim.api.nvim_list_tabpages() }
  ]],
    { PAYLOAD }
  )
  eq(got, { { state = "done", result = { exit_code = 0 } }, 1 })
end

T["hook"]["is a built-in hook, not a tool"] = function()
  start()
  local names = child.lua_get("vim.tbl_map(function(t) return t.name end, require('duet.broker').list_tools())")
  eq(vim.tbl_contains(names, "plan_review"), false)
end

return T
