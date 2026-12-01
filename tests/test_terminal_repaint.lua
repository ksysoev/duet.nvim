-- duet.terminal.repaint: the agent redraws after a tab closes (#207).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local repaint = require("duet.terminal.repaint")

local T = MiniTest.new_set()

T["shrunk_rows"] = MiniTest.new_set({ parametrize = { { 40, 39 }, { 2, 1 }, { 1, 2 } } })

T["shrunk_rows"]["one row less, or more for a terminal a row high"] = function(rows, want)
  eq(repaint.shrunk_rows(rows), want)
end

-- With a session in a child ----------------------------------------------------------

local child = h.new_child()

-- An agent that prints its pty's size (`size <rows> <cols>`) on each SIGWINCH.
local WINCH = { "sh", "-c", "trap 'echo size $(stty size)' WINCH; echo started; while :; do sleep 0.02; done" }

local function start()
  child.setup()
  child.o.columns, child.o.lines = 160, 40
  child.lua(
    [[
    h.fake_agent({ name = "winch", cmd = ... })
    require("duet").setup({ agent = "winch" })
    _G.T = require("duet.terminal")
    _G.s = assert(T.open())
    assert(_G.wait(function() return h.terminal_text(s.buf):find("started", 1, true) ~= nil end))
    -- The size Neovim gives the terminal, as stty prints it.
    _G.stty = function(rows_delta)
      local cols, rows = require("duet.terminal.repaint").window_size(s.buf)
      return ("size %d %d"):format(rows + (rows_delta or 0), cols)
    end
    _G.sizes = function()
      local seen = {}
      for line in h.terminal_text(s.buf):gmatch("size %d+ %d+") do
        seen[#seen + 1] = line
      end
      return seen
    end
  ]],
    { WINCH }
  )
end

local S = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })
T["with a session"] = S

S["a closed tab marks the session at once, then resizes the pty a row smaller and back"] = function()
  local marked = child.lua([[
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    return s:repainting()
  ]])
  eq(marked, true)
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  -- The agent saw the smaller size, then its own (Neovim's resize during :tabclose may add
  -- one of its own before them, on some systems).
  local sizes, want = unpack(child.lua("return { sizes(), { stty(-1), stty() } }"))
  eq(vim.list_slice(sizes, #sizes - 1), want)
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }"))
  eq(child.lua("return { require('duet.terminal.screen').pty_size(s) }"), { cols, rows })
end

S["`:tabnew | tabclose` from the terminal's window: the pty is back at the window's size"] = function()
  -- Neovim (0.12) leaves the pty as wide as the new tab's window here, with no resize to come.
  child.lua([[
    vim.api.nvim_set_current_win(s:window())
    vim.cmd("tabnew | tabclose")
  ]])
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }"))
  eq(child.lua("return { require('duet.terminal.screen').pty_size(s) }"), { cols, rows })
  local sizes = child.lua("return sizes()")
  eq(sizes[#sizes], child.lua("return stty()"))
end

S["the size Neovim gives the terminal leaves out a window's number column"] = function()
  local before = child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }")
  child.lua("vim.wo[s:window()].number = true")
  local after = child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }")
  eq(after, { before[1] - child.lua("return vim.fn.getwininfo(s:window())[1].textoff"), before[2] })
end

S["a hidden terminal is not repainted"] = function()
  local marked = child.lua([[
    s:hide()
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    return s:repainting()
  ]])
  eq(marked, true)
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  eq(child.lua("return sizes()"), {})
end

S["a session stopped while it repaints ends the repaint"] = function()
  child.lua([[
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    -- On the next turn, the pty is a row smaller: stop the session then.
    vim.schedule(function()
      _G.phase_seen = s:repainting()
      s:stop()
    end)
  ]])
  eq(child.lua("return _G.wait(function() return _G.phase_seen ~= nil and not s:repainting() end)"), true)
  eq(child.lua("return _G.phase_seen"), true)
end

S["a send in the turn the tab closes waits for the repaint"] = function()
  child.lua([[
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    require("duet").send("hello")
  ]])
  -- `cat` is not running in this agent, so the paste shows only as the shell's input; what
  -- matters is that the bytes arrive after the second resize.
  eq(child.lua("return _G.wait(function() return h.terminal_text(s.buf):find('hello', 1, true) ~= nil end)"), true)
  local text = child.lua("return h.terminal_text(s.buf)")
  local back = text:find(child.lua("return stty()"), text:find(child.lua("return stty(-1)"), 1, true), true)
  eq(back ~= nil and back < text:find("hello", 1, true), true)
end

return T
