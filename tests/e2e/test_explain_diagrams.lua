-- Acceptance tests of an explanation's pages (issues #579, #745, #777): the agent calls the MCP
-- tool `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent.
-- The overview and a text step are shown on a page in the review's diff area, in place of a file
-- (alone in the new window, the old one closed), with their whole text, its markdown drawn and
-- each ```mermaid fence's diagram in its place, rendered by a fake renderer:
-- a shell script `mmdflux` the case writes into a bin dir put first on the child's PATH, so a
-- real renderer on this machine changes nothing. The panel shows no description while a page
-- is shown. The agent's terminal runs the Claude-like fake.
--
-- An explanation without a panel (its header): no user entry point opens one, so
-- tests/test_explain_page.lua tests it on the explanation's module.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

-- nums.lua as committed, and in the worktree: its first and last lines upper-cased.
local OLD = e.numbered(12)
local NEW = vim.list_extend(vim.list_extend({ "LINE 1" }, vim.list_slice(OLD, 2, 11)), { "LINE 12" })

-- The rest of the file, a step on no line: the change is covered.
local REST = { title = "The rest", body = "The whole file.", file = "nums.lua" }

-- Steps on code: line 5, and the two changed lines.
local FIVE = { title = "Five", body = "About five.", file = "nums.lua", line = 5 }
local ONE = { title = "One", body = "About one.", file = "nums.lua", line = 1 }
local TWELVE = { title = "Twelve", body = "About twelve.", file = "nums.lua", line = 12 }

---A ```mermaid fence of `lines`, as text.
---@param lines string[]
---@return string
local function fence(lines)
  return "```mermaid\n" .. table.concat(lines, "\n") .. "\n```"
end

-- An overview with one diagram, and its page's lines as shown (the fence lines hidden).
local OVERVIEW = "Flow:\n" .. fence({ "graph LR", "  A --> B" }) .. "\nDone."
local OVERVIEW_PAGE = { "# Overview", "", "Nums", "", "Flow:", "R| graph LR", "R|   A --> B", "Done." }

---An explanation titled Nums of nums.lua with `overview` and a group "Core" of `steps`, then REST
---(not with `no_rest`).
---@param overview string
---@param steps? table[]
---@param no_rest? boolean
---@return table
local function walk(overview, steps, no_rest)
  local list = vim.deepcopy(steps or {})
  if not no_rest then
    list[#list + 1] = REST
  end
  return { title = "Nums", overview = overview, groups = { { title = "Core", steps = list } } }
end

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: connect() starts it; nil between cases.
---@type duet.e2e.Bridge
local bridge
-- The case's bin dir, first on the child's PATH (use_bin()).
local bin

---Make a new bin dir the first of the child's PATH.
local function use_bin()
  bin = h.tmp_dir()
  child.lua("vim.env.PATH = ... .. ':' .. vim.env.PATH", { bin })
end

---Write the fake renderer `mmdflux` into the bin dir: a shell script with `body`, which reads
---the source into `$src`; `$DIR` is the bin dir. By default each line of the source prefixed
---with `R| `.
---@param body? string
local function renderer(body)
  body = body or "printf '%s\\n' \"$src\" | sed 's/^/R| /'"
  h.write_file(bin, "mmdflux", ("#!/bin/sh\nDIR='%s'\nsrc=$(cat)\n%s\n"):format(bin, body))
  vim.uv.fs_chmod(vim.fs.joinpath(bin, "mmdflux"), tonumber("755", 8))
end

---A set of cases with the Claude-like fake, `config` over the review options and the rest.
---@param config? table
---@return table
local function new_set(config)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = vim.tbl_deep_extend("force", { review = { key_guard_ms = 0 } }, config or {}),
    hooks = {
      pre_case = function()
        child = own
        use_bin()
        renderer()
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

---Commit OLD as nums.lua and write NEW in the project (and the files `added`, untracked), run
---`:Duet` and start the bridge for its session. The review's keys on the file's own buffer follow
---<LocalLeader>, here `,`.
---@param added? table<string, string[]>
local function connect(added)
  h.git_repo({
    { files = { ["nums.lua"] = OLD }, message = "initial" },
    { files = vim.tbl_extend("force", { ["nums.lua"] = NEW }, added or {}) },
  }, { root = child.project })
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call `tool` with `args` as call 1 (the project with the files `added`, see connect()); wait
---until the review has listed its files and shows a file or a page.
---@param tool string
---@param args table
---@param added? table<string, string[]>
local function call(tool, args, added)
  connect(added)
  bridge:request(1, "tools/call", { name = tool, arguments = args })
  if
    not h.wait(function()
      return child.lua([[
      local view = require("duet.review.ui").current()
      return view ~= nil
        and view:panel_window() ~= nil
        and view.files ~= nil
        and (view.shown ~= nil or view:page_shown())
    ]])
    end, e.TIMEOUT)
  then
    error("no review shows a file or a page", 2)
  end
end

---The call's answer: its text.
---@return string
local function answer()
  local response = bridge:wait_response(1)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return response.result.content[1].text
end

---End the review with q on its panel; the call's answer is APPROVED.
local function close()
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  eq(answer(), APPROVED)
end

-- In the child: `_G.page()` gives the window that shows the page, as data (nil without one): its
-- window, tab, buffer lines, the lines shown (`shown`: those the markdown hides, the fence lines,
-- left out), its winbar's text (`title`), whether it is a float, the review's new window, with an
-- old window beside it, the screen cell of its text's top-left (`top`, `left`: below the winbar,
-- right of the number and sign columns) and its text's size, the panel's right edge, whether it is
-- current, the rows (1-based, of `lines`) in DuetDiagramError, its view's leftcol and topline, how
-- many marks color its lines as a file shown alone, the marks with virtual lines in its buffer (an
-- explanation's markers), and its 'diff', 'scrollbind' and 'foldenable'; `_G.page_buffers()` how
-- many buffers named duet://explain-page there are.
local PRELUDE = [[
  _G.page = function()
    local found
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
        found = win
      end
    end
    if not found then
      return vim.NIL
    end
    local win = found
    local buf = vim.api.nvim_win_get_buf(win)
    local config = vim.api.nvim_win_get_config(win)
    local pos = vim.api.nvim_win_get_position(win)
    local info = vim.fn.getwininfo(win)[1]
    local title = (vim.wo[win].winbar:gsub("%%#[^#]*#", ""):gsub("%%%*", ""))
    local errors = {}
    local ns = vim.api.nvim_get_namespaces()["duet.explain.page"]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if m[4].hl_group == "DuetDiagramError" then
        errors[#errors + 1] = m[2] + 1
      end
    end
    local colored, virt = 0, 0
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
      local group = m[4].hl_group
      if type(group) == "string" and group:find("^DuetReviewFile") then
        colored = colored + 1
      end
      if m[4].virt_lines then
        virt = virt + 1
      end
    end
    local view = require("duet.review.ui").current(vim.api.nvim_win_get_tabpage(win))
    local wins = view and view:windows() or {}
    local panel = view and view:panel_window()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local shown = {}
    local hides = vim.wo[win].conceallevel > 0
    for _, line in ipairs(lines) do
      if not (hides and (line:find("^%s*```") or line:find("^%s*%d+%. ```"))) then
        shown[#shown + 1] = line
      end
    end
    return {
      win = win,
      tab = vim.api.nvim_win_get_tabpage(win),
      lines = lines,
      shown = shown,
      title = title,
      float = config.relative ~= "",
      new = wins.new == win,
      old = wins.old ~= nil,
      top = pos[1] + info.winbar,
      left = pos[2] + info.textoff,
      width = info.width - info.textoff,
      height = info.height,
      panel_right = panel and vim.api.nvim_win_get_position(panel)[2] + vim.api.nvim_win_get_width(panel) or vim.NIL,
      current = vim.api.nvim_get_current_win() == win,
      errors = errors,
      leftcol = vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end),
      topline = vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().topline
      end),
      colored = colored,
      virt = virt,
      diff = { vim.wo[win].diff, vim.wo[win].scrollbind, vim.wo[win].foldenable },
    }
  end
  _G.page_buffers = function()
    local n = 0
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
        n = n + 1
      end
    end
    return n
  end
]]

---The page's window as data (see PRELUDE), nil without one.
---@return table|nil
local function page()
  child.lua(PRELUDE)
  local got = child.lua("return _G.page()")
  return got ~= vim.NIL and got or nil
end

---Wait until the page shows `shown` (its lines as shown; and, given, the winbar `title`); fail
---with what it shows.
---@param shown string[]
---@param title? string
---@return table page
local function wait_page(shown, title)
  local function ok()
    local got = page()
    return got ~= nil and vim.deep_equal(got.shown, shown) and (title == nil or got.title == title)
  end
  if not h.wait(ok, e.TIMEOUT) then
    error("the page: " .. vim.inspect(page()), 2)
  end
  return assert(page())
end

---Wait until no window shows the page; fail with the one that does.
local function wait_no_page()
  if not h.wait(function()
    return page() == nil
  end, e.TIMEOUT) then
    error("a page: " .. vim.inspect(page()), 2)
  end
end

---The floats of the current tab.
---@return integer
local function floats()
  return child.lua([[
    local n = 0
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        n = n + 1
      end
    end
    return n
  ]])
end

---The page is shown in the diff area as a file shown alone is, with no color: the review's new
---window, no old one, no float in the tab, right of the panel, no diff, scrollbind or folds.
---@param p table page()
local function in_diff_area(p)
  eq(
    { p.float, p.new, p.old, p.left >= p.panel_right, p.colored, p.diff, floats() },
    { false, true, false, true, 0, { false, false, false }, 0 }
  )
end

---What the review's diff shows: the file (none for a page), whether it has an old and a new
---window, and how many marks color the new window's lines as a file shown alone.
---@return { shown: string, old: boolean, new: boolean, colored: integer }
local function diff_shows()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local wins = view:windows()
    local colored = 0
    if wins.new then
      local buf = vim.api.nvim_win_get_buf(wins.new)
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        local group = m[4].hl_group
        if type(group) == "string" and group:find("^DuetReviewFileAdded") then
          colored = colored + 1
        end
      end
    end
    return { shown = view.shown or "none", old = wins.old ~= nil, new = wins.new ~= nil, colored = colored }
  ]])
end

---Wait until the review's diff shows file `path`; give what it shows (diff_shows()).
---@param path string
---@return table
local function wait_file(path)
  if not h.wait(function()
    return diff_shows().shown == path
  end, e.TIMEOUT) then
    error(("the review does not show %s: %s"):format(path, vim.inspect(diff_shows())), 2)
  end
  return diff_shows()
end

---The text of the child's screen cell at `row`, `col` (0-based).
---@param row integer
---@param col integer
---@return string
local function cell(row, col)
  return child.get_screenshot().text[row + 1][col + 1]
end

---Wait until the child's screen cell at `row`, `col` (0-based) shows `text`; fail with the screen.
---@param row integer
---@param col integer
---@param text string
local function wait_cell(row, col, text)
  if not h.wait(function()
    return cell(row, col) == text
  end, e.TIMEOUT) then
    error(("cell %d,%d is not %q:\n%s"):format(row, col, text, tostring(child.get_screenshot())), 2)
  end
end

---The text rows of the page's window on the child's screen (below its winbar), trailing blanks
---dropped, and the attributes of their cells.
---@param p table page()
---@return string[] rows
---@return string[][] attrs
local function screen_rows(p)
  child.lua("vim.cmd('redraw')")
  local shot = child.get_screenshot()
  local rows, attrs = {}, {}
  for r = p.top, p.top + p.height - 1 do
    local text = table.concat(vim.list_slice(shot.text[r + 1], p.left + 1, p.left + p.width))
    rows[#rows + 1] = (text:gsub("%s+$", ""))
    attrs[#attrs + 1] = vim.list_slice(shot.attr[r + 1], p.left + 1, p.left + p.width)
  end
  return rows, attrs
end

---The panel's description lines (between the label and the help line) and the rows of the
---panel's DuetDiagramHint marks (1-based, of the description).
---@return { lines: string[], hints: integer[] }
local function panel()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:panel_window())
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local help = 2
    while all[help] and not vim.startswith(all[help], "? help") do
      help = help + 1
    end
    local hints = {}
    local ns = vim.api.nvim_get_namespaces()["duet.review"]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if m[4].hl_group == "DuetDiagramHint" then
        hints[#hints + 1] = m[2]
      end
    end
    table.sort(hints)
    return { lines = vim.list_slice(all, 2, help - 1), hints = hints }
  ]])
end

---Wait until the panel's description is `lines`; fail with it.
---@param lines string[]
local function wait_panel(lines)
  if not h.wait(function()
    return vim.deep_equal(panel().lines, lines)
  end, e.TIMEOUT) then
    error("the panel's description: " .. vim.inspect(panel()), 2)
  end
end

---Make the review's diff window `side` ("old" or "new") the current one; give it.
---@param side "old"|"new"
---@return integer win
local function focus_diff(side)
  return child.lua(
    [[
    local win = require("duet.review.ui").current():windows()[...]
    vim.api.nvim_set_current_win(win)
    return win
  ]],
    { side }
  )
end

---The current window.
---@return integer
local function current_win()
  return child.lua("return vim.api.nvim_get_current_win()")
end

---No note shown about diagrams or pages.
local function no_notes()
  for _, n in ipairs(e.notes(child)) do
    eq({ n.msg:find("diagram", 1, true), n.msg:find("page", 1, true) }, {})
  end
end

---Wait until the new window's virtual lines (an explanation's markers) hold `text`.
---@param text string
local function wait_note(text)
  local function found()
    return child.lua(
      [[
      local win = require("duet.review.ui").current():windows().new
      local buf = vim.api.nvim_win_get_buf(win)
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        for _, line in ipairs(m[4].virt_lines or {}) do
          for _, chunk in ipairs(line) do
            if chunk[1]:find(..., 1, true) then
              return true
            end
          end
        end
      end
      return false
    ]],
      { text }
    )
  end
  if not h.wait(found, e.TIMEOUT) then
    error("no note " .. text, 2)
  end
end

local T = MiniTest.new_set()

local main = new_set()
T["pages"] = main

-- The page in the diff area ------------------------------------------------------------------

main["the overview's page: alone in the diff area, no float, no color, focused, no description"] = function()
  -- No REST: the two changed lines are not covered.
  call("explain", walk(OVERVIEW, { FIVE }, true))
  local p = wait_page(
    { "# Overview", "", "Nums", "2 changes not covered", "", "Flow:", "R| graph LR", "R|   A --> B", "Done." },
    "Overview"
  )
  in_diff_area(p)
  eq(p.tab, child.lua("return vim.api.nvim_get_current_tabpage()"))
  -- The focus in the page; the panel has no description; no file shown.
  eq(p.current, true)
  wait_panel({})
  eq(panel().hints, {})
  eq(diff_shows().shown, "none")
  -- A markdown buffer: duet's head is markdown too (a heading), with no highlight of duet's.
  eq(
    child.lua(
      [[
      local buf = vim.api.nvim_win_get_buf(...)
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page"]
      local node = vim.treesitter.get_parser(buf, "markdown"):parse()[1]:root():named_descendant_for_range(0, 0, 0, 0)
      return {
        vim.bo[buf].filetype,
        #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { type = "highlight" }),
        node and node:type(),
      }
    ]],
      { p.win }
    ),
    { "markdown", 0, "atx_h1_marker" }
  )
  -- The page's window is the review's: duet opens no file there.
  eq(child.lua("return require('duet.review.ui').is_review_window(...)", { p.win }), true)
  no_notes()
  close()
  wait_no_page()
end

-- A FLOWS step's page, and a text step after it.
local FLOWS = {
  title = "Flows",
  body = "One:\n" .. fence({ "graph LR", "A-->B" }) .. "\nTwo:\n\n" .. fence({ "graph TD", "C-->D" }),
  attention = "focus",
  reason = "the order",
}
local FLOWS_PAGE = {
  "# Flows",
  "",
  "Group 1/1 · Step 2/4 · Core · **focus**: the order",
  "",
  "The two flows.",
  "",
  "One:",
  "R| graph LR",
  "R| A-->B",
  "Two:",
  "",
  "R| graph TD",
  "R| C-->D",
}
local LAST = { title = "Last", body = "That is all." }

main["a text step between steps on code: its page replaces the file; a step on code brings both windows back"] = function()
  local w = walk("Plain.", { ONE, FLOWS, TWELVE, LAST }, true)
  w.groups[1].summary = "The two flows."
  call("explain", w)
  wait_page({ "# Overview", "", "Nums", "", "Plain." }, "Overview")
  e.type(child, "]s")
  wait_no_page()
  wait_note("About one.")
  -- A modified file: both windows, its winbar.
  eq(wait_file("nums.lua"), { shown = "nums.lua", old = true, new = true, colored = 0 })
  eq(
    child.lua("return vim.wo[require('duet.review.ui').current():windows().new].winbar"):find("nums.lua", 1, true)
      ~= nil,
    true
  )
  -- The text step: the page in place of the file, its name in the winbar, no marker in it.
  e.type(child, "]s")
  local p = wait_page(FLOWS_PAGE, "Step 1.2 · Flows")
  in_diff_area(p)
  eq({ p.virt, diff_shows().shown }, { 0, "none" })
  wait_panel({})
  -- A step on code: the file again, two windows, the step's note in the diff.
  e.type(child, "]s")
  wait_no_page()
  wait_note("About twelve.")
  eq(wait_file("nums.lua"), { shown = "nums.lua", old = true, new = true, colored = 0 })
  wait_panel({})
  -- The last step, a text step.
  e.type(child, "]s")
  wait_page(
    { "# Last", "", "Group 1/1 · Step 4/4 · Core", "", "The two flows.", "", "That is all." },
    "Step 1.4 · Last"
  )
  e.type(child, "[s")
  e.type(child, "[s")
  wait_page(FLOWS_PAGE, "Step 1.2 · Flows")
  close()
end

-- A text step whose page has a heading, a table (a row wider than the window), a code block
-- and a diagram (#778).
local WIDE_ROW = "| a table row wider than the page's window | "
  .. ("it stays one line, as written, cut at the window's edge, never wrapped by duet "):rep(2)
  .. "|"
local RICH = {
  title = "Shapes",
  body = table.concat({
    "## The cases",
    "",
    "| case | what the page does |",
    "| --- | --- |",
    WIDE_ROW,
    "",
    "```lua",
    "local x = 1",
    "```",
    fence({ "graph LR" }),
  }, "\n"),
  attention = "focus",
  reason = "layout",
}
-- RICH's page as its buffer's lines, with markdown on (the fence lines duet writes for the
-- diagram, and the code block's, among them).
local RICH_LINES = {
  "# Shapes",
  "",
  "Group 1/1 · Step 1/3 · Core · **focus**: layout",
  "",
  "## The cases",
  "",
  "| case | what the page does |",
  "| --- | --- |",
  WIDE_ROW,
  "",
  "```lua",
  "local x = 1",
  "```",
  "```",
  "R| graph LR",
  "```",
}

main["a page is a markdown buffer: its head, a heading, a table, a code block and a diagram as written"] = function()
  call("explain", walk("Plain.", { RICH, FIVE }))
  wait_page({ "# Overview", "", "Nums", "", "Plain." }, "Overview")
  e.type(child, "]s")
  local shown = vim.tbl_filter(function(line)
    return not line:find("^```")
  end, RICH_LINES)
  local p = wait_page(shown, "Step 1.1 · Shapes")
  eq(p.lines, RICH_LINES)
  -- The table's wide row one line, wider than the window: cut, with its mark.
  eq(vim.fn.strdisplaywidth(WIDE_ROW) > p.width, true)
  eq(
    child.lua(
      [[
      local win = ...
      local buf = vim.api.nvim_win_get_buf(win)
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page.marks"]
      local marks = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        marks[#marks + 1] = { m[2] + 1, m[4].virt_text[1][1] }
      end
      return {
        filetype = vim.bo[buf].filetype,
        conceallevel = vim.wo[win].conceallevel,
        treesitter = vim.treesitter.highlighter.active[buf] ~= nil,
        marks = marks,
      }
    ]],
      { p.win }
    ),
    { filetype = "markdown", conceallevel = 2, treesitter = true, marks = { { 9, "→" } } }
  )
  close()
end

main["a page between two added files: one window each, only the files colored"] = function()
  local w = {
    title = "Nums",
    overview = "",
    groups = {
      {
        title = "Core",
        steps = {
          { title = "A", body = "About a.", file = "a.lua", line = 1 },
          { title = "Between", body = "Between them." },
          { title = "B", body = "About b.", file = "b.lua", line = 1 },
          REST,
        },
      },
    },
  }
  call("explain", w, { ["a.lua"] = { "a1", "a2" }, ["b.lua"] = { "b1", "b2", "b3" } })
  -- An empty overview: the first step's file, alone and colored.
  eq(wait_file("a.lua"), { shown = "a.lua", old = false, new = true, colored = 1 })
  e.type(child, "]s")
  wait_note("About a.")
  e.type(child, "]s")
  local p = wait_page({ "# Between", "", "Group 1/1 · Step 2/4 · Core", "", "Between them." }, "Step 1.2 · Between")
  in_diff_area(p)
  eq(p.current, true)
  e.type(child, "]s")
  wait_no_page()
  eq(wait_file("b.lua"), { shown = "b.lua", old = false, new = true, colored = 1 })
  wait_note("About b.")
  e.type(child, "[s")
  in_diff_area(wait_page({ "# Between", "", "Group 1/1 · Step 2/4 · Core", "", "Between them." }))
  close()
end

main["drawn on screen: markers and fence lines hidden, a bold span across two rows bold on both"] = function()
  -- 17 words: the 18th, "bold", ends the first row of the page's 89 cells; "span" starts the next.
  local overview = table.concat({
    ("word "):rep(17) .. "**bold span** after, `code` and [a link](https://example.com/x).",
    "```lua",
    "local x = 1",
    "```",
  }, "\n")
  call("explain", walk(overview))
  local float = wait_page({
    "# Overview",
    "",
    "Nums",
    "",
    vim.trim(("word "):rep(17)) .. " **bold",
    "span** after, `code` and [a link](https://example.com/x).",
    "local x = 1",
  })
  local rows, attrs = screen_rows(float)
  eq(vim.list_slice(rows, 1, 7), {
    "# Overview",
    "",
    "Nums",
    "",
    vim.trim(("word "):rep(17)) .. " bold",
    "span after, code and a link.",
    "local x = 1",
  })
  local text = table.concat(rows, "\n")
  eq({ text:find("*", 1, true), text:find("`", 1, true), text:find("example.com", 1, true) }, {})
  -- "bold" (row 5) and "span" (row 6) drawn alike, not as the words around them.
  local bold, plain = attrs[5][#rows[5]], attrs[5][1]
  eq({ bold ~= plain, attrs[6][1] == bold, attrs[6][#"span" + 2] == plain }, { true, true, true })
  close()
end

-- Criterion 9 ----------------------------------------------------------------------------------

main["a renderer that fails for one of two diagrams: its reason and source in place, the other rendered"] = function()
  renderer([[
case "$src" in
  *FAIL*) echo "bad diagram" >&2; exit 3 ;;
esac
printf '%s\n' "$src" | sed 's/^/R| /']])
  local two = "First:\n" .. fence({ "graph LR", "FAIL-->B" }) .. "\nSecond:\n" .. fence({ "graph TD", "C-->D" })
  call("explain", walk(two))
  local float = wait_page({
    "# Overview",
    "",
    "Nums",
    "",
    "First:",
    "diagrams: mmdflux exited with code 3: bad diagram",
    "graph LR",
    "FAIL-->B",
    "Second:",
    "R| graph TD",
    "R| C-->D",
  }, "Overview")
  eq(#float.errors, 1)
  eq(float.lines[float.errors[1]], "diagrams: mmdflux exited with code 3: bad diagram")
  no_notes()
  close()
end

main["a diagram that failed is rendered again when its page is visited again"] = function()
  -- It fails until the case writes the file `ok`.
  renderer([[
if [ ! -f "$DIR/ok" ]; then echo "not yet" >&2; exit 3; fi
printf '%s\n' "$src" | sed 's/^/R| /']])
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page({
    "# Overview",
    "",
    "Nums",
    "",
    "Flow:",
    "diagrams: mmdflux exited with code 3: not yet",
    "graph LR",
    "  A --> B",
    "Done.",
  })
  h.write_file(bin, "ok", "")
  e.type(child, "]s")
  wait_no_page()
  e.type(child, "[s")
  wait_page(OVERVIEW_PAGE, "Overview")
  close()
end

main["a slow renderer: rendering… in place, the text readable; its result keeps the reader's place"] = function()
  -- Each diagram waits for its own gate file, which the case writes.
  renderer([[
case "$src" in
  *S1*) gate="$DIR/go1" ;;
  *) gate="$DIR/go2" ;;
esac
while [ ! -f "$gate" ]; do sleep 0.02; done
printf '%s\n' "$src" | sed 's/^/R| /']])
  local lines = {} ---@type string[]
  for i = 1, 60 do
    lines[i] = "Line " .. i .. "."
  end
  local s1 =
    { title = "S1", body = "Before.\n" .. fence({ "graph S1", "a", "b" }) .. "\n" .. table.concat(lines, "\n") }
  local s2 = { title = "S2", body = fence({ "graph S2" }) }
  call("explain", walk("Plain.", { s1, s2, FIVE }))
  wait_page({ "# Overview", "", "Nums", "", "Plain." })
  -- ]s from the overview's page: the focus in the next one.
  e.type(child, "]s")
  local p =
    wait_page(vim.list_extend({ "# S1", "", "Group 1/1 · Step 1/4 · Core", "", "Before.", "rendering…" }, lines))
  eq(p.current, true)
  -- Scrolled down: "Line 20." at the top.
  local row = child.lua(
    "return vim.fn.index(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), 0, -1, false), 'Line 20.')",
    { p.win }
  )
  child.lua("vim.fn.winrestview({ topline = ..., lnum = ... })", { row + 1, row + 1 })
  h.write_file(bin, "go1", "")
  local rendered = wait_page(
    vim.list_extend(
      { "# S1", "", "Group 1/1 · Step 1/4 · Core", "", "Before.", "R| graph S1", "R| a", "R| b" },
      lines
    )
  )
  eq(rendered.lines[rendered.topline], "Line 20.")
  e.type(child, "]s")
  wait_page({ "# S2", "", "Group 1/1 · Step 2/4 · Core", "", "rendering…" })
  e.type(child, "]s")
  wait_no_page()
  h.write_file(bin, "go2", "")
  -- The render ends (its result kept by the renderer's cache) while a step on code is current.
  h.settle(300)
  eq(page(), nil)
  e.type(child, "[s")
  wait_page({ "# S2", "", "Group 1/1 · Step 2/4 · Core", "", "R| graph S2" })
  close()
end

-- Criterion 10 ---------------------------------------------------------------------------------

main["two diagrams, one in a list item: each in its place, the rest of the list a list"] = function()
  local overview = table.concat({
    "1. **Flow**:",
    "   ```mermaid",
    "   graph TD",
    "   ```",
    "   which shows the call path",
    "2. Next",
    "",
    fence({ "graph LR" }),
  }, "\n")
  call("explain", walk(overview))
  local float = wait_page({
    "# Overview",
    "",
    "Nums",
    "",
    "1. **Flow**:",
    "   R| graph TD",
    "   which shows the call path",
    "2. Next",
    "",
    "R| graph LR",
  }, "Overview")
  -- The two items in one list of the markdown.
  eq(
    child.lua(
      [[
      local buf = vim.api.nvim_win_get_buf(...)
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.treesitter.get_parser(buf, "markdown"):parse(true)
      local function list_of(text)
        local row = vim.fn.index(lines, text)
        local node =
          vim.treesitter.get_node({ bufnr = buf, lang = "markdown", pos = { row, 0 }, ignore_injections = true })
        while node and node:type() ~= "list" do
          node = node:parent()
        end
        return node and { node:range() } or vim.NIL
      end
      local first = list_of("1. **Flow**:")
      return first ~= vim.NIL and vim.deep_equal(first, list_of("2. Next"))
    ]],
      { float.win }
    ),
    true
  )
  local rows = screen_rows(float)
  eq(
    vim.list_slice(rows, 5, 10),
    { "1. Flow:", "   R| graph TD", "   which shows the call path", "2. Next", "", "R| graph LR" }
  )
  close()
end

-- A wide diagram ------------------------------------------------------------------------------

main["a wide diagram: cut at the window's edge, never over the panel; zl scrolls it, → and ←"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide })))
  local p = wait_page({ "# Overview", "", "Nums", "", "R| " .. wide }, "Overview")
  in_diff_area(p)
  eq(p.current, true)
  -- The cut row (the page's fifth shown): → in the window's last text column, nothing at its first.
  wait_cell(p.top + 4, p.left + p.width - 1, "→")
  eq(cell(p.top + 4, p.left), "R")
  e.type(child, "zl")
  eq(page().leftcol, 1)
  -- Scrolled: ← in its first text column, → still in its last.
  wait_cell(p.top + 4, p.left, "←")
  eq(cell(p.top + 4, p.left + p.width - 1), "→")
  e.type(child, "zL")
  eq(page().leftcol > 1, true)
  close()
end

-- gm and the page key -------------------------------------------------------------------------

main["gm does nothing special: no key of duet's in the page or on the file's own buffer"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  eq(child.lua("return vim.fn.maparg('gm', 'n')"), "")
  e.type(child, "gm")
  h.settle(100)
  eq({ page().current, page().title }, { true, "Overview" })
  -- The file's own buffer: nums.lua in the worktree.
  e.type(child, "]s")
  wait_no_page()
  wait_note("About five.")
  focus_diff("new")
  eq(vim.endswith(e.where(child).name, "/nums.lua"), true)
  eq(child.lua("return vim.fn.maparg('gm', 'n')"), "")
  close()
end

-- Criterion 12 ---------------------------------------------------------------------------------

main["an empty overview: no page there, the title in the panel, the panel focused; a text step's page"] = function()
  call("explain", walk("", { { title = "Why", body = "Because." }, FIVE }))
  wait_panel({ "Nums" })
  h.settle(200)
  eq(page(), nil)
  eq(current_win(), child.lua("return require('duet.review.ui').current():panel_window()"))
  -- ]s on the panel to a text step: the focus in its page.
  e.type(child, "]s")
  wait_page({ "# Why", "", "Group 1/1 · Step 1/3 · Core", "", "Because." }, "Step 1.1 · Why")
  eq(page().current, true)
  wait_panel({})
  close()
end

-- Criterion 14 ---------------------------------------------------------------------------------

main["wrapped again on a resize, to the window's width; in the review's tab; goes with it"] = function()
  call("explain", walk(vim.trim(("word "):rep(60))))
  ---The page once its rows of words are wrapped to its width: all 60 words, no row wider.
  ---@return table|nil
  local function wrapped()
    local got = page()
    if not (got and got.shown[3] == "Nums" and got.shown[4] == "") then
      return nil
    end
    local words = 0
    for i = 5, #got.shown do
      local line = got.shown[i]
      if vim.fn.strdisplaywidth(line) > got.width then
        return nil
      end
      words = words + #vim.split(line, " ", { trimempty = true })
    end
    return words == 60 and got or nil
  end
  assert(h.wait(wrapped, e.TIMEOUT), "not wrapped: " .. vim.inspect(page()))
  local p = assert(wrapped())
  in_diff_area(p)
  local review_tab = p.tab
  -- Another tab and back: the page in the review's tab.
  e.cmd(child, "tabfirst")
  e.cmd(child, "tablast")
  p = wait_page(p.shown)
  eq(p.tab, review_tab)
  -- A smaller editor: wrapped to the narrower window, right of the panel.
  child.o.columns = 80
  child.o.lines = 30
  eq(
    h.wait(function()
      local got = wrapped()
      return got ~= nil and got.width < p.width and #got.shown > #p.shown and got.left >= got.panel_right
    end, e.TIMEOUT),
    true
  )
  close()
  wait_no_page()
  eq(child.lua("return _G.page_buffers()"), 0)
end

main["wrapped again on a resize: the source line at the top of the view stays at its top"] = function()
  local paras = {} ---@type string[]
  for n = 1, 30 do
    paras[#paras + 1] = ("Para%d %s"):format(n, vim.trim(("word "):rep(25)))
  end
  call("explain", walk(table.concat(paras, "\n\n")))
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil and got.shown[5] ~= nil and vim.startswith(got.shown[5], "Para1 ")
    end, e.TIMEOUT),
    true
  )
  -- The reader in the page (focused when the explanation opens), Para20's first row at the top.
  eq(page().current, true)
  e.type(child, "/Para20 <CR>", "zt")
  ---The line at the top of the page's view.
  ---@return string
  local function top()
    local got = assert(page())
    return got.lines[got.topline]
  end
  eq(vim.startswith(top(), "Para20 "), true)
  local p = assert(page())
  -- A narrower editor: the text wrapped to more rows, Para20's first row still at the top.
  child.o.columns = 80
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil and #got.lines > #p.lines
    end, e.TIMEOUT),
    true
  )
  eq(vim.startswith(top(), "Para20 "), true)
  eq(page().topline > p.topline, true)
  close()
end

main["a diagram on a list item's line: the bullet on its first row, on screen"] = function()
  call("explain", walk(table.concat({ "- First", "- ```mermaid", "  graph TD", "  ```", "- Last" }, "\n")))
  local float = wait_page({ "# Overview", "", "Nums", "", "- First", "  R| graph TD", "- Last" }, "Overview")
  local rows = screen_rows(float)
  eq(vim.list_slice(rows, 5, 7), { "- First", "- R| graph TD", "- Last" })
  close()
end

main["a wide diagram after a resize: still cut at the narrower window's edge, right of the panel"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide, "B" })))
  local p = wait_page({ "# Overview", "", "Nums", "", "R| " .. wide, "R| B" })
  wait_cell(p.top + 4, p.left + p.width - 1, "→")
  child.o.columns = 90
  child.o.lines = 30
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil
        and got.width < p.width
        and got.left >= got.panel_right
        and cell(got.top + 4, got.left + got.width - 1) == "→"
    end, e.TIMEOUT),
    true
  )
  close()
end

main["closes with Q"] = function()
  call("explain", walk(OVERVIEW))
  wait_page(OVERVIEW_PAGE)
  e.cmd(child, "wincmd t")
  e.type(child, "Q")
  answer()
  wait_no_page()
  eq(child.lua("return _G.page_buffers()"), 0)
end

main["closes with :tabclose"] = function()
  call("explain", walk(OVERVIEW))
  wait_page(OVERVIEW_PAGE)
  e.cmd(child, "tabclose")
  answer()
  wait_no_page()
  eq(child.lua("return _G.page_buffers()"), 0)
end

-- The page key is gone -------------------------------------------------------------------------

main["review.explain.page and review.explain.diagram are unknown options"] = function()
  child.lua("require('duet').setup({ agent = 'claude', review = { explain = { page = 'gm' } } })")
  local notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] unknown option(s): review.explain.page")
  child.lua("require('duet').setup({ agent = 'claude', review = { explain = { diagram = 'gD' } } })")
  notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] unknown option(s): review.explain.diagram")
end

-- Criterion 9: no renderer ---------------------------------------------------------------------

local off = new_set({ diagrams = { cmd = false } })
T["no renderer"] = off

off["diagrams.cmd = false: the reason in DuetDiagramError, then the source; no notification"] = function()
  call("explain", walk(OVERVIEW))
  local float = wait_page({
    "# Overview",
    "",
    "Nums",
    "",
    "Flow:",
    "diagrams: rendering is off (diagrams.cmd = false)",
    "graph LR",
    "  A --> B",
    "Done.",
  })
  eq(float.lines[float.errors[1]], "diagrams: rendering is off (diagrams.cmd = false)")
  wait_panel({})
  no_notes()
  close()
end

-- Criterion 13 ---------------------------------------------------------------------------------

local plain = new_set({ review = { explain = { markdown = false } } })
T["markdown off"] = plain

plain["review.explain.markdown = false: the page's text with its markers, its diagram drawn"] = function()
  call("explain", walk("A **b**, `c` and [d](u).\n" .. fence({ "graph LR" })))
  local float = wait_page({ "# Overview", "", "Nums", "", "A **b**, `c` and [d](u).", "R| graph LR" }, "Overview")
  eq(float.lines, float.shown)
  local rows = screen_rows(float)
  eq(vim.list_slice(rows, 1, 6), { "# Overview", "", "Nums", "", "A **b**, `c` and [d](u).", "R| graph LR" })
  close()
end

plain["review.explain.markdown = false: a page of filetype text, as written, no conceal, its diagram drawn"] = function()
  call("explain", walk("Plain.", { RICH, FIVE }))
  wait_page({ "# Overview", "", "Nums", "", "Plain." }, "Overview")
  e.type(child, "]s")
  -- No fence added for the diagram; the code block's fence lines shown.
  local lines = vim.list_slice(RICH_LINES, 1, 13)
  lines[#lines + 1] = "R| graph LR"
  local p = wait_page(lines, "Step 1.1 · Shapes")
  eq(p.lines, lines)
  eq(
    child.lua(
      [[
      local win = ...
      local buf = vim.api.nvim_win_get_buf(win)
      return { vim.bo[buf].filetype, vim.wo[win].conceallevel, vim.treesitter.highlighter.active[buf] == nil }
    ]],
      { p.win }
    ),
    { "text", 0, true }
  )
  close()
end

-- Another review ------------------------------------------------------------------------------

main["request_review: a mermaid fence in its description as written, no page"] = function()
  local description = "See:\n" .. fence({ "graph LR", "A-->B" })
  call("request_review", { description = description })
  wait_panel(vim.split(description, "\n"))
  eq(panel().hints, {})
  h.settle(200)
  eq(page(), nil)
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  answer()
end

-- The page's focus and keys ---------------------------------------------------------------------

---The cursor's line in the page's window.
---@return integer
local function page_line()
  return child.lua("return vim.api.nvim_win_get_cursor(...)[1]", { assert(page()).win })
end

---The review's panel window.
---@return integer
local function panel_win()
  return child.lua("return require('duet.review.ui').current():panel_window()")
end

---Wait until the current window is the diff's new window with the cursor on `line`; fail with
---where the focus is.
---@param line integer
local function wait_diff_line(line)
  local function at()
    return child.lua(
      [[
      local win = require("duet.review.ui").current():windows().new
      return vim.api.nvim_get_current_win() == win and vim.api.nvim_win_get_cursor(win)[1] == ...
    ]],
      { line }
    )
  end
  if not h.wait(at, e.TIMEOUT) then
    error(
      "not in the diff on line "
        .. line
        .. ": "
        .. vim.inspect(child.lua("return { vim.api.nvim_buf_get_name(0), vim.api.nvim_win_get_cursor(0) }")),
      2
    )
  end
end

---Whether the panel has the line `label` marked reviewed.
---@param label string
---@return boolean
local function reviewed(label)
  return child.lua(
    [[
    local view = require("duet.review.ui").current()
    local mark, label = ...
    for _, line in ipairs(vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)) do
      if line:find(mark, 1, true) and line:find(label, 1, true) then
        return true
      end
    end
    return false
  ]],
    { h.glyph(0xEAB2), label }
  )
end

-- Text steps in two groups, around a step on code.
local WHY = { title = "Why", body = "Because." }
local HOW = { title = "How", body = "Like so." }
local WHY_PAGE = { "# Why", "", "Group 1/2 · Step 1/2 · One", "", "Because." }
local HOW_PAGE = { "# How", "", "Group 2/2 · Step 1/2 · Two", "", "Like so." }
local GROUPS = {
  title = "Nums",
  overview = OVERVIEW,
  groups = { { title = "One", steps = { WHY, FIVE } }, { title = "Two", steps = { HOW, REST } } },
}

main["opens focused: j, <C-d> and / move in the page; q submits from it"] = function()
  local lines = {} ---@type string[]
  for i = 1, 80 do
    lines[i] = "Line " .. i .. "."
  end
  call("explain", walk(table.concat(lines, "\n"), { FIVE }))
  wait_page(vim.list_extend({ "# Overview", "", "Nums", "" }, vim.deepcopy(lines)), "Overview")
  -- No other key first: the focus is in the page, its cursor on its first line shown.
  eq(page().current, true)
  local first = page_line()
  eq(assert(page()).lines[first], "# Overview")
  e.type(child, "j")
  eq(page_line(), first + 1)
  e.type(child, "<C-d>")
  eq(page_line() > first + 1, true)
  eq(page().topline > 1, true)
  e.type(child, "/Line 70\\.<CR>")
  eq(assert(page()).lines[page_line()], "Line 70.")
  -- q: the review's submit, as in the diff: the review closes, the call answered.
  e.type(child, "q")
  eq(answer(), APPROVED)
  wait_no_page()
  eq(child.lua("return require('duet.review.ui').current() == nil"), true)
end

main["Q in a page discards, as in the diff"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  e.type(child, "Q")
  eq(answer(), "The user closed the review without comments.")
  wait_no_page()
  eq(child.lua("return _G.page_buffers()"), 0)
end

main["a and A in a page: a page cannot be annotated, nothing changes"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  e.type(child, "a")
  e.type(child, "A")
  local refused = 0
  for _, n in ipairs(e.notes(child)) do
    if n.msg:find("explanation: a page cannot be annotated", 1, true) then
      refused = refused + 1
    end
  end
  eq(refused, 2)
  -- No input opened, the page still focused, no annotation: q approves.
  eq(
    { floats(), page().current, child.lua("return #require('duet.review.ui').current():annotations()") },
    { 0, true, 0 }
  )
  e.type(child, "q")
  eq(answer(), APPROVED)
end

main["]s from the page to a step on code: the diff focused on its line; [s back: the page focused"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  e.type(child, "]s")
  wait_no_page()
  wait_diff_line(5)
  e.type(child, "[s")
  wait_page(OVERVIEW_PAGE, "Overview")
  eq(page().current, true)
  close()
end

main["in a page: ]g, [g, r and gR as in the diff; <CR> on a page's entry focuses it"] = function()
  call("explain", GROUPS)
  wait_page(OVERVIEW_PAGE)
  -- ]g from the overview's page: group One's first step, a text step, its page focused.
  e.type(child, "]g")
  wait_page(WHY_PAGE, "Step 1.1 · Why")
  eq(page().current, true)
  -- From page to page: the focus stays in it.
  e.type(child, "]g")
  wait_page(HOW_PAGE, "Step 2.1 · How")
  eq(page().current, true)
  e.type(child, "[g")
  wait_page(WHY_PAGE, "Step 1.1 · Why")
  eq(page().current, true)
  -- r: the step reviewed, on to the next one, a step on code: the diff focused on its line.
  e.type(child, "r")
  wait_no_page()
  wait_diff_line(5)
  eq(reviewed("1.1 Why"), true)
  e.type(child, "[s")
  wait_page(WHY_PAGE, "Step 1.1 · Why")
  eq(page().current, true)
  -- gR: group One reviewed, on to the next group not reviewed, its page focused.
  e.type(child, "gR")
  wait_page(HOW_PAGE, "Step 2.1 · How")
  eq(page().current, true)
  eq(reviewed("One"), true)
  -- <CR> on a page's panel entry: the focus in the page.
  e.cmd(child, "wincmd t")
  eq(current_win(), panel_win())
  e.search(child, "1.1 Why")
  e.type(child, "<CR>")
  wait_page(WHY_PAGE, "Step 1.1 · Why")
  eq(page().current, true)
  eq(bridge:response(1), nil)
  close()
end

main["a click on a page's panel entry shows it, the focus staying in the panel"] = function()
  call("explain", GROUPS)
  wait_page(OVERVIEW_PAGE)
  e.cmd(child, "wincmd t")
  e.click_panel(child, "1.1 Why")
  local p = wait_page(WHY_PAGE, "Step 1.1 · Why")
  in_diff_area(p)
  eq(p.current, false)
  eq(current_win(), panel_win())
  close()
end

main["<Tab>, <S-Tab> and R in a page as in the diff; <C-o> leaves the page in its window"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE, "Overview")
  eq(page().current, true)
  -- <C-o>: no jump puts another buffer in the page's window.
  e.type(child, "<C-o>")
  h.settle(100)
  eq({ page().current, page().title, child.lua("return require('duet.review.ui').current():page_shown()") }, {
    true,
    "Overview",
    true,
  })
  -- R: the files listed again, the page kept.
  local listed = child.lua("return tostring(require('duet.review.ui').current().files)")
  e.type(child, "R")
  eq(
    h.wait(function()
      return child.lua("return tostring(require('duet.review.ui').current().files)") ~= listed
    end, e.TIMEOUT),
    true
  )
  eq(page().title, "Overview")
  -- <Tab>: the next file (nums.lua, the only one) in place of the page.
  e.type(child, "<Tab>")
  wait_no_page()
  eq(wait_file("nums.lua"), { shown = "nums.lua", old = true, new = true, colored = 0 })
  -- The step on nums.lua, then [s back to the overview's page: <S-Tab> leaves it too.
  e.type(child, "]s")
  wait_note("About five.")
  e.type(child, "[s")
  wait_page(OVERVIEW_PAGE, "Overview")
  e.type(child, "<S-Tab>")
  wait_no_page()
  eq(wait_file("nums.lua").shown, "nums.lua")
  close()
end

main["r on a page with a failed diagram marks the step, its render not started again"] = function()
  -- Each render counted (a line in the file `count`), each one failing.
  renderer([[
echo x >> "$DIR/count"
echo "bad" >&2; exit 3]])
  local why = { title = "Why", body = fence({ "graph LR" }) }
  -- ONE and TWELVE cover both changes: the text step is the last.
  call("explain", walk("Plain.", { ONE, TWELVE, why }, true))
  wait_page({ "# Overview", "", "Nums", "", "Plain." })
  e.type(child, "]s")
  wait_no_page()
  e.type(child, "]s", "]s")
  local failed =
    { "# Why", "", "Group 1/1 · Step 3/3 · Core", "", "diagrams: mmdflux exited with code 3: bad", "graph LR" }
  wait_page(failed, "Step 1.3 · Why")
  ---How many renders ran.
  ---@return integer
  local function renders()
    return #vim.fn.readfile(vim.fs.joinpath(bin, "count"))
  end
  local before = renders()
  -- r on the last step: reviewed, the page stays; again: not reviewed.
  e.type(child, "r")
  eq(
    h.wait(function()
      return reviewed("1.3 Why")
    end, e.TIMEOUT),
    true
  )
  e.type(child, "r")
  eq(
    h.wait(function()
      return not reviewed("1.3 Why")
    end, e.TIMEOUT),
    true
  )
  h.settle(300)
  eq({ renders(), page().shown }, { before, failed })
  close()
end

main["an empty overview from a page: the page goes, the first step's file in its place"] = function()
  -- The first step is a text step: its page; [s back to the empty overview.
  call("explain", walk("", { { title = "Why", body = "Because." }, FIVE }))
  wait_panel({ "Nums" })
  eq(page(), nil)
  e.type(child, "]s")
  wait_page({ "# Why", "", "Group 1/1 · Step 1/3 · Core", "", "Because." }, "Step 1.1 · Why")
  e.type(child, "[s")
  wait_no_page()
  eq(wait_file("nums.lua"), { shown = "nums.lua", old = true, new = true, colored = 0 })
  -- The focus in the diff, as a step key gives it.
  eq(current_win(), child.lua("return require('duet.review.ui').current():windows().new"))
  wait_panel({ "Nums" })
  close()
end

main["? in the page lists the explanation's keys, no page key"] = function()
  call("explain", walk(OVERVIEW))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  e.type(child, "?")
  local notes = e.notes(child)
  local help = notes[#notes].msg
  eq({ help:find("\n  ]s ", 1, true) ~= nil, help:find("gm", 1, true) }, { true, nil })
  eq(page().current, true)
  close()
end

-- The key guard ---------------------------------------------------------------------------------

local guarded = new_set({ review = { key_guard_ms = 60000 } })
T["review.key_guard_ms"] = guarded

guarded["keys typed while the review opens are ignored in the page too"] = function()
  local lines = {} ---@type string[]
  for i = 1, 40 do
    lines[i] = "Line " .. i .. "."
  end
  call("explain", walk(table.concat(lines, "\n"), { FIVE }))
  wait_page(vim.list_extend({ "# Overview", "", "Nums", "" }, vim.deepcopy(lines)), "Overview")
  eq(page().current, true)
  local first = page_line()
  e.type(child, "G")
  e.type(child, "q")
  e.type(child, "]s")
  if
    not h.wait(function()
      for _, n in ipairs(e.notes(child)) do
        if n.msg:find("keys ignored", 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error("no notice: " .. vim.inspect(e.notes(child)))
  end
  eq(#vim.tbl_filter(function(note)
    return note.msg:find("keys ignored", 1, true) ~= nil
  end, e.notes(child)), 1)
  -- The page still open and focused, its cursor where it opened.
  eq(page().current, true)
  eq(page_line(), first)
  eq(bridge:response(1), nil)
  e.cmd(child, "tabclose")
  answer()
end

return T
