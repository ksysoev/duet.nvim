---@brief The agent terminal's screen, as the adapter's `read_screen` sees it.
--- A snapshot reads the terminal's height once (from its pty, else its windows) and takes the
--- buffer lines of the screen: the last `rows` lines of the terminal buffer. The pty and the
--- buffer have the same height, except during a redraw bump (duet.terminal.redraw), when the
--- pty is a row short for a moment: then the buffer's height counts. The live input
--- box is on the screen, however tall typed input makes it; reading no higher keeps old boxes
--- in the scrollback, which could pass for ready while a dialog is open, out of view. Where the
--- height is unknown (its pty's can't be read, e.g. on Windows, and no window or float has
--- shown the terminal), the last FALLBACK_LINES lines down to the last non-blank one stand
--- in. See |duet-agents|.

local M = {}

---@class duet.ScreenSnapshot
---@field lines string[] the screen, trailing blank rows left out (see M.lines)
---@field rows integer the height used; 0 if unknown

-- How many lines the adapter sees when the terminal's height is unknown.
M.FALLBACK_LINES = 50

---The terminal's columns and rows as its pty has them, each nil if it can't be read (no pty path, e.g. on
---Windows). Neovim resizes the pty in the same refresh that redraws the buffer at the new
---size, so this is the size of the screen the buffer holds, also while a window that changed
---size waits for that refresh; not during a bump of duet.terminal.redraw, which resizes only
---the pty (M.rows allows for it).
---@param session duet.Session
---@return integer|nil columns
---@return integer|nil rows
function M.pty_size(session)
  local ok, info = pcall(vim.api.nvim_get_chan_info, session.job or 0)
  local path = ok and info.pty
  if not path or path == "" then
    return nil
  end
  -- Distinct bits (O_RDONLY is 0), so adding them is a bitwise or. O_NOCTTY keeps the pty from
  -- becoming the editor's controlling terminal.
  local flags = vim.uv.constants.O_RDONLY + (vim.uv.constants.O_NOCTTY or 0)
  local fd = vim.uv.fs_open(path, flags, 0)
  if not fd then
    return nil
  end
  local tty = vim.uv.new_tty(fd, false)
  if not tty then
    vim.uv.fs_close(fd)
    return nil
  end
  local columns, rows = tty:get_winsize()
  -- libuv reopens a pty slave for its handle and leaves `fd` open; if it couldn't, the handle
  -- took `fd` and closes it itself.
  local reopened = tty:fileno() ~= fd
  tty:close()
  if reopened then
    vim.uv.fs_close(fd)
  end
  local function positive(n)
    return type(n) == "number" and n > 0 and n or nil
  end
  return positive(columns), positive(rows)
end

---The terminal's screen height: its pty's (see M.pty_size()), except while duet.terminal.redraw
---has the pty a row shorter than the screen for a moment (see its M.screen_rows). Where that can't be read, the
---windows' instead: Neovim sizes a terminal to the tallest window showing it, in
---any tab, and keeps that size while no window shows it, so the height last seen stands in
---(also recorded when the terminal leaves a window), or the hidden float's for a terminal started
---hidden (see call_hidden() in duet.terminal). The height leaves out a window's winbar, and
---Neovim's autocmd window (`nvim_buf_call` on a hidden buffer) doesn't count, as in Neovim. A
---window's new height counts at once there, before Neovim's refresh resizes the terminal (#87).
---Records the height as `session.rows`.
---@param session duet.Session
---@return integer rows 0 if no window has shown the terminal and it started in the autocmd window
function M.rows(session)
  local _, rows = M.pty_size(session)
  if rows then
    rows = require("duet.terminal.redraw").screen_rows(session, rows)
    session.rows = rows
    return rows
  end
  rows = M.window_rows(session.buf)
  if rows then
    session.rows = rows
  end
  return session.rows or 0
end

---The height Neovim gives the terminal `buf` from its windows now: the tallest window showing
---it, in any tab, its winbar left out, Neovim's autocmd window not counted. Nil if no window
---shows it.
---@param buf integer
---@return integer|nil
function M.window_rows(buf)
  local rows = 0
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.fn.win_gettype(win) ~= "autocmd" then
      rows = math.max(rows, vim.fn.getwininfo(win)[1].height)
    end
  end
  return rows > 0 and rows or nil
end

---Drop the trailing blank lines of `lines`, in place. A TUI that renders inline leaves the
---rows below its output blank.
---@param lines string[]
---@return string[]
local function trim_blank(lines)
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    lines[#lines] = nil
  end
  return lines
end

---The screen's lines in the terminal buffer `buf`, trailing blank lines left out.
---With `rows`, the screen's height: exactly the last `rows` lines (fewer if the buffer is
---shorter), never the scrollback above them, so a blank screen (a TUI cleared it before
---redrawing) gives no lines. Without it: the last FALLBACK_LINES lines down to the buffer's last
---non-blank line, none if the buffer is blank.
---@param buf integer
---@param rows? integer 0 or nil if unknown
---@return string[]
function M.lines(buf, rows)
  if rows and rows > 0 then
    local count = vim.api.nvim_buf_line_count(buf)
    return trim_blank(vim.api.nvim_buf_get_lines(buf, math.max(0, count - rows), count, false))
  end
  local last = M.last_line(buf)
  if last == 0 then
    return {}
  end
  return vim.api.nvim_buf_get_lines(buf, math.max(0, last - M.FALLBACK_LINES), last, false)
end

---The number of the last non-blank line in the terminal buffer `buf` (1-based), the bottom
---of the output: 0 if the buffer is blank.
---@param buf integer
---@return integer
function M.last_line(buf)
  -- Read back a block at a time: a tall terminal can have many blank rows below the output.
  local last = vim.api.nvim_buf_line_count(buf)
  local block = 100
  while last > 0 do
    local first = math.max(0, last - block)
    local lines = trim_blank(vim.api.nvim_buf_get_lines(buf, first, last, false))
    if #lines > 0 then
      return first + #lines
    end
    last = first
  end
  return 0
end

---Take the session's screen: its height read once (see M.rows), then its lines (see M.lines).
---@param session duet.Session
---@return duet.ScreenSnapshot
function M.snapshot(session)
  local rows = M.rows(session)
  return { lines = M.lines(session.buf, rows), rows = rows }
end

return M
