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
#   sh demo/project.sh review-pr     -- duet.nvim itself at the base of PR #572 (REVIEW_PR_BASE), which
#                                       Claude reviews: its origin a local repository (ORIGIN) that
#                                       serves main and the PR's head (refs/pull/572/head) as GitHub
#                                       would, so git fetches it offline; Claude's commands find the
#                                       demo's fake gh (demo/gh.lua, set up by render.sh in GH_DIR)
#                                       first on their PATH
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
# PR #572 (open_file: refuse a path that is not a regular file): its base (main when it was opened,
# its merge commit's parent) and its head.
REVIEW_PR_BASE=832f6ce662b3254dcbcf3ed7583491854b104ae6
REVIEW_PR_HEAD=47a2687c5b2ce5c7b8aebec1f4442ceff64d7431
REVIEW_PR=572
# The review-pr scene's origin, and the fake gh's directory (demo/render.sh fills it): neutral paths.
ORIGIN=/tmp/duet-demo-origin.git
GH_DIR=/tmp/duet-demo-gh
URL=https://github.com/ksysoev/duet.nvim.git

repo=$(cd "$(dirname "$0")/.." && pwd)
scene=${1:?usage: project.sh review|walkthrough|plan|review-pr, or project.sh commit <scene>}
if [ "$scene" = commit ]; then
  case "${2:-}" in
  review) echo "$REVIEW_BASE" ;;
  walkthrough) echo "$WALKTHROUGH_BASE" ;;
  plan) echo "$PLAN_BASE" ;;
  review-pr) echo "$REVIEW_PR_BASE" ;;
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
review-pr)
  base=$REVIEW_PR_BASE
  ;;
*)
  echo "project.sh: unknown scene '$scene' (review, walkthrough, plan or review-pr)" >&2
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
if [ "$scene" = review-pr ]; then
  # The PR's repository, as GitHub serves it: main at the PR's base, and the PR's head under
  # refs/pull/<n>/head. Pushed from this checkout when it has the head, else fetched from GitHub.
  rm -rf "$ORIGIN"
  git init --quiet --bare "$ORIGIN"
  from=$repo
  if ! git -C "$repo" cat-file -e "$REVIEW_PR_HEAD^{commit}" 2>/dev/null; then
    from=$(mktemp -d)
    git init --quiet --bare "$from"
    git -C "$from" fetch --quiet "$URL" "$REVIEW_PR_BASE" "refs/pull/$REVIEW_PR/head"
  fi
  git -C "$from" push --quiet "$ORIGIN" "$REVIEW_PR_BASE:refs/heads/main" \
    "$REVIEW_PR_HEAD:refs/pull/$REVIEW_PR/head"
  [ "$from" = "$repo" ] || rm -rf "$from"
  git remote add origin "$ORIGIN"
  # The fake gh first on the PATH of Claude's commands: a SessionStart hook (a project setting: the
  # take reads only those) adds it to Claude Code's session environment, which each command runs
  # after the user's shell startup files (which may put the real gh first). Out of git status.
  mkdir -p .claude
  cat >.claude/settings.json <<EOF
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          { "type": "command", "command": "echo 'export PATH=\"$GH_DIR:\$PATH\"' >>\"\$CLAUDE_ENV_FILE\"" }
        ]
      }
    ]
  }
}
EOF
  printf '.claude/\n' >>.git/info/exclude
fi
# Only main's history (the review-pr scene's origin keeps its refs; its clone's are gone): the clone's other refs go, and so do objects nothing reaches.
git for-each-ref --format='%(refname)' | grep -v '^refs/heads/main$' | while read -r ref; do
  git update-ref -d "$ref"
done
git reflog expire --expire=now --all
git gc --quiet --prune=now
