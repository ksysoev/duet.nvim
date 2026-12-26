-- Integration tests of the code a document hides (issue #845): duet.show's hidden_code(), for the
-- "split" layout's document window that took a code window's place, util.hidden_code(), and the
-- editor state duet.context.editor() takes from it when the tab has no code window, in a child
-- Neovim.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a project with a.lua (3 lines) open in the only window, the cursor on line 2,
-- column 3; `_G.S` (duet.show) and `_G.hidden()`, what hidden_code() gives, with the buffer as
-- a name and the window as "doc" or "code".
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project, "p")
  vim.fn.writefile({ "local a = 1", "local b = 2", "return a + b" }, project .. "/a.lua")
  vim.cmd.cd(project)
  vim.cmd.edit("a.lua")
  vim.api.nvim_win_set_cursor(0, { 2, 3 })
  _G.code = vim.api.nvim_get_current_win()
  _G.main = vim.api.nvim_get_current_buf()
  _G.hidden = function(got)
    if not got then
      return vim.NIL
    end
    return {
      win = got.win == _G.code and "code" or got.win,
      buf = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(got.buf), ":t"),
      cursor = got.cursor,
    }
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE, { child.home .. "/project" })
    end,
    post_case = child.stop,
  },
})

T["hidden_code"] = MiniTest.new_set()

T["hidden_code"]["the code window's buffer and its cursor, under the document that took its place"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    local none = _G.hidden(_G.S.hidden_code(vim.api.nvim_get_current_tabpage()))
    local buf = assert(_G.S.show({ title = "Doc", content = "x" }))
    return {
      none = none,
      took = vim.api.nvim_win_get_buf(_G.code) == buf,
      show = _G.hidden(_G.S.hidden_code(vim.api.nvim_get_current_tabpage())),
      util = _G.hidden(require("duet.util").hidden_code()),
    }
  ]])
  local want = { win = "code", buf = "a.lua", cursor = { 2, 3 } }
  eq(got, { none = vim.NIL, took = true, show = want, util = want })
end

T["hidden_code"]["the saved line is kept on the buffer when lines went"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    vim.api.nvim_buf_set_lines(_G.main, 1, -1, false, {})
    return _G.hidden(require("duet.util").hidden_code())
  ]])
  eq(got, { win = "code", buf = "a.lua", cursor = { 1, 3 } })
end

T["hidden_code"]["nil when the buffer is gone: %s"] = MiniTest.new_set({
  parametrize = { { "bwipeout" }, { "bdelete" }, { "bunload" } },
})

T["hidden_code"]["nil when the buffer is gone: %s"]["after it"] = function(cmd)
  local got = child.lua(
    [[
    _G.S = require("duet.show")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    vim.cmd(... .. " " .. _G.main)
    return _G.hidden(require("duet.util").hidden_code())
  ]],
    { cmd }
  )
  eq(got, vim.NIL)
end

T["hidden_code"]["nil for a document in a start screen's window, or a split"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    vim.cmd("enew | setlocal buftype=nofile | call setline(1, 'Welcome') | setfiletype alpha")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    local screen = vim.api.nvim_win_get_buf(_G.code) == vim.fn.bufnr("duet://show/Doc")
    local after_screen = _G.hidden(require("duet.util").hidden_code())
    -- A split: nothing taken (the only window shows a changed buffer under 'nohidden').
    assert(_G.S.close())
    vim.cmd("set nohidden | edit a.lua | call setline(1, 'changed')")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    return {
      screen = screen,
      after_screen = after_screen,
      split = #vim.api.nvim_tabpage_list_wins(0),
      after_split = _G.hidden(require("duet.util").hidden_code()),
    }
  ]])
  eq(got, { screen = true, after_screen = vim.NIL, split = 2, after_split = vim.NIL })
end

T["hidden_code"]["nil once a file opened in the document's window, or the document closed"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    assert(_G.S.close())
    local closed = _G.hidden(require("duet.util").hidden_code())
    assert(_G.S.show({ title = "Doc", content = "x" }))
    vim.api.nvim_win_call(_G.code, function()
      vim.cmd.edit("other.lua")
    end)
    _G.S.forget_window(_G.code)
    return { closed = closed, opened = _G.hidden(require("duet.util").hidden_code()) }
  ]])
  eq(got, { closed = vim.NIL, opened = vim.NIL })
end

T["hidden_code"]["util.hidden_code() is nil before duet.show loads, and loads it not"] = function()
  eq(
    child.lua_get([[{ require("duet.util").hidden_code() == nil, package.loaded["duet.show"] == nil }]]),
    { true, true }
  )
end

T["editor"] = MiniTest.new_set()

T["editor"]["with no code window, the file the document hides, its saved cursor, no range"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    -- A terminal current, as the agent's is; the selection made there is not the file's.
    vim.cmd("botright vsplit | terminal")
    vim.cmd.stopinsert()
    local state = require("duet.context").editor({ range = 2, line1 = 1, line2 = 1 })
    return {
      win = state.win == _G.code,
      buf = state.buf == _G.main,
      cursor = state.cursor,
      range = state.range or vim.NIL,
      hidden = state.hidden,
      visible = require("duet.context").get("visible", {
        buf = state.buf,
        win = state.win,
        cursor = state.cursor,
        cwd = vim.fn.getcwd(),
      }) or vim.NIL,
    }
  ]])
  eq(got, { win = true, buf = true, cursor = { 2, 3 }, range = vim.NIL, hidden = true, visible = vim.NIL })
end

T["editor"]["capture() tells a provider the file is hidden, its window not showing it"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    assert(_G.S.show({ title = "Doc", content = "x" }))
    vim.cmd("botright vsplit | terminal")
    vim.cmd.stopinsert()
    local ctx = assert(require("duet.context").capture({ root = vim.fn.getcwd(), agent = { name = "x" } }))
    return { buf = ctx.buf == _G.main, win = ctx.win == _G.code, hidden = ctx.hidden or vim.NIL }
  ]])
  eq(got, { buf = true, win = true, hidden = true })
end

T["editor"]["from inside the document's window, the document, as before"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    local doc = assert(_G.S.show({ title = "Doc", content = "x", focus = true }))
    local state = require("duet.context").editor()
    return {
      current = vim.api.nvim_get_current_win() == _G.code,
      win = state.win == _G.code,
      buf = state.buf == doc,
      hidden = state.hidden or vim.NIL,
    }
  ]])
  eq(got, { current = true, win = true, buf = true, hidden = vim.NIL })
end

T["editor"]["a second code window is taken, as before"] = function()
  local got = child.lua([[
    _G.S = require("duet.show")
    vim.cmd.vsplit()
    local other = vim.api.nvim_get_current_win()
    assert(_G.S.show({ title = "Doc", content = "x" }))
    vim.cmd("botright vsplit | terminal")
    vim.cmd.stopinsert()
    local state = require("duet.context").editor()
    return {
      doc = _G.S.is_document_window(other) or _G.S.is_document_window(_G.code),
      code = state.win == other or state.win == _G.code,
      not_doc = not _G.S.is_document_window(state.win),
      hidden = state.hidden or vim.NIL,
    }
  ]])
  eq(got, { doc = true, code = true, not_doc = true, hidden = vim.NIL })
end

return T
