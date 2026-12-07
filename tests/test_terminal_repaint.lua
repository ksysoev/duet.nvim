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

T["tabline_went_away"] = MiniTest.new_set({
  parametrize = {
    { "showtabline=1, one tab left: the tabline went away", 1, 1, true },
    { "showtabline=1, two tabs left: it stays", 1, 2, false },
    { "showtabline=2, one tab left: it always shows", 2, 1, false },
    { "showtabline=0, one tab left: it never shows", 0, 1, false },
  },
})

T["tabline_went_away"]["only when a close leaves one tab with showtabline=1"] = function(_, showtabline, tabs, want)
  eq(repaint.tabline_went_away(showtabline, tabs), want)
end

---Whether `list`, from index `from` on, has `a` and, later, `b`.
---@param list string[]
---@param from integer
---@param a string
---@param b string
---@return boolean
local function follows(list, from, a, b)
  local seen_a = false
  for i = from, #list do
    if list[i] == a then
      seen_a = true
    elseif seen_a and list[i] == b then
      return true
    end
  end
  return false
end

-- With a session in a child ----------------------------------------------------------

local child = h.new_child()

-- An agent that prints its pty's size (`size <rows> <cols>`) on each SIGWINCH.
local WINCH = { "sh", "-c", "trap 'echo size $(stty size)' WINCH; echo started; while :; do sleep 0.02; done" }
-- The same, slower than REPAINT_MS to read its size after a SIGWINCH, as a loaded machine can be
-- (and well within REPAINT_MAX_MS).
local SLOW_WINCH =
  { "sh", "-c", "trap 'sleep 0.25; echo size $(stty size)' WINCH; echo started; while :; do sleep 0.02; done" }
-- An agent that prints nothing on a SIGWINCH.
local SILENT = { "sh", "-c", "echo started; while :; do sleep 0.02; done" }

---Start the child with a session of the agent `cmd`.
---@param cmd string[]
local function start(cmd)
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
    -- Every jobresize() call, as { columns, rows }.
    _G.resizes = {}
    local jobresize = vim.fn.jobresize
    vim.fn.jobresize = function(job, columns, rows)
      table.insert(_G.resizes, { columns, rows })
      return jobresize(job, columns, rows)
    end
    _G.sizes = function()
      local seen = {}
      for line in h.terminal_text(s.buf):gmatch("size %d+ %d+") do
        seen[#seen + 1] = line
      end
      return seen
    end
  ]],
    { cmd }
  )
end

local S = MiniTest.new_set({
  hooks = {
    pre_case = function()
      start(WINCH)
    end,
    post_once = child.stop,
  },
})
T["with a session"] = S

S["a closed tab marks the session at once, then resizes the pty a row smaller and back"] = function()
  local before = #child.lua("return sizes()")
  local marked = child.lua([[
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    return s:repainting()
  ]])
  eq(marked, true)
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  -- After the close, the agent saw the smaller size, then its own (Neovim's own resize during
  -- :tabclose may add one, on some systems, but never the smaller size).
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }"))
  eq(child.lua("return _G.resizes"), { { cols, rows - 1 }, { cols, rows } })
  -- The agent prints each size when it handles its SIGWINCH, which on a slow machine can be
  -- after the repaint has ended: wait for it.
  local small, same = unpack(child.lua("return { stty(-1), stty() }"))
  local function redrawn()
    return follows(child.lua("return sizes()"), before + 1, small, same)
  end
  h.wait(redrawn)
  eq(redrawn(), true)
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

---Close a tab with `setup` run first (Ex commands), and tell whether that marked the session
---and what duet resized.
---@param setup string
---@return { marked: boolean, resizes: integer[][] }
local function close_tab(setup)
  return child.lua(
    [[
    vim.cmd(...)
    vim.cmd("tabclose")
    local marked = s:repainting()
    -- A send waits for nothing: it is pasted in this turn.
    require("duet").send("hello")
    _G.wait(function() return h.terminal_text(s.buf):find("hello", 1, true) ~= nil end)
    return { marked = marked, resizes = _G.resizes }
  ]],
    { setup }
  )
end

S["closing one of three tabs leaves the tabline: no repaint"] = function()
  eq(close_tab("tabnew | tabnew"), { marked = false, resizes = {} })
  eq(child.lua("return sizes()"), {})
end

S["closing a tab with showtabline=2 leaves the tabline: no repaint"] = function()
  -- Turning the tabline on is a real resize: look only at what the agent prints after it.
  local from = child.lua([[
    vim.o.showtabline = 2
    local stty = _G.stty()
    _G.wait(function() return h.terminal_text(s.buf):find(stty, 1, true) ~= nil end)
    return #h.terminal_text(s.buf) + 1
  ]])
  eq(close_tab("tabnew"), { marked = false, resizes = {} })
  -- The agent never gets the smaller size a repaint would give. Neovim may resize the pty itself,
  -- on a redraw while the new tab shows (it can leave it as wide as that tab's window, #505), so
  -- the agent may print other sizes.
  h.settle(300)
  eq(child.lua("return _G.resizes"), {})
  local text = child.lua("return h.terminal_text(s.buf)")
  eq(text:find(child.lua("return stty(-1)"), from, true), nil)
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
  local shrunk = child.lua([[
    local cols, rows = require("duet.terminal.repaint").window_size(s.buf)
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    -- Stop it once duet has made the pty a row smaller, before it gives the size back.
    local shrunk = _G.wait(function()
      return #_G.resizes == 1
    end)
    s:stop()
    return { shrunk, _G.resizes[1], { cols, rows - 1 } }
  ]])
  eq(shrunk[1], true)
  eq(shrunk[2], shrunk[3])
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  -- Its polls ended with the session: the size is never given back.
  eq(child.lua("return #_G.resizes"), 1)
end

S["a send in the turn the tab closes waits for the repaint"] = function()
  -- The tabline that :tabnew shows may make the agent print sizes of its own: look only at
  -- what it prints after the close.
  local from = #child.lua("return h.terminal_text(s.buf)") + 1
  child.lua([[
    vim.cmd("tabnew")
    vim.cmd("tabclose")
    require("duet").send("hello")
  ]])
  -- `cat` is not running in this agent, so the paste shows only as the shell's input; what
  -- matters is that the bytes arrive after the second resize.
  eq(child.lua("return _G.wait(function() return h.terminal_text(s.buf):find('hello', 1, true) ~= nil end)"), true)
  local text = child.lua("return h.terminal_text(s.buf)")
  local small = text:find(child.lua("return stty(-1)"), from, true)
  eq(small ~= nil, true)
  local back = text:find(child.lua("return stty()"), small, true)
  eq(back ~= nil and back < text:find("hello", from, true), true)
end

-- An agent slower than REPAINT_MS, and one that draws nothing on a resize. The repaint starts
-- from repaint.tab_closed() with the one tab (showtabline=1): no tab opens or closes, so Neovim
-- makes no resize of its own the agent could answer instead.

---Start a repaint of the session `s`, send "hello" in the same turn and wait for it.
---@return { marked: boolean, sent: boolean }
local function repaint_and_send()
  return child.lua([[
    require("duet.terminal.repaint").tab_closed({ s })
    local marked = s:repainting()
    require("duet").send("hello")
    local sent = _G.wait(function() return h.terminal_text(s.buf):find("hello", 1, true) ~= nil end)
    return { marked = marked, sent = sent }
  ]])
end

T["with a slow agent"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      start(SLOW_WINCH)
    end,
    post_once = child.stop,
  },
})

T["with a slow agent"]["it reads the smaller size, then its own, before a send"] = function()
  local from = #child.lua("return h.terminal_text(s.buf)") + 1
  eq(repaint_and_send(), { marked = true, sent = true })
  local text = child.lua("return h.terminal_text(s.buf)")
  local small = text:find(child.lua("return stty(-1)"), from, true)
  local back = small and text:find(child.lua("return stty()"), small, true)
  eq({ small ~= nil, back ~= nil }, { true, true })
  eq(back < text:find("hello", from, true), true)
end

-- The repaint's steps with a session whose polls and clock the case steps through, so the order
-- of the agent's output and duet's resizes does not depend on how loaded the machine is (#505).

local F = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua([[
        -- The clock and the pending polls, stepped by step(ms): each step is one poll interval.
        _G.now, _G.polls = 0, {}
        vim.uv.now = function() return _G.now end
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_win_set_buf(0, buf)
        _G.fs = {
          id = "fake",
          buf = buf,
          job = -1,
          is_running = function() return true end,
          poll = function(_, ms, check, cb)
            table.insert(_G.polls, { start = _G.now, ms = ms, check = check, cb = cb })
          end,
        }
        _G.resizes = {}
        vim.fn.jobresize = function(_, columns, rows)
          table.insert(_G.resizes, { columns, rows })
          return 1
        end
        _G.step = function(ms)
          for _ = 1, ms / 50 do
            _G.now = _G.now + 50
            local due = _G.polls
            _G.polls = {}
            for _, p in ipairs(due) do
              if p.check() then
                p.cb(nil, false)
              elseif _G.now - p.start >= p.ms then
                p.cb(nil, true)
              else
                table.insert(_G.polls, p)
              end
            end
          end
        end
        -- The agent draws something.
        _G.draw = function() vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "drawn" }) end
      ]])
    end,
    post_once = child.stop,
  },
})
T["with a stepped clock"] = F

F["output that comes before the first resize is not taken as its answer"] = function()
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(fs.buf) }"))
  child.lua("require('duet.terminal.repaint').tab_closed({ fs }); step(50)")
  -- The agent still draws, answering a resize Neovim made while the tab closed: no resize yet.
  child.lua("draw(); step(50)")
  eq(child.lua("step(100); return _G.resizes"), {})
  -- Quiet for REPAINT_MS: the pty a row smaller.
  eq(child.lua("step(50); return _G.resizes"), { { cols, rows - 1 } })
  -- No answer yet: the size is not given back.
  eq(child.lua("step(200); return _G.resizes"), { { cols, rows - 1 } })
  -- Its answer: the size back once REPAINT_MS has passed since the resize.
  eq(child.lua("draw(); step(50); return _G.resizes"), { { cols, rows - 1 }, { cols, rows } })
  eq(child.lua("draw(); step(150); return require('duet.terminal.repaint').active(fs)"), false)
end

F["an agent that keeps drawing is resized after REPAINT_MAX_MS"] = function()
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(fs.buf) }"))
  local max = child.lua("return require('duet.terminal.repaint').REPAINT_MAX_MS")
  child.lua("require('duet.terminal.repaint').tab_closed({ fs }); step(50)")
  child.lua(("for _ = 1, %d / 50 - 1 do draw(); step(50) end"):format(max))
  eq(child.lua("return _G.resizes"), {})
  eq(child.lua("draw(); step(50); return _G.resizes"), { { cols, rows - 1 } })
end

T["with an agent that draws nothing"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      start(SILENT)
    end,
    post_once = child.stop,
  },
})

T["with an agent that draws nothing"]["the repaint still ends, and a send goes"] = function()
  local cols, rows = unpack(child.lua("return { require('duet.terminal.repaint').window_size(s.buf) }"))
  eq(repaint_and_send(), { marked = true, sent = true })
  eq(child.lua("return _G.wait(function() return not s:repainting() end)"), true)
  eq(child.lua("return _G.resizes"), { { cols, rows - 1 }, { cols, rows } })
end

return T
