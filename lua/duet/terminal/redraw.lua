---@brief Make an agent draw its screen again after a closed tab shifted it.
--- With 'showtabline' 1 and two tabs, closing one enters the other while the tabline is
--- still drawn, so Neovim shrinks that tab's windows by a row, and with them the terminal's
--- screen (libvterm), at once. Then the tabline goes and the windows grow back. In the
--- alternate screen, which agent TUIs draw in, libvterm drops the top row on the shrink and
--- adds a blank bottom row on the growth: the screen is shifted up a row. Neovim resizes the
--- pty on a later refresh, by when the size nets to unchanged, so the agent gets no SIGWINCH
--- and its partial redraws garble the shifted screen (#219).
---
--- The bump makes the agent draw again: its pty one row shorter, then back to its size a
--- little later, two real size changes. Only the pty: the terminal's windows and screen keep
--- their size, so nothing in duet.terminal.layout sees a resize, and duet.terminal.screen reads
--- the screen at its own height meanwhile (see M.screen_rows).

local M = {}

-- Neovim resizes a terminal's pty 10 ms after its screen changed size (REFRESH_DELAY in its
-- terminal.c), to the screen's size. The bump starts after that, so Neovim's refresh does not
-- undo its first resize before the agent reads its size.
M.SETTLE_MS = 20
-- How long the pty stays a row short: long enough for the agent to read that size, so it
-- sees two size changes, not two signals at an unchanged size (which Claude Code ignores).
M.BUMP_MS = 50

---@class duet.terminal.Bump
---@field rows? integer the pty's rows before the bump, once it has made the pty a row short
---@field again? boolean another bump was asked for during this one: run it after this one

-- Sessions with a bump in progress.
---@type table<duet.Session, duet.terminal.Bump>
local bumping = {}

---@param job integer
---@param columns integer
---@param rows integer
---@return boolean ok
local function resize(job, columns, rows)
  local ok, err = pcall(vim.fn.jobresize, job, columns, rows)
  if not ok then
    require("duet.log").debug("redraw: cannot resize job %d to %dx%d: %s", job, columns, rows, err)
  end
  return ok
end

---Resize `session`'s pty one row shorter, then back after M.BUMP_MS, so its agent draws its
---screen again; both after M.SETTLE_MS. Nothing for a session that does not run (then), whose
---process has not run exec yet, or whose pty size can't be read (e.g. on Windows). Asked for
---while a bump of the session is in progress, it runs once that one has ended: the screen may
---have shifted again since its first resize. The second resize is skipped when the pty is no
---longer at the size the first one set: Neovim resized it meanwhile, which the agent has seen.
---@param session duet.Session
function M.bump(session)
  local current = bumping[session]
  if current then
    current.again = true
    return
  end
  local bump = {} ---@type duet.terminal.Bump
  bumping[session] = bump
  local function done()
    bumping[session] = nil
    if bump.again then
      M.bump(session)
    end
  end
  local screen = require("duet.terminal.screen")
  local job = session.job
  local function running()
    return session:is_running() and not session.exec_pending and session.job ~= nil and session.job == job
  end
  vim.defer_fn(function()
    local columns, rows = screen.pty_size(session)
    if not running() or not columns or not rows or rows < 2 then
      done()
      return
    end
    bump.rows = rows
    if not resize(job, columns, rows - 1) then
      done()
      return
    end
    require("duet.log").debug("session %s: redraw bump at %dx%d", session.id, columns, rows)
    vim.defer_fn(function()
      if running() then
        local now_columns, now_rows = screen.pty_size(session)
        if now_columns == columns and now_rows == rows - 1 then
          resize(job, columns, rows)
        end
      end
      done()
    end, M.BUMP_MS)
  end, M.SETTLE_MS)
end

---The rows of `session`'s screen, given its pty's `pty_rows`: during a bump, while the pty is
---the row short the bump made it, the rows before the bump (the terminal's screen and its
---buffer keep them), else `pty_rows`.
---@param session duet.Session
---@param pty_rows integer
---@return integer
function M.screen_rows(session, pty_rows)
  local bump = bumping[session]
  if bump and bump.rows and pty_rows == bump.rows - 1 then
    return bump.rows
  end
  return pty_rows
end

---After a tab closed (TabClosed): when the tabline just went away ('showtabline' 1, one tab
---left), bump each session shown in the current tab (see the module's header for why).
---@param sessions duet.Session[]
function M.tab_closed(sessions)
  if vim.o.showtabline ~= 1 or #vim.api.nvim_list_tabpages() ~= 1 then
    return
  end
  for _, session in ipairs(sessions) do
    if session:is_visible() then
      M.bump(session)
    end
  end
end

return M
