-- Acceptance tests of opening file links with the mouse (issue #104): CTRL-click in the
-- agent's terminal from Terminal and Normal mode, clicks that are not on a link, double
-- clicks, your own mapping of the click, and `open_link_mouse` bound to another key or
-- turned off. Clicks are injected one event per input, as a terminal sends them.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- Turns on mouse tracking (SGR), as TUIs such as Claude Code do: the terminal then sends
-- the agent the clicks duet does not take, which `e.record` shows.
local TRACK = "\27[?1000h\27[?1006h"

---Write lua/a.lua and lua/b.lua in the project, then `e.open_agent`. Opened links are
---counted in `_G.opens` (a flash with `DuetLinkFlash` for each).
---@param child table
---@param text string
---@param config? table
local function open_agent(child, text, config)
  e.write_file(child, "lua/a.lua", e.numbered(40))
  e.write_file(child, "lua/b.lua", e.numbered(40))
  e.open_agent(child, text, config)
  child.lua([[
    _G.opens = 0
    local range = vim.hl.range
    vim.hl.range = function(buf, ns, group, ...)
      if group == "DuetLinkFlash" then
        _G.opens = _G.opens + 1
      end
      return range(buf, ns, group, ...)
    end
  ]])
end

---Wait until a click has opened a file: the current window is no longer the terminal.
---@param child table
local function wait_opened(child)
  local opened = h.wait(function()
    return not e.where(child).terminal
  end)
  eq(opened, true)
end

---Wait until the child has handled the input sent so far, then return `_G.opens`.
---@param child table
---@return integer
local function opens(child)
  e.type(child, "<Ignore>")
  return child.lua_get("_G.opens")
end

---Whether the agent has read a mouse press with CTRL (SGR, button 0 + 16), after waiting for
---one for a while when `wait`.
---@param child table
---@param wait? boolean
---@return boolean
local function agent_got_ctrl_click(child, wait)
  local function got()
    return e.record(child):find("\27[<16;", 1, true) ~= nil
  end
  if wait then
    return h.wait(got)
  end
  return got()
end

---Make sure the agent has read all the input sent so far: send a line and wait for its echo.
---@param child table
local function agent_read_all(child)
  e.cmd(child, "Duet send sentinel")
  e.wait_for_terminal(child, "echo: sentinel")
end

-- Criterion 7 ------------------------------------------------------------------------

local click, click_child = e.new_set()
T["CTRL-click"] = click

click["on a link opens it from Terminal mode"] = function()
  local child = click_child
  local code = child.api.nvim_get_current_win()
  open_agent(child, "see lua/a.lua:12 now")
  e.click(child, "lua/a.lua:12", nil, 3)
  wait_opened(child)
  local at = e.where(child)
  eq({ at.win, at.name, at.line }, { code, child.project .. "/lua/a.lua", 12 })
  eq(e.mode(child), "n")
  eq(e.notes(child), {})
end

click["on a link opens it from Normal mode"] = function()
  local child = click_child
  open_agent(child, "see lua/a.lua:12:5 now")
  e.type(child, [[<C-\><C-n>]])
  e.wait_for_mode(child, "nt")
  e.click(child, "lua/a.lua")
  wait_opened(child)
  local at = e.where(child)
  eq({ at.name, at.line, at.col }, { child.project .. "/lua/a.lua", 12, 5 })
  eq(e.notes(child), {})
end

click["on text that is not a link does nothing, and the agent does not get it"] = function()
  local child = click_child
  open_agent(child, TRACK .. "nothing here")
  e.click(child, "nothing", nil, 2, "<C-LeftRelease>")
  agent_read_all(child)
  eq({ e.where(child).terminal, e.mode(child), opens(child) }, { true, "t", 0 })
  eq(agent_got_ctrl_click(child), false)
  eq(e.notes(child), {})
end

click["off the terminal's text, on its status line, is passed on to your mapping"] = function()
  local child = click_child
  e.cmd(child, [[lua vim.keymap.set("n", "<C-LeftMouse>", function() _G.hit = vim.fn.getmousepos() end)]])
  open_agent(child, "see lua/a.lua:12 now")
  local win = e.session(child).window
  local pos = child.fn.win_screenpos(win)
  -- The status line is the row below the window.
  e.click_at(child, pos[1] + child.api.nvim_win_get_height(win), pos[2] + 5)
  eq(
    h.wait(function()
      return child.lua_get("_G.hit ~= nil")
    end),
    true
  )
  eq(child.lua_get("{ _G.hit.winid, _G.hit.line }"), { win, 0 })
  eq(opens(child), 0)
  -- duet's own mapping of the click is back in the terminal.
  local desc = child.lua_get(
    "vim.api.nvim_buf_call(..., function() return vim.fn.maparg('<C-LeftMouse>', 'n', false, true).desc end)",
    { e.session(child).buf }
  )
  eq(desc, "duet: open the file link clicked")
end

click["double, on a link, opens it once (#54)"] = function()
  local child = click_child
  local code = child.api.nvim_get_current_win()
  open_agent(child, TRACK .. "see lua/a.lua:12 now")
  e.click(child, "lua/a.lua", nil, 0, "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  wait_opened(child)
  eq(opens(child), 1)
  eq({ e.where(child).win, child.v.errmsg }, { code, "" })
  agent_read_all(child)
  eq(agent_got_ctrl_click(child), false)
end

click["right after a plain click opens the link once (#61)"] = function()
  local child = click_child
  local code = child.api.nvim_get_current_win()
  open_agent(child, TRACK .. "see lua/a.lua:12 now")
  -- Neovim reads the CTRL-click as the second click at the place: <C-2-LeftMouse>.
  e.click(child, "lua/a.lua", "<LeftMouse>", 0, "<LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  wait_opened(child)
  eq(opens(child), 1)
  eq({ e.where(child).win, e.where(child).line, child.v.errmsg }, { code, 12, "" })
  -- The agent got the plain click, not the CTRL-click.
  eq(
    h.wait(function()
      return e.record(child):find("\27[<0;", 1, true) ~= nil
    end),
    true
  )
  eq(agent_got_ctrl_click(child), false)
  eq(e.notes(child), {})
end

-- When the link fails to open, the terminal stays current and its next CTRL-press comes to
-- duet's mapping of the double click again: it must be kept with the click, not followed.
local failing, failing_child = e.new_set({
  parametrize = {
    { "double, on a link (#54)", false, "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>" },
    {
      "double, right after a plain click (#61)",
      "<LeftMouse>",
      "<LeftRelease> <C-LeftMouse> <C-LeftRelease> <C-LeftMouse> <C-LeftRelease>",
    },
  },
})
T["CTRL-click on a link that fails to open"] = failing

failing["%s: acts once, and you stay in the terminal"] = function(_, first, rest)
  local child = failing_child
  -- Your own autocommand fails to read the file, wherever it is edited.
  e.cmd(child, [[autocmd BufReadPre */lua/a.lua lua error("boom")]])
  open_agent(child, TRACK .. "see lua/a.lua:12 now")
  e.click(child, "lua/a.lua", first or nil, 0, rest)
  eq(
    h.wait(function()
      return #e.notes(child) > 0
    end),
    true
  )
  eq(opens(child), 0)
  local notes = e.notes(child)
  eq({ #notes, notes[1].msg:find("[duet] links: cannot open 'lua/a.lua'", 1, true) ~= nil }, { 1, true })
  eq({ e.where(child).terminal, e.mode(child), child.v.errmsg }, { true, "t", "" })
  agent_read_all(child)
  eq(agent_got_ctrl_click(child), false)
end

local mapping, mapping_child = e.new_set({ parametrize = { { "Terminal mode", "t" }, { "Normal mode", "nt" } } })
T["your own <C-LeftMouse> mapping"] = mapping

mapping["still works in another window, clicked from the terminal in %s"] = function(_, mode)
  local child = mapping_child
  e.cmd(child, [[lua vim.keymap.set("n", "<C-LeftMouse>", function() _G.hit = vim.fn.getmousepos().winid end)]])
  local code = child.api.nvim_get_current_win()
  open_agent(child, "see lua/a.lua:12 now")
  if mode == "nt" then
    e.type(child, [[<C-\><C-n>]])
  end
  e.wait_for_mode(child, mode)
  local pos = child.fn.win_screenpos(code)
  e.click_at(child, pos[1] + 2, pos[2] + 2)
  eq(
    h.wait(function()
      return child.lua_get("_G.hit ~= nil")
    end),
    true
  )
  eq(child.lua_get("_G.hit"), code)
  eq(opens(child), 0)
  local desc = child.lua_get(
    "vim.api.nvim_buf_call(..., function() return vim.fn.maparg('<C-LeftMouse>', 'n', false, true).desc end)",
    { e.session(child).buf }
  )
  eq(desc, "duet: open the file link clicked")
end

local keys, keys_child = e.new_set()
T["open_link_mouse"] = keys

keys["rebound to <M-LeftMouse>: that click opens, CTRL-click goes to the agent"] = function()
  local child = keys_child
  e.cmd(child, "set mousetime=1") -- the second click is not a double click
  open_agent(child, TRACK .. "see lua/a.lua:12 now", {
    terminal = { keys = { ["<C-LeftMouse>"] = false, ["<M-LeftMouse>"] = "open_link_mouse" } },
  })
  e.click(child, "lua/a.lua")
  eq(agent_got_ctrl_click(child, true), true)
  eq({ e.where(child).terminal, opens(child) }, { true, 0 })
  e.click(child, "lua/a.lua", "<M-LeftMouse>")
  wait_opened(child)
  eq({ e.where(child).name, e.where(child).line }, { child.project .. "/lua/a.lua", 12 })
  eq(opens(child), 1)
end

keys["turned off with false: CTRL-click goes to the agent"] = function()
  local child = keys_child
  open_agent(child, TRACK .. "see lua/a.lua:12 now", { terminal = { keys = { ["<C-LeftMouse>"] = false } } })
  e.click(child, "lua/a.lua")
  eq(agent_got_ctrl_click(child, true), true)
  eq({ e.where(child).terminal, e.mode(child), opens(child) }, { true, "t", 0 })
end

return T
