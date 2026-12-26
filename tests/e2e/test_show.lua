-- Acceptance tests of the tool show and `:Duet history` (issues #15, #439), through the real bridge
-- (`nvim -l bridge/mcp.lua`) started for the session, as the agent does: the case is the
-- agent and writes MCP requests to the bridge. The user edits a file and runs `:Duet`; the
-- agent shows a document in the code window's place while the focus stays in the agent's
-- terminal; the user reopens it with `:Duet history` and closes it with `q`, which gives the
-- code back.
--
-- Criterion 4 (Claude Code calls show when asked for "a summary table of the changes in a
-- buffer") needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  hooks = {
    post_case = function()
      if current then
        local bridge = current
        current = nil
        bridge:assert_clean()
      end
    end,
  },
})

---Run `:Duet` and wait for the agent, in Terminal mode; then start the bridge for its
---session and initialize it.
---@return duet.e2e.Bridge
local function open_and_connect()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_mode(child, "t")
  current = e.start_bridge(child, { session = e.session(child).id })
  current:initialize()
  return current
end

local next_id = 10

---Call the tool `name` through the bridge and return `{ text, is_error }`.
---@param bridge duet.e2e.Bridge
---@param name string
---@param args table
---@return table
local function call(bridge, name, args)
  next_id = next_id + 1
  bridge:request(next_id, "tools/call", { name = name, arguments = args })
  local response = bridge:wait_response(next_id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError }
end

---Call `show` through the bridge and return `{ text, is_error }`.
---@param bridge duet.e2e.Bridge
---@param args table
---@return table
local function show(bridge, args)
  return call(bridge, "show", args)
end

---The windows of the current tab with what they show, left to right.
---@return { name: string, float: boolean, buftype: string, readonly: boolean, lines: string[] }[]
local function windows()
  return child.lua([[
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      out[#out + 1] = {
        name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"),
        float = vim.api.nvim_win_get_config(win).relative ~= "",
        buftype = vim.bo[buf].buftype,
        readonly = vim.bo[buf].readonly,
        lines = vim.bo[buf].buftype == "terminal" and {} or vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      }
    end
    return out
  ]])
end

---What the document `duet://show/<title>` is.
---@param title string
---@return table
local function document(title)
  return child.lua(
    [[
    local name = "duet://show/" .. ...
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf) == name then
        return {
          lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
          filetype = vim.bo[buf].filetype,
          buftype = vim.bo[buf].buftype,
          bufhidden = vim.bo[buf].bufhidden,
          shown = #vim.fn.win_findbuf(buf),
        }
      end
    end
  ]],
    { title }
  )
end

-- Criteria 1, 5 and 6
T["the agent shows a markdown document in the code window's place; the focus stays in the terminal"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Summary", content = "# Changes\n\n| file | change |\n| a | b |\n" }), { "shown", false })
  eq(document("Summary"), {
    lines = { "# Changes", "", "| file | change |", "| a | b |" },
    filetype = "markdown",
    buftype = "nofile",
    bufhidden = "hide",
    shown = 1,
  })
  -- The document where the code was, then the agent's terminal on the right.
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].buftype }, { 2, "Summary", "terminal" })
  eq(e.where(child).terminal, true)
  e.wait_for_mode(child, "t")
end

-- Issue #194: the terminal split opened again takes its columns from the code and the
-- document alike, not all from the document next to it (which was left 1 column wide).
T["hiding and showing the terminal keeps the document's share of the columns"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  -- The code window fixes its buffer: the document splits from it.
  e.cmd(child, "setlocal winfixbuf")
  local bridge = open_and_connect()
  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })

  e.cmd(child, "Duet toggle")
  eq(e.session(child).visible, false)
  e.cmd(child, "Duet toggle")
  eq(e.session(child).visible, true)

  local widths = child.lua([[
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      out[#out + 1] = vim.api.nvim_win_get_width(win)
    end
    return out
  ]])
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].name, wins[3].buftype }, { 3, "main.lua", "Summary", "terminal" })
  -- 120 columns: the terminal's 80, two separators, and 38 shared by the code and the document.
  eq(widths[3], 80)
  eq(widths, { 19, 19, 80 })
end

-- Criterion 2
T["the same title again replaces the document in the same window"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Report", content = "first" }), { "shown", false })
  local before = #windows()
  eq(show(bridge, { title = "Report", content = "second\nversion" }), { "shown", false })
  eq(document("Report").lines, { "second", "version" })
  eq(document("Report").shown, 1)
  eq(#windows(), before)
  eq(
    child.lua_get([[#vim.tbl_filter(function(b)
      return vim.api.nvim_buf_get_name(b):find("^duet://show/") ~= nil
    end, vim.api.nvim_list_bufs())]]),
    1
  )
  eq(e.where(child).terminal, true)
end

-- Criterion 3
T["path shows the real file read-only in the document window"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  e.write_file(child, "docs/design.md", { "# Design", "", "text" })
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Design", content = "draft" }), { "shown", false })
  eq(show(bridge, { title = "Design doc", path = "docs/design.md" }), { "shown", false })
  local wins = windows()
  eq(#wins, 2)
  eq(
    { wins[1].name, wins[1].buftype, wins[1].readonly, wins[1].lines },
    { "design.md", "", true, { "# Design", "", "text" } }
  )
  eq(e.where(child).terminal, true)
end

-- Issue #196
T["a file document closed with :q is read-only with q again when shown again"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  -- The code window fixes its buffer: the document splits from it, and :q closes that split.
  e.cmd(child, "setlocal winfixbuf")
  e.write_file(child, "docs/design.md", { "# Design", "", "text" })
  local bridge = open_and_connect()

  ---The file's buffer, and whether the current window shows it read-only with `q`.
  local function design()
    return child.lua([[
      local buf = vim.api.nvim_get_current_buf()
      local q = vim.fn.maparg("q", "n", false, true)
      return {
        name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"),
        readonly = vim.bo[buf].readonly,
        q = q.buffer == 1 and q.desc or nil,
      }
    ]])
  end
  local want = {
    name = "design.md",
    readonly = true,
    q = "duet: close the document, in the document window",
  }

  eq(show(bridge, { title = "Design", path = "docs/design.md" }), { "shown", false })
  e.normal_mode(child)
  e.type(child, "<C-w>h")
  eq(design(), want)
  e.type(child, ":q<CR>")
  eq(#windows(), 2)
  -- The buffer duet loaded goes with the window, as with q: not left loaded, read-only.
  eq(
    child.lua_get([[#vim.tbl_filter(function(b)
      return vim.endswith(vim.api.nvim_buf_get_name(b), "/docs/design.md")
    end, vim.api.nvim_list_bufs())]]),
    0
  )

  eq(show(bridge, { title = "Design", path = "docs/design.md" }), { "shown", false })
  -- `:q` left the focus in the code window, and the document opens right of it.
  eq(vim.fn.fnamemodify(e.where(child).name, ":t"), "main.lua")
  e.type(child, "<C-w>l")
  eq(design(), want)
  -- And q closes it, as the first time.
  e.type(child, "q")
  eq(#windows(), 2)
end

-- Criteria 7 and 8
T[":Duet history <title> reopens the document focused, q closes it"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Notes", content = "a note" }), { "shown", false })
  e.normal_mode(child)
  e.type(child, "<C-w>h")
  e.type(child, "q")
  -- q in the document window gives the code back.
  eq(document("Notes").shown, 0)
  eq({ #windows(), windows()[1].name }, { 2, "main.lua" })

  e.cmd(child, "Duet history Notes")
  eq(e.where(child).name, "duet://show/Notes")
  eq(#windows(), 2)
  e.type(child, "q")
  eq(document("Notes").shown, 0)
  eq({ #windows(), windows()[1].name }, { 2, "main.lua" })
  -- The completion has the titles.
  eq(child.lua_get([[vim.fn.getcompletion("Duet history N", "cmdline")]]), { "Notes" })
end

-- Criterion 8
T[":Duet history picks one of the recent documents, most recent first"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "First", content = "one" }), { "shown", false })
  eq(show(bridge, { title = "Second", content = "two" }), { "shown", false })
  e.normal_mode(child)
  e.type(child, ":Duet history<CR>")
  e.wait_for_screen(child, "Type number and <Enter>")
  local items = {}
  for _, row in ipairs(e.screen_lines(child)) do
    local n, title = row:match("^(%d+): document +%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d  (.-)%s*$")
    if n then
      items[#items + 1] = n .. ": " .. title
    end
  end
  eq(items, { "1: Second", "2: First" })
  e.type(child, "2<CR>")
  eq(e.where(child).name, "duet://show/First")
  eq(e.notes(child), {})
end

-- Criterion 6
T["show.layout = 'float': the document floats with its title and takes the focus"] = function()
  e.setup(child, { show = { layout = "float", float = { width = 50, height = 12, border = "single" } } })
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Plan", content = "step 1" }), { "shown", false })
  local got = child.lua([[
    local cfg = vim.api.nvim_win_get_config(0)
    return {
      name = vim.api.nvim_buf_get_name(0),
      relative = cfg.relative,
      size = { cfg.width, cfg.height },
      border = cfg.border,
      title = cfg.title,
    }
  ]])
  eq(got, {
    name = "duet://show/Plan",
    relative = "editor",
    size = { 50, 12 },
    border = { "┌", "─", "┐", "│", "┘", "─", "└", "│" },
    title = { { " Plan " } },
  })
  e.type(child, "q")
  eq(e.where(child).terminal, true)
end

---The widths of the current tab's windows, left to right.
---@return integer[]
local function widths()
  return child.lua([[
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      out[#out + 1] = vim.api.nvim_win_get_width(win)
    end
    return out
  ]])
end

-- Issue #291, criteria 1, 4 and 5
T["a document goes in the start screen's window, not right of the terminal; q puts the main area back"] = function()
  -- As a dashboard plugin draws one, in the only window.
  e.cmd(child, "setlocal buftype=nofile bufhidden=wipe")
  e.cmd(child, "call setline(1, 'Welcome')")
  e.cmd(child, "setfiletype snacks_dashboard")
  local bridge = open_and_connect()
  local before = widths()
  eq(#before, 2)

  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].buftype }, { 2, "Summary", "terminal" })
  eq(widths(), before)
  eq(e.where(child).terminal, true)
  e.wait_for_mode(child, "t")

  e.normal_mode(child)
  e.type(child, "<C-w>h")
  e.type(child, "q")
  wins = windows()
  eq({ #wins, wins[1].name, wins[1].buftype, wins[2].buftype }, { 2, "", "", "terminal" })
  eq(widths(), before)
  eq(e.notes(child), {})
end

-- Issue #291, criterion 3
T["with a file explorer and the terminal, the document opens between them"] = function()
  e.cmd(child, "setlocal buftype=nofile winfixwidth")
  e.cmd(child, "setfiletype neo-tree")
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  local wins = windows()
  eq({ #wins, wins[2].name, wins[3].buftype }, { 3, "Summary", "terminal" })
  eq(e.where(child).terminal, true)
end

-- Issue #844, criteria 1, 2 and 3
T["with an explorer, the code and the terminal, the document takes the code's place; q gives it back"] = function()
  e.setup(child, { terminal = { split = { width = 50 } } })
  e.edit(child, "src/other.lua", e.numbered(3))
  e.edit(child, "src/main.lua", e.numbered(200))
  e.cmd(child, "normal! 120Gzt5j")
  e.cmd(child, "topleft 20vnew")
  e.cmd(child, "setlocal buftype=nofile winfixwidth")
  e.cmd(child, "setfiletype neo-tree")
  e.cmd(child, "wincmd p")
  local code = child.api.nvim_get_current_win()
  local bridge = open_and_connect()
  local before = widths()
  eq(#before, 3)
  local view = child.lua_get("vim.api.nvim_win_call(..., vim.fn.winsaveview)", { code })
  eq(view.lnum, 125)

  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].name, wins[3].buftype }, { 3, "", "Summary", "terminal" })
  eq(widths(), before)
  eq(e.where(child).terminal, true)
  e.wait_for_mode(child, "t")

  e.normal_mode(child)
  e.type(child, "<C-w>h")
  e.type(child, "q")
  local back = child.lua([[
    return {
      win = vim.api.nvim_get_current_win(),
      name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"),
      line = vim.fn.line("."),
      top = vim.fn.line("w0"),
      alt = vim.fn.fnamemodify(vim.fn.bufname("#"), ":t"),
    }
  ]])
  eq(back, { win = code, name = "main.lua", line = 125, top = view.topline, alt = "other.lua" })
  eq(widths(), before)

  -- The next document takes the code window again.
  eq(show(bridge, { title = "Next", content = "more" }), { "shown", false })
  wins = windows()
  eq({ #wins, wins[2].name }, { 3, "Next" })
  eq(widths(), before)
  eq(e.notes(child), {})
end

-- Issue #844, criterion 4
T["open_file and a followed link open the file in the document's window"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  e.open_agent(child, "see lib/util.lua:7 now")
  current = e.start_bridge(child, { session = e.session(child).id })
  current:initialize()
  local bridge = current

  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  eq(windows()[1].name, "Summary")
  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 12 }), { "opened lib/util.lua:12", false })
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].buftype }, { 2, "util.lua", "terminal" })
  eq(child.lua_get([[vim.tbl_map(function(entry) return entry.title end, require("duet.show").list())]]), { "Summary" })

  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  eq(windows()[1].name, "Summary")
  e.normal_mode(child)
  e.search(child, "lib/util.lua")
  e.type(child, "gf")
  wins = windows()
  eq({ #wins, wins[1].name, wins[2].buftype }, { 2, "util.lua", "terminal" })
  eq({ e.where(child).line, e.where(child).terminal }, { 7, false })
  eq(child.lua_get([[vim.tbl_map(function(entry) return entry.title end, require("duet.show").list())]]), { "Summary" })
end

-- Issue #847: from the agent's side of the tab, a file opened over the document comes from the code
-- the document hides.
T["after open_file or a followed link in the document's window, CTRL-^ and CTRL-O go to the code it hid"] = function()
  e.write_file(child, "docs/plan.md", { "# Plan" })
  e.write_file(child, "lib/util.lua", e.numbered(30))
  e.edit(child, "src/main.lua", e.numbered(50))
  e.type(child, "20G")
  local code = child.api.nvim_get_current_win()
  e.open_agent(child, "see lib/util.lua:7 now")
  current = e.start_bridge(child, { session = e.session(child).id })
  current:initialize()
  local bridge = current

  ---In the code window, press `key`; the file it shows then, and its line.
  local function press(key)
    e.type(child, key)
    local at = e.where(child)
    eq(at.win, code)
    return { vim.fn.fnamemodify(at.name, ":t"), at.line }
  end
  ---Show `doc`, open lib/util.lua over it with `open`, and go to its window.
  local function over(doc, open)
    eq(show(bridge, doc), { "shown", false })
    eq(child.lua_get("require('duet.show').is_document_window(...)", { code }), true)
    open()
    child.api.nvim_set_current_win(code)
    eq(vim.fn.fnamemodify(e.where(child).name, ":t"), "util.lua")
  end
  local function open_file()
    eq(call(bridge, "open_file", { path = "lib/util.lua", line = 12 }), { "opened lib/util.lua:12", false })
    e.normal_mode(child)
  end
  local function follow()
    e.normal_mode(child)
    e.search(child, "lib/util.lua")
    e.type(child, "gf")
  end
  local content = { title = "Summary", content = "# Changes" }
  local file = { title = "Plan", path = "docs/plan.md" }
  for _, doc in ipairs({ content, file }) do
    for _, open in ipairs({ open_file, follow }) do
      for _, key in ipairs({ "<C-^>", "<C-o>" }) do
        over(doc, open)
        eq(press(key), { "main.lua", 20 })
        child.cmd("wincmd l")
      end
    end
  end
  eq(#windows(), 2)
  local titles = child.lua_get([[vim.tbl_map(function(entry) return entry.title end, require("duet.show").list())]])
  eq(titles, { "Plan", "Summary" })
  eq(e.notes(child), {})
end

-- Issue #845: with the split layout, a document that took the tab's only code window leaves the
-- file it hides to the context, the note jumps and :Duet annotate.

---The notes of the project, as `place: text`, in the order they are sent.
---@return string[]
local function note_places()
  return child.lua([[
    local n = require("duet.notes")
    local store = n.store(n.root())
    return vim.tbl_map(function(a)
      return ("%s:%d: %s"):format(a.file, a.start_line, a.text)
    end, store and store:list() or {})
  ]])
end

---Add a note on line `line` of the current buffer with `:Duet note add`.
---@param line integer
---@param text string
local function add_note(line, text)
  local before = #note_places()
  e.type(child, line .. "G", ":Duet note add<CR>")
  e.type(child, text, "<C-s>")
  if not h.wait(function()
    return #note_places() > before
  end, e.TIMEOUT) then
    error("the note was not saved", 2)
  end
end

---Edit src/other.lua (a note on line 4) and src/main.lua (a note on line 30, the cursor on
---line 20), run `:Duet`, then show a document, which takes the code window's place.
---@return duet.e2e.Bridge bridge
---@return integer doc the document's window, the code window it took
local function hide_code()
  e.edit(child, "src/other.lua", e.numbered(10))
  add_note(4, "fix other")
  e.edit(child, "src/main.lua", e.numbered(50))
  add_note(30, "fix main")
  e.type(child, "20G")
  local code = child.api.nvim_get_current_win()
  local bridge = open_and_connect()
  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].buftype }, { 2, "Summary", "terminal" })
  eq(child.api.nvim_win_get_buf(code) == child.fn.bufnr("duet://show/Summary"), true)
  return bridge, code
end

---Wait until a review shows a document; return its buffer's name and lines.
---@return string name
---@return string[] lines
local function wait_annotate_review()
  if not h.wait(function()
    return child.lua_get("require('duet.review.ui').current() ~= nil")
  end, e.TIMEOUT) then
    error(("no review opened: %s"):format(vim.inspect(e.notes(child))), 2)
  end
  return child.lua_get("vim.api.nvim_buf_get_name(0)"), child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)")
end

---The current window's alternate file, by its name.
---@return string
local function alternate()
  return child.lua_get([[vim.fn.fnamemodify(vim.fn.bufname("#"), ":t")]])
end

---Wait until a notification is `msg`; return its level.
---@param msg string
---@return integer level
local function wait_note(msg)
  local level
  if
    not h.wait(function()
      for _, note in ipairs(e.notes(child)) do
        if note.msg == "[duet] " .. msg then
          level = note.level
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("no notification %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
  return level
end

-- Issue #845, criteria 1 and 2
T["a document in the only code window: get_context and a send read the file it hides"] = function()
  local bridge = hide_code()
  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nsrc/main.lua:L20\n```lua\nline 20\n```", false })
  eq(call(bridge, "get_context", { include = { "file" } }), { "file: src/main.lua", false })
  -- From the agent's terminal: {visible} has nothing, as no window shows the file.
  e.cmd(child, "Duet send Look at {file}, {this}{visible}")
  e.wait_for_event(child, "submit")
  local record = e.record(child)
  eq(record:find("Look at src/main.lua, src/main.lua:L20", 1, true) ~= nil, true)
  eq(record:find("line ", 1, true), nil)
  eq(e.notes(child), {})
end

-- Issue #845, criterion 3
T["a document in the only code window: :Duet note next opens the note in the document's window"] = function()
  local _, doc = hide_code()
  e.normal_mode(child)
  -- From the file it hides and its cursor (line 20): the note on line 30.
  e.cmd(child, "Duet note next")
  local at = e.where(child)
  eq({ at.win, vim.fn.fnamemodify(at.name, ":t"), at.line }, { doc, "main.lua", 30 })
  -- The window's alternate file is its own again, never the document.
  eq(alternate(), "other.lua")
  eq(child.lua_get("require('duet.show').is_document_window(...)", { doc }), false)
  eq(child.lua_get([[vim.tbl_map(function(entry) return entry.title end, require("duet.show").list())]]), { "Summary" })
  eq(#windows(), 2)
  -- A code window now: the next note's file opens there too.
  e.cmd(child, "Duet note next")
  at = e.where(child)
  eq({ at.win, vim.fn.fnamemodify(at.name, ":t"), at.line }, { doc, "other.lua", 4 })
  eq(#windows(), 2)
  eq(e.notes(child), {})
end

-- Issue #845, criterion 3: a note in another file
T["a document in the only code window: :Duet note prev opens another file's note in its window"] = function()
  local _, doc = hide_code()
  e.normal_mode(child)
  -- Before line 20 of src/main.lua there is none: back to the last, in src/other.lua.
  e.cmd(child, "Duet note prev")
  local at = e.where(child)
  eq({ at.win, vim.fn.fnamemodify(at.name, ":t"), at.line }, { doc, "other.lua", 4 })
  eq(child.lua_get([[vim.tbl_map(function(entry) return entry.title end, require("duet.show").list())]]), { "Summary" })
  wait_note("notes: back at the last note")
  -- The jump came from the file the document hid, at its cursor: CTRL-^ and CTRL-O lead there.
  eq(alternate(), "main.lua")
  e.type(child, "<C-o>")
  at = e.where(child)
  eq({ at.win, vim.fn.fnamemodify(at.name, ":t"), at.line }, { doc, "main.lua", 20 })
end

-- Issue #845, review: from inside the document, its own cursor and buffer count, as before
T["a document in the only code window: from inside it, the context and note jumps start from the document"] = function()
  e.write_file(child, "docs/plan.md", { "# Plan", "", "text" })
  local bridge, doc = hide_code()
  eq(show(bridge, { title = "Plan", path = "docs/plan.md" }), { "shown", false })
  e.normal_mode(child)
  e.type(child, "<C-w>h")
  eq(e.where(child).win, doc)
  e.cmd(child, "Duet send Look at {file}")
  e.wait_for_event(child, "submit")
  eq(e.record(child):find("Look at docs/plan.md", 1, true) ~= nil, true)
  eq(e.record(child):find("main.lua", 1, true), nil)
  -- No note in docs/plan.md: the first one, opened there without making the document the
  -- alternate file.
  e.cmd(child, "Duet note next")
  local at = e.where(child)
  eq({ at.win, vim.fn.fnamemodify(at.name, ":t"), at.line }, { doc, "main.lua", 30 })
  eq(alternate(), "other.lua")
  eq(child.lua_get("require('duet.show').is_document_window(...)", { doc }), false)
end

-- Issue #845, criterion 4
T["a document in the only code window: :Duet annotate from the terminal reviews the file it hides"] = function()
  hide_code()
  e.cmd(child, "Duet annotate")
  local name, lines = wait_annotate_review()
  eq({ name, lines }, { "duet://doc/src/main.lua", e.numbered(50) })
end

-- Issue #845, criterion 5
T["with a second code window, the context, note jumps and annotate use it, not the hidden file"] = function()
  e.edit(child, "src/other.lua", e.numbered(10))
  add_note(4, "fix other")
  e.type(child, "2G")
  e.cmd(child, "vsplit src/main.lua")
  add_note(30, "fix main")
  e.type(child, "20G")
  local bridge = open_and_connect()
  eq(show(bridge, { title = "Summary", content = "# Changes" }), { "shown", false })
  local wins = windows()
  eq({ #wins, wins[1].name, wins[2].name, wins[3].buftype }, { 3, "Summary", "other.lua", "terminal" })

  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nsrc/other.lua:L2\n```lua\nline 2\n```", false })
  e.normal_mode(child)
  e.cmd(child, "Duet note next")
  local at = e.where(child)
  eq({ vim.fn.fnamemodify(at.name, ":t"), at.line }, { "other.lua", 4 })
  eq(windows()[1].name, "Summary")
  e.cmd(child, "Duet annotate")
  local name = wait_annotate_review()
  eq(name, "duet://doc/src/other.lua")
end

-- Issue #845, criterion 6
T["with the hidden buffer wiped, the context, note jumps and annotate find no file, as before"] = function()
  local bridge = hide_code()
  child.lua([[vim.cmd.bwipeout(vim.fn.bufnr("src/main.lua"))]])
  eq(call(bridge, "get_context", { include = { "this" } }), { "No file is open in the editor.", false })
  e.cmd(child, "Duet note next")
  eq(wait_note("notes: no window to open the note's file in"), vim.log.levels.ERROR)
  e.cmd(child, "Duet annotate")
  eq(wait_note("annotate: no buffer to annotate: give a path"), vim.log.levels.ERROR)
  eq(windows()[1].name, "Summary")
end

-- Criterion 5
T["bad arguments are an error result and nothing is shown"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  local bridge = open_and_connect()

  eq(show(bridge, { title = "x" }), { "show: give exactly one of content and path", true })
  eq(show(bridge, { title = "", content = "x" }), { "show: title must be a non-empty string", true })
  eq(show(bridge, { title = "x", content = "a", path = "b" }), { "show: give exactly one of content and path", true })
  eq(
    show(bridge, { title = "x", path = "nope.md" }),
    { "show: no such file: " .. vim.fs.joinpath(child.project, "nope.md"), true }
  )
  eq(show(bridge, { title = "x", content = 3 }), { "show: content must be a string", true })
  eq(#windows(), 2)
  eq(e.where(child).terminal, true)
end

-- Issue #292: a file with a swap file (another Neovim edits it, or a session crashed).
T["path of a file with a swap file shows a read-only copy, with a warning and no prompt"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  -- A dos file with a BOM, ending in a blank line: the copy reads as a buffer would, without
  -- them, and keeps the blank line.
  e.write_file(child, "docs/design.md", { "\239\187\191# Design\r", "\r", "text\r", "\r" })
  -- Leave a swap file for it, as another Neovim would, with 'swapfile' on.
  child.lua([[
    _G.swap_dir = vim.fn.stdpath("state") .. "/test-swap/"
    vim.fn.mkdir(_G.swap_dir, "p")
    vim.o.directory = _G.swap_dir .. "/"
    vim.o.swapfile = true
    vim.o.updatecount = 200
    vim.cmd("split docs/design.md")
    vim.cmd.preserve()
    local swap = vim.fn.swapname("%")
    local copy = vim.fn.readblob(swap)
    vim.cmd("bwipeout!")
    vim.fn.writefile(copy, swap)
    _G.swaps = function()
      local got = {}
      for _, name in ipairs(vim.fn.readdir(_G.swap_dir)) do
        got[name] = vim.fn.readblob(_G.swap_dir .. name)
      end
      return got
    end
    _G.before = _G.swaps()
    vim.cmd("messages clear")
  ]])
  local bridge = open_and_connect()

  eq(show(bridge, { title = "Design", path = "docs/design.md" }), { "shown", false })
  local doc = document("Design")
  eq({ doc.lines, doc.filetype, doc.buftype, doc.shown }, { { "# Design", "", "text", "" }, "markdown", "nofile", 1 })
  eq(child.lua_get([[vim.bo[vim.fn.bufnr("duet://show/Design")].modifiable]]), false)
  eq(
    vim.tbl_filter(function(note)
      return note.msg:find("swap file", 1, true) ~= nil
    end, e.notes(child)),
    {
      {
        msg = "[duet] show: docs/design.md has a swap file (another Neovim, or a crashed session); "
          .. "showing a read-only copy. :edit it to recover or delete the swap file",
        level = vim.log.levels.WARN,
      },
    }
  )
  -- No ATTENTION prompt or E325, no buffer of the file left, the swap file as it was.
  e.wait_for_mode(child, "t")
  local messages = child.fn.execute("messages")
  eq({ messages:find("E325", 1, true), messages:find("ATTENTION", 1, true) }, { nil, nil })
  eq(child.lua_get([[vim.fn.bufexists(vim.fn.getcwd() .. "/docs/design.md")]]), 0)
  eq(child.lua_get("vim.deep_equal(_G.swaps(), _G.before)"), true)
end

return T
