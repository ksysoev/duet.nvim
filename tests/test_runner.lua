-- The pure parts of tests/runner.lua: file selection and the time report; and the environment
-- tests/run.sh gives a run.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local runner = dofile("tests/runner.lua")

local T = MiniTest.new_set()

T["select()"] = MiniTest.new_set()

local ALL = { "tests/test_a.lua", "tests/test_b.lua", "tests/test_c.lua" }

local select_cases = {
  { name = "no files: the whole suite", given = {}, want = ALL },
  {
    name = "given files, in their order",
    given = { "tests/test_c.lua", "tests/test_a.lua" },
    want = {
      "tests/test_c.lua",
      "tests/test_a.lua",
    },
  },
  { name = "a leading ./", given = { "./tests/test_b.lua" }, want = { "tests/test_b.lua" } },
  {
    name = "a file given twice runs once",
    given = { "tests/test_b.lua", "tests/test_b.lua" },
    want = {
      "tests/test_b.lua",
    },
  },
  {
    name = "a file not in the suite",
    given = { "tests/test_a.lua", "tests/e2e/test_x.lua" },
    err = "not a test file of the unit suite: tests/e2e/test_x.lua",
  },
  { name = "a missing file", given = { "tests/nope.lua" }, err = "not a test file of the unit suite: tests/nope.lua" },
  { name = "an empty suite", all = {}, given = {}, err = "no test files in the unit suite" },
}

for _, case in ipairs(select_cases) do
  T["select()"][case.name] = function()
    local files, err = runner.select("unit", case.all or ALL, case.given)
    eq({ files, err }, { case.want, case.err })
  end
end

T["suite_files()"] = MiniTest.new_set()

T["suite_files()"]["unit leaves e2e out, e2e has only e2e"] = function()
  local unit = assert(runner.suite_files("unit"))
  local e2e = assert(runner.suite_files("e2e"))
  eq(vim.tbl_contains(unit, "tests/test_runner.lua"), true)
  eq(
    vim.iter(unit):any(function(file)
      return vim.startswith(file, "tests/e2e/")
    end),
    false
  )
  eq(#e2e > 0, true)
  eq(
    vim.iter(e2e):all(function(file)
      return vim.startswith(file, "tests/e2e/")
    end),
    true
  )
end

T["suite_files()"]["an unknown suite"] = function()
  eq({ runner.suite_files("all") }, { nil, "unknown suite 'all' (unit or e2e)" })
end

T["times_text()"] = MiniTest.new_set()

T["times_text()"]["merges the run into the old times, sorted, and reads back"] = function()
  local text = runner.times_text(
    { ["tests/test_b.lua"] = 2, ["tests/test_c.lua"] = 3 },
    { ["tests/test_a.lua"] = { seconds = 1.234 }, ["tests/test_b.lua"] = { seconds = 0.005 } }
  )
  local lines = vim.split(text, "\n", { trimempty = true })
  eq(vim.list_slice(lines, #lines - 4), {
    "return {",
    '  ["tests/test_a.lua"] = 1.23,',
    '  ["tests/test_b.lua"] = 0.01,',
    '  ["tests/test_c.lua"] = 3.00,',
    "}",
  })
  eq(assert(loadstring(text))(), { ["tests/test_a.lua"] = 1.23, ["tests/test_b.lua"] = 0.01, ["tests/test_c.lua"] = 3 })
end

T["parse_times()"] = MiniTest.new_set()

local parse_times_cases = {
  { name = "unset", value = nil, want = nil },
  { name = "empty", value = "", want = nil },
  { name = "zero", value = "0", want = nil },
  { name = "one prints", value = "1", want = {} },
  { name = "a .lua path writes too", value = "tests/times.lua", want = { path = "tests/times.lua" } },
  { name = "another value", value = "yes", err = "DUET_TEST_TIMES must be 1, 0 or a path ending in .lua, not 'yes'" },
  { name = "a path not ending in .lua", value = "times.txt", err = true },
}

for _, case in ipairs(parse_times_cases) do
  T["parse_times()"][case.name] = function()
    local times, err = runner.parse_times(case.value)
    eq(times, case.want)
    if case.err == true then
      eq(type(err), "string")
    else
      eq(err, case.err)
    end
  end
end

T["write_times()"] = MiniTest.new_set()

T["write_times()"]["writes over the old entries"] = function()
  local path = vim.fs.joinpath(vim.fn.tempname(), "times.lua")
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ "return { ['tests/test_a.lua'] = 5, ['tests/test_b.lua'] = 2 }" }, path)
  eq({ runner.write_times(path, { ["tests/test_a.lua"] = { seconds = 1 } }) }, { true })
  eq(runner.read_times(path), { ["tests/test_a.lua"] = 1, ["tests/test_b.lua"] = 2 })
  vim.fn.delete(vim.fs.dirname(path), "rf")
end

T["write_times()"]["reports a path it cannot write"] = function()
  local ok, err = runner.write_times("/nonexistent/dir/times.lua", { ["tests/test_a.lua"] = { seconds = 1 } })
  eq(ok, nil)
  eq(vim.startswith(assert(err, "no error"), "could not write /nonexistent/dir/times.lua: "), true)
end

T["read_times()"] = MiniTest.new_set()

T["read_times()"]["a missing file is no times"] = function()
  eq(runner.read_times("tests/no-such-times.lua"), {})
end

T["timed()"] = MiniTest.new_set()

T["timed()"]["reports even when the wrapped finish throws"] = function()
  local got
  local reporter = runner.timed({
    finish = function()
      error("boom", 0)
    end,
  }, function(times, err)
    got = { times = times, err = err }
  end, function()
    return 0
  end)
  reporter.start({ { desc = { "a.lua", "one" } } })
  reporter.update(1)
  reporter.finish()
  eq(got, { times = { ["a.lua"] = { seconds = 0, cases = 1 } }, err = "boom" })
end

T["format_times()"] = MiniTest.new_set()

T["format_times()"]["slowest first, then the total"] = function()
  eq(
    runner.format_times({
      ["tests/test_b.lua"] = { seconds = 1.5, cases = 3 },
      ["tests/test_a.lua"] = { seconds = 12.25, cases = 40 },
      ["tests/test_c.lua"] = { seconds = 1.5, cases = 2 },
    }),
    {
      "   12.25s    40  tests/test_a.lua",
      "    1.50s     3  tests/test_b.lua",
      "    1.50s     2  tests/test_c.lua",
      "   15.25s    45  total (3 files)",
    }
  )
end

T["format_times()"]["no files"] = function()
  eq(runner.format_times({}), { "    0.00s     0  total (0 files)" })
end

T["timed()"]["charges the time between updates to the file of the case"] = function()
  local now = 0
  local calls, got = {}, nil
  local inner = {
    start = function(cases)
      calls[#calls + 1] = "start " .. #cases
    end,
    update = function(n)
      calls[#calls + 1] = "update " .. n
    end,
    finish = function()
      calls[#calls + 1] = "finish"
    end,
  }
  local reporter = runner.timed(inner, function(times)
    calls[#calls + 1] = "report"
    got = times
  end, function()
    return now
  end)
  local cases = { { desc = { "a.lua", "one" } }, { desc = { "a.lua", "two" } }, { desc = { "b.lua", "three" } } }
  -- Start-up time before the first update goes to no file.
  now = 1
  reporter.start(cases)
  now = 2
  reporter.update(1)
  now = 4
  reporter.update(1)
  now = 5
  reporter.update(2)
  now = 10
  reporter.update(3)
  now = 13
  reporter.finish()
  eq(calls, { "start 3", "update 1", "update 1", "update 2", "update 3", "finish", "report" })
  eq(got, { ["a.lua"] = { seconds = 8, cases = 2 }, ["b.lua"] = { seconds = 3, cases = 1 } })
end

-- The variables duet gives an agent, which tests/run.sh leaves out of a run (#348).
local AGENT_ENV = { "NVIM", "DUET_SESSION", "DUET_LOG_LEVEL", "DUET_LUA_DIR" }

T["run.sh"] = MiniTest.new_set()

T["run.sh"]["the runner and its children have none of the variables duet gives an agent"] = function()
  local child = h.new_child()
  child.setup()
  local got = { runner = {}, child = {} }
  for _, name in ipairs(AGENT_ENV) do
    got.runner[name] = vim.env[name] or false
    got.child[name] = child.lua_get("vim.env[...] or false", { name })
  end
  child.stop()
  -- A child's $NVIM is the runner's own server: Neovim sets it for every job it starts.
  eq(got, {
    runner = { NVIM = false, DUET_SESSION = false, DUET_LOG_LEVEL = false, DUET_LUA_DIR = false },
    child = { NVIM = vim.v.servername, DUET_SESSION = false, DUET_LOG_LEVEL = false, DUET_LUA_DIR = false },
  })
end

T["run.sh"]["a run from a duet agent's terminal passes the level cases"] = function()
  -- What a shell in duet's agent terminal has, with the debug level tests/AGENTS.md suggests; no
  -- times report from the inner run.
  local env = {
    NVIM = "/nonexistent/duet-parent.sock",
    DUET_SESSION = "outer",
    DUET_LOG_LEVEL = "debug",
    DUET_TEST_TIMES = "",
  }
  local result = vim
    .system({ "sh", "tests/run.sh", "unit", "tests/test_log.lua" }, { env = env, text = true })
    :wait(h.timeout(120000))
  -- The inner run's output only when it failed, so the failure shows why.
  local output = result.code == 0 and "" or (result.stdout or "") .. (result.stderr or "")
  eq({ code = result.code, output = output }, { code = 0, output = "" })
end

return T
