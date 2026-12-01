---@brief Reload buffers when the agent changes their files on disk.
--- While at least one agent session runs, the directory of every listed file buffer is
--- watched with |uv.new_fs_event()|. A change is debounced, then |:checktime| runs for the
--- buffers in the directories that changed: unchanged buffers reload (with 'autoread'),
--- buffers with unsaved changes get the usual W12 prompt. Directories are watched rather
--- than files, because a write to a temporary file renamed over the original leaves a
--- file watch on the old inode. Neovim 0.13 and later watch the files of 'autoread'
--- buffers themselves: there duet only turns 'autoread' on, and turns it off locally for
--- buffers with unsaved changes while the user types, so Neovim's W12 question waits. See
--- |duet-watch|.

local M = {}

---@class duet.watch.Watcher
---@field handle uv.uv_fs_event_t
---@field dev integer device of the directory when the watch started
---@field ino integer inode of the directory when the watch started
---@field broken boolean the watcher reported an error

---@class duet.watch.State
---@field active boolean watching: the autocmds are set and directories are watched
---@field dirs table<string, duet.watch.Watcher> watcher by directory
---@field failed table<string, string> error by directory that could not be watched, not tried again
---@field missing table<string, true> directories of buffers that do not exist (yet)
---@field existed table<integer, boolean> whether each watched buffer's file existed when last seen
---@field pending table<string, true> directories to check
---@field timer uv.uv_timer_t|nil debounce timer while active
---@field deadline integer|nil loop time (ms) by which the pending directories are checked
---@field not_before integer|nil loop time (ms) before which no flush runs: the editor was busy
---@field poll duet.Poll|nil polls the missing directories while there are any
---@field augroup integer|nil autocmds while active
---@field saved_autoread boolean|nil global 'autoread' before duet turned it on, nil if untouched
---@field sync_scheduled boolean a sync() is scheduled
---@field native boolean Neovim watches 'autoread' files itself, duet only manages 'autoread'
---@field held table<integer, { autoread: boolean|nil }> native: buffers whose local 'autoread' duet turned
---  off while the user types, with the local value before (nil: unset)
---@field unchecked table<integer, true> native: buffers let go of, still to check with :checktime
local state = {
  active = false,
  dirs = {},
  failed = {},
  missing = {},
  existed = {},
  pending = {},
  timer = nil,
  deadline = nil,
  poll = nil,
  augroup = nil,
  saved_autoread = nil,
  sync_scheduled = false,
  native = false,
  held = {},
  unchecked = {},
}

-- Errors after which :checktime can run later: not allowed here (E523), textlock (E565),
-- the command-line window (E11). Others are reported and not retried.
local TRANSIENT_ERRORS = { "E11:", "E523:", "E565:" }

-- Changes that keep coming (a log file written every few ms) delay the check by at most
-- this long, or debounce_ms if that is longer, so other directories still reload.
local MAX_WAIT_MS = 1000
-- Shortest wait before trying a check again that could not run (busy editor, textlock),
-- so a debounce_ms of 0 does not spin.
local RETRY_MS = 100
-- How often directories that buffers need but that do not exist are looked for again.
local POLL_MS = 1000

local function config()
  return require("duet.config").get().watch
end

---Whether a buffer with this name, 'buftype' and 'buflisted' is a file duet watches:
---a listed, normal buffer with a name that is not a URI (`duet://`, `oil://`, …).
---@param name string buffer name
---@param buftype string
---@param listed boolean
---@return boolean
function M.watchable(name, buftype, listed)
  return listed and buftype == "" and require("duet.util").path_of_name(name) ~= nil
end

---The directory to watch for a buffer with this name, 'buftype' and 'buflisted', or nil
---if it is not watchable. Does not check that the directory exists.
---@param name string buffer name
---@param buftype string
---@param listed boolean
---@return string|nil dir absolute, normalized
function M.dir_of(name, buftype, listed)
  if not M.watchable(name, buftype, listed) then
    return nil
  end
  return vim.fs.dirname(require("duet.util").path_of_name(name))
end

---Whether a check in `mode` (from nvim_get_mode()) must wait: in the command line or
---its window, at a hit-enter or more prompt, or during a shell command, :checktime fails
---or its prompt gets in the way.
---@param mode { mode: string, blocking: boolean }
---@param cmdwin boolean the command-line window is open
---@return boolean
function M.busy(mode, cmdwin)
  return mode.blocking or cmdwin or mode.mode:match("^[cr!]") ~= nil
end

---Whether the user is typing in `mode`: in a terminal, Insert or Replace mode, or after
---an operator. A W12 or W11 prompt there would take the next key typed as its answer.
---@param mode string from nvim_get_mode()
---@return boolean
function M.typing(mode)
  return mode:match("^[tiR]") ~= nil or mode:match("^no") ~= nil
end

---The directory to watch for `buf`, or nil.
---@param buf integer
---@return string|nil
local function buffer_dir(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  return M.dir_of(vim.api.nvim_buf_get_name(buf), vim.bo[buf].buftype, vim.bo[buf].buflisted)
end

---Whether 'autoread' is on for `buf`. It is global-local: the buffer's value is nil unless
---set with :setlocal.
---@param buf integer
---@return boolean
local function autoread_of(buf)
  local autoread = vim.bo[buf].autoread
  if autoread == nil then
    return vim.go.autoread
  end
  return autoread
end

---@param buf integer
---@return boolean
local function file_exists(buf)
  return vim.uv.fs_stat(vim.api.nvim_buf_get_name(buf)) ~= nil
end

---Whether :checktime on a changed `buf` would ask rather than reload it: it has unsaved
---changes (W12), its file was created since it was last seen (W13, even with
---'autoread'), its file is gone (E211, which pauses the editor for a second), or
---'autoread' is off for it (W11).
---@param buf integer
---@return boolean
local function would_prompt(buf)
  if vim.bo[buf].modified then
    return true
  end
  local existed = state.existed[buf]
  if existed ~= nil and existed ~= file_exists(buf) then
    return true
  end
  return not autoread_of(buf)
end

---@param err string
---@return boolean
local function is_transient(err)
  for _, code in ipairs(TRANSIENT_ERRORS) do
    if err:find(code, 1, true) then
      return true
    end
  end
  return false
end

---@param path string
---@return uv.fs_stat.result|nil
local function dir_stat(path)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "directory" then
    return stat
  end
  return nil
end

---@param handle uv.uv_fs_event_t
local function close_handle(handle)
  handle:stop()
  if not handle:is_closing() then
    handle:close()
  end
end

---@param dir string
local function unwatch(dir)
  local watcher = state.dirs[dir]
  if watcher then
    state.dirs[dir] = nil
    close_handle(watcher.handle)
    require("duet.log").trace("watch: stopped watching %s", dir)
  end
end

---Flush in `delay` ms.
---@param delay integer
local function arm(delay)
  if not state.timer then
    return
  end
  state.timer:stop()
  state.timer:start(delay, 0, function()
    vim.schedule(M.flush)
  end)
end

---Restart the debounce timer: check the pending directories once changes stop, but no
---later than the deadline set by the first change. Safe in a fast event.
local function debounce()
  local wait = config().debounce_ms
  local now = vim.uv.now()
  if not state.deadline then
    state.deadline = now + math.max(wait, MAX_WAIT_MS)
  end
  local delay = math.max(0, math.min(wait, state.deadline - now))
  if state.not_before then
    delay = math.max(delay, state.not_before - now)
  end
  arm(delay)
end

---Try a check that could not run again later. Changes meanwhile don't bring it forward.
local function retry()
  local delay = math.max(config().debounce_ms, RETRY_MS)
  state.not_before = vim.uv.now() + delay
  arm(delay)
end

---Start watching `dir`. A failure (e.g. the inotify limit) is logged once: the directory
---is not tried again until watching restarts, and the TermLeave and FocusGained checks
---still cover its buffers.
---@param dir string
---@param stat uv.fs_stat.result
local function watch(dir, stat)
  local log = require("duet.log")
  local handle, new_err = vim.uv.new_fs_event()
  if not handle then
    state.failed[dir] = tostring(new_err or "cannot create a watcher")
    log.warn("watch: cannot create a watcher for %s: %s", dir, new_err)
    return
  end
  ---@type duet.watch.Watcher
  local watcher = { handle = handle, dev = stat.dev, ino = stat.ino, broken = false }
  local base = vim.fs.basename(dir)
  local ok, err = handle:start(dir, {}, function(event_err, filename, events)
    -- A fast event: only mark the directory, the flush does the rest. An event about the
    -- directory itself (inotify reports its removal as a rename of its own name) means
    -- the watch may be dead even if a new directory gets the same inode: watch again.
    if event_err or (events and events.rename and (filename == nil or filename == "" or filename == base)) then
      watcher.broken = true
    end
    state.pending[dir] = true
    debounce()
  end)
  if not ok then
    close_handle(handle)
    state.failed[dir] = tostring(err)
    log.warn("watch: cannot watch %s: %s", dir, err)
    return
  end
  state.dirs[dir] = watcher
  log.trace("watch: watching %s", dir)
end

local poll_missing

---Poll the missing directories while there are any.
local function update_poll()
  if next(state.missing) == nil then
    if state.poll then
      state.poll:cancel()
      state.poll = nil
    end
    return
  end
  if state.poll then
    return
  end
  -- No timeout, and the check never ends the poll, not even when a tick fails (that is
  -- logged and the next tick tries again): update_poll() cancels it once no directory is
  -- missing.
  local poll = require("duet.util").poll(nil, function()
    local ok, err = pcall(poll_missing)
    if not ok then
      require("duet.log").error("watch: polling for missing directories failed: %s", err)
    end
    return false
  end, function(err)
    state.poll = nil
    require("duet.log").warn("watch: cannot poll for missing directories: %s", err)
  end, { later = true, interval_ms = POLL_MS, name = "watch" })
  if poll:pending() then
    state.poll = poll
  end
end

---Watch the directories of the listed file buffers, and only those. A watcher whose
---directory is gone, was replaced (removed and created again) or reported an event about
---itself is closed, and the directory is watched again if it exists. Directories that do
---not exist are polled until they do.
function M.sync()
  state.sync_scheduled = false
  if not state.active or state.native then
    return
  end
  local want = {}
  local existed = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local dir = buffer_dir(buf)
    if dir then
      if want[dir] == nil then
        want[dir] = dir_stat(dir) or false
      end
      -- Kept from when the buffer was first seen, so a file created since still counts
      -- as new when its buffer is checked.
      if state.existed[buf] == nil then
        existed[buf] = file_exists(buf)
      else
        existed[buf] = state.existed[buf]
      end
    end
  end
  state.existed = existed
  for dir, watcher in pairs(state.dirs) do
    local stat = want[dir]
    if not stat or watcher.broken or stat.ino ~= watcher.ino or stat.dev ~= watcher.dev then
      unwatch(dir)
    end
  end
  state.missing = {}
  for dir, stat in pairs(want) do
    if not stat then
      state.missing[dir] = true
    elseif not state.dirs[dir] and not state.failed[dir] then
      watch(dir, stat)
    end
  end
  update_poll()
end

---Check the missing directories that exist now: watch them and check their buffers.
poll_missing = function()
  if not state.active then
    return
  end
  local found = false
  for dir in pairs(state.missing) do
    if dir_stat(dir) then
      state.pending[dir] = true
      found = true
    end
  end
  if found then
    M.flush()
  end
end

---Sync once the current event is done: BufDelete and BufWipeout fire while the buffer
---is still listed. Several calls in a row sync once.
local function schedule_sync()
  if state.sync_scheduled then
    return
  end
  state.sync_scheduled = true
  vim.schedule(M.sync)
end

---Run :checktime for `buf`. A failure that can be tried again later (textlock) is logged and
---returns false; any other failure is reported.
---@param buf integer
---@return boolean done
local function checktime(buf)
  -- Read before the check: an autocmd it runs may wipe the buffer.
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":~:.")
  local ok, err = pcall(vim.cmd.checktime, buf)
  if ok then
    return true
  end
  err = tostring(err)
  if is_transient(err) then
    require("duet.log").debug("watch: checktime %d failed, retrying: %s", buf, err)
    return false
  end
  require("duet.util").notify(("watch: cannot check %s: %s"):format(name, err), vim.log.levels.WARN)
  return true
end

---Run :checktime for the watched buffers in `dirs`. While the user is typing, buffers
---that would prompt stay pending until the mode changes. Buffers that can't be checked
---now (textlock) stay pending and are retried after another debounce; other errors are
---reported and dropped.
---@param dirs table<string, true>
local function check(dirs)
  local typing = M.typing(vim.api.nvim_get_mode().mode)
  local again = false
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local dir = buffer_dir(buf)
    if dir and dirs[dir] and vim.api.nvim_buf_is_loaded(buf) then
      if typing and would_prompt(buf) then
        state.pending[dir] = true
      else
        local done = checktime(buf)
        if vim.api.nvim_buf_is_valid(buf) then
          state.existed[buf] = file_exists(buf)
        end
        if not done then
          state.pending[dir] = true
          again = true
        end
      end
    end
  end
  if again then
    retry()
  end
end

---Check the pending directories, unless the editor is busy: then wait again. Watchers are
---synced first, so a directory that was replaced is watched again.
function M.flush()
  if not state.active or next(state.pending) == nil then
    return
  end
  if M.busy(vim.api.nvim_get_mode(), vim.fn.getcmdwintype() ~= "") then
    retry()
    return
  end
  local dirs = state.pending
  state.pending = {}
  state.deadline = nil
  state.not_before = nil
  M.sync()
  check(dirs)
end

---Check every watched buffer now, as on leaving the agent's terminal or gaining focus.
---Waits like a change on disk does while the editor is busy or the user is typing.
function M.checktime()
  if not state.active or state.native then
    return
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local dir = buffer_dir(buf)
    if dir then
      state.pending[dir] = true
    end
  end
  M.flush()
end

-- Neovim's own watching (0.13 and later) runs :checktime for a changed 'autoread' file
-- at once, whatever the mode. A buffer with unsaved changes then asks (W12) while the user
-- types, and the question takes the next key typed, e.g. into the agent's terminal. Neovim
-- skips the check of a buffer whose 'autoread' is off when it runs, so while the user types
-- duet turns it off locally for the buffers with unsaved changes ("holds" them), and once
-- the user stops puts it back and checks them: the question comes then, as with duet's own
-- watching.

---Whether a check now could ask while the user types, or get in the way of the command
---line or a prompt.
---@return boolean
local function holding()
  local mode = vim.api.nvim_get_mode()
  return M.typing(mode.mode) or M.busy(mode, vim.fn.getcmdwintype() ~= "")
end

---Hold `buf` if Neovim's check of it would ask: turn its 'autoread' off locally, without
---autocmds (Neovim reads the option when its check runs, and keeps watching the file).
---@param buf integer
local function hold(buf)
  if
    state.held[buf]
    or not vim.api.nvim_buf_is_loaded(buf)
    or vim.bo[buf].buftype ~= ""
    or not vim.bo[buf].modified
    or not autoread_of(buf)
  then
    return
  end
  local saved = vim.bo[buf].autoread
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("noautocmd setlocal noautoread")
  end)
  if not ok then
    require("duet.log").warn("watch: cannot hold buffer %d: %s", buf, err)
    return
  end
  state.held[buf] = { autoread = saved }
  require("duet.log").trace("watch: holding buffer %d while the user types", buf)
end

---Put back the 'autoread' of the held buffers, and mark them to be checked. Without
---autocmds, as when held: `:set autoread<` would be a global OptionSet, on which Neovim
---watches every buffer's file anew. Only Neovim's own autocmds for the buffer run, so it
---watches its file again if it stopped (e.g. on a write while held).
local function release()
  local held = state.held
  state.held = {}
  for buf, saved in pairs(held) do
    if vim.api.nvim_buf_is_valid(buf) then
      local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
        if saved.autoread == nil then
          -- Removes the local value of a global-local option.
          vim.cmd("noautocmd set autoread<")
        else
          vim.cmd("noautocmd setlocal " .. (saved.autoread and "autoread" or "noautoread"))
        end
      end)
      if not ok then
        require("duet.log").warn("watch: cannot put 'autoread' back for buffer %d: %s", buf, err)
      end
      if vim.api.nvim_buf_is_loaded(buf) then
        pcall(vim.api.nvim_exec_autocmds, "BufFilePost", { group = "nvim.autoread", buffer = buf })
      end
      state.unchecked[buf] = true
    end
  end
end

---Check the buffers let go of, in buffer order. Those that can't be checked now (textlock)
---are tried again later.
---@return boolean again some could not be checked now
local function check_unchecked()
  local bufs = vim.tbl_keys(state.unchecked)
  table.sort(bufs)
  state.unchecked = {}
  local again = false
  for _, buf in ipairs(bufs) do
    if vim.api.nvim_buf_is_loaded(buf) and not checktime(buf) then
      state.unchecked[buf] = true
      again = true
    end
  end
  return again
end

---With Neovim's own watching: hold the buffers that would ask while the user types or the
---command line or a prompt is open, else let them go and check them.
local function update_held()
  if not state.active or not state.native then
    return
  end
  if holding() then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      hold(buf)
    end
    return
  end
  release()
  if check_unchecked() then
    vim.defer_fn(update_held, RETRY_MS)
  end
end

-- Buffers let go of when watching stopped while the user typed: checked once they stop.
local later = {}

---Check `bufs` once the user stops typing, after watching stopped (its autocmds are gone):
---the agent may have changed their files while they were held.
---@param bufs table<integer, true>
local function check_later(bufs)
  if next(bufs) == nil then
    return
  end
  for buf in pairs(bufs) do
    later[buf] = true
  end
  local group = vim.api.nvim_create_augroup("duet.watch.later", { clear = true })
  vim.api.nvim_create_autocmd({ "ModeChanged", "CmdwinLeave" }, {
    group = group,
    desc = "duet: check the buffers held when watching stopped",
    callback = function()
      vim.schedule(function()
        if holding() or next(later) == nil then
          return
        end
        local list = vim.tbl_keys(later)
        table.sort(list)
        later = {}
        pcall(vim.api.nvim_del_augroup_by_id, group)
        for _, buf in ipairs(list) do
          -- A check that can't run now (textlock) is not tried again: watching has stopped.
          if vim.api.nvim_buf_is_loaded(buf) then
            checktime(buf)
          end
        end
      end)
    end,
  })
end

---Whether Neovim watches the files of 'autoread' buffers itself (0.13 and later, unless
---its `nvim.autoread` autocmds were removed). duet's own watchers would check each change
---twice, and Neovim's check would come first anyway.
---@return boolean
function M.native()
  local ok = pcall(vim.api.nvim_get_autocmds, { group = "nvim.autoread" })
  return ok
end

---@param native boolean only the 'autoread' bookkeeping: Neovim watches the files
local function set_autocmds(native)
  local group = vim.api.nvim_create_augroup("duet.watch", { clear = true })
  state.augroup = group
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "autoread",
    desc = "duet: keep the 'autoread' the user sets",
    callback = function()
      if vim.v.option_type ~= "local" then
        state.saved_autoread = nil
      end
      -- :set and :setlocal set the current buffer's value (:set removes the local one):
      -- a held buffer keeps what the user set, and is no longer duet's to put back. It is
      -- still checked when the user stops: Neovim skipped the changes while it was held.
      local buf = vim.api.nvim_get_current_buf()
      if vim.v.option_command ~= "setglobal" and state.held[buf] then
        state.held[buf] = nil
        state.unchecked[buf] = true
      end
    end,
  })
  if native then
    -- Held at once, before a check Neovim has scheduled can run; let go of on a later turn,
    -- once the mode has settled.
    vim.api.nvim_create_autocmd({ "ModeChanged", "CmdwinEnter", "CmdwinLeave" }, {
      group = group,
      desc = "duet: hold buffers with unsaved changes while the user types",
      callback = function()
        if holding() then
          update_held()
        else
          vim.schedule(update_held)
        end
      end,
    })
    -- 0.13 has no BufModifiedSet any more: 'modified' is an OptionSet.
    vim.api.nvim_create_autocmd("OptionSet", {
      group = group,
      pattern = "modified",
      desc = "duet: hold a buffer that gets unsaved changes while the user types",
      callback = function()
        -- The buffer whose option was set is the current one (<abuf> is not set for OptionSet).
        if holding() then
          hold(vim.api.nvim_get_current_buf())
        end
      end,
    })
    return
  end
  vim.api.nvim_create_autocmd({ "BufAdd", "BufDelete", "BufWipeout", "BufFilePost", "BufWritePost" }, {
    group = group,
    desc = "duet: watch the directories of file buffers",
    callback = schedule_sync,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    desc = "duet: remember that the file exists",
    callback = function(ev)
      if state.existed[ev.buf] ~= nil then
        state.existed[ev.buf] = true
      end
    end,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "buflisted", "buftype" },
    desc = "duet: watch the directories of file buffers",
    callback = schedule_sync,
  })
  -- Checks that waited for the user to stop typing, or for the command line to close.
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    desc = "duet: check files that waited for a mode change",
    callback = function()
      if next(state.pending) ~= nil then
        vim.schedule(M.flush)
      end
    end,
  })
  vim.api.nvim_create_autocmd("TermLeave", {
    group = group,
    desc = "duet: check for files the agent changed",
    callback = function(ev)
      if require("duet.terminal").session_of(ev.buf) then
        vim.schedule(M.checktime)
      end
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    desc = "duet: check for files the agent changed",
    callback = function()
      vim.schedule(M.checktime)
    end,
  })
end

local function start()
  local native = M.native()
  local timer
  if not native then
    local err
    timer, err = vim.uv.new_timer()
    if not timer then
      require("duet.log").warn("watch: cannot start watching: %s", err)
      return
    end
  end
  state.active = true
  state.native = native
  state.timer = timer
  -- Before the autocmds: the OptionSet for 'autoread' is for the user's changes only.
  if config().autoread and not vim.go.autoread then
    state.saved_autoread = vim.go.autoread
    vim.go.autoread = true
  end
  set_autocmds(native)
  if native then
    require("duet.log").debug("watch: started, Neovim watches 'autoread' files itself")
    update_held()
    return
  end
  require("duet.log").debug("watch: started")
  M.sync()
end

---Stop watching: close every watcher and the timer, remove the autocmds and put
---'autoread' back. Safe to call when not watching.
function M.stop()
  if not state.active then
    return
  end
  -- Let go of the held buffers and check them: now, or once the user stops typing.
  release()
  if holding() then
    check_later(state.unchecked)
  else
    check_unchecked()
  end
  state.unchecked = {}
  state.active = false
  state.native = false
  for dir in pairs(state.dirs) do
    unwatch(dir)
  end
  state.failed = {}
  state.missing = {}
  state.existed = {}
  state.pending = {}
  state.deadline = nil
  state.not_before = nil
  update_poll()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
  -- After the autocmds are gone, so this is not taken for the user's change. A value the
  -- user set while watching is kept (the OptionSet autocmd forgot the saved one).
  if state.saved_autoread ~= nil then
    vim.go.autoread = state.saved_autoread
  end
  state.saved_autoread = nil
  require("duet.log").debug("watch: stopped")
end

---Watch while `watch.enabled` is set and an agent session runs; stop otherwise. Called by
---duet.terminal when a session starts, exits or stops.
function M.refresh()
  local running = false
  if config().enabled then
    for _, session in ipairs(require("duet.terminal").list()) do
      if session:is_running() then
        running = true
        break
      end
    end
  end
  if running and not state.active then
    start()
  elseif not running and state.active then
    M.stop()
  end
end

-- Errors that on Linux mean an inotify limit was reached: watches (ENOSPC) or instances (EMFILE).
local INOTIFY_LIMIT = {
  ENOSPC = "fs.inotify.max_user_watches",
  EMFILE = "fs.inotify.max_user_instances",
}

---@param n integer
---@return string
local function directories(n)
  return n == 1 and "1 directory" or ("%d directories"):format(n)
end

---Report on watching (for |duet-health|): whether it is enabled, who watches (duet or
---Neovim itself), and while a session runs how many directories are watched, with a
---warning for each directory a buffer needs that could not be watched. What is reported
---is what runs now: a change to `watch.enabled` takes effect when a session starts or ends.
function M.health()
  if not state.active and not config().enabled then
    vim.health.info("watching is disabled (watch.enabled = false): buffers do not follow the agent's changes")
    return
  end
  local native = state.native
  if not state.active then
    native = M.native()
  end
  if native then
    vim.health.info("mode: Neovim watches the files of 'autoread' buffers itself; duet only turns 'autoread' on")
  else
    vim.health.info("mode: duet watches the directories of file buffers")
  end
  if not state.active then
    vim.health.info("no agent session runs: nothing is watched now")
    return
  end
  if native then
    if vim.go.autoread then
      vim.health.ok("watching while an agent session runs")
    else
      vim.health.warn("'autoread' is off, so Neovim reloads only buffers with 'autoread' set locally", {
        "Turn 'autoread' on, or leave `watch.autoread` on so duet does it while a session runs",
      })
    end
    return
  end
  local count = vim.tbl_count(state.dirs)
  -- Only the directories buffers still need: a failure is kept after its buffers are gone.
  local needed = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local dir = buffer_dir(buf)
    if dir and state.failed[dir] then
      needed[dir] = true
    end
  end
  local failed = vim.tbl_keys(needed)
  table.sort(failed)
  if count > 0 or #failed == 0 then
    vim.health.ok(("watching %s"):format(directories(count)))
  end
  for _, dir in ipairs(failed) do
    local err = state.failed[dir]
    local advice = {}
    local limit = INOTIFY_LIMIT[err:match("^(%u+):")]
    if limit and vim.fn.has("linux") == 1 then
      advice[#advice + 1] = ("This is the inotify limit: raise `%s`, e.g. `sudo sysctl %s=524288`"):format(limit, limit)
    end
    advice[#advice + 1] = "Its buffers are still checked when you leave the agent's terminal and when Neovim gains"
      .. " focus. duet tries again only when watching starts again: restart the agent session"
    vim.health.warn(("cannot watch %s: %s"):format(dir, err), advice)
  end
end

---@param t table<string, any>
---@return string[] keys sorted
local function sorted_keys(t)
  local list = vim.tbl_keys(t)
  table.sort(list)
  return list
end

---Whether watching is on: a session runs and duet watches (itself or through Neovim).
---@return boolean
function M.is_active()
  return state.active
end

---Whether watching is on in native mode: Neovim watches the files itself (`M.native()` when
---watching started) and duet only manages 'autoread'. False while watching is off.
---@return boolean
function M.is_native_mode()
  return state.native
end

---The directories duet watches itself, sorted.
---@return string[]
function M.watched_dirs()
  return sorted_keys(state.dirs)
end

---The directories duet could not watch, sorted (`:checkhealth duet` reports them).
---@return string[]
function M.failed_dirs()
  return sorted_keys(state.failed)
end

---The directories of buffers that do not exist yet, sorted: polled until they do.
---@return string[]
function M.missing_dirs()
  return sorted_keys(state.missing)
end

---The watched directories with a change not checked yet, sorted.
---@return string[]
function M.pending_dirs()
  return sorted_keys(state.pending)
end

---Whether duet polls for missing directories (`M.missing_dirs()`).
---@return boolean
function M.is_polling()
  return state.poll ~= nil
end

---The autocmd group of watching, while it is on.
---@return integer|nil
function M.augroup()
  return state.augroup
end

---The global 'autoread' from before watching turned it on, nil when duet has not touched it.
---@return boolean|nil
function M.saved_autoread()
  return state.saved_autoread
end

---Whether duet's own watching has its debounce timer (it is made when watching starts).
---@return boolean
function M.has_timer()
  return state.timer ~= nil
end

return M
