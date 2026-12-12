#!/bin/sh
# Render the README's demo clips from the VHS tapes in demo/, with the real Claude Code CLI (pinned:
# demo/deps.sh) talking to a local mock of the Messages API (demo/mock.lua) instead of Anthropic's:
#
#   sh demo/render.sh [<clip>...]       -- replay (mise run demo): each clip's recorded replies,
#                                          demo/fixtures/<clip>/, into demo/out/<clip>.gif. Needs no
#                                          login and makes no model call. No clip: every clip that
#                                          has a fixture.
#   sh demo/render.sh --record <clip>   -- record (mise run demo:record <clip>): the mock sends each
#                                          request on to the real API with your credentials and
#                                          writes the replies to demo/fixtures/<clip>/; the take is
#                                          rendered too. Needs ANTHROPIC_API_KEY, or
#                                          CLAUDE_CODE_OAUTH_TOKEN (`claude setup-token`), and curl;
#                                          for review-pr, gh logged in to GitHub too.
#
# The clips: walkthrough (Claude walks the user through its change: the tour's overview with a
# Mermaid diagram in a float, its steps marked in the diff; the user adds a note on a step and hands
# it back, Claude answers), review (the review loop: Claude asks for a review of its change, the
# user annotates one line and hands it back, Claude fixes the line), plan (plan review: Claude in
# plan mode calls ExitPlanMode, duet's plan hook opens the plan as a review, the user annotates a
# line and `q` denies the plan with the note, Claude revises it) and review-pr (PR review:
# `:Duet review-pr PR 572`, Claude reads the PR with gh and walks the user through it ordered by
# risk; the user annotates a step and `q` hands it back, Claude opens its draft PR review, which
# the clip never posts).
# Claude's gh is the demo's fake (demo/gh.lua, in /tmp/duet-demo-gh): a recording runs the real gh
# for each read Claude asks for and saves its output in demo/fixtures/<clip>/gh.json, which a replay
# prints again, offline. Any other gh command (a write above all) is refused and fails the take,
# and so does a replay that leaves a recorded call unused (Claude's commands ran another gh).
# The Site workflow renders every clip that has a fixture (mise run demo:ci, with the tools pinned)
# and publishes the GIFs with the site, at https://ksysoev.github.io/duet.nvim/demo/<clip>.gif. A take
# that fails fails the workflow, naming the clip (on GitHub Actions also as an error annotation).
# Needs vhs (brew install vhs: brings ttyd and ffmpeg), nvim, git, npm (once, to install Claude
# Code), curl and tar (once, to download mmdflux for the walkthrough) and the demo's font (mise run
# demo:font, once). Each take runs in a scratch project at
# /tmp/duet-demo (demo/project.sh) with a Claude Code home of its own, seeded so no first-run
# screen shows. The editor's plugins (Tokyo Night, nvim-web-devicons, lualine) are fetched at
# their pinned commits (demo/deps.sh) into the demo's own data directory, and the diagram renderer
# (mmdflux) at its pinned release into .tests/demo/.
# DUET_DEMO_MODEL picks Claude's model for a recording (default sonnet).
set -eu

cd "$(dirname "$0")/.."
repo=$(pwd)
CLIPS="walkthrough review plan review-pr"

die() {
  echo "demo: $*" >&2
  # On GitHub Actions, an error annotation too: the run's summary names the clip.
  # (A workflow command's message escapes % and line ends: its first line, % as %25.)
  [ "${GITHUB_ACTIONS:-}" = true ] && echo "::error title=demo::$(echo "$*" | head -n 1 | sed 's/%/%25/g')"
  exit 1
}

mode=replay
if [ "${1:-}" = --record ]; then
  mode=record
  shift
  [ $# -eq 1 ] || die "usage: render.sh --record <clip> (one of: $CLIPS)"
fi

missing=""
tools="vhs ttyd ffmpeg nvim git"
[ "$mode" = record ] && tools="$tools curl"
for tool in $tools; do
  command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [ -n "$missing" ]; then
  die "missing:$missing (install vhs with 'brew install vhs': it brings ttyd and ffmpeg)"
fi
if [ "$mode" = record ] && [ -z "${ANTHROPIC_API_KEY:-}" ] && [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
  die "record needs your credentials: ANTHROPIC_API_KEY, or CLAUDE_CODE_OAUTH_TOKEN (run 'claude setup-token')"
fi
sh demo/deps.sh font-check

clips=$*
if [ -z "$clips" ]; then
  for clip in $CLIPS; do
    [ -f "demo/fixtures/$clip/fixture.json" ] && clips="$clips $clip"
  done
  [ -n "$clips" ] || die "no clip has a fixture: record one with 'mise run demo:record <clip>'"
fi
for clip in $clips; do
  case " $CLIPS " in
  *" $clip "*) ;;
  *) die "unknown clip '$clip' (one of: $CLIPS)" ;;
  esac
  if [ "$mode" = replay ] && [ ! -f "demo/fixtures/$clip/fixture.json" ]; then
    die "$clip has no fixture: record it with 'mise run demo:record $clip'"
  fi
done

claude_version=$(sh demo/deps.sh claude-version)
claude=$(sh demo/deps.sh claude "$repo/.tests/demo/claude")
# The walkthrough's diagram float renders with it (demo/init.lua's diagrams.cmd): installed only for
# a take of that clip (it has no Linux arm64 build).
mmdflux=""
case " $clips " in
*" walkthrough "*) mmdflux=$(sh demo/deps.sh mmdflux "$repo/.tests/demo/mmdflux") ;;
esac

# Neovim's own state (duet's review store, history, log; Claude's home and plugin directory, the
# mock's files, see demo/init.lua) apart from the user's, emptied each take.
export NVIM_APPNAME=duet-demo
state=$(nvim --clean --headless +'lua io.stdout:write(vim.fn.stdpath("state"))' +qa)
[ -n "$state" ] || die "could not read Neovim's state directory"
data=$(nvim --clean --headless +'lua io.stdout:write(vim.fn.stdpath("data"))' +qa)
[ -n "$data" ] || die "could not read Neovim's data directory"
# The plugins, in an opt directory of the demo's own 'packpath' (stdpath("data")/site), which
# demo/init.lua loads with :packadd.
sh demo/deps.sh plugins "$data/site/pack/duet-demo/opt"

export DUET_DEMO_INIT="$repo/demo/init.lua"
export DUET_DEMO_CLAUDE="$claude"
export DUET_DEMO_CLAUDE_HOME="$state/claude-home"
export DUET_DEMO_MMDFLUX="$mmdflux"
mock_dir="$state/mock"
# The fake gh's directory (demo/gh.lua): a neutral path, which the review-pr scene puts first on the
# PATH of Claude's commands (demo/project.sh). A recording's gh is the one on your PATH.
gh_dir=/tmp/duet-demo-gh
real_gh=""
if [ "$mode" = record ]; then
  real_gh=$(command -v gh || true)
fi

# What the take's environment leaves out: the credentials, and what would make Claude Code skip the
# mock (another provider, a proxy) or ask other models than the fixture's.
TAKE_UNSET="ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL ANTHROPIC_MODEL
ANTHROPIC_SMALL_FAST_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL
CLAUDE_CODE_SUBAGENT_MODEL CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY HTTP_PROXY
HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy"

mock_pid=""
vhs_pid=""
stop() {
  if [ -n "$vhs_pid" ]; then
    # vhs runs in a process group of its own (set -m): its ttyd, browser, shell, nvim and Claude
    # go with it.
    # Without a process group (a shell whose set -m needs a tty), its children one by one.
    kill -TERM -"$vhs_pid" 2>/dev/null || {
      pkill -TERM -P "$vhs_pid" 2>/dev/null || true
      kill "$vhs_pid" 2>/dev/null || true
    }
    wait "$vhs_pid" 2>/dev/null || true
  fi
  if [ -n "$mock_pid" ]; then
    # The mock stops on this file (it logs the replies a replay left unused); a kill is the fallback.
    : >"$mock_dir/stop"
    i=0
    while kill -0 "$mock_pid" 2>/dev/null && [ $i -lt 30 ]; do
      i=$((i + 1))
      sleep 0.1
    done
    kill "$mock_pid" 2>/dev/null || true
    wait "$mock_pid" 2>/dev/null || true
  fi
  # A mock that was killed (or got Ctrl-C) left its copy of your credential.
  rm -f "$mock_dir/credential"
  vhs_pid=""
  mock_pid=""
}
trap 'stop' EXIT
trap 'stop; exit 130' INT TERM

# Claude Code's home for a take: no login, onboarding done, the scene's folder trusted, the theme
# chosen. ANTHROPIC_AUTH_TOKEN (demo/init.lua) is a bearer token: no API-key prompt.
seed_home() {
  rm -rf "$DUET_DEMO_CLAUDE_HOME"
  mkdir -p "$DUET_DEMO_CLAUDE_HOME"
  cat >"$DUET_DEMO_CLAUDE_HOME/.claude.json" <<EOF
{
  "hasCompletedOnboarding": true,
  "lastOnboardingVersion": "$claude_version",
  "theme": "dark",
  "projects": {
    "/tmp/duet-demo": { "hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true },
    "/private/tmp/duet-demo": { "hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true }
  }
}
EOF
}

# The fake gh for a take of a clip (its fixture: $1): its `gh` script, and its config (demo/gh.lua's
# header). Its errors go to the mock's error file, which stops the take as the mock's own do.
setup_gh() {
  rm -rf "$gh_dir"
  mkdir -p "$gh_dir"
  printf '#!/bin/sh\nexec %s --clean -l %s run %s "$@"\n' "'$(command -v nvim)'" "'$repo/demo/gh.lua'" \
    "'$gh_dir'" >"$gh_dir/gh"
  chmod +x "$gh_dir/gh"
  if [ "$mode" = record ]; then
    printf '{ "mode": "record", "gh": "%s", "repo": "ksysoev/duet.nvim", "error": "%s" }\n' "$real_gh" \
      "$mock_dir/error" >"$gh_dir/config.json"
  else
    printf '{ "mode": "replay", "calls": "%s", "error": "%s" }\n' "$1/gh.json" "$mock_dir/error" \
      >"$gh_dir/config.json"
  fi
}

# The value of a string field of a fixture.json.
fixture_field() {
  sed -n "s/^ *\"$2\": \"\\([^\"]*\\)\".*/\\1/p" "demo/fixtures/$1/fixture.json"
}

take() {
  clip=$1
  fixture="$repo/demo/fixtures/$clip"
  # A recording goes into the mock's directory first, and replaces the clip's fixture only once the
  # take worked and the check below passed: a failed one leaves the committed fixture as it was.
  target=$fixture
  [ "$mode" = record ] && target="$mock_dir/fixture"
  if [ "$mode" = replay ]; then
    recorded=$(fixture_field "$clip" claude_version)
    if [ "$recorded" != "$claude_version" ]; then
      echo "demo: warning: $clip was recorded with Claude Code $recorded, this is $claude_version;" \
        "if the take breaks, record it again ('mise run demo:record $clip')" >&2
    fi
  fi

  rm -rf "$state/duet" "$state/claude-plugins" "$mock_dir"
  # A GIF of an earlier take never passes for this one's.
  rm -f "demo/out/$clip.gif"
  mkdir -p "$mock_dir"
  seed_home
  sh demo/project.sh "$clip"
  setup_gh "$fixture"
  # The scene runs Claude's commands with the fake gh (demo/project.sh), which a recording needs gh
  # for.
  uses_gh=0
  grep -qs "$gh_dir" /tmp/duet-demo/.claude/settings.json && uses_gh=1
  if [ "$mode" = record ] && [ "$uses_gh" -eq 1 ] && [ -z "$real_gh" ]; then
    die "$clip: record needs gh on your PATH, logged in to GitHub (gh auth login)"
  fi
  # The fixtures are recorded on macOS, where /tmp is /private/tmp: Claude's recorded tool calls
  # name the scene /private/tmp/duet-demo. Elsewhere that path must be the scene too, or a replayed
  # edit fails and the take waits in vain.
  if [ "$mode" = replay ] && ! [ /private/tmp/duet-demo -ef /tmp/duet-demo ]; then
    die "$clip: /private/tmp/duet-demo is not the scene: link it (sudo mkdir -p /private && sudo ln -s /tmp /private/tmp)"
  fi

  commit=$(sh demo/project.sh commit "$clip")
  duet=$(git rev-parse HEAD)
  DEMO_CLIP=$clip DEMO_CLAUDE_VERSION=$claude_version DEMO_COMMIT=$commit DEMO_DUET=$duet \
    nvim --clean -l demo/mock.lua "$mode" "$target" "$mock_dir" &
  mock_pid=$!
  i=0
  while [ ! -s "$mock_dir/port" ]; do
    [ -s "$mock_dir/error" ] && die "$(cat "$mock_dir/error")"
    kill -0 "$mock_pid" 2>/dev/null || die "$clip: the mock did not start"
    i=$((i + 1))
    [ $i -le 100 ] || die "$clip: the mock did not start in 10 s"
    sleep 0.1
  done
  export DUET_DEMO_BASE_URL="http://127.0.0.1:$(cat "$mock_dir/port")"

  # The take, without your credentials (only the mock has them, for a recording) and without the
  # settings of yours that would send Claude Code elsewhere or change the models it asks for
  # (TAKE_UNSET). A failed replay ends it at once: the mock's error names the clip and the request.
  unset_args=""
  for name in $TAKE_UNSET; do
    unset_args="$unset_args -u $name"
  done
  set -m
  # shellcheck disable=SC2086 # the -u options are words
  env $unset_args vhs "demo/$clip.tape" &
  vhs_pid=$!
  set +m
  while kill -0 "$vhs_pid" 2>/dev/null; do
    if [ -s "$mock_dir/error" ]; then
      stop
      die "$(cat "$mock_dir/error")"
    fi
    sleep 0.5
  done
  status=0
  wait "$vhs_pid" || status=$?
  vhs_pid=""
  [ -s "$mock_dir/error" ] && die "$(cat "$mock_dir/error")"
  [ "$status" -eq 0 ] || die "$clip: vhs failed (exit $status); the mock's log: $mock_dir/requests.log"
  [ -s "demo/out/$clip.gif" ] || die "$clip: vhs wrote no demo/out/$clip.gif"
  stop
  if [ "$mode" = record ]; then
    [ -f "$target/fixture.json" ] || die "$clip: the take made no model request: nothing recorded"
    if [ "$uses_gh" -eq 1 ]; then
      [ -d "$gh_dir/record" ] || die "$clip: Claude ran no gh through the fake (another gh on its PATH?): record again"
      echo "demo: $clip: $(nvim --clean -l demo/gh.lua save "$gh_dir" "$target/gh.json") gh calls recorded"
    fi
    # The mock scrubs the credential from what it saves; check that nothing of it is left, so the
    # fixture is safe to commit. The credential goes to grep in a 0600 file, not on its argv.
    pattern="$mock_dir/pattern"
    (umask 077 && : >"$pattern")
    for secret in "${ANTHROPIC_API_KEY:-}" "${CLAUDE_CODE_OAUTH_TOKEN:-}"; do
      [ -n "$secret" ] && printf '%s\n' "$secret" >>"$pattern"
    done
    found=0
    grep -rqF -f "$pattern" "$target" && found=1
    rm -f "$pattern"
    if [ "$found" -eq 1 ]; then
      rm -rf "$target"
      die "$clip: the recording held your credential: it is removed, record again"
    fi
    rm -rf "$fixture"
    mkdir -p "$(dirname "$fixture")"
    mv "$target" "$fixture"
    echo "demo: $clip: $(grep -c '"file":' "$fixture/fixture.json") replies recorded"
    echo "demo: $clip recorded into demo/fixtures/$clip/: watch demo/out/$clip.gif, and commit the fixture" \
      "when the take reads well"
  elif [ -f "$fixture/gh.json" ] && ! err=$(nvim --clean -l demo/gh.lua check "$gh_dir" 2>&1); then
    # Claude's commands ran another gh than the fake (one first on the PATH its shell set).
    die "$clip: $err"
  elif grep -q 'replies not used' "$mock_dir/requests.log"; then
    echo "demo: warning: $clip: $(grep 'replies not used' "$mock_dir/requests.log" | sed 's/^[^ ]* //')" >&2
  fi
}

mkdir -p demo/out
for clip in $clips; do
  echo "demo: $mode $clip"
  take "$clip"
done
echo "demo: done, see demo/out/"
