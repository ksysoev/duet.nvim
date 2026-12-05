#!/bin/sh
# Render the README's demo clips from the VHS tapes in demo/ (mise run demo):
#   demo/out/hero.gif          -- the review loop (about 15 s with quick model replies)
#   demo/out/drive.gif         -- the agent driving the editor (about 25 s)
#   demo/out/walkthrough.gif   -- the agent's walkthrough of its change, a note handed back (about
#                                 30 s)
# The tapes record while Claude works, so a slow reply makes a longer clip: record it again.
# Needs vhs (brew install vhs: brings ttyd and ffmpeg), nvim and a logged-in claude. Each take
# runs a real Claude Code session in a scratch project at /tmp/duet-demo and makes model calls.
#
#   sh demo/render.sh                 -- every clip
#   sh demo/render.sh hero            -- one of them (hero, drive, walkthrough)
# DUET_DEMO_MODEL picks Claude's model (default sonnet).
set -eu

cd "$(dirname "$0")/.."
repo=$(pwd)

missing=""
for tool in vhs ttyd ffmpeg nvim claude git; do
  command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [ -n "$missing" ]; then
  echo "demo: missing:$missing" >&2
  echo "demo: install vhs with 'brew install vhs' (it brings ttyd and ffmpeg), and Claude Code" >&2
  echo "demo: (https://docs.anthropic.com/en/docs/claude-code), logged in (run 'claude' once)" >&2
  exit 1
fi

scenes=${*:-hero drive walkthrough}
for scene in $scenes; do
  case "$scene" in
  hero | drive | walkthrough) ;;
  *)
    echo "demo: unknown clip '$scene' (hero, drive or walkthrough)" >&2
    exit 1
    ;;
  esac
done

# Neovim's own state (duet's review store, history, log; Claude's plugin directory, see
# demo/init.lua) apart from the user's, empty each take.
export NVIM_APPNAME=duet-demo
state=$(nvim --clean --headless +'lua io.stdout:write(vim.fn.stdpath("state"))' +qa)
if [ -z "$state" ]; then
  echo "demo: could not read Neovim's state directory" >&2
  exit 1
fi
export DUET_DEMO_INIT="$repo/demo/init.lua"

mkdir -p demo/out
for scene in $scenes; do
  echo "demo: recording $scene"
  rm -rf "$state/duet" "$state/claude-plugins"
  sh demo/project.sh "$scene"
  vhs "demo/$scene.tape"
done
echo "demo: done, see demo/out/"
