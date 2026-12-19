-- Acceptance tests of the Kiro CLI adapter (issue #663), its `cmd` pointed at the fake agent
-- through `agents.kiro.cmd`, as a user points it at their kiro-cli: `:Duet` starts it with
-- `chat --v3 --agent duet-nvim` and `KIRO_HOME` a session home in the run dir, which links each entry
-- of the user's Kiro home and holds duet's agent file in its own `agents/`; the bridge started
-- from the agent file's MCP server answers `duet_ping`; ending the session removes the run dir and
-- leaves the user's Kiro home as it was. Duet's agent is based on the user's agent (#664): the one
-- their `--agent` (taken out of Kiro's command line) or their default agent setting names, JSON
-- or Markdown; one it cannot find or read is a warning, and Kiro's default agent it is. The hooks
-- of duet's agent file report the agent status (#665). The fake runs in its Kiro-like mode. #667:
-- the adapter reads Kiro's screen, so a send waits for its input box, not its start-up nor a
-- dialog (the folder trust, a permission request), and a busy or needs you no hook ends (Esc or
-- Ctrl+C mid-turn, Esc on a permission request: no Stop runs) ends once the screen shows the
-- idle box.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local e = dofile("tests/e2e/helpers.lua")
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

-- The user's Kiro home: their settings, steering and agents, one named like duet's.
local USER_FILES = {
  ["settings/cli.json"] = '{"chat.defaultModel":"mine"}',
  ["steering/style.md"] = "mine",
  ["agents/mine.json"] = '{"name":"mine"}',
  ["agents/duet-nvim.json"] = '{"name":"duet-nvim","prompt":"the user\'s"}',
  ["session-relationships/.lock"] = "",
}

---Set duet up with Kiro as the agent, its `cmd` the fake agent's in its Kiro-like mode,
---`KIRO_HOME` `home` and its `args` `args`; its `--version` prints `kiro-cli <version>` (default
---3.10.2). `opts.env` goes over the fake's env, `opts.config` over duet's setup.
---@param home string
---@param args? string[]
---@param version? string
---@param opts? { env?: table<string, string>, config?: table }
local function setup_kiro(home, args, version, opts)
  opts = opts or {}
  local fake_env = {
    FAKE_AGENT_MODE = "kiro",
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
    FAKE_AGENT_PROMPTS = e.prompts_path(child),
    FAKE_AGENT_VERSION_LINE = "kiro-cli " .. (version or "3.10.2"),
    KIRO_HOME = home,
  }
  child.lua(
    [[
    local env, args, config = ...
    if args == vim.NIL then
      args = nil
    end
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "kiro",
      agents = { kiro = { cmd = cmd, env = env, args = args } },
    }, config))
  ]],
    { vim.tbl_extend("force", fake_env, opts.env or {}), args or vim.NIL, opts.config or vim.empty_dict() }
  )
end

---What `path` is, without following a link: "link -> <target>", "file", "directory" or nil.
---@param path string
---@return string|nil
local function entry(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    return nil
  end
  if stat.type == "link" then
    return "link -> " .. assert(vim.uv.fs_readlink(path))
  end
  return stat.type
end

---@param path string
---@return integer
local function mode(path)
  return assert(vim.uv.fs_stat(path)).mode % 512
end

---@param path string
---@return string
local function read(path)
  return table.concat(vim.fn.readfile(path), "\n")
end

---Every file of USER_FILES under `home` still has its content, and the home nothing else.
---@param home string
local function intact(home)
  for rel, content in pairs(USER_FILES) do
    eq({ rel, read(vim.fs.joinpath(home, rel)) }, { rel, content })
  end
  eq(vim.fn.readdir(home), { "agents", "session-relationships", "settings", "steering" })
  eq(vim.fn.readdir(home .. "/agents"), { "duet-nvim.json", "mine.json" })
end

---End the session through the agent, and wait until duet has removed its run dir.
---@param run_dir string
local function end_session(run_dir)
  e.cmd(child, "Duet send /exit")
  e.wait_for_agent_exit(child)
  eq(
    h.wait(function()
      return vim.uv.fs_lstat(run_dir) == nil
    end),
    true
  )
end

T["kiro gets duet's agent in a session home that mirrors the user's; duet_ping answers pong"] = function()
  local home = h.tmp_dir()
  for rel, content in pairs(USER_FILES) do
    h.write_file(home, rel, content)
  end
  setup_kiro(home)
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "kiro")
  local info = e.wait_for_info(child)
  eq(info.args, { "chat", "--v3", "--agent", "duet-nvim" })

  -- KIRO_HOME: the session home in the run dir, not the user's.
  local session_home = session.run_dir .. "/kiro-home"
  eq(info.env.KIRO_HOME, session_home)
  -- DUET_KIRO_HOME: the user's home it mirrors, for a duet session started in Kiro's terminal.
  eq(info.env.DUET_KIRO_HOME, home)
  eq(mode(session_home), tonumber("700", 8))
  eq(entry(session_home .. "/settings"), "link -> " .. home .. "/settings")
  eq(entry(session_home .. "/steering"), "link -> " .. home .. "/steering")
  eq(read(session_home .. "/steering/style.md"), "mine")
  -- session-relationships/: a directory of its own, empty, as Kiro refuses a link there.
  eq(entry(session_home .. "/session-relationships"), "directory")
  eq(mode(session_home .. "/session-relationships"), tonumber("700", 8))
  eq(vim.fn.readdir(session_home .. "/session-relationships"), {})

  -- agents/: a directory of its own, with duet's agent, not the user's, and a link to theirs.
  eq(entry(session_home .. "/agents"), "directory")
  eq(entry(session_home .. "/agents/mine.json"), "link -> " .. home .. "/agents/mine.json")
  local agent_file = session_home .. "/agents/duet-nvim.json"
  eq(entry(agent_file), "file")
  eq(mode(agent_file), tonumber("600", 8))
  local agent = vim.json.decode(read(agent_file))
  eq(agent.name, "duet-nvim")
  eq(agent.prompt:find("open_file", 1, true) ~= nil, true)
  eq(agent.includeMcpJson, true)
  eq(vim.tbl_contains(agent.resources, "skill://" .. session.run_dir .. "/skills/explain/SKILL.md"), true)
  local skill = vim.fn.readfile(session.run_dir .. "/skills/explain/SKILL.md")
  eq({ skill[1], skill[2] }, { "---", 'name: "explain"' })
  intact(home)

  -- The MCP server: duet's bridge, run by the editor's Neovim, with its socket and the session.
  local server = agent.mcpServers.duet
  eq(
    vim.list_extend({ server.command }, server.args),
    { child.lua_get("vim.v.progpath"), "-l", vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")) }
  )
  eq({ server.env.NVIM, server.env.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- Start it as Kiro does, with that environment, and call duet_ping.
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

  -- Ending the session removes the run dir, its links, never what they point to.
  end_session(session.run_dir)
  intact(home)
end

---Start a session; give it, Kiro's args and duet's agent file, decoded.
---@return table session
---@return string[] args
---@return table agent
local function start()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  local agent = vim.json.decode(read(session.run_dir .. "/kiro-home/agents/duet-nvim.json"))
  return session, info.args, agent
end

---Call duet_ping through the MCP server of duet's agent file: it answers pong.
---@param agent table
local function ping(agent)
  local server = agent.mcpServers.duet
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
  eq(vim.startswith(result.content[1].text, "pong"), true)
end

-- A user's agent with fields duet keeps, and the `kiroUpgrade` it drops.
local MINE = '{"name":"mine","prompt":"Be terse.","model":"claude-sonnet-4","tools":["read"],"kiroUpgrade":{}}'

T["kiro bases duet's agent on the user's --agent: their prompt and model, duet's tools"] = function()
  local home = h.tmp_dir()
  h.write_file(home, "agents/mine.json", MINE)
  setup_kiro(home, { "--agent", "mine", "--resume" })
  local session, args, agent = start()
  -- One --agent, duet's: theirs names the agent duet's is based on.
  eq(args, { "chat", "--v3", "--agent", "duet-nvim", "--resume" })
  eq(agent.name, "duet-nvim")
  eq(agent.model, "claude-sonnet-4")
  eq(agent.tools, { "read", "@duet" })
  eq(agent.kiroUpgrade, nil)
  eq(vim.startswith(agent.prompt, "Be terse.\n\n"), true)
  eq(agent.prompt:find("open_file", 1, true) ~= nil, true)
  eq(vim.tbl_contains(agent.resources, "skill://" .. session.run_dir .. "/skills/explain/SKILL.md"), true)
  ping(agent)
  eq(e.notes(child), {})
  end_session(session.run_dir)
  eq(read(home .. "/agents/mine.json"), MINE)
end

T["kiro bases duet's agent on the user's default agent, a Markdown one"] = function()
  local home = h.tmp_dir()
  h.write_file(home, "settings/cli.json", '{"chat.defaultAgent":"helper"}')
  h.write_file(home, "agents/helper.md", "---\nname: helper\nmodel: claude-haiku\n---\n\nAnswer briefly.\n")
  setup_kiro(home)
  local session, args, agent = start()
  eq(args, { "chat", "--v3", "--agent", "duet-nvim" })
  eq(agent.model, "claude-haiku")
  eq(agent.tools, { "@duet" })
  eq(vim.startswith(agent.prompt, "Answer briefly.\n\n"), true)
  ping(agent)
  eq(e.notes(child), {})
  end_session(session.run_dir)
end

T["kiro warns about an agent it cannot find, and uses Kiro's default agent"] = function()
  local home = h.tmp_dir()
  setup_kiro(home, { "--agent", "nope" })
  local session, args, agent = start()
  eq(args, { "chat", "--v3", "--agent", "duet-nvim" })
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, vim.log.levels.WARN)
  -- One short line: a long one would wrap into a hit-enter prompt (the detail: the log, health).
  eq(notes[1].msg, "[duet] kiro: your agent 'nope' is not found: duet uses Kiro's default agent (:checkhealth duet)")
  -- Kiro's default agent's fields.
  eq({ agent.tools, agent.includeMcpJson }, { { "*" }, true })
  ping(agent)
  end_session(session.run_dir)
end

T["kiro warns about an agent it cannot parse, and uses Kiro's default agent"] = function()
  local home = h.tmp_dir()
  h.write_file(home, "agents/mine.md", "---\nname: mine\nmodel: &a m\n---\n")
  setup_kiro(home, { "--agent=mine" })
  local session, _, agent = start()
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, vim.log.levels.WARN)
  eq(notes[1].msg, "[duet] kiro: cannot read your agent 'mine': duet uses Kiro's default agent (:checkhealth duet)")
  -- The whole of it, with the parse error, in the log.
  local log = read(child.lua_get("require('duet.log').path()"))
  eq(
    log:find(
      ("kiro: cannot read your agent 'mine' (%s/agents/mine.md): invalid front matter: line 3: "):format(home)
        .. "anchors, aliases and tags are not supported; duet uses Kiro's default agent",
      1,
      true
    ) ~= nil,
    true
  )
  eq(agent.tools, { "*" })
  end_session(session.run_dir)
end

---Run the hook of `event` that duet's agent file gives Kiro as Kiro runs it: its command with a
---shell, in the agent's environment, a payload of Kiro CLI 3.10.2's shape (`fields` over it) on
---stdin. Waits until it has exited.
---@param agent table duet's agent file, decoded
---@param env table<string, string> the agent's environment
---@param event string
---@param fields? table
---@return { code: integer, stdout: string, stderr: string }
local function kiro_hook(agent, env, event, fields)
  local found
  for _, hook in ipairs(agent.hooks or {}) do
    if hook.trigger == event then
      found = hook
    end
  end
  assert(found, "no hook of " .. event)
  local payload =
    vim.tbl_extend("force", { session_id = "kiro-1", hook_event_name = event, cwd = child.project }, fields or {})
  local hook = e.start_hook(child, nil, vim.json.encode(payload), {
    command = { "sh", "-c", found.action.command },
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

-- The agent status: the hooks of duet's agent file, run as Kiro runs them, report busy, needs
-- you, busy and done; a done the user has seen turns idle, and a send starts a turn.
T["kiro's agent hooks report its status: busy, needs you, busy, done, idle; a send starts a turn"] = function()
  -- No screen check within the case: the fake shows an idle box, which would end the busy.
  setup_kiro(h.tmp_dir(), nil, nil, { config = { status = { screen_check_ms = 3600 * 1000 } } })
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  local agent = vim.json.decode(read(session.run_dir .. "/kiro-home/agents/duet-nvim.json"))
  eq(
    vim.tbl_map(function(hook)
      return hook.trigger
    end, agent.hooks),
    { "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" }
  )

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
  child.lua([[
    _G.turns = {}
    local st = require("duet.status")
    for _, event in ipairs({ "turn_started", "turn_ended" }) do
      st.on(event, function(data)
        table.insert(_G.turns, { event, data.source or "agent" })
      end)
    end
  ]])

  -- Hidden, so the turn's end stays done.
  e.cmd(child, "Duet close")
  eq(kiro_hook(agent, info.env, "UserPromptSubmit", { prompt = "hi" }), OK)
  wait_status("busy")
  -- A subagent's prompt and tool calls run these hooks too: only Stop gives the session's id.
  eq(e.session(child).conversation_id, nil)
  eq(
    kiro_hook(agent, info.env, "PermissionRequest", {
      tool_name = "shell",
      tool_input = { command = "ls" },
      permission = { capability = "shell", resource = "ls", command = "ls" },
    }),
    OK
  )
  wait_status("needs you")
  eq(kiro_hook(agent, info.env, "PostToolUse", { tool_name = "shell", tool_response = { output = "a" } }), OK)
  wait_status("busy")
  eq(kiro_hook(agent, info.env, "Stop", { running_jobs = {} }), OK)
  wait_status("done")
  eq(e.session(child).conversation_id, "kiro-1")
  e.cmd(child, "Duet open")
  wait_status("idle")
  eq(child.lua_get("_G.turns"), { { "turn_started", "agent" }, { "turn_ended", "agent" } })

  -- The next prompt, sent through duet, starts a turn of its own.
  e.cmd(child, "Duet send next")
  eq(
    h.wait(function()
      return e.record(child):find("\27[200~next\27[201~\r", 1, true) ~= nil
    end, e.TIMEOUT),
    true
  )
  h.wait(function()
    return #child.lua_get("_G.turns") > 2
  end, e.TIMEOUT)
  eq(child.lua_get("_G.turns"), {
    { "turn_started", "agent" },
    { "turn_ended", "agent" },
    { "turn_started", "send" },
  })
  end_session(session.run_dir)
end

T["kiro before 3.4.0 gets no PermissionRequest hook"] = function()
  -- The version probe (`kiro-cli --version`, before the first session) with a slow runner's time.
  child.lua("require('duet.launch').VERSION_TIMEOUT_MS = ...", { h.timeout(1000) })
  setup_kiro(h.tmp_dir(), nil, "3.3.0")
  local session, _, agent = start()
  eq(
    vim.tbl_map(function(hook)
      return hook.trigger
    end, agent.hooks),
    { "UserPromptSubmit", "Stop", "PostToolUse" }
  )
  end_session(session.run_dir)
end

T["kiro starts with duet's agent alone when the user's Kiro home is missing"] = function()
  local home = h.tmp_dir() .. "/never"
  setup_kiro(home)
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  local session_home = session.run_dir .. "/kiro-home"
  eq(info.env.KIRO_HOME, session_home)
  eq(vim.fn.readdir(session_home), { "agents", "session-relationships" })
  eq(vim.fn.readdir(session_home .. "/agents"), { "duet-nvim.json" })
  eq(vim.json.decode(read(session_home .. "/agents/duet-nvim.json")).name, "duet-nvim")
  end_session(session.run_dir)
  eq(vim.uv.fs_lstat(home), nil)
end

-- #667 -------------------------------------------------------------------------------------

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

---Start `:Duet` and wait until the fake's box is ready; give duet's agent file, decoded, and
---the agent's environment, to run its hooks with (kiro_hook).
---@return table agent
---@return table<string, string> env
local function open_ready()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  e.wait_for_event(child, "ready")
  return vim.json.decode(read(session.run_dir .. "/kiro-home/agents/duet-nvim.json")), info.env
end

---Type `prompt` and Enter in the agent's terminal (in Terminal mode), wait for the fake's
---`event`, then report it through the hook UserPromptSubmit, as Kiro does.
---@param agent table
---@param env table<string, string>
---@param prompt string
---@param event string
local function prompt_agent(agent, env, prompt, event)
  e.wait_for_mode(child, "t")
  e.type(child, prompt, "<CR>")
  e.wait_for_event(child, event)
  eq(kiro_hook(agent, env, "UserPromptSubmit", { prompt = prompt }).code, 0)
  wait_for_status("busy")
end

-- Criterion 4
T["a send while kiro starts up waits for its input box, then lands in it"] = function()
  local ready_file = h.tmp_dir() .. "/ready"
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_READY_FILE = ready_file } })
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "Initializing")
  e.cmd(child, "Duet send hello")
  -- Past the start-up wait's quiet time: the screen still says Kiro is starting.
  h.settle(1000)
  eq(e.record(child), "")
  h.write_file(vim.fs.dirname(ready_file), "ready", "")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), sent("hello"))
  eq(vim.tbl_contains(e.events(child), "input before ready"), false)
  eq(e.notes(child), {})
end

-- Criterion 4
T["a send while kiro asks for a permission waits until the user answers it, then lands in the input box"] = function()
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_ASK = "ask" } })
  open_ready()
  e.cmd(child, "Duet send ask")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "requires approval")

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
T["a send while kiro asks to trust the folder waits until the user answers it"] = function()
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_DIALOG = "trust" } })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Trust this workspace?")
  e.wait_for_mode(child, "t")

  e.cmd(child, "Duet send hello")
  -- Past the start-up wait's quiet time: the screen still shows the dialog.
  h.settle(1000)
  eq(e.record(child), "")
  eq(e.prompts(child), {})

  e.type(child, "<CR>")
  e.wait_for_event(child, "dialog closed")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(child), "paste dropped"), false)
  eq(e.notes(child), {})
end

-- Criterion 3: Esc mid-turn runs no Stop in Kiro CLI 3.10.2.
T["Esc while kiro works: idle within ~6 s, the turn ends, no notification; a send starts a turn after"] = function()
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_WORK = "work" } })
  local agent, env = open_ready()
  record_turns()
  prompt_agent(agent, env, "work", "working")
  e.wait_for_terminal(child, "Kiro is working")
  e.type(child, "<Esc>")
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

-- Criterion 3: Kiro CLI 3.10.2 runs PermissionRequest before it draws the dialog, and an Esc on
-- the dialog runs PostToolUse and no Stop.
T["Esc on kiro's permission request drawn after its needs you ends as idle"] = function()
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_ASK = "ask", FAKE_AGENT_DIALOG_DELAY_MS = "500" } })
  local agent, env = open_ready()
  record_turns()
  prompt_agent(agent, env, "ask", "submit")
  eq(kiro_hook(agent, env, "PermissionRequest", { tool_name = "shell", tool_input = { command = "ask" } }).code, 0)
  wait_for_status("needs you")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "requires approval")
  -- A read of the screen has seen the request since it showed.
  local shown = child.lua_get("vim.uv.now()")
  eq(
    h.wait(function()
      return (e.session(child).read_at or 0) > shown
    end, 6000),
    true
  )
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  eq(kiro_hook(agent, env, "PostToolUse", { tool_name = "shell" }).code, 0)
  wait_idle_within(6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

-- Kiro CLI 3.10.2 runs no hook when the user allows a permission: its PostToolUse comes when the
-- tool ends. The screen shows it working meanwhile, so the needs you turns busy.
T["kiro working after the user allows its permission request is busy, not needs you"] = function()
  setup_kiro(h.tmp_dir(), nil, nil, { env = { FAKE_AGENT_ASK = "ask", FAKE_AGENT_ASK_WORK = "1" } })
  local agent, env = open_ready()
  record_turns()
  prompt_agent(agent, env, "ask", "dialog")
  eq(kiro_hook(agent, env, "PermissionRequest", { tool_name = "shell", tool_input = { command = "ask" } }).code, 0)
  wait_for_status("needs you")
  e.wait_for_terminal(child, "requires approval")
  -- A read of the screen has seen the request since it showed.
  local shown = child.lua_get("vim.uv.now()")
  eq(
    h.wait(function()
      return (e.session(child).read_at or 0) > shown
    end, 6000),
    true
  )
  e.type(child, "<CR>")
  e.wait_for_event(child, "working")
  e.wait_for_terminal(child, "Kiro is working")
  -- Two reads 2 s apart that show it working, the first up to 2 s after the allow: within 6 s
  -- (scaled on a slow runner).
  local got
  local busy = h.wait(function()
    got = status_now()
    return got == "busy"
  end, 6000)
  eq({ got, busy }, { "busy", true })
  -- The turn goes on, and nothing notifies (the terminal is shown).
  eq(child.lua_get("_G.turns"), { "turn_started" })
  eq(e.notes(child), {})
  -- Esc on the running tool runs no hook: the screen ends the busy as for any busy.
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  wait_idle_within(6000)
  eq(child.lua_get("_G.turns"), { "turn_started", "turn_ended" })
end

return T
