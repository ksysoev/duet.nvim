-- The pure parts of tests/runner.lua: file selection, shards and the time report.
local MiniTest = require("mini.test")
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

T["parse_shard()"] = MiniTest.new_set()

local shard_cases = {
  { name = "unset", value = nil, want = nil },
  { name = "empty", value = "", want = nil },
  { name = "first of three", value = "1/3", want = { k = 1, n = 3 } },
  { name = "last of three", value = "3/3", want = { k = 3, n = 3 } },
  { name = "one of one", value = "1/1", want = { k = 1, n = 1 } },
  { name = "k above n", value = "4/3", err = true },
  { name = "k zero", value = "0/3", err = true },
  { name = "n zero", value = "0/0", err = true },
  { name = "no slash", value = "2", err = true },
  { name = "spaces", value = " 1/3", err = true },
  { name = "negative", value = "-1/3", err = true },
}

for _, case in ipairs(shard_cases) do
  T["parse_shard()"][case.name] = function()
    local shard, err = runner.parse_shard(case.value)
    eq(shard, case.want)
    if case.err then
      eq(err, ("DUET_TEST_SHARD must be <k>/<n> with 1 <= k <= n, not '%s'"):format(case.value))
    else
      eq(err, nil)
    end
  end
end

T["assign()"] = MiniTest.new_set()

local WEIGHT = { a = 100, b = 60, c = 50, d = 40, e = 10, f = 10 }
local FILES = { "a", "b", "c", "d", "e", "f" }

local assign_cases = {
  { name = "one shard has every file", n = 1, want = { FILES } },
  -- a(100) → 1; b(60) → 2; c(50) → 2 (60 < 100); d(40) → 1 (100 < 110); e, f (10) → 2 (110, 120 < 140).
  { name = "two shards balance the weight", n = 2, want = { { "a", "d" }, { "b", "c", "e", "f" } } },
  -- a → 1, b → 2, c → 3, d → 3 (50 < 60), e → 2 (60 < 90), f → 2 (70 < 90).
  { name = "three shards", n = 3, want = { { "a" }, { "b", "e", "f" }, { "c", "d" } } },
  {
    name = "more shards than files leaves some empty",
    n = 8,
    want = { { "a" }, { "b" }, { "c" }, { "d" }, { "e" }, { "f" }, {}, {} },
  },
  -- Equal weights: by path, each to the lowest shard with the least weight.
  {
    name = "ties go by path",
    n = 2,
    weight = { a = 1, b = 1, c = 1, d = 1, e = 1, f = 1 },
    want = { { "a", "c", "e" }, { "b", "d", "f" } },
  },
}

for _, case in ipairs(assign_cases) do
  T["assign()"][case.name] = function()
    eq(runner.assign(FILES, case.weight or WEIGHT, case.n), case.want)
  end
end

T["assign()"]["every file lands in exactly one shard"] = function()
  local files, weight = {}, {}
  for i = 1, 57 do
    local file = ("tests/test_%02d.lua"):format(i)
    files[#files + 1] = file
    weight[file] = (i * 37) % 101
  end
  for n = 1, 9 do
    local seen = {}
    for _, shard in ipairs(runner.assign(files, weight, n)) do
      for _, file in ipairs(shard) do
        eq(seen[file], nil)
        seen[file] = true
      end
    end
    eq(vim.tbl_count(seen), #files)
  end
end

T["assign()"]["the result does not depend on the input order"] = function()
  local reversed = vim.fn.reverse(vim.deepcopy(FILES))
  local sorted = vim.tbl_map(function(shard)
    table.sort(shard)
    return shard
  end, runner.assign(reversed, WEIGHT, 3))
  eq(sorted, runner.assign(FILES, WEIGHT, 3))
end

T["assign()"]["a file with no time weighs the median"] = function()
  -- Known: a 100, b 60, c 50, so "new" weighs 60 and comes after b (by path):
  -- a → 1, b → 2, new → 3, c → 2 (the lowest index of the two at 60).
  local files = { "a", "b", "c", "new" }
  eq(runner.assign(files, { a = 100, b = 60, c = 50 }, 3), { { "a" }, { "b", "c" }, { "new" } })
end

T["assign()"]["files with no times at all land once each"] = function()
  eq(runner.assign({ "a", "b", "c" }, {}, 2), { { "a", "c" }, { "b" } })
end

T["assign()"]["a file with no time weighs the median of the files given, not of the others"] = function()
  -- The others (an e2e file's 1000 s) would make "new" the heaviest; among a and new, it weighs 10.
  eq(runner.assign({ "a", "new" }, { a = 10, ["e2e/x"] = 1000, ["e2e/y"] = 1000 }, 2), { { "a" }, { "new" } })
end

T["default_weight()"] = MiniTest.new_set()

local default_cases = {
  { name = "no times", weight = {}, want = 1 },
  { name = "one time", weight = { a = 7 }, want = 7 },
  { name = "odd count: the middle", weight = { a = 1, b = 9, c = 4 }, want = 4 },
  { name = "even count: the lower middle", weight = { a = 1, b = 9, c = 4, d = 6 }, want = 4 },
}

for _, case in ipairs(default_cases) do
  T["default_weight()"][case.name] = function()
    eq(runner.default_weight(case.weight), case.want)
  end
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

return T
