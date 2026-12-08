-- The renderer contract of the review view (issue #27), split from tests/test_review_ui.lua:
-- goto, the first change, location_at and hunk_end, a context file (#342) and the sign column
-- (#379), in a child Neovim on the fixture repository of tests/review_ui_helpers.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local RANGE = ui.RANGE

-- The fixture repository of the case running (see ui.new_set()).
local root

local T = ui.new_set(child, function(r)
  root = r
end)

---The short hash of `rev` in the fixture.
---@param rev string
---@return string
local function short(rev)
  return ui.short(root, rev)
end

T["goto"] = MiniTest.new_set()

T["goto"]["side"] = MiniTest.new_set({
  parametrize = {
    { "- goes to the old window", "-", 2, "old", 2 },
    { "+ goes to the new window", "+", 6, "new", 6 },
    { "context goes to the new window", " ", 7, "new", 7 },
    { "a line past the end is clamped", "+", 99, "new", 7 },
  },
})

T["goto"]["side"]["%s"] = function(_, side, line, window, want_line)
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua(
      [[
      local side, line = ...
      local r = _G.v.renderer
      assert(r["goto"](r, side, line))
      local wins = r:windows()
      local cur = vim.api.nvim_get_current_win()
      return { cur == wins.old and "old" or cur == wins.new and "new" or "?", vim.api.nvim_win_get_cursor(cur)[1] }
    ]],
      { side, line }
    ),
    { window, want_line }
  )
end

-- Each case opens a file, moves both diff windows' cursors to its last line, and shows it again
-- with `R` (mod.lua: the first change is b → B, line 2 on both sides; work.lua: y → Y).
T["first change"] = MiniTest.new_set()

T["first change"]["of"] = MiniTest.new_set({
  parametrize = {
    { "a scratch file", RANGE, 3, "mod.lua" },
    { "the file's own buffer on the new side", {}, 1, "work.lua" },
  },
})

T["first change"]["of"]["%s: both cursors go to it on open, and again after R"] = function(_, spec, index, path)
  child.lua("_G.open(...)", { spec })
  child.lua("_G.v:open_file(...)", { index })
  child.lua("_G.shown(...)", { path })
  local cursors = [[
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  eq(child.lua(cursors), { 2, 2 })
  child.lua([[
    local wins = _G.v.renderer:windows()
    for _, win in ipairs({ wins.old, wins.new }) do
      vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)), 0 })
    end
    _G.before = vim.api.nvim_win_get_buf(wins.old)
  ]])
  child.type_keys("R")
  child.lua([[
    _G.wait(function()
      return vim.api.nvim_win_get_buf(_G.v.renderer:windows().old) ~= _G.before and _G.v.shown ~= nil
    end)
  ]])
  eq(child.lua(cursors), { 2, 2 })
end

T["first change"]["of an added and a deleted file: both cursors on line 1"] = function()
  local repo = h.git_repo({
    { files = { ["gone.txt"] = "1\n2\n3\n" }, message = "initial" },
    { files = { ["gone.txt"] = false, ["new.txt"] = "x\ny\nz\n" }, message = "change" },
  })
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua("_G.open(...)", { RANGE })
  eq(child.lua("return vim.tbl_map(function(f) return f.status .. ' ' .. f.path end, _G.v.files)"), {
    "D gone.txt",
    "A new.txt",
  })
  local cursors = [[
    _G.v:open_file(...)
    _G.shown(({ "gone.txt", "new.txt" })[...])
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  local got = { child.lua(cursors, { 1 }), child.lua(cursors, { 2 }) }
  vim.fn.delete(repo, "rf")
  eq(got, { { 1, 1 }, { 1, 1 } })
end

T["first change split by linematch: both cursors on its first line (#367)"] = MiniTest.new_set({
  parametrize = {
    -- linematch pairs b with Z: the change's first hunk has no old line.
    { "lines of the new side first", "a\nb\nc\n", "a\nX\nY\nZ\nc\n" },
    -- linematch pairs bar2 with bar2x: the change's first hunk has no new line.
    { "lines of the old side first", "a\nfoo1\nbar2\nqqq\nc\n", "a\nbar2x\nc\n" },
  },
})

T["first change split by linematch: both cursors on its first line (#367)"]["%s"] = function(_, old, new)
  local repo = h.git_repo({
    { files = { ["f.txt"] = old }, message = "initial" },
    { files = { ["f.txt"] = new }, message = "change" },
  })
  child.lua("vim.cmd.cd(...)", { repo })
  child.o.diffopt = "internal,filler,closeoff,linematch:40"
  child.lua("_G.open(...)", { RANGE })
  local cursors = [[
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  local got = { child.lua(cursors) }
  -- Again with `R` in the old window, which then leads the windows' cursors.
  child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.old)
    vim.api.nvim_win_set_cursor(wins.old, { 3, 0 })
    _G.before = vim.api.nvim_win_get_buf(wins.old)
  ]])
  child.type_keys("R")
  child.lua([[
    _G.wait(function()
      return vim.api.nvim_win_get_buf(_G.v.renderer:windows().old) ~= _G.before and _G.v.shown ~= nil
    end)
  ]])
  got[2] = child.lua(cursors)
  vim.fn.delete(repo, "rf")
  eq(got, { { 2, 2 }, { 2, 2 } })
end

-- location_at and hunk_end: any row of either window, the cursor and the focus left alone.
T["location_at"] = MiniTest.new_set()

T["location_at"]["a row of either window, without moving the cursor"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      local function state()
        return {
          vim.api.nvim_get_current_win(),
          vim.api.nvim_win_get_cursor(wins.old),
          vim.api.nvim_win_get_cursor(wins.new),
          vim.api.nvim_win_call(wins.new, vim.fn.winsaveview),
        }
      end
      local before = state()
      local got = {
        r:location_at(wins.old, 2),
        r:location_at(wins.old, 6),
        r:location_at(wins.new, 1),
        r:location_at(wins.new, 6),
        r:location_at(wins.new, 99) or "none",
        r:location_at(_G.v:panel_window(), 2) or "none",
      }
      got[#got + 1] = vim.deep_equal(before, state())
      return got
    ]]),
    {
      { side = "-", line = 2 },
      { side = " ", line = 7 },
      { side = " ", line = 1 },
      { side = "+", line = 6 },
      "none",
      "none",
      true,
    }
  )
end

T["location_at"]["an added file's old side has no lines"] = function()
  child.lua("_G.open(...)", { RANGE })
  eq(child.lua("return _G.shown('add.txt')"), "add.txt")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      return { r:location_at(wins.old, 1) or "none", r:location_at(wins.new, 1) }
    ]]),
    { "none", { side = "+", line = 1 } }
  )
end

T["location_at"]["hunk_end gives the last line of a change, in the side's numbering"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      return { r:hunk_end("+", 2), r:hunk_end("-", 2), r:hunk_end("+", 6), r:hunk_end("+", 3) or "none" }
    ]]),
    { 2, 2, 6, "none" }
  )
end

-- work.lua is unchanged between HEAD~1 and HEAD: a context file (#342), listed last.
T["location_at"]["a context file: one read-only pane, every line +; the next file of the diff has two"] = function()
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD", context = { "work.lua" } } })
  child.lua("_G.v:open_file(5)")
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local state = [[
    local r = _G.v.renderer
    local wins = r:windows()
    local got = { old = wins.old ~= nil, count = #vim.api.nvim_tabpage_list_wins(0), tab = _G.wins() }
    if wins.old then
      return got
    end
    got.at = { r:location_at(wins.new, 2), r:location_at(wins.new, 4) or "none", r:hunk_end("+", 2) or "none" }
    assert(r["goto"](r, "-", 3))
    got.cursor = { vim.api.nvim_get_current_win() == wins.new, r:cursor_location() }
    return got
  ]]
  local got = child.lua(state)
  eq({ got.old, got.count, got.tab[2] }, {
    false,
    2,
    { name = ("duet://review/%s/work.lua"):format(short("HEAD")), filetype = "lua", diff = false, modifiable = false },
  })
  eq(got.at, { { side = "+", line = 2 }, "none", "none" })
  eq(got.cursor, { true, { side = "+", line = 3 } })
  -- An open of a file of the diff that fails leaves the context file alone in its pane.
  eq(
    child.lua([[
      local r = _G.v.renderer
      r.show = function()
        error("boom")
      end
      local ok = r:open({ path = "mod.lua", status = "M", added = 1, removed = 1 }, { "a" }, { "b" }, {
        old_label = "old",
        new_label = "new",
      })
      r.show = nil
      return { ok or false, r:windows().old ~= nil, #vim.api.nvim_tabpage_list_wins(0) }
    ]]),
    { false, false, 2 }
  )
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  got = child.lua(state)
  eq({ got.old, got.count, got.tab[2].name, got.tab[3].name }, {
    true,
    3,
    ("duet://review/%s/mod.lua"):format(short("HEAD~1")),
    ("duet://review/%s/mod.lua"):format(short("HEAD")),
  })
end

-- review.collapse_empty_side (#429): an added file is shown in the new window alone, a deleted
-- one in the old window alone, every line colored; a modified file has two panes again.
T["one pane"] = MiniTest.new_set()

-- gone.txt (D), mod.txt (M), new.txt (A), in review order.
local ONE_SIDE = {
  { files = { ["gone.txt"] = "1\n2\n3\n", ["mod.txt"] = "a\nb\n" }, message = "initial" },
  { files = { ["gone.txt"] = false, ["mod.txt"] = "a\nB\n", ["new.txt"] = "x\ny\nz\nw\n" }, message = "change" },
}

-- In the child: `_G.pane()` is the state of the file shown: its windows, the tab's window count,
-- the colored lines of each diff window's buffer (`line`: a line highlight), and for a file
-- shown alone where its rows are.
local PANE = [[
  _G.colored = function(buf)
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
      local group = m[4].line_hl_group or m[4].hl_group
      if type(group) == "string" and group:find("^DuetReviewFile") then
        out[#out + 1] = { group = group, from = m[2], to = m[4].end_row, line = m[4].line_hl_group ~= nil }
      end
    end
    return out
  end
  _G.pane = function()
    local r = _G.v.renderer
    local wins = r:windows()
    local got = { old = wins.old ~= nil, new = wins.new ~= nil, count = #vim.api.nvim_tabpage_list_wins(0), colored = {} }
    for side, win in pairs(wins) do
      got.colored[side] = _G.colored(vim.api.nvim_win_get_buf(win))
    end
    if wins.old and wins.new then
      return got
    end
    local win = wins.old or wins.new
    local n = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
    got.lines = n
    got.at = { r:location_at(win, 1), r:location_at(win, n), r:location_at(win, n + 1) or "none" }
    -- Its side is one change, to its last line (a "hunk" annotation as with two panes); the
    -- other side has none.
    local other = got.at[1].side == "-" and "+" or "-"
    got.hunk_end = { r:hunk_end(got.at[1].side, 2) or "none", r:hunk_end(other, 1) or "none" }
    got.across = r:across(win, 1) or "none"
    -- goto with the other side goes to the one pane too.
    assert(r["goto"](r, got.at[1].side == "-" and "+" or "-", 2))
    got.cursor = { vim.api.nvim_get_current_win() == win, r:cursor_location() }
    return got
  end
]]

T["one pane"]["an added and a deleted file: one colored pane, every line on its side; a modified file has two"] = function()
  local repo = h.git_repo(ONE_SIDE)
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua(PANE)
  child.lua("_G.collapse(true)")
  child.lua("_G.open(...)", { RANGE })
  local got = { deleted = child.lua("_G.shown('gone.txt'); return _G.pane()") }
  child.lua("_G.v:open_file(2)")
  got.modified = child.lua("_G.shown('mod.txt'); return _G.pane()")
  child.lua("_G.v:open_file(3)")
  got.added = child.lua("_G.shown('new.txt'); return _G.pane()")
  got.links = child.lua([[return {
    vim.api.nvim_get_hl(0, { name = "DuetReviewFileAdded" }).link,
    vim.api.nvim_get_hl(0, { name = "DuetReviewFileDeleted" }).link,
  }]])
  child.lua("_G.v:open_file(1)")
  got.again = child.lua("_G.shown('gone.txt'); return _G.pane()")
  vim.fn.delete(repo, "rf")
  local deleted = {
    old = true,
    new = false,
    count = 2,
    colored = { old = { { group = "DuetReviewFileDeleted", from = 0, to = 3, line = true } } },
    lines = 3,
    at = { { side = "-", line = 1 }, { side = "-", line = 3 }, "none" },
    hunk_end = { 3, "none" },
    across = "none",
    cursor = { true, { side = "-", line = 2 } },
  }
  eq(got.deleted, deleted)
  eq(got.modified, { old = true, new = true, count = 3, colored = { old = {}, new = {} } })
  eq(got.added, {
    old = false,
    new = true,
    count = 2,
    colored = { new = { { group = "DuetReviewFileAdded", from = 0, to = 4, line = true } } },
    lines = 4,
    at = { { side = "+", line = 1 }, { side = "+", line = 4 }, "none" },
    hunk_end = { 4, "none" },
    across = "none",
    cursor = { true, { side = "+", line = 2 } },
  })
  eq(got.links, { "DiffAdd", "DiffDelete" })
  eq(got.again, deleted)
end

-- #531: an inlay hint, inline virtual text whose highlight has no background, on a line of a file
-- shown alone has the band's background, as on a DiffAdd line in diff mode; one whose highlight
-- has a background keeps it. A range highlight over the lines left a hole there.
T["one pane"]["inline virtual text without a background of its own has the band's (#531)"] = function()
  local repo = h.git_repo(ONE_SIDE)
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua("_G.collapse(true)")
  -- Backgrounds of their own: the default DiffDelete has none.
  child.lua([[
    vim.api.nvim_set_hl(0, "DuetReviewFileAdded", { bg = "#004400" })
    vim.api.nvim_set_hl(0, "DuetReviewFileDeleted", { bg = "#440000" })
  ]])
  child.lua("_G.open(...)", { RANGE })
  -- In the child: `_G.hint()` puts an inline virtual text at the end of line 1 (no background)
  -- and of line 2 (a background of its own) of the file shown alone, with the cursor on the last
  -- line, away from 'cursorline'; `_G.cells()` reads the backgrounds of their first cells and of
  -- line 1's text, once the screen's highlights have settled (a later turn of the loop).
  child.lua([[
    vim.api.nvim_set_hl(0, "TestHint", { fg = "#888888" })
    vim.api.nvim_set_hl(0, "TestHintBg", { fg = "#888888", bg = "#330000" })
    local ns = vim.api.nvim_create_namespace("test.hints")
    local function shown()
      local wins = _G.v.renderer:windows()
      local win = assert(wins.old or wins.new)
      return win, vim.api.nvim_win_get_buf(win)
    end
    _G.hint = function()
      local win, buf = shown()
      for row, hl in ipairs({ "TestHint", "TestHintBg" }) do
        local col = #vim.api.nvim_buf_get_lines(buf, row - 1, row, true)[1]
        vim.api.nvim_buf_set_extmark(buf, ns, row - 1, col, { virt_text = { { "::", hl } }, virt_text_pos = "inline" })
      end
      vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
      vim.cmd("redraw!")
    end
    _G.cells = function()
      local win, buf = shown()
      local function bg(lnum, offset)
        local pos = vim.fn.screenpos(win, lnum, 1)
        return vim.api.nvim__inspect_cell(1, pos.row - 1, pos.col - 1 + offset)[2].background
      end
      -- Read once the cells show the hint's own background: the screen has settled.
      local got
      _G.wait(function()
        vim.cmd("redraw!")
        got = { text = bg(1, 0), hint = bg(1, 1), own = bg(2, 1) }
        return got.own == 0x330000
      end)
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      return got
    end
  ]])
  child.lua("_G.shown('gone.txt'); _G.hint()")
  local got = { deleted = child.lua("return _G.cells()") }
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('new.txt'); _G.hint()")
  got.added = child.lua("return _G.cells()")
  vim.fn.delete(repo, "rf")
  eq(got, {
    deleted = { text = 0x440000, hint = 0x440000, own = 0x330000 },
    added = { text = 0x004400, hint = 0x004400, own = 0x330000 },
  })
end

T["one pane"]["an open that fails leaves the file shown alone in its pane, colored"] = function()
  local repo = h.git_repo(ONE_SIDE)
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua(PANE)
  child.lua("_G.collapse(true)")
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.shown('gone.txt')")
  -- In the child: open `path` with the step `step` of the renderer failing; the windows after.
  child.lua([[
    _G.fail = function(step, file)
      local r = _G.v.renderer
      r[step] = function()
        error("boom")
      end
      local ok = r:open(file, { "a" }, { "b" }, { old_label = "old", new_label = "new" })
      r[step] = nil
      local wins = r:windows()
      local win = wins.old or wins.new
      return {
        ok = ok or false,
        old = wins.old ~= nil,
        new = wins.new ~= nil,
        count = #vim.api.nvim_tabpage_list_wins(0),
        colored = #_G.colored(vim.api.nvim_win_get_buf(win)),
        lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false),
      }
    end
  ]])
  local modified = { path = "mod.txt", status = "M", added = 1, removed = 1 }
  local added = { path = "new.txt", status = "A", added = 1, removed = 0 }
  local got = {
    child.lua("return _G.fail('show', ...)", { modified }),
    child.lua("return _G.fail('show_alone', ...)", { added }),
  }
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('new.txt')")
  got[3] = child.lua("return _G.fail('show', ...)", { modified })
  vim.fn.delete(repo, "rf")
  local gone = { ok = false, old = true, new = false, count = 2, colored = 1, lines = { "1", "2", "3" } }
  eq(got, {
    gone,
    gone,
    { ok = false, old = false, new = true, count = 2, colored = 1, lines = { "x", "y", "z", "w" } },
  })
end

T["one pane"]["collapse_empty_side off: an added and a deleted file have two panes, not colored"] = function()
  local repo = h.git_repo(ONE_SIDE)
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua(PANE)
  child.lua("_G.open(...)", { RANGE })
  local got = { child.lua("_G.shown('gone.txt'); return _G.pane()") }
  child.lua("_G.v:open_file(3)")
  got[2] = child.lua("_G.shown('new.txt'); return _G.pane()")
  vim.fn.delete(repo, "rf")
  local two = { old = true, new = true, count = 3, colored = { old = {}, new = {} } }
  eq(got, { two, two })
end

-- An added file of the worktree is its own buffer, editable: the coloring grows with the lines
-- typed into it, and goes with the buffer once it leaves the review.
T["one pane"]["an added worktree file: its own buffer, editable; typed lines colored; none once it leaves"] = function()
  h.write_file(root, "fresh.txt", "1\n2\n3\n")
  child.lua(PANE)
  child.lua("_G.collapse(true)")
  child.lua("_G.open({ untracked = true })")
  eq(child.lua("return _G.shown('fresh.txt')"), "fresh.txt")
  local got = child.lua([[
    local win = _G.v.renderer:windows().new
    local buf = vim.api.nvim_win_get_buf(win)
    _G.buf = buf
    return {
      real = vim.api.nvim_buf_get_name(buf) == _G.root .. "/fresh.txt",
      modifiable = vim.bo[buf].modifiable,
      old = _G.v.renderer:windows().old ~= nil,
      colored = _G.colored(buf),
    }
  ]])
  eq(got, {
    real = true,
    modifiable = true,
    old = false,
    colored = { { group = "DuetReviewFileAdded", from = 0, to = 3, line = true } },
  })
  -- Only in the review's window: not in another window that shows the file's own buffer.
  local scoped = child.lua([[
    if not vim.api.nvim__ns_get then
      return true
    end
    vim.cmd("tabnew " .. vim.fn.fnameescape(_G.root .. "/fresh.txt"))
    local other = vim.api.nvim_get_current_win()
    vim.cmd("tabprevious")
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(_G.buf, -1, 0, -1, { details = true })) do
      if m[4].line_hl_group == "DuetReviewFileAdded" then
        local wins = vim.api.nvim__ns_get(m[4].ns_id).wins
        return vim.deep_equal(wins, { _G.v.renderer:windows().new }) and not vim.tbl_contains(wins, other)
      end
    end
    return false
  ]])
  eq(scoped, true)
  -- A line after the last one, and one in the middle.
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.type_keys("G", "o", "four", "<Esc>", "gg", "o", "mid", "<Esc>")
  eq(child.lua("return vim.api.nvim_buf_get_lines(_G.buf, 0, -1, false)"), { "1", "mid", "2", "3", "four" })
  eq(child.lua("return _G.colored(_G.buf)"), { { group = "DuetReviewFileAdded", from = 0, to = 5, line = true } })
  eq(child.lua("return _G.v.renderer:location_at(_G.v.renderer:windows().new, 5)"), { side = "+", line = 5 })
  -- Changed on disk and read again (the agent edited it): the read lines are colored too.
  h.write_file(root, "fresh.txt", "1\n2\n3\n4\n5\n6\n")
  child.lua("vim.api.nvim_buf_call(_G.buf, function() vim.cmd('edit!') end)")
  child.lua([[_G.wait(function()
    local marks = _G.colored(_G.buf)
    return #marks == 1 and marks[1].to == 6
  end)]])
  eq(child.lua("return _G.colored(_G.buf)"), { { group = "DuetReviewFileAdded", from = 0, to = 6, line = true } })
  -- The next file: the buffer leaves the review, without its coloring.
  child.lua("_G.v:open_file(2)")
  child.lua("_G.shown('work.lua')")
  eq(child.lua("return _G.colored(_G.buf)"), {})
  -- Shown again, then the review closed.
  child.lua("_G.v:open_file(1)")
  child.lua("_G.shown('fresh.txt')")
  eq(#child.lua("return _G.colored(_G.buf)"), 1)
  child.lua("_G.v:close()")
  eq(child.lua("return { vim.api.nvim_buf_is_loaded(_G.buf), _G.colored(_G.buf) }"), { true, {} })
end

-- Which files are shown alone, and on which side.
T["alone"] = function()
  eq(
    child.lua([[
      local alone = require("duet.review.render.native").alone
      local out = {}
      for _, case in ipairs({
        { { path = "a", status = "A" }, true },
        { { path = "a", status = "A" }, false },
        { { path = "d", status = "D" }, true },
        { { path = "d", status = "D" }, false },
        { { path = "m", status = "M" }, true },
        { { path = "r", status = "R", old_path = "q" }, true },
        { { path = "c", status = "M", context = true }, false },
      }) do
        out[#out + 1] = alone(case[1], case[2]) or "two"
      end
      return out
    ]]),
    {
      { side = "+", kind = "added" },
      "two",
      { side = "-", kind = "deleted" },
      "two",
      "two",
      "two",
      { side = "+", kind = "context" },
    }
  )
end

-- With an `auto` 'signcolumn', a sign on one side only would move its text sideways: both diff
-- windows get the widest sign column the value allows while they show a file, and their own
-- value back once the file leaves them (#379). An explicit value is left alone.
T["signcolumn"] = MiniTest.new_set()

T["signcolumn"]["of both diff windows"] = MiniTest.new_set({
  parametrize = {
    { "auto", "yes:1" },
    { "auto:2", "yes:2" },
    { "auto:1-3", "yes:3" },
    { "no", "no" },
    { "yes:2", "yes:2" },
    { "number", "number" },
  },
})

T["signcolumn"]["of both diff windows"]["the widest an auto value allows; its own value back once the file leaves"] = function(
  own,
  want
)
  child.lua("vim.o.signcolumn = ...", { own })
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD", context = { "work.lua" } } })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  -- A sign on the new side only.
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local ns = vim.api.nvim_create_namespace("test.signcolumn")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(wins.new), ns, 0, 0, { sign_text = "S" })
    vim.cmd("redraw")
    return {
      old = vim.wo[wins.old].signcolumn,
      new = vim.wo[wins.new].signcolumn,
      textoff = vim.fn.getwininfo(wins.old)[1].textoff == vim.fn.getwininfo(wins.new)[1].textoff,
    }
  ]])
  -- `number` without 'number' shows signs as `auto` does: an explicit choice, left alone.
  eq(got, { old = want, new = want, textoff = own ~= "number" or got.textoff })
  -- A context file, shown alone: its window is no diff side.
  child.lua("_G.v:open_file(5)")
  child.lua("_G.shown('work.lua')")
  eq(child.lua("return vim.wo[_G.v.renderer:windows().new].signcolumn"), own)
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(child.lua("return vim.wo[_G.v.renderer:windows().old].signcolumn"), want)
  -- The review closing.
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      assert(r:close())
      return { vim.wo[wins.old].signcolumn, vim.wo[wins.new].signcolumn }
    ]]),
    { own, own }
  )
end

-- The file's own buffer keeps the options of the windows it leaves, and gives them to a window
-- that shows it later: a review closed with `q` (its tab closed with the fixed value), or a
-- window that shows the file while the review does, must not get the review's `yes:1` (#379).
T["signcolumn"]["the file's own buffer: no fixed value in other windows, during or after"] = function()
  child.lua("vim.o.signcolumn = 'auto'")
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    local out = { real = vim.api.nvim_buf_get_name(buf) == _G.root .. "/work.lua", review = vim.wo[wins.new].signcolumn }
    -- Another tab shows the file while the review does.
    vim.cmd("tabnew")
    vim.api.nvim_win_set_buf(0, buf)
    out.during = vim.wo.signcolumn
    vim.cmd("tabclose")
    -- The review closed with q, then the file in a new window.
    _G.v:close()
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    out.after = vim.wo.signcolumn
    return out
  ]])
  eq(got, { real = true, review = "yes:1", during = "auto", after = "auto" })
end

-- Each diff window names the file it shows and its side in a 'winbar' (#528).
T["winbar"] = MiniTest.new_set()

-- The text of M.winbar(): the path up to its last segment and the label in DuetReviewWinbarPath,
-- the file name in DuetReviewWinbarName, `%<` before the path, `%` escaped.
T["winbar"]["text"] = MiniTest.new_set({
  parametrize = {
    {
      "a nested path",
      "lua/a/b.lua",
      "1a2b3c4",
      "%#DuetReviewWinbarPath#%<lua/a/%#DuetReviewWinbarName#b.lua%#DuetReviewWinbarPath# · 1a2b3c4%*",
    },
    {
      "a path in the root",
      "mod.lua",
      "worktree",
      "%#DuetReviewWinbarPath#%<%#DuetReviewWinbarName#mod.lua%#DuetReviewWinbarPath# · worktree%*",
    },
    {
      "a % in the path",
      "50%/x%y.txt",
      "index",
      "%#DuetReviewWinbarPath#%<50%%/%#DuetReviewWinbarName#x%%y.txt%#DuetReviewWinbarPath# · index%*",
    },
    {
      "a % in the label",
      "a/b",
      "100%",
      "%#DuetReviewWinbarPath#%<a/%#DuetReviewWinbarName#b%#DuetReviewWinbarPath# · 100%%%*",
    },
  },
})

T["winbar"]["text"]["%s"] = function(_, path, label, want)
  eq(child.lua("return require('duet.review.render.native').winbar(...)", { path, label }), want)
end

-- In the child: `_G.bars()` is the 'winbar' of each diff window open, `_G.bar(path, label)` the
-- one M.winbar() gives.
local BARS = [[
  _G.bar = function(path, label)
    return require("duet.review.render.native").winbar(path, label)
  end
  _G.bars = function()
    local out = {}
    for side, win in pairs(_G.v.renderer:windows()) do
      out[side] = vim.wo[win].winbar
    end
    return out
  end
]]

T["winbar"]["names the file and side of each window; follows the file shown; own value back on close"] = function()
  child.lua(BARS)
  child.o.winbar = "GLOBAL"
  child.lua("_G.collapse(true)")
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD", context = { "work.lua" } } })
  local old, new = short("HEAD~1"), short("HEAD")
  local function bar(path, label)
    return child.lua("return _G.bar(...)", { path, label })
  end
  -- add.txt, added: alone in the new window.
  eq(child.lua("return _G.shown('add.txt')"), "add.txt")
  eq(child.lua("return _G.bars()"), { new = bar("add.txt", new) })
  -- del.txt, deleted: alone in the old window.
  child.lua("_G.v:open_file(2)")
  child.lua("_G.shown('del.txt')")
  eq(child.lua("return _G.bars()"), { old = bar("del.txt", old) })
  -- mod.lua: both windows.
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(child.lua("return _G.bars()"), { old = bar("mod.lua", old), new = bar("mod.lua", new) })
  -- A renamed file: the old path in the old window.
  child.lua("_G.v:open_file(4)")
  child.lua("_G.shown('ren_new.txt')")
  eq(child.lua("return _G.bars()"), { old = bar("ren_old.txt", old), new = bar("ren_new.txt", new) })
  -- A context file: alone, `context`.
  child.lua("_G.v:open_file(5)")
  child.lua("_G.shown('work.lua')")
  eq(child.lua("return _G.bars()"), { new = bar("work.lua", "context") })
  -- An open that fails keeps the winbar of the file still shown.
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      r.show = function()
        error("boom")
      end
      local ok = r:open({ path = "x/y.lua", status = "M", added = 1, removed = 1 }, { "a" }, { "b" }, {
        old_label = "o",
        new_label = "n",
      })
      r.show = nil
      return { ok or false, _G.bars() }
    ]]),
    { false, { old = bar("mod.lua", old), new = bar("mod.lua", new) } }
  )
  -- The review closing: the windows' own value (the global one) back.
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      assert(r:close())
      return {
        vim.api.nvim_get_option_value("winbar", { scope = "local", win = wins.old }),
        vim.wo[wins.old].winbar,
        vim.wo[wins.new].winbar,
      }
    ]]),
    { "", "GLOBAL", "GLOBAL" }
  )
end

T["winbar"]["its highlights: linked by default, still after :colorscheme"] = function()
  child.lua(BARS)
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local function links()
    return child.lua([[
      return {
        vim.api.nvim_get_hl(0, { name = "DuetReviewWinbarName" }).link,
        vim.api.nvim_get_hl(0, { name = "DuetReviewWinbarPath" }).link,
      }
    ]])
  end
  eq(links(), { "Title", "Comment" })
  -- The same file stays shown, so no open() defines them again: a default link survives.
  child.cmd("colorscheme default")
  eq(links(), { "Title", "Comment" })
end

-- The file's own buffer keeps the options of the windows it leaves (see the signcolumn case): a
-- window that shows it while the review does, or after, gets no review winbar.
T["winbar"]["the file's own buffer: its winbar in the review only, none in other windows, during or after"] = function()
  child.lua(BARS)
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    local out = {
      real = vim.api.nvim_buf_get_name(buf) == _G.root .. "/work.lua",
      review = vim.wo[wins.new].winbar == _G.bar("work.lua", "worktree"),
    }
    vim.cmd("tabnew")
    vim.api.nvim_win_set_buf(0, buf)
    out.during = vim.wo.winbar
    vim.cmd("tabclose")
    -- The review's tab closed (its windows with it), then the file in a new window.
    local tab = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabclose")
    out.closed = not vim.api.nvim_tabpage_is_valid(tab)
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    out.after = vim.wo.winbar
    return out
  ]])
  eq(got, { real = true, review = true, during = "", closed = true, after = "" })
end

-- The file's own buffer left from a diff window (`:edit`) saves the review's winbar with the
-- window's other options, 'diff' among them: back in that window (`:buffer`, <C-o>) it is the
-- review's again, and Neovim gives no other window a closed diff window's options, so after the
-- review the file's buffer brings none.
T["winbar"]["the file's own buffer left from a diff window: its winbar back there, none after"] = function()
  child.lua(BARS)
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local got = child.lua([[
    local win = _G.v.renderer:windows().new
    local buf = vim.api.nvim_win_get_buf(win)
    local review = _G.bar("work.lua", "worktree")
    local function own(w)
      local value = vim.api.nvim_get_option_value("winbar", { scope = "local", win = w })
      return value == review and "review" or value
    end
    vim.api.nvim_set_current_win(win)
    vim.cmd("edit mod.lua")
    local out = { away = own(win) }
    vim.cmd("buffer " .. buf)
    out.back = own(win)
    vim.cmd("edit mod.lua")
    _G.v:close()
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    out.after = own(0)
    return out
  ]])
  eq(got, { away = "", back = "review", after = "" })
end

-- A window split from a diff window copies its window options, the review's winbar with them
-- (`:split`, `:tab split`): it gets the diff window's own value, so a window that outlives the
-- review (another tab) never shows it.
T["winbar"]["a window split from a diff window: its own winbar, during and after"] = function()
  child.lua(BARS)
  child.o.winbar = "GLOBAL"
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local want = { old = _G.bar("work.lua", vim.wo[wins.old].winbar:match("· (%w+)")), new = _G.bar("work.lua", "worktree") }
    local function own(win)
      return vim.api.nvim_get_option_value("winbar", { scope = "local", win = win })
    end
    local out = { splits = {} }
    for _, cmd in ipairs({ { "new", "split" }, { "old", "vsplit" }, { "new", "tab split" } }) do
      local side, split = cmd[1], cmd[2]
      vim.api.nvim_set_current_win(wins[side])
      vim.cmd(split)
      local win = vim.api.nvim_get_current_win()
      out.splits[#out.splits + 1] = { side, split, own(win) }
      out.tabbed = win
    end
    out.review = { own(wins.old) == want.old, own(wins.new) == want.new }
    _G.v:close()
    out.after = { vim.api.nvim_win_is_valid(out.tabbed), own(out.tabbed), vim.wo[out.tabbed].winbar }
    out.tabbed = nil
    return out
  ]])
  eq(got, {
    splits = { { "new", "split", "" }, { "old", "vsplit", "" }, { "new", "tab split", "" } },
    review = { true, true },
    after = { true, "", "GLOBAL" },
  })
end

-- A window narrower than the path: the path is cut at its start, the file name and the side stay.
T["winbar"]["a narrow window: the path cut at its start"] = function()
  child.lua(BARS)
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD" } })
  child.lua("_G.v:open_file(4)")
  child.lua("_G.shown('ren_new.txt')")
  local got = child.lua([[
    local win = _G.v.renderer:windows().new
    local text = _G.bar("some/very/long/directory/path/ren_new.txt", "worktree")
    vim.api.nvim_set_option_value("winbar", text, { scope = "local", win = win })
    vim.api.nvim_win_set_width(win, 30)
    return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  ]])
  eq(got, "<y/path/ren_new.txt · worktree")
end

-- The table of fixed_signcolumn(), the value a diff window gets.
T["fixed_signcolumn"] = function()
  eq(
    child.lua([[
      local f = require("duet.review.render.native").fixed_signcolumn
      local out = {}
      for _, v in ipairs({ "auto", "auto:1", "auto:9", "auto:2-4", "auto:1-9", "yes", "yes:3", "no", "number" }) do
        out[#out + 1] = f(v) or "keep"
      end
      return out
    ]]),
    { "yes:1", "yes:1", "yes:9", "yes:4", "yes:9", "keep", "keep", "keep", "keep" }
  )
end

return T
