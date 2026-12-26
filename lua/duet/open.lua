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

---Make the file opened in `win` over a document come from the code the document hid, as if
---that had been in the window: a jump at its saved cursor (CTRL-O) and the alternate file
---(CTRL-^). When the file is that code, it gets its cursor back. Only once the file is open,
---so that a failed open has nothing of it to undo.
---@param win integer
---@param hidden duet.show.Hidden what the document hid, from before the open
---@param jump boolean add a jump when the file opened is the hidden one
local function come_from_hidden(win, hidden, jump)
  -- An autocommand of the open may have taken it away.
  if not vim.api.nvim_buf_is_valid(hidden.buf) or not vim.api.nvim_buf_is_loaded(hidden.buf) then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  -- In the window: an autocommand of the open may have entered another one.
  vim.api.nvim_win_call(win, function()
    if buf == hidden.buf then
      pcall(vim.api.nvim_win_set_cursor, win, hidden.cursor)
      if jump then
        vim.cmd("normal! m'")
      end
      return
    end
    -- Only the buffer a window shows can be a jump of it: the hidden one is shown for a moment,
    -- with no autocommand and no redraw. Both stay loaded, with their undo history, whatever
    -- 'bufhidden' and 'hidden' are.
    local view = vim.fn.winsaveview()
    local bufhidden, hidden_bufhidden = vim.bo[buf].bufhidden, vim.bo[hidden.buf].bufhidden
    vim.cmd("noautocmd setlocal bufhidden=hide")
    local ok, err = pcall(function()
      vim.cmd(("noautocmd keepjumps keepalt buffer %d"):format(hidden.buf))
      vim.cmd("noautocmd setlocal bufhidden=hide")
      vim.api.nvim_win_set_cursor(win, hidden.cursor)
      vim.cmd("normal! m'")
    end)
    if vim.api.nvim_win_get_buf(win) ~= buf then
      vim.cmd(("noautocmd keepjumps keepalt buffer! %d"):format(buf))
      vim.fn.winrestview(view)
    end
    vim.cmd("noautocmd setlocal bufhidden=" .. bufhidden)
    vim.bo[hidden.buf].bufhidden = hidden_bufhidden
    if not ok then
      require("duet.log").warn("open: no jump from the file the document hid: %s", err)
    end
    vim.fn.setreg("#", hidden.buf)
  end)
end

---Open `abs` in the window `candidate` names, which is then current.
---@param candidate duet.open.Candidate
---@param abs string normalized absolute path
---@param jump boolean add a jump even when the window already shows the file
---@param before integer the window the request came from
---@return integer|nil win
---@return duet.open.Outcome|"failed" outcome "failed": the split or entering the window
---failed
---@return string|nil err
---@return duet.open.RollbackOpts undo what the rollback needs to know of the attempt
local function attempt(candidate, abs, jump, before)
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
  -- A document's window: from elsewhere, the file opens as if the code the document hides had
  -- been there; from inside it, the jump starts at the document.
  local show = package.loaded["duet.show"]
  local document, hidden
  if show and show.is_document_window(win) then
    document = win == before and "inside" or "outside"
    hidden = document == "outside" and require("duet.util").hidden_code() or nil
  end
  if require("duet.open.facts").names_file(vim.api.nvim_win_get_buf(win), abs) then
    if hidden then
      come_from_hidden(win, hidden, jump)
    elseif jump and document ~= "outside" then
      vim.cmd("normal! m'")
    end
    return win, "opened", nil, undo
  end
  local outcome
  outcome, err = require("duet.open.edit").edit(win, abs, document)
  if outcome == "opened" then
    if hidden then
      come_from_hidden(win, hidden, jump)
    end
    return win, outcome, nil, undo
  end
  -- A window where `:edit` failed after leaving its buffer ("left") shows its own again
  -- too: the file did not open, and the buffer it left for it goes (#282).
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

---Hide the floating terminals of the tab (plan.hides()), the top one first, each through
---its session (see Session:hide_restorable).
---@param wins integer[]
---@return { win: integer, restore: fun(): integer|nil, string|nil }[] hidden those hidden, in
---order; when one could not be, those before it
---@return string|nil err why one could not be hidden
local function hide_floats(wins)
  local terminal = require("duet.terminal")
  local hidden = {}
  for _, win in ipairs(wins) do
    -- Closing one may have closed another (an autocommand).
    local session = vim.api.nvim_win_is_valid(win) and terminal.session_of(vim.api.nvim_win_get_buf(win))
    if session then
      local restore, err = session:hide_restorable(win)
      if not restore then
        return hidden, err
      end
      table.insert(hidden, { win = win, restore = restore })
    end
  end
  return hidden
end

---Show the floating terminals hide_floats() hid again, the bottom one first so that the top
---one is on top again, and go back to `before`, or, when it was one of them, now closed, to
---that terminal's window shown again. Entering the window runs autocommands, which may fail
---too: open() still returns its error rather than raising one.
---@param hidden { win: integer, restore: fun(): integer|nil, string|nil }[]
---@param before integer the window that was current before open()
local function show_again(hidden, before)
  local back
  for i = #hidden, 1, -1 do
    local win = hidden[i].restore()
    if hidden[i].win == before then
      back = win
    end
  end
  if vim.api.nvim_win_is_valid(before) then
    pcall(vim.api.nvim_set_current_win, before)
  elseif back then
    pcall(vim.api.nvim_set_current_win, back)
  end
end

---Open `abs` in the first window plan.code_windows() gives where it opens, else in the
---one plan.fallback() gives, which is then current. With `from`, every duet terminal that
---floats in the tab is hidden first (see plan.hides()), that of `from` and the others (a
---side conversation's), and they are shown again when the file does not open. After
---each failed attempt the tab is put back as it was (see duet.open.txn), a window where
---`:edit` failed after leaving its buffer included. Only a code window where `:edit`
---failed without leaving its buffer (e.g. 'autowriteall' could not write it) lets the next candidate be tried: a failure after
---`:edit` left the buffer is the file's, and an interrupt or an answer to the swap file's
---ATTENTION prompt is the user's, not to be asked again. A window an autocommand closed
---during `:edit` ends the open too: the next one could be closed the same way.
---@param abs string normalized absolute path
---@param jump boolean add a jump even when the window already shows the file
---@param from? duet.Session the terminal the request comes from
---@return integer|nil win
---@return string|nil err the last attempt's
---@return boolean failed whether the editor was put back after a failure (or a
---terminal could not be hidden)
local function open_in_window(abs, jump, from)
  local facts = require("duet.open.facts")
  local plan = require("duet.open.plan")
  local before = vim.api.nvim_get_current_win()
  local snap = facts.snapshot(from)
  -- The floating terminals hidden, in the order they were (see hide_floats()).
  local hidden = {}
  -- When a floating terminal hidden was current: the previous window before it was hidden.
  local entered_from
  ---The session of the request when it is still shown in the tab (also in a split while
  ---its float was hidden), for the split the file may open in to go on the other side of
  ---its window; else nil: the split is made from the current window.
  ---@return duet.Session|nil
  local function shown_from()
    return from and from:window() and from or nil
  end
  ---A snapshot as util.code_window() (get_context) saw the tab while the floating terminal
  ---was current: see duet.open.Snapshot's `entered`.
  ---@return duet.open.Snapshot
  local function snapshot()
    local s = facts.snapshot(shown_from())
    if entered_from then
      s.entered, s.previous = true, entered_from.previous
    end
    return s
  end
  local floats = from and plan.hides(snap) or {}
  if #floats > 0 then
    -- Closing a float that is current enters a window: its previous one, else the tab's
    -- first. The user did not choose it, so it does not become the last code window, and
    -- the plan is made as util.code_window() (get_context) saw the tab before.
    local util = require("duet.util")
    local history = vim.tbl_contains(floats, before) and util.save_code_windows()
    local err
    hidden, err = hide_floats(floats)
    if history then
      util.restore_code_windows(history)
      entered_from = { previous = snap.previous }
    end
    if err then
      -- Closing a float may have entered another window before it failed.
      show_again(hidden, before)
      return nil, err, true
    end
    snap = snapshot()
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
      win, outcome, err, undo = attempt(candidate, abs, jump, before)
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
    local candidate = plan.fallback(tx.rolled_back and snapshot() or snap)
    local win, _, undo
    win, _, err, undo = attempt(candidate, abs, jump, before)
    if win then
      return win, nil, tx.rolled_back
    end
    tx:rollback(undo)
  end
  show_again(hidden, before)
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
---absolute or `~` path to a missing file opens a new buffer, as with `:edit`; a path that
---exists and is neither a regular file nor a directory (a FIFO, a device) is refused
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
  -- Before any window is touched: `:edit` of a FIFO blocks the editor until a writer
  -- closes it, and a device such as /dev/zero never ends the read (#615).
  local stat = vim.uv.fs_stat(abs)
  if stat and stat.type ~= "file" and stat.type ~= "directory" then
    local reason = "not a regular file"
    return nil, ("open: cannot open '%s': %s"):format(path, reason), reason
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
  -- A document window the file opened in (as in a start screen's) is a code window now.
  -- Before duet.show loads there are no documents.
  local show = package.loaded["duet.show"]
  if show then
    show.forget_window(win)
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
