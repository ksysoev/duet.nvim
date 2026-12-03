#!/bin/sh
# Build the scratch project a demo tape records in: a tiny git repo at /tmp/duet-demo, a neutral
# path (it shows in Claude Code's banner: /private/tmp/duet-demo on macOS). The tapes cd there.
#
#   sh demo/project.sh hero          -- greet.lua committed, plus an uncommitted change to review
#   sh demo/project.sh walkthrough   -- cart.lua committed, a clean tree
set -eu

scene=${1:?usage: project.sh hero|walkthrough}
dir=/tmp/duet-demo

rm -rf "$dir"
mkdir -p "$dir"
cd "$dir"
git init --quiet --initial-branch=main
git config user.name "duet demo"
git config user.email "demo@example.com"
git config commit.gpgsign false

case "$scene" in
hero)
  cat >greet.lua <<'EOF'
local M = {}

---Greet someone by name.
function M.greet(name)
  return "Hello, " .. name .. "!"
end

return M
EOF
  git add greet.lua
  git commit --quiet -m "Add greet"
  # The change Claude "has made": the tape asks Claude to have it reviewed.
  cat >greet.lua <<'EOF'
local M = {}

---Greet someone by name.
function M.greet(name)
  return "Hello, " .. name .. "!"
end

---Say goodbye to someone.
function M.farewell(name)
  return "bye " .. name
end

return M
EOF
  ;;
walkthrough)
  cat >cart.lua <<'EOF'
local M = {}

---The price of one cart line.
local function line_price(item)
  return item.price * item.qty
end

---The total of a cart, after any discount.
function M.total(items, member)
  local sum = 0
  for _, item in ipairs(items) do
    sum = sum + line_price(item)
  end
  if member then
    sum = sum * 0.9
  end
  return sum
end

return M
EOF
  git add cart.lua
  git commit --quiet -m "Add cart totals"
  ;;
*)
  echo "project.sh: unknown scene '$scene' (hero or walkthrough)" >&2
  exit 1
  ;;
esac
