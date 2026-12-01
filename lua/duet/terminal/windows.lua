---@brief Window and buffer plumbing of the agent terminals, with no session logic: whether a
--- window is its tab's last one, an empty buffer to put in its place, taking a terminal out of
--- its windows, wiping its buffer, and waiting for the command-line window to close, where
--- windows can't be closed (E11).

local M = {}

local layout = require("duet.terminal.layout")
local is_float = require("duet.util").is_float

---Whether `win` is the only non-floating window of its tab (it can't be closed then).
---@param win integer
---@return boolean
function M.is_last_window(win)
  if is_float(win) then
    return false
  end
  for _, other in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
    if other ~= win and not is_float(other) then
      return false
    end
  end
  return true
end

---A listed, unnamed, unmodified and empty buffer other than `except`, or a new one. Reusing
---one keeps empty buffers from piling up when the terminal leaves a tab's last window.
---@param except integer
---@return integer
function M.empty_buffer(except)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if
      b ~= except
      and vim.api.nvim_buf_is_loaded(b)
      and vim.bo[b].buflisted
      and vim.bo[b].buftype == ""
      and not vim.bo[b].modified
      and vim.api.nvim_buf_get_name(b) == ""
      and vim.api.nvim_buf_line_count(b) == 1
      and vim.api.nvim_buf_get_lines(b, 0, 1, false)[1] == ""
    then
      return b
    end
  end
  return vim.api.nvim_create_buf(true, false)
end

---Take `buf` out of `win`: close the window, or, when it is the last window of its tab
---and can't be closed, show the alternate buffer (or a new empty one) in it.
---@param win integer
---@param buf integer
---@return boolean ok
---@return any err
function M.close_window(win, buf)
  if not M.is_last_window(win) then
    return pcall(vim.api.nvim_win_close, win, false)
  end
  local looked, alt = pcall(vim.api.nvim_win_call, win, function()
    return vim.fn.bufnr("#")
  end)
  -- What keeps the window from being looked into (e.g. E11) keeps it from showing another
  -- buffer too: make none that would be left over.
  if not looked then
    return false, alt
  end
  if alt <= 0 or alt == buf or not vim.bo[alt].buflisted then
    alt = M.empty_buffer(buf)
  end
  -- A buffer put in a window takes over the local values of the one it replaces, unless it
  -- was shown there before. Turn a split's fixed size off first, so neither the buffer put
  -- here nor the terminal, if it comes back to this window, keeps it.
  local axis = layout.axis(win)
  if axis then
    vim.wo[win][0].winfixwidth = false
    vim.wo[win][0].winfixheight = false
  end
  local ok, err = pcall(vim.api.nvim_win_set_buf, win, alt)
  if ok then
    layout.forget(win)
  elseif axis then
    vim.wo[win][0].winfixwidth = axis == "width"
    vim.wo[win][0].winfixheight = axis == "height"
  end
  return ok, err
end

---Close every window that shows `buf` (see close_window). Wiping a buffer only closes the
---current window if autocommands let it (e.g. a snacks.nvim dashboard next to it does not),
---and leaves an empty buffer in it otherwise, so close them first.
---@param buf integer
---@return { win: integer, err: any }[] failed the windows that could not be closed, and why
function M.close_windows(buf)
  local failed = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local ok, err = M.close_window(win, buf)
    if not ok then
      failed[#failed + 1] = { win = win, err = err }
    end
  end
  return failed
end

---Close `win`, discarding what it shows, if it is still open. Never throws.
---@param win integer
function M.close(win)
  pcall(vim.api.nvim_win_close, win, true)
end

---Show `buf` in `win` again, or a new empty buffer if `buf` is gone, so that wiping what
---`win` shows now does not close a window that was lent. Never throws.
---@param win integer
---@param buf integer|nil
function M.give_back(win, buf)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local keep = buf and vim.api.nvim_buf_is_valid(buf) and buf or vim.api.nvim_create_buf(true, false)
  pcall(vim.api.nvim_win_set_buf, win, keep)
end

---Delete `buf` at once (`:bwipeout!`), without settling a pty's writes first (see wipe_now).
---@param buf integer
---@return boolean ok
---@return any err
function M.delete(buf)
  return pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

---Let libuv settle the writes to a terminal's pty before its buffer is wiped (#195).
---Wiping a terminal while a write to it is pending makes Neovim's term_delayed_free() put
---itself back on the queue it runs from. Inside a nested event loop (a vim.wait() that a
---send's on_done, or the user's code, stops the session from) that queue is drained before
---libuv runs again, so the write never completes and the editor spins, ignoring SIGTERM.
---A write the pty has room for completes on the next turn of libuv; this polls twice, for
---a callback that needs another iteration. vim.wait() with no time polls libuv once, without
---waiting, and runs fast events only (no scheduled callback, timer or RPC request). Where
---vim.wait() can't run (a fast callback), nothing is done: the wipe fails there anyway.
---Not covered: a write the pty has no room for, because the agent does not read (hung, or
---more than the pty holds). It stays pending until the agent reads it or its process dies,
---which jobstop() does not bring about at once (the pty's input pipe stays open while the
---write is pending, so the agent gets no hangup); Neovim only kills the process from a timer.
function M.settle_writes()
  for _ = 1, 2 do
    pcall(vim.wait, 0, function()
      return false
    end, 1, true)
  end
end

---Wipe the terminal buffer `buf` now, once its pty's writes are settled (see settle_writes).
---@param buf integer
---@return boolean ok false if it could not be wiped (e.g. E11)
---@return any err
function M.wipe_now(buf)
  M.settle_writes()
  return M.delete(buf)
end

---Run `fn` once no command-line window is open: now if none is, else once it is closed.
---CmdwinLeave comes while the window is still open, so the check is made again on the next
---turn of the main loop; a command-line window opened again by then (e.g. `q:` typed right
---after leaving one) is waited for in turn. Windows can't be closed from it (E11).
---@param group integer the autocmd group of the wait
---@param desc string the description of its autocmd
---@param fn fun()
function M.when_cmdwin_closed(group, desc, fn)
  if vim.fn.getcmdwintype() == "" then
    fn()
    return
  end
  local id
  id = vim.api.nvim_create_autocmd("CmdwinLeave", {
    group = group,
    desc = desc,
    callback = function()
      vim.schedule(function()
        if not id or vim.fn.getcmdwintype() ~= "" then
          return
        end
        pcall(vim.api.nvim_del_autocmd, id)
        id = nil
        fn()
      end)
    end,
  })
end

---Wipe the terminal buffer `buf`, once its pty's writes are settled (see settle_writes). When
---it can't be wiped now, try once more: from the command-line window (E11), once that is
---closed (see when_cmdwin_closed); otherwise (e.g. in an autocommand of the buffer, E937) on
---the next turn of the main loop, which also comes in Terminal mode. The retry closes its
---windows first (see close_window). Never throws.
---@param buf integer
---@param group integer the autocmd group of a wait for the command-line window
---@return true|nil ok nil if the buffer is still there for now
---@return any err
function M.wipe(buf, group)
  if not vim.api.nvim_buf_is_valid(buf) then
    return true
  end
  local ok, err = M.wipe_now(buf)
  if ok then
    return true
  end
  local log = require("duet.log")
  log.debug("terminal: cannot wipe buffer %d yet: %s", buf, err)
  -- Once only: what still keeps it from being wiped would on every later try too.
  local function retry()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    -- As a stop does first: a window left to the wipe would keep the terminal's state.
    M.close_windows(buf)
    local wiped, retry_err = M.wipe_now(buf)
    if not wiped then
      log.warn("terminal: cannot wipe buffer %d: %s", buf, retry_err)
    end
  end
  if vim.fn.getcmdwintype() == "" then
    vim.schedule(retry)
  else
    M.when_cmdwin_closed(group, "duet: wipe a terminal buffer that could not be wiped", retry)
  end
  return nil, err
end

return M
