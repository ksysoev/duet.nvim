-- Acceptance tests of file links in the agent's terminal (issue #104): the reference forms
-- `gf` opens, the keys (<CR>, ]l, [l), a reference wrapped across rows, how a path resolves,
-- what opening does (cursor, view, flash, jumplist), OSC 8 hyperlinks, `links.highlight`
-- and the health check of the click. Window choice is in test_links_window.lua, the mouse in
-- test_links_mouse.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local WARN = vim.log.levels.WARN

local T = MiniTest.new_set()

---Record the flashes of opened links in the child (`_G.flashes`): each call of vim.hl.range()
---with `DuetLinkFlash`, with the buffer's name, the range, and whether the highlight is on the
---buffer right after it. The flash goes after 300 ms, which a slow runner may miss when it polls.
---@param child table
local function record_flashes(child)
  child.lua([[
    _G.flashes = {}
    local range = vim.hl.range
    vim.hl.range = function(buf, ns, group, start, finish, opts)
      local result = range(buf, ns, group, start, finish, opts)
      if group == "DuetLinkFlash" then
        table.insert(_G.flashes, {
          name = vim.api.nvim_buf_get_name(buf),
          start = start,
          finish = finish,
          shown = #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0,
        })
      end
      return result
    end
  ]])
end

-- Criterion 1 ------------------------------------------------------------------------

-- { form, what the agent prints, where the cursor goes, file opened, line, column }. `%ROOT%`
-- is the project directory, `~` HOME. Without a column, the cursor goes to the first non-blank:
-- the lines a form points to are indented by two spaces (see `indented`), so that is column 3.
local FORMS = {
  { "path:line", "see lua/a.lua:12 now", "lua/a.lua", "lua/a.lua", 12, 3 },
  { "path:line:col", "see lua/a.lua:12:5 now", "lua/a.lua", "lua/a.lua", 12, 5 },
  { "a line range", "see lua/a.lua:12-20 now", "lua/a.lua", "lua/a.lua", 12, 3 },
  { "#L10", "see lua/a.lua#L12 now", "lua/a.lua", "lua/a.lua", 12, 3 },
  { "@path (lines a-b)", "@lua/a.lua (lines 12-20)", "lua/a.lua", "lua/a.lua", 12, 3 },
  { "a backticked path", "run `Makefile` first", "Makefile", "Makefile", 1, 1 },
  { "a grep/rg match line", "lua/a.lua:12:5:line 12", "lua/a.lua", "lua/a.lua", 12, 5 },
  { "a grep/rg -C context line", "lua/a.lua:12:line 12\nlua/a.lua-13-line 13", "lua/a.lua-13", "lua/a.lua", 13, 3 },
  { "a Python traceback line", '  File "py/m.py", line 12, in f', "py/m.py", "py/m.py", 12, 3 },
  { "a file:// URI", "see file://%ROOT%/lua/a.lua#L12 now", "file://", "lua/a.lua", 12, 3 },
  { "a ~-relative path", "see ~/notes.lua:3 now", "~/notes.lua", "~/notes.lua", 3, 3 },
  { "an absolute path", "see %ROOT%/lua/a.lua:12 now", "%ROOT%/lua/a.lua", "lua/a.lua", 12, 3 },
  { "a reference wrapped in punctuation", "(see lua/a.lua:12).", "lua/a.lua", "lua/a.lua", 12, 3 },
}

---`n` numbered lines (`line 1`, …) with the lines the forms point to (3, 12 and 13) indented by
---two spaces.
---@param n integer
---@return string[]
local function indented(n)
  local lines = e.numbered(n)
  for _, i in ipairs({ 3, 12, 13 }) do
    if lines[i] then
      lines[i] = "  " .. lines[i]
    end
  end
  return lines
end

local forms, forms_child = e.new_set({ parametrize = FORMS })
T["gf on a reference"] = forms

forms["opens %s at its line and column"] = function(_, text, needle, file, line, col)
  local child = forms_child
  local home = child.lua_get("vim.env.HOME")
  e.write_file(child, "lua/a.lua", indented(40))
  e.write_file(child, "py/m.py", indented(40))
  e.write_file(child, "Makefile", { "all:" })
  vim.fn.writefile(indented(10), home .. "/notes.lua")
  local root = child.project
  e.open_agent(child, (text:gsub("%%ROOT%%", root)))
  e.normal_mode(child)
  e.search(child, (needle:gsub("%%ROOT%%", root)))
  e.type(child, "gf")
  local want = file:find("^~/") and (home .. file:sub(2)) or vim.fs.joinpath(root, file)
  local at = e.where(child)
  eq({ at.name, at.line, at.col, at.terminal }, { want, line, col, false })
  eq(e.notes(child), {})
end

-- Criterion 2 ------------------------------------------------------------------------

local keys, keys_child = e.new_set()
T["keys"] = keys

---The cursor position `{ row, col }` (as nvim_win_get_cursor() gives it) of the first
---`needle` in the terminal.
---@param child table
---@param needle string
---@return integer[]
local function position_of(child, needle)
  for row, line in ipairs(e.terminal_lines(child)) do
    local col = line:find(needle, 1, true)
    if col then
      return { row, col - 1 }
    end
  end
  error("not in the terminal: " .. needle)
end

---The cursor position in the current window.
---@param child table
---@return integer[]
local function cursor(child)
  return child.api.nvim_win_get_cursor(0)
end

keys["<CR> opens the link under the cursor"] = function()
  local child = keys_child
  e.write_file(child, "lua/a.lua", e.numbered(40))
  e.open_agent(child, "see lua/a.lua:7 now")
  e.normal_mode(child)
  e.search(child, "lua/a.lua")
  e.type(child, "<CR>")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { child.project .. "/lua/a.lua", 7, false })
  eq(e.notes(child), {})
end

keys["<CR> moves down where there is no link, with a count"] = function()
  local child = keys_child
  e.open_agent(child, "nothing here\nnext line\nthird line\nfourth line")
  e.normal_mode(child)
  e.search(child, "nothing")
  local row = cursor(child)[1]
  e.type(child, "<CR>")
  eq({ e.where(child).terminal, cursor(child)[1] }, { true, row + 1 })
  e.type(child, "2<CR>")
  eq({ e.where(child).terminal, cursor(child)[1] }, { true, row + 3 })
  eq(e.notes(child), {})
end

keys["]l and [l move between links, with a count, past a missing file"] = function()
  local child = keys_child
  for _, name in ipairs({ "a", "b", "c" }) do
    e.write_file(child, "lua/" .. name .. ".lua", e.numbered(5))
  end
  e.open_agent(child, "start\nfirst lua/a.lua:1\nmissing/nope.lua:2 gone\nsecond lua/b.lua:2\nthird lua/c.lua:3")
  e.normal_mode(child)
  e.type(child, "gg")
  local a, b, c = position_of(child, "lua/a.lua"), position_of(child, "lua/b.lua"), position_of(child, "lua/c.lua")
  e.type(child, "]l")
  eq(cursor(child), a)
  e.type(child, "]l")
  eq(cursor(child), b)
  e.type(child, "[l")
  eq(cursor(child), a)
  e.type(child, "2]l")
  eq(cursor(child), c)
  e.type(child, "2[l")
  eq(cursor(child), a)
  eq(e.notes(child), {})
  e.type(child, "G", "]l")
  eq(e.notes(child), { { msg = "[duet] links: no next link in the visible output", level = WARN } })
  eq(e.where(child).terminal, true)
end

-- Criterion 3 ------------------------------------------------------------------------

-- The terminal's width in the e2e layout: the agent's window on the right, 80 columns.
local COLUMNS = 80

local wrap, wrap_child = e.new_set({ parametrize = { { "head", "lua/a.lua:" }, { "tail", "25 after" } } })
T["a reference wrapped across rows (#45)"] = wrap

wrap["opens from its %s"] = function(_, needle)
  local child = wrap_child
  e.write_file(child, "lua/a.lua", e.numbered(40))
  -- `lua/a.lua:25` starts 10 cells before the right edge: `lua/a.lua:` ends the row and
  -- `25` starts the next one.
  e.open_agent(child, ("x"):rep(COLUMNS - 11) .. " lua/a.lua:25 after")
  eq(e.wait_for_info(child).columns, COLUMNS)
  local lines = e.terminal_lines(child)
  local head = vim.iter(ipairs(lines)):find(function(_, line)
    return vim.endswith(line, " lua/a.lua:")
  end)
  if not head then
    error("no row ends with ' lua/a.lua:' in:\n" .. table.concat(lines, "\n"))
  end
  eq(vim.startswith(lines[head + 1], "25 after"), true)
  e.normal_mode(child)
  e.search(child, needle)
  e.type(child, "gf")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { child.project .. "/lua/a.lua", 25, false })
  eq(e.notes(child), {})
end

-- Criterion 4 ------------------------------------------------------------------------

local resolve, resolve_child = e.new_set()
T["a path"] = resolve

resolve["relative to the project root opens"] = function()
  local child = resolve_child
  e.write_file(child, "lua/a.lua", e.numbered(10))
  e.open_agent(child, "see lua/a.lua:3 now")
  eq(e.session(child).root, child.project)
  e.normal_mode(child)
  e.search(child, "lua/a.lua")
  e.type(child, "gf")
  eq({ e.where(child).name, e.where(child).line }, { child.project .. "/lua/a.lua", 3 })
  eq(e.notes(child), {})
end

-- The session's root is always the git root that contains the working directory
-- (terminal.root()), so the resolver's fallback from the project root to the containing git
-- root can't be reached through :Duet; tests/test_links_parse.lua covers it (resolve()).
resolve["relative to the session's git root, from a subdirectory, opens"] = function()
  local child = resolve_child
  local repo = e.git_repo(child, "repo")
  e.write_file(child, "repo/top.lua", e.numbered(10))
  e.write_file(child, "repo/sub/x.lua", e.numbered(10))
  e.cmd(child, "cd repo/sub")
  e.open_agent(child, "see top.lua:4 now")
  eq(e.session(child).root, repo)
  e.normal_mode(child)
  e.search(child, "top.lua")
  e.type(child, "gf")
  eq({ e.where(child).name, e.where(child).line }, { repo .. "/top.lua", 4 })
  eq(e.notes(child), {})
end

resolve["to a missing file gives a message"] = function()
  local child = resolve_child
  e.open_agent(child, "see missing/nope.lua:3 now")
  e.normal_mode(child)
  e.search(child, "missing")
  e.type(child, "gf")
  eq(e.where(child).terminal, true)
  eq(e.notes(child), { { msg = "[duet] links: no such file 'missing/nope.lua'", level = WARN } })
end

resolve["to a file whose BufReadPre errors gives one line, the error in duet.log (#191)"] = function()
  local child = resolve_child
  e.write_file(child, "bad.lua", e.numbered(3))
  child.lua([[
    vim.api.nvim_create_autocmd("BufReadPre", {
      pattern = "*/bad.lua",
      callback = function()
        error("bad file")
      end,
    })
  ]])
  e.open_agent(child, "see bad.lua:2 now")
  e.normal_mode(child)
  e.search(child, "bad.lua")
  -- Typed without e.type, which fails on any error message.
  child.api.nvim_input("gf")
  eq(
    h.wait(function()
      return #e.notes(child) > 0
    end),
    true
  )
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, WARN)
  eq(notes[1].msg:find("\n", 1, true), nil)
  eq(notes[1].msg:match("^%[duet%] links: cannot open 'bad%.lua': .*: bad file$") ~= nil, true)
  local file = assert(io.open(vim.fs.joinpath(child.log_dir, "duet.log"), "rb"))
  local log = file:read("*a")
  file:close()
  eq(log:find("BufReadPre Autocommands", 1, true) ~= nil, true)
  eq(log:find("stack traceback:", 1, true) ~= nil, true)
end

resolve["to a file whose BufReadPre errors, from the float, leaves the code window as it was (#282)"] = function()
  local child = resolve_child
  e.write_file(child, "bad.lua", e.numbered(3))
  e.edit(child, "a.lua", e.numbered(5))
  local code = child.api.nvim_get_current_win()
  child.lua([[
    vim.api.nvim_create_autocmd("BufReadPre", {
      pattern = "*/bad.lua",
      callback = function()
        error("bad file")
      end,
    })
  ]])
  e.open_agent(child, "see bad.lua:2 now", { terminal = { layout = "float" } })
  e.normal_mode(child)
  e.search(child, "bad.lua")
  -- Typed without e.type, which fails on any error message.
  child.api.nvim_input("gf")
  eq(
    h.wait(function()
      return #e.notes(child) > 0
    end),
    true
  )
  eq(e.notes(child)[1].msg:find("[duet] links: cannot open 'bad.lua'", 1, true) ~= nil, true)
  -- The code window shows a.lua again, not an empty read-only bad.lua, and no buffer is
  -- left for bad.lua; the float is back.
  eq(e.buffer_lines(child, "a.lua"), e.numbered(5))
  eq(
    child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...)), ':t')", { code }),
    "a.lua"
  )
  eq(child.lua_get("vim.fn.bufnr(vim.fn.getcwd() .. '/bad.lua')"), -1)
  eq({ e.session(child).visible, e.where(child).terminal }, { true, true })
end

resolve["to a directory opens it"] = function()
  local child = resolve_child
  e.write_file(child, "lua/dir/x.lua", { "x" })
  e.open_agent(child, "see lua/dir for more")
  e.normal_mode(child)
  e.search(child, "lua/dir")
  -- Typed without e.type, which fails on any error message: netrw, which shows the
  -- directory, leaves one of its own (E31) as it maps its keys.
  child.api.nvim_input("gf")
  eq(
    h.wait(function()
      return not e.where(child).terminal
    end),
    true
  )
  local at = e.where(child)
  eq({ vim.fs.normalize(at.name), at.terminal }, { child.project .. "/lua/dir", false })
  eq(e.notes(child), {})
end

-- What a refused link must leave as it was: the windows, the current one and the buffers.
local function editor_state(child)
  return child.lua_get([[{ wins = vim.api.nvim_tabpage_list_wins(0), cur = vim.api.nvim_get_current_win(),
    bufs = vim.api.nvim_list_bufs() }]])
end

-- `:edit` of a FIFO would block the editor until a writer closes it (#615).
resolve["to a FIFO gives a message and changes nothing"] = function()
  local child = resolve_child
  e.edit(child, "a.lua", e.numbered(3))
  h.run({ "mkfifo", child.project .. "/pipe.lua" })
  e.open_agent(child, "see pipe.lua:2 now")
  e.normal_mode(child)
  e.search(child, "pipe.lua")
  local before = editor_state(child)
  e.type(child, "gf")
  eq(e.notes(child), { { msg = "[duet] links: cannot open 'pipe.lua': not a regular file", level = WARN } })
  eq(editor_state(child), before)
  eq(e.where(child).terminal, true)
end

resolve["to a character device gives a message and changes nothing"] = function()
  local child = resolve_child
  e.open_agent(child, "see /dev/null:1 now")
  e.normal_mode(child)
  e.search(child, "/dev/null")
  local before = editor_state(child)
  e.type(child, "gf")
  eq(e.notes(child), { { msg = "[duet] links: cannot open '/dev/null': not a regular file", level = WARN } })
  eq(editor_state(child), before)
end

-- Criterion 5 ------------------------------------------------------------------------

local after, after_child = e.new_set()
T["after opening"] = after

after["the cursor is on the line, centred, and the line flashes"] = MiniTest.new_set({
  parametrize = { { "a line", "lua/a.lua:100", 100, 100 }, { "a range", "lua/a.lua:100-104", 100, 104 } },
})

after["the cursor is on the line, centred, and the line flashes"]["for %s"] = function(_, ref, first, last)
  local child = after_child
  e.write_file(child, "lua/a.lua", e.numbered(200))
  -- The code window shows the line already, near its top: Neovim leaves the view as it is,
  -- so only duet's `zz` centres it.
  e.cmd(child, "edit lua/a.lua")
  e.cmd(child, "90")
  e.cmd(child, "normal! zt")
  local code = child.api.nvim_get_current_win()
  e.open_agent(child, "see " .. ref .. " now")
  local view = "{ vim.fn.line('w0', ...), vim.fn.line('w$', ...) }"
  local shown = child.lua_get(view, { code })
  eq({ shown[1], shown[2] >= last }, { 90, true })
  record_flashes(child)
  e.normal_mode(child)
  e.search(child, ref)
  e.type(child, "gf")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { child.project .. "/lua/a.lua", first, false })
  -- Centred: the line is in the middle row of the window, as after `zz`.
  local centre = child.lua_get("{ row = vim.fn.winline(), height = vim.api.nvim_win_get_height(0) }")
  eq({ e.where(child).win, math.abs(centre.row - math.ceil(centre.height / 2)) <= 1 }, { code, true })
  eq(child.lua_get("_G.flashes"), {
    { name = at.name, start = { first - 1, 0 }, finish = { last - 1, 0 }, shown = true },
  })
  eq(child.fn.hlexists("DuetLinkFlash"), 1)
end

-- "in the same file" is the variant that checks duet's own jump (m'): Neovim's :edit records
-- the jump when the file changes, so "from another file" passes without it and checks the
-- user's path only.
after["<C-o> in the code window goes back"] = MiniTest.new_set({
  parametrize = { { "in the same file", "lua/a.lua" }, { "from another file", "lua/b.lua" } },
})

after["<C-o> in the code window goes back"]["%s"] = function(_, from)
  local child = after_child
  e.write_file(child, "lua/a.lua", e.numbered(200))
  e.write_file(child, "lua/b.lua", e.numbered(200))
  e.cmd(child, "edit " .. from)
  e.cmd(child, "42")
  e.open_agent(child, "see lua/a.lua:100 now")
  e.normal_mode(child)
  e.search(child, "lua/a.lua")
  e.type(child, "gf")
  eq({ e.where(child).name, e.where(child).line }, { child.project .. "/lua/a.lua", 100 })
  e.type(child, "<C-o>")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { child.project .. "/" .. from, 42, false })
end

-- Criterion 8 ------------------------------------------------------------------------

local osc8, osc8_child = e.new_set()
T["OSC 8"] = osc8

-- Open the agent printing `text`, with a hyperlink in it, and wait until Neovim has reported
-- it. Whether Neovim itself reports the hyperlink: the case's own TermRequest autocmd, made
-- before the agent prints, records an OSC 8 sequence reported with the cursor (which duet
-- needs to place it). Only a Neovim that reports none skips the case.
local function osc8_agent(child, text)
  child.lua([[
    _G.osc8_reported = false
    vim.api.nvim_create_autocmd("TermRequest", {
      callback = function(ev)
        local data = ev.data
        if type(data) == "table" and type(data.sequence) == "string" and data.cursor then
          _G.osc8_reported = _G.osc8_reported or vim.startswith(data.sequence, "\27]8;")
        end
      end,
    })
  ]])
  e.open_agent(child, text)
  if not h.wait(function()
    return child.lua_get("_G.osc8_reported")
  end) then
    MiniTest.skip("TermRequest does not report OSC 8 on Neovim " .. tostring(child.lua_get("tostring(vim.version())")))
  end
end

osc8["a hyperlink the agent prints opens with gf"] = function()
  local child = osc8_child
  e.write_file(child, "lua/a.lua", e.numbered(40))
  local uri = "file://" .. child.project .. "/lua/a.lua#L12"
  osc8_agent(child, "see \27]8;;" .. uri .. "\27\\click here\27]8;;\27\\ now")
  e.normal_mode(child)
  e.search(child, "click here")
  -- duet reads the hyperlink's text from the buffer a moment after the agent printed it:
  -- wait until the link under the cursor is the hyperlink's.
  local ready = h.wait(function()
    return child.lua_get([[(function()
      local win = vim.api.nvim_get_current_win()
      local cursor = vim.api.nvim_win_get_cursor(win)
      local link = require("duet.links").at(win, cursor[1], cursor[2] + 1)
      return link ~= nil and link.line == 12
    end)()]])
  end)
  eq(ready, true)
  e.type(child, "gf")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { child.project .. "/lua/a.lua", 12, false })
end

-- `:edit` of a FIFO would block the editor until a writer closes it (#615).
osc8["a hyperlink to a FIFO gives a message and changes nothing"] = function()
  local child = osc8_child
  e.edit(child, "a.lua", e.numbered(3))
  local fifo = child.project .. "/pipe"
  h.run({ "mkfifo", fifo })
  osc8_agent(child, "see \27]8;;file://" .. fifo .. "\27\\the pipe\27]8;;\27\\ now")
  e.normal_mode(child)
  e.search(child, "the pipe")
  -- duet reads the hyperlink's text from the buffer a moment after the agent printed it.
  eq(
    h.wait(function()
      return child.lua_get([[(function()
        local win = vim.api.nvim_get_current_win()
        local cursor = vim.api.nvim_win_get_cursor(win)
        return require("duet.links").at(win, cursor[1], cursor[2] + 1) ~= nil
      end)()]])
    end),
    true
  )
  local before = editor_state(child)
  e.type(child, "gf")
  eq(e.notes(child), { { msg = ("[duet] links: cannot open '%s': not a regular file"):format(fifo), level = WARN } })
  eq(editor_state(child), before)
  eq(e.where(child).terminal, true)
end

-- Criterion 9 ------------------------------------------------------------------------

local highlight, highlight_child = e.new_set({ parametrize = { { "on", true }, { "off by default", false } } })
T["links.highlight"] = highlight

highlight["%s: links in new output are underlined, or not"] = function(_, on)
  local child = highlight_child
  e.write_file(child, "lua/a.lua", e.numbered(10))
  e.open_agent(child, "hello", on and { links = { highlight = true } } or nil)
  e.cmd(child, "Duet send see lua/a.lua:3 now")
  e.wait_for_terminal(child, "echo: see lua/a.lua:3 now")
  local buf = e.session(child).buf
  local lines = e.terminal_lines(child)
  local row = vim.iter(ipairs(lines)):find(function(_, line)
    return vim.startswith(line, "echo: see lua/a.lua:3")
  end)
  if not row then
    error("no row starts with 'echo: see lua/a.lua:3' in:\n" .. table.concat(lines, "\n"))
  end
  local s = #"echo: see "
  local want = { row - 1, s, row - 1, s + #"lua/a.lua:3", "DuetLink" }
  local marks
  local function underlined()
    marks = child.lua_get(
      [[vim.tbl_map(function(m)
        return { m[2], m[3], m[4].end_row, m[4].end_col, m[4].hl_group }
      end, vim.api.nvim_buf_get_extmarks(..., vim.api.nvim_create_namespace("duet.links"), 0, -1, { details = true }))]],
      { buf }
    )
    return vim.tbl_contains(marks, function(m)
      return vim.deep_equal(m, want)
    end, { predicate = true })
  end
  if on then
    eq(h.wait(underlined), true)
  else
    -- The highlighter would have run within a few `links.debounce_ms` (100 ms).
    eq(h.wait(underlined, 500), false)
    eq(marks, {})
  end
end

-- Criterion 10 -----------------------------------------------------------------------

local health, health_child = e.new_set({
  parametrize = {
    { "", "WARNING 'mouse' is \"\", so the terminal gets no mouse clicks and <C-LeftMouse> cannot open links" },
    { "a", "OK <C-LeftMouse> opens links ('mouse' is \"a\")" },
  },
})
T[":checkhealth duet"] = health

health["with 'mouse' set to %q"] = function(mouse, want)
  local child = health_child
  e.cmd(child, "set mouse=" .. mouse)
  e.cmd(child, "checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq({ want, report:find(want, 1, true) ~= nil }, { want, true })
  eq(report:find("WARNING 'mouse'", 1, true) ~= nil, mouse == "")
end

return T
