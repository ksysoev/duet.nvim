---@brief Open a location in the best code window: the window choice, start screens, splits
--- from a terminal, and putting the layout back when the file does not open. Used by
--- |duet-links| and meant for tools that open files for the agent. See |duet.open.open()|.

local M = {}

-- Splits a new code window opens with, by the layout of the terminal it opens from: the
-- file goes on the other side.
local SPLIT_FROM = { right = "leftabove vnew", left = "rightbelow vnew", bottom = "leftabove new" }

---@class duet.open.Undo what target_window() changed, for when the file does not open
---@field win integer the window that was current
---@field created? integer the split it opened
---@field split_from? integer where to go before closing the split: when the split failed,
---the window it split (the one `win` was, the code window behind a floating terminal it
---hid, or the terminal's window); for a split made from a window that was not current,
---`win`
---@field hidden? duet.Session the floating terminal it hid
---@field buf? integer the empty buffer the split opened with; a failed `:edit` may
---have named it, and a failed split may not show it
---@field replaced? duet.open.Replaced the start screen the file was to replace

---@class duet.open.Replaced
---@field win integer its window
---@field buf integer its buffer, which is often wiped when the window leaves it
---@field bufs table<integer, true> the buffers that existed before, so the one a failed
---`:edit` created can be told apart

---Whether a file may be opened in `win` in place of what it shows: a start screen (a
---filetype in `links.replace_filetypes`) that is not modified, in a window that is not
---floating, not a terminal and does not fix its buffer.
---@param win integer
---@param filetypes string[]
---@return boolean
local function is_replaceable(win, filetypes)
  if win == 0 or not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  return not require("duet.util").is_float(win)
    and require("duet.terminal").session_of(buf) == nil
    and vim.bo[buf].buftype ~= "terminal"
    and not vim.wo[win].winfixbuf
    and not vim.bo[buf].modified
    and vim.tbl_contains(filetypes, vim.bo[buf].filetype)
end

---A start screen window in the tab to open a file in: the current window when it is
---one, else the previous window, else the widest (then the tallest). See
---is_replaceable().
---@return integer|nil win
local function replaceable_window()
  local filetypes = require("duet.config").get().links.replace_filetypes
  if #filetypes == 0 then
    return nil
  end
  local candidates = { vim.api.nvim_get_current_win() }
  local prev = vim.fn.winnr("#")
  if prev ~= 0 then
    table.insert(candidates, vim.fn.win_getid(prev))
  end
  for _, win in ipairs(candidates) do
    if is_replaceable(win, filetypes) then
      return win
    end
  end
  local best, best_size
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_replaceable(win, filetypes) then
      local size = { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win) }
      if not best or size[1] > best_size[1] or (size[1] == best_size[1] and size[2] > best_size[2]) then
        best, best_size = win, size
      end
    end
  end
  return best
end

---Whether `buf` is for the file `abs`, under this name or another one for the same file
---(a symlink, a hard link, or `/var` for `/private/var` on macOS). Like `:edit`, which
---finds a file's buffer by file id, it compares device and inode.
---@param buf integer
---@param abs string normalized absolute path
---@return boolean
local function names_file(buf, abs)
  -- Any 'buftype': `:edit` reuses a buffer by its name whatever kind it is. A URI name
  -- (`duet://…`, `oil://…`) is not a path, so it never names `abs`.
  local name = vim.api.nvim_buf_get_name(buf)
  local path = require("duet.util").path_of_name(name)
  if path == nil then
    return false
  end
  if path == abs then
    return true
  end
  local stat = vim.uv.fs_stat(name)
  local other = stat and vim.uv.fs_stat(abs)
  return other ~= nil and stat.dev == other.dev and stat.ino == other.ino
end

---Whether `win` shows the file `abs` (see names_file()).
---@param win integer
---@param abs string normalized absolute path
---@return boolean
local function shows(win, abs)
  return names_file(vim.api.nvim_win_get_buf(win), abs)
end

---Whether `:edit` may leave the buffer `win` shows, by the rules Neovim's `:edit` uses
---(buf_hide() in do_exedit(), then check_changed() in do_ecmd(), which autowrites only
---for 'autowriteall'; open() uses no `:hide` or `:confirm`): it is not
---modified, it is shown in another window too, or 'bufhidden' (else 'hidden') lets it
---be hidden, or 'autowriteall' can write it. Otherwise `:edit` fails with E37 (or asks,
---with 'confirm'). For a code window only: Neovim never counts a buffer it can't write
---(e.g. 'buftype' "nofile") as changed, and util.is_code() keeps those out. A write
---'autowriteall' tries can still fail on disk; open() then tries another window.
---@param win integer
---@return boolean
local function can_leave(win)
  local buf = vim.api.nvim_win_get_buf(win)
  if not vim.bo[buf].modified or #vim.fn.win_findbuf(buf) > 1 then
    return true
  end
  local bufhidden = vim.bo[buf].bufhidden
  if bufhidden == "hide" then
    return true
  end
  if bufhidden == "" and vim.o.hidden then
    return true
  end
  -- 'autowrite' alone does not apply to `:edit`. Neovim never autowrites a read-only or
  -- unnamed buffer, or with 'nowrite'.
  return vim.o.autowriteall and vim.o.write and not vim.bo[buf].readonly and vim.api.nvim_buf_get_name(buf) ~= ""
end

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

---The window a split is made from when the current one floats: the previous window if
---it is in the tab and does not float, else the tab's first window that does not.
---@return integer
local function split_window()
  local util = require("duet.util")
  local nr = vim.fn.winnr("#")
  local prev = nr ~= 0 and vim.fn.win_getid(nr) or 0
  if prev ~= 0 and not util.is_float(prev) then
    return prev
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not util.is_float(win) then
      return win
    end
  end
  return vim.api.nvim_get_current_win()
end

---The window to open `abs` in: a code window in the tab, else a start screen window,
---else a new split. A code window is skipped unless it already shows the file when
---`:edit` would fail there: it sets 'winfixbuf', or its buffer can't be left (see
---can_leave()). The terminal of `from`, when it floats in the tab, is hidden first, so
---the file is not opened under it; a split goes on the other side of `from`'s terminal
---(of the current window without `from`).
---@param abs string normalized absolute path
---@param exclude? table<integer, true> code windows not to use, e.g. ones `:edit` just
---failed in
---@param from? duet.Session the terminal the request comes from
---@return integer|nil win
---@return duet.open.Undo undo
---@return string|nil err the floating terminal could not be hidden, or the split failed
---(e.g. in an autocommand), which `undo` then closes
local function target_window(abs, exclude, from)
  local util = require("duet.util")
  local cur = vim.api.nvim_get_current_win()
  local undo = { win = cur }
  local terminal = require("duet.terminal")
  -- The window of `from` in the tab: the current one when it shows the terminal (which
  -- may be shown in two windows), else any.
  local term_win
  if from then
    term_win = vim.api.nvim_win_get_buf(cur) == from.buf and cur or from:window()
  end
  if term_win and util.is_float(term_win) then
    local ok, err = from:hide()
    if not ok then
      return nil, undo, err
    end
    undo.hidden = from
    cur = vim.api.nvim_get_current_win()
    term_win = nil
  end
  local win, found = util.code_window(function(w)
    if exclude and exclude[w] then
      return false
    end
    return shows(w, abs) or (not vim.wo[w].winfixbuf and can_leave(w))
  end)
  if found then
    return win, undo
  end
  local start_screen = replaceable_window()
  if start_screen then
    local bufs = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      bufs[b] = true
    end
    undo.replaced = { win = start_screen, buf = vim.api.nvim_win_get_buf(start_screen), bufs = bufs }
    return start_screen, undo
  end
  local wins, bufs = {}, {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    wins[w] = true
  end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    bufs[b] = true
  end
  -- The split is made from the terminal's window, else the current one; not from a float
  -- (e.g. a picker), where Neovim would put it anywhere.
  local split_win = term_win or cur
  if util.is_float(split_win) then
    split_win = split_window()
  end
  local split_cmd = SPLIT_FROM[terminal.layout_of(split_win)] or "leftabove vnew"
  local ok, split_err
  if split_win == vim.api.nvim_get_current_win() then
    ok, split_err = pcall(vim.cmd, split_cmd)
    if ok then
      undo.created = vim.api.nvim_get_current_win()
      undo.buf = vim.api.nvim_get_current_buf()
      return undo.created, undo
    end
  else
    -- In another window without entering it: entering a terminal could start Insert mode
    -- (`auto_insert`), and the previous window stays the one the request came from.
    -- open_in_window() then enters the split; `undo.win` is where a failure goes back to.
    local created
    ok, split_err = pcall(vim.api.nvim_win_call, split_win, function()
      vim.cmd(split_cmd)
      created = vim.api.nvim_get_current_win()
    end)
    if ok and created and created ~= split_win and vim.api.nvim_win_is_valid(created) then
      undo.created = created
      undo.buf = vim.api.nvim_win_get_buf(created)
      -- Where restore_layout() goes before closing the split, so that it does not go
      -- through the terminal (BufEnter starts Insert mode with `auto_insert`).
      undo.split_from = undo.win
      return created, undo
    end
    if ok then
      split_err = "the split was not made"
    end
  end
  -- An autocommand failed: the split may be left unentered (WinLeave), or still showing
  -- the buffer it was split from (BufLeave) while its empty one is not shown. Both are
  -- found by what the command added, for restore_layout() to remove.
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not wins[w] then
      undo.created = w
    end
  end
  undo.split_from = split_win
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if not bufs[b] and is_blank(b) then
      undo.buf = b
    end
  end
  return nil, undo, split_err
end

---Put the layout back as it was before target_window().
---@param undo duet.open.Undo
local function restore_layout(undo)
  if undo.created and vim.api.nvim_win_is_valid(undo.created) then
    -- Not closed while current: Neovim would enter another window, and a failing
    -- BufLeave or WinLeave would stop it. The window it was split from may show the same
    -- buffer, so going back there first may run no autocommand.
    local from = undo.split_from
    if vim.api.nvim_get_current_win() == undo.created and from and vim.api.nvim_win_is_valid(from) then
      pcall(vim.api.nvim_set_current_win, from)
    end
    pcall(vim.api.nvim_win_close, undo.created, true)
  end
  local buf = undo.buf
  if buf and vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  local replaced = undo.replaced
  if replaced and vim.api.nvim_win_is_valid(replaced.win) then
    local shown = vim.api.nvim_win_get_buf(replaced.win)
    if shown ~= replaced.buf then
      -- The start screen comes back if it is still loaded. Most are wiped when left:
      -- the window then gets an empty buffer, as after the start screen's own `:enew`.
      if vim.api.nvim_buf_is_loaded(replaced.buf) then
        pcall(vim.api.nvim_win_set_buf, replaced.win, replaced.buf)
      else
        pcall(vim.api.nvim_win_call, replaced.win, vim.cmd.enew)
      end
      -- The buffer the failed `:edit` created goes; one the user had already stays.
      if
        not replaced.bufs[shown]
        and vim.api.nvim_buf_is_valid(shown)
        and not vim.bo[shown].modified
        and #vim.fn.win_findbuf(shown) == 0
      then
        pcall(vim.api.nvim_buf_delete, shown, { force = true })
      end
    end
  end
  -- Entering the window runs autocommands, which may fail too: open() still returns its
  -- error rather than raising one.
  if undo.hidden then
    -- The window the request came from, unless it was the floating terminal, now closed.
    local win = undo.hidden:show()
    if vim.api.nvim_win_is_valid(undo.win) then
      pcall(vim.api.nvim_set_current_win, undo.win)
    elseif win then
      pcall(vim.api.nvim_set_current_win, win)
    end
  elseif vim.api.nvim_win_is_valid(undo.win) then
    pcall(vim.api.nvim_set_current_win, undo.win)
  end
end

---Whether there is a buffer for the file `abs` (see names_file()), and none is loaded.
---@param abs string normalized absolute path
---@return boolean
local function not_loaded(abs)
  local found = false
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if names_file(b, abs) then
      if vim.api.nvim_buf_is_loaded(b) then
        return false
      end
      found = true
    end
  end
  return found
end

---Open `abs` in the window target_window() picks, which is then current. When `:edit`
---fails, or does not open the file (Quit at the swap file's ATTENTION prompt), the
---layout is put back as it was. A window the file is not shown in also keeps its
---context mark and alternate file, and the buffer `:edit` left for the file goes.
---@param abs string normalized absolute path
---@param jump boolean add a jump even when the window already shows the file
---@param exclude? table<integer, true> code windows not to use (see target_window())
---@param from? duet.Session the terminal the request comes from (see target_window())
---@return integer|nil win
---@return string|nil err
---@return integer|nil left_out the code window `:edit` failed in without leaving its
---buffer (e.g. 'autowriteall' could not write it), where another window may do; not
---for an interrupt or Quit
local function open_in_window(abs, jump, exclude, from)
  local win, undo, target_err = target_window(abs, exclude, from)
  if not win then
    restore_layout(undo)
    return nil, target_err
  end
  -- Entering it runs autocommands (WinLeave of the window the request came from, when the
  -- split was made without entering the terminal), which may fail: the layout goes back.
  local entered, enter_err = pcall(vim.api.nvim_set_current_win, win)
  if not entered then
    restore_layout(undo)
    return nil, enter_err
  end
  if shows(win, abs) then
    if jump then
      vim.cmd("normal! m'")
    end
    return win
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local name = vim.api.nvim_buf_get_name(buf)
  local bufs = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    bufs[b] = true
  end
  local context = vim.fn.getpos("''")
  -- 'confirm' would ask to save when 'autowriteall' can't write the buffer: without it
  -- `:edit` fails with E37 and another window is tried (see |duet-links|). No OptionSet.
  local confirm = vim.o.confirm and vim.o.autowriteall and vim.bo[buf].modified
  if confirm then
    vim.cmd("noautocmd set noconfirm")
  end
  -- Whether the swap file's ATTENTION prompt came up: only then may the file be left
  -- unloaded by the user's answer. v:swapchoice is left alone.
  local swapped = false
  local group = vim.api.nvim_create_augroup("duet.open.edit", { clear = true })
  vim.api.nvim_create_autocmd("SwapExists", {
    group = group,
    callback = function()
      swapped = true
    end,
  })
  -- The jump from where the window was, added once `:edit` leaves its buffer: past the
  -- checks that fail without leaving it (e.g. the 'autowriteall' write), where `:edit`
  -- would add it (see `keepjumps` below) and no API takes one entry out again. Not
  -- `once`: another window may leave the buffer first, in an autocommand.
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = buf,
    callback = function()
      if vim.api.nvim_get_current_win() == win then
        vim.cmd("normal! m'")
      end
    end,
  })
  -- `keepalt`: a failed `:edit` leaves the alternate file as it was. `keepjumps`: and the
  -- jumplist, unless it left the buffer.
  local ok, edit_err =
    pcall(vim.cmd.edit, { args = { vim.fn.fnameescape(abs) }, mods = { keepalt = true, keepjumps = true } })
  vim.api.nvim_del_augroup_by_id(group)
  -- Unless an autocommand set it meanwhile.
  if confirm and not vim.o.confirm then
    vim.cmd("noautocmd set confirm")
  end
  local shown = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) or nil
  local kept = shown == buf and vim.api.nvim_buf_get_name(buf) == name
  -- Whether the file is not shown in the window: it kept its buffer, or Quit or Abort at
  -- the swap file's ATTENTION prompt left the file's buffer unloaded, and the window a new
  -- empty one when `:edit` had reused its own (an empty one, renamed). Not for a
  -- directory, whose buffer a file explorer may delete.
  local not_shown = kept
    or (
      swapped
      and not (shown and vim.api.nvim_buf_is_loaded(shown) and names_file(shown, abs))
      and vim.fn.isdirectory(abs) == 0
      and not_loaded(abs)
    )
  -- When the window did leave its buffer for the file, that one is the alternate file, as
  -- `:edit` sets it (setreg() does not list it).
  if not not_shown and shown ~= buf and vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_win_call(win, function()
      vim.fn.setreg("#", buf)
    end)
  end
  if ok and not not_shown then
    return win
  end
  if ok then
    -- Quit chosen for the swap file's ATTENTION prompt by a SwapExists autocommand
    -- (v:swapchoice). Typed at the prompt, it makes `:edit` fail with E325.
    edit_err = ":edit did not open it"
  end
  if not_shown then
    -- `:edit` may have made a buffer for the file before it failed, or renamed the
    -- window's own: an unlisted one, or one it left unloaded (Quit or Abort at the swap
    -- file's ATTENTION prompt). It goes, so the next attempt, and what it leaves when it
    -- fails, is as this one would have been.
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if
        (not bufs[b] or b == buf)
        and names_file(b, abs)
        and (not vim.bo[b].buflisted or not vim.api.nvim_buf_is_loaded(b))
        and not vim.bo[b].modified
        and #vim.fn.win_findbuf(b) == 0
      then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    -- The window's previous context mark is put back too: the file was never shown there.
    if shown then
      vim.api.nvim_win_call(win, function()
        vim.fn.setpos("''", context)
      end)
    end
  end
  restore_layout(undo)
  if
    not_shown
    and shown
    and not bufs[shown]
    and vim.api.nvim_buf_is_valid(shown)
    and vim.api.nvim_buf_get_name(shown) == ""
    and not vim.bo[shown].modified
    and #vim.fn.win_findbuf(shown) == 0
  then
    -- The empty buffer Quit or Abort left in place of the one `:edit` reused.
    pcall(vim.api.nvim_buf_delete, shown, { force = true })
  end
  -- A failure after `:edit` left the buffer (e.g. in BufReadCmd) is the file's: the
  -- window then shows a buffer for it, or its own empty one renamed, and another window
  -- would only show that. An interrupt (CTRL-C, or Abort at the swap file's ATTENTION
  -- prompt), or any answer to that prompt (Quit fails with E325), is the user's, not to
  -- be asked again.
  local in_code = undo.created == nil and undo.replaced == nil
  if ok or swapped or not (in_code and kept) or tostring(edit_err):find("Keyboard interrupt", 1, true) then
    return nil, edit_err
  end
  return nil, edit_err, win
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
---a code window without leaving its buffer, the file is opened again in the next window
---that would do, with that one left out, for each such window in turn (not after an
---interrupt or Quit, e.g. Abort at the swap file's ATTENTION prompt). The error is the
---last attempt's. Modes: after a failed attempt, whose layout was put back through a
---terminal that may have started Insert or Terminal mode (`auto_insert`), the file opens
---in Normal mode unless open() was called in Insert mode; when it does not open, Insert
---and Terminal mode are kept and any other mode ends in Normal mode. Never notifies.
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
    abs = vim.fs.normalize(path)
  else
    abs = require("duet.links.resolve").resolve(path, root_of(loc))
    if not abs then
      return nil, ("open: no such file '%s'"):format(path)
    end
  end
  local from = loc.from
  local mode = vim.api.nvim_get_mode().mode:sub(1, 1)
  local excluded = {}
  local win, open_err, left_out = open_in_window(abs, loc.line ~= nil, excluded, from)
  local failed = not win
  -- In the next window that would do, until one opens it or none is left out: each is a
  -- code window not excluded yet. The error is the last attempt's.
  while not win and left_out do
    excluded[left_out] = true
    win, open_err, left_out = open_in_window(abs, loc.line ~= nil, excluded, from)
  end
  -- The layout put back after a failed attempt went through the terminal, where
  -- `auto_insert` started Insert or Terminal mode. The file opens in the mode open() was
  -- called in; when it does not, the editor is left in that mode too.
  if failed and mode ~= "i" and (win or mode ~= "t") then
    vim.cmd.stopinsert()
  end
  if not win then
    local reason = tostring(open_err)
    return nil, ("open: cannot open '%s': %s"):format(path, reason), reason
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
