-- Integration tests of the pads of a review's diff (issue #367), duet.review.pad through the
-- annotator and the view, in a child Neovim on a fixture repository: an annotation's text on
-- one side is matched by blank lines on the other, so the lines below it are on the same rows
-- in both windows. The gap arithmetic itself (duet.review.diff.across) is tested in
-- test_review_diff.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Commit 1: mod.lua (a b c d e g). Commit 2 (HEAD): b changed to B, f added after e. So
-- `HEAD~1 HEAD` pairs old b with new B, has a filler line for f on the old side, and old c, d,
-- e, g are new 3, 4, 5, 7. wide.lua (a b c) has b changed to b2, x and y: new 3 and 4 are past
-- the old side's count, opposite filler lines below b. blank.lua (a x c end) has x changed to an
-- empty line and its last line, end, to END. tail.lua (a b) has its last line, b, changed to an
-- empty line. Worktree: work.lua (x y z) changes y to Y and adds w.
local function fixture()
  return h.git_repo({
    {
      files = {
        ["mod.lua"] = "a\nb\nc\nd\ne\ng\n",
        ["work.lua"] = "x\ny\nz\n",
        ["other.lua"] = "1\n2\n",
        ["wide.lua"] = "a\nb\nc\n",
        ["blank.lua"] = "a\nx\nc\nend\n",
        ["tail.lua"] = "a\nb\n",
      },
      message = "initial",
    },
    {
      files = {
        ["mod.lua"] = "a\nB\nc\nd\ne\nf\ng\n",
        ["other.lua"] = "1\n2\n3\n",
        ["wide.lua"] = "a\nb2\nx\ny\nc\n",
        ["blank.lua"] = "a\n\nc\nEND\n",
        ["tail.lua"] = "a\n\n",
      },
      message = "change",
    },
    { files = { ["work.lua"] = "x\nY\nz\nw\n" } },
  })
end

-- In the child: `_G.open(spec, path)` opens the review of `spec` in `_G.v` and shows `path`;
-- `_G.add(a)` adds an annotation of the file shown and draws it; `_G.row(window, line)` is the
-- screen row of `line` of the `"old"` or `"new"` window; `_G.pads(window)` the pads drawn in
-- it, `{ line, height }` (below `line`); `_G.below(window, line, n)` the text of the `n` screen
-- rows below `line` (its text area, trimmed).
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  local source = require("duet.review.source")
  _G.open = function(spec, path)
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.v = assert(_G.open_view(src, { spec = spec }))
    assert(_G.wait(function()
      return _G.v.files ~= nil
    end), "no files")
    local done
    for i, file in ipairs(_G.v.files) do
      if file.path == path then
        _G.v:open_file(i, function(ok)
          done = ok
        end)
      end
    end
    assert(_G.wait(function()
      return done ~= nil
    end) and done and _G.v.shown == path, "not shown: " .. path)
  end
  _G.add = function(a)
    a.file = a.file or _G.v.shown
    assert(_G.v.store:add(a))
    _G.v.annotator:render()
  end
  _G.win = function(window)
    return _G.v.renderer:windows()[window]
  end
  _G.row = function(window, line)
    vim.cmd("redraw")
    return vim.fn.screenpos(_G.win(window), line, 1).row
  end
  _G.below = function(window, line, n)
    local win = _G.win(window)
    local top = _G.row(window, line)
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
  end
  _G.pads = function(window)
    local buf = vim.api.nvim_win_get_buf(_G.win(window))
    local own = require("duet.review.pad").own
    local out = {}
    -- Its own marks, and its blank lines after an annotation's text (in the annotator's).
    for _, ns in ipairs({ _G.v.annotator.pad.ns, _G.v.annotator.ns }) do
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local virt = m[4].virt_lines or {}
        local blank = ns == _G.v.annotator.ns and #virt - #own(virt) or #virt
        if blank > 0 then
          out[#out + 1] = { m[4].virt_lines_above and m[2] or m[2] + 1, blank }
        end
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1]
    end)
    return out
  end
]]

local root

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      rh.install(child)
      root = fixture()
      child.lua(PRELUDE, { root })
    end,
    post_case = function()
      child.stop()
      if root then
        vim.fn.delete(root, "rf")
      end
    end,
  },
})

local RANGE = { base = "HEAD~1", against = "HEAD" }

---The screen rows of the pairs `{ old line, new line }`, as `{ old row, new row }` each.
---@param pairs integer[][]
---@return integer[][]
local function rows(pairs)
  return vim.tbl_map(function(p)
    return { child.lua("return _G.row('old', ...)", { p[1] }), child.lua("return _G.row('new', ...)", { p[2] }) }
  end, pairs)
end

---Expect each pair of lines on one row in both windows.
---@param pairs integer[][]
local function in_line(pairs)
  for i, r in ipairs(rows(pairs)) do
    if r[1] == 0 or r[1] ~= r[2] then
      error(("old %d and new %d are on rows %d and %d"):format(pairs[i][1], pairs[i][2], r[1], r[2]), 2)
    end
  end
end

-- old c, d, e, g and new c, d, e, g.
local BELOW = { { 3, 3 }, { 4, 4 }, { 5, 5 }, { 6, 7 } }

T["pads"] = MiniTest.new_set()

T["pads"]["the sides stay in line below an annotation of either side, each place of the diff"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  in_line(BELOW)
  -- A changed line: padded below the line paired with it.
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  in_line(BELOW)
  -- A context line, a range.
  child.lua("_G.add({ side = ' ', start_line = 3, end_line = 4, text = 'c and d' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 }, { 4, 1 } })
  in_line(BELOW)
  -- An added line, the old side's filler opposite: below the old side's line before it.
  child.lua("_G.add({ side = '+', start_line = 6, text = 'f' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 }, { 4, 1 }, { 5, 1 } })
  in_line(BELOW)
end

T["pads"]["a file-level annotation, above the first line, has none"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ file_level = true, text = 'about the file' })")
  eq(child.lua("return _G.pads('old')"), {})
  eq(child.lua("return _G.pads('new')"), {})
end

---The rows between line `line` of `window` and the line after it (its virtual lines and pads).
---@param window "old"|"new"
---@param line integer
---@return integer
local function between(window, line)
  return child.lua("return _G.row(...)", { window, line + 1 }) - child.lua("return _G.row(...)", { window, line }) - 1
end

-- Issue #378: notes on both sides of paired lines take as many rows as the taller one.
T["pads"]["paired lines annotated on both sides: each side shows the taller note's rows"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '-', start_line = 2, text = 'four' })")
  -- Old b: one line of its own, two blank; new B: three of its own, none.
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  in_line(BELOW)
  -- Drawn again after another file was shown.
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  in_line(BELOW)
end

T["pads"]["paired lines annotated with notes as tall: no blank rows"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'one\\ntwo' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'three\\nfour' })")
  eq(child.lua("return _G.pads('old')"), {})
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 2, 2 })
  in_line(BELOW)
end

-- Issue #390: where a note and a pad meet at a gap, the note is right under its line and the
-- blank rows after it.
T["pads"]["paired notes of 1 and 3 lines: the shorter note under its line, then the blank rows"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '-', start_line = 2, text = 'four' })")
  eq(child.lua("return _G.below('old', 2, 3)"), { "» four", "", "" })
  eq(child.lua("return _G.below('new', 2, 3)"), { "» one", "two", "three" })
  in_line(BELOW)
  -- The note edited.
  child.lua([[
    local a = _G.v.store:at({ file = "mod.lua", side = "-", start_line = 2 })
    assert(_G.v.store:update(a.id, { text = "five" }))
    _G.v.annotator:render()
  ]])
  eq(child.lua("return _G.below('old', 2, 3)"), { "» five", "", "" })
  in_line(BELOW)
  -- Drawn again after another file was shown.
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  eq(child.lua("return _G.below('old', 2, 3)"), { "» five", "", "" })
  in_line(BELOW)
end

T["pads"]["an empty annotated line, and the last line: the note under its line, then the blank rows"] = function()
  child.lua("_G.open(...)", { RANGE, "blank.lua" })
  -- New line 2 is empty; line 4 (END) is the last.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'four' })")
  child.lua("_G.add({ side = '-', start_line = 4, text = 'one\\ntwo' })")
  child.lua("_G.add({ side = '+', start_line = 4, text = 'five' })")
  eq(child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.win('new')), 1, 2, false)"), { "" })
  eq(child.lua("return _G.below('new', 2, 3)"), { "» four", "", "" })
  eq(child.lua("return _G.below('new', 4, 2)"), { "» five", "" })
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  in_line({ { 3, 3 }, { 4, 4 } })
  -- An empty last line.
  child.lua("_G.open(...)", { RANGE, "tail.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'four' })")
  eq(child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.win('new')), 1, 2, false)"), { "" })
  eq(child.lua("return _G.below('new', 2, 3)"), { "» four", "", "" })
end

T["pads"]["a note before added lines: the pad above the filler lines, in line with the note"] = function()
  child.lua("_G.open(...)", { RANGE, "wide.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'on b2' })")
  eq(child.lua("return _G.below('new', 2, 3)"), { "» on b2", "x", "y" })
  local shown = child.lua("return _G.below('old', 2, 3)")
  -- The blank line faces the note; the filler lines (diff mode's) face x and y.
  eq({ shown[1], shown[2] ~= "", shown[3] ~= "" }, { "", true, true })
  in_line({ { 3, 5 } })
end

T["pads"]["a note facing another owner's lines above the next line: the pad above them"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(_G.win("new")), ns, 2, 0, {
      virt_lines = { { { "marker" } } },
      virt_lines_above = true,
    })
  ]])
  child.lua("_G.v.annotator:render()")
  -- The marker stays right above its line (new c), the pad's blank line above it.
  eq(child.lua("return _G.below('new', 2, 3)"), { "", "marker", "c" })
end

T["pads"]["a line past the other side's count in a change: padded in full"] = function()
  child.lua("_G.open(...)", { RANGE, "wide.lua" })
  -- y (new 4) is in line with old b's gap, which is paired with b2's: no pairing back to y.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  child.lua("_G.add({ side = '+', start_line = 4, text = 'on y\\nmore' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  -- Old c and new c.
  in_line({ { 3, 5 } })
end

-- A second owner of virtual lines (as the walkthrough's step markers): its pad and the
-- annotator's add up at a place.
T["pads"]["an annotation facing another owner's lines: the two pads add up"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  -- A marker above new c (line 3): the gap below B, paired with old b's.
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    local new = _G.win("new")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(new), ns, 2, 0, {
      virt_lines = { { { "marker" } } },
      virt_lines_above = true,
    })
    _G.marker_pad = require("duet.review.pad").Pad.new(function(win, gap)
      return _G.v:across(win, gap)
    end)
    _G.marker_pad:draw(ns, { _G.win("old"), new })
  ]])
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.win("old"))
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.marker_pad.ns, 0, -1, { details = true })) do
        out[#out + 1] = { m[4].virt_lines_above and m[2] or m[2] + 1, #m[4].virt_lines }
      end
      return out
    ]]),
    { { 2, 1 } }
  )
  eq({ between("old", 2), between("new", 2) }, { 2, 2 })
  in_line(BELOW)
end

-- Issue #418: another owner's pad (the walkthrough's) facing a note puts its blank rows after the
-- note, through the view's fit(), and the annotator keeps them there as it draws the notes again.

---In the child: a marker above new c (line 3, the gap below B, paired with old b's) and its pad,
---which fits its blank lines through the view (as the walkthrough's), drawn again.
local function mark_new_c()
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    local new = _G.win("new")
    local buf = vim.api.nvim_win_get_buf(new)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.api.nvim_buf_set_extmark(buf, ns, 2, 0, { virt_lines = { { { "marker" } } }, virt_lines_above = true })
    _G.marker_pad = _G.marker_pad or require("duet.review.pad").Pad.new(function(win, gap)
      return _G.v:across(win, gap)
    end, function(buf, row, blank, tag)
      return _G.v:fit(buf, row, blank, tag)
    end)
    _G.marker_pad:draw(ns, { _G.win("old"), new })
  ]])
end

---In the child: the marker and its pad cleared.
local function unmark()
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    _G.marker_pad:clear()
    vim.api.nvim_buf_clear_namespace(vim.api.nvim_win_get_buf(_G.win("new")), ns, 0, -1)
  ]])
end

---In the child: the text of the annotation on old b set to `text`, or the annotation deleted
---(nil), and the notes drawn again.
---@param text string|nil
local function edit_old_b(text)
  child.lua(
    [[
    local text = ...
    local a = _G.v.store:at({ file = "mod.lua", side = "-", start_line = 2 })
    if text ~= vim.NIL then
      assert(_G.v.store:update(a.id, { text = text }))
    else
      assert(_G.v.store:delete(a.id))
    end
    _G.v.annotator:render()
  ]],
    { text or vim.NIL }
  )
end

T["owners"] = MiniTest.new_set()

T["owners"]["a marker facing a note: the note under its line, then the marker's blank row"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  mark_new_c()
  eq(child.lua("return _G.below('old', 2, 3)"), { "» on b", "", "c" })
  eq(child.lua("return _G.below('new', 2, 3)"), { "", "marker", "c" })
  in_line(BELOW)
  -- The note edited, then made two lines tall: the blank row stays after it.
  edit_old_b("on bb")
  eq(child.lua("return _G.below('old', 2, 3)"), { "» on bb", "", "c" })
  in_line(BELOW)
  edit_old_b("one\ntwo")
  eq(child.lua("return _G.below('old', 2, 4)"), { "» one", "two", "", "c" })
  eq(child.lua("return _G.below('new', 2, 4)"), { "", "", "marker", "c" })
  in_line(BELOW)
  -- Drawn again (as the walkthrough does on each step): the same.
  mark_new_c()
  eq(child.lua("return _G.below('old', 2, 4)"), { "» one", "two", "", "c" })
  in_line(BELOW)
  -- After another file was shown, and the marker drawn again.
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  mark_new_c()
  eq(child.lua("return _G.below('old', 2, 4)"), { "» one", "two", "", "c" })
  in_line(BELOW)
end

T["owners"]["a note added or deleted under the marker's blank row: the row stays, after the note"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  mark_new_c()
  eq(child.lua("return _G.below('old', 2, 2)"), { "", "c" })
  in_line(BELOW)
  -- A note added there afterwards: above the marker's blank row.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  eq(child.lua("return _G.below('old', 2, 3)"), { "» on b", "", "c" })
  eq(child.lua("return _G.below('new', 2, 3)"), { "", "marker", "c" })
  in_line(BELOW)
  -- The note deleted: the blank row stays, in a mark of its own.
  edit_old_b(nil)
  eq(child.lua("return _G.below('old', 2, 2)"), { "", "c" })
  eq(child.lua("return _G.below('new', 2, 2)"), { "marker", "c" })
  in_line(BELOW)
  -- The marker cleared: no blank row left.
  unmark()
  eq(child.lua("return _G.below('old', 2, 1)"), { "c" })
  in_line(BELOW)
end

T["owners"]["paired notes and a marker: both pads' rows after the note; clearing one keeps the other's"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '-', start_line = 2, text = 'four' })")
  mark_new_c()
  -- Old b: its note, the annotator's two blank rows and the marker's one.
  eq(child.lua("return _G.below('old', 2, 5)"), { "» four", "", "", "", "c" })
  eq(child.lua("return _G.below('new', 2, 5)"), { "» one", "two", "three", "marker", "c" })
  in_line(BELOW)
  -- The annotator draws again (its pad replaces only its own rows).
  child.lua("_G.v.annotator:render()")
  eq(child.lua("return _G.below('old', 2, 5)"), { "» four", "", "", "", "c" })
  in_line(BELOW)
  -- The marker cleared: the annotator's rows stay in the note.
  unmark()
  eq(child.lua("return _G.below('old', 2, 4)"), { "» four", "", "", "c" })
  eq(child.lua("return _G.below('new', 2, 4)"), { "» one", "two", "three", "c" })
  in_line(BELOW)
end

T["owners"]["edits of the file's own buffer: the marker's blank row moves with its line, once"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  -- A marker above old z (line 3): the gap below old y, paired with new Y's.
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    local old = _G.win("old")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(old), ns, 2, 0, {
      virt_lines = { { { "marker" } } },
      virt_lines_above = true,
    })
    _G.marker_pad = require("duet.review.pad").Pad.new(function(win, gap)
      return _G.v:across(win, gap)
    end, function(buf, row, blank, tag)
      return _G.v:fit(buf, row, blank, tag)
    end)
    _G.marker_pad:draw(ns, { old, _G.win("new") })
  ]])
  child.lua("_G.add({ side = '+', start_line = 2, text = 'on Y' })")
  eq(child.lua("return _G.below('new', 2, 3)"), { "» on Y", "", "z" })
  -- Two lines on top: Y is line 4, and the notes are drawn again.
  child.lua([[
    vim.api.nvim_set_current_win(_G.win('new'))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'n1', 'n2' })
    vim.cmd('doautocmd TextChanged')
    _G.v.annotator:render()
  ]])
  eq(child.lua("return _G.below('new', 4, 3)"), { "» on Y", "", "z" })
  -- None left at its old row (below n2, line 2 now).
  eq(child.lua("return _G.below('new', 2, 2)"), { "x", "Y" })
  -- Y deleted (its note hidden until undo): the blank row still shows; undo brings the note
  -- back with the row after it, once.
  child.lua([[
    vim.cmd('4delete')
    vim.cmd('doautocmd TextChanged')
  ]])
  -- Below x: the diff's filler line for the line removed, z, the blank row, w.
  local shown = child.lua("return _G.below('new', 3, 4)")
  eq({ vim.startswith(shown[1], "---"), shown[2], shown[3], shown[4] }, { true, "z", "", "w" })
  child.lua([[
    vim.cmd('undo')
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.below('new', 4, 3)"), { "» on Y", "", "z" })
  -- The note deleted: the blank row stays below Y.
  child.lua([[
    _G.v.store:delete(_G.v.store:list()[1].id)
    _G.v.annotator:render()
  ]])
  eq(child.lua("return _G.below('new', 4, 2)"), { "", "z" })
  -- The marker's pad cleared: no blank row left anywhere.
  child.lua("_G.marker_pad:clear()")
  eq(child.lua("return _G.below('new', 1, 4)"), { "n2", "x", "Y", "z" })
end

T["follow"] = MiniTest.new_set()

T["follow"]["a deleted annotation takes its pad; another file shown has its own"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'B' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 1 } })
  child.lua([[
    _G.v.store:delete(_G.v.store:list()[1].id)
    _G.v.annotator:render()
  ]])
  eq(child.lua("return _G.pads('old')"), {})
  in_line(BELOW)
  child.lua("_G.add({ side = '+', start_line = 2, text = 'B' })")
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  eq(child.lua("return _G.pads('old')"), {})
  child.lua("_G.add({ side = '+', start_line = 3, text = '3' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 1 } })
end

T["follow"]["a text wrapped again after a resize: the pad has its height"] = function()
  child.o.columns = 160
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = ('word '):rep(30) })")
  local before = child.lua("return _G.pads('old')")[1][2]
  child.lua("vim.api.nvim_win_set_width(_G.win('new'), 40)")
  -- The annotator's WinResized handler, which Neovim runs on its next redraw.
  h.wait(function()
    return child.lua("return _G.pads('old')")[1][2] > before
  end)
  local after = child.lua("return _G.pads('old')")[1][2]
  eq(after > before, true)
  -- The height of the text drawn.
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.win('new'))
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.v.annotator.ns, 0, -1, { details = true })) do
        if m[4].virt_lines then
          return #m[4].virt_lines
        end
      end
    ]]),
    after
  )
  in_line(BELOW)
end

T["follow"]["a resize that wraps the shorter note again: the note under its line, then the blank rows"] = function()
  child.o.columns = 160
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo\\nthree\\nfour\\nfive\\nsix' })")
  child.lua("_G.add({ side = '-', start_line = 2, text = ('word '):rep(12) })")
  local before = child.lua("return _G.pads('old')")[1][2]
  child.lua("vim.api.nvim_win_set_width(_G.win('old'), 30)")
  -- The annotator's WinResized handler, which Neovim runs on its next redraw: the note wraps
  -- to more rows, the pad takes fewer.
  h.wait(function()
    return child.lua("return _G.pads('old')")[1][2] < before
  end)
  local pad = child.lua("return _G.pads('old')")[1][2]
  local shown = child.lua("return _G.below('old', 2, 6)")
  eq(shown[1]:find("^» word") ~= nil, true)
  for i = 2, 6 - pad do
    eq(shown[i]:find("^word") ~= nil, true)
  end
  for i = 6 - pad + 1, 6 do
    eq(shown[i], "")
  end
  in_line(BELOW)
end

T["follow"]["edits of the file's own buffer: the pads move with the lines the sides pair"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  -- y is paired with Y: padded below Y.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  in_line({ { 3, 3 } })
  -- Two lines on top: below Y still, now line 4.
  child.lua([[
    vim.api.nvim_set_current_win(_G.win('new'))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'n1', 'n2' })
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
  -- Y deleted: y is removed, padded below the line before it.
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 3, 4, false, {})
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 3, 1 } })
  in_line({ { 3, 4 } })
end

T["follow"]["edits of the file's own buffer: paired notes still take the taller one's rows"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y\\nmore\\nand more' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'on Y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('old')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  -- Two lines on top: Y is line 4.
  child.lua([[
    vim.api.nvim_set_current_win(_G.win('new'))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'n1', 'n2' })
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 4, 2 } })
  eq(child.lua("return _G.pads('old')"), {})
  eq({ between("old", 2), between("new", 4) }, { 3, 3 })
  in_line({ { 3, 5 } })
end

T["follow"]["typed in Insert mode: the pads move once it ends"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  child.lua("vim.api.nvim_set_current_win(_G.win('new'))")
  child.type_keys("gg", "O", "n1", "<CR>", "n2", "<Esc>")
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
end

T["follow"]["the file read again while another window is current (:checktime): the pads move"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  child.lua("vim.api.nvim_set_current_win(_G.win('old'))")
  -- Its mtime changes with its size: a second later is not needed for :checktime to see it.
  h.write_file(root, "work.lua", "n1\nn2\nx\nY\nz\nw\n")
  child.lua("vim.o.autoread = true")
  child.cmd("checktime")
  eq(child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.win('new')), 0, -1, false)")[1], "n1")
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
end

T["follow"]["the pads show in the review's windows only, not in another window of the buffer"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 1, text = 'on x' })")
  eq(child.lua("return _G.pads('new')"), { { 1, 1 } })
  child.cmd("tabnew")
  child.cmd("edit work.lua")
  child.cmd("redraw")
  eq(child.lua("return vim.fn.screenpos(0, 2, 1).row - vim.fn.screenpos(0, 1, 1).row"), 1)
end

return T
