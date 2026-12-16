-- Acceptance tests of the GitHub Copilot CLI adapter (issue #462), its `cmd` pointed at the fake
-- agent through `agents.copilot.cmd`, as a user points it at their copilot: `:Duet` starts it with
-- `--additional-mcp-config @<run dir>/mcp.json`, `--plugin-dir <run dir>/plugin` and the system
-- prompt in an instructions directory of the run dir, and the bridge started from that config
-- answers `duet_ping`; the status hooks of the plugin's `hooks.json`, run as Copilot runs them,
-- change duet's agent status. The fake runs in its Copilot-like mode. #655: the adapter reads
-- Copilot's screen, so a send waits for its input box, not a dialog (the folder trust, a
-- permission request), and a busy or needs you no hook ends (Ctrl+C mid-turn, Esc on a
-- permission request: no hook runs) ends once the screen shows the idle box.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  hooks = {
    post_case = function()
      if current then
        local bridge = current
        current = nil
        bridge:assert_clean()
      end
    end,
  },
})

---Set duet up with copilot as the agent, its `cmd` the fake agent's in its Copilot-like mode,
---`env` over the fake's, and `config` over that.
---@param env? table<string, string>
---@param config? table
local function setup_copilot(env, config)
  local fake_env = {
    FAKE_AGENT_MODE = "copilot",
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
    FAKE_AGENT_PROMPTS = e.prompts_path(child),
    -- duet asks `copilot --version` before a session: the fake answers it as Copilot does.
    FAKE_AGENT_VERSION_LINE = "GitHub Copilot CLI 1.0.127.",
  }
  child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "copilot",
      agents = { copilot = { cmd = cmd, env = env } },
    }, config))
  ]],
    { vim.tbl_extend("force", fake_env, env or {}), config or vim.empty_dict() }
  )
end

---The value after `flag` in `args` (nil without it).
---@param args string[]
---@param flag string
---@return string|nil
local function after(args, flag)
  for i, arg in ipairs(args) do
    if arg == flag then
      return args[i + 1]
    end
  end
  return nil
end

---Start `:Duet` and give the session and the info the agent wrote.
---@return duet.e2e.Session session
---@return table info
local function open()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "copilot")
  return session, e.wait_for_info(child)
end

---@param path string
---@return integer
local function mode(path)
  return assert(vim.uv.fs_stat(path)).mode % 512
end

T["copilot gets --additional-mcp-config @<file> and --plugin-dir <dir> in the run dir; duet_ping answers pong"] = function()
  setup_copilot()
  local session, info = open()

  -- The MCP config: a file of the user's alone in the run dir.
  local config = assert(after(info.args, "--additional-mcp-config"))
  eq(config, "@" .. session.run_dir .. "/mcp.json")
  local path = config:sub(2)
  eq(mode(path), tonumber("600", 8))
  local server = vim.json.decode(table.concat(vim.fn.readfile(path), "\n")).mcpServers.duet
  eq({ server.type, server.tools }, { "local", { "*" } })
  eq(
    vim.list_extend({ server.command }, server.args),
    { child.lua_get("vim.v.progpath"), "-l", vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")) }
  )
  eq(server.timeout, child.lua_get([[require("duet.config").get().tool_timeout_ms]]))
  eq({ server.env.NVIM, server.env.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- The skills: a plugin in the run dir.
  local plugin = after(info.args, "--plugin-dir")
  eq(plugin, session.run_dir .. "/plugin")
  eq(vim.json.decode(table.concat(vim.fn.readfile(plugin .. "/plugin.json"), "\n")).name, "duet")
  local skill = vim.fn.readfile(plugin .. "/skills/explain/SKILL.md")
  eq({ skill[1], skill[2] }, { "---", 'name: "explain"' })
  eq(mode(plugin .. "/skills/explain/SKILL.md"), tonumber("600", 8))
  eq(vim.fn.isdirectory(plugin .. "/skills/review-pr"), 0)

  -- The system prompt: in an instructions directory of the run dir, named in the env.
  local dir = session.run_dir .. "/instructions"
  eq(info.env.COPILOT_CUSTOM_INSTRUCTIONS_DIRS, dir)
  local text = table.concat(vim.fn.readfile(dir .. "/.github/instructions/duet.instructions.md"), "\n")
  eq(text:find("open_file", 1, true) ~= nil, true)

  -- Start it as copilot does, with that environment, and call duet_ping.
  current = e.start_bridge(child, {
    command = vim.list_extend({ server.command }, server.args),
    address = server.env.NVIM,
    session = server.env.DUET_SESSION,
    env = server.env,
  })
  current:initialize()
  current:request(1, "tools/call", { name = "duet_ping", arguments = vim.empty_dict() })
  local result = current:wait_response(1).result
  eq(result.isError, false)
  eq(result.content[1].text, "pong (Neovim " .. child.lua_get("tostring(vim.version())") .. ")")
end

-- The agent status: the hooks of the plugin's hooks.json, run as Copilot runs them, report
-- busy, needs you, busy, done and idle, and give the session Copilot's session id.
T["copilot's plugin hooks report its status: busy, needs you, busy, done, idle"] = function()
  -- No screen check within the case: the fake shows an idle box, which would end the busy.
  setup_copilot(nil, { status = { screen_check_ms = 3600 * 1000 } })
  local session, info = open()
  local plugin = assert(after(info.args, "--plugin-dir"))
  eq(plugin, session.run_dir .. "/plugin")
  eq(mode(plugin .. "/hooks.json"), tonumber("600", 8))
  local plugin_dirs = vim.tbl_filter(function(word)
    return word == "--plugin-dir"
  end, info.args)
  eq(#plugin_dirs, 1)

  local function status()
    return child.lua_get([[require("duet").status({ icons = false })]])
  end
  local function wait_status(want)
    local got
    if not h.wait(function()
      got = status()
      return got == want
    end, e.TIMEOUT) then
      error(("the status is %q, not %q"):format(got, want), 2)
    end
  end
  local OK = { code = 0, stdout = "", stderr = "" }

  -- Hidden, so the turn's end stays done.
  e.cmd(child, "Duet close")
  eq(e.copilot_hook(child, "SessionStart", { source = "new" }), OK)
  wait_status("idle")
  eq(e.copilot_hook(child, "UserPromptSubmit", { prompt = "hi" }), OK)
  wait_status("busy")
  eq(e.session(child).conversation_id, "copilot-1")
  eq(
    e.copilot_hook(child, "Notification", {
      session_id = vim.NIL,
      sessionId = "copilot-1",
      notification_type = "permission_prompt",
      message = "Allow bash?",
    }),
    OK
  )
  wait_status("needs you")
  eq(e.copilot_hook(child, "PostToolUse", { tool_name = "bash" }), OK)
  wait_status("busy")
  -- A background agent's end says nothing of the main agent's turn.
  eq(e.copilot_hook(child, "Notification", { notification_type = "agent_completed" }), OK)
  eq(status(), "busy")
  eq(e.copilot_hook(child, "Stop", { stop_reason = "end_turn" }), OK)
  wait_status("done")
  e.cmd(child, "Duet open")
  wait_status("idle")
end

T["the user's COPILOT_CUSTOM_INSTRUCTIONS_DIRS in agents.copilot.env comes before duet's directory"] = function()
  setup_copilot({ COPILOT_CUSTOM_INSTRUCTIONS_DIRS = "/mine" })
  local session, info = open()
  eq(info.env.COPILOT_CUSTOM_INSTRUCTIONS_DIRS, "/mine," .. session.run_dir .. "/instructions")
end

-- In tmux, Copilot wraps its status escapes in tmux's passthrough, which Neovim's terminal shows
-- as text: the agent does not get the editor's TMUX and TMUX_PANE.
T["copilot started from a Neovim in tmux does not get TMUX nor TMUX_PANE"] = function()
  child.lua([[vim.env.TMUX = "/tmp/tmux-1/default,1,0"; vim.env.TMUX_PANE = "%1"]])
  setup_copilot()
  local _, info = open()
  eq({ info.env.TMUX, info.env.TMUX_PANE }, { nil, nil })
end

-- Plan review ------------------------------------------------------------------------------

local PLAN_HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local PLAN_LINES = { "# Plan", "", "1. Read the config", "2. Parse it", "3. Write the cache" }

---Set up copilot with plan review: its COPILOT_HOME (in agents.copilot.env) holds the plan of
---Copilot's session `copilot-1`, `session-state/copilot-1/plan.md`; `config` over the review's
---key guard off (the case types right after the review opens).
---@param config? table
---@param env? table<string, string>
local function setup_plan(config, env)
  local home = child.home .. "/copilot-home"
  vim.fn.mkdir(home .. "/session-state/copilot-1", "p")
  vim.fn.writefile(PLAN_LINES, home .. "/session-state/copilot-1/plan.md")
  setup_copilot(
    vim.tbl_extend("force", { COPILOT_HOME = home }, env or {}),
    vim.tbl_deep_extend("force", { review = { key_guard_ms = 0 } }, config or {})
  )
end

---The PreToolUse entries of the plugin's hooks.json that `:Duet` gave the agent.
---@return table[]|nil
local function pre_tool_use()
  local info = e.wait_for_info(child)
  local plugin = assert(after(info.args, "--plugin-dir"), "no --plugin-dir")
  return vim.json.decode(table.concat(vim.fn.readfile(plugin .. "/hooks.json"), "\n")).hooks.PreToolUse
end

---Run the plan hook as Copilot runs it: its `bash` with `sh -c`, the entry's `env`, Copilot's
---PascalCase PreToolUse input of `tool` (default exit_plan_mode) on stdin.
---@param tool? string
---@return duet.e2e.Bridge
local function run_plan_hook(tool)
  local entry = assert(assert(pre_tool_use(), "no PreToolUse hook")[1], "no PreToolUse entry")
  local payload = {
    hook_event_name = "PreToolUse",
    session_id = "copilot-1",
    timestamp = "2026-12-16T10:00:00.000Z",
    cwd = child.project,
    tool_name = tool or "exit_plan_mode",
    tool_input = { summary = table.concat(PLAN_LINES, "\n") },
  }
  return e.start_hook(child, nil, vim.json.encode(payload), { command = { "sh", "-c", entry.bash }, env = entry.env })
end

---The hook's exit code and stdout, decoded (nil when empty), once it has exited.
---@param hook duet.e2e.Bridge
---@return table
local function plan_outcome(hook)
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout ~= "" and vim.json.decode(hook.stdout) or nil }
end

---Wait until a review shows the plan; return its name and its lines.
---@return table
local function wait_plan_review()
  local got
  if
    not h.wait(function()
      got = child.lua([[
        local view = require("duet.review.ui").current()
        if not view or not view.shown then
          return vim.NIL
        end
        return { view.shown, vim.api.nvim_buf_get_lines(0, 0, -1, false) }
      ]])
      return got ~= vim.NIL
    end, e.TIMEOUT)
  then
    error("no review shows the plan", 2)
  end
  return got
end

T["copilot's plan hook: PreToolUse on exit_plan_mode, with plan.timeout"] = function()
  setup_plan({ plan = { timeout = 120 } })
  local session = open()
  local pre = assert(pre_tool_use(), "no PreToolUse hook")
  eq(#pre, 1)
  eq({ pre[1].type, pre[1].matcher, pre[1].timeoutSec }, { "command", "exit_plan_mode", 120 })
  eq(vim.endswith(pre[1].bash, "/bridge/hook.lua plan_review"), true)
  eq(pre[1].env.DUET_SESSION, session.id)
end

T["copilot's plan hook: none before 1.0.36, the status hooks stay"] = function()
  setup_plan(nil, { FAKE_AGENT_VERSION_LINE = "GitHub Copilot CLI 1.0.30." })
  open()
  eq(pre_tool_use(), nil)
  eq(e.copilot_hook(child, "Stop", { stop_reason = "end_turn" }).code, 0)
end

T["copilot's plan hook: the plan opens; q with a note denies with it in Copilot's format"] = function()
  setup_plan()
  open()
  local hook = run_plan_hook()
  local shown = wait_plan_review()
  eq(shown, { "plan.md", PLAN_LINES })
  eq(hook.code, nil)
  local before = child.lua_get("require('duet.review.ui').current().store:count()")
  e.type(child, "4G", "a", "which parser?", "<C-s>")
  if
    not h.wait(function()
      return child.lua_get("require('duet.review.ui').current().store:count()") > before
    end, e.TIMEOUT)
  then
    error("the annotation was not saved")
  end
  e.type(child, "q")
  eq(plan_outcome(hook), {
    code = 0,
    stdout = {
      permissionDecision = "deny",
      permissionDecisionReason = PLAN_HEADER .. "\n\n## plan.md:4 ( )\nwhich parser?\n",
    },
  })
  eq(e.prompts(child), {})
end

T["copilot's plan hook: with plan.approve = 'allow' a clean q allows; without it, no decision"] = function()
  setup_plan({ plan = { approve = "allow" } })
  open()
  local hook = run_plan_hook()
  wait_plan_review()
  e.type(child, "q")
  eq(plan_outcome(hook), {
    code = 0,
    stdout = {
      permissionDecision = "allow",
      permissionDecisionReason = child.lua_get("require('duet.plan').APPROVED"),
    },
  })

  setup_plan()
  hook = run_plan_hook()
  wait_plan_review()
  e.type(child, "q")
  eq(plan_outcome(hook), { code = 0 })
end

T["copilot's plan hook: another tool gives no decision and opens nothing"] = function()
  setup_plan()
  open()
  eq(plan_outcome(run_plan_hook("bash")), { code = 0 })
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(child.lua_get("require('duet.review.ui').current() == nil"), true)
end

-- #655 -------------------------------------------------------------------------------------

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

---The bytes duet writes to submit `text`: one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---The status of the current session, without its icon.
---@return string
local function status_now()
  return child.lua_get([[require("duet").status({ icons = false })]])
end

---Wait until the status is `want`; fail with the status shown.
---@param want string
local function wait_for_status(want)
  local got
  if not h.wait(function()
    got = status_now()
    return got == want
  end, e.TIMEOUT) then
    error(("the status is %q, not %q"):format(got, want), 2)
  end
end

---Record the turns duet.status emits in the child's `_G.turns`.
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

---Type `prompt` and Enter in the agent's terminal (in Terminal mode), wait for the fake's
---`event`, then report it through the hook UserPromptSubmit, as Copilot does.
---@param prompt string
---@param event string
local function prompt_agent(prompt, event)
  e.wait_for_mode(child, "t")
  e.type(child, prompt, "<CR>")
  e.wait_for_event(child, event)
  eq(e.copilot_hook(child, "UserPromptSubmit", { prompt = prompt }).code, 0)
  wait_for_status("busy")
end

---Wait until the status is idle within `ms` (two screen reads 2 s apart, the first up to 2 s
---after the change: 6 s, scaled on a slow runner).
---@param ms integer
local function wait_idle_within(ms)
  local got
  local idle = h.wait(function()
    got = status_now()
    return got == "idle"
  end, ms)
  eq({ got, idle }, { "idle", true })
end

-- Criterion 4
T["a send while copilot asks for a permission waits until the user answers it, then lands in the input box"] = function()
  setup_copilot({ FAKE_AGENT_ASK = "ask" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.cmd(child, "Duet send ask")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Do you want to run this command?")

  e.cmd(child, "Duet send hello")
  h.settle(300)
  eq(e.record(child), sent("ask"))
  eq(e.prompts(child), { "ask" })

  -- The user answers in the terminal; the send goes on.
  e.wait_for_mode(child, "t")
  e.type(child, "<CR>")
  e.wait_for_event(child, "dialog closed")
  eq(e.wait_for_prompts(child, 2), { "ask", "hello" })
  eq(e.record(child), sent("ask") .. "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(child), "paste dropped"), false)
  eq(e.notes(child), {})
end

-- Criterion 4
T["a send while copilot asks to trust the folder waits until the user answers it"] = function()
  setup_copilot({ FAKE_AGENT_DIALOG = "trust" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Confirm folder trust")
  e.wait_for_mode(child, "t")

  e.cmd(child, "Duet send hello")
  h.settle(300)
  eq(e.record(child), "")
  eq(e.prompts(child), {})

  e.type(child, "<CR>")
  e.wait_for_event(child, "dialog closed")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(child), "paste dropped"), false)
  eq(e.notes(child), {})
end

-- Copilot CLI's folder trust takes Esc for its `3. No (Esc)`: it declines, and Copilot exits.
T["Esc on copilot's folder trust declines it: copilot exits"] = function()
  setup_copilot({ FAKE_AGENT_DIALOG = "trust" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Confirm folder trust")
  e.wait_for_mode(child, "t")
  e.type(child, "<Esc>")
  e.wait_for_event(child, "trust declined")
  wait_for_status("exited")
  eq(vim.tbl_contains(e.events(child), "ready"), false)
end

-- Criterion 3: Ctrl+C mid-turn runs no Stop in Copilot CLI 1.0.125.
T["Ctrl+C while copilot works: idle within ~6 s, the turn ends, no notification; a send starts a turn after"] = function()
  setup_copilot({ FAKE_AGENT_WORK = "work" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  record_turns()
  prompt_agent("work", "working")
  e.wait_for_terminal(child, "Working ctrl+c interrupt")
  e.type(child, "<C-c>")
  e.wait_for_event(child, "interrupted")
  -- Hidden, a done would notify.
  e.cmd(child, "Duet close")
  wait_idle_within(6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
  eq(e.notes(child), {})
  -- The next prompt, sent through duet, starts a turn of its own.
  e.cmd(child, "Duet send next")
  eq(e.wait_for_prompts(child, 2), { "work", "next" })
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended", "turn_started" })
end

-- Criterion 3: Esc on a permission request runs no hook in Copilot CLI 1.0.125.
T["Esc on copilot's permission request ends its needs you as idle"] = function()
  setup_copilot({ FAKE_AGENT_ASK = "ask" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  record_turns()
  prompt_agent("ask", "dialog")
  eq(e.copilot_hook(child, "Notification", { notification_type = "permission_prompt" }).code, 0)
  wait_for_status("needs you")
  -- A read of the screen has seen the request since the needs you.
  local reported = child.lua_get("vim.uv.now()")
  h.wait(function()
    return (e.session(child).read_at or 0) > reported
  end, 6000)
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  wait_idle_within(6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

-- Copilot CLI 1.0.125 runs its Notification hook mid-turn, before it draws the permission
-- dialog: the reads right after the needs you still see the input box and the footer's
-- `Working`, and a later one sees the dialog.
T["Esc on copilot's permission request drawn after its needs you ends the needs you as idle"] = function()
  setup_copilot({ FAKE_AGENT_ASK = "ask", FAKE_AGENT_DIALOG_DELAY_MS = "500" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  record_turns()
  prompt_agent("ask", "submit")
  eq(e.copilot_hook(child, "Notification", { notification_type = "permission_prompt" }).code, 0)
  wait_for_status("needs you")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Do you want to run this command?")
  -- A read of the screen has seen the request since it showed.
  local shown = child.lua_get("vim.uv.now()")
  h.wait(function()
    return (e.session(child).read_at or 0) > shown
  end, 6000)
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  wait_idle_within(6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

return T
