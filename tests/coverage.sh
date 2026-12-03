#!/bin/sh
# Line coverage of both suites: `sh tests/coverage.sh`, called by `mise run coverage` (after the
# deps and deps:coverage tasks, which put mini.nvim and the luacov rocks in .tests/).
#
# Runs the unit and then the acceptance suite with DUET_COVERAGE=1, so every process the tests
# start (the runner, each child Neovim, each bridge) saves its own stats under
# .tests/coverage/stats/ (see tests/linecov.lua). Then it merges them and writes, under
# .tests/coverage/: lcov.info (LCOV) and summary.txt (per file and total, also printed).
#
# Exits 1 when a suite failed (after the report), 2 when the report failed.
set -u
# The paths below are from the repo root.
cd "$(dirname "$0")/.." || exit 2
trap 'exit 130' INT
trap 'exit 143' TERM
rm -rf .tests/coverage
code=0
DUET_COVERAGE=1 sh tests/run.sh unit || code=1
DUET_COVERAGE=1 sh tests/run.sh e2e || code=1
${DUET_NVIM_BIN:-nvim} --clean -l tests/linecov.lua report || exit 2
exit $code
