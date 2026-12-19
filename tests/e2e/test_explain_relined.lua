-- Acceptance tests of the explanation's step markers through edits (issue #490): the agent calls
-- the MCP tool `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being
-- the agent; the user edits the file's own buffer (the new side of the uncommitted changes) or
-- changes 'diffopt', so the diff's sides pair other lines, and each marker's blank row in the
-- other window stays in line with it, with no step in between. The agent's terminal runs the
-- Claude-like fake. Issue #507: a step follows the edits typed in the file's own buffer (its
-- marker, its range and the line a step key goes to), not the file read again from disk.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

-- 'diffopt' as Neovim 0.11's default: the sides pair the lines of a change by linematch.
local DIFFOPT = "internal,filler,closeoff,linematch:40"

-- The worktree's names.lua: the names upper-cased. DELTA is line 7.
local NEW =
  { "one", "local ALPHA = 1", "local BETA = 2", "three", "four", "local GAMMA = 3", "local DELTA = 4", "five" }

-- A step on old beta (line 3), one on new DELTA (line 7), and one on the whole file, so no
-- change is left uncovered (no steps of the group "Not covered", nor their markers). No
-- overview: no page over the diff at the overview, whose screen the cases read (#745).
local WALK = {
  title = "Names",
  overview = "",
  groups = {
    {
      title = "Core",
      steps = {
        { title = "Old beta", body = "Was lower-case.", file = "names.lua", side = "old", line = 3 },
        { title = "New delta", body = "Upper-case.", file = "names.lua", line = 7 },
        { title = "The rest", body = "The other names.", file = "names.lua" },
      },
    },
  },
}

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: explain() starts it; nil between cases.
---@type duet.e2e.Bridge
local bridge

local T, own
T, own = e.new_set({
  claude = true,
  config = { review = { key_guard_ms = 0 } },
  hooks = {
    pre_case = function()
      child = own
    end,
    post_case = function()
      if bridge then
        local b = bridge
        ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: explain() sets it before a case uses it
        bridge = nil
        b:assert_clean()
      end
    end,
  },
})

---Commit names.lua as `old` (the names lower-case, one line more) and write NEW in the project,
---run `:Duet`, wait for the agent's input box, start the bridge for its session and call WALK as
---call 1; wait until the review shows names.lua. The review's keys on the file's own buffer
---follow <LocalLeader>, here `,`. `walk` in place of WALK.
---@param old string[]
---@param walk? table
local function explain(old, walk)
  h.git_repo({ { files = { ["names.lua"] = old }, message = "initial" }, { files = { ["names.lua"] = NEW } } }, {
    root = child.project,
  })
  e.cmd(child, "let maplocalleader = ','")
  e.cmd(child, "set diffopt=" .. DIFFOPT)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "explain", arguments = walk or WALK })
  if
    not h.wait(function()
      return child.lua([[
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "names.lua"
    ]])
    end, e.TIMEOUT)
  then
    error("no review shows names.lua", 2)
  end
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---The screen rows of the current review's diff windows, from their top: `{ old = { … }, new =
---{ … } }`, each row's text area trimmed.
---@return table
local function rows()
  return child.lua([[
    vim.cmd("redraw")
    local wins = require("duet.review.ui").current():windows()
    local out = {}
    for which, win in pairs({ old = wins.old, new = wins.new }) do
      local pos = vim.fn.win_screenpos(win)
      local info = vim.fn.getwininfo(win)[1]
      local list = {}
      -- The text rows, below the winbar (#528).
      local first = pos[1] + info.winbar
      for r = first, first + info.height - 1 do
        local cells = {}
        for c = pos[2] + info.textoff, pos[2] + info.width - 1 do
          cells[#cells + 1] = vim.fn.screenstring(r, c)
        end
        list[#list + 1] = vim.trim(table.concat(cells))
      end
      out[which] = list
    end
    return out
  ]])
end

---The markers on the screen, each with the row the other window shows in line with it:
---`{ "<sign> step 1.1: Old beta", "" }`, … (a blank row: its pad), in step order.
---@return table[]
local function facing()
  local now = rows()
  local out = {}
  for which, other in pairs({ old = "new", new = "old" }) do
    for r, text in ipairs(now[which]) do
      if vim.startswith(text, h.glyph(0xEB70) .. " step") then
        out[#out + 1] = { text, now[other][r] }
      end
    end
  end
  table.sort(out, function(a, b)
    return a[1] < b[1]
  end)
  return out
end

-- Both markers, each in line with a blank row of the other window.
local IN_LINE = { { h.glyph(0xEB70) .. " step 1.1: Old beta", "" }, { h.glyph(0xEB70) .. " step 1.2: New delta", "" } }

---Wait until each marker faces a blank row; fail with the screen.
local function wait_in_line()
  if not h.wait(function()
    return vim.deep_equal(facing(), IN_LINE)
  end, e.TIMEOUT) then
    error(("markers: %s, screen: %s"):format(vim.inspect(facing()), vim.inspect(rows())), 2)
  end
end

---The text of the `n` screen rows below `line` of the current review's `which` window (its text
---area, trimmed).
---@param which "old"|"new"
---@param line integer
---@param n integer
---@return string[]
local function below(which, line, n)
  return child.lua(
    [[
    local which, line, n = ...
    vim.cmd("redraw")
    local win = require("duet.review.ui").current():windows()[which]
    local top = vim.fn.screenpos(win, line, 1).row
    local pos = vim.fn.win_screenpos(win)
    local info = vim.fn.getwininfo(win)[1]
    local out = {}
    for r = top + 1, top + n do
      local cells = {}
      for c = pos[2] + info.textoff, pos[2] + info.width - 1 do
        cells[#cells + 1] = vim.fn.screenstring(r, c)
      end
      out[#out + 1] = vim.trim(table.concat(cells))
    end
    return out
  ]],
    { which, line, n }
  )
end

---Wait until the `n` screen rows below `line` of `which` are `want` (n: its count); fail with
---what they are.
---@param which "old"|"new"
---@param line integer
---@param want string[]
local function wait_below(which, line, want)
  if not h.wait(function()
    return vim.deep_equal(below(which, line, #want), want)
  end, e.TIMEOUT) then
    eq(below(which, line, #want), want)
  end
end

---The lines of the current step's range highlighted in the new window: `{ first, last }` of its
---marks, nil without one.
---@return integer[]|nil
local function range()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:windows().new)
    -- Each mark's lines: its hl_group's up to its end (exclusive, at column 0), its
    -- number_hl_group's or its sign's to its end row. Marks on other lines than the first's: all
    -- of them.
    local marks = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.range.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          local d = mark[4]
          local last = (d.number_hl_group or d.sign_text) and d.end_row + 1 or d.end_row
          marks[#marks + 1] = { mark[2] + 1, last, d.number_hl_group or d.sign_hl_group or d.hl_group }
        end
      end
    end
    if #marks == 0 then
      return vim.NIL
    end
    for _, mark in ipairs(marks) do
      if mark[1] ~= marks[1][1] or mark[2] ~= marks[1][2] then
        return marks
      end
    end
    return { marks[1][1], marks[1][2] }
  ]])
  return got ~= vim.NIL and got or nil
end

-- names.lua as committed: print(1) after gamma, which no line of NEW pairs with (its filler is
-- above DELTA), so DELTA's marker faces the gap below gamma.
local OLD_EDIT = {
  "one",
  "local alpha = 1",
  "local beta = 2",
  "three",
  "four",
  "local gamma = 3",
  "print(1)",
  "local delta = 4",
  "five",
}

T["an edit inside a hunk: each marker's blank row stays in line with it, on both sides"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  wait_below("old", 6, { "" })
  -- At step 1.2, DELTA highlighted.
  e.type(child, "]s", "]s")
  eq(
    h.wait(function()
      return vim.deep_equal(range(), { 7, 7 })
    end, e.TIMEOUT),
    true
  )
  -- A line typed after GAMMA, in the file's own buffer: it pairs with print(1), so DELTA's
  -- marker faces the gap below print(1) now. The marker and the range stay on DELTA, not on
  -- the step's line 7.
  -- The current step's note (#545) is under its title: a blank row for each on the old side.
  e.type(child, "6G", "o", "print(2)", "<Esc>")
  wait_in_line()
  wait_below("old", 7, { "", "", "local delta = 4" })
  wait_below("new", 7, { h.glyph(0xEB70) .. " step 1.2: New delta", "Upper-case.", "local DELTA = 4" })
  eq(range(), { 8, 8 })
  -- And typed away again (Normal mode).
  e.type(child, "7Gdd")
  wait_in_line()
  wait_below("old", 6, { "", "" })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["an edit inside a hunk: the marker's blank row goes after a note there"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  -- A note on print(1), then the line typed that pairs with it: the marker's blank row comes
  -- below print(1), after the note (#418).
  e.type(child, "<C-w>b", "<C-w>h", "7G", "a", "on print", "<C-s>")
  e.type(child, "<C-w>l", "6G", "o", "print(2)", "<Esc>")
  wait_in_line()
  wait_below("old", 7, { h.glyph(0xEA6B) .. " on print", "", "local delta = 4" })
  e.type(child, ",q")
  eq(answer(1), { "## names.lua:7 (-)\non print\n", false })
end

---The lines the filler layer of a review (duet.review.pad) drew in any buffer.
---@return integer
local function layer_lines()
  return child.lua([[
    local n = 0
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.review.pad.layer.") then
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
            n = n + #(m[4].virt_lines or {})
          end
        end
      end
    end
    return n
  ]])
end

-- Issue #506: print(1) faces the new side's filler line; a note on it faces a blank row, not the
-- filler, and DELTA's marker still faces its own blank row.
T["a note on a removed line facing filler, a marker above the line after it: each faces a blank row"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.type(child, "<C-w>b", "<C-w>h", "7G", "a", "on print", "<C-s>")
  wait_in_line()
  -- Old: gamma, the marker's blank row, print(1), the note, the layer's blank row facing the
  -- filler line; new: GAMMA, the marker, a drawn filler line facing print(1), a blank row
  -- facing the note, the filler line.
  wait_below("old", 6, { "", "print(1)", h.glyph(0xEA6B) .. " on print", "", "local delta = 4" })
  local new = below("new", 6, 5)
  eq({ new[1], new[2]:match("^%-+$") ~= nil, new[3], new[4]:match("^%-+$") ~= nil, new[5] }, {
    h.glyph(0xEB70) .. " step 1.2: New delta",
    true,
    "",
    true,
    "local DELTA = 4",
  })
  eq(layer_lines() > 0, true)
  -- The explanation ends: no drawn filler line left.
  e.type(child, ",q")
  eq(answer(1), { "## names.lua:7 (-)\non print\n", false })
  eq(layer_lines(), 0)
end

-- names.lua as committed: print(0) before gamma. With linematch no line of NEW pairs with it
-- (its filler is above GAMMA), and DELTA's marker faces the gap below gamma; without it, GAMMA
-- pairs with print(0), and the marker faces the gap below print(0).
local OLD_DIFFOPT = {
  "one",
  "local alpha = 1",
  "local beta = 2",
  "three",
  "four",
  "print(0)",
  "local gamma = 3",
  "local delta = 4",
  "five",
}

T["another 'diffopt': each marker's blank row stays in line with it"] = function()
  explain(OLD_DIFFOPT)
  wait_in_line()
  wait_below("old", 7, { "" })
  e.cmd(child, "set diffopt-=linematch:40")
  wait_in_line()
  wait_below("old", 6, { "" })
  e.cmd(child, "set diffopt+=linematch:40")
  wait_in_line()
  wait_below("old", 7, { "" })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #507: a step on the file's own buffer follows the edits typed in the review.

---Where step 1.2 is drawn in the new window: `{ marker, range, cursor, text }`, the line of its
---marker, the lines of the range highlighted, the cursor's line and the text of the marker's line.
---@return table
local function step_at()
  local marker = child.lua([[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:windows().new)
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.steps.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          for _, line in ipairs(mark[4].virt_lines or {}) do
            if line[1][1]:find("step 1.2", 1, true) then
              return { mark[2] + 1, vim.api.nvim_buf_get_lines(buf, mark[2], mark[2] + 1, false)[1] }
            end
          end
        end
      end
    end
    return vim.NIL
  ]])
  marker = marker ~= vim.NIL and marker or {}
  return { marker[1], range(), e.where(child).line, marker[2] }
end

---Wait until step 1.2 is shown at `line` of the new window, whose text is `text`: its marker
---above that line, the range highlighted there and the cursor on it; fail with where it is.
---@param line integer
---@param text string
local function wait_step_at(line, text)
  local want = { line, { line, line }, line, text }
  if not h.wait(function()
    return vim.deep_equal(step_at(), want)
  end, e.TIMEOUT) then
    eq(step_at(), want)
  end
end

---No warning nor error shown, and no Vim error.
local function no_errors()
  for _, note in ipairs(e.notes(child)) do
    eq({ note.msg, note.level >= vim.log.levels.WARN }, { note.msg, false })
  end
  eq(child.lua_get("vim.v.errmsg"), "")
end

T["a line typed above a step in Normal mode: the step's marker, range and line follow it"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.type(child, "]s", "]s")
  wait_step_at(7, "local DELTA = 4")
  -- A line put above, in the file's own buffer (Normal mode): DELTA is line 8 now.
  e.type(child, "gg", "yyP")
  eq(e.buffer_lines(child, "names.lua")[8], "local DELTA = 4")
  -- Away and back: drawn again at DELTA, the cursor on it, not on the step's line 7.
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(8, "local DELTA = 4")
  -- And through the overview and back, where its marker is drawn again too.
  e.type(child, "[s", "[s")
  e.type(child, "]s", "]s")
  wait_step_at(8, "local DELTA = 4")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["a line typed above a step in Insert mode: the step follows it"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.type(child, "]s", "]s")
  wait_step_at(7, "local DELTA = 4")
  e.type(child, "3G", "o", "local EPSILON = 5", "<Esc>")
  eq(e.buffer_lines(child, "names.lua")[8], "local DELTA = 4")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(8, "local DELTA = 4")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["a step's lines deleted: its marker goes to the nearest line, no error"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.type(child, "]s", "]s")
  wait_step_at(7, "local DELTA = 4")
  -- A line put above (DELTA is line 8), then DELTA deleted: the step is at the line after it,
  -- five, not at its line 7 (GAMMA).
  e.type(child, "gg", "yyP")
  e.type(child, "8G", "dd")
  eq(e.buffer_lines(child, "names.lua")[8], "five")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(8, "five")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["the file read again from disk (:checktime): the step keeps its line number"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.type(child, "]s", "]s")
  wait_step_at(7, "local DELTA = 4")
  -- Two lines put at the top on disk, not in the review: line 7 is "four" now.
  e.cmd(child, "set autoread")
  e.write_file(child, "names.lua", vim.list_extend({ "x", "y" }, vim.deepcopy(NEW)))
  e.cmd(child, "checktime")
  if not h.wait(function()
    return e.buffer_lines(child, "names.lua")[1] == "x"
  end, e.TIMEOUT) then
    error("names.lua not read again: " .. vim.inspect(e.buffer_lines(child, "names.lua")), 2)
  end
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(7, "four")
  -- A line typed after it moves the step from there, not from DELTA's line.
  e.type(child, "gg", "yyP")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(8, "four")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- WALK with step 1.2 on a range: `line` to `end_line` of the new side.
---@param line integer
---@param end_line integer
---@return table
local function walk_range(line, end_line)
  local walk = vim.deepcopy(WALK)
  walk.groups[1].steps[2].line = line
  walk.groups[1].steps[2].end_line = end_line
  return walk
end

---Wait until the range highlighted is `want` (`{ first, last }`); fail with what it is.
---@param want integer[]
local function wait_range(want)
  if not h.wait(function()
    return vim.deep_equal(range(), want)
  end, e.TIMEOUT) then
    eq(range(), want)
  end
end

T["the last line of a step's range deleted: the range ends a line earlier"] = function()
  -- GAMMA and DELTA.
  explain(OLD_EDIT, walk_range(6, 7))
  e.type(child, "]s", "]s")
  wait_range({ 6, 7 })
  e.type(child, "7G", "dd")
  -- At once, before any step key: the background and the line numbers on GAMMA alone, not on
  -- the line that followed DELTA (#526).
  wait_range({ 6, 6 })
  e.type(child, "[s")
  e.type(child, "]s")
  -- GAMMA alone, not five after it.
  wait_range({ 6, 6 })
  -- A line put after the range is not in it.
  e.type(child, "6G", "o", "local ZETA = 6", "<Esc>")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_range({ 6, 6 })
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Driven through the API (nvim_buf_set_lines on the file's own buffer while the panel is the
-- current window), as a plugin or format-on-save edits it: no TextChanged comes for it before
-- the step key redraws the markers.
T["an edit of the file's own buffer with no relined before the next step: the step follows it"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  child.lua(
    [[
    local path = ...
    local buf = vim.fn.bufnr(path)
    assert(vim.api.nvim_get_current_buf() ~= buf, "the file's buffer is the current one")
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- top" })
  ]],
    { vim.fs.joinpath(child.project, "names.lua") }
  )
  e.type(child, "]s")
  e.type(child, "]s")
  wait_step_at(8, "local DELTA = 4")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["a range past the end of the file read again: a typed edit keeps its length"] = function()
  -- GAMMA to five, the last line.
  explain(OLD_EDIT, walk_range(6, 8))
  e.type(child, "]s", "]s")
  wait_range({ 6, 8 })
  -- five dropped on disk: the range ends at the buffer's end (DELTA, line 7).
  e.cmd(child, "set autoread")
  e.write_file(child, "names.lua", vim.list_slice(NEW, 1, 7))
  e.cmd(child, "checktime")
  if not h.wait(function()
    return #e.buffer_lines(child, "names.lua") == 7
  end, e.TIMEOUT) then
    error("names.lua not read again: " .. vim.inspect(e.buffer_lines(child, "names.lua")), 2)
  end
  e.type(child, "[s")
  e.type(child, "]s")
  wait_range({ 6, 7 })
  -- A line typed above (the range is 7 to 9 now, 8 shown), then one after DELTA: the range
  -- takes its third line again.
  e.type(child, "gg", "yyP")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_range({ 7, 8 })
  e.type(child, "G", "o", "local ETA = 7", "<Esc>")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_range({ 7, 9 })
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["a step on the last line deleted: it goes to the line above and follows edits from there"] = function()
  -- five, the last line.
  explain(OLD_EDIT, walk_range(8, 8))
  e.type(child, "]s", "]s")
  wait_step_at(8, "five")
  e.type(child, "G", "dd")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(7, "local DELTA = 4")
  -- Two lines put above: the step follows DELTA down.
  e.type(child, "gg", "yy", "2P")
  e.type(child, "[s")
  e.type(child, "]s")
  wait_step_at(9, "local DELTA = 4")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Driven through the API as above: a line put at the top of the file's own buffer and written
-- (no relined for either), then the file changed on disk and read again: the step follows the
-- line put there, which the reading kept.
T["an edit with no relined, then the file read again: the step follows the edit"] = function()
  explain(OLD_EDIT)
  wait_in_line()
  e.cmd(child, "set autoread")
  child.lua(
    [[
    local path = ...
    local buf = vim.fn.bufnr(path)
    assert(vim.api.nvim_get_current_buf() ~= buf, "the file's buffer is the current one")
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- top" })
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent write")
    end)
  ]],
    { vim.fs.joinpath(child.project, "names.lua") }
  )
  local lines = vim.list_extend({ "-- top" }, vim.deepcopy(NEW))
  table.insert(lines, "-- end")
  e.write_file(child, "names.lua", lines)
  e.cmd(child, "checktime")
  if not h.wait(function()
    return e.buffer_lines(child, "names.lua")[10] == "-- end"
  end, e.TIMEOUT) then
    error("names.lua not read again: " .. vim.inspect(e.buffer_lines(child, "names.lua")), 2)
  end
  e.type(child, "]s")
  e.type(child, "]s")
  wait_step_at(8, "local DELTA = 4")
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #517: a step's panel entry goes to the step's line as the edits moved it, not to its
-- line in the call, which <CR> and a click once put the cursor on first: the window scrolled to
-- that line, then back up to the step's, so it showed another part of the file than a step key.

-- tall.lua as committed: `line 1` to `line 60`.
---@return string[]
local function tall_old()
  local lines = {}
  for i = 1, 60 do
    lines[i] = "line " .. i
  end
  return lines
end

-- tall.lua in the worktree: 100 lines added after line 9, and line 25 changed, at line 125 now.
-- Deleting the added lines in the review moves it back to line 25, on the window's first screen.
---@return string[]
local function tall_new()
  local lines = vim.list_slice(tall_old(), 1, 9)
  for i = 1, 100 do
    lines[#lines + 1] = "added " .. i
  end
  vim.list_extend(lines, vim.list_slice(tall_old(), 10, 60))
  lines[125] = "CHANGED 25"
  return lines
end

-- A step on tall.lua's top, one on other.lua, and one on tall.lua's changed line.
local TALL_WALK = {
  title = "Tall",
  -- No page over the diff at the overview (#745).
  overview = "",
  groups = {
    {
      title = "Core",
      steps = {
        { title = "Top", body = "The top.", file = "tall.lua", line = 5 },
        { title = "Other", body = "Another file.", file = "other.lua", line = 1 },
        { title = "Far", body = "Far down.", file = "tall.lua", line = 125 },
      },
    },
  },
}

---Commit tall.lua and other.lua, change both in the project, open the agent and call TALL_WALK
---as call 1; wait until the review shows tall.lua.
local function tall_explanation()
  h.git_repo({
    { files = { ["tall.lua"] = tall_old(), ["other.lua"] = { "o1", "o2" } }, message = "initial" },
    { files = { ["tall.lua"] = tall_new(), ["other.lua"] = { "O1", "o2" } } },
  }, { root = child.project })
  e.cmd(child, "set diffopt=" .. DIFFOPT)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "explain", arguments = TALL_WALK })
  if
    not h.wait(function()
      return child.lua_get("require('duet.review.ui').current() ~= nil")
        and child.lua_get("require('duet.review.ui').current().shown") == "tall.lua"
    end, e.TIMEOUT)
  then
    error("no review shows tall.lua", 2)
  end
end

---What the review shows: `{ file, the new window's cursor line, its topline, the current
---window ("new", "panel" or "other") }`, after a redraw.
---@return table
local function tall_view()
  return child.lua([[
    vim.cmd("redraw")
    local view = require("duet.review.ui").current()
    local win = view:windows().new
    local cur = vim.api.nvim_get_current_win()
    local kind = cur == win and "new" or cur == view:panel_window() and "panel" or "other"
    return {
      view.shown or "",
      vim.api.nvim_win_get_cursor(win)[1],
      vim.fn.getwininfo(win)[1].topline,
      kind,
    }
  ]])
end

---Wait until the review shows tall.lua with the new window's cursor on `line` and the current
---window `kind`; give what it shows then (tall_view()), or fail with it.
---@param line integer
---@param kind string
---@return table
local function wait_tall(line, kind)
  local got
  if
    not h.wait(function()
      got = tall_view()
      return got[1] == "tall.lua" and got[2] == line and got[4] == kind
    end, e.TIMEOUT)
  then
    error("not at tall.lua:" .. line .. " in " .. kind .. ": " .. vim.inspect(got), 2)
  end
  return got
end

---Wait until the review shows other.lua.
local function wait_other()
  if not h.wait(function()
    return tall_view()[1] == "other.lua"
  end, e.TIMEOUT) then
    error("other.lua not shown: " .. vim.inspect(tall_view()), 2)
  end
end

---Step 1.1, then the 100 added lines deleted in tall.lua's own buffer: step 1.3 is at line 25.
---Then the step keys to step 1.3 from other.lua: what that direct go shows (tall_view()).
---@return table
local function tall_moved()
  tall_explanation()
  e.type(child, "]s")
  wait_tall(5, "new")
  e.type(child, "10G", "100dd")
  eq(e.buffer_lines(child, "tall.lua")[25], "CHANGED 25")
  e.type(child, "]s")
  wait_other()
  e.type(child, "]s")
  return wait_tall(25, "new")
end

T["a moved step's entry, <CR>: the cursor on its line, the window as a step key leaves it"] = function()
  local direct = tall_moved()
  -- tall.lua shown, at its top: <CR> on step 1.3's entry.
  e.type(child, "gg")
  e.cmd(child, "wincmd t")
  e.search(child, "1.3 Far")
  e.type(child, "<CR>")
  eq(wait_tall(25, "new"), direct)
  -- tall.lua not shown: other.lua is.
  e.type(child, "[s")
  wait_other()
  e.cmd(child, "wincmd t")
  e.search(child, "1.3 Far")
  e.type(child, "<CR>")
  eq(wait_tall(25, "new"), direct)
  no_errors()
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

T["a moved step's entry, a click: the cursor on its line, the window as a step key leaves it"] = function()
  local direct = tall_moved()
  e.type(child, "gg")
  e.click_panel(child, "1.3 Far")
  local want = { direct[1], direct[2], direct[3], "panel" }
  eq(wait_tall(25, "panel"), want)
  -- tall.lua not shown: other.lua is.
  e.click_panel(child, "1.2 Other")
  wait_other()
  e.click_panel(child, "1.3 Far")
  eq(wait_tall(25, "panel"), want)
  no_errors()
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

return T
