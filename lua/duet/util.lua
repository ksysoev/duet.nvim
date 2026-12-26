---@brief Small shared helpers: user notifications, paths and code windows. notify() shows a
--- message; error_line() gives one line of a caught error (error_message(): no traceback) and logs
--- the whole; shorten() cuts a reason for a message. Paths: git_root(), relpath(), path_of_name()
--- and file_path() (the one place with the URI-scheme rule), mkdir_private() (a private directory,
--- through vim.uv). Windows: is_float(), is_code_window(), the recent code windows per tab
--- (track_code_windows(), last_code_window(), code_window()), the code a document hides
--- (hidden_code()), restore_focus() (back to a window and its mode after a tool moved the focus)
--- and has_numbers(). poll() is the one timed check: a cancellable timer that calls a check until
--- it is done.

local M = {}

local PREFIX = "[duet] "

---Show a message to the user, prefixed with "[duet]".
---Safe to call from fast events (luv callbacks): the call is scheduled then.
---@param msg string
---@param level? integer one of vim.log.levels (default INFO)
function M.notify(msg, level)
  level = level or vim.log.levels.INFO
  local function show()
    vim.notify(PREFIX .. msg, level, { title = "duet" })
  end
  if vim.in_fast_event() then
    vim.schedule(show)
  else
    show()
  end
end

---The first meaningful line of a caught error, for a notification or a tool's error. Of
---the first line, the message of a `Lua callback: ` (an autocommand's) when there is one,
---and of that a Vim error from `E<n>: ` on (e.g. of a `:cmd` the callback ran), else that
---without the `Lua: ` and `Vim:` prefixes pcall() of an API call adds. The stack traceback
---a Lua error carries is dropped: log the full error with duet.log where it matters.
---@param err any a caught error: a string, a table with a `message`, or anything else
---@return string
function M.error_message(err)
  if type(err) == "table" and type(err.message) == "string" then
    err = err.message
  end
  local line = tostring(err):match("^%s*([^\n]*)")
  -- The innermost: the last callback's message (autocommands may nest), then a Vim error
  -- in it. Only Vim's own: one at the start, or after `Vim:` or `Vim(cmd):`, not an `E1: `
  -- in a message of a plugin's or of duet's.
  -- Neovim 0.11 words it `Error executing lua callback: `.
  line = line:match(".*Lua callback: (.+)$") or line:match(".*lua callback: (.+)$") or line
  local vim_err = line:match("^(E%d+: .*)$") or line:match("Vim:(E%d+: .*)$") or line:match("Vim%([^)]*%):(E%d+: .*)$")
  if vim_err then
    return vim_err
  end
  line = line:gsub("^Lua: ", ""):gsub("^Vim:", "")
  -- Not an empty line after `context: `.
  return line ~= "" and line or "unknown error"
end

---`context: <error>` with the caught error `err` as one line (see error_message()), for a
---notification or a tool's error; the full error (e.g. with its stack traceback) is logged
---(warn) when the line leaves something out.
---@param context string what failed, e.g. "show: cannot show notes"
---@param err any a caught error
---@return string
function M.error_line(context, err)
  local full = tostring(err)
  local line = M.error_message(err)
  if line ~= full then
    require("duet.log").warn("%s: %s", context, full)
  end
  return ("%s: %s"):format(context, line)
end

---The most characters of an adapter's reason a message shows (see shorten()); the log
---keeps it whole.
M.REASON_CHARS = 100

---`text` cut to at most `max` characters (not bytes), the last of them "…" when it was
---longer, e.g. a reason in a notification. Pure.
---@param text string
---@param max integer at least 1
---@return string
function M.shorten(text, max)
  if vim.fn.strchars(text) <= max then
    return text
  end
  return vim.fn.strcharpart(text, 0, max - 1) .. "…"
end

---Create the directory `dir` and its missing parents with mode 0700 (less the umask); one
---that exists is left as it is. Only vim.uv, so it works in fast events and in the bridge
---processes (duet.log uses it).
---@param dir string
---@return true|nil ok
---@return string|nil err why not, e.g. "mkdir: EACCES: permission denied: <dir>"
function M.mkdir_private(dir)
  local stat = vim.uv.fs_stat(dir)
  if stat then
    if stat.type == "directory" then
      return true
    end
    return nil, ("mkdir: ENOTDIR: not a directory: %s"):format(dir)
  end
  local parent = vim.fs.dirname(dir)
  if parent and parent ~= dir then
    local ok, err = M.mkdir_private(parent)
    if not ok then
      return nil, err
    end
  end
  local ok, err, name = vim.uv.fs_mkdir(dir, 448) -- 0700
  if ok then
    return true
  end
  -- Made by someone else meanwhile.
  local now = name == "EEXIST" and vim.uv.fs_stat(dir)
  if now and now.type == "directory" then
    return true
  end
  return nil, "mkdir: " .. tostring(err)
end

---Find the git root that contains `path`.
---Uses only the filesystem (no git subprocess), so it handles worktrees and
---submodules, where `.git` is a file. With a string path it is safe in fast events;
---without one it reads the current buffer's name, which is not.
---@param path? string file or directory (default: current buffer's file, else the cwd)
---@return string|nil root absolute path of the repository root, or nil outside a repo
function M.git_root(path)
  if path == nil or path == "" then
    path = vim.api.nvim_buf_get_name(0)
    if path == "" then
      path = vim.uv.cwd() or "."
    end
  end
  -- Not vim.fs.root(), whose result expands $NAME in the path (#189).
  local dir = vim.fs.normalize(vim.fs.abspath(path), { expand_env = false })
  while true do
    if vim.uv.fs_stat(dir .. (dir:sub(-1) == "/" and "" or "/") .. ".git") then
      return dir
    end
    local parent = vim.fs.dirname(dir)
    if parent == nil or parent == dir then
      return nil
    end
    dir = parent
  end
end

---Make `path` relative to `root`.
---@param path string
---@param root string
---@return string path relative to root ("." for root itself), or the absolute normalized path if outside
---@return boolean inside whether `path` is inside `root`
function M.relpath(path, root)
  local abs = vim.fs.normalize(vim.fs.abspath(path), { expand_env = false })
  local base = vim.fs.normalize(vim.fs.abspath(root), { expand_env = false })
  -- Not vim.fs.relpath(), which expands $NAME in both paths (#189).
  if abs == base then
    return ".", true
  end
  local prefix = base:sub(-1) == "/" and base or base .. "/"
  if not vim.startswith(abs, prefix) then
    return abs, false
  end
  return abs:sub(#prefix + 1), true
end

---Go back to window `prev`, in `mode` (mode() before the focus moved), unless it is gone or
---in another tab: what a tool that moved the focus does to give it back. Terminal mode is
---entered again in a terminal, and left again when the user had left it (`nt`).
---@param prev integer
---@param mode string
---@param tag string what gives the focus back, for the log (e.g. "show")
function M.restore_focus(prev, mode, tag)
  if
    not vim.api.nvim_win_is_valid(prev) or vim.api.nvim_win_get_tabpage(prev) ~= vim.api.nvim_get_current_tabpage()
  then
    return
  end
  if vim.api.nvim_get_current_win() ~= prev then
    local ok, err = pcall(vim.api.nvim_set_current_win, prev)
    if not ok then
      require("duet.log").warn("%s: cannot go back to window %d: %s", tag, prev, err)
      return
    end
  end
  local buf = vim.api.nvim_win_get_buf(prev)
  if vim.bo[buf].buftype ~= "terminal" then
    return
  end
  if mode:sub(1, 1) == "t" and vim.api.nvim_get_mode().mode ~= "t" then
    vim.cmd.startinsert()
  elseif mode == "nt" then
    -- Entering the terminal again starts Terminal mode (`auto_insert`); the user had left it.
    vim.cmd.stopinsert()
  end
end

---Whether `win` is a floating window.
---@param win integer
---@return boolean
function M.is_float(win)
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

---Whether `win` shows line numbers: its 'number' or 'relativenumber'.
---@param win integer
---@return boolean
function M.has_numbers(win)
  return vim.wo[win].number or vim.wo[win].relativenumber
end

---The absolute, normalized path a buffer name stands for, or nil when it names no file:
---an empty name, or a URI such as `duet://…`, `oil://…` or `file://…`. Pure: the file
---system is not looked at, so a directory or a missing file gives its path too.
---@param name string buffer name
---@return string|nil path
function M.path_of_name(name)
  if name == "" or name:match("^%a[%w+.-]*://") then
    return nil
  end
  return vim.fs.normalize(vim.fs.abspath(name), { expand_env = false })
end

---The path of the real file `buf` is for, or nil: nil for an invalid buffer, a special
---'buftype' (terminal, help, quickfix, …) or a name that is not a path (see
---path_of_name()). Callers add their own conditions, e.g. 'buflisted'.
---@param buf integer
---@return string|nil path absolute, normalized
function M.file_path(buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return nil
  end
  return M.path_of_name(vim.api.nvim_buf_get_name(buf))
end

---Whether `buf` holds code the user works on, rather than a terminal, help, a list etc.
---@param buf integer
---@return boolean
function M.is_code(buf)
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  -- Sessions live in duet.terminal: before it loads there are none, so no buffer is a
  -- session's terminal, and capturing the editor (duet.context) need not load it.
  local terminal = package.loaded["duet.terminal"]
  return terminal == nil or terminal.session_of(buf) == nil
end

---Whether `win` shows code (see is_code()) and is not the window of a document the agent
---showed (duet.show), which may show a file read-only.
---@param win integer
---@return boolean
function M.is_code_window(win)
  if not M.is_code(vim.api.nvim_win_get_buf(win)) then
    return false
  end
  -- Before duet.show loads there are no documents.
  local show = package.loaded["duet.show"]
  return show == nil or not show.is_document_window(win)
end

-- The windows that showed code in each tab, by tabpage handle, the most recent first: see
-- track_code_windows().
---@type table<integer, integer[]>
local code_history = {}

-- How many windows code_history keeps per tab.
local CODE_HISTORY_MAX = 20

---`wins` with `win` first, once, without closed windows, at most CODE_HISTORY_MAX.
---@param win integer
---@param wins? integer[]
---@return integer[]
local function with_first(win, wins)
  local list = { win }
  for _, old in ipairs(wins or {}) do
    if old ~= win and vim.api.nvim_win_is_valid(old) and #list < CODE_HISTORY_MAX then
      table.insert(list, old)
    end
  end
  return list
end

---Remember the current window as its tab's last code window, when it shows code and does
---not float.
local function record_code_window()
  local win = vim.api.nvim_get_current_win()
  if M.is_float(win) or not M.is_code_window(win) then
    return
  end
  local tab = vim.api.nvim_get_current_tabpage()
  code_history[tab] = with_first(win, code_history[tab])
end

---Track the last window that showed code in each tab, which code_window() prefers to the
---previous window: a window entered between the code window and the agent's terminal
---(help, quickfix, a file explorer) does not hide it. The windows are kept in order, so one
---recorded while it still showed code (`:copen` enters its window before the list is in it)
---does not hide the one before it either. The autocommands go in `group`; the current
---window is recorded at once.
---@param group integer augroup id
function M.track_code_windows(group)
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = group,
    desc = "duet: remember the tab's last code window",
    callback = record_code_window,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = group,
    desc = "duet: forget a closed tab's last code window",
    callback = function()
      for tab in pairs(code_history) do
        if not vim.api.nvim_tabpage_is_valid(tab) then
          code_history[tab] = nil
        end
      end
    end,
  })
  record_code_window()
end

---@class duet.util.CodeWindows the code windows recorded for a tab (save_code_windows())
---@field tab integer the tabpage
---@field wins? integer[] its windows, the most recent first; nil when none was recorded

---What track_code_windows() recorded for the current tab, for restore_code_windows(): a
---window entered for a while and left (a failed open) is then not the last code window.
---@return duet.util.CodeWindows
function M.save_code_windows()
  local tab = vim.api.nvim_get_current_tabpage()
  local wins = code_history[tab]
  return { tab = tab, wins = wins and vim.list_slice(wins) }
end

---Put back what save_code_windows() saved, for its tab.
---@param saved duet.util.CodeWindows
function M.restore_code_windows(saved)
  if not vim.api.nvim_tabpage_is_valid(saved.tab) then
    return
  end
  code_history[saved.tab] = saved.wins and vim.list_slice(saved.wins)
end

---The current tab's last code window, as track_code_windows() recorded it: the most recent
---one that is still in the tab, does not float and shows code (is_code_window()). nil when
---none is.
---@return integer|nil win
function M.last_code_window()
  local tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(code_history[tab] or {}) do
    -- A window moved to another tab (nvim_win_set_config() with `win`) keeps its id.
    if
      vim.api.nvim_win_is_valid(win)
      and vim.api.nvim_win_get_tabpage(win) == tab
      and not M.is_float(win)
      and M.is_code_window(win)
    then
      return win
    end
  end
  return nil
end

---The window that shows code: the current one when it does, else the tab's last code
---window (see track_code_windows()) if it still does, else the previous window, else the
---first non-floating window showing code in the tab, else the current one.
---@param accept? fun(win: integer): boolean skips a window that shows code but fails
---this, e.g. one a file cannot be opened in
---@return integer win
---@return boolean found whether `win` shows code (and passes `accept`)
function M.code_window(accept)
  local function usable(id)
    return M.is_code_window(id) and (accept == nil or accept(id))
  end
  local win = vim.api.nvim_get_current_win()
  if usable(win) then
    return win, true
  end
  local candidates = { M.last_code_window() or 0, vim.fn.win_getid(vim.fn.winnr("#")) }
  vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
  for _, id in ipairs(candidates) do
    if id ~= 0 and vim.api.nvim_win_is_valid(id) and not M.is_float(id) and usable(id) then
      return id, true
    end
  end
  return win, false
end

---The code the current tab's document window hides (|duet.show()|'s "split" layout, when the
---document took a code window's place), for when code_window() finds no code window: the
---document window, the buffer under it and its saved cursor. nil when there is none.
---@return duet.show.Hidden|nil
function M.hidden_code()
  -- Before duet.show loads there are no documents.
  local show = package.loaded["duet.show"]
  if show == nil then
    return nil
  end
  return show.hidden_code(vim.api.nvim_get_current_tabpage())
end

-- How often M.poll checks when the caller gives no interval.
local POLL_INTERVAL_MS = 50

---A poll started by M.poll: cancel it, end it early, or ask whether it is still waiting.
---@class duet.Poll
---@field package timer uv.uv_timer_t|nil
---@field package done boolean
---@field package failed boolean
---@field package finish fun(err?: string, timed_out?: boolean)
local Poll = {}
Poll.__index = Poll

---Stop and close the poll's timer, if it has one. Safe to call more than once.
---@param self duet.Poll
local function close_timer(self)
  local timer = self.timer
  self.timer = nil
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

---Stop the poll: its callback is not called. Safe to call more than once, and after the
---poll has ended.
---@return boolean cancelled whether the poll was still waiting
function Poll:cancel()
  if self.done then
    return false
  end
  self.done = true
  close_timer(self)
  return true
end

---Whether the poll is still waiting: it has neither ended nor been cancelled. A poll
---ended with Poll:fail() is waiting until its callback runs.
---@return boolean
function Poll:pending()
  return not self.done
end

---End the poll with `err` without checking again: its timer closes now, and its callback
---gets `err` on the next event-loop turn, unless the poll is cancelled first.
---@param err string
---@return boolean failed whether the poll was still waiting (and not already failed)
function Poll:fail(err)
  if self.done or self.failed then
    return false
  end
  self.failed = true
  close_timer(self)
  vim.schedule(function()
    self.finish(err)
  end)
  return true
end

---@class duet.PollOpts
---@field later? boolean make the first check after one interval, not at once
---@field first_ms? integer with `later`: the first check after this many ms instead (0: on a
---  later event-loop turn)
---@field interval_ms? integer how often to check (default 50)
---@field name? string what is polled, for the errors and the log (default "poll")

---Call `check` now (or with `opts.later`, after one interval) and then every interval,
---without blocking, until it returns true or an error, then call `cb` with that error.
---After `timeout_ms` (none when nil), `cb` gets `timed_out = true` instead. A `check` that
---throws ends the poll: the error is logged and given to `cb`. Checks after the first run
---on the main loop. `cb` is called at most once, and never after the poll is cancelled.
---@param timeout_ms integer|nil
---@param check fun(): boolean|nil, string|nil true when done, or nil and an error
---@param cb fun(err?: string, timed_out?: boolean)
---@param opts? duet.PollOpts
---@return duet.Poll poll cancels the poll; already ended when `cb` was called at once
function M.poll(timeout_ms, check, cb, opts)
  opts = opts or {}
  local name = opts.name or "poll"
  local self = setmetatable({ done = false, failed = false }, Poll)
  function self.finish(err, timed_out)
    if self.done then
      return
    end
    self.done = true
    close_timer(self)
    cb(err, timed_out)
  end
  -- Whether the poll is over after one check.
  local function run_check()
    local ok, passed, err = pcall(check)
    if not ok then
      local msg = ("%s: check failed: %s"):format(name, tostring(passed))
      require("duet.log").error("%s", msg)
      self.finish(msg)
      return true
    elseif passed or err then
      self.finish(err)
      return true
    end
    return false
  end
  if not opts.later and run_check() then
    return self
  end
  local timer, timer_err = vim.uv.new_timer()
  if not timer then
    self.finish(("%s: cannot start a timer: %s"):format(name, tostring(timer_err)))
    return self
  end
  self.timer = timer
  local interval = opts.interval_ms or POLL_INTERVAL_MS
  local deadline = timeout_ms and vim.uv.now() + timeout_ms
  timer:start(
    opts.first_ms or interval,
    interval,
    vim.schedule_wrap(function()
      -- A tick queued before the poll was cancelled or failed.
      if self.done or self.failed or run_check() then
        return
      end
      if deadline and vim.uv.now() >= deadline then
        self.finish(nil, true)
      end
    end)
  )
  return self
end

---A word quoted for a POSIX shell: as it is when it has only safe characters, else in single quotes.
---@param word string
---@return string
function M.shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

---@param argv string[]
---@return string command the words quoted with shell_quote, joined by spaces
function M.shell_join(argv)
  return table.concat(vim.tbl_map(M.shell_quote, argv), " ")
end

---The first non-blank line of `text`, trimmed, or nil.
---@param text string|nil
---@return string|nil line
function M.first_line(text)
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed
    end
  end
  return nil
end

---A value as given, with JSON null (`vim.NIL`) as nil.
---@generic T
---@param value T|userdata
---@return T|nil value
function M.arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

return M
