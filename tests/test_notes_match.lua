-- Unit tests of duet.notes.match: where a note's saved lines are in its file now (pure).

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local match = require("duet.notes.match")

---`n` lines "l1" … "l<n>".
---@param n integer
---@return string[]
local function numbered(n)
  local out = {}
  for i = 1, n do
    out[i] = "l" .. i
  end
  return out
end

---`lines` with `extra` put before line `at`.
---@param lines string[]
---@param at integer
---@param extra string[]
---@return string[]
local function insert(lines, at, extra)
  local out = vim.list_slice(lines, 1, at - 1)
  vim.list_extend(out, extra)
  return vim.list_extend(out, vim.list_slice(lines, at))
end

---`n` blank lines.
---@param n integer
---@return string[]
local function blanks(n)
  local out = {}
  for i = 1, n do
    out[i] = ""
  end
  return out
end

local T = MiniTest.new_set()

-- Each case: the file's lines, the saved lines and line, the window (default M.WINDOW), the line found.
local cases = {
  { name = "at its line", lines = numbered(5), want = { "l3" }, start = 3, found = 3 },
  { name = "moved down", lines = insert(numbered(5), 1, { "a", "b" }), want = { "l3" }, start = 3, found = 5 },
  { name = "moved up", lines = { "l2", "l3", "l4" }, want = { "l3" }, start = 3, found = 2 },
  {
    name = "a range of 3 lines, moved down",
    lines = insert(numbered(8), 2, { "x" }),
    want = { "l4", "l5", "l6" },
    start = 4,
    found = 5,
  },
  {
    name = "a range with one line changed: not found",
    lines = { "l1", "l2", "l3", "changed", "l5" },
    want = { "l3", "l4", "l5" },
    start = 3,
    found = nil,
  },
  {
    name = "two matches: the nearest",
    lines = { "x", "a", "x", "x", "x", "x", "a" },
    want = { "a" },
    start = 5,
    found = 7,
  },
  { name = "a tie: the earlier one", lines = { "a", "x", "x", "a" }, want = { "a" }, start = 2, found = 1 },
  {
    name = "a tie past the start: the earlier one",
    lines = { "x", "a", "x", "a" },
    want = { "a" },
    start = 3,
    found = 2,
  },
  {
    name = "outside the window, the only match",
    lines = vim.list_extend(blanks(20), { "a" }),
    want = { "a" },
    start = 1,
    window = 5,
    found = 21,
  },
  {
    name = "outside the window, two matches: none",
    lines = vim.list_extend(vim.list_extend(blanks(20), { "a" }), vim.list_extend(blanks(20), { "a" })),
    want = { "a" },
    start = 1,
    window = 5,
    found = nil,
  },
  {
    name = "inside the window though another is outside it",
    lines = vim.list_extend(vim.list_extend(blanks(3), { "a" }), vim.list_extend(blanks(20), { "a" })),
    want = { "a" },
    start = 1,
    window = 5,
    found = 4,
  },
  { name = "gone", lines = { "l1", "l2", "l4" }, want = { "l3" }, start = 3, found = nil },
  { name = "an empty file", lines = {}, want = { "l1" }, start = 1, found = nil },
  { name = "an empty line in an empty buffer", lines = { "" }, want = { "" }, start = 1, found = 1 },
  { name = "start past the end", lines = { "a", "b" }, want = { "b" }, start = 9, found = 2 },
  { name = "a range longer than the file", lines = { "a" }, want = { "a", "b" }, start = 1, found = nil },
  { name = "no lines wanted", lines = { "a" }, want = {}, start = 1, found = nil },
}

T["find()"] = MiniTest.new_set()

for _, case in ipairs(cases) do
  T["find()"][case.name] = function()
    eq(match.find(case.lines, case.want, case.start, case.window), case.found)
  end
end

T["find()"]["the default window is 100 lines either way"] = function()
  eq(match.WINDOW, 100)
  -- "a" on lines 1 and 202: from line 101, line 1 is 100 lines away and 202 is 101; from 102,
  -- the other way around.
  local lines = vim.list_extend(vim.list_extend({ "a" }, blanks(200)), { "a" })
  eq(match.find(lines, { "a" }, 101), 1)
  eq(match.find(lines, { "a" }, 102), 202)
  -- On lines 1 and 203, from 102: both 101 lines away, outside it, and not the only one.
  table.insert(lines, 202, "")
  eq(match.find(lines, { "a" }, 102), nil)
end

return T
