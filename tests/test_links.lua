-- Links in the agent's terminal, in a child Neovim: open, follow, jump, highlight.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local lh = dofile("tests/links_helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()
local root

local function start()
  root = lh.start(child)
end

local function agent(script, opts)
  lh.agent(child, script, opts)
end

local function rel(name)
  return name:sub(#root + 2)
end

local function show_code(file, pinned)
  return lh.show_code(child, file, pinned)
end

T["terminal"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["terminal"]["gf opens the file at the line in the other window"] = function()
  agent("printf 'see lua/duet/init.lua:10 now\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  child.lua("cursor_on('init.lua')")
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq(rel(at.name), "lua/duet/init.lua")
  eq({ at.line, at.terminal }, { 10, false })
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
  eq(child.lua_get("s:is_visible()"), true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("_G.notes"), {})
end

T["terminal"]["<CR> opens with the column"] = function()
  agent("printf 'lua/duet/init.lua:12:3\\n'")
  child.lua("cursor_on('lua/duet')")
  child.type_keys("<CR>")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line, at.col }, { "lua/duet/init.lua", 12, 3 })
end

T["terminal"]["gf opens a grep context line at its line"] = function()
  child.fn.writefile({ "x" }, root .. "/my-file-12-notes.md")
  -- As `rg -C1 'line 12'` prints it, with a hyphenated name below.
  agent(
    "printf 'lua/duet/init.lua-11-line 11\\nlua/duet/init.lua:12:line 12\\nlua/duet/init.lua-13-line 13\\n"
      .. "see my-file-12-notes.md\\n'"
  )
  child.lua("cursor_on('init.lua-13')")
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 13 })
  -- On the text after the line number, <CR> moves down as it does on plain text.
  child.lua("vim.cmd.wincmd('p'); cursor_on('1-line 11')")
  child.type_keys("2l", "<CR>")
  eq(child.lua_get("{ where().terminal, _G.notes }"), { true, {} })
  child.lua("cursor_on('my-file')")
  child.type_keys("gf")
  eq(rel(child.lua_get("where().name")), "my-file-12-notes.md")
end

-- Pads the line so that the reference starts 10 cells before the terminal's right edge.
local WRAP = "sleep 0.2; w=$(stty size | cut -d' ' -f2); pad=$(printf '%%*s' $((w - 11)) '' | tr ' ' x); "
  .. "printf '%%s %s after\\n' \"$pad\""

T["terminal"]["gf works on either half of a wrapped reference"] = MiniTest.new_set({
  parametrize = { { "head", "x lua" }, { "tail", "nit.lua:2" } },
})

T["terminal"]["gf works on either half of a wrapped reference"]["the %s"] = function(_, needle)
  agent(WRAP:format("lua/duet/init.lua:25"))
  child.lua("cursor_on('after')")
  child.lua("cursor_on(...)", { needle })
  if needle == "x lua" then
    child.type_keys("2l") -- onto "lua"
  end
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 25 })
end

T["terminal"]["[l stays in the window on a wrapped reference"] = function()
  agent(WRAP:format("lua/duet/init.lua:25"))
  local row = child.lua_get("cursor_on('after')")
  -- Only the tail is in the window; the cursor is after it.
  child.lua("vim.fn.winrestview({ topline = ... }); vim.cmd('normal! $')", { row })
  child.type_keys("[l")
  eq(child.lua_get("{ vim.api.nvim_win_get_cursor(0), vim.fn.line('w0') }"), { { row, 0 }, row })
end

T["terminal"]["highlights both halves of a wrapped reference"] = function()
  agent(WRAP:format("lua/duet/init.lua:25"), { links = { highlight = true, debounce_ms = 10 } })
  local row = child.lua_get("cursor_on('after')")
  local rows = child.lua_get([[(function()
    local ns = vim.api.nvim_create_namespace("duet.links")
    wait(function() return #vim.api.nvim_buf_get_extmarks(s.buf, ns, 0, -1, {}) == 2 end)
    return vim.tbl_map(function(m) return m[2] + 1 end, vim.api.nvim_buf_get_extmarks(s.buf, ns, 0, -1, {}))
  end)()]])
  eq(rows, { row - 1, row })
end

T["terminal"]["a missing file shows a notification"] = function()
  agent("printf 'see missing/nope.lua:3\\n'")
  child.lua("cursor_on('nope')")
  child.type_keys("gf")
  eq(child.lua_get("where().terminal"), true)
  eq(child.lua_get("_G.notes"), { { msg = "[duet] links: no such file 'missing/nope.lua'", level = 3 } })
  eq(child.lua_get("vim.v.errmsg"), "")
end

T["terminal"]["no link under the cursor shows a notification"] = function()
  agent("printf 'nothing here\\n'")
  child.lua("cursor_on('nothing')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), { { msg = "[duet] links: no file link under the cursor", level = 3 } })
end

T["terminal"]["<CR> moves down where there is no link"] = function()
  agent("printf 'nothing here\\nnext line\\n'")
  local row = child.lua_get("cursor_on('nothing')")
  child.type_keys("<CR>")
  eq(child.lua_get("{ vim.fn.line('.'), where().terminal }"), { row + 1, true })
  eq(child.lua_get("_G.notes"), {})
end

T["terminal"]["<CR> on a missing file shows a notification"] = function()
  agent("printf 'see missing/nope.lua:3\\n'")
  child.lua("cursor_on('nope')")
  child.type_keys("<CR>")
  eq(child.lua_get("_G.notes"), { { msg = "[duet] links: no such file 'missing/nope.lua'", level = 3 } })
end

T["terminal"]["a floating terminal is hidden"] = function()
  agent("printf 'a.lua:1\\n'", { terminal = { layout = "float" } })
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("s:is_visible()"), false)
end

T["terminal"]["opens a split when there is no code window"] = function()
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua'); vim.cmd('only')")
  child.type_keys("gf")
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("s:is_visible()"), true)
  -- The terminal is on the right, so the file goes on the left.
  eq(child.lua_get("vim.fn.winnr()"), 1)
  -- With nothing else to take room from, the terminal's window is split in two.
  eq(child.lua_get("vim.api.nvim_win_get_width(0) >= 90"), true)
end

T["terminal"]["a split for the file keeps the terminal's size"] = function()
  -- A sidebar is the only other window: it is not a code window. The terminal's split
  -- fixes its width, so the new window takes its room from the sidebar.
  child.lua("vim.bo.buftype = 'nofile'")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  local before = child.lua_get("vim.api.nvim_win_get_width(s:window())")
  child.lua([[_G.resized = false
    vim.api.nvim_create_autocmd("WinResized", { once = true, callback = function() _G.resized = true end })]])
  child.type_keys("gf")
  eq(child.lua_get("wait(function() return _G.resized end)"), true) -- WinResized ran
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_win_get_width(s:window())"), before)
  -- The split's size was duet's, not taken as one the user made by hand.
  eq(child.lua_get("vim.b[s.buf].duet_hand"), vim.NIL)
  eq(child.lua_get("vim.api.nvim_win_get_width(0) >= 20"), true)
end

---Show a new scratch buffer like a start screen or sidebar draws (`buftype=nofile`) with
---`filetype` in the current window, or in a new split with `split`. Returns the window.
---@param filetype string
---@param split? string e.g. "topleft vertical 30 new"
---@return integer
local function screen(filetype, split)
  return child.lua_get(
    [[(function(filetype, split)
      if split then vim.cmd(split) end
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_win_set_buf(0, buf)
      -- Drawn, as start screens are: `:edit` would reuse an empty, unnamed buffer.
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { filetype })
      vim.bo[buf].filetype = filetype
      return vim.api.nvim_get_current_win()
    end)(...)]],
    { filetype, split }
  )
end

---Open the link on the terminal's `a.lua:1` line from the terminal, with `prev` as the
---previous window when given.
---@param prev? integer
local function follow_from(prev)
  if prev then
    child.lua("vim.api.nvim_set_current_win(...)", { prev })
  end
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(rel(child.lua_get("where().name")), "a.lua")
end

T["terminal"]["a code window that sets 'winfixbuf'"] = MiniTest.new_set()

T["terminal"]["a code window that sets 'winfixbuf'"]["is skipped for a split"] = function()
  local pinned = show_code("b.lua", true)
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { pinned }), true)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { pinned })), "b.lua")
  -- The split does not take the pinned window's 'winfixbuf'.
  eq(child.lua_get("vim.wo.winfixbuf"), false)
end

T["terminal"]["a code window that sets 'winfixbuf'"]["is skipped for a start screen"] = function()
  local pinned = show_code("b.lua", true)
  local dashboard = screen("alpha", "botright new")
  agent("printf 'a.lua:1\\n'")
  follow_from(pinned)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), dashboard)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["terminal"]["a code window that sets 'winfixbuf'"]["is skipped for another code window"] = function()
  local free = show_code("c.lua")
  child.cmd("split")
  local pinned = show_code("b.lua", true)
  agent("printf 'a.lua:1\\n'")
  -- The pinned window is the previous one, and comes first in the tab.
  follow_from(pinned)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), free)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["terminal"]["a code window that sets 'winfixbuf'"]["is used when it shows the file"] = function()
  local pinned = show_code("lua/duet/init.lua", true)
  agent("printf 'lua/duet/init.lua:7\\n'")
  child.lua("cursor_on('init.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), pinned)
  eq(child.lua_get("vim.fn.line('.')"), 7)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["terminal"]["a code window that sets 'winfixbuf'"]["is used when it shows the file by another name"] = function()
  -- Neovim resolves a symlinked directory in a buffer's name, but not a symlinked file.
  vim.uv.fs_symlink(root .. "/a.lua", root .. "/alias.lua")
  local pinned = show_code("alias.lua", true)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(0)")), "alias.lua")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), pinned)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["terminal"]["a code window that sets 'winfixbuf'"]["is used when it shows the file by a hard link"] = function()
  eq(vim.uv.fs_link(root .. "/a.lua", root .. "/hard.lua"), true)
  local pinned = show_code("hard.lua", true)
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), pinned)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(0)")), "hard.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

---Show `file` (an unnamed buffer when false or nil) in the current window with 'nohidden', run
---`setup`, then change the buffer without saving. Returns the window.
---@param file? string|false
---@param setup? string Lua run before the change
---@return integer
local function show_modified(file, setup)
  child.cmd(file and ("edit " .. file) or "enew")
  child.o.hidden = false
  if setup then
    child.lua(setup)
  end
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'changed' })")
  eq(child.bo.modified, true)
  return child.lua_get("vim.api.nvim_get_current_win()")
end

T["terminal"]["a code window whose buffer can't be left"] = MiniTest.new_set()

-- Each leaves `:edit` failing with E37 in the window, as a headless check of Neovim's
-- `:edit` shows.
T["terminal"]["a code window whose buffer can't be left"]["is skipped for a split"] = MiniTest.new_set({
  parametrize = {
    { "'nohidden'", "b.lua", nil },
    -- `:edit` would ask to save: the window is skipped instead.
    { "'confirm'", "b.lua", "vim.o.confirm = true" },
    { "'bufhidden' wipe over 'hidden'", "b.lua", "vim.o.hidden = true; vim.bo.bufhidden = 'wipe'" },
    { "'bufhidden' delete over 'hidden'", "b.lua", "vim.o.hidden = true; vim.bo.bufhidden = 'delete'" },
    { "'bufhidden' unload over 'hidden'", "b.lua", "vim.o.hidden = true; vim.bo.bufhidden = 'unload'" },
    { "'autowrite', which :edit ignores", "b.lua", "vim.o.autowrite = true" },
    { "'autowriteall' on a read-only buffer", "b.lua", "vim.o.autowriteall = true; vim.bo.readonly = true" },
    { "'autowriteall' with 'nowrite'", "b.lua", "vim.o.autowriteall = true; vim.o.write = false" },
    -- `false`, not nil: mini.test drops the arguments after a nil.
    { "'autowriteall' on an unnamed buffer", false, "vim.o.autowriteall = true" },
  },
})

T["terminal"]["a code window whose buffer can't be left"]["is skipped for a split"]["with %s"] = function(
  _,
  file,
  setup
)
  local code = show_modified(file, setup)
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.v.errmsg"), "")
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { code }), true)
  -- The change is still there, unsaved, in its window.
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { code }), buf)
  eq(child.lua_get("vim.api.nvim_buf_get_lines(..., 0, -1, false)", { buf }), { "changed" })
  eq(child.lua_get("vim.bo[...].modified", { buf }), true)
  eq(vim.fn.readfile(root .. "/b.lua"), { "b" })
end

T["terminal"]["a code window whose buffer can't be left"]["is skipped for a start screen"] = function()
  local code = show_modified("b.lua")
  local dashboard = screen("alpha", "botright new")
  agent("printf 'a.lua:1\\n'")
  follow_from(code)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), dashboard)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["terminal"]["a code window whose buffer can't be left"]["is skipped for another code window"] = function()
  local free = show_code("c.lua")
  child.cmd("split")
  local code = show_modified("b.lua")
  agent("printf 'a.lua:1\\n'")
  -- The modified window is the previous one, and comes first in the tab.
  follow_from(code)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), free)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["terminal"]["a code window whose buffer can't be left"]["is used when it shows the file"] = function()
  local code = show_modified("lua/duet/init.lua")
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(('x\\n'):rep(20), '\\n'))")
  agent("printf 'lua/duet/init.lua:7\\n'")
  child.lua("cursor_on('init.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
  eq(child.lua_get("vim.fn.line('.')"), 7)
  eq(child.lua_get("vim.bo.modified"), true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["terminal"]["a modified code window that can be left"] = MiniTest.new_set({
  parametrize = {
    { "'hidden'", "vim.o.hidden = true" },
    { "'bufhidden' hide", "vim.bo.bufhidden = 'hide'" },
    { "'autowriteall'", "vim.o.autowriteall = true" },
    -- 'confirm' is off only while `:edit` runs: the write still happens.
    { "'autowriteall' and 'confirm'", "vim.o.autowriteall = true; vim.o.confirm = true" },
    -- Neovim keeps a buffer shown in another window, in any tab.
    { "the buffer in another tab", "vim.cmd('tab split | tabprevious')" },
  },
})

T["terminal"]["a modified code window that can be left"]["is used with %s"] = function(kind, setup)
  local code = show_modified("b.lua", setup)
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  if kind:find("'autowriteall'", 1, true) then
    eq(vim.fn.readfile(root .. "/b.lua"), { "changed" })
  end
  -- The file it showed is its alternate file, as after any `:edit`.
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.fn.bufnr('#'))")), "b.lua")
end

-- 'autowriteall' lets the window go, but its write fails: `:edit` then fails with E37 in
-- it, before it leaves the buffer.
local FAILING_WRITE = [[
  vim.o.autowriteall = true
  vim.api.nvim_create_autocmd("BufWriteCmd", { buffer = 0, callback = function() error("cannot write") end })
]]

T["terminal"]["a code window where :edit fails"] = MiniTest.new_set()

T["terminal"]["a code window where :edit fails"]["is left for a split"] = MiniTest.new_set({
  parametrize = { { "a read-only directory" }, { "a failing BufWriteCmd" } },
})

T["terminal"]["a code window where :edit fails"]["is left for a split"]["with %s"] = function(kind)
  local file, written
  -- The window's alternate file, which the failed attempt must not change.
  child.cmd("edit c.lua")
  if kind == "a read-only directory" then
    local dir = root .. "/ro"
    vim.fn.mkdir(dir)
    file = "ro/new.lua"
    show_modified(file, "vim.o.autowriteall = true")
    vim.uv.fs_chmod(dir, tonumber("555", 8))
    MiniTest.finally(function()
      vim.uv.fs_chmod(dir, tonumber("755", 8))
    end)
    if vim.uv.fs_access(dir, "W") then
      MiniTest.skip("the directory is still writable (running as root?)")
    end
    written = function()
      return vim.uv.fs_stat(root .. "/" .. file) ~= nil
    end
  else
    file = "b.lua"
    show_modified(file, FAILING_WRITE)
    written = function()
      return not vim.deep_equal(vim.fn.readfile(root .. "/b.lua"), { "b" })
    end
  end
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  -- Its previous context mark, away from the cursor, which the failed attempt must keep.
  child.lua("vim.api.nvim_win_set_cursor(0, { 1, 3 }); vim.fn.setpos(\"''\", { 0, 1, 1, 0 })")
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { code }), true)
  -- The change is still there, unsaved, in its window.
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { code }), buf)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(...)", { buf })), file)
  eq(child.lua_get("vim.api.nvim_buf_get_lines(..., 0, -1, false)", { buf }), { "changed" })
  eq(child.lua_get("vim.bo[...].modified", { buf }), true)
  eq(written(), false)
  local alt = "vim.api.nvim_win_call(..., function() return vim.api.nvim_buf_get_name(vim.fn.bufnr('#')) end)"
  eq(rel(child.lua_get(alt, { code })), "c.lua")
  local mark = "vim.api.nvim_win_call(..., function() return vim.fn.getpos(\"''\") end)"
  eq(child.lua_get(mark, { code }), { 0, 1, 1, 0 })
end

T["terminal"]["a code window where :edit fails"]["is left in Normal mode with auto_insert"] = function()
  show_modified("b.lua", FAILING_WRITE)
  agent("printf 'a.lua:1\\n'", { terminal = { auto_insert = true } })
  -- In Normal mode in the terminal, which `auto_insert` started in Terminal mode.
  child.lua("cursor_on('a.lua')")
  child.type_keys([[<C-\><C-n>]])
  child.lua("cursor_on('a.lua')")
  eq(child.api.nvim_get_mode().mode, "nt")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.api.nvim_get_mode().mode, "n")
end

T["terminal"]["a code window where :edit fails"]["is left in Insert mode when open() is called in it"] = function()
  agent("true")
  child.cmd("wincmd p")
  local code = show_modified("b.lua", FAILING_WRITE)
  child.type_keys("i", "<Cmd>lua require('duet.links').open({ path = 'a.lua' })<CR>")
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { code }), true)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(0)")), "a.lua")
  eq(child.api.nvim_get_mode().mode, "i")
end

T["terminal"]["a code window where :edit fails"]["keeps a buffer an autocmd made while it failed"] = function()
  show_modified(
    "b.lua",
    [[
    vim.o.autowriteall = true
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        _G.scratch = vim.api.nvim_create_buf(false, true)
        error("cannot write")
      end,
    })
  ]]
  )
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(_G.scratch)"), true)
end

---Leave a swap file for a.lua, as another Neovim would, and answer its ATTENTION prompt
---with `choice` ("a" Abort, "q" Quit; "" shows the prompt), counting the prompts in
---`_G.prompts`.
---@param choice string
local function swap_file(choice)
  child.lua(
    [[
    vim.o.directory = vim.fn.tempname() .. "//"
    vim.fn.mkdir(vim.o.directory, "p")
    vim.o.swapfile = true
    vim.o.updatecount = 200
    vim.cmd.edit("a.lua")
    vim.cmd.preserve()
    local swap = vim.fn.swapname("%")
    local copy = vim.fn.readblob(swap)
    vim.cmd("bwipeout!")
    vim.fn.writefile(copy, swap)
    _G.prompts = 0
    local choice = ...
    vim.api.nvim_create_autocmd("SwapExists", {
      callback = function()
        _G.prompts = _G.prompts + 1
        vim.v.swapchoice = choice
      end,
    })
  ]],
    { choice }
  )
end

-- The notifications that report a.lua could not be opened: Neovim also notes that the
-- swap file's owner is running (W325).
local REPORTED = [[vim.tbl_map(function(n) return n.msg end,
  vim.tbl_filter(function(n) return n.msg:find("cannot open", 1, true) end, _G.notes))]]

-- In the current window, from inside it.
local ALT = "vim.api.nvim_win_call(..., function() return vim.fn.bufnr('#') end)"
local MARK = "vim.api.nvim_win_call(..., function() return vim.fn.getpos(\"''\") end)"

T["terminal"]["a code window where :edit fails"]["is not left after Abort at the swap file prompt"] = function()
  swap_file("a")
  local code = show_code("b.lua")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.prompts"), 1)
  -- Neovim also notes that the swap file's owner is running (W325): this one only.
  local reported = [[vim.tbl_filter(function(n) return n.msg:find("cannot open", 1, true) end, _G.notes)]]
  eq(child.lua_get("vim.tbl_map(function(n) return n.msg end, " .. reported .. ")"), {
    "[duet] links: cannot open 'a.lua': Keyboard interrupt",
  })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code })), "b.lua")
end

T["terminal"]["a code window where :edit fails"]["is not left after q typed at the swap file prompt"] = function()
  -- The prompt itself, which needs a UI: Quit typed at it makes `:edit` fail with E325,
  -- and the window keeps its buffer.
  swap_file("")
  local code = show_code("b.lua")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.api.nvim_ui_attach(200, 50, {})
  MiniTest.finally(function()
    child.api.nvim_ui_detach()
  end)
  child.type_keys("gf")
  eq(child.api.nvim_get_mode().mode, "r?")
  child.type_keys("q")
  eq(child.lua_get("_G.prompts"), 1)
  eq(#child.lua_get(REPORTED), 1)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code })), "b.lua")
end

T["terminal"]["a code window where :edit fails"]["is not left after Quit at the swap file prompt"] = function()
  swap_file("q")
  local code = show_code("lua/duet/init.lua")
  child.api.nvim_win_set_cursor(0, { 20, 2 })
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.prompts"), 1)
  eq(child.lua_get(REPORTED), { "[duet] links: cannot open 'a.lua': :edit did not open it" })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("where().terminal"), true)
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { code }), buf)
  -- Not moved or flashed in the window's own buffer.
  eq(child.lua_get("vim.api.nvim_win_get_cursor(...)", { code }), { 20, 2 })
  local flashed = [[#vim.api.nvim_buf_get_extmarks(..., vim.api.nvim_create_namespace("duet.links.flash"), 0, -1, {})]]
  eq(child.lua_get(flashed, { buf }), 0)
  -- Nor the buffer `:edit` made for it, unloaded.
  eq(child.lua_get("vim.fn.bufnr(...)", { root .. "/a.lua" }), -1)
end

T["terminal"]["a code window on an empty buffer"] = MiniTest.new_set({
  parametrize = { { "Quit", "q" }, { "Abort", "a" } },
})

T["terminal"]["a code window on an empty buffer"]["keeps its context mark and alternate file after %s"] = function(
  _,
  choice
)
  -- The first window's empty buffer, which `:edit` reuses (renames) for the file.
  swap_file(choice)
  agent("printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  eq(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code }), "")
  local alt, mark = child.lua_get(ALT, { code }), child.lua_get(MARK, { code })
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(#child.lua_get(REPORTED), 1)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get(ALT, { code }), alt)
  eq(child.lua_get(MARK, { code }), mark)
  eq(child.lua_get("vim.fn.bufnr(...)", { root .. "/a.lua" }), -1)
  eq(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code }), "")
end

T["terminal"]["a file not opened at the swap file prompt"] = MiniTest.new_set({
  parametrize = {
    { "Quit", "no code window" },
    { "Quit", "a start screen" },
    { "Abort", "no code window" },
    { "Abort", "a start screen" },
  },
})

T["terminal"]["a file not opened at the swap file prompt"]["after %s leaves the layout with %s"] = function(
  answer,
  kind
)
  swap_file(answer == "Quit" and "q" or "a")
  local dashboard = kind == "a start screen" and screen("alpha") or nil
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  if kind == "no code window" then
    child.lua("vim.cmd('only')")
  end
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local bufs = child.lua_get("vim.api.nvim_list_bufs()")
  child.type_keys("gf")
  eq(child.lua_get("_G.prompts"), 1)
  local err = answer == "Quit" and ":edit did not open it" or "Keyboard interrupt"
  eq(child.lua_get(REPORTED), { "[duet] links: cannot open 'a.lua': " .. err })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  -- No buffer is left for the file, nor an empty one for the split.
  eq(child.lua_get("vim.api.nvim_list_bufs()"), bufs)
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  if dashboard then
    eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].filetype", { dashboard }), "alpha")
  end
end

T["terminal"]["a code window where :edit fails"]["is left in Normal mode after Abort with auto_insert"] = function()
  swap_file("a")
  show_code("b.lua")
  agent("printf 'a.lua:1\\n'", { terminal = { auto_insert = true } })
  child.lua("cursor_on('a.lua')")
  child.type_keys([[<C-\><C-n>]])
  child.lua("cursor_on('a.lua')")
  eq(child.api.nvim_get_mode().mode, "nt")
  child.type_keys("gf")
  eq(#child.lua_get(REPORTED), 1)
  eq(child.lua_get("where().terminal"), true)
  eq(child.api.nvim_get_mode().mode, "nt")
end

T["terminal"]["a code window where :edit fails"]["keeps its context mark and alternate file after Abort"] =
  MiniTest.new_set({ parametrize = { { "no alternate file" }, { "an unlisted alternate file" } } })

T["terminal"]["a code window where :edit fails"]["keeps its context mark and alternate file after Abort"]["with %s"] = function(
  kind
)
  swap_file("a")
  local alt = -1
  if kind == "an unlisted alternate file" then
    child.cmd("edit c.lua")
    alt = child.lua_get("vim.api.nvim_get_current_buf()")
  end
  local code = show_code("b.lua")
  if alt ~= -1 then
    child.lua("vim.bo[...].buflisted = false", { alt })
  end
  child.lua("vim.fn.setpos(\"''\", { 0, 1, 1, 0 }); vim.api.nvim_win_set_cursor(0, { 1, 0 })")
  eq(child.lua_get(ALT, { code }), alt)
  local mark = child.lua_get(MARK, { code })
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(#child.lua_get(REPORTED), 1)
  eq(child.lua_get(ALT, { code }), alt)
  eq(child.lua_get(MARK, { code }), mark)
  eq(child.lua_get("vim.fn.bufnr(...)", { root .. "/a.lua" }), -1)
  if alt ~= -1 then
    eq(child.lua_get("vim.bo[...].buflisted", { alt }), false)
  end
end

T["terminal"]["a code window where :edit fails"]["keeps its alternate file when the file has a buffer"] = function()
  local code = show_modified("b.lua", FAILING_WRITE)
  child.cmd("badd a.lua")
  -- No other file: `:edit` reused the first, empty buffer, which is then its own.
  local alt = child.lua_get(ALT, { code })
  eq(alt, child.lua_get("vim.api.nvim_win_get_buf(...)", { code }))
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { code }), true)
  eq(child.lua_get(ALT, { code }), alt)
end

T["terminal"]["a code window where :edit fails"]["is left with 'confirm', without asking"] = MiniTest.new_set({
  parametrize = {
    { "a failing BufWriteCmd", FAILING_WRITE },
    -- No error: the buffer is still modified after the write, which Neovim counts as failed.
    {
      "a BufWriteCmd that writes nothing",
      [[
        vim.o.autowriteall = true
        vim.api.nvim_create_autocmd("BufWriteCmd", { buffer = 0, callback = function() end })
      ]],
    },
  },
})

T["terminal"]["a code window where :edit fails"]["is left with 'confirm', without asking"]["with %s"] = function(
  _,
  setup
)
  local code = show_modified("b.lua", setup .. "\nvim.o.confirm = true")
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  eq(child.api.nvim_get_mode().blocking, false)
  eq(child.lua_get("_G.notes"), {})
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { code }), buf)
  eq(child.lua_get("vim.bo[...].modified", { buf }), true)
  eq(child.o.confirm, true)
end

T["terminal"]["a code window where :edit fails"]["is left for another code window"] = function()
  local free = show_code("c.lua")
  child.cmd("split")
  local code = show_modified("b.lua", FAILING_WRITE)
  agent("printf 'a.lua:1\\n'")
  -- The failing window is the previous one, and comes first in the tab.
  follow_from(code)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.api.nvim_get_current_win()"), free)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].modified", { code }), true)
end

T["terminal"]["a code window where :edit fails"]["is left for each such code window in turn"] = function()
  local other = show_modified("c.lua", FAILING_WRITE)
  child.cmd("split")
  local code = show_modified("b.lua", FAILING_WRITE)
  agent("printf 'a.lua:1\\n'")
  follow_from(code)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 4)
  local opened = child.lua_get("vim.api.nvim_get_current_win()")
  eq(opened ~= code and opened ~= other, true)
  for _, win in ipairs({ code, other }) do
    eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].modified", { win }), true)
  end
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code })), "b.lua")
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { other })), "c.lua")
end

T["terminal"]["a code window where :edit fails"]["keeps the jumplist of each such code window"] = function()
  -- Without duet, a failed `:edit` adds a jump in its window too.
  local JUMPS = "vim.fn.getjumplist(vim.api.nvim_win_get_number(...))"
  local other = show_modified("c.lua", FAILING_WRITE)
  child.cmd("split")
  local code = show_modified("b.lua", FAILING_WRITE)
  local before = { [code] = child.lua_get(JUMPS, { code }), [other] = child.lua_get(JUMPS, { other }) }
  agent("printf 'a.lua:1\\n'")
  follow_from(code)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 4)
  for _, win in ipairs({ code, other }) do
    eq(child.lua_get(JUMPS, { win }), before[win])
  end
end

T["terminal"]["a code window where :edit fails"]["is reported once when the split fails too"] = function()
  local code = show_modified("b.lua", FAILING_WRITE)
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local bufs = child.lua_get("#vim.fn.getbufinfo({ buflisted = 1 })")
  child.type_keys("gf")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  eq(child.lua_get("#vim.fn.getbufinfo({ buflisted = 1 })"), bufs)
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { code }), buf)
  eq(child.lua_get("#_G.notes"), 1)
  -- The split's error, not the first window's.
  eq(child.lua_get("_G.notes[1].msg"):find("cannot read", 1, true) ~= nil, true)
end

T["terminal"]["a code window where :edit fails"]["is not left when the file fails to read"] = function()
  local code = show_code("b.lua")
  agent("printf 'a.lua:1\\n'")
  child.lua("cursor_on('a.lua')")
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  child.type_keys("gf")
  -- No split to show the same failure again.
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("#_G.notes"), 1)
  eq(child.lua_get("_G.notes[1].msg"):find("cannot open 'a.lua'", 1, true) ~= nil, true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(...)", { code }), true)
end

T["terminal"]["a start screen is replaced"] = MiniTest.new_set({
  parametrize = { { "snacks_dashboard" }, { "alpha" }, { "dashboard" }, { "ministarter" }, { "startify" } },
})

T["terminal"]["a start screen is replaced"]["with filetype %s"] = function(filetype)
  local dashboard = screen(filetype)
  agent("printf 'a.lua:1\\n'")
  follow_from()
  eq(child.lua_get("vim.api.nvim_get_current_win()"), dashboard)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("s:is_visible()"), true)
  eq(child.lua_get("_G.notes"), {})
end

T["terminal"]["a sidebar is not replaced"] = function()
  local sidebar = screen("neo-tree")
  child.lua("vim.wo.winfixwidth = true")
  agent("printf 'a.lua:1\\n'")
  follow_from()
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.api.nvim_get_current_win() ~= ...", { sidebar }), true)
  eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].filetype", { sidebar }), "neo-tree")
end

T["terminal"]["a start screen is not replaced"] = MiniTest.new_set({
  parametrize = { { "modified" }, { "winfixbuf" }, { "a terminal" }, { "replace_filetypes = {}" } },
})

T["terminal"]["a start screen is not replaced"]["when %s"] = function(kind)
  local dashboard = screen("snacks_dashboard")
  if kind == "modified" then
    -- Neovim never counts a `nofile` buffer as modified: an `acwrite` one can be.
    child.lua("vim.bo.buftype = 'acwrite'; vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'changed' })")
    eq(child.lua_get("vim.bo.modified"), true)
  elseif kind == "winfixbuf" then
    child.lua("vim.wo.winfixbuf = true")
  elseif kind == "a terminal" then
    -- One with a filetype the user listed, e.g. another plugin's terminal.
    child.lua([[
      vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true))
      vim.fn.jobstart({ "cat" }, { term = true })
      vim.bo.filetype = "snacks_dashboard"
    ]])
  end
  agent("printf 'a.lua:1\\n'", kind == "replace_filetypes = {}" and { links = { replace_filetypes = {} } } or {})
  follow_from()
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].filetype", { dashboard }), "snacks_dashboard")
end

T["terminal"]["the previous start screen window is preferred, then the widest"] = function()
  local wide = screen("alpha")
  local narrow = screen("alpha", "topleft vertical 20 new")
  local sidebar = screen("neo-tree", "topleft vertical 15 new")
  agent("printf 'a.lua:1\\n'")
  follow_from(narrow)
  eq(child.lua_get("vim.api.nvim_get_current_win()"), narrow)
  -- The dashboard is gone from `narrow`; show one there again and come from the sidebar.
  screen("alpha")
  follow_from(sidebar)
  eq(child.lua_get("vim.api.nvim_get_current_win()"), wide)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 4)
end

T["terminal"]["the current start screen window is preferred"] = function()
  local wide = screen("alpha")
  local narrow = screen("alpha", "topleft vertical 20 new")
  agent("printf 'a.lua:1\\n'")
  -- open() called from a start screen, e.g. by a user's mapping, with another one as
  -- the previous window.
  child.lua("vim.api.nvim_set_current_win(...)", { wide })
  child.lua("vim.api.nvim_set_current_win(...)", { narrow })
  eq(child.lua_get("L.open({ path = 'a.lua' })"), true)
  eq(child.lua_get("vim.api.nvim_get_current_win()"), narrow)
end

T["terminal"]["of start screens as wide, the tallest is used"] = function()
  local tall = screen("alpha")
  screen("alpha", "aboveleft 3 new")
  local sidebar = screen("neo-tree", "topleft vertical 15 new")
  agent("printf 'a.lua:1\\n'")
  follow_from(sidebar)
  eq(child.lua_get("vim.api.nvim_get_current_win()"), tall)
end

T["terminal"]["a file that fails to open in place of a start screen"] = MiniTest.new_set({
  parametrize = { { "hide" }, { "unload" }, { "wipe" } },
})

T["terminal"]["a file that fails to open in place of a start screen"]["with bufhidden=%s"] = function(bufhidden)
  local dashboard = screen("snacks_dashboard")
  child.lua("vim.bo.bufhidden = ...", { bufhidden })
  local buf = child.lua_get("vim.api.nvim_get_current_buf()")
  agent("printf 'a.lua:1\\n'")
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  child.lua("cursor_on('a.lua')")
  child.type_keys("gf")
  local shown = child.lua_get("vim.api.nvim_win_get_buf(...)", { dashboard })
  if bufhidden == "hide" then
    -- The start screen comes back.
    eq(shown, buf)
  else
    -- It is gone: the window shows an empty buffer, not the one that failed.
    eq(child.lua_get("vim.api.nvim_buf_is_loaded(...)", { buf }), false)
    eq(
      child.lua_get("(function(b) return { vim.api.nvim_buf_get_name(b), vim.bo[b].buftype } end)(...)", { shown }),
      { "", "" }
    )
  end
  eq(child.lua_get("vim.fn.bufexists(...)", { root .. "/a.lua" }), 0)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  eq(child.lua_get("#_G.notes"), 1)
  eq(child.lua_get("_G.notes[1].msg"):find("cannot open 'a.lua'", 1, true) ~= nil, true)
end

T["terminal"]["]l and [l move between links that resolve"] = function()
  agent("printf 'a.lua:1 nope.lua:2 b.lua:3\\nthen c.lua:4\\n'")
  local row = child.lua_get("cursor_on('a.lua')")
  local function pos()
    return child.lua_get("vim.api.nvim_win_get_cursor(0)")
  end
  child.type_keys("]l")
  eq(pos(), { row, 19 })
  child.type_keys("]l")
  eq(pos(), { row + 1, 5 })
  child.type_keys("[l")
  eq(pos(), { row, 19 })
  child.type_keys("]l", "2[l")
  eq(pos(), { row, 0 })
  child.type_keys("[l")
  eq(pos(), { row, 0 })
  eq(child.lua_get("_G.notes[1].msg"), "[duet] links: no previous link in the visible output")
  -- From inside a link, [l goes to the one before it, not to its start.
  child.lua("vim.api.nvim_win_set_cursor(0, ...)", { { row, 21 } })
  child.type_keys("[l")
  eq(pos(), { row, 0 })
end

T["terminal"]["keys can be turned off"] = function()
  agent("printf 'a.lua:1\\n'", { terminal = { keys = { gf = false } } })
  local maps = child.lua_get([[vim.api.nvim_buf_call(s.buf, function()
    return { vim.fn.maparg("gf", "n"), vim.fn.maparg("<CR>", "n", false, true).buffer }
  end)]])
  eq(maps, { "", 1 })
end

T["terminal"]["highlights links when enabled"] = function()
  agent("printf 'see a.lua:1 and nope.lua:2\\n'", { links = { highlight = true, debounce_ms = 10 } })
  child.lua("cursor_on('a.lua')")
  local ok = child.lua_get([[wait(function()
    local ns = vim.api.nvim_create_namespace("duet.links")
    return #vim.api.nvim_buf_get_extmarks(s.buf, ns, 0, -1, {}) == 1
  end)]])
  eq(ok, true)
  eq(child.lua_get("vim.fn.hlexists('DuetLink')"), 1)
end

T["terminal"]["highlights links while output keeps coming"] = function()
  -- Output every 20 ms, with the link coming once it has started, so a highlighter that
  -- waits for output to pause would not underline it until the end.
  agent(
    "for i in $(seq 1 10); do sleep 0.02; echo pre$i; done; printf 'see a.lua:1\\n'; "
      .. "for i in $(seq 1 100); do sleep 0.02; echo tick$i; done",
    { links = { highlight = true, debounce_ms = 50 } }
  )
  -- TextChangedT fires from the main loop in Terminal-mode: let the child run and poll it.
  child.lua("vim.api.nvim_set_current_win(s:window()); vim.cmd.startinsert()")
  local function underlined()
    return child.lua_get([[#vim.api.nvim_buf_get_extmarks(s.buf,
      vim.api.nvim_create_namespace("duet.links"), 0, -1, {}) > 0]])
  end
  local function done()
    return child.lua_get([[table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), "\\n")
      :find("tick100", 1, true) ~= nil]])
  end
  local seen = vim.wait(h.timeout(1500), underlined, 20)
  eq({ seen, done() }, { true, false })
end

T["terminal"]["does not highlight by default"] = function()
  agent("printf 'see a.lua:1\\n'")
  child.lua("cursor_on('a.lua'); h.settle(150)")
  local count = child.lua_get([[#vim.api.nvim_buf_get_extmarks(s.buf,
    vim.api.nvim_create_namespace("duet.links"), 0, -1, {})]])
  eq(count, 0)
end

T["terminal"]["a second highlight pass looks up nothing for unchanged rows"] = function()
  local got = child.lua([[
    local buf = vim.api.nvim_create_buf(false, true)
    local lines = {}
    for i = 1, 20 do
      lines[i] = ("see a.lua:%d and nope%d.lua:1"):format(i, i)
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    vim.cmd("vsplit") -- two windows show the rows
    -- The root as a session gives it, without looking up the git root.
    local root, cwd = vim.fn.getcwd(), L.cwd
    L.cwd = function() return root end
    local stat, n = vim.uv.fs_stat, 0
    vim.uv.fs_stat = function(...)
      n = n + 1
      return stat(...)
    end
    local ns = vim.api.nvim_create_namespace("duet.links")
    local function pass()
      n = 0
      L.highlight(buf)
      return { stats = n, marks = #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) }
    end
    local first, second = pass(), pass()
    -- A row rewritten with a file created since is looked up again.
    vim.fn.writefile({ "x" }, root .. "/new.lua")
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "see new.lua:1" })
    local changed = pass()
    vim.uv.fs_stat, L.cwd = stat, cwd
    return {
      first = { first.stats > 0, first.marks },
      second = second,
      changed = { changed.stats > 0, changed.marks },
      -- One mark per window.
      new = #vim.api.nvim_buf_get_extmarks(buf, ns, { 0, 4 }, { 0, 4 }, { overlap = true }),
    }
  ]])
  eq(got, { first = { true, 40 }, second = { stats = 0, marks = 40 }, changed = { true, 40 }, new = 2 })
end

-- #121: only an unchanged row keeps what was looked up for it: a new row with the text of
-- another one names a file created since.
T["terminal"]["a new row with the text of an old one is looked up afresh"] = function()
  local got = child.lua([[
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root, "p")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see later.lua:1" })
    vim.api.nvim_set_current_buf(buf)
    local cwd = L.cwd
    L.cwd = function() return root end
    local ns = vim.api.nvim_create_namespace("duet.links")
    local function rows()
      L.highlight(buf)
      return vim.tbl_map(function(mark) return mark[2] end, vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}))
    end
    local before = rows()
    vim.fn.writefile({ "x" }, root .. "/later.lua")
    vim.api.nvim_buf_set_lines(buf, 1, 1, false, { "see later.lua:1" })
    local after = rows()
    L.cwd = cwd
    vim.fn.delete(root, "rf")
    return { before = before, after = after }
  ]])
  -- The first row is unchanged: it keeps what was looked up for it (see links.highlight).
  eq(got, { before = {}, after = { 1 } })
end

-- #121: a row drawn before its file exists (a tool call waiting for permission) keeps its
-- text and row: its file, once written, is underlined by a pass a second later.
T["terminal"]["a row drawn before its file exists is underlined once the file is written"] = function()
  local got = child.lua([[
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root, "p")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Write(src/new.lua)" })
    vim.api.nvim_set_current_buf(buf)
    local cwd, t = L.cwd, 0
    L.cwd = function() return root end
    local ns = vim.api.nvim_create_namespace("duet.links")
    local function marks()
      L.highlight(buf, { now = t })
      return #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
    end
    local before = marks()
    vim.fn.mkdir(root .. "/src", "p")
    vim.fn.writefile({ "x" }, root .. "/src/new.lua")
    local soon = marks()
    t = t + 1000
    local later = marks()
    L.cwd = cwd
    vim.fn.delete(root, "rf")
    return { before = before, soon = soon, later = later }
  ]])
  eq(got, { before = 0, soon = 0, later = 1 })
end

-- #121: the git root is found again on each pass: a repo made after the rows were shown
-- underlines the files in it that the rows name.
T["terminal"]["a highlight pass finds a git root made since the last one"] = function()
  local got = child.lua([[
    local top = vim.fs.normalize(vim.fn.tempname())
    local inner = top .. "/inner"
    vim.fn.mkdir(inner, "p")
    vim.fn.writefile({ "x" }, top .. "/top.lua")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see top.lua:1" })
    vim.api.nvim_set_current_buf(buf)
    local cwd, t = L.cwd, 0
    L.cwd = function() return inner end
    local ns = vim.api.nvim_create_namespace("duet.links")
    local function marks()
      L.highlight(buf, { now = t })
      return #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
    end
    local before = marks()
    vim.fn.mkdir(top .. "/.git", "p")
    t = t + 1000 -- the row's miss is looked up again
    local after = marks()
    L.cwd = cwd
    vim.fn.delete(top, "rf")
    return { before = before, after = after }
  ]])
  eq(got, { before = 0, after = 1 })
end

-- #121: outside a git repo, a pass whose rows have no relative path must not look for the
-- git root.
T["terminal"]["a highlight pass looks for the git root only when a relative path needs it"] = function()
  local got = child.lua([[
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root, "p")
    vim.fn.writefile({ "x" }, root .. "/abs.lua")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "nothing here", "see " .. root .. "/abs.lua:1" })
    vim.api.nvim_set_current_buf(buf)
    local util, cwd = require("duet.util"), L.cwd
    local git_root, n = util.git_root, 0
    util.git_root = function(...)
      n = n + 1
      return git_root(...)
    end
    L.cwd = function() return root end
    local ns = vim.api.nvim_create_namespace("duet.links")
    local function pass()
      n = 0
      L.highlight(buf)
      return { n, #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) }
    end
    local passes = { pass(), pass() }
    util.git_root, L.cwd = git_root, cwd
    vim.fn.delete(root, "rf")
    return passes
  ]])
  eq(got, { { 0, 1 }, { 0, 1 } })
end

-- #121: outside a git repo, a pass whose rows all come from the last one's memos must not
-- look for the git root again.
T["terminal"]["a highlight pass of unchanged rows does not look for the git root again"] = function()
  local got = child.lua([[
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root, "p")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see nope.lua:1" })
    vim.api.nvim_set_current_buf(buf)
    local util, cwd = require("duet.util"), L.cwd
    local git_root, n = util.git_root, 0
    util.git_root = function(...)
      n = n + 1
      return git_root(...)
    end
    L.cwd = function() return root end
    local function pass()
      n = 0
      L.highlight(buf)
      return n
    end
    local passes = { pass(), pass() }
    util.git_root, L.cwd = git_root, cwd
    vim.fn.delete(root, "rf")
    return passes
  ]])
  eq(got, { 1, 0 })
end

-- #121: a pass scheduled before the buffer was unloaded runs after it: it must not keep
-- lookups for it again, with an autocmd that its unload already ran.
T["terminal"]["a highlight pass over an unloaded buffer keeps nothing for it"] = function()
  local got = child.lua([[
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see a.lua:1" })
    L.highlight(buf)
    local function forget()
      return #vim.api.nvim_get_autocmds({ event = "BufUnload", buffer = buf })
    end
    local loaded = forget()
    vim.cmd.bunload({ args = { tostring(buf) }, bang = true })
    local unloaded = forget()
    L.highlight(buf)
    return { loaded = loaded, unloaded = unloaded, after = forget() }
  ]])
  eq(got, { loaded = 1, unloaded = 0, after = 0 })
end

T["terminal"]["attaching the highlighter twice leaves no timer once the buffer is wiped"] = function()
  local counts = child.lua([[
    local function timers()
      local n = 0
      vim.uv.walk(function(handle)
        if handle:get_type() == "timer" and not handle:is_closing() then n = n + 1 end
      end)
      return n
    end
    local buf = vim.api.nvim_create_buf(false, true)
    local before = timers()
    L.attach_highlighter(buf)
    L.attach_highlighter(buf)
    local attached = timers() - before
    vim.api.nvim_buf_delete(buf, { force = true })
    return { attached, timers() - before }
  ]])
  eq(counts, { 1, 0 })
end

T["terminal"]["a file that fails to open leaves the layout as it was"] = MiniTest.new_set({
  parametrize = { { "no code window" }, { "float" } },
})

T["terminal"]["a file that fails to open leaves the layout as it was"]["with %s"] = function(kind)
  local opts = kind == "float" and { terminal = { layout = "float" } } or {}
  agent("printf 'a.lua:1\\n'", opts)
  child.lua("cursor_on('a.lua')")
  if kind == "no code window" then
    child.lua("vim.cmd('only')")
  end
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local bufs = child.lua_get("#vim.fn.getbufinfo({ buflisted = 1 })")
  child.type_keys("gf")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  eq(child.lua_get("#_G.notes"), 1)
  eq(child.lua_get("#vim.fn.getbufinfo({ buflisted = 1 })"), bufs)
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  eq(child.lua_get("_G.notes[1].msg"):find("cannot open 'a.lua'", 1, true) ~= nil, true)
end

T["terminal"]["a split that fails in an autocommand leaves the layout as it was"] = MiniTest.new_set({
  parametrize = {
    { "BufLeave", "split" },
    { "WinLeave", "split" },
    { "BufLeave", "float" },
    { "WinLeave", "float" },
  },
})

T["terminal"]["a split that fails in an autocommand leaves the layout as it was"]["with %s and a %s terminal"] = function(
  event,
  layout
)
  -- The only code window can't be used, so the file would open in a new split.
  local pinned = show_code("b.lua", true)
  agent("printf 'a.lua:1\\n'", { terminal = { layout = layout == "float" and "float" or nil } })
  child.lua("cursor_on('a.lua')")
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local bufs = child.lua_get("#vim.api.nvim_list_bufs()")
  -- Not when a floating terminal is hidden first, which fails without a split.
  child.lua(
    [[vim.api.nvim_create_autocmd(..., {
      callback = function()
        if vim.api.nvim_win_get_config(0).relative == "" then error("boom") end
      end,
    })]],
    { event }
  )
  child.type_keys("gf")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  eq(child.lua_get("#vim.api.nvim_list_bufs()"), bufs)
  eq(child.lua_get("s:is_visible()"), true)
  -- Back in the terminal when the window the split came from is the terminal's; a floating
  -- one is shown again, but going back to it leaves the code window, which the failing
  -- autocommand stops.
  if layout == "split" then
    eq(child.lua_get("where().terminal"), true)
  else
    eq(
      child.lua_get("vim.api.nvim_get_current_win() == ... or vim.api.nvim_get_current_win() == s:window()", { pinned }),
      true
    )
  end
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { pinned })), "b.lua")
  eq(child.lua_get("#_G.notes"), 1)
  local msg = child.lua_get("_G.notes[1].msg")
  eq(msg:find("cannot open 'a.lua'", 1, true) ~= nil, true)
  eq(msg:find("boom", 1, true) ~= nil, true)
end

T["terminal"]["a floating terminal that cannot be hidden opens nothing"] = function()
  agent("printf 'a.lua:1\\n'", { terminal = { layout = "float" } })
  child.lua("cursor_on('a.lua'); s.hide = function() return nil, 'cannot hide' end")
  child.type_keys("gf")
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  eq(child.lua_get("_G.notes[1].msg"), "[duet] links: cannot open 'a.lua': cannot hide")
end

return T
