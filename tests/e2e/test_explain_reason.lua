-- Acceptance tests of an explanation's reasons (issue #395): the agent calls the MCP tool
-- `explain` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent,
-- with an optional `reason` on groups and steps. The panel shows each in its attention's mark
-- (`[focus: <reason>]`), and the description of a step its own, else its group's. The agent's
-- terminal runs the Claude-like fake. The rest of the explanation is in
-- tests/e2e/test_explain.lua and tests/e2e/test_explain_groups.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."

-- The project, on main: zeta.lua (z1 z2 z3 z4) is committed; the worktree changes z2 z3 to Z2
-- Z3 and adds the untracked file mid.lua.
local function project(child)
  h.git_repo({
    { files = { ["zeta.lua"] = { "z1", "z2", "z3", "z4" } }, message = "initial" },
    { files = { ["zeta.lua"] = { "z1", "Z2", "Z3", "z4" }, ["mid.lua"] = { "m1", "m2" } } },
  }, { root = child.project })
end

---The explanation's arguments: two groups that cover every change, with `reasons` (`group1`,
---`step1`, `group2`) where given.
---@param reasons? table
---@return table
local function walk(reasons)
  reasons = reasons or {}
  return {
    title = "Upper-case",
    overview = "Upper-cased some lines.",
    groups = {
      {
        title = "Core",
        attention = "focus",
        reason = reasons.group1,
        steps = {
          {
            title = "The change",
            body = "Z2 and Z3.",
            file = "zeta.lua",
            line = 2,
            end_line = 3,
            reason = reasons.step1,
          },
          { title = "Why", body = "For the demo." },
        },
      },
      {
        title = "Around",
        attention = "skim",
        reason = reasons.group2,
        steps = {
          { title = "A new file", body = "mid.lua.", file = "mid.lua", line = 1, end_line = 2, attention = "skim" },
        },
      },
    },
  }
end

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: connect() starts it before a case talks to it; nil between cases.
---@type duet.e2e.Bridge
local bridge

local T = MiniTest.new_set()

local set, own
set, own = e.new_set({
  claude = true,
  -- The cases type the review's keys right after it opens: without the key guard.
  config = { review = { key_guard_ms = 0 } },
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
T["explanation reasons"] = set

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session.
local function connect()
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---The panel's lines, nil without a review.
---@return string[]|nil
local function panel()
  local lines = child.lua([[
    local view = require("duet.review.ui").current()
    if not view or not view:panel_buffer() then
      return vim.NIL
    end
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  ]])
  return lines ~= vim.NIL and lines or nil
end

-- The outline's lines: the overview, two groups, three steps.
local OUTLINE_LINES = 6

---The panel's outline: its last OUTLINE_LINES lines.
---@return string[]
local function outline()
  local lines = panel() or {}
  return vim.list_slice(lines, #lines - OUTLINE_LINES + 1)
end

---Wait until the panel's outline is `want` (`> ` on the current entry); fail with it.
---@param want string[]
local function wait_outline(want)
  if not h.wait(function()
    return vim.deep_equal(outline(), want)
  end, e.TIMEOUT) then
    error(("outline: %s, not %s"):format(vim.inspect(outline()), vim.inspect(want)), 2)
  end
end

---Wait until a text step's page (#745) shows `want` (its title as a heading, where it is, its
---group's title, the attention and reason); fail with it. A long line is wrapped: its rows are joined with spaces.
---@param want string[]
local function wait_description(want)
  local text = table.concat(want, " ")
  local function got()
    return table.concat(e.page_lines(child) or {}, " ")
  end
  if
    not h.wait(function()
      return (" " .. got() .. " "):find(" " .. text .. " ", 1, true) ~= nil
    end, e.TIMEOUT)
  then
    error(("page: %s, not %s"):format(vim.inspect(e.page_lines(child)), vim.inspect(want)), 2)
  end
end

---The title line of the current step's marker in the diff (the line in DuetExplainStepCurrent,
---with what follows it on that line, or in the lines under it when the window is too narrow for
---both: its attention and reason), nil without one.
---@return string|nil
local function current_title()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    for _, win in pairs(view:windows()) do
      local buf = vim.api.nvim_win_get_buf(win)
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        if vim.startswith(name, "duet.explain.steps.") then
          for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
            local virt = mark[4].virt_lines or {}
            for i, line in ipairs(virt) do
              if line[1][2] == "DuetExplainStepCurrent" then
                local text = {}
                for _, chunk in ipairs(line) do
                  text[#text + 1] = chunk[1]
                end
                -- Under the title where its line has no room for them: its indent as one space.
                for j = i + 1, #virt do
                  local hl = virt[j][1][2]
                  if hl ~= "DuetExplainFocus" and hl ~= "DuetExplainSkim" then
                    break
                  end
                  text[#text + 1] = " " .. vim.trim(virt[j][1][1])
                end
                return table.concat(text)
              end
            end
          end
        end
      end
    end
    return vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until the current step's title line in the diff is `want` (a step on code: its attention
---and reason are there, #545), and the panel has no description; fail with what it is.
---@param want string
local function wait_title(want)
  if not h.wait(function()
    return current_title() == want and (panel() or {})[2] == "? help"
  end, e.TIMEOUT) then
    error(("title: %s, not %q; panel: %s"):format(vim.inspect(current_title()), want, vim.inspect(panel())), 2)
  end
end

---Wait until the review shows `file` with the cursor on `line` in the window that is current,
---one of the diff's: a step key moves the focus there only once the file is read, after the step
---is described. Fail with where it is.
---@param file string
---@param line integer
local function wait_focused(file, line)
  local function where()
    return child.lua([[
      local view = require("duet.review.ui").current()
      if not view then
        return vim.NIL
      end
      local win = vim.api.nvim_get_current_win()
      local wins = view:windows()
      local diff = win == wins.old or win == wins.new
      return { view.shown or vim.NIL, diff, vim.api.nvim_win_get_cursor(win)[1] }
    ]])
  end
  if not h.wait(function()
    return vim.deep_equal(where(), { file, true, line })
  end, e.TIMEOUT) then
    error(("not at %s:%d in a diff window: %s"):format(file, line, vim.inspect(where())), 2)
  end
end

-- Criteria 1 and 2 ---------------------------------------------------------------------------

set["reasons in the panel's marks, on a step's title in the diff and in a text step's description"] = function()
  connect()
  bridge:request(1, "tools/call", {
    name = "explain",
    arguments = walk({ group1 = "concurrency", step1 = "public API", group2 = "generated" }),
  })
  wait_outline({
    "> Overview",
    "  1. Core [focus: concurrency]",
    "    1.1 The change [public API]",
    "    1.2 Why",
    "  2. Around [skim: generated]",
    "    2.1 A new file [skim]",
  })
  -- The panel is focused at the overview; ]s steps through the tour.
  e.type(child, "]s")
  wait_title(h.glyph(0xEB70) .. " step 1.1: The change [focus: public API]")
  -- A text step: on its page (#745).
  e.type(child, "]s")
  wait_description({ "# Why", "", "Group 1/2 · Step 2/2 · Core · **focus**: concurrency" })
  e.type(child, "]s")
  wait_title(h.glyph(0xEB70) .. " step 2.1: A new file [skim: generated]")
  -- The step's file takes the focus once it is read: back to the panel only after that, else
  -- `q` lands in mid.lua's own buffer, where it starts recording a macro (#514).
  wait_focused("mid.lua", 1)
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

set["without reasons: the marks and the description as before"] = function()
  connect()
  bridge:request(1, "tools/call", { name = "explain", arguments = walk() })
  wait_outline({
    "> Overview",
    "  1. Core [focus]",
    "    1.1 The change",
    "    1.2 Why",
    "  2. Around [skim]",
    "    2.1 A new file [skim]",
  })
  e.type(child, "]s")
  wait_title(h.glyph(0xEB70) .. " step 1.1: The change [focus]")
  e.type(child, "]s")
  wait_description({ "# Why", "", "Group 1/2 · Step 2/2 · Core · **focus**" })
  e.type(child, "]s")
  wait_title(h.glyph(0xEB70) .. " step 2.1: A new file [skim]")
  wait_focused("mid.lua", 1)
  e.cmd(child, "wincmd t")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 3 --------------------------------------------------------------------------------

set["a bad reason rejects the call, naming its group and step"] = function()
  connect()
  local args = walk({ group2 = "   " })
  args.groups[1].steps[2].reason = string.rep("x", 41)
  args.groups[2].steps[1].reason = 7
  bridge:request(1, "tools/call", { name = "explain", arguments = args })
  eq(answer(1), {
    "explain: group 1 step 2: reason is longer than 40 characters; group 2: reason must not be blank; "
      .. "group 2 step 1: reason must be a string",
    true,
  })
  -- Nothing opened.
  eq(child.lua("return require('duet.review.ui').current() == nil"), true)
end

return T
