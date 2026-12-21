-- Line coverage of the test runs, with luacov: off unless DUET_COVERAGE=1.
--
-- Every process the tests run collects its own: the test runner and each child Neovim
-- (tests/minimal_init.lua calls start()), and each bridge process (bridge/boot.lua calls
-- start()). Each writes its own stats file under .tests/coverage/stats/ on VimLeave: luacov does
-- not lock a shared stats file, and `qa!` and `cquit` bypass os.exit(), where luacov would save.
-- VimLeave runs after every VimLeavePre handler, so duet's exit work is counted too. A process
-- that is killed loses its stats.
--
-- `mise run coverage` (tests/coverage.sh) runs both suites so, then `nvim -l tests/linecov.lua
-- report` merges the stats files and writes, under .tests/coverage/:
--   lcov.info          the LCOV tracefile, paths from the repo root
--   summary.txt        hits, misses and coverage per file and in total (also printed)
--   luacov.report.out  luacov's report: every line of each file with its hits
--   luacov.stats.out   the merged stats
-- Only lua/, bridge/ and plugin/ are counted; a file there that no process loaded counts with no
-- hits. luacov and its LCOV reporter are rocks in .tests/rocks/ (`mise run deps:coverage`).
--
-- Loading this file runs nothing and loads no rock (tests/test_linecov.lua tests its pure
-- parts); start() and report() load luacov.

local M = {}

---The repo root, absolute.
M.root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

---The directories counted, from the repo root.
M.DIRS = { "lua", "bridge", "plugin" }

---@alias duet.test.LineStats table<string, { max: integer, [integer]: integer }>
---Stats by file name: `max` is the highest line number with an entry, each line its hits.

---Where the outputs go: <root>/.tests/coverage.
---@return string
function M.out_dir()
  return M.root .. "/.tests/coverage"
end

---Where each process writes its stats file.
---@return string
function M.stats_dir()
  return M.out_dir() .. "/stats"
end

---Whether coverage is on: DUET_COVERAGE=1.
---@return boolean
function M.enabled()
  return os.getenv("DUET_COVERAGE") == "1"
end

---Put the rocks in .tests/rocks/ on package.path.
local function use_rocks()
  local share = M.root .. "/.tests/rocks/share/lua/5.1"
  package.path = ("%s/?.lua;%s/?/init.lua;%s"):format(share, share, package.path)
end

---luacov's include patterns for the counted directories under `root`: a file is loaded by its
---absolute path ('runtimepath', a bridge's dofile()) or relative to the repo root (a test's
---dofile()).
---@param root string
---@return string[]
function M.include_patterns(root)
  local patterns = {}
  for _, dir in ipairs(M.DIRS) do
    patterns[#patterns + 1] = "^" .. vim.pesc(root .. "/" .. dir) .. "/"
    patterns[#patterns + 1] = "^" .. dir .. "/"
  end
  return patterns
end

---Start collecting in this process when DUET_COVERAGE=1, saving to a stats file of its own on
---VimLeave. Without DUET_COVERAGE=1 it does nothing and loads nothing. It never writes to
---stdout (a bridge's stdout is the protocol's).
---@return boolean? started true when collecting (or already), false when coverage is off
---@return string? err why it could not start, e.g. luacov is not installed
function M.start()
  if not M.enabled() then
    return false
  end
  use_rocks()
  local ok, runner = pcall(require, "luacov.runner")
  if not ok then
    return nil, "coverage: luacov is not in .tests/rocks; run `mise run deps:coverage`"
  end
  if runner.initialized then
    return true
  end
  local dir = M.stats_dir()
  if vim.fn.mkdir(dir, "p") == 0 then
    return nil, "coverage: could not create " .. dir
  end
  -- Line hooks do not run in code LuaJIT has already compiled: compile nothing from now on.
  -- (A Neovim built with PUC Lua has no jit module.)
  local has_jit, jit = pcall(require, "jit")
  if has_jit then
    jit.off()
    jit.flush()
  end
  local started, err = pcall(runner.init, {
    statsfile = ("%s/%d-%d.out"):format(dir, vim.fn.getpid(), vim.uv.hrtime()),
    reportfile = M.out_dir() .. "/luacov.report.out",
    include = M.include_patterns(M.root),
    exclude = {},
  })
  if not started then
    return nil, "coverage: luacov failed to start: " .. tostring(err)
  end
  vim.api.nvim_create_autocmd("VimLeave", {
    desc = "duet tests: save the line coverage stats",
    callback = function()
      -- Only on a real exit: a test's `doautocmd VimLeave` would end the collecting (luacov
      -- saves once).
      if vim.v.exiting == vim.NIL then
        return
      end
      -- Silent even when the save fails: a bridge must not write to stderr when it fails open.
      pcall(runner.shutdown)
    end,
  })
  return true
end

---Call `fn` with this thread's line hook (luacov's, when collecting) off, and set it back after,
---also when `fn` throws (the error goes on). For a test that scans the repo's files in the
---runner and runs none of the counted ones: under the hook, with the JIT off, a scan of every
---line takes minutes on CI, and it counts no line. Without a hook it only calls `fn`.
---@generic T
---@param fn fun(): T
---@return T
function M.paused(fn)
  local hook, mask, count = debug.gethook()
  if not hook then
    return fn()
  end
  debug.sethook(nil, "")
  local ok, result = pcall(fn)
  debug.sethook(hook, mask, count)
  if not ok then
    error(result, 0)
  end
  return result
end

---Parse a luacov stats file: for each file, a line `<max>:<name>` and a line of `<max>` hit
---counts, each followed by a space. A file cut short (a process killed while writing) keeps what
---was read.
---@param text string
---@return duet.test.LineStats
function M.parse(text)
  local stats = {}
  local lines = vim.split(text, "\n", { plain = true })
  local i = 1
  while i <= #lines do
    local max, name = lines[i]:match("^(%d+):(.+)$")
    -- A header with no line after it may be cut short itself.
    if not max or lines[i + 1] == nil then
      break
    end
    local file = { max = tonumber(max) }
    local line = 0
    for text_hits in lines[i + 1]:gmatch("(%d+) ") do
      line = line + 1
      if line > file.max then
        break
      end
      local hits = tonumber(text_hits)
      if hits > 0 then
        file[line] = hits
      end
    end
    stats[name] = file
    i = i + 2
  end
  return stats
end

---The text of a stats file, in luacov's format (`parse` reads it back), files sorted by name.
---@param stats duet.test.LineStats
---@return string
function M.encode(stats)
  local names = vim.tbl_keys(stats)
  table.sort(names)
  local out = {}
  for _, name in ipairs(names) do
    local file = stats[name]
    out[#out + 1] = ("%d:%s\n"):format(file.max, name)
    local hits = {}
    for line = 1, file.max do
      hits[line] = tostring(file[line] or 0) .. " "
    end
    out[#out + 1] = table.concat(hits) .. "\n"
  end
  return table.concat(out)
end

---A file name in the stats as a path from the repo root, or nil when it is not counted.
---@param name string
---@param root string
---@return string?
function M.relative(name, root)
  -- protocol.lua loads bridge/../lua/duet/utf8.lua.
  name = vim.fs.normalize(name)
  if vim.startswith(name, root .. "/") then
    name = name:sub(#root + 2)
  end
  for _, dir in ipairs(M.DIRS) do
    if vim.startswith(name, dir .. "/") then
      return name
    end
  end
  return nil
end

---Merge the stats of several processes: the hits of each line summed, file names as paths from
---`root` (the same file loaded by its absolute and its relative path is one), files not counted
---left out, and each of `files` that no process loaded added with no hits. With `files`, a name
---that is not one of them is left out too: a relative name loaded from another directory (e.g.
---a test project's lua/x.lua) is not a file of the repo.
---@param list duet.test.LineStats[]
---@param root string
---@param files? string[] the counted files, from the repo root
---@return duet.test.LineStats
function M.merge(list, root, files)
  local merged, known = {}, nil
  if files then
    known = {}
    for _, rel in ipairs(files) do
      known[rel] = true
    end
  end
  for _, stats in ipairs(list) do
    for name, file in pairs(stats) do
      local rel = M.relative(name, root)
      if rel and (not known or known[rel]) then
        local into = merged[rel] or { max = 0 }
        merged[rel] = into
        into.max = math.max(into.max, file.max)
        for line, hits in pairs(file) do
          if type(line) == "number" then
            into[line] = (into[line] or 0) + hits
          end
        end
      end
    end
  end
  for _, rel in ipairs(files or {}) do
    merged[rel] = merged[rel] or { max = 0 }
  end
  return merged
end

---The summary at the end of luacov's report: the table of files and the total.
---@param report string the text of luacov.report.out
---@return string? summary
---@return string? err
function M.summary(report)
  local at = report:find("\nSummary\n=+\n", 1)
  if not at then
    return nil, "coverage: no summary in luacov's report"
  end
  local text = report:sub(at + 1):gsub("^Summary\n=+\n\n?", "")
  return "Summary\n\n" .. text
end

---The counted files, as paths from the repo root, sorted.
---@return string[]
local function source_files()
  local files = {}
  for _, dir in ipairs(M.DIRS) do
    for _, path in ipairs(vim.fn.globpath(M.root, dir .. "/**/*.lua", true, true)) do
      files[#files + 1] = path:sub(#M.root + 2)
    end
  end
  table.sort(files)
  return files
end

local function read(path)
  local fd = assert(io.open(path, "rb"))
  local text = fd:read("*a")
  fd:close()
  return text
end

local function write(path, text)
  local fd = assert(io.open(path, "wb"))
  fd:write(text)
  fd:close()
end

---Merge the stats files of a run and write the reports (see the header). Run from any
---directory: it works in the repo root, where luacov reads the sources.
function M.report()
  local out = M.out_dir()
  local paths = vim.fn.glob(M.stats_dir() .. "/*.out", true, true)
  if #paths == 0 then
    error(("no stats files in %s: run the tests with DUET_COVERAGE=1"):format(M.stats_dir()), 0)
  end
  local list = {}
  for _, path in ipairs(paths) do
    list[#list + 1] = M.parse(read(path))
  end
  local statsfile = out .. "/luacov.stats.out"
  write(statsfile, M.encode(M.merge(list, M.root, source_files())))

  vim.fn.chdir(M.root)
  use_rocks()
  local runner = require("luacov.runner")
  -- luacov keeps the first configuration it loads: change its reportfile for the second report.
  local conf = runner.load_config({
    statsfile = statsfile,
    reportfile = out .. "/luacov.report.out",
    include = M.include_patterns(M.root),
  })
  require("luacov.reporter").report()
  conf.reportfile = out .. "/lcov.info"
  require("luacov.reporter.lcov").report()

  local summary = assert(M.summary(read(out .. "/luacov.report.out")))
  write(out .. "/summary.txt", summary)
  io.write(
    summary,
    ("\nStats files: %d\nLCOV: %s\nSummary: %s\n"):format(#paths, out .. "/lcov.info", out .. "/summary.txt")
  )
end

-- `nvim -l tests/linecov.lua report` (`nvim -l` gives its arguments in _G.arg, not `...`). A
-- dofile() of this file, from another script run with `nvim -l`, runs nothing.
-- selene: allow(global_usage)
local arg = _G.arg
if type(arg) == "table" and arg[1] == "report" and tostring(arg[0]):match("linecov%.lua$") then
  local ok, err = pcall(M.report)
  if not ok then
    -- selene: allow(incorrect_standard_library_use)
    io.stderr:write("tests/linecov.lua: ", tostring(err), "\n")
    vim.cmd("cquit 1")
  end
end

return M
