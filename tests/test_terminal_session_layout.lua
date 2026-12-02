-- Terminal windows in a child Neovim: layouts, sizes by hand, re-layout (terminal/layout.lua).
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local th = dofile("tests/terminal_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local function start()
  th.start(child)
end

local function fake(name, cmd, files, opts)
  th.fake(child, name, cmd, files, opts)
end

local CAT = th.CAT

local T = MiniTest.new_set({
  hooks = {
    pre_case = start,
    post_once = child.stop,
  },
})

T["layout"] = MiniTest.new_set()

T["layout"]["the default is an 80-column panel on the right"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    local wo = vim.wo[win]
    local pos = vim.api.nvim_win_get_position(win)
    return {
      relative = vim.api.nvim_win_get_config(win).relative,
      width = vim.api.nvim_win_get_width(win),
      right_edge = pos[2] + vim.api.nvim_win_get_width(win) == vim.o.columns,
      full_height = vim.api.nvim_win_get_height(win) == vim.o.lines - vim.o.cmdheight - 1,
      top = pos[1],
      opts = {
        winfixwidth = wo.winfixwidth, wrap = wo.wrap, list = wo.list, number = wo.number,
        relativenumber = wo.relativenumber, signcolumn = wo.signcolumn, cursorline = wo.cursorline,
        colorcolumn = wo.colorcolumn, statuscolumn = wo.statuscolumn,
      },
    }
  ]])
  eq(info.relative, "")
  eq(info.width, 80)
  eq({ info.right_edge, info.full_height, info.top }, { true, true, 0 })
  eq(info.opts, {
    winfixwidth = true,
    wrap = false,
    list = false,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    cursorline = false,
    colorcolumn = "",
    statuscolumn = "",
  })
end

T["layout"]["the panel is full height with other splits open"] = function()
  fake("fake", CAT)
  child.cmd("split | vsplit")
  local info = child.lua([[
    local win = T.open():window()
    return {
      height = vim.api.nvim_win_get_height(win), lines = vim.o.lines - vim.o.cmdheight - 1,
      right_edge = vim.api.nvim_win_get_position(win)[2] + vim.api.nvim_win_get_width(win) == vim.o.columns,
    }
  ]])
  eq(info.height, info.lines)
  eq(info.right_edge, true)
end

T["layout"]["show() leaves the cursor, open() moves it"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = assert(T.open())
    s:hide()
    vim.api.nvim_set_current_win(code)
    local win = assert(s:show())
    local after_show = vim.api.nvim_get_current_win()
    s:hide()
    T.open()
    return { show_kept = after_show == code, open_moved = vim.api.nvim_get_current_win() == s:window() }
  ]])
  eq(info, { show_kept = true, open_moved = true })
end

T["layout"]["window options stay with the terminal buffer"] = function()
  fake("fake", CAT)
  child.lua("vim.o.wrap = true; vim.o.list = true; vim.o.cursorline = true; vim.o.colorcolumn = '80'")
  local info = child.lua([[
    local win = T.open():window()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_win_set_buf(win, other)
    local wo = vim.wo[win]
    return { wrap = wo.wrap, list = wo.list, cursorline = wo.cursorline, colorcolumn = wo.colorcolumn }
  ]])
  eq(info, { wrap = true, list = true, cursorline = true, colorcolumn = "80" })
end

T["layout"]["a float is still available"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  eq(child.lua_get("vim.api.nvim_win_get_config(T.open():window()).relative"), "editor")
end

T["layout"]["opens a split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 30 } } })
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    return {
      relative = vim.api.nvim_win_get_config(win).relative,
      width = vim.api.nvim_win_get_width(win),
      col = vim.api.nvim_win_get_position(win)[2],
      fix = vim.wo[win].winfixwidth, number = vim.wo[win].number,
    }
  ]])
  eq(info.relative, "")
  eq(info.width, 30)
  eq(info.col > 0, true)
  eq({ info.fix, info.number }, { true, false })
end

T["layout"]["restart keeps the terminal's window options"] = MiniTest.new_set({
  parametrize = { { "right" }, { "float" } },
})

T["layout"]["restart keeps the terminal's window options"]["%s"] = function(layout)
  fake("fake", CAT, {}, { terminal = { layout = layout } })
  -- Neovim's own TermOpen autocmd turns off number and signcolumn for new terminals, but
  -- not spell, and users can remove that autocmd.
  child.lua("vim.o.number = true; vim.o.signcolumn = 'yes'; vim.o.spell = true")
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    local new = assert(T.restart())
    return {
      same = new:window() == win,
      number = vim.wo[win].number, signcolumn = vim.wo[win].signcolumn, spell = vim.wo[win].spell,
      fix = vim.wo[win].winfixwidth,
    }
  ]])
  eq(info.same, true)
  eq({ info.number, info.signcolumn, info.spell }, { false, "no", false })
  eq(info.fix, layout == "right")
end

T["layout"]["resizing the editor resizes fractional splits and keeps hand sizes"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 0.5 } } })
  local widths = child.lua([[
    local s = T.open()
    local win = s:window()
    vim.o.columns = 120
    vim.cmd("doautocmd VimResized")
    local fraction = vim.api.nvim_win_get_width(win)
    require("duet").setup({ agent = "fake", terminal = { layout = "right", split = { width = 30 } } })
    return fraction
  ]])
  -- A separate call, so WinResized sees the resize by hand before the editor resize.
  child.lua("vim.api.nvim_win_set_width(T.current():window(), 40)")
  local absolute = child.lua([[
    vim.o.columns = 100
    vim.cmd("doautocmd VimResized")
    return vim.api.nvim_win_get_width(T.current():window())
  ]])
  eq({ widths, absolute }, { 60, 40 })
end

T["layout"]["the default panel leaves room for code on an 80-column editor"] = function()
  fake("fake", CAT)
  child.o.columns = 80
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    return { panel = vim.api.nvim_win_get_width(s:window()), code = vim.api.nvim_win_get_width(code) }
  ]])
  eq(widths, { panel = 59, code = 20 })
end

T["layout"]["shrinking the editor shrinks an absolute split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    local win = s:window()
    local function sizes()
      return { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_width(code) }
    end
    local out = { open = sizes() }
    vim.o.columns = 90
    vim.cmd("doautocmd VimResized")
    out.shrunk = sizes()
    vim.o.columns = 200
    vim.cmd("doautocmd VimResized")
    out.grown = sizes()
    return out
  ]])
  eq(widths, { open = { 80, 119 }, shrunk = { 69, 20 }, grown = { 80, 119 } })
end

T["layout"]["a split resized by hand keeps its size until it no longer fits"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.lua("_G.win = T.open():window()")
  -- A separate call, so WinResized sees the resize by hand before the editor resizes.
  child.lua("vim.api.nvim_win_set_width(win, 40)")
  local widths = {}
  for _, columns in ipairs({ 100, 200, 50, 200 }) do
    child.o.columns = columns
    widths[#widths + 1] = child.lua_get("vim.api.nvim_win_get_width(win)")
  end
  eq(widths, { 40, 40, 29, 40 })
end

-- Ways a split goes and comes back: { name, code run with the session `s` }. `s` is the
-- session shown afterwards.
local SHOWN_AGAIN = {
  { "hide and show", "assert(s:hide()); assert(s:show())" },
  { "restart while shown", "_G.s = assert(s:restart())" },
  { "restart while hidden", "assert(s:hide()); _G.s = assert(s:restart()); assert(s:show())" },
}

T["layout"]["a split resized by hand keeps its size when"] = MiniTest.new_set({
  parametrize = {
    { "right, " .. SHOWN_AGAIN[1][1], "right", SHOWN_AGAIN[1][2] },
    { "bottom, " .. SHOWN_AGAIN[1][1], "bottom", SHOWN_AGAIN[1][2] },
    { "right, " .. SHOWN_AGAIN[2][1], "right", SHOWN_AGAIN[2][2] },
    { "right, " .. SHOWN_AGAIN[3][1], "right", SHOWN_AGAIN[3][2] },
  },
})

T["layout"]["a split resized by hand keeps its size when"]["%s"] = function(_, where, again)
  fake("fake", CAT, {}, { terminal = { layout = where, split = { width = 80, height = 20 } } })
  local get = where == "bottom" and "vim.api.nvim_win_get_height(s:window())"
    or "vim.api.nvim_win_get_width(s:window())"
  local set = where == "bottom" and "nvim_win_set_height" or "nvim_win_set_width"
  child.lua("_G.s = T.open()")
  -- A separate call, so WinResized sees the resize by hand.
  child.lua(("vim.api.%s(s:window(), 10)"):format(set))
  child.lua(again)
  eq(child.lua_get(get), 10)
  -- It is still the size the split keeps: it grows back to it, not to the configured one.
  child.o.columns, child.o.lines = 100, 30
  child.o.columns, child.o.lines = 200, 50
  eq(child.lua_get(get), 10)
end

T["layout"]["a hand size kept across hide and show gives way to"] = MiniTest.new_set({
  parametrize = {
    { "a new size", { layout = "right", split = { width = 60 } }, "vim.api.nvim_win_get_width(s:window())", 60 },
    {
      "a layout on the other axis",
      { layout = "bottom", split = { height = 15 } },
      "vim.api.nvim_win_get_height(s:window())",
      15,
    },
  },
})

T["layout"]["a hand size kept across hide and show gives way to"]["%s"] = function(_, terminal, get, size)
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80, height = 15 } } })
  child.lua("_G.s = T.open()")
  child.lua("vim.api.nvim_win_set_width(s:window(), 30)")
  child.lua("assert(s:hide())")
  child.lua("require('duet').setup(...)", { { agent = "fake", terminal = terminal } })
  child.lua("assert(s:show())")
  eq(child.lua_get(get), size)
end

T["layout"]["a hand size dropped by setup() does not come back with the old size"] = function()
  fake("fake", CAT, {}, { terminal = { split = { width = 80 } } })
  child.lua("_G.s = T.open()")
  child.lua("vim.api.nvim_win_set_width(s:window(), 30)")
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 60 } } })]])
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(child.lua_get("vim.api.nvim_win_get_width(s:window())"), 60)
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 80 } } })]])
  child.lua("assert(s:hide()); assert(s:show())")
  eq(child.lua_get("vim.api.nvim_win_get_width(s:window())"), 80)
end

T["layout"]["splits of one terminal in two tabs keep their own hand sizes"] = function()
  fake("fake", CAT)
  child.lua("_G.s = T.open(); _G.one = s:window()")
  child.lua("vim.api.nvim_win_set_width(one, 40)")
  -- A split opened in a new tab starts from the last hand size.
  child.lua("vim.cmd('tabnew'); assert(s:show()); _G.two = s:window()")
  eq(child.lua_get("vim.api.nvim_win_get_width(two)"), 40)
  child.lua("vim.api.nvim_win_set_width(two, 100)")
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(one), vim.api.nvim_win_get_width(two) }"), { 40, 100 })
end

T["layout"]["a split Neovim shrinks by itself grows back"] = MiniTest.new_set({
  parametrize = {
    { "min_code_width = 0", { split = { width = 80, min_code_width = 0 } }, "", 50 },
    { "winminwidth above min_code_width", {}, "vim.o.winwidth = 30; vim.o.winminwidth = 30", 90 },
  },
})

T["layout"]["a split Neovim shrinks by itself grows back"]["%s"] = function(_, terminal, setup, small)
  fake("fake", CAT, {}, { terminal = terminal })
  child.lua(setup)
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.o.columns = small
  local shrunk = child.lua_get("{ vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_width(code) }")
  child.o.columns = 200
  eq(shrunk[1] < 80, true)
  eq(shrunk[1] + shrunk[2] + 1, small)
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["restarting in a window of the user's does not make it a split"] = function()
  fake("fake", CAT)
  child.lua([[
    _G.left = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    _G.right = vim.api.nvim_get_current_win()
    local s = T.open()
    local buf = s.buf
    s:hide()
    vim.api.nvim_win_set_buf(left, buf)
    assert(T.restart())
  ]])
  local info = child.lua_get([[{
    layout = vim.w[left].duet_layout or false,
    fix = vim.wo[left].winfixwidth,
    terminal = vim.api.nvim_win_get_buf(left) == T.current().buf,
  }]])
  eq(info, { layout = false, fix = false, terminal = true })
  -- duet does not size the window as a panel, so the other one is not squeezed.
  child.o.columns = 150
  eq(child.lua_get("vim.api.nvim_win_get_width(left) ~= 80"), true)
  child.o.columns = 60
  eq(child.lua_get("vim.api.nvim_win_get_width(right) > 1"), true)
end

T["layout"]["a window the terminal left is not a split any more"] = function()
  fake("fake", CAT)
  -- open() focuses the panel, so :only leaves it as the tab's last window, and hiding the
  -- session puts another buffer in it instead of closing it.
  child.lua([[
    local s = T.open()
    _G.win, _G.buf = s:window(), s.buf
    vim.cmd("only")
    assert(s:hide())
  ]])
  eq(
    child.lua_get([[{
      valid = vim.api.nvim_win_is_valid(win),
      layout = vim.w[win].duet_layout or false,
      fix = vim.wo[win].winfixwidth,
    }]]),
    { valid = true, layout = false, fix = false }
  )
  child.lua("vim.cmd('vsplit')")
  eq(child.lua_get("hand(win) or false"), false)
  -- Shown there again and restarted, it is not sized as a panel.
  child.lua("vim.api.nvim_win_set_buf(win, buf); assert(T.restart())")
  eq(child.lua_get("{ vim.w[win].duet_layout or false, vim.wo[win].winfixwidth }"), { false, false })
  child.o.columns = 150
  eq(child.lua_get("vim.api.nvim_win_get_width(win) ~= 80"), true)
end

T["layout"]["a window enlarged on enter is not a hand size"] = MiniTest.new_set({
  parametrize = {
    { "defaults on a narrow editor", {}, 30 },
    { "min_code_width below winwidth", { split = { min_code_width = 10 } }, 100 },
  },
})

T["layout"]["a window enlarged on enter is not a hand size"]["%s"] = function(_, terminal, columns)
  fake("fake", CAT, {}, { terminal = terminal })
  child.o.columns = columns
  -- open() focuses the panel; moving back makes Neovim widen the code to 'winwidth'.
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window enlarged on enter, then left in the same command, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- One call, like `:wincmd h | wincmd p`: Neovim widens the code to 'winwidth', then the
  -- panel, which needs no enlargement, is entered before the WinResized.
  child.lua("vim.api.nvim_set_current_win(code); vim.api.nvim_set_current_win(win)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window entered from an autocmd, with no WinEnter, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- An autocmd that is not nested enters the code window: no WinEnter comes, and Neovim still
  -- widens it to 'winwidth'.
  child.lua([[
    _G.entered = 0
    vim.api.nvim_create_autocmd("WinEnter", { callback = function() _G.entered = _G.entered + 1 end })
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetTestEnter",
      callback = function()
        vim.api.nvim_set_current_win(code)
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "DuetTestEnter" })
  ]])
  eq(
    child.lua_get("{ _G.entered, vim.api.nvim_get_current_win() == code, vim.api.nvim_win_get_width(code) }"),
    { 0, true, 20 }
  )
  eq(child.lua_get("hand(win) or false"), false)
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window entered from an autocmd, then left with a WinEnter, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- One call: an autocmd that is not nested enters the code window, which Neovim widens, then
  -- the panel is entered with a WinEnter before the WinResized.
  child.lua([[
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetTestEnter",
      callback = function()
        vim.api.nvim_set_current_win(code)
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "DuetTestEnter" })
    vim.api.nvim_set_current_win(win)
  ]])
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["the buffer of a session duet let go of gets no hand size"] = function()
  fake("fake", CAT)
  -- The stop fails to wipe the buffer (as E11 does in the command-line window), and so does
  -- the one retry it makes on the next turn, so it survives its session; the panel shows
  -- another buffer meanwhile, so it stays open. The buffer is shown again after the retry,
  -- which would close the windows that show it.
  child.lua([[
    local s = T.open()
    _G.win, _G.buf = s:window(), s.buf
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function() error("E11: Invalid in command-line window") end
    T.close({ stop = true })
    -- Scheduled after the retry, so it runs once that has failed.
    vim.schedule(function()
      vim.api.nvim_buf_delete = delete
      vim.api.nvim_win_set_buf(win, buf)
      _G.shown = true
    end)
  ]])
  child.lua("wait(function() return _G.shown end)")
  eq(child.lua_get("{ #T.list(), T.session_of(buf) or false, vim.w[win].duet_layout }"), { 0, false, "right" })
  -- A separate call, so WinResized sees the resize.
  child.lua("vim.api.nvim_win_set_width(win, 50)")
  eq(child.lua_get("{ hand(win) or false, vim.b[buf].duet_hand or false }"), { false, false })
end

T["layout"]["a resize by hand after an enlargement is still noticed"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- Neovim widens the code to 'winwidth' and takes the columns from the panel.
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }"), { 9, false })
  child.lua("vim.api.nvim_win_set_width(win, 5)")
  eq(child.lua_get("hand(win) or false"), 5)
end

T["layout"]["a resize by hand after an enlargement Neovim did not make is noticed"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- The code window is narrower than 'winwidth', but already as wide as the editor: Neovim
  -- can't widen it, so no WinResized follows the WinEnter.
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 80, false })
  child.lua("vim.api.nvim_win_set_height(win, 5)")
  eq(child.lua_get("hand(win) or false"), 5)
end

T["layout"]["a resize by hand right after entering a window Neovim does not enlarge is noticed"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("_G.taller = vim.api.nvim_win_get_height(win) + 3")
  -- One call: no SafeState comes between entering the code window and the resize, and the
  -- code window gets lower, not wider.
  child.lua("vim.api.nvim_set_current_win(code); vim.api.nvim_win_set_height(win, taller)")
  eq(child.lua_get("hand(win) == taller"), true)
end

T["layout"]["a window entered for its width that grows taller by hand is not enlarged"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("_G.lower = vim.api.nvim_win_get_height(win) - 3")
  -- One call: Neovim was to widen the code window, which can't grow wider; it grows taller
  -- by hand, and the split gets lower.
  child.lua("vim.api.nvim_set_current_win(code); vim.cmd('resize +3')")
  eq(child.lua_get("{ vim.api.nvim_win_get_height(win) == lower, hand(win) == lower }"), { true, true })
end

T["layout"]["restarting in a sidebar of the user's keeps its fixed width"] = function()
  fake("fake", CAT)
  child.lua([[
    vim.cmd("vsplit")
    _G.side = vim.api.nvim_get_current_win()
    vim.wo[side].winfixwidth = true
    local s = T.open()
    local buf = s.buf
    s:hide()
    vim.api.nvim_win_set_buf(side, buf)
    assert(T.restart())
  ]])
  eq(child.lua_get("{ vim.wo[side].winfixwidth, vim.w[side].duet_layout or false }"), { true, false })
end

T["layout"]["a panel showing another buffer is not tracked"] = function()
  fake("fake", CAT)
  child.lua("_G.win = T.open():window(); vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))")
  -- A separate call, so WinResized sees the resize.
  child.lua("vim.api.nvim_win_set_width(win, 50)")
  eq(child.lua_get("hand(win) or false"), false)
end

T["layout"]["a split in another tab follows editor resizes"] = function()
  fake("fake", CAT)
  child.lua("_G.win = T.open():window(); vim.cmd('tabnew')")
  child.o.columns = 90
  child.lua("vim.cmd('tabprevious')")
  local shrunk = child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }")
  child.lua("vim.cmd('tabnext')")
  child.o.columns = 200
  child.lua("vim.cmd('tabprevious')")
  local grown = child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }")
  eq({ shrunk, grown }, { { 69, false }, { 80, false } })
end

T["layout"]["a hand size gives way to a size set with setup()"] = MiniTest.new_set({
  parametrize = { { "from a fraction", 0.5 }, { "from an absolute size", 80 } },
})

T["layout"]["a hand size gives way to a size set with setup()"]["%s"] = function(_, width)
  fake("fake", CAT, {}, { terminal = { split = { width = width } } })
  child.lua("_G.win = T.open():window()")
  -- A separate call, so WinResized sees the resize by hand before the editor resizes.
  child.lua("vim.api.nvim_win_set_width(win, 30)")
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 100 } } })]])
  child.o.columns = 199
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 100)
end

T["layout"]["a tiny editor shares its width with the panel"] = function()
  fake("fake", CAT)
  child.o.columns = 20
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    return { panel = vim.api.nvim_win_get_width(s:window()), code = vim.api.nvim_win_get_width(code) }
  ]])
  eq(widths, { panel = 9, code = 10 })
end

T["layout"]["shrinking the editor shrinks an absolute bottom split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom", split = { height = 30 } } })
  local info = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    local win = s:window()
    vim.o.lines = 20
    vim.cmd("doautocmd VimResized")
    return { panel = vim.api.nvim_win_get_height(win), code = vim.api.nvim_win_get_height(code) }
  ]])
  eq(info.code >= 5, true)
  eq(info.panel, child.lua_get("vim.o.lines - vim.o.cmdheight - 1") - 5 - 1)
end

T["layout"]["resizing keeps a float's own border"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  local cfg = child.lua([[
    local s = T.open()
    require("duet").setup({
      agent = "fake",
      terminal = { layout = "float", float = { width = 1, height = 1, border = "rounded" } },
    })
    vim.cmd("doautocmd VimResized")
    local c = vim.api.nvim_win_get_config(s:window())
    return { width = c.width, col = c.col }
  ]])
  eq(cfg, { width = child.o.columns, col = 0 })
end

T["layout"]["a float stays below the tabline"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  child.o.showtabline = 2
  local row = child.lua("local s = T.open(); return vim.api.nvim_win_get_position(s:window())[1]")
  eq(row, 1)
end

T["layout"]["a float moves below a tabline that appears"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  child.lua("_G.win = T.open():window()")
  local before = child.lua_get("vim.api.nvim_win_get_position(win)[1]")
  child.lua("vim.cmd('tabnew')")
  child.lua("vim.cmd('tabprevious')")
  eq({ before, child.lua_get("vim.api.nvim_win_get_position(win)[1]") }, { 0, 1 })
end

T["layout"]["switching sessions gives the new split its full size"] = function()
  fake("one", CAT)
  fake("two", CAT)
  child.o.columns = 120
  -- The new split opens beside the old one, so it gets only what 'winminwidth' leaves.
  child.lua("vim.o.winwidth = 30; vim.o.winminwidth = 30")
  child.lua("_G.code = vim.api.nvim_get_current_win(); assert(T.open('one'))")
  child.lua("_G.win = assert(T.open('two')):window()")
  local function sizes()
    return child.lua_get([[{
      panel = vim.api.nvim_win_get_width(win),
      code = vim.api.nvim_win_get_width(code),
      hand = hand(win) or false,
    }]])
  end
  eq(sizes(), { panel = 80, code = 39, hand = false })
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(sizes(), { panel = 80, code = 39, hand = false })
end

-- Issue #215: the closed split's columns, and those the new split takes as it grows, are
-- shared among the windows beside it, not given to or taken from the one next to it only.
-- The code is about twice as wide as the document; with 'equalalways', closing the old split
-- makes them equal before duet shares the room.
T["layout"]["switching sessions keeps the shares of the windows beside the split"] = MiniTest.new_set({
  parametrize = { { "right", true }, { "right", false }, { "left", true }, { "left", false } },
})
T["layout"]["switching sessions keeps the shares of the windows beside the split"]["%s, 'equalalways' %s"] = function(
  side,
  equalalways
)
  fake("one", CAT, {}, { terminal = { layout = side, split = { width = 80 } } })
  fake("two", CAT, {}, { terminal = { layout = side, split = { width = 80 } } })
  child.o.columns = 200
  child.o.equalalways = equalalways
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow vnew')
    _G.doc = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_width(code, 133)
  ]])
  local opened = child.lua([[
    _G.one = assert(T.open('one'))
    return vim.tbl_map(vim.api.nvim_win_get_width, { code, doc })
  ]])
  local sizes = child.lua([[
    local two = assert(T.open('two'))
    return {
      one = one:is_visible(),
      widths = vim.tbl_map(vim.api.nvim_win_get_width, { code, doc, two:window() }),
    }
  ]])
  -- 200 columns: the terminal's 80, two separators, 118 shared 133 to 66.
  eq(opened, { 79, 39 })
  eq(sizes, { one = false, widths = { 79, 39, 80 } })
end

-- Changes that take lines from the windows without resizing the editor: { name, change, undo }.
-- Each runs in its own call, so WinResized sees what it did. `laststatus` starts at 0.
local LINES_TAKEN = {
  { "a tab page", { "vim.cmd('tabnew')", "vim.cmd('tabprevious')" }, { "vim.cmd('tabnext')", "vim.cmd('tabclose')" } },
  { "showtabline", { "vim.o.showtabline = 2" }, { "vim.o.showtabline = 1" } },
  { "cmdheight", { "vim.o.cmdheight = 2" }, { "vim.o.cmdheight = 1" } },
  { "laststatus", { "vim.o.laststatus = 2" }, { "vim.o.laststatus = 0" } },
}

-- A bottom split on a 41-line editor, with the tabline shown only for 2+ tabs and no status
-- line for the last window.
local function open_bottom(split)
  fake("fake", CAT, {}, { terminal = { layout = "bottom", split = split } })
  child.o.lines = 41
  child.lua("vim.o.showtabline = 1; vim.o.laststatus = 0")
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
end

local function run_all(calls)
  for _, call in ipairs(calls) do
    child.lua(call)
  end
end

T["layout"]["the code keeps min_code_height when lines are taken"] = MiniTest.new_set({ parametrize = LINES_TAKEN })

T["layout"]["the code keeps min_code_height when lines are taken"]["%s"] = function(_, change, undo)
  -- An absolute height too large for the editor is capped: the code gets exactly 5 lines.
  open_bottom({ height = 100 })
  local function sizes()
    return child.lua_get("{ vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_height(code) }")
  end
  local opened = sizes()
  run_all(change)
  local taken = sizes()
  run_all(undo)
  eq({ opened[2], taken[2], sizes() }, { 5, 5, opened })
  eq(taken[1] < opened[1], true)
  eq(child.lua_get("hand(win) or false"), false)
end

T["layout"]["a hand size survives lines being taken"] = MiniTest.new_set({ parametrize = LINES_TAKEN })

T["layout"]["a hand size survives lines being taken"]["%s"] = function(_, change, undo)
  -- With no minimum, the split can take every line but the code's 'winminheight'.
  open_bottom({ height = 10, min_code_height = 0 })
  child.lua("vim.api.nvim_win_set_height(win, 100)")
  local hand = child.lua_get("hand(win)")
  eq(hand, child.lua_get("vim.api.nvim_win_get_height(win)"))
  run_all(change)
  eq(child.lua_get("hand(win)"), hand)
  run_all(undo)
  eq(child.lua_get("{ vim.api.nvim_win_get_height(win), hand(win) }"), { hand, hand })
end

T["layout"]["a float moved by hand stays put when the room does not change"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  child.o.showtabline = 2
  child.lua("_G.win = T.open():window()")
  child.lua("vim.api.nvim_win_set_config(win, { relative = 'editor', row = 3, col = 3, width = 20, height = 5 })")
  -- A tab switch and setting an option to the value it has leave the room as it was.
  run_all({ "vim.cmd('tabnew')", "vim.cmd('tabprevious')", "vim.o.cmdheight = vim.o.cmdheight" })
  eq(
    child.lua_get(
      "(function() local c = vim.api.nvim_win_get_config(win) return { c.row, c.col, c.width, c.height } end)()"
    ),
    { 3, 3, 20, 5 }
  )
end

T["layout"]["a change in the room leaves the splits of other tabs alone"] = function()
  open_bottom({ height = 100 })
  child.lua("vim.o.cmdheight = 3")
  local sizes = "{ vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_height(code) }"
  local before = child.lua_get(sizes)
  -- The new tab shows the tabline; 'cmdheight' is local to it.
  child.lua("vim.cmd('tabnew')")
  child.lua("vim.o.cmdheight = 1")
  eq(child.lua_get(sizes), before)
  child.lua("vim.cmd('tabprevious')")
  eq(child.lua_get("{ vim.api.nvim_win_get_height(code), hand(win) or false }"), { 5, false })
end

T["layout"]["entering a tab with its own cmdheight keeps room for code"] = function()
  open_bottom({ height = 100 })
  child.lua("vim.o.cmdheight = 3")
  child.lua("vim.cmd('tabnew')")
  -- 'cmdheight' is local to a tab page: this one does not change the first tab's.
  child.lua("vim.o.cmdheight = 1")
  child.lua("vim.cmd('tabprevious')")
  eq(child.lua_get("{ vim.o.cmdheight, vim.api.nvim_win_get_height(code) }"), { 3, 5 })
end

T["layout"]["hides a split that is the last window"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  local info = child.lua([[
    local s = T.open()
    vim.cmd("only")
    s:hide()
    return { visible = s:is_visible(), running = running(s.job), wins = #vim.api.nvim_list_wins() }
  ]])
  eq(info, { visible = false, running = true, wins = 1 })
end

-- A column of two rows right of the code: code | col(row(a | b), row(c | d)). No window
-- resizes the column as a whole.
local COLUMN_OF_ROWS = [[vim.cmd('rightbelow vnew | split | vsplit')
  local a = vim.api.nvim_get_current_win()
  vim.cmd('wincmd l')
  local b = vim.api.nvim_get_current_win()
  vim.cmd('wincmd j | vsplit')
  local c = vim.api.nvim_get_current_win()
  vim.cmd('wincmd l')
  _G.sized = { code, a, b, c, vim.api.nvim_get_current_win() }]]

-- Issue #194: a split opened at the edge takes its room from all the windows beside it, in
-- proportion, not only from the one next to it. `setup` runs before the session opens, with
-- `_G.code` the first window; the case returns the widths (or heights) of `_G.sized`.
T["layout"]["a split opened again shares its room"] = MiniTest.new_set({
  parametrize = {
    {
      "with a window right of the code",
      { layout = "right", split = { width = 80 } },
      120,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      -- 38 columns left (120, 80 and two separators), shared evenly as before: not 37 and 1.
      { 19, 19 },
    },
    {
      "with a window right of the code, on a wide editor",
      { layout = "right", split = { width = 80 } },
      200,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 59, 59 },
    },
    {
      "on the left",
      { layout = "left", split = { width = 80 } },
      120,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 19, 19 },
    },
    {
      "beside a column of two windows",
      { layout = "right", split = { width = 80 } },
      200,
      "vim.cmd('rightbelow vnew | split'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 59, 59 },
    },
    {
      -- The column's top is a row. The code and the column keep their proportions (66 and 133
      -- before), the column resized through the window below the row; the row's windows keep
      -- theirs too (halves of its 79), not 50 and 28 as Neovim leaves them.
      "beside a column whose top is split again",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('rightbelow vnew | split | vsplit')
        local top = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        local right = vim.api.nvim_get_current_win()
        vim.cmd('wincmd j')
        _G.sized = { code, vim.api.nvim_get_current_win(), top, right }]],
      "width",
      { 39, 79, 39, 39 },
    },
    {
      -- The top frame is a column: the split takes its room from all of it, and the code and
      -- the document share what is left of the row above the bottom window.
      "with a window across the tab below the code",
      { layout = "right", split = { width = 80 } },
      120,
      [[vim.cmd('rightbelow vnew')
        local doc = vim.api.nvim_get_current_win()
        vim.cmd('botright new')
        _G.sized = { code, doc, vim.api.nvim_get_current_win() }]],
      "width",
      { 19, 19, 39 },
    },
    {
      "and leaves a window that fixes its width",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('topleft vnew'); vim.wo.winfixwidth = true; vim.api.nvim_win_set_width(0, 20)
        local side = vim.api.nvim_get_current_win()
        vim.cmd('wincmd p | rightbelow vnew')
        _G.sized = { side, code, vim.api.nvim_get_current_win() }]],
      "width",
      { 20, 49, 48 },
    },
    {
      -- Issue #215: no window resizes the column as a whole; the code is sized, the column
      -- gets the rest, then each row shares its own.
      "beside a column of two rows",
      { layout = "right", split = { width = 80 } },
      200,
      COLUMN_OF_ROWS,
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      "on the left, beside a column of two rows",
      { layout = "left", split = { width = 80 } },
      200,
      COLUMN_OF_ROWS,
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      -- The code, the last, is sized after the others and takes its room from the column
      -- before it.
      "with a column of two rows before the code",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('leftabove vnew | split | vsplit')
        local a = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        local b = vim.api.nvim_get_current_win()
        vim.cmd('wincmd j | vsplit')
        local c = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        _G.sized = { code, a, b, c, vim.api.nvim_get_current_win() }]],
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      "below",
      { layout = "bottom", split = { height = 20 } },
      120,
      "vim.cmd('rightbelow new'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "height",
      { 8, 8 },
    },
  },
})

T["layout"]["a split opened again shares its room"]["%s"] = function(_, terminal, columns, setup, axis, want)
  fake("fake", CAT, {}, { terminal = terminal })
  child.o.columns = columns
  child.o.lines = 40
  child.lua("_G.code = vim.api.nvim_get_current_win()")
  child.lua(setup)
  local get = axis == "width" and "nvim_win_get_width" or "nvim_win_get_height"
  local sizes = child.lua(
    [[
    local get = vim.api[...]
    local function sizes()
      return vim.tbl_map(get, sized)
    end
    local s = T.open()
    s:hide()
    assert(s:show())
    return { shown = sizes(), terminal = get(s:window()) }
  ]],
    { get }
  )
  eq(sizes.shown, want)
  eq(sizes.terminal, axis == "width" and 80 or 20)
end

-- A column of rows 9 columns wide, its share of the room would be 5: less than its windows
-- can have, so Neovim would take the rest from the split. The room is not shared then, and
-- the split keeps its size, not taken for one the user gave it.
T["layout"]["a split opened again does not share below what a column of rows can have"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua("_G.code = vim.api.nvim_get_current_win()")
  child.lua(COLUMN_OF_ROWS)
  child.lua("vim.o.winminwidth = 3; vim.api.nvim_win_set_width(code, 190)")
  child.lua("_G.s = T.open()")
  local info = child.lua([[
    s:hide()
    vim.api.nvim_win_set_width(code, 190)
    assert(s:show())
    return { terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(info, { terminal = 80 })
  -- A separate call, so WinResized has run.
  eq(child.lua_get("hand(s:window()) or false"), false)
end

-- Sizing the code, the last, takes cells from the frames after it first: a sidebar column
-- with a window that fixes its width is a frame Neovim does not skip, so nothing is shared.
T["layout"]["a split opened again leaves a fixed column after the code"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "left", split = { width = 80 } } })
  child.o.columns = 200
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('leftabove vnew | split | vsplit | wincmd j | vsplit')
    vim.cmd('wincmd t')
    vim.api.nvim_set_current_win(code)
    vim.cmd('botright vnew')
    _G.tree = vim.api.nvim_get_current_win()
    vim.wo.winfixwidth = true
    vim.cmd('split')
    vim.wo.winfixwidth = false
    vim.api.nvim_win_set_width(tree, 20)
  ]])
  local widths = child.lua([[
    local s = T.open()
    s:hide()
    assert(s:show())
    return { tree = vim.api.nvim_win_get_width(tree), terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(widths, { tree = 20, terminal = 80 })
end

-- A sidebar column between the code and the document: sizing the code would take its cells.
T["layout"]["a split opened again leaves a fixed column between the windows it shares with"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow vnew')
    _G.tree = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow split')
    vim.cmd('botright vnew')
    vim.wo[tree].winfixwidth = true
    vim.api.nvim_win_set_width(tree, 20)
    assert(vim.fn.winlayout()[2][2][1] == "col")
  ]])
  local widths = child.lua([[
    local s = T.open()
    s:hide()
    assert(s:show())
    return { tree = vim.api.nvim_win_get_width(tree), terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(widths, { tree = 20, terminal = 80 })
end

T["layout"]["a split opened again at its hand size shares the room of that size"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua(
    "_G.code = vim.api.nvim_get_current_win(); vim.cmd('rightbelow vnew'); _G.doc = vim.api.nvim_get_current_win()"
  )
  child.lua("_G.s = T.open()")
  -- A separate call, so WinResized sees the resize by hand.
  child.lua("vim.api.nvim_win_set_width(s:window(), 120)")
  local sizes = child.lua([[
    s:hide()
    assert(s:show())
    return vim.tbl_map(vim.api.nvim_win_get_width, { code, doc, s:window() })
  ]])
  -- 200 columns: 120 for the terminal, two separators, 78 shared evenly.
  eq(sizes, { 39, 39, 120 })
end

return T
