---@brief Open a location in the best code window: the window choice, start screens, splits
--- from a terminal, and putting the layout back when the file does not open. Used by
--- |duet-links| and meant for tools that open files for the agent. See |duet.open.open()|.

local M = {}

---Make the split `candidate` names, with a new empty buffer as `:vnew` has, without
---entering it or the window it is split from: entering a terminal could start Insert mode
---(`auto_insert`), and the previous window stays the one the request came from. attempt()
---then enters the split. It is the window nvim_open_win() gives, whatever window its
---autocommands enter or open.
---@param candidate duet.open.Candidate
---@return integer|nil win
---@return integer|string|nil buf_or_err the split's empty buffer; when `win` is nil, why
---the split failed (e.g. no room); the rollback removes what it added
local function make_split(candidate)
  local ok, buf = pcall(vim.api.nvim_create_buf, true, false)
  if not ok then
    return nil, buf
  end
  local win
  ok, win = pcall(vim.api.nvim_open_win, buf, false, { split = candidate.side, win = candidate.win })
  if not ok then
    return nil, win
  end
  return win, buf
end

---Open `abs` in the window `candidate` names, which is then current.
---@param candidate duet.open.Candidate
---@param abs string normalized absolute path
---@param jump boolean add a jump even when the window already shows the file
---@return integer|nil win
---@return duet.open.Outcome|"failed" outcome "failed": the split or entering the window
---failed
---@return string|nil err
---@return duet.open.RollbackOpts undo what the rollback needs to know of the attempt
local function attempt(candidate, abs, jump)
  local win, err = candidate.win, nil
  -- The window to put back: not a split, which the rollback closes.
  local undo = { win = candidate.kind ~= "split" and candidate.win or nil }
  if candidate.kind == "split" then
    local last_buf = vim.fn.bufnr("$")
    local wins_before = {}
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      wins_before[w] = true
    end
    local split, made = make_split(candidate)
    if not split then
      ---@cast made string -- make_split() gives why when it gives no window
      undo.split_failed, undo.last_buf, undo.wins_before = true, last_buf, wins_before
      return nil, "failed", made, undo
    end
    win = split
    -- A failed `:edit` may have named it, and a failed enter may not show it. An
    -- autocommand may have put another buffer in the split: its own empty one goes too.
    undo.split, undo.made = win, { vim.api.nvim_win_get_buf(win), made }
  end
  -- Entering it runs autocommands (WinLeave of the window the request came from, when the
  -- split was made without entering the terminal), which may fail: the layout goes back.
  local entered, enter_err = pcall(vim.api.nvim_set_current_win, win)
  if not entered then
    return nil, "failed", enter_err, undo
  end
  -- They may also have entered another window (e.g. `wincmd p` in WinEnter), where
  -- `:edit` and the cursor would go: it is entered once more (a `once` autocommand is
  -- done), else this window is left as it was and the next one is tried.
  if vim.api.nvim_get_current_win() ~= win then
    entered, enter_err = pcall(vim.api.nvim_set_current_win, win)
    if not entered then
      return nil, "failed", enter_err, undo
    end
    if vim.api.nvim_get_current_win() ~= win then
      return nil, "kept", "an autocommand left the window", undo
    end
  end
  if require("duet.open.facts").names_file(vim.api.nvim_win_get_buf(win), abs) then
    if jump then
      vim.cmd("normal! m'")
    end
    return win, "opened", nil, undo
  end
  local outcome
  outcome, err = require("duet.open.edit").edit(win, abs)
  if outcome == "opened" then
    return win, outcome, nil, undo
  end
  -- A code window where `:edit` failed after leaving its buffer keeps what it shows: a
  -- buffer for the file, or its own empty one renamed, as without duet.
  if outcome == "left" and (candidate.kind == "code" or candidate.kind == "shows") then
    undo.win, undo.left = nil, win
  end
  return nil, outcome, err, undo
end

---Whether the code window `candidate` names still does as plan.code_windows() found it,
---with the options as they are now: in the tab, and showing the file or with a buffer
---`:edit` may leave.
---@param candidate duet.open.Candidate
---@param target duet.open.Target
---@return boolean
local function usable(candidate, target)
  local win = candidate.win
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_tabpage(win) ~= vim.api.nvim_get_current_tabpage() then
    return false
  end
  local facts = require("duet.open.facts")
  return require("duet.open.plan").accepts(facts.window(win), target, (facts.options()))
end

---Open `abs` in the first window plan.code_windows() gives where it opens, else in the
---one plan.fallback() gives, which is then current. The terminal of `from`, when it
---floats in the tab, is hidden first, and shown again when the file does not open. After
---each failed attempt the tab is put back as it was (see duet.open.txn); a code window
---where `:edit` failed after leaving its buffer keeps what it shows, as without duet.
---Only a code window where `:edit` failed without leaving its buffer (e.g.
---'autowriteall' could not write it) lets the next candidate be tried: a failure after
---`:edit` left the buffer is the file's, and an interrupt or an answer to the swap file's
---ATTENTION prompt is the user's, not to be asked again. A window an autocommand closed
---during `:edit` ends the open too: the next one could be closed the same way.
---@param abs string normalized absolute path
---@param jump boolean add a jump even when the window already shows the file
---@param from? duet.Session the terminal the request comes from
---@return integer|nil win
---@return string|nil err the last attempt's
---@return boolean failed whether the editor was put back after a failure (or the
---terminal could not be hidden)
local function open_in_window(abs, jump, from)
  local facts = require("duet.open.facts")
  local plan = require("duet.open.plan")
  local before = vim.api.nvim_get_current_win()
  local snap = facts.snapshot(from)
  local hidden, float_config, duet_float
  -- When the floating terminal was current: the previous window before it was hidden.
  local entered_from
  ---A snapshot as util.code_window() (get_context) saw the tab while the floating terminal
  ---was current: see duet.open.Snapshot's `entered`.
  ---@param session? duet.Session
  ---@return duet.open.Snapshot
  local function snapshot(session)
    local s = facts.snapshot(session)
    if entered_from then
      s.entered, s.previous = true, entered_from.previous
    end
    return s
  end
  if plan.hides(snap) then
    ---@cast from -? -- the snapshot has a terminal window only for `from`
    -- Shown in a split too: Session:show() would not bring the float back after a failure,
    -- and the split the file may open in goes on the other side of the terminal's split.
    if from:window() ~= snap.from_win then
      float_config = vim.api.nvim_win_get_config(snap.from_win)
      duet_float = require("duet.terminal").layout_of(snap.from_win) == "float"
    end
    -- Closing the float, when it is current, enters a window: its previous one, else the
    -- tab's first. The user did not choose it, so it does not become the last code window,
    -- and the plan is made as util.code_window() (get_context) saw the tab before.
    local util = require("duet.util")
    local history = before == snap.from_win and util.save_code_windows()
    -- The float, which may not be the session's first window: it is shown in a split too.
    local ok, err = from:hide(snap.from_win)
    if history then
      util.restore_code_windows(history)
      entered_from = { previous = snap.previous }
    end
    if not ok then
      -- Closing the float may have entered another window before it failed.
      if vim.api.nvim_win_is_valid(before) then
        pcall(vim.api.nvim_set_current_win, before)
      end
      return nil, err, true
    end
    hidden = from
    -- Without `from` unless it is still shown: its window is gone, and the split is made
    -- from the current one.
    snap = snapshot(float_config and from or nil)
  end
  local tx = require("duet.open.txn").begin(abs)
  local target = facts.target(abs)
  local err
  local fallback = true
  for _, candidate in ipairs(plan.code_windows(snap, target)) do
    -- Planned before the first attempt, whose autocommands may have closed or changed the
    -- window since: then it is skipped.
    if usable(candidate, target) then
      local win, outcome, undo
      win, outcome, err, undo = attempt(candidate, abs, jump)
      if win then
        return win, nil, tx.rolled_back
      end
      tx:rollback(undo)
      if outcome ~= "kept" then
        fallback = false
        break
      end
    end
  end
  if fallback then
    -- Planned now, from the windows as the failed attempts left them (their autocommands
    -- may have closed a start screen, or the window to split).
    local candidate = plan.fallback(tx.rolled_back and snapshot((not hidden or float_config) and from or nil) or snap)
    local win, undo
    win, _, err, undo = attempt(candidate, abs, jump)
    if win then
      return win, nil, tx.rolled_back
    end
    tx:rollback(undo)
  end
  if hidden then
    -- Entering the window runs autocommands, which may fail too: open() still returns
    -- its error rather than raising one. The window the request came from, unless it was
    -- the floating terminal, now closed.
    local win
    if float_config and hidden:is_visible() then
      -- The float as it was: duet's own layout only for one duet opened.
      local ok, float = pcall(vim.api.nvim_open_win, hidden.buf, false, float_config)
      if ok then
        if duet_float then
          require("duet.terminal.layout").adopt(float)
        end
        win = float
      else
        require("duet.log").warn("open: cannot show the floating terminal again: %s", float)
      end
    else
      win = hidden:show()
    end
    if vim.api.nvim_win_is_valid(before) then
      pcall(vim.api.nvim_set_current_win, before)
    elseif win then
      pcall(vim.api.nvim_set_current_win, win)
    end
  end
  return nil, err, true
end

---@param value integer
---@param low integer
---@param high integer
---@return integer
local function clamp(value, low, high)
  return math.max(low, math.min(value, high))
end

---@class duet.Location
---@field path string the file or directory: absolute, `~`, or relative to `root`. An
---absolute or `~` path is not checked: one to a missing file opens a new buffer, as with
---`:edit`
---@field line? integer 1-based; clamped to the buffer
---@field end_line? integer last line of a range, for the caller: open() does not use it,
---the cursor goes to `line`
---@field col? integer 1-based byte column
---@field from? duet.Session the agent terminal the request comes from
---@field root? string where a relative path is resolved from (then from the git root
---that contains it); default: the root of `from`, else of the current tab's working
---directory

---The directory a relative path in `loc` is resolved from.
---@param loc duet.Location
---@return string
local function root_of(loc)
  if loc.root then
    return loc.root
  end
  if loc.from then
    return loc.from.root
  end
  return require("duet.terminal").root(vim.fn.getcwd(-1, 0))
end

---Open a location in a code window (see |duet-links| for which one), put the cursor on
---its line and column and center the view. The window is focused. When `:edit` fails in
---a code window without leaving its buffer, the next window that would do is tried, for
---each such window in turn (not after an interrupt or Quit, e.g. Abort at the swap file's
---ATTENTION prompt, nor after an autocommand closed the window). The error is the last
---attempt's. Modes: after a failed attempt, whose layout was put back through a terminal
---that may have started Insert or Terminal mode (`auto_insert`), the file opens in Normal
---mode unless open() was called in Insert mode; when it does not open, Insert and Terminal
---mode are kept and any other mode ends in Normal mode. Never notifies.
---@param loc duet.Location
---@return integer|nil win the window that shows the file, or nil
---@return integer|string|nil buf_or_err its buffer; when `win` is nil, the error:
---`open: no path`, `open: no such file '…'` (for a relative path only) or
---`open: cannot open '…': …`
---@return string|nil reason when the file did not open: why, without the path (nil for
---a missing file)
function M.open(loc)
  local path = loc.path
  if path == nil or path == "" then
    return nil, "open: no path"
  end
  local abs
  if vim.startswith(path, "/") or path == "~" or vim.startswith(path, "~/") then
    -- As it is, like `:edit`: a caller such as duet.links has already resolved it.
    abs = vim.fs.normalize(path, { expand_env = false })
  else
    abs = require("duet.links.resolve").resolve(path, root_of(loc))
    if not abs then
      return nil, ("open: no such file '%s'"):format(path)
    end
  end
  local mode = vim.api.nvim_get_mode().mode:sub(1, 1)
  local win, open_err, failed = open_in_window(abs, loc.line ~= nil, loc.from)
  -- The layout put back after a failed attempt went through the terminal, where
  -- `auto_insert` started Insert or Terminal mode. The file opens in the mode open() was
  -- called in; when it does not, the editor is left in that mode too.
  if failed and mode ~= "i" and (win or mode ~= "t") then
    vim.cmd.stopinsert()
  end
  if not win then
    -- One line for the user and the agent: an error an autocommand raised carries a stack
    -- traceback, kept in the log.
    local util = require("duet.util")
    return nil, util.error_line(("open: cannot open '%s'"):format(path), open_err), util.error_message(open_err)
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if not loc.line or vim.fn.isdirectory(abs) == 1 then
    return win, buf
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local first = clamp(loc.line, 1, count)
  local text = vim.api.nvim_buf_get_lines(buf, first - 1, first, false)[1] or ""
  if loc.col then
    vim.api.nvim_win_set_cursor(win, { first, clamp(loc.col - 1, 0, math.max(#text - 1, 0)) })
    vim.cmd("normal! zvzz")
  else
    vim.api.nvim_win_set_cursor(win, { first, 0 })
    vim.cmd("normal! zv^zz")
  end
  return win, buf
end

return M
