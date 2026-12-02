-- The pure window sizes and configs of terminal/size.lua.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local OPTS = {
  float = { width = 0.5, height = 0.5, border = "rounded" },
  split = { width = 0.4, height = 10, min_code_width = 20, min_code_height = 5 },
}

local ABSOLUTE = { float = OPTS.float, split = { width = 80, height = 30, min_code_width = 20, min_code_height = 5 } }

local geometry_cases = {
  {
    name = "float centred with border",
    layout = "float",
    opts = OPTS,
    expected = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      width = 49,
      height = 19,
      row = 9,
      col = 24,
      title = " t ",
      title_pos = "center",
    },
  },
  {
    name = "float without border has no title",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "none" }, split = OPTS.split },
    expected = { relative = "editor", style = "minimal", border = "none", width = 100, height = 40, row = 0, col = 0 },
  },
  {
    name = "float absolute size is clamped",
    layout = "float",
    opts = { float = { width = 500, height = 30, border = "single" }, split = OPTS.split },
    expected = {
      relative = "editor",
      style = "minimal",
      border = "single",
      width = 98,
      height = 30,
      row = 4,
      col = 0,
      title = " t ",
      title_pos = "center",
    },
  },
  {
    name = "float with a shadow pads right and bottom only, no title",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "shadow" }, split = OPTS.split },
    expected = { relative = "editor", style = "minimal", border = "shadow", width = 99, height = 39, row = 0, col = 0 },
  },
  {
    name = "float with a list border without top and bottom edges",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = { "", "", "", "|", "", "", "", "|" } }, split = OPTS.split },
    expected = {
      relative = "editor",
      style = "minimal",
      border = { "", "", "", "|", "", "", "", "|" },
      width = 98,
      height = 40,
      row = 0,
      col = 0,
    },
  },
  {
    name = "float below the tabline",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "none" }, split = OPTS.split },
    editor = { top = 1 },
    expected = { relative = "editor", style = "minimal", border = "none", width = 100, height = 40, row = 1, col = 0 },
  },
  {
    name = "right split, fraction",
    layout = "right",
    opts = OPTS,
    expected = { split = "right", win = -1, width = 40 },
  },
  { name = "left split", layout = "left", opts = OPTS, expected = { split = "left", win = -1, width = 40 } },
  {
    name = "bottom split, absolute",
    layout = "bottom",
    opts = OPTS,
    expected = { split = "below", win = -1, height = 10 },
  },
  {
    name = "right split, absolute, capped on a small editor",
    layout = "right",
    opts = ABSOLUTE,
    editor = { columns = 80 },
    expected = { split = "right", win = -1, width = 59 },
  },
  {
    name = "left split, absolute, unchanged on a large editor",
    layout = "left",
    opts = ABSOLUTE,
    editor = { columns = 200 },
    expected = { split = "left", win = -1, width = 80 },
  },
  {
    name = "bottom split, absolute, capped on a small editor",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 20 },
    expected = { split = "below", win = -1, height = 14 },
  },
  {
    name = "bottom split, absolute, unchanged on a large editor",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 60 },
    expected = { split = "below", win = -1, height = 30 },
  },
  {
    name = "right split without min_code_width leaves the separator",
    layout = "right",
    opts = { float = OPTS.float, split = { width = 200, height = 0.4 } },
    editor = { columns = 120 },
    expected = { split = "right", win = -1, width = 119 },
  },
  {
    name = "right split, fraction, not capped on a small editor",
    layout = "right",
    opts = { float = OPTS.float, split = { width = 0.9, height = 0.4, min_code_width = 20, min_code_height = 5 } },
    editor = { columns = 30 },
    expected = { split = "right", win = -1, width = 27 },
  },
}

T["win_config()"] = MiniTest.new_set()
for _, case in ipairs(geometry_cases) do
  T["win_config()"][case.name] = function()
    h.reset_modules()
    local editor = vim.tbl_extend("force", { columns = 100, lines = 40 }, case.editor or {})
    eq(require("duet.terminal.size").win_config(case.layout, case.opts, editor, " t "), case.expected)
  end
end

local layout_size_cases = {
  { name = "float without its border", layout = "float", opts = OPTS, expected = { 49, 19 } },
  { name = "right split, window rows", layout = "right", opts = OPTS, expected = { 40, 40 } },
  { name = "left split, capped", layout = "left", opts = ABSOLUTE, editor = { columns = 80 }, expected = { 59, 40 } },
  { name = "bottom split, editor width", layout = "bottom", opts = OPTS, expected = { 100, 10 } },
  {
    name = "bottom split, capped",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 20 },
    expected = { 100, 14 },
  },
  { name = "right split, winbar", layout = "right", opts = OPTS, editor = { winbar = true }, expected = { 40, 39 } },
  { name = "bottom split, winbar", layout = "bottom", opts = OPTS, editor = { winbar = true }, expected = { 100, 9 } },
  {
    name = "float ignores the winbar",
    layout = "float",
    opts = OPTS,
    editor = { winbar = true },
    expected = { 49, 19 },
  },
}

T["layout_size()"] = MiniTest.new_set()
for _, case in ipairs(layout_size_cases) do
  T["layout_size()"][case.name] = function()
    h.reset_modules()
    local editor = vim.tbl_extend("force", { columns = 100, lines = 40 }, case.editor or {})
    eq({ require("duet.terminal.size").layout_size(case.layout, case.opts, editor) }, case.expected)
  end
end

local size_cases = {
  { name = "fraction", value = 0.5, total = 81, expected = 40 },
  { name = "one is the whole", value = 1, total = 80, expected = 80 },
  { name = "absolute", value = 30, total = 80, expected = 30 },
  { name = "absolute clamped", value = 300, total = 80, expected = 80 },
  { name = "tiny fraction is at least 1", value = 0.001, total = 80, expected = 1 },
}

local border_cases = {
  { name = "none", border = "none", expected = { 0, 0, 0, 0 } },
  { name = "nil", border = nil, expected = { 0, 0, 0, 0 } },
  { name = "named", border = "rounded", expected = { 1, 1, 1, 1 } },
  { name = "shadow", border = "shadow", expected = { 0, 1, 1, 0 } },
  { name = "one part repeats", border = { "x" }, expected = { 1, 1, 1, 1 } },
  { name = "two parts: edges are the second", border = { "+", "" }, expected = { 0, 0, 0, 0 } },
  { name = "four parts", border = { "", "-", "", "|" }, expected = { 1, 1, 1, 1 } },
  { name = "eight parts, left edge only", border = { "", "", "", "", "", "", "", "|" }, expected = { 0, 0, 0, 1 } },
  { name = "part with a highlight", border = { { "", "X" }, { "-", "X" } }, expected = { 1, 1, 1, 1 } },
}

T["border_size()"] = MiniTest.new_set()
for _, case in ipairs(border_cases) do
  T["border_size()"][case.name] = function()
    h.reset_modules()
    eq({ require("duet.terminal.size").border_size(case.border) }, case.expected)
  end
end

-- args: total, keep
local split_cap_cases = {
  { name = "leaves keep plus the separator", args = { 80, 20 }, expected = 59 },
  { name = "large editor", args = { 200, 20 }, expected = 179 },
  { name = "keep 0 leaves the separator", args = { 80, 0 }, expected = 79 },
  { name = "at the crossover", args = { 41, 20 }, expected = 20 },
  { name = "too small for both shares evenly", args = { 20, 20 }, expected = 9 },
  { name = "lines too small for both share evenly", args = { 8, 5 }, expected = 3 },
  { name = "a single cell", args = { 1, 20 }, expected = 1 },
  { name = "keep defaults to 0", args = { 80 }, expected = 79 },
}

T["split_cap()"] = MiniTest.new_set()
for _, case in ipairs(split_cap_cases) do
  T["split_cap()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.size").split_cap(unpack(case.args)), case.expected)
  end
end

-- args: value, total, keep, hand
local split_target_cases = {
  { name = "fraction gets its share", args = { 0.5, 120, 20 }, expected = 60 },
  { name = "fraction ignores a hand size", args = { 0.5, 120, 20, 40 }, expected = 60 },
  { name = "fraction is not capped", args = { 0.9, 30, 20 }, expected = 27 },
  { name = "absolute fits", args = { 80, 200, 20 }, expected = 80 },
  { name = "absolute capped", args = { 80, 80, 20 }, expected = 59 },
  { name = "absolute exactly at the cap", args = { 59, 80, 20 }, expected = 59 },
  { name = "absolute on a tiny editor shares evenly", args = { 80, 20, 20 }, expected = 9 },
  { name = "hand size below the cap", args = { 80, 200, 20, 40 }, expected = 40 },
  { name = "hand size capped", args = { 80, 50, 20, 40 }, expected = 29 },
  { name = "hand size wider than configured", args = { 80, 200, 20, 120 }, expected = 120 },
  { name = "hand size of 1 is not a fraction", args = { 80, 200, 20, 1 }, expected = 1 },
}

T["split_target()"] = MiniTest.new_set()
for _, case in ipairs(split_target_cases) do
  T["split_target()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.size").split_target(unpack(case.args, 1, 4)), case.expected)
  end
end

-- args: sizes, total
local shares_cases = {
  { name = "even sizes, even total", args = { { 59, 60 }, 38 }, expected = { 19, 19 } },
  { name = "in proportion", args = { { 30, 90 }, 40 }, expected = { 10, 30 } },
  { name = "remainder to the largest fraction", args = { { 10, 20 }, 20 }, expected = { 7, 13 } },
  { name = "remainder on a tie to the leftmost", args = { { 10, 10, 10 }, 20 }, expected = { 7, 7, 6 } },
  { name = "each keeps a cell", args = { { 1, 99 }, 20 }, expected = { 1, 19 } },
  { name = "grows too", args = { { 10, 30 }, 80 }, expected = { 20, 60 } },
  { name = "one frame takes all", args = { { 7 }, 30 }, expected = { 30 } },
  { name = "no room for a cell each", args = { { 5, 5, 5 }, 2 }, expected = { 1, 1, 1 } },
}

T["shares()"] = MiniTest.new_set()
for _, case in ipairs(shares_cases) do
  T["shares()"][case.name] = function()
    h.reset_modules()
    ---@diagnostic disable-next-line: param-type-mismatch -- each case's args, unpacked
    eq(require("duet.terminal.size").shares(unpack(case.args)), case.expected)
  end
end

T["resolve_size()"] = MiniTest.new_set()
for _, case in ipairs(size_cases) do
  T["resolve_size()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.size").resolve_size(case.value, case.total), case.expected)
  end
end

return T
