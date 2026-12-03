-- Acceptance tests of the review history and the resume prompt (issue #26): a review handed
-- over with `q`, `O` or `Q` is saved under stdpath("state")/duet/history/<repo>/, old files
-- are pruned, `:Duet history` shows one and `:Duet history resend` sends one again, and
-- `:Duet annotate` / `:Duet review` of a store with saved annotations asks to resume them or
-- start fresh. The agent is the Claude-like fake, which records each prompt it takes in.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local NOTES = { "# Notes", "", "first", "second", "third" }
local TEXT = "## notes.md:3 ( )\nwhy first?\n"

-- The child of the case running: each set's hook sets it.
local child

---Make a set whose cases start in an empty project with notes.md, `config` given to setup().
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
        e.write_file(own, "notes.md", NOTES)
      end,
    },
  })
  return set
end

local T = MiniTest.new_set()

---The open review's annotation count, nil without a review.
---@return integer|nil
local function count()
  local n = child.lua([[
    local view = require("duet.review.ui").current()
    return view and view:status().annotations or vim.NIL
  ]])
  return n ~= vim.NIL and n or nil
end

---Wait until a review is open and shows a file.
local function wait_review()
  if
    not h.wait(function()
      return child.lua_get(
        "(function() local v = require('duet.review.ui').current() return v ~= nil and v.shown ~= nil end)()"
      )
    end, e.TIMEOUT)
  then
    error("no review shows a file", 2)
  end
end

---Wait until no review is open in the current tab.
local function wait_closed()
  if not h.wait(function()
    return count() == nil
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

---Type `keys` (ending with the annotation's text and <C-s>), then wait until it is saved.
---@param ... string
local function annotate(...)
  local before = count() or 0
  e.type(child, ...)
  if not h.wait(function()
    return (count() or 0) > before
  end, e.TIMEOUT) then
    error("the annotation was not saved", 2)
  end
end

---Type `:Duet annotate notes.md` (typed: the resume question waits for keys) and wait for the review.
local function open_notes()
  e.type(child, ":Duet annotate notes.md<CR>")
  wait_review()
end

---The project's history directory.
---@return string
local function repo_dir()
  return child.lua_get("require('duet.history').repo_dir(require('duet.terminal').root())")
end

---The history files of the project, by name: `{ name, content }`.
---@return table[]
local function history()
  return child.lua(
    [[
    local dir = ...
    local out = {}
    for _, path in ipairs(vim.fn.sort(vim.fn.glob(dir .. "/*.md", true, true))) do
      local f = assert(io.open(path, "rb"))
      out[#out + 1] = { vim.fs.basename(path), f:read("*a") }
      f:close()
    end
    return out
  ]],
    { repo_dir() }
  )
end

---Wait until the project has `n` history files; return them.
---@param n integer
---@return table[]
local function wait_history(n)
  local files
  if not h.wait(function()
    files = history()
    return #files == n
  end, e.TIMEOUT) then
    error(("expected %d history files, got %s"):format(n, vim.inspect(files)), 2)
  end
  return files
end

---The front matter of a history file's content and its text: `{ scope, agent, outcome }`, text.
---@param content string
---@return table front
---@return string text
local function split(content)
  local head, text = content:match("^%-%-%-\n(.-\n)%-%-%-\n\n(.*)$")
  assert(head, "no front matter: " .. content)
  local front = {}
  for key, value in head:gmatch("(%w+): ([^\n]*)\n") do
    front[key] = value
  end
  eq(front.date:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$") ~= nil, true)
  return { scope = front.scope, agent = front.agent, outcome = front.outcome }, text
end

---Write a history file `name` in `dir` and set its modification time `days` days back.
---@param dir string
---@param name string
---@param days integer
---@return string path
local function old_file(dir, name, days)
  return child.lua(
    [[
    local dir, name, days = ...
    vim.fn.mkdir(dir, "p")
    local path = dir .. "/" .. name
    vim.fn.writefile({ "---", "scope: old", "agent: none", "outcome: submit", "date: 2020-01-01 00:00:00", "---", "", "x" }, path)
    local t = os.time() - days * 86400
    assert(vim.uv.fs_utime(path, t, t))
    return path
  ]],
    { dir, name, days }
  )
end

---Whether `path` exists in the child.
---@param path string
---@return boolean
local function exists(path)
  return child.lua("return vim.uv.fs_stat(...) ~= nil", { path })
end

local main = new_set()
T["history"] = main

-- Criterion 1 ---------------------------------------------------------------------------------

main["q saves the revdiff text the agent got, after a front matter with scope, agent and outcome"] = function()
  eq(history(), {})
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TEXT })
  local files = wait_history(1)
  eq(files[1][1]:match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-document__notes%.md%.md$") ~= nil, true)
  local front, text = split(files[1][2])
  eq(front, { scope = "document: notes.md", agent = "claude", outcome = "submit" })
  -- Exactly what was handed over: the prompt without the header and its blank line.
  eq(text, e.prompts(child)[1]:sub(#HEADER + 3))
  eq(text, TEXT)
end

-- Outcomes -----------------------------------------------------------------------------------

main["O saves an entry with outcome flush, Q with annotations one with outcome discard"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "O")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TEXT })
  local flushed = wait_history(1)
  eq((split(flushed[1][2])), { scope = "document: notes.md", agent = "claude", outcome = "flush" })
  annotate("4G", "a", "and second?", "<C-s>")
  e.type(child, "Q")
  e.wait_for_screen(child, "Discard 1 annotation?")
  e.type(child, "1<CR>")
  wait_closed()
  local files = wait_history(2)
  local outcomes, texts = {}, {}
  for _, file in ipairs(files) do
    local front, text = split(file[2])
    outcomes[#outcomes + 1] = front.outcome
    texts[front.outcome] = text
  end
  table.sort(outcomes)
  eq(outcomes, { "discard", "flush" })
  eq(texts.discard, "## notes.md:4 ( )\nand second?\n")
  -- Discarded: nothing more reached the agent.
  eq(#e.prompts(child), 1)
end

main["q without annotations saves nothing"] = function()
  open_notes()
  e.type(child, "q")
  wait_closed()
  h.settle(200)
  eq(history(), {})
end

-- Criterion 2 ---------------------------------------------------------------------------------

main["a saved review prunes files older than history.keep_days and keeps newer ones"] = function()
  local dir = repo_dir()
  local other = vim.fs.joinpath(vim.fs.dirname(dir), "other-00000000")
  local old = old_file(dir, "20200101-000000-old.md", 31)
  local recent = old_file(dir, "20200101-000001-recent.md", 29)
  local gone = old_file(other, "20200101-000000-gone.md", 40)
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  e.wait_for_prompts(child, 1)
  wait_history(2)
  eq({ exists(old), exists(recent), exists(gone), exists(other) }, { false, true, false, false })
end

main[":Duet history prunes too"] = function()
  local old = old_file(repo_dir(), "20200101-000000-old.md", 40)
  local recent = old_file(repo_dir(), "20200101-000001-recent.md", 1)
  e.type(child, ":Duet history<CR>")
  e.wait_for_screen(child, "Review history")
  e.type(child, "<Esc>")
  eq({ exists(old), exists(recent) }, { false, true })
end

-- Criterion 3 ---------------------------------------------------------------------------------

main[":Duet annotate with saved annotations asks: Resume keeps them, Start fresh clears them"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  -- Closed without q: the annotation stays in the review's store.
  e.cmd(child, "tabclose")
  wait_closed()
  -- The default vim.ui.select asks with a numbered list.
  e.type(child, ":Duet annotate notes.md<CR>")
  e.wait_for_screen(child, "Resume 1 annotation")
  e.type(child, "1<CR>")
  wait_review()
  eq(count(), 1)
  e.cmd(child, "tabclose")
  wait_closed()
  e.type(child, ":Duet annotate notes.md<CR>")
  eq(history(), {})
  e.wait_for_screen(child, "Start fresh")
  e.type(child, "2<CR>")
  wait_review()
  eq(count(), 0)
  -- The annotations started over are saved in the history, as discarded.
  local files = wait_history(1)
  eq(files[1][2]:find("\noutcome: discard\n", 1, true) ~= nil, true)
  eq(vim.endswith(files[1][2], "\n\n" .. TEXT), true)
  e.cmd(child, "tabclose")
  wait_closed()
  -- Nothing saved: it opens without asking.
  e.cmd(child, "Duet annotate notes.md")
  wait_review()
  eq(count(), 0)
  eq(e.screen_lines(child)[1]:find("Resume", 1, true), nil)
end

main[":Duet annotate's resume question cancelled opens nothing and keeps the annotations"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.cmd(child, "tabclose")
  wait_closed()
  e.type(child, ":Duet annotate notes.md<CR>")
  e.wait_for_screen(child, "Resume 1 annotation")
  e.type(child, "<Esc>")
  h.settle(200)
  eq(count(), nil)
  eq(#child.api.nvim_list_tabpages(), 1)
  e.type(child, ":Duet annotate notes.md<CR>")
  e.wait_for_screen(child, "Resume 1 annotation")
  e.type(child, "1<CR>")
  wait_review()
  eq(count(), 1)
end

main[":Duet review with saved annotations asks too"] = function()
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b", "c" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B", "c" } }, message = "change" },
  }, { root = child.project })
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_review()
  e.search(child, "mod.lua")
  e.type(child, "<CR>")
  if
    not h.wait(function()
      return child.lua_get(
        "vim.api.nvim_get_current_win() == require('duet.review.ui').current().renderer:windows().new"
      )
    end, e.TIMEOUT)
  then
    error("the review does not show mod.lua")
  end
  annotate("2G", "a", "rename B", "<C-s>")
  e.cmd(child, "tabclose")
  wait_closed()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  e.wait_for_screen(child, "Resume 1 annotation")
  e.type(child, "2<CR>")
  wait_review()
  eq(count(), 0)
end

-- Criteria 4 and 5 -----------------------------------------------------------------------------

main[":Duet history picks a past review and shows its file"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  e.wait_for_prompts(child, 1)
  local files = wait_history(1)
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  e.type(child, ":Duet history<CR>")
  e.wait_for_screen(child, "Review history")
  e.wait_for_screen(child, "document: notes.md  submit, claude")
  e.type(child, "1<CR>")
  if
    not h.wait(function()
      return vim.endswith(child.lua_get("vim.api.nvim_buf_get_name(0)"), files[1][1])
    end, e.TIMEOUT)
  then
    error("the history file is not shown: " .. vim.inspect(e.where(child)))
  end
  eq(table.concat(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n") .. "\n", files[1][2])
  eq(child.lua_get("vim.bo.readonly"), true)
end

main[":Duet history resend sends a past review to the agent again"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  e.wait_for_prompts(child, 1)
  wait_history(1)
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  e.type(child, ":Duet history resend<CR>")
  e.wait_for_screen(child, "Resend which review?")
  e.type(child, "1<CR>")
  eq(e.wait_for_prompts(child, 2), { HEADER .. "\n\n" .. TEXT, HEADER .. "\n\n" .. TEXT })
end

main[":Duet history resend of a review with a question gives the instructions to answer it"] = function()
  local block = child.lua_get("require('duet.config').get().review.questions.instructions")
  open_notes()
  annotate("3G", "a", "why first??", "<C-s>")
  e.type(child, "q")
  local want = HEADER .. "\n\n" .. block .. "\n\n## notes.md:3 ( )\nwhy first??\n"
  eq(e.wait_for_prompts(child, 1), { want })
  wait_history(1)
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  e.type(child, ":Duet history resend<CR>")
  e.wait_for_screen(child, "Resend which review?")
  e.type(child, "1<CR>")
  eq(e.wait_for_prompts(child, 2), { want, want })
end

main[":Duet history without saved reviews says so"] = function()
  e.cmd(child, "Duet history")
  eq(e.notes(child)[#e.notes(child)].msg:find("history: no reviews saved for ", 1, true) ~= nil, true)
end

-- history.enabled ------------------------------------------------------------------------------

local off = new_set({ history = { enabled = false } })
T["history.enabled = false"] = off

off["q sends the annotations and saves nothing"] = function()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. TEXT })
  wait_closed()
  h.settle(200)
  eq(history(), {})
end

return T
