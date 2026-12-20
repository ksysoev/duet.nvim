-- Acceptance tests of the agent's review (issue #21): the agent calls the MCP tool
-- `request_review` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the
-- agent; the review opens in the editor and the call waits until the user ends it with the
-- review's keys (`a` and the annotation's input, then `q`, `Q`, `O`, or `:tabclose`). The
-- agent's terminal runs the Claude-like fake, which records each prompt it takes in
-- (`e.prompts`), for the reviews the agent stopped waiting for.
--
-- Criterion 3 (Claude Code asks for a review, fixes the annotations and asks again until an
-- empty submit) needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local APPROVED = "No annotations. The user approved the changes."
local CLOSED = "The user closed the review without comments."

-- The project, on main: mod.lua (a b c d) is committed; the worktree changes b to B and adds
-- the untracked file new.txt, as an agent does.
local function project(child)
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b", "c", "d" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B", "c", "d" }, ["new.txt"] = { "new" } } },
  }, { root = child.project })
end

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
---side of the uncommitted changes is the file's own buffer, where the review's keys follow
---<LocalLeader>, here `,`.
---@param env? table<string,string> more environment of the bridge
local function connect(env)
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id, env = env })
  bridge:initialize()
end

---Call request_review with `args` (no wait for the answer).
---@param id integer
---@param args? table
local function request(id, args)
  bridge:request(id, "tools/call", { name = "request_review", arguments = args or vim.empty_dict() })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---What the current review shows: `{ file, window }`, nil without a review.
---@return table|nil
local function where()
  local w = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local win = vim.api.nvim_get_current_win()
    local wins = view.renderer:windows()
    local kind = win == wins.old and "old" or win == wins.new and "new" or win == view:panel_window() and "panel"
      or "?"
    return { view.shown or vim.NIL, kind }
  ]])
  return w ~= vim.NIL and w or nil
end

---Wait until a review shows a file (or an explanation's page).
local function wait_review()
  if not h.wait(function()
    return e.review_shows(child)
  end, e.TIMEOUT) then
    error("no review shows a file or an explanation's page", 2)
  end
end

---Wait until the review of the current tab is gone.
local function wait_closed()
  if not h.wait(function()
    return where() == nil
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

---Show `path` of the review in the new window, from the panel.
---@param path string
local function show(path)
  e.search(child, path)
  e.type(child, "<CR>")
  if
    not h.wait(function()
      local w = where()
      return w ~= nil and w[1] == path and w[2] == "new"
    end, e.TIMEOUT)
  then
    error(("the review does not show %s: %s"):format(path, vim.inspect(where())), 2)
  end
end

---Annotate line `line` of the file's own buffer: `<LocalLeader>a`, the text, <C-s>.
---@param line integer
---@param text string
local function annotate(line, text)
  e.type(child, line .. "G", ",a", text, "<C-s>")
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local win = require("duet.review.ui").current():panel_window()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  ]])
end

---Wait until a notification has `msg` in it; return its level.
---@param msg string
---@return integer level
local function wait_note(msg)
  local level
  if
    not h.wait(function()
      for _, note in ipairs(e.notes(child)) do
        if note.msg:find(msg, 1, true) then
          level = note.level
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("no notification has %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
  return level
end

-- The cases type the review's keys right after it opens, from the agent's terminal: without
-- the key guard (tested in its own set below).
local NO_GUARD = { review = { key_guard_ms = 0 } }

local main = new_set(NO_GUARD)
T["request_review"] = main

-- Criteria 1, 6 and 7 --------------------------------------------------------------------------

main["q answers the waiting call with the annotations in revdiff format"] = function()
  connect()
  request(1, { description = "Renamed b to B.\nAdded new.txt." })
  wait_review()
  -- The review is in front, in Normal mode, though the user was typing in the agent's terminal.
  eq(e.mode(child), "n")
  eq(where()[2], "panel")
  wait_note("the agent asked for a review")
  -- The description under the label; the untracked file is in the review.
  local lines = panel()
  eq(vim.list_slice(lines, 1, 4), { "uncommitted changes", "Renamed b to B.", "Added new.txt.", "? help" })
  eq(#vim.tbl_filter(function(line)
    return line:find("A +1 -0 new.txt", 1, true) ~= nil
  end, lines), 1)
  -- Still waiting for the user.
  eq(bridge:response(1), nil)

  show("mod.lua")
  annotate(2, "why B?")
  e.type(child, ",q")
  eq(answer(1), { "## mod.lua:2 (+)\nwhy B?\n", false })
  wait_closed()
  -- The answer went to the call, not to the agent's input.
  eq(e.prompts(child), {})
end

-- A git call that does not answer --------------------------------------------------------------

main["a git that does not answer: the review shows the error after the deadline, q answers the agent"] = function()
  connect()
  e.slow_git(child, "diff", h.timeout(1000))
  request(1)
  local want = ("error: source: git diff: timed out after %d ms"):format(h.timeout(1000))
  local shown = h.wait(function()
    return where() ~= nil and vim.tbl_contains(panel(), want)
  end, e.TIMEOUT)
  eq({ shown, shown or (where() and panel()) }, { true, true })
  eq(bridge:response(1), nil)
  e.type(child, "q")
  eq(answer(1)[2], false)
  wait_closed()
end

-- Issue #622 ---------------------------------------------------------------------------------

main["a tracked file replaced by a FIFO: the review opens, the FIFO listed with its status"] = function()
  local root = child.project
  h.write_file(root, "pipe.txt", { "p" })
  h.git(root, "add", "pipe.txt")
  h.git(root, "commit", "-q", "-m", "pipe")
  vim.fn.delete(root .. "/pipe.txt")
  h.run({ "mkfifo", root .. "/pipe.txt" })
  connect()
  request(1)
  wait_review()
  local lines = panel()
  for _, entry in ipairs({ "M +1 -1 mod.lua", "A +1 -0 new.txt", "M +0 -0 pipe.txt" }) do
    eq(
      { entry, #vim.tbl_filter(function(line)
        return line:find(entry, 1, true) ~= nil
      end, lines) },
      { entry, 1 }
    )
  end
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
  wait_closed()
end

-- Questions (issue #25) ---------------------------------------------------------------------

local QUESTIONS = "Some annotations below are questions, not change requests. First answer every question: call "
  .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
  .. "(file:line, or the file). Then apply the change requests."

main["q answers a batch with questions with the instructions once, then the annotations unchanged"] = function()
  connect()
  request(1)
  wait_review()
  show("mod.lua")
  annotate(2, "rename B")
  annotate(3, "what is c??")
  e.type(child, ",q")
  local text = answer(1)
  eq(text, { QUESTIONS .. "\n\n## mod.lua:2 (+)\nrename B\n\n## mod.lua:3 ( )\nwhat is c??\n", false })
  local _, count = text[1]:gsub(vim.pesc(QUESTIONS), "")
  eq(count, 1)
  wait_closed()
  eq(e.prompts(child), {})
end

-- Criterion 4 --------------------------------------------------------------------------------

main["an empty q approves; Q and :tabclose answer that the user closed the review"] = function()
  connect()
  request(1)
  wait_review()
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
  wait_closed()

  request(2)
  wait_review()
  e.type(child, "Q")
  eq(answer(2), { CLOSED, false })
  wait_closed()

  request(3)
  wait_review()
  e.cmd(child, "tabclose")
  eq(answer(3), { CLOSED, false })
  eq(e.prompts(child), {})
end

-- Criterion 5 --------------------------------------------------------------------------------

main["a second call while the agent waits is an error; the first one still waits"] = function()
  connect()
  request(1)
  wait_review()
  request(2)
  local second = answer(2)
  eq(second[2], true)
  eq(second[1]:find("a review is already open for this session", 1, true) ~= nil, true)
  eq(#child.api.nvim_list_tabpages(), 2)
  eq(bridge:response(1), nil)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 2 --------------------------------------------------------------------------------

main["a cancelled call leaves the review open, and q sends the annotations as a prompt"] = function()
  connect()
  request(1)
  wait_review()
  show("mod.lua")
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "user interrupted" })
  eq(wait_note("the agent stopped waiting"), vim.log.levels.WARN)
  eq(where() ~= nil, true)
  annotate(2, "why B?")
  e.type(child, ",q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## mod.lua:2 (+)\nwhy B?\n" })
  wait_closed()
  -- A cancelled call gets no response.
  eq(bridge:response(1), nil)
  -- The agent may ask again.
  request(2)
  wait_review()
  e.type(child, "q")
  eq(answer(2), { APPROVED, false })
end

-- #218 ---------------------------------------------------------------------------------------

main["an editor blocked past the RPC deadline (a :! command) keeps the waiting call"] = function()
  local deadline_ms = 500
  connect({ DUET_RPC_TIMEOUT_MS = tostring(deadline_ms) })
  request(1)
  wait_review()
  show("mod.lua")
  -- A :! command blocks the editor's main loop until it ends: this one ends once the file
  -- `go` exists. (A headless child has no UI, so no hit-enter prompt, and input() and
  -- getchar() still answer RPC calls there.)
  local go = child.home .. "/go"
  child.api.nvim_input((":!until [ -e '%s' ]; do sleep 0.05; done<CR>"):format(go))
  -- Blocked until a poll of the bridge timed out, read from its log (the child cannot answer).
  local log_file = child.log_dir .. "/duet.log"
  local timed_out = h.wait(function()
    local file = io.open(log_file, "rb")
    if not file then
      return false
    end
    local text = file:read("*a")
    file:close()
    return text:find("rpc: poll: the editor is not responding", 1, true) ~= nil
  end, deadline_ms + 3000)
  assert(io.open(go, "w")):close()
  eq(timed_out, true)
  eq(
    h.wait(function()
      return child.api.nvim_get_mode().mode == "n"
    end),
    true
  )
  -- The call still waits; the review answers it.
  eq(bridge:response(1), nil)
  annotate(2, "why B?")
  e.type(child, ",q")
  eq(answer(1), { "## mod.lua:2 (+)\nwhy B?\n", false })
  wait_closed()
  eq(e.prompts(child), {})
end

main["a new call closes the review answered by O; its annotations show in the new one"] = function()
  connect()
  request(1)
  wait_review()
  show("mod.lua")
  annotate(2, "why B?")
  e.type(child, ",O")
  eq(answer(1), { "## mod.lua:2 (+)\nwhy B?\n", false })
  -- The user goes on annotating; the agent, fixing the first one, asks again.
  annotate(4, "and d?")
  child.lua("_G.earlier = require('duet.review.ui').current()")
  request(2)
  if
    not h.wait(function()
      return child.lua_get("_G.earlier.closed and require('duet.review.ui').current() ~= nil")
    end, e.TIMEOUT)
  then
    error(("the earlier review is still open: %d tabs"):format(#child.api.nvim_list_tabpages()))
  end
  wait_review()
  eq(#child.api.nvim_list_tabpages(), 2)
  eq(child.lua_get("require('duet.review.ui').current().store:count()"), 1)
  eq(where()[2], "panel")
  e.type(child, "q")
  eq(answer(2), { "## mod.lua:4 ( )\nand d?\n", false })
  eq(e.prompts(child), {})
end

main["a call from a session duet does not know is an error, nothing opens"] = function()
  e.open_claude(child)
  bridge = e.start_bridge(child, { session = "not-a-session" })
  bridge:initialize()
  request(1)
  eq(answer(1), { "request_review: the agent's session is unknown to duet", true })
  eq(#child.api.nvim_list_tabpages(), 1)
end

main["O without annotations sends nothing and the agent keeps waiting"] = function()
  connect()
  request(1)
  wait_review()
  e.type(child, "O")
  wait_note("no annotations, nothing sent")
  eq(bridge:response(1), nil)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

main["after a cancel, q sends only to the agent that asked: a restarted one gets nothing"] = function()
  connect()
  local asked = e.session(child).id
  request(1)
  wait_review()
  bridge:notify("notifications/cancelled", { requestId = 1 })
  wait_note("the agent stopped waiting")
  -- The user restarts the agent from the project's first tab; the new one never saw the call.
  e.cmd(child, "tabfirst")
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  eq(e.session(child).id ~= asked, true)
  e.normal_mode(child)
  e.cmd(child, "tablast")
  wait_review()
  show("mod.lua")
  annotate(2, "why B?")
  e.type(child, ",q")
  wait_note("the agent that asked for this review is gone; the annotations are kept")
  eq(e.prompts(child), {})
end

main["O answers the call with the annotations so far; q then sends the rest as a prompt"] = function()
  connect()
  request(1)
  wait_review()
  show("mod.lua")
  annotate(2, "why B?")
  e.type(child, ",O")
  eq(answer(1), { "## mod.lua:2 (+)\nwhy B?\n", false })
  wait_note("q now sends further annotations as a prompt")
  eq(where() ~= nil, true)
  annotate(4, "and d?")
  e.type(child, ",q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## mod.lua:4 ( )\nand d?\n" })
  wait_closed()
end

-- Criteria 8 and 9 ---------------------------------------------------------------------------

main["the review prompt and the system prompt describe the loop"] = function()
  connect()
  local info = e.wait_for_info(child)
  local at = vim.fn.index(info.args, "--append-system-prompt") + 1
  local prompt = info.args[at + 1]
  eq(prompt:find("call `request_review`", 1, true) ~= nil, true)
  eq(prompt:find("## path:43 (+)", 1, true) ~= nil, true)
  eq(prompt:find(APPROVED, 1, true) ~= nil, true)
  -- Questions are answered with `show` (issue #25).
  eq(prompt:find("When a review's annotations include questions", 1, true) ~= nil, true)
  eq(prompt:find("answer the questions with `show`", 1, true) ~= nil, true)

  -- Claude Code has explain as a skill, so its listing has review only (#441).
  bridge:request(1, "prompts/list")
  eq(
    vim.tbl_map(function(p)
      return p.name
    end, bridge:wait_response(1).result.prompts),
    { "review" }
  )
  bridge:request(2, "prompts/get", { name = "review" })
  eq(bridge:wait_response(2).result.messages, {
    {
      role = "user",
      content = {
        type = "text",
        text = "Call request_review for the current changes, apply every annotation, then call it again until "
          .. "there are none. If the user closes the review without comments, stop and ask them how to go on.",
      },
    },
  })
end

-- #220: the reopen hint, one review per annotation store, the key guard -----------------------

---The number of tabs.
---@return integer
local function tabs()
  return #child.api.nvim_list_tabpages()
end

main["the hint of a review whose send failed reopens the same scope with its annotations"] = function()
  -- A feature branch with a commit of its own: `:Duet review` alone would ask for the scope.
  h.git(child.project, "checkout", "-q", "-b", "feature")
  e.write_file(child, "other.txt", { "other" })
  h.git(child.project, "add", "other.txt")
  h.git(child.project, "commit", "-q", "-m", "other")
  connect()
  request(1)
  wait_review()
  bridge:notify("notifications/cancelled", { requestId = 1 })
  wait_note("the agent stopped waiting")
  e.cmd(child, "tabfirst")
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  e.normal_mode(child)
  e.cmd(child, "tablast")
  wait_review()
  show("mod.lua")
  annotate(2, "why B?")
  e.type(child, ",q")
  wait_note("the annotations are kept: open it again with :Duet review --untracked --worktree")
  wait_closed()
  e.cmd(child, "Duet review --untracked --worktree")
  -- The store holds the annotation kept: the default vim.ui.select asks to resume it.
  e.wait_for_screen(child, "Resume 1 annotation")
  e.type(child, "1<CR>")
  wait_review()
  eq(panel()[1], "uncommitted changes")
  eq(child.lua_get("require('duet.review.ui').current().store:count()"), 1)
  eq(table.concat(e.screen_lines(child), "\n"):find("Review what?", 1, true), nil)
end

main["while the agent waits, :Duet review of the same changes does not open"] = function()
  connect()
  request(1)
  wait_review()
  e.cmd(child, "Duet review --untracked --worktree")
  wait_note("review: an agent waits for a review of the same changes or document in tab 2: finish it first")
  eq(tabs(), 2)
  -- The smart default picks the same uncommitted changes.
  local function refusals()
    local n = 0
    for _, note in ipairs(e.notes(child)) do
      n = n + (note.msg:find("an agent waits for a review of the same changes", 1, true) and 1 or 0)
    end
    return n
  end
  e.cmd(child, "Duet review --untracked")
  h.wait(function()
    return refusals() == 2
  end, e.TIMEOUT)
  eq(refusals(), 2)
  eq(tabs(), 2)
  eq(bridge:response(1), nil)
  -- Another scope opens.
  e.cmd(child, "Duet review --worktree")
  h.wait(function()
    return tabs() == 3
  end, e.TIMEOUT)
  eq(tabs(), 3)
  e.cmd(child, "tabclose")
  -- Once the agent stops waiting, the same changes open again: the views share the store.
  bridge:notify("notifications/cancelled", { requestId = 1 })
  wait_note("the agent stopped waiting")
  e.cmd(child, "Duet review --untracked --worktree")
  h.wait(function()
    return tabs() == 3
  end, e.TIMEOUT)
  eq(tabs(), 3)
end

main["another agent's request_review of the same changes is an error while one waits"] = function()
  connect()
  request(1)
  wait_review()
  -- A second agent in the same project, with its own bridge.
  e.cmd(child, "tabfirst")
  child.lua(
    [[
    local script = ...
    h.fake_agent({ name = "other", cmd = { vim.v.progpath, "--clean", "-l", script } })
  ]],
    { e.FAKE_AGENT }
  )
  e.cmd(child, "Duet open other")
  local other = child.lua([[
    for _, s in ipairs(require("duet.terminal").list()) do
      if s.agent.name == "other" then
        return s.id
      end
    end
  ]])
  local other_bridge = e.start_bridge(child, { session = other })
  other_bridge:initialize()
  other_bridge:request(1, "tools/call", { name = "request_review", arguments = vim.empty_dict() })
  local response = other_bridge:wait_response(1)
  eq({ response.result.content[1].text, response.result.isError }, {
    "request_review: the user is reviewing the same changes or document for another agent; ask them to finish that review, then call again",
    true,
  })
  -- The user learns why, with the tab.
  wait_note(
    "review: the agent's review could not open: an agent waits for a review of the same changes or document in tab 2"
  )
  other_bridge:assert_clean()
  eq(tabs(), 2)
  -- The first agent still waits.
  eq(bridge:response(1), nil)
  e.normal_mode(child)
  e.cmd(child, "tablast")
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

main["request_review of changes already open for review is an error"] = function()
  connect()
  e.normal_mode(child)
  e.cmd(child, "Duet review --untracked --worktree")
  wait_review()
  request(1)
  eq(answer(1), {
    "request_review: the user has another review of the same changes or document open; ask them to close it, then call again",
    true,
  })
  wait_note(
    "review: the agent's review could not open: the same changes or document are open for review in tab 2: close it first"
  )
  eq(tabs(), 2)
  -- Another scope opens.
  request(2, { untracked = false })
  h.wait(function()
    return tabs() == 3
  end, e.TIMEOUT)
  eq(tabs(), 3)
  wait_review()
  e.type(child, "q")
  eq(answer(2), { APPROVED, false })
end

main["a refused request_review leaves the earlier review open and the terminal in Terminal mode"] = function()
  connect()
  request(1)
  wait_review()
  bridge:notify("notifications/cancelled", { requestId = 1 })
  wait_note("the agent stopped waiting")
  -- The earlier review, which the agent no longer waits for, and another of the same changes.
  e.cmd(child, "Duet review --untracked --worktree")
  h.wait(function()
    return tabs() == 3
  end, e.TIMEOUT)
  eq(tabs(), 3)
  e.cmd(child, "tabfirst")
  e.type(child, "i")
  e.wait_for_mode(child, "t")
  request(2)
  eq(answer(2), {
    "request_review: the user has another review of the same changes or document open; ask them to close it, then call again",
    true,
  })
  -- Nothing changed: both reviews are open, the earlier one still sends a prompt, and the user
  -- still types in the terminal.
  eq(tabs(), 3)
  eq(e.mode(child), "t")
  eq(child.lua_get("require('duet.review.waiting').state()"), {
    pending = {},
    prompting = { e.session(child).id },
  })
end

local guarded = new_set({ review = { key_guard_ms = 60000 } })
T["review.key_guard_ms"] = guarded

guarded["key_guard_ms: keys typed right after the review took the focus from the terminal are ignored"] = function()
  connect()
  request(1)
  wait_review()
  local wins = #child.api.nvim_tabpage_list_wins(0)
  -- `q`, the view's own `a`, and keys the view does not map: one notice for them all.
  e.type(child, "q")
  e.type(child, "a")
  e.type(child, "<C-w>o")
  e.type(child, "x")
  wait_note("review: keys ignored for a moment: the review opened while you were typing")
  eq(#vim.tbl_filter(function(note)
    return note.msg:find("keys ignored", 1, true) ~= nil
  end, e.notes(child)), 1)
  eq(where()[2], "panel")
  eq(#child.api.nvim_tabpage_list_wins(0), wins)
  eq(bridge:response(1), nil)
  e.cmd(child, "tabclose")
  eq(answer(1), { CLOSED, false })
end

guarded["key_guard_ms: a review opened from Normal mode has no guard"] = function()
  connect()
  e.normal_mode(child)
  request(1)
  wait_review()
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
end

-- Criterion 6, from a floating terminal ------------------------------------------------------

local float = new_set(vim.tbl_extend("force", NO_GUARD, { terminal = { layout = "float" } }))
T["float layout"] = float

float["the review opens in its own tab from the floating terminal, in Normal mode"] = function()
  connect()
  eq(#e.layout(child).floats, 1)
  request(1, { description = "Renamed b." })
  wait_review()
  eq(e.mode(child), "n")
  eq(#child.api.nvim_list_tabpages(), 2)
  eq(e.layout(child).floats, {})
  eq(panel()[2], "Renamed b.")
  e.type(child, "Q")
  eq(answer(1), { CLOSED, false })
end

return T
