---@brief The agent's exit from its terminal (see |duet-terminal|): why it exited, in words, the
--- tail of its output and the message and hint shown for an error exit (pure), and what is done
--- with the exited terminal: closed (`terminal.close_on_exit`) or kept, with keys that restart
--- the agent or close it. duet.terminal calls handle() from the job's exit callback, once it has
--- recorded the exit, and gives it what only the terminal can do (its autocmd group, closing
--- the terminal).

local M = {}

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
---@param name string the session's name (Session:label())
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
---@param side? boolean a side session's terminal: no command shows it, what started it does
---@return string|nil
function M.exit_hint(keys, hidden, side)
  if hidden and side then
    return nil
  end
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
  local policy = require("duet.config").get().terminal.close_on_exit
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
---`terminal.keys` keep their action. A side session is not restarted, so it gets only `q`.
---Terminal-mode entered any other way (from Insert mode
---in another window, a mouse click, a plugin) is left again at once: Neovim would delete
---the terminal on the next key and leave an empty buffer in the window. Entering the
---terminal's window counts as seeing it (see duet.terminal.open()).
---@param self duet.Session
---@param group integer the terminal's autocmd group
---@return duet.ExitKeys keys the keys duet mapped
local function keep_exited(self, group)
  local taken = user_keys()
  local keys = {}
  local function map(lhs, fn, desc)
    if taken[vim.keycode(lhs)] then
      return false
    end
    vim.keymap.set("n", lhs, fn, { buffer = self.buf, desc = desc })
    return true
  end
  for _, lhs in ipairs(self.side and {} or { "i", "a", "I", "A" }) do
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
    group = group,
    buffer = self.buf,
    desc = "duet: the exited agent terminal has been seen",
    callback = function()
      self.exit_seen = true
    end,
  })
  vim.api.nvim_create_autocmd("TermEnter", {
    group = group,
    buffer = self.buf,
    desc = "duet: keep the exited agent terminal",
    callback = function()
      vim.cmd.stopinsert()
    end,
  })
  return keys
end

---Keep an exited session's terminal, with its output.
---@param self duet.Session
---@param group integer the terminal's autocmd group
---@return duet.ExitKeys keys the keys duet mapped in it
local function keep_terminal(self, group)
  -- Only the current tab counts: a terminal left open in another tab has not been seen.
  self.exit_seen = self:is_in_view()
  local keys = keep_exited(self, group)
  -- In terminal mode, the next key would close the exited terminal and its output.
  if vim.api.nvim_get_current_buf() == self.buf and vim.api.nvim_get_mode().mode == "t" then
    vim.cmd.stopinsert()
  end
  return keys
end

---What duet.terminal gives handle(): what only the terminal module can do.
---@class duet.terminal.ExitHost
---@field group integer the terminal's autocmd group
---@field close fun(session: duet.Session): boolean close the exited terminal (its windows, then its
---  buffer); false if the buffer could not be wiped (e.g. E11)

---Handle the exit of a session's agent that duet did not let go of: close its terminal or keep
---it, as `terminal.close_on_exit` says, then report a non-zero exit. From the command-line window,
---where windows can't be closed, a terminal to close is closed once no command-line window is
---open (see duet.terminal.windows' when_cmdwin_closed()).
---@param self duet.Session the session, with its exit recorded (`exit_code`, no `job`)
---@param code integer
---@param host duet.terminal.ExitHost
function M.handle(self, code, host)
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
    local hint = keys and M.exit_hint(keys, self:state() == "exited", self.side ~= nil) or nil
    require("duet.util").notify(M.exit_message(self:label(), code, lines, hint), vim.log.levels.ERROR)
  end

  -- Close or keep the terminal, then report what happened.
  local function finish()
    if close and host.close(self) then
      report(nil)
      return
    end
    report(keep_terminal(self, host.group))
  end

  if not valid then
    report(nil)
  elseif close then
    -- Windows can't be closed from the command-line window (E11): close once none is open.
    require("duet.terminal.windows").when_cmdwin_closed(host.group, "duet: close the exited agent terminal", function()
      if self:state() ~= "released" and vim.api.nvim_buf_is_valid(self.buf) then
        finish()
      end
    end)
  else
    finish()
  end
end

return M
