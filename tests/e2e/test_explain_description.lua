-- Acceptance tests of the inline markdown in an explanation's description in the review's panel
-- (issue #576): the agent calls the MCP tool `explain` through the real bridge (`nvim -l
-- bridge/mcp.lua`), the case being the agent. A step on a whole file's description is drawn
-- with its markdown's markers hidden, each span in its DuetMarkdown* group over
-- DuetReviewDescription, a list item's rows under its text, a fenced block as written, wrapped to
-- the panel's width. The overview and a text step have no description: their text is on their
-- page (#745, tests/e2e/test_explain_diagrams.lua). Another review's description
-- (request_review) is shown as written. The agent's terminal runs the Claude-like fake.
--
-- Criterion 4's header (a view without a panel): no user entry point opens an explanation without
-- a panel, so tests/test_review_outline.lua tests it at the view.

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

-- An overview with bold, code and a link, wider than the panel's 30 columns (the editor's 120 / 4).
local OVERVIEW = "See **the parser**, `parse()` and [the docs](https://example.com/x) first."

-- The head of the panel's description of the step on the whole file (REST), the last step.
local HEAD = { "Group 1/1 · Step 2/2", "Core › The rest", "" }

-- The panel's description of the step on the whole file with OVERVIEW as its body, and its
-- spans (line of the panel, start and end column, group).
local DRAWN = {
  lines = vim.list_extend(vim.deepcopy(HEAD), { "See the parser, parse() and", "the docs first." }),
  spans = {
    { 5, 4, 14, "DuetMarkdownStrong" },
    { 5, 16, 23, "DuetMarkdownCode" },
    { 6, 0, 8, "DuetMarkdownLink" },
  },
}

---An explanation titled Nums of nums.lua with `overview` and a group "Core" of `steps`, then REST
---(with `body` as its body, given).
---@param overview string
---@param steps? table[]
---@param body? string
---@return table
local function walk(overview, steps, body)
  local list = vim.deepcopy(steps or {})
  list[#list + 1] = vim.tbl_extend("force", REST, { body = body })
  return { title = "Nums", overview = overview, groups = { { title = "Core", steps = list } } }
end

---The overview "Plain." and a step on code, then the step on the whole file with `body`.
---@param body string
---@return table
local function whole(body)
  return walk("Plain.", { FIVE }, body)
end

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: connect() starts it; nil between cases.
---@type duet.e2e.Bridge
local bridge

---A set of cases with the Claude-like fake, `explain` over the review.explain options.
---@param explain? table
---@return table
local function new_set(explain)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = { review = { key_guard_ms = 0, explain = explain } },
    hooks = {
      pre_case = function()
        child = own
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
      return e.review_shows(child) and child.lua("return require('duet.review.ui').current():panel_window() ~= nil")
    end, e.TIMEOUT)
  then
    error("no review shows nums.lua or a page", 2)
  end
end

---End the review with q on its panel; the call's answer is `want`.
---@param want string
local function close(want)
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  local response = bridge:wait_response(1)
  assert(response.result, "not a result: " .. vim.inspect(response))
  eq(response.result.content[1].text, want)
end

---The panel's description, `{ lines, spans, width }`: its lines between the label and the help
---line; the DuetMarkdown* marks in the panel (`{ line, col, end_col, group }`, lines 1-based); and
---whether each description line has its DuetReviewDescription mark below them (`width`: the
---panel's). nil while the panel is hidden.
---@return table|nil
local function panel()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    local win = view and view:panel_window()
    if not win then
      return vim.NIL
    end
    local buf = vim.api.nvim_win_get_buf(win)
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local help = 2
    while all[help] and not vim.startswith(all[help], "? help") do
      help = help + 1
    end
    local ns = vim.api.nvim_get_namespaces()["duet.review"]
    local spans, base = {}, {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      local d = m[4]
      if vim.startswith(d.hl_group or "", "DuetMarkdown") then
        assert(d.end_row == m[2] and d.priority > 110, "a span over its row, above the description")
        spans[#spans + 1] = { m[2] + 1, m[3], d.end_col, d.hl_group }
      elseif d.hl_group == "DuetReviewDescription" then
        assert(m[3] == 0 and d.end_row == m[2] + 1 and d.end_col == 0 and d.priority == 110, "a line mark")
        base[m[2] + 1] = true
      end
    end
    table.sort(spans, function(a, b)
      if a[1] ~= b[1] then
        return a[1] < b[1]
      end
      return a[2] < b[2]
    end)
    local lines, marked = vim.list_slice(all, 2, help - 1), true
    for l = 2, help - 1 do
      marked = marked and base[l] == true
    end
    for l in pairs(base) do
      marked = marked and l >= 2 and l < help
    end
    return { lines = lines, spans = spans, marked = marked, width = vim.api.nvim_win_get_width(win) }
  ]])
  return got ~= vim.NIL and got or nil
end

---Whether the current review shows what it was last asked to: no file being read, none waiting
---for the files (a step's file read after a page, which drops the file's buffers, ends later than
---the panel's description is drawn, and puts the focus in the diff then).
---@return boolean
local function settled()
  return child.lua([[
    local view = require("duet.review.ui").current()
    return view ~= nil and view.reading == nil and view.pending_show == nil
  ]])
end

---Wait until the panel's description lines are `lines` with the spans `spans`, each line in
---DuetReviewDescription and none wider than the panel, and the review has settled (settled());
---fail with what it shows.
---@param lines string[]
---@param spans table[]
local function wait_panel(lines, spans)
  local function ok()
    if not settled() then
      return false
    end
    local got = panel()
    if not (got and got.marked and vim.deep_equal(got.lines, lines) and vim.deep_equal(got.spans, spans)) then
      return false
    end
    for _, line in ipairs(got.lines) do
      if vim.fn.strdisplaywidth(line) > got.width then
        return false
      end
    end
    return true
  end
  if not h.wait(ok, e.TIMEOUT) then
    error("the panel's description: " .. vim.inspect(panel()), 2)
  end
end

---No warning nor error shown, and no Vim error.
local function no_errors()
  for _, n in ipairs(e.notes(child)) do
    eq({ n.msg, n.level >= vim.log.levels.WARN }, { n.msg, false })
  end
  eq(child.lua_get("vim.v.errmsg"), "")
end

local T = MiniTest.new_set()

local on = new_set()
T["markdown"] = on

-- Criterion 1 --------------------------------------------------------------------------------

on["a step on a whole file: bold, code and a link drawn over DuetReviewDescription, wrapped to the panel"] = function()
  call("explain", whole(OVERVIEW))
  eq(panel().width, 30)
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel(DRAWN.lines, DRAWN.spans)
  local text = table.concat(panel().lines, "\n")
  eq({ text:find("*", 1, true), text:find("`", 1, true), text:find("example.com", 1, true) }, {})
  no_errors()
  close(APPROVED)
end

-- Criterion 2 --------------------------------------------------------------------------------

on["a whole file step's list: drawn when it is current (]s, <CR>), a long item's rows under its text"] = function()
  call("explain", whole("Two points:\n- **short**\n- a long item that goes on past the panel's width for sure"))
  local step = vim.list_extend(vim.deepcopy(HEAD), {
    "Two points:",
    "- short",
    "- a long item that goes on",
    "  past the panel's width for",
    "  sure",
  })
  local bold = { { 6, 2, 7, "DuetMarkdownStrong" } }
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel(step, bold)
  -- Back to the step on code, then <CR> on the step's entry in the panel.
  e.type(child, "[s")
  wait_panel({}, {})
  e.cmd(child, "wincmd t")
  e.search(child, "1.2 The rest")
  e.type(child, "<CR>")
  wait_panel(step, bold)
  no_errors()
  close(APPROVED)
end

-- #745: the overview and a text step are on their page.
on["the overview and a text step: no description in the panel, their text on their page"] = function()
  call("explain", walk("Plain **text**.", { { title = "Why", body = "Because." }, FIVE }))
  ---Wait until the panel has no description and the page shows `want`.
  ---@param want string
  local function on_page(want)
    wait_panel({}, {})
    if
      not h.wait(function()
        return child.lua(
          [[
          for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
              return vim.list_contains(vim.api.nvim_buf_get_lines(buf, 0, -1, false), ...)
            end
          end
          return false
        ]],
          { want }
        )
      end, e.TIMEOUT)
    then
      error("no page with " .. want, 2)
    end
  end
  on_page("Plain **text**.")
  e.type(child, "]s")
  on_page("Because.")
  no_errors()
  close(APPROVED)
end

on["the titles as written, the summary and the body each parsed apart"] = function()
  -- A title with markers, and a summary that leaves a fence open: the body is drawn still.
  local w = whole("**bold** here")
  w.groups[1].steps[2].title = "Handle *.lua and *.vim"
  w.groups[1].summary = "Check:\n```"
  call("explain", w)
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel({
    "Group 1/1 · Step 2/2",
    "Core › Handle *.lua and *.vim",
    "Check:",
    "```",
    "",
    "bold here",
  }, { { 7, 0, 4, "DuetMarkdownStrong" } })
  no_errors()
  close(APPROVED)
end

-- Criterion 3 --------------------------------------------------------------------------------

on["a fenced ASCII diagram: its lines as written, leading and inner spaces kept, nothing highlighted"] = function()
  local fence = {
    "```",
    "+-----+    +-----+",
    "| a   |--->|  b  |",
    "+-----+    +-----+",
    "   **not bold**  `x`",
    "```",
  }
  call("explain", whole("Flow:\n" .. table.concat(fence, "\n") .. "\n**Done**."))
  e.type(child, "]s")
  e.type(child, "]s")
  local lines = vim.list_extend(vim.deepcopy(HEAD), { "Flow:" })
  vim.list_extend(lines, fence)
  lines[#lines + 1] = "Done."
  wait_panel(lines, { { #lines + 1, 0, 4, "DuetMarkdownStrong" } })
  no_errors()
  close(APPROVED)
end

-- Criterion 4 --------------------------------------------------------------------------------

on["the panel hidden and shown again (f f): the description drawn the same"] = function()
  call("explain", whole(OVERVIEW))
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel(DRAWN.lines, DRAWN.spans)
  e.cmd(child, "wincmd t")
  e.type(child, "f")
  h.wait(function()
    return panel() == nil
  end, e.TIMEOUT)
  eq(panel(), nil)
  -- From the old window of the step's file: f is the review's key there.
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().old)")
  e.type(child, "f")
  wait_panel(DRAWN.lines, DRAWN.spans)
  eq(panel().width, 30)
  no_errors()
  close(APPROVED)
end

-- Criterion 7 --------------------------------------------------------------------------------

on["a step on code, then the whole file again: no span left on the empty description, drawn again"] = function()
  call("explain", whole(OVERVIEW))
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel(DRAWN.lines, DRAWN.spans)
  e.type(child, "[s")
  -- The step on code has no description: its note is in the diff.
  wait_panel({}, {})
  e.type(child, "]s")
  wait_panel(DRAWN.lines, DRAWN.spans)
  no_errors()
  close(APPROVED)
end

-- Criterion 5 --------------------------------------------------------------------------------

on["request_review: its description as written, asterisks included"] = function()
  call("request_review", { description = "Renamed **x** in `mod`." })
  wait_panel({ "Renamed **x** in `mod`." }, {})
  no_errors()
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  local response = bridge:wait_response(1)
  assert(response.result, "not a result: " .. vim.inspect(response))
end

-- Criterion 6 --------------------------------------------------------------------------------

local off = new_set({ markdown = false })
T["markdown off"] = off

off["review.explain.markdown = false: a whole file step's body as written, in DuetReviewDescription only"] = function()
  call("explain", whole("A **b**, `c` and [d](u)."))
  e.type(child, "]s")
  e.type(child, "]s")
  wait_panel(vim.list_extend(vim.deepcopy(HEAD), { "A **b**, `c` and [d](u)." }), {})
  no_errors()
  close(APPROVED)
end

return T
