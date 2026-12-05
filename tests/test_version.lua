local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local function version()
  return require("duet.version")
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

-- parse() --------------------------------------------------------------------

local parse_cases = {
  {
    "a rocks.nvim path",
    "/home/u/.local/share/nvim/rocks/lib/luarocks/rocks-5.1/duet.nvim/0.1.0-1/bridge",
    "0.1.0",
  },
  { "a luarocks tree path", "/usr/local/lib/luarocks/rocks-5.1/duet.nvim/1.2.3-2", "1.2.3" },
  { "a luarocks tree path with a trailing /", "/usr/local/lib/luarocks/rocks-5.1/duet.nvim/1.2.3-2/", "1.2.3" },
  { "a prerelease", "/t/lib/luarocks/rocks-5.1/duet.nvim/0.2.0-rc.1-1/bridge", "0.2.0-rc.1" },
  { "a Windows path", [[C:\t\lib\luarocks\rocks-5.1\duet.nvim\0.3.0-1\bridge]], "0.3.0" },
  { "another Lua's tree", "/t/lib/luarocks/rocks-5.4/duet.nvim/0.4.0-1/bridge", "0.4.0" },
  { "a git checkout", "/home/u/src/duet.nvim/bridge", nil },
  { "duet.nvim but no version", "/x/lib/luarocks/rocks-5.1/duet.nvim/bridge", nil },
  { "a version without a revision", "/x/lib/luarocks/rocks-5.1/duet.nvim/0.1.0/bridge", nil },
  { "another rock", "/x/lib/luarocks/rocks-5.1/other.nvim/1.0-1/bridge", nil },
  { "duet.nvim not under rocks-*", "/x/pack/duet.nvim/0.1.0-1/bridge", nil },
  { "nil", nil, nil },
}

T["parse()"] = MiniTest.new_set({ parametrize = parse_cases })

T["parse()"]["%s"] = function(_, path, want)
  eq(version().parse(path), want)
end

-- get() ----------------------------------------------------------------------

T["get()"] = MiniTest.new_set()

T["get()"]["is dev in a git checkout"] = function()
  eq(version().get(), "dev")
end

T["get()"]["reads a rock's install path"] = function()
  eq(version().get("/nonexistent/lib/luarocks/rocks-5.1/duet.nvim/0.0.1-1/bridge"), "0.0.1")
  eq(version().get("/nonexistent/duet.nvim/bridge"), "dev")
end

T["get()"]["resolves a symlink to the rock's directory, as rocks.nvim's :packadd one"] = function()
  local tree = h.tmp_dir()
  local rock = tree .. "/lib/luarocks/rocks-5.1/duet.nvim/0.0.1-1"
  vim.fn.mkdir(rock .. "/bridge", "p")
  vim.fn.mkdir(tree .. "/site/pack/luarocks/opt", "p")
  local link = tree .. "/site/pack/luarocks/opt/duet.nvim"
  assert(vim.uv.fs_symlink(rock, link))
  eq(version().parse(link .. "/bridge"), nil)
  eq(version().get(link .. "/bridge"), "0.0.1")
end

return T
