-- Acceptance tests of an explanation group's heading in the diff (issue #546): the agent calls the
-- MCP tool `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the
-- agent. Above the title of a group's first step on code (a file and a line), whichever step is
-- current, the group's name line `Group i/n: <title>` with its attention and reason; under it,
-- while that step is current, the group's summary, wrapped to the window's text width as the
-- note is. The other window is padded, so the sides stay in line. The agent's terminal runs the
-- Claude-like fake.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

local STEP = "DuetExplainStep"
local CURRENT = "DuetExplainStepCurrent"
local NOTE = "DuetExplainNote"
local GROUP = "DuetExplainGroup"
local SUMMARY = "DuetExplainSummary"
local FOCUS = "DuetExplainFocus"

-- nums.lua as committed, and in the worktree: its first and last lines upper-cased, so every
-- line between them is context of a change (none folded).
local OLD = e.numbered(12)
local NEW = vim.list_extend(vim.list_extend({ "LINE 1" }, vim.list_slice(OLD, 2, 11)), { "LINE 12" })

-- The rest of the file, a step on no line: the change is covered (no group "Not covered").
local REST = { title = "The rest", body = "The whole file.", file = "nums.lua" }

-- A summary of one long line: wider than a diff window of the 120 columns.
local WORDS = {}
for i = 1, 40 do
  WORDS[i] = "word" .. i
end
local LONG = table.concat(WORDS, " ")

-- Group 1's name line, and group 2's.
local CORE = "Group 1/2: Core"
local EDGES = "Group 2/2: Edges"

---An explanation of nums.lua: a group "Core" with a step on line 4, then a group "Edges" (`group`
---over it) of `steps` and REST.
---@param steps table[]
---@param group? table
---@return table
local function walk(steps, group)
  local list = vim.deepcopy(steps)
  list[#list + 1] = REST
  return {
    title = "Nums",
    overview = "Upper-cased lines 1 and 12.",
    groups = {
      { title = "Core", steps = { { title = "Four", body = "About four.", file = "nums.lua", line = 4 } } },
      vim.tbl_extend("force", { title = "Edges", steps = list }, group or {}),
    },
  }
end

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: explain() starts it; nil between cases.
---@type duet.e2e.Bridge
local bridge

local T, own
T, own = e.new_set({
  claude = true,
  config = { review = { key_guard_ms = 0 } },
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

---Commit OLD as nums.lua and write NEW in the project, run `:Duet`, start the bridge for its
---session and call `w` as call 1; wait until the review shows nums.lua. The review's keys on the
---file's own buffer follow <LocalLeader>, here `,`.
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
  -- The focus out of the overview's page, back to the panel.
  e.leave_page(child)
end

---Approve the review from the file's own buffer, or with `key` (e.g. `q` in another window).
---@param key? string
local function approve(key)
  e.type(child, key or ",q")
  local response = bridge:wait_response(1)
  assert(response.result, "not a result: " .. vim.inspect(response))
  eq({ response.result.content[1].text, response.result.isError == true }, { APPROVED, false })
end

---The panel's lines above its outline (above the line of the entry `Overview`): the label, the
---description and the help line.
---@return string[]
local function panel_head()
  local lines = child.lua([[
    local view = require("duet.review.ui").current()
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  ]])
  for i, line in ipairs(lines) do
    if line:find("Overview", 1, true) then
      return vim.list_slice(lines, 1, i - 1)
    end
  end
  return lines
end

---The label of the panel's current entry (its `>` and marks dropped): where the explanation is.
---@return string|nil
local function current()
  local lines = child.lua([[
    return vim.api.nvim_buf_get_lines(require("duet.review.ui").current():panel_buffer(), 0, -1, false)
  ]])
  for _, line in ipairs(lines) do
    if vim.startswith(line, ">") then
      return (line:gsub("^>[ " .. h.glyph(0xEAB2) .. "]*", ""))
    end
  end
end

---Wait until the panel's current entry is `label`; fail with it.
---@param label string
local function wait_current(label)
  if not h.wait(function()
    return current() == label
  end, e.TIMEOUT) then
    eq(current(), label)
  end
end

---Wait until the page (#745) shows `want` under its position line; fail with what it shows.
---@param want string[]
local function wait_page(want)
  local function got()
    return vim.list_slice(e.page_lines(child) or {}, 2, #want + 1)
  end
  if not h.wait(function()
    return vim.deep_equal(got(), want)
  end, e.TIMEOUT) then
    eq(got(), want)
  end
end

---The screen rows of the current review's diff windows, from their top: `{ old = { … }, new =
---{ … } }`, each row's text area with the blanks at its end dropped (an indent kept).
---@return table
local function rows()
  return child.lua([[
    vim.cmd("redraw")
    local wins = require("duet.review.ui").current():windows()
    local out = {}
    for which, win in pairs({ old = wins.old, new = wins.new }) do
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
      out[which] = list
    end
    return out
  ]])
end

---The screen rows of `which` from the row that shows `first` to the one that shows `last`, each
---with the row of the other window in line with it: `{ { text, other }, … }`; nil while a row
---shows neither.
---@param which "old"|"new"
---@param first string
---@param last string
---@return table[]|nil
local function span(which, first, last)
  local now = rows()
  local other = now[which == "old" and "new" or "old"] or {}
  local out ---@type table[]|nil
  for r, text in ipairs(now[which] or {}) do
    if not out and text == first then
      out = {}
    end
    if out then
      out[#out + 1] = { text, other[r] or vim.NIL }
      if text == last then
        return out
      end
    end
  end
end

---Wait until the screen rows of `which` from `want`'s first row to its last are `want`, each
---`{ text, the other window's row in line with it }`; fail with the screen.
---@param which "old"|"new"
---@param want table[]
local function wait_span(which, want)
  local first, last = want[1][1], want[#want][1]
  if not h.wait(function()
    return vim.deep_equal(span(which, first, last), want)
  end, e.TIMEOUT) then
    error(
      ("%s from %q to %q: %s, screen: %s"):format(
        which,
        first,
        last,
        vim.inspect(span(which, first, last)),
        vim.inspect(rows())
      ),
      2
    )
  end
end

---The step markers in the buffer of the review's `which` window (default the new one): `{ line,
---{ line of chunks, … } }` each, in line order, a virtual line as its chunks `{ text, highlight }`.
---@param which? "old"|"new"
---@return table[]
local function marks(which)
  return child.lua(
    [[
    local view = require("duet.review.ui").current()
    local win = view:windows()[...]
    if not win then
      return {}
    end
    local buf = vim.api.nvim_win_get_buf(win)
    local out = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.steps.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          local virt = {}
          for _, line in ipairs(mark[4].virt_lines or {}) do
            local chunks = {}
            for _, chunk in ipairs(line) do
              chunks[#chunks + 1] = { chunk[1], chunk[2] }
            end
            virt[#virt + 1] = chunks
          end
          out[#out + 1] = { mark[2] + 1, virt }
        end
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1]
    end)
    return out
  ]],
    { which or "new" }
  )
end

---Wait until the step markers of `which` are `want` (marks()); fail with them.
---@param want table[]
---@param which? "old"|"new"
local function wait_marks(want, which)
  if not h.wait(function()
    return vim.deep_equal(marks(which), want)
  end, e.TIMEOUT) then
    eq(marks(which), want)
  end
end

---A group's name line of marks(): one chunk, or two with the group's attention `suffix`.
---@param text string
---@param suffix? table the attention's chunk
---@return table[]
local function heading(text, suffix)
  return { { text, GROUP }, suffix }
end

---A title line of marks().
---@param text string
---@param hl string
---@return table[]
local function title(text, hl)
  return { { h.glyph(0xEB70) .. " step " .. text, hl } }
end

---A summary line of marks().
---@param text string
---@return table[]
local function summary(text)
  return { { "  " .. text, SUMMARY } }
end

---A note line of marks().
---@param text string
---@return table[]
local function note(text)
  return { { "  " .. text, NOTE } }
end

---The summary lines drawn in `which` (their text, the indent dropped), top to bottom.
---@param which? "old"|"new"
---@return string[]
local function summary_lines(which)
  local out = {}
  for _, mark in ipairs(marks(which)) do
    for _, line in ipairs(mark[2]) do
      if line[1][2] == SUMMARY then
        out[#out + 1] = (line[1][1]:gsub("^  ", ""))
      end
    end
  end
  return out
end

---The width of the text area of the review's new window.
---@return integer
local function text_width()
  return child.lua([[
    local info = vim.fn.getwininfo(require("duet.review.ui").current():windows().new)[1]
    return info.width - info.textoff
  ]])
end

---Wait until the summary LONG is wrapped to the new window's text width now (more than one line,
---each inside the text area with its indent, a word more would not fit, every word in order and
---whole) and its rows are on the screen as they are, none cut, between group 2's name line and
---its first step's title, each facing a blank row of the old window, with `line 8` in line on both
---sides; fail with what is drawn.
local function wait_long()
  local function check()
    local width, lines = text_width(), summary_lines("new")
    local what = vim.inspect({ width = width, lines = lines })
    if #lines < 2 or table.concat(lines, " ") ~= LONG then
      return false, what
    end
    for i, line in ipairs(lines) do
      local next_word = lines[i + 1] and lines[i + 1]:match("^%S+")
      if #line + 2 > width or (next_word and #line + 1 + #next_word + 2 <= width) then
        return false, what
      end
    end
    local want = { { EDGES, "" } }
    for _, line in ipairs(lines) do
      want[#want + 1] = { "  " .. line, "" }
    end
    vim.list_extend(
      want,
      { { h.glyph(0xEB70) .. " step 2.1: Eight", "" }, { "  About eight.", "" }, { "line 8", "line 8" } }
    )
    local got = span("new", EDGES, "line 8")
    return vim.deep_equal(got, want), what .. vim.inspect(got)
  end
  if not h.wait(function()
    return (check())
  end, e.TIMEOUT) then
    local _, what = check()
    error("the long summary: " .. what .. ", screen: " .. vim.inspect(rows()), 2)
  end
end

---No warning nor error shown, and no Vim error.
local function no_errors()
  for _, n in ipairs(e.notes(child)) do
    eq({ n.msg, n.level >= vim.log.levels.WARN }, { n.msg, false })
  end
  eq(child.lua_get("vim.v.errmsg"), "")
end

-- Two steps of group 2 on code, after group 1's.
local EIGHT = { title = "Eight", body = "About eight.", file = "nums.lua", line = 8 }
local TEN = { title = "Ten", body = "About ten.", file = "nums.lua", line = 10 }

T["two groups: group 2's name line above its first step's title while another step is current, no summary"] = function()
  explain(walk({ EIGHT, TEN }, { summary = "The edges." }))
  -- At the overview: each group's name line above its first step's title.
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), title("2.1: Eight", STEP) } },
    { 10, { title("2.2: Ten", STEP) } },
  })
  -- Group 1's step current: group 2's name line stays, without its summary.
  e.type(child, "]s")
  wait_current("1.1 Four")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", CURRENT), note("About four.") } },
    { 8, { heading(EDGES), title("2.1: Eight", STEP) } },
    { 10, { title("2.2: Ten", STEP) } },
  })
  wait_span("new", {
    { "line 7", "line 7" },
    { EDGES, "" },
    { h.glyph(0xEB70) .. " step 2.1: Eight", "" },
    { "line 8", "line 8" },
    { "line 9", "line 9" },
    { h.glyph(0xEB70) .. " step 2.2: Ten", "" },
    { "line 10", "line 10" },
  })
  eq(summary_lines("new"), {})
  no_errors()
  approve()
end

T["group 2's first step current: its summary under the name line, wrapped, again on a width change; gone on the next step"] = function()
  explain(walk({ EIGHT, TEN }, { summary = LONG }))
  -- ]g from the overview: group 1's first step; again: group 2's.
  e.type(child, "]g", "]g")
  wait_current("2.1 Eight")
  wait_long()
  local win_width = "vim.api.nvim_win_get_width(require('duet.review.ui').current():windows().new)"
  local before = { lines = #summary_lines("new"), width = text_width(), win = child.lua_get(win_width) }
  -- The panel hidden (f, from the old window): the new window wider, the summary wrapped again.
  e.cmd(child, "wincmd h")
  e.type(child, "f")
  h.wait(function()
    return text_width() > before.width
  end, e.TIMEOUT)
  eq(text_width() > before.width, true)
  wait_long()
  eq(#summary_lines("new") < before.lines, true)
  -- Narrower than at first: more lines.
  e.cmd(child, "wincmd l")
  e.cmd(child, "vertical resize " .. (before.win - 12))
  h.wait(function()
    return text_width() < before.width
  end, e.TIMEOUT)
  wait_long()
  eq(#summary_lines("new") > before.lines, true)
  -- Group 2's second step: the summary goes, the name line stays.
  e.type(child, "]s")
  wait_current("2.2 Ten")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), title("2.1: Eight", STEP) } },
    { 10, { title("2.2: Ten", CURRENT), note("About ten.") } },
  })
  wait_span("new", {
    { "line 7", "line 7" },
    { EDGES, "" },
    { h.glyph(0xEB70) .. " step 2.1: Eight", "" },
    { "line 8", "line 8" },
  })
  no_errors()
  approve()
end

T["a group's attention and reason: on its name line"] = function()
  explain(walk({ EIGHT }, { attention = "focus", reason = "edge cases", summary = "The edges." }))
  e.type(child, "]s")
  wait_current("1.1 Four")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", CURRENT), note("About four.") } },
    { 8, { heading(EDGES, { " [focus: edge cases]", FOCUS }), title("2.1: Eight", STEP) } },
  })
  wait_span(
    "new",
    { { EDGES .. " [focus: edge cases]", "" }, { h.glyph(0xEB70) .. " step 2.1: Eight", "" }, { "line 8", "line 8" } }
  )
  -- Current: the summary under the name line, the attention still on it.
  e.type(child, "]s")
  wait_current("2.1 Eight")
  wait_span("new", {
    { EDGES .. " [focus: edge cases]", "" },
    { "  The edges.", "" },
    { h.glyph(0xEB70) .. " step 2.1: Eight [focus: edge cases]", "" },
    { "  About eight.", "" },
    { "line 8", "line 8" },
  })
  no_errors()
  approve()
end

T["a group whose first step is text: the heading above its first step on a file, the summary while that step is current"] = function()
  explain(walk({ { title = "Why", body = "Because." }, EIGHT }, { summary = "The edges." }))
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), title("2.2: Eight", STEP) } },
  })
  -- The text step current: the summary on its page (#745), not in the diff.
  e.type(child, "]s", "]s")
  wait_current("2.1 Why")
  wait_page({ "Edges › Why", "The edges." })
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), title("2.2: Eight", STEP) } },
  })
  -- The first step on a file current: the summary under the name line.
  e.type(child, "]s")
  wait_current("2.2 Eight")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), summary("The edges."), title("2.2: Eight", CURRENT), note("About eight.") } },
  })
  wait_span("new", {
    { "line 7", "line 7" },
    { EDGES, "" },
    { "  The edges.", "" },
    { h.glyph(0xEB70) .. " step 2.2: Eight", "" },
    { "  About eight.", "" },
    { "line 8", "line 8" },
  })
  no_errors()
  approve()
end

T["a first step on the old side: the heading in the old window, the windows in line below"] = function()
  explain(walk({
    { title = "Old three", body = "It was.", file = "nums.lua", side = "old", line = 3 },
    EIGHT,
  }, { summary = "Old part.\nTwo lines." }))
  -- Group 2's first step current: its heading and summary in the old window, the new one padded.
  e.type(child, "]s", "]s")
  wait_current("2.1 Old three")
  wait_marks({
    {
      3,
      {
        heading(EDGES),
        summary("Old part."),
        summary("Two lines."),
        title("2.1: Old three", CURRENT),
        note("It was."),
      },
    },
  }, "old")
  wait_marks({ { 4, { heading(CORE), title("1.1: Four", STEP) } }, { 8, { title("2.2: Eight", STEP) } } }, "new")
  wait_span("old", {
    { "line 2", "line 2" },
    { EDGES, "" },
    { "  Old part.", "" },
    { "  Two lines.", "" },
    { h.glyph(0xEB70) .. " step 2.1: Old three", "" },
    { "  It was.", "" },
    { "line 3", "line 3" },
    { "", CORE },
    { "", h.glyph(0xEB70) .. " step 1.1: Four" },
    { "line 4", "line 4" },
  })
  eq(summary_lines("new"), {})
  -- Group 1's step current: the old window's heading without the summary, still in line.
  e.type(child, "[s")
  wait_current("1.1 Four")
  wait_marks({ { 3, { heading(EDGES), title("2.1: Old three", STEP) } } }, "old")
  wait_span("old", {
    { "line 2", "line 2" },
    { EDGES, "" },
    { h.glyph(0xEB70) .. " step 2.1: Old three", "" },
    { "line 3", "line 3" },
    { "", CORE },
    { "", h.glyph(0xEB70) .. " step 1.1: Four" },
    { "", "  About four." },
    { "line 4", "line 4" },
  })
  no_errors()
  approve()
end

T["the panel shows no group summary for a step on code"] = function()
  explain(walk({ EIGHT, { title = "Why", body = "Because." } }, { summary = "The edges." }))
  e.type(child, "]g", "]g")
  wait_current("2.1 Eight")
  -- The summary in the diff, under the name line; the panel's description empty.
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), summary("The edges."), title("2.1: Eight", CURRENT), note("About eight.") } },
  })
  eq(panel_head(), { "uncommitted changes", "? help" })
  -- A text step of the group: the summary on its page (#745).
  e.type(child, "]s")
  wait_current("2.2 Why")
  wait_page({ "Edges › Why", "The edges." })
  no_errors()
  -- The focus in the page: q closes it, back to the diff.
  e.type(child, "q")
  approve()
end

T["the group duet adds for uncovered changes: its name line above its first step's title"] = function()
  -- Line 1's change covered, line 12's not: duet adds the group "Not covered by the explanation".
  explain({
    title = "Nums",
    overview = "Upper-cased lines 1 and 12.",
    groups = { { title = "Core", steps = { { title = "One", body = "About one.", file = "nums.lua", line = 1 } } } },
  })
  local uncovered = "Group 2/2: Not covered by the explanation"
  -- The panel hidden: the name line fits the wider window.
  e.cmd(child, "wincmd l")
  e.type(child, "f")
  h.wait(function()
    return child.lua_get("require('duet.review.ui').current():panel_window()") == vim.NIL
  end, e.TIMEOUT)
  -- Another step current: the name line above the uncovered step's title.
  e.type(child, "]g")
  wait_current("1.1 One")
  wait_marks({
    { 1, { heading("Group 1/2: Core"), title("1.1: One", CURRENT), note("About one.") } },
    { 12, { heading(uncovered), title("2.1: nums.lua:12", STEP) } },
  })
  wait_span("new", {
    { "line 11", "line 11" },
    { uncovered, "" },
    { h.glyph(0xEB70) .. " step 2.1: nums.lua:12", "" },
    { "LINE 12", "line 12" },
  })
  -- Its step current (]g): the name line stays, no summary (the group has none).
  e.type(child, "]g")
  wait_current("2.1 nums.lua:12")
  wait_marks({
    { 1, { heading("Group 1/2: Core"), title("1.1: One", STEP) } },
    { 12, { heading(uncovered), title("2.1: nums.lua:12", CURRENT) } },
  })
  wait_span("new", {
    { "line 11", "line 11" },
    { uncovered, "" },
    { h.glyph(0xEB70) .. " step 2.1: nums.lua:12", "" },
    { "LINE 12", "line 12" },
  })
  eq(summary_lines("new"), {})
  no_errors()
  approve()
end

T["a group's first step on the line of another group's step: after that step's title, in line"] = function()
  explain({
    title = "Nums",
    overview = "Upper-cased lines 1 and 12.",
    groups = {
      {
        title = "Core",
        steps = {
          { title = "Four", body = "About four.", file = "nums.lua", line = 4 },
          { title = "Eight", body = "About eight.", file = "nums.lua", line = 8 },
        },
      },
      {
        title = "Edges",
        summary = "The edges.",
        steps = { { title = "Also eight", body = "Again.", file = "nums.lua", line = 8 }, REST },
      },
    },
  })
  -- Group 1's step on line 8 current: its title and note, then group 2's name line and title.
  e.type(child, "]s", "]s")
  wait_current("1.2 Eight")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    {
      8,
      { title("1.2: Eight", CURRENT), note("About eight."), heading(EDGES), title("2.1: Also eight", STEP) },
    },
  })
  wait_span("new", {
    { "line 7", "line 7" },
    { h.glyph(0xEB70) .. " step 1.2: Eight", "" },
    { "  About eight.", "" },
    { EDGES, "" },
    { h.glyph(0xEB70) .. " step 2.1: Also eight", "" },
    { "line 8", "line 8" },
    { "line 9", "line 9" },
  })
  -- Group 2's step current: its summary between the name line and its title.
  e.type(child, "]s")
  wait_current("2.1 Also eight")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    {
      8,
      {
        title("1.2: Eight", STEP),
        heading(EDGES),
        summary("The edges."),
        title("2.1: Also eight", CURRENT),
        note("Again."),
      },
    },
  })
  wait_span("new", {
    { "line 7", "line 7" },
    { h.glyph(0xEB70) .. " step 1.2: Eight", "" },
    { EDGES, "" },
    { "  The edges.", "" },
    { h.glyph(0xEB70) .. " step 2.1: Also eight", "" },
    { "  Again.", "" },
    { "line 8", "line 8" },
    { "line 9", "line 9" },
  })
  no_errors()
  approve()
end

T["DuetExplainSummary: Comment by default; a user's definition wins, before and after :colorscheme"] = function()
  -- The user's own, set again after each :colorscheme (which clears it), as a config does.
  child.lua([[
    local function own()
      vim.api.nvim_set_hl(0, "DuetExplainSummary", { fg = "#ff0000" })
    end
    own()
    vim.api.nvim_create_autocmd("ColorScheme", { callback = own })
  ]])
  explain(walk({ EIGHT }, { summary = "The edges." }))
  e.type(child, "]g", "]g")
  local want = {
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), summary("The edges."), title("2.1: Eight", CURRENT), note("About eight.") } },
  }
  -- The summary is drawn with the group.
  wait_marks(want)
  local function group()
    return child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetExplainSummary' })")
  end
  local mine = { fg = 0xff0000 }
  eq(group(), mine)
  e.cmd(child, "colorscheme habamax")
  eq(group(), mine)
  wait_marks(want)
  no_errors()
  approve()
end

T["DuetExplainSummary links to Comment by default, again after :colorscheme"] = function()
  explain(walk({ EIGHT }, { summary = "The edges." }))
  e.type(child, "]g", "]g")
  wait_marks({
    { 4, { heading(CORE), title("1.1: Four", STEP) } },
    { 8, { heading(EDGES), summary("The edges."), title("2.1: Eight", CURRENT), note("About eight.") } },
  })
  local function link()
    return child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetExplainSummary' }).link")
  end
  eq(link(), "Comment")
  e.cmd(child, "colorscheme habamax")
  eq(link(), "Comment")
  no_errors()
  approve()
end

return T
