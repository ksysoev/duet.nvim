-- Tests of duet.review.explain.page (issues #579, #745): its pure helpers in process (the
-- float's title and geometry, its cut rows), and in a child Neovim an explanation without a
-- panel (its header: no user entry point opens one, so the explanation's module opens it) and a
-- page over two windows that stand for the diff's. The explanation as a user sees it is in
-- tests/e2e/test_explain_diagrams.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local page = require("duet.review.explain.page")

local T = MiniTest.new_set()

local HINT = "DuetDiagramHint"

T["title()"] = function()
  eq({ page.title("Overview"), page.title("Step 1.2"), page.title("Overview", false) }, {
    "Overview",
    "Step 1.2",
    "Overview",
  })
  eq(page.title("Overview", true), "Overview · zl/zh scroll")
  eq(page.title("Step 2.1", true, "gm"), "Step 2.1 · gm, zl/zh scroll")
end

T["hides_fences()"] = function()
  eq(page.hides_fences({ '(fenced_code_block (fenced_code_block_delimiter) @conceal (#set! conceal_lines ""))' }), true)
  eq(page.hides_fences({ "(fenced_code_block_delimiter) @punctuation.delimiter", "; extends" }), false)
  eq(page.hides_fences({}), false)
end

---A page's lines from their sources (compose's `sources`) only.
---@param sources string[]
---@return duet.explain.PageLines
local function sourced(sources)
  return { lines = {}, widths = {}, rows = 0, first = 1, hls = {}, blocks = {}, sources = sources, overlays = {} }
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
    { "a diagram above it grew: moved down with it", { "1:2", "1:3" }, { "1:2", "1:2", "1:2", "1:3" }, 2, 4 },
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

T["geometry()"] = MiniTest.new_set({
  parametrize = {
    {
      "sized to the widths and the rows shown, at the area's top-left",
      { row = 2, col = 31, width = 89, height = 30 },
      { 20, 1, 0, 0 },
      2,
      "Overview",
      { row = 2, col = 31, width = 20, height = 2 },
    },
    {
      "as wide as the title",
      { row = 0, col = 0, width = 89, height = 30 },
      { 2 },
      1,
      "Step 12.3",
      { row = 0, col = 0, width = 11, height = 1 },
    },
    {
      "clamped to the area, its border inside",
      { row = 1, col = 10, width = 40, height = 6 },
      { 100, 1, 1, 1, 1, 1, 1 },
      7,
      "Overview",
      { row = 1, col = 10, width = 38, height = 4 },
    },
    {
      "at least one cell",
      { row = 0, col = 0, width = 2, height = 2 },
      {},
      0,
      "Overview",
      { row = 0, col = 0, width = 1, height = 1 },
    },
  },
})

T["geometry()"]["%s"] = function(_, area, widths, rows, title, want)
  local got = page.geometry(area, widths, rows, title, true)
  eq({ row = got.row, col = got.col, width = got.width, height = got.height }, want)
  eq({ got.relative, got.title }, { "editor", " " .. title .. " " })
end

-- With room to widen into: the editor's columns 0 to 120, the area (the diff) from column 31.
T["geometry() with room"] = MiniTest.new_set({
  parametrize = {
    {
      "content that fits the area: as without room",
      { row = 2, col = 31, width = 89, height = 30 },
      { 87 },
      true,
      { row = 2, col = 31, width = 87, height = 1 },
    },
    {
      "wider: widened to the left as far as it needs, its right edge kept",
      { row = 2, col = 31, width = 89, height = 30 },
      { 100 },
      true,
      { row = 2, col = 18, width = 100, height = 1 },
    },
    {
      "wider than the editor: from the room's left edge",
      { row = 2, col = 31, width = 89, height = 30 },
      { 300 },
      true,
      { row = 2, col = 0, width = 118, height = 1 },
    },
    {
      "without a border: no border cells",
      { row = 2, col = 31, width = 89, height = 30 },
      { 100 },
      false,
      { row = 2, col = 20, width = 100, height = 1 },
    },
  },
})

T["geometry() with room"]["%s"] = function(_, area, widths, bordered, want)
  local got = page.geometry(area, widths, #widths, "Overview", bordered, { col = 0, width = 120 })
  eq({ row = got.row, col = got.col, width = got.width, height = got.height }, want)
end

T["geometry() without a border: no title, the whole area"] = function()
  local area = { row = 1, col = 10, width = 40, height = 6 }
  local got = page.geometry(area, { 100, 1, 1, 1, 1, 1, 1 }, 7, "Overview", false)
  eq(got, { relative = "editor", row = 1, col = 10, width = 40, height = 6 })
  -- Sized to the lines only: the title is not shown.
  eq(page.geometry(area, { 2 }, 1, "Step 12.3", false).width, 2)
end

T["border()"] = function()
  eq({ page.border(nil) }, { true, "rounded" })
  eq({ page.border("") }, { true, "rounded" })
  eq({ page.border("single") }, { true, nil })
  eq({ page.border("none") }, { false, nil })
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

T["without a panel"]["the header shows no description at the overview, its page the text and diagram"] = function()
  local root = h.git_repo({
    { files = { ["a.lua"] = { "one", "two" } }, message = "initial" },
    { files = { ["a.lua"] = { "ONE", "two" } } },
  })
  local bin = h.tmp_dir()
  h.write_file(bin, "render", "#!/bin/sh\nsed 's/^/R| /'\n")
  vim.uv.fs_chmod(vim.fs.joinpath(bin, "render"), tonumber("755", 8))
  child.lua(
    [[
    local root, cmd = ...
    require("duet").setup({ diagrams = { cmd = { cmd } } })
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
    { root, vim.fs.joinpath(bin, "render") }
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
              { "```", "T", "", "```", "Flow:", "```", "R| graph LR", "```" }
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
  -- The float over the diff, below the header; the focus in it.
  local float = child.lua([[
    local header = _G.session.view:header_window()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("duet://explain-page", 1, true) then
        return {
          top = vim.api.nvim_win_get_position(win)[1],
          below = vim.api.nvim_win_get_height(header),
          current = vim.api.nvim_get_current_win() == win,
        }
      end
    end
  ]])
  eq({ float.top >= float.below, float.current }, { true, true })
end

-- A Page over two windows of the child's tab that stand for the diff's: `_G.d`, its renders
-- caught in `_G.renders` (their callbacks), `_G.wins` the windows its target gives. Markdown is
-- off, so the buffer's lines are the text shown; `_G.parts(...)` gives a page's parts, one
-- diagram of each source.
local PAGE = [[
  require("duet").setup({ review = { explain = { markdown = false } } })
  vim.cmd("vsplit")
  local wins = vim.api.nvim_tabpage_list_wins(0)
  _G.wins = { old = wins[1], new = wins[2] }
  _G.renders = {}
  require("duet.diagrams").render = function(_, cb)
    _G.renders[#_G.renders + 1] = cb
  end
  _G.d = require("duet.review.explain.page").Page.new(990, {
    windows = function()
      return _G.wins
    end,
    tab = function()
      return vim.api.nvim_get_current_tabpage()
    end,
    key = function()
      return "gm"
    end,
    keys = function()
      return {
        {
          lhs = "gm",
          desc = "the page key",
          run = function()
            _G.d:key()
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
    return { { text = table.concat(texts, "\n"), markdown = true, diagrams = true } }
  end
  _G.float_lines = function()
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

T["a page"]["back() with no new window goes to the old one"] = function()
  child.lua([[
    _G.d:set(0, _G.parts("graph LR"), "Overview")
    _G.wins = { old = _G.wins.old }
    vim.api.nvim_set_current_win(_G.d:window())
    _G.d:back()
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.wins.old"), true)
end

T["a page"]["no page here: the float closes, the key says so"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.d:set(1, nil, "Step 1.1"); _G.d:key()]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  eq(child.lua("return vim.v.errmsg"), "")
  eq(child.lua("return _G.notes[#_G.notes].msg"), "[duet] explanation: no page here")
end

T["a page"]["a result that comes while the command-line window is open is drawn once it closes"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview")]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  -- Closed by duet: the result opens it again. A window opened from the command-line window
  -- fails there with E11 (Neovim 0.11; 0.12 lets a float open): made to fail on every version.
  child.lua([[
    _G.d:close_window()
    local open = vim.api.nvim_open_win
    vim.api.nvim_open_win = function(...)
      if vim.fn.getcmdwintype() ~= "" then
        error("E11: Invalid in command-line window", 0)
      end
      return open(...)
    end
  ]])
  child.lua([[_G.renders[1]({ "R| graph LR" })]])
  -- No window opens from the command-line window (E11), and no error.
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.type_keys(":q<CR>")
  eq(
    h.wait(function()
      return vim.deep_equal(child.lua("return _G.float_lines()"), { "R| graph LR" })
    end),
    true
  )
end

T["a page"]["closed by the user, it stays closed for this visit: the key or the next visit opens it"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview")]])
  -- :q in the float: its own window closed.
  child.lua([[vim.api.nvim_set_current_win(_G.d:window()); vim.cmd("quit")]])
  child.lua([[_G.d:place(); vim.api.nvim_exec_autocmds("VimResized", {}); _G.renders[1]({ "R" })]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[_G.d:key()]])
  eq(child.lua("return _G.float_lines()"), { "R" })
  -- The key in it: closed, back to where the focus came from.
  child.lua([[vim.api.nvim_set_current_win(_G.d:window()); _G.d:key()]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  -- Another position's page opens; this one again when it is visited again.
  child.lua([[_G.d:set(1, _G.parts("graph TD"), "Step 1.1")]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
  child.lua(
    [[vim.api.nvim_set_current_win(_G.d:window()); vim.cmd("close"); _G.d:set(1, _G.parts("graph TD"), "Step 1.1")]]
  )
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a page"]["shown again with the key: a failed diagram rendered again, a rendered one not"] = function()
  child.lua([[
    _G.d:set(0, _G.parts("a", "b"), "Overview")
    _G.renders[1](nil, "diagrams: no renderer")
    _G.renders[2]({ "B" })
    vim.api.nvim_set_current_win(_G.d:window())
    _G.d:key()
  ]])
  eq(child.lua("return { #_G.renders, _G.float_lines() }"), { 2, vim.NIL })
  child.lua("_G.d:key()")
  -- Only the failed one runs again: pending meanwhile, the rendered one kept.
  eq(child.lua("return #_G.renders"), 3)
  eq(child.lua("return _G.float_lines()"), { "rendering…", "B" })
  child.lua([[_G.renders[3]({ "A" })]])
  eq(child.lua("return _G.float_lines()"), { "A", "B" })
end

T["a page"]["left by another way than q or the key: q goes to a diff window, not where the key came from"] = function()
  child.lua([[
    _G.d:set(0, _G.parts("a"), "Overview")
    vim.api.nvim_set_current_win(_G.wins.old)
    _G.d:key()
    -- Out with <C-w>p, then back in with the mouse or a window command.
    vim.api.nvim_set_current_win(_G.wins.new)
    vim.api.nvim_set_current_win(_G.d:window())
    _G.d:back()
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.wins.new"), true)
  -- Into it with the key from the old window: back there.
  child.lua([[
    vim.api.nvim_set_current_win(_G.wins.old)
    _G.d:key()
    _G.d:back()
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.wins.old"), true)
end

T["a page"]["asked for the focus before the float could open: it takes the focus once placed"] = function()
  -- No diff area at the visit: no float yet, the focus stays.
  child.lua([[
    _G.diff, _G.start = _G.wins, vim.api.nvim_get_current_win()
    _G.wins = nil
    _G.d:set(0, _G.parts("graph LR"), "Overview", { focus = true })
  ]])
  eq(child.lua("return { _G.float_lines(), vim.api.nvim_get_current_win() == _G.start }"), { vim.NIL, true })
  child.lua([[_G.wins = _G.diff; _G.d:place()]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.d:window()"), true)
  -- q goes back to the window the focus came from.
  child.lua([[_G.d:dismiss()]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.start"), true)
  -- A visit without the focus drops the one still pending.
  child.lua([[
    _G.wins = nil
    _G.d:set(1, _G.parts("graph TD"), "Step 1.1", { focus = true })
    _G.d:set(1, _G.parts("graph TD"), "Step 1.1")
    _G.wins = _G.diff
    _G.d:place()
  ]])
  eq(child.lua("return { _G.float_lines(), vim.api.nvim_get_current_win() == _G.start }"), { { "rendering…" }, true })
end

T["a page"]["asked for the focus before the float could open: a key typed meanwhile drops it"] = function()
  child.lua([[
    _G.diff, _G.start = _G.wins, vim.api.nvim_get_current_win()
    _G.wins = nil
    _G.d:set(0, _G.parts("graph LR"), "Overview", { focus = true })
  ]])
  -- The user acts (a click, a key) before the float can open.
  child.lua([[vim.api.nvim_feedkeys("0", "t", false)]])
  child.lua([[_G.wins = _G.diff; _G.d:place()]])
  eq(child.lua("return { _G.float_lines(), vim.api.nvim_get_current_win() == _G.start }"), { { "rendering…" }, true })
  -- The handler is gone once the focus is dropped: a focus asked again is given.
  child.lua([[
    _G.d:close_window()
    _G.wins = nil
    _G.d:set(1, _G.parts("graph TD"), "Step 1.1", { focus = true })
    _G.wins = _G.diff
    _G.d:place()
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.d:window()"), true)
end

T["a page"]["closed from another window (:only, a plugin): placed again on the next resize"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview")]])
  child.lua([[vim.api.nvim_win_close(_G.d:window(), false)]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[vim.api.nvim_exec_autocmds("VimResized", {})]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a page"]["a window that cannot open: logged, no error, opened on the next place"] = function()
  child.lua([[
    _G.d:close_window()
    _G.open = vim.api.nvim_open_win
    vim.api.nvim_open_win = function()
      error("E5555: no", 0)
    end
    _G.d:set(0, _G.parts("graph LR"), "Overview")
  ]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[vim.api.nvim_open_win = _G.open; _G.d:place()]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a page"]["a resize in the command-line window: placed once it closes"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.d:close_window()]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua([[vim.api.nvim_exec_autocmds("VimResized", {})]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.type_keys(":q<CR>")
  eq(
    h.wait(function()
      return vim.deep_equal(child.lua("return _G.float_lines()"), { "rendering…" })
    end),
    true
  )
end

T["a page"]["a late result keeps the reader on the rows they read"] = function()
  child.lua([[
    vim.o.lines = 20
    local lines = {}
    for i = 1, 40 do
      lines[i] = "Line " .. i .. "."
    end
    local parts = _G.parts("graph LR")
    parts[1].text = parts[1].text .. "\n" .. table.concat(lines, "\n")
    _G.d:set(0, parts, "Overview")
    vim.api.nvim_win_call(_G.d:window(), function()
      vim.fn.winrestview({ topline = 11, lnum = 12 })
    end)
    _G.renders[1]({ "R1", "R2", "R3" })
  ]])
  local view = child.lua([[
    local win = _G.d:window()
    local v = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local buf = vim.api.nvim_win_get_buf(win)
    return { top = vim.api.nvim_buf_get_lines(buf, v.topline - 1, v.topline, false)[1], lnum = v.lnum }
  ]])
  -- "Line 10." was at row 11 (the diagram's one row above it): two rows more above it now.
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

T["a page"]["a cut diagram: the title says it scrolls, → on cut rows, ← once scrolled (#602)"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.renders[1]({ ("x"):rep(300), "short" })]])
  local function state()
    return child.lua([[
      local win = _G.d:window()
      local c = vim.api.nvim_win_get_config(win)
      local title = ""
      for _, chunk in ipairs(c.title or {}) do
        title = title .. chunk[1]
      end
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page.marks"]
      local marks = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, { details = true })) do
        marks[#marks + 1] = { m[2], m[4].virt_text[1][1], m[4].virt_text[1][2], m[4].virt_text_win_col }
      end
      table.sort(marks, function(a, b)
        return a[4] ~= b[4] and a[4] < b[4] or a[4] == b[4] and a[1] < b[1]
      end)
      return { title = title, width = c.width, marks = marks }
    ]])
  end
  local got = state()
  eq(got.title, " Overview · gm, zl/zh scroll ")
  eq(got.marks, { { 0, "→", HINT, got.width - 1 } })
  -- Focused, the title leaves out the page key (it closes the float there); back once left.
  child.lua([[vim.api.nvim_set_current_win(_G.d:window())]])
  eq(state().title, " Overview · zl/zh scroll ")
  child.lua([[vim.api.nvim_set_current_win(_G.wins.old)]])
  eq(state().title, " Overview · gm, zl/zh scroll ")
  -- Laid out again while focused: still without the key.
  child.lua([[vim.api.nvim_set_current_win(_G.d:window()); _G.d:place()]])
  eq(state().title, " Overview · zl/zh scroll ")
  child.lua([[vim.api.nvim_set_current_win(_G.wins.old)]])
  -- Scrolled: ← on each row with text, its own view's WinScrolled draws them.
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.cmd("normal! zl") end)]])
  eq(
    h.wait(function()
      return #state().marks == 3
    end),
    true
  )
  eq(state().marks, { { 0, "←", HINT, 0 }, { 1, "←", HINT, 0 }, { 0, "→", HINT, got.width - 1 } })
  -- Another position's page that fits: shown unscrolled, the plain title, no marks.
  child.lua([[_G.d:set(1, _G.parts("graph TD"), "Step 1.1"); _G.renders[2]({ "small" })]])
  eq(
    h.wait(function()
      local now = state()
      return now.title == " Step 1.1 " and #now.marks == 0
    end),
    true
  )
end

T["a page"]["scrolled past content that got narrower: back in view, no ← (#602)"] = function()
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.renders[1]({ ("x"):rep(300), "short" })]])
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.fn.winrestview({ leftcol = 250 }) end)]])
  child.lua([[_G.d.results[1] = { lines = { "short" } }; _G.d:refresh()]])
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

T["a page"]["with 'winborder' none: no border, no title, laid out again"] = function()
  if child.fn.exists("+winborder") == 0 then
    MiniTest.skip("no 'winborder' in this Neovim")
  end
  child.o.winborder = "none"
  child.lua([[_G.d:set(0, _G.parts("graph LR"), "Overview"); _G.renders[1]({ ("x"):rep(300) })]])
  local function config()
    return child.lua([[
      local c = vim.api.nvim_win_get_config(_G.d:window())
      return { width = c.width, title = c.title or vim.NIL }
    ]])
  end
  eq(config(), { width = child.o.columns, title = vim.NIL })
  child.o.columns = 60
  eq(
    h.wait(function()
      return config().width == 60
    end),
    true
  )
end

T["a page"]["markdown on: treesitter draws it, fence lines and markers hidden"] = function()
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, {
      { text = "Head", markdown = false },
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
      height = vim.api.nvim_win_get_height(win),
    }
  ]])
  -- Three rows shown of the seven lines: Head, the paragraph, the code.
  eq(got, { ft = "duet_explain_page", ts = true, conceal = 2, cursor = "nc", height = 3 })
  child.lua([[require("duet").setup({ review = { explain = { markdown = false } } }); _G.d:refresh()]])
  eq(
    child.lua("return { vim.wo[_G.d:window()].conceallevel, vim.treesitter.highlighter.active[_G.d.buf] == nil }"),
    { 0, true }
  )
end

T["a page"]["markdown on: the key moves the cursor onto the first line shown, not a hidden fence line"] = function()
  child.lua([[
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, { { text = "Head", markdown = false }, { text = "A b", markdown = true } }, "Overview")
    vim.api.nvim_set_current_win(_G.wins.old)
    _G.d:key()
  ]])
  eq(child.lua("return { vim.api.nvim_get_current_win() == _G.d:window(), vim.api.nvim_win_get_cursor(0) }"), {
    true,
    { 2, 0 },
  })
  -- Back, and at another position: its top, the cursor on its first line shown again.
  child.lua([[
    _G.d:back()
    _G.d:set(1, { { text = "Step", markdown = false }, { text = "B", markdown = true } }, "Step 1.2")
  ]])
  eq(child.lua("return vim.api.nvim_win_get_cursor(_G.d:window())"), { 2, 0 })
end

T["a page"]["markdown on with a highlights query that shows fence lines: plain text, logged once"] = function()
  child.lua([[
    local file = vim.fn.tempname()
    vim.fn.writefile({ "(fenced_code_block_delimiter) @punctuation.delimiter" }, file)
    -- selene: allow(incorrect_standard_library_use)
    vim.treesitter.query.get_files = function()
      return { file }
    end
    _G.warned = {}
    require("duet.log").warn = function(fmt, ...)
      _G.warned[#_G.warned + 1] = fmt:format(...)
    end
    require("duet").setup({ review = { explain = { markdown = true } } })
    _G.d:set(0, { { text = "Head", markdown = false }, { text = "A **b** c", markdown = true } }, "Overview")
    _G.d:refresh()
  ]])
  eq(
    child.lua([[
      local win = _G.d:window()
      return {
        lines = vim.api.nvim_buf_get_lines(_G.d.buf, 0, -1, false),
        ts = vim.treesitter.highlighter.active[_G.d.buf] ~= nil,
        conceal = vim.wo[win].conceallevel,
        height = vim.api.nvim_win_get_height(win),
        warned = _G.warned,
      }
    ]]),
    {
      -- No fence added: each line shown, the float as tall as them.
      lines = { "Head", "A **b** c" },
      ts = false,
      conceal = 0,
      height = 2,
      warned = {
        "explain: the page drawn as plain text: the markdown highlights query hides no fence line (conceal_lines)",
      },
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
