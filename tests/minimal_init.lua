-- Minimal init for tests and manual checks: `nvim --clean -u tests/minimal_init.lua`.
-- Adds the plugin and mini.nvim (cloned into .tests/ on first use) to 'runtimepath'.
-- It does not run tests; `mise run test` calls MiniTest.run() itself.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

-- Line coverage, only with DUET_COVERAGE=1 (`mise run coverage`, tests/linecov.lua): started
-- first, so it counts the plugin from its first line. Without it, nothing is loaded.
if vim.env.DUET_COVERAGE == "1" then
  local started, err = dofile(root .. "/tests/linecov.lua").start()
  if not started then
    vim.api.nvim_echo({ { "minimal_init: " .. tostring(err) } }, true, { err = true })
    vim.cmd("cquit 1")
  end
end

local mini_path = root .. "/.tests/mini.nvim"

if not vim.uv.fs_stat(mini_path) then
  local result = vim
    .system({
      "git",
      "clone",
      "--filter=blob:none",
      "--depth",
      "1",
      "--branch",
      "stable",
      "https://github.com/nvim-mini/mini.nvim",
      mini_path,
    })
    :wait()
  if result.code ~= 0 then
    vim.api.nvim_echo(
      { { "minimal_init: failed to clone mini.nvim: " .. (result.stderr or "") } },
      true,
      { err = true }
    )
    vim.cmd("cquit 1")
  end
end

vim.opt.runtimepath:prepend(mini_path)
vim.opt.runtimepath:prepend(root)

-- codediff.nvim, for the codediff renderer's tests: a checkout with its library built or
-- installed (`mise run deps:codediff`). Without it those cases are skipped. Child Neovims
-- inherit the variable. Set VSCODE_DIFF_NO_AUTO_INSTALL=1 too, so it never downloads.
local codediff = vim.env.DUET_TEST_CODEDIFF
if codediff and codediff ~= "" then
  vim.opt.runtimepath:append(vim.fn.fnamemodify(codediff, ":p"))
end
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"

-- --noplugin (used by the test task) skips plugin/ scripts; load ours explicitly.
vim.cmd("runtime! plugin/duet.lua")

require("mini.test").setup()
