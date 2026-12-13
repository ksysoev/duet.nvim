-- Acceptance tests of the pi adapter (issue #463), its `cmd` pointed at the fake agent through
-- `agents.pi.cmd`, as a user points it at their pi: `:Duet` starts it with
-- `--append-system-prompt <run dir>/system-prompt.md`, `-e <run dir>/pi/duet.ts` (the extension
-- that registers duet's MCP server) and `--skill <run dir>/skills/<name>`, and the bridge started
-- from the server the extension registers answers `duet_ping`.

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

---Set duet up with pi as the agent, its `cmd` the fake agent's.
local function setup_pi()
  local fake_env = {
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
  }
  child.lua(
    [[
    local env = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup({ agent = "pi", agents = { pi = { cmd = cmd, env = env } } })
  ]],
    { fake_env }
  )
end

---The values after each `flag` in `args`.
---@param args string[]
---@param flag string
---@return string[]
local function after(args, flag)
  local values = {}
  for i, arg in ipairs(args) do
    if arg == flag then
      values[#values + 1] = args[i + 1]
    end
  end
  return values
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

T["pi gets the system prompt, the MCP server's extension and the skills from the run dir; duet_ping answers pong"] = function()
  setup_pi()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "pi")
  local info = e.wait_for_info(child)

  -- The system prompt: a file of the user's alone in the run dir.
  local prompt = session.run_dir .. "/system-prompt.md"
  eq(after(info.args, "--append-system-prompt"), { prompt })
  eq(mode(prompt), tonumber("600", 8))
  eq(read(prompt):find("open_file", 1, true) ~= nil, true)

  -- The skills: a directory each in the run dir.
  local skills = after(info.args, "--skill")
  table.sort(skills)
  eq(skills, { session.run_dir .. "/skills/review-pr", session.run_dir .. "/skills/walkthrough" })
  local skill = vim.fn.readfile(skills[2] .. "/SKILL.md")
  eq({ skill[1], skill[2] }, { "---", 'name: "walkthrough"' })
  eq(mode(skills[1] .. "/SKILL.md"), tonumber("600", 8))

  -- The MCP server: an extension in the run dir registers duet's bridge, run by the editor's
  -- Neovim, with its socket and the session.
  local extension = session.run_dir .. "/pi/duet.ts"
  eq(after(info.args, "-e"), { extension })
  eq(mode(extension), tonumber("600", 8))
  local source = read(extension)
  eq(source:find("pi.registerMcpServer(name, server);", 1, true) ~= nil, true)
  eq(source:find('\nconst name = "duet";\n', 1, true) ~= nil, true)
  local server = vim.json.decode(assert(source:match("\nconst server = ([^\n]*);\n")))
  eq(server.exposure, "direct")
  eq(
    vim.list_extend({ server.command }, server.args),
    { child.lua_get("vim.v.progpath"), "-l", vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")) }
  )
  eq(server.timeout, math.ceil(child.lua_get([[require("duet.config").get().tool_timeout_ms]]) / 1000))
  eq({ server.env.NVIM, server.env.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- Start it as pi does, with that environment, and call duet_ping.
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

return T
