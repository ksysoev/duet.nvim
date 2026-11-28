-- Checks of the e2e harness itself (tests/e2e/helpers.lua): what its own cases rely on.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local FILE = "tests/e2e/test_harness.lua"
local STALE_CASE = { desc = { FILE, "harness", "artifacts from an earlier run are removed" } }

local T, child = e.new_set({
  hooks = {
    -- Plant what an earlier failed run of the case below would have left.
    pre_once = function()
      local dir = e.case_dir(STALE_CASE)
      vim.fn.mkdir(dir, "p")
      local file = assert(io.open(vim.fs.joinpath(dir, "screen.txt"), "w"))
      file:write("stale")
      file:close()
    end,
  },
})

T["harness"] = MiniTest.new_set()

T["harness"]["artifacts from an earlier run are removed"] = function()
  eq(vim.uv.fs_stat(e.case_dir(STALE_CASE)), nil)
  eq(child.is_running(), true)
end

-- The fake agent's own parser, fed bytes straight into its terminal: an SS3 key (F1), a
-- backspace over a two-byte character, and a lone ESC that more bytes follow only later.
T["harness"]["the fake agent parses keys as a terminal sends them"] = function()
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "fake>")
  child.lua([[
    local job = require("duet.terminal").current().job
    vim.api.nvim_chan_send(job, "\27OPx" .. "\195\169\127y" .. "\27")
    vim.defer_fn(function()
      vim.api.nvim_chan_send(job, "z\r")
    end, 200)
  ]])
  e.wait_for_terminal(child, "echo: xyz")
  eq(e.record(child), "\27OPx\195\169\127y\27z\r")
end

T["harness"]["case directories"] = MiniTest.new_set({
  parametrize = {
    -- Same first 100 characters once sanitized: only the hash tells them apart.
    { { desc = { FILE, ("x"):rep(120) .. "a" } }, { desc = { FILE, ("x"):rep(120) .. "b" } } },
    -- Same description, other parameters.
    { { desc = { FILE, "case" }, args = { 1 } }, { desc = { FILE, "case" }, args = { 2 } } },
    -- Names that sanitize to the same text.
    { { desc = { FILE, "a b" } }, { desc = { FILE, "a/b" } } },
  },
})

T["harness"]["case directories"]["differ between cases"] = function(a, b)
  local dir_a, dir_b = e.case_dir(a), e.case_dir(b)
  eq(dir_a ~= dir_b, true)
  for _, dir in ipairs({ dir_a, dir_b }) do
    eq(vim.fs.dirname(dir), vim.fs.normalize(e.artifacts_dir()):gsub("/$", ""))
    eq(#vim.fs.basename(dir) <= 113, true)
  end
end

return T
