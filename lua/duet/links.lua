---@brief File links in agent output: find `path:line` references in terminal text, resolve
--- them against the session's root and open them in a code window. See |duet-links|.
---
--- This module looks links up in buffers, opens, follows and jumps to them, and highlights
--- them. Parsing (`duet.links.parse`) and finding (`duet.links.find`, given a resolver and
--- a file check) are pure; resolving (`duet.links.resolve`) only touches the filesystem.
--- OSC 8 hyperlinks are tracked in `duet.links.osc8` and mouse clicks handled in
--- `duet.links.mouse`; their public functions are re-exported here, as the
--- same functions (bound when this module loads).

local find = require("duet.links.find")
local mouse = require("duet.links.mouse") -- mouse.lua does not require duet.links at load
-- Named so that the locals `osc8` and `resolve` in at() do not shadow them.
local osc8_links = require("duet.links.osc8")
local parse = require("duet.links.parse")
local resolving = require("duet.links.resolve")

local is_file = find.is_file
local osc8_at = osc8_links.link_at

local M = {}

M.parse_ref, M.parse = parse.parse_ref, parse.parse
M.resolve, M.resolver = resolving.resolve, resolving.resolver
M.find = find.find
M.cell_to_byte, M.attach_osc8 = osc8_links.cell_to_byte, osc8_links.attach_osc8
M.click_keys, M.counted_clicks, M.click, M.health = mouse.click_keys, mouse.counted_clicks, mouse.click, mouse.health

local FLASH_MS = 300
local NO_LINK = "links: no file link under the cursor"

local hl_ns = vim.api.nvim_create_namespace("duet.links")
local flash_ns = vim.api.nvim_create_namespace("duet.links.flash")

-- Buffers --------------------------------------------------------------------

---The root that paths in `buf` are relative to: its duet session's root, else the one a
---new session would get.
---@param buf integer
---@return string
function M.cwd(buf)
  local terminal = require("duet.terminal")
  local session = terminal.session_of(buf)
  return session and session.root or terminal.root()
end

---@param buf integer
---@param row integer 1-based
---@return string
local function get_line(buf, row)
  return vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
end

---Whether a (1-based row, 1-based byte col) position is on a link, or its wrapped tail.
---@param link duet.Link
---@param row integer
---@param col integer
---@return boolean
local function contains(link, row, col)
  local tail = link.tail
  return (link.row == row and link.s <= col and col <= link.e)
    or (tail ~= nil and tail.row == row and tail.s <= col and col <= tail.e)
end

---The width of the terminal in `buf`: Neovim sizes it to the widest window showing it.
---Nil for other buffers, whose lines do not wrap.
---@param buf integer
---@return integer|nil
local function term_width(buf)
  if vim.bo[buf].buftype ~= "terminal" then
    return nil
  end
  local width
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local cells = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
    width = math.max(width or 0, cells)
  end
  return width
end

---Links that resolve in rows `first` to `last` of `buf`, including those that wrap into
---the range from the row above or out of it into the row below.
---@param buf integer
---@param first integer
---@param last integer
---@param cwd string
---@return duet.Link[]
local function resolved_links(buf, first, last, cwd)
  local from = math.max(first - 1, 1)
  local to = math.min(last + 1, vim.api.nvim_buf_line_count(buf))
  local lines = vim.api.nvim_buf_get_lines(buf, from - 1, to, false)
  local links = M.find(lines, { first = from, width = term_width(buf), resolve = M.resolver(cwd) })
  return vim.tbl_filter(function(link)
    local tail = link.tail
    return (link.row >= first and link.row <= last) or (tail ~= nil and tail.row >= first and tail.row <= last)
  end, links)
end

---The link at a position in `win`, resolved. An OSC 8 hyperlink there comes first.
---@param win integer
---@param row integer 1-based buffer row
---@param col integer 1-based byte column
---@return duet.Link|nil link
---@return string|nil err a link that does not resolve, or no link at all
function M.at(win, row, col)
  local buf = vim.api.nvim_win_get_buf(win)
  local cwd = M.cwd(buf)
  local osc8 = osc8_at(buf, row, col, cwd)
  if osc8 then
    return osc8
  end
  for _, link in ipairs(resolved_links(buf, row, row, cwd)) do
    if contains(link, row, col) then
      return link
    end
  end
  -- Say why a reference under the cursor is not a link. Parsed as find() does, the text
  -- of a grep context line is not part of its reference.
  local resolve = M.resolver(cwd)
  local exists = function(path)
    local abs = resolve(path)
    return abs ~= nil and is_file(abs)
  end
  for _, link in ipairs(M.parse(get_line(buf, row), { exists = exists })) do
    if link.s <= col and col <= link.e then
      local _, err = resolve(link.path)
      return nil, err or NO_LINK
    end
  end
  return nil, NO_LINK
end

---The link under the cursor in `win`, resolved. An OSC 8 hyperlink there comes first.
---@param win? integer default: the current window
---@return duet.Link|nil link
---@return string|nil err a link that does not resolve, or no link at all
function M.at_cursor(win)
  win = win or vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(win)
  return M.at(win, cursor[1], cursor[2] + 1)
end

---The link under the mouse, from |getmousepos()| in a mapping for a click, resolved. Only
---text in a duet terminal counts.
---@return duet.Link|nil link
---@return integer|nil win the window clicked, when the click was on a duet terminal's text
function M.at_mouse()
  local pos = vim.fn.getmousepos()
  local win = pos.winid
  if win == 0 or pos.line == 0 or not vim.api.nvim_win_is_valid(win) then
    return nil, nil -- the command line, a status line or a separator
  end
  if pos.wincol <= vim.fn.getwininfo(win)[1].textoff then
    return nil, nil -- the number, sign or fold column, where `column` is 1
  end
  if require("duet.terminal").session_of(vim.api.nvim_win_get_buf(win)) == nil then
    return nil, nil
  end
  return (M.at(win, pos.line, pos.column)), win
end

---The first and last buffer rows shown in `win`.
---@param win integer
---@return integer first
---@return integer last
local function visible_rows(win)
  local rows = vim.api.nvim_win_call(win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$") }
  end)
  return rows[1], rows[2]
end

---Links in the lines `win` shows that resolve, in order.
---@param win? integer default: the current window
---@return duet.Link[]
function M.visible(win)
  win = win or vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local first, last = visible_rows(win)
  return resolved_links(buf, first, last, M.cwd(buf))
end

-- Opening --------------------------------------------------------------------

local function define_highlights()
  vim.api.nvim_set_hl(0, "DuetLink", { link = "Underlined", default = true })
  vim.api.nvim_set_hl(0, "DuetLinkFlash", { link = "IncSearch", default = true })
end

local hl_autocmd
local function ensure_highlights()
  define_highlights()
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("duet.links.hl", { clear = true }),
      desc = "duet: define link highlights",
      callback = define_highlights,
    })
  end
end

-- Splits a new code window opens with, by the layout of the terminal it opens from: the
-- file goes on the other side.
local SPLIT_FROM = { right = "leftabove vnew", left = "rightbelow vnew", bottom = "leftabove new" }

---@class duet.links.Undo what target_window() changed, for when the file does not open
---@field win integer the window that was current
---@field created? integer the split it opened
---@field split_from? integer the window it split, when the split failed: the one `win`
---was, or the code window behind a floating terminal it hid
---@field hidden? duet.Session the floating terminal it hid
---@field buf? integer the empty buffer the split opened with; a failed `:edit` may
---have named it, and a failed split may not show it
---@field replaced? duet.links.Replaced the start screen the file was to replace

---@class duet.links.Replaced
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

---The window to open `abs` in: a code window in the tab, else a start screen window,
---else a new split. A code window is skipped unless it already shows the file when
---`:edit` would fail there: it sets 'winfixbuf', or its buffer can't be left (see
---can_leave()). A floating duet terminal in front is hidden first, so the file is not
---opened under it.
---@param abs string normalized absolute path
---@param exclude? table<integer, true> code windows not to use, e.g. ones `:edit` just
---failed in
---@return integer|nil win
---@return duet.links.Undo undo
---@return string|nil err the floating terminal could not be hidden, or the split failed
---(e.g. in an autocommand), which `undo` then closes
local function target_window(abs, exclude)
  local util = require("duet.util")
  local cur = vim.api.nvim_get_current_win()
  local undo = { win = cur }
  local terminal = require("duet.terminal")
  if util.is_float(cur) then
    local session = terminal.session_of(0)
    if session then
      local ok, err = session:hide()
      if not ok then
        return nil, undo, err
      end
      undo.hidden = session
      cur = vim.api.nvim_get_current_win()
    end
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
  local ok, split_err = pcall(vim.cmd, SPLIT_FROM[terminal.layout_of(cur)] or "leftabove vnew")
  if ok then
    undo.created = vim.api.nvim_get_current_win()
    undo.buf = vim.api.nvim_get_current_buf()
    return undo.created, undo
  end
  -- An autocommand failed: the split may be left unentered (WinLeave), or still showing
  -- the buffer it was split from (BufLeave) while its empty one is not shown. Both are
  -- found by what the command added, for restore_layout() to remove.
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not wins[w] then
      undo.created = w
    end
  end
  undo.split_from = cur
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if not bufs[b] and is_blank(b) then
      undo.buf = b
    end
  end
  return nil, undo, split_err
end

---Put the layout back as it was before target_window().
---@param undo duet.links.Undo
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
    local win = undo.hidden:show()
    if win then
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
---@return integer|nil win
---@return string|nil err
---@return integer|nil left_out the code window `:edit` failed in without leaving its
---buffer (e.g. 'autowriteall' could not write it), where another window may do; not
---for an interrupt or Quit
local function open_in_window(abs, jump, exclude)
  local win, undo, target_err = target_window(abs, exclude)
  if not win then
    restore_layout(undo)
    return nil, target_err
  end
  vim.api.nvim_set_current_win(win)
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
  local group = vim.api.nvim_create_augroup("duet.links.edit", { clear = true })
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

---Open a link in a code window (see |duet-links| for which one), put the cursor on its
---line and column, center the view and briefly highlight the line or range. The window
---is focused. When `:edit` fails in a code window without leaving its buffer, the file is
---opened again in the next window that would do, with that one left out, for each such
---window in turn (not after an interrupt or Quit, e.g. Abort at the swap file's ATTENTION
---prompt). The error is the last attempt's. After a failed attempt, the file opens in
---Normal mode unless open() was called in Insert mode; when it does not open, Insert
---and Terminal mode are kept and any other mode ends in Normal mode.
---@param link duet.Link|{ path: string, line?: integer, end_line?: integer, col?: integer, abs?: string }
---@param opts? { cwd?: string } where a relative, unresolved path is resolved from
---@return boolean|nil ok
---@return string|nil err
function M.open(link, opts)
  local abs, err = link.abs, nil
  if not abs then
    abs, err = M.resolve(link.path, (opts or {}).cwd or M.cwd(0))
    if not abs then
      return nil, err
    end
  end
  ensure_highlights()
  local mode = vim.api.nvim_get_mode().mode:sub(1, 1)
  local excluded = {}
  local win, open_err, left_out = open_in_window(abs, link.line ~= nil, excluded)
  local failed = not win
  -- In the next window that would do, until one opens it or none is left out: each is a
  -- code window not excluded yet. The error is the last attempt's.
  while not win and left_out do
    excluded[left_out] = true
    win, open_err, left_out = open_in_window(abs, link.line ~= nil, excluded)
  end
  -- The layout put back after a failed attempt went through the terminal, where
  -- `auto_insert` started Insert or Terminal mode. The file opens in the mode open() was
  -- called in; when it does not, the editor is left in that mode too.
  if failed and mode ~= "i" and (win or mode ~= "t") then
    vim.cmd.stopinsert()
  end
  if not win then
    return nil, ("links: cannot open '%s': %s"):format(link.path, open_err)
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if not link.line or vim.fn.isdirectory(abs) == 1 then
    return true
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local first = clamp(link.line, 1, count)
  local last = clamp(link.end_line or first, first, count)
  local text = get_line(buf, first)
  if link.col then
    vim.api.nvim_win_set_cursor(win, { first, clamp(link.col - 1, 0, math.max(#text - 1, 0)) })
    vim.cmd("normal! zvzz")
  else
    vim.api.nvim_win_set_cursor(win, { first, 0 })
    vim.cmd("normal! zv^zz")
  end
  vim.hl.range(buf, flash_ns, "DuetLinkFlash", { first - 1, 0 }, { last - 1, 0 }, {
    regtype = "V",
    timeout = FLASH_MS,
  })
  return true
end

---Open the link under the cursor (the `"open_link"` key action). Problems are shown
---with a notification.
---@param opts? { fallback?: string } with no reference under the cursor, run these keys'
---built-in action (as with `:normal!`) instead of saying so
function M.follow(opts)
  local link, err = M.at_cursor()
  if link then
    link, err = M.open(link)
  elseif err == NO_LINK and opts and opts.fallback then
    vim.cmd.normal({ args = { vim.v.count1 .. vim.keycode(opts.fallback) }, bang = true })
    return
  end
  if not link then
    require("duet.util").notify(err or "links: nothing to open", vim.log.levels.WARN)
  end
end

---Move the cursor to the next (`dir` 1) or previous (`dir` -1) link in the visible
---lines, `count` times (the `"next_link"` and `"prev_link"` key actions).
---@param dir 1|-1
---@param count? integer default: v:count1
function M.jump(dir, count)
  count = count or vim.v.count1
  local win = vim.api.nvim_get_current_win()
  local top = visible_rows(win)
  -- Where the cursor goes on each link: its start, or the part on the next row when the
  -- start is above the window.
  local stops = vim.tbl_map(function(link)
    local part = (link.row < top and link.tail) or link
    return { row = part.row, s = part.s, e = part.e, link = link }
  end, M.visible(win))
  local cursor = vim.api.nvim_win_get_cursor(win)
  local row, col = cursor[1], cursor[2] + 1
  local target
  for _ = 1, count do
    local step
    if dir > 0 then
      for _, stop in ipairs(stops) do
        if stop.row > row or (stop.row == row and stop.s > col) then
          step = stop
          break
        end
      end
    else
      for i = #stops, 1, -1 do
        local stop = stops[i]
        -- A link the cursor is inside is not the previous one.
        if (stop.row < row or (stop.row == row and stop.e < col)) and not contains(stop.link, row, col) then
          step = stop
          break
        end
      end
    end
    if not step then
      break
    end
    target, row, col = step, step.row, step.s
  end
  if not target then
    require("duet.util").notify(
      ("links: no %s link in the visible output"):format(dir > 0 and "next" or "previous"),
      vim.log.levels.WARN
    )
    return
  end
  vim.api.nvim_win_set_cursor(win, { target.row, target.s - 1 })
end

-- Highlighting ---------------------------------------------------------------

---Underline the links that resolve in every window showing `buf`.
---@param buf integer
function M.highlight(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  ensure_highlights()
  vim.api.nvim_buf_clear_namespace(buf, hl_ns, 0, -1)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    for _, link in ipairs(M.visible(win)) do
      for _, part in ipairs({ link, link.tail }) do
        pcall(vim.api.nvim_buf_set_extmark, buf, hl_ns, part.row - 1, part.s - 1, {
          end_col = part.e,
          hl_group = "DuetLink",
        })
      end
    end
  end
end

---Keep the links in `buf` underlined while its output changes or it scrolls, at most once
---per `links.debounce_ms`. Stops when the buffer is unloaded.
---@param buf integer
function M.attach_highlighter(buf)
  local timer = assert(vim.uv.new_timer())
  local group = vim.api.nvim_create_augroup("duet.links.buf" .. buf, { clear = true })
  local function schedule()
    -- Throttle rather than debounce: output that never stops (a spinner) still gets its
    -- links underlined, at most once per debounce_ms.
    if timer:is_active() then
      return
    end
    local delay = require("duet.config").get().links.debounce_ms
    timer:start(delay, 0, function()
      vim.schedule(function()
        M.highlight(buf)
      end)
    end)
  end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedT", "BufWinEnter" }, {
    group = group,
    buffer = buf,
    desc = "duet: highlight links",
    callback = schedule,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: highlight links",
    callback = function()
      for key in pairs(vim.v.event) do
        local win = tonumber(key)
        if win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
          schedule()
          return
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = buf,
    desc = "duet: stop highlighting links",
    callback = function()
      timer:stop()
      timer:close()
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  schedule()
end

return M
