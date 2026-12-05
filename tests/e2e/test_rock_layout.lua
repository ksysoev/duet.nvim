-- Acceptance tests of duet installed as a rock (issue #384). A LuaRocks install puts duet's Lua
-- modules in the tree's share/lua/5.1/ and its other directories (bridge/, plugin/, doc/) in
-- lib/luarocks/rocks-5.1/duet.nvim/<ver>-<rev>/. Each case builds that layout from this checkout
-- under the child's directory, takes the checkout off the child's 'runtimepath', and loads duet
-- from the layout as rocks.nvim does: the rock's directory linked as
-- site/pack/luarocks/opt/duet.nvim and loaded with :packadd, share/lua/5.1 on package.path, and
-- rocks_rtp, whose lua/ links to share/lua/5.1 (so :checkhealth finds duet's check), appended to
-- 'runtimepath'. duet's modules then load through rocks_rtp/lua, their directory as duet sees it.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T, child = e.new_set({ bare = true })

local CHECKOUT = vim.fs.normalize(vim.fn.getcwd())
local VERSION = "0.0.1"

---@class duet.e2e.RockLayout
---@field share string     the tree's share/lua/5.1
---@field rock string      the tree's lib/luarocks/rocks-5.1/duet.nvim/0.0.1-1
---@field link string      the tree's site/pack/luarocks/opt/duet.nvim, a link to `rock`
---@field lua_dir string   duet.launch.lua_dir() in the child: a path that resolves to `share`

---`path` with its links resolved.
---@param path string
---@return string
local function real(path)
  return vim.uv.fs_realpath(path) or path
end

---Copy `from` (a directory of the checkout) to `to`.
---@param from string
---@param to string
local function copy(from, to)
  vim.fn.mkdir(vim.fs.dirname(to), "p")
  local result = vim.system({ "cp", "-R", CHECKOUT .. "/" .. from, to }):wait(h.timeout(10000))
  assert(result.code == 0, "cp " .. from .. ": " .. (result.stderr or ""))
end

---Build the layout under the child's directory, with or without bridge/, and load duet from it in
---the child: the checkout off 'runtimepath', the tree's site/ on 'packpath', `:packadd duet.nvim`
---(which sources plugin/duet.lua), share/lua/5.1 on package.path, rocks_rtp on 'runtimepath'. Then
---register the fake agent and set duet up.
---@param opts? { bridge?: boolean } bridge = false leaves bridge/ out
---@return duet.e2e.RockLayout
local function install(opts)
  opts = opts or {}
  local tree = child.home .. "/rocks"
  local layout = {
    share = tree .. "/share/lua/5.1",
    rock = tree .. "/lib/luarocks/rocks-5.1/duet.nvim/" .. VERSION .. "-1",
    link = tree .. "/site/pack/luarocks/opt/duet.nvim",
  }
  copy("lua", layout.share)
  for _, dir in ipairs(opts.bridge == false and { "plugin", "doc" } or { "bridge", "plugin", "doc" }) do
    copy(dir, layout.rock .. "/" .. dir)
  end
  vim.fn.mkdir(vim.fs.dirname(layout.link), "p")
  assert(vim.uv.fs_symlink(layout.rock, layout.link))
  vim.fn.mkdir(tree .. "/rocks_rtp", "p")
  assert(vim.uv.fs_symlink(layout.share, tree .. "/rocks_rtp/lua"))
  local found = child.lua(
    [[
    local checkout, site, share, rocks_rtp = ...
    -- The checkout's entry, which tests/minimal_init.lua prepended, and its :Duet.
    local kept = vim.tbl_filter(function(dir)
      return vim.fs.normalize(dir) ~= checkout
    end, vim.opt.runtimepath:get())
    vim.opt.runtimepath = kept
    pcall(vim.api.nvim_del_user_command, "Duet")
    vim.g.loaded_duet = nil
    vim.opt.packpath:prepend(site)
    vim.cmd("packadd duet.nvim")
    package.path = ("%s/?.lua;%s/?/init.lua;%s"):format(share, share, package.path)
    vim.opt.runtimepath:append(rocks_rtp)
    return {
      on_rtp = vim.tbl_map(function(path)
        return vim.uv.fs_realpath(path) or path
      end, vim.api.nvim_get_runtime_file("lua/duet/launch.lua", true)),
      command = vim.fn.exists(":Duet") == 2,
    }
  ]],
    { CHECKOUT, tree .. "/site", layout.share, tree .. "/rocks_rtp" }
  )
  -- duet's modules are on 'runtimepath' only through rocks_rtp: the tree's, not the checkout's.
  eq(found, { on_rtp = { real(layout.share) .. "/duet/launch.lua" }, command = true })
  e.setup_agent(child)
  -- duet.launch was loaded from the tree.
  layout.lua_dir = child.lua_get("require('duet.launch').lua_dir()")
  eq(real(layout.lua_dir), real(layout.share))
  return layout
end

---The :checkhealth duet report, which finds duet's check through rocks_rtp.
---@return string
local function checkhealth()
  child.cmd("checkhealth duet")
  return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

---@param text string
---@param needle string
---@return boolean
local function has(text, needle)
  return text:find(needle, 1, true) ~= nil
end

T[":Duet starts the agent, which gets where duet's modules are; the health shows the rock's version and bridge"] = function()
  local layout = install()
  -- The rock's bridge, through rocks.nvim's link, not the checkout's.
  local bridge = layout.link .. "/bridge/mcp.lua"
  eq(child.lua_get("require('duet.launch').bridge_command()[3]"), bridge)
  eq(real(bridge), real(layout.rock .. "/bridge/mcp.lua"))
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_terminal(child, "fake>")
  local info = e.wait_for_info(child)
  eq(info.env.DUET_LUA_DIR, layout.lua_dir)
  local report = checkhealth()
  eq(has(report, "version: " .. VERSION), true)
  eq(has(report, "OK MCP bridge: " .. bridge), true)
end

T["the rock's bridge answers initialize with the rock's version, and duet_ping"] = function()
  local layout = install()
  local command = child.lua_get("require('duet.launch').bridge_command()")
  eq(real(command[3]), real(layout.rock .. "/bridge/mcp.lua"))
  local bridge = e.start_bridge(child, { command = command, env = { DUET_LUA_DIR = layout.lua_dir } })
  eq(bridge:initialize().serverInfo, { name = "duet", version = VERSION })
  bridge:request(2, "tools/call", { name = "duet_ping", arguments = vim.empty_dict() })
  local result = bridge:wait_response(2).result
  eq(result.isError, false)
  eq(vim.startswith(result.content[1].text, "pong"), true)
  bridge:assert_clean()
end

T["the rock's hook bridge runs a hook"] = function()
  local layout = install()
  child.lua([[
    require("duet.broker").register_hook({
      name = "test",
      handler = function(payload)
        return { stdout = "got " .. tostring(payload.n), exit_code = 2 }
      end,
    })
  ]])
  local command = child.lua_get("require('duet.launch').hook_command('test')")
  eq(command[3], layout.link .. "/bridge/hook.lua")
  local hook = e.start_hook(child, "test", '{"n":7}', { command = command, env = { DUET_LUA_DIR = layout.lua_dir } })
  eq({ hook:wait_exit(), hook.stdout, hook.stderr }, { 2, "got 7", "" })
end

T["no bridge anywhere: the health has the error, and :Duet starts the agent with one notification"] = function()
  install({ bridge = false })
  local report = checkhealth()
  eq(has(report, "ERROR MCP bridge not found: no bridge/mcp.lua next to duet's Lua modules"), true)
  -- The version comes from the bridge's path: none here.
  eq(has(report, "version: dev"), true)
  child.cmd("enew")
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_terminal(child, "fake>")
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(
    has(notes[1].msg, "the MCP bridge (bridge/mcp.lua) is neither next to duet's Lua modules nor on 'runtimepath'"),
    true
  )
end

return T
