-- Acceptance tests of the inline markdown in an explanation's note and a group's summary in the
-- diff (issue #575): the agent calls the MCP tool `explain` through the real bridge (`nvim -l
-- bridge/mcp.lua`), the case being the agent. The current step's body and its group's summary
-- are drawn with their markdown's markers hidden, each span in its DuetMarkdown* group over the
-- note's (or the summary's) group, list items with a hanging indent, fenced blocks as written,
-- wrapped on the text shown. The agent's terminal runs the Claude-like fake.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

local NOTE = "DuetExplainNote"
local GROUP = "DuetExplainGroup"
local SUMMARY = "DuetExplainSummary"
local HEADING = "Group 1/1: Core"
local STRONG = "DuetMarkdownStrong"
local CODE = "DuetMarkdownCode"

-- nums.lua as committed, and in the worktree: its first and last lines upper-cased.
local OLD = e.numbered(12)
local NEW = vim.list_extend(vim.list_extend({ "LINE 1" }, vim.list_slice(OLD, 2, 11)), { "LINE 12" })

-- The rest of the file, a step on no line: the change is covered.
local REST = { title = "The rest", body = "The whole file.", file = "nums.lua" }

-- Words enough for a line wider than a diff window of the 120 columns.
local WORDS = {}
for i = 1, 30 do
  WORDS[i] = "word" .. i
end
local LONG = table.concat(WORDS, " ")

---An explanation of nums.lua with a group "Core" of `steps`, then REST; `group` over the group.
---@param steps table[]
---@param group? table
---@return table
local function walk(steps, group)
  local list = vim.deepcopy(steps)
  list[#list + 1] = REST
  return {
    title = "Nums",
    overview = "Upper-cased line 1.",
    groups = { vim.tbl_extend("force", { title = "Core", steps = list }, group or {}) },
  }
end

---An explanation of one step on line 5 of nums.lua with the body `body`.
---@param body string
---@param group? table
---@return table
local function one(body, group)
  return walk({ { title = "Five", body = body, file = "nums.lua", line = 5 } }, group)
end

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: explain() starts it; nil between cases.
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
          ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: explain() sets it before a case uses it
          bridge = nil
          b:assert_clean()
        end
      end,
    },
  })
  return set
end

---Commit OLD as nums.lua and write NEW in the project, run `:Duet`, start the bridge for its
---session and call `w` as call 1; wait until the review shows nums.lua, then go to its first
---step (`]s`). The review's keys on the file's own buffer follow <LocalLeader>, here `,`.
---@param w table
local function explain(w)
  h.git_repo({
    { files = { ["nums.lua"] = OLD }, message = "initial" },
    { files = { ["nums.lua"] = NEW } },
  }, { root = child.project })
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "explain", arguments = w })
  if
    not h.wait(function()
      return child.lua([[
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "nums.lua"
    ]])
    end, e.TIMEOUT)
  then
    error("no review shows nums.lua", 2)
  end
  e.type(child, "]s")
end

---Approve the review from the file's own buffer: the agent's answer.
local function approve()
  e.type(child, ",q")
  local response = bridge:wait_response(1)
  assert(response.result, "not a result: " .. vim.inspect(response))
  eq({ response.result.content[1].text, response.result.isError == true }, { APPROVED, false })
end

---The screen rows of the review's new window, from its top, each row's text area with the
---blanks at its end dropped.
---@return string[]
local function rows()
  return child.lua([[
    vim.cmd("redraw")
    local win = require("duet.review.ui").current():windows().new
    local pos = vim.fn.win_screenpos(win)
    local info = vim.fn.getwininfo(win)[1]
    local list = {}
    local first = pos[1] + info.winbar
    for r = first, first + info.height - 1 do
      local cells = {}
      for c = pos[2] + info.textoff, pos[2] + info.width - 1 do
        cells[#cells + 1] = vim.fn.screenstring(r, c)
      end
      list[#list + 1] = (table.concat(cells):gsub("%s+$", ""))
    end
    return list
  ]])
end

---Wait until the new window's screen rows from `want[1]` on are `want`; fail with the screen.
---@param want string[]
local function wait_rows(want)
  local function got()
    local now = rows()
    for r, text in ipairs(now) do
      if text == want[1] then
        return vim.list_slice(now, r, r + #want - 1)
      end
    end
  end
  if not h.wait(function()
    return vim.deep_equal(got(), want)
  end, e.TIMEOUT) then
    error(("rows from %q: %s, screen: %s"):format(want[1], vim.inspect(got()), vim.inspect(rows())), 2)
  end
end

---The virtual lines of the step markers in the new window's buffer, top to bottom, each as its
---chunks `{ text, highlight }` (a highlight a group, or a list of groups).
---@return table[]
local function virt()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:windows().new)
    local out = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.steps.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          vim.list_extend(out, mark[4].virt_lines or {})
        end
      end
    end
    return out
  ]])
end

---The lines of virt() in `hl` (their first chunk's base group): their chunks.
---@param hl string
---@return table[]
local function lines_in(hl)
  return vim.tbl_filter(function(line)
    local first = line[1][2]
    return (type(first) == "table" and first[1] or first) == hl
  end, virt())
end

---Wait until the note's lines (lines_in(NOTE)) are `want`; fail with them.
---@param want table[]
---@param hl? string the base group (default NOTE)
local function wait_lines(want, hl)
  if not h.wait(function()
    return vim.deep_equal(lines_in(hl or NOTE), want)
  end, e.TIMEOUT) then
    eq(lines_in(hl or NOTE), want)
  end
end

---The text of a virtual line's chunks.
---@param line table[]
---@return string
local function text_of(line)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, line))
end

---The width of the text area of the review's new window.
---@return integer
local function text_width()
  return child.lua_get(
    "(function(i) return i.width - i.textoff end)(vim.fn.getwininfo(require('duet.review.ui').current():windows().new)[1])"
  )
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

on["code and bold in a note: the markers hidden, each span's group over the note's"] = function()
  explain(one("Calls `parse()` and **checks the length**."))
  wait_lines({
    {
      { "  Calls ", NOTE },
      { "parse()", { NOTE, CODE } },
      { " and ", NOTE },
      { "checks the length", { NOTE, STRONG } },
      { ".", NOTE },
    },
  })
  wait_rows({ h.glyph(0xEB70) .. " step 1.1: Five", "  Calls parse() and checks the length.", "line 5" })
  no_errors()
  approve()
end

on["italic, strikethrough and a link: their groups, the URL not shown"] = function()
  explain(one("An *italic* word, ~~gone~~, and [the docs](https://example.com/x)."))
  wait_lines({
    {
      { "  An ", NOTE },
      { "italic", { NOTE, "DuetMarkdownItalic" } },
      { " word, ", NOTE },
      { "gone", { NOTE, "DuetMarkdownStrike" } },
      { ", and ", NOTE },
      { "the docs", { NOTE, "DuetMarkdownLink" } },
      { ".", NOTE },
    },
  })
  wait_rows({ h.glyph(0xEB70) .. " step 1.1: Five", "  An italic word, gone, and the docs.", "line 5" })
  eq(table.concat(rows(), "\n"):find("example.com", 1, true), nil)
  no_errors()
  approve()
end

on["a group's summary: its markdown drawn over DuetExplainSummary"] = function()
  explain(one("About five.", { summary = "Renames **b** in `x.lua`." }))
  wait_lines({
    {
      { "  Renames ", SUMMARY },
      { "b", { SUMMARY, STRONG } },
      { " in ", SUMMARY },
      { "x.lua", { SUMMARY, CODE } },
      { ".", SUMMARY },
    },
  }, SUMMARY)
  wait_rows({ HEADING, "  Renames b in x.lua.", h.glyph(0xEB70) .. " step 1.1: Five", "  About five.", "line 5" })
  eq(lines_in(GROUP), { { { HEADING, GROUP } } })
  no_errors()
  approve()
end

on["two list items, one wider than the window: its rows after the first under its text"] = function()
  explain(one("- short item\n- " .. LONG))
  local note
  h.wait(function()
    note = vim.tbl_map(text_of, lines_in(NOTE))
    return #note > 2
  end, e.TIMEOUT)
  local width = text_width()
  eq(note[1], "  - short item")
  eq(vim.startswith(note[2], "  - word1 "), true)
  for i = 3, #note do
    eq({ i, note[i]:match("^    %S") ~= nil }, { i, true })
  end
  local words = {}
  for i = 2, #note do
    words[#words + 1] = vim.trim(note[i])
    eq({ note[i], #note[i] <= width }, { note[i], true })
  end
  eq(table.concat(words, " "), "- " .. LONG)
  -- On the screen as drawn.
  local want = { h.glyph(0xEB70) .. " step 1.1: Five" }
  vim.list_extend(want, note)
  want[#want + 1] = "line 5"
  wait_rows(want)
  no_errors()
  approve()
end

---Whether the note's rows are wrapped to the new window's text width: none wider, and the bold
---span's pieces (on two rows at least) all bold, with the span's words in order.
---@param span string
---@return boolean ok
---@return string what
local function bold_wrapped(span)
  local width = text_width()
  local lines = lines_in(NOTE)
  local what = vim.inspect({ width = width, lines = lines })
  local bold, rows_with = {}, 0
  for _, line in ipairs(lines) do
    if vim.fn.strdisplaywidth(text_of(line)) > width then
      return false, what
    end
    local has = false
    for _, chunk in ipairs(line) do
      if type(chunk[2]) == "table" and chunk[2][2] == STRONG then
        bold[#bold + 1] = vim.trim(chunk[1])
        has = true
      end
    end
    rows_with = rows_with + (has and 1 or 0)
  end
  return rows_with >= 2 and table.concat(bold, " ") == span, what
end

on["a bold span across the wrap width: both pieces bold, no row wider, again after a resize"] = function()
  local span = table.concat(vim.list_slice(WORDS, 5, 16), " ")
  local body = table.concat(vim.list_slice(WORDS, 1, 4), " ") .. " **" .. span .. "** end"
  explain(one(body))
  local function wait_wrapped()
    if not h.wait(function()
      return (bold_wrapped(span))
    end, e.TIMEOUT) then
      local _, what = bold_wrapped(span)
      error("the bold span: " .. what, 2)
    end
  end
  wait_wrapped()
  local before = #lines_in(NOTE)
  local width = child.lua_get("vim.api.nvim_win_get_width(require('duet.review.ui').current():windows().new)")
  e.cmd(child, "vertical resize " .. (width - 14))
  h.wait(function()
    return #lines_in(NOTE) > before
  end, e.TIMEOUT)
  wait_wrapped()
  eq(#lines_in(NOTE) > before, true)
  no_errors()
  approve()
end

on["a fenced block: drawn as written, fences included, nothing in it highlighted"] = function()
  explain(one("Before:\n```lua\nlocal x = **y** `z`\n```\nAfter."))
  wait_lines({
    { { "  Before:", NOTE } },
    { { "  ```lua", NOTE } },
    { { "  local x = **y** `z`", NOTE } },
    { { "  ```", NOTE } },
    { { "  After.", NOTE } },
  })
  no_errors()
  approve()
end

on["without the markdown_inline parser: the note as written, logged once, no notification"] = function()
  child.lua([[
    local add = vim.treesitter.language.add
    vim.treesitter.language.add = function(lang, ...)
      if lang == "markdown_inline" then
        return nil, "no parser for 'markdown_inline' language (stubbed)"
      end
      return add(lang, ...)
    end
  ]])
  explain(walk({
    { title = "Five", body = "Calls **this**.", file = "nums.lua", line = 5 },
    { title = "Eight", body = "And `that`.", file = "nums.lua", line = 8 },
  }))
  wait_lines({ { { "  Calls **this**.", NOTE } } })
  e.type(child, "]s")
  wait_lines({ { { "  And `that`.", NOTE } } })
  local function logged()
    local file = io.open(child.log_dir .. "/duet.log", "rb")
    local text = file and file:read("*a") or ""
    if file then
      file:close()
    end
    local n = 0
    for _ in text:gmatch("markdown: drawn as plain text: markdown: no markdown_inline parser") do
      n = n + 1
    end
    local page = select(2, text:gsub("the page drawn as plain text: no markdown_inline parser", ""))
    return n, page
  end
  h.wait(function()
    return logged() > 0
  end, e.TIMEOUT)
  -- Logged once each: the notes', and the overview's page's (#745), drawn when it opened.
  eq({ logged() }, { 1, 1 })
  -- Back at the overview: its page as plain text, its lines as written, no fence hidden.
  e.type(child, "[s", "[s")
  eq(
    h.wait(function()
      return e.page_lines(child) ~= nil
    end, e.TIMEOUT),
    true
  )
  eq(e.page_lines(child), { "Nums", "", "Upper-cased line 1." })
  eq({ logged() }, { 1, 1 })
  e.type(child, "]s")
  wait_lines({ { { "  Calls **this**.", NOTE } } })
  -- No notification of it (the review's own notice only).
  eq(
    vim.tbl_filter(function(n)
      return n.msg:find("markdown", 1, true) ~= nil
    end, e.notes(child)),
    {}
  )
  no_errors()
  approve()
end

on["DuetMarkdown* groups: a user's definition wins over the default, before and after :colorscheme"] = function()
  child.lua([[
    local function own()
      vim.api.nvim_set_hl(0, "DuetMarkdownStrong", { fg = "#ff0000" })
    end
    own()
    vim.api.nvim_create_autocmd("ColorScheme", { callback = own })
  ]])
  explain(one("A **bold** `code` word."))
  wait_lines({
    {
      { "  A ", NOTE },
      { "bold", { NOTE, STRONG } },
      { " ", NOTE },
      { "code", { NOTE, CODE } },
      { " word.", NOTE },
    },
  })
  local function group(name)
    return child.lua_get(("vim.api.nvim_get_hl(0, { name = %q })"):format(name))
  end
  eq(group(STRONG), { fg = 0xff0000 })
  eq(group(CODE).link, "@markup.raw")
  e.cmd(child, "colorscheme habamax")
  eq(group(STRONG), { fg = 0xff0000 })
  eq(group(CODE).link, "@markup.raw")
  no_errors()
  approve()
end

local off = new_set({ markdown = false })
T["markdown off"] = off

off["review.explain.markdown = false: the note as written, in DuetExplainNote only"] = function()
  explain(one("Calls `parse()` and **checks**.", { summary = "Renames **b**." }))
  wait_lines({ { { "  Calls `parse()` and **checks**.", NOTE } } })
  eq(lines_in(SUMMARY), { { { "  Renames **b**.", SUMMARY } } })
  wait_rows({ h.glyph(0xEB70) .. " step 1.1: Five", "  Calls `parse()` and **checks**.", "line 5" })
  no_errors()
  approve()
end

return T
