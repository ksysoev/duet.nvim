-- Acceptance tests of the session launch (issue #13): `:Duet` starts the agent with duet's MCP
-- server (the real bridge, `nvim -l <plugin>/bridge/mcp.lua`), the system prompt and the tool
-- timeout, through the real Claude adapter (its `cmd` runs the Claude-like fake, which records
-- its arguments and environment). The case starts the bridge the agent's mcp.json names, as
-- the agent would, and calls `duet_ping`. The user's home and config are left alone, and
-- `:Duet info` shows the session with its secrets hidden.
--
-- Criterion 2 (in real Claude Code, `/mcp` lists `duet` and `duet_ping` answers) is a manual
-- check: see the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local SECRET = "sk-e2e-secret"

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  claude = true,
  -- A secret on the command line, which :Duet info must not show.
  config = { agents = { claude = { args = { "--api-key", SECRET } } } },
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

---The mode bits of `path` (e.g. 0600), or nil when it does not exist.
---@param path string
---@return integer|nil
local function mode(path)
  local stat = vim.uv.fs_stat(path)
  return stat and stat.mode % 512 or nil
end

---Every path under `dir`, relative to it, sorted ({} when it does not exist).
---@param dir string
---@return string[]
local function tree(dir)
  local paths = {}
  for name in vim.fs.dir(dir, { depth = math.huge }) do
    paths[#paths + 1] = name
  end
  table.sort(paths)
  return paths
end

---Open the agent and return the session and the agent's info (arguments and environment).
---@return table session, table info
local function open()
  e.open_claude(child)
  local session = assert(e.session(child))
  return session, e.wait_for_info(child)
end

-- Criteria 1, 4 and 7
T[":Duet gives the agent the bridge, the prompt and the tool timeout; duet_ping answers pong"] = function()
  local session, info = open()
  local config = session.run_dir .. "/mcp.json"
  local settings = session.run_dir .. "/settings.json"
  local server = child.lua_get("vim.v.servername")

  -- The command line: the user's args, then the MCP config, the settings (the plan hook, see
  -- tests/e2e/test_plan.lua), the plugin with duet's skills and the system prompt.
  eq(vim.list_slice(info.args, 1, 8), {
    "--api-key",
    SECRET,
    "--mcp-config",
    config,
    "--settings",
    settings,
    "--plugin-dir",
    session.run_dir .. "/plugin",
  })
  eq(info.args[9], "--append-system-prompt")
  eq(info.args[10]:find("`duet_ping` checks the connection", 1, true) ~= nil, true)
  eq(#info.args, 10)
  eq({ info.env.MCP_TOOL_TIMEOUT, info.env.NVIM }, { "3600000", server })
  -- The agent's hooks inherit where the bridge finds duet's modules.
  eq(info.env.DUET_LUA_DIR, vim.fs.normalize(vim.fn.getcwd()) .. "/lua")
  -- Claude Code's idle limit of a stdio call follows: a review the agent waits for is not dropped.
  eq(info.env.CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT, "3600000")

  -- The run dir, under stdpath("run"), and its file are the user's alone.
  eq(session.run_dir, vim.fs.joinpath(child.lua_get("vim.fn.stdpath('run')"), "duet", session.id))
  eq(mode(session.run_dir), tonumber("700", 8))
  eq(mode(config), tonumber("600", 8))
  eq(mode(settings), tonumber("600", 8))

  -- mcp.json names this plugin's bridge, run by the editor's Neovim, with its socket and the
  -- session in its environment.
  local mcp = vim.json.decode(table.concat(vim.fn.readfile(config), "\n")).mcpServers.duet
  local script = vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p"))
  -- The editor's log level: the set's children have $DUET_LOG_LEVEL.
  local level = child.lua_get("(vim.env.DUET_LOG_LEVEL or 'warn'):lower()")
  eq(mcp, {
    type = "stdio",
    command = child.lua_get("vim.v.progpath"),
    args = { "-l", script },
    env = {
      NVIM = server,
      DUET_SESSION = session.id,
      DUET_LOG_LEVEL = level,
      -- Where the bridge finds duet's modules: this checkout's lua/.
      DUET_LUA_DIR = vim.fs.dirname(vim.fs.dirname(script)) .. "/lua",
    },
  })

  -- Start it as the agent does, and call duet_ping.
  current = e.start_bridge(child, {
    command = { mcp.command, unpack(mcp.args) },
    address = mcp.env.NVIM,
    session = mcp.env.DUET_SESSION,
  })
  current:initialize()
  current:request(1, "tools/list")
  local names = vim.tbl_map(function(tool)
    return tool.name
  end, current:wait_response(1).result.tools)
  eq(vim.tbl_contains(names, "duet_ping"), true)
  current:request(2, "tools/call", { name = "duet_ping", arguments = vim.empty_dict() })
  local result = current:wait_response(2).result
  eq(result.isError, false)
  eq(result.content[1].text, "pong (Neovim " .. child.lua_get("tostring(vim.version())") .. ")")
end

---Run setup() again with the set's options and `opts` over them.
---@param opts table
local function setup_with(opts)
  child.lua([[require("duet").setup(vim.tbl_extend("force", require("duet.config").user_opts(), ...))]], { opts })
end

T["tool_timeout_ms and system_prompt from setup()"] = MiniTest.new_set({
  parametrize = {
    {
      "a timeout and a prompt of the user's",
      { tool_timeout_ms = 5000, system_prompt = "Be brief." },
      "5000",
      "Be brief.",
    },
    { "system_prompt = false", { system_prompt = false }, "3600000", nil },
  },
})

T["tool_timeout_ms and system_prompt from setup()"]["%s"] = function(_, opts, timeout, prompt)
  setup_with(opts)
  local _, info = open()
  eq(info.env.MCP_TOOL_TIMEOUT, timeout)
  eq(info.env.CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT, timeout)
  local at = vim.fn.index(info.args, "--append-system-prompt") + 1
  if prompt then
    eq({ at > 0, info.args[at + 1] }, { true, prompt })
  else
    eq(at, 0)
  end
end

-- #344: the skills, in a plugin of the session's own.
T[":Duet gives Claude Code the skills walkthrough and review-pr in a plugin in the run dir"] = function()
  local session, info = open()
  local plugin = session.run_dir .. "/plugin"
  local at = vim.fn.index(info.args, "--plugin-dir") + 1
  eq({ at > 0, info.args[at + 1] }, { true, plugin })
  eq(tree(plugin), {
    ".claude-plugin",
    ".claude-plugin/plugin.json",
    "skills",
    "skills/review-pr",
    "skills/review-pr/SKILL.md",
    "skills/walkthrough",
    "skills/walkthrough/SKILL.md",
  })
  -- The user's alone: 0700 directories, 0600 files.
  for _, path in ipairs(tree(plugin)) do
    local full = plugin .. "/" .. path
    local want = vim.fn.isdirectory(full) == 1 and "700" or "600"
    eq({ path, mode(full) }, { path, tonumber(want, 8) })
  end
  eq(mode(plugin), tonumber("700", 8))
  eq(vim.json.decode(table.concat(vim.fn.readfile(plugin .. "/.claude-plugin/plugin.json"), "\n")).name, "duet")
  -- The skill: its frontmatter, then the walkthrough protocol (|duet-prompts-walkthrough|).
  local skill = vim.fn.readfile(plugin .. "/skills/walkthrough/SKILL.md")
  eq({ skill[1], skill[2], skill[4], skill[5] }, { "---", 'name: "walkthrough"', "---", "" })
  eq(vim.startswith(skill[3], 'description: "Present the changes to the user as a walkthrough'), true)
  local body = table.concat(vim.list_slice(skill, 6), "\n")
  eq(body:find("Walk me through the changes with the `walkthrough` tool", 1, true), 1)
  -- Nothing in the user's or the project's Claude config.
  local home = child.lua_get("vim.env.HOME")
  eq({ (vim.uv.fs_stat(home .. "/.claude")), (vim.uv.fs_stat(child.project .. "/.claude")) }, { nil, nil })
end

T["skills = false gives no plugin"] = function()
  setup_with({ skills = false })
  local session, info = open()
  eq(vim.fn.index(info.args, "--plugin-dir"), -1)
  eq(vim.uv.fs_stat(session.run_dir .. "/plugin"), nil)
end

-- Criterion 3
T["the user's home and config are left alone"] = function()
  open()
  local env = child.lua_get("{ home = vim.env.HOME, config = vim.env.XDG_CONFIG_HOME }")
  eq(tree(env.home), {})
  eq(tree(env.config), {})
  -- Nothing anywhere in the case's dirs is Claude's config (e.g. ~/.claude.json, .claude/), but
  -- for the session's own files in its run dir (the plugin's .claude-plugin/).
  local run_root = assert(vim.uv.fs_realpath(child.lua_get("require('duet.launch').run_root()")))
  local claude = vim.tbl_filter(function(path)
    local real = vim.uv.fs_realpath(child.home .. "/" .. path) or ""
    return vim.fs.basename(path):lower():find("claude", 1, true) ~= nil and not vim.startswith(real, run_root .. "/")
  end, tree(child.home))
  eq(claude, {})
end

-- Criterion 5
T[":Duet info shows the session, its command line with the secret hidden, and its files"] = function()
  local session = open()
  local config = session.run_dir .. "/mcp.json"
  local settings = session.run_dir .. "/settings.json"
  local lines = vim.split(child.cmd_capture("Duet info"), "\n")
  eq(lines[1], "session: " .. session.id)
  -- "starting" until duet has seen the agent ready, e.g. for a send.
  local state = lines[2]:match("^agent:   claude %((%a+)%)$")
  eq({ lines[2], state == "starting" or state == "running" }, { lines[2], true })
  -- The agent has reported nothing: its status is the lifecycle state (|duet-status|).
  eq(lines[3], "status:  " .. state)
  eq(lines[4], "root:    " .. session.root)
  eq(lines[5], "run dir: " .. session.run_dir)
  eq(lines[6], "argv:")
  -- The agent's cmd (the fake, run by Neovim), then the args duet passes.
  local plugin = session.run_dir .. "/plugin"
  local at = vim.fn.index(lines, "  --api-key") + 1
  eq(vim.list_slice(lines, at, at + 8), {
    "  --api-key",
    "  <redacted>",
    "  --mcp-config",
    "  " .. config,
    "  --settings",
    "  " .. settings,
    "  --plugin-dir",
    "  " .. plugin,
    "  --append-system-prompt",
  })
  eq(vim.list_slice(lines, #lines - 5), {
    "files:",
    "  " .. config,
    "  " .. settings,
    "  " .. plugin .. "/.claude-plugin/plugin.json",
    "  " .. plugin .. "/skills/walkthrough/SKILL.md",
    "  " .. plugin .. "/skills/review-pr/SKILL.md",
  })
  local text = table.concat(lines, "\n")
  eq(text:find(SECRET, 1, true), nil)
  -- Run as typed, it is kept in :messages.
  e.cmd(child, "Duet info")
  eq(child.cmd_capture("messages"):find("session: " .. session.id, 1, true) ~= nil, true)
  eq(e.notes(child), {})
end

T[":Duet info with no session is an error"] = function()
  e.cmd(child, "Duet info")
  eq(e.notes(child), { { msg = "[duet] terminal: no agent session", level = vim.log.levels.ERROR } })
  e.cmd(child, "Duet info claude")
  eq(e.notes(child)[2], { msg = "[duet] terminal: no claude session for this project", level = vim.log.levels.ERROR })
end

return T
