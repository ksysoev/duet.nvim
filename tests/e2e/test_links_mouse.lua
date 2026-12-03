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
  e.normal_mode(child)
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
  agent_read_all(child)
  eq(e.record(child):find("\27[<0;", 1, true) ~= nil, true)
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
    e.normal_mode(child)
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

-- Issue #135: a click from a code window, which duet maps globally in Normal mode.

---Leave the terminal for the window before it (the code window), in Normal mode.
---@param child table
---@return integer win the code window
local function to_code_window(child)
  e.normal_mode(child)
  e.cmd(child, "wincmd p")
  eq(e.where(child).terminal, false)
  e.wait_for_mode(child, "n")
  return child.api.nvim_get_current_win()
end

---CTRL-click `needle` in the visible agent terminal from the current window: unlike
---`e.click`, which probes the terminal as the current buffer, the press and release go
---straight to the screen cell.
---@param child table
---@param needle string
---@param offset? integer cells after the start of `needle`
local function click_from_code(child, needle, offset)
  e.wait_for_terminal(child, needle)
  local pos = child.lua_get(
    [[(function(buf, win, needle)
      for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        local col = line:find(needle, 1, true)
        if col then
          local p = vim.fn.screenpos(win, row, col)
          return { p.row, p.col }
        end
      end
    end)(...)]],
    { e.session(child).buf, e.session(child).window, needle }
  )
  e.click_at(child, pos[1], pos[2] + (offset or 0))
  e.click_at(child, pos[1], pos[2] + (offset or 0), "<C-LeftRelease>")
end

---CTRL-click the code window `win`, at the start of its first line.
---@param child table
---@param win integer
local function click_code(child, win)
  local pos = child.fn.win_screenpos(win)
  e.click_at(child, pos[1], pos[2] + 1)
  e.click_at(child, pos[1], pos[2] + 1, "<C-LeftRelease>")
end

---`v:errmsg` after `act`, a CTRL-click run with duet's global mapping of the key taken
---away, so it is Neovim's own. It differs across Neovim versions (no error on nightly),
---so cases compare duet's click with it.
---@param child table
---@param act fun()
---@return string
local function builtin_errmsg(child, act)
  -- The click after it, at the same place, is not a double click (#331). Neovim counts a
  -- press as the next click of the last one when it comes less than 'mousetime' ms after
  -- it: with 1, the few RPC calls between the two can take less, then duet replays
  -- <C-2-LeftMouse>, which gives no E11. With 0 no press is ever counted so.
  child.o.mousetime = 0
  -- Kept in the child: the mapping's callback can't come over RPC.
  child.lua([[_G.saved_click = vim.fn.maparg("<C-LeftMouse>", "n", false, true)]])
  eq(child.lua_get("_G.saved_click.desc"), "duet: open the file link clicked")
  child.lua([[vim.keymap.del("n", "<C-LeftMouse>")]])
  child.v.errmsg = ""
  act()
  e.type(child, "<Ignore>")
  local err = child.v.errmsg
  child.lua([[vim.fn.mapset("n", false, _G.saved_click)]])
  child.v.errmsg = ""
  return err
end

-- Your own global mapping of the click: it records the window clicked in `_G.hit`.
local MAP_HIT = [[lua vim.keymap.set("n", "<C-LeftMouse>", function() _G.hit = vim.fn.getmousepos().winid end)]]

---Wait until the mapping of `MAP_HIT` has run, and return `_G.hit`.
---@param child table
---@return integer
local function wait_hit(child)
  eq(
    h.wait(function()
      return child.lua_get("_G.hit ~= nil")
    end),
    true
  )
  return child.lua_get("_G.hit")
end

local DESC = "duet: open the file link clicked"

---The Normal-mode mapping of `key` in the current buffer: its description and whether it
---is buffer-local, or nil.
---@param child table
---@param key string
---@return { desc?: string, buffer: integer }|nil
local function normal_map(child, key)
  return child.lua_get(
    "(function(m) return m.lhs and { desc = m.desc, buffer = m.buffer } or nil end)(vim.fn.maparg(..., 'n', false, true))",
    { key }
  )
end

local from_code, from_code_child = e.new_set()
T["CTRL-click from a code window"] = from_code

from_code["on a link in the terminal opens it (#135)"] = function()
  local child = from_code_child
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  click_from_code(child, "lua/a.lua:2", 3)
  eq(
    h.wait(function()
      return e.where(child).name == child.project .. "/lua/a.lua"
    end),
    true
  )
  local at = e.where(child)
  eq({ at.win, at.line, opens(child) }, { code, 2, 1 })
  eq({ e.mode(child), child.v.errmsg }, { "n", "" })
  eq(e.notes(child), {})
end

from_code["on text in the terminal that is not a link does nothing"] = function()
  local child = from_code_child
  open_agent(child, "nothing here")
  local code = to_code_window(child)
  local before = e.where(child)
  click_from_code(child, "nothing", 2)
  eq(opens(child), 0)
  local at = e.where(child)
  eq({ at.win, at.name, at.line, e.mode(child), child.v.errmsg }, { code, before.name, before.line, "n", "" })
  eq(e.notes(child), {})
end

from_code["in the code window runs Neovim's own CTRL-click"] = function()
  local child = from_code_child
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  e.edit(child, "lua/b.lua", { "word" })
  -- The built-in tag jump to the word clicked (on 0.11 and 0.12: E433, no tags file).
  local want = builtin_errmsg(child, function()
    click_code(child, code)
  end)
  click_code(child, code)
  e.type(child, "<Ignore>")
  eq(child.v.errmsg, want)
  eq({ e.where(child).win, opens(child) }, { code, 0 })
end

from_code["in the code window runs your own mapping from before the terminal"] = function()
  local child = from_code_child
  e.cmd(child, MAP_HIT)
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  click_code(child, code)
  eq(wait_hit(child), code)
  eq({ opens(child), child.v.errmsg }, { 0, "" })
  -- duet's global mapping is back, and yours is not left in the code buffer.
  eq(normal_map(child, "<C-LeftMouse>"), { desc = DESC, buffer = 0 })
end

from_code["on a link keeps the previous window, and the terminal is not entered"] = function()
  local child = from_code_child
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  e.cmd(child, "split")
  local top = child.api.nvim_get_current_win()
  eq(child.fn.win_getid(child.fn.winnr("#")), code)
  child.lua(
    [[
    _G.entered = 0
    vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
      buffer = ...,
      callback = function()
        _G.entered = _G.entered + 1
      end,
    })
  ]],
    { e.session(child).buf }
  )
  click_from_code(child, "lua/a.lua:2", 3)
  eq(
    h.wait(function()
      return e.where(child).name == child.project .. "/lua/a.lua"
    end),
    true
  )
  eq({ e.where(child).win, e.where(child).line, opens(child) }, { top, 2, 1 })
  -- CTRL-W p goes where it went before the click, not to the terminal.
  eq(child.fn.win_getid(child.fn.winnr("#")), code)
  eq({ child.lua_get("_G.entered"), e.mode(child) }, { 0, "n" })
end

from_code["on text that is not a link leaves no mapping in the code buffer"] = function()
  local child = from_code_child
  open_agent(child, "nothing here")
  to_code_window(child)
  e.wait_for_terminal(child, "nothing")
  local win = e.session(child).window
  local pos = child.lua_get("vim.fn.screenpos(..., 1, 1)", { win })
  -- The press only: its release may never come (the mouse left the editor).
  e.click_at(child, pos.row, pos.col + 2)
  eq(opens(child), 0)
  for _, key in ipairs({ "<C-LeftDrag>", "<C-LeftRelease>", "<LeftDrag>", "<LeftRelease>" }) do
    eq({ key, normal_map(child, key) }, { key, vim.NIL })
  end
end

from_code["in the code window, your mapping's own buffer-local mapping of the click stays"] = function()
  local child = from_code_child
  -- Your global mapping maps the click in the buffer when it runs, as a plugin may.
  e.cmd(
    child,
    [[lua vim.keymap.set("n", "<C-LeftMouse>", function() _G.hit = 1; vim.keymap.set("n", "<C-LeftMouse>", function() end, { buffer = true, desc = "mine" }) end)]]
  )
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  click_code(child, code)
  eq(wait_hit(child), 1)
  e.type(child, "<Ignore>")
  eq(normal_map(child, "<C-LeftMouse>"), { desc = "mine", buffer = 1 })
end

from_code["on a link that fails to open warns, and you stay in the code window in Normal mode"] = function()
  local child = from_code_child
  -- Your own autocommand fails to read the file, wherever it is edited.
  e.cmd(child, [[autocmd BufReadPre */lua/a.lua lua error("boom")]])
  open_agent(child, "see lua/a.lua:2 now")
  local code = to_code_window(child)
  click_from_code(child, "lua/a.lua:2", 3)
  eq(
    h.wait(function()
      return #e.notes(child) > 0
    end),
    true
  )
  e.type(child, "<Ignore>")
  local notes = e.notes(child)
  eq({ #notes, notes[1].msg:find("[duet] links: cannot open 'lua/a.lua'", 1, true) ~= nil }, { 1, true })
  eq({ e.where(child).win, e.mode(child), opens(child) }, { code, "n", 0 })
end

from_code["from the command-line window does Neovim's own click"] = function()
  local child = from_code_child
  open_agent(child, "see lua/a.lua:2 now")
  to_code_window(child)
  e.type(child, "q:")
  eq(child.fn.getcmdwintype(), ":")
  -- Neovim's own click (on 0.11 and 0.12: E11), not an error in duet's mapping.
  local want = builtin_errmsg(child, function()
    click_from_code(child, "lua/a.lua:2", 3)
  end)
  click_from_code(child, "lua/a.lua:2", 3)
  -- duet replays the click with feedkeys(): on a slow runner Neovim handles it after the
  -- keys typed here, so wait for its error rather than read it once (nightly gives none).
  h.wait(function()
    return child.v.errmsg == want
  end)
  eq(child.v.errmsg, want)
  eq({ child.fn.getcmdwintype(), opens(child), e.notes(child) }, { ":", 0, {} })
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

keys["turned off at the next start: your own global mapping comes back"] = function()
  local child = keys_child
  e.cmd(child, MAP_HIT)
  open_agent(child, "see lua/a.lua:2 now")
  -- duet's global mapping took the place of yours.
  local global = [[vim.iter(vim.api.nvim_get_keymap("n")):find(function(m)
      return m.lhs == "<C-LeftMouse>"
    end).desc]]
  eq(child.lua_get(global), DESC)
  e.setup(child, {
    agents = { fake = { env = { FAKE_AGENT_PRINT = "see lua/a.lua:2 now" } } },
    terminal = { keys = { ["<C-LeftMouse>"] = false } },
  })
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  e.wait_for_terminal(child, "fake>")
  local code = to_code_window(child)
  eq(normal_map(child, "<2-C-LeftMouse>"), vim.NIL)
  eq(normal_map(child, "<C-LeftMouse>"), { buffer = 0 })
  click_code(child, code)
  eq(wait_hit(child), code)
end

keys["bound to a key that is not a click: not mapped outside the terminal"] = function()
  local child = keys_child
  open_agent(child, "see lua/a.lua:2 now", { terminal = { keys = { ["<F7>"] = "open_link_mouse" } } })
  to_code_window(child)
  eq(normal_map(child, "<F7>"), vim.NIL)
  eq(normal_map(child, "<C-LeftMouse>"), { desc = DESC, buffer = 0 })
end

keys["your own global mapping made after duet's stays at the next start"] = function()
  local child = keys_child
  open_agent(child, "see lua/a.lua:2 now")
  e.cmd(child, MAP_HIT)
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  e.wait_for_terminal(child, "fake>")
  local code = to_code_window(child)
  eq(normal_map(child, "<C-LeftMouse>"), { buffer = 0 })
  click_code(child, code)
  eq(wait_hit(child), code)
end

return T
