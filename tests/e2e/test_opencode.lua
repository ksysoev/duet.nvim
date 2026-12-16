-- Acceptance tests of the opencode adapter (issue #461), its `cmd` pointed at the fake agent in
-- its opencode-like mode through `agents.opencode.cmd`, as a user points it at their opencode:
-- `:Duet` starts it with duet's MCP server and system prompt in OPENCODE_CONFIG_CONTENT, the
-- user's own value merged in, and the bridge started from that config answers `duet_ping`.
-- #648: the adapter reads opencode's screen, so a send waits for the input box, not a dialog
-- (What's new, a permission request), and two quick sends arrive as two prompts.
-- #699: duet's skills, their dir in the config's `skills` in the shape of the version the fake
-- prints for `--version` (FAKE_AGENT_VERSION_LINE): v1 `{ paths }`, v2 a list; one it cannot read
-- gets none, and its MCP prompt `explain` stays listed.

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

---Set duet up with opencode as the agent, its `cmd` the fake agent's, and `env` over the fake's.
---@param env? table<string, string>
local function setup_opencode(env)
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
    local env = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup({ agent = "opencode", agents = { opencode = { cmd = cmd, env = env } } })
  ]],
    { vim.tbl_extend("force", fake_env, env or {}) }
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
  wait_for_box(c, PLACEHOLDER)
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
