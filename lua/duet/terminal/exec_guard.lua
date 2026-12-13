---@brief The guard of a terminal job's process until it has run exec (see duet.terminal.exec).
--- A process not seen to run exec yet still has Neovim's signal handlers: a hangup then ends
--- the editor. The guard follows the process from its start (the exec watch), keeps a
--- terminal started hidden in a hidden float until then, kills such a process with SIGKILL
--- on a stop, and waits for exec before the terminal leaves its last window. One guard per
--- session (`session.exec_guard`); the session tells it what happens to the terminal: the start,
--- a show (BufWinEnter: shown()), a window leaving (BufWinLeave: settle()), a stop, a restart's
--- hand-over and the release. The process before exec is not lifecycle state: the session has no
--- field for it but this guard, and tests read pending() and float().
---
--- The guard holds plain data only (its methods live on the metatable), so a session stays
--- plain data too (e.g. for terminal.list() over RPC). Every call to duet.terminal.exec looks
--- the function up on the module at call time.

---@class duet.ExecGuard
---@field private buf integer the terminal buffer
---@field private label string names the session in the log, e.g. "session <id> (<agent>)"
---@field private exec_pending boolean the job's process has not been seen to run exec yet; a watch timeout
---  leaves it set (see duet.terminal.exec's watch())
---@field private watching boolean the exec watch has not reported yet
---@field private start_float integer|nil the hidden float a hidden start keeps the terminal in until its
---  agent has run exec (see call_hidden()); never the session's window
---@field private closing boolean a poll is closing `start_float`, which could not be closed at once
---@field private handing_over boolean a restart is handing the session's window to its new session, which
---  releases it next: the BufWinLeave wait is skipped
---@field private released boolean duet let go of the session
local ExecGuard = {}
ExecGuard.__index = ExecGuard

-- How long a stop waits for exec at most, without /proc, once the exec watch timed out.
local STOP_WAIT_MS = 100

---@class duet.ExecGuardOpts
---@field buf integer the terminal buffer
---@field label string names the session in the log, e.g. "session <id> (<agent>)"

---@param opts duet.ExecGuardOpts
---@return duet.ExecGuard
function ExecGuard.new(opts)
  return setmetatable({
    buf = opts.buf,
    label = opts.label,
    exec_pending = false,
    watching = false,
    closing = false,
    handing_over = false,
    released = false,
  }, ExecGuard)
end

---Whether the job's process has not been seen to run exec yet.
---@return boolean
function ExecGuard:pending()
  return self.exec_pending
end

---The hidden start float, while the guard holds one.
---@return integer|nil
function ExecGuard:float()
  return self.start_float
end

---Whether `win` is the hidden start float: never the session's window.
---@param win integer
---@return boolean
function ExecGuard:is_float(win)
  return self.start_float ~= nil and win == self.start_float
end

---Close `win`, a hidden start float, without autocmds, if it is still open.
---@param win integer
---@return boolean closed the window is gone
local function try_close_float(win)
  if vim.api.nvim_win_is_valid(win) then
    pcall(vim.cmd --[[@as fun(cmd: string)]], ("noautocmd call nvim_win_close(%d, v:true)"):format(win))
  end
  return not vim.api.nvim_win_is_valid(win)
end

---Run `fn` in a hidden float that shows the terminal buffer, `width` by `height` (the size of
---the window the layout opens), so a job started there gets that screen size: Neovim's
---autocmd window (`nvim_buf_call()`) is only 5 rows tall. The float is opened without
---autocmds. Once `fn` has started the job, the guard keeps the float until the agent has run
---exec (see start()), closing it without autocmds then: a wipe of a buffer in no window hangs
---its process up before any event, but one in a window gets BufWinLeave first, which waits
---for exec (settle()). The float is hidden and never entered, and Session:window() leaves it
---out (is_float()), so the terminal still counts as not shown; other code that walks windows
---(or `nvim_buf_call()` on the buffer) may still meet it for those few milliseconds. Closing
---it with autocmds (e.g. a mapping that closes every float) waits for exec as a wipe does.
---Without a float, e.g. when the editor can't open one, `fn` runs in the autocmd window, and
---a wipe before exec is not covered.
---@param fn fun(): any
---@param width integer
---@param height integer
---@return boolean ok
---@return any result `fn`'s result, or its error
---@return boolean opened `fn` ran in the float without an error: the guard holds it, and the terminal's
---  height is `height`
function ExecGuard:call_hidden(fn, width, height)
  local opened, win = pcall(vim.api.nvim_open_win, self.buf, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = width,
    height = height,
    hide = true,
    focusable = false,
    style = "minimal",
    noautocmd = true,
  })
  if not opened then
    local ok, result = pcall(vim.api.nvim_buf_call, self.buf, fn)
    return ok, result, false
  end
  -- Closing the buffer's only window would unload it, ending the job, with 'nohidden'.
  vim.bo[self.buf].bufhidden = "hide"
  local ok, result = pcall(vim.api.nvim_win_call, win, fn)
  if not ok then
    pcall(vim.cmd --[[@as fun(cmd: string)]], ("noautocmd call nvim_win_close(%d, v:true)"):format(win))
    return ok, result, false
  end
  self.start_float = win
  return ok, result, true
end

---Follow the job just started: watch its process until it has run exec (see
---duet.terminal.exec's watch()), then close the hidden start float. Where nothing needs
---watching (Windows, no pid), the float closes at once.
---@param job integer
function ExecGuard:start(job)
  local exec = require("duet.terminal.exec")
  local pid_ok, pid = pcall(vim.fn.jobpid, job)
  if exec.needed() and pid_ok and pid > 0 then
    self.exec_pending = true
    self.watching = true
    exec.watch(pid, function(result)
      self.watching = false
      -- A timeout says nothing about exec: the process stays pending. Where nothing can tell
      -- ("unknown"), it counts as exec'd past the deadline (see exec.watch()).
      if result == "timeout" then
        require("duet.log").warn("%s: agent not seen to run exec in time, still treated as not run", self.label)
      else
        self.exec_pending = false
      end
      self:close_float()
    end)
  else
    self:close_float()
  end
end

---Close the hidden float a hidden start keeps the terminal in (see call_hidden()), without
---autocmds: no BufWinLeave wait, and the terminal's height stays as recorded. A float that
---can't be closed now (e.g. from the command-line window, or where the window layout is
---locked) is kept, so it never counts as the session's window, and closed by a poll once it
---can be. While the agent is not seen to run exec yet and no other window shows the
---terminal, the poll leaves it to the exec watch, which calls this again: the float is then
---what makes a wipe wait for exec. Once the watch has reported, even a timeout, the poll
---closes it whatever the state: nothing else would.
function ExecGuard:close_float()
  local win = self.start_float
  if not win then
    return
  end
  if try_close_float(win) then
    self.start_float = nil
    return
  end
  if self.closing then
    return
  end
  self.closing = true
  require("duet.util").poll(nil, function()
    if self.start_float ~= win then
      return true
    end
    local guards = not self.released and self.exec_pending and self.watching and #vim.fn.win_findbuf(self.buf) <= 1
    if guards then
      return true
    end
    if try_close_float(win) then
      self.start_float = nil
      return true
    end
    return false
  end, function()
    self.closing = false
  end, { later = true, name = "start float" })
end

---The terminal was shown in `win` (BufWinEnter): it now has a window of its own, whose
---BufWinLeave waits for exec, so the hidden start float goes; it would size the terminal
---(Neovim gives it the largest of its windows).
---@param win integer the current window
function ExecGuard:shown(win)
  if self.start_float and win ~= self.start_float then
    self:close_float()
  end
end

---Stop `job`. A process that has not been seen to run exec yet still has Neovim's signal
---handlers: the hangup jobstop() sends would end the editor (see duet.terminal.exec). Such a
---process is killed with SIGKILL first, which no handler sees; jobstop() then does Neovim's
---bookkeeping and closes the pty. An agent that runs its program gets the hangup, as before,
---so it can clean up. Where the process can be read at once (/proc), one that has run exec
---since the watch last looked gets the hangup too. Without /proc, after the watch timed out
---(it no longer looks), the stop waits for exec itself, briefly (STOP_WAIT_MS, blocking): such
---an agent has most likely run exec long ago.
---@param job integer|nil
function ExecGuard:stop(job)
  if self.exec_pending then
    local exec = require("duet.terminal.exec")
    local ok, pid = pcall(vim.fn.jobpid, job)
    local state = ok and pid > 0 and exec.check(pid) or nil ---@type duet.ExecState|duet.ExecWaitResult|nil
    if state == nil and ok and pid > 0 and not self.watching then
      state = exec.wait(pid, { timeout_ms = STOP_WAIT_MS })
    end
    if state == "exec" or state == "gone" then
      self.exec_pending = false
    elseif ok and pid > 0 then
      pcall(vim.uv.kill, pid, "sigkill")
      require("duet.log").debug("%s: stopped before its agent ran exec, killed it", self.label)
    end
  end
  pcall(vim.fn.jobstop, job)
end

---Before the terminal leaves its last window (BufWinLeave), wait (blocking, briefly) until a
---process not seen to run exec yet has run it or is gone. A wipe (:bwipeout!,
---nvim_buf_delete()) closes the pty, which hangs the process up, in buf_freeall(), before
---BufUnload: too late for stop()'s SIGKILL. BufWinLeave comes before that for a shown buffer
---(close_buffer() in Neovim's buffer.c). It also comes when the window is only closed or the
---terminal hidden, which can't be told apart here, so this waits rather than kills. A
---terminal started hidden is kept in a hidden float until then (see call_hidden()), so a wipe
---closes a window of it first there too (#166). Not covered: a terminal hidden by the user
---after its window's wait timed out, and one started hidden where no float could be opened
---(the autocmd window ran the job): those get no event before the hangup. Past the bound, a
---wipe may still end the editor. Not waited for: a session duet stops (released first) or a
---restart replaces (handed over, released next), whose agent stop() kills, nor any while
---Neovim exits: the buffer's BufUnload then releases the session, which kills such an agent,
---before VimLeavePre's stop_all(). When the command lines can't be read ("unknown"), there is
---nothing to wait on.
---@param job integer|nil
function ExecGuard:settle(job)
  if not self.exec_pending or self.handing_over or vim.v.exiting ~= vim.NIL or self.released then
    return
  end
  local ok, pid = pcall(vim.fn.jobpid, job)
  if not ok or pid <= 0 then
    return
  end
  local result = require("duet.terminal.exec").wait(pid)
  if result == "timeout" then
    require("duet.log").warn("%s: agent not seen to run exec before its window closed", self.label)
  elseif result == "unknown" then
    require("duet.log").debug("%s: can't tell whether the agent ran exec as its window closed", self.label)
  else
    self.exec_pending = false
  end
end

---Mark the session as handing its window over to a restart's new session (`on`), which
---releases it next, or no longer (`false`: the new session failed to start). While handing
---over, settle() does not wait.
---@param on boolean
function ExecGuard:hand_over(on)
  self.handing_over = on
end

---duet let go of the session: settle() no longer waits, and the hidden start float closes.
function ExecGuard:release()
  self.released = true
  self:close_float()
end

return ExecGuard
