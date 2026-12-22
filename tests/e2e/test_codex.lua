-- Acceptance cases for the Codex adapter (lua/duet/agents/codex.lua, #29): duet driven from
-- :Duet through the real adapter, which reads the screens of the fake agent's Codex-like mode
-- (tests/e2e/fixtures/fake_agent.lua): Codex opened with `:Duet toggle codex` and given duet's
-- MCP server, a context send in Codex's reference format, and Codex beside Claude. Agent status
-- (#447): busy from a send, done once Codex runs duet's `notify` (the case runs it, as Codex does,
-- with the payload as its last argument), the thread id kept on the session, and no `notify` of
-- duet's next to the user's own. #484: a busy that no notify ends (an interrupt, a slash command)
-- ends as idle once Codex's screen shows no status row: the fake works after the prompt `work`
-- (`• Working (0s • esc to interrupt)` above the composer) until an Esc interrupts it.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"
local PROMPT = "\226\128\186 " -- `› `

---The bytes duet writes to submit `text`: one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---The value of the `-c` override `key` in `args`, or nil.
---@param args string[]
---@param key string
---@return string|nil
local function override(args, key)
  for i = 1, #args - 1 do
    if args[i] == "-c" and vim.startswith(args[i + 1], key .. "=") then
      return args[i + 1]:sub(#key + 2)
    end
  end
  return nil
end

---`s` as a TOML basic string, for a value with nothing to escape (a path, an id).
---@param s string
---@return string
local function quoted(s)
  return '"' .. s .. '"'
end

---Wait until the adapter reads `want` in the current session's composer.
---@param child table
---@param want string
local function wait_for_box(child, want)
  if not h.wait(function()
    return e.input_box(child) == want
  end, e.TIMEOUT) then
    eq(e.input_box(child), want)
  end
end

local T = MiniTest.new_set()

-- a. ---------------------------------------------------------------------------------------
local open, open_child = e.new_set({ codex = true, config = { agent = "claude", tool_timeout_ms = 90500 } })
T[":Duet toggle codex"] = open

open["opens Codex with duet's MCP server, the tool timeout and the instructions"] = function()
  local child = open_child
  -- An outer Codex session's variables, which the Codex duet starts must not inherit.
  child.lua([[vim.env.CODEX_THREAD_ID = "outer"; vim.env.CODEX_SANDBOX = "seatbelt"]])
  e.cmd(child, "Duet toggle codex")
  e.wait_for_event(child, "ready")
  e.wait_for_terminal(child, PROMPT .. "Ask Codex to do anything")
  eq(e.session(child).agent, "codex")
  eq(e.session(child).visible, true)
  wait_for_box(child, "")

  local info = e.wait_for_info(child)
  local args = info.args
  local progpath = child.lua_get("vim.v.progpath")
  local session = e.session(child)
  ---@cast session -nil
  eq(override(args, "mcp_servers.duet.command"), quoted(progpath))
  local bridge = vim.fn.fnamemodify("bridge/mcp.lua", ":p")
  eq(override(args, "mcp_servers.duet.args"), ("[%s, %s]"):format(quoted("-l"), quoted(bridge)))
  local env = override(args, "mcp_servers.duet.env") or ""
  eq(env:find(("DUET_SESSION = %s"):format(quoted(session.id)), 1, true) ~= nil, true)
  eq(env:find("NVIM = ", 1, true) ~= nil, true)
  -- The editor's variables the bridge needs, which Codex leaves out of its defaults.
  local env_vars = override(args, "mcp_servers.duet.env_vars") or ""
  for _, name in ipairs({
    "XDG_STATE_HOME",
    "XDG_CONFIG_HOME",
    "NVIM_APPNAME",
    "VIMRUNTIME",
    "NVIM_LOG_FILE",
    "DUET_RPC_TIMEOUT_MS",
  }) do
    eq({ name, env_vars:find(quoted(name), 1, true) ~= nil }, { name, true })
  end
  -- 90.5 s, in whole seconds rounded up.
  eq(override(args, "mcp_servers.duet.tool_timeout_sec"), "91")
  eq(override(args, "mcp_servers.duet.default_tools_approval_mode"), '"approve"')
  eq(override(args, "mcp_servers.duet.startup_timeout_sec"), "30")
  local instructions = override(args, "developer_instructions") or ""
  eq(instructions:find("open_file", 1, true) ~= nil, true)
  -- No file of its own: everything is on the command line.
  eq(vim.fn.glob(session.run_dir .. "/*", true, true), {})
  eq(info.env.CODEX_THREAD_ID, nil)
  eq(info.env.CODEX_SANDBOX, nil)
  eq(e.notes(child), {})

  -- Toggled again, it hides; the session keeps running.
  e.cmd(child, "Duet toggle codex")
  eq(e.session(child).visible, false)
  eq(e.job_running(child, session.job), true)
end

-- b. ---------------------------------------------------------------------------------------
local send, send_child = e.new_set({ codex = true })
T["a context send to Codex"] = send

send["reaches the composer and is submitted, with the reference in Codex's format"] = function()
  local child = send_child
  e.open_codex(child)
  e.edit(child, "a.lua", e.numbered(5))
  e.type(child, "3G")
  e.cmd(child, "Duet send Look at {this}")
  eq(e.wait_for_prompts(child, 1), { "Look at a.lua (line 3)" })
  e.wait_for_terminal(child, "• echo: Look at a.lua (line 3)")
  wait_for_box(child, "")
  eq(e.record(child), sent("Look at a.lua (line 3)"))
  eq(e.notes(child), {})
end

-- c. ---------------------------------------------------------------------------------------
local both, both_child = e.new_set({ claude = true, codex = true })
T["Claude and Codex side by side"] = both

---The running sessions of the project: their agents, sorted.
---@param child table
---@return string[]
local function running(child)
  return child.lua([[
    local names = {}
    for _, s in ipairs(require("duet.terminal").list()) do
      if s:is_running() then
        names[#names + 1] = s.agent.name
      end
    end
    table.sort(names)
    return names
  ]])
end

both["run at once in one project, and each takes its own sends"] = function()
  local child = both_child
  e.open_claude(child)
  e.open_codex(child, "codex")
  eq(running(child), { "claude", "codex" })
  eq(e.session(child).agent, "codex")

  -- Codex is shown: a send goes to it.
  e.cmd(child, "Duet send to codex")
  eq(e.wait_for_prompts(child, 1, nil, "codex"), { "to codex" })

  -- Codex hidden and Claude shown: a send goes to Claude.
  e.cmd(child, "Duet toggle codex")
  e.cmd(child, "Duet open claude")
  eq(e.session(child).agent, "claude")
  e.cmd(child, "Duet send to claude")
  eq(e.wait_for_prompts(child, 1), { "to claude" })

  -- Back to Codex: its own transcript, and its second prompt.
  e.cmd(child, "Duet toggle claude")
  e.cmd(child, "Duet toggle codex")
  eq(e.session(child).agent, "codex")
  e.wait_for_terminal(child, "• echo: to codex")
  e.cmd(child, "Duet send again codex")
  eq(e.wait_for_prompts(child, 2, nil, "codex"), { "to codex", "again codex" })
  eq(e.prompts(child), { "to claude" })
  eq(e.record(child, "codex"), sent("to codex") .. sent("again codex"))
  eq(running(child), { "claude", "codex" })
  eq(e.notes(child), {})
end

both["leave Codex's own files in a failed case's artifacts"] = function()
  local child = both_child
  e.open_claude(child)
  e.open_codex(child, "codex")
  e.cmd(child, "Duet send to codex")
  e.wait_for_prompts(child, 1, nil, "codex")
  local saved = vim.env.DUET_E2E_ARTIFACTS
  vim.env.DUET_E2E_ARTIFACTS = vim.fn.tempname()
  local ok, dir = pcall(e.dump, child, { desc = { "dump" }, exec = { fails = { "boom" } } })
  vim.env.DUET_E2E_ARTIFACTS = saved
  assert(ok, dir)
  local function read(name)
    local file = io.open(vim.fs.joinpath(dir, name), "rb")
    local text = file and file:read("*a")
    if file then
      file:close()
    end
    return text
  end
  eq(read("fake_agent.codex.record"), sent("to codex"))
  eq(read("fake_agent.codex.prompts"), '"to codex"\n')
  eq((read("fake_agent.codex.events") or ""):find("submit", 1, true) ~= nil, true)
  vim.fn.delete(dir, "rf")
end

-- A paste summary: Codex counts characters, not bytes. -------------------------------------
local paste, paste_child = e.new_set({ codex = true })
T["a long paste to Codex"] = paste

paste["is summarized past 1000 characters, not 1000 bytes"] = function()
  local child = paste_child
  e.open_codex(child)
  -- 600 characters, 1200 bytes: shown as typed.
  e.cmd(child, "Duet! send " .. ("é"):rep(600))
  e.wait_for_terminal(child, PROMPT .. ("é"):rep(50))
  eq(e.input_box(child):find("[Pasted Content", 1, true), nil)
  -- The user submits it (a submitting send would wait for an empty box).
  e.cmd(child, "Duet open")
  e.type(child, "<CR>")
  e.wait_for_prompts(child, 1)
  e.type(child, "<C-\\><C-N>")
  -- 1001 characters: a summary with that count.
  e.cmd(child, "Duet! send " .. ("é"):rep(1001))
  wait_for_box(child, "[Pasted Content 1001 chars]")
  -- A second one of that size, pending in the same draft: ` #2`, as Codex numbers it.
  e.cmd(child, "Duet! send " .. ("é"):rep(1001))
  wait_for_box(child, "[Pasted Content 1001 chars][Pasted Content 1001 chars] #2")
  eq(e.notes(child), {})
end

-- d. A send while Codex asks whether to trust the folder. -----------------------------------
local info_path = vim.fn.tempname()
local trust, trust_child =
  e.new_set({ codex = true, agent_env = { FAKE_AGENT_DIALOG = "trust", FAKE_AGENT_INFO = info_path } })
T["a send while Codex asks to trust the folder"] = trust

trust["waits for the answer, then lands in the composer"] = function()
  local child = trust_child
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, PROMPT .. "1. Trust and continue")
  e.wait_for_mode(child, "t")
  -- The set's agent_env wins over the fake's default paths.
  eq(vim.uv.fs_stat(info_path) ~= nil, true)
  vim.fn.delete(info_path)

  e.cmd(child, "Duet send hello")
  h.settle(300)
  eq(e.record(child), "")
  eq(e.prompts(child), {})

  -- The user answers in the terminal; the send goes on.
  e.type(child, "<CR>")
  e.wait_for_event(child, "dialog closed")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), "\r" .. sent("hello"))
  eq(e.notes(child), {})
end

-- e. Agent status through Codex's notify (#447). -------------------------------------------
local status_set, status_child = e.new_set({ codex = true, agent_env = { FAKE_AGENT_WORK = "work" } })
T["Codex's agent status"] = status_set

---The status as `require("duet").status({ icons = false })` gives it.
---@param child table
---@return string
local function status(child)
  return child.lua("return require('duet').status({ icons = false })")
end

---Wait until the status is `want`; fail with the status shown.
---@param child table
---@param want string
local function wait_status(child, want)
  local got
  if not h.wait(function()
    got = status(child)
    return got == want
  end, e.TIMEOUT) then
    error(("the status is %q, not %q"):format(got, want), 2)
  end
end

---A notification of Codex's at the end of a turn, of the thread `thread`.
---@param thread string
---@return table
local function turn_complete(thread)
  return {
    type = "agent-turn-complete",
    ["thread-id"] = thread,
    ["turn-id"] = "turn-1",
    cwd = "/work",
    client = "codex-tui",
    ["input-messages"] = { "hi" },
    ["last-assistant-message"] = "Done.",
  }
end

-- Criterion 1
status_set["busy from a send, done once Codex runs duet's notify"] = function()
  local child = status_child
  e.open_codex(child)
  -- The fake works on it: its status row keeps the busy until the notify.
  e.cmd(child, "Duet send work")
  e.wait_for_event(child, "working")
  wait_status(child, "busy")
  -- Hidden, the done is not seen: it stays done, and notifies.
  e.cmd(child, "Duet close")
  eq(e.codex_notify(child, turn_complete("T1")), 0)
  wait_status(child, "done")
  eq(
    vim.tbl_map(function(note)
      return note.msg
    end, e.notes(child)),
    { "[duet] codex: done" }
  )
  -- Shown, it is seen: idle.
  e.cmd(child, "Duet open")
  wait_status(child, "idle")
end

-- Criterion 2
status_set["Codex gets duet's notify"] = function()
  local child = status_child
  e.open_codex(child)
  local args = e.wait_for_info(child).args
  local hook = vim.fn.fnamemodify("bridge/hook.lua", ":p")
  eq(
    override(args, "notify"),
    ("[%s, %s, %s, %s]"):format(quoted(child.lua_get("vim.v.progpath")), quoted("-l"), quoted(hook), quoted("status"))
  )
end

local own, own_child = e.new_set({
  codex = true,
  agent_env = { FAKE_AGENT_WORK = "work", FAKE_AGENT_VERSION_LINE = "codex-cli 0.178.0" },
  config = { agents = { codex = { args = { "-c", 'notify=["/bin/true"]' } } } },
})
T["Codex with the user's own notify"] = own

-- #713: the user's notify runs instead of duet's, and duet's hooks report the status alone.
own["gets no notify of duet's but its hooks, which report the status; :checkhealth duet says so"] = function()
  local child = own_child
  e.open_codex(child)
  local args = e.wait_for_info(child).args
  local notifies = vim.tbl_filter(function(word)
    return vim.startswith(word, "notify=")
  end, args)
  eq(notifies, { 'notify=["/bin/true"]' })
  for _, event in ipairs({ "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt" }) do
    eq({ event, override(args, "hooks." .. event) ~= nil }, { event, true })
  end
  e.cmd(child, "Duet send work")
  e.wait_for_event(child, "working")
  local ok = { code = 0, stdout = "", stderr = "" }
  eq(e.codex_hook(child, "UserPromptSubmit", { turn_id = "t1", prompt = "work" }), ok)
  wait_status(child, "busy")
  -- Hidden, so the done is not seen at once (idle).
  e.cmd(child, "Duet close")
  eq(e.codex_hook(child, "Stop", { turn_id = "t1", stop_hook_active = false, last_assistant_message = "Done." }), ok)
  wait_status(child, "done")
  e.cmd(child, "checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(report:find("args set notify with -c: yours runs instead of duet's, so duet's Codex hooks", 1, true) ~= nil, true)
  eq(report:find("agent status is off", 1, true), nil)
end

-- Criterion 3
status_set["the session keeps the thread id of Codex's last notification"] = function()
  local child = status_child
  e.open_codex(child)
  eq(e.session(child).conversation_id, nil)
  eq(e.codex_notify(child, turn_complete("T1")), 0)
  h.wait(function()
    return e.session(child).conversation_id == "T1"
  end, e.TIMEOUT)
  eq(e.session(child).conversation_id, "T1")
  eq(e.codex_notify(child, turn_complete("T2")), 0)
  h.wait(function()
    return e.session(child).conversation_id == "T2"
  end, e.TIMEOUT)
  eq(e.session(child).conversation_id, "T2")
  eq(vim.tbl_contains(vim.split(child.cmd_capture("Duet info"), "\n"), "conv id: T2"), true)
end

-- #702: Codex's hooks -------------------------------------------------------------------------

local hooks_set, hooks_child = e.new_set({
  codex = true,
  agent_env = { FAKE_AGENT_WORK = "work", FAKE_AGENT_VERSION_LINE = "codex-cli 0.178.0" },
})
T["Codex's agent status through its hooks"] = hooks_set

---The messages of the child's notifications.
---@param child table
---@return string[]
local function messages(child)
  return vim.tbl_map(function(note)
    return note.msg
  end, e.notes(child))
end

---Run duet's hook of `event` as Codex does, for the turn `turn`; it exits 0 and prints nothing.
---@param child table
---@param event string
---@param turn string
---@param fields? table
local function hook(child, event, turn, fields)
  eq(e.codex_hook(child, event, vim.tbl_extend("force", { turn_id = turn }, fields or {})), {
    code = 0,
    stdout = "",
    stderr = "",
  })
end

-- Criterion 3
hooks_set["a prompt, a permission request, the turn's end and an interrupt: busy, needs you, done, idle"] = function()
  local child = hooks_child
  e.open_codex(child)
  -- The fake works on it: its status row keeps a busy, so the screen check ends none.
  e.cmd(child, "Duet send work")
  e.wait_for_event(child, "working")
  hook(child, "UserPromptSubmit", "t1", { prompt = "work" })
  wait_status(child, "busy")
  -- Hidden: a needs you and the done notify.
  e.cmd(child, "Duet close")
  hook(child, "PermissionRequest", "t1", { tool_name = "shell", tool_input = { command = { "ls" } } })
  wait_status(child, "needs you")
  hook(child, "PostToolUse", "t1", { tool_name = "shell", tool_input = {}, tool_response = "", tool_use_id = "c1" })
  wait_status(child, "busy")
  hook(child, "Stop", "t1", { stop_hook_active = false, last_assistant_message = "Done." })
  wait_status(child, "done")
  -- Codex's notify after its Stop hook, of the same turn: no second done.
  local done = vim.tbl_extend("force", turn_complete("019b-thread"), { ["turn-id"] = "t1" })
  eq(e.codex_notify(child, done), 0)
  h.settle(200)
  eq(status(child), "done")
  eq(messages(child), { "[duet] codex: needs your input", "[duet] codex: done" })
  eq(e.session(child).conversation_id, "019b-thread")
  -- Shown, it is seen; the next turn, interrupted (Esc): idle, with no notification.
  e.cmd(child, "Duet open")
  wait_status(child, "idle")
  hook(child, "UserPromptSubmit", "t2", { prompt = "more" })
  wait_status(child, "busy")
  hook(child, "Interrupt", "t2")
  wait_status(child, "idle")
  eq(#e.notes(child), 2)
end

-- Criteria 1 and 4
hooks_set["Codex gets duet's hooks, one per event, and :checkhealth duet says they are on"] = function()
  local child = hooks_child
  e.open_codex(child)
  local args = e.wait_for_info(child).args
  local command = ("%s -l %s status"):format(
    child.lua_get("vim.v.progpath"),
    vim.fn.fnamemodify("bridge/hook.lua", ":p")
  )
  -- UserPromptSubmit also runs the prompt hook, synchronous, after the status one (#801).
  local prompt = (", { hooks = [{ type = %s, command = %s, timeout = 5 }] }"):format(
    quoted("command"),
    vim.json.encode((command:gsub(" status$", " prompt_context")))
  )
  for _, event in ipairs({ "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt" }) do
    eq({ event, override(args, "hooks." .. event) }, {
      event,
      ("[{ hooks = [{ type = %s, command = %s, timeout = %d, async = true }] }%s]"):format(
        quoted("command"),
        vim.json.encode(command),
        -- Codex clamps an Interrupt hook's timeout to 3 s (and warns): duet gives it 3.
        event == "Interrupt" and 3 or 30,
        event == "UserPromptSubmit" and prompt or ""
      ),
    })
  end
  -- No session id in them (it is in the agent's env): Codex trusts them once.
  eq(e.wait_for_info(child).env.DUET_SESSION, e.session(child).id)
  for _, event in ipairs({ "UserPromptSubmit", "Stop" }) do
    eq((override(args, "hooks." .. event) or ""):find(e.session(child).id, 1, true), nil)
  end
  eq(override(args, "notify") ~= nil, true)
  e.cmd(child, "checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(report:find("busy, needs you, done and idle through duet's Codex hooks", 1, true) ~= nil, true)
  eq(report:find('answer "Trust all and continue"', 1, true) ~= nil, true)
end

local features_set, features_child = e.new_set({
  codex = true,
  agent_env = {
    FAKE_AGENT_VERSION_LINE = "codex-cli 0.178.0",
    FAKE_AGENT_FEATURES = "codex_hooks  removed  false\nhooks  stable  false",
  },
})
T["Codex whose configuration turns its hooks feature off"] = features_set

-- #711: `[features] hooks = false` in a Codex config file, as `codex features list` says it.
features_set[":checkhealth duet says the status is done only, through notify"] = function()
  local child = features_child
  e.cmd(child, "checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(
    report:find(
      "done only, through notify: duet's Codex hooks are off: Codex's configuration (its config files, or the -c, "
        .. "--enable or --disable of agents.codex.args) turns its hooks feature off",
      1,
      true
    ) ~= nil,
    true
  )
  eq(report:find("busy, needs you, done and idle through duet's Codex hooks", 1, true), nil)
  eq(report:find("cannot ask Codex whether its hooks feature is on", 1, true), nil)
end

local old_set, old_child = e.new_set({ codex = true, agent_env = { FAKE_AGENT_VERSION_LINE = "codex-cli 0.149.0" } })
T["Codex before 0.150.0"] = old_set

-- Criteria 1 and 4
old_set["gets no hooks: busy from a send, done from its notify; :checkhealth duet says so"] = function()
  local child = old_child
  e.open_codex(child)
  local args = e.wait_for_info(child).args
  local hooks = vim.tbl_filter(function(word)
    return vim.startswith(word, "hooks.")
  end, args)
  eq(hooks, {})
  e.cmd(child, "Duet close")
  e.cmd(child, "Duet send hello")
  wait_status(child, "busy")
  eq(e.codex_notify(child, turn_complete("T1")), 0)
  wait_status(child, "done")
  e.cmd(child, "checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq(report:find("duet's hooks need Codex 0.150.0 or later", 1, true) ~= nil, true)
end

-- #484 ----------------------------------------------------------------------------------------

---Record the turn events in the child's `_G.turns`.
---@param child table
local function record_turns(child)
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

---Wait until the status is idle, within `ms` (scaled on a slow runner); fail with the status.
---@param child table
---@param ms integer
local function wait_idle(child, ms)
  local got
  local idle = h.wait(function()
    got = status(child)
    return got == "idle"
  end, ms)
  eq({ got, idle }, { "idle", true })
end

---Run `:Duet send <text>` with Codex hidden, wait for its busy, then for the idle the screen
---check gives once the composer shows no status row: two reads 2 s apart, the first up to 2 s
---after the send, so within 6 s. The turn ends, and no notification comes (hidden, a done
---would notify).
---@param child table
---@param text string
local function send_ends_idle(child, text)
  e.open_codex(child)
  record_turns(child)
  e.cmd(child, "Duet close")
  e.cmd(child, "Duet send " .. text)
  eq(e.wait_for_prompts(child, 1), { text })
  wait_status(child, "busy")
  wait_idle(child, 6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
  eq(e.notes(child), {})
end

-- Criterion 2
status_set["a send's busy with no Working row on screen ends as idle within ~4 s, no notification"] = function()
  send_ends_idle(status_child, "hello")
end

-- Criterion 3: the fake runs no slash command; it takes `/ps` in as Codex takes in a command
-- that starts no turn and opens no view: no status row, no notify.
status_set["a slash command (/ps) sent through duet ends as idle the same way"] = function()
  send_ends_idle(status_child, "/ps")
end

-- Criterion 2
status_set["busy stays while the Working row shows; an Esc ends it as idle"] = function()
  local child = status_child
  -- Reads 200 ms apart: many reads while it works, before the Esc.
  child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { status = { screen_check_ms = 200 } }))
  ]])
  e.open_codex(child)
  record_turns(child)
  e.cmd(child, "Duet send work")
  e.wait_for_event(child, "working")
  e.wait_for_terminal(child, "esc to interrupt")
  wait_status(child, "busy")
  local before = e.session(child).read_at
  h.settle(1500)
  eq(e.session(child).read_at > before, true)
  eq(status(child), "busy")
  e.wait_for_mode(child, "t")
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  e.wait_for_terminal(child, "Conversation interrupted")
  wait_idle(child, 1500)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

-- #503 ----------------------------------------------------------------------------------------

-- Codex's desktop notification at a turn's end; longer than a row, as a reply often is: wrapped
-- for tmux, its text would reach the first column below the composer.
local NOTIFICATION = ("Agent turn complete. "):rep(8)
local tmux_set, tmux_child = e.new_set({ codex = true, agent_env = { FAKE_AGENT_OSC9 = NOTIFICATION } })
T["Codex started from a Neovim in tmux"] = tmux_set

tmux_set["gets no tmux variables, so its turn-end notification leaves the composer clean"] = function()
  local child = tmux_child
  child.lua([[
    vim.env.TMUX = "/tmp/tmux-1/default,1,0"
    vim.env.TMUX_PANE = "%1"
  ]])
  e.open_codex(child)

  e.cmd(child, "Duet send first")
  e.wait_for_terminal(child, "• echo: first")
  -- The notification is written, after the reply, unwrapped (wrapped: `notified tmux`).
  e.wait_for_event(child, "notified")
  wait_for_box(child, "")
  eq(table.concat(e.terminal_lines(child), "\n"):find("9;Agent", 1, true), nil)

  e.cmd(child, "Duet send second")
  eq(e.wait_for_prompts(child, 2), { "first", "second" })
  eq(e.notes(child), {})
  local info = e.wait_for_info(child)
  eq({ info.env.TMUX, info.env.TMUX_PANE }, { nil, nil })
  e.wait_for_event(child, "notified", 2)
  eq(
    vim.tbl_filter(function(event)
      return vim.startswith(event, "notified")
    end, e.events(child)),
    { "notified", "notified" }
  )
end

return T
