#!/bin/sh
# The demo's dependencies, pinned here and nowhere else: the editor plugins (by commit), the terminal
# font (by release, its archive's checksum) and Claude Code (by npm version). Only the demo fetches
# them, never duet itself or its tests.
#
#   sh demo/deps.sh plugins <dir>   -- clone each plugin at its commit into <dir>/<name> (a 'packpath'
#                                      opt directory: demo/render.sh gives the demo's own, and
#                                      demo/init.lua runs :packadd); one already there is kept
#   sh demo/deps.sh font            -- install the font where VHS's browser finds it: ~/Library/Fonts
#                                      on macOS, $XDG_DATA_HOME/fonts (~/.local/share/fonts) on Linux
#                                      (mise run demo:font)
#   sh demo/deps.sh font-check      -- exit 1, naming what is missing, when the font is not installed
#   sh demo/deps.sh claude <dir>    -- install Claude Code at its version into <dir> (npm), unless it
#                                      is there; prints the path of its `claude`
#   sh demo/deps.sh claude-version  -- print the pinned Claude Code version
set -eu

# --- The pins --------------------------------------------------------------------------------
# <name> <repository> <commit>: the name is the directory demo/init.lua runs :packadd on.
# tokyonight.nvim v4.14.1, nvim-web-devicons of 2026-11-05, lualine.nvim of 2026-05-31;
# rubric.nvim's main of 2026-12-30 (for v0.3.0, not tagged yet: move it to the tag) and
# mermaid-text.lua v0.1.0, which draw the explain clip's diagram.
PLUGINS="
tokyonight.nvim https://github.com/folke/tokyonight.nvim 545d72cde6400835d895160ecb5853874fd5156d
nvim-web-devicons https://github.com/nvim-tree/nvim-web-devicons 0dc0cfb0c6858041174a53c7aa4adaf65e994b3c
lualine.nvim https://github.com/nvim-lualine/lualine.nvim 221ce6b2d999187044529f49da6554a92f740a96
rubric.nvim https://github.com/ksysoev/rubric.nvim 90a43caafac537b101a71d59bd37b763c8605130
mermaid-text.lua https://github.com/ksysoev/mermaid-text.lua f10200bde107775646f0c3931b14464ebc18df51
"
FONT_VERSION=v3.5.1
FONT_URL="https://github.com/ryanoasis/nerd-fonts/releases/download/$FONT_VERSION/JetBrainsMono.tar.xz"
FONT_SHA256=04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf
# The family the tapes set (Set FontFamily), and its files taken from the archive: the Mono
# variant, whose icons are one cell wide as a terminal draws them.
FONT_FAMILY="JetBrainsMono Nerd Font Mono"
FONT_FILES="JetBrainsMonoNerdFontMono-Regular.ttf JetBrainsMonoNerdFontMono-Bold.ttf JetBrainsMonoNerdFontMono-Italic.ttf JetBrainsMonoNerdFontMono-BoldItalic.ttf"
# The Claude Code a take runs, never the one on the user's PATH. A fixture notes the version it was
# recorded with: bump this with the fixtures recorded again (mise run demo:record <clip>) when
# replay breaks.
CLAUDE_VERSION=2.1.346
# ---------------------------------------------------------------------------------------------

die() {
  echo "demo: $*" >&2
  exit 1
}

# Clone each plugin at its pinned commit. A directory at another commit (an older pin) is cloned
# again.
plugins() {
  dir=${1:?usage: deps.sh plugins <dir>}
  mkdir -p "$dir"
  echo "$PLUGINS" | while read -r name url commit; do
    [ -n "$name" ] || continue
    target="$dir/$name"
    if [ "$(git -C "$target" rev-parse HEAD 2>/dev/null || true)" = "$commit" ]; then
      continue
    fi
    echo "demo: fetching $name at $(echo "$commit" | cut -c1-12)"
    rm -rf "$target"
    mkdir -p "$target"
    git -C "$target" init --quiet
    git -C "$target" fetch --quiet --depth 1 "$url" "$commit" || die "could not fetch $name ($url $commit)"
    git -C "$target" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
  done
}

# Where VHS's headless browser finds a user's fonts.
font_dir() {
  case "$(uname -s)" in
  Darwin) echo "$HOME/Library/Fonts" ;;
  *) echo "${XDG_DATA_HOME:-$HOME/.local/share}/fonts" ;;
  esac
}

# Whether every file of the font is installed: in the user's font directory, or (macOS) the
# system's, or (Linux) any directory fontconfig reads.
font_installed() {
  dir=$(font_dir)
  if [ "$(uname -s)" != Darwin ] && command -v fc-list >/dev/null 2>&1; then
    files=$(fc-list : file)
  else
    files=""
  fi
  for file in $FONT_FILES; do
    [ -f "$dir/$file" ] && continue
    [ -f "/Library/Fonts/$file" ] && continue
    case "$files" in
    */"$file"*) continue ;;
    esac
    return 1
  done
  return 0
}

font_check() {
  font_installed && return 0
  echo "demo: missing: the font $FONT_FAMILY ($FONT_VERSION)" >&2
  echo "demo: install it with 'mise run demo:font' (into $(font_dir))" >&2
  exit 1
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

font() {
  # macOS's tar reads .tar.xz on its own; GNU tar runs xz.
  tools="curl tar"
  [ "$(uname -s)" = Darwin ] || tools="$tools xz"
  for tool in $tools; do
    command -v "$tool" >/dev/null 2>&1 || die "missing: $tool"
  done
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "demo: downloading $FONT_FAMILY $FONT_VERSION"
  curl -fsSL -o "$tmp/font.tar.xz" "$FONT_URL" || die "could not download $FONT_URL"
  [ "$(sha256 "$tmp/font.tar.xz")" = "$FONT_SHA256" ] || die "$FONT_URL: checksum mismatch"
  # shellcheck disable=SC2086 # the file names are words
  tar -xJf "$tmp/font.tar.xz" -C "$tmp" $FONT_FILES || die "the archive lacks a file of $FONT_FILES"
  dir=$(font_dir)
  mkdir -p "$dir"
  for file in $FONT_FILES; do
    cp "$tmp/$file" "$dir/$file"
  done
  if [ "$(uname -s)" != Darwin ] && command -v fc-cache >/dev/null 2>&1; then
    fc-cache -f "$dir" >/dev/null
  fi
  echo "demo: installed $FONT_FAMILY $FONT_VERSION into $dir"
}

# Claude Code from npm (@anthropic-ai/claude-code, which brings the binary of this platform) into
# <dir>, kept while it is at the pinned version.
claude() {
  dir=${1:?usage: deps.sh claude <dir>}
  bin="$dir/node_modules/.bin/claude"
  if [ ! -x "$bin" ] || [ "$("$bin" --version 2>/dev/null | cut -d' ' -f1)" != "$CLAUDE_VERSION" ]; then
    command -v npm >/dev/null 2>&1 || die "missing: npm (Node.js), to install Claude Code $CLAUDE_VERSION"
    echo "demo: installing Claude Code $CLAUDE_VERSION" >&2
    rm -rf "$dir"
    mkdir -p "$dir"
    npm install --silent --no-audit --no-fund --prefix "$dir" "@anthropic-ai/claude-code@$CLAUDE_VERSION" >&2 ||
      die "could not install @anthropic-ai/claude-code@$CLAUDE_VERSION"
    [ "$("$bin" --version 2>/dev/null | cut -d' ' -f1)" = "$CLAUDE_VERSION" ] ||
      die "$bin does not run as Claude Code $CLAUDE_VERSION"
  fi
  echo "$bin"
}

case "${1:-}" in
plugins) plugins "${2:-}" ;;
font) font ;;
font-check) font_check ;;
claude) claude "${2:-}" ;;
claude-version) echo "$CLAUDE_VERSION" ;;
*) die "usage: deps.sh plugins <dir> | font | font-check | claude <dir> | claude-version" ;;
esac
