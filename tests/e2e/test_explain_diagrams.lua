-- Acceptance tests of an explanation's pages (issues #579, #745): the agent calls the MCP tool
-- `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent. The
-- overview and a text step are shown on a page, a float over the diff with their whole text, its
-- markdown drawn and each ```mermaid fence's diagram in its place, rendered by a fake renderer:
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
local OVERVIEW_PAGE = { "Nums", "", "Flow:", "R| graph LR", "R|   A --> B", "Done." }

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

---Commit OLD as nums.lua and write NEW in the project, run `:Duet` and start the bridge for its
---session. The review's keys on the file's own buffer follow <LocalLeader>, here `,`.
local function connect()
  h.git_repo({
    { files = { ["nums.lua"] = OLD }, message = "initial" },
    { files = { ["nums.lua"] = NEW } },
  }, { root = child.project })
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call `tool` with `args` as call 1; wait until the review shows nums.lua.
---@param tool string
---@param args table
local function call(tool, args)
  connect()
  bridge:request(1, "tools/call", { name = tool, arguments = args })
  if
    not h.wait(function()
      return child.lua([[
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "nums.lua" and view:panel_window() ~= nil
    ]])
    end, e.TIMEOUT)
  then
    error("no review shows nums.lua", 2)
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

-- In the child: `_G.page()` gives the page float of the current review's tab, else of any tab,
-- as data (nil without one): its window, tab, buffer lines, the lines shown (`shown`: those the
-- markdown hides, the fence lines, left out), title, position and size (its border's outer box:
-- one cell each side), whether it is current, the rows (1-based, of `lines`) in DuetDiagramError
-- and the diff area (the review's diff windows' box, winbars included); `_G.page_buffers()` how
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
    local title = ""
    for _, chunk in ipairs(config.title or {}) do
      title = title .. chunk[1]
    end
    local errors = {}
    local ns = vim.api.nvim_get_namespaces()["duet.explain.page"]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if m[4].hl_group == "DuetDiagramError" then
        errors[#errors + 1] = m[2] + 1
      end
    end
    -- The border's cells: none without one (a border of empty strings).
    local edge = 0
    for _, part in ipairs(type(config.border) == "table" and config.border or {}) do
      if (type(part) == "table" and part[1] or part) ~= "" then
        edge = 2
      end
    end
    local area = vim.NIL
    local view = require("duet.review.ui").current(vim.api.nvim_win_get_tabpage(win))
    if view then
      local top, left, bottom, right
      for _, w in pairs(view:windows()) do
        local p = vim.api.nvim_win_get_position(w)
        local info = vim.fn.getwininfo(w)[1]
        top = math.min(top or p[1], p[1])
        left = math.min(left or p[2], p[2])
        bottom = math.max(bottom or 0, p[1] + info.height + info.winbar)
        right = math.max(right or 0, p[2] + info.width)
      end
      area = { top = top, left = left, bottom = bottom, right = right }
    end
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
      title = vim.trim(title),
      top = pos[1],
      left = pos[2],
      bottom = pos[1] + config.height + edge,
      right = pos[2] + config.width + edge,
      width = config.width,
      height = config.height,
      bordered = edge > 0,
      current = vim.api.nvim_get_current_win() == win,
      errors = errors,
      leftcol = vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end),
      topline = vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().topline
      end),
      area = area,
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

---The page float as data (see PRELUDE), nil without one.
---@return table|nil
local function page()
  child.lua(PRELUDE)
  local got = child.lua("return _G.page()")
  return got ~= vim.NIL and got or nil
end

---Wait until the page shows `shown` (its lines as shown; and, given, the title `title`); fail
---with what it shows.
---@param shown string[]
---@param title? string
---@return table float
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

---Wait until there is no page; fail with the one there is.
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

---The float's box is inside the diff area.
---@param float table
local function inside(float)
  local a = float.area
  eq(
    { float.top >= a.top, float.left >= a.left, float.bottom <= a.bottom, float.right <= a.right },
    { true, true, true, true }
  )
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

---The text rows of the page's float on the child's screen (inside its border), trailing blanks
---dropped, and the attributes of their cells.
---@param float table
---@return string[] rows
---@return string[][] attrs
local function screen_rows(float)
  child.lua("vim.cmd('redraw')")
  local shot = child.get_screenshot()
  local rows, attrs = {}, {}
  local edge = float.bordered and 1 or 0
  for r = float.top + edge, float.top + edge + float.height - 1 do
    local text = table.concat(vim.list_slice(shot.text[r + 1], float.left + edge + 1, float.left + edge + float.width))
    rows[#rows + 1] = (text:gsub("%s+$", ""))
    attrs[#attrs + 1] = vim.list_slice(shot.attr[r + 1], float.left + edge + 1, float.left + edge + float.width)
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

-- Criteria 1, 3 and 4 --------------------------------------------------------------------------

main["the overview's page: its text and diagram in order, one float, focused, no description"] = function()
  -- No REST: the two changed lines are not covered.
  call("explain", walk(OVERVIEW, { FIVE }, true))
  local float =
    wait_page({ "Nums", "2 changes not covered", "", "Flow:", "R| graph LR", "R|   A --> B", "Done." }, "Overview")
  inside(float)
  eq(float.tab, child.lua("return vim.api.nvim_get_current_tabpage()"))
  eq(floats(), 1)
  -- The focus in the page; the panel has no description.
  eq(page().current, true)
  wait_panel({})
  eq(panel().hints, {})
  -- duet's own lines in DuetExplainPageHead, the agent's not.
  eq(
    child.lua(
      [[
      local buf = vim.api.nvim_win_get_buf(...)
      local ns = vim.api.nvim_get_namespaces()["duet.explain.page"]
      local rows = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        if m[4].hl_group == "DuetExplainPageHead" then
          rows[#rows + 1] = vim.api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1]
        end
      end
      return { rows, vim.bo[buf].filetype }
    ]],
      { float.win }
    ),
    { { "Nums", "2 changes not covered" }, "duet_explain_page" }
  )
  -- The float is no review window, nor a code window.
  eq(
    child.lua(
      "return { require('duet.review.ui').is_review_window(...), require('duet.util').is_code_window(...) }",
      { float.win, float.win }
    ),
    { false, false }
  )
  no_notes()
  close()
  wait_no_page()
end

-- Criteria 2 and 3 -----------------------------------------------------------------------------

local FLOWS = {
  title = "Flows",
  body = "One:\n" .. fence({ "graph LR", "A-->B" }) .. "\nTwo:\n\n" .. fence({ "graph TD", "C-->D" }),
  attention = "focus",
  reason = "the order",
}
local FLOWS_PAGE = {
  "Group 1/1 · Step 2/4",
  "Core › Flows [focus: the order]",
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

main["a text step between steps on code and as the last step: its page; a step on code closes it"] = function()
  local w = walk("Plain.", { ONE, FLOWS, TWELVE, LAST }, true)
  w.groups[1].summary = "The two flows."
  call("explain", w)
  wait_page({ "Nums", "", "Plain." }, "Overview")
  e.type(child, "]s")
  wait_no_page()
  wait_note("About one.")
  e.type(child, "]s")
  wait_page(FLOWS_PAGE, "Step 1.2")
  wait_panel({})
  eq(floats(), 1)
  -- A step on code: the page closes, its note in the diff.
  e.type(child, "]s")
  wait_no_page()
  wait_note("About twelve.")
  wait_panel({})
  -- The last step, a text step.
  e.type(child, "]s")
  wait_page({ "Group 1/1 · Step 4/4", "Core › Last", "The two flows.", "", "That is all." }, "Step 1.4")
  e.type(child, "[s")
  e.type(child, "[s")
  wait_page(FLOWS_PAGE, "Step 1.2")
  close()
end

-- Criterion 5 ----------------------------------------------------------------------------------

main["drawn on screen: markers and fence lines hidden, a bold span across two rows bold on both"] = function()
  -- 16 words: the 17th, "bold", ends the first row of 88 cells; "span" starts the next.
  local overview = table.concat({
    ("word "):rep(16) .. "**bold span** after, `code` and [a link](https://example.com/x).",
    "```lua",
    "local x = 1",
    "```",
  }, "\n")
  call("explain", walk(overview))
  local float = wait_page({
    "Nums",
    "",
    vim.trim(("word "):rep(16)) .. " **bold",
    "span** after, `code` and [a link](https://example.com/x).",
    "local x = 1",
  })
  local rows, attrs = screen_rows(float)
  eq(vim.list_slice(rows, 1, 5), {
    "Nums",
    "",
    vim.trim(("word "):rep(16)) .. " bold",
    "span after, code and a link.",
    "local x = 1",
  })
  local text = table.concat(rows, "\n")
  eq({ text:find("*", 1, true), text:find("`", 1, true), text:find("example.com", 1, true) }, {})
  -- "bold" (row 3) and "span" (row 4) drawn alike, not as the words around them.
  local bold, plain = attrs[3][#rows[3]], attrs[3][1]
  eq({ bold ~= plain, attrs[4][1] == bold, attrs[4][#"span" + 2] == plain }, { true, true, true })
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
  e.type(child, "]s")
  local float =
    wait_page(vim.list_extend({ "Group 1/1 · Step 1/4", "Core › S1", "", "Before.", "rendering…" }, lines))
  -- Into the page, scrolled down: "Line 20." at the top.
  focus_diff("old")
  e.type(child, "gm")
  eq(page().current, true)
  local row = child.lua(
    "return vim.fn.index(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(...), 0, -1, false), 'Line 20.')",
    { float.win }
  )
  child.lua("vim.fn.winrestview({ topline = ..., lnum = ... })", { row + 1, row + 1 })
  h.write_file(bin, "go1", "")
  local rendered = wait_page(
    vim.list_extend({ "Group 1/1 · Step 1/4", "Core › S1", "", "Before.", "R| graph S1", "R| a", "R| b" }, lines)
  )
  eq(rendered.lines[rendered.topline], "Line 20.")
  e.type(child, "q")
  e.type(child, "]s")
  wait_page({ "Group 1/1 · Step 2/4", "Core › S2", "", "rendering…" })
  e.type(child, "]s")
  wait_no_page()
  h.write_file(bin, "go2", "")
  -- The render ends (its result kept by the renderer's cache) while a step on code is current.
  h.settle(300)
  eq(page(), nil)
  e.type(child, "[s")
  wait_page({ "Group 1/1 · Step 2/4", "Core › S2", "", "R| graph S2" })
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
    vim.list_slice(rows, 3, 8),
    { "1. Flow:", "   R| graph TD", "   which shows the call path", "2. Next", "", "R| graph LR" }
  )
  close()
end

-- Criterion 8: gm, a wide diagram -------------------------------------------------------------

main["gm from the diff moves into the page, zl scrolls a wide diagram, q closes it, back to the diff"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide })))
  -- Wider than the editor: over the panel up to the editor's left edge, its right edge the diff
  -- area's; still cut, the title says it scrolls (focused: without the page key, which closes it).
  local float = wait_page({ "Nums", "", "R| " .. wide }, "Overview · zl/zh scroll")
  eq({ float.left, float.right, float.top }, { 0, float.area.right, float.area.top })
  eq(float.left < float.area.left, true)
  -- The cut row (the page's third): → in the float's last text column, nothing at its first.
  wait_cell(float.top + 3, float.right - 2, "→")
  eq(cell(float.top + 3, float.left + 1), "R")
  local old = focus_diff("old")
  -- Out of it: the title names the key that moves back in.
  wait_page({ "Nums", "", "R| " .. wide }, "Overview · gm, zl/zh scroll")
  e.type(child, "gm")
  eq(page().current, true)
  wait_page({ "Nums", "", "R| " .. wide }, "Overview · zl/zh scroll")
  e.type(child, "zl")
  eq(page().leftcol, 1)
  -- Scrolled: ← in its first text column, → still in its last.
  wait_cell(float.top + 3, float.left + 1, "←")
  eq(cell(float.top + 3, float.right - 2), "→")
  e.type(child, "zL")
  eq(page().leftcol > 1, true)
  e.type(child, "q")
  eq(current_win(), old)
  -- Closed for this visit; the review stays, nothing submitted.
  wait_no_page()
  eq(bridge:response(1), nil)
  close()
end

main["a diagram wider than the diff area: widened over the panel as far as it needs, not cut"] = function()
  local line = "R| " .. ("B"):rep(100)
  call("explain", walk(fence({ ("B"):rep(100) })))
  local float = wait_page({ "Nums", "", line }, "Overview")
  -- Its right edge the diff area's, its left over the panel, as wide as the line.
  eq(float.right, float.area.right)
  eq(float.left < float.area.left, true)
  eq(float.right - float.left, #line + 2)
  -- Not cut: no marker, the line's last cell shown.
  wait_cell(float.top + 3, float.right - 2, "B")
  eq(cell(float.top + 3, float.left + 1), "R")
  close()
end

-- Criterion 11 ---------------------------------------------------------------------------------

main["closed for a visit (gm in it, :q): the next page opens, this one when visited again; gm, <CR> focused"] = function()
  local more = { title = "More", body = fence({ "graph TB", "X-->Y" }) }
  local more_page = { "Group 1/1 · Step 1/3", "Core › More", "", "R| graph TB", "R| X-->Y" }
  call("explain", walk(OVERVIEW, { more, FIVE }))
  wait_page(OVERVIEW_PAGE)
  local old = focus_diff("old")
  e.type(child, "gm")
  eq(page().current, true)
  e.type(child, "gm")
  wait_no_page()
  eq(current_win(), old)
  -- A resize, entering the review's tab again: still closed.
  child.o.columns = 110
  e.cmd(child, "tabfirst")
  e.cmd(child, "tablast")
  h.settle(200)
  eq(page(), nil)
  -- The next page opens, and this one again when it is visited again.
  e.type(child, "]s")
  wait_page(more_page, "Step 1.1")
  e.type(child, "[s")
  wait_page(OVERVIEW_PAGE, "Overview")
  -- :q in it, then gm from the diff opens it at once, focused.
  focus_diff("old")
  e.type(child, "gm")
  e.cmd(child, "quit")
  wait_no_page()
  focus_diff("old")
  e.type(child, "gm")
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  -- <C-w>c in it, then <CR> on its panel entry: open again, focused.
  e.type(child, "<C-w>c")
  wait_no_page()
  e.cmd(child, "wincmd t")
  e.search(child, "Overview")
  e.type(child, "<CR>")
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  close()
end

main["gm on the file's own buffer as on the review's; on a step with no page, a message"] = function()
  call("explain", walk(OVERVIEW, { FIVE }))
  wait_page(OVERVIEW_PAGE)
  local new = focus_diff("new")
  -- The file's own buffer: nums.lua in the worktree.
  eq(vim.endswith(e.where(child).name, "/nums.lua"), true)
  e.type(child, "gm")
  eq(page().current, true)
  e.type(child, "gm")
  wait_no_page()
  eq(current_win(), new)
  -- Closed: gm opens it again, focused.
  e.type(child, "gm")
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  -- A step on code: no page, a message, nothing opens.
  e.type(child, "]s")
  wait_no_page()
  e.type(child, "gm")
  if
    not h.wait(function()
      for _, n in ipairs(e.notes(child)) do
        if n.msg:find("explanation: no page here", 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error("no message: " .. vim.inspect(e.notes(child)))
  end
  eq(page(), nil)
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
  wait_page({ "Group 1/1 · Step 1/3", "Core › Why", "", "Because." }, "Step 1.1")
  eq(page().current, true)
  wait_panel({})
  close()
end

-- Criterion 14 ---------------------------------------------------------------------------------

main["wrapped again on a resize, within the diff area; only in the review's tab; goes with it"] = function()
  call("explain", walk(vim.trim(("word "):rep(60))))
  ---The page once its rows of words are wrapped to its width: all 60 words, no row wider.
  ---@return table|nil
  local function wrapped()
    local got = page()
    if not (got and got.shown[1] == "Nums" and got.shown[2] == "") then
      return nil
    end
    local words = 0
    for i = 3, #got.shown do
      local line = got.shown[i]
      if vim.fn.strdisplaywidth(line) > got.width then
        return nil
      end
      words = words + #vim.split(line, " ", { trimempty = true })
    end
    return words == 60 and got or nil
  end
  assert(h.wait(wrapped, e.TIMEOUT), "not wrapped: " .. vim.inspect(page()))
  local float = assert(wrapped())
  inside(float)
  local review_tab = float.tab
  -- Another tab: the float shows only in the review's.
  e.cmd(child, "tabfirst")
  eq(floats(), 0)
  e.cmd(child, "tablast")
  float = wait_page(float.shown)
  eq(float.tab, review_tab)
  -- A smaller editor: wrapped to the narrower diff area, inside it.
  child.o.columns = 80
  child.o.lines = 30
  eq(
    h.wait(function()
      local got = wrapped()
      return got ~= nil
        and got.area.right < float.area.right
        and #got.shown > #float.shown
        and got.left >= got.area.left
        and got.right <= got.area.right
        and got.bottom <= got.area.bottom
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
      return got ~= nil and got.shown[3] ~= nil and vim.startswith(got.shown[3], "Para1 ")
    end, e.TIMEOUT),
    true
  )
  -- The reader in the page, Para20's first row at the top of the view.
  focus_diff("old")
  e.type(child, "gm")
  eq(page().current, true)
  e.type(child, "/Para20 <CR>", "zt")
  ---The line at the top of the page's view.
  ---@return string
  local function top()
    local got = assert(page())
    return got.lines[got.topline]
  end
  eq(vim.startswith(top(), "Para20 "), true)
  local float = assert(page())
  -- A narrower editor: the text wrapped to more rows, Para20's first row still at the top.
  child.o.columns = 80
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil and #got.lines > #float.lines
    end, e.TIMEOUT),
    true
  )
  eq(vim.startswith(top(), "Para20 "), true)
  eq(page().topline > float.topline, true)
  close()
end

main["a diagram on a list item's line: the bullet on its first row, on screen"] = function()
  call("explain", walk(table.concat({ "- First", "- ```mermaid", "  graph TD", "  ```", "- Last" }, "\n")))
  local float = wait_page({ "Nums", "", "- First", "  R| graph TD", "- Last" }, "Overview")
  local rows = screen_rows(float)
  eq(vim.list_slice(rows, 3, 5), { "- First", "- R| graph TD", "- Last" })
  close()
end

main["a wide diagram after a resize: over the panel from the editor's left edge"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide, "B" })))
  local float = wait_page({ "Nums", "", "R| " .. wide, "R| B" })
  eq({ float.left, float.top, float.right }, { 0, float.area.top, float.area.right })
  child.o.columns = 90
  child.o.lines = 30
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil
        and got.area.right < float.area.right
        and got.left == 0
        and got.top == got.area.top
        and got.right == got.area.right
        and got.bottom <= got.area.bottom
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

main["'winborder' none: no border nor title, laid out again on a resize"] = function()
  if child.fn.exists("+winborder") == 0 then
    MiniTest.skip("no 'winborder' in this Neovim")
  end
  child.o.winborder = "none"
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide })))
  local float = wait_page({ "Nums", "", "R| " .. wide })
  -- Over the panel, wider than the editor: from its left edge; no title, the cut row marked.
  eq({ float.bordered, float.title, float.right, float.left }, { false, "", float.area.right, 0 })
  wait_cell(float.top + 2, float.right - 1, "→")
  child.o.columns = 90
  eq(
    h.wait(function()
      local got = page()
      return got ~= nil and got.area.right < float.area.right and got.left == 0 and got.right == got.area.right
    end, e.TIMEOUT),
    true
  )
  close()
end

-- The diagram key -------------------------------------------------------------------------------

main["a clash of review.explain.page is reported by setup(); review.explain.diagram is unknown"] = function()
  child.lua("require('duet').setup({ agent = 'claude', review = { explain = { page = 'a' } } })")
  local notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] invalid config: review.explain.page: a is a key of the review")
  child.lua("require('duet').setup({ agent = 'claude', review = { explain = { diagram = 'gD' } } })")
  notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] unknown option(s): review.explain.diagram")
end

local own = new_set({ review = { explain = { page = "gD" } } })
T["a user's key"] = own

own["review.explain.page: the user's key in the page's title, moves into the page and back"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("explain", walk(fence({ wide })))
  wait_page({ "Nums", "", "R| " .. wide }, "Overview · zl/zh scroll")
  local old = focus_diff("old")
  wait_page({ "Nums", "", "R| " .. wide }, "Overview · gD, zl/zh scroll")
  e.type(child, "gD")
  eq(page().current, true)
  e.type(child, "gD")
  wait_no_page()
  eq(current_win(), old)
  -- ? lists the key.
  e.type(child, "?")
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("\n  gD ", 1, true) ~= nil, true)
  close()
end

-- Criterion 9: no renderer ---------------------------------------------------------------------

local off = new_set({ diagrams = { cmd = false } })
T["no renderer"] = off

off["diagrams.cmd = false: the reason in DuetDiagramError, then the source; no notification"] = function()
  call("explain", walk(OVERVIEW))
  local float = wait_page({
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
  local float = wait_page({ "Nums", "", "A **b**, `c` and [d](u).", "R| graph LR" }, "Overview")
  eq(float.lines, float.shown)
  local rows = screen_rows(float)
  eq(vim.list_slice(rows, 1, 4), { "Nums", "", "A **b**, `c` and [d](u).", "R| graph LR" })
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

---The cursor's line in the page's float.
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
local WHY_PAGE = { "Group 1/2 · Step 1/2", "One › Why", "", "Because." }
local HOW_PAGE = { "Group 2/2 · Step 1/2", "Two › How", "", "Like so." }
local GROUPS = {
  title = "Nums",
  overview = OVERVIEW,
  groups = { { title = "One", steps = { WHY, FIVE } }, { title = "Two", steps = { HOW, REST } } },
}

main["opens focused: j, <C-d> and / move in the page; q closes it, back to the panel, the review open"] = function()
  local lines = {} ---@type string[]
  for i = 1, 80 do
    lines[i] = "Line " .. i .. "."
  end
  call("explain", walk(table.concat(lines, "\n"), { FIVE }))
  wait_page(vim.list_extend({ "Nums", "" }, vim.deepcopy(lines)), "Overview")
  -- No other key first: the focus is in the page, its cursor on its first line shown.
  eq(page().current, true)
  local first = page_line()
  eq(assert(page()).lines[first], "Nums")
  e.type(child, "j")
  eq(page_line(), first + 1)
  e.type(child, "<C-d>")
  eq(page_line() > first + 1, true)
  eq(page().topline > 1, true)
  e.type(child, "/Line 70\\.<CR>")
  eq(assert(page()).lines[page_line()], "Line 70.")
  -- q: the page closed, the focus back to the panel, the review still open, nothing submitted.
  e.type(child, "q")
  wait_no_page()
  eq(current_win(), panel_win())
  eq(child.lua("return require('duet.review.ui').current() ~= nil"), true)
  h.settle(200)
  eq(bridge:response(1), nil)
  close()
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
  -- q goes back to the diff it came from.
  e.type(child, "q")
  wait_no_page()
  wait_diff_line(5)
  close()
end

main["in a page: ]g, [g, r and gR as in the diff; <CR> on a page's entry focuses it"] = function()
  call("explain", GROUPS)
  wait_page(OVERVIEW_PAGE)
  -- ]g from the overview's page: group One's first step, a text step, its page focused.
  e.type(child, "]g")
  wait_page(WHY_PAGE, "Step 1.1")
  eq(page().current, true)
  -- From page to page: the focus stays in it.
  e.type(child, "]g")
  wait_page(HOW_PAGE, "Step 2.1")
  eq(page().current, true)
  e.type(child, "[g")
  wait_page(WHY_PAGE, "Step 1.1")
  eq(page().current, true)
  -- r: the step reviewed, on to the next one, a step on code: the diff focused on its line.
  e.type(child, "r")
  wait_no_page()
  wait_diff_line(5)
  eq(reviewed("1.1 Why"), true)
  e.type(child, "[s")
  wait_page(WHY_PAGE, "Step 1.1")
  eq(page().current, true)
  -- gR: group One reviewed, on to the next group not reviewed, its page focused.
  e.type(child, "gR")
  wait_page(HOW_PAGE, "Step 2.1")
  eq(page().current, true)
  eq(reviewed("One"), true)
  -- q back to the window the focus first came from into the pages (the diff, for [s): stepping
  -- from page to page keeps it.
  e.type(child, "q")
  wait_no_page()
  wait_diff_line(5)
  -- <CR> on a page's panel entry: the focus in the page.
  e.cmd(child, "wincmd t")
  eq(current_win(), panel_win())
  e.search(child, "1.1 Why")
  e.type(child, "<CR>")
  wait_page(WHY_PAGE, "Step 1.1")
  eq(page().current, true)
  eq(bridge:response(1), nil)
  close()
end

main["a click on a page's panel entry opens it, the focus staying in the panel; gm moves into it"] = function()
  call("explain", GROUPS)
  wait_page(OVERVIEW_PAGE)
  e.type(child, "q")
  wait_no_page()
  e.click_panel(child, "1.1 Why")
  wait_page(WHY_PAGE, "Step 1.1")
  eq(page().current, false)
  eq(current_win(), panel_win())
  e.type(child, "gm")
  eq(page().current, true)
  e.type(child, "gm")
  wait_no_page()
  eq(current_win(), panel_win())
  close()
end

main["? in the page lists gm as the page key"] = function()
  call("explain", walk(OVERVIEW))
  wait_page(OVERVIEW_PAGE)
  eq(page().current, true)
  e.type(child, "?")
  local notes = e.notes(child)
  local help = notes[#notes].msg
  eq(
    help:find("\n  gm             the explanation's page: move into it, close it (in it), or open it again", 1, true)
      ~= nil,
    true
  )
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
  wait_page(vim.list_extend({ "Nums", "" }, vim.deepcopy(lines)), "Overview")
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
