-- Acceptance cases for the Codex adapter (lua/duet/agents/codex.lua, #29): duet driven from
-- :Duet through the real adapter, which reads the screens of the fake agent's Codex-like mode
-- (tests/e2e/fixtures/fake_agent.lua): Codex opened with `:Duet toggle codex` and given duet's
-- MCP server, a context send in Codex's reference format, and Codex beside Claude.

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
  wait_for_box(child, PROMPT .. "Ask Codex to do anything")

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
  wait_for_box(child, PROMPT .. "Ask Codex to do anything")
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
  e.cmd(child, "Duet send done")
  e.wait_for_prompts(child, 1)
  -- 1001 characters: a summary with that count.
  e.cmd(child, "Duet! send " .. ("é"):rep(1001))
  wait_for_box(child, PROMPT .. "[Pasted Content 1001 chars]")
  -- A second one of that size, pending in the same draft: ` #2`, as Codex numbers it.
  e.cmd(child, "Duet! send " .. ("é"):rep(1001))
  wait_for_box(child, PROMPT .. "[Pasted Content 1001 chars][Pasted Content 1001 chars] #2")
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

return T
