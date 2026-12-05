-- Acceptance tests of `:Duet review` (issue #20), the way a user reviews a change and sends
-- the annotations to the agent: `:Duet review` in a git project, the review's keys (`a` and
-- the annotation's input, then `q`, `Q` or `O`), and the prompt the agent takes in. The agent
-- is the Claude-like fake, which records each prompt it takes in as a whole (`e.prompts`).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."

-- The project, on main: commit 1 has mod.lua (a b c d e g) and work.lua (x y z); commit 2
-- (HEAD) changes b to B and adds f in mod.lua and adds add.txt. The worktree is clean.
local function project(child)
  h.git_repo({
    {
      files = { ["mod.lua"] = { "a", "b", "c", "d", "e", "g" }, ["work.lua"] = { "x", "y", "z" } },
      message = "initial",
    },
    { files = { ["mod.lua"] = { "a", "B", "c", "d", "e", "f", "g" }, ["add.txt"] = { "new" } }, message = "change" },
  }, { root = child.project })
end

-- The child of the case running: each set's hook sets it.
local child

---Make a set whose cases start in the project, with `config` given to setup() and
---`agent_env` to the agent.
---@param config? table
---@param agent_env? table<string, string>
---@return table set
local function new_set(config, agent_env)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = config,
    agent_env = agent_env,
    hooks = {
      pre_case = function()
        child = own
        project(own)
      end,
    },
  })
  return set
end

local T = MiniTest.new_set()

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

---Wait until a review shows a file.
local function wait_review()
  if not h.wait(function()
    local w = where()
    return w ~= nil and w[1] ~= vim.NIL
  end, e.TIMEOUT) then
    error("no review shows a file", 2)
  end
end

---`:Duet review <args>` and show `path` in the new window. With `resume`, the review's store
---holds that many saved annotations: answer the question that comes first with Resume.
---@param args string
---@param path string
---@param resume? integer
local function open(args, path, resume)
  e.cmd(child, "Duet review " .. args)
  if resume then
    -- The default vim.ui.select asks with a numbered list.
    e.wait_for_screen(child, ("Resume %d annotation"):format(resume))
    e.type(child, "1<CR>")
  end
  wait_review()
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

---Annotate line `line` of the window with the cursor: `a`, the text, <C-s>.
---@param line integer
---@param text string
local function annotate(line, text)
  e.type(child, line .. "G", "a", text, "<C-s>")
end

---The annotations of the current review's store: `{ file, side, start, text }`.
---@return table[]
local function annotations()
  return child.lua([[
    return vim.tbl_map(function(a)
      return { a.file, a.side or "file", a.start_line or false, a.text }
    end, require("duet.review.ui").current().store:list())
  ]])
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local win = require("duet.review.ui").current():panel_window()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  ]])
end

---Whether a notification has `msg` in it.
---@param msg string
---@return boolean
local function notified(msg)
  for _, note in ipairs(e.notes(child)) do
    if note.msg:find(msg, 1, true) then
      return true
    end
  end
  return false
end

---Wait until the review of the current tab is gone.
local function wait_closed()
  if not h.wait(function()
    return where() == nil
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

-- The two annotations of mod.lua the cases add, in revdiff's format.
local TWO = "## mod.lua:2 (+)\nrename B\n\n## mod.lua:6 (+)\nwhy f?\n"

local main = new_set()
T["review"] = main

-- Criteria 1 and 5 -----------------------------------------------------------------------

main["q sends the header and the annotations in revdiff format, starting the agent, and closes"] = function()
  eq(e.session(child), nil)
  open("HEAD~1 HEAD", "mod.lua")
  annotate(6, "why f?")
  annotate(2, "rename B")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TWO })
  wait_closed()
  eq(#child.api.nvim_list_tabpages(), 1)
  -- The agent started after the review closed: its terminal is in the tab the user is back in.
  eq(e.session(child).visible, true)
  -- Sent: the next review of the same diff starts without them.
  open("HEAD~1 HEAD", "mod.lua")
  eq(annotations(), {})
end

-- #207: q closes the review's tab, which makes the running agent redraw, then sends.
main["q with the agent already running delivers the annotations once it has redrawn"] = function()
  e.open_claude(child)
  e.cmd(child, "wincmd p")
  open("HEAD~1 HEAD", "mod.lua")
  annotate(6, "why f?")
  annotate(2, "rename B")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TWO })
  wait_closed()
  eq(
    vim.tbl_filter(function(note)
      return note.level >= vim.log.levels.WARN
    end, e.notes(child)),
    {}
  )
end

-- Criterion 2 ------------------------------------------------------------------------------

main["Q with annotations asks: Keep reviewing keeps them, Discard closes and sends nothing"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B")
  -- The default vim.ui.select asks with a numbered list.
  e.type(child, "Q")
  e.wait_for_screen(child, "Discard 1 annotation?")
  e.type(child, "2<CR>")
  eq(where() ~= nil, true)
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" } })
  e.type(child, "Q")
  e.wait_for_screen(child, "Discard 1 annotation?")
  e.type(child, "1<CR>")
  wait_closed()
  eq(e.session(child), nil)
  open("HEAD~1 HEAD", "mod.lua")
  eq(annotations(), {})
end

main["O sends the annotations now, keeps the review open and clears them"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B")
  annotate(6, "why f?")
  -- The tab's windows that are not floats (a hidden start keeps the terminal in a hidden float).
  local function splits()
    return child.lua([[
      return #vim.tbl_filter(function(w)
        return vim.api.nvim_win_get_config(w).relative == ""
      end, vim.api.nvim_tabpage_list_wins(0))
    ]])
  end
  local wins = splits()
  eq(panel()[4], ">  M +2 -1 mod.lua  [2]")
  e.type(child, "O")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TWO })
  eq(where(), { "mod.lua", "new" })
  -- The agent started hidden: the review's tab is not split.
  eq(splits(), wins)
  eq(e.session(child).visible, false)
  eq(
    h.wait(function()
      return notified("review: sent 2 annotations to the agent")
    end),
    true
  )
  eq(annotations(), {})
  eq(panel()[4], ">  M +2 -1 mod.lua")
  -- Only what is new goes next time; with nothing new, nothing is sent.
  annotate(7, "and g")
  e.type(child, "O")
  eq(e.wait_for_prompts(child, 2)[2], HEADER .. "\n\n## mod.lua:7 ( )\nand g\n")
  e.type(child, "O")
  eq(
    h.wait(function()
      return notified("review: no annotations, nothing sent")
    end),
    true
  )
  eq(#e.prompts(child), 2)
  eq(where(), { "mod.lua", "new" })
end

-- Inferred criteria ------------------------------------------------------------------------

main["q without annotations sends nothing, says so and closes"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "q")
  wait_closed()
  eq(notified("review: no annotations, nothing sent"), true)
  eq(e.session(child), nil)
  eq(e.prompts(child), {})
end

main[":Duet diff keeps q as close: nothing is sent and the annotations stay"] = function()
  e.cmd(child, "Duet diff HEAD~1 HEAD")
  wait_review()
  e.search(child, "mod.lua")
  e.type(child, "<CR>")
  h.wait(function()
    local w = where()
    return w ~= nil and w[1] == "mod.lua" and w[2] == "new"
  end)
  annotate(2, "rename B")
  e.type(child, "q")
  wait_closed()
  eq(e.session(child), nil)
  open("HEAD~1 HEAD", "mod.lua", 1)
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" } })
end

main["on the file's own buffer, <LocalLeader>q submits and q stays Vim's"] = function()
  e.cmd(child, "let maplocalleader = ','")
  e.write_file(child, "mod.lua", { "a", "B", "c", "d", "e", "f", "g", "h" })
  open("", "mod.lua")
  eq(child.lua("return vim.api.nvim_buf_get_name(0)"), child.project .. "/mod.lua")
  e.type(child, "8G", ",a", "why h?", "<C-s>")
  -- <LocalLeader>O sends and keeps the review open, as O does.
  e.type(child, ",O")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## mod.lua:8 (+)\nwhy h?\n" })
  eq(where(), { "mod.lua", "new" })
  e.type(child, "8G", ",a", "again", "<C-s>", ",q")
  eq(e.wait_for_prompts(child, 2)[2], HEADER .. "\n\n## mod.lua:8 (+)\nagain\n")
  wait_closed()
end

main["? lists q, Q and O in a review"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "?")
  eq(notified("  q              submit the annotations and close the review\n"), true)
  eq(notified("  Q              discard the annotations and close the review\n"), true)
  eq(notified("  O              submit the annotations now and keep reviewing\n"), true)
  eq(notified("  q              close the review"), false)
end

-- Criterion 3, through the command: the smart default --------------------------------------

main["on main and clean, :Duet review shows the last commit"] = function()
  e.cmd(child, "Duet review")
  wait_review()
  h.wait(function()
    return vim.startswith(panel()[1], "HEAD~1..HEAD")
  end)
  eq(panel()[1], "HEAD~1..HEAD (1 commit)")
end

-- Issue #208: the last commit's review is keyed by its commits, not by `HEAD~1 HEAD`.
main["on main, a review of the last commit does not show the annotations left on the commit before"] = function()
  open("", "mod.lua")
  annotate(2, "left over")
  eq(annotations(), { { "mod.lua", "+", 2, "left over" } })
  e.cmd(child, "tabclose")
  eq(where(), nil)
  e.write_file(child, "mod.lua", { "a", "B", "C", "d", "e", "f", "g" })
  h.commit(child.project, "next")
  e.cmd(child, "Duet review")
  wait_review()
  eq(where()[1], "mod.lua")
  eq(annotations(), {})
  e.cmd(child, "tabclose")
  -- Back on the commit annotated, its review shows them again.
  open("HEAD~2 HEAD~1", "mod.lua", 1)
  eq(annotations(), { { "mod.lua", "+", 2, "left over" } })
end

main["a review of main...HEAD keeps its annotations after another commit on the branch"] = function()
  h.git(child.project, "checkout", "-q", "-b", "feature")
  e.write_file(child, "work.lua", { "x", "Y", "z" })
  h.commit(child.project, "feature")
  open("main...HEAD", "work.lua")
  annotate(2, "kept")
  e.cmd(child, "tabclose")
  eq(where(), nil)
  e.write_file(child, "mod.lua", { "a", "B", "C", "d", "e", "f", "g" })
  h.commit(child.project, "more")
  open("main...HEAD", "work.lua", 1)
  eq(annotations(), { { "work.lua", "+", 2, "kept" } })
end

main["on a feature branch with uncommitted changes, :Duet review asks for the scope"] = function()
  h.git(child.project, "checkout", "-q", "-b", "feature")
  e.write_file(child, "work.lua", { "x", "Y", "z" })
  h.commit(child.project, "feature")
  e.write_file(child, "mod.lua", { "a", "B", "c" })
  e.cmd(child, "Duet review")
  e.wait_for_screen(child, "Review what?")
  e.wait_for_screen(child, "2: Branch vs main")
  e.type(child, "2<CR>")
  wait_review()
  h.wait(function()
    return vim.startswith(panel()[1], "main...HEAD")
  end)
  eq(panel()[1], "main...HEAD (1 commit)")
  eq(where()[1], "work.lua")
end

main["on a feature branch with uncommitted changes, :Duet review --worktree reviews them without asking"] = function()
  h.git(child.project, "checkout", "-q", "-b", "feature")
  e.write_file(child, "work.lua", { "x", "Y", "z" })
  h.commit(child.project, "feature")
  e.write_file(child, "mod.lua", { "a", "B", "c" })
  e.cmd(child, "Duet review --worktree")
  wait_review()
  eq(panel()[1], "uncommitted changes")
  eq(where()[1], "mod.lua")
  eq(table.concat(e.screen_lines(child), "\n"):find("Review what?", 1, true), nil)
end

main["--worktree with a ref or --staged is an error, nothing opens"] = function()
  for _, args in ipairs({ "main --worktree", "--worktree --staged" }) do
    e.cmd(child, "Duet review " .. args)
  end
  eq(
    vim.tbl_map(function(note)
      return note.msg
    end, e.notes(child)),
    { "[duet] review: --worktree takes no refs or --staged", "[duet] review: --worktree takes no refs or --staged" }
  )
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- #382: files the saved annotations are on that the review does not list -------------------

main["a reverted file annotated is listed as context; annotations that cannot be shown are counted and kept"] = function()
  e.write_file(child, "mod.lua", { "a", "B", "c", "d", "e", "f", "g", "h" })
  e.write_file(child, "work.lua", { "x", "Y", "z" })
  e.write_file(child, "new.lua", { "n" })
  -- The new side is the file's own buffer: the annotation keys follow <LocalLeader>.
  e.cmd(child, "let maplocalleader = ','")
  open("--worktree --untracked", "work.lua")
  e.type(child, "2G", ",a", "why Y?", "<C-s>")
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().old)")
  annotate(2, "old y")
  e.cmd(child, "wincmd t")
  e.search(child, "new.lua")
  e.type(child, "<CR>")
  h.wait(function()
    local w = where()
    return w ~= nil and w[1] == "new.lua" and w[2] == "new"
  end, e.TIMEOUT)
  e.type(child, "1G", ",a", "gone soon", "<C-s>")
  e.cmd(child, "tabclose")
  -- work.lua is reverted, new.lua removed: neither is a change any more.
  h.git(child.project, "checkout", "--", "work.lua")
  vim.fn.delete(child.project .. "/new.lua")

  e.cmd(child, "Duet review --worktree --untracked")
  e.wait_for_screen(child, "Resume 3 annotations")
  e.type(child, "1<CR>")
  wait_review()
  eq(
    child.lua([[
      return vim.tbl_map(function(file)
        return file.path .. (file.context and " [context]" or "")
      end, require("duet.review.ui").current().files)
    ]]),
    { "mod.lua", "work.lua [context]" }
  )
  eq(notified("review: 2 annotations cannot be shown here; @ lists them and says why, q hands them over"), true)
  -- ]a goes to the one that can be shown, and stays there.
  e.type(child, "]a")
  local function at_work()
    return h.wait(function()
      return vim.deep_equal(where(), { "work.lua", "new" })
        and child.lua("return vim.api.nvim_win_get_cursor(0)[1]") == 2
    end, e.TIMEOUT)
  end
  eq(at_work(), true)
  e.type(child, "]a")
  eq(at_work(), true)
  -- @ says why it cannot go to the file gone, nor to the old side of the context file.
  e.type(child, "@")
  e.wait_for_screen(child, "1: new.lua:1 (+) gone soon")
  e.type(child, "1<CR>")
  e.type(child, "@")
  e.wait_for_screen(child, "2: work.lua:2 (-) old y")
  e.type(child, "2<CR>")
  h.wait(function()
    return notified("work.lua:2 (-) is on the old side of a file shown for context only")
  end, e.TIMEOUT)
  eq(notified("review: new.lua no longer exists (worktree): its annotation cannot be shown"), true)
  eq(notified("review: work.lua:2 (-) is on the old side of a file shown for context only"), true)
  -- q hands all three over.
  e.type(child, "q")
  local prompt = e.wait_for_prompts(child, 1)[1]
  for _, part in ipairs({ "## new.lua:1 (+)\ngone soon\n", "## work.lua:2 (-)\nold y\n", "## work.lua:2 (+)\nwhy Y?\n" }) do
    eq({ part, prompt:find(part, 1, true) ~= nil }, { part, true })
  end
  wait_closed()
end

-- The header -------------------------------------------------------------------------------

local custom = new_set({ review = { header = "" } })
T["review.header"] = custom

custom["review.header = '' sends the annotations only"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { "## mod.lua:2 (+)\nrename B\n" })
end

-- Questions (issue #25) -------------------------------------------------------------------

local QUESTIONS = "Some annotations below are questions, not change requests. First answer every question: call "
  .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
  .. "(file:line, or the file). Then apply the change requests."

local questions = new_set()
T["questions"] = questions

questions["a mixed batch: the instructions once, after the header, the annotations unchanged"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B")
  annotate(3, "why this??")
  annotate(6, "Explain f")
  e.type(child, "q")
  local body = "## mod.lua:2 (+)\nrename B\n\n## mod.lua:3 ( )\nwhy this??\n\n## mod.lua:6 (+)\nExplain f\n"
  local prompt = e.wait_for_prompts(child, 1)[1]
  eq(prompt, HEADER .. "\n\n" .. QUESTIONS .. "\n\n" .. body)
  local _, count = prompt:gsub(vim.pesc(QUESTIONS), "")
  eq(count, 1)
end

local no_instructions = new_set({ review = { questions = { instructions = "" } } })
T["review.questions.instructions"] = no_instructions

no_instructions["'' sends questions as the other annotations"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "why B??")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## mod.lua:2 (+)\nwhy B??\n" })
end

local own_rules = new_set({
  review = { questions = { contains = { "!?" }, starts_with = { "why" }, instructions = "Answer first." } },
})
T["review.questions rules"] = own_rules

own_rules["the rules and instructions are the options'"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B??")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## mod.lua:2 (+)\nrename B??\n" })
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "Why B")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 2)[2], HEADER .. "\n\nAnswer first.\n\n## mod.lua:2 (+)\nWhy B\n")
end

-- An agent without MCP has no `show`: no instructions to answer with it.
local no_mcp, no_mcp_child
no_mcp, no_mcp_child = e.new_set({
  hooks = {
    pre_case = function()
      child = no_mcp_child
      project(no_mcp_child)
    end,
  },
})
T["questions to an agent without MCP"] = no_mcp

no_mcp["an agent without MCP gets the annotations without the instructions"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "why B??")
  e.type(child, "q")
  e.wait_for_event(child, "submit")
  local record = e.record(child)
  eq(record:find("why B??", 1, true) ~= nil, true)
  eq(record:find(HEADER, 1, true) ~= nil, true)
  eq(record:find("are questions", 1, true), nil)
end

-- #219: a send left pasted but not submitted -----------------------------------------------

-- The agent asks a permission question as the review's prompt is pasted, before its input box
-- shows it: duet can't tell the text is in the box, behind the question.
local asking = new_set(nil, { FAKE_AGENT_ASK_ON_PASTE = "rename B" })
T["a question while the review is pasted"] = asking

asking["q puts the annotations back when the box never showed them"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  annotate(2, "rename B")
  e.type(child, "q")
  wait_closed()
  e.wait_for_event(child, "dialog")
  eq(
    h.wait(function()
      return notified(
        "review: sending the annotations failed: send: claude is asking something:"
          .. " the text was pasted but not submitted;"
      )
    end, e.TIMEOUT),
    true
  )
  eq(notified("in its input box"), false)
  eq(e.prompts(child), {})
  -- Put back: the next review of the same diff shows them.
  open("HEAD~1 HEAD", "mod.lua", 1)
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" } })
end

-- #305: --annotations=<file> ----------------------------------------------------------------

-- A revdiff file with the two annotations of mod.lua, in the project.
local function notes_file()
  e.write_file(child, "notes.md", vim.split(TWO, "\n", { plain = true }))
end

---Leave `text` on line 2 of mod.lua in the store of `HEAD~1 HEAD`, through :Duet diff.
---@param text string
local function saved(text)
  e.cmd(child, "Duet diff HEAD~1 HEAD")
  wait_review()
  e.search(child, "mod.lua")
  e.type(child, "<CR>")
  h.wait(function()
    local w = where()
    return w ~= nil and w[1] == "mod.lua" and w[2] == "new"
  end)
  annotate(2, text)
  e.type(child, "q")
  wait_closed()
end

main["--annotations=<file> opens the review with the file's annotations, and q sends them"] = function()
  notes_file()
  open("HEAD~1 HEAD --annotations=notes.md", "mod.lua")
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" }, { "mod.lua", "+", 6, "why f?" } })
  eq(panel()[4], ">  M +2 -1 mod.lua  [2]")
  eq(notified("review: added 2 annotations from notes.md"), true)
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TWO })
  wait_closed()
end

main["--annotations <file> after the resume question keeps the saved annotation at its place"] = function()
  notes_file()
  saved("keep me")
  open("HEAD~1 HEAD --annotations notes.md", "mod.lua", 1)
  eq(annotations(), { { "mod.lua", "+", 2, "keep me" }, { "mod.lua", "+", 6, "why f?" } })
  eq(notified("review: added 1 annotation from notes.md; 1 left out: a place taken, or not valid"), true)
end

main["--annotations=<file> with Start fresh clears the saved annotations, not the file's"] = function()
  notes_file()
  saved("drop me")
  e.cmd(child, "Duet review HEAD~1 HEAD --annotations=notes.md")
  e.wait_for_screen(child, "Start fresh")
  e.type(child, "2<CR>")
  wait_review()
  eq(
    h.wait(function()
      return #annotations() == 2
    end),
    true
  )
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" }, { "mod.lua", "+", 6, "why f?" } })
end

main["--annotations: of two records at one place the later is kept; an empty file only warns"] = function()
  e.write_file(child, "dup.md", { "## mod.lua:2 (+)", "first", "", "## mod.lua:2 (+)", "second" })
  open("HEAD~1 HEAD --annotations=dup.md", "mod.lua")
  eq(annotations(), { { "mod.lua", "+", 2, "second" } })
  eq(notified("review: added 1 annotation from dup.md; 1 left out: a place taken, or not valid"), true)
  e.type(child, "Q")
  e.wait_for_screen(child, "Discard 1 annotation?")
  e.type(child, "1<CR>")
  wait_closed()
  e.write_file(child, "empty.md", {})
  open("HEAD~1 HEAD --annotations=empty.md", "mod.lua")
  eq(annotations(), {})
  eq(notified("review: no annotations in empty.md"), true)
end

main["--annotations with a missing or malformed file is an error, and nothing opens"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD --annotations=none.md")
  eq(notified("review: no such file: " .. child.project .. "/none.md"), true)
  e.write_file(child, "bad.md", { "not a header", "## mod.lua:2 (+)", "x" })
  e.cmd(child, "Duet review HEAD~1 HEAD --annotations=bad.md")
  eq(notified("review: " .. child.project .. "/bad.md: format: annotation input has content before any header"), true)
  h.settle(200)
  eq(where(), nil)
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- #316: --annotations=<history file> ------------------------------------------------------------

main["--annotations=<history file> brings back a discarded review, and q sends it"] = function()
  notes_file()
  open("HEAD~1 HEAD --annotations=notes.md", "mod.lua")
  e.type(child, "Q")
  e.wait_for_screen(child, "Discard 2 annotations?")
  e.type(child, "1<CR>")
  wait_closed()
  -- The discard is in the history, under its directory.
  local path = child.lua(
    [[
    local entries = require("duet.history").list(...)
    return #entries == 1 and entries[1].outcome == "discard" and entries[1].path or vim.NIL
  ]],
    { child.project }
  )
  eq(type(path), "string")
  open("HEAD~1 HEAD --annotations=" .. path, "mod.lua")
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" }, { "mod.lua", "+", 6, "why f?" } })
  eq(notified("review: added 2 annotations from " .. path), true)
  -- Saved for this review's scope: no warning, once the review has its title.
  child.lua([[
    _G.described = nil
    require("duet.review.ui").current():describe(function(title)
      _G.described = title
    end)
  ]])
  eq(
    h.wait(function()
      return child.lua("return _G.described ~= nil")
    end),
    true
  )
  h.settle(200)
  eq(notified("was saved for"), false)
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TWO })
  wait_closed()
end

main["--annotations=<history file> copied out of the history, of another scope, warns and adds them"] = function()
  local lines = { "---", "scope: some other review", "agent: claude", "outcome: failed", "date: 2026-12-03 10:15:00" }
  vim.list_extend(lines, { "---", "" })
  vim.list_extend(lines, vim.split(TWO, "\n", { plain = true }))
  e.write_file(child, "old.md", lines)
  open("HEAD~1 HEAD --annotations=old.md", "mod.lua")
  eq(annotations(), { { "mod.lua", "+", 2, "rename B" }, { "mod.lua", "+", 6, "why f?" } })
  eq(notified("review: added 2 annotations from old.md"), true)
  eq(
    h.wait(function()
      return notified('review: old.md was saved for "some other review", this review is "')
    end),
    true
  )
  eq(notified("its annotations are added anyway"), true)
end

main["--annotations=<history file>: an empty body only warns, a broken front matter is an error"] = function()
  e.write_file(child, "broken.md", { "---", "scope: x", "", "## mod.lua:2 (+)", "x" })
  e.cmd(child, "Duet review HEAD~1 HEAD --annotations=broken.md")
  eq(notified("review: " .. child.project .. "/broken.md: history: no front matter"), true)
  h.settle(200)
  eq(where(), nil)
  eq(#child.api.nvim_list_tabpages(), 1)
  e.write_file(child, "empty.md", { "---", "scope: x", "---", "" })
  open("HEAD~1 HEAD --annotations=empty.md", "mod.lua")
  eq(annotations(), {})
  eq(notified("review: no annotations in empty.md"), true)
end

return T
