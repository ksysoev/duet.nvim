-- Tests of duet.review.explain.page (issues #579, #745, #777): its pure helpers in process (its
-- cut rows, keep()), and in a child Neovim an explanation without a panel (its header: no user
-- entry point opens one, so the explanation's module opens it) and a page shown in a window that
-- stands for the diff's new one. The explanation as a user sees it is in
-- tests/e2e/test_explain_diagrams.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local page = require("duet.review.explain.page")

local T = MiniTest.new_set()

local HINT = "DuetDiagramHint"

---A page's lines from their sources (compose's `sources`) only.
---@param sources string[]
---@return duet.explain.PageLines
local function sourced(sources)
  return { lines = {}, widths = {}, rows = 0, first = 1, sources = sources, overlays = {}, diagram = false }
end

T["keep()"] = MiniTest.new_set({
  parametrize = {
    { "the same page: the same line", { "1:1", "1:2", "1:2" }, { "1:1", "1:2", "1:2" }, 3, 3 },
    {
      "wrapped again: the first row of its source line",
      { "1:1", "1:2", "1:2", "1:2" },
      { "1:1", "1:1", "1:2", "1:2", "1:2", "1:2" },
      4,
      3,
    },
    { "as many rows: the same row of them", { "1:1", "1:2", "1:2" }, { "1:1", "1:1", "1:2", "1:2" }, 3, 4 },
    {
      "a line above it wrapped to more rows: moved down with it",
      { "1:2", "1:3" },
      { "1:2", "1:2", "1:2", "1:3" },
      2,
      4,
    },
    { "its source line gone: nil", { "1:1", "1:9" }, { "1:1" }, 2, nil },
  },
})

T["keep()"]["%s"] = function(_, before, after, line, want)
  eq(page.keep(sourced(before), sourced(after), line), want)
end

T["cut()"] = MiniTest.new_set({
  parametrize = {
    { "every line fits", { 3, 5 }, 5, false },
    { "a line wider", { 2, 6 }, 5, true },
    { "no lines", {}, 1, false },
  },
})

T["cut()"]["%s"] = function(_, widths, width, want)
  eq(page.cut(widths, width), want)
end

T["markers()"] = MiniTest.new_set({
  parametrize = {
    { "every line fits", { 3, 0 }, 0, 5, {} },
    {
      "cut on the right, a short line not",
      { 8, 2, 6 },
      0,
      5,
      { { row = 0, side = ">" }, { row = 2, side = ">" } },
    },
    {
      "scrolled: text left of the view on each line with text, still cut on the right",
      { 8, 2, 0, 6 },
      2,
      4,
      { { row = 0, side = "<" }, { row = 0, side = ">" }, { row = 1, side = "<" }, { row = 3, side = "<" } },
    },
  },
})

T["markers()"]["%s"] = function(_, widths, leftcol, width, want)
  eq(page.markers(widths, leftcol, width), want)
end

T["with_markdown(): off, every part as written"] = function()
  local md = require("duet.review.markdown")
  local parts = { { text = "**a**", markdown = true }, { text = "t", markdown = false } }
  eq(md.with_markdown(parts, true), parts)
  eq(md.with_markdown(parts, false), {
    { text = "**a**", markdown = false },
    { text = "t", markdown = false },
  })
  eq(parts[1].markdown, true)
end

-- An explanation without a panel: its header --------------------------------------------------

local child = h.new_child()

T["without a panel"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["without a panel"]["the header shows no description at the overview, its page the text, the diagram's source"] = function()
  local root = h.git_repo({
    { files = { ["a.lua"] = { "one", "two" } }, message = "initial" },
    { files = { ["a.lua"] = { "ONE", "two" } } },
  })
  child.lua(
    [[
    local root = ...
    require("duet").setup({})
    vim.fn.chdir(root)
    require("duet.review.source").resolve({ cwd = root }, function(source, err)
      assert(source, err)
      local walk = assert(require("duet.review.explain.model").parse({
        title = "T",
        overview = "Flow:\n```mermaid\ngraph LR\n```",
        groups = { { title = "G", steps = { { title = "All", body = "x", file = "a.lua" } } } },
      }))
      _G.session = assert(require("duet.review.explain").open(walk, {
        source = source,
        panel = false,
        on_submit = function()
          return true
        end,
      }))
    end)
  ]],
    { root }
  )
  eq(
    h.wait(function()
      return child.lua([[
        local s = _G.session
        if not (s and s.view:header_window()) then
          return false
        end
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local buf = vim.api.nvim_win_get_buf(win)
          if vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
            return vim.deep_equal(
              vim.api.nvim_buf_get_lines(buf, 0, -1, false),
              { "# Overview", "", "T", "", "Flow:", "```mermaid", "graph LR", "```" }
            )
          end
        end
        return false
      ]])
    end),
    true
  )
  -- The header: its first line only, no description.
  eq(child.lua("return vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(_G.session.view:header_window()))"), 1)
  -- In the diff area, a window of the layout (no float in the tab), below the header; the focus
  -- in it, its winbar the page's name.
  local shown = child.lua([[
    local header = _G.session.view:header_window()
    local floats, page = 0, nil
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        floats = floats + 1
      end
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("duet://explain-page", 1, true) then
        page = win
      end
    end
    return {
      floats = floats,
      top = vim.api.nvim_win_get_position(page)[1],
      below = vim.api.nvim_win_get_height(header),
      current = vim.api.nvim_get_current_win() == page,
      new = _G.session.view:windows().new == page,
      winbar = vim.wo[page].winbar,
    }
  ]])
  eq(
    { shown.floats, shown.top >= shown.below, shown.current, shown.new, shown.winbar },
    { 0, true, true, true, "%#DuetReviewWinbarName#Overview%*" }
  )
end

-- A Page shown in a window of the child's tab that stands for the diff's new one (`_G.win`, the
-- right of two; `_G.other` the left one): `_G.d`, `_G.bar` the name its last show gave, `_G.shows` how many shows there were. Markdown
-- is off, so the buffer's lines are the text shown; `_G.parts(...)` gives a page's parts, one
-- diagram of each source.
local PAGE = [[
  require("duet").setup({ review = { explain = { markdown = false } } })
  vim.cmd("vsplit")
  local wins = vim.api.nvim_tabpage_list_wins(0)
  _G.other, _G.win = wins[1], wins[2]
  _G.tab = vim.api.nvim_get_current_tabpage()
  _G.shows = 0
  _G.d = require("duet.review.explain.page").Page.new(990, {
    show = function(buf, name)
      if _G.fail_show then
        return nil, "review: no page in this view"
      end
      vim.api.nvim_win_set_buf(_G.win, buf)
      _G.bar, _G.shows = name, _G.shows + 1
      return true
    end,
    window = function()
      return _G.win
    end,
    tab = function()
      return _G.tab
    end,
    keys = function()
      return {
        {
          lhs = "gx",
          desc = "a key",
          run = function()
            _G.ran = true
          end,
        },
        -- A key Neovim's markdown ftplugin maps too: two closing brackets, split in this long string.
        {
          lhs = "]" .. "]",
          desc = "a key the ftplugin maps",
          run = function()
            _G.section = (_G.section or 0) + 1
          end,
        },
      }
    end,
  })
  _G.parts = function(...)
    local texts = {}
    for _, source in ipairs({ ... }) do
      texts[#texts + 1] = "```mermaid\n" .. source .. "\n```"
    end
    return { { text = table.concat(texts, "\n"), markdown = true } }
  end
  _G.page_lines = function()
    local win = _G.d:window()
    return win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false) or vim.NIL
  end
]]

T["a page"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PAGE)
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["a page"]["shown through the target, named, its keys mapped, its window dressed"] = function()
  child.lua([[
    vim.wo[_G.win].number = true
    vim.wo[_G.win].signcolumn = "yes"
    _G.d:set(0, _G.parts("graph LR"), "Overview")
  ]])
  eq(child.lua("return { _G.page_lines(), _G.bar }"), { { "```mermaid", "graph LR", "```" }, "Overview" })
  eq(
    child.lua([[
      local wo = vim.wo[_G.win]
      return { wo.number, wo.signcolumn, wo.wrap, vim.fn.getwininfo(_G.win)[1].textoff }
    ]]),
    { false, "no", false, 0 }
  )
  child.lua([[vim.api.nvim_set_current_win(_G.win)]])
  child.type_keys("gx")
  eq(child.lua("return _G.ran"), true)
  -- Another buffer in the window: the page is not shown; a visit shows it again.
  child.lua([[vim.api.nvim_win_set_buf(_G.win, vim.api.nvim_create_buf(true, false))]])
  eq(child.lua("return _G.page_lines()"), vim.NIL)
  child.lua([[_G.d:set(1, _G.parts("graph TD"), "Step 1.1 · T")]])
  eq(child.lua("return { _G.page_lines(), _G.bar }"), { { "```mermaid", "graph TD", "```" }, "Step 1.1 · T" })
end

T["a page"]["no page here: nothing shown, nor on a later resize"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.d:set(1, nil, "Step 1.1")]])
  eq(child.lua("return { _G.shows, vim.v.errmsg }"), { 1, "" })
  -- A file in the window now; the editor is resized: the file stays.
  child.lua([[
    vim.api.nvim_win_set_buf(_G.win, vim.api.nvim_create_buf(true, false))
    vim.o.columns = vim.o.columns - 10
  ]])
  eq(child.lua("return { _G.page_lines(), _G.shows }"), { vim.NIL, 1 })
end

T["a page"]["a resize while the command-line window is open: drawn again once it closes"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview")]])
  local before = child.lua("return _G.page_lines()")
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  -- A change that fails there with E11 (no buffer but its own may change): made to fail on every
  -- version.
  child.lua([[
    local buf = require("duet.buf")
    local set_lines = buf.set_lines
    buf.set_lines = function(...)
      if vim.fn.getcmdwintype() ~= "" then
        error("E11: Invalid in command-line window", 0)
      end
      return set_lines(...)
    end
  ]])
  -- Closing that window restores the sizes the windows had, so the page's text changes too: a
  -- redraw that was lost would leave the old one. No WinResized, which the close gives, so only
  -- the redraw put off draws it.
  child.lua([[
    vim.o.eventignore = "WinResized"
    _G.d.parts = _G.parts("graph TD")
    vim.o.columns = vim.o.columns - 10
  ]])
  -- Not drawn in the command-line window, and no error.
  eq(child.lua("return _G.page_lines()"), before)
  child.type_keys(":q<CR>")
  eq(
    h.wait(function()
      return vim.deep_equal(child.lua("return _G.page_lines()"), { "```mermaid", "graph TD", "```" })
    end),
    true
  )
end

T["a page"]["a visit in the command-line window: shown once it closes"] = function()
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview")]])
  eq(child.lua("return { _G.page_lines(), _G.shows }"), { vim.NIL, 0 })
  child.type_keys(":q<CR>")
  eq(
    h.wait(function()
      return vim.deep_equal(child.lua("return _G.page_lines()"), { "```mermaid", "graph LR", "```" })
    end),
    true
  )
end

T["a page"]["a show that fails: an error message, no error thrown"] = function()
  child.lua([[
    _G.notified = {}
    require("duet.util").notify = function(msg, level)
      _G.notified[#_G.notified + 1] = { msg, level }
    end
    _G.fail_show = true
    _G.d:set(0, _G.parts("graph LR"), "Overview", { focus = true })
  ]])
  eq(child.lua("return { _G.page_lines(), _G.notified, vim.v.errmsg }"), {
    vim.NIL,
    { { "explanation: the page not shown: review: no page in this view", vim.log.levels.ERROR } },
    "",
  })
end

T["a page"]["the focus: given at once, or once the review's tab is entered"] = function()
  child.lua([[
    vim.api.nvim_set_current_win(_G.other)
    _G.d:set(0, _G.parts("graph LR"), "Overview", { focus = true })
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.win"), true)
  -- Another tab current at the visit: given on TabEnter.
  child.lua([[
    vim.api.nvim_set_current_win(_G.other)
    vim.cmd("tabnew")
    _G.d:set(1, _G.parts("graph TD"), "Step 1.1", { focus = true })
  ]])
  eq(child.lua("return vim.api.nvim_get_current_tabpage() ~= _G.tab"), true)
  child.lua([[vim.cmd("tabprevious")]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.win"), true)
  -- A visit without the focus drops the one still pending.
  child.lua([[
    vim.api.nvim_set_current_win(_G.other)
    vim.cmd("tabnew")
    _G.d:set(2, _G.parts("graph TD"), "Step 1.2", { focus = true })
    _G.d:set(2, _G.parts("graph TD"), "Step 1.2")
    vim.cmd("tabprevious")
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.other"), true)
end

T["a page"]["the focus pending: a key typed meanwhile drops it"] = function()
  child.lua([[
    vim.api.nvim_set_current_win(_G.other)
    vim.cmd("tabnew")
    _G.d:set(0, _G.parts("graph LR"), "Overview", { focus = true })
    vim.api.nvim_feedkeys("0", "t", false)
  ]])
  child.lua([[vim.cmd("tabprevious")]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.other"), true)
  -- The handler is gone once the focus is dropped: a focus asked again is given.
  child.lua([[_G.d:set(1, _G.parts("graph TD"), "Step 1.1", { focus = true })]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.win"), true)
end

T["a page"]["prose wrapped to the window's text, again when it is resized"] = function()
  child.lua([[
    vim.o.columns = 200
    _G.d:set(0, { { text = ("word "):rep(60), markdown = false } }, "Overview")
  ]])
  local function widest()
    return child.lua([[
      local most = 0
      for _, line in ipairs(_G.page_lines()) do
        most = math.max(most, vim.fn.strdisplaywidth(line))
      end
      return most
    ]])
  end
  -- PROSE_WIDTH at most in a wide window.
  local wide = widest()
  eq(wide <= 90 and wide > 80, true)
  child.lua([[vim.api.nvim_win_set_width(_G.win, 40)]])
  eq(
    h.wait(function()
      local now = widest()
      return now <= 40 and now > 30
    end),
    true
  )
end

T["a page"]["wrapped again, the rows above grown: the reader kept on the rows they read"] = function()
  child.lua([[
    vim.o.lines = 20
    vim.o.columns = 200
    local lines = {}
    for i = 1, 40 do
      lines[i] = "Line " .. i .. "."
    end
    -- One row in the wide window, a row a word in the narrow one, above the lines.
    local text = "aaaaaaaaaaaaaaa bbbbbbbbbbbbbbb ccccccccccccccc\n" .. table.concat(lines, "\n")
    _G.d:set(0, { { text = text, markdown = true } }, "Overview")
    vim.api.nvim_win_call(_G.d:window(), function()
      vim.fn.winrestview({ topline = 11, lnum = 12 })
    end)
    _G.rows = #_G.page_lines()
    vim.api.nvim_win_set_width(_G.win, 20)
  ]])
  eq(
    h.wait(function()
      return child.lua("return #_G.page_lines() == _G.rows + 2")
    end),
    true
  )
  local view = child.lua([[
    local win = _G.d:window()
    local v = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local buf = vim.api.nvim_win_get_buf(win)
    return { top = vim.api.nvim_buf_get_lines(buf, v.topline - 1, v.topline, false)[1], lnum = v.lnum }
  ]])
  -- "Line 10." was at row 11, one row above it from the long line: two rows more now.
  eq(view, { top = "Line 10.", lnum = 14 })
end

T["a page"]["another position starts at its top"] = function()
  child.lua([[
    vim.o.lines = 20
    local parts = _G.parts("graph LR")
    parts[1].text = parts[1].text .. "\n" .. ("Line.\n"):rep(40)
    _G.d:set(0, parts, "Overview")
    vim.api.nvim_win_call(_G.d:window(), function()
      vim.fn.winrestview({ topline = 11, lnum = 12 })
    end)
    _G.d:set(1, parts, "Step 1.1")
  ]])
  eq(child.lua("return vim.api.nvim_win_call(_G.d:window(), vim.fn.winsaveview).topline"), 1)
end

T["a page"]["a cut diagram: → on cut rows, ← once scrolled (#602)"] = function()
  child.lua([[_G.d:set(0, _G.parts(("x"):rep(300) .. "\nshort"), "Overview")]])
  local function state()
    return child.lua([[
      local win = _G.d:window()
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page.marks"]
      local marks = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, { details = true })) do
        marks[#marks + 1] = { m[2], m[4].virt_text[1][1], m[4].virt_text[1][2], m[4].virt_text_win_col }
      end
      table.sort(marks, function(a, b)
        return a[4] ~= b[4] and a[4] < b[4] or a[4] == b[4] and a[1] < b[1]
      end)
      return { width = vim.api.nvim_win_get_width(win), marks = marks }
    ]])
  end
  local got = state()
  -- The rows: the fence line, the wide one, the short one, the fence line (markdown off: shown).
  eq(got.marks, { { 1, "→", HINT, got.width - 1 } })
  -- Scrolled: ← on each row with text, its own view's WinScrolled draws them.
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.cmd("normal! zl") end)]])
  eq(
    h.wait(function()
      return #state().marks == 5
    end),
    true
  )
  eq(state().marks, {
    { 0, "←", HINT, 0 },
    { 1, "←", HINT, 0 },
    { 2, "←", HINT, 0 },
    { 3, "←", HINT, 0 },
    { 1, "→", HINT, got.width - 1 },
  })
  -- Another position's page that fits: shown unscrolled, no marks.
  child.lua([[_G.d:set(1, _G.parts("small"), "Step 1.1")]])
  eq(
    h.wait(function()
      return #state().marks == 0
    end),
    true
  )
end

T["a page"]["scrolled past content that got narrower: back in view, no ← (#602)"] = function()
  child.lua([[_G.d:set(0, _G.parts(("x"):rep(300) .. "\nshort"), "Overview")]])
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.fn.winrestview({ leftcol = 250 }) end)]])
  child.lua([[_G.d:set(0, _G.parts("short"), "Overview")]])
  local got = child.lua([[
    local win = _G.d:window()
    local ns = vim.api.nvim_get_namespaces()["duet.explain.page.marks"]
    return {
      leftcol = vim.api.nvim_win_call(win, vim.fn.winsaveview).leftcol,
      marks = #vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, {}),
    }
  ]])
  eq(got, { leftcol = 0, marks = 0 })
end

T["a page"]["a diagram, drawn wider than its lines by a plugin: the view stays where it is scrolled"] = function()
  child.lua([[
    vim.o.columns = 200
    require("duet").setup({ review = { explain = { markdown = true } } })
    local parts = _G.parts("short")
    parts[1].text = parts[1].text .. "\n\n" .. ("word "):rep(16)
    _G.d:set(0, parts, "Overview")
    local win = _G.d:window()
    -- As a render plugin does: inline virtual text wider than the window on the diagram's line.
    vim.api.nvim_buf_set_extmark(
      vim.api.nvim_win_get_buf(win),
      vim.api.nvim_create_namespace("plugin"),
      1,
      0,
      { virt_text = { { ("x"):rep(300) } }, virt_text_pos = "inline" }
    )
    _G.view = function()
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page.marks"]
      return {
        leftcol = vim.api.nvim_win_call(win, vim.fn.winsaveview).leftcol,
        marks = #vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, {}),
      }
    end
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 40 })
    end)
  ]])
  local function marked()
    return child.lua("return _G.view().marks > 0")
  end
  -- The ← of the two lines with text shown: the page has followed the scroll (WinScrolled).
  eq(h.wait(marked), true)
  eq(child.lua("return _G.view()"), { leftcol = 40, marks = 2 })
  -- Drawn again with nothing changed (the review's tab entered): still there.
  child.lua([[vim.cmd("tabnew"); vim.cmd("tabprevious")]])
  eq(child.lua("return _G.view()"), { leftcol = 40, marks = 2 })
  -- A narrower window, the prose wrapped again: still there.
  child.lua([[_G.rows = #_G.page_lines(); vim.api.nvim_win_set_width(_G.win, 60)]])
  eq(
    h.wait(function()
      return child.lua("return #_G.page_lines() > _G.rows")
    end),
    true
  )
  eq(child.lua("return _G.view().leftcol"), 40)
end

T["a page"]["no diagram, a line longer than shown (a link's hidden URL): zL goes back to the last view"] = function()
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    local text = "See [the docs](https://example.com/" .. ("a"):rep(300) .. ") now."
    _G.d:set(0, { { text = text, markdown = true } }, "Overview", { focus = true })
    -- After the page's own WinScrolled.
    vim.api.nvim_create_autocmd("WinScrolled", {
      callback = function()
        _G.scrolled = true
      end,
    })
  ]])
  child.type_keys("zL")
  eq(
    h.wait(function()
      return child.lua("return _G.scrolled == true")
    end),
    true
  )
  -- The line fits as shown: its last view is the first.
  eq(child.lua("return vim.fn.winsaveview().leftcol"), 0)
end

T["a page"]["scrolled, then its window wider than the lines: back in view, no ←"] = function()
  child.lua([[
    vim.o.columns = 200
    vim.api.nvim_win_set_width(_G.win, 40)
    _G.d:set(0, _G.parts(("x"):rep(60)), "Overview")
    vim.api.nvim_win_call(_G.d:window(), function() vim.fn.winrestview({ leftcol = 20 }) end)
  ]])
  child.lua([[vim.api.nvim_win_set_width(_G.win, 100)]])
  eq(
    h.wait(function()
      return child.lua("return vim.api.nvim_win_call(_G.d:window(), vim.fn.winsaveview).leftcol") == 0
    end),
    true
  )
end

T["a page"]["a diagram on a list item's line: its bullet drawn over the source only while the fence line is hidden"] = function()
  local overlays = [[
    local buf = vim.api.nvim_win_get_buf(_G.d:window())
    local ns = vim.api.nvim_get_namespaces()["duet.explain.page"]
    return vim.tbl_map(function(m)
      return { m[2], m[3], m[4].virt_text[1][1] }
    end, vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true }))
  ]]
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, { { text = "- a\n- ```mermaid\n  graph TD\n  ```", markdown = true } }, "Overview")
  ]])
  eq(child.lua("return _G.page_lines()"), { "- a", "- ```mermaid", "  graph TD", "  ```" })
  eq(child.lua(overlays), { { 2, 0, "-" } })
  -- As rubric.nvim does: this buffer's highlighting without the query's conceals, the query as it
  -- was. The fence line shows, with its bullet.
  child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.d:window())
    local hl = vim.treesitter.highlighter.active[buf]
    local tree = hl.tree
    hl:destroy()
    vim.treesitter.highlighter.new(tree, { queries = { markdown = "(fenced_code_block) @markup.raw.block" } })
    _G.d:refresh()
  ]])
  eq(child.lua("return _G.page_lines()"), { "- a", "- ```mermaid", "  graph TD", "  ```" })
  eq(child.lua(overlays), {})
end

T["a page"]["markdown on: a markdown buffer treesitter draws, fence lines and markers hidden"] = function()
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, {
      { text = "# Head", markdown = true },
      { text = "A **b** c\n```lua\nx\n```", markdown = true },
    }, "Overview")
  ]])
  local got = child.lua([[
    local win = _G.d:window()
    local buf = vim.api.nvim_win_get_buf(win)
    return {
      ft = vim.bo[buf].filetype,
      ts = vim.treesitter.highlighter.active[buf] ~= nil,
      conceal = vim.wo[win].conceallevel,
      cursor = vim.wo[win].concealcursor,
    }
  ]])
  eq(got, { ft = "markdown", ts = true, conceal = 2, cursor = "nc" })
  -- The page's keys over the markdown ftplugin's (`]]`), set after it.
  child.lua([[vim.api.nvim_set_current_win(_G.win)]])
  child.type_keys("]]")
  eq(child.lua("return _G.section"), 1)
  -- The fence lines hidden: counted so (Neovim's query hides them).
  eq(child.lua("return { _G.d.composed.widths[3], _G.d.composed.rows }"), { 0, 3 })
  -- Off: a new buffer of filetype text in the page's window, the old one (which a render plugin
  -- may be attached to) wiped.
  child.lua([[
    _G.old = _G.d.buf
    _G.old_lines = vim.api.nvim_buf_get_lines(_G.old, 0, -1, false)
    vim.api.nvim_win_set_cursor(_G.win, { 2, 2 })
    require("duet").setup({ review = { explain = { markdown = false } } })
    _G.d:refresh()
  ]])
  eq(
    child.lua([[return {
      vim.wo[_G.d:window()].conceallevel,
      vim.treesitter.highlighter.active[_G.d.buf] == nil,
      vim.bo[_G.d.buf].filetype,
      vim.api.nvim_buf_is_valid(_G.old),
      vim.api.nvim_win_get_buf(_G.win) == _G.d.buf,
      vim.api.nvim_buf_get_name(_G.d.buf):match("duet://explain%-page$") ~= nil,
      vim.api.nvim_buf_get_lines(_G.d.buf, 0, -1, false)[1],
      vim.api.nvim_win_get_cursor(_G.win),
      vim.wo[_G.win].wrap,
    }]]),
    { 0, true, "text", false, true, true, "# Head", { 2, 2 }, false }
  )
  -- The new buffer has the page's keys.
  child.type_keys("]]")
  eq(child.lua("return _G.section"), 2)
  -- On again: markdown again.
  child.lua([[require("duet").setup({ review = { explain = { markdown = true } } }); _G.d:refresh()]])
  eq(child.lua("return { vim.bo[_G.d.buf].filetype, vim.wo[_G.d:window()].conceallevel }"), { "markdown", 2 })
  -- A render plugin's higher level (render-markdown.nvim's 3) is kept by a refresh, not fought.
  child.lua([[vim.wo[_G.d:window()][0].conceallevel = 3; _G.d:refresh()]])
  eq(child.lua("return vim.wo[_G.d:window()].conceallevel"), 3)
end

T["a page"]["markdown off from the start: filetype text, no highlighting, no conceal"] = function()
  child.lua([[_G.d:set(0, { { text = "# Head\nA **b**", markdown = true } }, "Overview")]])
  eq(
    child.lua([[return {
      vim.bo[_G.d.buf].filetype,
      vim.treesitter.highlighter.active[_G.d.buf] == nil,
      vim.wo[_G.d:window()].conceallevel,
      _G.page_lines(),
    }]]),
    { "text", true, 0, { "# Head", "A **b**" } }
  )
end

T["a page"]["hides_fences(): the highlights query as loaded"] = function()
  eq(child.lua([[return require("duet.review.explain.page").hides_fences()]]), true)
  -- A render plugin disables its conceal_lines patterns for the session (render-markdown does).
  child.lua([[
    local q = vim.treesitter.query.get("markdown", "highlights")
    for id, directives in pairs(q.info.patterns) do
      for _, d in ipairs(directives) do
        if d[1] == "set!" and d[2] == "conceal_lines" then
          q.query:disable_pattern(id)
        end
      end
    end
  ]])
  eq(child.lua([[return require("duet.review.explain.page").hides_fences()]]), false)
end

T["a page"]["markdown on: the focus puts the cursor on the first line shown, not a hidden fence line"] = function()
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    vim.api.nvim_set_current_win(_G.other)
    _G.d:set(0, { { text = "```\nHead\n```\nA b", markdown = true } }, "Overview", { focus = true })
  ]])
  eq(child.lua("return { vim.api.nvim_get_current_win() == _G.d:window(), vim.api.nvim_win_get_cursor(0) }"), {
    true,
    { 2, 0 },
  })
  -- At another position: its top, the cursor on its first line shown again.
  child.lua([[
    vim.api.nvim_set_current_win(_G.other)
    _G.d:set(1, { { text = "```\nStep\n```\nB", markdown = true } }, "Step 1.2")
  ]])
  eq(child.lua("return vim.api.nvim_win_get_cursor(_G.d:window())"), { 2, 0 })
end

T["a page"]["markdown on with a query whose fence patterns are off: still markdown, fence lines shown"] = function()
  child.lua([[
    _G.warned = {}
    require("duet.log").warn = function(fmt, ...)
      _G.warned[#_G.warned + 1] = fmt:format(...)
    end
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, { { text = "```\nx\n```\nA **b** c", markdown = true } }, "Overview", { focus = true })
    -- A render plugin turns the patterns off after the page first showed: the next refresh reads it.
    local q = vim.treesitter.query.get("markdown", "highlights")
    for id, directives in pairs(q.info.patterns) do
      for _, d in ipairs(directives) do
        if d[1] == "set!" and d[2] == "conceal_lines" then
          q.query:disable_pattern(id)
        end
      end
    end
    _G.d:refresh()
  ]])
  eq(
    child.lua([[
      local win = _G.d:window()
      return {
        lines = vim.api.nvim_buf_get_lines(_G.d.buf, 0, -1, false),
        widths = _G.d.composed.widths,
        first = _G.d.composed.first,
        ft = vim.bo[_G.d.buf].filetype,
        ts = vim.treesitter.highlighter.active[_G.d.buf] ~= nil,
        conceal = vim.wo[win].conceallevel,
        warned = _G.warned,
      }
    ]]),
    {
      lines = { "```", "x", "```", "A **b** c" },
      -- The fence lines count as shown, the first line too; the markers still hidden.
      widths = { 3, 1, 3, 5 },
      first = 1,
      ft = "markdown",
      ts = true,
      conceal = 2,
      warned = {},
    }
  )
end

T["a page"]["markdown on without the markdown_inline parser: plain text, logged, no error"] = function()
  child.lua([[
    local add = vim.treesitter.language.add
    -- selene: allow(incorrect_standard_library_use)
    vim.treesitter.language.add = function(lang, ...)
      if lang == "markdown_inline" then
        return nil, "stubbed"
      end
      return add(lang, ...)
    end
    _G.warned = {}
    require("duet.log").warn = function(fmt, ...)
      _G.warned[#_G.warned + 1] = fmt:format(...)
    end
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, { { text = "A **b** c", markdown = true } }, "Overview")
    vim.cmd("redraw")
  ]])
  eq(
    child.lua([[
      local win = _G.d:window()
      return {
        lines = vim.api.nvim_buf_get_lines(_G.d.buf, 0, -1, false),
        ts = vim.treesitter.highlighter.active[_G.d.buf] ~= nil,
        conceal = vim.wo[win].conceallevel,
        warned = _G.warned,
        errmsg = vim.v.errmsg,
      }
    ]]),
    {
      lines = { "A **b** c" },
      ts = false,
      conceal = 0,
      warned = { "explain: the page drawn as plain text: no markdown_inline parser: stubbed" },
      errmsg = "",
    }
  )
end

return T
