-- Tests of duet.review.walkthrough.diagram (issue #579): its pure helpers in process (the
-- description's placeholders, the float's content, title and geometry), draw_parts() with a
-- part's own group, and a walkthrough without a panel (its header) in a child Neovim: no user
-- entry point opens one, so the walkthrough's module opens it. The walkthrough as a user sees it
-- is in tests/e2e/test_walkthrough_diagrams.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local diagram = require("duet.review.walkthrough.diagram")

local T = MiniTest.new_set()

---A ```mermaid fence of `lines`, as text.
---@param lines string[]
---@return string
local function fence(lines)
  return "```mermaid\n" .. table.concat(lines, "\n") .. "\n```"
end

local HINT = "DuetDiagramHint"

T["placeholders()"] = MiniTest.new_set({
  parametrize = {
    {
      "a part without diagrams is given as it is",
      { { text = "Title", markdown = false }, { text = "S\n" .. fence({ "graph LR" }), markdown = true } },
      "gm",
      { { text = "Title", markdown = false }, { text = "S\n" .. fence({ "graph LR" }), markdown = true } },
      {},
    },
    {
      "one fence between two lines: one part, the placeholder in its place",
      { { text = "Flow:\n" .. fence({ "  graph LR", "A-->B" }) .. "\nDone.", markdown = true, diagrams = true } },
      "gm",
      { { text = "Flow:\n[diagram: graph LR] gm\nDone.", markdown = true, hl_lines = { [2] = HINT } } },
      { "  graph LR\nA-->B" },
    },
    {
      "two fences, the blank lines next to them kept",
      {
        {
          text = "One:\n\n" .. fence({ "graph LR" }) .. "\n\nTwo:\n" .. fence({ "", "graph TD" }) .. "\n",
          markdown = true,
          diagrams = true,
        },
      },
      "gm",
      {
        {
          text = "One:\n\n[diagram: graph LR] gm\n\nTwo:\n[diagram: graph TD] gm\n",
          markdown = true,
          hl_lines = { [3] = HINT, [6] = HINT },
        },
      },
      { "graph LR", "\ngraph TD" },
    },
    {
      "a blank source, and no key",
      { { text = fence({ "  " }), markdown = false, diagrams = true } },
      false,
      { { text = "[diagram]", markdown = false, hl_lines = { HINT } } },
      { "  " },
    },
    {
      "a fence opened on a list item's line keeps its bullet",
      { { text = "1. First\n2. ```mermaid\n   graph LR\n   ```", markdown = true, diagrams = true } },
      "gm",
      { { text = "1. First\n2. [diagram: graph LR] gm", markdown = true, hl_lines = { [2] = HINT } } },
      { "graph LR" },
    },
    {
      "a fence indented under a list item keeps its indent, the item goes on after it (#588)",
      {
        {
          text = "1. Flow:\n   ```mermaid\n   graph TD\n   ```\n   which shows the call path\n2. Next",
          markdown = true,
          diagrams = true,
        },
      },
      "gm",
      {
        {
          text = "1. Flow:\n   [diagram: graph TD] gm\n   which shows the call path\n2. Next",
          markdown = true,
          hl_lines = { [2] = HINT },
        },
      },
      { "graph TD" },
    },
    {
      "another fence stays as written",
      { { text = "```lua\nx()\n```", markdown = true, diagrams = true } },
      "gm",
      { { text = "```lua\nx()\n```", markdown = true, diagrams = true } },
      {},
    },
  },
})

-- `key` false: no key (a nil would end the case's arguments).
T["placeholders()"]["%s"] = function(_, parts, key, want_parts, want_sources)
  local got, sources = diagram.placeholders(parts, key or nil)
  eq(got, want_parts)
  eq(sources, want_sources)
end

T["content()"] = MiniTest.new_set({
  parametrize = {
    { "pending", { "graph LR" }, {}, { "rendering…" }, {} },
    { "rendered", { "graph LR" }, { { lines = { "+--+", "|A |" } } }, { "+--+", "|A |" }, {} },
    {
      "failed: the reason, then the source",
      { "graph LR\nA-->B" },
      { { err = "diagrams: no" } },
      { "diagrams: no", "graph LR", "A-->B" },
      { { 0, "DuetDiagramError" } },
    },
    {
      "two: a rule as wide as the widest line between them",
      { "a", "b" },
      { { lines = { "abc" } }, nil },
      { "abc", ("─"):rep(10), "rendering…" },
      { { 1, "FloatBorder" } },
    },
  },
})

T["content()"]["%s"] = function(_, sources, results, want_lines, want_hls)
  local lines, hls = diagram.content(sources, results)
  eq(lines, want_lines)
  eq(hls, want_hls)
end

T["title()"] = function()
  eq({ diagram.title(1), diagram.title(2), diagram.title(3) }, { "Diagram", "Diagrams (2)", "Diagrams (3)" })
  eq({ diagram.title(1, true), diagram.title(2, true), diagram.title(1, false) }, {
    "Diagram · zl/zh scroll",
    "Diagrams (2) · zl/zh scroll",
    "Diagram",
  })
  eq(diagram.title(2, true, "gm"), "Diagrams (2) · gm, zl/zh scroll")
end

T["cut()"] = MiniTest.new_set({
  parametrize = {
    { "every line fits", { "abc", "─────" }, 5, false },
    { "a line wider, in cells", { "ab", "──────" }, 5, true },
    { "no lines", {}, 1, false },
  },
})

T["cut()"]["%s"] = function(_, lines, width, want)
  eq(diagram.cut(lines, width), want)
end

T["markers()"] = MiniTest.new_set({
  parametrize = {
    { "every line fits", { "abc", "" }, 0, 5, {} },
    {
      "cut on the right, a short line not",
      { "abcdefgh", "ab", "──────" },
      0,
      5,
      { { row = 0, side = ">" }, { row = 2, side = ">" } },
    },
    {
      "scrolled: text left of the view on each line with text, still cut on the right",
      { "abcdefgh", "ab", "", "abcdef" },
      2,
      4,
      { { row = 0, side = "<" }, { row = 0, side = ">" }, { row = 1, side = "<" }, { row = 3, side = "<" } },
    },
  },
})

T["markers()"]["%s"] = function(_, lines, leftcol, width, want)
  eq(diagram.markers(lines, leftcol, width), want)
end

T["geometry()"] = MiniTest.new_set({
  parametrize = {
    {
      "sized to the lines, at the area's top-left",
      { row = 2, col = 31, width = 89, height = 30 },
      { "abcdefghijklmnopqrst", "x" },
      "Diagram",
      { row = 2, col = 31, width = 20, height = 2 },
    },
    {
      "as wide as the title",
      { row = 0, col = 0, width = 89, height = 30 },
      { "ab" },
      "Diagrams (2)",
      { row = 0, col = 0, width = 14, height = 1 },
    },
    {
      "clamped to the area, its border inside",
      { row = 1, col = 10, width = 40, height = 6 },
      { ("x"):rep(100), "2", "3", "4", "5", "6", "7" },
      "Diagram",
      { row = 1, col = 10, width = 38, height = 4 },
    },
    {
      "at least one cell",
      { row = 0, col = 0, width = 2, height = 2 },
      {},
      "Diagram",
      { row = 0, col = 0, width = 1, height = 1 },
    },
  },
})

T["geometry()"]["%s"] = function(_, area, lines, title, want)
  local got = diagram.geometry(area, lines, title, true)
  eq({ row = got.row, col = got.col, width = got.width, height = got.height }, want)
  eq({ got.relative, got.title }, { "editor", " " .. title .. " " })
end

-- With room to widen into: the editor's columns 0 to 120, the area (the diff) from column 31.
T["geometry() with room"] = MiniTest.new_set({
  parametrize = {
    {
      "content that fits the area: as without room",
      { row = 2, col = 31, width = 89, height = 30 },
      { ("x"):rep(87) },
      true,
      { row = 2, col = 31, width = 87, height = 1 },
    },
    {
      "wider: widened to the left as far as it needs, its right edge kept",
      { row = 2, col = 31, width = 89, height = 30 },
      { ("x"):rep(100) },
      true,
      { row = 2, col = 18, width = 100, height = 1 },
    },
    {
      "wider than the editor: from the room's left edge",
      { row = 2, col = 31, width = 89, height = 30 },
      { ("x"):rep(300) },
      true,
      { row = 2, col = 0, width = 118, height = 1 },
    },
    {
      "without a border: no border cells",
      { row = 2, col = 31, width = 89, height = 30 },
      { ("x"):rep(100) },
      false,
      { row = 2, col = 20, width = 100, height = 1 },
    },
  },
})

T["geometry() with room"]["%s"] = function(_, area, lines, bordered, want)
  local got = diagram.geometry(area, lines, "Diagram", bordered, { col = 0, width = 120 })
  eq({ row = got.row, col = got.col, width = got.width, height = got.height }, want)
end

T["geometry() without a border: no title, the whole area"] = function()
  local area = { row = 1, col = 10, width = 40, height = 6 }
  local got = diagram.geometry(area, { ("x"):rep(100), "2", "3", "4", "5", "6", "7" }, "Diagram", false)
  eq(got, { relative = "editor", row = 1, col = 10, width = 40, height = 6 })
  -- Sized to the lines only: the title is not shown.
  eq(diagram.geometry(area, { "ab" }, "Diagrams (2)", false).width, 2)
end

T["border()"] = function()
  eq({ diagram.border(nil) }, { true, "rounded" })
  eq({ diagram.border("") }, { true, "rounded" })
  eq({ diagram.border("single") }, { true, nil })
  eq({ diagram.border("none") }, { false, nil })
end

T["with_markdown(): off, every part as written"] = function()
  local md = require("duet.review.markdown")
  local parts = { { text = "**a**", markdown = true }, { text = "t", markdown = false, hl = HINT } }
  eq(md.with_markdown(parts, true), parts)
  eq(md.with_markdown(parts, false), {
    { text = "**a**", markdown = false },
    { text = "t", markdown = false, hl = HINT },
  })
  eq(parts[1].markdown, true)
end

T["draw_parts(): a part with hl, each of its rows in that group"] = function()
  local lines, spans = require("duet.review.markdown").draw_parts(
    {
      { text = "**a**", markdown = true },
      { text = "[diagram: x y z] gm", markdown = false, hl = HINT },
    },
    30,
    function(line)
      return require("duet.buf").wrap(line, 12)
    end
  )
  eq(lines, { "a", "[diagram: x", "y z] gm" })
  eq(spans, { { 0, 0, 1, "DuetMarkdownStrong", 1 }, { 1, 0, 11, HINT, 1 }, { 2, 0, 7, HINT, 1 } })
end

T["draw_parts(): hl_lines in their group, in place in the part's block (#588)"] = MiniTest.new_set({
  parametrize = {
    {
      "markdown: the placeholder under its item, wrapped under it, the item and list go on",
      true,
      {
        "  ",
        "1. **Flow**:",
        "   [diagram: graph TD long] gm",
        "   which *shows* it",
        "2. ```mermaid",
        "2. Next",
      },
      { [3] = HINT, [5] = HINT },
      {
        "1. Flow:",
        "   [diagram: graph",
        "   TD long] gm",
        "   which shows it",
        "2. ```mermaid",
        "2. Next",
      },
      {
        { 0, 3, 7, "DuetMarkdownStrong", 1 },
        { 1, 3, 18, HINT, 1 },
        { 2, 3, 14, HINT, 1 },
        { 3, 9, 14, "DuetMarkdownItalic", 1 },
        { 4, 3, 13, HINT, 1 },
      },
    },
    {
      "markdown off: each line through `plain`, the rows of hl_lines in their group",
      false,
      { "1. Flow:", "   [diagram: x] gm", "2. Next" },
      { [2] = HINT },
      { "1. Flow:", "   [diagram: x] gm", "2. Next" },
      { { 1, 0, 18, HINT, 1 } },
    },
  },
})

T["draw_parts(): hl_lines in their group, in place in the part's block (#588)"]["%s"] = function(
  _,
  markdown,
  text,
  hl_lines,
  want_lines,
  want_spans
)
  local lines, spans = require("duet.review.markdown").draw_parts(
    { { text = table.concat(text, "\n"), markdown = markdown, hl_lines = hl_lines } },
    20,
    function(line)
      return { line }
    end
  )
  eq(lines, want_lines)
  eq(spans, want_spans)
end

-- A walkthrough without a panel: its header --------------------------------------------------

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

T["without a panel"]["the header shows the placeholder, the float the diagram the same way"] = function()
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
      local walk = assert(require("duet.review.walkthrough.model").parse({
        title = "T",
        overview = "Flow:\n```mermaid\ngraph LR\n```",
        groups = { { title = "G", steps = { { title = "All", body = "x", file = "a.lua" } } } },
      }))
      _G.session = assert(require("duet.review.walkthrough").open(walk, {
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
          if vim.api.nvim_buf_get_name(buf):find("duet://diagram", 1, true) then
            return vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "R| graph LR" })
          end
        end
        return false
      ]])
    end),
    true
  )
  local header = child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.session.view:header_window())
    local ns = vim.api.nvim_get_namespaces()["duet.review.header"]
    local hints = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if m[4].hl_group == "DuetDiagramHint" then
        hints[#hints + 1] = m[2]
      end
    end
    return { lines = vim.api.nvim_buf_get_lines(buf, 1, -1, false), hints = hints }
  ]])
  eq(header, { lines = { "T", "", "Flow:", "[diagram: graph LR] gm" }, hints = { 4 } })
  -- The float over the diff, below the header; the focus not in it.
  local float = child.lua([[
    local header = _G.session.view:header_window()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("duet://diagram", 1, true) then
        return {
          top = vim.api.nvim_win_get_position(win)[1],
          below = vim.api.nvim_win_get_height(header),
          current = vim.api.nvim_get_current_win() == win,
        }
      end
    end
  ]])
  eq({ float.top >= float.below, float.current }, { true, false })
end

-- A Diagram over two windows of the child's tab that stand for the diff's: `_G.d`, its renders
-- caught in `_G.renders` (their callbacks), `_G.wins` the windows its target gives.
local DIAGRAM = [[
  vim.cmd("vsplit")
  local wins = vim.api.nvim_tabpage_list_wins(0)
  _G.wins = { old = wins[1], new = wins[2] }
  _G.renders = {}
  require("duet.diagrams").render = function(_, cb)
    _G.renders[#_G.renders + 1] = cb
  end
  _G.d = require("duet.review.walkthrough.diagram").Diagram.new(990, {
    windows = function()
      return _G.wins
    end,
    tab = function()
      return vim.api.nvim_get_current_tabpage()
    end,
    key = function()
      return "gm"
    end,
  })
  _G.float_lines = function()
    local win = _G.d:window()
    return win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false) or vim.NIL
  end
]]

T["a diagram float"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(DIAGRAM)
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["a diagram float"]["back() with no new window goes to the old one"] = function()
  child.lua([[
    _G.d:set(0, { "graph LR" })
    _G.wins = { old = _G.wins.old }
    vim.api.nvim_set_current_win(_G.d:window())
    _G.d:back()
  ]])
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.wins.old"), true)
end

T["a diagram float"]["a result that comes while the command-line window is open is drawn once it closes"] = function()
  child.lua([[_G.d:set(0, { "graph LR" })]])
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

T["a diagram float"]["closed by the user, it stays closed until the key or another position"] = function()
  child.lua([[_G.d:set(0, { "graph LR" })]])
  -- :q in the float: its own window closed.
  child.lua([[vim.api.nvim_set_current_win(_G.d:window()); vim.cmd("quit")]])
  child.lua([[_G.d:place(); vim.api.nvim_exec_autocmds("VimResized", {}); _G.renders[1]({ "R" })]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[_G.d:key()]])
  eq(child.lua("return _G.float_lines()"), { "R" })
  child.lua([[vim.api.nvim_set_current_win(_G.d:window()); vim.cmd("close"); _G.d:set(1, { "graph TD" })]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a diagram float"]["shown again with the key: a failed diagram rendered again, a rendered one not"] = function()
  child.lua([[
    _G.d:set(0, { "a", "b" })
    _G.renders[1](nil, "diagrams: no renderer")
    _G.renders[2]({ "B" })
    vim.api.nvim_set_current_win(_G.d:window())
    _G.d:key()
  ]])
  eq(child.lua("return { #_G.renders, _G.float_lines() }"), { 2, vim.NIL })
  child.lua("_G.d:key()")
  -- Only the failed one runs again: pending meanwhile, the rendered one kept.
  eq(child.lua("return #_G.renders"), 3)
  eq(child.lua("return _G.float_lines()"), { "rendering…", ("─"):rep(10), "B" })
  child.lua([[_G.renders[3]({ "A" })]])
  eq(child.lua("return _G.float_lines()"), { "A", "─", "B" })
end

T["a diagram float"]["left by another way than q or the key: q goes to a diff window, not where the key came from"] = function()
  child.lua([[
    _G.d:set(0, { "a" })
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

T["a diagram float"]["closed from another window (:only, a plugin): placed again on the next resize"] = function()
  child.lua([[_G.d:set(0, { "graph LR" })]])
  child.lua([[vim.api.nvim_win_close(_G.d:window(), false)]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[vim.api.nvim_exec_autocmds("VimResized", {})]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a diagram float"]["a window that cannot open: logged, no error, opened on the next place"] = function()
  child.lua([[
    _G.d:close_window()
    _G.open = vim.api.nvim_open_win
    vim.api.nvim_open_win = function()
      error("E5555: no", 0)
    end
    _G.d:set(0, { "graph LR" })
  ]])
  eq(child.lua("return _G.float_lines()"), vim.NIL)
  child.lua([[vim.api.nvim_open_win = _G.open; _G.d:place()]])
  eq(child.lua("return _G.float_lines()"), { "rendering…" })
end

T["a diagram float"]["a resize in the command-line window: placed once it closes"] = function()
  child.lua([[_G.d:set(0, { "graph LR" }); _G.d:close_window()]])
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

T["a diagram float"]["a cut diagram: the title says it scrolls, → on cut rows, ← once scrolled (#602)"] = function()
  child.lua([[_G.d:set(0, { "graph LR" }); _G.renders[1]({ ("x"):rep(300), "short" })]])
  local function state()
    return child.lua([[
      local win = _G.d:window()
      local c = vim.api.nvim_win_get_config(win)
      local title = ""
      for _, chunk in ipairs(c.title or {}) do
        title = title .. chunk[1]
      end
      local ns = vim.api.nvim_get_namespaces()["duet.walkthrough.diagram.marks"]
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
  eq(got.title, " Diagram · gm, zl/zh scroll ")
  eq(got.marks, { { 0, "→", HINT, got.width - 1 } })
  -- Scrolled: ← on each row with text, its own view's WinScrolled draws them.
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.cmd("normal! zl") end)]])
  eq(
    h.wait(function()
      return #state().marks == 3
    end),
    true
  )
  eq(state().marks, { { 0, "←", HINT, 0 }, { 1, "←", HINT, 0 }, { 0, "→", HINT, got.width - 1 } })
  -- Another position's diagram that fits: shown unscrolled, the plain title, no marks.
  child.lua([[_G.d:set(1, { "graph TD" }); _G.renders[2]({ "small" })]])
  eq(
    h.wait(function()
      local now = state()
      return now.title == " Diagram " and #now.marks == 0
    end),
    true
  )
end

T["a diagram float"]["scrolled past content that got narrower: back in view, no ← (#602)"] = function()
  child.lua([[_G.d:set(0, { "graph LR" }); _G.renders[1]({ ("x"):rep(300), "short" })]])
  child.lua([[vim.api.nvim_win_call(_G.d:window(), function() vim.fn.winrestview({ leftcol = 250 }) end)]])
  child.lua([[_G.d.results[1] = { lines = { "short" } }; _G.d:refresh()]])
  local got = child.lua([[
    local win = _G.d:window()
    local ns = vim.api.nvim_get_namespaces()["duet.walkthrough.diagram.marks"]
    return {
      leftcol = vim.api.nvim_win_call(win, vim.fn.winsaveview).leftcol,
      marks = #vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, {}),
    }
  ]])
  eq(got, { leftcol = 0, marks = 0 })
end

T["a diagram float"]["with 'winborder' none: no border, no title, laid out again"] = function()
  if child.fn.exists("+winborder") == 0 then
    MiniTest.skip("no 'winborder' in this Neovim")
  end
  child.o.winborder = "none"
  child.lua([[_G.d:set(0, { "graph LR" }); _G.renders[1]({ ("x"):rep(300) })]])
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

return T
