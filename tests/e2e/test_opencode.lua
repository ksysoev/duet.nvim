-- Acceptance tests of the opencode adapter (issue #461), its `cmd` pointed at the fake agent in
-- its opencode-like mode through `agents.opencode.cmd`, as a user points it at their opencode:
-- `:Duet` starts it with duet's MCP server and system prompt in OPENCODE_CONFIG_CONTENT, the
-- user's own value merged in, and the bridge started from that config answers `duet_ping`.
-- #648: the adapter reads opencode's screen, so a send waits for the input box, not a dialog
-- (What's new, a permission request), and two quick sends arrive as two prompts.
-- #699: duet's skills, their dir in the config's `skills` in the shape of the version the fake
-- prints for `--version` (FAKE_AGENT_VERSION_LINE): v1 `{ paths }`, v2 a list; one it cannot read
-- gets none, and its MCP prompt `explain` stays listed.
-- #700: opencode v1's status, through duet's plugin in the run dir, named in the config's
-- `plugin`: its hook command, run with opencode's events, moves the status.
-- #701: opencode v2's status, through duet's plugin dir in the run dir, named in the config's
-- `plugins`, the same way; v2 runs with --standalone.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

---The bytes duet writes to submit `text`: one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---@type duet.e2e.Bridge|nil
local current

local T = MiniTest.new_set()

local config_set, child = e.new_set({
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
T["its config"] = config_set

---Set duet up with opencode as the agent, its `cmd` the fake agent's, and `env` over the fake's;
---`config` over duet's.
---@param env? table<string, string>
---@param config? table
local function setup_opencode(env, config)
  local fake_env = {
    FAKE_AGENT_MODE = "opencode",
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
    -- `--version`, which duet asks before the session starts, prints opencode v1's.
    FAKE_AGENT_VERSION_LINE = "1.19.6",
  }
  child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "opencode",
      agents = { opencode = { cmd = cmd, env = env } },
    }, config))
  ]],
    { vim.tbl_extend("force", fake_env, env or {}), config or vim.empty_dict() }
  )
end

---Start `:Duet` and give the session and the OPENCODE_CONFIG_CONTENT its agent got, decoded.
---@return duet.e2e.Session session
---@return table config
local function open()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "opencode")
  local info = e.wait_for_info(child)
  local value = info.env.OPENCODE_CONFIG_CONTENT
  assert(type(value) == "string", "the agent got no OPENCODE_CONFIG_CONTENT")
  return session, vim.json.decode(value)
end

config_set["opencode gets duet's MCP server and system prompt in OPENCODE_CONFIG_CONTENT; duet_ping answers pong"] = function()
  setup_opencode()
  local session, config = open()

  -- The system prompt: a file of the user's alone in the run dir, named in instructions.
  local prompt = session.run_dir .. "/system-prompt.md"
  eq(config.instructions, { prompt })
  eq(vim.uv.fs_stat(prompt).mode % 512, tonumber("600", 8))
  local text = table.concat(vim.fn.readfile(prompt), "\n")
  eq(text:find("open_file", 1, true) ~= nil, true)

  -- The MCP server: duet's bridge, run by the editor's Neovim, with its socket and the session.
  local server = config.mcp.duet
  eq({ server.type, server.enabled }, { "local", true })
  eq(server.command, {
    child.lua_get("vim.v.progpath"),
    "-l",
    vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")),
  })
  eq(server.timeout, child.lua_get([[require("duet.config").get().tool_timeout_ms]]))
  eq({ server.environment.NVIM, server.environment.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- Start it as opencode does, with that environment, and call duet_ping.
  current = e.start_bridge(child, {
    command = server.command,
    address = server.environment.NVIM,
    session = server.environment.DUET_SESSION,
    env = server.environment,
  })
  current:initialize()
  current:request(1, "tools/call", { name = "duet_ping", arguments = vim.empty_dict() })
  local result = current:wait_response(1).result
  eq(result.isError, false)
  eq(result.content[1].text, "pong (Neovim " .. child.lua_get("tostring(vim.version())") .. ")")
end

---Check the session's skill `explain`: its SKILL.md in the run dir's skills dir, mode 0600.
---@param session duet.e2e.Session
local function check_skill_file(session)
  local path = session.run_dir .. "/skills/explain/SKILL.md"
  local skill = vim.fn.readfile(path)
  eq({ skill[1], skill[2] }, { "---", 'name: "explain"' })
  eq(assert(vim.uv.fs_stat(path)).mode % 512, tonumber("600", 8))
end

config_set["opencode v1 gets duet's skills in skills.paths"] = function()
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "1.19.6" })
  local session, config = open()
  eq(config.skills, { paths = { session.run_dir .. "/skills" } })
  check_skill_file(session)
end

config_set["opencode v2 gets duet's skills in a list"] = function()
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "opencode v2.5.1" })
  local session, config = open()
  eq(config.skills, { session.run_dir .. "/skills" })
  check_skill_file(session)
end

---The prompt names `prompts/list` gives through the bridge started from the session's config,
---as opencode starts it.
---@param config table the session's OPENCODE_CONFIG_CONTENT, decoded
---@return string[]
local function listed_prompts(config)
  local server = config.mcp.duet
  current = e.start_bridge(child, {
    command = server.command,
    address = server.environment.NVIM,
    session = server.environment.DUET_SESSION,
    env = server.environment,
  })
  current:initialize()
  current:request(1, "prompts/list")
  return vim.tbl_map(function(prompt)
    return prompt.name
  end, current:wait_response(1).result.prompts)
end

config_set["opencode v1 has explain as a skill: prompts/list leaves the prompt out"] = function()
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "1.19.6" })
  local _, config = open()
  eq(listed_prompts(config), { "review" })
end

config_set["an opencode whose version duet cannot read gets no skills: prompts/list lists explain"] = function()
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "garbage" })
  local session, config = open()
  eq(config.skills, nil)
  eq(vim.fn.isdirectory(session.run_dir .. "/skills"), 0)
  eq(listed_prompts(config), { "explain", "review" })
end

config_set["the user's skills in agents.opencode.env are merged with duet's"] = function()
  setup_opencode({
    FAKE_AGENT_VERSION_LINE = "1.19.6",
    OPENCODE_CONFIG_CONTENT = vim.json.encode({ skills = { "/my/skills", "https://example.invalid/skills" } }),
  })
  local session, config = open()
  eq(
    config.skills,
    { paths = { "/my/skills", session.run_dir .. "/skills" }, urls = { "https://example.invalid/skills" } }
  )
end

config_set["the user's OPENCODE_CONFIG_CONTENT in agents.opencode.env is merged with duet's"] = function()
  setup_opencode({
    OPENCODE_CONFIG_CONTENT = vim.json.encode({
      model = "provider/model",
      instructions = "mine.md",
      mcp = { other = { type = "remote", url = "https://example.invalid/mcp" } },
    }),
  })
  local session, config = open()
  eq(config.model, "provider/model")
  eq(config.instructions, { "mine.md", session.run_dir .. "/system-prompt.md" })
  eq(config.mcp.other, { type = "remote", url = "https://example.invalid/mcp" })
  eq(config.mcp.duet.environment.DUET_SESSION, session.id)
end

config_set["a user OPENCODE_CONFIG_CONTENT duet cannot merge stops the start, with why"] = function()
  setup_opencode({ OPENCODE_CONFIG_CONTENT = '{"model": "x" // mine\n}' })
  e.cmd(child, "Duet")
  eq(e.session(child), nil)
  local found = false
  for _, note in ipairs(e.notes(child)) do
    if note.msg:find("OPENCODE_CONFIG_CONTENT is not valid JSON", 1, true) then
      found = true
    end
  end
  eq(found, true)
end

-- #700 ----------------------------------------------------------------------------------------
-- The status of opencode v1: duet's plugin, named in the config's `plugin`, runs the hook
-- `status` with each event on stdin, as opencode 1.19.6 gives it the events.

---Run the status hook as duet's plugin runs it: its command (the one the plugin file holds),
---in the agent's environment, `payload` (an opencode event) on stdin. Waits until it has exited.
---@param command string[]
---@param env table<string, string> the agent's environment
---@param payload table
---@return { code: integer, stdout: string, stderr: string }
local function plugin_hook(command, env, payload)
  local hook = e.start_hook(child, nil, vim.json.encode(payload), {
    command = command,
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

config_set["opencode v1's plugin reports its status: idle, busy, needs you, busy, done"] = function()
  -- No screen check within the case: the fake shows an idle box, which would end the busy.
  setup_opencode(nil, { status = { screen_check_ms = 3600 * 1000 } })
  local session, config = open()
  local info = e.wait_for_info(child)
  local path = session.run_dir .. "/plugin/duet-nvim-status.js"
  eq(config.plugin, { vim.uri_from_fname(path) })
  eq(assert(vim.uv.fs_stat(path)).mode % 512, tonumber("600", 8))
  eq(vim.uv.fs_stat(session.run_dir .. "/plugin/package.json"), nil)
  local source = table.concat(vim.fn.readfile(path), "\n")
  local line = assert(source:match("\nconst command = (%b[]);\n"), "no command in the plugin")
  local command = vim.json.decode(line)
  -- The hook command duet.launch gives the session: the hook bridge, hook `status`.
  eq({ command[2], command[#command] }, { "-l", "status" })
  e.wait_for_event(child, "ready")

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
  local SES = "ses_d82aac84dffetcrxU53hrP8uNt"
  local function session_status(kind)
    return { id = "evt_1", type = "session.status", properties = { sessionID = SES, status = { type = kind } } }
  end

  -- What the plugin sends once opencode loads it.
  eq(plugin_hook(command, info.env, { type = "duet.started", properties = vim.empty_dict() }), OK)
  wait_status("idle")
  -- Hidden, so the turn's end stays done.
  e.cmd(child, "Duet close")
  eq(plugin_hook(command, info.env, session_status("busy")), OK)
  wait_status("busy")
  eq(e.session(child).conversation_id, SES)
  eq(
    plugin_hook(command, info.env, {
      id = "evt_2",
      type = "permission.asked",
      properties = { id = "per_1", sessionID = SES, permission = "bash", patterns = { "touch x.txt" } },
    }),
    OK
  )
  wait_status("needs you")
  eq(
    plugin_hook(command, info.env, {
      id = "evt_3",
      type = "permission.replied",
      properties = { sessionID = SES, requestID = "per_1", reply = "once" },
    }),
    OK
  )
  wait_status("busy")
  eq(plugin_hook(command, info.env, session_status("idle")), OK)
  wait_status("done")
end

config_set["opencode v1 before 1.1.1 gets no status plugin"] = function()
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "1.0.100" })
  local session, config = open()
  eq({ config.plugin, config.plugins }, { nil, nil })
  eq(vim.uv.fs_stat(session.run_dir .. "/plugin"), nil)
  eq(vim.uv.fs_stat(session.run_dir .. "/plugins"), nil)
  -- Only v2 runs with --standalone.
  eq(vim.list_contains(e.wait_for_info(child).args, "--standalone"), false)
end

-- #701 ----------------------------------------------------------------------------------------
-- The status of opencode v2: duet's plugin dir, named in the config's `plugins`, runs the hook
-- `status` with each event on stdin, as opencode 2.5.1 gives its plugin the events; v2 runs with
-- --standalone, so its private server takes duet's config.

config_set["opencode v2's plugin reports its status: idle, busy, needs you, busy, done"] = function()
  -- No screen check within the case: the fake shows an idle box, which would end the busy.
  setup_opencode({ FAKE_AGENT_VERSION_LINE = "opencode v2.5.1" }, { status = { screen_check_ms = 3600 * 1000 } })
  local session, config = open()
  local info = e.wait_for_info(child)
  eq(info.args[1], "--standalone")
  local dir = session.run_dir .. "/plugins/duet-nvim-status"
  eq(config.plugins, { dir })
  eq(config.plugin, nil)
  local path = dir .. "/index.js"
  eq(assert(vim.uv.fs_stat(path)).mode % 512, tonumber("600", 8))
  eq(vim.uv.fs_stat(dir .. "/package.json"), nil)
  local source = table.concat(vim.fn.readfile(path), "\n")
  local line = assert(source:match("\nconst command = (%b[]);\n"), "no command in the plugin")
  local command = vim.json.decode(line)
  eq({ command[2], command[#command] }, { "-l", "status" })
  e.wait_for_event(child, "ready")

  local function wait_status(want)
    local got
    if
      not h.wait(function()
        got = child.lua_get([[require("duet").status({ icons = false })]])
        return got == want
      end, e.TIMEOUT)
    then
      error(("the status is %q, not %q"):format(got, want), 2)
    end
  end
  local OK = { code = 0, stdout = "", stderr = "" }
  local SES = "ses_d8232926affemSVfLbNaiZdBjZ"
  local function execution(what)
    return { id = "evt_" .. what, type = "session.execution." .. what, data = { sessionID = SES } }
  end

  -- What the plugin sends once opencode loads it.
  eq(plugin_hook(command, info.env, { type = "duet.started", data = vim.empty_dict() }), OK)
  wait_status("idle")
  -- Hidden, so the turn's end stays done.
  e.cmd(child, "Duet close")
  eq(plugin_hook(command, info.env, execution("started")), OK)
  wait_status("busy")
  eq(e.session(child).conversation_id, SES)
  eq(
    plugin_hook(command, info.env, {
      id = "evt_2",
      type = "permission.asked",
      data = { id = "per_1", sessionID = SES, action = "shell", resources = { "echo duet-probe" } },
    }),
    OK
  )
  wait_status("needs you")
  eq(
    plugin_hook(command, info.env, {
      id = "evt_3",
      type = "permission.replied",
      data = { sessionID = SES, requestID = "per_1", reply = "once" },
    }),
    OK
  )
  wait_status("busy")
  eq(plugin_hook(command, info.env, execution("succeeded")), OK)
  wait_status("done")
end

local PLACEHOLDER = 'Ask anything… "Fix broken tests"'

---Wait until the adapter reads `want` in the current session's input box.
---@param c table child
---@param want string
local function wait_for_box(c, want)
  if not h.wait(function()
    return e.input_box(c) == want
  end, e.TIMEOUT) then
    eq(e.input_box(c), want)
  end
end

-- #648 -------------------------------------------------------------------------------------
-- The fake takes a paste in late (FAKE_AGENT_PASTE_DELAY_MS) and drops an Enter that comes
-- before: without reading the box, duet's Enter would come too soon, and the second paste join
-- the first.
local send, send_child = e.new_set({ opencode = true, agent_env = { FAKE_AGENT_PASTE_DELAY_MS = "300" } })
T["a send to opencode"] = send

send["reaches the input box and is submitted; two quick sends arrive as two prompts"] = function()
  local c = send_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  -- The placeholder reads as an empty box.
  e.wait_for_terminal(c, PLACEHOLDER)
  wait_for_box(c, "")
  e.cmd(c, "Duet send hello")
  eq(e.wait_for_prompts(c, 1), { "hello" })
  e.wait_for_terminal(c, "echo: hello")
  -- In a session, the box is blank: the placeholder is the home screen's.
  wait_for_box(c, "")

  c.lua("vim.cmd('Duet send one'); vim.cmd('Duet send two')")
  eq(e.wait_for_prompts(c, 3), { "hello", "one", "two" })
  eq(e.record(c), sent("hello") .. sent("one") .. sent("two"))
  eq(vim.tbl_contains(e.events(c), "enter dropped"), false)
  eq(e.notes(c), {})
end

-- opencode 2.x puts an interrupted prompt back in the box (FAKE_AGENT_DRAFT stands for it): a
-- submitting send waits until the user clears it, and never goes out with it. The fake draws
-- the box as the real CLI did (tests/captures/opencode/real-2.5.1-prompt-put-back).
local PUT_BACK = dofile("tests/captures/load.lua").get("opencode", "real-2.5.1-prompt-put-back")
local RESTORED = "Write a 40-line poem about the sea. Do not use any tools."
local restored, restored_child = e.new_set({
  opencode = true,
  agent_env = { FAKE_AGENT_DRAFT = RESTORED, FAKE_AGENT_DRAFT_MS = tostring(h.timeout(3000)) },
  config = { send = { ready_timeout_ms = h.timeout(10000) } },
})
T["a prompt opencode put back in the box"] = restored

---The box's rows of `lines`: the `  ┃` rows right above its edge (`╹▀…`), with no transcript
---above them; the edge's run of `▀` counted instead of drawn, as it is as wide as the terminal.
---@param lines string[]
---@return string[] rows
---@return integer halves the edge's `▀`
local function put_back_box(lines)
  for i = #lines, 1, -1 do
    local run = lines[i]:match("^  \226\149\185(.+)$")
    run = run and run:gsub("%s+$", "")
    local halves = run and select(2, run:gsub("\226\150\128", ""))
    if halves and halves > 0 and #run == halves * 3 then
      local rows = {}
      local j = i - 1
      while j >= 1 and vim.startswith(lines[j], "  \226\148\131") do
        table.insert(rows, 1, (lines[j]:gsub("%s+$", "")))
        j = j - 1
      end
      return rows, halves
    end
  end
  return {}, 0
end

restored["draws the box as opencode 2.5.1 does after the restore"] = function()
  local c = restored_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  wait_for_box(c, RESTORED)
  local rows, halves = put_back_box(e.terminal_lines(c))
  -- Read before the fake clears the draft (FAKE_AGENT_DRAFT_MS).
  eq(vim.tbl_contains(e.events(c), "draft cleared"), false)
  local want_rows, want_halves = put_back_box(PUT_BACK.lines)
  eq(#want_rows, 4)
  eq(rows, want_rows)
  -- The edge is `  ╹` and width - 5 of `▀`: it ends two columns short, in the capture and
  -- in the fake, at its own width.
  local size = assert(PUT_BACK.size, "the capture has a size")
  eq(want_halves, assert(tonumber(size:match("^(%d+)x")), "the size's columns") - 5)
  local columns = c.lua_get("require('duet.terminal.screen').pty_size(require('duet.terminal').current())")
  eq(halves, columns - 5)
end

restored["holds a send until the user clears it"] = function()
  local c = restored_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  wait_for_box(c, RESTORED)
  e.cmd(c, "Duet toggle")
  eq(c.lua_get("require('duet.terminal').current():window() == nil"), true)
  e.cmd(c, "Duet send next")
  -- The send waits for the box, so it shows the terminal (a send into an empty box would not),
  -- while the box still holds the restored prompt.
  eq(
    c.lua([[return wait(function()
      local s = require("duet.terminal").current()
      return s ~= nil and s:window() ~= nil
    end)]]),
    true
  )
  eq(vim.tbl_contains(e.events(c), "draft cleared"), false)
  eq(e.input_box(c), RESTORED)
  -- The record is read before the events: a byte read before `draft cleared` is never taken
  -- for one read after it.
  local early
  local done = h.wait(function()
    local record = e.record(c)
    if vim.tbl_contains(e.events(c), "draft cleared") then
      return true
    elseif record ~= "" then
      early = record
      return true
    end
    return false
  end, h.timeout(10000))
  eq({ done, early }, { true, nil })
  eq(e.wait_for_prompts(c, 1), { "next" })
  eq(e.record(c), sent("next"))
  eq(e.notes(c), {})
end

local summary, summary_child = e.new_set({ opencode = true })
T["a send opencode shows as a summary"] = summary

---The child's duet.log ("" before it has one).
---@param c table child
---@return string
local function log(c)
  local file = io.open(c.log_dir .. "/duet.log", "rb")
  if not file then
    return ""
  end
  local text = file:read("*a")
  file:close()
  return text
end

summary["a long line and three lines arrive whole, without waiting for the box"] = function()
  local c = summary_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  local long = ("abcdefghi "):rep(18) .. "end" -- 183 characters: opencode shows `[Pasted ~1 lines]`
  c.lua("require('duet').send(...)", { long })
  eq(e.wait_for_prompts(c, 1), { long })
  c.lua("require('duet').send(...)", { "one\ntwo\nthree" })
  eq(e.wait_for_prompts(c, 2), { long, "one\ntwo\nthree" })
  wait_for_box(c, "")
  -- duet saw each paste in the box (the summary), so it waited for neither.
  eq(log(c):find("the paste did not show in the input", 1, true), nil)
  eq(log(c):find("the input did not change after Enter", 1, true), nil)
  eq(e.notes(c), {})
end

local late, late_child = e.new_set({ opencode = true, agent_env = { FAKE_AGENT_READY_DELAY_MS = "800" } })
T["a send that starts opencode"] = late

late["waits for its input box; nothing is lost"] = function()
  local c = late_child
  e.cmd(c, "Duet send hello")
  eq(e.wait_for_prompts(c, 1), { "hello" })
  eq(vim.tbl_contains(e.events(c), "input before ready"), false)
  eq(e.record(c), sent("hello"))
  eq(e.notes(c), {})
end

-- opencode 2.5.1 on a cold start: the box shows before its model row names a model, and Enter
-- then opens the dialog to connect a provider.
local cold, cold_child = e.new_set({ opencode = true, agent_env = { FAKE_AGENT_MODEL_DELAY_MS = "800" } })
T["a send that starts opencode before its model shows"] = cold

cold["waits for the model row; nothing is lost"] = function()
  local c = cold_child
  e.cmd(c, "Duet send hello")
  eq(e.wait_for_prompts(c, 1), { "hello" })
  local events = e.events(c)
  eq(vim.tbl_contains(events, "enter without a model"), false)
  eq(vim.tbl_contains(events, "model shown"), true)
  eq(e.record(c), sent("hello"))
  eq(e.notes(c), {})
end

local news, news_child = e.new_set({ opencode = true, agent_env = { FAKE_AGENT_DIALOG = "whats-new" } })
T["a send while opencode shows What's new"] = news

news["waits until the user closes it, then lands in the input box"] = function()
  local c = news_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "dialog")
  e.wait_for_terminal(c, "What's new in 2.5.1")
  e.wait_for_mode(c, "t")

  e.cmd(c, "Duet send hello")
  h.settle(300)
  eq(e.record(c), "")
  eq(e.prompts(c), {})

  -- The user closes it in the terminal; the send goes on.
  e.type(c, "<CR>")
  e.wait_for_event(c, "dialog closed")
  eq(e.wait_for_prompts(c, 1), { "hello" })
  eq(e.record(c), "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(c), "paste dropped"), false)
  eq(e.notes(c), {})
end

local ask, ask_child = e.new_set({ opencode = true, agent_env = { FAKE_AGENT_ASK = "ask" } })
T["a send while opencode asks for a permission"] = ask

ask["waits until the user answers it, then lands in the input box"] = function()
  local c = ask_child
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  e.wait_for_mode(c, "t")
  e.cmd(c, "Duet send ask")
  e.wait_for_event(c, "dialog")
  e.wait_for_terminal(c, "Permission required")

  e.cmd(c, "Duet send hello")
  h.settle(300)
  eq(e.record(c), sent("ask"))
  eq(e.prompts(c), { "ask" })

  -- The user answers in the terminal; the send goes on.
  e.wait_for_mode(c, "t")
  e.type(c, "<CR>")
  e.wait_for_event(c, "dialog closed")
  eq(e.wait_for_prompts(c, 2), { "ask", "hello" })
  eq(e.record(c), sent("ask") .. "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(c), "paste dropped"), false)
  eq(e.notes(c), {})
end

return T
