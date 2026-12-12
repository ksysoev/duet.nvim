-- Acceptance tests of the opencode adapter (issue #461), its `cmd` pointed at the fake agent
-- through `agents.opencode.cmd`, as a user points it at their opencode: `:Duet` starts it with
-- duet's MCP server and system prompt in OPENCODE_CONFIG_CONTENT, the user's own value merged in,
-- and the bridge started from that config answers `duet_ping`.

local MiniTest = require("mini.test")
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

---Set duet up with opencode as the agent, its `cmd` the fake agent's, and `env` over the fake's.
---@param env? table<string, string>
local function setup_opencode(env)
  local fake_env = {
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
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

T["opencode gets duet's MCP server and system prompt in OPENCODE_CONFIG_CONTENT; duet_ping answers pong"] = function()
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

T["the user's OPENCODE_CONFIG_CONTENT in agents.opencode.env is merged with duet's"] = function()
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

T["a user OPENCODE_CONFIG_CONTENT duet cannot merge stops the start, with why"] = function()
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

return T
