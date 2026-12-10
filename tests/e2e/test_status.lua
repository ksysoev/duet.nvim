-- Acceptance tests of agent status (issue #446): `:Duet` starts Claude Code (the Claude-like fake)
-- with `--settings <run dir>/settings.json`, whose async hooks of UserPromptSubmit, Stop,
-- StopFailure (from Claude Code 2.1.78, as `--version` says: #478), Notification, SessionStart,
-- PostToolUse and PostToolUseFailure (from 2.1.119: #476) run duet's hook bridge `status`. The case is Claude: it runs the
-- command of the event's hook, as Claude runs it (`sh -c`, with the agent's environment), with
-- Claude's input on stdin. The status shows in `require("duet").status()`, in `:Duet info` and in
-- notifications; sends through duet start a turn. An agent without status events (the generic
-- fake) shows only lifecycle states. #479: an Esc (no hook runs) ends a busy or needs you that
-- Claude's screen no longer shows: the fake works after the prompt `work` (a spinner, `esc to
-- interrupt`) and asks a permission question after `ask`, until an Esc interrupts it.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local claude, child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_WORK = "work", FAKE_AGENT_ASK = "ask" } })
T["Claude Code"] = claude

---The status as `require("duet").status(opts)` gives it.
---@param opts? table
---@return string
local function status(opts)
  return child.lua("return require('duet').status(...)", { opts or vim.empty_dict() })
end

---Set duet up again over the set's options with `status.screen_check_ms = ms` (#479).
---@param ms integer
local function set_screen_check(ms)
  child.lua(
    [[
    local ms = ...
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { status = { screen_check_ms = ms } }))
  ]],
    { ms }
  )
end

---Hold a busy or needs you a hook reported while the fake shows an idle box (#479): no screen
---check runs within a case (`status.screen_check_ms` an hour), so a slow runner can't turn it
---idle between two steps. For the cases whose subject is not the screen check.
local function hold_status()
  set_screen_check(3600 * 1000)
end

---Wait until the status is `want`; fail with the status shown.
---@param want string
local function wait_status(want)
  local got
  if not h.wait(function()
    got = status({ icons = false })
    return got == want
  end, e.TIMEOUT) then
    error(("the status is %q, not %q"):format(got, want), 2)
  end
end

---The notifications shown so far, their text.
---@return string[]
local function notes()
  return vim.tbl_map(function(note)
    return note.msg
  end, e.notes(child))
end

---The hooks of the settings file `:Duet` gave the agent of `c` (`--settings`), by event.
---@param c? table the child (default the set's)
---@return table
local function settings_hooks(c)
  local args = e.wait_for_info(c or child).args
  local at = vim.fn.index(args, "--settings")
  assert(at >= 0, "no --settings")
  return vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks
end

---The entry of `event` in the settings file `:Duet` gave the agent (`--settings`).
---@param event string
---@return table
local function settings_entry(event)
  local hooks = settings_hooks()
  return assert(assert(hooks[event], "no hook of " .. event)[1], "no entry of " .. event)
end

---Run the agent's hook of `event` as Claude does: its command with `sh -c`, in the agent's
---environment (the editor's socket and the session, or `session`), Claude's input with
---`fields` on stdin. Waits until it has exited and returns its exit code, stdout and stderr.
---@param event string
---@param fields? table
---@param session? string
---@return table
local function run_hook(event, fields, session)
  local entry = settings_entry(event)
  eq(entry.hooks[1].async, true)
  local env = e.wait_for_info(child).env
  local payload = vim.tbl_extend("force", {
    session_id = "abc123",
    transcript_path = "/tmp/transcript.jsonl",
    cwd = child.project,
    hook_event_name = event,
  }, fields or {})
  local hook = e.start_hook(child, nil, vim.json.encode(payload), {
    command = { "sh", "-c", entry.hooks[1].command },
    env = { NVIM = env.NVIM, DUET_SESSION = session or env.DUET_SESSION },
  })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

local OK = { code = 0, stdout = "", stderr = "" }

-- Criterion 1, 3
claude["busy, done (notified once while hidden), idle once shown; needs you on a permission prompt"] = function()
  eq(status(), "")
  e.open_claude(child)
  hold_status()
  e.cmd(child, "Duet close")
  eq(run_hook("UserPromptSubmit", { prompt = "hi" }), OK)
  wait_status("busy")
  eq(status(), "󰚩 busy")
  eq(run_hook("Stop", { stop_hook_active = false }), OK)
  wait_status("done")
  -- Stop again (a second stop of one turn): no second notification.
  eq(run_hook("Stop", { stop_hook_active = false }), OK)
  eq(notes(), { "[duet] claude: done" })
  e.cmd(child, "Duet open")
  wait_status("idle")

  -- Shown in the current tab: no notification.
  eq(run_hook("UserPromptSubmit", { prompt = "again" }), OK)
  wait_status("busy")
  eq(
    run_hook("Notification", { notification_type = "permission_prompt", message = "Claude needs your permission" }),
    OK
  )
  wait_status("needs you")
  eq(run_hook("Stop", { stop_hook_active = false }), OK)
  wait_status("idle")
  eq(notes(), { "[duet] claude: done" })

  -- Hidden: needs you notifies.
  e.cmd(child, "Duet close")
  run_hook("UserPromptSubmit", { prompt = "three" })
  wait_status("busy")
  run_hook("Notification", { notification_type = "permission_prompt", message = "Claude needs your permission" })
  wait_status("needs you")
  eq(notes(), { "[duet] claude: done", "[duet] claude: needs your input" })
end

-- #534: a done is seen once the terminal is shown in the current tab and Neovim has focus. The
-- focus reports come from a terminal UI attached to the child (e.focus).
claude["a done shown while Neovim has no focus stays done and notifies; a FocusGained makes it idle"] = function()
  e.open_claude(child)
  hold_status()
  -- The first ready read's change (running) comes on a later turn: let it pass first.
  wait_status("running")
  child.lua([[
    _G.user_status = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetStatus",
      callback = function(args)
        table.insert(_G.user_status, args.data.status)
      end,
    })
  ]])
  eq(run_hook("UserPromptSubmit", { prompt = "hi" }), OK)
  wait_status("busy")
  e.focus(child, false)
  eq(run_hook("Stop", { stop_hook_active = false }), OK)
  wait_status("done")
  eq(notes(), { "[duet] claude: done" })
  eq(e.session(child).visible, true)
  e.focus(child, true)
  wait_status("idle")
  eq(child.lua_get("_G.user_status"), { "busy", "done", "idle" })
  eq(notes(), { "[duet] claude: done" })

  -- Not shown in the current tab: a FocusGained leaves the done.
  e.focus(child, false)
  eq(run_hook("UserPromptSubmit", { prompt = "again" }), OK)
  wait_status("busy")
  eq(run_hook("Stop", { stop_hook_active = false }), OK)
  wait_status("done")
  e.cmd(child, "Duet close")
  e.focus(child, true)
  h.settle(200)
  eq(status({ icons = false }), "done")
  e.cmd(child, "Duet open")
  wait_status("idle")
  eq(notes(), { "[duet] claude: done", "[duet] claude: done" })
end

-- Criterion 2, 7
claude["status() is empty without a session, the lifecycle before a report; :Duet info shows it"] = function()
  eq(status(), "")
  eq(status({ icons = false, highlight = true }), "")
  e.open_claude(child)
  local before = status({ icons = false })
  eq({ before, before == "starting" or before == "running" }, { before, true })
  run_hook("SessionStart", { source = "startup" })
  wait_status("idle")
  eq(status({ highlight = true }), "%#DuetStatusIdle#󰚩 idle%*")
  eq(child.lua("return { select(2, require('duet').status()) }"), { "DuetStatusIdle" })
  local lines = vim.split(child.cmd_capture("Duet info"), "\n")
  eq(lines[3], "status:  idle")
end

-- Criterion 6
claude["a hook of an unknown or a released session is ignored, without an error"] = function()
  e.open_claude(child)
  hold_status()
  run_hook("UserPromptSubmit", { prompt = "hi" })
  wait_status("busy")
  eq(run_hook("Stop", {}, "no-such-session"), OK)
  local old = e.session(child).id
  -- The status hook of this session runs before the agent stops.
  local entry_cmd = settings_entry("Stop").hooks[1].command
  local env = e.wait_for_info(child).env
  e.cmd(child, "Duet! close")
  h.wait(function()
    return status() == ""
  end, e.TIMEOUT)
  local hook = e.start_hook(child, nil, vim.json.encode({ hook_event_name = "Stop" }), {
    command = { "sh", "-c", entry_cmd },
    env = { NVIM = env.NVIM, DUET_SESSION = old },
  })
  eq({ hook:wait_exit(), hook.stdout, hook.stderr }, { 0, "", "" })
  eq(
    vim.tbl_filter(function(note)
      return note.level == vim.log.levels.ERROR or note.msg:find("status", 1, true) ~= nil
    end, e.notes(child)),
    {}
  )
end

-- Criterion 5
claude["a status that disagrees with the screen is logged at debug level; the send goes on"] = function()
  hold_status()
  child.lua("require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))", {
    { log_level = "debug" },
  })
  e.open_claude(child)
  run_hook("UserPromptSubmit", { prompt = "earlier" })
  wait_status("busy")
  e.cmd(child, "Duet send hello")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  local log = vim.fs.joinpath(child.lua_get("vim.fn.stdpath('log')"), "duet.log")
  local text = table.concat(vim.fn.readfile(log), "\n")
  eq(text:find("status busy, screen ready=true", 1, true) ~= nil, true)
end

-- Turn events
claude["a send starts a turn, the agent's prompt does not start a second; Stop ends it"] = function()
  e.open_claude(child)
  hold_status()
  -- Claude reports its start: from then on its turns follow its reports.
  run_hook("SessionStart", { source = "startup" })
  wait_status("idle")
  child.lua([[
    _G.turns = {}
    local st = require("duet.status")
    for _, event in ipairs({ "turn_started", "turn_ended" }) do
      st.on(event, function(data)
        table.insert(_G.turns, { event, data.source, data.agent })
      end)
    end
  ]])
  e.cmd(child, "Duet send hello")
  e.wait_for_prompts(child, 1)
  h.wait(function()
    return #child.lua_get("_G.turns") > 0
  end, e.TIMEOUT)
  run_hook("UserPromptSubmit", { prompt = "hello" })
  wait_status("busy")
  run_hook("Stop", {})
  wait_status("idle")
  eq(child.lua_get("_G.turns"), { { "turn_started", "send", "claude" }, { "turn_ended", vim.NIL, "claude" } })
end

-- #478: a turn an API error ends runs StopFailure instead of Stop.
---Give the version probe (`<fake> --version`, before the first session) the scaled time of a
---slow runner.
---@param c table the child
local function scale_version_probe(c)
  c.lua("require('duet.launch').VERSION_TIMEOUT_MS = ...", { h.timeout(1000) })
end

claude["StopFailure (an API error ended the turn) is done, notified while hidden"] = function()
  scale_version_probe(child)
  e.open_claude(child)
  hold_status()
  e.cmd(child, "Duet close")
  run_hook("UserPromptSubmit", { prompt = "hi" })
  wait_status("busy")
  eq(run_hook("StopFailure", { error = "rate_limit", last_assistant_message = "API Error: Rate limit reached" }), OK)
  wait_status("done")
  eq(notes(), { "[duet] claude: done" })
end

-- #476: no hook runs on the user's answer to a permission prompt; the granted tool's PostToolUse
-- (or PostToolUseFailure, when it failed) makes the agent busy again, before the turn ends.
for _, case in ipairs({
  { event = "PostToolUse", fields = { tool_response = { stdout = "ok", stderr = "" } } },
  { event = "PostToolUseFailure", fields = { error = "Command failed with exit code 1" } },
}) do
  claude["needs you, then busy after the granted tool's " .. case.event .. ", in the statusline"] = function()
    scale_version_probe(child)
    e.open_claude(child)
    hold_status()
    local hooks = settings_hooks()
    eq({ hooks.PostToolUse ~= nil, hooks.PostToolUseFailure ~= nil }, { true, true })
    run_hook("UserPromptSubmit", { prompt = "run it" })
    wait_status("busy")
    run_hook("Notification", { notification_type = "permission_prompt", message = "Claude needs your permission" })
    wait_status("needs you")
    local fields = vim.tbl_extend("force", { tool_name = "Bash", tool_input = { command = "true" } }, case.fields)
    eq(run_hook(case.event, fields), OK)
    wait_status("busy")
    eq(status(), "󰚩 busy")
    -- Busy inside the turn: the turn goes on, and Stop ends it.
    run_hook("Stop", { stop_hook_active = false })
    wait_status("idle")
  end
end

-- #476: each hook runs in a process of its own, and a PostToolUse hook that started before the
-- turn's Stop may reach duet after it: dropped (#477), so the done stays. The order the hook
-- bridges start in cannot be set from outside, so the case submits their requests as the bridge
-- does (`hook:status`, Claude's input, the bridge's start), with the starts in that order.
claude["a PostToolUse that started before the turn's Stop leaves done"] = function()
  e.open_claude(child)
  hold_status()
  e.cmd(child, "Duet close")
  local id = e.session(child).id
  ---@param event string
  ---@param started integer
  ---@return integer request
  local function submit(event, started)
    return child.lua(
      [[
      local id, event, started, cwd = ...
      local payload = { session_id = "abc123", transcript_path = "/tmp/t.jsonl", cwd = cwd, hook_event_name = event }
      if event == "PostToolUse" then
        payload.tool_name, payload.tool_input, payload.tool_response = "Bash", { command = "true" }, {}
      end
      return assert(require("duet.broker").submit(id, "hook:status", payload, { started = started }))
    ]],
      { id, event, started, child.project }
    )
  end
  submit("UserPromptSubmit", 100)
  wait_status("busy")
  submit("Stop", 300)
  wait_status("done")
  local late = submit("PostToolUse", 200)
  -- The late report was handled (its request settled, as the hook's always does) and dropped:
  -- done stays, notified once.
  local polled
  h.wait(function()
    polled = child.lua("return require('duet.broker').poll(...)", { late })
    return polled.state ~= "pending"
  end, e.TIMEOUT)
  eq(polled, { state = "done", result = { exit_code = 0 } })
  eq(status({ icons = false }), "done")
  eq(notes(), { "[duet] claude: done" })
end

-- #479 ----------------------------------------------------------------------------------------

---Record the turn events in the child's `_G.turns`.
local function record_turns()
  child.lua([[
    _G.turns = {}
    local st = require("duet.status")
    for _, event in ipairs({ "turn_started", "turn_ended" }) do
      st.on(event, function()
        table.insert(_G.turns, event)
      end)
    end
  ]])
end

---Type `prompt` and Enter in the agent's terminal (in Terminal mode), and wait for the fake's
---`event`; then report it through the hook UserPromptSubmit, as Claude does.
---@param prompt string
---@param event string
local function prompt_agent(prompt, event)
  e.wait_for_mode(child, "t")
  e.type(child, prompt, "<CR>")
  e.wait_for_event(child, event)
  run_hook("UserPromptSubmit", { prompt = prompt })
  wait_status("busy")
end

-- Criteria 1 and 4
claude["Esc while the agent works: idle within ~4 s, the turn ends, no notification; a new turn after"] = function()
  e.open_claude(child)
  record_turns()
  prompt_agent("work", "working")
  e.wait_for_terminal(child, "esc to interrupt")
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  -- Hidden, a done would notify.
  e.cmd(child, "Duet close")
  local got
  local idle = h.wait(function()
    got = status({ icons = false })
    return got == "idle"
  end, 6000)
  -- Two reads 2 s apart, the first up to 2 s after the Esc: within 6 s (scaled on a slow runner).
  eq({ got, idle }, { "idle", true })
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
  eq(notes(), {})
  -- The next prompt starts a turn of its own.
  e.cmd(child, "Duet open")
  prompt_agent("next", "submit")
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended", "turn_started" })
end

-- Criterion 2
claude["busy stays while the agent shows it works"] = function()
  e.open_claude(child)
  prompt_agent("work", "working")
  local before = e.session(child).read_at
  -- Past two reads of the screen.
  h.settle(5000)
  eq(e.session(child).read_at > before, true)
  eq(status({ icons = false }), "busy")
end

claude["status.screen_check_ms: the screen is read at that interval while busy"] = function()
  set_screen_check(200)
  e.open_claude(child)
  prompt_agent("work", "working")
  e.wait_for_terminal(child, "esc to interrupt")
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  -- Two reads 200 ms apart: well before the default's two reads 2 s apart.
  local got
  local idle = h.wait(function()
    got = status({ icons = false })
    return got == "idle"
  end, 1500)
  eq({ got, idle }, { "idle", true })
end

-- Criterion 3
claude["Esc on a permission question ends its needs you as idle"] = function()
  e.open_claude(child)
  record_turns()
  prompt_agent("ask", "dialog")
  run_hook("Notification", { notification_type = "permission_prompt", message = "Claude needs your permission" })
  wait_status("needs you")
  -- A read of the screen has seen the question since the needs you.
  local reported = child.lua_get("vim.uv.now()")
  h.wait(function()
    return (e.session(child).read_at or 0) > reported
  end, 6000)
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  local got
  local idle = h.wait(function()
    got = status({ icons = false })
    return got == "idle"
  end, 6000)
  eq({ got, idle }, { "idle", true })
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

claude["a needs you with no dialog stays"] = function()
  e.open_claude(child)
  run_hook("Notification", { notification_type = "agent_needs_input", message = "Claude is waiting for your input" })
  wait_status("needs you")
  -- Past two reads of the screen, which shows the box and no work.
  h.settle(5000)
  eq(status({ icons = false }), "needs you")
end

-- #478: before 2.1.78, Claude Code has no StopFailure, and before 2.1.101 a settings file with an
-- event it does not know is dropped whole (plan review with it).
local old, old_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_VERSION = "2.1.77" } })
T["Claude Code 2.1.77"] = old

old["its settings have no StopFailure, and the other hooks"] = function()
  scale_version_probe(old_child)
  e.open_claude(old_child)
  -- The version was read: left out for its version, not for want of one.
  local version = old_child.lua(
    "return require('duet.launch').agent_version(require('duet.agents').get('claude'), ...)",
    { e.session(old_child).root }
  )
  eq(version, "2.1.77 (Claude Code)")
  local hooks = settings_hooks(old_child)
  eq(hooks.StopFailure, nil)
  -- #476: no PostToolUseFailure before 2.1.119 either; PostToolUse with every version.
  eq(hooks.PostToolUseFailure, nil)
  eq({ hooks.Stop ~= nil, hooks.UserPromptSubmit ~= nil, hooks.PreToolUse ~= nil }, { true, true, true })
  eq(hooks.PostToolUse ~= nil, true)
end

-- Criterion 4 ---------------------------------------------------------------------------------
local generic, generic_child = e.new_set()
T["an agent without status events"] = generic

generic["shows the lifecycle: starting or running, then exited; a send starts a turn"] = function()
  local c = generic_child
  eq(c.lua_get("require('duet').status()"), "")
  e.open_agent(c, "hello")
  -- Running once duet has seen it ready, without a send (review round 2, finding 1).
  local got
  h.wait(function()
    got = c.lua_get("require('duet').status({ icons = false })")
    return got == "running"
  end, e.TIMEOUT)
  eq(got, "running")
  eq(vim.tbl_contains(e.events(c), "submit"), false)
  c.lua([[
    _G.turns = 0
    _G.changes = {}
    local st = require("duet.status")
    st.on("turn_started", function()
      _G.turns = _G.turns + 1
    end)
    st.on("changed", function(data)
      table.insert(_G.changes, data.status)
    end)
  ]])
  e.cmd(c, "Duet send one")
  e.wait_for_event(c, "submit")
  h.wait(function()
    return c.lua_get("_G.turns") == 1
  end, e.TIMEOUT)
  eq(c.lua_get("_G.turns"), 1)
  eq(c.lua_get("require('duet').status({ icons = false })"), "running")
  -- A failed exit keeps the terminal, and its session.
  e.cmd(c, "Duet send /exit 3")
  e.wait_for_agent_exit(c)
  eq(c.lua_get("require('duet').status({ icons = false })"), "exited")
  -- The lifecycle's changes are changes of the status (a statusline redraws on them).
  local changes = c.lua_get("_G.changes")
  eq(changes[#changes], "exited")
end

return T
