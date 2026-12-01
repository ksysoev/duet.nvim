---@brief Agent terminal sessions: spawn the agent CLI in a Neovim terminal, show and hide it.
--- There is one session per (agent, project root). The project root is the git root of the
--- current directory, or the directory itself outside a repository. Each session has a run
--- dir, `stdpath("run")/duet/<id>/`, that holds the files the adapter asked for; `duet.launch`
--- prepares the plan and writes them, the session spawns it. The run dir is removed when the
--- job exits. See |duet-terminal|.

local M = {}

local size = require("duet.terminal.size")
local layout = require("duet.terminal.layout")
local lifecycle = require("duet.terminal.lifecycle")

---@class duet.Session
---@field id string session id, also the name of its run dir
---@field agent duet.Agent adapter instance the session was started with
---@field root string project root, the agent's working directory
---@field run_dir string absolute path of the per-session directory
---@field argv string[] the command line the agent was started with (see |:Duet-info|)
---@field files string[] paths of the files written into the run dir for the agent
---@field buf integer terminal buffer
---@field job integer|nil job id while the agent runs
---@field exit_code integer|nil exit code once the job has exited
---@field exit_seen boolean the terminal has been shown since the job exited
---@field last_used integer order of last use, higher is more recent
---@field released boolean duet let go of the session (stop, restart, wiping the buffer, a failed start), so
---  its exit is expected
---@field stopped boolean duet stopped the agent while it ran (stop, restart, wiping the buffer)
---@field seen_ready boolean the agent's TUI has been ready for input at least once
---@field exec_pending boolean the job's process has not been seen to run exec yet (see duet.terminal.exec);
---  not a lifecycle state, read only by stop_job() and the BufWinLeave wait (settle_exec()). A watch
---  timeout leaves it set (see duet.terminal.exec's watch())
---@field watching_exec boolean the exec watch has not reported yet
---@field replaced boolean a restart is handing this session's window to its new session, which releases
---  it next: the BufWinLeave wait is skipped
---@field start_float integer|nil the hidden float a hidden start keeps the terminal in until its agent has run
---  exec (see call_hidden()); never the session's window
---@field closing_float boolean|nil a poll is closing `start_float`, which could not be closed at once
---@field rows integer|nil height last read from its pty, or of the tallest window last seen showing it, or of
---  its hidden start float
---@field last_reason string|nil why the adapter said the agent was not ready on the last read, for the log
---@field last_screen { rows: integer, lines: integer }|nil size of the last screen read, for the log
---@field insert_pending boolean|nil duet asked for Terminal mode in the terminal (`:startinsert`), and it
---  has not landed yet (see start_insert())
local Session = {}
Session.__index = Session
M.Session = Session

---@type table<string, duet.Session>
local sessions = {}
local id_counter = 0
local use_counter = 0
---@type integer|nil
local augroup

local FILETYPE = "duet_terminal"
-- How often Session:poll checks (readiness, the input box). Each check that reads the screen
-- takes one snapshot of it (see Session:read and duet.terminal.screen): the screen's rows
-- when its height is known, never the scrollback above them, else the last lines down to the
-- last non-blank one.
local READY_POLL_MS = 50
-- Each session's pending polls (see Session:poll), ended on release. A poll leaves when it
-- calls back; one its caller cancelled, when the session starts its next poll. Kept off the
-- session, so a session stays plain data (e.g. for terminal.list() over RPC).
---@type table<duet.Session, table<duet.Poll, true>>
local pending_polls = {}

local function config()
  return require("duet.config").get().terminal
end

local function next_use()
  use_counter = use_counter + 1
  return use_counter
end

local function new_id()
  id_counter = id_counter + 1
  return ("%d-%d-%d"):format(vim.uv.os_getpid(), os.time(), id_counter)
end

---Directory that holds every session's run dir.
---Internal: not part of the public API (|duet-terminal|); duet's modules and tests may use it.
---@return string
function M.run_root()
  return require("duet.launch").run_root()
end

---The parent's RPC address, starting a server if Neovim has none (e.g. `--headless`).
---Internal: not part of the public API (|duet-terminal|); duet's modules and tests may use it.
---@return string
function M.servername()
  return require("duet.launch").servername()
end

---Project root for a directory: its git root, or the directory itself.
---@param cwd? string default: the current window's working directory
---@return string
function M.root(cwd)
  cwd = cwd or vim.fn.getcwd()
  return require("duet.util").git_root(cwd) or vim.fs.normalize(vim.fs.abspath(cwd), { expand_env = false })
end

-- Sizes of the terminal's windows live in duet.terminal.size, and their layout state in
-- duet.terminal.layout. The pure size functions stay available here.
M.resolve_size = size.resolve_size
M.split_cap = size.split_cap
M.split_target = size.split_target
M.border_size = size.border_size
M.win_config = size.win_config
M.layout_size = size.layout_size

local is_float = require("duet.util").is_float

---@param agent duet.Agent
---@return string
local function title(agent)
  return (" %s "):format(agent.name)
end

-- Sessions ------------------------------------------------------------------

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.terminal", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    desc = "duet: stop agent sessions",
    callback = function()
      M.stop_all()
    end,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    desc = "duet: make the agents redraw after a tab closes",
    callback = function()
      -- When the tabline goes away, Neovim lays the remaining tab out with it for a moment,
      -- which leaves an alt-screen agent drawing one row off (#207): see duet.terminal.repaint.
      require("duet.terminal.repaint").tab_closed(M.list())
    end,
  })
  layout.autocmds(augroup)
  require("duet.util").track_code_windows(augroup)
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

---Close the hidden float a hidden start keeps the terminal in (see call_hidden()), without
---autocmds: no BufWinLeave wait, and the terminal's height stays as recorded. A float that
---can't be closed now (e.g. from the command-line window, or where the window layout is
---locked) is kept as `start_float`, so it never counts as the session's window, and closed
---by a poll once it can be. While the agent is not seen to run exec yet and no other window
---shows the terminal, the poll leaves it to the exec watch, which calls this again: the
---float is then what makes a wipe wait for exec. Once the watch has reported, even a timeout,
---the poll closes it whatever the state: nothing else would.
---@param self duet.Session
local function close_start_float(self)
  local win = self.start_float
  if not win then
    return
  end
  if try_close_float(win) then
    self.start_float = nil
    return
  end
  if self.closing_float then
    return
  end
  self.closing_float = true
  require("duet.util").poll(nil, function()
    if self.start_float ~= win then
      return true
    end
    local guards = self:state() ~= "released"
      and self.exec_pending
      and self.watching_exec
      and #vim.fn.win_findbuf(self.buf) <= 1
    if guards then
      return true
    end
    if try_close_float(win) then
      self.start_float = nil
      return true
    end
    return false
  end, function()
    self.closing_float = false
  end, { later = true, name = "start float" })
end

-- How long a stop waits for exec at most, without /proc, once the exec watch timed out.
local STOP_WAIT_MS = 100

---Stop the session's job. A process that has not been seen to run exec yet still has
---Neovim's signal handlers: the hangup jobstop() sends would end the editor (see
---duet.terminal.exec). Such a process is killed with SIGKILL first, which no handler sees;
---jobstop() then does Neovim's bookkeeping and closes the pty. An agent that runs its
---program gets the hangup, as before, so it can clean up. Where the process can be read at
---once (/proc), one that has run exec since the watch last looked gets the hangup too.
---Without /proc, after the watch timed out (it no longer looks), the stop waits for exec
---itself, briefly (STOP_WAIT_MS, blocking): such an agent has most likely run exec long ago.
---@param self duet.Session
local function stop_job(self)
  if self.exec_pending then
    local exec = require("duet.terminal.exec")
    local ok, pid = pcall(vim.fn.jobpid, self.job)
    local state = ok and pid > 0 and exec.check(pid) or nil ---@type duet.ExecState|duet.ExecWaitResult|nil
    if state == nil and ok and pid > 0 and not self.watching_exec then
      state = exec.wait(pid, { timeout_ms = STOP_WAIT_MS })
    end
    if state == "exec" or state == "gone" then
      self.exec_pending = false
    elseif ok and pid > 0 then
      pcall(vim.uv.kill, pid, "sigkill")
      require("duet.log").debug(
        "session %s (%s): stopped before its agent ran exec, killed it",
        self.id,
        self.agent.name
      )
    end
  end
  pcall(vim.fn.jobstop, self.job)
end

---End the session's pending polls (see Session:poll): their timers close now, and their
---callbacks get, on the next turn, why the agent no longer runs.
---@param self duet.Session
local function end_polls(self)
  local polls = pending_polls[self] or {}
  pending_polls[self] = nil
  for poll in pairs(polls) do
    poll:fail(self:ended() or ("terminal: %s was stopped"):format(self.agent.name))
  end
end

---Let go of the session: stop its job, forget it and clean up now. Safe to call more than once.
---@param self duet.Session
local function release(self)
  local running = self:is_running()
  self.released = true
  close_start_float(self)
  sessions[self.id] = nil
  if running then
    self.stopped = true
    stop_job(self)
  end
  end_polls(self)
  require("duet.launch").remove(self.run_dir)
  require("duet.watch").refresh()
end

---Before the terminal leaves its last window, wait (blocking, briefly) until a process not
---seen to run exec yet has run it or is gone. A wipe (:bwipeout!, nvim_buf_delete()) closes
---the pty, which hangs the process up, in buf_freeall(), before BufUnload: too late for
---stop_job()'s SIGKILL. BufWinLeave comes before that for a shown buffer (close_buffer() in
---Neovim's buffer.c). It also comes when the window is only closed or the terminal hidden,
---which can't be told apart here, so this waits rather than kills. A terminal started hidden
---is kept in a hidden float until then (see call_hidden()), so a wipe closes a window of it
---first there too (#166). Not covered: a terminal hidden by the user after its window's wait
---timed out, and one started hidden where no float could be opened (the autocmd window
---ran the job): those get no event before the hangup. Past the bound,
---a wipe may still end the editor. Not waited for: a session duet stops (released first) or
---a restart replaces (released next), whose agent stop_job() kills, nor any while Neovim
---exits: the buffer's BufUnload then releases the session, which kills such an agent,
---before VimLeavePre's stop_all(). When the command lines can't be read ("unknown"), there
---is nothing to wait on.
---@param self duet.Session
local function settle_exec(self)
  if not self.exec_pending or self.replaced or vim.v.exiting ~= vim.NIL or self:state() == "released" then
    return
  end
  local ok, pid = pcall(vim.fn.jobpid, self.job)
  if not ok or pid <= 0 then
    return
  end
  local result = require("duet.terminal.exec").wait(pid)
  if result == "timeout" then
    require("duet.log").warn(
      "session %s (%s): agent not seen to run exec before its window closed",
      self.id,
      self.agent.name
    )
  elseif result == "unknown" then
    require("duet.log").debug(
      "session %s (%s): can't tell whether the agent ran exec as its window closed",
      self.id,
      self.agent.name
    )
  else
    self.exec_pending = false
  end
end

---Whether `win` is the only non-floating window of its tab (it can't be closed then).
---@param win integer
---@return boolean
local function is_last_window(win)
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
local function empty_buffer(except)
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
local function close_window(win, buf)
  if not is_last_window(win) then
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
    alt = empty_buffer(buf)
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

---Close every window that shows the session's buffer (see close_window). Wiping a buffer
---only closes the current window if autocommands let it (e.g. a snacks.nvim dashboard next
---to it does not), and leaves an empty buffer in it otherwise, so close them first.
---@param self duet.Session
local function close_windows(self)
  close_start_float(self)
  for _, win in ipairs(vim.fn.win_findbuf(self.buf)) do
    local ok, err = close_window(win, self.buf)
    if not ok then
      require("duet.log").warn("session %s: cannot close window %d: %s", self.id, win, err)
    end
  end
end

-- Exit handling -------------------------------------------------------------

local SIGNALS = {
  [1] = "hangup (SIGHUP)",
  [2] = "interrupted (SIGINT)",
  [3] = "quit (SIGQUIT)",
  [6] = "aborted (SIGABRT)",
  [9] = "killed (SIGKILL)",
  [13] = "broken pipe (SIGPIPE)",
  [15] = "terminated (SIGTERM)",
}

---Lines of output shown with an error exit.
local TAIL_LINES = 5
---Longest line shown; TUI lines are as wide as the terminal.
local TAIL_WIDTH = 200

---Highest signal number (Linux real-time signals go up to 64; macOS stops at 31).
local MAX_SIGNAL = 64

---Why a job exited with `code`, in words. Pure. Neovim reports a job killed by signal N
---as 128 + N; larger codes (e.g. 255) are plain exit codes.
---@param code integer non-zero exit code
---@return string
function M.exit_reason(code)
  if code > 128 and code <= 128 + MAX_SIGNAL then
    return SIGNALS[code - 128] or ("signal %d"):format(code - 128)
  elseif code == 127 then
    return "command not found"
  elseif code == 126 then
    return "command not executable"
  end
  return "see the terminal output"
end

---The last `n` non-blank lines of terminal output, trailing whitespace trimmed. Pure.
---Neovim's "[Process exited N]" line is left out, and long lines are cut.
---@param lines string[]
---@param n integer
---@return string[]
function M.tail(lines, n)
  local result = {}
  for i = #lines, 1, -1 do
    if #result == n then
      break
    end
    local line = lines[i]:gsub("%s+$", "")
    if line ~= "" and not line:match("^%[Process exited %-?%d+%]$") then
      if vim.fn.strchars(line) > TAIL_WIDTH then
        line = vim.fn.strcharpart(line, 0, TAIL_WIDTH - 1) .. "…"
      end
      table.insert(result, 1, line)
    end
  end
  return result
end

---The error shown when an agent exits with a non-zero code. Pure.
---@param name string agent name
---@param code integer
---@param lines string[] the terminal's last lines of output (see M.tail)
---@param hint? string what the user can do next, as the last line
---@return string
function M.exit_message(name, code, lines, hint)
  local parts = { ("%s exited with code %d: %s"):format(name, code, M.exit_reason(code)) }
  vim.list_extend(parts, lines)
  parts[#parts + 1] = hint
  return table.concat(parts, "\n")
end

---@class duet.ExitKeys
---@field restart? string key that restarts the agent, if duet mapped one
---@field close? string key that closes the terminal, if duet mapped one

---What the user can do with a kept exited terminal, for the end of the exit message. Pure.
---@param keys duet.ExitKeys the keys duet mapped in the terminal
---@param hidden boolean the terminal is not shown in the current tab
---@return string|nil
function M.exit_hint(keys, hidden)
  local actions = {}
  if keys.restart then
    actions[#actions + 1] = ("%s to restart the agent"):format(keys.restart)
  end
  if keys.close then
    actions[#actions + 1] = ("%s to close it"):format(keys.close)
  end
  local press = #actions > 0 and ("press " .. table.concat(actions, " or ")) or nil
  if hidden then
    return press and ("Run :Duet open to see the output, then %s."):format(press) or "Run :Duet open to see the output."
  end
  return press and ("In the terminal, %s."):format(press) or nil
end

---Whether `close_on_exit` closes the terminal after an exit with `code`.
---@param code integer
---@return boolean
local function closes_on(code)
  local policy = config().close_on_exit
  return policy == "always" or (policy == "success" and code == 0)
end

---Restart an exited session from its terminal, in the same window.
---@param self duet.Session
local function restart_exited(self)
  local state = self:state()
  if state ~= "exited" and state ~= "exited_seen" then
    return
  end
  local new, err = self:restart()
  if not new then
    ---@cast err string
    require("duet.util").notify(err, vim.log.levels.ERROR)
    return
  end
  if new:is_visible() then
    new:focus()
  end
  if err then
    -- The old buffer is wiped later (see Session:restart()).
    require("duet.util").notify(err, vim.log.levels.WARN)
  end
end

---Keys the user maps in Normal mode with `terminal.keys`, normalized with vim.keycode().
---An action mapped in Terminal mode only (leaving it) does not count.
---@return table<string, true>
local function user_keys()
  local keys = {}
  for lhs, action in pairs(require("duet.terminal.keys").bound()) do
    if vim.tbl_contains(action.modes, "n") then
      keys[vim.keycode(lhs)] = true
    end
  end
  return keys
end

---Keep an exited terminal useful: `i`, `a`, `I` and `A` restart the agent in the same
---window, and `q` closes the terminal and ends the session; keys the user maps in
---`terminal.keys` keep their action. Terminal-mode entered any other way (from Insert mode
---in another window, a mouse click, a plugin) is left again at once: Neovim would delete
---the terminal on the next key and leave an empty buffer in the window. Entering the
---terminal's window counts as seeing it (see M.open).
---@param self duet.Session
---@return duet.ExitKeys keys the keys duet mapped
local function keep_exited(self)
  local taken = user_keys()
  local keys = {}
  local function map(lhs, fn, desc)
    if taken[vim.keycode(lhs)] then
      return false
    end
    vim.keymap.set("n", lhs, fn, { buffer = self.buf, desc = desc })
    return true
  end
  for _, lhs in ipairs({ "i", "a", "I", "A" }) do
    if map(lhs, function()
      restart_exited(self)
    end, "duet: restart the exited agent") then
      keys.restart = keys.restart or lhs
    end
  end
  if map("q", function()
    self:stop()
  end, "duet: close the exited agent terminal") then
    keys.close = "q"
  end
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter" }, {
    group = augroup,
    buffer = self.buf,
    desc = "duet: the exited agent terminal has been seen",
    callback = function()
      self.exit_seen = true
    end,
  })
  vim.api.nvim_create_autocmd("TermEnter", {
    group = augroup,
    buffer = self.buf,
    desc = "duet: keep the exited agent terminal",
    callback = function()
      vim.cmd.stopinsert()
    end,
  })
  return keys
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
local function settle_writes()
  for _ = 1, 2 do
    pcall(vim.wait, 0, function()
      return false
    end, 1, true)
  end
end

---Close an exited session's terminal: its windows, then its buffer. BufUnload releases
---the session.
---@param self duet.Session
---@return boolean ok false if the buffer could not be wiped (e.g. E11)
local function close_exited(self)
  close_windows(self)
  settle_writes()
  local ok, err = pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  if not ok then
    require("duet.log").warn("session %s: cannot close the terminal: %s", self.id, err)
  end
  return ok
end

---Keep an exited session's terminal, with its output.
---@param self duet.Session
---@return duet.ExitKeys keys the keys duet mapped in it
local function keep_terminal(self)
  -- Only the current tab counts: a terminal left open in another tab has not been seen.
  self.exit_seen = self:is_visible()
  local keys = keep_exited(self)
  -- In terminal mode, the next key would close the exited terminal and its output.
  if vim.api.nvim_get_current_buf() == self.buf and vim.api.nvim_get_mode().mode == "t" then
    vim.cmd.stopinsert()
  end
  return keys
end

---@param self duet.Session
---@param code integer
local function on_exit(self, code)
  self.job = nil
  self.exit_code = code
  require("duet.launch").remove(self.run_dir)
  require("duet.watch").refresh()
  if self:state() == "released" then
    return
  end
  require("duet.log").debug("session %s (%s) exited with code %d", self.id, self.agent.name, code)
  local valid = vim.api.nvim_buf_is_valid(self.buf)
  local close = closes_on(code)
  -- Read the output now: closing wipes it.
  local lines = (code ~= 0 and valid) and M.tail(vim.api.nvim_buf_get_lines(self.buf, 0, -1, false), TAIL_LINES) or {}

  ---Report a non-zero exit, with a hint when the terminal was kept.
  ---@param keys? duet.ExitKeys the keys mapped in the kept terminal, nil if it was closed
  local function report(keys)
    if code == 0 then
      return
    end
    local hint = keys and M.exit_hint(keys, self:state() == "exited") or nil
    require("duet.util").notify(M.exit_message(self.agent.name, code, lines, hint), vim.log.levels.ERROR)
  end

  -- Close or keep the terminal, then report what happened.
  local function finish()
    if close and close_exited(self) then
      report(nil)
      return
    end
    report(keep_terminal(self))
  end

  if not valid then
    report(nil)
  elseif close and vim.fn.getcmdwintype() ~= "" then
    -- Windows can't be closed from the command-line window (E11): close once it is left.
    vim.api.nvim_create_autocmd("CmdwinLeave", {
      group = augroup,
      once = true,
      desc = "duet: close the exited agent terminal",
      callback = function()
        vim.schedule(function()
          if self:state() ~= "released" and vim.api.nvim_buf_is_valid(self.buf) then
            finish()
          end
        end)
      end,
    })
  else
    finish()
  end
end

---Enter Terminal mode in the session's terminal, the current buffer. `:startinsert` takes
---effect only once the command that asked for it ends, in whichever window is current then:
---a wipe or hide of the terminal in the same command would leave the editor in Insert mode
---in another buffer (#168). So the request is remembered, and taken back if the terminal is
---left before it lands (see setup_buffer()). Not when Insert or Terminal mode is already on:
---then the mode is the user's, not duet's to take back, and no TermEnter would clear it.
---@param self duet.Session
local function start_insert(self)
  local mode = vim.api.nvim_get_mode().mode
  if not (mode:match("^[iRt]") or mode:match("^ni")) then
    self.insert_pending = true
  end
  vim.cmd.startinsert()
end

---Map `terminal.keys` in the terminal (see duet.terminal.keys).
---@param self duet.Session
local function set_keymaps(self)
  local clicks = require("duet.terminal.keys").map(self)
  -- In Normal mode in any window too, so a click on a link opens it from a code window;
  -- also with none, to stop mapping the keys no longer bound.
  require("duet.links.mouse").map_global(clicks)
end

---Follow file links in the terminal: OSC 8 hyperlinks always, and underlining with
---`links.highlight`. Read when the terminal starts.
---@param self duet.Session
local function attach_links(self)
  local links = require("duet.links")
  links.attach_osc8(self.buf)
  if require("duet.config").get().links.highlight then
    links.attach_highlighter(self.buf)
  end
end

---@param self duet.Session
local function setup_buffer(self)
  local buf = self.buf
  local term_name = vim.api.nvim_buf_get_name(buf)
  vim.api.nvim_buf_set_name(buf, ("duet://%s/%s"):format(self.agent.name, self.id))
  -- Renaming leaves an unlisted buffer with the old name behind; drop it. Compare names
  -- exactly: bufnr() treats its argument as a pattern and could match another buffer.
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    if other ~= buf and vim.api.nvim_buf_get_name(other) == term_name then
      pcall(vim.api.nvim_buf_delete, other, { force = true })
    end
  end
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = FILETYPE
  vim.b[buf].duet_session = self.id
  set_keymaps(self)
  attach_links(self)
  vim.api.nvim_create_autocmd("BufEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: enter terminal mode",
    callback = function()
      if config().auto_insert and self:is_running() then
        start_insert(self)
      end
    end,
  })
  vim.api.nvim_create_autocmd("TermEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: Terminal mode has landed",
    callback = function()
      self.insert_pending = false
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    buffer = buf,
    desc = "duet: take back a Terminal mode that has not landed",
    callback = function()
      if self.insert_pending then
        self.insert_pending = false
        vim.cmd.stopinsert()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: drop the hidden start float once the terminal is shown",
    callback = function()
      -- The terminal now has a window of its own, whose BufWinLeave waits for exec; the
      -- float would size the terminal (Neovim gives it the largest of its windows).
      if self.start_float and vim.api.nvim_get_current_win() ~= self.start_float then
        close_start_float(self)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = augroup,
    buffer = buf,
    desc = "duet: let the agent run exec, remember the terminal's height while it is hidden",
    callback = function()
      settle_exec(self)
      require("duet.terminal.screen").rows(self)
    end,
  })
  -- BufUnload comes first for :bdelete, :bunload and :bwipeout, so the session is
  -- released before on_exit runs and the exit is not reported as unexpected.
  vim.api.nvim_create_autocmd("BufUnload", {
    group = augroup,
    buffer = buf,
    desc = "duet: forget the session",
    callback = function()
      release(self)
    end,
  })
end

---Run `fn` in a hidden float that shows the session's buffer, sized like the window the
---layout opens, so a job started there gets that screen size: Neovim's autocmd window
---(`nvim_buf_call()`) is only 5 rows tall. The float is opened without autocmds, and the
---size is remembered as the terminal's height (see duet.terminal.screen.rows()). Once `fn`
---has started the job, the caller keeps the float as `start_float` until the agent has run
---exec, closing it without autocmds then: a wipe of a buffer in no window hangs its process
---up before any event, but one in a window gets BufWinLeave first, which waits for exec
---(settle_exec()). The float is hidden and never entered, and Session:window() leaves it
---out, so the terminal still counts as not shown; other code that walks windows (or
---`nvim_buf_call()` on the buffer) may still meet it for those few milliseconds. Closing it
---with autocmds (e.g. a mapping that closes every float) waits for exec as a wipe does.
---Without a float, e.g. when the editor can't open one, `fn` runs in the autocmd window, and
---a wipe before exec is not covered.
---@param self duet.Session
---@param fn fun(): any
---@return boolean ok
---@return any result `fn`'s result, or its error
---@return integer|nil win the float, still open, when `fn` ran in it without an error
local function call_hidden(self, fn)
  local width, height = layout.hidden_size()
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
    return pcall(vim.api.nvim_buf_call, self.buf, fn)
  end
  -- Closing the buffer's only window would unload it, ending the job, with 'nohidden'.
  vim.bo[self.buf].bufhidden = "hide"
  local ok, result = pcall(vim.api.nvim_win_call, win, fn)
  if not ok then
    pcall(vim.cmd --[[@as fun(cmd: string)]], ("noautocmd call nvim_win_close(%d, v:true)"):format(win))
    return ok, result
  end
  self.rows = height
  return ok, result, win
end

---Start the job in `win`, or hidden if `win` is nil (see call_hidden()).
---@param self duet.Session
---@param plan duet.LaunchPlan
---@param win integer|nil
---@return boolean|nil ok
---@return string|nil err
local function spawn(self, plan, win)
  local env, clear_env = require("duet.launch").job_env(plan.env or {}, vim.fn.environ(), vim.o.termguicolors)
  local job_opts = {
    term = true,
    cwd = self.root,
    env = env,
    clear_env = clear_env,
    on_exit = function(_, code)
      on_exit(self, code)
    end,
  }
  local function run()
    return vim.fn.jobstart(plan.argv, job_opts)
  end
  local ok, job, float
  if win then
    ok, job = pcall(vim.api.nvim_win_call, win, run)
  else
    ok, job, float = call_hidden(self, run)
  end
  self.start_float = float
  if not (ok and type(job) == "number" and job > 0) then
    close_start_float(self)
  end
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot start %s"):format(self.agent.name), job)
  end
  if type(job) ~= "number" or job <= 0 then
    return nil, ("terminal: cannot start %s (jobstart returned %s)"):format(self.agent.name, tostring(job))
  end
  self.job = job
  local exec = require("duet.terminal.exec")
  local pid_ok, pid = pcall(vim.fn.jobpid, job)
  if exec.needed() and pid_ok and pid > 0 then
    self.exec_pending = true
    self.watching_exec = true
    exec.watch(pid, function(result)
      self.watching_exec = false
      -- A timeout says nothing about exec: the process stays pending. Where nothing can tell
      -- ("unknown"), it counts as exec'd past the deadline (see exec.watch()).
      if result == "timeout" then
        require("duet.log").warn(
          "session %s (%s): agent not seen to run exec in time, still treated as not run",
          self.id,
          self.agent.name
        )
      else
        self.exec_pending = false
      end
      close_start_float(self)
    end)
  else
    close_start_float(self)
  end
  return true
end

---Wipe `buf`, once its pty's writes are settled (see settle_writes). When it can't be wiped
---now, try once more: from the command-line window (E11), once that is closed; otherwise (e.g. in an autocommand of the buffer, E937) on the
---next turn of the main loop, which also comes in Terminal mode. The retry closes its
---windows first (see close_window). Never throws.
---@param buf integer
---@return true|nil ok nil if the buffer is still there for now
---@return string|nil err
local function wipe(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return true
  end
  settle_writes()
  local ok, err = pcall(vim.api.nvim_buf_delete, buf, { force = true })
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
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      close_window(win, buf)
    end
    settle_writes()
    local wiped, retry_err = pcall(vim.api.nvim_buf_delete, buf, { force = true })
    if not wiped then
      log.warn("terminal: cannot wipe buffer %d: %s", buf, retry_err)
    end
  end
  if vim.fn.getcmdwintype() == "" then
    vim.schedule(retry)
    return nil, err
  end
  local id
  id = vim.api.nvim_create_autocmd("CmdwinLeave", {
    group = augroup,
    desc = "duet: wipe a terminal buffer that could not be wiped",
    callback = function()
      -- CmdwinLeave comes while the window is still open: wait until it is closed.
      vim.schedule(function()
        if not id or vim.fn.getcmdwintype() ~= "" then
          return
        end
        pcall(vim.api.nvim_del_autocmd, id)
        id = nil
        retry()
      end)
    end,
  })
  return nil, err
end

---Throw away a session that never started: its buffer and run dir. The session it was to
---replace is left as it was.
---@param self duet.Session
---@param replaces? duet.Session
local function discard(self, replaces)
  if replaces then
    replaces.replaced = false
  end
  self.released = true
  require("duet.launch").remove(self.run_dir)
  wipe(self.buf)
end

---Hide every other session in the current tab.
---@param self duet.Session
local function hide_others(self)
  for _, other in pairs(sessions) do
    if other ~= self then
      other:hide()
    end
  end
end

---Make the session the one shown in the current tab: hide the others, then give its window
---its size and share what is left among the windows beside it (see layout.take_screen()). A
---split opened while another session's split was still shown only got the room that one left
---(see 'winminwidth').
---@param self duet.Session
---@param win integer the session's window
local function take_screen(self, win)
  layout.take_screen(win, function()
    hide_others(self)
  end)
end

---Put the cursor of `win` on the last line of the session's output, at the bottom of the
---window: an agent that exited while hidden left its output there, and a new window would
---show the top of the buffer (#193).
---@param self duet.Session
---@param win integer
local function show_output_end(self, win)
  local last = require("duet.terminal.screen").last_line(self.buf)
  if last == 0 then
    return
  end
  local height = vim.fn.getwininfo(win)[1].height
  vim.api.nvim_win_call(win, function()
    vim.fn.winrestview({ lnum = last, col = 0, topline = math.max(1, last - height + 1) })
  end)
end

---@class duet.SessionOpts
---@field root? string project root (default: M.root())
---@field win? integer start the agent in this window instead of opening one
---@field hidden? boolean start the agent without showing it
---@field replaces? duet.Session the session this one takes over from (see Session:restart()): released when
---  this one is registered, in the same step, so a lookup never finds both

---Create a session and start the agent: prepare its launch plan with `duet.launch` (spec,
---adapter plan, files in the run dir) and spawn the job in a terminal buffer.
---Internal: not part of the public API, which starts sessions with |duet.open()|,
---|duet.terminal.ensure()| and the other functions in |duet-terminal|; tests may call it.
---@param agent duet.Agent
---@param opts? duet.SessionOpts
---@return duet.Session|nil session
---@return string|nil err
function Session.new(agent, opts)
  opts = opts or {}
  ensure_autocmds()
  local id = new_id()
  local root = opts.root or M.root()
  local launch = require("duet.launch")
  local options, options_err = launch.options(agent, id, root)
  if not options then
    return nil, ("terminal: %s launch failed: %s"):format(agent.name, options_err)
  end
  local spec = launch.spec(agent, options)
  local plan, launch_err = launch.prepare(agent, spec)
  if not plan then
    return nil, ("terminal: %s launch failed: %s"):format(agent.name, launch_err)
  end

  local self = setmetatable({
    id = id,
    agent = agent,
    root = root,
    run_dir = spec.run_dir,
    argv = plan.argv,
    files = vim.tbl_map(function(file)
      return file.path
    end, plan.files),
    buf = vim.api.nvim_create_buf(false, false),
    released = false,
    stopped = false,
    seen_ready = false,
    exec_pending = false,
    watching_exec = false,
    replaced = false,
    exit_seen = false,
    last_used = next_use(),
  }, Session)
  if opts.replaces then
    -- A restart keeps the size the user gave the split by hand.
    layout.carry(opts.replaces.buf, self.buf)
    -- Its window is handed over next, and it is released (its agent killed if not seen to
    -- run exec) once this one starts: no need to wait for exec as it leaves the window.
    opts.replaces.replaced = true
  end

  -- Start in a window when there is one, so the TUI gets its size from the start. Other
  -- windows are left alone until the job runs, so a failed start changes nothing on screen.
  local win, prev_buf, opened = opts.win, nil, false
  if win then
    prev_buf = vim.api.nvim_win_get_buf(win)
    -- The window can refuse the buffer, e.g. it sets 'winfixbuf' (E1513).
    local set_ok, set_err = pcall(vim.api.nvim_win_set_buf, win, self.buf)
    if not set_ok then
      discard(self, opts.replaces)
      return nil,
        require("duet.util").error_line(("terminal: cannot start %s in window %d"):format(agent.name, win), set_err)
    end
    -- A window duet opened keeps its layout. Any other window, e.g. one of the user's that
    -- showed the terminal, is not made a split: duet would size it as one.
    layout.adopt(win)
  elseif not opts.hidden then
    local open_err
    win, open_err = layout.open(self.buf, title(agent))
    if not win then
      discard(self, opts.replaces)
      return nil, open_err
    end
    opened = true
  end

  local started, err = spawn(self, plan, win)
  if not started then
    if opened then
      pcall(vim.api.nvim_win_close, win, true)
    elseif win and vim.api.nvim_win_is_valid(win) then
      -- Put the previous buffer back, or an empty one if it is gone, so deleting ours
      -- below does not close a window we were lent.
      local keep = prev_buf and vim.api.nvim_buf_is_valid(prev_buf) and prev_buf or vim.api.nvim_create_buf(true, false)
      pcall(vim.api.nvim_win_set_buf, win, keep)
    end
    discard(self, opts.replaces)
    return nil, err
  end
  require("duet.log").debug("session %s: started %s in %s", id, table.concat(launch.redact(plan.argv), " "), root)
  sessions[id] = self
  if opts.replaces then
    release(opts.replaces)
  end
  setup_buffer(self)
  require("duet.watch").refresh()
  if win then
    take_screen(self, win)
  end
  return self
end

---@class duet.SessionDetail
---@field code? integer the agent's exit code, once it has exited
---@field stopped boolean duet stopped the agent while it ran (stop, restart, wiping the buffer)
---@field was_ready boolean the agent's TUI has been ready for input at least once

---The session's lifecycle state (see duet.SessionState), and the details of how it got
---there. The one place that reads the lifecycle fields (`job`, `exit_code`, `exit_seen`,
---`released`, `stopped`, `seen_ready`); other code asks this, or Session:is_running(). A
---released session is "released" even while its job is still being stopped.
---@return duet.SessionState state
---@return duet.SessionDetail detail
function Session:state()
  local detail = { code = self.exit_code, stopped = self.stopped, was_ready = self.seen_ready }
  if self.released then
    return "released", detail
  elseif self.job then
    return self.seen_ready and "running" or "starting", detail
  elseif self.exit_seen then
    return "exited_seen", detail
  end
  return "exited", detail
end

---Whether the agent is still running: its session is "starting" or "running" (see
---Session:state()). A released session is not, even while its job is being stopped.
---@return boolean
function Session:is_running()
  local state = self:state()
  return state == "starting" or state == "running"
end

---The session's window in the current tab, if it is shown there.
---@return integer|nil
function Session:window()
  if not vim.api.nvim_buf_is_valid(self.buf) then
    return nil
  end
  local tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(self.buf)) do
    if win ~= self.start_float and vim.api.nvim_win_get_tabpage(win) == tab then
      return win
    end
  end
  return nil
end

---Whether duet is making the agent draw its screen again (see duet.terminal.repaint): a tab
---close took the tabline away in this turn, or the repaint is under way. A paste now would be drawn for the old
---screen.
---@return boolean
function Session:repainting()
  return require("duet.terminal.repaint").active(self)
end

---Whether the session is shown in the current tab.
---@return boolean
function Session:is_visible()
  return self:window() ~= nil
end

---Why the session's agent no longer runs in its terminal, or nil while it does.
---@return string|nil err the agent exited, or was stopped
function Session:ended()
  local _, detail = self:state()
  if self:is_running() and vim.api.nvim_buf_is_valid(self.buf) then
    return nil
  end
  local name = self.agent.name
  if detail.stopped then
    return ("terminal: %s was stopped"):format(name)
  elseif detail.was_ready then
    return ("terminal: %s exited"):format(name)
  end
  return ("terminal: %s exited before it was ready for input"):format(name)
end

---The agent's state on its terminal's screen, in one read: one snapshot of the screen (its
---height read once, see duet.terminal.screen) and one adapter call (`read_screen`, or the
---deprecated `is_ready` and `read_input`, see duet.agents.read_screen). An adapter with none
---of them can't tell anything from the screen: the agent is ready whenever it runs, and the
---screen is not read. Records whether the agent has been ready, and why it is not, for the
---log (see Session:when_ready).
---`state.input_err` is set when the deprecated `read_input` failed (`state.input` is nil).
---@return duet.ScreenState|nil state
---@return string|nil err the agent is gone, or the adapter's read_screen or is_ready failed
function Session:read()
  local err = self:ended()
  if err then
    return nil, err
  end
  local agent = self.agent
  if not (agent.read_screen or agent.is_ready or agent.read_input) then
    self.seen_ready = true
    self.last_reason = nil
    return { ready = true }
  end
  local snapshot = require("duet.terminal.screen").snapshot(self)
  local state, read_err, input_err = require("duet.agents").read_screen(agent, snapshot.lines)
  self.last_screen = { rows = snapshot.rows, lines = #snapshot.lines }
  if not state then
    return nil, "terminal: " .. read_err
  end
  if input_err then
    state.input_err = "terminal: " .. input_err
  end
  if state.ready then
    self.seen_ready = true
  end
  self.last_reason = not state.ready and state.reason or nil
  return state
end

---Whether the agent's TUI accepts input now, as the adapter tells from the terminal's screen
---(see Session:read): false while it starts up or shows a dialog. An agent whose adapter can't
---tell is ready whenever it runs.
---@return boolean|nil ready
---@return string|nil err the agent is gone, or the adapter's read_screen or is_ready failed
function Session:is_ready()
  local state, err = self:read()
  if not state then
    return nil, err
  end
  return state.ready
end

---What the agent's input box holds now, as the adapter reads it from the terminal's screen
---(see Session:read): nil if no input box is on screen, or if the adapter can't read it (see
---duet.agents.reads_input), the agent is gone, or the adapter failed (`err` tells which of
---the last two). With the deprecated `read_input` (and no `read_screen`), only `read_input`
---runs, on one snapshot: a failing `is_ready` doesn't keep the box from being read.
---@return string|nil input
---@return string|nil err
function Session:input()
  local agent = self.agent
  if not require("duet.agents").reads_input(agent) then
    return nil
  end
  if not agent.read_screen then
    local gone_err = self:ended()
    if gone_err then
      return nil, gone_err
    end
    local lines = require("duet.terminal.screen").snapshot(self).lines
    local ok, result = pcall(agent.read_input, agent, lines)
    if not ok then
      return nil, ("terminal: %s read_input failed: %s"):format(agent.name, result)
    end
    return type(result) == "string" and result or nil
  end
  local state, err = self:read()
  if not state then
    return nil, err
  elseif state.input_err then
    return nil, state.input_err
  end
  return state.input
end

---Call `check` now (or with `opts.later`, after one interval) and then every 50 ms,
---without blocking, until it returns true or an error, then call `cb` with that error.
---After `timeout_ms`, `cb` gets `timed_out = true` instead. See duet.util.poll, which this
---runs on. When the session is released (stopped, restarted, its buffer wiped), its
---pending polls end at once (see duet.Poll:fail): their timers close, and their `cb`
---gets, on the next event-loop turn, the error that says why the agent no longer runs,
---unless the caller cancels the poll first. The same holds for a poll started on a
---session already released, without a check.
---@param timeout_ms integer
---@param check fun(): boolean|nil, string|nil
---@param cb fun(err?: string, timed_out?: boolean)
---@param opts? duet.PollOpts `interval_ms` is ignored; `name` defaults to "terminal"
---@return duet.Poll poll cancelling it means `cb` is never called
function Session:poll(timeout_ms, check, cb, opts)
  opts = opts or {}
  local poll
  poll = require("duet.util").poll(timeout_ms, check, function(err, timed_out)
    if poll and pending_polls[self] then
      pending_polls[self][poll] = nil
    end
    cb(err, timed_out)
  end, {
    -- Released before this poll started: it ends below, with no check.
    later = opts.later or self.released,
    interval_ms = READY_POLL_MS,
    name = opts.name or "terminal",
  })
  if not poll:pending() then
    return poll
  end
  if self.released then
    poll:fail(self:ended() or ("terminal: %s was stopped"):format(self.agent.name))
    return poll
  end
  local polls = pending_polls[self] or {}
  pending_polls[self] = polls
  -- Forget the polls their callers cancelled.
  for other in pairs(polls) do
    if not other:pending() then
      polls[other] = nil
    end
  end
  polls[poll] = true
  return poll
end

---Call `cb` once the agent's TUI accepts input (see Session:read), with the read that found
---it ready, so the caller need not read the screen again. Polls without blocking (`opts` as
---for Session:poll); `cb` gets an error after `timeout_ms` (with `timed_out` set), or if
---the job exits or is stopped first. On a timeout, the log gets (at debug level) why the
---adapter last said it was not ready, and the size of the screen it read.
---@param timeout_ms integer
---@param cb fun(err?: string, timed_out?: boolean, state?: duet.ScreenState)
---@param opts? duet.PollOpts
---@return duet.Poll poll cancelling it means `cb` is never called
function Session:when_ready(timeout_ms, cb, opts)
  local last
  return self:poll(timeout_ms, function()
    local state, err = self:read()
    last = state
    return state and state.ready, err
  end, function(err, timed_out)
    if timed_out then
      local screen = self.last_screen or { rows = 0, lines = 0 }
      require("duet.log").debug(
        "session %s: not ready for input after %d ms: %s (screen: %d rows, %d lines)",
        self.id,
        timeout_ms,
        self.last_reason or "no reason given",
        screen.rows,
        screen.lines
      )
      err = ("terminal: %s is not ready for input after %d ms (answer its prompt in the terminal, then try again)"):format(
        self.agent.name,
        timeout_ms
      )
    end
    cb(err, timed_out, not err and last or nil)
  end, opts)
end

---Show the session in the current tab, hiding any other duet session there. Focus does not move.
---@return integer|nil win
---@return string|nil err
function Session:show()
  self.last_used = next_use()
  -- Read before the window opens: its BufWinEnter marks the exit seen.
  local unseen_exit = self:state() == "exited"
  local win = self:window()
  if not win then
    local err
    win, err = layout.open(self.buf, title(self.agent))
    if not win then
      return nil, err
    end
    take_screen(self, win)
    if unseen_exit then
      show_output_end(self, win)
    end
  end
  if self:state() == "exited" then
    self.exit_seen = true
  end
  return win
end

---Show the session and move the cursor into it (in terminal mode with `auto_insert`).
---@return integer|nil win
---@return string|nil err
function Session:focus()
  local win, err = self:show()
  if not win then
    return nil, err
  end
  vim.api.nvim_set_current_win(win)
  if config().auto_insert and self:is_running() then
    start_insert(self)
  end
  return win
end

---Hide the session's window in the current tab. The job keeps running.
---@param win? integer the window to close, when the session is shown in more than one
---(e.g. a split and a float); default: Session:window(). A window that does not show the
---session, or is in another tab, is left alone
---@return boolean|nil ok
---@return string|nil err e.g. E11 in the command-line window
function Session:hide(win)
  win = win or self:window()
  if
    not win
    or not vim.api.nvim_win_is_valid(win)
    or vim.api.nvim_win_get_buf(win) ~= self.buf
    or vim.api.nvim_win_get_tabpage(win) ~= vim.api.nvim_get_current_tabpage()
  then
    return true
  end
  local ok, err = close_window(win, self.buf)
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot hide %s"):format(self.agent.name), err)
  end
  return true
end

---Show the session if it is hidden in the current tab, hide it otherwise.
---@return boolean|nil ok
---@return string|nil err
function Session:toggle()
  if self:is_visible() then
    return self:hide()
  end
  local win, err = self:focus()
  return win and true, err
end

---Modes whose buffer-local mappings are taken off a terminal that can't be wiped yet.
local MAP_MODES = { "n", "x", "s", "o", "i", "c", "t" }

---Take the duet state off a stopped session's buffer that can't be wiped yet: it is no
---longer the session's terminal (`b:duet_session`) and duet's keys (those whose `desc`
---starts with "duet:") are unmapped. Other buffer-local mappings stay.
---@param self duet.Session
local function forget_buffer(self)
  local buf = self.buf
  vim.b[buf].duet_session = nil
  for _, mode in ipairs(MAP_MODES) do
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
      if map.desc and vim.startswith(map.desc, "duet:") then
        pcall(vim.api.nvim_buf_del_keymap, buf, mode, map.lhs)
      end
    end
  end
end

---Session:stop(), with why the buffer could not be wiped as it came.
---@param self duet.Session
---@return true|nil ok
---@return string|nil err
local function stop(self)
  release(self)
  if vim.api.nvim_buf_is_valid(self.buf) then
    close_windows(self)
    local ok, err = wipe(self.buf)
    if not ok then
      forget_buffer(self)
      return nil, err
    end
  end
  return true
end

---Stop the agent and wipe its buffer. The run dir is removed. The agent is stopped even
---if the buffer can't be wiped (e.g. E11 in the command-line window): the buffer is then
---no longer the session's terminal, has none of its keys, and is wiped later (see wipe).
---@return boolean|nil ok
---@return string|nil err the buffer could not be wiped yet
function Session:stop()
  local ok, err = stop(self)
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot close %s's buffer"):format(self.agent.name), err)
  end
  return true
end

---Start a new session for the same agent and root, then stop this one. The new session
---takes over this one's window if it is shown, and starts hidden otherwise; focus does not
---move. Reads the adapter and config again. This one is released as the new one is
---registered, so a lookup by agent and project finds the new one from then on, while this
---one's job is still being stopped. If the new session fails to start, this one is left as
---it was. When this one's buffer can't be wiped yet (see Session:stop()), the new session
---is returned with a warning that says so.
---@return duet.Session|nil session the new session
---@return string|nil err why the new session did not start, or, with a session, a warning:
---  the old buffer is wiped later
function Session:restart()
  local agent, err = require("duet.agents").get(self.agent.name)
  if not agent then
    return nil, err
  end
  local win = self:window()
  local new, new_err = Session.new(agent, { root = self.root, win = win, hidden = win == nil, replaces = self })
  if not new then
    return nil, new_err
  end
  local stopped, stop_err = stop(self)
  if not stopped then
    return new, ("terminal: restarted %s; its old buffer is wiped once it can be: %s"):format(self.agent.name, stop_err)
  end
  return new
end

-- Module API ----------------------------------------------------------------

---Session by id (see `b:duet_session`).
---@param id string
---@return duet.Session|nil
function M.get(id)
  return sessions[id]
end

---The session whose terminal `buf` is, or nil for any other buffer. Other modules ask
---this rather than read `b:duet_session`. A session whose agent exited is still returned
---while its terminal is kept; a released (stopped or wiped) session, or an invalid
---buffer, gives nil.
---@param buf integer 0 for the current buffer
---@return duet.Session|nil
function M.session_of(buf)
  if buf ~= 0 and not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local id = vim.b[buf].duet_session
  return id and sessions[id] or nil
end

---The layout duet gave `win` for a terminal ("float", "right", "left" or "bottom"), or nil
---for a window it never did, e.g. a split of the user's that shows the terminal. A float
---a session starts in counts as "float". The window keeps its layout while it shows
---another buffer. Other modules ask this rather than read `w:duet_layout`. An invalid
---window gives nil.
---@param win integer 0 for the current window
---@return "float"|"right"|"left"|"bottom"|nil
function M.layout_of(win)
  return layout.of(win)
end

---All sessions, most recently used first.
---@return duet.Session[]
function M.list()
  local list = vim.tbl_values(sessions)
  table.sort(list, function(a, b)
    return a.last_used > b.last_used
  end)
  return list
end

---The session of `agent` for `root`.
---@param name string agent name
---@param root string
---@return duet.Session|nil
function M.find(name, root)
  for _, session in pairs(sessions) do
    if session.agent.name == name and session.root == root then
      return session
    end
  end
  return nil
end

---The session for the current context: the one in the current buffer, else the most
---recently used one for the current project root. Never creates a session.
---@return duet.Session|nil
function M.current()
  local here = M.session_of(0)
  if here then
    return here
  end
  local root = M.root()
  for _, session in ipairs(M.list()) do
    if session.root == root then
      return session
    end
  end
  return nil
end

---The visible duet session in the current tab, if any.
---@return duet.Session|nil
local function visible()
  for _, session in ipairs(M.list()) do
    if session:is_visible() then
      return session
    end
  end
  return nil
end

---The session that commands act on: `name`'s session for the current root, or with no
---name the visible one, then current(). Never starts a session; one started for the
---commands gets the root `root()`.
---@param name? string agent name
---@return duet.Session|nil
function M.target(name)
  if name then
    return M.find(name, M.root())
  end
  return visible() or M.current()
end

local target = M.target

---Carry out `request` for `name`'s session (see duet.terminal.lifecycle): what it does
---depends only on the session's state (Session:state()) and whether it is shown.
---@param request duet.SessionRequest
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
local function handle(request, name)
  local session, err = target(name), nil
  ---@type duet.SessionLookup
  local state = session and session:state() or "none"
  local decision = lifecycle.decide(request, state, session ~= nil and session:is_visible())

  ---Show or focus the session as the decision says.
  ---@return boolean|nil ok
  ---@return string|nil err
  local function present()
    if not decision.show then
      return true
    end
    ---@cast session -? -- called once there is a session
    local win, show_err
    if decision.show == "focus" then
      win, show_err = session:focus()
    else
      win, show_err = session:show()
    end
    return win ~= nil, show_err
  end

  -- Every act but "start" (state "none") has a session.
  ---@cast session -?
  if decision.act == "hide" then
    local ok, hide_err = session:hide()
    if not ok then
      return nil, hide_err
    end
    return session
  elseif decision.act == "fail" then
    local ok, show_err = present()
    if not ok then
      return nil, show_err
    end
    return nil, ("terminal: %s exited: see its terminal, then try again"):format(session.agent.name)
  elseif decision.act == "restart" then
    session, err = session:restart()
    if session and err then
      -- With a session, the error is a warning: the old buffer is wiped later. Show it
      -- now, so that a failed present() below does not lose it.
      require("duet.util").notify(err, vim.log.levels.WARN)
    end
  elseif decision.act == "start" then
    local agent
    agent, err = require("duet.agents").get(name)
    session = nil
    if agent then
      session, err = Session.new(agent, { hidden = decision.show == nil })
    end
  end
  if not session then
    return nil, err
  end
  -- The session started or restarted above, or the one found.
  local ok, show_err = present()
  if not ok then
    return nil, show_err
  end
  return session
end

---Open and focus the agent's session for the current root, starting it if needed.
---A session whose agent has exited is restarted, unless its terminal has not been seen
---since the exit: then it is shown, so the agent's last output can be read.
---@param name? string agent name (default: the current session's agent, else the `agent` option)
---@return duet.Session|nil
---@return string|nil err
function M.open(name)
  return handle("open", name)
end

---The agent's running session for the current root, started if there is none, or restarted
---if its agent has exited. Focus does not move. As with M.open, an exited session whose
---terminal has not been seen since the exit is not restarted: it is shown, so the agent's
---last output can be read, and an error is returned.
---@param name? string agent name (default: the current session's agent, else the `agent` option)
---@param opts? { show?: boolean } show the session if this call starts it (default: false)
---@return duet.Session|nil
---@return string|nil err
function M.ensure(name, opts)
  return handle((opts or {}).show and "send" or "ensure", name)
end

---Hide the session if it is visible in the current tab, otherwise open it.
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.toggle(name)
  return handle("toggle", name)
end

---Hide the session, or stop it with `opts.stop`.
---@param opts? { stop?: boolean, agent?: string }
---@return boolean|nil ok
---@return string|nil err
function M.close(opts)
  opts = opts or {}
  local session = target(opts.agent)
  if not session then
    if opts.agent then
      return nil, ("terminal: no %s session for this project"):format(opts.agent)
    end
    return nil, "terminal: no agent session"
  end
  if opts.stop then
    return session:stop()
  end
  return session:hide()
end

---Restart the session, or start one if there is none. When the old buffer can't be wiped
---yet (see Session:stop()), that is shown as a warning.
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.restart(name)
  local session = target(name)
  if not session then
    return M.open(name)
  end
  local new, err = session:restart()
  if not new then
    return nil, err
  end
  if err then
    -- Before focusing, so that a failed focus does not lose it.
    require("duet.util").notify(err, vim.log.levels.WARN)
  end
  local win, focus_err = new:focus()
  if not win then
    return nil, focus_err
  end
  return new
end

---Stop every session and remove its run dir, synchronously. Runs on VimLeavePre.
function M.stop_all()
  for _, session in ipairs(M.list()) do
    release(session)
  end
end

-- Command handlers ------------------------------------------------------------

---Wrap an API function that takes an agent name as a :Duet subcommand handler.
---@param fn fun(name?: string): any, string?
---@return fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
local function with_agent(fn)
  return function(args)
    local result, err = fn(args[1])
    if result == nil then
      return nil, err
    end
    return true
  end
end

---`:Duet toggle [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_toggle = with_agent(M.toggle)

---`:Duet open [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_open = with_agent(M.open)

---`:Duet restart [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_restart = with_agent(M.restart)

---`:Duet[!] close [agent]`: hide the session, or stop it with `!`.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil
---@return string|nil err
function M.cmd_close(args, opts)
  return M.close({ stop = (opts or {}).bang, agent = args[1] })
end

---What `:Duet info` shows of `session`: its id, agent and state, root, run dir, command
---line (secrets hidden, long words cut: see duet.launch's redact()) and files.
---@param session duet.Session
---@return string[]
local function info_lines(session)
  local state, detail = session:state()
  if detail.code then
    state = ("%s, code %d"):format(state, detail.code)
  end
  local lines = {
    "session: " .. session.id,
    ("agent:   %s (%s)"):format(session.agent.name, state),
    "root:    " .. session.root,
    "run dir: " .. session.run_dir,
    "argv:",
  }
  for _, word in ipairs(require("duet.launch").redact(session.argv)) do
    lines[#lines + 1] = "  " .. word
  end
  lines[#lines + 1] = "files:" .. (#session.files == 0 and " none" or "")
  for _, path in ipairs(session.files) do
    lines[#lines + 1] = "  " .. path
  end
  return lines
end

---`:Duet info [agent]`: show the session commands act on (see M.target()).
---@param args string[]
---@return boolean|nil
---@return string|nil err
function M.cmd_info(args)
  local name = args[1]
  local session = target(name)
  if not session then
    if name then
      return nil, ("terminal: no %s session for this project"):format(name)
    end
    return nil, "terminal: no agent session"
  end
  vim.api.nvim_echo({ { table.concat(info_lines(session), "\n") } }, true, {})
  return true
end

return M
