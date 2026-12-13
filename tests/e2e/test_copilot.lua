-- Acceptance tests of the GitHub Copilot CLI adapter (issue #462), its `cmd` pointed at the fake
-- agent through `agents.copilot.cmd`, as a user points it at their copilot: `:Duet` starts it with
-- `--additional-mcp-config @<run dir>/mcp.json`, `--plugin-dir <run dir>/plugin` and the system
-- prompt in an instructions directory of the run dir, and the bridge started from that config
-- answers `duet_ping`; the status hooks of the plugin's `hooks.json`, run as Copilot runs them,
-- change duet's agent status.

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

---Set duet up with copilot as the agent, its `cmd` the fake agent's, and `env` over the fake's.
---@param env? table<string, string>
local function setup_copilot(env)
  local fake_env = {
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
  }
  child.lua(
    [[
    local env = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup({ agent = "copilot", agents = { copilot = { cmd = cmd, env = env } } })
  ]],
    { vim.tbl_extend("force", fake_env, env or {}) }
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
  local skill = vim.fn.readfile(plugin .. "/skills/walkthrough/SKILL.md")
  eq({ skill[1], skill[2] }, { "---", 'name: "walkthrough"' })
  eq(mode(plugin .. "/skills/review-pr/SKILL.md"), tonumber("600", 8))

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
  setup_copilot()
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

return T
