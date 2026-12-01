local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

-- Buffer lines: `old` lines of scrollback ("old 1"…), then a screen of `rows` rows holding
-- `screen` at its top.
local function screen_buffer(old, rows, screen)
  local lines = {}
  for i = 1, old do
    lines[#lines + 1] = "old " .. i
  end
  for i = 1, rows do
    lines[#lines + 1] = screen[i] or ""
  end
  return lines
end

-- The lines "old <from>" … "old <to>".
local function old_lines(from, to)
  local lines = {}
  for i = from, to do
    lines[#lines + 1] = "old " .. i
  end
  return lines
end

local function with_buffer(lines, fn)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok, result = pcall(fn, buf)
  vim.api.nvim_buf_delete(buf, { force = true })
  assert(ok, result)
  return result
end

local lines_cases = {
  { name = "empty buffer", lines = {}, rows = 5, expected = {} },
  {
    name = "known height, screen full",
    lines = screen_buffer(10, 3, { "a", "b", "c" }),
    rows = 3,
    expected = { "a", "b", "c" },
  },
  {
    name = "known height, output at the top, blank rows below",
    lines = screen_buffer(10, 6, { "a", "b", "c" }),
    rows = 6,
    expected = { "a", "b", "c" },
  },
  {
    name = "known height, output at the bottom row",
    lines = screen_buffer(10, 5, { "", "", "", "", "x" }),
    rows = 5,
    expected = { "", "", "", "", "x" },
  },
  { name = "known height, blank screen", lines = screen_buffer(10, 5, {}), rows = 5, expected = {} },
  {
    name = "known height, screen of spaces",
    lines = screen_buffer(10, 5, { "  ", "", " " }),
    rows = 5,
    expected = {},
  },
  {
    name = "known height, scrollback above the screen left out",
    lines = screen_buffer(10, 2, { "a" }),
    rows = 2,
    expected = { "a" },
  },
  {
    name = "known height, screen taller than the buffer",
    lines = { "a", "", "" },
    rows = 10,
    expected = { "a" },
  },
  {
    name = "unknown height (0), blank screen: the scrollback",
    lines = screen_buffer(10, 5, {}),
    rows = 0,
    expected = old_lines(1, 10),
  },
  {
    name = "unknown height (nil), blank screen: the scrollback",
    lines = screen_buffer(10, 5, {}),
    expected = old_lines(1, 10),
  },
  {
    name = "unknown height, the last FALLBACK_LINES lines down to the last non-blank one",
    lines = screen_buffer(60, 5, { "a" }),
    rows = 0,
    expected = vim.list_extend(old_lines(12, 60), { "a" }),
  },
  {
    name = "unknown height, many blank rows below the output",
    lines = screen_buffer(0, 250, { "a" }),
    expected = { "a" },
  },
  { name = "unknown height, blank buffer", lines = { "", " ", "" }, expected = {} },
}

T["lines()"] = MiniTest.new_set()
for _, case in ipairs(lines_cases) do
  T["lines()"][case.name] = function()
    local got = with_buffer(case.lines, function(buf)
      return require("duet.terminal.screen").lines(buf, case.rows)
    end)
    eq(got, case.expected)
  end
end

T["snapshot()"] = MiniTest.new_set()

T["snapshot()"]["takes the height once and the screen's lines at it"] = function()
  local screen = require("duet.terminal.screen")
  local got = with_buffer(screen_buffer(10, 3, { "a" }), function(buf)
    -- No job, no window: the height last recorded stands in.
    local session = { buf = buf, rows = 3 }
    local calls = 0
    local rows = screen.rows
    ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
    screen.rows = function(s)
      calls = calls + 1
      return rows(s)
    end
    local snapshot = screen.snapshot(session)
    screen.rows = rows
    return { snapshot = snapshot, calls = calls }
  end)
  eq(got, { snapshot = { lines = { "a" }, rows = 3 }, calls = 1 })
end

T["snapshot()"]["uses the fallback with no height"] = function()
  local got = with_buffer(screen_buffer(10, 3, {}), function(buf)
    ---@diagnostic disable-next-line: missing-fields -- a session with only the buffer, as snapshot() reads
    return require("duet.terminal.screen").snapshot({ buf = buf })
  end)
  eq(got, { lines = old_lines(1, 10), rows = 0 })
end

return T
