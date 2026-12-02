-- The test runner behind tests/run.sh (not a test file): picks a suite's files, keeps one
-- shard of them, and runs them with mini.test, optionally with a report of the time each
-- file took. Loaded with dofile(); loading it runs nothing, so tests/test_runner.lua can test
-- its pure parts. tests/run.sh calls main(), which reads:
--   DUET_TEST_SUITE  "unit" or "e2e"
--   DUET_TEST_FILES  files to run instead of the whole suite, one per line
--   DUET_TEST_SHARD  "<k>/<n>": run only shard k of n (files split by size, see assign())
--   DUET_TEST_TIMES  "1": after the run, print each file's time and case count
local MiniTest = require("mini.test")

local M = {}

---@class duet.test.Suite
---@field glob string glob under tests/
---@field exclude? string prefix of the paths left out

---@type table<string, duet.test.Suite>
M.SUITES = {
  unit = { glob = "**/test_*.lua", exclude = "tests/e2e/" },
  e2e = { glob = "e2e/**/test_*.lua" },
}

---The test files of a suite, as paths from the repo root (e.g. "tests/test_send.lua"), sorted.
---@param suite string
---@return string[]? files
---@return string? err
function M.suite_files(suite)
  local spec = M.SUITES[suite]
  if not spec then
    return nil, ("unknown suite '%s' (unit or e2e)"):format(tostring(suite))
  end
  local files = vim.tbl_filter(function(file)
    return not spec.exclude or not vim.startswith(file, spec.exclude)
  end, vim.fn.globpath("tests", spec.glob, true, true))
  table.sort(files)
  return files
end

---The files to run: all of the suite's, or the given ones, each of which must be one of them.
---@param suite string
---@param all string[] the suite's files
---@param given string[] files named by the user (may start with "./")
---@return string[]? files
---@return string? err
function M.select(suite, all, given)
  if #given == 0 then
    if #all == 0 then
      return nil, ("no test files in the %s suite"):format(suite)
    end
    return all
  end
  local known = {}
  for _, file in ipairs(all) do
    known[file] = true
  end
  local files, seen = {}, {}
  for _, file in ipairs(given) do
    file = vim.fs.normalize(file):gsub("^%./", "")
    if not known[file] then
      return nil, ("not a test file of the %s suite: %s"):format(suite, file)
    end
    if not seen[file] then
      seen[file] = true
      files[#files + 1] = file
    end
  end
  return files
end

---Parse DUET_TEST_SHARD.
---@param value? string "<k>/<n>", 1 <= k <= n; nil or "" for no sharding
---@return { k: integer, n: integer }? shard nil without one
---@return string? err
function M.parse_shard(value)
  if value == nil or value == "" then
    return nil
  end
  local k, n = value:match("^(%d+)/(%d+)$")
  k, n = tonumber(k), tonumber(n)
  if not k or not n or n < 1 or k < 1 or k > n then
    return nil, ("DUET_TEST_SHARD must be <k>/<n> with 1 <= k <= n, not '%s'"):format(value)
  end
  return { k = k, n = n }
end

---Split files into n shards of about the same weight: the heaviest file first (ties by path),
---each to the shard with the least weight so far (ties: the lowest index). Every file lands in
---exactly one shard; a shard may be empty when there are fewer files than shards. Each shard
---keeps the files in their order in `files`.
---@param files string[]
---@param weight table<string, number> e.g. line counts; a missing file weighs 0
---@param n integer
---@return string[][] shards
function M.assign(files, weight, n)
  local order = vim.list_extend({}, files)
  table.sort(order, function(a, b)
    local wa, wb = weight[a] or 0, weight[b] or 0
    if wa ~= wb then
      return wa > wb
    end
    return a < b
  end)
  local totals, shard_of = {}, {}
  for i = 1, n do
    totals[i] = 0
  end
  for _, file in ipairs(order) do
    local best = 1
    for i = 2, n do
      if totals[i] < totals[best] then
        best = i
      end
    end
    shard_of[file] = best
    totals[best] = totals[best] + (weight[file] or 0)
  end
  local shards = {}
  for i = 1, n do
    shards[i] = {}
  end
  for _, file in ipairs(files) do
    table.insert(shards[shard_of[file]], file)
  end
  return shards
end

---The lines of the time report: one per file, slowest first (ties by path), then the total.
---@param times table<string, { seconds: number, cases: integer }>
---@return string[]
function M.format_times(times)
  local files = vim.tbl_keys(times)
  table.sort(files, function(a, b)
    if times[a].seconds ~= times[b].seconds then
      return times[a].seconds > times[b].seconds
    end
    return a < b
  end)
  local lines, seconds, cases = {}, 0, 0
  for _, file in ipairs(files) do
    local t = times[file]
    lines[#lines + 1] = ("%8.2fs %5d  %s"):format(t.seconds, t.cases, file)
    seconds, cases = seconds + t.seconds, cases + t.cases
  end
  lines[#lines + 1] = ("%8.2fs %5d  total (%d files)"):format(seconds, cases, #files)
  return lines
end

---Wrap a mini.test reporter so it also times each file: the time from one update to the next
---goes to the file of the case the first one was about. `report(times)` gets the times after
---the wrapped reporter's finish; the wrapper does not quit, so the caller does.
---@param reporter table a mini.test reporter (start, update, finish)
---@param report fun(times: table<string, { seconds: number, cases: integer }>)
---@param clock? fun(): number seconds; default vim.uv.hrtime() in seconds
---@return table reporter
function M.timed(reporter, report, clock)
  clock = clock or function()
    return vim.uv.hrtime() / 1e9
  end
  local cases, times, last, last_file = {}, {}, nil, nil
  local function charge(now)
    if last_file then
      times[last_file].seconds = times[last_file].seconds + (now - last)
    end
    last = now
  end
  return {
    start = function(all)
      cases = all
      for _, case in ipairs(all) do
        local file = case.desc[1]
        times[file] = times[file] or { seconds = 0, cases = 0 }
        times[file].cases = times[file].cases + 1
      end
      last = clock()
      if reporter.start then
        reporter.start(all)
      end
    end,
    update = function(case_num)
      charge(clock())
      last_file = cases[case_num].desc[1]
      if reporter.update then
        reporter.update(case_num)
      end
    end,
    finish = function()
      charge(clock())
      if reporter.finish then
        reporter.finish()
      end
      report(times)
    end,
  }
end

---The number of lines of a file, its weight for assign().
---@param file string
---@return integer
local function line_count(file)
  return #vim.fn.readfile(file)
end

local function write(text)
  io.write(text)
  io.flush()
end

---Run the files tests/run.sh asks for (see the header) and quit with mini.test's status: 1 when
---a case failed, 2 when the arguments are wrong.
function M.main()
  local ok, err = pcall(function()
    local suite = vim.env.DUET_TEST_SUITE or "unit"
    local all, files, shard, why
    all, why = M.suite_files(suite)
    if not all then
      error(why, 0)
    end
    local given = vim.split(vim.env.DUET_TEST_FILES or "", "\n", { trimempty = true })
    files, why = M.select(suite, all, given)
    if not files then
      error(why, 0)
    end
    shard, why = M.parse_shard(vim.env.DUET_TEST_SHARD)
    if why then
      error(why, 0)
    end
    if shard then
      local weight = {}
      for _, file in ipairs(files) do
        weight[file] = line_count(file)
      end
      files = M.assign(files, weight, shard.n)[shard.k]
      write(("shard %d/%d: %d files\n"):format(shard.k, shard.n, #files))
      if #files == 0 then
        vim.cmd("qall!")
        return
      end
    end

    local times = vim.env.DUET_TEST_TIMES
    local reporter
    if times ~= nil and times ~= "" and times ~= "0" then
      local stdout = MiniTest.gen_reporter.stdout({ quit_on_finish = false })
      reporter = M.timed(stdout, function(by_file)
        write("\nTime per file (seconds, cases, file):\n" .. table.concat(M.format_times(by_file), "\n") .. "\n")
        local failed = vim.iter(MiniTest.current.all_cases or {}):any(function(case)
          return case.exec ~= nil and #case.exec.fails > 0
        end)
        vim.cmd(("silent! %dcquit"):format(failed and 1 or 0))
      end)
    end
    MiniTest.run({
      collect = {
        find_files = function()
          return files
        end,
      },
      execute = { reporter = reporter },
    })
  end)
  -- An error here quits: left alone, it would leave the headless Neovim waiting.
  if not ok then
    vim.api.nvim_echo({ { "tests/run.sh: " .. tostring(err) .. "\n" } }, true, { err = true })
    vim.cmd("cquit 2")
  end
end

return M
