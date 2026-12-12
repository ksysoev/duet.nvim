#!/bin/sh
# Build the scratch project a demo tape records in, at /tmp/duet-demo, a neutral path (it shows in
# Claude Code's banner: /private/tmp/duet-demo on macOS). The tapes cd there.
#
#   sh demo/project.sh review        -- duet.nvim itself at the parent of PR #554 (REVIEW_BASE), with
#                                       the PR's change (REVIEW_CHANGE) applied, uncommitted
#   sh demo/project.sh walkthrough   -- duet.nvim itself at the parent of PR #502 (WALKTHROUGH_BASE),
#                                       with the PR's change (WALKTHROUGH_CHANGE) applied, uncommitted
#   sh demo/project.sh plan          -- duet.nvim itself at PLAN_BASE, before issue #453 (the MCP
#                                       tool set_quickfix), which Claude plans; Claude Code's plans
#                                       directory in the scene (plans/, ignored)
#
# A scene's commits come from this checkout when it has them, else from GitHub. A fixture notes
# the scene's commit (demo/render.sh reads it here: project.sh commit <scene>).
set -eu

# PR #554 (Review: drop the annotator's WinResized on each render): its merge commit and parent.
REVIEW_BASE=53b990ee910121ea0d3e57f892cfc2562ce64b29
REVIEW_CHANGE=3ef1ee21b12312d94efd3a86a78f28ce1af03f41
# PR #502 (Add Terminal mode to <Plug>(duet-toggle) and <Plug>(duet-close)): its merge commit and
# parent.
WALKTHROUGH_BASE=117559ac6d4d497730e08cf4d84cdd7b2945f9a6
WALKTHROUGH_CHANGE=2feb26e970b4c10a57f1a754c1d83a2cc024a57c
# Issue #453 (MCP tool: set_quickfix) is not done at this commit (#603's merge).
PLAN_BASE=281f5442f35dd44c64d6c8571ae9ed4ec45122df
URL=https://github.com/ksysoev/duet.nvim.git

repo=$(cd "$(dirname "$0")/.." && pwd)
scene=${1:?usage: project.sh review|walkthrough|plan, or project.sh commit <scene>}
if [ "$scene" = commit ]; then
  case "${2:-}" in
  review) echo "$REVIEW_BASE" ;;
  walkthrough) echo "$WALKTHROUGH_BASE" ;;
  plan) echo "$PLAN_BASE" ;;
  *) echo "none" ;;
  esac
  exit 0
fi
dir=/tmp/duet-demo

# change: the commit whose diff from base is applied, uncommitted (none: base as it is).
change=""
case "$scene" in
review)
  base=$REVIEW_BASE
  change=$REVIEW_CHANGE
  ;;
walkthrough)
  base=$WALKTHROUGH_BASE
  change=$WALKTHROUGH_CHANGE
  ;;
plan)
  base=$PLAN_BASE
  ;;
*)
  echo "project.sh: unknown scene '$scene' (review, walkthrough or plan)" >&2
  exit 1
  ;;
esac

rm -rf "$dir"
src=$repo
if ! git -C "$repo" cat-file -e "${change:-$base}^{commit}" 2>/dev/null; then
  src=$URL
fi
git clone --quiet --no-checkout "$src" "$dir"
cd "$dir"
git remote remove origin
git config user.name "duet demo"
git config user.email "demo@example.com"
git config commit.gpgsign false
git checkout --quiet -B main "$base"
# The change Claude "has made": the tape asks Claude to have it reviewed, or to walk the user
# through it.
if [ -n "$change" ]; then
  git diff "$base" "$change" >.git/demo-change.patch
  git apply .git/demo-change.patch
  rm .git/demo-change.patch
fi
if [ "$scene" = plan ]; then
  # Claude Code writes its plan in the scene (plansDirectory, a project setting: the take reads
  # only those), not in its home: the plan file's path, which the take shows and the fixture
  # records, is then a neutral one, the same on every machine (demo/mock.lua changes only its
  # name, which Claude Code picks at random). Both stay out of git status.
  mkdir -p .claude
  printf '{\n  "plansDirectory": "plans"\n}\n' >.claude/settings.json
  printf '.claude/\nplans/\n' >>.git/info/exclude
fi
# Only main's history: the clone's other refs go, and so do objects nothing reaches.
git for-each-ref --format='%(refname)' | grep -v '^refs/heads/main$' | while read -r ref; do
  git update-ref -d "$ref"
done
git reflog expire --expire=now --all
git gc --quiet --prune=now
