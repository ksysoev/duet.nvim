-- scripts/release.sh, the checks of the release workflow: the tag's kind, the commit on main and
-- its CI, against a fake gh that gives canned answers.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local SCRIPT = vim.fs.normalize(vim.fn.fnamemodify("scripts/release.sh", ":p"))
local SHA = string.rep("ab", 20)

local T = MiniTest.new_set()

---@class release.Result
---@field code integer
---@field stdout string
---@field stderr string

---Run the script with `sh`, the fake gh's environment and `env` over this process's.
---@param args string[]
---@param env? table<string, string>
---@return release.Result
local function run(args, env)
  -- A small timeout: a ci loop that misses its end fails the case rather than spin for an hour.
  local merged =
    { GH_REPO = "owner/repo", GITHUB_REPOSITORY = "", RELEASE_CI_INTERVAL = "0", RELEASE_CI_TIMEOUT = "30" }
  for k, v in pairs(env or {}) do
    merged[k] = v
  end
  local result = vim.system(vim.list_extend({ "sh", SCRIPT }, args), { env = merged, text = true }):wait()
  return { code = result.code, stdout = result.stdout or "", stderr = result.stderr or "" }
end

---A fake gh: call n prints answer n (the last one again after that); an answer `{ fail = msg }`
---exits 1 with msg on stderr. Each call's arguments go to `<dir>/calls`, one line each.
---@param answers (string|{ fail: string })[]
---@return table<string, string> env the script's environment for it
---@return string dir
local function fake_gh(answers)
  local dir = h.tmp_dir()
  for i, answer in ipairs(answers) do
    if type(answer) == "table" then
      h.write_file(dir, "fail." .. i, answer.fail .. "\n")
    else
      h.write_file(dir, "answer." .. i, answer)
    end
  end
  local gh = h.write_file(
    dir,
    "gh",
    table.concat({
      "#!/bin/sh",
      "dir=" .. vim.fn.shellescape(dir),
      'n=$(($(cat "$dir/count" 2>/dev/null || echo 0) + 1))',
      'echo "$n" > "$dir/count"',
      'echo "$*" >> "$dir/calls"',
      -- As gh can: a call that reads stdin must not take the script's own input.
      "cat > /dev/null",
      "[ $n -le " .. #answers .. " ] || n=" .. #answers,
      'if [ -e "$dir/fail.$n" ]; then cat "$dir/fail.$n" >&2; exit 1; fi',
      'cat "$dir/answer.$n"',
      "",
    }, "\n")
  )
  assert(vim.uv.fs_chmod(gh, tonumber("755", 8)))
  return { RELEASE_GH = gh }, dir
end

---The lines of a file, or none.
---@param path string
---@return string[]
local function lines(path)
  return vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
end

---@param env table<string, string>
---@param extra table<string, string>
---@return table<string, string>
local function with(env, extra)
  return vim.tbl_extend("force", env, extra)
end

T["classify"] = MiniTest.new_set()

local classify_cases = {
  { name = "a release", tag = "v1.2.3", out = "kind=release\nversion=1.2.3\n" },
  { name = "zeros", tag = "v0.0.0", out = "kind=release\nversion=0.0.0\n" },
  { name = "many digits", tag = "v10.20.300", out = "kind=release\nversion=10.20.300\n" },
  { name = "a pre-release", tag = "v1.2.3-rc.1", out = "kind=prerelease\nversion=1.2.3-rc.1\n" },
  { name = "a pre-release with a hyphen", tag = "v1.0.0-beta-2", out = "kind=prerelease\nversion=1.0.0-beta-2\n" },
  { name = "a pre-release of digits", tag = "v2.0.0-0.3.7", out = "kind=prerelease\nversion=2.0.0-0.3.7\n" },
  { name = "a pre-release part 0", tag = "v1.0.0-rc.0", out = "kind=prerelease\nversion=1.0.0-rc.0\n" },
  { name = "a pre-release part 0a", tag = "v1.0.0-0a.1", out = "kind=prerelease\nversion=1.0.0-0a.1\n" },
  { name = "a pre-release part with a leading zero", tag = "v1.0.0-rc.01" },
  { name = "a pre-release of 00", tag = "v1.0.0-00" },
  { name = "a word", tag = "foo" },
  { name = "two parts", tag = "v1.2" },
  { name = "four parts", tag = "v1.2.3.4" },
  { name = "no v", tag = "1.2.3" },
  { name = "a capital V", tag = "V1.2.3" },
  { name = "a leading zero", tag = "v01.2.3" },
  { name = "a leading zero in the patch", tag = "v1.2.03" },
  { name = "an empty part", tag = "v1..3" },
  { name = "a letter in a part", tag = "v1.2.x" },
  { name = "an empty pre-release", tag = "v1.2.3-" },
  { name = "build metadata", tag = "v1.2.3+build.5" },
  { name = "an empty pre-release part", tag = "v1.2.3-rc..1" },
  { name = "a pre-release ending in a dot", tag = "v1.2.3-rc." },
  { name = "a space", tag = "v1.2.3-rc 1" },
  { name = "just v", tag = "v" },
  { name = "empty", tag = "" },
}

for _, case in ipairs(classify_cases) do
  T["classify"][case.name] = function()
    local r = run({ "classify", case.tag })
    if case.out then
      eq({ r.code, r.stdout, r.stderr }, { 0, case.out, "" })
    else
      eq({ r.code, r.stdout }, { 1, "" })
      eq(
        r.stderr,
        ("::error::release: '%s' is not a release tag (vX.Y.Z) or a pre-release tag (vX.Y.Z-<pre>)\n"):format(case.tag)
      )
    end
  end
end

T["on-main"] = MiniTest.new_set()

local on_main_cases = {
  { name = "the head of main", answers = { "identical\n" }, code = 0, err = "::notice::release: abc is on main" },
  { name = "behind main", answers = { "behind\n" }, code = 0, err = "::notice::release: abc is on main" },
  {
    name = "ahead of main",
    answers = { "ahead\n" },
    code = 1,
    err = "::error::release: abc is not on main (compare main...abc: ahead): tag a commit of main",
  },
  {
    name = "diverged from main",
    answers = { "diverged\n" },
    code = 1,
    err = "::error::release: abc is not on main (compare main...abc: diverged): tag a commit of main",
  },
  {
    name = "gh fails",
    answers = { { fail = "gh: Not Found (HTTP 404)" } },
    code = 1,
    err = "gh: Not Found (HTTP 404)\n::error::release: cannot compare abc with main on owner/repo (see gh's error above)",
  },
  {
    name = "an unknown status",
    answers = { "\n" },
    code = 1,
    err = "::error::release: cannot tell whether abc is on main (compare main...abc: '')",
  },
}

for _, case in ipairs(on_main_cases) do
  T["on-main"][case.name] = function()
    local env, dir = fake_gh(case.answers)
    local r = run({ "on-main", "abc" }, env)
    eq({ r.code, r.stdout, r.stderr }, { case.code, "", case.err .. "\n" })
    eq(lines(dir .. "/calls"), { "api repos/owner/repo/compare/main...abc --jq .status" })
  end
end

T["on-main"]["GITHUB_REPOSITORY without GH_REPO"] = function()
  local env, dir = fake_gh({ "identical\n" })
  local r = run({ "on-main", "abc" }, with(env, { GH_REPO = "", GITHUB_REPOSITORY = "o/gha" }))
  eq(r.code, 0)
  eq(lines(dir .. "/calls"), { "api repos/o/gha/compare/main...abc --jq .status" })
end

T["on-main"]["no repository is a usage error"] = function()
  local env, dir = fake_gh({ "identical\n" })
  local r = run({ "on-main", "abc" }, with(env, { GH_REPO = "" }))
  eq(r.code, 2)
  MiniTest.expect.no_equality(r.stderr:find("set GH_REPO or GITHUB_REPOSITORY", 1, true), nil)
  eq(lines(dir .. "/calls"), {})
end

T["ci"] = MiniTest.new_set()

-- The runs, as the runs query prints them: event, status, conclusion, id, URL.
local OK = "push completed success 1 https://ci/1\n"
local RUNNING = "push in_progress - 2 https://ci/2\n"
local QUEUED = "push queued - 3 https://ci/3\n"
local FAILED = "push completed failure 4 https://ci/4\n"
local CANCELLED = "push completed cancelled 5 https://ci/5\n"
-- A run of a PR from a fork's `main`: its head branch is main too.
local PR_OK = "pull_request completed success 6 https://ci/6\n"
local SCHEDULED_OK = "schedule completed success 7 https://ci/7\n"
local DISPATCHED_OK = "workflow_dispatch completed success 8 https://ci/8\n"
-- Run 4 while a re-run of it runs.
local RERUNNING = "push in_progress - 4 https://ci/4\n"
local FAILED_9 = "push completed failure 9 https://ci/9\n"

---A run's jobs, as the jobs query prints them: conclusion, name. The full matrix, every job a
---success but those in `over` (name → conclusion).
---@param over? table<string, string>
---@return string
local function jobs(over)
  local names = { "Lint & format" }
  for _, kind in ipairs({ "Test", "E2E" }) do
    for _, os in ipairs({ "ubuntu-latest", "macos-latest" }) do
      for _, nvim in ipairs({ "stable", "nightly", "v0.11.7" }) do
        names[#names + 1] = ("%s (%s, nvim %s)"):format(kind, os, nvim)
      end
    end
  end
  local out = {}
  for _, name in ipairs(names) do
    out[#out + 1] = ((over or {})[name] or "success") .. " " .. name
  end
  return table.concat(out, "\n") .. "\n"
end

local JOBS_FAILED = jobs({ ["Lint & format"] = "failure" })
local NIGHTLY_FAILED = jobs({
  ["Test (ubuntu-latest, nvim nightly)"] = "failure",
  ["E2E (macos-latest, nvim nightly)"] = "cancelled",
})
local NIGHTLY_WARNING = "::warning::release: CI on "
  .. SHA
  .. " failed in Neovim nightly cells only, which do not count: Test (ubuntu-latest, nvim nightly): failure, "
  .. "E2E (macos-latest, nvim nightly): cancelled (https://ci/4)"

local ci_cases = {
  {
    name = "CI succeeded",
    answers = { OK },
    code = 0,
    err = { "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1" },
  },
  {
    name = "CI still running, then succeeded",
    answers = { QUEUED, RUNNING, OK },
    code = 0,
    calls = 3,
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (CI queued: https://ci/3)",
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "a failed run and a successful one",
    answers = { FAILED .. OK },
    code = 0,
    err = { "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1" },
  },
  {
    name = "a failed run and a running one: waits",
    answers = { FAILED .. RUNNING, FAILED .. OK },
    code = 0,
    calls = 2,
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "a scheduled run succeeded",
    answers = { SCHEDULED_OK },
    code = 0,
    err = { "::notice::release: CI succeeded on " .. SHA .. ": https://ci/7" },
  },
  {
    name = "a dispatched run succeeded",
    answers = { DISPATCHED_OK },
    code = 0,
    err = { "::notice::release: CI succeeded on " .. SHA .. ": https://ci/8" },
  },
  {
    name = "a pull_request run alone is no CI run",
    answers = { PR_OK },
    env = { RELEASE_CI_GRACE = "0" },
    code = 1,
    err = {
      "::error::release: no CI run on main for "
        .. SHA
        .. ": CI runs on the last commit of each push to main only, so tag one of those",
    },
  },
  {
    name = "a pull_request run alone: waits for a run of main",
    answers = { PR_OK, PR_OK .. OK },
    code = 0,
    calls = 2,
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (no CI run yet)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "a pull_request run succeeded, the push run failed",
    answers = { PR_OK .. FAILED, JOBS_FAILED },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: Lint & format: failure)" },
  },
  {
    name = "CI failed",
    answers = { FAILED, JOBS_FAILED },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: Lint & format: failure)" },
  },
  {
    name = "CI cancelled",
    answers = { CANCELLED, jobs({ ["Lint & format"] = "cancelled" }) },
    code = 1,
    calls = 2,
    jobs = { 5 },
    err = {
      "::error::release: CI did not succeed on " .. SHA .. " (cancelled: https://ci/5: Lint & format: cancelled)",
    },
  },
  {
    name = "CI running, then failed",
    answers = { RUNNING, FAILED, JOBS_FAILED },
    code = 1,
    calls = 3,
    jobs = { 4 },
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
      "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: Lint & format: failure)",
    },
  },
  {
    name = "only nightly cells failed: passes with a warning",
    answers = { FAILED, NIGHTLY_FAILED },
    code = 0,
    calls = 2,
    jobs = { 4 },
    err = {
      NIGHTLY_WARNING,
      "::notice::release: CI succeeded on " .. SHA .. " but for the nightly cells: https://ci/4",
    },
  },
  {
    name = "a stable cell and a nightly cell failed",
    answers = {
      FAILED,
      jobs({ ["Test (ubuntu-latest, nvim stable)"] = "failure", ["Test (ubuntu-latest, nvim nightly)"] = "failure" }),
    },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = {
      "::error::release: CI did not succeed on "
        .. SHA
        .. " (failure: https://ci/4: Test (ubuntu-latest, nvim stable): failure)",
    },
  },
  {
    name = "a counted job cancelled, another failed",
    answers = {
      CANCELLED,
      jobs({ ["Lint & format"] = "cancelled", ["E2E (macos-latest, nvim v0.11.7)"] = "failure" }),
    },
    code = 1,
    calls = 2,
    jobs = { 5 },
    err = {
      "::error::release: CI did not succeed on "
        .. SHA
        .. " (cancelled: https://ci/5: Lint & format: cancelled, E2E (macos-latest, nvim v0.11.7): failure)",
    },
  },
  {
    name = "a counted job skipped",
    answers = { FAILED, jobs({ ["E2E (ubuntu-latest, nvim stable)"] = "skipped" }) },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = {
      "::error::release: CI did not succeed on "
        .. SHA
        .. " (failure: https://ci/4: E2E (ubuntu-latest, nvim stable): skipped)",
    },
  },
  {
    name = "a counted job with no conclusion",
    answers = { FAILED, "- Lint & format\n" },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: Lint & format: -)" },
  },
  {
    name = "a failed run with only nightly jobs",
    answers = { FAILED, "failure Test (ubuntu-latest, nvim nightly)\n" },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: no job that counts)" },
  },
  {
    name = "a cancelled run whose jobs all succeeded: passes with no warning",
    answers = { CANCELLED, jobs() },
    code = 0,
    calls = 2,
    jobs = { 5 },
    err = { "::notice::release: CI succeeded on " .. SHA .. ": every job of https://ci/5 succeeded" },
  },
  {
    name = "a failed run with no jobs",
    answers = { FAILED, "" },
    code = 1,
    calls = 2,
    jobs = { 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/4: no job that counts)" },
  },
  {
    name = "nightly failed, the run still in progress: waits",
    answers = { RUNNING, RUNNING, FAILED, NIGHTLY_FAILED },
    code = 0,
    calls = 4,
    jobs = { 4 },
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
      NIGHTLY_WARNING,
      "::notice::release: CI succeeded on " .. SHA .. " but for the nightly cells: https://ci/4",
    },
  },
  {
    name = "a re-run of a failed run: judges its latest attempt",
    answers = { RERUNNING, FAILED, NIGHTLY_FAILED },
    code = 0,
    calls = 3,
    jobs = { 4 },
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/4)",
      NIGHTLY_WARNING,
      "::notice::release: CI succeeded on " .. SHA .. " but for the nightly cells: https://ci/4",
    },
  },
  {
    name = "two failed runs, the second only in nightly cells: passes",
    answers = { FAILED_9 .. FAILED, JOBS_FAILED, NIGHTLY_FAILED },
    code = 0,
    calls = 3,
    jobs = { 9, 4 },
    err = {
      NIGHTLY_WARNING,
      "::notice::release: CI succeeded on " .. SHA .. " but for the nightly cells: https://ci/4",
    },
  },
  {
    name = "two failed runs: names the first",
    answers = { FAILED_9 .. FAILED, jobs({ ["Lint & format"] = "cancelled" }), JOBS_FAILED },
    code = 1,
    calls = 3,
    jobs = { 9, 4 },
    err = { "::error::release: CI did not succeed on " .. SHA .. " (failure: https://ci/9: Lint & format: cancelled)" },
  },
  {
    name = "a failed pull_request run is not judged",
    answers = { "pull_request completed failure 6 https://ci/6\n", PR_OK .. OK },
    code = 0,
    calls = 2,
    jobs = {},
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (no CI run yet)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "the jobs cannot be listed, then can",
    answers = { FAILED, { fail = "gh: HTTP 502" }, FAILED, NIGHTLY_FAILED },
    code = 0,
    calls = 4,
    jobs = { 4, 4 },
    err = {
      "gh: HTTP 502",
      "::warning::release: cannot list the jobs of CI run https://ci/4 (see gh's error above); trying again",
      "::notice::release: waiting for CI on " .. SHA .. " (the jobs of CI run https://ci/4 could not be listed)",
      NIGHTLY_WARNING,
      "::notice::release: CI succeeded on " .. SHA .. " but for the nightly cells: https://ci/4",
    },
  },
  {
    name = "the jobs cannot be listed 5 times in a row: stops",
    answers = {
      FAILED,
      { fail = "gh: HTTP 403" },
      FAILED,
      { fail = "gh: HTTP 403" },
      FAILED,
      { fail = "gh: HTTP 403" },
      FAILED,
      { fail = "gh: HTTP 403" },
      FAILED,
      { fail = "gh: HTTP 403" },
    },
    code = 1,
    calls = 10,
    jobs = { 4, 4, 4, 4, 4 },
    err = {
      "gh: HTTP 403",
      "::warning::release: cannot list the jobs of CI run https://ci/4 (see gh's error above); trying again",
      "::notice::release: waiting for CI on " .. SHA .. " (the jobs of CI run https://ci/4 could not be listed)",
      "gh: HTTP 403",
      "::warning::release: cannot list the jobs of CI run https://ci/4 (see gh's error above); trying again",
      "gh: HTTP 403",
      "::warning::release: cannot list the jobs of CI run https://ci/4 (see gh's error above); trying again",
      "gh: HTTP 403",
      "::warning::release: cannot list the jobs of CI run https://ci/4 (see gh's error above); trying again",
      "gh: HTTP 403",
      "::error::release: cannot list the jobs of CI run https://ci/4: 5 tries in a row failed (see gh's errors above)",
    },
  },
  {
    name = "no CI run",
    answers = { "" },
    env = { RELEASE_CI_GRACE = "0" },
    code = 1,
    err = {
      "::error::release: no CI run on main for "
        .. SHA
        .. ": CI runs on the last commit of each push to main only, so tag one of those",
    },
  },
  {
    name = "no CI run yet, then one within the grace",
    answers = { "", RUNNING, OK },
    code = 0,
    calls = 3,
    err = {
      "::notice::release: waiting for CI on " .. SHA .. " (no CI run yet)",
      "::notice::release: waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "times out while CI runs",
    answers = { RUNNING },
    env = { RELEASE_CI_TIMEOUT = "0" },
    code = 1,
    err = {
      "::error::release: timed out after 0 s waiting for CI on " .. SHA .. " (CI in_progress: https://ci/2)",
    },
  },
  {
    name = "gh fails, then CI succeeded",
    answers = { { fail = "gh: HTTP 502" }, OK },
    code = 0,
    calls = 2,
    err = {
      "gh: HTTP 502",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "::notice::release: waiting for CI on " .. SHA .. " (the CI runs of " .. SHA .. " could not be listed)",
      "::notice::release: CI succeeded on " .. SHA .. ": https://ci/1",
    },
  },
  {
    name = "gh keeps failing: times out",
    answers = { { fail = "gh: HTTP 502" } },
    env = { RELEASE_CI_TIMEOUT = "0" },
    code = 1,
    err = {
      "gh: HTTP 502",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "::error::release: timed out after 0 s waiting for CI on "
        .. SHA
        .. " (the CI runs of "
        .. SHA
        .. " could not be listed)",
    },
  },
  {
    name = "gh fails 5 times in a row: stops",
    answers = { { fail = "gh: HTTP 404" } },
    code = 1,
    calls = 5,
    err = {
      "gh: HTTP 404",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "::notice::release: waiting for CI on " .. SHA .. " (the CI runs of " .. SHA .. " could not be listed)",
      "gh: HTTP 404",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "gh: HTTP 404",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "gh: HTTP 404",
      "::warning::release: cannot list the CI runs of " .. SHA .. " (see gh's error above); trying again",
      "gh: HTTP 404",
      "::error::release: cannot list the CI runs of " .. SHA .. ": 5 tries in a row failed (see gh's errors above)",
    },
  },
}

for _, case in ipairs(ci_cases) do
  T["ci"][case.name] = function()
    local env, dir = fake_gh(case.answers)
    local r = run({ "ci", SHA }, with(with(env, { RELEASE_CI_GRACE = "60" }), case.env or {}))
    eq({ r.code, r.stdout }, { case.code, "" })
    eq(vim.split(vim.trim(r.stderr), "\n"), case.err)
    local calls = lines(dir .. "/calls")
    eq(#calls, case.calls or 1)
    eq(
      calls[1],
      "api repos/owner/repo/actions/workflows/ci.yml/runs?head_sha="
        .. SHA
        .. '&branch=main&per_page=100 --jq .workflow_runs[] | "\\(.event) \\(.status) \\(.conclusion // "-") \\(.id) \\(.html_url)"'
    )
    -- The jobs of the latest attempt of each run judged, in order; none while a run succeeded or
    -- one is still running.
    local want = vim.tbl_map(function(id)
      return ("api repos/owner/repo/actions/runs/%d/jobs?filter=latest&per_page=100 --paginate --jq "):format(id)
        .. '.jobs[] | "\\(.conclusion // "-") \\(.name)"'
    end, case.jobs or {})
    eq(
      vim.tbl_filter(function(call)
        return call:find("/jobs?", 1, true) ~= nil
      end, calls),
      want
    )
  end
end

local usage_cases = {
  { name = "no command", args = {}, err = "no command" },
  { name = "an unknown command", args = { "publish" }, err = "unknown command 'publish'" },
  { name = "classify without a tag", args = { "classify" }, err = "classify takes a tag" },
  { name = "on-main without a commit", args = { "on-main" }, err = "on-main takes a commit" },
  { name = "ci without a commit", args = { "ci" }, err = "ci takes a commit" },
  {
    name = "ci with a short SHA",
    args = { "ci", "abc1234" },
    err = "ci takes a full commit SHA (40 hex digits), not 'abc1234'",
  },
  {
    name = "a timeout that is not a number",
    args = { "ci", SHA },
    env = { RELEASE_CI_TIMEOUT = "1h" },
    err = "RELEASE_CI_TIMEOUT must be a whole number of seconds, not '1h'",
  },
}

T["usage"] = MiniTest.new_set()

for _, case in ipairs(usage_cases) do
  T["usage"][case.name] = function()
    local env, dir = fake_gh({ OK })
    local r = run(case.args, with(env, case.env or {}))
    eq({ r.code, r.stdout }, { 2, "" })
    eq(vim.split(r.stderr, "\n")[1], "release: " .. case.err)
    eq(lines(dir .. "/calls"), {})
  end
end

return T
