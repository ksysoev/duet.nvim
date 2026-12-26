---@brief The window choice of |duet.open.open()|, pure: from a snapshot of the tab's
--- windows (see duet.open.facts), the windows to try in order. It reads and changes no
--- window, buffer or option.

local M = {}

-- The side of the window it is made from that a split goes on, by the layout of the
-- terminal it opens from: the file goes on the other side.
local SPLIT_FROM = { right = "left", left = "right", bottom = "above" }

---@class duet.open.WinFacts what the planner knows of a window in the current tab
---@field win integer
---@field code boolean it shows code (util.is_code_window())
---@field document? boolean it is its tab's document window (duet.show.is_document_window())
---@field review? boolean it is a diff window of a review (duet.review.ui), which may show a
---file's own buffer: a file is never opened in it
---@field float boolean
---@field zindex integer the float's 'zindex' (0 for a window that does not float)
---@field winfixbuf boolean
---@field terminal boolean it shows a duet session or a buffer with 'buftype' "terminal"
---@field session boolean it shows a duet session's terminal, and is not the hidden float the
---session starts in
---@field modified boolean
---@field shown_elsewhere boolean its buffer is shown in another window too
---@field bufhidden string
---@field readonly boolean
---@field named boolean its buffer has a name
---@field filetype string
---@field width integer
---@field height integer
---@field layout? string terminal.layout_of()
---@field path? string the file its buffer names (util.path_of_name()), nil for a URI or
---no name
---@field file_id? string "dev:ino" of that file, nil when it can't be read

---@class duet.open.Snapshot
---@field wins duet.open.WinFacts[] in nvim_tabpage_list_wins() order
---@field current integer
---@field entered? boolean a floating terminal hidden for the request (see hides()) was current,
---so closing it entered the current window, not the user: code_windows() does not try it
---first, as util.code_window() did not while the float was current, and `previous` is the
---float's previous window
---@field last? integer the tab's last code window (util.last_code_window()), nil without one
---@field previous? integer the previous window (`winnr("#")`), nil without one; with
---`entered`, the floating terminal's previous window, from before it was hidden
---@field from_win? integer the window of the terminal the request comes from: the current
---one when it shows the terminal (which may be shown in two windows), else any
---@field options { hidden: boolean, autowriteall: boolean, write: boolean }
---@field replace_filetypes string[] `links.replace_filetypes`

---@class duet.open.Target the file to open
---@field path string normalized absolute path
---@field file_id? string "dev:ino", nil when it can't be read

---@class duet.open.Candidate a window to try
---@field kind "shows"|"code"|"start"|"split" a code window that shows the file, one
---`:edit` may leave, a start screen to replace, or a window to split
---@field win integer the window to open the file in; for "split", the window to split
---@field side? "left"|"right"|"above" for "split": the side of `win` it goes on

---@param snap duet.open.Snapshot
---@param win? integer
---@return duet.open.WinFacts|nil
local function facts_of(snap, win)
  if win == nil then
    return nil
  end
  for _, facts in ipairs(snap.wins) do
    if facts.win == win then
      return facts
    end
  end
  return nil
end

---The side of a terminal's window that a split made from it goes on: away from where the
---terminal is laid out (left of a terminal on the right, …), "left" for another layout.
---@param layout? string terminal.layout_of()
---@return "left"|"right"|"above"
function M.split_side(layout)
  return SPLIT_FROM[layout] or "left"
end

---The duet terminals that float in the tab, hidden first when a terminal asks to open a file
---(the one of the request and every other session's, e.g. a side conversation over the
---code), so the file is not opened under one: the top one first, by 'zindex' (duet gives its
---floats their own, see layout.raise()); on a tie, the later in the tab's list first.
---@param snap duet.open.Snapshot
---@return integer[] wins
function M.hides(snap)
  local floats = {}
  for i, facts in ipairs(snap.wins) do
    if facts.float and facts.session then
      table.insert(floats, { win = facts.win, zindex = facts.zindex, index = i })
    end
  end
  table.sort(floats, function(a, b)
    if a.zindex ~= b.zindex then
      return a.zindex > b.zindex
    end
    return a.index > b.index
  end)
  return vim.tbl_map(function(float)
    return float.win
  end, floats)
end

---Whether the window shows `target`, under its name or another one for the same file (a
---symlink, a hard link, or `/var` for `/private/var` on macOS). Like `:edit`, which finds a
---file's buffer by file id, it compares device and inode.
---@param facts duet.open.WinFacts
---@param target? duet.open.Target nil for a buffer that is not a file (a document): no
---window shows it
---@return boolean
function M.shows(facts, target)
  if target == nil or facts.path == nil then
    return false
  end
  if facts.path == target.path then
    return true
  end
  return facts.file_id ~= nil and target.file_id ~= nil and facts.file_id == target.file_id
end

---Whether `:edit` may leave the buffer the window shows, by the rules Neovim's `:edit` uses
---(buf_hide() in do_exedit(), then check_changed() in do_ecmd(), which autowrites only
---for 'autowriteall'; open() uses no `:hide` or `:confirm`): it is not
---modified, it is shown in another window too, or 'bufhidden' (else 'hidden') lets it
---be hidden, or 'autowriteall' can write it. Otherwise `:edit` fails with E37 (or asks,
---with 'confirm'). For a code window only: Neovim never counts a buffer it can't write
---(e.g. 'buftype' "nofile") as changed, and util.is_code() keeps those out. A write
---'autowriteall' tries can still fail on disk; open() then tries another window.
---@param facts duet.open.WinFacts
---@param options { hidden: boolean, autowriteall: boolean, write: boolean }
---@return boolean
function M.can_leave(facts, options)
  if not facts.modified or facts.shown_elsewhere then
    return true
  end
  if facts.bufhidden == "hide" then
    return true
  end
  if facts.bufhidden == "" and options.hidden then
    return true
  end
  -- 'autowrite' alone does not apply to `:edit`. Neovim never autowrites a read-only or
  -- unnamed buffer, or with 'nowrite'.
  return options.autowriteall and options.write and not facts.readonly and facts.named
end

---Whether a file may be opened in the window in place of what it shows: a start screen (a
---filetype in `links.replace_filetypes`) or the tab's document window (duet.show), not
---modified, in a window that is not floating, not a terminal and does not fix its buffer.
---@param facts duet.open.WinFacts
---@param filetypes string[]
---@return boolean
function M.is_replaceable(facts, filetypes)
  return not facts.float
    and not facts.terminal
    and not facts.winfixbuf
    and not facts.modified
    and (facts.document == true or vim.tbl_contains(filetypes, facts.filetype))
end

---Whether the file may open in a code window that is not a diff window of a review: one
---that shows it, or else one that does not set 'winfixbuf' and whose buffer `:edit` may
---leave (see can_leave()).
---@param facts duet.open.WinFacts
---@param target? duet.open.Target nil for a buffer that is not a file (a document): only a
---window whose buffer `:edit` may leave
---@param options { hidden: boolean, autowriteall: boolean, write: boolean }
---@return boolean
function M.accepts(facts, target, options)
  return facts.code
    and not facts.review
    and (M.shows(facts, target) or (not facts.winfixbuf and M.can_leave(facts, options)))
end

---The code windows the file may open in: the current window when it shows code (unless
---`snap.entered`), then the tab's last code window (the one util.code_window() and so get_context read), then the
---previous window, then the tab's windows, none of them floating (a float, e.g. a
---preview, is never `:edit`ed into). A code window is skipped unless it already shows the file when
---`:edit` would fail there: it sets 'winfixbuf', or its buffer can't be left (see
---can_leave()).
---@param snap duet.open.Snapshot
---@param target? duet.open.Target nil for a buffer that is not a file (a document): only the
---windows whose buffer `:edit` may leave, each of kind "code"
---@return duet.open.Candidate[]
function M.code_windows(snap, target)
  local list, seen = {}, {}
  local function consider(facts)
    if not facts or seen[facts.win] or not facts.code or facts.float then
      return
    end
    seen[facts.win] = true
    if M.accepts(facts, target, snap.options) then
      table.insert(list, { kind = M.shows(facts, target) and "shows" or "code", win = facts.win })
    end
  end
  if not snap.entered then
    consider(facts_of(snap, snap.current))
  end
  consider(facts_of(snap, snap.last))
  consider(facts_of(snap, snap.previous))
  for _, facts in ipairs(snap.wins) do
    consider(facts)
  end
  return list
end

---A start screen window or the document window in the tab to open a file in: the current
---window when it is one, else the previous window, else the widest (then the tallest). See
---is_replaceable().
---@param snap duet.open.Snapshot
---@return integer|nil win
function M.start_screen(snap)
  local filetypes = snap.replace_filetypes
  for _, win in ipairs({ snap.current, snap.previous }) do
    local facts = facts_of(snap, win)
    if facts and M.is_replaceable(facts, filetypes) then
      return win
    end
  end
  local best
  for _, facts in ipairs(snap.wins) do
    if M.is_replaceable(facts, filetypes) then
      if not best or facts.width > best.width or (facts.width == best.width and facts.height > best.height) then
        best = facts
      end
    end
  end
  return best and best.win
end

---The window a split is made from, and the side it goes on: from the terminal's window, else the
---current one; not from a float (e.g. a picker), where Neovim would put it anywhere: then
---from the previous window if it does not float, else the tab's first window that does
---not. The split goes on the other side of the terminal.
---@param snap duet.open.Snapshot
---@return duet.open.Candidate
local function split(snap)
  local win = snap.from_win or snap.current
  local facts = facts_of(snap, win)
  if facts and facts.float then
    local prev = facts_of(snap, snap.previous)
    if prev and not prev.float then
      win = prev.win
    else
      win = snap.current
      for _, f in ipairs(snap.wins) do
        if not f.float then
          win = f.win
          break
        end
      end
    end
    facts = facts_of(snap, win)
  end
  return { kind = "split", win = win, side = M.split_side(facts and facts.layout) }
end

---Where the file opens when no code window will do: a start screen or the document window
---when there is one (see start_screen()), else a split (see split()).
---@param snap duet.open.Snapshot
---@return duet.open.Candidate
function M.fallback(snap)
  local screen = M.start_screen(snap)
  if screen then
    return { kind = "start", win = screen }
  end
  return split(snap)
end

---The windows to try opening `target` in, in order: the code windows (see
---code_windows()), then the fallback (see fallback()), from the same snapshot. open()
---plans the fallback again from a fresh one when it gets there. The snapshot is taken
---after the floating terminals were hidden (see hides()).
---@param snap duet.open.Snapshot
---@param target duet.open.Target
---@return duet.open.Candidate[]
function M.candidates(snap, target)
  local list = M.code_windows(snap, target)
  table.insert(list, M.fallback(snap))
  return list
end

return M
