-- Acceptance tests of a review's side conversation: `c` in a code review (`:Duet review`, the
-- agent's `request_review`; issue #749), an explanation, a document review and a plan review (issue
-- #750) asks about a line, a selection, a file or a text of the explanation. A second session
-- of the agent answers in a float over the review, and ends with it; Claude Code's is a read-only fork of
-- the main one (issue #751). Everything goes through the
-- review's keys, the `:Duet` commands and the MCP and hook bridges; the agents are the Claude-like
-- fake, which records each prompt it takes in.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The child of the case running: each set's hook sets it.
local child

-- The project: mod.lua (a b c d) and old.txt are committed, then b changes to B and old.txt goes;
-- in the worktree, d changes to D.
local function project()
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b", "c", "d" }, ["old.txt"] = { "gone" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B", "c", "d" }, ["old.txt"] = false }, message = "change" },
    { files = { ["mod.lua"] = { "a", "B", "c", "D" } } },
  }, { root = child.project })
end

---@param opts? duet.e2e.SetOpts
---@return table set
local function new_set(opts)
  local set, own
  opts = vim.tbl_extend("force", { claude = true, config = { review = { key_guard_ms = 0 } } }, opts or {})
  opts.hooks = {
    pre_case = function()
      child = own
      project()
      e.cmd(child, "let maplocalleader = ','")
    end,
  }
  set, own = e.new_set(opts)
  return set
end

---The side sessions: their id, job and buffer, whether shown in the current tab, and whether their
---agent runs.
---@return { id: string, job?: integer, buf: integer, visible: boolean, running: boolean, agent: string }[]
local function sides()
  return child.lua([[
    local out = {}
    for _, s in ipairs(require("duet.terminal").list()) do
      if s.side then
        out[#out + 1] = {
          id = s.id, job = s.job, buf = s.buf, visible = s:is_visible(), running = s:is_running(), agent = s.agent.name,
        }
      end
    end
    return out
  ]])
end

---What the review of the current tab shows and where the cursor is: `{ file, window }`.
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
      or "other"
    return { view.shown or vim.NIL, kind }
  ]])
  return w ~= vim.NIL and w or nil
end

---@param what string what is waited for, for the error
---@param fn fun(): boolean
local function wait(what, fn)
  if not h.wait(fn, e.TIMEOUT) then
    error(("not seen: %s; sides: %s; notes: %s"):format(what, vim.inspect(sides()), vim.inspect(e.notes(child))), 2)
  end
end

---Wait until a review shows a file; the focus out of an explanation's overview page (back to
---the panel).
local function wait_review()
  wait("a review that shows a file or an explanation's page", function()
    return e.review_shows(child)
  end)
  e.leave_page(child)
end

---Show `path` from the panel, with the cursor in the window `which`.
---@param path string
---@param which? "old"|"new"
local function show(path, which)
  which = which or "new"
  e.search(child, path)
  e.type(child, "<CR>")
  wait(path .. " shown", function()
    local w = where()
    return w ~= nil and w[1] == path and w[2] ~= "panel"
  end)
  if assert(where())[2] ~= which then
    e.type(child, "<C-w>h")
    eq(assert(where())[2], which)
  end
end

---`:Duet review` of the last commit: both sides are scratch buffers.
---@param path? string shown, with the cursor in its window `which`
---@param which? "old"|"new"
local function review(path, which)
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_review()
  if path then
    show(path, which)
  end
end

---Leave the float (`<C-q>`, then its window is closed), as a user without a hide key does.
local function hide()
  e.wait_for_mode(child, "t")
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.cmd(child, "close")
  eq(sides()[1].visible, false)
end

---Check that `prompt` is a first prompt that ends with `question`, for a review of `title`.
---@param prompt string
---@param question string
---@param title string
local function first_prompt(prompt, question, title)
  local conversation = require("duet.review.conversation")
  local start = conversation.INTRO .. "\n\nUnder review: " .. title
  eq(prompt:sub(1, #start), start)
  eq(prompt:sub(-#question - 2), "\n\n" .. question)
end

local T = MiniTest.new_set()

local ask = new_set()
T["c"] = ask

-- Criteria 1 and 8 (q) ------------------------------------------------------------------------

ask["on an added line asks in a float with a new session; q stops it"] = function()
  review("mod.lua")
  eq(sides(), {})
  e.type(child, "2G", "c")
  e.wait_for_screen(child, " question: mod.lua:2 (+) ")
  e.type(child, "why upper case?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nwhy upper case?", "HEAD~1..HEAD (1 commit)")
  eq(prompt:find("description", 1, true), nil)
  local side = sides()
  eq({ #side, side[1].visible, side[1].running, side[1].agent }, { 1, true, true, "claude" })
  -- A float over the review, with the cursor in it, in Terminal mode: the user types follow-ups.
  e.wait_for_mode(child, "t")
  eq(child.api.nvim_get_current_buf(), side[1].buf)
  eq(child.api.nvim_win_get_config(0).relative, "editor")
  e.type(child, "and then?", "<CR>")
  eq(e.wait_for_prompts(child, 2)[2], "and then?")
  -- The project's own session was not started.
  eq(child.lua_get("#require('duet.terminal').list()"), 1)
  hide()
  eq(assert(where())[2], "new")
  e.type(child, "q")
  wait("no side session", function()
    return #sides() == 0
  end)
  wait("its agent stopped", function()
    return not e.job_running(child, assert(side[1].job, "no job"))
  end)
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- Criterion 2 ---------------------------------------------------------------------------------

ask["on a selection sends the range and its lines; on a removed line, the old one"] = function()
  review("mod.lua")
  e.type(child, "2G", "Vj", "c", "these two?", "<C-s>")
  first_prompt(
    e.wait_for_prompts(child, 1)[1],
    "About mod.lua:2-3 (+):\n> B\n> c\n\nthese two?",
    "HEAD~1..HEAD (1 commit)"
  )
  hide()
  e.type(child, "<C-w>h", "2G", "c", "why gone?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:2 (-):\n> b\n\nwhy gone?")
end

ask["on a selection of the old side around a removed line quotes what was selected"] = function()
  review("mod.lua", "old")
  -- Upwards, too: the same lines.
  e.type(child, "3G", "V2k", "c", "why?", "<C-s>")
  first_prompt(
    e.wait_for_prompts(child, 1)[1],
    "About mod.lua:1-3 ( ):\n> a\n> b\n> c\n\nwhy?",
    "HEAD~1..HEAD (1 commit)"
  )
end

ask["on a line of a deleted file sends the old line"] = function()
  review("old.txt", "old")
  e.type(child, "c", "why delete it?", "<C-s>")
  first_prompt(
    e.wait_for_prompts(child, 1)[1],
    "About old.txt:1 (-):\n> gone\n\nwhy delete it?",
    "HEAD~1..HEAD (1 commit)"
  )
end

ask["on removed and other lines mixed is refused, as an annotation is"] = function()
  review("mod.lua", "old")
  e.type(child, "1G", "Vj", "c")
  local refused =
    { { msg = "[duet] review: a range must not mix removed and other lines", level = vim.log.levels.ERROR } }
  eq(
    vim.tbl_map(function(note)
      return { msg = note.msg, level = note.level }
    end, e.notes(child)),
    refused
  )
  eq({ e.mode(child), assert(where())[2], sides() }, { "n", "old", {} })
end

-- Criterion 3 ---------------------------------------------------------------------------------

ask["after <LocalLeader> works on the file's own buffer, c there stays Vim's"] = function()
  e.cmd(child, "Duet review")
  wait_review()
  show("mod.lua")
  eq(child.bo.buftype, "")
  e.type(child, "4G", ",c", "why D?", "<C-s>")
  first_prompt(e.wait_for_prompts(child, 1)[1], "About mod.lua:4 (+):\n> D\n\nwhy D?", "uncommitted changes")
  hide()
  e.type(child, "3G", "V", "j", ",c", "both?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:3-4 (+):\n> c\n> D\n\nboth?")
  hide()
  e.type(child, "1G", "cc", "A", "<Esc>")
  eq(e.buffer_lines(child, "mod.lua"), { "A", "B", "c", "D" })
end

-- Criterion 4 ---------------------------------------------------------------------------------

ask["on the file panel asks about the file under the cursor"] = function()
  review()
  eq(assert(where())[2], "panel")
  -- The label has no file.
  e.type(child, "gg", "c")
  eq(e.notes(child)[1].msg, "[duet] review: no file here")
  -- Not the file shown.
  local other = assert(where())[1] == "mod.lua" and "old.txt" or "mod.lua"
  e.search(child, other)
  e.type(child, "c", "what is it for?", "<C-s>")
  first_prompt(
    e.wait_for_prompts(child, 1)[1],
    ("About %s (file-level):\n\nwhat is it for?"):format(other),
    "HEAD~1..HEAD (1 commit)"
  )
end

-- Criteria 5 and 6 ----------------------------------------------------------------------------

ask["with the float hidden asks the same session; an empty question only shows it"] = function()
  review("mod.lua")
  -- Nothing to show yet.
  e.type(child, "2G", "c", "<C-s>")
  h.settle(200)
  eq({ sides(), assert(where())[2] }, { {}, "new" })

  e.type(child, "c", "first", "<C-s>")
  e.wait_for_prompts(child, 1)
  local first = sides()[1]
  hide()
  e.type(child, "3G", "c", "second", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:3 ( ):\n> c\n\nsecond")
  eq(sides(), { first })
  hide()
  e.type(child, "c", "<C-s>")
  wait("the float", function()
    return sides()[1].visible
  end)
  e.wait_for_mode(child, "t")
  eq(child.api.nvim_get_current_buf(), first.buf)
  eq({ #e.prompts(child), sides() }, { 2, { first } })
  -- A cancelled input does nothing.
  hide()
  e.type(child, "c", "no", "<Esc>", "<Esc>")
  h.settle(200)
  eq({ #e.prompts(child), sides()[1].visible, assert(where())[2] }, { 2, false, "new" })
  eq(e.notes(child), {})
end

-- Criterion 8 ---------------------------------------------------------------------------------

local ends = new_set({ parametrize = { { "Q" }, { ":tabclose" }, { ":tabclose from the float" } } })
T["the side session stops with"] = ends

ends["the review"] = function(how)
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  e.wait_for_prompts(child, 1)
  local job = assert(sides()[1].job, "no job")
  if how == ":tabclose from the float" then
    e.wait_for_mode(child, "t")
    e.type(child, "<C-q>")
    e.wait_for_mode(child, "nt")
  else
    hide()
  end
  if how == "Q" then
    e.type(child, "Q")
  else
    e.cmd(child, "tabclose")
  end
  wait("no side session", function()
    return #sides() == 0 and not e.job_running(child, job)
  end)
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(e.notes(child), {})
end

ask["O keeps the side session, and sends the annotations to the project's"] = function()
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  e.wait_for_prompts(child, 1)
  local side = sides()[1]
  hide()
  e.type(child, "a", "rename it", "<C-s>", "O")
  eq(e.wait_for_prompts(child, 2)[2]:find("## mod.lua:2 (+)\nrename it", 1, true) ~= nil, true)
  eq({ sides()[1].id, sides()[1].running }, { side.id, true })
  e.type(child, "c", "still there?", "<C-s>")
  eq(e.wait_for_prompts(child, 3)[3], "About mod.lua:2 (+):\n> B\n\nstill there?")
  eq(#sides(), 1)
end

-- Criteria 7, 8 (replaced) and 9 ----------------------------------------------------------------

local agent = new_set()
T["in the agent's review"] = agent

---The text a call is answered with, and whether it is an error.
---@param bridge duet.e2e.Bridge
---@param id integer
---@return table
local function answer(bridge, id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---@param bridge duet.e2e.Bridge
---@param id integer
---@param tool string
---@param args? table
local function request(bridge, id, tool, args)
  bridge:request(id, "tools/call", { name = tool, arguments = args or vim.empty_dict() })
end

---Run `:Duet`, have its agent ask for a review with `request_review`, show mod.lua and ask about
---its line 4 in the side conversation.
---@return duet.e2e.Bridge bridge the main agent's
---@return duet.e2e.Bridge side_bridge the side one's
local function ask_in_agent_review()
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  request(bridge, 1, "request_review", { description = "Upper-cased d.\nMore to come." })
  wait_review()
  show("mod.lua")
  e.type(child, "4G", ",c", "why D?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About mod.lua:4 (+):\n> D\n\nwhy D?", "uncommitted changes")
  eq(prompt:find("\n\nThe description of the review:\nUpper-cased d.\nMore to come.\n\n", 1, true) ~= nil, true)
  local side_bridge = e.start_bridge(child, { session = sides()[1].id })
  side_bridge:initialize()
  return bridge, side_bridge
end

agent["the waiting call is not answered by it, and q returns the annotations"] = function()
  local bridge, side_bridge = ask_in_agent_review()
  hide()
  eq(bridge:response(1), nil)
  e.type(child, "4G", ",a", "keep d", "<C-s>", ",q")
  eq(answer(bridge, 1), { "## mod.lua:4 (+)\nkeep d\n", false })
  wait("no side session", function()
    return #sides() == 0
  end)
  -- The main agent got no prompt: only the side one's question was one.
  eq(#e.prompts(child), 1)
  bridge:assert_clean()
  side_bridge:assert_clean()
end

agent["a newer review that replaces it stops the side session"] = function()
  local bridge = ask_in_agent_review()
  local old = sides()[1]
  hide()
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "user interrupted" })
  wait("the agent stopped waiting", function()
    return vim.iter(e.notes(child)):any(function(note)
      return note.msg:find("the agent stopped waiting", 1, true) ~= nil
    end)
  end)
  -- The review is still open, and so is the conversation.
  eq(sides()[1].running, true)
  request(bridge, 2, "request_review")
  wait("the first review replaced", function()
    return #sides() == 0 and where() ~= nil
  end)
  eq(e.job_running(child, assert(old.job, "no job")), false)
  wait_review()
  e.type(child, "q")
  eq(answer(bridge, 2)[2], false)
end

agent["open_file from the main agent hides the conversation; an empty c shows it again"] = function()
  local bridge = ask_in_agent_review()
  local side = sides()[1]
  eq(side.visible, true)
  request(bridge, 2, "open_file", { path = "mod.lua", line = 1 })
  eq(answer(bridge, 2), { "opened mod.lua:1", false })
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "mod.lua")
  eq({ sides()[1].visible, sides()[1].running }, { false, true })
  -- Nothing shows it again by itself.
  h.settle(300)
  eq(sides()[1].visible, false)
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().new)")
  e.wait_for_mode(child, "n")
  -- The new side shows the file's own buffer: c is Vim's there, `,c` duet's.
  e.type(child, ",c", "<C-s>")
  wait("the float", function()
    return sides()[1].visible
  end)
  -- The same conversation, and no question asked.
  eq({ child.api.nvim_get_current_buf(), #e.prompts(child), #sides(), sides()[1].id }, { side.buf, 1, 1, side.id })
end

agent["the side agent's review tools are refused, its plan hook is off, the other tools leave the review"] = function()
  local bridge, side_bridge = ask_in_agent_review()
  local refused = ": turned off in this side session, which belongs to a review"
  for i, tool in ipairs({ "request_review", "review_document", "explain" }) do
    request(side_bridge, i, tool, { title = "x", content = "x" })
    eq(answer(side_bridge, i), { tool .. refused, true })
  end
  local plan = vim.json.encode({ hook_event_name = "PreToolUse", tool_input = { plan = "# Plan" } })
  local hook = e.start_hook(child, "plan_review", plan, { session = sides()[1].id })
  eq({ hook:wait_exit(), hook.stdout }, { 0, "" })

  local tab = child.api.nvim_get_current_tabpage()
  request(side_bridge, 10, "get_context")
  eq(answer(side_bridge, 10)[2], false)
  request(side_bridge, 11, "show", { title = "Answer", content = "# Because" })
  eq(answer(side_bridge, 11), { "shown", false })
  request(side_bridge, 12, "open_file", { path = "mod.lua", line = 1 })
  eq(answer(side_bridge, 12)[2], false)
  -- The same review, still waited for, in the same tab.
  eq({ #child.api.nvim_list_tabpages(), child.api.nvim_get_current_tabpage() }, { 2, tab })
  eq(assert(where())[1], "mod.lua")
  eq({ bridge:response(1), sides()[1].running }, { nil, true })
  -- The conversation comes back, though the document or the file hid its float.
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().new)")
  e.wait_for_mode(child, "n")
  e.type(child, "4G", ",c", "and now?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:4 (+):\n> D\n\nand now?")
  eq(sides()[1].visible, true)
end

-- Criterion 10 --------------------------------------------------------------------------------

ask["after the agent exits, the next question starts a new one"] = function()
  review("mod.lua")
  e.type(child, "2G", "c", "first", "<C-s>")
  e.wait_for_prompts(child, 1)
  local first = sides()[1]
  e.wait_for_mode(child, "t")
  e.type(child, "/exit 3", "<CR>")
  wait("the agent's exit", function()
    return not sides()[1].running
  end)
  e.normal_mode(child)
  -- Its terminal is kept, with the output: an empty question shows it again.
  e.cmd(child, "close")
  e.type(child, "c", "<C-s>")
  wait("the exited terminal", function()
    return sides()[1].visible
  end)
  e.cmd(child, "close")
  e.type(child, "c", "second", "<C-s>")
  first_prompt(e.wait_for_prompts(child, 3)[3], "About mod.lua:2 (+):\n> B\n\nsecond", "HEAD~1..HEAD (1 commit)")
  local now = sides()
  eq({ #now, now[1].id ~= first.id, now[1].running }, { 1, true, true })
end

ask["saved right before q starts nothing"] = function()
  review("mod.lua")
  -- One input, so `q` is there before the question is taken in.
  child.api.nvim_input("2Gcwhy?<C-s>q")
  wait("the review closed", function()
    return where() == nil
  end)
  h.settle(300)
  eq({ sides(), #child.api.nvim_list_tabpages() }, { {}, 1 })
end

ask["on a context line of the old side, the new window closed, asks all the same"] = function()
  review("mod.lua")
  e.cmd(child, "close")
  eq(assert(where())[2], "old")
  e.type(child, "1G", "c", "why?", "<C-s>")
  first_prompt(e.wait_for_prompts(child, 1)[1], "About mod.lua:1 ( ):\n> a\n\nwhy?", "HEAD~1..HEAD (1 commit)")
end

ask["asks the agent of the tab the review was opened from, not the one used last"] = function()
  e.open_claude(child)
  e.cmd(child, "wincmd p")
  local claude_tab = child.api.nvim_get_current_tabpage()
  e.cmd(child, "tabnew")
  child.lua([[
    h.fake_agent({ name = "other", script = "cat" })
    assert(require("duet.terminal").open("other"))
  ]])
  child.api.nvim_set_current_tabpage(claude_tab)
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  e.wait_for_prompts(child, 1)
  eq(sides()[1].agent, "claude")
end

-- Issue #750: explanations ----------------------------------------------------------------------

local WALK = {
  title = "Upper-case",
  overview = "Upper-cased a line.\n\n```mermaid\nflowchart LR\n  d --> D\n```",
  groups = {
    {
      title = "Core",
      summary = "The change itself.",
      steps = {
        { title = "d is D", body = "**D** now.\n\nSee c.", file = "mod.lua", line = 3, end_line = 4 },
        { title = "Why", body = "For the demo." },
      },
    },
  },
}

-- The questions about WALK's texts, without the question.
local ABOUT = {
  overview = "About the overview of the explanation:\n> Upper-case\n>\n> Upper-cased a line.\n>\n"
    .. "> ```mermaid\n> flowchart LR\n>   d --> D\n> ```\n\n",
  step = '\n\nThe review is at step 1.1 of the explanation, "d is D" (mod.lua:3-4), in the group "Core":\n'
    .. "> **D** now.\n>\n> See c.\n\n",
  text_step = 'step 1.2 of the explanation, "Why", in the group "Core":\n> For the demo.\n\n',
  group = 'About group 1 of the explanation, "Core":\n> The change itself.\n\n',
}

---Run `:Duet` and have its agent call `tool` with `args`, which opens a review it waits for.
---@param tool string
---@param args table
---@return duet.e2e.Bridge
local function agent_review(tool, args)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  request(bridge, 1, tool, args)
  wait_review()
  return bridge
end

local explanation = new_set({ parametrize = { { false }, { true } } })
T["in an explanation, read_only"] = explanation

explanation["c sends the step's note, or the text without a place, and q the annotations"] = function(read_only)
  local bridge = agent_review("explain", vim.tbl_extend("force", WALK, { read_only = read_only }))
  -- The overview, the panel focused.
  eq(assert(where())[2], "panel")
  e.type(child, "c")
  e.wait_for_screen(child, " question: overview ")
  e.type(child, "what for?", "<C-s>")
  local first = e.wait_for_prompts(child, 1)[1]
  first_prompt(first, ABOUT.overview .. "what for?", "uncommitted changes")
  -- The prompt has the diagram's source, as the agent wrote it (the page draws it rendered).
  eq({ first:find(" gm", 1, true), select(2, first:gsub("flowchart LR", "")) }, { nil, 2 })
  hide()

  -- A step on code: its lines.
  e.type(child, "]s")
  wait("the step's line", function()
    return assert(where())[2] == "new" and child.fn.line(".") == 3
  end)
  e.type(child, "j", ",c", "why D?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:4 (+):\n> D" .. ABOUT.step .. "why D?")
  hide()
  e.type(child, "Vk", ",c", "both?", "<C-s>")
  eq(e.wait_for_prompts(child, 3)[3], "About mod.lua:3-4 (+):\n> c\n> D" .. ABOUT.step .. "both?")
  hide()

  -- A text step: its page in place of the file, with the focus; c there is about its text.
  e.type(child, "]s")
  wait("the text step's page focused", function()
    return e.in_page(child)
  end)
  e.type(child, "c", "really?", "<C-s>")
  eq(e.wait_for_prompts(child, 4)[4], "About " .. ABOUT.text_step .. "really?")
  hide()
  -- mod.lua shown again (<Tab> on the panel), the text step still current: c is about lines
  -- once some are selected.
  e.cmd(child, "wincmd t")
  e.type(child, "<Tab>")
  wait("mod.lua shown", function()
    return assert(where())[1] == "mod.lua"
  end)
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().new)")
  e.type(child, "4GV", ",c", "here?", "<C-s>")
  eq(e.wait_for_prompts(child, 5)[5], "About mod.lua:4 (+):\n> D\n\nThe review is at " .. ABOUT.text_step .. "here?")
  hide()

  e.type(child, "4G", ",a", "keep d", "<C-s>")
  eq(bridge:response(1), nil)
  e.type(child, ",q")
  local text = answer(bridge, 1)
  local annotations = "## mod.lua:4 (+)\nkeep d\n"
  if read_only then
    annotations = require("duet.tools.explain").READ_ONLY_INSTRUCTIONS .. "\n\n" .. annotations
  end
  eq(text, { annotations, false })
  wait("no side session", function()
    return #sides() == 0
  end)
  bridge:assert_clean()
end

agent["an explanation's panel: c asks about the entry under the cursor"] = function()
  local bridge = agent_review("explain", WALK)
  -- Not the current entry (the overview): a step on a file, a group, a text step.
  e.search(child, "d is D")
  e.type(child, "c", "this file?", "<C-s>")
  first_prompt(
    e.wait_for_prompts(child, 1)[1],
    "About mod.lua (file-level):" .. ABOUT.step .. "this file?",
    "uncommitted changes"
  )
  hide()
  e.search(child, "1. Core")
  e.type(child, "c", "why a group?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], ABOUT.group .. "why a group?")
  hide()
  e.search(child, "1.2 Why")
  e.type(child, "c", "really?", "<C-s>")
  eq(e.wait_for_prompts(child, 3)[3], "About " .. ABOUT.text_step .. "really?")
  hide()
  -- The description is the current entry's.
  e.type(child, "gg", "c", "what for?", "<C-s>")
  eq(e.wait_for_prompts(child, 4)[4], ABOUT.overview .. "what for?")
  bridge:assert_clean()
end

-- Issue #750: document reviews ------------------------------------------------------------------

---The file a first prompt names as the whole text under review, and the rest of its line.
---@param prompt string
---@return string path
---@return string rest
local function text_file(prompt)
  local path, rest = prompt:match("\n\nThe whole text under review[^\n]* is in the file (%S+)([^\n]*)\n\n")
  return assert(path, "no file named in: " .. prompt), rest
end

agent["a document of content: c names a copy of it, removed with the session"] = function()
  local content = "# Spec\n\n1. Read\n2. Write\n"
  local bridge = agent_review("review_document", { title = "docs/settings.json", content = content })
  e.type(child, "3G", "c", "why read?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About docs/settings.json:3 ( ):\n> 1. Read\n\nwhy read?", "document: docs/settings.json")
  local path, rest = text_file(prompt)
  local run_dir = child.lua_get("require('duet.terminal').get(...).run_dir", { sides()[1].id })
  eq({ path, rest }, { run_dir .. "/review/settings.json", "" })
  eq(table.concat(vim.fn.readfile(path, "b"), "\n"), content)
  eq(vim.fn.getfperm(path), "rw-------")
  hide()
  e.type(child, "Vj", "c", "both?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About docs/settings.json:3-4 ( ):\n> 1. Read\n> 2. Write\n\nboth?")
  hide()
  e.type(child, "3G", "a", "no", "<C-s>", "q")
  eq(answer(bridge, 1), { "## docs/settings.json:3 ( )\nno\n", false })
  wait("the copy removed", function()
    return #sides() == 0 and vim.uv.fs_stat(run_dir) == nil
  end)
  bridge:assert_clean()
end

agent["a document with a path: c names that path"] = function()
  local bridge = agent_review("review_document", { title = "The module", path = "mod.lua" })
  e.type(child, "1G", "c", "why?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About The module:1 ( ):\n> a\n\nwhy?", "document: The module")
  local path, rest = text_file(prompt)
  eq({ vim.uv.fs_realpath(path), rest }, { vim.uv.fs_realpath(child.project .. "/mod.lua"), "" })
  hide()
  -- The same text: not said again. Another one in the file: a copy, said once.
  e.type(child, "c", "and?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About The module:1 ( ):\n> a\n\nand?")
  hide()
  h.write_file(child.project, "mod.lua", { "rewritten" })
  e.type(child, "c", "still?", "<C-s>")
  local third = e.wait_for_prompts(child, 3)[3]
  local copy = third:match("^The whole text under review, as the user sees it, is in the file (%S+) ")
  eq(vim.fn.readfile(assert(copy, third)), { "a", "B", "c", "D" })
  eq(vim.endswith(third, "\n\nAbout The module:1 ( ):\n> a\n\nstill?"), true)
  hide()
  e.type(child, "c", "sure?", "<C-s>")
  eq(e.wait_for_prompts(child, 4)[4], "About The module:1 ( ):\n> a\n\nsure?")
  bridge:assert_clean()
end

agent["a document whose file changes, with no room for a copy: c says the file is no longer it"] = function()
  local bridge = agent_review("review_document", { title = "The module", path = "mod.lua" })
  e.type(child, "1G", "c", "why?", "<C-s>")
  text_file(e.wait_for_prompts(child, 1)[1])
  hide()
  local run_dir = child.lua_get("require('duet.terminal').get(...).run_dir", { sides()[1].id })
  -- In the way of the copy's directory.
  h.write_file(run_dir, "review", { "" })
  h.write_file(child.project, "mod.lua", { "rewritten" })
  e.type(child, "c", "still?", "<C-s>")
  eq(
    e.wait_for_prompts(child, 2)[2],
    "The file named before no longer holds the text under review: go by the lines quoted.\n\n"
      .. "About The module:1 ( ):\n> a\n\nstill?"
  )
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("^%[duet%] review: the side conversation's agent gets no copy of the text: ") ~= nil, true)
  bridge:assert_clean()
end

ask[":Duet annotate names the file, or a copy while the buffer is modified"] = function()
  e.cmd(child, "Duet annotate mod.lua")
  wait_review()
  e.type(child, "4G", "c", "why D?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About mod.lua:4 ( ):\n> D\n\nwhy D?", "document: mod.lua")
  local file = text_file(prompt)
  eq(vim.uv.fs_realpath(file), vim.uv.fs_realpath(child.project .. "/mod.lua"))
  hide()
  e.type(child, "q")
  wait("the review closed", function()
    return where() == nil and #sides() == 0
  end)

  e.cmd(child, "edit mod.lua")
  e.type(child, "ccnot saved", "<Esc>")
  e.cmd(child, "Duet annotate")
  wait_review()
  e.type(child, "1G", "c", "and now?", "<C-s>")
  local copy, rest = text_file(e.wait_for_prompts(child, 2)[2])
  eq(vim.fn.readfile(copy), { "not saved", "B", "c", "D" })
  eq(rest:find("mod.lua does not hold this text now)", 1, true) ~= nil, true)
end

-- Issue #750: plan reviews ----------------------------------------------------------------------

local plan_review = new_set({ parametrize = { { false }, { true } } })
T["in a plan review, annotated"] = plan_review

plan_review["c works while the hook waits, and q gives the decision it gave"] = function(annotated)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  local payload = vim.json.encode({
    hook_event_name = "PreToolUse",
    tool_name = "ExitPlanMode",
    tool_input = { plan = "# Plan\n\n1. Parse it\n" },
  })
  local hook = e.start_hook(child, "plan_review", payload, { session = e.session(child).id })
  wait_review()
  e.type(child, "3G", "c", "why parse?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About plan.md:3 ( ):\n> 1. Parse it\n\nwhy parse?", "document: plan.md")
  eq(prompt:find(require("duet.plan").SIDE_DESCRIPTION, 1, true) ~= nil, true)
  eq(vim.fn.readfile((text_file(prompt))), { "# Plan", "", "1. Parse it" })
  hide()
  eq(hook.stdout, "")
  if annotated then
    e.type(child, "a", "no parsing", "<C-s>")
  end
  e.type(child, "q")
  eq(hook:wait_exit(), 0)
  if annotated then
    local decision = vim.json.decode(hook.stdout).hookSpecificOutput
    eq(decision.permissionDecision, "deny")
    eq(
      decision.permissionDecisionReason:sub(-#"\n\n## plan.md:3 ( )\nno parsing\n"),
      "\n\n## plan.md:3 ( )\nno parsing\n"
    )
  else
    eq(hook.stdout, "")
  end
  wait("no side session", function()
    return #sides() == 0
  end)
  -- The main agent got no prompt.
  eq(#e.prompts(child), 1)
end

local broken = new_set({
  claude = false,
  config = { agent = "claude", agents = { claude = { cmd = { "/nonexistent/claude" } } } },
})
T["with an agent that cannot start"] = broken

broken["c shows an error and the review stays usable"] = function()
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  wait("the error", function()
    return #e.notes(child) > 0
  end)
  local note = e.notes(child)[1]
  eq(
    { note.level, note.msg:find("^%[duet%] review: the side conversation failed: ") ~= nil },
    { vim.log.levels.ERROR, true }
  )
  eq({ sides(), e.mode(child), assert(where())[2] }, { {}, "n", "new" })
  e.type(child, "a", "note", "<C-s>")
  eq(child.lua_get("require('duet.review.ui').current():status().annotations"), 1)
end

local slow = new_set({
  config = { review = { key_guard_ms = 0 }, send = { ready_timeout_ms = 300, on_ready_timeout = "fail" } },
})
T["with an agent that is not ready in time"] = slow

slow["c shows an error; the next question says it all again, to the same session"] = function()
  local ready = child.home .. "/ready"
  child.lua("vim.env.FAKE_AGENT_READY_FILE = ...", { ready })
  review("mod.lua")
  e.type(child, "2G", "c", "first", "<C-s>")
  wait("the error", function()
    return #e.notes(child) > 0
  end)
  local msg = e.notes(child)[1].msg
  eq(msg:find("^%[duet%] review: the side conversation failed: .*not ready for input") ~= nil, true)
  local side = sides()[1]
  eq(side.visible, true)
  h.write_file(child.home, "ready", { "" })
  e.wait_for_event(child, "ready")
  hide()
  e.type(child, "c", "second", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nsecond", "HEAD~1..HEAD (1 commit)")
  eq({ #sides(), sides()[1].id }, { 1, side.id })
end

-- Issue #751: a fork of the main conversation, read-only --------------------------------------------

local fork = new_set()
T["with Claude Code"] = fork

---Run `:Duet` and the hooks Claude Code runs in it: `events` of `{ event, session_id, source? }`.
---@param events string[][]
---@return string[] args the main agent's
local function main_session(events)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  local args = e.wait_for_info(child).args
  for _, event in ipairs(events) do
    local ran = e.claude_hook(child, event[1], { session_id = event[2], source = event[3] })
    eq(ran.code, 0)
  end
  return args
end

-- What `c` starts the side agent with to stay read-only.
local DENY = { "--disallowedTools", "Edit(//**)" }

---The args the side agent was started with.
---@return string[]
local function side_args()
  local pid = child.lua_get("vim.fn.jobpid(...)", { (assert(sides()[1].job, "no job")) })
  return e.wait_for_info(child, function(info)
    return info.pid == pid
  end).args
end

---Ask about line 2 of mod.lua in a `:Duet review`, and give the side agent's first prompt and args.
---@return string prompt
---@return string[] args
local function ask_side()
  local main = e.session(child)
  if main then
    -- Back to the code window: the review opens from there.
    e.type(child, "<C-q>")
    e.wait_for_mode(child, "nt")
    e.cmd(child, "wincmd p")
  end
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  return prompt, side_args()
end

---The value after the flag `name` in `args`; nil without it.
---@param args string[]
---@param name string
---@return string|nil
local function flag(args, name)
  for i, arg in ipairs(args) do
    if arg == name then
      return args[i + 1]
    end
  end
  return nil
end

fork["c in the review the agent waits for starts a fork that cannot edit; q answers the agent"] = function()
  local main_args = main_session({ { "SessionStart", "m1", "startup" }, { "UserPromptSubmit", "m1" } })
  eq({ flag(main_args, "--resume"), flag(main_args, "--disallowedTools") }, {})
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  request(bridge, 1, "request_review", { description = "Upper-cased d." })
  wait_review()
  show("mod.lua")
  e.type(child, "4G", ",c", "why D?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  eq(
    prompt,
    require("duet.review.conversation").fork_intro(true)
      .. "\n\nUnder review: uncommitted changes\n\nThe description of the review:\nUpper-cased d."
      .. "\n\nAbout mod.lua:4 (+):\n> D\n\nwhy D?"
  )
  local side = sides()[1]
  local run_dir = child.lua_get("require('duet.terminal').get(...).run_dir", { side.id })
  local args = side_args()
  eq(vim.list_slice(args, 1, 5), { "--resume", "m1", "--fork-session", DENY[1], DENY[2] })
  eq(
    { flag(args, "--mcp-config"), flag(args, "--settings"), flag(args, "--plugin-dir") },
    { run_dir .. "/mcp.json", run_dir .. "/settings.json", run_dir .. "/plugin" }
  )
  -- A follow-up is the question alone.
  hide()
  e.type(child, ",c", "sure?", "<C-s>")
  eq(e.wait_for_prompts(child, 2)[2], "About mod.lua:4 (+):\n> D\n\nsure?")
  hide()
  eq(bridge:response(1), nil)
  e.type(child, ",a", "keep d", "<C-s>", ",q")
  eq(answer(bridge, 1), { "## mod.lua:4 (+)\nkeep d\n", false })
  bridge:assert_clean()
end

fork["in a review the agent does not wait for, the prompt does not say that it waits"] = function()
  main_session({ { "UserPromptSubmit", "m1" } })
  local prompt, args = ask_side()
  eq(flag(args, "--resume"), "m1")
  eq(vim.startswith(prompt, require("duet.review.conversation").fork_intro(false) .. "\n\nUnder review: "), true)
end

local now = new_set({
  parametrize = {
    { "a /clear and a prompt", { { "SessionStart", "m2", "clear" }, { "UserPromptSubmit", "m2" } }, "m2" },
    { "a /resume", { { "SessionStart", "m3", "resume" } }, "m3" },
    -- Nothing in it yet.
    { "a /clear", { { "SessionStart", "m2", "clear" } } },
  },
})
T["with Claude Code, after"] = now

now["the fork is of the current conversation"] = function(_, events, id)
  main_session(vim.list_extend({ { "SessionStart", "m1", "startup" }, { "UserPromptSubmit", "m1" } }, events))
  local prompt, args = ask_side()
  eq({ flag(args, "--resume"), flag(args, "--disallowedTools") }, { id, DENY[2] })
  eq(vim.startswith(prompt, require("duet.review.conversation").INTRO), id == nil)
end

local fresh = new_set({
  parametrize = {
    { "no main session" },
    { "no turn yet", { { "SessionStart", "m1", "startup" } } },
    { "no id known", {} },
  },
})
T["with Claude Code, nothing to fork:"] = fresh

fresh["the session starts fresh, read-only, with no error"] = function(_, events)
  if events then
    main_session(events)
  end
  local prompt, args = ask_side()
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nwhy?", "HEAD~1..HEAD (1 commit)")
  eq({ args[1], args[2], flag(args, "--resume") }, DENY)
  eq(vim.list_contains(args, "--fork-session"), false)
  eq(e.notes(child), {})
end

fork["that exited is not forked"] = function()
  main_session({ { "UserPromptSubmit", "m1" } })
  e.type(child, "/exit", "<CR>")
  wait("the agent's exit", function()
    return child.lua_get("#require('duet.terminal').list()") == 0
  end)
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  wait("the question", function()
    return #sides() == 1 and #e.prompts(child) == 2
  end)
  first_prompt(e.prompts(child)[2], "About mod.lua:2 (+):\n> B\n\nwhy?", "HEAD~1..HEAD (1 commit)")
end

fork["that has not saved the conversation: the question goes to a fresh session"] = function()
  main_session({ { "UserPromptSubmit", "m1" } })
  child.lua("vim.env.FAKE_AGENT_LOST = 'm1'")
  local prompt, args = ask_side()
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nwhy?", "HEAD~1..HEAD (1 commit)")
  eq({ flag(args, "--resume"), flag(args, "--disallowedTools") }, { nil, DENY[2] })
  eq(#sides(), 1)
end

fork["that has not saved it: questions asked meanwhile go there too, and the cursor stays"] = function()
  local ready = child.home .. "/lost"
  main_session({ { "UserPromptSubmit", "m1" } })
  child.lua("vim.env.FAKE_AGENT_LOST, vim.env.FAKE_AGENT_READY_FILE = 'm1', ...", { ready })
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.cmd(child, "wincmd p")
  review("mod.lua")
  e.type(child, "2G", "c", "first", "<C-s>")
  hide()
  e.type(child, "3G", "c", "second", "<C-s>")
  hide()
  h.write_file(child.home, "lost", { "" })
  local prompts = e.wait_for_prompts(child, 2)
  first_prompt(prompts[1], "About mod.lua:2 (+):\n> B\n\nfirst", "HEAD~1..HEAD (1 commit)")
  eq(prompts[2], "About mod.lua:3 ( ):\n> c\n\nsecond")
  eq({ #sides(), assert(where())[2], e.mode(child) }, { 1, "new", "n" })
end

fork["that has not saved it: a question asked right at its exit loses none before it"] = function()
  local ready = child.home .. "/lost"
  main_session({ { "UserPromptSubmit", "m1" } })
  child.lua("vim.env.FAKE_AGENT_LOST, vim.env.FAKE_AGENT_READY_FILE = 'm1', ...", { ready })
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.cmd(child, "wincmd p")
  review("mod.lua")
  e.type(child, "2G", "c", "first", "<C-s>")
  hide()
  -- Asked on the turn of the exit, before the send of the first question notices it: no key is that quick.
  local exited = child.lua(
    [[
    local conversation = require("duet.review.session").current().conversation
    local fork = conversation.session
    local ready, timeout = ...
    vim.fn.writefile({}, ready)
    local exited = vim.wait(timeout, function()
      return not fork:is_running()
    end, 1)
    conversation:ask({ place = "mod.lua:3 ( )", lines = { "c" }, text = "second" })
    return exited
  ]],
    { ready, h.timeout(5000) }
  )
  eq(exited, true)
  local prompts = e.wait_for_prompts(child, 2)
  first_prompt(prompts[1], "About mod.lua:3 ( ):\n> c\n\nsecond", "HEAD~1..HEAD (1 commit)")
  eq(prompts[2], "About mod.lua:2 (+):\n> B\n\nfirst")
  eq(#sides(), 1)
end

fork["that the user quits before it is ready is not started again"] = function()
  main_session({ { "UserPromptSubmit", "m1" } })
  -- As a Ctrl+C in a startup dialog: the agent exits with 0.
  child.lua("vim.env.FAKE_AGENT_EXIT = '0'")
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.cmd(child, "wincmd p")
  review("mod.lua")
  e.type(child, "2G", "c", "why?", "<C-s>")
  wait("the error", function()
    return vim.iter(e.notes(child)):any(function(note)
      return note.msg:find("the side conversation failed", 1, true) ~= nil
    end)
  end)
  h.settle(300)
  eq(#vim.tbl_filter(function(side)
    return side.running
  end, sides()), 0)
end

fork["started while the review is open is forked"] = function()
  review("mod.lua")
  main_session({ { "UserPromptSubmit", "m1" } })
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().new)")
  e.type(child, "2G", "c", "why?", "<C-s>")
  e.wait_for_prompts(child, 1)
  eq(flag(side_args(), "--resume"), "m1")
end

local allowed = new_set({
  config = {
    review = { key_guard_ms = 0 },
    agents = { claude = { args = { "--allowedTools", "Edit", "--permission-mode", "acceptEdits" } } },
  },
})
T["with args that allow edits"] = allowed

allowed["only the side session denies them"] = function()
  local main_args = main_session({ { "UserPromptSubmit", "m1" } })
  eq(flag(main_args, "--disallowedTools"), nil)
  local _, args = ask_side()
  eq({ flag(args, "--allowedTools"), flag(args, "--disallowedTools") }, { "Edit", DENY[2] })
end

-- A side session leaves out the flags of the user's args that would open their conversation.
local continued = new_set({
  config = { review = { key_guard_ms = 0 }, agents = { claude = { args = { "--continue", "--model", "m" } } } },
})
T["with --continue in its args"] = continued

continued["a fresh side session starts without it, the main one with it"] = function()
  local main_args = main_session({ { "SessionStart", "m1", "startup" } })
  eq(vim.list_slice(main_args, 1, 3), { "--continue", "--model", "m" })
  local prompt, args = ask_side()
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nwhy?", "HEAD~1..HEAD (1 commit)")
  eq({ vim.list_contains(args, "--continue"), flag(args, "--model"), flag(args, "--resume") }, { false, "m", nil })
end

continued["a fork starts without it, with duet's --resume <id> --fork-session"] = function()
  main_session({ { "UserPromptSubmit", "m1" } })
  local _, args = ask_side()
  eq(vim.list_contains(args, "--continue"), false)
  eq(vim.list_slice(args, 1, 5), { "--model", "m", "--resume", "m1", "--fork-session" })
end

---`:Duet restart`, and the args the main agent that replaces session `old` was started with.
---@param old string
---@return string[]
local function restart_args(old)
  e.cmd(child, "Duet restart")
  return e.wait_for_info(child, function(info)
    local session = e.session(child)
    return session ~= nil and session.id ~= old and info.pid == child.lua_get("vim.fn.jobpid(...)", { session.job })
  end).args
end

-- A restart after a side conversation, which --continue could reopen, resumes the main one by id.
continued[":Duet restart after a side conversation resumes the main conversation by id"] = function()
  main_session({ { "SessionStart", "m1", "startup" }, { "UserPromptSubmit", "m1" } })
  local main = e.session(child).id
  local _, args = ask_side()
  eq(flag(args, "--resume"), "m1")
  local restarted = restart_args(main)
  eq(vim.list_contains(restarted, "--continue"), false)
  eq(vim.list_slice(restarted, 1, 4), { "--model", "m", "--resume", "m1" })
end

continued[":Duet restart before any turn keeps it"] = function()
  main_session({ { "SessionStart", "m1", "startup" } })
  local main = e.session(child).id
  ask_side()
  local restarted = restart_args(main)
  eq(vim.list_slice(restarted, 1, 3), { "--continue", "--model", "m" })
  eq(flag(restarted, "--resume"), nil)
end

fork["an adapter without the capabilities starts fresh, read-only by its instructions"] = function()
  child.lua([[
    local claude = require("duet.agents.claude")
    local capabilities = vim.deepcopy(claude.capabilities)
    capabilities.fork, capabilities.read_only = nil, nil
    require("duet.agents").register(vim.tbl_extend("force", claude, { capabilities = capabilities }))
  ]])
  main_session({ { "UserPromptSubmit", "m1" } })
  local prompt, args = ask_side()
  first_prompt(prompt, "About mod.lua:2 (+):\n> B\n\nwhy?", "HEAD~1..HEAD (1 commit)")
  eq({ flag(args, "--resume"), flag(args, "--disallowedTools"), args[1] }, { nil, nil, "--mcp-config" })
end

-- Criterion 11 --------------------------------------------------------------------------------

ask["? lists it; as an explanation's key it is a clash"] = function()
  e.cmd(child, "Duet review")
  wait_review()
  local help = table.concat(child.lua_get("require('duet.review.ui').current():help()"), "\n")
  eq(help:find("\n  c              ask about the line in a side conversation", 1, true) ~= nil, true)
  eq(help:find("and <LocalLeader> before q Q O c", 1, true) ~= nil, true)
  e.type(child, "?")
  eq(e.notes(child)[1].msg, "[duet] " .. help)
  e.type(child, "q")
  e.setup(child, { review = { explain = { next_step = "c" } } })
  local notes = e.notes(child)
  eq(notes[#notes].msg, "[duet] invalid config: review.explain.next_step: c is a key of the review")
end

return T
