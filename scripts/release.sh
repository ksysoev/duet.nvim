#!/bin/sh
# The checks of the release workflow (.github/workflows/release.yml), in POSIX sh (macOS and Linux):
#
#   release.sh classify <tag>  -- the kind of a tag, as GITHUB_OUTPUT lines on stdout:
#                                 vX.Y.Z → kind=release, version=X.Y.Z;
#                                 vX.Y.Z-<pre> → kind=prerelease, version=X.Y.Z-<pre>
#   release.sh on-main <sha>   -- <sha> is on main (GitHub's compare: identical or behind)
#   release.sh ci <sha>        -- CI (ci.yml) succeeded on main for <sha> (a full SHA); waits while a
#                                 run is not completed, at most RELEASE_CI_TIMEOUT seconds
#
# The repository is $GH_REPO, else $GITHUB_REPOSITORY (owner/name); gh is $RELEASE_GH, else `gh`.
# Knobs of `ci` (seconds): RELEASE_CI_TIMEOUT (3600), RELEASE_CI_INTERVAL (30, between polls),
# RELEASE_CI_GRACE (120, how long no run at all is waited for).
# Messages go to stderr as GitHub annotations (::error::, ::warning::, ::notice::); a check that
# stops the release exits 1, a usage error 2.
set -eu

die() {
  printf '::error::release: %s\n' "$*" >&2
  exit 1
}

warn() {
  printf '::warning::release: %s\n' "$*" >&2
}

notice() {
  printf '::notice::release: %s\n' "$*" >&2
}

usage() {
  printf 'release: %s\nusage: release.sh classify <tag> | on-main <sha> | ci <sha>\n' "$*" >&2
  exit 2
}

gh_cmd() {
  "${RELEASE_GH:-gh}" "$@"
}

repo() {
  r=${GH_REPO:-${GITHUB_REPOSITORY:-}}
  [ -n "$r" ] || usage "set GH_REPO or GITHUB_REPOSITORY (owner/name)"
  printf '%s' "$r"
}

# A SemVer version number: digits, no leading zero but in 0.
is_number() {
  case $1 in
    0) return 0 ;;
    '' | 0* | *[!0-9]*) return 1 ;;
  esac
  return 0
}

# A SemVer pre-release: [0-9A-Za-z.-], no empty dot-separated part, and no numeric part with a
# leading zero (rc.01, 00; 0, rc.0 and 0a are fine).
is_pre() {
  case $1 in
    '' | *[!0-9A-Za-z.-]* | .* | *. | *..*) return 1 ;;
  esac
  ids=$1
  while [ -n "$ids" ]; do
    id=${ids%%.*}
    case $ids in
      *.*) ids=${ids#*.} ;;
      *) ids= ;;
    esac
    case $id in
      0?*) case $id in *[!0-9]*) ;; *) return 1 ;; esac ;;
    esac
  done
  return 0
}

classify() {
  tag=$1
  bad="'$tag' is not a release tag (vX.Y.Z) or a pre-release tag (vX.Y.Z-<pre>)"
  case $tag in
    v*) ;;
    *) die "$bad" ;;
  esac
  rest=${tag#v}
  core=${rest%%-*}
  case $rest in
    *-*) pre=${rest#*-} ;;
    *) pre= ;;
  esac
  case $core in
    *.*.*.*) die "$bad" ;;
    *.*.*) ;;
    *) die "$bad" ;;
  esac
  x=${core%%.*}
  yz=${core#*.}
  y=${yz%%.*}
  z=${yz#*.}
  is_number "$x" && is_number "$y" && is_number "$z" || die "$bad"
  case $rest in
    *-*)
      is_pre "$pre" || die "$bad"
      printf 'kind=prerelease\nversion=%s\n' "$rest"
      ;;
    *)
      printf 'kind=release\nversion=%s\n' "$rest"
      ;;
  esac
}

on_main() {
  sha=$1
  r=$(repo)
  status=$(gh_cmd api "repos/$r/compare/main...$sha" --jq .status) ||
    die "cannot compare $sha with main on $r (see gh's error above)"
  case $status in
    identical | behind) notice "$sha is on main" ;;
    ahead | diverged) die "$sha is not on main (compare main...$sha: $status): tag a commit of main" ;;
    *) die "cannot tell whether $sha is on main (compare main...$sha: '$status')" ;;
  esac
}

# A non-negative integer of the environment, or a usage error.
seconds() {
  case $2 in
    '' | *[!0-9]*) usage "$1 must be a whole number of seconds, not '$2'" ;;
  esac
  printf '%s' "$2"
}

ci() {
  sha=$1
  r=$(repo)
  timeout=$(seconds RELEASE_CI_TIMEOUT "${RELEASE_CI_TIMEOUT:-3600}")
  interval=$(seconds RELEASE_CI_INTERVAL "${RELEASE_CI_INTERVAL:-30}")
  grace=$(seconds RELEASE_CI_GRACE "${RELEASE_CI_GRACE:-120}")
  endpoint="repos/$r/actions/workflows/ci.yml/runs?head_sha=$sha&branch=main&per_page=100"
  # Only the runs of main's own events: a PR from a fork's `main` has head_branch main too.
  query='.workflow_runs[] | "\(.event) \(.status) \(.conclusion // "-") \(.html_url)"'
  start=$(date +%s)
  state="no CI run yet"
  shown=
  errors=0
  while :; do
    elapsed=$(($(date +%s) - start))
    if runs=$(gh_cmd api "$endpoint" --jq "$query"); then
      errors=0
      success=
      pending=
      failed=
      while read -r event run_status conclusion url; do
        case $event in
          push | schedule | workflow_dispatch) ;;
          *) continue ;;
        esac
        if [ "$run_status" != completed ]; then
          pending="$run_status: $url"
        elif [ "$conclusion" = success ]; then
          success=$url
        elif [ -z "$failed" ]; then
          failed="$conclusion: $url"
        fi
      done <<EOF
$runs
EOF
      if [ -n "$success" ]; then
        notice "CI succeeded on $sha: $success"
        return 0
      elif [ -n "$pending" ]; then
        state="CI $pending"
      elif [ -n "$failed" ]; then
        die "CI did not succeed on $sha ($failed)"
      elif [ "$elapsed" -ge "$grace" ]; then
        die "no CI run on main for $sha: CI runs on the last commit of each push to main only, so tag one of those"
      else
        state="no CI run yet"
      fi
    else
      # A network blip passes; an error that stays (a 404 or 403) fails here, not at the timeout.
      errors=$((errors + 1))
      [ "$errors" -lt 5 ] || die "cannot list the CI runs of $sha: $errors tries in a row failed (see gh's errors above)"
      warn "cannot list the CI runs of $sha (see gh's error above); trying again"
      state="the CI runs could not be listed"
    fi
    if [ "$elapsed" -ge "$timeout" ]; then
      die "timed out after $timeout s waiting for CI on $sha ($state)"
    fi
    if [ "$state" != "$shown" ]; then
      notice "waiting for CI on $sha ($state)"
      shown=$state
    fi
    sleep "$interval"
  done
}

[ $# -ge 1 ] || usage "no command"
command=$1
shift
case $command in
  classify)
    [ $# -eq 1 ] || usage "classify takes a tag"
    classify "$1"
    ;;
  on-main)
    [ $# -eq 1 ] && [ -n "$1" ] || usage "on-main takes a commit"
    on_main "$1"
    ;;
  ci)
    [ $# -eq 1 ] || usage "ci takes a commit"
    # GitHub filters the runs by the full SHA only: a short one would find none.
    case $1 in
      *[!0-9a-f]*) usage "ci takes a full commit SHA (40 hex digits), not '$1'" ;;
    esac
    [ ${#1} -eq 40 ] || usage "ci takes a full commit SHA (40 hex digits), not '$1'"
    ci "$1"
    ;;
  *) usage "unknown command '$command'" ;;
esac
