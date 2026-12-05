#!/bin/sh
# Run a mini.test suite headless: `sh tests/run.sh <suite> [<file>...]`, with <suite> one of
#   unit  -- unit and integration tests: tests/**/test_*.lua but tests/e2e/
#   e2e   -- acceptance tests: tests/e2e/**/test_*.lua
# and the files, if given, paths from the repo root (e.g. tests/test_send.lua): only those run,
# and each must be a test file of the suite. Called by `mise run test` and `mise run test:e2e`,
# which pass their arguments on (`mise run test tests/test_send.lua`).
#
# Environment (see tests/runner.lua):
#   DUET_TEST_TIMES=1        after the run, print each file's time and case count
#   DUET_TEST_TIMES=<x>.lua  print them and write them to <x>.lua
#
# The runner gets its own XDG dirs, so in-process tests leave the real stdpath()s alone
# (child Neovims are isolated by tests/helpers.lua). It also runs without the variables duet
# gives an agent ($NVIM, $DUET_SESSION, $DUET_LOG_LEVEL, $DUET_LUA_DIR), so a run from a duet
# agent's terminal, or a shell with DUET_LOG_LEVEL=debug, sees what CI sees; the runner and the
# child Neovims and bridges it starts inherit that. A test that needs one sets it itself.
set -u
unset NVIM DUET_SESSION DUET_LOG_LEVEL DUET_LUA_DIR
if [ $# -lt 1 ]; then
  echo "usage: sh tests/run.sh unit|e2e [<file>...]" >&2
  exit 2
fi
suite=$1
shift
# The files go through the env, one per line, so they need no Lua quoting.
files=$(printf '%s\n' "$@")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -m 700 "$dir/run"
code=0
DUET_TEST_SUITE="$suite" DUET_TEST_FILES="$files" \
  XDG_CONFIG_HOME="$dir/config" XDG_DATA_HOME="$dir/data" XDG_STATE_HOME="$dir/state" \
  XDG_CACHE_HOME="$dir/cache" XDG_RUNTIME_DIR="$dir/run" \
  ${DUET_NVIM_BIN:-nvim} --headless --noplugin -u tests/minimal_init.lua \
  -c "lua dofile('tests/runner.lua').main()" ||
  code=$?
exit $code
