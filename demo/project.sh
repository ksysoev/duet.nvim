#!/bin/sh
# Build the scratch project a demo tape records in, at /tmp/duet-demo, a neutral path (it shows in
# Claude Code's banner: /private/tmp/duet-demo on macOS). The tapes cd there.
#
#   sh demo/project.sh review        -- duet.nvim itself at the parent of PR #554 (REVIEW_BASE), with
#                                       the PR's change (REVIEW_CHANGE) applied, uncommitted
#   sh demo/project.sh drive         -- cart.lua committed, a clean tree
#   sh demo/project.sh walkthrough   -- cart.lua and checkout.lua committed, plus an uncommitted
#                                       change across both to walk through
#
# The review scene's commits come from this checkout when it has them, else from GitHub. A
# fixture notes the scene's commit (demo/render.sh reads it here: project.sh commit <scene>).
set -eu

# PR #554 (Review: drop the annotator's WinResized on each render): its merge commit and parent.
REVIEW_BASE=53b990ee910121ea0d3e57f892cfc2562ce64b29
REVIEW_CHANGE=3ef1ee21b12312d94efd3a86a78f28ce1af03f41
REVIEW_URL=https://github.com/ksysoev/duet.nvim.git

repo=$(cd "$(dirname "$0")/.." && pwd)
scene=${1:?usage: project.sh review|drive|walkthrough, or project.sh commit <scene>}
if [ "$scene" = commit ]; then
  case "${2:-}" in
  review) echo "$REVIEW_BASE" ;;
  *) echo "none" ;;
  esac
  exit 0
fi
dir=/tmp/duet-demo

rm -rf "$dir"
case "$scene" in
review)
  src=$repo
  if ! git -C "$repo" cat-file -e "$REVIEW_CHANGE^{commit}" 2>/dev/null; then
    src=$REVIEW_URL
  fi
  git clone --quiet --no-checkout "$src" "$dir"
  cd "$dir"
  git remote remove origin
  git config user.name "duet demo"
  git config user.email "demo@example.com"
  git config commit.gpgsign false
  git checkout --quiet -B main "$REVIEW_BASE"
  # The change Claude "has made": the tape asks Claude to have it reviewed.
  git diff "$REVIEW_BASE" "$REVIEW_CHANGE" >.git/demo-change.patch
  git apply .git/demo-change.patch
  rm .git/demo-change.patch
  # Only main's history: the clone's other refs go, and so do objects nothing reaches.
  git for-each-ref --format='%(refname)' | grep -v '^refs/heads/main$' | while read -r ref; do
    git update-ref -d "$ref"
  done
  git reflog expire --expire=now --all
  git gc --quiet --prune=now
  exit 0
  ;;
esac

mkdir -p "$dir"
cd "$dir"
git init --quiet --initial-branch=main
git config user.name "duet demo"
git config user.email "demo@example.com"
git config commit.gpgsign false

case "$scene" in
drive)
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
walkthrough)
  cat >cart.lua <<'EOF'
local M = {}

---The total of a cart.
function M.total(items)
  local sum = 0
  for _, item in ipairs(items) do
    sum = sum + item.price * item.qty
  end
  return sum
end

return M
EOF
  cat >checkout.lua <<'EOF'
local cart = require("cart")

local M = {}

---The receipt of a cart, one line.
function M.receipt(items)
  return ("Total: %.2f"):format(cart.total(items))
end

return M
EOF
  git add cart.lua checkout.lua
  git commit --quiet -m "Add cart and checkout"
  # The change Claude "has made": a coupon, in cart.lua and passed through checkout.lua. The tape
  # asks Claude to walk the user through it.
  cat >cart.lua <<'EOF'
local M = {}

---A coupon's discount: a percentage off the sum.
function M.discount(sum, coupon)
  if not coupon then
    return 0
  end
  return sum * coupon.percent / 100
end

---The total of a cart, after any coupon.
function M.total(items, coupon)
  local sum = 0
  for _, item in ipairs(items) do
    sum = sum + item.price * item.qty
  end
  return sum - M.discount(sum, coupon)
end

return M
EOF
  cat >checkout.lua <<'EOF'
local cart = require("cart")

local M = {}

---The receipt of a cart, one line.
function M.receipt(items, coupon)
  local total = cart.total(items, coupon)
  if coupon then
    return ("Total: %.2f (coupon %s)"):format(total, coupon.code)
  end
  return ("Total: %.2f"):format(total)
end

return M
EOF
  ;;
*)
  echo "project.sh: unknown scene '$scene' (review, drive or walkthrough)" >&2
  exit 1
  ;;
esac
