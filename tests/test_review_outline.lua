-- Integration tests of an owner's outline in the review view (issue #338), duet.review.ui and
-- duet.review.panel, in a child Neovim on a fixture repository: the panel draws the owner's
-- entries in place of the files, `<CR>` on one shows its file at its line, set_current() and
-- set_outline() change them, selecting an entry whose file is not shown reads it once (#521),
-- and set_description() draws a new description in the panel or,
-- without one, in the header, its markdown drawn when asked (an explanation's, #576).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Commit 1: a.lua (a b c), b.lua (l1 … l10). Commit 2 (HEAD): b becomes B in a.lua, l8 becomes
-- L8 in b.lua. So `HEAD~1 HEAD` lists a.lua and b.lua, each `M +1 -1`.
local function fixture()
  local lines = {}
  for i = 1, 10 do
    lines[i] = "l" .. i
  end
  local before = table.concat(lines, "\n") .. "\n"
  return h.git_repo({
    { files = { ["a.lua"] = "a\nb\nc\n", ["b.lua"] = before }, message = "initial" },
    { files = { ["a.lua"] = "a\nB\nc\n", ["b.lua"] = (before:gsub("l8", "L8")) }, message = "change" },
  })
end

-- In the child: `_G.open(opts)` opens a review of `HEAD~1 HEAD` in `_G.v` with `opts` and
-- waits for its first file; `_G.outline()` is an outline of an entry in a.lua and one at line 3
-- of b.lua (not its change, line 8, where the diff opens), whose on_select records its calls in
-- `_G.selected`.
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  _G.ui = require("duet.review.ui")
  _G.spec = { base = "HEAD~1", against = "HEAD" }
  local source = require("duet.review.source")
  _G.source = function()
    return assert(source.wait(function(cb)
      source.resolve(_G.spec, cb)
    end))
  end
  _G.selected = {}
  _G.outline = function()
    return {
      entries = {
        { label = "intro", file = "a.lua" },
        { label = "step", file = "b.lua", line = 3, indent = 1, marks = "•" },
      },
      current = 1,
      on_select = function(index)
        table.insert(_G.selected, index)
      end,
    }
  end
  _G.open = function(opts)
    _G.v = assert(_G.open_view(_G.source(), vim.tbl_extend("force", { spec = _G.spec }, opts or {})))
    assert(_G.wait(function()
      return _G.v.shown ~= nil and _G.v:status().label ~= "loading…"
    end), "no file shown")
  end
  _G.panel_lines = function()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.v:panel_window()), 0, -1, false)
  end
  _G.panel_cursor = function()
    return vim.api.nvim_win_get_cursor(_G.v:panel_window())[1]
  end
  -- `<CR>` on row `row` of the panel.
  _G.enter = function(row)
    vim.api.nvim_set_current_win(_G.v:panel_window())
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    vim.api.nvim_input("<CR>")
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

local LABEL = "HEAD~1..HEAD (1 commit)"

T["outline"] = MiniTest.new_set()

T["outline"]["the panel draws the owner's entries: marks padded, the indent, > on the current one"] = function()
  child.lua("_G.open({ outline = _G.outline() })")
  eq(child.lua("return _G.panel_lines()"), { LABEL, "? help", ">  intro", " •   step" })
  eq(child.lua("return _G.panel_cursor()"), 3)
end

T["outline"]["<CR> on an entry shows its file at its line and makes it current"] = function()
  child.lua("_G.open({ outline = _G.outline() })")
  child.lua("_G.enter(4)")
  child.lua([[assert(_G.wait(function()
    local win = _G.v.renderer:windows().new
    return _G.v.shown == "b.lua"
      and vim.api.nvim_get_current_win() == win
      and vim.api.nvim_win_get_cursor(win)[1] == 3
  end), "b.lua not shown at line 3")]])
  eq(
    child.lua([[
    local win = _G.v.renderer:windows().new
    return {
      shown = _G.v.shown,
      focus = vim.api.nvim_get_current_win() == win,
      line = vim.api.nvim_win_get_cursor(win)[1],
      text = vim.api.nvim_get_current_line(),
      panel = _G.panel_lines(),
      selected = _G.selected,
    }
  ]]),
    {
      shown = "b.lua",
      focus = true,
      line = 3,
      text = "l3",
      panel = { LABEL, "? help", "   intro", ">•   step" },
      selected = { 2 },
    }
  )
end

T["outline"]["<CR> on the shown file's entry goes to its line at once"] = function()
  child.lua("_G.open({ outline = _G.outline() })")
  child.lua("_G.v:open_file(2)")
  child.lua([[assert(_G.wait(function() return _G.v.shown == "b.lua" end), "b.lua not shown")]])
  child.lua("_G.enter(4)")
  child.lua([[assert(_G.wait(function() return #_G.selected == 1 end), "not selected")]])
  eq(
    child.lua([[
    local win = _G.v.renderer:windows().new
    return { vim.api.nvim_get_current_win() == win, vim.api.nvim_win_get_cursor(win)[1] }
  ]]),
    { true, 3 }
  )
end

T["outline"]["<CR> on an entry of the old side goes to its line there"] = function()
  child.lua([[
    local outline = _G.outline()
    outline.entries[2].side = "-"
    outline.entries[2].line = 5
    _G.open({ outline = outline })
  ]])
  child.lua("_G.enter(4)")
  child.lua([[assert(_G.wait(function()
    local win = _G.v.renderer:windows().old
    return _G.v.shown == "b.lua"
      and vim.api.nvim_get_current_win() == win
      and vim.api.nvim_win_get_cursor(win)[1] == 5
  end), "b.lua not shown at line 5 of the old side")]])
  eq(child.lua("return vim.api.nvim_get_current_line()"), "l5")
end

T["outline"]["<CR> on an entry whose file is not in the review says so"] = function()
  child.lua([[
    local outline = _G.outline()
    outline.entries[2].file = "gone.lua"
    _G.open({ outline = outline })
  ]])
  child.lua("_G.enter(4)")
  child.lua("assert(_G.wait(function() return #_G.notes > 0 end), 'no notice')")
  eq(child.lua("return { _G.notes[#_G.notes].msg, _G.notes[#_G.notes].level, _G.selected, _G.v.shown }"), {
    "[duet] review: gone.lua is not in the review",
    vim.log.levels.ERROR,
    {},
    "a.lua",
  })
end

T["outline"]["<CR> on an entry before the files are listed makes it current; its file waits for them"] = function()
  child.lua([[
    local src = _G.source()
    -- The files never come.
    src.files = function() end
    _G.v = assert(_G.open_view(src, { spec = _G.spec, outline = _G.outline() }))
    assert(_G.wait(function() return _G.v:status().label ~= "loading…" end), "not described")
  ]])
  eq(child.lua("return _G.panel_lines()"), { LABEL, "? help", "loading files…", ">  intro", " •   step" })
  child.lua("_G.enter(5)")
  child.lua([[assert(_G.wait(function() return #_G.selected == 1 end), "not selected")]])
  -- Nothing to show yet, and nothing to warn of: the file is shown once the files are listed.
  eq(
    child.lua("return { _G.selected, _G.v.shown == nil, #_G.notes, _G.panel_lines()[5] }"),
    { { 2 }, true, 0, ">•   step" }
  )
end

-- In the child: `_G.open_counted(opts)` opens the review as `_G.open` does, on a source that
-- counts its reads per side and file in `_G.reads`; while `_G.hold` is set, a read waits in
-- `_G.held` until `_G.release()`, and a read of `_G.fail` fails. `_G.step_outline()` has a step
-- on b.lua without a line, whose on_select shows line 3 as an explanation's does, recording its
-- `done` in `_G.done`.
local COUNTED = [[
  _G.reads, _G.held, _G.done = { old = {}, new = {} }, {}, {}
  _G.open_counted = function(opts)
    local src = _G.source()
    for name, side in pairs({ old_lines = "old", new_lines = "new" }) do
      local read = src[name]
      src[name] = function(self, file, cb)
        _G.reads[side][file.path] = (_G.reads[side][file.path] or 0) + 1
        local function go()
          if file.path == _G.fail then
            return vim.schedule(function() cb(nil, "boom") end)
          end
          read(self, file, cb)
        end
        if _G.hold then
          table.insert(_G.held, go)
        else
          go()
        end
      end
    end
    _G.v = assert(_G.open_view(src, vim.tbl_extend("force", { spec = _G.spec }, opts or {})))
    assert(_G.wait(function() return _G.v.shown ~= nil end), "no file shown")
    _G.reads = { old = {}, new = {} }
  end
  _G.release = function()
    local held = _G.held
    _G.held, _G.hold = {}, nil
    for _, go in ipairs(held) do
      go()
    end
  end
  -- A recorder of a show()'s done.
  _G.recorder = function(name)
    return function(ok)
      table.insert(_G.done, { name, ok })
    end
  end
  _G.step_outline = function()
    return {
      entries = { { label = "intro", file = "a.lua" }, { label = "step", file = "b.lua" } },
      current = 1,
      on_select = function(index, opts)
        table.insert(_G.selected, index)
        _G.v:show("b.lua", "+", 3, _G.recorder("step"), { focus = opts.focus })
      end,
    }
  end
]]

T["reads"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua(COUNTED)
    end,
  },
})

T["reads"]["<CR> on a step whose file is not shown reads it once and goes to the step's line"] = function()
  child.lua("_G.open_counted({ outline = _G.step_outline() })")
  child.lua("_G.enter(4)")
  child.lua([[assert(_G.wait(function() return #_G.done == 1 end), "the step's show not done")]])
  eq(
    child.lua([[
    local win = _G.v.renderer:windows().new
    return {
      reads = _G.reads,
      done = _G.done,
      shown = _G.v.shown,
      focus = vim.api.nvim_get_current_win() == win,
      line = vim.api.nvim_win_get_cursor(win)[1],
    }
  ]]),
    {
      reads = { old = { ["b.lua"] = 1 }, new = { ["b.lua"] = 1 } },
      done = { { "step", true } },
      shown = "b.lua",
      focus = true,
      line = 3,
    }
  )
end

T["reads"]["a click on a step whose file is not shown reads it once; the focus stays in the panel"] = function()
  child.lua("_G.open_counted({ outline = _G.step_outline() })")
  child.lua([[
    local panel = _G.v:panel_window()
    vim.api.nvim_set_current_win(panel)
    local pos = vim.fn.screenpos(panel, 4, 3)
    vim.api.nvim_input_mouse("left", "press", "", 0, pos.row - 1, pos.col - 1)
    vim.api.nvim_input_mouse("left", "release", "", 0, pos.row - 1, pos.col - 1)
  ]])
  child.lua([[assert(_G.wait(function() return #_G.done == 1 end), "the step's show not done")]])
  eq(
    child.lua([[
    local win = _G.v.renderer:windows().new
    return {
      reads = _G.reads,
      done = _G.done,
      shown = _G.v.shown,
      panel = vim.api.nvim_get_current_win() == _G.v:panel_window(),
      line = vim.api.nvim_win_get_cursor(win)[1],
    }
  ]]),
    {
      reads = { old = { ["b.lua"] = 1 }, new = { ["b.lua"] = 1 } },
      done = { { "step", true } },
      shown = "b.lua",
      panel = true,
      line = 3,
    }
  )
end

T["reads"]["show() of the file being read joins its read; another file asked for later wins"] = function()
  child.lua("_G.open_counted()")
  child.lua([[
    _G.hold = true
    _G.v:show("b.lua", "+", 3, _G.recorder("b1"))
    _G.v:show("b.lua", "+", 5, _G.recorder("b2"))
  ]])
  eq(child.lua("return _G.reads"), { old = { ["b.lua"] = 1 }, new = { ["b.lua"] = 1 } })
  -- a.lua is shown, b.lua being read: a.lua is read again, and wins.
  child.lua([[_G.v:show("a.lua", "+", 2, _G.recorder("a"))]])
  child.lua("_G.release()")
  child.lua([[assert(_G.wait(function() return #_G.done == 1 end), "a.lua's show not done")]])
  h.settle(100)
  eq(child.lua("return { _G.reads, _G.done, _G.v.shown, vim.api.nvim_win_get_cursor(0)[1] }"), {
    { old = { ["a.lua"] = 1, ["b.lua"] = 1 }, new = { ["a.lua"] = 1, ["b.lua"] = 1 } },
    { { "a", true } },
    "a.lua",
    2,
  })
end

T["reads"]["a read that fails tells every show() waiting on it, and shows the error once"] = function()
  child.lua("_G.open_counted()")
  child.lua([[
    _G.hold, _G.fail = true, "b.lua"
    -- The first waiter throws: the second is still told.
    _G.v:show("b.lua", "+", 3, function(ok)
      _G.recorder("b1")(ok)
      error("b1 throws")
    end)
    _G.v:show("b.lua", "+", 5, _G.recorder("b2"))
    _G.release()
  ]])
  child.lua([[assert(_G.wait(function() return #_G.done == 2 end), "not every show done")]])
  h.settle(100)
  eq(
    child.lua([[
    local errors = vim.tbl_filter(function(n) return n.msg:find("boom", 1, true) ~= nil end, _G.notes)
    return { _G.done, #errors, errors[1] and errors[1].msg, _G.v.shown }
  ]]),
    { { { "b1", false }, { "b2", false } }, 1, "[duet] review: b.lua: boom", "a.lua" }
  )
end

T["files"] = MiniTest.new_set()

T["files"]["a reviewed file's row: status, +N and -M over the reviewed highlight"] = function()
  child.lua("_G.open()")
  child.lua("_G.v.reviewed['a.lua'] = true; _G.v:render()")
  eq(child.lua("return _G.panel_lines()[3]"), ">" .. h.glyph(0xEAB2) .. " M +1 -1 a.lua")
  eq(
    child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v:panel_window())
    local ns = vim.api.nvim_get_namespaces()["duet.review"]
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, { 2, 0 }, { 2, -1 }, { details = true })) do
      local d = m[4]
      out[#out + 1] = { m[3], d.end_row, d.end_col, d.hl_group, d.priority }
    end
    table.sort(out, function(a, b) return a[1] < b[1] end)
    return out
  ]]),
    {
      { 0, 3, 0, "DuetReviewReviewed", 100 },
      { 5, 2, 6, "DuetReviewModified", 110 },
      { 7, 2, 9, "DuetReviewAdded", 110 },
      { 10, 2, 12, "DuetReviewDeleted", 110 },
    }
  )
end

T["outline"]["set_current moves the > and the cursor; set_outline(nil) lists the files again"] = function()
  child.lua("_G.open({ outline = _G.outline() })")
  child.lua("_G.v:set_current(2)")
  eq(child.lua("return { _G.panel_lines(), _G.panel_cursor() }"), {
    { LABEL, "? help", "   intro", ">•   step" },
    4,
  })
  child.lua("_G.v:set_outline(nil)")
  eq(child.lua("return _G.panel_lines()"), { LABEL, "? help", ">  M +1 -1 a.lua", "   M +1 -1 b.lua" })
  -- Without an owner's outline, set_current changes nothing.
  child.lua("_G.v:set_current(2)")
  eq(child.lua("return _G.panel_lines()[3]"), ">  M +1 -1 a.lua")
  child.lua("_G.v:set_outline(_G.outline())")
  eq(child.lua("return _G.panel_lines()"), { LABEL, "? help", ">  intro", " •   step" })
end

T["outline"]["a review session passes its outline to the view"] = function()
  child.lua([[
    _G.s = assert(require("duet.review.session").ReviewSession.new({
      source = _G.source(),
      spec = _G.spec,
      outline = _G.outline(),
      on_submit = function()
        return true
      end,
    }))
    _G.v = _G.s.view
    assert(_G.wait(function() return _G.v.shown ~= nil end), "no file shown")
  ]])
  eq(child.lua("return _G.panel_lines()"), { LABEL, "? help", ">  intro", " •   step" })
end

T["description"] = MiniTest.new_set()

T["description"]["set_description draws the new text"] = function()
  child.lua("_G.open({ description = 'first' })")
  eq(child.lua("return _G.panel_lines()[2]"), "first")
  child.lua("_G.v:set_description('second\\nthird')")
  eq(child.lua("return { _G.panel_lines()[2], _G.panel_lines()[3], _G.panel_lines()[4] }"), {
    "second",
    "third",
    "? help",
  })
  child.lua("_G.v:set_description(nil)")
  eq(child.lua("return _G.panel_lines()[2]"), "? help")
end

T["description"]["a new description keeps the panel's cursor on its entry"] = function()
  child.lua("_G.open({ description = 'one', outline = _G.outline() })")
  child.lua("vim.api.nvim_set_current_win(_G.v:panel_window()); vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  eq(child.lua("return vim.api.nvim_get_current_line()"), " •   step")
  child.lua("_G.v:set_description('one\\ntwo\\nthree')")
  eq(child.lua("return { _G.panel_cursor(), vim.api.nvim_get_current_line() }"), { 7, " •   step" })
  child.lua("_G.v:set_description(nil)")
  eq(child.lua("return { _G.panel_cursor(), vim.api.nvim_get_current_line() }"), { 4, " •   step" })
end

T["description"]["without a panel,set_description draws it in the header, and an outline is ignored"] = function()
  child.lua("_G.open({ panel = false, outline = _G.outline() })")
  child.lua("_G.v:set_description('step one\\nstep two')")
  eq(
    child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v:header_window())
    return vim.api.nvim_buf_get_lines(buf, 1, -1, false)
  ]]),
    { "step one", "step two" }
  )
  -- The header fits its height to its lines: the label's and the description's two.
  eq(child.lua([[return vim.api.nvim_win_get_height(_G.v:header_window())]]), 3)
end

-- In the child: `_G.drawn(buf, ns_name)` gives the lines of `buf` after the first and the marks
-- of namespace `ns_name` on them, `{ row, col, end_row, end_col, group, priority }` (0-based).
local DRAWN = [[
  _G.drawn = function(buf, ns_name)
    local ns = vim.api.nvim_get_namespaces()[ns_name]
    local marks = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, { 1, 0 }, -1, { details = true })) do
      local d = m[4]
      marks[#marks + 1] = { m[2], m[3], d.end_row, d.end_col, d.hl_group, d.priority }
    end
    table.sort(marks, function(a, b)
      if a[1] ~= b[1] then
        return a[1] < b[1]
      end
      return a[6] < b[6]
    end)
    return { lines = vim.api.nvim_buf_get_lines(buf, 1, -1, false), marks = marks }
  end
]]

-- An explanation's description (#576): bold, code and a list item wider than the panel's 20
-- columns (the editor's 80 / 4, at least 20).
local MD = "See **b** and `c`.\n- one two three four five six"

-- Its lines, each in DuetReviewDescription, the spans above it, from row `r` of the buffer.
---@param r integer
---@return table[]
local function md_marks(r)
  local base = function(row)
    return { row, 0, row + 1, 0, "DuetReviewDescription", 110 }
  end
  return {
    base(r),
    { r, 4, r, 5, "DuetMarkdownStrong", 120 },
    { r, 10, r, 11, "DuetMarkdownCode", 120 },
    base(r + 1),
    base(r + 2),
  }
end

T["description"]["with description_markdown, the panel draws its markdown; set_description keeps the mode"] = function()
  child.lua(DRAWN)
  child.lua("_G.open({ description = ..., description_markdown = true })", { MD })
  local function panel()
    return child.lua([[
      local got = _G.drawn(vim.api.nvim_win_get_buf(_G.v:panel_window()), "duet.review")
      return { lines = vim.list_slice(got.lines, 1, 3), marks = vim.tbl_filter(function(m) return m[1] <= 3 end, got.marks) }
    ]])
  end
  local want = {
    lines = { "See b and c.", "- one two three four", "  five six" },
    marks = md_marks(1),
  }
  eq(child.lua("return vim.api.nvim_win_get_width(_G.v:panel_window())"), 20)
  eq(panel(), want)
  -- A new description without opts: drawn as the last one was.
  child.lua("_G.v:set_description(...)", { MD })
  eq(panel(), want)
  -- markdown = false: as written, each line in DuetReviewDescription only.
  child.lua("_G.v:set_description(..., { markdown = false })", { "See **b**." })
  eq(child.lua("return _G.panel_lines()[2]"), "See **b**.")
  eq(
    child.lua([[return _G.drawn(vim.api.nvim_win_get_buf(_G.v:panel_window()), "duet.review").marks[1] ]]),
    { 1, 0, 2, 0, "DuetReviewDescription", 110 }
  )
end

-- No user entry point opens an explanation without a panel (its review always has one), so the
-- header's drawing of an explanation's description is tested here, at the view.
T["description"]["without a panel, the header draws a markdown description as the panel does"] = function()
  child.lua(DRAWN)
  -- A list item wider than the header's window (the editor's 80 columns).
  local item = "- " .. vim.trim(("word "):rep(20))
  child.lua(
    "_G.open({ panel = false, description = ..., description_markdown = true })",
    { "See **b** and `c`.\n" .. item }
  )
  local got = child.lua([[return _G.drawn(vim.api.nvim_win_get_buf(_G.v:header_window()), "duet.review.header")]])
  eq(#got.lines, 3)
  eq(got.lines[1], "See b and c.")
  eq({ vim.startswith(got.lines[2], "- word word"), got.lines[3]:match("^  word") ~= nil }, { true, true })
  eq((got.lines[2] .. got.lines[3]:sub(2)), item)
  eq(#got.lines[2] <= 80, true)
  -- One DuetReviewDescription mark over the description's rows (the header's own), the spans above it.
  eq(got.marks, {
    { 1, 0, 4, 0, "DuetReviewDescription", 110 },
    { 1, 4, 1, 5, "DuetMarkdownStrong", 120 },
    { 1, 10, 1, 11, "DuetMarkdownCode", 120 },
  })
  eq(child.lua([[return vim.api.nvim_win_get_height(_G.v:header_window())]]), 4)
  -- set_description(…, { markdown = false }): as written.
  child.lua("_G.v:set_description(..., { markdown = false })", { "See **b**." })
  eq(child.lua([[return _G.drawn(vim.api.nvim_win_get_buf(_G.v:header_window()), "duet.review.header")]]), {
    lines = { "See **b**." },
    marks = { { 1, 0, 2, 0, "DuetReviewDescription", 110 } },
  })
end

-- #582: the header draws its description again when its window's width changes, and only then.
T["description"]["without a panel, the header wraps its markdown again when its window narrows or widens"] = function()
  child.lua(DRAWN)
  local item = "- " .. vim.trim(("word "):rep(20))
  child.lua("_G.open({ panel = false, description = ..., description_markdown = true })", { "See **b**.\n" .. item })
  child.lua([[
    _G.renders = 0
    local Header = require("duet.review.header").Header
    local render = Header.render
    Header.render = function(self)
      _G.renders = _G.renders + 1
      return render(self)
    end
    _G.header = function()
      local win = _G.v:header_window()
      local got = _G.drawn(vim.api.nvim_win_get_buf(win), "duet.review.header")
      return { lines = got.lines, width = vim.api.nvim_win_get_width(win), height = vim.api.nvim_win_get_height(win) }
    end
  ]])
  local wide = child.lua("return _G.header()")
  eq({ #wide.lines, wide.height }, { 3, 4 })
  -- A window across the tab's left side narrows the header: the item's rows wrapped to it.
  child.lua([[vim.cmd("topleft 40vsplit")]])
  eq(
    h.wait(function()
      return child.lua("return _G.renders") > 0
    end),
    true
  )
  h.settle(200)
  -- One render for one narrowing: the height it sets (a WinResized again) does not render again.
  eq(child.lua("return _G.renders"), 1)
  local narrow = child.lua("return _G.header()")
  eq(narrow.width, 39)
  eq(#narrow.lines > 3, true)
  eq(narrow.lines[1], "See b.")
  eq(vim.startswith(narrow.lines[2], "- word"), true)
  eq(#narrow.lines[2] <= 39, true)
  local joined = narrow.lines[2]
  for i = 3, #narrow.lines do
    eq(#narrow.lines[i] <= 39, true)
    -- The hanging indent: under the item's text.
    eq(narrow.lines[i]:match("^  word") ~= nil, true)
    joined = joined .. narrow.lines[i]:sub(2)
  end
  eq(joined, item)
  -- Its height fitted: the label's row and the description's.
  eq(narrow.height, 1 + #narrow.lines)
  -- A WinResized that changes the header's height only does not draw it again.
  child.lua("vim.api.nvim_win_set_height(_G.v:header_window(), 9)")
  h.settle(200)
  eq(child.lua("return { _G.renders, _G.header().height }"), { 1, 9 })
  -- The window goes: the header widens, its rows and height back to the first ones.
  child.lua([[vim.cmd("close")]])
  eq(
    h.wait(function()
      return child.lua("return _G.renders") > 1
    end),
    true
  )
  h.settle(200)
  eq(child.lua("return _G.renders"), 2)
  local back = child.lua("return _G.header()")
  eq({ back.lines, back.width, back.height }, { wide.lines, 80, 4 })
end

return T
