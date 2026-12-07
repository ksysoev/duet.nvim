---@brief Make an agent draw its whole screen again after a tab closes (#207).
--- When `:tabclose` leaves one tab with `showtabline=1`, the tabline goes away, and while it
--- runs Neovim lays out the tab that remains with the tabline for a moment: the terminal's
--- window loses a row and gets it back in one turn. libvterm is resized at once
--- (an alt-screen TUI loses its top row and gets a blank one at the bottom), but the pty ends at
--- the size it had, so the agent gets no SIGWINCH (or one that shows no change) and draws one
--- row off until it redraws in full. Claude Code then draws a paste below its input box, and a
--- send fails with "is asking something".
---
--- The repair: a real change of the pty's size, one row less than the size Neovim gives the
--- terminal, then that size; each is a SIGWINCH the agent redraws for. Each step waits for the
--- agent's answer (see answered()), so a slow agent still reads the smaller size before it gets
--- its own back, and its own before a paste. The first waits for the agent to be quiet (see
--- quiet()): a loaded agent may still answer a resize Neovim made while the tab closed, and that
--- output is not the answer to the smaller size (#505).
--- Agent-agnostic: any alt-screen TUI redraws on a resize. A TabClosed autocmd (duet.terminal)
--- that took the tabline away (see M.tabline_went_away; other closes leave the layout alone)
--- marks the running sessions at once, so a send in the same turn waits (see
--- duet.send.delivery), and a moment later (one poll interval, once Neovim has laid the windows
--- out) each one that a window shows repaints. A hidden terminal keeps its size, and is left
--- alone.
--- The state is kept off the session, so a session stays plain data.

local M = {}

-- How long the agent has at least for each step: to redraw for the smaller size, then for its
-- own size before a paste. 150 ms was enough for Claude Code in a manual run.
M.REPAINT_MS = 150

-- How long a step waits at most for the agent to answer a resize, for an agent that draws
-- nothing on one.
M.REPAINT_MAX_MS = 750

-- How long the repaint waits at most for the agent to be quiet before the first resize, for an
-- agent that keeps drawing. With both steps of REPAINT_MAX_MS, it stays under the time a send waits
-- for a repaint (duet.send.delivery's grace_ms, 2000 ms); an agent that keeps drawing answers a
-- resize long before REPAINT_MAX_MS anyway.
M.QUIET_MAX_MS = 300

---A session's repaint: "pending" (marked, not started yet, or waiting for the agent to be
---quiet), "shrunk" (the pty is a
---row smaller), "settling" (back at its size, the agent redraws). `again`: another tab closed
---meanwhile, so the repaint runs once more when it ends.
---@class duet.terminal.Repaint
---@field phase "pending"|"shrunk"|"settling"
---@field again boolean

---@type table<duet.Session, duet.terminal.Repaint>
local active = setmetatable({}, { __mode = "k" })

---The size Neovim gives the terminal `buf`: the widest text area and the tallest window of
---those that show it, in any tab, as Neovim's terminal_check_size() takes it (a window's
---number and sign columns left out, and its winbar). Neovim's autocmd window doesn't count.
---@param buf integer
---@return integer|nil columns nil if no window shows it
---@return integer|nil rows
function M.window_size(buf)
  local columns, rows = 0, 0
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.fn.win_gettype(win) ~= "autocmd" then
      local info = vim.fn.getwininfo(win)[1]
      columns = math.max(columns, info.width - info.textoff)
      rows = math.max(rows, info.height)
    end
  end
  if columns <= 0 or rows <= 0 then
    return nil
  end
  return columns, rows
end

---Whether the tab close just made took the tabline away, the only close during which Neovim
---lays the remaining tab out with the tabline for a moment (pure): `showtabline=1` and one tab
---left. With more tabs left the tabline stays; with 2 it always shows, with 0 never.
---@param showtabline integer the 'showtabline' option
---@param tabs integer how many tabs are left
---@return boolean
function M.tabline_went_away(showtabline, tabs)
  return showtabline == 1 and tabs == 1
end

---The rows of the first resize: one less, or one more for a terminal a row high (pure).
---@param rows integer
---@return integer
function M.shrunk_rows(rows)
  return rows > 1 and rows - 1 or rows + 1
end

---Whether a repaint of `session` is marked or under way: a paste now would be drawn for the
---old screen.
---@param session duet.Session
---@return boolean
function M.active(session)
  return active[session] ~= nil
end

---@param session duet.Session
---@param cols integer
---@param rows integer
---@return boolean ok
local function resize(session, cols, rows)
  local ok, err = pcall(vim.fn.jobresize, session.job, cols, rows)
  if not ok then
    require("duet.log").debug("session %s: repaint: cannot resize the pty: %s", session.id, err)
  end
  return ok
end

---The terminal buffer's changedtick, which only the job's output moves (a jobresize() does
---not); nil once the buffer is gone.
---@param buf integer
---@return integer|nil
local function changedtick(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  return vim.api.nvim_buf_get_changedtick(buf)
end

local run, start

---End the repaint of `session`; run it again if another tab closed meanwhile.
---@param session duet.Session
local function finish(session)
  local state = active[session]
  active[session] = nil
  if state and state.again and session:is_running() then
    active[session] = { phase = "pending", again = false }
    start(session)
  end
end

---Wait `ms`, then call `fn`, unless the session is released first (its polls end): then the
---repaint ends.
---@param session duet.Session
---@param ms integer
---@param fn fun()
local function after(session, ms, fn)
  session:poll(ms, function()
    return false
  end, function(err)
    if err or not session:is_running() then
      finish(session)
      return
    end
    fn()
  end, { later = true, name = "repaint" })
end

---Wait for the agent to answer the resize just made: its terminal has changed since (it handled
---the SIGWINCH and drew; a slow machine can take longer than REPAINT_MS for that) and REPAINT_MS
---has passed, or REPAINT_MAX_MS has. Then call `fn`, unless the session is released first.
---@param session duet.Session
---@param fn fun()
local function answered(session, fn)
  local tick = changedtick(session.buf)
  local since = vim.uv.now()
  session:poll(M.REPAINT_MAX_MS, function()
    local now = changedtick(session.buf)
    return now ~= tick and vim.uv.now() - since >= M.REPAINT_MS
  end, function(err, timed_out)
    if err or not session:is_running() then
      finish(session)
      return
    end
    if timed_out then
      require("duet.log").debug(
        "session %s: repaint: no output %d ms after a resize: going on",
        session.id,
        M.REPAINT_MAX_MS
      )
    end
    fn()
  end, { later = true, name = "repaint" })
end

---Wait until the agent has drawn nothing for REPAINT_MS (its terminal unchanged), or QUIET_MAX_MS
---has passed, then call `fn`, unless the session is released first. Output that comes after a
---resize is taken as its answer (see answered()), so the first resize waits for the agent to be
---done with what it drew before: on a loaded machine, an agent can answer a resize Neovim made
---while the tab closed (a row less and back, in that turn) only after the repaint has started,
---and taking that as the answer to the smaller size gives the size back before the agent has
---read it: it then never sees the change (#505).
---@param session duet.Session
---@param fn fun()
local function quiet(session, fn)
  local tick = changedtick(session.buf)
  local since = vim.uv.now()
  session:poll(M.QUIET_MAX_MS, function()
    local now = changedtick(session.buf)
    if now ~= tick then
      tick, since = now, vim.uv.now()
      return false
    end
    return vim.uv.now() - since >= M.REPAINT_MS
  end, function(err, timed_out)
    if err or not session:is_running() then
      finish(session)
      return
    end
    if timed_out then
      require("duet.log").debug("session %s: repaint: still drawing after %d ms: going on", session.id, M.QUIET_MAX_MS)
    end
    fn()
  end, { later = true, name = "repaint" })
end

---Run the repaint of a marked session once Neovim has laid the windows out and resized the
---terminal (#207): not in the turn the tab closed, nor on the next one, where Neovim may still
---have a resize of the pty of its own to make; after one poll interval.
---@param session duet.Session
start = function(session)
  after(session, 0, function()
    if not M.window_size(session.buf) then
      -- Hidden: nothing to resize, nothing to wait for.
      run(session)
      return
    end
    quiet(session, function()
      run(session)
    end)
  end)
end

---Carry out the repaint of a marked session, if a window shows its terminal.
---@param session duet.Session
run = function(session)
  local log = require("duet.log")
  if not session:is_running() then
    active[session] = nil
    return
  end
  local cols, rows = M.window_size(session.buf)
  if not cols then
    -- Hidden: Neovim keeps the terminal at the size it had, and no layout touched it.
    log.debug("session %s: no repaint after a tab closed: no window shows it", session.id)
    finish(session)
    return
  end
  ---@cast rows integer
  -- From the size Neovim gives the terminal, not the pty's: Neovim can leave the pty at
  -- another size, e.g. `:tabnew | tabclose` from the terminal's window leaves it as wide as
  -- the new tab's window (Neovim 0.12).
  local pty_cols, pty_rows = require("duet.terminal.screen").pty_size(session)
  log.debug(
    "session %s: a tab closed: repainting at %dx%d (pty %sx%s)",
    session.id,
    cols,
    rows,
    tostring(pty_cols),
    tostring(pty_rows)
  )
  if not resize(session, cols, M.shrunk_rows(rows)) then
    finish(session)
    return
  end
  active[session].phase = "shrunk"
  answered(session, function()
    -- The size Neovim gives the terminal now: the user may have resized its window meanwhile.
    -- A terminal no window shows keeps the size it had.
    local now_cols, now_rows = M.window_size(session.buf)
    resize(session, now_cols or cols, now_rows or rows)
    active[session].phase = "settling"
    answered(session, function()
      log.debug("session %s: repainted", session.id)
      finish(session)
    end)
  end)
end

---A tab closed: if that took the tabline away (see M.tabline_went_away), mark the running
---sessions of `sessions` now, so a send in this turn waits, and repaint each once Neovim has
---laid the windows out (see start()). A session whose repaint is under way runs it again when
---it ends.
---@param sessions duet.Session[]
function M.tab_closed(sessions)
  if not M.tabline_went_away(vim.o.showtabline, vim.fn.tabpagenr("$")) then
    return
  end
  local marked = {}
  for _, session in ipairs(sessions) do
    if session:is_running() then
      local state = active[session]
      if not state then
        active[session] = { phase = "pending", again = false }
        marked[#marked + 1] = session
      elseif state.phase ~= "pending" then
        state.again = true
      end
    end
  end
  for _, session in ipairs(marked) do
    start(session)
  end
end

return M
