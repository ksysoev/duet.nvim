-- Acceptance tests of the explain tool (issue #339): the agent calls the MCP tool
-- `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent;
-- the explanation opens on a review of the changes, the user steps through it with its keys
-- (`]s`, `[s`, `<CR>` on the panel, `r`), annotates and ends it (`q`, `:tabclose`), and the
-- call gets the answer. The agent's terminal runs the Claude-like fake.
--
-- Criterion 8 (Claude Code calls explain on a scratch change, the user steps through it)
-- needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."
local CLOSED = "The user closed the review without comments."

---The problem of a step on `rel`, a file the project's worktree does not have: why its read failed.
---@param project string
---@param rel string
---@return string
local function not_there(project, rel)
  return ("%s is in neither the diff nor the reviewed version (read %s: ENOENT: no such file or directory: %s/%s)"):format(
    rel,
    rel,
    vim.uv.fs_realpath(project),
    rel
  )
end

-- The project, on main: zeta.lua (z1 z2 z3 z4) and alpha.lua (a1 a2 a3) are committed; the
-- worktree changes z2 z3 to Z2 Z3 and a1 to A1, and adds the untracked file mid.lua, as an
-- agent does. The review lists alpha.lua, mid.lua, zeta.lua; the explanation goes zeta.lua,
-- mid.lua, alpha.lua.
local function project(child)
  h.git_repo({
    {
      files = { ["zeta.lua"] = { "z1", "z2", "z3", "z4" }, ["alpha.lua"] = { "a1", "a2", "a3" } },
      message = "initial",
    },
    {
      files = {
        ["zeta.lua"] = { "z1", "Z2", "Z3", "z4" },
        ["alpha.lua"] = { "A1", "a2", "a3" },
        ["mid.lua"] = { "m1", "m2" },
      },
    },
  }, { root = child.project })
end

-- Two groups of diff steps, and a text step.
local WALK = {
  title = "Upper-case",
  overview = "Upper-cased some lines.",
  groups = {
    {
      title = "Core",
      attention = "focus",
      steps = {
        { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 },
        { title = "Why", body = "For the demo." },
      },
    },
    {
      title = "Around",
      steps = {
        { title = "A new file", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
        { title = "The old a1", body = "Was lower-case.", file = "alpha.lua", side = "old", line = 1 },
      },
    },
  },
}

-- The panel's outline of WALK, no step reviewed, the overview current.
local OUTLINE = {
  "> Overview",
  "  1. Core [focus]",
  "    1.1 The change",
  "    1.2 Why",
  "  2. Around",
  "    2.1 A new file",
  "    2.2 The old a1",
}

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: connect() starts it before a case talks to it; nil between cases.
---@type duet.e2e.Bridge
local bridge

---Make a set whose cases start in the project, with `config` given to setup().
---@param config? table
---@return table set
local function new_set(config)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = config,
    hooks = {
      pre_case = function()
        child = own
        project(own)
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

local T = MiniTest.new_set()

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session. The new
---side of the uncommitted changes is the file's own buffer, where the review's annotation keys
---follow <LocalLeader>, here `,`.
local function connect()
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call `tool` (default explain) with `args` (default WALK), no wait for the answer.
---@param id integer
---@param args? table
---@param tool? string
local function call(id, args, tool)
  bridge:request(id, "tools/call", { name = tool or "explain", arguments = args or WALK })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---What the current review shows: `{ file, window, cursor line }`, nil without a review.
---@return table|nil
local function where()
  local w = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local win = vim.api.nvim_get_current_win()
    local wins = view:windows()
    local kind = win == wins.old and "old" or win == wins.new and "new" or win == view:panel_window() and "panel"
      or "?"
    return { view.shown or vim.NIL, kind, vim.api.nvim_win_get_cursor(win)[1] }
  ]])
  return w ~= vim.NIL and w or nil
end

---Wait until a review shows a file or an explanation's page (its overview's); the focus out of the overview's page (back to the panel),
---but with `stay`.
---@param stay? boolean
local function wait_review(stay)
  if not h.wait(function()
    return e.review_shows(child)
  end, e.TIMEOUT) then
    error("no review shows a file or an explanation's page", 2)
  end
  if not stay then
    e.leave_page(child)
  end
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local view = require("duet.review.ui").current()
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  ]])
end

---Where the explanation is: the number of the panel's current entry (`1.2`: the second step of
---group 1), or `Overview`. A step on code has no description (#545): its entry says where.
---@return string|nil
local function position()
  for _, line in ipairs(panel()) do
    if vim.startswith(line, ">") then
      local label = line:gsub("^>[ " .. h.glyph(0xEAB2) .. "]*", "")
      return label:match("^%S+")
    end
  end
  return nil
end

-- The panel's first lines with no description: the label, then the help line.
local NO_DESCRIPTION = { "uncommitted changes", "? help" }

---The panel's outline: its last #OUTLINE lines.
---@return string[]
local function outline()
  local lines = panel()
  return vim.list_slice(lines, #lines - #OUTLINE + 1)
end

---The range marked in the current review's `which` window: `{ first, last }` lines, nil without
---one. The range has two marks on the same lines, the text's group and either the line numbers'
---or the sign-column bar `▎` (DuetExplainRangeNr both); any other set of marks is given as it
---is, `{ { first, last, group }, … }`, so a check fails.
---@param which "old"|"new"
---@return table|nil
local function highlighted(which)
  local got = child.lua(
    [[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:windows()[...])
    local marks = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.range.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          -- An hl_group up to the mark's end (exclusive, at column 0), a number_hl_group and a
          -- sign to its end row.
          local d = mark[4]
          if d.number_hl_group then
            marks[#marks + 1] = { mark[2] + 1, d.end_row + 1, d.number_hl_group }
          elseif d.sign_text then
            marks[#marks + 1] = { mark[2] + 1, d.end_row + 1, vim.trim(d.sign_text) .. " " .. d.sign_hl_group }
          else
            marks[#marks + 1] = { mark[2] + 1, d.end_row, d.hl_group }
          end
        end
      end
    end
    if #marks == 0 then
      return vim.NIL
    end
    table.sort(marks, function(a, b)
      return a[3] < b[3]
    end)
    local first, last = marks[1][1], marks[1][2]
    local ok = #marks == 2 and marks[1][3] == "DuetExplainRangeLine"
    ok = ok and (marks[2][3] == "DuetExplainRangeNr" or marks[2][3] == "▎ DuetExplainRangeNr")
    for _, mark in ipairs(marks) do
      ok = ok and mark[1] == first and mark[2] == last
    end
    if ok then
      return { first, last }
    end
    return marks
  ]],
    { which }
  )
  return got ~= vim.NIL and got or nil
end

---Wait until the review shows `file` with the cursor on `line` of its `window`, and the range
---highlighted there; fail with where it is.
---@param file string
---@param window "old"|"new"
---@param line integer
---@param range integer[]
local function wait_step(file, window, line, range)
  if
    not h.wait(function()
      return vim.deep_equal(where(), { file, window, line }) and vim.deep_equal(highlighted(window), range)
    end, e.TIMEOUT)
  then
    error(
      ("not at %s:%d (%s): %s, highlight %s"):format(
        file,
        line,
        window,
        vim.inspect(where()),
        vim.inspect(highlighted(window))
      ),
      2
    )
  end
end

---Wait until a notification has `msg` in it.
---@param msg string
local function wait_note(msg)
  if
    not h.wait(function()
      for _, note in ipairs(e.notes(child)) do
        if note.msg:find(msg, 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("no notification has %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
end

---Put the panel's cursor on its line with `text` (the panel is the tab's leftmost window).
---@param text string
local function panel_line(text)
  e.cmd(child, "wincmd t")
  e.search(child, text)
end

-- The cases type the review's keys right after it opens, from the agent's terminal: without
-- the key guard.
local main = new_set({ review = { key_guard_ms = 0 } })
T["explanation"] = main

-- Criterion 1 --------------------------------------------------------------------------------

main["the panel lists the overview, the groups and the steps in the given order; the page shows the overview"] = function()
  connect()
  call(1)
  wait_review()
  eq(where()[2], "panel")
  -- The overview on its page (#745), no description in the panel.
  eq(vim.list_slice(panel(), 1, 2), NO_DESCRIPTION)
  eq(e.page_lines(child), { "# Overview", "", "Upper-case", "", "Upper-cased some lines." })
  eq(outline(), OUTLINE)
  eq(bridge:response(1), nil)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 2 --------------------------------------------------------------------------------

main["]s and [s step through the groups, each step at its range, highlighted; <CR> and r on the panel"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  -- The new side is zeta.lua's own buffer: the next keys are typed there.
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  -- A step on code: the panel's entry is current, its description empty (its note is in the diff).
  eq(position(), "1.1")
  eq(vim.list_slice(panel(), 1, 2), NO_DESCRIPTION)
  e.type(child, "]s")
  -- A text step: its page in place of the file (#777), no highlight left.
  eq(
    h.wait(function()
      return vim.startswith((e.page_lines(child) or {})[3] or "", "Group 1/2 · Step 2/2 · ")
    end, e.TIMEOUT),
    true
  )
  eq(
    { vim.list_slice(assert(e.page_lines(child)), 1, 3), where()[1], highlighted("new") },
    { { "# Why", "", "Group 1/2 · Step 2/2 · Core · **focus**" }, vim.NIL, nil }
  )
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  eq(position(), "2.1")
  e.type(child, "]s")
  wait_step("alpha.lua", "old", 1, { 1, 1 })
  eq(position(), "2.2")
  e.type(child, "]s")
  wait_note("explanation: this is the last step")
  e.type(child, "[s")
  wait_step("mid.lua", "new", 1, { 1, 2 })

  -- <CR> on a step of the panel goes to it.
  panel_line("1.1 The change")
  e.type(child, "<CR>")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  eq(outline()[3], ">   1.1 The change")
  eq(position(), "1.1")
  -- r on the panel's step marks it reviewed and goes to the next one.
  panel_line("1.1 The change")
  e.type(child, "r")
  eq(
    h.wait(function()
      return vim.startswith((e.page_lines(child) or {})[3] or "", "Group 1/2 · Step 2/2 · ")
    end, e.TIMEOUT),
    true
  )
  eq(outline(), {
    "   Overview",
    "   1. Core [focus]",
    " " .. h.glyph(0xEAB2) .. "   1.1 The change",
    ">    1.2 Why",
    "   2. Around",
    "     2.1 A new file",
    "     2.2 The old a1",
  })
  -- [s from the first step goes back to the overview.
  e.type(child, "[s", "[s")
  eq(
    h.wait(function()
      return (e.page_lines(child) or {})[3] == "Upper-case"
    end, e.TIMEOUT),
    true
  )
  eq(outline()[1], ">  Overview")
  -- The focus in the overview's page: q there submits, as in the diff.
  eq(e.in_page(child), true)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Changes no step covers (#341) --------------------------------------------------------------

main["changes no step covers: a last group lists them, ]s visits them, the overview counts them"] = function()
  -- On top of the project's changes, committed: zeta.lua gets two hunks (lines 1 and 4) and
  -- alpha.lua one (line 3); the steps cover zeta.lua:1 only and never name alpha.lua.
  h.commit(child.project, "upper-case")
  h.write_file(child.project, "zeta.lua", { "Y1", "Z2", "Z3", "Y4" })
  h.write_file(child.project, "alpha.lua", { "A1", "a2", "B3" })
  connect()
  call(1, {
    title = "Upper-case",
    overview = "Upper-cased some lines.",
    groups = {
      {
        title = "Core",
        steps = {
          { title = "The top", body = "Y1.", file = "zeta.lua", line = 1 },
          { title = "Why", body = "For the demo." },
        },
      },
    },
  })
  wait_review()
  local lines = panel()
  eq(e.page_lines(child), { "# Overview", "", "Upper-case", "2 changes not covered", "", "Upper-cased some lines." })
  eq(vim.list_slice(lines, #lines - 6), {
    "> Overview",
    "  1. Core",
    "    1.1 The top",
    "    1.2 Why",
    "  2. Not covered by the explanation",
    "    2.1 alpha.lua:3",
    "    2.2 zeta.lua:4",
  })
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 1, { 1, 1 })
  e.type(child, "]s")
  eq(
    h.wait(function()
      return vim.startswith((e.page_lines(child) or {})[3] or "", "Group 1/2 · Step 2/2 · ")
    end, e.TIMEOUT),
    true
  )
  -- Past the last step of the agent: the changes it left out.
  e.type(child, "]s")
  wait_step("alpha.lua", "new", 3, { 3, 3 })
  -- A step on code, as the agent's: no description.
  eq(position(), "2.1")
  eq(vim.list_slice(panel(), 1, 2), NO_DESCRIPTION)
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 4, { 4, 4 })
  eq(position(), "2.2")
  e.type(child, "]s")
  wait_note("explanation: this is the last step")
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

main["an explanation that covers every change has no such group and no count"] = function()
  connect()
  call(1)
  wait_review()
  local lines = panel()
  eq(e.page_lines(child), { "# Overview", "", "Upper-case", "", "Upper-cased some lines." })
  eq(outline(), OUTLINE)
  for _, line in ipairs(vim.list_extend(lines, assert(e.page_lines(child)))) do
    eq(line:lower():find("not covered", 1, true), nil)
  end
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

---Every text the review draws in the current tab, each with where it is: the lines of each
---window's buffer, its winbar, and the text of every extmark in it (virtual text and lines,
---signs).
---@return string[]
local function drawn_texts()
  return child.lua([[
    local out = {}
    local function add(where, text)
      if type(text) == "string" and text ~= "" then
        out[#out + 1] = where .. ": " .. text
      end
    end
    local function add_chunks(where, chunks)
      for _, chunk in ipairs(chunks or {}) do
        add(where, chunk[1])
      end
    end
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      local name = vim.api.nvim_buf_get_name(buf)
      for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        add(name, line)
      end
      add(name .. " winbar", vim.wo[win].winbar)
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        local d = mark[4]
        add_chunks(name .. " virt_text", d.virt_text)
        for _, line in ipairs(d.virt_lines or {}) do
          add_chunks(name .. " virt_lines", line)
        end
        add(name .. " sign", d.sign_text)
      end
    end
    return out
  ]])
end

---Fail when a drawn text names the walkthrough.
local function expect_no_walkthrough()
  for _, text in ipairs(drawn_texts()) do
    eq({ text, text:lower():find("walkthrough", 1, true) }, { text, nil })
  end
end

-- What the user sees of an explanation says explanation, never walkthrough: the panel, the
-- group headings, the steps' notes, the uncovered group, the help, the messages, the highlight
-- groups.
main["an open explanation draws no 'walkthrough': panel, markers, notes, help, messages, groups"] = function()
  h.commit(child.project, "upper-case")
  h.write_file(child.project, "zeta.lua", { "Y1", "Z2", "Z3", "Y4" })
  connect()
  call(1, {
    title = "Upper-case",
    overview = "Upper-cased some lines.",
    groups = {
      {
        title = "Core",
        summary = "The top line.",
        steps = { { title = "The top", body = "Y1.", file = "zeta.lua", line = 1 } },
      },
    },
  })
  wait_review()
  expect_no_walkthrough()
  eq(panel()[#panel() - 1], "  2. Not covered by the explanation")
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 1, { 1, 1 })
  expect_no_walkthrough()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 4, { 4, 4 })
  expect_no_walkthrough()
  e.type(child, "]s")
  wait_note("explanation: this is the last step")
  e.type(child, ",?")
  for _, note in ipairs(e.notes(child)) do
    eq({ note.msg, note.msg:lower():find("walkthrough", 1, true) }, { note.msg, nil })
  end
  local help = e.notes(child)[#e.notes(child)].msg
  eq(help:find("\n  ]s             next step of the explanation", 1, true) ~= nil, true)

  -- The groups: each DuetExplain* is defined, as a default, and no DuetWalkthrough* is.
  local groups = child.lua([[
    local out = { explain = {}, walkthrough = {} }
    for name, hl in pairs(vim.api.nvim_get_hl(0, {})) do
      if vim.startswith(name, "DuetExplain") then
        out.explain[name] = hl.default == true and (hl.link or "own") or "not a default"
      elseif vim.startswith(name, "DuetWalkthrough") then
        out.walkthrough[#out.walkthrough + 1] = name
      end
    end
    return out
  ]])
  eq(groups, {
    explain = {
      DuetExplainContext = "Comment",
      DuetExplainFocus = "WarningMsg",
      DuetExplainGroup = "Title",
      DuetExplainNote = "Comment",
      DuetExplainRangeLine = "own",
      DuetExplainRangeNr = "own",
      DuetExplainSkim = "Comment",
      DuetExplainStep = "Comment",
      DuetExplainStepCurrent = "Title",
      DuetExplainSummary = "Comment",
    },
    walkthrough = {},
  })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 3 --------------------------------------------------------------------------------

local QUESTIONS = "Some annotations below are questions, not change requests. First answer every question: call "
  .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
  .. "(file:line, or the file). Then apply the change requests."

main["q answers the annotations with the questions block; an empty q approves; :tabclose answers closed"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  e.type(child, ",a", "why upper??", "<C-s>")
  e.type(child, "3G", ",a", "fine", "<C-s>")
  e.type(child, ",q")
  eq(answer(1), { QUESTIONS .. "\n\n## zeta.lua:2 (+)\nwhy upper??\n\n## zeta.lua:3 (+)\nfine\n", false })

  call(2)
  wait_review()
  e.type(child, "q")
  eq(answer(2), { APPROVED, false })

  call(3)
  wait_review()
  e.cmd(child, "tabclose")
  eq(answer(3), { CLOSED, false })
  eq(e.prompts(child), {})
end

-- Criterion 4 --------------------------------------------------------------------------------

main["an explanation that does not fit the diff fails, naming each step, and opens nothing"] = function()
  connect()
  local bad = vim.deepcopy(WALK)
  bad.groups[1].steps[1].file = "nope.lua"
  bad.groups[2].steps[2].end_line = 9
  call(1, bad)
  eq(answer(1), {
    "explain: group 1 step 1: "
      .. not_there(child.project, "nope.lua")
      .. "; group 2 step 2: alpha.lua:1-9 (old side) is past the end (3 lines)",
    true,
  })
  local empty = vim.deepcopy(WALK)
  empty.groups[2].steps = {}
  empty.groups[1].steps[2].title = nil
  call(2, empty)
  eq(answer(2), { "explain: group 1 step 2: missing title; group 2: no steps", true })
  eq(#child.api.nvim_list_tabpages(), 1)
  -- The session may ask again.
  call(3)
  wait_review()
  e.type(child, "q")
  eq(answer(3), { APPROVED, false })
end

main["a git that does not answer: an error answer after the deadline, nothing opens"] = function()
  connect()
  e.slow_git(child, "diff", h.timeout(1000))
  call(1)
  local got = answer(1)
  local prefix = "explain: source: git diff: timed out after"
  eq({ got[1]:sub(1, #prefix), got[2] }, { prefix, true })
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- Criterion 5 --------------------------------------------------------------------------------

main["a second explanation or request_review while the agent waits is an error"] = function()
  connect()
  call(1)
  wait_review()
  call(2)
  call(3, vim.empty_dict(), "request_review")
  local busy = "a review is already open for this session; wait for the user to finish it"
  eq(answer(2), { "explain: " .. busy, true })
  eq(answer(3), { "request_review: " .. busy, true })
  eq(#child.api.nvim_list_tabpages(), 2)
  eq(bridge:response(1), nil)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 6 --------------------------------------------------------------------------------

local keys = new_set({ review = { key_guard_ms = 0, explain = { next_step = "gn", prev_step = "gp" } } })
T["explanation keys"] = keys

keys["the step key options change the keys"] = function()
  connect()
  call(1)
  wait_review()
  -- ]s is no longer a step key: not mapped on the panel (typed there, it is Vim's, the next
  -- misspelled word).
  eq(child.lua_get("{ vim.fn.maparg(']s', 'n'), vim.fn.maparg('gn', 'n', false, true).desc }"), {
    "",
    "duet: next step of the explanation",
  })
  eq({ e.page_lines(child)[3], where()[2] }, { "Upper-case", "panel" })
  e.type(child, "gn")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  -- On the file's own buffer too.
  e.type(child, "gn")
  eq(
    h.wait(function()
      return vim.startswith((e.page_lines(child) or {})[3] or "", "Group 1/2 · Step 2/2 · ")
    end, e.TIMEOUT),
    true
  )
  e.type(child, "gp")
  eq(
    h.wait(function()
      return position() == "1.1"
    end, e.TIMEOUT),
    true
  )
  eq(position(), "1.1")
  -- On the file's own buffer, where the review's q follows <LocalLeader>.
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Step markers (issue #340) ------------------------------------------------------------------

---The step markers in the buffer of the current review's `which` window: `{ line, sign, heading,
---title, highlight }` each, in line order: `heading` is the group's name line above the first
---step's title (vim.NIL: none), `title` the first virtual line that starts with the sign.
---@param which "old"|"new"
---@return table[]
local function markers(which)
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
          local d = mark[4]
          local sign = vim.trim(d.sign_text or "")
          local heading, title = vim.NIL, vim.NIL
          for i, line in ipairs(d.virt_lines or {}) do
            local text = line[1] and line[1][1] or ""
            if i == 1 and vim.startswith(text, "Group ") then
              heading = text
            elseif title == vim.NIL and vim.startswith(text, sign .. " ") then
              title = text
            end
          end
          out[#out + 1] = { mark[2] + 1, sign, heading, title, d.sign_hl_group or vim.NIL }
          assert(d.virt_lines_above, "a marker's line is above its first line")
        end
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1]
    end)
    return out
  ]],
    { which }
  )
end

---Wait until the markers of the current review's `which` window are `want`; fail with them.
---@param which "old"|"new"
---@param want table[]
local function wait_markers(which, want)
  if not h.wait(function()
    return vim.deep_equal(markers(which), want)
  end, e.TIMEOUT) then
    error(("markers of %s: %s, not %s"):format(which, vim.inspect(markers(which)), vim.inspect(want)), 2)
  end
end

---How many extmarks of an explanation (its namespaces' names start with "duet.explain") are in
---all buffers.
---@return integer
local function explain_marks()
  return child.lua([[
    local n = 0
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain") then
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          n = n + #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
        end
      end
    end
    return n
  ]])
end

local CURRENT = "DuetExplainStepCurrent"

main["each step on the file shown has its marker on its side; the current one moves with ]s / [s"] = function()
  connect()
  call(1)
  wait_review()
  -- The review opens at the overview, its page in place of a file (#777): no marker on it.
  eq({ markers("new"), where()[1] }, { {}, vim.NIL })
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  wait_markers(
    "new",
    { { 2, h.glyph(0xEB70), "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: The change", CURRENT } }
  )
  eq(markers("old"), {})
  -- The marker's line is matched by a blank one on the old side: z4 is on one row in both
  -- windows (#367).
  eq(
    child.lua([[
      vim.cmd("redraw")
      local wins = require("duet.review.ui").current():windows()
      return vim.fn.screenpos(wins.old, 4, 1).row - vim.fn.screenpos(wins.new, 4, 1).row
    ]]),
    0
  )
  -- A text step: its page in place of the file (#777), no marker on it, none left in zeta.lua's.
  e.type(child, "]s")
  eq(
    h.wait(function()
      return e.page_window(child) ~= nil
    end, e.TIMEOUT),
    true
  )
  wait_markers("new", {})
  eq(child.lua_get("#vim.api.nvim_buf_get_extmarks(vim.fn.bufnr('zeta.lua'), -1, 0, -1, { type = 'virt_lines' })"), 0)
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  wait_markers(
    "new",
    { { 1, h.glyph(0xEB70), "Group 2/2: Around", h.glyph(0xEB70) .. " step 2.1: A new file", CURRENT } }
  )
  e.type(child, "]s")
  wait_step("alpha.lua", "old", 1, { 1, 1 })
  wait_markers("old", { { 1, h.glyph(0xEB70), vim.NIL, h.glyph(0xEB70) .. " step 2.2: The old a1", CURRENT } })
  -- Its line is above the first one: the window is scrolled up to it.
  eq(child.lua_get([[vim.fn.winsaveview().topfill >= 1]]), true)
  e.type(child, "[s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  wait_markers(
    "new",
    { { 1, h.glyph(0xEB70), "Group 2/2: Around", h.glyph(0xEB70) .. " step 2.1: A new file", CURRENT } }
  )
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

main["annotations on a marked line work as before and are handed over without the marker"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  wait_markers(
    "new",
    { { 2, h.glyph(0xEB70), "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: The change", CURRENT } }
  )
  e.type(child, ",a", "first", "<C-s>")
  e.type(child, ",e", "A", " and second", "<C-s>")
  -- ]a / [a go to the annotation only: one annotation, so both stay on it.
  e.type(child, "gg", "]a")
  eq(where(), { "zeta.lua", "new", 2 })
  wait_markers(
    "new",
    { { 2, h.glyph(0xEB70), "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: The change", CURRENT } }
  )
  e.type(child, ",q")
  eq(answer(1), { "## zeta.lua:2 (+)\nfirst and second\n", false })
end

main["q, Q and :tabclose leave no explanation marks in any buffer"] = function()
  connect()
  for id, finish in ipairs({ ",q", ",Q", "tabclose" }) do
    call(id)
    wait_review()
    e.type(child, "]s")
    wait_step("zeta.lua", "new", 2, { 2, 3 })
    wait_markers(
      "new",
      { { 2, h.glyph(0xEB70), "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: The change", CURRENT } }
    )
    if finish == "tabclose" then
      e.cmd(child, "tabclose")
    else
      e.type(child, finish)
    end
    answer(id)
    eq({ finish, explain_marks() }, { finish, 0 })
  end
end

-- Issue #418 ---------------------------------------------------------------------------------

-- A step on z4 (new), whose marker faces old z3 (removed) across the diff, then one on mid.lua.
local FACING = {
  title = "Facing",
  overview = "A step faced by a note.",
  groups = {
    {
      title = "Core",
      steps = {
        { title = "After", body = "z4.", file = "zeta.lua", line = 4 },
        { title = "Elsewhere", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
      },
    },
  },
}

---The text of the `n` screen rows below `line` of the current review's `which` window (its text
---area, trimmed).
---@param which "old"|"new"
---@param line integer
---@param n integer
---@return string[]
local function below(which, line, n)
  return child.lua(
    [[
    local which, line, n = ...
    vim.cmd("redraw")
    local win = require("duet.review.ui").current():windows()[which]
    local top = vim.fn.screenpos(win, line, 1).row
    local pos = vim.fn.win_screenpos(win)
    local info = vim.fn.getwininfo(win)[1]
    local out = {}
    for r = top + 1, top + n do
      local cells = {}
      for c = pos[2] + info.textoff, pos[2] + info.width - 1 do
        cells[#cells + 1] = vim.fn.screenstring(r, c)
      end
      out[#out + 1] = vim.trim(table.concat(cells))
    end
    return out
  ]],
    { which, line, n }
  )
end

---Wait until the screen rows below old z3 and new Z3 are `old` and `new`, and old z4 and new z4 are
---on one row; fail with what they are.
---@param old string[]
---@param new string[]
local function wait_facing(old, new)
  local function now()
    local offset = child.lua([[
      vim.cmd("redraw")
      local wins = require("duet.review.ui").current():windows()
      return vim.fn.screenpos(wins.old, 4, 1).row - vim.fn.screenpos(wins.new, 4, 1).row
    ]])
    return { below("old", 3, #old), below("new", 3, #new), offset }
  end
  local want = { old, new, 0 }
  if not h.wait(function()
    return vim.deep_equal(now(), want)
  end, e.TIMEOUT) then
    error(("below z3: %s, not %s"):format(vim.inspect(now()), vim.inspect(want)), 2)
  end
end

main["a step's marker facing a note: the note under its line, the marker's blank row after it"] = function()
  connect()
  call(1, FACING)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 4, { 4, 4 })
  -- The current step's marker: its group's name line, its title and its note (`z4.`), each facing a blank row.
  wait_facing({ "", "", "", "z4" }, { "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" })
  -- A note on old z3, added under the marker's blank rows.
  e.type(child, "<C-w>h", "3G", "a", "on z3", "<C-s>")
  wait_facing(
    { h.glyph(0xEA6B) .. " on z3", "", "", "", "z4" },
    { "", "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" }
  )
  -- Edited.
  e.type(child, "e", "A", " too", "<C-s>")
  wait_facing(
    { h.glyph(0xEA6B) .. " on z3 too", "", "", "", "z4" },
    { "", "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" }
  )
  -- To another step and back.
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  e.type(child, "[s")
  wait_step("zeta.lua", "new", 4, { 4, 4 })
  wait_facing(
    { h.glyph(0xEA6B) .. " on z3 too", "", "", "", "z4" },
    { "", "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" }
  )
  -- Another file shown, then zeta.lua again.
  for _, step in ipairs({ { "<S-Tab>", "mid.lua" }, { "<Tab>", "zeta.lua" } }) do
    e.type(child, step[1])
    eq(
      h.wait(function()
        local w = where()
        return w ~= nil and w[1] == step[2]
      end, e.TIMEOUT),
      true
    )
  end
  wait_facing(
    { h.glyph(0xEA6B) .. " on z3 too", "", "", "", "z4" },
    { "", "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" }
  )
  -- Deleted: the blank rows stay.
  e.type(child, "<C-w>h", "3G", "d")
  wait_facing({ "", "", "", "z4" }, { "Group 1/2: Core", h.glyph(0xEB70) .. " step 1.1: After", "z4.", "z4" })
  e.type(child, "<C-w>l", ",q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #374 ---------------------------------------------------------------------------------

---The cursor line of the current review's `which` window, and whether it is scrolled up to the
---virtual lines above its first line.
---@param which "old"|"new"
---@return table
local function diff_cursor(which)
  return child.lua(
    [[
    local win = require("duet.review.ui").current():windows()[...]
    return vim.api.nvim_win_call(win, function()
      return { vim.api.nvim_win_get_cursor(win)[1], vim.fn.winsaveview().topfill >= 1 }
    end)
  ]],
    { which }
  )
end

main["the explanation opens at the overview: its page in place of a file, focused; ]s to the first step's file"] = function()
  connect()
  -- The review lists alpha.lua first; the first step is on zeta.lua.
  call(1)
  wait_review(true)
  -- The overview's page has the focus, in the diff area; no file shown, no range.
  eq(
    h.wait(function()
      return e.page_window(child) ~= nil
    end, e.TIMEOUT),
    true
  )
  eq({ e.in_page(child), where()[1], where()[2] }, { true, vim.NIL, "new" })
  eq(outline(), OUTLINE)
  -- Back from it, the panel; ]s: the first step's file at its line.
  e.leave_page(child)
  eq(where()[2], "panel")
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  eq(diff_cursor("new"), { 2, false })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })

  -- A first step without a file: the overview's page, then the text step's page, then mid.lua.
  call(2, {
    title = "Text first",
    overview = "A text step, then a file.",
    groups = {
      {
        title = "Only",
        steps = {
          { title = "Why", body = "For the demo." },
          { title = "A new file", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
        },
      },
    },
  })
  eq(
    h.wait(function()
      return e.in_page(child) and (e.page_lines(child) or {})[3] == "Text first"
    end, e.TIMEOUT),
    true
  )
  e.type(child, "]s")
  eq(
    h.wait(function()
      return vim.startswith((e.page_lines(child) or {})[3] or "", "Group 1/2 · Step 1/2 · ")
    end, e.TIMEOUT),
    true
  )
  eq(e.in_page(child), true)
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  wait_markers(
    "new",
    { { 1, h.glyph(0xEB70), "Group 1/2: Only", h.glyph(0xEB70) .. " step 1.2: A new file", CURRENT } }
  )
  e.type(child, ",q")
  eq(answer(2), { APPROVED, false })
end

-- Pages anywhere in the tour (issue #783) ----------------------------------------------------

-- A group of code steps opened and closed by a text-only step, a group of text-only steps only,
-- then a group of code steps. The second page's body is a page's full markdown.
local ANYWHERE = {
  title = "Pages anywhere",
  overview = "Pages before, after and between.",
  groups = {
    {
      title = "Core",
      steps = {
        { title = "Before the change", body = "What zeta.lua is for." },
        { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 },
        { title = "After the change", body = "What it did." },
      },
    },
    {
      title = "Concepts",
      steps = {
        {
          title = "The protocol",
          body = table.concat({
            "## Messages",
            "",
            "| kind | sent by |",
            "| --- | --- |",
            "| request | the agent |",
            "",
            "> A quote that runs",
            "> across lines.",
            "",
            "- one",
            "  - nested",
          }, "\n"),
        },
        { title = "The lifecycle", body = "Start, then stop." },
      },
    },
    {
      title = "Around",
      steps = {
        { title = "A new file", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
        { title = "The old a1", body = "Was lower-case.", file = "alpha.lua", side = "old", line = 1 },
      },
    },
  },
}

---Wait until the explanation's page of the step `title` at `pos` (`Group 1/3 · Step 1/3`) is
---shown, the panel on its entry `entry` (`1.1`); fail with what the page shows.
---@param title string
---@param pos string
---@param entry string
local function wait_page(title, pos, entry)
  if
    not h.wait(function()
      local lines = e.page_lines(child) or {}
      return lines[1] == "# " .. title and vim.startswith(lines[3] or "", pos .. " · ") and position() == entry
    end, e.TIMEOUT)
  then
    error(("not on the page of %s (%s): %s, at %s"):format(title, pos, vim.inspect(e.page_lines(child)), position()), 2)
  end
end

main["a text-only step's page shows anywhere: first and last in a group, and a group of pages between two"] = function()
  connect()
  call(1, ANYWHERE)
  wait_review(true)
  eq(
    h.wait(function()
      return e.in_page(child) and (e.page_lines(child) or {})[3] == "Pages anywhere"
    end, e.TIMEOUT),
    true
  )
  -- ]s: the first step of the first group, a page, then its code, then its last step, a page.
  e.type(child, "]s")
  wait_page("Before the change", "Group 1/3 · Step 1/3", "1.1")
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  e.type(child, "]s")
  wait_page("After the change", "Group 1/3 · Step 3/3", "1.3")
  -- The group of pages only, between the two groups of code: each page in turn, its markdown whole.
  e.type(child, "]s")
  wait_page("The protocol", "Group 2/3 · Step 1/2", "2.1")
  local page = e.page_lines(child) or {}
  for _, line in ipairs({ "## Messages", "| request | the agent |", "> across lines.", "  - nested" }) do
    eq({ line, vim.tbl_contains(page, line) }, { line, true })
  end
  e.type(child, "]s")
  wait_page("The lifecycle", "Group 2/3 · Step 2/2", "2.2")
  -- Then the third group's code, in order.
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  e.type(child, "]s")
  wait_step("alpha.lua", "old", 1, { 1, 1 })
  -- [s back across the group of pages to the last page of the first group.
  e.type(child, "[s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  e.type(child, "[s")
  wait_page("The lifecycle", "Group 2/3 · Step 2/2", "2.2")
  e.type(child, "[s")
  wait_page("The protocol", "Group 2/3 · Step 1/2", "2.1")
  e.type(child, "[s")
  wait_page("After the change", "Group 1/3 · Step 3/3", "1.3")
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- The range highlight off its step (issue #370) ----------------------------------------------

---How many marks of an explanation's range are in all buffers (two a range: the text's group, and
---the line numbers or the bar).
---@return integer
local function ranges()
  return child.lua([[
    local n = 0
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.range.") then
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          n = n + #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
        end
      end
    end
    return n
  ]])
end

---Wait until the review shows `file` and the explanation's range has `count` marks.
---@param file string
---@param count integer
local function wait_shown(file, count)
  if
    not h.wait(function()
      local w = where()
      return w ~= nil and w[1] == file and ranges() == count
    end, e.TIMEOUT)
  then
    error(("not %s with %d range marks: %s, %d"):format(file, count, vim.inspect(where()), ranges()), 2)
  end
end

main["another file shown by <Tab> or [a takes the range highlight away; back on the step's file, it is there"] = function()
  connect()
  call(1)
  wait_review()
  -- An annotation on mid.lua, for [a.
  e.type(child, "]s", "]s", "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  e.type(child, ",a", "note", "<C-s>")
  e.type(child, "[s", "[s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  -- The review lists alpha.lua, mid.lua, zeta.lua: <S-Tab> shows mid.lua, without a range.
  e.type(child, "<S-Tab>")
  wait_shown("mid.lua", 0)
  eq(position(), "1.1")
  e.type(child, "<Tab>")
  wait_shown("zeta.lua", 2)
  eq(highlighted("new"), { 2, 3 })
  -- [a goes to the annotation on mid.lua: the range goes too.
  e.type(child, "[a")
  wait_shown("mid.lua", 0)
  eq(where(), { "mid.lua", "new", 1 })
  e.type(child, ",q")
  eq(answer(1), { "## mid.lua:1 (+)\nnote\n", false })
end

---Lines 1 to 4 on the screen, in the current review's new window (with `current`, the current
---window), from one screenshot: the text of their sign column (two cells, right before the line
---numbers or, without them, the text), and the attributes of the screen cells of their line
---number, a string a line (codes are the screenshot's own: compare the lines of one call only),
---and those of their first two text cells as drawn (colours and the rest, resolved: an extmark of
---an empty group changes the screenshot's codes, not what shows; a cell of the cursor's line may
---be drawn otherwise, so compare lines the cursor is not on).
---@param current? boolean
---@return { sign: string[], number: string[], text: string[] }
local function line_cells(current)
  child.cmd("redraw")
  local shot = child.get_screenshot()
  local out = { sign = {}, number = {}, text = {} }
  for line = 1, 4 do
    local pos = child.lua(
      [[
      local line, current = ...
      local win = current and vim.api.nvim_get_current_win() or require("duet.review.ui").current():windows().new
      local width = 0
      if vim.wo[win].number or vim.wo[win].relativenumber then
        local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
        width = math.max(vim.wo[win].numberwidth, #tostring(count) + 1)
      end
      local pos = vim.fn.screenpos(win, line, 1)
      local text = {}
      for col = pos.col, pos.col + 1 do
        text[#text + 1] = vim.inspect(vim.api.nvim__inspect_cell(1, pos.row - 1, col - 1)[2])
      end
      return { row = pos.row, col = pos.col, width = width, text = table.concat(text) }
    ]],
      { line, current == true }
    )
    local sign = pos.col - pos.width - 2
    out.sign[#out.sign + 1] = table.concat(vim.list_slice(shot.text[pos.row], sign, sign + 1))
    out.number[#out.number + 1] = table.concat(vim.list_slice(shot.attr[pos.row], sign + 2, pos.col - 1))
    out.text[#out.text + 1] = pos.text
  end
  return out
end

---The sign column of lines 1 to 4 (see line_cells()).
---@param current? boolean
---@return string[]
local function sign_cells(current)
  return line_cells(current).sign
end

main[":colorscheme while a step is shown keeps its range and markers highlighted"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  local function groups()
    return child.lua([[
      local out = {}
      for _, name in ipairs({ "DuetExplainRangeLine", "DuetExplainRangeNr", "DuetExplainStep",
        "DuetExplainStepCurrent", "DuetExplainNote" }) do
        local hl = vim.api.nvim_get_hl(0, { name = name })
        local visual = vim.api.nvim_get_hl(0, { name = "Visual", link = false })
        local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
        -- The line numbers' group follows the colorscheme: Visual's background, Normal's text.
        local follows = hl.bg ~= nil and hl.bg == visual.bg and hl.fg == (visual.fg or normal.fg)
        out[#out + 1] = hl.link or (hl.underline and "underline") or (follows and "Visual bg") or vim.inspect(hl)
      end
      return out
    ]])
  end
  local defined = { vim.inspect({ default = true }), "Visual bg", "Comment", "Title", "Comment" }
  eq(groups(), defined)
  -- The bar (no line numbers) on line 3 (line 2 has the step's marker).
  eq(sign_cells()[3], "▎ ")
  e.cmd(child, "colorscheme habamax")
  -- No step key since: the groups are defined again, and the range is still drawn with them.
  eq(groups(), defined)
  eq(highlighted("new"), { 2, 3 })
  eq(sign_cells()[3], "▎ ")
  -- The line numbers too, after another :colorscheme.
  e.cmd(child, "setlocal number")
  e.cmd(child, "colorscheme default")
  eq(groups(), defined)
  eq(highlighted("new"), { 2, 3 })
  -- The numbers, not the bar: a number highlight on lines 2 and 3, none on 4; no bar on line 3.
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():windows().new)
      local kinds = {}
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        if vim.startswith(name, "duet.explain.range.") then
          for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
            kinds[#kinds + 1] = mark[4].number_hl_group or mark[4].sign_text or mark[4].hl_group
          end
        end
      end
      table.sort(kinds)
      return kinds
    ]]),
    { "DuetExplainRangeLine", "DuetExplainRangeNr" }
  )
  local numbers = line_cells()
  eq(numbers.sign, { "  ", h.glyph(0xEB70) .. " ", "  ", "  " })
  eq({ numbers.number[2] == numbers.number[3], numbers.number[3] ~= numbers.number[4] }, { true, true })
  -- duet defines no group for a background on the range's text (#533).
  eq(child.lua_get("vim.fn.hlexists('DuetExplainRange')"), 0)
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

main["another window of the file's own buffer shows no range mark"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  -- zeta.lua's own buffer, in a tab of its own.
  e.cmd(child, "tabnew zeta.lua")
  ---The attribute of the first cell of the screen row whose text (after a sign column) is
  ---`text`.
  ---@param text string
  ---@return string
  local function attr(text)
    local shot = child.get_screenshot()
    for r, row in ipairs(shot.text) do
      local line = table.concat(row)
      local col = line:find("%S")
      if col and vim.trim(line) == text then
        return shot.attr[r][col]
      end
    end
    error(("no row shows %q:\n%s"):format(text, tostring(shot)))
  end
  eq({ attr("Z2"), attr("Z3") }, { attr("z1"), attr("z1") })
  -- Nor a bar in its sign column (one sign wide, no line numbers).
  e.cmd(child, "setlocal signcolumn=yes:1 nonumber norelativenumber")
  eq(sign_cells(true), { "  ", "  ", "  ", "  " })
  -- The review's window keeps it, on the screen: the bar on line 3 (line 2's marker wins there),
  -- gone once the step is left.
  e.cmd(child, "tabprevious")
  eq(highlighted("new"), { 2, 3 })
  eq(sign_cells(), { "  ", h.glyph(0xEB70) .. " ", "▎ ", "  " })
  e.type(child, "]s")
  eq(
    h.wait(function()
      return highlighted("new") == nil
    end, e.TIMEOUT),
    true
  )
  -- The text step's page in place of the file (#777), with the focus: q submits from it.
  eq(e.page_window(child) ~= nil, true)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- The range on changed lines (issues #375, #526) ---------------------------------------------

---Lines 2 and 3 in the review's new window: whether a cell of a line's text (its first two and
---the one past its end) has a highlight that underlines it (every group `vim.inspect_pos` gives
---there, resolved: the diff's, syntax and extmarks), and the attributes of the screen cells of
---its line number, in one screenshot (whose attribute codes are its own), a string a line, and
---those of its first two text cells as drawn (see line_cells()).
---@return { underline: boolean[], number: string[], text: string[] }
local function cells()
  child.cmd("redraw")
  local shot = child.get_screenshot()
  local out = { underline = {}, number = {}, text = {} }
  for _, line in ipairs({ 2, 3 }) do
    local pos = child.lua(
      [[
      local line = ...
      local win = require("duet.review.ui").current():windows().new
      local buf = vim.api.nvim_win_get_buf(win)
      local count = vim.api.nvim_buf_line_count(buf)
      local width = math.max(vim.wo[win].numberwidth, #tostring(count) + 1)
      local underline = false
      local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, true)[1]
      for col = 0, math.min(#text, 2) do
        local items = vim.api.nvim_win_call(win, function()
          return vim.inspect_pos(buf, line - 1, col)
        end)
        local groups = {}
        for _, hl in ipairs(items.treesitter) do
          groups[#groups + 1] = hl.hl_group
        end
        for _, hl in ipairs(items.syntax) do
          groups[#groups + 1] = hl.hl_group
        end
        for _, mark in ipairs(items.extmarks) do
          groups[#groups + 1] = mark.opts.hl_group
        end
        for _, group in ipairs({ "DiffAdd", "DiffChange", "DiffText", "DiffTextAdd" }) do
          groups[#groups + 1] = group
        end
        for _, group in ipairs(groups) do
          local hl = vim.api.nvim_get_hl(0, { name = group, link = false })
          underline = underline or hl.underline == true or hl.undercurl == true
        end
      end
      local pos = vim.fn.screenpos(win, line, 1)
      return { row = pos.row, col = pos.col, width = width, underline = underline }
    ]],
      { line }
    )
    out.underline[#out.underline + 1] = pos.underline
    out.number[#out.number + 1] = table.concat(vim.list_slice(shot.attr[pos.row], pos.col - pos.width, pos.col - 1))
  end
  local drawn = line_cells().text
  out.text = { drawn[2], drawn[3] }
  return out
end

---Step to zeta.lua's changed line 2 (Z2, where z2 was) alone, with 'number' on in the diff's
---windows, and check it on the screen against line 3 (Z3, changed the same way, outside the
---range): the line number of line 2 looks otherwise (DuetExplainRangeNr), line 3's not; no
---text cell is underlined. Once the step is left, both numbers look
---the same. No background on the text: line 2's text cells look as line 3's.
local function check_changed_line()
  local walk = vim.deepcopy(WALK)
  walk.groups[1].steps[1].end_line = 2
  connect()
  call(1, walk)
  wait_review()
  child.lua([[
    for _, win in pairs(require("duet.review.ui").current():windows()) do
      vim.wo[win].number = true
    end
  ]])
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 2 })
  -- Read with the cursor off lines 2 and 3: a cell of the cursor's line may be drawn otherwise.
  e.type(child, "4G")
  local marked = cells()
  eq(marked.underline, { false, false })
  eq(marked.number[1] ~= marked.number[2], true)
  eq(marked.text[1], marked.text[2])
  -- The text step: no range.
  e.type(child, "]s")
  eq(
    h.wait(function()
      return highlighted("new") == nil
    end, e.TIMEOUT),
    true
  )
  local plain = cells()
  eq(plain.number[1], plain.number[2])
  -- The text step's page has the focus: q closes it, back to the diff.
  e.type(child, "q")
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

main["on a changed line the range shows by its line number, its text not underlined (native, inline:char)"] = function()
  -- Neovim 0.11 has no inline: there DiffText covers the changed characters all the same.
  child.lua("pcall(vim.cmd, 'set diffopt+=inline:char')")
  check_changed_line()
end

-- The range by its line numbers, or a bar without them (issue #533) ---------------------------

main["the range: a bar in the sign column without line numbers, the numbers with them, no background"] = function()
  -- zeta.lua's lines 1 (z1, unchanged) and 2 (Z2, changed); 3 (Z3, changed) and 4 (z4) are not
  -- in the range.
  local walk = vim.deepcopy(WALK)
  walk.groups[1].steps[1].line = 1
  walk.groups[1].steps[1].end_line = 2
  connect()
  call(1, walk)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 1, { 1, 2 })
  ---Check the text of lines 1 to 4 against the same lines out of the range, unchanged (1 and 4)
  ---and changed (2 and 3): no background. Each pair is read with the cursor on another line (a
  ---cell of the cursor's line may be drawn otherwise), then back on line 1.
  local function plain_text()
    e.type(child, "3G")
    local unchanged = line_cells().text
    e.type(child, "4G")
    local changed = line_cells().text
    e.type(child, "1G")
    eq({ unchanged[1] == unchanged[4], changed[2] == changed[3] }, { true, true })
  end
  -- No line numbers (duet sets none): the bar on the range's lines, line 1's marker over it.
  eq(line_cells().sign, { h.glyph(0xEB70) .. " ", "▎ ", "  ", "  " })
  plain_text()
  -- :setlocal number in the review's window: the numbers of lines 1 and 2, no bar; same step.
  e.cmd(child, "setlocal number")
  local numbers = line_cells()
  eq(numbers.sign, { h.glyph(0xEB70) .. " ", "  ", "  ", "  " })
  eq({
    numbers.number[1] == numbers.number[2],
    numbers.number[2] ~= numbers.number[3],
    numbers.number[3] == numbers.number[4],
  }, { true, true, true })
  plain_text()
  eq({ where(), position() }, { { "zeta.lua", "new", 1 }, "1.1" })
  -- 'relativenumber' alone shows them too; with neither, the bar again.
  e.cmd(child, "setlocal nonumber relativenumber")
  eq(line_cells().sign, { h.glyph(0xEB70) .. " ", "  ", "  ", "  " })
  e.cmd(child, "setlocal norelativenumber")
  eq(line_cells().sign, { h.glyph(0xEB70) .. " ", "▎ ", "  ", "  " })
  eq({ where(), position() }, { { "zeta.lua", "new", 1 }, "1.1" })
  -- An annotation's sign wins over the bar on its line.
  e.type(child, "2G", ",a", "note", "<C-s>")
  eq(
    h.wait(function()
      return sign_cells()[2] == h.glyph(0xEA6B) .. " "
    end, e.TIMEOUT),
    true
  )
  eq(sign_cells(), { h.glyph(0xEB70) .. " ", h.glyph(0xEA6B) .. " ", "  ", "  " })
  e.type(child, ",q")
  eq(answer(1), { "## zeta.lua:2 (+)\nnote\n", false })
  eq(ranges(), 0)
end

local sign = new_set({ review = { key_guard_ms = 0, explain = { sign = "→" } } })
T["explanation sign"] = sign

sign["review.explain.sign sets the markers' sign"] = function()
  connect()
  call(1)
  wait_review()
  e.type(child, "]s")
  wait_step("zeta.lua", "new", 2, { 2, 3 })
  wait_markers("new", { { 2, "→", "Group 1/2: Core", "→ step 1.1: The change", CURRENT } })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

-- Issue #429 ---------------------------------------------------------------------------------

-- A step on an added file and one on a deleted file: each shown alone.
local ONE_PANE_WALK = {
  title = "One pane",
  overview = "An added and a deleted file.",
  groups = {
    {
      title = "Files",
      steps = {
        { title = "Added", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2 },
        { title = "Deleted", body = "alpha.lua.", file = "alpha.lua", side = "old", line = 2, end_line = 3 },
      },
    },
  },
}

---The steps of ONE_PANE_WALK, with alpha.lua deleted from the worktree: each has its marker and
---range in the one pane of its file.
local function one_pane_steps()
  vim.fn.delete(child.project .. "/alpha.lua")
  connect()
  call(1, ONE_PANE_WALK)
  wait_review()
  local missing = [[
    local wins = require("duet.review.ui").current():windows()
    return { old = wins.old == nil, new = wins.new == nil }
  ]]
  e.type(child, "]s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  wait_markers("new", { { 1, h.glyph(0xEB70), "Group 1/2: Files", h.glyph(0xEB70) .. " step 1.1: Added", CURRENT } })
  eq(child.lua(missing), { old = true, new = false })
  e.type(child, "]s")
  wait_step("alpha.lua", "old", 2, { 2, 3 })
  wait_markers("old", { { 2, h.glyph(0xEB70), vim.NIL, h.glyph(0xEB70) .. " step 1.2: Deleted", CURRENT } })
  eq(child.lua(missing), { old = false, new = true })
  e.type(child, "[s")
  wait_step("mid.lua", "new", 1, { 1, 2 })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

main["a step on an added or a deleted file: its marker and range in the one pane"] = one_pane_steps

return T
