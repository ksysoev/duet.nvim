-- The pure parts of tests/linecov.lua: the stats format, the merge of several processes' stats
-- and the summary. Loading it loads no rock and starts nothing.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local linecov = dofile("tests/linecov.lua")

local T = MiniTest.new_set()

local ROOT = "/repo"

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  {
    name = "two files, zero hits left out",
    text = "3:/repo/lua/duet/a.lua\n1 0 2 \n2:bridge/mcp.lua\n0 5 \n",
    want = {
      ["/repo/lua/duet/a.lua"] = { max = 3, [1] = 1, [3] = 2 },
      ["bridge/mcp.lua"] = { max = 2, [2] = 5 },
    },
  },
  { name = "a file with no lines", text = "0:lua/duet/b.lua\n\n", want = { ["lua/duet/b.lua"] = { max = 0 } } },
  { name = "empty", text = "", want = {} },
  {
    name = "cut short: keeps what was read",
    text = "2:lua/duet/a.lua\n4 1 \n3:lua/duet/b.lua\n7 ",
    want = { ["lua/duet/a.lua"] = { max = 2, [1] = 4, [2] = 1 }, ["lua/duet/b.lua"] = { max = 3, [1] = 7 } },
  },
  {
    name = "cut in a header",
    text = "2:lua/duet/a.lua\n4 1 \n3:lua",
    want = {
      ["lua/duet/a.lua"] = { max = 2, [1] = 4, [2] = 1 },
    },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    eq(linecov.parse(case.text), case.want)
  end
end

T["encode()"] = MiniTest.new_set()

T["encode()"]["writes luacov's format, sorted, and parse() reads it back"] = function()
  local stats = {
    ["lua/duet/b.lua"] = { max = 3, [2] = 4 },
    ["bridge/mcp.lua"] = { max = 2, [1] = 1, [2] = 10 },
    ["plugin/duet.lua"] = { max = 0 },
  }
  local text = linecov.encode(stats)
  eq(text, "2:bridge/mcp.lua\n1 10 \n3:lua/duet/b.lua\n0 4 0 \n0:plugin/duet.lua\n\n")
  eq(linecov.parse(text), stats)
end

T["merge()"] = MiniTest.new_set()

local merge_cases = {
  {
    name = "two stats files: hits summed",
    list = {
      "3:/repo/lua/duet/a.lua\n1 0 2 \n",
      "4:/repo/lua/duet/a.lua\n2 3 0 1 \n",
    },
    want = { ["lua/duet/a.lua"] = { max = 4, [1] = 3, [2] = 3, [3] = 2, [4] = 1 } },
  },
  {
    name = "absolute and relative names of one file are one",
    list = { "2:/repo/bridge/mcp.lua\n1 1 \n", "2:bridge/mcp.lua\n0 2 \n" },
    want = { ["bridge/mcp.lua"] = { max = 2, [1] = 1, [2] = 3 } },
  },
  {
    name = "a path with .. counts as the file it names",
    list = { "1:/repo/bridge/../lua/duet/utf8.lua\n2 \n", "1:/repo/lua/duet/utf8.lua\n1 \n" },
    want = { ["lua/duet/utf8.lua"] = { max = 1, [1] = 3 } },
  },
  {
    name = "files outside lua/, bridge/ and plugin/ left out",
    list = {
      "1:/repo/tests/helpers.lua\n5 \n1:/repo/.tests/mini.nvim/lua/mini/test.lua\n1 \n1:/other/lua/x.lua\n1 \n"
        .. "1:/repo/plugin/duet.lua\n1 \n",
    },
    want = { ["plugin/duet.lua"] = { max = 1, [1] = 1 } },
  },
  {
    name = "files no process loaded: no hits",
    list = { "1:/repo/lua/duet/a.lua\n1 \n" },
    files = { "lua/duet/a.lua", "lua/duet/never.lua" },
    want = { ["lua/duet/a.lua"] = { max = 1, [1] = 1 }, ["lua/duet/never.lua"] = { max = 0 } },
  },
  {
    name = "with files: a name that is not one of them left out",
    list = { "1:lua/duet/a.lua\n1 \n1:lua/project.lua\n4 \n" },
    files = { "lua/duet/a.lua" },
    want = { ["lua/duet/a.lua"] = { max = 1, [1] = 1 } },
  },
  { name = "nothing", list = {}, want = {} },
}

for _, case in ipairs(merge_cases) do
  T["merge()"][case.name] = function()
    local list = vim.tbl_map(linecov.parse, case.list)
    eq(linecov.merge(list, ROOT, case.files), case.want)
  end
end

T["include_patterns()"] = MiniTest.new_set()

local include_cases = {
  { name = "absolute, under lua/", file = "/a-b/root/lua/duet/x", want = true },
  { name = "relative, under bridge/", file = "bridge/mcp", want = true },
  { name = "plugin/", file = "/a-b/root/plugin/duet", want = true },
  { name = "tests/", file = "/a-b/root/tests/helpers", want = false },
  { name = "another root", file = "/a-bxroot/lua/duet/x", want = false },
  { name = ".tests/", file = "/a-b/root/.tests/mini.nvim/lua/mini/test", want = false },
}

for _, case in ipairs(include_cases) do
  T["include_patterns()"][case.name] = function()
    local hit = vim.iter(linecov.include_patterns("/a-b/root")):any(function(pattern)
      return case.file:match(pattern) ~= nil
    end)
    eq(hit, case.want)
  end
end

T["summary()"] = MiniTest.new_set()

T["summary()"]["the table at the end of luacov's report"] = function()
  local report = table.concat({
    "==============================================================================",
    "lua/duet/a.lua",
    "==============================================================================",
    "  1 local M = {}",
    "",
    "==============================================================================",
    "Summary",
    "==============================================================================",
    "",
    "File           Hits Missed Coverage",
    "-----------------------------------",
    "lua/duet/a.lua 1    0      100.00%",
    "-----------------------------------",
    "Total          1    0      100.00%",
    "",
  }, "\n")
  eq(
    linecov.summary(report),
    table.concat({
      "Summary",
      "",
      "File           Hits Missed Coverage",
      "-----------------------------------",
      "lua/duet/a.lua 1    0      100.00%",
      "-----------------------------------",
      "Total          1    0      100.00%",
      "",
    }, "\n")
  )
end

T["summary()"]["a report without one"] = function()
  eq({ linecov.summary("nothing\n") }, { nil, "coverage: no summary in luacov's report" })
end

T["enabled()"] = MiniTest.new_set()

T["enabled()"]["only DUET_COVERAGE=1"] = function()
  local saved = vim.env.DUET_COVERAGE
  local got = {}
  for _, value in ipairs({ "1", "0", "", "yes" }) do
    vim.env.DUET_COVERAGE = value
    got[#got + 1] = linecov.enabled()
  end
  vim.env.DUET_COVERAGE = saved
  eq(got, { true, false, false, false })
end

T["paused()"] = MiniTest.new_set()

---Call `fn` with `hook` set as this thread's line hook, and give back what debug.gethook() says
---after, with the hook the run had (luacov's, under coverage) set back.
---@param hook function
---@param fn fun()
---@return function|nil hook
---@return string mask
local function with_hook(hook, fn)
  local saved, mask, count = debug.gethook()
  debug.sethook(hook, "l")
  pcall(fn)
  local after, after_mask = debug.gethook()
  if saved then
    debug.sethook(saved, mask, count)
  else
    debug.sethook(nil, "")
  end
  return after, after_mask
end

T["paused()"]["turns the line hook off for fn and sets it back after"] = function()
  local hook = function() end
  local inside, result
  local after, mask = with_hook(hook, function()
    result = linecov.paused(function()
      inside = debug.gethook()
      return "done"
    end)
  end)
  eq({ inside, result, after == hook, mask }, { nil, "done", true, "l" })
end

T["paused()"]["sets the hook back when fn throws, and the error goes on"] = function()
  local hook = function() end
  local ok, err
  local after = with_hook(hook, function()
    ok, err = pcall(linecov.paused, function()
      error("scan failed", 0)
    end)
  end)
  eq({ ok, err, after == hook }, { false, "scan failed", true })
end

T["paused()"]["without a hook, only calls fn"] = function()
  local saved, mask, count = debug.gethook()
  debug.sethook(nil, "")
  local result = linecov.paused(function()
    return 42
  end)
  local after = debug.gethook()
  if saved then
    debug.sethook(saved, mask, count)
  end
  eq({ result, after }, { 42, nil })
end

return T
