-- Acceptance tests of notes (issues #496 and #497): `:Duet note add|file|edit|delete` (and their <Plug>
-- mappings) leave revdiff annotations on the lines of the files in the user's own code windows,
-- drawn there, following the edits, saved per project; `:Duet note send` hands them all to the
-- project's agent as one prompt, then clears them; `:Duet note list|next|prev` browse them (the
-- quickfix list, jumps across files) and `:Duet note toggle` hides their comments. The agent's
-- terminal runs the Claude-like fake, which records each prompt it takes in (`e.prompts`).
-- Issue #499: notes sent or cleared are saved in the review history (`kind: notes`), listed and
-- resent by `:Duet history`. Issue #498: a note finds its lines again after its file changed
-- outside its buffer (:checktime, a file opened later, :e!, :qa!) or is stale: drawn with a sign
-- of its own at its old line, `[stale]` in the list, still sent there.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."

-- A second Neovim, for the restart: its stdpath("state") is the first one's, set before it starts.
local other_env = {}
local other = h.new_child(other_env)
other.e2e = {}

local set, child = e.new_set({
  claude = true,
  hooks = {
    post_case = function()
      other.stop()
    end,
  },
})

local T = MiniTest.new_set()
T["notes"] = set

---The notes of the current window's project: `{ place, text }`, in the order they are sent.
---@param c? table a child, default the set's
---@return string[][]
local function notes(c)
  return (c or child).lua([[
    local n = require("duet.notes")
    local store = assert(n.store(n.root()))
    return vim.tbl_map(function(a)
      local place = a.file_level and (a.file .. " (file-level)")
        or a.end_line and ("%s:%d-%d"):format(a.file, a.start_line, a.end_line)
        or ("%s:%d"):format(a.file, a.start_line)
      return { place, a.text }
    end, store:list())
  ]])
end

---The signs and the virtual lines drawn in the buffer of `rel` (in any namespace): `{ line, kind,
---text }`, kind "sign" (its sign) or "text" (a virtual line, trimmed), by line.
---@param rel string relative to the child's project
---@param c? table a child, default the set's
---@return table[]
local function drawn(rel, c)
  c = c or child
  return c.lua(
    [[
    local buf = vim.fn.bufnr(...)
    local out = {}
    if buf == -1 then
      return out
    end
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
      local d = m[4]
      if d.sign_text then
        out[#out + 1] = { m[2] + 1, "sign", vim.trim(d.sign_text) }
      end
      for _, line in ipairs(d.virt_lines or {}) do
        out[#out + 1] = { m[2] + 1, "text", vim.trim(line[1][1]) }
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2])
    end)
    return out
  ]],
    { vim.fs.joinpath(c.project or child.project, rel) }
  )
end

---The sign of a note, and of one that asks a question.
---@return string sign, string question
local function signs()
  local review = child.lua_get("require('duet.config').get().review")
  return review.annotation_sign, review.questions.sign
end

---Wait until the child's screen has `text` on a row.
---@param text string
---@param c? table
local function wait_screen(text, c)
  c = c or child
  if
    not h.wait(function()
      for _, row in ipairs(e.screen_lines(c)) do
        if row:find(text, 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("the screen has no %q:\n%s"):format(text, table.concat(e.screen_lines(c), "\n")), 2)
  end
end

---Type `keys`, which open a note's input, then `text` and <C-s>; wait until the project has one
---note more.
---@param keys string|string[]
---@param text string
local function add(keys, text)
  local before = #notes()
  e.type(child, keys)
  e.type(child, text, "<C-s>")
  if not h.wait(function()
    return #notes() > before
  end, e.TIMEOUT) then
    error("the note was not saved: " .. vim.inspect(notes()), 2)
  end
end

---Wait until `count` notifications (default 1) have `msg` in them; return the last one's level.
---@param msg string
---@param count? integer
---@return integer level
local function wait_note(msg, count)
  local level
  if
    not h.wait(function()
      local seen = 0
      for _, note in ipairs(e.notes(child)) do
        if note.msg:find(msg, 1, true) then
          level, seen = note.level, seen + 1
        end
      end
      return seen >= (count or 1)
    end, e.TIMEOUT)
  then
    error(("no notification has %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
  return level
end

---Open the agent (the Claude-like fake), then go back to the code window, in Normal mode.
---@param ready? integer how many agents have been ready by then (default 1)
local function open_agent(ready)
  e.open_claude(child, ready)
  e.normal_mode(child)
  e.type(child, "<C-w>p")
  eq(e.where(child).terminal, false)
end

---a.lua (5 lines) in the current window, b.lua (8 lines) in a split beside it.
local function two_files()
  e.write_file(child, "a.lua", e.numbered(5))
  e.write_file(child, "b.lua", e.numbered(8))
  e.cmd(child, "edit a.lua")
  child.lua([[vim.keymap.set({ "n", "x" }, "<leader>n", "<Plug>(duet-note-add)")]])
end

-- Criterion 1 --------------------------------------------------------------------------------

set["<Plug>(duet-note-add) on a line and on a Visual range of two files adds two notes, each drawn"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "vsplit b.lua")
  add({ "5G", "Vjj", "\\n" }, "fix b")
  eq(notes(), { { "a.lua:3", "fix a" }, { "b.lua:5-7", "fix b" } })
  local sign = signs()
  eq(drawn("a.lua"), { { 3, "sign", sign }, { 3, "text", sign .. " fix a" } })
  eq(drawn("b.lua"), { { 5, "sign", sign }, { 7, "text", sign .. " fix b" } })
  -- On screen, below their lines, in both windows.
  wait_screen(sign .. " fix a")
  wait_screen(sign .. " fix b")
  eq(e.notes(child), {})
end

-- Criterion 2 --------------------------------------------------------------------------------

set["inserting lines above a note moves it with its line; :Duet note send sends its new line"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.type(child, "ggOnew one<Esc>", "onew two<Esc>")
  h.wait(function()
    return notes()[1][1] == "a.lua:5"
  end, e.TIMEOUT)
  eq(notes(), { { "a.lua:5", "fix a" } })
  local sign = signs()
  eq(drawn("a.lua"), { { 5, "sign", sign }, { 5, "text", sign .. " fix a" } })
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:5 ( )\nfix a\n" })
end

-- Criterion 3 --------------------------------------------------------------------------------

set[":Duet note send sends one prompt of the notes, then none is drawn and a second send has none"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "vsplit b.lua")
  add({ "5G", "Vjj", "\\n" }, "fix b")
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:3 ( )\nfix a\n\n## b.lua:5-7 ( )\nfix b\n" })
  wait_note("notes: sent 2 notes to the agent")
  eq(notes(), {})
  eq(drawn("a.lua"), {})
  eq(drawn("b.lua"), {})
  e.cmd(child, "Duet note send")
  wait_note("notes: no notes, nothing sent")
  eq(#e.prompts(child), 1)
end

-- Criterion 4 --------------------------------------------------------------------------------

set["a note ending in ?? is drawn with the question sign, and the prompt has the questions instructions"] = function()
  two_files()
  add({ "2G", "\\n" }, "why??")
  local _, question = signs()
  eq(drawn("a.lua"), { { 2, "sign", question }, { 2, "text", question .. " why??" } })
  open_agent()
  e.cmd(child, "Duet note send")
  local instructions = child.lua_get("require('duet.config').get().review.questions.instructions")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. instructions .. "\n\n## a.lua:2 ( )\nwhy??\n" })
end

-- Criterion 5 --------------------------------------------------------------------------------

set[":Duet note send without an agent, or with one that exited, is an error and the notes stay"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "Duet note send")
  eq(wait_note("notes: no agent runs in this project: :Duet open starts one"), vim.log.levels.ERROR)
  eq(notes(), { { "a.lua:3", "fix a" } })
  open_agent()
  e.cmd(child, "Duet send /exit 3")
  e.wait_for_agent_exit(child)
  e.cmd(child, "Duet note send")
  eq(wait_note("notes: claude has exited: :Duet open shows its output"), vim.log.levels.ERROR)
  eq(notes(), { { "a.lua:3", "fix a" } })
  eq(#drawn("a.lua"), 2)
  eq(e.prompts(child), { "/exit 3" })
end

-- Criterion 6 --------------------------------------------------------------------------------

set[":Duet! note send pastes the prompt without submitting it"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  open_agent()
  e.cmd(child, "Duet! note send")
  wait_note("notes: pasted 1 note into the agent's input box")
  eq(e.prompts(child), {})
  eq(notes(), {})
  -- The user submits it.
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  e.type(child, "<CR>")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:3 ( )\nfix a\n" })
end

-- Criterion 7 --------------------------------------------------------------------------------

set[":Duet note file adds a file-level note, sent as ## a.lua (file-level)"] = function()
  two_files()
  e.type(child, "3G")
  add(":Duet note file<CR>", "the whole file")
  eq(notes(), { { "a.lua (file-level)", "the whole file" } })
  local sign = signs()
  eq(drawn("a.lua"), { { 1, "sign", sign }, { 1, "text", sign .. " the whole file" } })
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua (file-level)\nthe whole file\n" })
end

-- Criterion 8 --------------------------------------------------------------------------------

set[":Duet note edit changes a note's text, :Duet note delete removes it; elsewhere both say so"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  -- The input opens with the text, in Normal mode.
  e.type(child, ":Duet note edit<CR>")
  e.wait_for_mode(child, "n")
  e.type(child, "A, please<Esc>", "<C-s>")
  h.wait(function()
    return notes()[1][2] == "fix a, please"
  end, e.TIMEOUT)
  eq(notes(), { { "a.lua:3", "fix a, please" } })
  local sign = signs()
  eq(drawn("a.lua"), { { 3, "sign", sign }, { 3, "text", sign .. " fix a, please" } })
  -- On a line without a note.
  e.type(child, "1G")
  e.cmd(child, "Duet note edit")
  eq(wait_note("notes: no note here"), vim.log.levels.WARN)
  e.cmd(child, "Duet note delete")
  eq(wait_note("notes: no note here", 2), vim.log.levels.WARN)
  eq(notes(), { { "a.lua:3", "fix a, please" } })
  e.type(child, "3G")
  e.cmd(child, "Duet note delete")
  h.wait(function()
    return #notes() == 0
  end, e.TIMEOUT)
  eq(notes(), {})
  eq(drawn("a.lua"), {})
end

-- Criterion 9 --------------------------------------------------------------------------------

set["notes survive a restart: a new Neovim in the project draws them when the file opens"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  -- Saved a short while after the change.
  local dir = vim.fs.joinpath(child.fn.stdpath("state"), "duet", "notes")
  h.wait(function()
    for _, file in ipairs(vim.fn.glob(dir .. "/*.json", false, true)) do
      if table.concat(vim.fn.readfile(file), "\n"):find("fix a", 1, true) then
        return true
      end
    end
    return false
  end, e.TIMEOUT)
  other_env.XDG_STATE_HOME = vim.fs.dirname(child.fn.stdpath("state"))
  e.start(other)
  other.fn.chdir(child.project)
  other.project = child.project
  other.cmd("edit a.lua")
  local sign = signs()
  h.wait(function()
    return #drawn("a.lua", other) == 2
  end, e.TIMEOUT)
  eq(drawn("a.lua", other), { { 3, "sign", sign }, { 3, "text", sign .. " fix a" } })
  wait_screen(sign .. " fix a", other)
end

-- Criterion 10 -------------------------------------------------------------------------------

set[":Duet note add in a buffer without a file (scratch, the agent's terminal) is refused"] = function()
  e.cmd(child, "enew")
  e.cmd(child, "Duet note add")
  eq(wait_note("notes: this buffer has no file: a note goes on the lines of a file"), vim.log.levels.ERROR)
  eq(child.lua_get("#vim.api.nvim_list_wins()"), 1)
  e.open_claude(child)
  e.normal_mode(child)
  e.cmd(child, "Duet note add")
  wait_note("notes: this buffer has no file: a note goes on the lines of a file", 2)
  eq(e.where(child).terminal, true)
  eq(notes(), {})
end

-- Criterion 11 -------------------------------------------------------------------------------

set["notes of two projects stay apart: :Duet note send in one sends only its own"] = function()
  local one, two = child.project .. "/one", child.project .. "/two"
  vim.fn.mkdir(one, "p")
  vim.fn.mkdir(two, "p")
  h.git_repo(nil, { root = one })
  h.git_repo(nil, { root = two })
  e.write_file(child, "one/a.lua", e.numbered(5))
  e.write_file(child, "two/b.lua", e.numbered(5))
  child.lua([[vim.keymap.set({ "n", "x" }, "<leader>n", "<Plug>(duet-note-add)")]])
  e.cmd(child, "cd one")
  e.cmd(child, "edit a.lua")
  add({ "2G", "\\n" }, "in one")
  e.cmd(child, "cd ../two")
  e.cmd(child, "edit b.lua")
  add({ "4G", "\\n" }, "in two")
  eq(notes(), { { "b.lua:4", "in two" } })
  -- The agent of two gets two's note only.
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## b.lua:4 ( )\nin two\n" })
  wait_note("notes: sent 1 note to the agent")
  -- One's note stays; its project has no agent of its own.
  e.cmd(child, "Duet close")
  e.cmd(child, "cd ../one")
  e.cmd(child, "edit a.lua")
  eq(notes(), { { "a.lua:2", "in one" } })
  e.cmd(child, "Duet note send")
  wait_note("notes: no agent runs in this project")
  open_agent(2)
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 2)[2], HEADER .. "\n\n## a.lua:2 ( )\nin one\n")
end

-- :Duet note clear ---------------------------------------------------------------------------

set[":Duet note clear asks first, then removes every note of the project"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "vsplit b.lua")
  add({ "5G", "\\n" }, "fix b")
  -- The default vim.ui.select asks with a numbered list: 2 keeps them.
  e.type(child, ":Duet note clear<CR>")
  wait_screen("Clear the 2 notes of ")
  e.type(child, "2<CR>")
  eq(#notes(), 2)
  e.type(child, ":Duet note clear<CR>")
  wait_screen("Clear the 2 notes of ")
  e.type(child, "1<CR>")
  wait_note("notes: cleared 2 notes")
  eq(notes(), {})
  eq(drawn("a.lua"), {})
  eq(drawn("b.lua"), {})
  e.cmd(child, "Duet note clear")
  wait_note("notes: no notes")
end

-- Browsing the notes (issue #497) ------------------------------------------------------------

---Four notes: a.lua:2 (two lines of text) and a.lua:4, b.lua's file-level one and b.lua:6; the
---current window shows a.lua, a split beside it b.lua.
local function four_notes()
  two_files()
  add({ "2G", "\\n" }, "two<CR>second line")
  add({ "4G", "\\n" }, "four")
  e.cmd(child, "vsplit b.lua")
  add(":Duet note file<CR>", "whole b")
  add({ "6G", "\\n" }, "six")
  eq(notes(), {
    { "a.lua:2", "two\nsecond line" },
    { "a.lua:4", "four" },
    { "b.lua (file-level)", "whole b" },
    { "b.lua:6", "six" },
  })
  e.cmd(child, "call win_gotoid(bufwinid('a.lua'))")
end

---The current quickfix list: its title, and each entry's `{ file, line, text }` (the file relative
---to the project).
---@return { title: string, items: table[] }
local function qflist()
  return child.lua([[
    local list = vim.fn.getqflist({ title = 1, items = 1 })
    return {
      title = list.title,
      items = vim.tbl_map(function(item)
        return { vim.fn.fnamemodify(vim.fn.bufname(item.bufnr), ":."), item.lnum, item.text }
      end, list.items),
    }
  ]])
end

---The file (relative to the project) and line of the cursor.
---@return { [1]: string, [2]: integer }
local function at()
  local where = e.where(child)
  return { vim.fn.fnamemodify(where.name, ":t"), where.line }
end

set[":Duet note list fills the quickfix list in file and line order; :cc 2 opens the second note"] = function()
  four_notes()
  e.cmd(child, "Duet note list")
  eq(qflist(), {
    title = "duet notes",
    items = {
      { "a.lua", 2, "two" },
      { "a.lua", 4, "four" },
      { "b.lua", 1, "whole b" },
      { "b.lua", 6, "six" },
    },
  })
  -- The quickfix window is open, and the current one.
  eq(child.lua_get("vim.bo.buftype"), "quickfix")
  e.cmd(child, "cc 2")
  eq(at(), { "a.lua", 4 })
  e.cmd(child, "cc 3")
  eq(at(), { "b.lua", 1 })
  -- Another list on top; a later :Duet note list replaces its own and makes it current again.
  child.lua(
    [[vim.fn.setqflist({}, " ", { title = "other", items = { { filename = "a.lua", lnum = 1, text = "x" } } })]]
  )
  add({ "3G", "\\n" }, "three")
  e.cmd(child, "Duet note list")
  eq(child.lua_get("vim.fn.getqflist({ nr = '$' }).nr"), 2)
  eq(qflist().title, "duet notes")
  eq(#qflist().items, 5)
  eq(child.lua_get("vim.fn.getqflist({ nr = 2, title = 1 }).title"), "other")
  eq(e.notes(child), {})
end

set["<Plug>(duet-note-next) goes to the next note across files and wraps to the first with a message"] = function()
  four_notes()
  child.lua([[vim.keymap.set("n", "<leader>j", "<Plug>(duet-note-next)")]])
  -- From the last note of a.lua to the first of b.lua: its file-level note, on line 1.
  e.type(child, "4G", "\\j")
  eq(at(), { "b.lua", 1 })
  e.type(child, "\\j")
  eq(at(), { "b.lua", 6 })
  eq(e.notes(child), {})
  -- Past the last one: back at the first, with a message.
  e.type(child, "\\j")
  eq(at(), { "a.lua", 2 })
  wait_note("notes: back at the first note")
  -- In the jumplist.
  e.type(child, "<C-o>")
  eq(at(), { "b.lua", 6 })
  -- :Duet note next does the same.
  e.cmd(child, "Duet note next")
  eq(at(), { "a.lua", 2 })
  e.cmd(child, "Duet note next")
  eq(at(), { "a.lua", 4 })
end

set["<Plug>(duet-note-prev) goes back across files and wraps to the last with a message"] = function()
  four_notes()
  child.lua([[vim.keymap.set("n", "<leader>k", "<Plug>(duet-note-prev)")]])
  e.type(child, "2G", "\\k")
  eq(at(), { "b.lua", 6 })
  wait_note("notes: back at the last note")
  e.type(child, "\\k")
  eq(at(), { "b.lua", 1 })
  e.cmd(child, "Duet note prev")
  eq(at(), { "a.lua", 4 })
  e.cmd(child, "Duet note prev")
  eq(at(), { "a.lua", 2 })
  eq(#e.notes(child), 1)
end

---How many times the child's screen shows `text`.
---@param text string
---@return integer
local function on_screen(text)
  local n = 0
  for _, row in ipairs(e.screen_lines(child)) do
    local _, found = row:gsub(vim.pesc(text), "")
    n = n + found
  end
  return n
end

set[":Duet note toggle hides the comments in every window and keeps the signs, also in a file opened later"] = function()
  two_files()
  child.lua([[vim.keymap.set("n", "<leader>t", "<Plug>(duet-note-toggle)")]])
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "vsplit b.lua")
  add({ "5G", "\\n" }, "fix b")
  -- Both windows show a.lua; b.lua is hidden.
  e.cmd(child, "edit a.lua")
  local sign = signs()
  h.wait(function()
    return on_screen(sign .. " fix a") == 2
  end, e.TIMEOUT)
  eq(on_screen(sign .. " fix a"), 2)
  e.type(child, "\\t")
  wait_note("notes: comments hidden, signs kept")
  eq(drawn("a.lua"), { { 3, "sign", sign } })
  h.wait(function()
    return on_screen("fix a") == 0
  end, e.TIMEOUT)
  eq(on_screen("fix a"), 0)
  -- A noted file opened now shows its sign only.
  e.cmd(child, "edit b.lua")
  h.wait(function()
    return #drawn("b.lua") > 0
  end, e.TIMEOUT)
  eq(drawn("b.lua"), { { 5, "sign", sign } })
  -- Toggled again: the comments are back.
  e.cmd(child, "Duet note toggle")
  wait_note("notes: comments shown")
  eq(drawn("a.lua"), { { 3, "sign", sign }, { 3, "text", sign .. " fix a" } })
  eq(drawn("b.lua"), { { 5, "sign", sign }, { 5, "text", sign .. " fix b" } })
  wait_screen(sign .. " fix a")
  wait_screen(sign .. " fix b")
end

set["with no notes, :Duet note list and <Plug>(duet-note-next) say so and change nothing"] = function()
  two_files()
  child.lua([[vim.keymap.set("n", "<leader>j", "<Plug>(duet-note-next)")]])
  child.lua([[vim.fn.setqflist({}, " ", { title = "mine", items = { { filename = "b.lua", lnum = 2, text = "x" } } })]])
  e.type(child, "3G")
  local before = qflist()
  e.cmd(child, "Duet note list")
  wait_note("notes: no notes")
  eq(qflist(), before)
  eq(child.lua_get("vim.fn.getqflist({ nr = '$' }).nr"), 1)
  eq(child.lua_get("vim.fn.getqflist({ winid = 0 }).winid"), 0)
  local where = e.where(child)
  e.type(child, "\\j")
  wait_note("notes: no notes", 2)
  eq(e.where(child), where)
  eq(child.lua_get("#vim.api.nvim_list_wins()"), 1)
end

-- Notes in the review history (#499) ---------------------------------------------------------

---The project's history files, by name: `{ front, text }`, front the front matter's fields.
---@return table[]
local function history()
  return child.lua([[
    local H = require("duet.history")
    local dir = H.repo_dir(require("duet.terminal").root())
    local out = {}
    for _, path in ipairs(vim.fn.sort(vim.fn.glob(dir .. "/*.md", true, true))) do
      local f = assert(io.open(path, "rb"))
      local data = f:read("*a")
      f:close()
      local head, text = data:match("^%-%-%-\n(.-\n)%-%-%-\n\n(.*)$")
      local front = {}
      for key, value in assert(head, data):gmatch("([%w_]+): ([^\n]*)\n") do
        front[key] = value
      end
      front.date = nil
      out[#out + 1] = { front, text }
    end
    return out
  ]])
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

---Stub vim.ui.select in the child: it records the labels of the items in `_G.picked`, then
---picks item `pick` (nil: none).
---@param pick? integer
local function stub_select(pick)
  child.lua(
    [[
    local pick = ...
    _G.picked = nil
    vim.ui.select = function(items, opts, on_choice)
      _G.picked = vim.tbl_map(opts.format_item or tostring, items)
      on_choice(pick and items[pick] or nil)
    end
  ]],
    { pick }
  )
end

local SENT = "## a.lua:3 ( )\nfix a\n"

---Add a note on a.lua:3, open the agent and send it; wait until it is saved in the history.
---@return table[] files the history
local function send_one()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. SENT })
  wait_note("notes: sent 1 note to the agent")
  return wait_history(1)
end

set[":Duet note send saves the notes sent in the history, kind notes, listed by :Duet history"] = function()
  local files = send_one()
  eq(files, { { { scope = "notes", agent = "claude", outcome = "submit", kind = "notes" }, SENT } })
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  stub_select()
  e.cmd(child, "Duet history")
  local labels = child.lua_get("_G.picked")
  eq(#labels, 1)
  eq(labels[1]:match("^notes        %d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d  (.*)$"), "notes  submit, claude")
end

set[":Duet history resend of a notes entry sends the same prompt again"] = function()
  send_one()
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  stub_select(1)
  e.cmd(child, "Duet history resend")
  eq(e.wait_for_prompts(child, 2), { HEADER .. "\n\n" .. SENT, HEADER .. "\n\n" .. SENT })
end

set[":Duet note clear saves the notes cleared in the history, outcome discard"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  stub_select(1)
  e.cmd(child, "Duet note clear")
  wait_note("notes: cleared 1 note")
  eq(wait_history(1), { { { scope = "notes", agent = "none", outcome = "discard", kind = "notes" }, SENT } })
end

set["a send that fails saves outcome failed, and the notes are kept"] = function()
  child.lua(
    "require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))",
    { { send = { ready_timeout_ms = 300, on_ready_timeout = "fail" } } }
  )
  -- The agent is never ready: the send fails.
  child.lua("vim.env.FAKE_AGENT_READY_FILE = ...", { child.home .. "/ready" })
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  e.normal_mode(child)
  e.type(child, "<C-w>p")
  e.cmd(child, "Duet note send")
  eq(wait_note("notes: sending the notes failed: "), vim.log.levels.ERROR)
  eq(notes(), { { "a.lua:3", "fix a" } })
  eq(wait_history(1), { { { scope = "notes", agent = "claude", outcome = "failed", kind = "notes" }, SENT } })
  eq(e.prompts(child), {})
end

set["with history.enabled false, neither a send nor a clear is saved"] = function()
  child.lua(
    "require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))",
    { { history = { enabled = false } } }
  )
  two_files()
  add({ "3G", "\\n" }, "fix a")
  open_agent()
  e.cmd(child, "Duet note send")
  e.wait_for_prompts(child, 1)
  wait_note("notes: sent 1 note to the agent")
  eq(e.where(child).terminal, false)
  add({ "3G", "\\n" }, "fix again")
  stub_select(1)
  e.cmd(child, "Duet note clear")
  wait_note("notes: cleared 1 note")
  eq(notes(), {})
  eq(history(), {})
end

set[":Duet note without a word, or with an unknown one, shows its usage"] = function()
  local usage = "notes: usage: :Duet note add|file|edit|delete|list|next|prev|send|clear|toggle"
  e.cmd(child, "Duet note")
  eq(wait_note(usage), vim.log.levels.ERROR)
  e.cmd(child, "Duet note nope")
  wait_note(usage, 2)
  eq(
    child.fn.getcompletion("Duet note ", "cmdline"),
    { "add", "file", "edit", "delete", "list", "next", "prev", "send", "clear", "toggle" }
  )
end

-- Moved and stale notes (#498) ---------------------------------------------------------------

-- Each write on disk gets an mtime later than the one before, so :checktime sees it.
local mtime = os.time() + 10

---Write `lines` to the project's `rel` on disk (not through its buffer), with a later mtime.
---@param rel string
---@param lines string[]
local function on_disk(rel, lines)
  local path = e.write_file(child, rel, lines)
  mtime = mtime + 2
  assert(vim.uv.fs_utime(path, mtime, mtime))
end

---Change `rel` on disk to `lines`, then :checktime; wait until its buffer holds them.
---@param rel string
---@param lines string[]
local function changed_on_disk(rel, lines)
  on_disk(rel, lines)
  e.cmd(child, "checktime")
  e.wait_for_buffer(child, rel, lines)
end

---The sign of a stale note.
---@return string
local function stale_sign()
  return child.lua_get("require('duet.config').get().notes.stale_sign")
end

---Wait until the buffer of `rel` draws `want` (drawn()).
---@param rel string
---@param want table[]
---@param c? table
local function wait_drawn(rel, want, c)
  if not h.wait(function()
    return vim.deep_equal(drawn(rel, c), want)
  end, e.TIMEOUT) then
    eq(drawn(rel, c), want)
  end
end

---The texts of the entries of the current quickfix list.
---@return string[]
local function qf_texts()
  return vim.tbl_map(function(item)
    return item[3]
  end, qflist().items)
end

-- A file with a function, its line easy to find.
local FUNC = { "local M = {}", "", "function M.run()", "  return 1", "end", "", "return M" }

set["a note moves with its function's line when the file changes on disk (:checktime); send sends it there"] = function()
  e.write_file(child, "a.lua", FUNC)
  e.cmd(child, "edit a.lua")
  add(":3<CR>:Duet note add<CR>", "rename run")
  changed_on_disk("a.lua", vim.list_extend({ "-- one", "-- two", "-- three" }, vim.deepcopy(FUNC)))
  eq(notes(), { { "a.lua:6", "rename run" } })
  local sign = signs()
  wait_drawn("a.lua", { { 6, "sign", sign }, { 6, "text", sign .. " rename run" } })
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:6 ( )\nrename run\n" })
  wait_note("notes: sent 1 note to the agent")
  eq(#e.notes(child), 1)
end

set["a note of a file changed on disk while no buffer had it is drawn on its moved line when it opens"] = function()
  e.write_file(child, "a.lua", FUNC)
  e.write_file(child, "b.lua", e.numbered(3))
  e.cmd(child, "edit a.lua")
  add(":3<CR>:Duet note add<CR>", "rename run")
  e.cmd(child, "edit b.lua")
  e.cmd(child, "bdelete a.lua")
  eq(child.lua_get("vim.fn.bufloaded('a.lua')"), 0)
  on_disk("a.lua", vim.list_extend({ "-- one", "-- two" }, vim.deepcopy(FUNC)))
  e.cmd(child, "edit a.lua")
  local sign = signs()
  wait_drawn("a.lua", { { 5, "sign", sign }, { 5, "text", sign .. " rename run" } })
  eq(notes(), { { "a.lua:5", "rename run" } })
end

set["a note whose lines are deleted on disk is stale at its old line, with a warning, and still sent there"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  changed_on_disk("a.lua", { "line 1", "line 2", "line 4", "line 5" })
  local stale = stale_sign()
  wait_drawn("a.lua", { { 3, "sign", stale }, { 3, "text", stale .. " fix a" } })
  eq(
    wait_note("notes: 1 note went stale, its lines are gone (a.lua): still sent at its old lines"),
    vim.log.levels.WARN
  )
  eq(notes(), { { "a.lua:3", "fix a" } })
  e.cmd(child, "Duet note list")
  eq(qf_texts(), { "[stale] fix a" })
  e.cmd(child, "wincmd p")
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:3 ( )\nfix a\n" })
  -- One warning.
  eq(#vim.tbl_filter(function(n)
    return n.msg:find("went stale", 1, true) ~= nil
  end, e.notes(child)), 1)
end

set["notes.stale_sign sets the sign of a stale note"] = function()
  child.lua(
    "require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))",
    { { notes = { stale_sign = "!" } } }
  )
  two_files()
  add({ "3G", "\\n" }, "fix a")
  changed_on_disk("a.lua", { "line 1", "line 2" })
  -- Drawn at its old line, past the end of the file: on the last line.
  wait_drawn("a.lua", { { 2, "sign", "!" }, { 2, "text", "! fix a" } })
  eq(child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetNoteStale' }).link"), "DiagnosticWarn")
end

set["editing a stale note's text makes it current at the line it is drawn on"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  changed_on_disk("a.lua", { "line 1", "line 2", "line 4", "line 5" })
  wait_drawn("a.lua", { { 3, "sign", stale_sign() }, { 3, "text", stale_sign() .. " fix a" } })
  e.type(child, "3G", ":Duet note edit<CR>")
  e.wait_for_mode(child, "n")
  e.type(child, "A, please<Esc>", "<C-s>")
  local sign = signs()
  wait_drawn("a.lua", { { 3, "sign", sign }, { 3, "text", sign .. " fix a, please" } })
  -- Its lines now are "line 4": it follows them on disk.
  changed_on_disk("a.lua", { "line 0", "line 1", "line 2", "line 4", "line 5" })
  wait_drawn("a.lua", { { 4, "sign", sign }, { 4, "text", sign .. " fix a, please" } })
  eq(notes(), { { "a.lua:4", "fix a, please" } })
end

set["a note on a deleted file is stale and still sent; a file-level note never goes stale"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  add(":Duet note file<CR>", "the whole file")
  assert(os.remove(vim.fs.joinpath(child.project, "a.lua")))
  e.cmd(child, "Duet note list")
  eq(qf_texts(), { "the whole file", "[stale] fix a" })
  wait_note("notes: 1 note went stale, its lines are gone (a.lua): still sent at its old lines")
  e.cmd(child, "wincmd p")
  local sign, stale = signs(), stale_sign()
  wait_drawn("a.lua", {
    { 1, "sign", sign },
    { 1, "text", sign .. " the whole file" },
    { 3, "sign", stale },
    { 3, "text", stale .. " fix a" },
  })
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua (file-level)\nthe whole file\n\n## a.lua:3 ( )\nfix a\n" })
end

---a.lua (12 lines) with a note on line 10, then 5 lines typed above it, not saved: the note is
---on line 15 in the buffer.
local function unsaved_move()
  e.write_file(child, "a.lua", e.numbered(12))
  e.cmd(child, "edit a.lua")
  child.lua([[vim.keymap.set({ "n", "x" }, "<leader>n", "<Plug>(duet-note-add)")]])
  add({ "10G", "\\n" }, "fix ten")
  e.type(child, "ggO1<CR>2<CR>3<CR>4<CR>5<Esc>")
  h.wait(function()
    return notes()[1][1] == "a.lua:15"
  end, e.TIMEOUT)
  eq(notes(), { { "a.lua:15", "fix ten" } })
end

set["after :e! a note moved by unsaved edits is drawn and sent at its line in the file"] = function()
  unsaved_move()
  e.cmd(child, "edit!")
  local sign = signs()
  wait_drawn("a.lua", { { 10, "sign", sign }, { 10, "text", sign .. " fix ten" } })
  eq(notes(), { { "a.lua:10", "fix ten" } })
  open_agent()
  e.cmd(child, "Duet note send")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## a.lua:10 ( )\nfix ten\n" })
end

set["after :qa! a note moved by unsaved edits is drawn and sent at its line in the file next time"] = function()
  unsaved_move()
  -- Saved with the line it was on in the buffer.
  local state = child.fn.stdpath("state")
  local dir = vim.fs.joinpath(state, "duet", "notes")
  h.wait(function()
    for _, file in ipairs(vim.fn.glob(dir .. "/*.json", false, true)) do
      if table.concat(vim.fn.readfile(file), "\n"):find('"start_line":15', 1, true) then
        return true
      end
    end
    return false
  end, e.TIMEOUT)
  child.api.nvim_input(":qa!<CR>")
  eq(e.wait_for_exit(child), true)
  other_env.XDG_STATE_HOME = vim.fs.dirname(state)
  e.start(other)
  other.fn.chdir(child.project)
  other.project = child.project
  other.cmd("edit a.lua")
  local sign = other.lua_get("require('duet.config').get().review.annotation_sign")
  wait_drawn("a.lua", { { 10, "sign", sign }, { 10, "text", sign .. " fix ten" } }, other)
  eq(notes(other), { { "a.lua:10", "fix ten" } })
  e.cmd(other, "Duet")
  e.wait_for_event(other, "ready")
  e.normal_mode(other)
  e.type(other, "<C-w>p")
  e.cmd(other, "Duet note send")
  -- The generic fake records the bytes it read.
  local want = "## a.lua:10 ( )\nfix ten"
  h.wait(function()
    return e.record(other):find(want, 1, true) ~= nil
  end, e.TIMEOUT)
  eq(e.record(other):find(want, 1, true) ~= nil, true)
end

set["unsaved edits of a note's own line, then :e!: the note is at its line, not stale"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  e.type(child, "3GAchanged<Esc>", "ggOnew<Esc>")
  h.wait(function()
    return notes()[1][1] == "a.lua:4"
  end, e.TIMEOUT)
  e.cmd(child, "edit!")
  local sign = signs()
  wait_drawn("a.lua", { { 3, "sign", sign }, { 3, "text", sign .. " fix a" } })
  eq(notes(), { { "a.lua:3", "fix a" } })
  h.settle(200)
  eq(e.notes(child), {})
end

set["a stale note is current again once its text is back in the file"] = function()
  two_files()
  add({ "3G", "\\n" }, "fix a")
  changed_on_disk("a.lua", { "line 1", "line 2", "line 4", "line 5" })
  wait_drawn("a.lua", { { 3, "sign", stale_sign() }, { 3, "text", stale_sign() .. " fix a" } })
  changed_on_disk("a.lua", { "line 0", "line 1", "line 2", "line 3", "line 4", "line 5" })
  local sign = signs()
  wait_drawn("a.lua", { { 4, "sign", sign }, { 4, "text", sign .. " fix a" } })
  e.cmd(child, "Duet note list")
  eq(qf_texts(), { "fix a" })
end

set["two notes never end up on one place: a move onto another note's place leaves it stale"] = function()
  two_files()
  e.write_file(child, "a.lua", e.numbered(8))
  e.cmd(child, "edit!")
  add({ "3G", "\\n" }, "fix three")
  add({ "5G", "\\n" }, "fix five")
  -- "line 3" goes to line 5, where the note of "line 5" (gone) stays.
  changed_on_disk("a.lua", { "line 1", "line 2", "x", "y", "line 3", "line 4", "line 6", "line 7", "line 8" })
  local stale = stale_sign()
  wait_drawn("a.lua", {
    { 3, "sign", stale },
    { 3, "text", stale .. " fix three" },
    { 5, "sign", stale },
    { 5, "text", stale .. " fix five" },
  })
  eq(notes(), { { "a.lua:3", "fix three" }, { "a.lua:5", "fix five" } })
  wait_note("notes: 2 notes went stale, their lines are gone (a.lua): still sent at their old lines")
end

set["a buffer with unsaved changes loaded again over them (W12's Load) draws its notes where their text is"] = function()
  e.write_file(child, "a.lua", FUNC)
  e.cmd(child, "edit a.lua")
  add(":3<CR>:Duet note add<CR>", "rename run")
  -- An unsaved change of another line; the user's choice when the file changes on disk: Load.
  e.type(child, "GAx<Esc>")
  eq(child.lua_get("vim.bo.modified"), true)
  child.lua([[
    vim.api.nvim_create_autocmd("FileChangedShell", {
      callback = function()
        vim.v.fcs_choice = "reload"
      end,
    })
  ]])
  changed_on_disk("a.lua", vim.list_extend({ "-- one", "-- two", "-- three" }, vim.deepcopy(FUNC)))
  local sign = signs()
  wait_drawn("a.lua", { { 6, "sign", sign }, { 6, "text", sign .. " rename run" } })
  eq(notes(), { { "a.lua:6", "rename run" } })
end

set["a note's input open while its file is read again stays open, and saves the note"] = function()
  two_files()
  e.type(child, "3G", "\\n")
  e.wait_for_mode(child, "i")
  e.type(child, "fix a")
  -- Read again under the input, as duet's watcher does while the user types.
  local lines = { "line 1", "line 2", "line 3", "line 4", "line five" }
  on_disk("a.lua", lines)
  child.lua("vim.cmd.checktime()")
  e.wait_for_buffer(child, "a.lua", lines)
  eq(child.lua_get("vim.api.nvim_win_get_config(0).relative ~= ''"), true)
  eq(e.mode(child), "i")
  e.type(child, "<C-s>")
  h.wait(function()
    return #notes() > 0
  end, e.TIMEOUT)
  eq(notes(), { { "a.lua:3", "fix a" } })
  local sign = signs()
  wait_drawn("a.lua", { { 3, "sign", sign }, { 3, "text", sign .. " fix a" } })
end

set["a note on a new file, not written yet, is not stale"] = function()
  child.lua([[vim.keymap.set({ "n", "x" }, "<leader>n", "<Plug>(duet-note-add)")]])
  -- Opened before duet's notes start, then one opened after.
  e.cmd(child, "edit new.lua")
  e.type(child, "ione<CR>two<Esc>")
  add({ "2G", "\\n" }, "fix two")
  e.cmd(child, "edit other.lua")
  e.type(child, "ithree<Esc>")
  add({ "1G", "\\n" }, "fix three")
  e.cmd(child, "Duet note list")
  eq(qf_texts(), { "fix two", "fix three" })
  h.settle(200)
  eq(
    vim.tbl_filter(function(n)
      return n.msg:find("went stale", 1, true) ~= nil
    end, e.notes(child)),
    {}
  )
end

return T
