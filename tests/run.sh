#!/bin/sh
# Run one mini.test suite headless: `sh tests/run.sh <glob> [<exclude>]`, with <glob> relative
# to tests/ and <exclude> a directory under tests/ whose files are left out, e.g.
#   sh tests/run.sh '**/test_*.lua' e2e    -- unit and integration tests
#   sh tests/run.sh 'e2e/**/test_*.lua'    -- acceptance tests
# Called by `mise run test` and `mise run test:e2e`.
#
# The runner gets its own XDG dirs, so in-process tests leave the real stdpath()s alone
# (child Neovims are isolated by tests/helpers.lua).
set -u
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -m 700 "$dir/run"
# The files to run, read from the env so they need no Lua quoting. A glob that matches
# nothing is an error, not a suite that passes with no cases. An error here quits: left
# alone, it would leave the headless Neovim waiting.
run="lua local ok, files = pcall(function()
  local glob, exclude = vim.env.DUET_TEST_GLOB, vim.env.DUET_TEST_EXCLUDE
  local found = vim.tbl_filter(function(file)
    return not exclude or not vim.startswith(file, 'tests/' .. exclude .. '/')
  end, vim.fn.globpath('tests', glob, true, true))
  assert(#found > 0, 'no test files match tests/' .. glob)
  return found
end)
if not ok then
  vim.api.nvim_echo({ { 'tests/run.sh: ' .. tostring(files) .. '\n' } }, true, { err = true })
  vim.cmd('cquit 2')
end
MiniTest.run({ collect = { find_files = function() return files end } })"
code=0
DUET_TEST_GLOB="$1" DUET_TEST_EXCLUDE="${2:-}" \
  XDG_CONFIG_HOME="$dir/config" XDG_DATA_HOME="$dir/data" XDG_STATE_HOME="$dir/state" \
  XDG_CACHE_HOME="$dir/cache" XDG_RUNTIME_DIR="$dir/run" \
  ${DUET_NVIM_BIN:-nvim} --headless --noplugin -u tests/minimal_init.lua \
  -c "$run" ||
  code=$?
exit $code
