#!/bin/sh
# Run one mini.test suite headless: `sh tests/run.sh <glob>`, with <glob> relative to tests/,
# e.g. 'test_*.lua' (unit and integration tests) or 'e2e/**/test_*.lua' (acceptance tests).
# Called by `mise run test` and `mise run test:e2e`.
#
# The runner gets its own XDG dirs, so in-process tests leave the real stdpath()s alone
# (child Neovims are isolated by tests/helpers.lua).
set -u
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT INT TERM
mkdir -m 700 "$dir/run"
# The files to run: the glob under tests/, read from the env so it needs no Lua quoting. A
# glob that matches nothing is an error, not a suite that passes with no cases.
run="lua local files = vim.fn.globpath('tests', vim.env.DUET_TEST_GLOB, true, true)
if #files == 0 then
  local msg = 'tests/run.sh: no test files match tests/' .. vim.env.DUET_TEST_GLOB .. '\n'
  vim.api.nvim_echo({ { msg } }, true, { err = true })
  vim.cmd('cquit 2')
end
MiniTest.run({ collect = { find_files = function() return files end } })"
code=0
DUET_TEST_GLOB="$1" \
  XDG_CONFIG_HOME="$dir/config" XDG_DATA_HOME="$dir/data" XDG_STATE_HOME="$dir/state" \
  XDG_CACHE_HOME="$dir/cache" XDG_RUNTIME_DIR="$dir/run" \
  ${DUET_NVIM_BIN:-nvim} --headless --noplugin -u tests/minimal_init.lua \
  -c "$run" ||
  code=$?
rm -rf "$dir"
exit $code
