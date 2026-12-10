-- Acceptance tests of the walkthrough's step markers on a shared line (issue #518): the agent
-- calls the MCP tool `walkthrough` through the real bridge (`nvim -l bridge/mcp.lua`), the case
-- being the agent. Steps on one line of a diff window share one mark, their virtual lines in step
-- order (Neovim keeps no order among marks at one place), each with its own highlight, and the
-- line's one sign is the current step's while the current step is one of them. The current
-- step's note (its body, #545) follows its title, before the next step's. The agent's terminal
-- runs the Claude-like fake.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

local STEP = "DuetWalkthroughStep"
local CURRENT = "DuetWalkthroughStepCurrent"
-- The current step's note (its body), under its title (#545).
local NOTE = "DuetWalkthroughNote"
-- The group's name line, above the title of its first step on a line (#546).
local GROUP = "DuetWalkthroughGroup"
local HEADING = "Group 1/1: Core"

-- nums.lua as committed, and in the worktree: its first line upper-cased, the one change.
local OLD = e.numbered(10)
local NEW = vim.list_extend({ "LINE 1" }, vim.list_slice(OLD, 2))

-- The rest of the file, a step on no line: the change is covered (no group "Not covered", nor
-- its markers).
local REST = { title = "The rest", body = "The whole file.", file = "nums.lua" }

---A walkthrough of nums.lua with a group "Core" of `steps`, then REST.
---@param steps table[]
---@return table
local function walk(steps)
  local list = vim.deepcopy(steps)
  list[#list + 1] = REST
  return { title = "Nums", overview = "Upper-cased line 1.", groups = { { title = "Core", steps = list } } }
end

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: walkthrough() starts it; nil between cases.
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
        ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: walkthrough() sets it before a case uses it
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
local function walkthrough(w)
  h.git_repo({ { files = { ["nums.lua"] = OLD }, message = "initial" }, { files = { ["nums.lua"] = NEW } } }, {
    root = child.project,
  })
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "walkthrough", arguments = w })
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
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---The screen rows of the current review's diff windows, from their top: `{ old = { … }, new =
---{ … } }`, each row's text area trimmed.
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
        list[#list + 1] = vim.trim(table.concat(cells))
      end
      out[which] = list
    end
    return out
  ]])
end

---The `n` screen rows above the row of the new window that shows `text`, each with the row of the
---old window in line with it: `{ { new, old }, … }`, top to bottom; nil when no row shows `text`.
---@param text string
---@param n integer
---@return table[]|nil
local function above(text, n)
  local now = rows()
  for r, row in ipairs(now.new) do
    if row == text then
      local out = {}
      for i = r - n, r - 1 do
        out[#out + 1] = { now.new[i] or vim.NIL, now.old[i] or vim.NIL }
      end
      return out
    end
  end
end

---Wait until the rows above `text` in the new window are the markers `want` (top to bottom),
---each facing a blank row of the old window; fail with the screen.
---@param text string
---@param want string[]
local function wait_above(text, want)
  local expect = {}
  for _, marker in ipairs(want) do
    expect[#expect + 1] = { marker, "" }
  end
  if not h.wait(function()
    return vim.deep_equal(above(text, #want), expect)
  end, e.TIMEOUT) then
    error(("above %q: %s, screen: %s"):format(text, vim.inspect(above(text, #want)), vim.inspect(rows())), 2)
  end
end

---The step markers in the new window's buffer: `{ line, sign highlight, { { text, highlight },
---… } }` each, in line order.
---@return table[]
local function marks()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view:windows().new)
    local out = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.walkthrough.steps.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          local d = mark[4]
          local virt = {}
          for _, line in ipairs(d.virt_lines or {}) do
            virt[#virt + 1] = { line[1][1], line[1][2] }
          end
          out[#out + 1] = { mark[2] + 1, d.sign_hl_group or vim.NIL, virt }
        end
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1]
    end)
    return out
  ]])
end

---Wait until the step markers of the new window are `want` (marks()); fail with them.
---@param want table[]
local function wait_marks(want)
  if not h.wait(function()
    return vim.deep_equal(marks(), want)
  end, e.TIMEOUT) then
    eq(marks(), want)
  end
end

---No warning nor error shown, and no Vim error.
local function no_errors()
  for _, note in ipairs(e.notes(child)) do
    eq({ note.msg, note.level >= vim.log.levels.WARN }, { note.msg, false })
  end
  eq(child.lua_get("vim.v.errmsg"), "")
end

T["three steps the agent gives on one line: their markers in step order, one current at a time"] = function()
  walkthrough(walk({
    { title = "First", body = "1.", file = "nums.lua", line = 7 },
    { title = "Second", body = "2.", file = "nums.lua", line = 7 },
    { title = "Third", body = "3.", file = "nums.lua", line = 7 },
  }))
  local texts = {
    h.glyph(0xEB70) .. " step 1.1: First",
    h.glyph(0xEB70) .. " step 1.2: Second",
    h.glyph(0xEB70) .. " step 1.3: Third",
  }
  -- At the overview: in step order, each facing a blank row of the old window; none current.
  wait_above("line 7", { HEADING, texts[1], texts[2], texts[3] })
  wait_marks({ { 7, STEP, { { HEADING, GROUP }, { texts[1], STEP }, { texts[2], STEP }, { texts[3], STEP } } } })
  -- Each step in turn: its line current, the others not, the sign the current one's; its note
  -- right after its title.
  for k = 1, 3 do
    e.type(child, "]s")
    local virt, shown = { { HEADING, GROUP } }, { HEADING }
    for i = 1, 3 do
      virt[#virt + 1] = { texts[i], i == k and CURRENT or STEP }
      shown[#shown + 1] = texts[i]
      if i == k then
        virt[#virt + 1] = { ("  %d."):format(i), NOTE }
        shown[#shown + 1] = ("%d."):format(i)
      end
    end
    wait_marks({ { 7, CURRENT, virt } })
    wait_above("line 7", shown)
  end
  -- The rest, on no line: the sign is a step's again.
  e.type(child, "]s")
  wait_marks({ { 7, STEP, { { HEADING, GROUP }, { texts[1], STEP }, { texts[2], STEP }, { texts[3], STEP } } } })
  -- Through the panel's entry of 1.2: its line current.
  e.cmd(child, "wincmd t")
  e.search(child, "Second")
  e.type(child, "<CR>")
  wait_marks({
    {
      7,
      CURRENT,
      { { HEADING, GROUP }, { texts[1], STEP }, { texts[2], CURRENT }, { "  2.", NOTE }, { texts[3], STEP } },
    },
  })
  wait_above("line 7", { HEADING, texts[1], texts[2], "2.", texts[3] })
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["steps moved onto one line by dG: their markers in step order"] = function()
  walkthrough(walk({
    { title = "First", body = "1.", file = "nums.lua", line = 4 },
    { title = "Second", body = "2.", file = "nums.lua", line = 6 },
    { title = "Third", body = "3.", file = "nums.lua", line = 8 },
    { title = "Fourth", body = "4.", file = "nums.lua", line = 9 },
  }))
  e.type(child, "]s", "]s")
  wait_marks({
    { 4, STEP, { { HEADING, GROUP }, { h.glyph(0xEB70) .. " step 1.1: First", STEP } } },
    { 6, CURRENT, { { h.glyph(0xEB70) .. " step 1.2: Second", CURRENT }, { "  2.", NOTE } } },
    { 8, STEP, { { h.glyph(0xEB70) .. " step 1.3: Third", STEP } } },
    { 9, STEP, { { h.glyph(0xEB70) .. " step 1.4: Fourth", STEP } } },
  })
  -- From step 1.2's line to the end of the file: 1.2 to 1.4 go to the last line, line 5.
  e.type(child, "6G", "dG")
  eq(#e.buffer_lines(child, "nums.lua"), 5)
  -- At once, with no step key: one marker on that line.
  local texts = {
    h.glyph(0xEB70) .. " step 1.2: Second",
    h.glyph(0xEB70) .. " step 1.3: Third",
    h.glyph(0xEB70) .. " step 1.4: Fourth",
  }
  wait_marks({
    { 4, STEP, { { HEADING, GROUP }, { h.glyph(0xEB70) .. " step 1.1: First", STEP } } },
    { 5, CURRENT, { { texts[1], CURRENT }, { "  2.", NOTE }, { texts[2], STEP }, { texts[3], STEP } } },
  })
  wait_above("line 5", { texts[1], "2.", texts[2], texts[3] })
  -- And on the steps again.
  e.type(child, "[s")
  e.type(child, "]s")
  wait_marks({
    { 4, STEP, { { HEADING, GROUP }, { h.glyph(0xEB70) .. " step 1.1: First", STEP } } },
    { 5, CURRENT, { { texts[1], CURRENT }, { "  2.", NOTE }, { texts[2], STEP }, { texts[3], STEP } } },
  })
  wait_above("line 5", { texts[1], "2.", texts[2], texts[3] })
  e.type(child, "]s")
  wait_marks({
    { 4, STEP, { { HEADING, GROUP }, { h.glyph(0xEB70) .. " step 1.1: First", STEP } } },
    { 5, CURRENT, { { texts[1], STEP }, { texts[2], CURRENT }, { "  3.", NOTE }, { texts[3], STEP } } },
  })
  wait_above("line 5", { texts[1], texts[2], "3.", texts[3] })
  -- The lines back (undo): the markers as the steps are now, one mark per line.
  e.type(child, "u")
  eq(#e.buffer_lines(child, "nums.lua"), 10)
  wait_marks({
    { 4, STEP, { { HEADING, GROUP }, { h.glyph(0xEB70) .. " step 1.1: First", STEP } } },
    { 6, STEP, { { texts[1], STEP } } },
    { 8, CURRENT, { { texts[2], CURRENT }, { "  3.", NOTE } } },
    { 9, STEP, { { texts[3], STEP } } },
  })
  no_errors()
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["two steps on one line with a range: in step order, the range on the current one's lines"] = function()
  walkthrough(walk({
    { title = "Range", body = "7 to 8.", file = "nums.lua", line = 7, end_line = 8 },
    { title = "Point", body = "7.", file = "nums.lua", line = 7 },
  }))
  local texts = { h.glyph(0xEB70) .. " step 1.1: Range", h.glyph(0xEB70) .. " step 1.2: Point" }
  e.type(child, "]s")
  wait_marks({
    { 7, CURRENT, { { HEADING, GROUP }, { texts[1], CURRENT }, { "  7 to 8.", NOTE }, { texts[2], STEP } } },
  })
  -- The range's highlight and the steps' tracking marks at the line too.
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():windows().new)
      local n = 0
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        if vim.startswith(name, "duet.walkthrough.range.") or vim.startswith(name, "duet.walkthrough.track.") then
          n = n + #vim.api.nvim_buf_get_extmarks(buf, ns, { 6, 0 }, { 6, -1 }, {})
        end
      end
      return n >= 3
    ]]),
    true
  )
  wait_above("line 7", { HEADING, texts[1], "7 to 8.", texts[2] })
  e.type(child, "]s")
  wait_marks({ { 7, CURRENT, { { HEADING, GROUP }, { texts[1], STEP }, { texts[2], CURRENT }, { "  7.", NOTE } } } })
  wait_above("line 7", { HEADING, texts[1], texts[2], "7." })
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

T["three steps above the first line: in step order, the window scrolled up to all of them (no pad: topfill)"] = function()
  walkthrough(walk({
    { title = "First", body = "1.", file = "nums.lua", line = 1 },
    { title = "Second", body = "2.", file = "nums.lua", line = 1 },
    { title = "Third", body = "3.", file = "nums.lua", line = 1 },
  }))
  e.type(child, "]s")
  local texts = {
    h.glyph(0xEB70) .. " step 1.1: First",
    h.glyph(0xEB70) .. " step 1.2: Second",
    h.glyph(0xEB70) .. " step 1.3: Third",
  }
  -- The group's name line above them, and the current step's note under its title.
  local function top()
    return vim.list_slice(rows().new, 1, 6)
  end
  local want = { HEADING, texts[1], "1.", texts[2], texts[3], "LINE 1" }
  if not h.wait(function()
    return vim.deep_equal(top(), want)
  end, e.TIMEOUT) then
    eq(top(), want)
  end
  e.type(child, ",q")
  eq(answer(1), { APPROVED, false })
end

return T
