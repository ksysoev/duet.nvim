-- Acceptance tests of the document review (issue #22): `:Duet annotate` on a file or on the
-- current buffer, annotated with the review's keys (`a`, a Visual `a`, `A`) and sent to the
-- agent with `q`; and the MCP tool `review_document`, which the agent calls through the real
-- bridge (`nvim -l bridge/mcp.lua`, the case being the agent) and which waits until the user
-- ends the review. The agent's terminal runs the Claude-like fake, which records each prompt it
-- takes in (`e.prompts`).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local APPROVED = "No annotations. The user approved the document."
local CLOSED = "The user closed the review without comments."
local PLAN = { "# Plan", "", "1. Read the config", "2. Parse it", "3. Write the cache", "Done." }

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: connect() starts it before a case talks to it; nil between cases.
---@type duet.e2e.Bridge
local bridge

local set, own
set, own = e.new_set({
  claude = true,
  -- The cases type the review's keys right after it opens, from the agent's terminal.
  config = { review = { key_guard_ms = 0 } },
  hooks = {
    pre_case = function()
      child = own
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

local T = MiniTest.new_set()
T["document review"] = set

---What the current review shows: `{ title, buffer name, filetype, header line }`, nil without
---a review.
---@return table|nil
local function shown()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    if not view or not view.shown then
      return vim.NIL
    end
    local buf = vim.api.nvim_win_get_buf(view.renderer:windows().new)
    local header = vim.api.nvim_win_get_buf(view:header_window())
    return {
      view.shown,
      vim.api.nvim_buf_get_name(buf),
      vim.bo[buf].filetype,
      vim.api.nvim_buf_get_lines(header, 0, 1, false)[1],
    }
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until a review shows its document.
local function wait_review()
  if not h.wait(function()
    return shown() ~= nil
  end, e.TIMEOUT) then
    error("no review shows a document", 2)
  end
end

---Wait until the review of the current tab is gone.
local function wait_closed()
  if not h.wait(function()
    return child.lua_get("require('duet.review.ui').current() == nil")
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

---Type `keys` (ending with the annotation's text and <C-s>), then wait until the annotation is saved.
---@param ... string
local function annotate(...)
  local before = child.lua_get("require('duet.review.ui').current().store:count()")
  e.type(child, ...)
  if
    not h.wait(function()
      return child.lua_get("require('duet.review.ui').current().store:count()") > before
    end, e.TIMEOUT)
  then
    error("the annotation was not saved", 2)
  end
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

-- Criteria 1, 2 and 3: :Duet annotate ----------------------------------------------------------

set[":Duet annotate <path> reviews the file: a line, a range and the document, q sends them"] = function()
  e.write_file(child, "docs/plan.md", PLAN)
  e.cmd(child, "Duet annotate docs/plan.md")
  wait_review()
  eq(shown(), { "docs/plan.md", "duet://doc/docs/plan.md", "markdown", "document: docs/plan.md  ? help" })
  -- One window for the document, under the header; no file panel.
  eq(child.lua_get("require('duet.review.ui').current():panel_window()"), vim.NIL)
  eq(#child.api.nvim_tabpage_list_wins(0), 2)
  eq(child.lua_get("vim.bo.modifiable"), false)
  -- No winbar (#528): the header names the document.
  eq(
    child.lua_get("vim.tbl_map(function(win) return vim.wo[win].winbar end, vim.api.nvim_tabpage_list_wins(0))"),
    { "", "" }
  )
  annotate("3G", "a", "which config?", "<C-s>")
  annotate("4G", "V", "5G", "a", "one step", "<C-s>")
  annotate("A", "short enough", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), {
    HEADER
      .. "\n\n## docs/plan.md (file-level)\nshort enough\n\n## docs/plan.md:3 ( )\nwhich config?\n\n"
      .. "## docs/plan.md:4-5 ( )\none step\n",
  })
  wait_closed()
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- #624: a document review never shows a file's own buffer, so its help has none of that buffer's keys.
set["? in a document review lists no keys of a file's own buffer"] = function()
  e.write_file(child, "docs/plan.md", PLAN)
  e.cmd(child, "Duet annotate docs/plan.md")
  wait_review()
  e.type(child, "?")
  wait_note("duet review keys:")
  local help
  for _, note in ipairs(e.notes(child)) do
    if note.msg:find("duet review keys:", 1, true) then
      help = note.msg
    end
  end
  eq(help:find("  a              annotate the line", 1, true) ~= nil, true)
  eq(help:find("own buffer", 1, true), nil)
  eq(help:find("<LocalLeader>", 1, true), nil)
end

set[":Duet annotate without a path reviews the current buffer, as it is, with its filetype"] = function()
  e.edit(child, "notes.lua", { "local a = 1", "return a" })
  -- Not saved: the review shows the buffer as you see it.
  e.type(child, "ggOlocal b = 2<Esc>")
  e.cmd(child, "Duet annotate")
  wait_review()
  eq(shown(), { "notes.lua", "duet://doc/notes.lua", "lua", "document: notes.lua  ? help" })
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "local b = 2", "local a = 1", "return a" })
  annotate("1G", "a", "unused", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## notes.lua:1 ( )\nunused\n" })
end

set[":Duet annotate after :cd into a directory of the project titles the file from the project's root"] = function()
  h.git_repo(nil, { root = child.project })
  e.write_file(child, "docs/plan.md", PLAN)
  e.cmd(child, "cd docs")
  e.cmd(child, "Duet annotate plan.md")
  wait_review()
  eq(shown(), { "docs/plan.md", "duet://doc/docs/plan.md", "markdown", "document: docs/plan.md  ? help" })
  annotate("3G", "a", "which config?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## docs/plan.md:3 ( )\nwhich config?\n" })
  wait_closed()
  -- The current buffer's file is titled the same way.
  e.cmd(child, "edit plan.md")
  e.cmd(child, "Duet annotate")
  wait_review()
  eq(shown(), { "docs/plan.md", "duet://doc/docs/plan.md", "markdown", "document: docs/plan.md  ? help" })
end

set[":Duet annotate of a missing file is an error and opens nothing; Q discards"] = function()
  e.cmd(child, "Duet annotate nope.md")
  wait_note("annotate: no such file: ")
  eq(#child.api.nvim_list_tabpages(), 1)
  e.write_file(child, "plan.md", PLAN)
  e.cmd(child, "Duet annotate plan.md")
  wait_review()
  e.type(child, "Q")
  wait_closed()
  eq(e.prompts(child), {})
end

-- Issue #617: a document review has no file panel, so none of its keys on the document.
set[":Duet annotate maps no <LocalLeader>f nor <LocalLeader>F: there is no file panel"] = function()
  e.cmd(child, "let maplocalleader = ','")
  e.write_file(child, "plan.md", PLAN)
  e.cmd(child, "Duet annotate plan.md")
  wait_review()
  eq(child.lua_get("{ vim.fn.maparg(',f', 'n'), vim.fn.maparg(',F', 'n') }"), { "", "" })
  -- Vim's `,` then `f`, which <Esc> cancels.
  e.type(child, ",f", "<Esc>")
  eq(child.lua_get("require('duet.review.ui').current():panel_window()"), vim.NIL)
  eq(#child.api.nvim_tabpage_list_wins(0), 2)
end

-- Issue #495: a document the agent showed (duet.show), annotated with `a` or `:Duet annotate` -

---Show a document with duet.show() and focus it, as the agent's `show` does with `focus`;
---return its window.
---@param opts table
---@return integer win
local function show_focused(opts)
  local win = child.lua(
    [[
    local opts = vim.tbl_extend("force", ..., { focus = true })
    assert(require("duet").show(opts))
    return vim.api.nvim_get_current_win()
  ]],
    { opts }
  )
  eq(child.lua_get("require('duet.show').is_document_window(...)", { win }), true)
  return win
end

---What window `win` shows: `{ is a document window, buffer name relative to the project }`.
---@param win integer
---@return table
local function document_window(win)
  return child.lua(
    [[
    local win, root = ...
    if not vim.api.nvim_win_is_valid(win) then
      return vim.NIL
    end
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    return { require("duet.show").is_document_window(win), (name:gsub("^" .. vim.pesc(root) .. "/", "")) }
  ]],
    { win, child.project }
  )
end

set["a in a shown document reviews it by its title; q sends it and the document stays open"] = function()
  local win = show_focused({ title = "Plan draft", content = table.concat(PLAN, "\n") })
  e.type(child, "a")
  wait_review()
  eq(shown(), { "Plan draft", "duet://doc/Plan draft", "markdown", "document: Plan draft  ? help" })
  -- A new tab: the shown document stays in its own.
  eq(#child.api.nvim_list_tabpages(), 2)
  annotate("3G", "a", "which config?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## Plan draft:3 ( )\nwhich config?\n" })
  wait_closed()
  eq(document_window(win), { true, "duet://show/Plan draft" })
end

set["a in a shown file reviews it by its path from the project root; the mapping goes with the file"] = function()
  h.git_repo(nil, { root = child.project })
  e.write_file(child, "docs/plan.md", PLAN)
  local win = show_focused({ title = "The plan", path = "docs/plan.md" })
  e.type(child, "a")
  wait_review()
  eq(shown(), { "docs/plan.md", "duet://doc/docs/plan.md", "markdown", "document: docs/plan.md  ? help" })
  annotate("2G", "a", "empty?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## docs/plan.md:2 ( )\nempty?\n" })
  wait_closed()
  eq(document_window(win), { true, "docs/plan.md" })
  -- Once another window shows the file, `a` is Vim's again there.
  e.cmd(child, "split")
  eq(child.lua_get("vim.fn.maparg('a', 'n')"), "")
  e.type(child, "a")
  eq(child.api.nvim_get_mode().mode, "i")
  e.type(child, "<Esc>")
end

set["a in a split of a shown document reviews that document"] = function()
  e.edit(child, "notes.lua", { "local a = 1", "return a" })
  show_focused({ title = "Summary", content = "# Changes\n\nNone yet." })
  e.cmd(child, "split")
  e.type(child, "a")
  wait_review()
  eq(shown(), { "Summary", "duet://doc/Summary", "markdown", "document: Summary  ? help" })
end

set[":Duet annotate without a path in a shown document reviews it, not the code window"] = function()
  e.edit(child, "notes.lua", { "local a = 1", "return a" })
  show_focused({ title = "Summary", content = "# Changes\n\nNone yet." })
  e.cmd(child, "Duet annotate")
  wait_review()
  eq(shown(), { "Summary", "duet://doc/Summary", "markdown", "document: Summary  ? help" })
  annotate("3G", "a", "why?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## Summary:3 ( )\nwhy?\n" })
end

set["a shown file you loaded yourself keeps Vim's a; :Duet annotate still reviews it"] = function()
  e.edit(child, "docs/plan.md", PLAN)
  local win = show_focused({ title = "The plan", path = "docs/plan.md" })
  eq(child.lua_get("vim.fn.maparg('a', 'n')"), "")
  e.type(child, "a")
  eq(child.api.nvim_get_mode().mode, "i")
  e.type(child, "<Esc>")
  e.cmd(child, "Duet annotate")
  wait_review()
  eq(shown(), { "docs/plan.md", "duet://doc/docs/plan.md", "markdown", "document: docs/plan.md  ? help" })
  e.type(child, "Q")
  wait_closed()
  eq(document_window(win), { true, "docs/plan.md" })
end

-- Criterion 4: review_document through the bridge ----------------------------------------------

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session.
local function connect()
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call review_document with `args` (no wait for the answer).
---@param id integer
---@param args table
local function request(id, args)
  bridge:request(id, "tools/call", { name = "review_document", arguments = args })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

local CONTENT = table.concat(PLAN, "\n") .. "\n"

set["review_document: q answers the waiting call with the annotations"] = function()
  connect()
  request(1, { title = "plan.md", content = CONTENT })
  wait_review()
  -- In front, in Normal mode, though the user was typing in the agent's terminal.
  e.wait_for_mode(child, "n")
  eq(shown(), { "plan.md", "duet://doc/plan.md", "markdown", "document: plan.md  ? help" })
  wait_note("the agent asked for a review")
  eq(bridge:response(1), nil)
  annotate("5G", "a", "and invalidate it", "<C-s>")
  e.type(child, "q")
  eq(answer(1), { "## plan.md:5 ( )\nand invalidate it\n", false })
  wait_closed()
  eq(e.prompts(child), {})
end

set["review_document: q answers a batch with questions with the instructions once, the annotations unchanged"] = function()
  local block = child.lua_get("require('duet.config').get().review.questions.instructions")
  connect()
  request(1, { title = "plan.md", content = CONTENT })
  wait_review()
  e.wait_for_mode(child, "n")
  annotate("4G", "a", "split it", "<C-s>")
  annotate("5G", "a", "how does it expire", "<C-s>")
  e.type(child, "q")
  local text = answer(1)
  eq(text, { block .. "\n\n## plan.md:4 ( )\nsplit it\n\n## plan.md:5 ( )\nhow does it expire\n", false })
  local _, count = text[1]:gsub(vim.pesc(block), "")
  eq(count, 1)
  wait_closed()
end

set["review_document: an empty q approves; Q and :tabclose close; a path is read from the project"] = function()
  e.write_file(child, "spec.txt", { "a", "b" })
  connect()
  request(1, { title = "plan.md", content = CONTENT })
  wait_review()
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
  wait_closed()

  request(2, { path = "spec.txt" })
  wait_review()
  eq(shown()[1], "spec.txt")
  e.type(child, "Q")
  eq(answer(2), { CLOSED, false })
  wait_closed()

  request(3, { title = "plan.md", content = CONTENT })
  wait_review()
  e.cmd(child, "tabclose")
  eq(answer(3), { CLOSED, false })
  eq(e.prompts(child), {})
end

set["review_document: one review per session; bad arguments are an error result"] = function()
  connect()
  request(1, { title = "plan.md", content = CONTENT })
  wait_review()
  request(2, { title = "other.md", content = "x" })
  local second = answer(2)
  eq(second[2], true)
  eq(second[1]:find("a review is already open for this session", 1, true) ~= nil, true)
  eq(#child.api.nvim_list_tabpages(), 2)
  e.type(child, "q")
  eq(answer(1), { APPROVED, false })
  wait_closed()
  request(3, { content = "x" })
  eq(answer(3), { "review_document: title is required with content", true })
  eq(#child.api.nvim_list_tabpages(), 1)
end

set["review_document: a cancelled call leaves the review open, and q sends the annotations as a prompt"] = function()
  connect()
  request(1, { title = "plan.md", content = CONTENT })
  wait_review()
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "user interrupted" })
  eq(wait_note("the agent stopped waiting"), vim.log.levels.WARN)
  annotate("3G", "a", "which config?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## plan.md:3 ( )\nwhich config?\n" })
  wait_closed()
  eq(bridge:response(1), nil)
end

-- Criterion 5 ----------------------------------------------------------------------------------

set["the system prompt describes review_document"] = function()
  connect()
  local info = e.wait_for_info(child)
  local at = vim.fn.index(info.args, "--append-system-prompt") + 1
  local prompt = info.args[at + 1]
  eq(prompt:find("call `review_document`", 1, true) ~= nil, true)
  eq(prompt:find(APPROVED, 1, true) ~= nil, true)
  bridge:request(1, "tools/list")
  local names = vim.tbl_map(function(tool)
    return tool.name
  end, bridge:wait_response(1).result.tools)
  eq(vim.tbl_contains(names, "review_document"), true)
end

return T
