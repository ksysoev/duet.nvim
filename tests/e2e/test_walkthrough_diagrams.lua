-- Acceptance tests of a walkthrough's Mermaid diagrams (issue #579): the agent calls the MCP tool
-- `walkthrough` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent.
-- The overview's and a text step's ```mermaid fences are shown in a float over the diff,
-- rendered by a fake renderer: a shell script `mmdflux` the case writes into a bin dir put first
-- on the child's PATH, so a real renderer on this machine changes nothing. The panel shows a
-- placeholder line in place of each fence. The agent's terminal runs the Claude-like fake.
--
-- Criterion 10's header (a view without a panel): no user entry point opens a walkthrough
-- without a panel, so tests/test_walkthrough_diagram.lua tests it on the walkthrough's module.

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

-- A step on code.
local FIVE = { title = "Five", body = "About five.", file = "nums.lua", line = 5 }

---A ```mermaid fence of `lines`, as text.
---@param lines string[]
---@return string
local function fence(lines)
  return "```mermaid\n" .. table.concat(lines, "\n") .. "\n```"
end

-- An overview with one diagram, its placeholder line in the panel and the fake's output.
local OVERVIEW = "Flow:\n" .. fence({ "graph LR", "  A --> B" }) .. "\nDone."
local OVERVIEW_PANEL = { "Nums", "", "Flow:", "[diagram: graph LR] gm", "Done." }
local OVERVIEW_FLOAT = { "R| graph LR", "R|   A --> B" }

---A walkthrough titled Nums of nums.lua with `overview` and a group "Core" of `steps`, then REST.
---@param overview string
---@param steps? table[]
---@return table
local function walk(overview, steps)
  local list = vim.deepcopy(steps or {})
  list[#list + 1] = REST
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

---Call `tool` with `args` as call 1; wait until the review shows nums.lua (the panel focused).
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

-- In the child: `_G.diagram()` gives the diagram float of the current review's tab, else of any
-- tab, as data (nil without one): its window, tab, lines, title, position and size (its border's
-- outer box: one cell each side), whether it is current, the rows in DuetDiagramError and the
-- diff area (the review's diff windows' box, winbars included); `_G.diagram_buffers()` how many
-- buffers named duet://diagram there are.
local PRELUDE = [[
  _G.diagram = function()
    local found
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.api.nvim_buf_get_name(buf):find("duet://diagram", 1, true) then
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
    local ns = vim.api.nvim_get_namespaces()["duet.walkthrough.diagram"]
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
    return {
      win = win,
      tab = vim.api.nvim_win_get_tabpage(win),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      title = vim.trim(title),
      top = pos[1],
      left = pos[2],
      bottom = pos[1] + config.height + edge,
      right = pos[2] + config.width + edge,
      bordered = edge > 0,
      current = vim.api.nvim_get_current_win() == win,
      errors = errors,
      leftcol = vim.api.nvim_win_call(win, function()
        return vim.fn.winsaveview().leftcol
      end),
      area = area,
    }
  end
  _G.diagram_buffers = function()
    local n = 0
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find("duet://diagram", 1, true) then
        n = n + 1
      end
    end
    return n
  end
]]

---The diagram float as data (see PRELUDE), nil without one.
---@return table|nil
local function diagram()
  child.lua(PRELUDE)
  local got = child.lua("return _G.diagram()")
  return got ~= vim.NIL and got or nil
end

---Wait until the float shows `lines` (and, given, the title `title`); fail with what it shows.
---@param lines string[]
---@param title? string
---@return table float
local function wait_float(lines, title)
  local function ok()
    local got = diagram()
    return got ~= nil and vim.deep_equal(got.lines, lines) and (title == nil or got.title == title)
  end
  if not h.wait(ok, e.TIMEOUT) then
    error("the diagram float: " .. vim.inspect(diagram()), 2)
  end
  return assert(diagram())
end

---Wait until there is no diagram float; fail with the one there is.
local function wait_no_float()
  if not h.wait(function()
    return diagram() == nil
  end, e.TIMEOUT) then
    error("a diagram float: " .. vim.inspect(diagram()), 2)
  end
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

---No note shown about diagrams.
local function no_diagram_notes()
  for _, n in ipairs(e.notes(child)) do
    eq(n.msg:find("diagram", 1, true), nil)
  end
end

local T = MiniTest.new_set()

local main = new_set()
T["diagrams"] = main

-- Criterion 1 --------------------------------------------------------------------------------

main["the overview's diagram: a float over the diff, the panel focused, a placeholder in the panel"] = function()
  call("walkthrough", walk(OVERVIEW))
  local float = wait_float(OVERVIEW_FLOAT, "Diagram")
  inside(float)
  eq(float.tab, child.lua("return vim.api.nvim_get_current_tabpage()"))
  -- The focus stays in the panel, where the review put it.
  eq(current_win(), child.lua("return require('duet.review.ui').current():panel_window()"))
  wait_panel(OVERVIEW_PANEL)
  eq(panel().hints, { 4 })
  -- The float is no review window, nor a code window.
  eq(
    child.lua(
      "return { require('duet.review.ui').is_review_window(...), require('duet.util').is_code_window(...) }",
      { float.win, float.win }
    ),
    { false, false }
  )
  no_diagram_notes()
  close()
  wait_no_float()
end

-- Criterion 2 --------------------------------------------------------------------------------

local FLOWS = {
  title = "Flows",
  body = "One:\n" .. fence({ "graph LR", "A-->B" }) .. "\nTwo:\n\n" .. fence({ "graph TD", "C-->D" }),
}
local FLOWS_FLOAT = { "R| graph LR", "R| A-->B", ("─"):rep(11), "R| graph TD", "R| C-->D" }

main["a text step's two diagrams in one float; a step on code closes it, back opens it"] = function()
  call("walkthrough", walk("Plain.", { FLOWS, FIVE }))
  wait_panel({ "Nums", "", "Plain." })
  eq(diagram(), nil)
  e.type(child, "]s")
  wait_float(FLOWS_FLOAT, "Diagrams (2)")
  wait_panel({
    "Group 1/1 · Step 1/3",
    "Core › Flows",
    "",
    "One:",
    "[diagram: graph LR] gm",
    "Two:",
    "",
    "[diagram: graph TD] gm",
  })
  e.type(child, "]s")
  wait_no_float()
  e.type(child, "[s")
  wait_float(FLOWS_FLOAT, "Diagrams (2)")
  close()
end

-- #588: a fence in a list item --------------------------------------------------------------

main["a diagram in a list item: its placeholder under the item, the item and the list go on"] = function()
  local overview = table.concat({
    "1. **Flow**:",
    "   ```mermaid",
    "   graph TD",
    "   ```",
    "   which shows the call path",
    "2. Next",
  }, "\n")
  call("walkthrough", walk(overview))
  wait_float({ "R| graph TD" }, "Diagram")
  wait_panel({
    "Nums",
    "",
    "1. Flow:",
    "   [diagram: graph TD] gm",
    "   which shows the call path",
    "2. Next",
  })
  eq(panel().hints, { 4 })
  close()
end

-- Criterion 3 --------------------------------------------------------------------------------

main["gm from the diff moves into the float, zl scrolls a wide diagram, q goes back"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("walkthrough", walk(fence({ wide })))
  -- Wider than the editor: over the panel up to the editor's left edge, its right edge the diff
  -- area's; still cut, the title says it scrolls.
  local float = wait_float({ "R| " .. wide }, "Diagram · gm, zl/zh scroll")
  eq({ float.left, float.right, float.top, float.bottom }, { 0, float.area.right, float.area.top, float.top + 3 })
  eq(float.left < float.area.left, true)
  -- The cut row: → in the float's last text column, nothing at its first.
  wait_cell(float.top + 1, float.right - 2, "→")
  eq(cell(float.top + 1, float.left + 1), "R")
  local old = focus_diff("old")
  e.type(child, "gm")
  eq(diagram().current, true)
  e.type(child, "zl")
  eq(diagram().leftcol, 1)
  -- Scrolled: ← in its first text column, → still in its last.
  wait_cell(float.top + 1, float.left + 1, "←")
  eq(cell(float.top + 1, float.right - 2), "→")
  e.type(child, "zL")
  eq(diagram().leftcol > 1, true)
  e.type(child, "q")
  eq(current_win(), old)
  -- The float stays.
  eq(diagram().lines, { "R| " .. wide })
  close()
end

-- #602: a diagram wider than the diff area ------------------------------------------------------

main["a diagram wider than the diff area: widened over the panel as far as it needs, not cut"] = function()
  local line = "R| " .. ("B"):rep(100)
  call("walkthrough", walk(fence({ ("B"):rep(100) })))
  local float = wait_float({ line }, "Diagram")
  -- Its right edge the diff area's, its left over the panel, as wide as the line.
  eq(float.right, float.area.right)
  eq(float.left < float.area.left, true)
  eq(float.right - float.left, #line + 2)
  -- Not cut: no marker, the line's last cell shown.
  wait_cell(float.top + 1, float.right - 2, "B")
  eq(cell(float.top + 1, float.left + 1), "R")
  close()
end

-- Criterion 4 --------------------------------------------------------------------------------

main["gm in the float hides it and goes back; another diagram step keeps it hidden; gm shows it"] = function()
  local more = { title = "More", body = fence({ "graph TB", "X-->Y" }) }
  call("walkthrough", walk(OVERVIEW, { more, FIVE }))
  wait_float(OVERVIEW_FLOAT)
  local old = focus_diff("old")
  e.type(child, "gm")
  eq(diagram().current, true)
  e.type(child, "gm")
  wait_no_float()
  eq(current_win(), old)
  -- Another text step with a diagram: still hidden, its placeholder in the panel.
  e.type(child, "]s")
  wait_panel({ "Group 1/1 · Step 1/3", "Core › More", "", "[diagram: graph TB] gm" })
  h.settle(200)
  eq(diagram(), nil)
  -- gm from the diff shows it again, the focus staying there.
  e.type(child, "gm")
  wait_float({ "R| graph TB", "R| X-->Y" }, "Diagram")
  eq(current_win(), old)
  close()
end

-- Criterion 5 --------------------------------------------------------------------------------

main["gm on the file's own buffer as on the review's; on a step with no diagram, a message"] = function()
  call("walkthrough", walk(OVERVIEW, { FIVE }))
  wait_float(OVERVIEW_FLOAT)
  local new = focus_diff("new")
  -- The file's own buffer: nums.lua in the worktree.
  eq(vim.endswith(e.where(child).name, "/nums.lua"), true)
  e.type(child, "gm")
  eq(diagram().current, true)
  e.type(child, "gm")
  wait_no_float()
  eq(current_win(), new)
  e.type(child, "gm")
  wait_float(OVERVIEW_FLOAT)
  -- A step on code: no diagram, a message, nothing opens.
  e.type(child, "]s")
  wait_no_float()
  e.type(child, "gm")
  if
    not h.wait(function()
      for _, n in ipairs(e.notes(child)) do
        if n.msg:find("walkthrough: no diagram here", 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error("no message: " .. vim.inspect(e.notes(child)))
  end
  eq(diagram(), nil)
  close()
end

-- Criterion 7 --------------------------------------------------------------------------------

main["a renderer that fails for one of two diagrams: its reason and source, the other rendered"] = function()
  renderer([[
case "$src" in
  *FAIL*) echo "bad diagram" >&2; exit 3 ;;
esac
printf '%s\n' "$src" | sed 's/^/R| /']])
  local two = fence({ "graph LR", "FAIL-->B" }) .. "\n" .. fence({ "graph TD", "C-->D" })
  call("walkthrough", walk(two))
  local float = wait_float({
    "diagrams: mmdflux exited with code 3: bad diagram",
    "graph LR",
    "FAIL-->B",
    ("─"):rep(#"diagrams: mmdflux exited with code 3: bad diagram"),
    "R| graph TD",
    "R| C-->D",
  }, "Diagrams (2)")
  eq(float.errors, { 1 })
  no_diagram_notes()
  close()
end

-- Criterion 8 --------------------------------------------------------------------------------

main["a slow renderer: rendering…, then the result; a step on code before it ends leaves no float"] = function()
  -- Each diagram waits for its own gate file, which the case writes.
  renderer([[
case "$src" in
  *S1*) gate="$DIR/go1" ;;
  *) gate="$DIR/go2" ;;
esac
while [ ! -f "$gate" ]; do sleep 0.02; done
printf '%s\n' "$src" | sed 's/^/R| /']])
  local s1 = { title = "S1", body = fence({ "graph S1" }) }
  local s2 = { title = "S2", body = fence({ "graph S2" }) }
  call("walkthrough", walk("Plain.", { s1, s2, FIVE }))
  e.type(child, "]s")
  wait_float({ "rendering…" }, "Diagram")
  h.write_file(bin, "go1", "")
  wait_float({ "R| graph S1" })
  e.type(child, "]s")
  wait_float({ "rendering…" })
  e.type(child, "]s")
  wait_no_float()
  h.write_file(bin, "go2", "")
  -- The render ends (its result kept by the renderer's cache) while a step on code is current.
  h.settle(300)
  eq(diagram(), nil)
  e.type(child, "[s")
  wait_float({ "R| graph S2" })
  close()
end

-- Criterion 9 --------------------------------------------------------------------------------

main["closes with q; hides in another tab and comes back; fits the diff area after VimResized"] = function()
  local wide = "graph LR; " .. ("A"):rep(200)
  call("walkthrough", walk(fence({ wide, "B" })))
  local float = wait_float({ "R| " .. wide, "R| B" })
  local review_tab = float.tab
  -- Another tab: the float shows only in the review's.
  e.cmd(child, "tabfirst")
  eq(child.lua("return vim.api.nvim_get_current_tabpage()") ~= review_tab, true)
  eq(
    child.lua([[
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        return true
      end
    end
    return false
  ]]),
    false
  )
  e.cmd(child, "tablast")
  float = wait_float({ "R| " .. wide, "R| B" })
  eq(float.tab, review_tab)
  -- Wider than the editor (#602): at the diff area's top, from the editor's left edge (over the
  -- panel) to the diff area's right edge.
  eq({ float.left, float.top, float.right }, { 0, float.area.top, float.area.right })
  -- A smaller editor: laid out again the same way.
  child.o.columns = 90
  child.o.lines = 30
  eq(
    h.wait(function()
      local got = diagram()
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
  wait_no_float()
  eq(child.lua("return _G.diagram_buffers()"), 0)
end

main["closes with Q"] = function()
  call("walkthrough", walk(OVERVIEW))
  wait_float(OVERVIEW_FLOAT)
  e.cmd(child, "wincmd t")
  e.type(child, "Q")
  answer()
  wait_no_float()
  eq(child.lua("return _G.diagram_buffers()"), 0)
end

main["closes with :tabclose"] = function()
  call("walkthrough", walk(OVERVIEW))
  wait_float(OVERVIEW_FLOAT)
  e.cmd(child, "tabclose")
  answer()
  wait_no_float()
  eq(child.lua("return _G.diagram_buffers()"), 0)
end

-- Review round 1 ------------------------------------------------------------------------------

main[":q in the float closes it until gm or another position: a resize does not reopen it"] = function()
  local more = { title = "More", body = fence({ "graph TB", "X-->Y" }) }
  call("walkthrough", walk(OVERVIEW, { more, FIVE }))
  wait_float(OVERVIEW_FLOAT)
  local old = focus_diff("old")
  e.type(child, "gm")
  eq(diagram().current, true)
  e.cmd(child, "quit")
  wait_no_float()
  -- A resize, entering the review's tab again: still closed.
  child.o.columns = 110
  e.cmd(child, "tabfirst")
  e.cmd(child, "tablast")
  h.settle(200)
  eq(diagram(), nil)
  -- gm opens it again, the focus staying in the diff.
  child.lua("vim.api.nvim_set_current_win(...)", { old })
  e.type(child, "gm")
  wait_float(OVERVIEW_FLOAT)
  eq(current_win(), old)
  -- Closed again (<C-w>c from the float), another position with a diagram opens it.
  e.type(child, "gm")
  e.type(child, "<C-w>c")
  wait_no_float()
  e.type(child, "]s")
  wait_float({ "R| graph TB", "R| X-->Y" })
  close()
end

main["'winborder' none: no border nor title, laid out again on a resize"] = function()
  if child.fn.exists("+winborder") == 0 then
    MiniTest.skip("no 'winborder' in this Neovim")
  end
  child.o.winborder = "none"
  local wide = "graph LR; " .. ("A"):rep(200)
  call("walkthrough", walk(fence({ wide })))
  local float = wait_float({ "R| " .. wide })
  -- Over the panel, wider than the editor: from its left edge; no title, the cut row marked.
  eq({ float.bordered, float.title, float.right, float.left }, { false, "", float.area.right, 0 })
  wait_cell(float.top, float.right - 1, "→")
  child.o.columns = 90
  eq(
    h.wait(function()
      local got = diagram()
      return got ~= nil and got.area.right < float.area.right and got.left == 0 and got.right == got.area.right
    end, e.TIMEOUT),
    true
  )
  close()
end

-- Criterion 11: the key's check is in tests/test_config.lua --------------------------------------

main["a clash of review.walkthrough.diagram is reported by setup()"] = function()
  child.lua("require('duet').setup({ agent = 'claude', review = { walkthrough = { diagram = 'a' } } })")
  local notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] invalid config: review.walkthrough.diagram: a is a key of the review")
end

local own = new_set({ review = { walkthrough = { diagram = "gD" } } })
T["a user's key"] = own

own["review.walkthrough.diagram: the user's key in the placeholder, moves into the float and back"] = function()
  call("walkthrough", walk(OVERVIEW))
  wait_float(OVERVIEW_FLOAT)
  wait_panel({ "Nums", "", "Flow:", "[diagram: graph LR] gD", "Done." })
  local old = focus_diff("old")
  e.type(child, "gD")
  eq(diagram().current, true)
  e.type(child, "q")
  eq(current_win(), old)
  -- ? lists the key.
  e.type(child, "?")
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("\n  gD ", 1, true) ~= nil, true)
  close()
end

-- Criterion 6 --------------------------------------------------------------------------------

local off = new_set({ diagrams = { cmd = false } })
T["no renderer"] = off

off["diagrams.cmd = false: the reason in DuetDiagramError, then the source; no notification"] = function()
  call("walkthrough", walk(OVERVIEW))
  local float = wait_float({ "diagrams: rendering is off (diagrams.cmd = false)", "graph LR", "  A --> B" })
  eq(float.errors, { 1 })
  wait_panel(OVERVIEW_PANEL)
  no_diagram_notes()
  close()
end

-- Criterion 12 -------------------------------------------------------------------------------

main["request_review: a mermaid fence in its description as written, no float"] = function()
  local description = "See:\n" .. fence({ "graph LR", "A-->B" })
  call("request_review", { description = description })
  wait_panel(vim.split(description, "\n"))
  eq(panel().hints, {})
  h.settle(200)
  eq(diagram(), nil)
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  answer()
end

-- Criterion 13: ? lists gm -----------------------------------------------------------------------

main["? lists gm"] = function()
  call("walkthrough", walk(OVERVIEW))
  e.type(child, "?")
  local notes = e.notes(child)
  local help = notes[#notes].msg
  eq(help:find("\n  gm             the walkthrough's diagrams", 1, true) ~= nil, true)
  e.type(child, "q")
  eq(answer(), APPROVED)
end

return T
