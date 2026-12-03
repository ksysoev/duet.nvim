#!/bin/sh
# Render the README's demo clips from the VHS tapes in demo/ (mise run demo):
#   demo/out/hero.gif          -- the review loop, at most 20 s
#   demo/out/walkthrough.mp4   -- the agent driving the editor, about 60 s
# Needs vhs (brew install vhs: brings ttyd and ffmpeg), nvim and a logged-in claude. Each take
# runs a real Claude Code session in a scratch project at /tmp/duet-demo and makes model calls.
#
#   sh demo/render.sh                 -- both clips
#   sh demo/render.sh hero            -- one of them (hero, walkthrough)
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

scenes=${*:-hero walkthrough}
for scene in $scenes; do
  case "$scene" in
  hero | walkthrough) ;;
  *)
    echo "demo: unknown clip '$scene' (hero or walkthrough)" >&2
    exit 1
    ;;
  esac
done

# Neovim's own state (duet's review store, history, log; Claude's plugin directory, see
# demo/init.lua) apart from the user's, empty each take.
export NVIM_APPNAME=duet-demo
state=$(nvim --clean --headless +'lua io.stdout:write(vim.fn.stdpath("state"))' +qa)
export DUET_DEMO_INIT="$repo/demo/init.lua"
# Started from inside a Claude Code session, the agent would see that session's variables.
for var in $(env | sed -n 's/^\(CLAUDE[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "$var"
done

mkdir -p demo/out
for scene in $scenes; do
  echo "demo: recording $scene"
  rm -rf "$state/duet" "$state/claude-plugins"
  sh demo/project.sh "$scene"
  vhs "demo/$scene.tape"
done
echo "demo: done, see demo/out/"
