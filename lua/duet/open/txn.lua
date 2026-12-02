---@brief The state of the tab that |duet.open.open()| puts back when the file does not
--- open: captured once, before the first attempt, and restored after each failed one.

local M = {}

---@class duet.open.WinState
---@field buf integer the buffer it showed
---@field context integer[] its context mark (`getpos("''")`)
---@field alt integer its alternate buffer (`bufnr("#")`, -1 for none)

---@class duet.open.Txn
---@field abs string the file being opened
---@field cur integer the window that was current
---@field wins table<integer, duet.open.WinState> the tab's windows
---@field bufs table<integer, string> each buffer's name: the only snapshot of the buffer
---list in an open
---@field sizes { win: integer, width: integer, height: integer }[] the size of each window
---that is not a float, in the tab's order, put back after a failed split
---@field code_windows duet.util.CodeWindows the tab's recorded code windows (util.save_code_windows()): an
---attempt enters its window, which must not stay the last code window
---@field rolled_back boolean whether rollback() ran
local Txn = {}
Txn.__index = Txn

---Whether `buf` is an empty, unnamed buffer like `:new` makes: loaded with one empty
---line, or not loaded yet when the split failed before entering it.
---@param buf integer
---@return boolean
local function is_blank(buf)
  if vim.api.nvim_buf_get_name(buf) ~= "" then
    return false
  end
  if not vim.api.nvim_buf_is_loaded(buf) then
    return true
  end
  return vim.api.nvim_buf_line_count(buf) == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

---The size of each window in the tab that is not a float, in the tab's order.
---@return { win: integer, width: integer, height: integer }[]
local function split_sizes()
  local sizes = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not require("duet.util").is_float(win) then
      local width, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
      table.insert(sizes, { win = win, width = width, height = height })
    end
  end
  return sizes
end

---Whether the tab has the windows in `sizes` (see split_sizes()) that are not floats, and
---no other, in any order.
---@param sizes { win: integer, width: integer, height: integer }[]
---@return boolean
local function same_windows(sizes)
  local now = {}
  for _, size in ipairs(split_sizes()) do
    now[size.win] = true
  end
  for _, size in ipairs(sizes) do
    if not now[size.win] then
      return false
    end
    now[size.win] = nil
  end
  return next(now) == nil
end

---Give the windows back the sizes in `sizes` (see split_sizes()). Closing the split an
---attempt made gives its room to its neighbours, which a terminal split may be among, and
---'equalalways' may size the others again. Put back in the same event-loop turn as the
---attempt, the sizes make no WinResized, so the terminal's layout takes nothing for a resize
---by hand. When the tab has the same windows that are not floats (in any order), each gets
---its size back. With another window (an autocommand's sidebar), or one gone, the layout is
---not the one captured: only the duet terminal splits get theirs back, on the axis their
---layout sets, as every size put back would squeeze the new window. Two passes, as
---winrestcmd() does: setting one size can change another's.
---@param sizes { win: integer, width: integer, height: integer }[]
local function restore_sizes(sizes)
  local all = same_windows(sizes)
  -- The axis of each terminal split: a window that shows a live session's terminal (as the
  -- layout tracks on WinResized), not one the user put another buffer in.
  local axes = {}
  if not all then
    local terminal, layout = require("duet.terminal"), require("duet.terminal.layout")
    for _, size in ipairs(sizes) do
      if vim.api.nvim_win_is_valid(size.win) and terminal.session_of(vim.api.nvim_win_get_buf(size.win)) then
        axes[size.win] = layout.axis(size.win)
      end
    end
  end
  for _ = 1, 2 do
    for _, size in ipairs(sizes) do
      local axis = axes[size.win]
      if all or axis == "width" then
        pcall(vim.api.nvim_win_set_width, size.win, size.width)
      end
      if all or axis == "height" then
        pcall(vim.api.nvim_win_set_height, size.win, size.height)
      end
    end
  end
end

---Capture the tab's windows and the buffer list before opening `abs`.
---@param abs string normalized absolute path
---@return duet.open.Txn
function Txn.new(abs)
  local wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    -- nvim_win_call() returns one value.
    local marks = vim.api.nvim_win_call(win, function()
      return { context = vim.fn.getpos("''"), alt = vim.fn.bufnr("#") }
    end)
    wins[win] = { buf = vim.api.nvim_win_get_buf(win), context = marks.context, alt = marks.alt }
  end
  local bufs = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    bufs[b] = vim.api.nvim_buf_get_name(b)
  end
  return setmetatable({
    abs = abs,
    cur = vim.api.nvim_get_current_win(),
    wins = wins,
    bufs = bufs,
    sizes = split_sizes(),
    code_windows = require("duet.util").save_code_windows(),
    rolled_back = false,
  }, Txn)
end

---Capture the tab's windows and the buffer list before opening `abs` (see Txn.new()).
---@param abs string normalized absolute path
---@return duet.open.Txn
function M.begin(abs)
  return Txn.new(abs)
end

---Whether `buf` is one a failed attempt left behind: new, or renamed (`:edit` reuses an
---empty, unnamed buffer), for the file or an empty one it showed or made, not modified
---and in no window.
---@param self duet.open.Txn
---@param buf integer
---@param touched table<integer, true> the buffers the attempt showed or made
---@return boolean
local function is_stray(self, buf, touched)
  local name = self.bufs[buf]
  if name ~= nil and vim.api.nvim_buf_get_name(buf) == name then
    return false
  end
  return (require("duet.open.facts").names_file(buf, self.abs) or (touched[buf] == true and is_blank(buf)))
    and not vim.bo[buf].modified
    and #vim.fn.win_findbuf(buf) == 0
end

---Whether `buf`, not loaded, is a file's that showing it again reads: 'nohidden' unloads
---the buffer `:edit` leaves. Not a start screen's, which has no file.
---@param self duet.open.Txn
---@param buf integer
---@return boolean
local function reloads(self, buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return false
  end
  local name = vim.api.nvim_buf_get_name(buf)
  return name ~= "" and name == self.bufs[buf]
end

---@class duet.open.RollbackOpts
---@field win? integer the window the attempt opened the file in, to show its buffer again
---with its context mark and alternate file; nil for a split, which is closed
---@field split? integer the split the attempt made, which is closed
---@field made? integer[] the buffers the attempt made, e.g. the empty one of its split
---@field split_failed? boolean the split failed: it may have left a window (and an empty
---buffer it does not show), which go
---@field last_buf? integer with `split_failed`: the highest buffer number before the split
---command; only a buffer above it can be its empty one
---@field wins_before? table<integer, true> with `split_failed`: the tab's windows before
---the split command; only a window not among them can be the split

---Put the tab back as it was captured: the split an attempt made (`opts.split`, or after
---a failed split the windows that appeared) is closed, the window it used (`opts.win`)
---shows its buffer again with its context mark and alternate file, and the buffers the
---attempt left go. Other windows, those an autocommand opened (a sidebar, a notification)
---included, are left alone. Entering a window runs autocommands, which may fail too:
---every step is protected, so open() still returns its error rather than raising one.
---@param opts? duet.open.RollbackOpts
function Txn:rollback(opts)
  opts = opts or {}
  local util = require("duet.util")
  self.rolled_back = true
  -- The buffers the attempt showed or made: one of them that is empty goes. Any other
  -- empty buffer stays, e.g. a scratch buffer an autocommand made.
  local touched = {}
  for _, b in ipairs(opts.made or {}) do
    touched[b] = true
  end
  if opts.split_failed then
    -- The split's empty buffer, which it may not show. Buffer numbers only grow.
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if b > (opts.last_buf or 0) and self.bufs[b] == nil and is_blank(b) then
        touched[b] = true
      end
    end
  end
  local cur = self.cur
  -- A window the attempt opened is not closed while current: Neovim would enter another
  -- window, and a failing BufLeave or WinLeave would stop it. The window it was split from
  -- may show the same buffer, so going back there first may run no autocommand. Going
  -- back there, not through the terminal, also keeps BufEnter from starting Insert mode
  -- with `auto_insert`.
  if not self.wins[vim.api.nvim_get_current_win()] and vim.api.nvim_win_is_valid(cur) then
    pcall(vim.api.nvim_set_current_win, cur)
  end
  local close = {}
  if opts.split then
    table.insert(close, opts.split)
  elseif opts.split_failed then
    -- A failed split may have been left unentered (WinLeave failed), or still showing the
    -- buffer it was split from (BufLeave failed) while its empty one is not shown: it is
    -- found by being new. A new float is a plugin's (a notification), not the split's.
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if not (opts.wins_before or self.wins)[w] and not util.is_float(w) then
        table.insert(close, w)
      end
    end
  end
  for _, w in ipairs(close) do
    if vim.api.nvim_win_is_valid(w) then
      touched[vim.api.nvim_win_get_buf(w)] = true
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  local win = opts.win
  local state = win and self.wins[win]
  -- Both are read below only when `restore`, which needs them.
  ---@cast win -?
  ---@cast state -?
  local restore = state ~= nil and vim.api.nvim_win_is_valid(win)
  if restore then
    local shown = vim.api.nvim_win_get_buf(win)
    if shown ~= state.buf then
      touched[shown] = true
      -- The buffer comes back if it is still loaded, e.g. a start screen, or a file's that
      -- 'nohidden' unloaded when `:edit` left it, which is read again. Most start screens
      -- are wiped when left: the window then gets an empty buffer, as after the start
      -- screen's own `:enew`, unless it shows one already (Quit or Abort at the swap
      -- file's ATTENTION prompt leaves one in place of the empty buffer `:edit` reused).
      if vim.api.nvim_buf_is_loaded(state.buf) then
        pcall(vim.api.nvim_win_set_buf, win, state.buf)
      elseif reloads(self, state.buf) then
        -- Read again, which runs the autocommands that may have made `:edit` fail. When
        -- it fails too, the buffer is left empty: the window shows the one `:edit` left
        -- instead, and the file's is unloaded, so a write can't empty the file.
        if not pcall(vim.api.nvim_win_set_buf, win, state.buf) then
          if vim.api.nvim_buf_is_valid(shown) and vim.api.nvim_win_get_buf(win) ~= shown then
            pcall(vim.api.nvim_win_set_buf, win, shown)
          end
          if #vim.fn.win_findbuf(state.buf) == 0 then
            pcall(vim.api.nvim_command, ("silent! %dbunload!"):format(state.buf))
          end
        end
      elseif not is_blank(shown) then
        pcall(vim.api.nvim_win_call, win, vim.cmd.enew)
      end
    elseif vim.api.nvim_buf_get_name(shown) ~= self.bufs[shown] then
      -- `:edit` renamed the window's empty buffer for the file before it failed: the
      -- window gets a new empty one, and the renamed one goes below.
      touched[shown] = true
      pcall(vim.api.nvim_win_call, win, vim.cmd.enew)
    end
  end
  -- `:edit` may have made a buffer for the file before it failed (unlisted, or left
  -- unloaded by Quit or Abort at the swap file's ATTENTION prompt), or renamed the
  -- window's own, e.g. the split's empty one: any such buffer in no window goes, listed
  -- or not, loaded or not. The empty buffer a split opened with, or that Quit or Abort left in
  -- place of the one `:edit` reused, goes too. One the user had already stays, and so
  -- does any other buffer an autocommand made (see `touched`). So the next attempt, and
  -- what it leaves when it fails, is as this one would have been.
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if is_stray(self, b, touched) then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
  -- The context mark and the alternate file are put back too: the file was never shown
  -- there.
  if restore then
    pcall(vim.api.nvim_win_call, win, function()
      if not vim.deep_equal(vim.fn.getpos("''"), state.context) then
        vim.fn.setpos("''", state.context)
      end
      if state.alt > 0 and state.alt ~= vim.fn.bufnr("#") and vim.api.nvim_buf_is_valid(state.alt) then
        vim.fn.setreg("#", state.alt)
      end
    end)
  end
  if vim.api.nvim_win_is_valid(cur) then
    pcall(vim.api.nvim_set_current_win, cur)
  end
  -- The window the attempt entered is not where the user was: get_context and the next
  -- open go on with the last code window from before.
  util.restore_code_windows(self.code_windows)
  -- After entering `cur`, which Neovim may enlarge ('winwidth'), and only after a split:
  -- an attempt in a code window makes or closes no window, and a resize an autocommand
  -- made then (a focus plugin's) is kept.
  if opts.split or opts.split_failed then
    restore_sizes(self.sizes)
  end
end

return M
