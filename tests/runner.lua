-- The test runner behind tests/run.sh (not a test file): picks a suite's files, keeps one
-- shard of them, and runs them with mini.test, optionally with a report of the time each
-- file took. Loaded with dofile(); loading it runs nothing, so tests/test_runner.lua can test
-- its pure parts. tests/run.sh calls main(), which reads:
--   DUET_TEST_SUITE  "unit" or "e2e"
--   DUET_TEST_FILES  files to run instead of the whole suite, one per line
--   DUET_TEST_SHARD  "<k>/<n>": run only shard k of n (files split by their time in
--                    tests/times.lua, see assign())
--   DUET_TEST_TIMES  "1": after the run, print each file's time and case count; a path that
--                    ends in .lua (e.g. tests/times.lua): print them and also write them there,
--                    over the entries of the files that ran; "" or "0": off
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

---The default weight of a file that has no time yet: the median of the known times (the
---lower middle one for an even count), or 1 when none is known.
---@param weight table<string, number>
---@return number
function M.default_weight(weight)
  local known = vim.tbl_values(weight)
  if #known == 0 then
    return 1
  end
  table.sort(known)
  return known[math.ceil(#known / 2)]
end

---Split files into n shards of about the same weight: the heaviest file first (ties by path),
---each to the shard with the least weight so far (ties: the lowest index). Every file lands in
---exactly one shard; a shard may be empty when there are fewer files than shards. Each shard
---keeps the files in their order in `files`.
---@param files string[]
---@param weight table<string, number> seconds per file (tests/times.lua); a file missing from
---it weighs the default_weight() of the known times of `files` (so of one suite, not the others)
---@param n integer
---@return string[][] shards
function M.assign(files, weight, n)
  local known, own = weight, {}
  for _, file in ipairs(files) do
    own[file] = known[file]
  end
  local default = M.default_weight(own)
  weight = setmetatable({}, {
    __index = function(_, file)
      return known[file] or default
    end,
  })
  local order = vim.list_extend({}, files)
  table.sort(order, function(a, b)
    local wa, wb = weight[a], weight[b]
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
    totals[best] = totals[best] + weight[file]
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
---goes to the file of the case the first one was about. `report(times, err)` gets the times
---after the wrapped reporter's finish, and the error that finish threw, if any: it always runs,
---and the wrapper does not quit, so the caller does.
---@param reporter table a mini.test reporter (start, update, finish)
---@param report fun(times: table<string, { seconds: number, cases: integer }>, err?: string)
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
      local ok, err = true, nil
      if reporter.finish then
        ok, err = pcall(reporter.finish)
      end
      report(times, not ok and tostring(err) or nil)
    end,
  }
end

M.TIMES_FILE = "tests/times.lua"

local TIMES_HEADER = {
  "-- Seconds each test file took in a run of its suite, written by tests/runner.lua. It only",
  "-- steers how DUET_TEST_SHARD splits the files into shards of about the same time; it never",
  "-- decides which cases run, and a file missing here gets the median time. Refresh it with",
  "--   DUET_TEST_TIMES=tests/times.lua mise run test",
  "--   DUET_TEST_TIMES=tests/times.lua mise run test:e2e",
  "-- (each run updates the entries of the files it ran).",
}

---Read a times file: the table it returns, or an empty one when it is missing or broken.
---@param path string
---@return table<string, number>
function M.read_times(path)
  local ok, times = pcall(dofile, path)
  if not ok or type(times) ~= "table" then
    return {}
  end
  return times
end

---The text of a times file: `old` with the files in `times` replaced, sorted by path, seconds
---rounded to hundredths.
---@param old table<string, number>
---@param times table<string, { seconds: number }>
---@return string
function M.times_text(old, times)
  local merged = vim.deepcopy(old)
  for file, t in pairs(times) do
    merged[file] = math.floor(t.seconds * 100 + 0.5) / 100
  end
  local files = vim.tbl_keys(merged)
  table.sort(files)
  local lines = vim.list_extend({}, TIMES_HEADER)
  lines[#lines + 1] = "return {"
  for _, file in ipairs(files) do
    lines[#lines + 1] = ("  [%q] = %.2f,"):format(file, merged[file])
  end
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

---Parse DUET_TEST_TIMES.
---@param value? string
---@return { path?: string }? times nil when off; `path` when the times are written there too
---@return string? err
function M.parse_times(value)
  if value == nil or value == "" or value == "0" then
    return nil
  end
  if value == "1" then
    return {}
  end
  if value:match("%.lua$") then
    return { path = value }
  end
  return nil, ("DUET_TEST_TIMES must be 1, 0 or a path ending in .lua, not '%s'"):format(value)
end

---Write the times of a run into the times file at `path`, over its entries for those files.
---@param path string
---@param times table<string, { seconds: number }>
---@return boolean? ok
---@return string? err
function M.write_times(path, times)
  local ok, err = pcall(function()
    local text = M.times_text(M.read_times(path), times)
    if vim.fn.writefile(vim.split(text, "\n", { trimempty = true }), path) ~= 0 then
      error("writefile failed", 0)
    end
  end)
  if not ok then
    return nil, ("could not write %s: %s"):format(path, tostring(err))
  end
  return true
end

local function write(text)
  io.write(text)
  io.flush()
end

---Run the files tests/run.sh asks for (see the header) and quit with its status: 0 when every
---case passed (or the shard has no files); 1 when a case failed, or the report of times (or its
---write) failed; 2 when the arguments or environment are wrong, or a test file fails to load.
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
    local times
    times, why = M.parse_times(vim.env.DUET_TEST_TIMES)
    if why then
      error(why, 0)
    end
    if shard then
      files = M.assign(files, M.read_times(M.TIMES_FILE), shard.n)[shard.k]
      write(("shard %d/%d: %d files\n"):format(shard.k, shard.n, #files))
      if #files == 0 then
        vim.cmd("qall!")
        return
      end
    end

    local reporter
    if times then
      local stdout = MiniTest.gen_reporter.stdout({ quit_on_finish = false })
      reporter = M.timed(stdout, function(by_file, finish_err)
        local failed = vim.iter(MiniTest.current.all_cases or {}):any(function(case)
          return case.exec ~= nil and #case.exec.fails > 0
        end)
        if finish_err then
          vim.api.nvim_echo({ { "tests/run.sh: the reporter failed: " .. finish_err .. "\n" } }, true, { err = true })
          failed = true
        end
        -- The report must not keep the run from quitting: a failure here fails the run.
        local reported, report_err = pcall(function()
          write("\nTime per file (seconds, cases, file):\n" .. table.concat(M.format_times(by_file), "\n") .. "\n")
          if times.path then
            local written, write_err = M.write_times(times.path, by_file)
            if not written then
              error(write_err, 0)
            end
          end
        end)
        if not reported then
          vim.api.nvim_echo({ { "tests/run.sh: " .. tostring(report_err) .. "\n" } }, true, { err = true })
          failed = true
        end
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
