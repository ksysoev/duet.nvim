-- Acceptance tests of the explanation's note in the diff (issue #545): the agent calls the MCP
-- tool `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the
-- agent. The current step's body is drawn under its title, above the step's first line, in the
-- diff window of its side, wrapped to that window's text width; the other window is padded, so
-- the sides stay in line; the panel's description is empty for a step on code. The agent's
-- terminal runs the Claude-like fake.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

local STEP = "DuetExplainStep"
local CURRENT = "DuetExplainStepCurrent"
local NOTE = "DuetExplainNote"
-- The group's name line above the title of its first step on code, and its summary under it
-- while that step is current (#546).
local GROUP = "DuetExplainGroup"
local SUMMARY = "DuetExplainSummary"
local HEADING = "Group 1/1: Core"

-- nums.lua as committed, and in the worktree: its first and last lines upper-cased, so every
-- line between them is context of a change (none folded).
local OLD = e.numbered(12)
local NEW = vim.list_extend(vim.list_extend({ "LINE 1" }, vim.list_slice(OLD, 2, 11)), { "LINE 12" })

-- ctx.lua, committed and not changed: a context step's file.
local CTX = { "c1", "c2", "c3", "c4" }

-- The rest of the file, a step on no line: the change is covered (no group "Not covered", nor
-- its markers).
local REST = { title = "The rest", body = "The whole file.", file = "nums.lua" }

-- A body of one long line: wider than a diff window of the 120 columns.
local WORDS = {}
for i = 1, 40 do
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

---Commit OLD as nums.lua (and ctx.lua) and write NEW in the project, run `:Duet`, start the
---bridge for its session and call `w` as call 1; wait until the review shows nums.lua. The
---review's keys on the file's own buffer follow <LocalLeader>, here `,`. With `new` (and `old`),
---nums.lua's lines in the project (and those committed) in place of NEW (and OLD).
---@param w table
---@param new? string[]
---@param old? string[]
local function explain(w, new, old)
  h.git_repo({
    { files = { ["nums.lua"] = old or OLD, ["ctx.lua"] = CTX }, message = "initial" },
    { files = { ["nums.lua"] = new or NEW } },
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

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---Approve the review from the file's own buffer, or with `key` (e.g. `q` in another window).
---@param key? string
local function approve(key)
  e.type(child, key or ",q")
  eq(answer(1), { APPROVED, false })
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local view = require("duet.review.ui").current()
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  ]])
end

---The panel's lines above its outline (above the line of the entry `Overview`): the label, the
---description and the help line.
---@return string[]
local function panel_head()
  local lines = panel()
  for i, line in ipairs(lines) do
    if line:find("Overview", 1, true) then
      return vim.list_slice(lines, 1, i - 1)
    end
  end
  return lines
end

-- The panel's head with an empty description.
local NO_DESCRIPTION = { "uncommitted changes", "? help" }

---The label of the panel's current entry (its `>` and marks dropped): where the explanation is.
---@return string|nil
local function current()
  for _, line in ipairs(panel()) do
    if vim.startswith(line, ">") then
      return (line:gsub("^>[ " .. h.glyph(0xEAB2) .. "]*", ""))
    end
  end
end

---The screen rows of the current review's diff windows, from their top: `{ old = { … }, new =
---{ … } }`, each row's text area with the blanks at its end dropped (a note's indent kept).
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
      -- The text rows, below the winbar (#528).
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

---A title line of marks(): one chunk, or two with an attention's `suffix`.
---@param text string
---@param hl string
---@param suffix? table the attention's chunk
---@return table[]
local function title(text, hl, suffix)
  return { { h.glyph(0xEB70) .. " step " .. text, hl }, suffix }
end

---The group's name line of marks(): one chunk, or two with the group's attention `suffix`.
---@param suffix? table the attention's chunk
---@return table[]
local function heading(suffix)
  return { { HEADING, GROUP }, suffix }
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

---The note lines drawn in `which` (their text, the indent dropped), top to bottom.
---@param which? "old"|"new"
---@return string[]
local function note_lines(which)
  local out = {}
  for _, mark in ipairs(marks(which)) do
    for _, line in ipairs(mark[2]) do
      if line[1][2] == NOTE then
        out[#out + 1] = (line[1][1]:gsub("^  ", ""))
      end
    end
  end
  return out
end

---The width of the text area of the review's `which` window.
---@param which "old"|"new"
---@return integer
local function text_width(which)
  return child.lua(
    [[
    local info = vim.fn.getwininfo(require("duet.review.ui").current():windows()[...])[1]
    return info.width - info.textoff
  ]],
    { which }
  )
end

---Whether the note of LONG is wrapped to the text width of the new window now: more than one
---line, each inside the text area with its indent, a word more would not fit, every word in
---order and whole.
---@return boolean ok
---@return string what
local function long_wrapped()
  local width = text_width("new")
  local lines = note_lines("new")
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
  return true, what
end

---Wait until the note of LONG is wrapped to the new window's width (long_wrapped()) and its rows
---are on the screen as they are, none cut, between the step's title and `line 5`, each facing a
---blank row of the old window, with `line 5` in line on both sides.
local function wait_long()
  local function check()
    local ok, what = long_wrapped()
    if not ok then
      return false, what
    end
    local want = { { h.glyph(0xEB70) .. " step 1.1: Long", "" } }
    for _, line in ipairs(note_lines("new")) do
      want[#want + 1] = { "  " .. line, "" }
    end
    want[#want + 1] = { "line 5", "line 5" }
    local got = span("new", want[1][1], "line 5")
    return vim.deep_equal(got, want), what .. vim.inspect(got)
  end
  if not h.wait(function()
    return (check())
  end, e.TIMEOUT) then
    local _, what = check()
    error("the long note: " .. what .. ", screen: " .. vim.inspect(rows()), 2)
  end
end

---No warning nor error shown, and no Vim error.
local function no_errors()
  for _, n in ipairs(e.notes(child)) do
    eq({ n.msg, n.level >= vim.log.levels.WARN }, { n.msg, false })
  end
  eq(child.lua_get("vim.v.errmsg"), "")
end

T["a step with a body: its lines between its title and its first line, the description empty"] = function()
  explain(walk({ { title = "Five", body = "First line.\n\nSecond line.", file = "nums.lua", line = 5 } }))
  -- At the overview: the step's title only; the overview on its page (#745), not in the panel.
  wait_marks({ { 5, { heading(), title("1.1: Five", STEP) } } })
  eq(panel_head(), NO_DESCRIPTION)
  eq(e.page_lines(child), { "Nums", "", "Upper-cased line 1." })
  e.type(child, "]s")
  wait_marks({
    { 5, { heading(), title("1.1: Five", CURRENT), note("First line."), note(""), note("Second line.") } },
  })
  -- On the screen, in the new window (the step's side), each row facing a blank row of the old
  -- one, down to the step's first line.
  wait_span("new", {
    { "line 4", "line 4" },
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: Five", "" },
    { "  First line.", "" },
    { "", "" },
    { "  Second line.", "" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
  })
  eq(marks("old"), {})
  -- The panel: the current entry, and no description.
  eq(current(), "1.1 Five")
  eq(panel_head(), NO_DESCRIPTION)
  no_errors()
  approve()
end

T["a body wider than the window: wrapped at spaces, and again when the window's width changes"] = function()
  explain(walk({ { title = "Long", body = LONG, file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  wait_long()
  local wide = #note_lines("new")
  -- Narrower: more rows; wider again: fewer. The old window's blank rows follow each time.
  local width = child.lua_get("vim.api.nvim_win_get_width(require('duet.review.ui').current():windows().new)")
  e.cmd(child, "vertical resize " .. (width - 14))
  h.wait(function()
    return #note_lines("new") > wide
  end, e.TIMEOUT)
  wait_long()
  local narrow = #note_lines("new")
  eq(narrow > wide, true)
  e.cmd(child, "vertical resize " .. (width + 10))
  h.wait(function()
    return #note_lines("new") < narrow
  end, e.TIMEOUT)
  wait_long()
  eq(#note_lines("new") < narrow, true)
  no_errors()
  approve()
end

T["two steps on a file: the current one's note only; after ]s the other's"] = function()
  explain(walk({
    { title = "Four", body = "About four.", file = "nums.lua", line = 4 },
    { title = "Eight", body = "About eight.", file = "nums.lua", line = 8 },
  }))
  e.type(child, "]s")
  wait_marks({
    { 4, { heading(), title("1.1: Four", CURRENT), note("About four.") } },
    { 8, { title("1.2: Eight", STEP) } },
  })
  wait_span("new", {
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: Four", "" },
    { "  About four.", "" },
    { "line 4", "line 4" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
    { "line 7", "line 7" },
    { h.glyph(0xEB70) .. " step 1.2: Eight", "" },
    { "line 8", "line 8" },
  })
  e.type(child, "]s")
  wait_marks({
    { 4, { heading(), title("1.1: Four", STEP) } },
    { 8, { title("1.2: Eight", CURRENT), note("About eight.") } },
  })
  wait_span("new", {
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: Four", "" },
    { "line 4", "line 4" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
    { "line 7", "line 7" },
    { h.glyph(0xEB70) .. " step 1.2: Eight", "" },
    { "  About eight.", "" },
    { "line 8", "line 8" },
  })
  eq({ current(), panel_head() }, { "1.2 Eight", NO_DESCRIPTION })
  -- Back, and to the step on no line: no note in the diff.
  e.type(child, "[s")
  wait_marks({
    { 4, { heading(), title("1.1: Four", CURRENT), note("About four.") } },
    { 8, { title("1.2: Eight", STEP) } },
  })
  e.type(child, "]s", "]s")
  wait_marks({ { 4, { heading(), title("1.1: Four", STEP) } }, { 8, { title("1.2: Eight", STEP) } } })
  no_errors()
  approve()
end

T["two steps on one line: the current one's note between its title and the other's"] = function()
  explain(walk({
    { title = "First", body = "Note one.", file = "nums.lua", line = 7 },
    { title = "Second", body = "Note two.", file = "nums.lua", line = 7 },
  }))
  e.type(child, "]s")
  wait_marks({
    { 7, { heading(), title("1.1: First", CURRENT), note("Note one."), title("1.2: Second", STEP) } },
  })
  wait_span("new", {
    { "line 6", "line 6" },
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: First", "" },
    { "  Note one.", "" },
    { h.glyph(0xEB70) .. " step 1.2: Second", "" },
    { "line 7", "line 7" },
  })
  e.type(child, "]s")
  wait_marks({
    { 7, { heading(), title("1.1: First", STEP), title("1.2: Second", CURRENT), note("Note two.") } },
  })
  wait_span("new", {
    { "line 6", "line 6" },
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: First", "" },
    { h.glyph(0xEB70) .. " step 1.2: Second", "" },
    { "  Note two.", "" },
    { "line 7", "line 7" },
  })
  no_errors()
  approve()
end

T["a step on the old side: its note in the old window; the windows in line below, both ways"] = function()
  explain(walk({
    { title = "Old three", body = "It was.\nStill is.", file = "nums.lua", side = "old", line = 3 },
    { title = "New seven", body = "It is.\nAnd more.", file = "nums.lua", line = 7 },
  }))
  -- The old side's step: its note in the old window, the new one padded by its three rows.
  e.type(child, "]s")
  wait_marks({ { 3, { heading(), title("1.1: Old three", CURRENT), note("It was."), note("Still is.") } } }, "old")
  wait_marks({ { 7, { title("1.2: New seven", STEP) } } }, "new")
  wait_span("old", {
    { "line 2", "line 2" },
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: Old three", "" },
    { "  It was.", "" },
    { "  Still is.", "" },
    { "line 3", "line 3" },
    { "line 4", "line 4" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
    { "", h.glyph(0xEB70) .. " step 1.2: New seven" },
    { "line 7", "line 7" },
    { "line 8", "line 8" },
  })
  eq(note_lines("new"), {})
  -- The new side's step: its note in the new window, the old one padded by its three rows.
  e.type(child, "]s")
  wait_marks({ { 3, { heading(), title("1.1: Old three", STEP) } } }, "old")
  wait_marks({ { 7, { title("1.2: New seven", CURRENT), note("It is."), note("And more.") } } }, "new")
  wait_span("new", {
    { "line 2", "line 2" },
    { "", HEADING },
    { "", h.glyph(0xEB70) .. " step 1.1: Old three" },
    { "line 3", "line 3" },
    { "line 4", "line 4" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
    { h.glyph(0xEB70) .. " step 1.2: New seven", "" },
    { "  It is.", "" },
    { "  And more.", "" },
    { "line 7", "line 7" },
    { "line 8", "line 8" },
  })
  eq(note_lines("old"), {})
  eq({ current(), panel_head() }, { "1.2 New seven", NO_DESCRIPTION })
  no_errors()
  approve()
end

T["a context step's note starts with the context line; the attention and reason on the current title"] = function()
  local focus = "DuetExplainFocus"
  -- The group's attention and reason, on its name line above its first step.
  local concurrency = { " [focus: concurrency]", focus }
  explain(walk({
    { title = "Own", body = "Mine.", file = "nums.lua", line = 4, attention = "focus", reason = "public API" },
    { title = "Group's", body = "Theirs.", file = "nums.lua", line = 8 },
    { title = "Helper", body = "Called here.", file = "ctx.lua", line = 2 },
    { title = "Bare", body = "", file = "ctx.lua", line = 4 },
  }, { attention = "focus", reason = "concurrency" }))
  -- The step's own attention and reason, on its title line while it is the current step.
  e.type(child, "]s")
  wait_marks({
    { 4, { heading(concurrency), title("1.1: Own", CURRENT, { " [focus: public API]", focus }), note("Mine.") } },
    { 8, { title("1.2: Group's", STEP) } },
  })
  wait_span("new", {
    { HEADING .. " [focus: concurrency]", "" },
    { h.glyph(0xEB70) .. " step 1.1: Own [focus: public API]", "" },
    { "  Mine.", "" },
    { "line 4", "line 4" },
  })
  -- Its group's, for a step with none of its own.
  e.type(child, "]s")
  wait_marks({
    { 4, { heading(concurrency), title("1.1: Own", STEP) } },
    { 8, { title("1.2: Group's", CURRENT, { " [focus: concurrency]", focus }), note("Theirs.") } },
  })
  wait_span("new", {
    { HEADING .. " [focus: concurrency]", "" },
    { h.glyph(0xEB70) .. " step 1.1: Own", "" },
    { "line 4", "line 4" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
    { "line 7", "line 7" },
    { h.glyph(0xEB70) .. " step 1.2: Group's [focus: concurrency]", "" },
    { "  Theirs.", "" },
    { "line 8", "line 8" },
  })
  -- The context step: its file alone, the line that says so first, then its body.
  e.type(child, "]s")
  wait_marks({
    {
      2,
      {
        title("1.3: Helper", CURRENT, { " [focus: concurrency]", focus }),
        note("Not in the diff, shown for context."),
        note("Called here."),
      },
    },
    { 4, { title("1.4: Bare", STEP) } },
  })
  eq(child.lua_get("require('duet.review.ui').current().shown"), "ctx.lua")
  eq(span("new", "c1", "c2"), {
    { "c1", vim.NIL },
    { h.glyph(0xEB70) .. " step 1.3: Helper [focus: concurrency]", vim.NIL },
    { "  Not in the diff, shown for context.", vim.NIL },
    { "  Called here.", vim.NIL },
    { "c2", vim.NIL },
  })
  eq({ current(), panel_head() }, { "1.3 Helper [context]", NO_DESCRIPTION })
  -- A context step with an empty body: that line alone.
  e.type(child, "]s")
  wait_marks({
    { 2, { title("1.3: Helper", STEP) } },
    {
      4,
      { title("1.4: Bare", CURRENT, { " [focus: concurrency]", focus }), note("Not in the diff, shown for context.") },
    },
  })
  no_errors()
  approve("q")
end

T["the overview and a text step: their text on their page, not in the panel, no note in the diff"] = function()
  explain(walk({
    { title = "Five", body = "About five.", file = "nums.lua", line = 5 },
    { title = "Why", body = "Because.\nReally." },
  }, { summary = "The core." }))
  -- The overview, on its page (#745).
  eq(panel_head(), NO_DESCRIPTION)
  eq(e.page_lines(child), { "Nums", "", "Upper-cased line 1." })
  wait_marks({ { 5, { heading(), title("1.1: Five", STEP) } } })
  eq({ note_lines("new"), note_lines("old") }, { {}, {} })
  -- The step on code, then the text step: the diff stays, the note and the group's summary go.
  e.type(child, "]s")
  wait_marks({ { 5, { heading(), summary("The core."), title("1.1: Five", CURRENT), note("About five.") } } })
  eq(panel_head(), NO_DESCRIPTION)
  e.type(child, "]s")
  wait_marks({ { 5, { heading(), title("1.1: Five", STEP) } } })
  eq(panel_head(), NO_DESCRIPTION)
  eq(e.page_lines(child), {
    "Group 1/1 · Step 2/3",
    "Core › Why",
    "The core.",
    "",
    "Because.",
    "Really.",
  })
  eq({ note_lines("new"), note_lines("old") }, { {}, {} })
  -- The page closed (]s put the focus in it, gm closes it), so the screen shows the diff under it.
  eq(
    h.wait(function()
      return child.lua_get("vim.api.nvim_buf_get_name(0)"):find("explain-page", 1, true) ~= nil
    end, e.TIMEOUT),
    true
  )
  e.type(child, "gm")
  eq(
    h.wait(function()
      return e.page_lines(child) == nil
    end, e.TIMEOUT),
    true
  )
  wait_span(
    "new",
    { { "line 4", "line 4" }, { HEADING, "" }, { h.glyph(0xEB70) .. " step 1.1: Five", "" }, { "line 5", "line 5" } }
  )
  -- Back at the overview.
  e.type(child, "[s", "[s")
  h.wait(function()
    return current() == "Overview"
  end, e.TIMEOUT)
  eq(panel_head(), NO_DESCRIPTION)
  eq(e.page_lines(child), { "Nums", "", "Upper-cased line 1." })
  wait_marks({ { 5, { heading(), title("1.1: Five", STEP) } } })
  no_errors()
  -- The focus in the overview's page: q closes it, back to the diff.
  eq(e.in_page(child), true)
  e.type(child, "q")
  approve()
end

T["f hides the panel: the current step's note stays in the diff, wrapped to the wider window"] = function()
  explain(walk({ { title = "Long", body = LONG, file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  wait_long()
  local before = { lines = #note_lines("new"), width = text_width("new") }
  -- From the old window: f is the review's key there.
  e.cmd(child, "wincmd h")
  e.type(child, "f")
  h.wait(function()
    return child.lua_get("require('duet.review.ui').current():panel_window()") == vim.NIL
      and text_width("new") > before.width
  end, e.TIMEOUT)
  eq(child.lua_get("require('duet.review.ui').current():panel_window()"), vim.NIL)
  eq(text_width("new") > before.width, true)
  wait_long()
  eq(#note_lines("new") <= before.lines, true)
  -- The panel back: wrapped to the narrower window again.
  e.type(child, "f")
  h.wait(function()
    return text_width("new") == before.width
  end, e.TIMEOUT)
  wait_long()
  eq(#note_lines("new"), before.lines)
  no_errors()
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().old)")
  approve("q")
end

T["a line added above the step in the file's own buffer: its title and note above its moved first line"] = function()
  explain(walk({ { title = "Five", body = "About five.\nMore.", file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  wait_marks({ { 5, { heading(), title("1.1: Five", CURRENT), note("About five."), note("More.") } } })
  e.type(child, "3G", "Oadded<Esc>")
  eq(e.buffer_lines(child, "nums.lua")[3], "added")
  wait_marks({ { 6, { heading(), title("1.1: Five", CURRENT), note("About five."), note("More.") } } })
  -- The added line faces a filler line; the note's rows a blank row each, the lines below in line.
  wait_span("new", {
    { "line 4", "line 4" },
    { HEADING, "" },
    { h.glyph(0xEB70) .. " step 1.1: Five", "" },
    { "  About five.", "" },
    { "  More.", "" },
    { "line 5", "line 5" },
    { "line 6", "line 6" },
  })
  -- Away and back: still above its moved line.
  e.type(child, "[s", "]s")
  wait_marks({ { 6, { heading(), title("1.1: Five", CURRENT), note("About five."), note("More.") } } })
  no_errors()
  approve()
end

-- A row of diff mode's filler lines, in top_rows().
local FILLER = "-"

---The first `n` screen rows of the review's diff windows: `{ new = { … }, old = { … } }`, the
---old window's sorted when `sorted` (a title and blank rows above a first line: in Neovim's
---order); a row of filler lines is FILLER.
---@param n integer
---@param sorted? boolean
---@return table
local function top_rows(n, sorted)
  local now = rows()
  ---@param list string[]
  ---@return string[]
  local function first(list)
    return vim.tbl_map(function(text)
      return text:match("^%-+$") and FILLER or text
    end, vim.list_slice(list, 1, n))
  end
  local old = first(now.old or {})
  local new = first(now.new or {})
  if sorted then
    table.sort(old)
    table.sort(new)
  end
  return { new = new, old = old }
end

---Wait until the first rows of the diff windows are `want` (top_rows()); fail with the screen.
---@param want { new: string[], old: string[] }
---@param sorted? boolean
local function wait_top(want, sorted)
  local n = #want.new
  if sorted then
    table.sort(want.new)
    table.sort(want.old)
  end
  if not h.wait(function()
    return vim.deep_equal(top_rows(n, sorted), want)
  end, e.TIMEOUT) then
    error(("the top rows: %s, wanted %s"):format(vim.inspect(rows()), vim.inspect(want)), 2)
  end
end

T["a step on line 1: its note above it, the windows' first lines in line, both sides and back"] = function()
  explain(walk({
    { title = "New one", body = "Top.\nMore.", file = "nums.lua", line = 1 },
    { title = "Old one", body = "Was.\nGone.\nLong ago.", file = "nums.lua", side = "old", line = 1 },
    { title = "Eight", body = "About eight.", file = "nums.lua", line = 8 },
  }))
  -- The new side's step: its group's name line, its title and note above LINE 1, the old
  -- window's line 1 in line (its own step's title and three blank rows above it).
  local on_new = {
    new = { HEADING, h.glyph(0xEB70) .. " step 1.1: New one", "  Top.", "  More.", "LINE 1", "line 2" },
    old = { "", "", "", h.glyph(0xEB70) .. " step 1.2: Old one", "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_marks({
    { 1, { heading(), title("1.1: New one", CURRENT), note("Top."), note("More.") } },
    { 8, { title("1.3: Eight", STEP) } },
  })
  wait_top(vim.deepcopy(on_new), true)
  eq(vim.list_slice(rows().new, 1, 6), on_new.new)
  eq(vim.list_slice(rows().old, 5, 6), { "line 1", "line 2" })
  -- The cursor moved in each window: diff mode syncs the other one, and they stay in line.
  e.type(child, "j")
  wait_top(vim.deepcopy(on_new), true)
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().old)")
  e.type(child, "j")
  wait_top(vim.deepcopy(on_new), true)
  -- The old side's step: its four rows in the old window, the new one's name line, title and two
  -- blank rows.
  local on_old = {
    new = { "", "", HEADING, h.glyph(0xEB70) .. " step 1.1: New one", "LINE 1", "line 2" },
    old = { h.glyph(0xEB70) .. " step 1.2: Old one", "  Was.", "  Gone.", "  Long ago.", "line 1", "line 2" },
  }
  e.type(child, ",]s")
  wait_marks({ { 1, { title("1.2: Old one", CURRENT), note("Was."), note("Gone."), note("Long ago.") } } }, "old")
  wait_top(vim.deepcopy(on_old), true)
  eq(vim.list_slice(rows().old, 1, 6), on_old.old)
  eq(vim.list_slice(rows().new, 5, 6), { "LINE 1", "line 2" })
  -- Away to a step below, and back to each: in line again.
  e.type(child, "]s")
  wait_marks({
    { 1, { heading(), title("1.1: New one", STEP) } },
    { 8, { title("1.3: Eight", CURRENT), note("About eight.") } },
  })
  e.type(child, "[s")
  wait_marks({ { 1, { title("1.2: Old one", CURRENT), note("Was."), note("Gone."), note("Long ago.") } } }, "old")
  wait_top(vim.deepcopy(on_old), true)
  e.type(child, "[s")
  wait_marks({
    { 1, { heading(), title("1.1: New one", CURRENT), note("Top."), note("More.") } },
    { 8, { title("1.3: Eight", STEP) } },
  })
  wait_top(vim.deepcopy(on_new), true)
  -- Scrolled down a row and up again: the windows together.
  e.type(child, "<C-e>")
  wait_top({
    new = vim.list_slice(on_new.new, 2, 6),
    old = { "", "", h.glyph(0xEB70) .. " step 1.2: Old one", "line 1", "line 2" },
  }, true)
  e.type(child, "<C-y>")
  wait_top(vim.deepcopy(on_new), true)
  no_errors()
  approve()
end

---Turn the mouse wheel `dir` ("Up" or "Down") over the review's `which` window.
---@param which "old"|"new"
---@param dir string
local function wheel(which, dir)
  local pos = child.lua(
    [[
    local win = require("duet.review.ui").current():windows()[...]
    return vim.fn.win_screenpos(win)
  ]],
    { which }
  )
  e.click_at(child, pos[1] + 6, pos[2] + 8, ("<ScrollWheel%s>"):format(dir))
end

T["a step on line 1: the mouse wheel over the other window scrolls it, and the windows together"] = function()
  -- Neovim's default: three rows a turn.
  e.cmd(child, "set mousescroll=ver:3,hor:6")
  explain(walk({
    { title = "Three rows", body = "Top.", file = "nums.lua", line = 1 },
    { title = "Four rows", body = "One.\nTwo.\nThree.", file = "nums.lua", side = "old", line = 1 },
  }))
  -- Three rows above line 1 (#545: a turn of the wheel over the other window was undone, as it
  -- left that window where diff mode puts it). The focus is in the new window.
  local three = {
    new = { HEADING, h.glyph(0xEB70) .. " step 1.1: Three rows", "  Top.", "LINE 1", "line 2" },
    old = { "", "", h.glyph(0xEB70) .. " step 1.2: Four rows", "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_top(vim.deepcopy(three), true)
  wheel("old", "Down")
  wait_top({ new = { "LINE 1", "line 2" }, old = { "line 1", "line 2" } })
  wheel("old", "Up")
  wait_top(vim.deepcopy(three), true)
  -- Over the current window too.
  wheel("new", "Down")
  wait_top({ new = { "LINE 1", "line 2" }, old = { "line 1", "line 2" } })
  wheel("new", "Up")
  wait_top(vim.deepcopy(three), true)
  -- Four rows: a turn leaves one. The focus is in the old window.
  local four = {
    new = { "", "", HEADING, h.glyph(0xEB70) .. " step 1.1: Three rows", "LINE 1", "line 2" },
    old = { h.glyph(0xEB70) .. " step 1.2: Four rows", "  One.", "  Two.", "  Three.", "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_top(vim.deepcopy(four), true)
  wheel("new", "Down")
  wait_top({
    new = { h.glyph(0xEB70) .. " step 1.1: Three rows", "LINE 1", "line 2" },
    old = { "  Three.", "line 1", "line 2" },
  })
  wheel("new", "Up")
  wait_top(vim.deepcopy(four), true)
  wheel("old", "Down")
  wait_top({
    new = { h.glyph(0xEB70) .. " step 1.1: Three rows", "LINE 1", "line 2" },
    old = { "  Three.", "line 1", "line 2" },
  })
  -- A move of the cursor (diff mode syncs the other window) keeps them there.
  e.type(child, "j")
  h.settle(100)
  wait_top({
    new = { h.glyph(0xEB70) .. " step 1.1: Three rows", "LINE 1", "line 2" },
    old = { "  Three.", "line 1", "line 2" },
  })
  no_errors()
  approve()
end

---Wait until the review's diff windows show `text` on the same screen row (the lines of the
---two sides in line); fail with the screen.
---@param new_text string the new window's row
---@param old_text string the old window's row
local function wait_in_line(new_text, old_text)
  local function row(list, text)
    for r, shown in ipairs(list or {}) do
      if shown == text then
        return r
      end
    end
  end
  if
    not h.wait(function()
      local now = rows()
      local r = row(now.new, new_text)
      return r ~= nil and r == row(now.old, old_text)
    end, e.TIMEOUT)
  then
    error(("%q and %q are not in line: %s"):format(new_text, old_text, vim.inspect(rows())), 2)
  end
end

T["lines added at the top: a note on the first unchanged line and inside them, the windows in line"] = function()
  explain(
    walk({
      { title = "Three", body = "Top.\nMore.", file = "nums.lua", line = 3 },
      { title = "Two", body = "In.\nSide.", file = "nums.lua", line = 2 },
    }),
    vim.list_extend({ "added 1", "added 2" }, OLD)
  )
  -- The step on the first unchanged line: the old window has only filler lines for the lines
  -- above it, above its first line, where the pad draws nothing. As many blank rows there as the
  -- markers have (the other step's title too).
  local on_three = {
    new = {
      "added 1",
      h.glyph(0xEB70) .. " step 1.2: Two",
      "added 2",
      HEADING,
      h.glyph(0xEB70) .. " step 1.1: Three",
      "  Top.",
      "  More.",
      "line 1",
      "line 2",
    },
    old = { "", "", "", "", "", FILLER, FILLER, "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_marks({
    { 2, { title("1.2: Two", STEP) } },
    { 3, { heading(), title("1.1: Three", CURRENT), note("Top."), note("More.") } },
  })
  wait_top(vim.deepcopy(on_three))
  -- The cursor moved (diff mode syncs the other window): still.
  e.type(child, "j")
  h.settle(100)
  wait_top(vim.deepcopy(on_three))
  e.type(child, "k")
  -- Scrolled down row by row, past the added lines and the note, and up again: in line.
  for _ = 1, 5 do
    e.type(child, "<C-e>")
    wait_in_line("line 1", "line 1")
  end
  eq(rows().new[1], "  Top.")
  for _ = 1, 5 do
    e.type(child, "<C-y>")
    wait_in_line("line 1", "line 1")
  end
  wait_top(vim.deepcopy(on_three))
  -- The step inside the added lines.
  local on_two = {
    new = {
      "added 1",
      h.glyph(0xEB70) .. " step 1.2: Two",
      "  In.",
      "  Side.",
      "added 2",
      HEADING,
      h.glyph(0xEB70) .. " step 1.1: Three",
      "line 1",
      "line 2",
    },
    old = { "", "", "", "", "", FILLER, FILLER, "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_marks({
    { 2, { title("1.2: Two", CURRENT), note("In."), note("Side.") } },
    { 3, { heading(), title("1.1: Three", STEP) } },
  })
  wait_top(vim.deepcopy(on_two))
  e.type(child, "<C-e>")
  wait_in_line("line 1", "line 1")
  e.type(child, "<C-y>")
  wait_top(vim.deepcopy(on_two))
  -- And back.
  e.type(child, "[s")
  wait_top(vim.deepcopy(on_three))
  no_errors()
  approve()
end

T["lines deleted at the top: an old step's note inside them, the windows in line"] = function()
  explain(
    walk({
      { title = "Gone", body = "Was.\nGone.", file = "nums.lua", side = "old", line = 2 },
      { title = "Five", body = "About five.", file = "nums.lua", line = 5 },
    }),
    OLD,
    vim.list_extend({ "gone 1", "gone 2" }, vim.deepcopy(OLD))
  )
  local on_gone = {
    new = { "", "", "", "", FILLER, FILLER, "line 1", "line 2" },
    old = { "gone 1", HEADING, h.glyph(0xEB70) .. " step 1.1: Gone", "  Was.", "  Gone.", "gone 2", "line 1", "line 2" },
  }
  e.type(child, "]s")
  wait_marks({ { 2, { heading(), title("1.1: Gone", CURRENT), note("Was."), note("Gone.") } } }, "old")
  wait_top(vim.deepcopy(on_gone))
  e.type(child, "j")
  h.settle(100)
  wait_top(vim.deepcopy(on_gone))
  for _ = 1, 3 do
    e.type(child, "<C-e>")
    wait_in_line("line 1", "line 1")
  end
  for _ = 1, 3 do
    e.type(child, "<C-y>")
    wait_in_line("line 1", "line 1")
  end
  wait_top(vim.deepcopy(on_gone))
  -- Away to a step below: the old step's name line and title only, a blank row for each; and back.
  e.type(child, "]s")
  wait_marks({ { 5, { title("1.2: Five", CURRENT), note("About five.") } } })
  wait_top({
    new = { "", "", FILLER, FILLER, "line 1" },
    old = { "gone 1", HEADING, h.glyph(0xEB70) .. " step 1.1: Gone", "gone 2", "line 1" },
  })
  e.type(child, "[s")
  wait_top(vim.deepcopy(on_gone))
  no_errors()
  approve()
end

T["lines joined at the top in Insert mode: no error from a scroll, the markers again after <Esc>"] = function()
  explain(
    walk({ { title = "Four", body = "About a.", file = "nums.lua", line = 4 } }),
    { "x1", "x2", "x3", "a", "b" },
    { "a", "b" }
  )
  e.type(child, "]s")
  wait_marks({ { 4, { heading(), title("1.1: Four", CURRENT), note("About a.") } } })
  wait_in_line("a", "a")
  -- The file has fewer lines than the new window's first line in line with the old one's had
  -- (line 4), until Insert mode ends: each scroll meanwhile leaves the windows as they are.
  e.type(child, "ggA<Del><Del><Del><Del>")
  eq(e.buffer_lines(child, "nums.lua"), { "x1x3", "a", "b" })
  e.type(child, "<C-x><C-e>", "<C-x><C-y>")
  eq(e.mode(child), "i")
  no_errors()
  e.type(child, "<Esc>")
  wait_marks({ { 2, { heading(), title("1.1: Four", CURRENT), note("About a.") } } })
  wait_in_line("a", "a")
  no_errors()
  approve()
end

T["a long attention and reason: under the title, wrapped; a short one on the title's line"] = function()
  local focus = "DuetExplainFocus"
  local reason = "alpha beta gamma delta epsilon zeta eta"
  explain(walk({
    { title = "Long reason", body = "Mine.", file = "nums.lua", line = 4, attention = "focus", reason = reason },
    { title = "Short", body = "Theirs.", file = "nums.lua", line = 8, attention = "focus", reason = "public API" },
  }))
  e.type(child, "]s")
  h.wait(function()
    return #marks() == 2 and #marks()[1][2] > 3
  end, e.TIMEOUT)
  local width = text_width("new")
  local virt = marks()[1][2]
  -- The group's name line, then the title alone on its line; the attention and reason under it,
  -- in its highlight, each line inside the text area with the note's indent, every word there;
  -- then the note.
  eq(virt[1], heading())
  eq(virt[2], title("1.1: Long reason", CURRENT))
  eq(virt[#virt], note("Mine."))
  local pieces = {}
  for i = 3, #virt - 1 do
    eq({ #virt[i], virt[i][1][2], virt[i][1][1]:sub(1, 2) }, { 1, focus, "  " })
    eq(vim.fn.strdisplaywidth(virt[i][1][1]) <= width, true)
    pieces[#pieces + 1] = virt[i][1][1]:sub(3)
  end
  eq(#pieces >= 1, true)
  eq(table.concat(pieces, " "), "[focus: " .. reason .. "]")
  -- On the screen: none cut, each facing a blank row of the old window, line 4 in line below.
  local want = { { HEADING, "" }, { h.glyph(0xEB70) .. " step 1.1: Long reason", "" } }
  for _, piece in ipairs(pieces) do
    want[#want + 1] = { "  " .. piece, "" }
  end
  vim.list_extend(want, { { "  Mine.", "" }, { "line 4", "line 4" } })
  wait_span("new", want)
  -- A short one: on its title's line.
  e.type(child, "]s")
  wait_marks({
    { 4, { heading(), title("1.1: Long reason", STEP) } },
    { 8, { title("1.2: Short", CURRENT, { " [focus: public API]", focus }), note("Theirs.") } },
  })
  no_errors()
  approve()
end

T["'foldcolumn', 'signcolumn' and 'statuscolumn' set in the note's window: wrapped to the narrower text"] = function()
  explain(walk({ { title = "Long", body = LONG, file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  wait_long()
  local before = { lines = #note_lines("new"), width = text_width("new") }
  e.cmd(child, "setlocal foldcolumn=9")
  eq(text_width("new") < before.width, true)
  wait_long()
  eq(#note_lines("new") > before.lines, true)
  local folded = { lines = #note_lines("new"), width = text_width("new") }
  e.cmd(child, "setlocal signcolumn=yes:3")
  h.wait(function()
    return text_width("new") < folded.width
  end, e.TIMEOUT)
  eq(text_width("new") < folded.width, true)
  wait_long()
  eq(#note_lines("new") >= folded.lines, true)
  e.cmd(child, "setlocal foldcolumn=0")
  wait_long()
  -- A status column wider than the columns it replaces.
  local plain = { lines = #note_lines("new"), width = text_width("new") }
  e.cmd(child, [[setlocal statuscolumn=%l\ a\ status\ %s]])
  h.wait(function()
    return text_width("new") < plain.width
  end, e.TIMEOUT)
  eq(text_width("new") < plain.width, true)
  wait_long()
  eq(#note_lines("new") >= plain.lines, true)
  no_errors()
  approve()
end

T["DuetExplainNote: Comment by default; a user's definition wins, before and after :colorscheme"] = function()
  -- The user's own, set again after each :colorscheme (which clears it), as a config does.
  child.lua([[
    local function own()
      vim.api.nvim_set_hl(0, "DuetExplainNote", { fg = "#ff0000" })
    end
    own()
    vim.api.nvim_create_autocmd("ColorScheme", { callback = own })
  ]])
  explain(walk({ { title = "Five", body = "About five.", file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  -- The note is drawn with the group.
  wait_marks({ { 5, { heading(), title("1.1: Five", CURRENT), note("About five.") } } })
  local function group()
    return child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetExplainNote' })")
  end
  local mine = { fg = 0xff0000 }
  eq(group(), mine)
  e.cmd(child, "colorscheme habamax")
  eq(group(), mine)
  wait_marks({ { 5, { heading(), title("1.1: Five", CURRENT), note("About five.") } } })
  no_errors()
  approve()
end

T["DuetExplainNote links to Comment by default, again after :colorscheme"] = function()
  explain(walk({ { title = "Five", body = "About five.", file = "nums.lua", line = 5 } }))
  e.type(child, "]s")
  wait_marks({ { 5, { heading(), title("1.1: Five", CURRENT), note("About five.") } } })
  local function link()
    return child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetExplainNote' }).link")
  end
  eq(link(), "Comment")
  e.cmd(child, "colorscheme habamax")
  eq(link(), "Comment")
  no_errors()
  approve()
end

return T
