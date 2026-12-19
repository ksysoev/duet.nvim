-- Acceptance tests of the explanation's group keys (issue #394): the agent calls the MCP tool
-- `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent;
-- the user moves between the groups (`]g`, `[g`) and marks a group reviewed (`gR`), on the panel
-- and on the file's own buffer. The agent's terminal runs the Claude-like fake. The step keys
-- and the rest of the explanation are in tests/e2e/test_explain.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

-- The project, on main: zeta.lua (z1 z2 z3 z4) and alpha.lua (a1 a2 a3) are committed; the
-- worktree changes z2 z3 to Z2 Z3 and a1 to A1, and adds the untracked file mid.lua.
local function project(child)
  h.git_repo({
    {
      files = { ["zeta.lua"] = { "z1", "z2", "z3", "z4" }, ["alpha.lua"] = { "a1", "a2", "a3" } },
      message = "initial",
    },
    {
      files = {
        ["zeta.lua"] = { "z1", "Z2", "Z3", "z4" },
        ["alpha.lua"] = { "A1", "a2", "a3" },
        ["mid.lua"] = { "m1", "m2" },
      },
    },
  }, { root = child.project })
end

-- Three groups, which cover every change: no group "Not covered by the explanation".
local WALK = {
  title = "Upper-case",
  overview = "Upper-cased some lines.",
  groups = {
    {
      title = "Core",
      attention = "focus",
      steps = {
        { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 },
        { title = "Why", body = "For the demo." },
      },
    },
    {
      title = "Around",
      attention = "skim",
      steps = {
        { title = "A new file", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
      },
    },
    {
      title = "Old side",
      steps = {
        { title = "The old a1", body = "Was lower-case.", file = "alpha.lua", side = "old", line = 1 },
      },
    },
  },
}

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: connect() starts it before a case talks to it; nil between cases.
---@type duet.e2e.Bridge
local bridge

---Make a set whose cases start in the project, with `config` given to setup().
---@param config? table
---@return table set
local function new_set(config)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = config,
    hooks = {
      pre_case = function()
        child = own
        project(own)
      end,
      post_case = function()
        if bridge then
          local b = bridge
          ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: connect() sets it before a case uses it
          bridge = nil
          b:assert_clean()
        end
      end,
    },
  })
  return set
end

local T = MiniTest.new_set()

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session. The new
---side of the uncommitted changes is the file's own buffer, where the review's annotation keys
---follow <LocalLeader>, here `,`.
local function connect()
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call the explain tool with WALK, no wait for the answer.
---@param id integer
local function call(id)
  bridge:request(id, "tools/call", { name = "explain", arguments = WALK })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---What the current review shows: `{ file, window, cursor line }`, nil without a review.
---@return table|nil
local function where()
  local w = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local win = vim.api.nvim_get_current_win()
    local wins = view:windows()
    local kind = win == wins.old and "old" or win == wins.new and "new" or win == view:panel_window() and "panel"
      or "?"
    return { view.shown or vim.NIL, kind, vim.api.nvim_win_get_cursor(win)[1] }
  ]])
  return w ~= vim.NIL and w or nil
end

---Wait until a review shows a file or an explanation's page (its overview's); the focus out of the overview's page (back to the panel).
local function wait_review()
  if not h.wait(function()
    return e.review_shows(child)
  end, e.TIMEOUT) then
    error("no review shows a file or an explanation's page", 2)
  end
  e.leave_page(child)
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local view = require("duet.review.ui").current()
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  ]])
end

-- The outline's lines: the overview, three groups, four steps.
local OUTLINE_LINES = 8

---The panel's outline: its last OUTLINE_LINES lines.
---@return string[]
local function outline()
  local lines = panel()
  return vim.list_slice(lines, #lines - OUTLINE_LINES + 1)
end

---Wait until the panel's outline is `want`; fail with it.
---@param want string[]
local function wait_outline(want)
  if not h.wait(function()
    return vim.deep_equal(outline(), want)
  end, e.TIMEOUT) then
    error(("outline: %s, not %s"):format(vim.inspect(outline()), vim.inspect(want)), 2)
  end
end

---Where the explanation is: the number of the outline's current entry (`1.2`: the second step of
---group 1), or `Overview`. A step on code has no description (#545): its entry says where.
---@return string|nil
local function position()
  for _, line in ipairs(panel()) do
    if vim.startswith(line, ">") then
      local label = line:gsub("^>[ " .. h.glyph(0xEAB2) .. "]*", "")
      return label:match("^%S+")
    end
  end
  return nil
end

---Wait until the explanation is at `want` (position()); fail with where it is.
---@param want string
local function wait_where(want)
  if not h.wait(function()
    return position() == want
  end, e.TIMEOUT) then
    error(("at %s, not %s"):format(vim.inspect(position()), want), 2)
  end
end

---Wait until the review shows `file` with the cursor on `line` of its `window`; fail with where
---it is.
---@param file string
---@param window "old"|"new"
---@param line integer
local function wait_at(file, window, line)
  if not h.wait(function()
    return vim.deep_equal(where(), { file, window, line })
  end, e.TIMEOUT) then
    error(("not at %s:%d (%s): %s"):format(file, line, window, vim.inspect(where())), 2)
  end
end

---How many notifications have `msg` in them.
---@param msg string
---@return integer
local function count_notes(msg)
  local n = 0
  for _, note in ipairs(e.notes(child)) do
    if note.msg:find(msg, 1, true) then
      n = n + 1
    end
  end
  return n
end

---Wait until `n` notifications have `msg` in them.
---@param msg string
---@param n? integer default 1
local function wait_note(msg, n)
  n = n or 1
  if not h.wait(function()
    return count_notes(msg) >= n
  end, e.TIMEOUT) then
    error(("not %d notifications have %q: %s"):format(n, msg, vim.inspect(e.notes(child))), 2)
  end
end

---Whether the current buffer is the file `rel`'s own (a real file of the project).
---@param rel string
---@return boolean
local function on_own_buffer(rel)
  return child.lua(
    [[
    local name = vim.api.nvim_buf_get_name(0)
    return vim.bo.buftype == "" and vim.fs.basename(name) == ... and not vim.startswith(name, "duet://")
  ]],
    { rel }
  )
end

---Put the panel's cursor on its line with `text` (the panel is the tab's leftmost window).
---@param text string
local function panel_line(text)
  e.cmd(child, "wincmd t")
  e.search(child, text)
end

-- The cases type the review's keys right after it opens, from the agent's terminal: without
-- the key guard.
local main = new_set({ review = { key_guard_ms = 0 } })
T["explanation groups"] = main

-- Criteria 1 and 3 ---------------------------------------------------------------------------

main["]g and [g go to the first step of each group in order and stop at the ends"] = function()
  connect()
  call(1)
  wait_review()
  eq(where()[2], "panel")
  -- From the overview there is no previous group: [g says where it is, as [s does.
  e.type(child, "[g")
  wait_note("explanation: this is the overview")
  eq(e.page_lines(child)[3], "Upper-case")
  e.type(child, "]g")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  -- The next keys are typed on zeta.lua's own buffer, as typed (no <LocalLeader>).
  eq(on_own_buffer("zeta.lua"), true)
  e.type(child, "]g")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  eq(on_own_buffer("mid.lua"), true)
  e.type(child, "]g")
  wait_at("alpha.lua", "old", 1)
  wait_where("3.1")
  -- At the last group: a message, and nothing moves.
  e.type(child, "]g")
  wait_note("explanation: this is the last group")
  eq({ position(), where() }, { "3.1", { "alpha.lua", "old", 1 } })
  e.type(child, "[g")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  e.type(child, "[g")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  -- From the group's second step (a text step), ]g goes to the next group's first.
  e.type(child, "]s")
  wait_where("1.2")
  eq(vim.startswith(e.page_lines(child)[3], "Group 1/3 · Step 2/2 · "), true)
  e.type(child, "]g")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  e.type(child, "[g", "[g")
  wait_note("explanation: this is the first group")
  eq(position(), "1.1")
  -- On the file's own buffer, where the review's q follows <LocalLeader>.
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Criteria 2 and 3 ---------------------------------------------------------------------------

main["gR marks a group's steps reviewed and goes to the next group not reviewed; again, unmarks them"] = function()
  connect()
  call(1)
  wait_review()
  -- At the overview, on the panel's Overview line: no group to mark.
  e.type(child, "gR")
  wait_note("explanation: no group here to mark reviewed")
  eq(
    vim.tbl_filter(function(note)
      return note.msg:find("no group here", 1, true) ~= nil
    end, e.notes(child))[1].level,
    vim.log.levels.WARN
  )
  e.type(child, "]s")
  wait_at("zeta.lua", "new", 2)
  eq(on_own_buffer("zeta.lua"), true)
  -- On zeta.lua's own buffer, as typed.
  e.type(child, "gR")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  wait_outline({
    "   Overview",
    " " .. h.glyph(0xEAB2) .. " 1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    " " .. h.glyph(0xEAB2) .. "   1.2 Why",
    "   2. Around [skim]",
    ">    2.1 A new file",
    "   3. Old side",
    "     3.1 The old a1",
  })
  -- The group's own line is highlighted as a reviewed one.
  eq(
    child.lua([[
      local view = require("duet.review.ui").current()
      local buf = view:panel_buffer()
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local found = {}
      for row, line in ipairs(lines) do
        if line:find("1. Core", 1, true) or line:find("2. Around", 1, true) then
          local hl = false
          for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
            hl = hl or mark[4].hl_group == "DuetReviewReviewed"
          end
          found[#found + 1] = hl
        end
      end
      return found
    ]]),
    { true, false }
  )
  -- The skim group too, then the last one: no group after it is left, so it stays there.
  e.type(child, "gR")
  wait_at("alpha.lua", "old", 1)
  wait_where("3.1")
  e.type(child, "gR")
  wait_outline({
    "   Overview",
    " " .. h.glyph(0xEAB2) .. " 1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    " " .. h.glyph(0xEAB2) .. "   1.2 Why",
    " " .. h.glyph(0xEAB2) .. " 2. Around [skim]",
    " " .. h.glyph(0xEAB2) .. "   2.1 A new file",
    " " .. h.glyph(0xEAB2) .. " 3. Old side",
    ">" .. h.glyph(0xEAB2) .. "   3.1 The old a1",
  })
  eq({ position(), where() }, { "3.1", { "alpha.lua", "old", 1 } })
  -- Pressed again on a group whose steps are all reviewed: unmarked, and it stays.
  e.type(child, "[g", "[g")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  e.type(child, "gR")
  wait_outline({
    "   Overview",
    "   1. Core [focus]",
    ">    1.1 The change",
    "     1.2 Why",
    " " .. h.glyph(0xEAB2) .. " 2. Around [skim]",
    " " .. h.glyph(0xEAB2) .. "   2.1 A new file",
    " " .. h.glyph(0xEAB2) .. " 3. Old side",
    " " .. h.glyph(0xEAB2) .. "   3.1 The old a1",
  })
  eq(position(), "1.1")
  -- A group partly reviewed (r on its first step): gR marks all of it; the groups after it are
  -- reviewed, so it stays.
  e.type(child, ",r")
  wait_where("1.2")
  wait_outline({
    "   Overview",
    "   1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    ">    1.2 Why",
    " " .. h.glyph(0xEAB2) .. " 2. Around [skim]",
    " " .. h.glyph(0xEAB2) .. "   2.1 A new file",
    " " .. h.glyph(0xEAB2) .. " 3. Old side",
    " " .. h.glyph(0xEAB2) .. "   3.1 The old a1",
  })
  e.type(child, "gR")
  wait_outline({
    "   Overview",
    " " .. h.glyph(0xEAB2) .. " 1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    ">" .. h.glyph(0xEAB2) .. "   1.2 Why",
    " " .. h.glyph(0xEAB2) .. " 2. Around [skim]",
    " " .. h.glyph(0xEAB2) .. "   2.1 A new file",
    " " .. h.glyph(0xEAB2) .. " 3. Old side",
    " " .. h.glyph(0xEAB2) .. "   3.1 The old a1",
  })
  eq(position(), "1.2")
  -- On the panel: the group under its cursor (here a step of group 3), not the current one;
  -- the cursor stays there.
  panel_line("3.1 The old a1")
  e.type(child, "gR")
  wait_outline({
    "   Overview",
    " " .. h.glyph(0xEAB2) .. " 1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    ">" .. h.glyph(0xEAB2) .. "   1.2 Why",
    " " .. h.glyph(0xEAB2) .. " 2. Around [skim]",
    " " .. h.glyph(0xEAB2) .. "   2.1 A new file",
    "   3. Old side",
    "     3.1 The old a1",
  })
  eq({ position(), where()[2], vim.trim(child.lua("return vim.api.nvim_get_current_line()")) }, {
    "1.2",
    "panel",
    "3.1 The old a1",
  })
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 5 --------------------------------------------------------------------------------

main["? lists the group keys"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "?")
  local notes = e.notes(child)
  local help = notes[#notes].msg
  eq(help:find("duet review keys:", 1, true) ~= nil, true)
  local lines = vim.split(help, "\n")
  local function has(prefix)
    for _, line in ipairs(lines) do
      if vim.startswith(line, prefix) then
        return true
      end
    end
    return false
  end
  eq({
    has("  ]g             next group of the explanation"),
    has("  [g             previous group of the explanation"),
    has("  gR             mark the group's steps reviewed (or not)"),
    has("  and ]s [s ]g [g gR"),
  }, { true, true, true, true })
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #433: a click on the panel ------------------------------------------------------------

---The file the review shows and the cursor line of its `window` (not made current by a click).
---@param window "old"|"new"
---@return table
local function shown(window)
  return child.lua(
    [[
    local view = require("duet.review.ui").current()
    local win = view:windows()[...]
    return { view.shown or vim.NIL, win and vim.api.nvim_win_get_cursor(win)[1] or vim.NIL }
  ]],
    { window }
  )
end

---Wait until the review shows `file` with the cursor of its `window` on `line`; fail with it.
---@param file string
---@param window "old"|"new"
---@param line integer
local function wait_shown(file, window, line)
  if not h.wait(function()
    return vim.deep_equal(shown(window), { file, line })
  end, e.TIMEOUT) then
    error(("not at %s:%d (%s): %s"):format(file, line, window, vim.inspect(shown(window))), 2)
  end
end

---The outline's current entry (the line marked `>`), its marks and indent left out.
---@return string|nil
local function current_entry()
  for _, line in ipairs(outline()) do
    if vim.startswith(line, ">") then
      return vim.trim(line:sub(2))
    end
  end
  return nil
end

---What the explanation is at: the current entry, its page's first line (#745), else the
---description's, the file shown and the cursor line of its `window`.
---@param window "old"|"new"
---@return table
local function state(window)
  return { current_entry(), (e.page_lines(child) or { panel()[2] })[1], shown(window) }
end

-- Criterion 1: a click on a step goes to it as <CR> does, the focus staying in the panel.
main["a click on a step of the second group goes to it, the focus staying in the panel"] = function()
  connect()
  call(1)
  wait_review()
  eq({ where()[2], current_entry() }, { "panel", "Overview" })
  e.click_panel(child, "2.1 A new file")
  wait_where("2.1")
  wait_shown("mid.lua", "new", 1)
  eq({ current_entry(), where()[2] }, { "2.1 A new file", "panel" })
  -- A step at a line past the first: the diff's cursor is on it, the focus still in the panel.
  e.click_panel(child, "1.1 The change")
  wait_where("1.1")
  wait_shown("zeta.lua", "new", 2)
  eq({ current_entry(), where()[2] }, { "1.1 The change", "panel" })
  -- A step on the old side: its window's cursor.
  e.click_panel(child, "3.1 The old a1")
  wait_where("3.1")
  wait_shown("alpha.lua", "old", 1)
  eq({ current_entry(), where()[2] }, { "3.1 The old a1", "panel" })
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criteria 2 and 6: a click on a group and on the overview, then <CR> on them, which ends where
-- the click did, the focus moving to the diff.
main["a click on a group and on the overview makes each current, as <CR> does"] = function()
  connect()
  call(1)
  wait_review()
  e.click_panel(child, "3. Old side")
  wait_where("3.1")
  wait_shown("alpha.lua", "old", 1)
  local group = state("old")
  eq({ group[1], where()[2] }, { "3.1 The old a1", "panel" })
  e.click_panel(child, "Overview")
  wait_where("Overview")
  local overview = state("old")
  eq({ overview[1], where()[2] }, { "Overview", "panel" })
  -- The same entries with <CR>.
  panel_line("3. Old side")
  e.type(child, "<CR>")
  wait_where("3.1")
  wait_at("alpha.lua", "old", 1)
  eq(state("old"), group)
  -- <CR> on the overview: the focus in its page, in place of the file (#777); q there submits.
  panel_line("Overview")
  e.type(child, "<CR>")
  wait_where("Overview")
  eq({ state("old"), e.in_page(child) }, { overview, true })
  eq(overview[3], { vim.NIL, vim.NIL })
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #435: a double click on a heading makes it current as <CR> does; a triple click on a step
-- goes to it, the focus moving to the diff; neither leaves Visual mode.
main["a double click on the overview and a triple click on a step end as <CR> does"] = function()
  connect()
  call(1)
  wait_review()
  e.click_panel(child, "2.1 A new file")
  wait_where("2.1")
  wait_shown("mid.lua", "new", 1)
  e.multi_click_panel(child, "Overview", 2)
  wait_where("Overview")
  h.settle(300)
  -- As <CR>: the focus in the overview's page.
  eq({ current_entry(), e.in_page(child), e.mode(child) }, { "Overview", true, "n" })
  e.multi_click_panel(child, "1.1 The change", 3)
  wait_where("1.1")
  wait_shown("zeta.lua", "new", 2)
  h.settle(300)
  eq({ current_entry(), where()[2], e.mode(child) }, { "1.1 The change", "new", "n" })
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #565: an explanation key that is the panel's click is a key of the review, refused at
-- setup() as any other (the previous keys kept); the click still selects an entry.
main["an explanation key on the panel's click is refused; the click still selects an entry"] = function()
  local err = "review.explain.next_step: <LeftRelease> is a key of the review"
  local got = child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts())
    opts.review.explain = { next_step = "<LeftRelease>" }
    local ok, err = require("duet").setup(opts)
    return { ok or vim.NIL, err or vim.NIL }
  ]])
  eq(got, { vim.NIL, err })
  local notes = e.notes(child)
  eq({ notes[#notes].msg, notes[#notes].level }, { "[duet] invalid config: " .. err, vim.log.levels.ERROR })
  eq(child.lua_get("require('duet.config').get().review.explain.next_step"), "]s")
  connect()
  call(1)
  wait_review()
  e.click_panel(child, "2.1 A new file")
  wait_where("2.1")
  wait_shown("mid.lua", "new", 1)
  eq({ current_entry(), where()[2] }, { "2.1 A new file", "panel" })
  eq(child.lua_get("vim.fn.maparg('<LeftRelease>', 'n', false, true).desc"), "duet: open the entry clicked")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 5: a drag is a selection (Visual mode), not a click.
main["a drag from one entry to another selects nothing"] = function()
  connect()
  call(1)
  wait_review()
  local before = state("new")
  eq(before[1], "Overview")
  e.click_panel(child, "1.1 The change", "2.1 A new file")
  -- The drag started Visual mode: the release selects nothing.
  e.wait_for_mode(child, "v")
  h.settle(300)
  eq({ state("new"), where()[2] }, { before, "panel" })
  e.type(child, "<Esc>")
  e.wait_for_mode(child, "n")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

---The first line each diff window shows: `{ old, new }`.
---@return integer[]
local function toplines()
  return child.lua([[
    local wins = require("duet.review.ui").current():windows()
    local function top(win)
      return vim.fn.line("w0", win)
    end
    return { top(wins.old), top(wins.new) }
  ]])
end

---Clicks on steps of a long file, in the second group (the explanation opens on the first
---group's file): one at line 250 of 300, which opens the file, then one at line 50 of the file
---shown. Each time the new side's cursor lands on the step's line, both sides scrolled there,
---and the focus stays in the panel.
local function click_far_down()
  -- long.lua, committed, then every fifth line of 300 changed in the worktree: no unchanged
  -- run long enough for diff mode to fold it, so the windows scroll to the step's line.
  local lines = {}
  for i = 1, 300 do
    lines[i] = "line " .. i
  end
  h.write_file(child.project, "long.lua", lines)
  h.git(child.project, "add", "long.lua")
  h.git(child.project, "commit", "-q", "-m", "long")
  for i = 5, 300, 5 do
    lines[i] = "LINE " .. i
  end
  h.write_file(child.project, "long.lua", lines)
  connect()
  bridge:request(1, "tools/call", {
    name = "explain",
    arguments = {
      title = "Far",
      overview = "A change far down.",
      groups = {
        {
          title = "The rest",
          steps = {
            { title = "zeta", body = "Z2 Z3.", file = "zeta.lua", line = 2 },
            { title = "alpha", body = "A1.", file = "alpha.lua", line = 1 },
            { title = "mid", body = "New.", file = "mid.lua", line = 1 },
          },
        },
        {
          title = "Far",
          steps = {
            { title = "Line 250", body = "Upper-cased.", file = "long.lua", line = 250 },
            { title = "Line 50", body = "Upper-cased.", file = "long.lua", line = 50 },
          },
        },
      },
    },
  })
  wait_review()
  for _, step in ipairs({ { "2.1 Line 250", 250 }, { "2.2 Line 50", 50 } }) do
    local entry, line = step[1], step[2]
    e.click_panel(child, entry)
    wait_shown("long.lua", "new", line)
    -- The step's entry is current (its outline is not WALK's: the panel's lines, not outline()).
    eq(
      vim.tbl_filter(function(l)
        return vim.startswith(l, ">")
      end, panel()),
      { ">   " .. entry }
    )
    -- The old side follows the new one, as diff mode scrolls them together, with the step's
    -- line in view.
    if
      not h.wait(function()
        local tops = toplines()
        return tops[2] <= line and line < tops[2] + 30 and tops[1] == tops[2]
      end, e.TIMEOUT)
    then
      error(("%s: the diff's first lines (old, new): %s"):format(entry, vim.inspect(toplines())))
    end
    -- After the redraws, the cursor is still there.
    h.settle(200)
    eq(
      { entry, shown("new"), toplines()[1] == toplines()[2], where()[2] },
      { entry, { "long.lua", line }, true, "panel" }
    )
  end
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

main["a click on a step far down a file scrolls both sides of the diff to it"] = click_far_down

-- Criterion 4 --------------------------------------------------------------------------------

local keys =
  new_set({ review = { key_guard_ms = 0, explain = { next_group = "gj", prev_group = "gk", mark_group = "gm" } } })
T["explanation group keys"] = keys

keys["the group key options change the keys"] = function()
  connect()
  call(1)
  wait_review()
  -- ]g is no longer a group key: not mapped on the panel.
  eq(child.lua_get("{ vim.fn.maparg(']g', 'n'), vim.fn.maparg('gj', 'n', false, true).desc }"), {
    "",
    "duet: next group of the explanation",
  })
  e.type(child, "gj")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  -- On the file's own buffer too.
  e.type(child, "gj")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  e.type(child, "gk")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  e.type(child, "gm")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  eq(outline()[2], " " .. h.glyph(0xEAB2) .. " 1. Core [focus]")
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

keys["an invalid group key fails setup() naming it"] = function()
  for _, case in ipairs({
    { { mark_group = "R" }, "review.explain.mark_group: R is a key of the review" },
    {
      { next_group = "]s" },
      "review.explain: next_step and next_group are the same key (]s, ]s)",
    },
    { { prev_group = "[" }, "review.explain.prev_group: [ is the start of the review's key [a" },
  }) do
    local got = child.lua(
      [[
      local ok, err = require("duet").setup({ review = { explain = ... } })
      return { ok or vim.NIL, err or vim.NIL }
    ]],
      { case[1] }
    )
    eq(got, { vim.NIL, case[2] })
    local notes = e.notes(child)
    eq(notes[#notes].msg, "[duet] invalid config: " .. case[2])
    eq(notes[#notes].level, vim.log.levels.ERROR)
  end
  -- The previous config is kept.
  eq(child.lua_get("require('duet.config').get().review.explain.mark_group"), "gm")
end

-- An explanation key with <Leader>, accepted at setup(), that clashes with a review key once
-- mapleader changes: the explanation leaves it out, with one warning, and the rest works.
local leader = new_set({ review = { key_guard_ms = 0 } })
T["explanation key and a leader set after setup()"] = leader

local LEFT_OUT = "review.explain.next_group: <Leader>a (]a) is the review's key ]a, " .. 'with mapleader "]": left out'

leader["a key that clashes with the leader of now is left out with a warning"] = function()
  -- setup() with <Leader> as <Space>: `<Leader>a` is ` a`, no clash.
  eq(
    child.lua([[
      vim.g.mapleader = " "
      local opts = vim.deepcopy(require("duet.config").user_opts())
      opts.review.explain = { next_group = "<Leader>a" }
      return require("duet").setup(opts)
    ]]),
    true
  )
  eq(count_notes("invalid config"), 0)
  -- Then mapleader `]`: `<Leader>a` is `]a`, the review's next annotation.
  e.cmd(child, "let mapleader = ']'")
  connect()
  call(1)
  wait_review()
  wait_note(LEFT_OUT)
  eq(count_notes("review.explain"), 1)
  eq(child.lua_get("vim.fn.maparg(']a', 'n', false, true).desc"), "duet: next annotation")
  -- The other explanation keys work.
  e.type(child, "]s")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  e.type(child, "[g")
  wait_note("explanation: this is the first group")
  e.type(child, "gR")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  -- On the file's own buffer, `]a` is the review's too.
  eq(on_own_buffer("mid.lua"), true)
  eq(child.lua_get("vim.fn.maparg(']a', 'n', false, true).desc"), "duet: next annotation, in the review's tab")
  eq(count_notes("review.explain"), 1)
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

leader["no leader change after setup(): every key is mapped, no warning"] = function()
  eq(
    child.lua([[
      vim.g.mapleader = " "
      local opts = vim.deepcopy(require("duet.config").user_opts())
      opts.review.explain = { next_group = "<Leader>a" }
      return require("duet").setup(opts)
    ]]),
    true
  )
  connect()
  call(1)
  wait_review()
  eq(child.lua_get("vim.fn.maparg('<Space>a', 'n', false, true).desc"), "duet: next group of the explanation")
  e.type(child, " a")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  eq(count_notes("review.explain"), 0)
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- A group key's default left out at setup() (a step key set with <Leader> overlaps it then) is
-- decided again when an explanation maps its keys: once mapleader changes, nothing overlaps and
-- the next explanation maps it, on the file's own buffer too.
leader["a group key's default left out at setup() is back once the leader changes"] = function()
  -- setup() with <Leader> as `]`: `<Leader>g` is `]g`, the default next group key, left out.
  eq(
    child.lua([[
      vim.g.mapleader = "]"
      local opts = vim.deepcopy(require("duet.config").user_opts())
      opts.review.explain = { next_step = "<Leader>g" }
      return require("duet").setup(opts)
    ]]),
    true
  )
  eq(child.lua_get("require('duet.config').get().review.explain.next_group"), vim.NIL)
  -- Then mapleader <Space>: `<Leader>g` is ` g`, and `]g` is the next group's again.
  e.cmd(child, 'let mapleader = " "')
  connect()
  call(1)
  wait_review()
  eq(child.lua_get("vim.fn.maparg(']g', 'n', false, true).desc"), "duet: next group of the explanation")
  eq(child.lua_get("vim.fn.maparg('<Space>g', 'n', false, true).desc"), "duet: next step of the explanation")
  e.type(child, "]g")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  e.type(child, " g")
  wait_where("1.2")
  -- On the file's own buffer, `]g` is the next group too.
  e.type(child, "]g")
  wait_at("mid.lua", "new", 1)
  wait_where("2.1")
  eq(on_own_buffer("mid.lua"), true)
  e.type(child, "[g")
  wait_where("1.1")
  e.type(child, "]g")
  wait_where("2.1")
  -- The yield is silent.
  eq(count_notes("review.explain"), 0)
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- A config written before the group keys, with a step key on ]g: setup() works, ]g is the step
-- key, and the next group has no key.
local older = new_set({ review = { key_guard_ms = 0, explain = { next_step = "]g" } } })
T["explanation step key on a group key's default"] = older

older["the group key's default yields to the step key"] = function()
  eq(count_notes("invalid config"), 0)
  connect()
  call(1)
  wait_review()
  eq(child.lua_get("vim.fn.maparg(']g', 'n', false, true).desc"), "duet: next step of the explanation")
  e.type(child, "]g")
  wait_at("zeta.lua", "new", 2)
  wait_where("1.1")
  e.type(child, "]g")
  wait_where("1.2")
  -- The other group keys are there.
  e.type(child, "[g")
  wait_note("explanation: this is the first group")
  -- 1.2 is a text step: q closes its page, back to the diff.
  e.type(child, "q")
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

return T
