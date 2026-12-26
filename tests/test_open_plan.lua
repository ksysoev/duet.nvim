-- The window choice of duet.open.open(), pure: snapshots built by hand, no terminal and
-- no child Neovim.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local plan = require("duet.open.plan")

local T = MiniTest.new_set()

local TARGET = { path = "/p/a.lua", file_id = "1:100" }
local START = { "alpha", "dashboard" }

---The facts of a window that shows code another file, b.lua, with `over` on top.
---@param win integer
---@param over? table
---@param unset? string[] fields left out, e.g. "path" for a buffer that names no file
---@return duet.open.WinFacts
local function code(win, over, unset)
  local facts = vim.tbl_extend("force", {
    win = win,
    code = true,
    float = false,
    zindex = 0,
    winfixbuf = false,
    terminal = false,
    session = false,
    modified = false,
    shown_elsewhere = false,
    bufhidden = "",
    readonly = false,
    named = true,
    filetype = "lua",
    width = 80,
    height = 20,
    path = "/p/b.lua",
    file_id = "1:200",
  }, over or {})
  for _, key in ipairs(unset or {}) do
    facts[key] = nil
  end
  return facts
end

---A window that is not a code window (a "nofile" scratch buffer), with `over` on top.
---@param win integer
---@param over? table
---@return duet.open.WinFacts
local function scratch(win, over)
  local over_all = vim.tbl_extend("force", { code = false, named = false, filetype = "" }, over or {})
  return code(win, over_all, { "path", "file_id" })
end

---A start screen of `filetype` (default "alpha"), with `over` on top.
---@param win integer
---@param over? table
---@return duet.open.WinFacts
local function screen(win, over)
  return scratch(win, vim.tbl_extend("force", { filetype = "alpha" }, over or {}))
end

---The tab's document window (duet.show) showing a content document, with `over` on top.
---@param win integer
---@param over? table
---@return duet.open.WinFacts
local function doc(win, over)
  return scratch(win, vim.tbl_extend("force", { document = true, filetype = "markdown", named = true }, over or {}))
end

---A duet terminal of `layout`, with `over` on top.
---@param win integer
---@param layout string
---@param over? table
---@return duet.open.WinFacts
local function term(win, layout, over)
  local float = layout == "float"
  local facts = { terminal = true, session = true, layout = layout, float = float, zindex = float and 50 or 0 }
  return scratch(win, vim.tbl_extend("force", facts, over or {}))
end

---A snapshot of `wins`; `opts` sets `current` (default the first window), `entered`, `last`, `previous`,
---`from_win`, `options` and `replace_filetypes`.
---@param wins duet.open.WinFacts[]
---@param opts? table
---@return duet.open.Snapshot
local function snap(wins, opts)
  opts = opts or {}
  return {
    wins = wins,
    current = opts.current or wins[1].win,
    entered = opts.entered,
    last = opts.last,
    previous = opts.previous,
    from_win = opts.from_win,
    options = vim.tbl_extend("force", { hidden = true, autowriteall = false, write = true }, opts.options or {}),
    replace_filetypes = opts.replace_filetypes or START,
  }
end

---A split of `win` on `side` (default "left").
local function split(win, side)
  return { kind = "split", win = win, side = side or "left" }
end

T["candidates()"] = MiniTest.new_set()

local candidate_cases = {
  -- #46: a start screen ------------------------------------------------------------
  {
    name = "#46 start screen instead of a split",
    snap = snap({ scratch(1), screen(2) }),
    want = { { kind = "start", win = 2 } },
  },
  {
    name = "#46 start screen: the current window first",
    snap = snap({ screen(1, { width = 10 }), screen(2, { width = 100 }) }, { current = 1, previous = 2 }),
    want = { { kind = "start", win = 1 } },
  },
  {
    name = "#46 start screen: then the previous window",
    snap = snap({ scratch(1), screen(2, { width = 100 }), screen(3, { width = 10 }) }, { previous = 3 }),
    want = { { kind = "start", win = 3 } },
  },
  {
    name = "#46 start screen: then the widest",
    snap = snap({ scratch(1), screen(2, { width = 10 }), screen(3, { width = 100 }) }),
    want = { { kind = "start", win = 3 } },
  },
  {
    name = "#46 start screen: then the tallest of the widest",
    snap = snap({ scratch(1), screen(2, { height = 10 }), screen(3, { height = 30 }) }),
    want = { { kind = "start", win = 3 } },
  },
  {
    name = "#46 start screen: the first one of the same size",
    snap = snap({ scratch(1), screen(2, { filetype = "dashboard" }), screen(3) }),
    want = { { kind = "start", win = 2 } },
  },
  {
    name = "#46 start screen: not a modified one",
    snap = snap({ scratch(1), screen(2, { modified = true }) }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: not a floating one",
    snap = snap({ scratch(1), screen(2, { float = true }) }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: not one that sets 'winfixbuf'",
    snap = snap({ scratch(1), screen(2, { winfixbuf = true }) }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: not a terminal",
    snap = snap({ scratch(1), screen(2, { terminal = true }) }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: not a filetype left out of the list",
    snap = snap({ scratch(1), screen(2, { filetype = "ministarter" }) }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: none with an empty list",
    snap = snap({ scratch(1), screen(2) }, { replace_filetypes = {} }),
    want = { split(1) },
  },
  {
    name = "#46 start screen: after the code windows",
    snap = snap({ code(1), screen(2) }),
    want = { { kind = "code", win = 1 }, { kind = "start", win = 2 } },
  },
  -- #52: 'winfixbuf' -----------------------------------------------------------------
  {
    name = "#52 skips a winfixbuf code window",
    snap = snap({ code(1, { winfixbuf = true }), code(2) }),
    want = { { kind = "code", win = 2 }, split(1) },
  },
  {
    name = "#52 keeps a winfixbuf code window that shows the file",
    snap = snap({ code(1, { winfixbuf = true, path = "/p/a.lua" }) }),
    want = { { kind = "shows", win = 1 }, split(1) },
  },
  -- #59: a buffer `:edit` can't leave ------------------------------------------------
  {
    name = "#59 skips a modified buffer under nohidden",
    snap = snap({ code(1, { modified = true }) }, { options = { hidden = false } }),
    want = { split(1) },
  },
  {
    name = "#59 keeps a modified buffer that shows the file",
    snap = snap({ code(1, { modified = true, path = "/p/a.lua" }) }, { options = { hidden = false } }),
    want = { { kind = "shows", win = 1 }, split(1) },
  },
  {
    name = "#59 uses a modified buffer under 'hidden'",
    snap = snap({ code(1, { modified = true }) }),
    want = { { kind = "code", win = 1 }, split(1) },
  },
  -- #90: the same file under another name ---------------------------------------------
  {
    name = "#90 same file id counts as showing the file",
    snap = snap({ code(1, { winfixbuf = true, path = "/q/link.lua", file_id = TARGET.file_id }) }),
    want = { { kind = "shows", win = 1 }, split(1) },
  },
  {
    name = "#90 another file id does not",
    snap = snap({ code(1, { winfixbuf = true, path = "/q/link.lua" }) }),
    want = { split(1) },
  },
  -- The order of the code windows -----------------------------------------------------
  {
    name = "current code window first",
    snap = snap({ code(1), code(2), code(3) }, { current = 3, previous = 2 }),
    want = { { kind = "code", win = 3 }, { kind = "code", win = 2 }, { kind = "code", win = 1 }, split(3) },
  },
  {
    name = "previous window before the first tab window",
    snap = snap({ code(1), code(2), scratch(3) }, { current = 3, previous = 2 }),
    want = { { kind = "code", win = 2 }, { kind = "code", win = 1 }, split(3) },
  },
  {
    name = "each window once",
    snap = snap({ code(1), code(2) }, { previous = 2 }),
    want = { { kind = "code", win = 1 }, { kind = "code", win = 2 }, split(1) },
  },
  {
    name = "#190 the tab's last code window before the previous window",
    snap = snap({ code(1), code(2), scratch(3), term(4, "right") }, { current = 4, last = 2, previous = 3 }),
    want = { { kind = "code", win = 2 }, { kind = "code", win = 1 }, split(4, "left") },
  },
  {
    name = "#190 the current code window before the last one",
    snap = snap({ code(1), code(2) }, { current = 1, last = 2 }),
    want = { { kind = "code", win = 1 }, { kind = "code", win = 2 }, split(1) },
  },
  {
    name = "#190 a last code window that can't be left is skipped",
    snap = snap(
      { code(1), code(2, { modified = true }), scratch(3) },
      { current = 3, last = 2, previous = 1, options = { hidden = false } }
    ),
    want = { { kind = "code", win = 1 }, split(3) },
  },
  {
    name = "#209 a window entered by hiding the float is not tried first",
    snap = snap({ code(1), code(2), code(3) }, { current = 1, entered = true, last = 3, previous = 2 }),
    want = { { kind = "code", win = 3 }, { kind = "code", win = 2 }, { kind = "code", win = 1 }, split(1) },
  },
  -- Split side ------------------------------------------------------------------------
  {
    name = "split side: a right terminal opens on its left",
    snap = snap({ scratch(1), term(2, "right") }, { from_win = 2 }),
    want = { split(2, "left") },
  },
  {
    name = "split side: a left terminal opens on its right",
    snap = snap({ term(2, "left"), scratch(1) }, { current = 1, from_win = 2 }),
    want = { split(2, "right") },
  },
  {
    name = "split side: a bottom terminal opens above it",
    snap = snap({ scratch(1), term(2, "bottom") }, { from_win = 2 }),
    want = { split(2, "above") },
  },
  {
    name = "split side: without a terminal, on the left of the current window",
    snap = snap({ scratch(1), term(2, "right") }),
    want = { split(1, "left") },
  },
  -- Floats ------------------------------------------------------------------------------
  {
    name = "float: never the current floating code window (#142)",
    snap = snap({ code(1), code(2, { float = true }) }, { current = 2 }),
    want = { { kind = "code", win = 1 }, split(1) },
  },
  {
    name = "float: never the current float, even one that shows the file (#142)",
    snap = snap({ scratch(1), code(2, { float = true, path = "/p/a.lua" }) }, { current = 2 }),
    want = { split(1) },
  },
  {
    name = "float: never a previous or tab code window",
    snap = snap({ scratch(1), code(2, { float = true }) }, { previous = 2 }),
    want = { split(1) },
  },
  {
    name = "float: never a start screen, even the current one",
    snap = snap({ scratch(1), screen(2, { float = true }) }, { current = 2 }),
    want = { split(1) },
  },
  {
    name = "float: a split from a float is of the previous window",
    snap = snap({ scratch(1), scratch(2), scratch(3, { float = true }) }, { current = 3, previous = 2 }),
    want = { split(2) },
  },
  {
    name = "float: else of the first window that does not float",
    snap = snap(
      { scratch(1, { float = true }), scratch(2), scratch(3, { float = true }) },
      { current = 3, previous = 1 }
    ),
    want = { split(2) },
  },
}

-- #844: the document window, taken like a start screen.
vim.list_extend(candidate_cases, {
  {
    name = "#844 the document window instead of a split",
    snap = snap({ scratch(1), doc(2), term(3, "right") }, { current = 3, from_win = 3 }),
    want = { { kind = "start", win = 2 } },
  },
  {
    name = "#844 the document window with no links.replace_filetypes",
    snap = snap({ doc(1), term(2, "right") }, { current = 2, from_win = 2, replace_filetypes = {} }),
    want = { { kind = "start", win = 1 } },
  },
  {
    name = "#844 a code window before the document window",
    snap = snap({ doc(1), code(2), term(3, "right") }, { current = 3, from_win = 3 }),
    want = { { kind = "code", win = 2 }, { kind = "start", win = 1 } },
  },
  {
    name = "#844 a floating document window is not taken",
    snap = snap({ scratch(1), doc(2, { float = true }), term(3, "right") }, { current = 3, from_win = 3 }),
    want = { split(3, "left") },
  },
  {
    name = "#844 a document window that sets 'winfixbuf' is not taken",
    snap = snap({ scratch(1), doc(2, { winfixbuf = true }), term(3, "right") }, { current = 3, from_win = 3 }),
    want = { split(3, "left") },
  },
  {
    name = "#844 a modified document window is not taken",
    snap = snap({ scratch(1), doc(2, { modified = true }), term(3, "right") }, { current = 3, from_win = 3 }),
    want = { split(3, "left") },
  },
})

for _, case in ipairs(candidate_cases) do
  T["candidates()"][case.name] = function()
    eq(plan.candidates(case.snap, TARGET), case.want)
  end
end

T["code_windows() and fallback()"] = MiniTest.new_set()

local parts_cases = {
  {
    name = "code windows only, then a start screen",
    snap = snap({ code(1), screen(2) }),
    code = { { kind = "code", win = 1 } },
    fallback = { kind = "start", win = 2 },
  },
  {
    name = "no code window, then a split",
    snap = snap({ scratch(1), term(2, "right") }, { from_win = 2 }),
    code = {},
    fallback = split(2, "left"),
  },
  {
    name = "the file shown, then a split of the current window",
    snap = snap({ code(1, { path = "/p/a.lua" }) }),
    code = { { kind = "shows", win = 1 } },
    fallback = split(1),
  },
}

T["code_windows() and fallback()"]["#844 with no target, the windows `:edit` may leave, each of kind code"] = function()
  local s = snap({
    code(1, { path = "/p/a.lua" }),
    code(2, { winfixbuf = true }),
    code(3, { modified = true }),
    code(4),
    doc(5),
  }, { current = 5, last = 4, options = { hidden = false } })
  eq(plan.code_windows(s), { { kind = "code", win = 4 }, { kind = "code", win = 1 } })
  eq({ plan.shows(code(1, { path = "/p/a.lua" })), plan.accepts(code(1, { winfixbuf = true }), nil, s.options) }, {
    false,
    false,
  })
end

for _, case in ipairs(parts_cases) do
  T["code_windows() and fallback()"][case.name] = function()
    eq(plan.code_windows(case.snap, TARGET), case.code)
    eq(plan.fallback(case.snap), case.fallback)
    -- candidates() is the two together.
    local all = vim.deepcopy(case.code)
    table.insert(all, case.fallback)
    eq(plan.candidates(case.snap, TARGET), all)
  end
end

T["hides()"] = MiniTest.new_set()

local hides_cases = {
  { name = "the float of the request", snap = snap({ code(1), term(2, "float") }, { from_win = 2 }), want = { 2 } },
  { name = "a split terminal: none", snap = snap({ code(1), term(2, "right") }, { from_win = 2 }), want = {} },
  {
    name = "another session's float beside the request's split",
    snap = snap({ code(1), term(2, "right"), term(3, "float") }, { from_win = 2 }),
    want = { 3 },
  },
  {
    name = "another session's float, the request's terminal not shown",
    snap = snap({ code(1), term(2, "float") }),
    want = { 2 },
  },
  {
    name = "every float, the top one first",
    snap = snap({ code(1), term(2, "float", { zindex = 50 }), term(3, "float", { zindex = 49 }) }, { from_win = 3 }),
    want = { 2, 3 },
  },
  {
    name = "floats of the same zindex: the later one first",
    snap = snap({ code(1), term(2, "float"), term(3, "float") }, { from_win = 2 }),
    want = { 3, 2 },
  },
  {
    name = "a float of a terminal that is not duet's: none",
    snap = snap({ code(1), scratch(2, { terminal = true, float = true, zindex = 50 }) }),
    want = {},
  },
  { name = "a float that is not a terminal: none", snap = snap({ code(1), scratch(2, { float = true }) }), want = {} },
}

for _, case in ipairs(hides_cases) do
  T["hides()"][case.name] = function()
    eq(plan.hides(case.snap), case.want)
  end
end

T["can_leave()"] = MiniTest.new_set()

local NOHIDDEN = { hidden = false, autowriteall = false, write = true }
local AUTOWRITE = { hidden = false, autowriteall = true, write = true }

local leave_cases = {
  { name = "#59 not modified", facts = {}, options = NOHIDDEN, want = true },
  { name = "#59 modified under nohidden", facts = { modified = true }, options = NOHIDDEN, want = false },
  {
    name = "#59 modified, shown in another window",
    facts = { modified = true, shown_elsewhere = true },
    options = NOHIDDEN,
    want = true,
  },
  {
    name = "#59 modified, 'bufhidden' hide",
    facts = { modified = true, bufhidden = "hide" },
    options = NOHIDDEN,
    want = true,
  },
  {
    name = "#59 modified under 'hidden'",
    facts = { modified = true },
    options = { hidden = true, autowriteall = false, write = true },
    want = true,
  },
  {
    name = "#59 modified, 'bufhidden' wipe under 'hidden'",
    facts = { modified = true, bufhidden = "wipe" },
    options = { hidden = true, autowriteall = false, write = true },
    want = false,
  },
  {
    name = "#59 modified, 'bufhidden' unload under 'hidden'",
    facts = { modified = true, bufhidden = "unload" },
    options = { hidden = true, autowriteall = false, write = true },
    want = false,
  },
  { name = "#59 modified, 'autowriteall'", facts = { modified = true }, options = AUTOWRITE, want = true },
  {
    name = "#59 modified, 'autowriteall' with 'nowrite'",
    facts = { modified = true },
    options = { hidden = false, autowriteall = true, write = false },
    want = false,
  },
  {
    name = "#59 modified, 'autowriteall' on a read-only buffer",
    facts = { modified = true, readonly = true },
    options = AUTOWRITE,
    want = false,
  },
  {
    name = "#59 modified, 'autowriteall' on an unnamed buffer",
    facts = { modified = true, named = false },
    options = AUTOWRITE,
    want = false,
  },
}

for _, case in ipairs(leave_cases) do
  T["can_leave()"][case.name] = function()
    eq(plan.can_leave(code(1, case.facts), case.options), case.want)
  end
end

T["accepts()"] = MiniTest.new_set()

local accepts_cases = {
  { name = "a code window", facts = {}, want = true },
  { name = "not a window that shows no code", facts = { code = false }, want = false },
  { name = "#52 not one that sets 'winfixbuf'", facts = { winfixbuf = true }, want = false },
  {
    name = "#52 one that sets 'winfixbuf' and shows the file",
    facts = { winfixbuf = true, path = "/p/a.lua" },
    want = true,
  },
  { name = "not a diff window of a review", facts = { review = true }, want = false },
  {
    name = "not a diff window of a review that shows the file",
    facts = { review = true, path = "/p/a.lua" },
    want = false,
  },
  { name = "#59 not a modified buffer under nohidden", facts = { modified = true }, options = NOHIDDEN, want = false },
  {
    name = "#59 a modified buffer under nohidden that shows the file",
    facts = { modified = true, path = "/p/a.lua" },
    options = NOHIDDEN,
    want = true,
  },
}

for _, case in ipairs(accepts_cases) do
  T["accepts()"][case.name] = function()
    local options = case.options or { hidden = true, autowriteall = false, write = true }
    eq(plan.accepts(code(1, case.facts), TARGET, options), case.want)
  end
end

T["shows()"] = MiniTest.new_set()

local shows_cases = {
  { name = "the same path", facts = { path = "/p/a.lua", file_id = "9:9" }, want = true },
  { name = "#90 another path, the same file id", facts = { path = "/q/a.lua", file_id = "1:100" }, want = true },
  { name = "another path and file id", facts = { path = "/q/a.lua", file_id = "1:101" }, want = false },
  { name = "another path, no file id", facts = { path = "/q/a.lua" }, unset = { "file_id" }, want = false },
  {
    name = "no path (a URI), whatever the file id",
    facts = { file_id = "1:100" },
    unset = { "path" },
    want = false,
  },
}

for _, case in ipairs(shows_cases) do
  T["shows()"][case.name] = function()
    eq(plan.shows(code(1, case.facts, case.unset), TARGET), case.want)
  end
end

return T
