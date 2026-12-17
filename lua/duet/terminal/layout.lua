---@brief The agent terminal's windows: layout options, recorded sizes, hand sizes, re-layout on resize.
--- This module is the only one that reads or writes the window variables duet keeps on a
--- terminal window: `w:duet_layout`, `w:duet_size`, `w:duet_room` and `w:duet_hand`, and of
--- the one on a terminal buffer: `b:duet_hand`, the last size the user gave one of its
--- splits by hand, which outlives the window and seeds the next one (hide and show). Sizes come from duet.terminal.size; the sessions from
--- duet.terminal.

local M = {}

local size = require("duet.terminal.size")
local is_float = require("duet.util").is_float

---A window Neovim is about to enlarge to 'winwidth' or 'winheight', as it was entered: its
---size on each axis Neovim is to enlarge (nil for the other).
---@class duet.Entered
---@field win integer
---@field width? integer
---@field height? integer

-- The windows entered since the last WinResized that Neovim is about to enlarge, one entry
-- per window, with its size when first entered: a WinResized is an enlargement only if one
-- of them grew on an axis it was to grow on, and then it is not the user's. Several can be
-- entered before one WinResized (`:wincmd h | wincmd p`). The WinResized that follows clears
-- the list; when Neovim does not enlarge a window after all, no WinResized follows, so the
-- first SafeState after the WinEnter clears it too (see on_win_enter()).
---@type duet.Entered[]
local pending = {}
-- A SafeState autocmd that clears `pending` is pending.
local clearing = false
-- The current window and the size of each window in the current tab, as of the last WinEnter
-- or WinResized. A window entered with no WinEnter, from an autocmd that is not nested, is
-- still enlarged by Neovim: on WinResized, a current window other than `seen.win` was entered
-- that way, and its size here is the one it was entered with. A window entered and left again
-- inside such an autocmd is not seen: no event names it, and telling its growth from the
-- user's resize of a neighbour would take a guess. Nor is a window created and entered that
-- way (`:vsplit` in such an autocmd): it has no size here to compare with.
---@type { win?: integer, sizes: table<integer, { width: integer, height: integer }> }
local seen = { sizes = {} }
---@type integer|nil the augroup given to M.autocmds()
local augroup
-- The split open_window() opened last, with the layout before it opened, for the
-- M.take_screen() that follows: sizes read once both terminals are shown lose their
-- proportions to rounding (18 and 19 for 58 and 60).
---@type { win: integer, axis: "width"|"height", before: duet.Frame }|nil
local opened

local function config()
  return require("duet.config").get().terminal
end

---The editor area windows can use: the tabline, the command line and a status line are
---left out.
---@return duet.EditorSize
local function editor_size()
  local tabline = vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)
  local top = tabline and 1 or 0
  local status = vim.o.laststatus == 0 and 0 or 1
  return {
    columns = vim.o.columns,
    lines = math.max(1, vim.o.lines - vim.o.cmdheight - status - top),
    top = top,
    -- The global value: a split nvim_open_win() opens does not copy the current window's
    -- local one (a review's diff window has one).
    winbar = vim.go.winbar ~= "",
  }
end

---The room windows have, as a string to compare: it changes with the editor size, the
---tabline, 'cmdheight' and 'laststatus'.
---@param editor duet.EditorSize
---@return string
local function room_key(editor)
  return ("%d:%d:%d"):format(editor.columns, editor.lines, editor.top or 0)
end

---Set the terminal's window options. They are local to the window's current buffer
---(`vim.wo[win][0]`, like :setlocal), so call this again after putting a new buffer in
---the window. `w:duet_layout` records the layout for resizing. Without a layout, e.g. a
---window of the user's that shows the terminal, only the display options are set, so
---duet does not size the window or fix its width.
---@param win integer
---@param layout? "float"|"right"|"left"|"bottom"
local function apply_window_options(win, layout)
  local wo = vim.wo[win][0]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.spell = false
  wo.wrap = false
  wo.list = false
  wo.cursorline = false
  wo.colorcolumn = ""
  wo.statuscolumn = ""
  -- Only a split fixes its size. Any other window keeps its own values, e.g. a sidebar of
  -- the user's that shows the terminal.
  if layout == "bottom" then
    wo.winfixheight = true
  elseif layout == "right" or layout == "left" then
    wo.winfixwidth = true
  end
  vim.w[win].duet_layout = layout
end

---The size a split's layout sets: "height" for `"bottom"`, "width" for `"right"` and
---`"left"`, nil for a float or a window that is not a duet terminal.
---@param win integer
---@return "width"|"height"|nil
local function split_axis(win)
  local layout = vim.w[win].duet_layout
  if layout == "bottom" then
    return "height"
  elseif layout == "right" or layout == "left" then
    return "width"
  end
end

---@param win integer
---@param axis "width"|"height"
---@return integer
local function get_size(win, axis)
  return axis == "height" and vim.api.nvim_win_get_height(win) or vim.api.nvim_win_get_width(win)
end

---Record what duet sized a window for. For a split, `w:duet_size` is the size duet
---accounts for: a later change to any other size, while the room stays the same, is the
---user's (see `on_win_resized()`). For a split or a float, `w:duet_room` is the room it
---was sized for (see `room_key()`). A window without a layout, e.g. one of the user's that
---shows the terminal, is not recorded.
---@param win integer
---@param editor? duet.EditorSize default: editor_size()
local function record_size(win, editor)
  local axis = split_axis(win)
  if axis then
    vim.w[win].duet_size = get_size(win, axis)
  end
  if vim.w[win].duet_layout then
    vim.w[win].duet_room = room_key(editor or editor_size())
  end
end

---Centre and size a float again for the editor size.
---@param win integer
---@param opts table the `terminal` config
---@param editor duet.EditorSize
local function fit_float(win, opts, editor)
  -- Use the border the window has, which a later setup() may have changed in config.
  -- Neovim 0.11 leaves `border` out of the config of a window without one.
  local border = vim.api.nvim_win_get_config(win).border or "none"
  local float = vim.tbl_extend("force", opts.float, { border = border })
  local cfg = size.win_config("float", vim.tbl_extend("force", opts, { float = float }), editor)
  cfg.title, cfg.title_pos, cfg.border = nil, nil, nil
  vim.api.nvim_win_set_config(win, cfg)
  record_size(win, editor)
end

---Whether a hand size (`w:duet_hand` or `b:duet_hand`) was made on `axis` under the size
---option `value`.
---@param hand any
---@param axis "width"|"height"
---@param value number
---@return boolean
local function hand_counts(hand, axis, value)
  return type(hand) == "table" and hand.axis == axis and hand.value == value
end

---The size the user gave split `win` by hand on `axis`, or nil. Each window keeps its own
---(`w:duet_hand`); a split opened again for the terminal starts from the one its buffer
---remembers (see open_window()). It counts only on the axis and under the size option it was
---made with: after setup() changes that option, or the layout to one on the other axis, it
---is dropped, from the buffer too, and the split takes the configured size.
---@param win integer
---@param axis "width"|"height"
---@param value number the size option now (`split.width` or `split.height`)
---@return integer|nil
local function hand_size(win, axis, value)
  local hand = vim.w[win].duet_hand
  if hand_counts(hand, axis, value) then
    return hand.size
  end
  vim.w[win].duet_hand = nil
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.b[buf].duet_hand ~= nil and not hand_counts(vim.b[buf].duet_hand, axis, value) then
    vim.b[buf].duet_hand = nil
  end
  return nil
end

---Give a split the size `split_target()` says for the editor size: a fraction gets its
---share, an absolute size is capped to leave room for the code and grows back up to the
---configured size, or to the user's own size once they resized the split by hand. The
---size it ends up with is recorded as duet's, so `on_win_resized()` does not take it for
---the user's. Does nothing for a float or a window that is not a duet split.
---@param win integer
---@param opts table the `terminal` config
---@param editor duet.EditorSize
local function fit_split(win, opts, editor)
  local axis = split_axis(win)
  if not axis or is_float(win) then
    return
  end
  local value = opts.split[axis]
  local hand = hand_size(win, axis, value)
  local target
  if axis == "height" then
    target = size.split_target(value, editor.lines, opts.split.min_code_height, hand)
  else
    target = size.split_target(value, editor.columns, opts.split.min_code_width, hand)
  end
  if target ~= get_size(win, axis) then
    if axis == "height" then
      vim.api.nvim_win_set_height(win, target)
    else
      vim.api.nvim_win_set_width(win, target)
    end
  end
  record_size(win, editor)
end

---A frame of the current tab's layout, as it was before a split opened at the edge, with the
---frames in it.
---@class duet.Frame
---@field wins integer[] its windows
---@field children? duet.Frame[] the frames in it (none for a window)
---@field along boolean a frame along the axis: a row for the width, a column for the height
---@field handle? integer a window that resizes the whole frame on the axis, if it has one
---@field size integer its size on the split's axis
---@field fixed boolean Neovim keeps its size ('winfixwidth' or 'winfixheight')

---Whether `node` is a frame along `axis`: a row for the width, a column for the height.
---@param node table a node of winlayout()
---@param axis "width"|"height"
---@return boolean
local function along(node, axis)
  return node[1] == (axis == "width" and "row" or "col")
end

---Whether Neovim keeps a frame's size on `axis` when it shares room, as its frame_fixed_width()
---and frame_fixed_height() say: a window that fixes it; a frame across the axis (a column, for
---the width) when one of its frames does; a frame along it when all of them do.
---@param node table a node of winlayout()
---@param axis "width"|"height"
---@return boolean
local function frame_fixed(node, axis)
  if node[1] == "leaf" then
    return vim.wo[node[2]][axis == "width" and "winfixwidth" or "winfixheight"]
  end
  local all = along(node, axis)
  for _, child in ipairs(node[2]) do
    local fixed = frame_fixed(child, axis)
    if all and not fixed then
      return false
    elseif not all and fixed then
      return true
    end
  end
  return all
end

---A window of the frame `node` whose size on `axis` is the frame's: one reached through frames
---across the axis only. Setting its size resizes the whole frame; a window inside a frame along
---the axis would be resized against its neighbours there instead.
---@param node table a node of winlayout()
---@param axis "width"|"height"
---@return integer|nil
local function frame_handle(node, axis)
  if node[1] == "leaf" then
    return node[2]
  elseif along(node, axis) then
    return nil
  end
  for _, child in ipairs(node[2]) do
    local win = frame_handle(child, axis)
    if win then
      return win
    end
  end
  return nil
end

---@param node table a node of winlayout()
---@param out integer[]
---@return integer[]
local function frame_windows(node, out)
  if node[1] == "leaf" then
    out[#out + 1] = node[2]
  else
    for _, child in ipairs(node[2]) do
      frame_windows(child, out)
    end
  end
  return out
end

---A frame's size on `axis`: from the first cell of its windows to the last.
---@param wins integer[]
---@param axis "width"|"height"
---@return integer
local function extent(wins, axis)
  local i = axis == "width" and 2 or 1
  local first, last
  for _, win in ipairs(wins) do
    local start = vim.api.nvim_win_get_position(win)[i]
    local stop = start + get_size(win, axis)
    first = math.min(first or start, start)
    last = math.max(last or stop, stop)
  end
  return last - first
end

---The frame `node` of winlayout() as it is now (see duet.Frame).
---@param node table
---@param axis "width"|"height"
---@return duet.Frame
local function snapshot(node, axis)
  local wins = frame_windows(node, {})
  local frame = {
    wins = wins,
    along = along(node, axis),
    handle = frame_handle(node, axis),
    size = extent(wins, axis),
    fixed = frame_fixed(node, axis),
  }
  if node[1] ~= "leaf" then
    frame.children = vim.tbl_map(function(child)
      return snapshot(child, axis)
    end, node[2])
  end
  return frame
end

---The current tab's layout, before a split on `axis` opens at its edge.
---@param axis "width"|"height"
---@return duet.Frame
local function edge_frames(axis)
  return snapshot(vim.fn.winlayout(), axis)
end

local share

---Share the room of the frames along the axis nested in `frame`, a frame across it (a column,
---for the width), which gives each of them all its size.
---@param frame duet.Frame
---@param axis "width"|"height"
local function share_inside(frame, axis)
  for _, inner in ipairs(frame.children or {}) do
    if inner.along then
      share(inner, axis)
    end
  end
end

---The order to size `parts` in, the frames to share among, so the one left out gets what is
---left: Neovim gives a frame its size through a window (its `handle`), and takes the cells from
---the frames after it, or, for the last, from the frame before it. A frame with no handle (a
---column whose every window sits in a row) can only be sized that way: as the last, with all
---the others sized in order, or as the one before the last, with the last sized after the
---others. Nil when that is not enough (two such frames, or one further left).
---@param parts duet.Frame[]
---@return integer[]|nil
local function sizing_order(parts)
  local n = #parts
  local order = {}
  for i = 1, n - 2 do
    if not parts[i].handle then
      return nil
    end
    order[#order + 1] = i
  end
  if n >= 2 then
    if parts[n - 1].handle then
      order[#order + 1] = n - 1
    elseif parts[n].handle then
      order[#order + 1] = n
    else
      return nil
    end
  end
  return order
end

---The fewest cells `frame` can have on `axis`, as its size counts them (see extent()): each
---window 'winminwidth' or 'winminheight' (at least 1), with a separator between the frames
---along the axis.
---@param frame duet.Frame
---@param axis "width"|"height"
---@return integer
local function frame_min(frame, axis)
  if not frame.children then
    return math.max(1, axis == "width" and vim.o.winminwidth or vim.o.winminheight)
  end
  local min = 0
  for _, child in ipairs(frame.children) do
    local m = frame_min(child, axis)
    min = frame.along and min + m or math.max(min, m)
  end
  return frame.along and min + #frame.children - 1 or min
end

---Whether a frame after `first` in `frame` keeps its size but Neovim can still take cells
---from it: a fixed frame that is not a window (a sidebar column with a window that fixes its
---width). Sizing a frame takes cells from the frames after it first, the last from those
---before it, and Neovim skips only windows that fix their size.
---@param frame duet.Frame
---@param first duet.Frame
---@return boolean
local function fixed_frame_after(frame, first)
  local after = false
  for _, child in ipairs(frame.children) do
    if after and child.fixed and child.children then
      return true
    end
    after = after or child == first
  end
  return false
end

---Share the cells of `frame`, a frame along the axis, among the frames in it that do not fix
---their size, in proportion to their sizes before (`size`); then do the same in the frames
---along the axis nested in those. Stops where the frames to share among cannot all be sized
---(see sizing_order()), Neovim would take cells from a column that fixes its size (see
---fixed_frame_after()), a window is gone, or a frame's share is less than it can have (Neovim
---would take the rest from elsewhere, the terminal included).
---@param frame duet.Frame
---@param axis "width"|"height"
share = function(frame, axis)
  local parts, sizes, total = {}, {}, 0
  for _, child in ipairs(frame.children) do
    if not child.fixed then
      for _, w in ipairs(child.wins) do
        if not vim.api.nvim_win_is_valid(w) then
          return
        end
      end
      parts[#parts + 1] = child
      sizes[#sizes + 1] = math.max(1, child.size)
      total = total + extent(child.wins, axis)
    end
  end
  local order = sizing_order(parts)
  if not order or total < #parts then
    return
  end
  if #parts >= 2 and fixed_frame_after(frame, parts[1]) then
    return
  end
  if #parts >= 2 then
    local shares = size.shares(sizes, total)
    for i, part in ipairs(parts) do
      if shares[i] < frame_min(part, axis) then
        return
      end
    end
    local set = axis == "width" and vim.api.nvim_win_set_width or vim.api.nvim_win_set_height
    for _, i in ipairs(order) do
      -- The size set is the handle's, which can be less than the frame's: a window of a row
      -- with a winbar, where another has none, is a row shorter.
      local handle = parts[i].handle
      local overhead = extent(parts[i].wins, axis) - get_size(handle, axis)
      local ok, err = pcall(set, handle, math.max(1, shares[i] - overhead))
      if not ok then
        require("duet.log").debug("terminal: cannot share the split's room: %s", err)
        return
      end
    end
  end
  for _, child in ipairs(parts) do
    share_inside(child, axis)
  end
end

---Share the room a split opened at the edge took among the windows it sits beside, in
---proportion to their sizes before it opened (`before`, from edge_frames()). Opened at the
---edge (`win = -1`), Neovim takes all its room from the frame next to it, and inside a frame
---from its last window, which can leave one a single column. Frames that keep their size
---('winfixwidth', another terminal) are left alone. When the top frame is across the axis (code
---and a document above a quickfix window, for a side split), the split takes its room from all
---of it, and the frames along the axis inside it share theirs.
---@param axis "width"|"height"
---@param before duet.Frame
local function share_room(axis, before)
  if before.along then
    share(before, axis)
  else
    share_inside(before, axis)
  end
end

---Open a window for `buf` with `layout`. Focus does not move.
---@param buf integer
---@param title string
---@param layout "float"|"right"|"left"|"bottom"
---@return integer|nil win
---@return string|nil err e.g. an invalid border, or E11 in the command-line window
local function open_window(buf, title, layout)
  local opts = config()
  local editor = editor_size()
  local cfg = size.win_config(layout, opts, editor, title)
  local axis = (layout == "bottom" and "height") or (layout ~= "float" and "width") or nil
  local before = axis and edge_frames(axis)
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, cfg)
  if not ok then
    return nil, ("terminal: cannot open window: %s"):format(win)
  end
  apply_window_options(win, layout)
  -- A split opened again for the terminal starts from the size the user last gave one.
  vim.w[win].duet_hand = vim.b[buf].duet_hand
  if axis then
    ---@cast before -? -- set with `axis`
    -- Its final size first (a hand size), then the room it took is shared: after the options,
    -- so the terminal fixes its size and the sharing does not take from it.
    fit_split(win, opts, editor)
    share_room(axis, before)
    opened = { win = win, axis = axis, before = before }
  end
  record_size(win, editor)
  return win
end

---The windows that show a duet terminal with a layout duet gave them, optionally only
---those in one tab.
---@param tab? integer
---@return integer[]
local function terminal_windows(tab)
  local wins = {}
  for _, session in ipairs(require("duet.terminal").list()) do
    for _, win in ipairs(vim.fn.win_findbuf(session.buf)) do
      if vim.w[win].duet_layout and (not tab or vim.api.nvim_win_get_tabpage(win) == tab) then
        wins[#wins + 1] = win
      end
    end
  end
  return wins
end

---@class duet.RelayoutOpts
---@field tab? integer only the windows in this tab (default: every tab)
---@field stale_only? boolean only the windows sized for a room other than the current one

---Size duet terminal windows again for the room windows have: floats with fit_float(),
---splits with fit_split(). Whatever Neovim did to a split's size meanwhile is recorded as
---duet's. VimResized sizes every window, in every tab. A change in the room without an
---editor resize, e.g. from the tabline, 'cmdheight' or 'laststatus', is caught on
---WinResized and sizes only the current tab's windows: another tab may have its own
---'cmdheight', and Neovim resizes its windows when it is entered, which then comes here.
---@param opts? duet.RelayoutOpts
local function relayout(opts)
  opts = opts or {}
  local cfg = config()
  local editor = editor_size()
  local room = room_key(editor)
  for _, win in ipairs(terminal_windows(opts.tab)) do
    if not (opts.stale_only and vim.w[win].duet_room == room) then
      if is_float(win) then
        fit_float(win, cfg, editor)
      else
        fit_split(win, cfg, editor)
      end
    end
  end
end

---Whether a duet terminal window in the current tab was sized for a room other than the
---current one.
---@return boolean
local function room_changed()
  local room = room_key(editor_size())
  for _, win in ipairs(terminal_windows(vim.api.nvim_get_current_tabpage())) do
    if vim.w[win].duet_room ~= room then
      return true
    end
  end
  return false
end

---@class duet.ResizeFacts
---@field room_changed boolean the room for windows changed since duet sized its windows
---@field enlarging boolean Neovim is enlarging a window entered since the last WinResized ('winwidth'/'winheight')
---@field entered_grew boolean such a window is among the resized ones and grew
---@field recorded? integer the split's size duet last recorded (`w:duet_size`)
---@field size? integer the split's size now (nil: the facts of the event, before any split)

---Who resized a duet split, on WinResized. Pure. A change in the room is Neovim's and
---makes duet size its windows again ("relayout"); a resize that comes with entering a
---window, which then grew, is Neovim's enlargement, recorded as duet's ("duet"); any other
---change from the recorded size is the user's ("hand"), even while a window was entered
---that Neovim did not enlarge after all.
---@param facts duet.ResizeFacts
---@return "relayout"|"duet"|"hand"|nil kind nil: the size did not change
function M.resize_kind(facts)
  if facts.room_changed then
    return "relayout"
  elseif facts.enlarging and facts.entered_grew then
    return "duet"
  elseif facts.size ~= facts.recorded then
    return "hand"
  end
  return nil
end

---The entry for `win`, entered with this size, if Neovim enlarges it: when it is narrower than
---'winwidth' or lower than 'winheight' and that size is not fixed. Neovim does not enlarge a
---float.
---@param win integer
---@param width integer
---@param height integer
---@return duet.Entered|nil
local function enlargement(win, width, height)
  if is_float(win) then
    return nil
  end
  local wo = vim.wo[win]
  local wider = width < vim.o.winwidth and not wo.winfixwidth
  local taller = height < vim.o.winheight and not wo.winfixheight
  if not (wider or taller) then
    return nil
  end
  -- Only the sizes Neovim is about to enlarge: a growth on the other axis is not its.
  return { win = win, width = wider and width or nil, height = taller and height or nil }
end

---Add the entry of a window entered to `pending`, unless it is there already: the size it
---was first entered with counts.
---@param entry duet.Entered
local function add_pending(entry)
  for _, other in ipairs(pending) do
    if other.win == entry.win then
      return
    end
  end
  pending[#pending + 1] = entry
end

---Note the current window and the sizes of the current tab's windows (see `seen`).
local function note_windows()
  local sizes = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    sizes[win] = { width = vim.api.nvim_win_get_width(win), height = vim.api.nvim_win_get_height(win) }
  end
  seen = { win = vim.api.nvim_get_current_win(), sizes = sizes }
end

---Whether the window of `entry` grew since it was entered on an axis Neovim was to enlarge.
---@param entry duet.Entered
---@return boolean
local function grew(entry)
  local win = entry.win
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  return (entry.width ~= nil and vim.api.nvim_win_get_width(win) > entry.width)
    or (entry.height ~= nil and vim.api.nvim_win_get_height(win) > entry.height)
end

---Add `win` to `pending` when it was entered with no WinEnter (see `seen`) and Neovim
---enlarges it: on WinResized, the current window; on WinEnter, the window left, which
---Neovim has enlarged by then if it did (`only_grown`).
---@param win integer
---@param only_grown? boolean
local function note_silent_enter(win, only_grown)
  local was = seen.sizes[win]
  if win == seen.win or not was then
    return
  end
  local entry = enlargement(win, was.width, was.height)
  if entry and (not only_grown or grew(entry)) then
    add_pending(entry)
  end
end

---Whether a window in `pending` is among `windows`, the ones a WinResized reports, and grew
---since it was entered on an axis Neovim was to enlarge: only then is that resize Neovim's
---enlargement.
---@param windows integer[]
---@return boolean
local function entered_grew(windows)
  for _, entry in ipairs(pending) do
    if grew(entry) and vim.tbl_contains(windows, entry.win) then
      return true
    end
  end
  return false
end

---On WinResized: a split whose size changed since duet last recorded it was resized by
---the user (or by something else that left the room for windows as it was), so that size
---becomes the one the split keeps and grows back to, in `w:duet_hand` with the axis and the
---size option it was made under (see hand_size()), and in the terminal buffer's `b:duet_hand`
---for the next split it opens in. Only windows that show a duet terminal count: a panel the user put another buffer in (e.g. with :edit) is not tracked. Resizes that are
---Neovim's are not the user's: those that come with entering a window ('winwidth',
---'winheight') are recorded as duet's, and those that come with a change in the room
---(the tabline, 'cmdheight', 'laststatus', entering a tab) make duet size the current tab's
---windows again.
local function on_win_resized()
  local windows = vim.v.event.windows or {}
  note_silent_enter(vim.api.nvim_get_current_win())
  local event = { room_changed = room_changed(), enlarging = #pending > 0, entered_grew = entered_grew(windows) }
  pending = {}
  if M.resize_kind(event) == "relayout" then
    relayout({ tab = vim.api.nvim_get_current_tabpage(), stale_only = true })
    note_windows()
    return
  end
  local terminal = require("duet.terminal")
  for _, win in ipairs(windows) do
    local axis = vim.api.nvim_win_is_valid(win) and split_axis(win)
    local buf = axis and vim.api.nvim_win_get_buf(win)
    -- A live session's terminal only, as relayout() sizes: not the buffer of a session duet
    -- let go of that survived it (e.g. a stop that failed to wipe it).
    ---@cast buf integer -- read only with `axis`, which sets it
    if axis and not is_float(win) and terminal.session_of(buf) then
      local now = get_size(win, axis)
      local kind = M.resize_kind(vim.tbl_extend("force", event, { recorded = vim.w[win].duet_size, size = now }))
      if kind == "duet" then
        record_size(win)
      elseif kind == "hand" then
        local hand = { axis = axis, size = now, value = config().split[axis] }
        vim.w[win].duet_hand = hand
        vim.b[buf].duet_hand = hand
        vim.w[win].duet_size = now
      end
    end
  end
  note_windows()
end

---On WinEnter, before Neovim sizes the window entered: whether it will enlarge it, which
---it does for a window narrower than 'winwidth' or lower than 'winheight' whose size is
---not fixed (see enlargement()).
local function on_win_enter()
  local win = vim.api.nvim_get_current_win()
  local entry = enlargement(win, vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win))
  -- Neovim enlarges a window right after its WinEnter, so an earlier window that has not grown
  -- by now was not enlarged and is forgotten (in Terminal mode no SafeState would clear it).
  -- One that grew stays pending, also when this window needs no enlargement: the WinResized
  -- of its enlargement is still to come (`:wincmd h | wincmd p`).
  pending = vim.tbl_filter(grew, pending)
  -- The window left may have been entered with no WinEnter, and enlarged, in the same command.
  local left = vim.fn.win_getid(vim.fn.winnr("#"))
  if left ~= 0 and left ~= win then
    note_silent_enter(left, true)
  end
  if entry then
    add_pending(entry)
  end
  note_windows()
  -- Neovim may not enlarge the window after all, e.g. a full-width window on an editor
  -- narrower than 'winwidth'. No WinResized comes then, so clear `pending` on the first
  -- SafeState: it comes after the WinResized of an enlargement. A vim.schedule() callback
  -- would not do: over RPC (nvim_set_current_win()) it can run before that WinResized.
  -- SafeState does not come in Terminal mode, and a resize can come before it: a
  -- WinResized counts as the enlargement only if an entered window grew (entered_grew()).
  if entry and not clearing and augroup then
    clearing = true
    vim.api.nvim_create_autocmd("SafeState", {
      group = augroup,
      once = true,
      desc = "duet: forget a window enlargement Neovim did not make",
      callback = function()
        clearing = false
        pending = {}
      end,
    })
  end
end

---The layout duet gave `win` for a terminal ("float", "right", "left" or "bottom"), or nil
---for a window it never did. An invalid window gives nil. See duet.terminal.layout_of().
---@param win integer 0 for the current window
---@return "float"|"right"|"left"|"bottom"|nil
function M.of(win)
  if win ~= 0 and not vim.api.nvim_win_is_valid(win) then
    return nil
  end
  return vim.w[win].duet_layout
end

---The size a split's layout sets: "height" for `"bottom"`, "width" for `"right"` and
---`"left"`, nil for a float or a window that is not a duet terminal.
---@param win integer
---@return "width"|"height"|nil
function M.axis(win)
  return split_axis(win)
end

---Make `win`, a window a session starts in, a terminal window: it keeps the layout duet
---gave it, a float counts as "float", and any other window gets no layout. Its size is
---recorded as duet's.
---@param win integer
function M.adopt(win)
  apply_window_options(win, vim.w[win].duet_layout or (is_float(win) and "float" or nil))
  record_size(win)
end

---Open a window for `buf` with the configured layout, its options set and its size
---recorded. Focus does not move.
---@param buf integer
---@param title string
---@param layout? "float"|"right"|"left"|"bottom" instead of `terminal.layout`
---@return integer|nil win
---@return string|nil err e.g. an invalid border, or E11 in the command-line window
function M.open(buf, title, layout)
  return open_window(buf, title, layout or config().layout)
end

-- The zindex of the terminal float on top: Neovim's default, so other plugins' floats (a picker, an
-- input) are drawn over it as before. The other terminal floats go below it, each with its own.
local ZINDEX_TOP = 50

---@param win integer
---@return integer
local function zindex(win)
  return vim.api.nvim_win_get_config(win).zindex or 0
end

---The floats duet opened in the tab of `win` for other terminals than the one it shows, the top one
---first.
---@param win integer
---@return integer[]
local function other_floats(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local floats = vim.tbl_filter(function(other)
    return is_float(other) and M.of(other) == "float" and vim.api.nvim_win_get_buf(other) ~= buf
  end, terminal_windows(vim.api.nvim_win_get_tabpage(win)))
  table.sort(floats, function(a, b)
    return zindex(a) > zindex(b)
  end)
  return floats
end

---Put `win`, a session's window, over the other terminal floats of its tab, which take the same
---place (the project's terminal and the side sessions'), but under the one the cursor is in: the
---user types there. Does nothing when `win` is not a float duet opened, or is the only one.
---@param win integer
function M.raise(win)
  local others = is_float(win) and M.of(win) == "float" and other_floats(win) or {}
  if #others == 0 then
    return
  end
  local current = vim.api.nvim_get_current_win()
  local order = { win }
  for _, other in ipairs(others) do
    table.insert(order, other == current and 1 or #order + 1, other)
  end
  for i, float in ipairs(order) do
    vim.api.nvim_win_set_config(float, { zindex = ZINDEX_TOP + 1 - i })
  end
end

---Whether `win`, a session's window, is a float under another session's float (see M.raise()).
---@param win integer
---@return boolean
function M.covered(win)
  local top = other_floats(win)[1]
  return top ~= nil and is_float(win) and M.of(win) == "float" and zindex(top) > zindex(win)
end

---Cells two ranges share.
---@param start integer
---@param length integer
---@param other_start integer
---@param other_length integer
---@return integer
local function shared(start, length, other_start, other_length)
  return math.max(0, math.min(start + length, other_start + other_length) - math.max(start, other_start))
end

---Whether another session's float lies over most of `win`, a session's window that is not a float:
---with the default sizes, a side session's float over the project's split.
---@param win integer
---@return boolean
function M.behind_float(win)
  if is_float(win) then
    return false
  end
  local row, col = unpack(vim.api.nvim_win_get_position(win))
  local height, width = vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_width(win)
  for _, float in ipairs(other_floats(win)) do
    local float_row, float_col = unpack(vim.api.nvim_win_get_position(float))
    local rows = shared(row, height, float_row, vim.api.nvim_win_get_height(float))
    local cols = shared(col, width, float_col, vim.api.nvim_win_get_width(float))
    if rows * cols * 2 > height * width then
      return true
    end
  end
  return false
end

---Make `win`, a session's window, the one terminal split of the tab: `hide` closes the others,
---then the split gets its size (see fit_split()), and the windows beside it share the room that
---leaves in proportion to their sizes before: before the split opened, for one M.open() just
---opened, else before `hide`. Neovim gives a closed split's room to the frame next to it only,
---and a split that grows takes its room from there. A window that is not a duet split is only
---fitted (nothing to do).
---@param win integer
---@param hide fun()
function M.take_screen(win, hide)
  local axis, before
  if opened and opened.win == win then
    axis, before = opened.axis, opened.before
  elseif not is_float(win) and vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
    axis = split_axis(win)
    before = axis and edge_frames(axis)
  end
  opened = nil
  hide()
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local cfg, editor = config(), editor_size()
  fit_split(win, cfg, editor)
  if before then
    ---@cast axis -? -- set with `before`
    share_room(axis, before)
    -- Should Neovim have taken cells from the split after all, it gets its size back.
    fit_split(win, cfg, editor)
  end
end

---The editor area windows can use now, as the terminal's floats are sized by (also used
---by duet.show's floats).
---@return duet.EditorSize
function M.editor_size()
  return editor_size()
end

---Size of the window the configured layout opens, for a terminal started without one (see
---duet.terminal.size.layout_size()).
---@param layout? "float"|"right"|"left"|"bottom" instead of `terminal.layout`
---@return integer width
---@return integer height
function M.hidden_size(layout)
  local cfg = config()
  return size.layout_size(layout or cfg.layout, cfg, editor_size())
end

---Drop the split state duet keeps on a window (see `record_size()`), once its terminal has
---left it, so the window is not sized as a split later. The terminal buffer keeps its hand
---size.
---@param win integer
function M.forget(win)
  vim.w[win].duet_layout = nil
  vim.w[win].duet_size = nil
  vim.w[win].duet_room = nil
  vim.w[win].duet_hand = nil
end

---Give terminal `to` the size the user gave the split of terminal `from` by hand, for a
---session that takes over from another (a restart). Does nothing when `from` has none or is
---gone.
---@param from integer
---@param to integer
function M.carry(from, to)
  if vim.api.nvim_buf_is_valid(from) and vim.api.nvim_buf_is_valid(to) then
    vim.b[to].duet_hand = vim.b[from].duet_hand
  end
end

---Create the autocmds that keep terminal windows sized, in `group`: VimResized sizes them
---again, WinResized tells resizes by hand from Neovim's, and WinEnter notes a window
---Neovim is about to enlarge.
---@param group integer
function M.autocmds(group)
  augroup = group
  -- A new group has none of the old one's autocmds, a pending SafeState among them.
  pending, clearing = {}, false
  note_windows()
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    desc = "duet: resize agent terminals",
    callback = function()
      relayout()
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: remember agent terminals resized by hand, follow changes in the room",
    callback = on_win_resized,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    desc = "duet: tell window enlargement from resizes by hand",
    callback = on_win_enter,
  })
end

return M
