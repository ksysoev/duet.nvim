-- Acceptance test of the adapter recipe (issue #460): the manual's worked example
-- (|duet-agents-example|), read from doc/duet.txt as a user copies it into their config, registers
-- an adapter for a made-up CLI. Pointed at the fake agent through `agents.mycli.cmd`, as a user
-- points it at their CLI, `:Duet` starts the agent with an MCP config file in the run dir that
-- names duet's bridge; the case starts that bridge as the agent would and calls `duet_ping`.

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

---The Lua code block under the tag `tag` in the manual: the lines after the first `>lua` that
---follows it, down to the line `<`, with the block's indent removed.
---@param tag string
---@return string
local function manual_example(tag)
  local lines = vim.fn.readfile("doc/duet.txt")
  local at
  for i, line in ipairs(lines) do
    if line:find("*" .. tag .. "*", 1, true) then
      at = i
      break
    end
  end
  assert(at, "no tag " .. tag .. " in the manual")
  while not lines[at]:find(">lua$") do
    at = at + 1
  end
  local code = {}
  for i = at + 1, #lines do
    if lines[i] == "<" then
      break
    end
    code[#code + 1] = lines[i]:gsub("^    ", "")
  end
  return table.concat(code, "\n")
end

T["the manual's adapter example gives its agent duet's bridge in an MCP config; duet_ping answers pong"] = function()
  local example = manual_example("duet-agents-example")
  eq(example:find('name = "mycli"', 1, true) ~= nil, true)
  -- The fake agent's command and its env (where it writes what it read and its info).
  local fake = {
    cmd = child.lua_get([[require("duet.agents").get("fake").cmd]]),
    env = {
      FAKE_AGENT_RECORD = e.record_path(child),
      FAKE_AGENT_EVENTS = e.events_path(child),
      FAKE_AGENT_INFO = e.info_path(child),
    },
  }

  -- The user's config: the example, then their own command for mycli.
  child.lua(
    [[
    local example, fake = ...
    assert(loadstring(example, "duet-agents-example"))()
    require("duet").setup({ agent = "mycli", agents = { mycli = { cmd = fake.cmd, env = fake.env } } })
  ]],
    { example, fake }
  )
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "mycli")
  local info = e.wait_for_info(child)

  -- The agent got `--mcp-config <run dir>/mcp.json`, a file of the user's alone.
  local config = session.run_dir .. "/mcp.json"
  eq(info.args, { "--mcp-config", config })
  eq(vim.uv.fs_stat(config).mode % 512, tonumber("600", 8))

  -- It names duet's bridge, run by the editor's Neovim, with the editor's socket and the session.
  local server = vim.json.decode(table.concat(vim.fn.readfile(config), "\n")).mcpServers.duet
  eq(server.type, "stdio")
  eq(server.command, child.lua_get("vim.v.progpath"))
  eq(server.args, { "-l", vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")) })
  eq({ server.env.NVIM, server.env.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- Start it as the agent does, with the file's env, and call duet_ping.
  current = e.start_bridge(child, {
    command = { server.command, unpack(server.args) },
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
