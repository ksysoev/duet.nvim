-- Acceptance tests of the review history and the resume prompt (issue #26): a review handed
-- over with `q`, `O` or `Q` is saved under stdpath("state")/duet/history/<repo>/, old files
-- are pruned, `:Duet history` shows one and `:Duet history resend` sends one again, and
-- `:Duet annotate` / `:Duet review` of a store with saved annotations asks to resume them or
-- start fresh. The agent is the Claude-like fake, which records each prompt it takes in.
-- Issue #439: `:Duet history` is one picker of the documents shown and the saved reviews,
-- newest first, labelled with their kind; `:Duet shown` is gone.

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

---Stub vim.ui.select in the child: it records the prompt and the labels of the items in
---`_G.picked`, then picks item `pick` (nil: none, as <Esc>).
---@param pick? integer
local function stub_select(pick)
  child.lua(
    [[
    local pick = ...
    _G.picked = nil
    vim.ui.select = function(items, opts, on_choice)
      _G.picked = { prompt = opts.prompt, labels = vim.tbl_map(opts.format_item, items) }
      on_choice(pick and items[pick] or nil)
    end
  ]],
    { pick }
  )
end

---The labels `:Duet history` (with `args`) offers, with the stub, picking none.
---@param args? string
---@return { prompt: string, labels: string[] }
local function picker(args)
  stub_select()
  e.cmd(child, "Duet history" .. (args and (" " .. args) or ""))
  return child.lua_get("_G.picked")
end

---Hand a review of notes.md over with `q` (one annotation) and wait until it is saved; back
---in Normal mode.
local function save_review()
  open_notes()
  annotate("3G", "a", "why first?", "<C-s>")
  e.type(child, "q")
  e.wait_for_prompts(child, 1)
  wait_history(1)
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
end

---Show a document through the public API, as the agent's show tool does.
---@param title string
---@param content string
local function show(title, content)
  child.lua("assert(require('duet').show({ title = ..., content = select(2, ...) }))", { title, content })
end

local DATE = "%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"

---Fail unless `label` is `<kind, padded to 11>  <date>  <rest>`.
---@param label string
---@param kind string
---@param rest string
local function expect_label(label, kind, rest)
  local tail = label:match("^" .. vim.pesc(("%-11s  "):format(kind)) .. DATE .. "  (.*)$")
  if tail ~= rest then
    error(("expected a %s labelled %q, got %q"):format(kind, rest, label), 2)
  end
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
  e.wait_for_screen(child, "1: review")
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
  e.wait_for_screen(child, "1: review")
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

-- #439 criterion 6
main[":Duet history without documents or saved reviews says so"] = function()
  e.cmd(child, "Duet history")
  local note = e.notes(child)[#e.notes(child)]
  eq(note.msg:find("[duet] history: no documents shown and no reviews saved for ", 1, true), 1)
  e.cmd(child, "Duet history resend")
  eq(e.notes(child)[#e.notes(child)].msg:find("[duet] history: no reviews saved for ", 1, true), 1)
end

-- #439: one picker --------------------------------------------------------------------------

-- Criterion 1
main[":Duet history lists the documents shown and the saved reviews, newest first, labelled by kind"] = function()
  save_review()
  show("First", "one")
  show("Second", "two")
  local got = picker()
  eq(got.prompt, "History")
  eq(#got.labels, 3)
  expect_label(got.labels[1], "document", "Second")
  expect_label(got.labels[2], "document", "First")
  expect_label(got.labels[3], "review", "document: notes.md  submit, claude")
end

-- Criteria 2 and 4
main[":Duet history makes a wiped document again; a review opens read-only and is not listed as a document"] = function()
  save_review()
  show("First", "one\ntwo")
  -- Closed and wiped.
  child.lua([[
    require("duet.show").close()
    vim.api.nvim_buf_delete(vim.fn.bufnr("duet://show/First"), { force = true })
  ]])
  stub_select(1)
  e.cmd(child, "Duet history")
  eq(e.where(child).name, "duet://show/First")
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "one", "two" })

  local files = history()
  stub_select(2)
  e.cmd(child, "Duet history")
  eq(child.lua_get("_G.picked.labels[2]"):find("review", 1, true), 1)
  eq(vim.endswith(e.where(child).name, files[1][1]), true)
  eq(child.lua_get("vim.bo.readonly"), true)
  eq(table.concat(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n") .. "\n", files[1][2])
  -- Criterion 4: no `history/…` document.
  local labels = picker().labels
  eq(#labels, 2)
  expect_label(labels[1], "document", "First")
  expect_label(labels[2], "review", "document: notes.md  submit, claude")
  eq(e.notes(child), {})
end

-- Criterion 3 (a read_only walkthrough keeps its wording: test_walkthrough_read_only.lua)
main[":Duet history resend lists only the reviews"] = function()
  save_review()
  show("First", "one")
  stub_select(1)
  e.cmd(child, "Duet history resend")
  local got = child.lua_get("_G.picked")
  eq(got.prompt, "Resend which review?")
  eq(#got.labels, 1)
  expect_label(got.labels[1], "review", "document: notes.md  submit, claude")
  eq(e.wait_for_prompts(child, 2), { HEADER .. "\n\n" .. TEXT, HEADER .. "\n\n" .. TEXT })
end

-- The kind of a review: its front matter's `kind`, else `explain` for `read_only: true`. An older
-- file's `kind: walkthrough` is a kind history does not know, read as such: a review.
main[":Duet history labels plan reviews and explanations, also a read_only one, and resends one"] = function()
  child.lua(
    [[
    local H = require("duet.history")
    local root = require("duet.terminal").root()
    local base = os.time() - 3600
    local function record(entry, t)
      local path = assert(H.record(vim.tbl_extend("force", { root = root, agent = "claude", outcome = "submit",
        text = "## a.md (file-level)\nx\n", time = t }, entry)))
      assert(vim.uv.fs_utime(path, t, t))
      return path
    end
    record({ scope = "Plan", kind = "plan" }, base)
    record({ scope = "Tour", kind = "explain" }, base + 60)
    -- A read_only explanation, as a hand-written file may have it: read_only: true and no kind.
    record({ scope = "PR 12", read_only = true }, base + 120)
    -- An older file, saved with kind: walkthrough.
    local old = record({ scope = "Old tour", kind = "plan" }, base + 180)
    local f = assert(io.open(old, "rb"))
    local data = f:read("*a"):gsub("\nkind: plan\n", "\nkind: walkthrough\n", 1)
    f:close()
    f = assert(io.open(old, "wb"))
    f:write(data)
    f:close()
    assert(vim.uv.fs_utime(old, base + 180, base + 180))
  ]],
    {}
  )
  local labels = picker().labels
  eq(#labels, 4)
  expect_label(labels[1], "review", "Old tour  submit, claude")
  expect_label(labels[2], "explain", "PR 12  submit, claude")
  expect_label(labels[3], "explain", "Tour  submit, claude")
  expect_label(labels[4], "plan", "Plan  submit, claude")

  -- An explanation is resent like any review.
  stub_select(3)
  e.cmd(child, "Duet history resend")
  local got = child.lua_get("_G.picked")
  eq(#got.labels, 4)
  expect_label(got.labels[3], "explain", "Tour  submit, claude")
  local prompts = e.wait_for_prompts(child, 1)
  eq(prompts[1]:find("## a.md (file-level)\nx\n", 1, true) ~= nil, true)
end

-- Criterion 5
main[":Duet shown is an unknown subcommand"] = function()
  show("First", "one")
  e.cmd(child, "Duet shown First")
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, vim.log.levels.ERROR)
  eq(notes[1].msg:find("[duet] unknown subcommand 'shown'. Available: ", 1, true), 1)
  eq(vim.tbl_contains(child.fn.getcompletion("Duet ", "cmdline"), "shown"), false)
end

main[":Duet history {title} shows a document again; <Tab> completes resend and the titles"] = function()
  show("My notes", "a note")
  child.lua("require('duet.show').close()")
  e.cmd(child, "Duet history My notes")
  eq(e.where(child).name, "duet://show/My notes")
  eq(child.fn.getcompletion("Duet history ", "cmdline"), { "resend", "My notes" })
  eq(child.fn.getcompletion("Duet history My ", "cmdline"), { "notes" })
  e.cmd(child, "Duet history nope")
  eq(e.notes(child)[#e.notes(child)].msg, "[duet] history: no document named 'nope'")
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
