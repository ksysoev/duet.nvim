---@brief A walkthrough's step markers (duet.review.walkthrough): what it draws in the diff's
--- windows, and keeps in line there. Each step on the file shown has a marker at its first line,
--- in the diff window of its side: a sign and a virtual line above, `<sign> step 1.2: <title>`
--- (the current step's: its attention and reason after its title, then its note, wrapped to its
--- window's text width), the steps on one line in one mark; above the title of a group's first
--- step on code, the group's heading. The note and a group's summary have their inline markdown
--- drawn (duet.review.markdown, review.walkthrough.markdown): its markers hidden, each span's
--- DuetMarkdown* group over the note's or the summary's. The other window gets blank lines in
--- line with them, through a Pad of the walkthrough's own (duet.review.pad), and, above the first
--- lines, where the pad draws none, blank lines of its own and a scroll sync that keeps both
--- windows in line there.
--- The markers are drawn again when a window's text width changes, through the owner's `redraw`.
---
--- The markers reach the review only through their target (duet.walkthrough.MarkersTarget): the
--- view's windows, `across`, `fit` and `layer`, where each step is now (read only: the owner
--- tracks the steps' lines), the position and the file shown. They require neither the
--- walkthrough nor the review session.

local M = {}

-- The priority of a marker's sign: below an annotation's (the default, 4096), so a line with both
-- shows the annotation's in a sign column of one sign.
local MARKER_PRIORITY = 100

-- The indent of the current step's note under its title, and the least width it is wrapped to.
local NOTE_INDENT = "  "
local NOTE_MIN_WIDTH = 20

-- The keys of the mouse wheel that scroll the window under the mouse, as Neovim reads them.
local WHEEL = {} ---@type table<string, true>
for _, mod in ipairs({ "", "S-", "C-" }) do
  for _, dir in ipairs({ "Up", "Down" }) do
    WHEEL[vim.keycode(("<%sScrollWheel%s>"):format(mod, dir))] = true
  end
end

---The width of the text area of `win`: without the sign, number and fold columns.
---@param win integer
---@return integer
local function text_width(win)
  local info = vim.fn.getwininfo(win)[1]
  return info.width - info.textoff
end

---Draw the extmarks of `namespace` in `wins` only, not in other windows of the file's own
---buffer (as the annotations; nvim__ns_set is experimental: without it, in every window).
---@param namespace integer
---@param wins integer[]
function M.scope(namespace, wins)
  if vim.api.nvim__ns_set then
    local ok, err = pcall(vim.api.nvim__ns_set, namespace, { wins = wins })
    if not ok then
      require("duet.log").debug("walkthrough: extmarks in every window: %s", err)
    end
  end
end

---The rows of `win` from line `first` to line `last`: the lines, the virtual and filler lines
---between them and those above `first`.
---@param win integer
---@param first integer
---@param last integer
---@return integer
local function rows_of(win, first, last)
  return vim.api.nvim_win_text_height(win, { start_row = first - 1, end_row = last - 1 }).all
end

---The rows of line `line` of `win` alone, and those above it (virtual and filler lines).
---@param win integer
---@param line integer
---@return integer own
---@return integer above
local function line_rows(win, line)
  local own = vim.api.nvim_win_text_height(win, { start_row = line - 1, start_vcol = 0, end_row = line - 1 }).all
  return own, rows_of(win, line, line) - own
end

---How many virtual lines `win`'s buffer has above its first line.
---@param win integer
---@return integer
local function above_first(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local above = 0
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { 0, 0 }, { 0, -1 }, { details = true })) do
    local details = m[4] or {}
    if details.virt_lines and details.virt_lines_above then
      above = above + #details.virt_lines
    end
  end
  return above
end

---A window's scroll as sync_top() records it: its top line and filler rows.
---@param view vim.fn.winsaveview.ret
---@return string
local function scroll_of(view)
  return view.topline .. ":" .. view.topfill
end

---Whether `win` was scrolled (`event`: a WinScrolled's |v:event|), and not by sync_top() (`last`:
---what it last scrolled each window to).
---@param win integer
---@param event table<string, any>|nil
---@param last table<integer, string>
---@param views table<integer, vim.fn.winsaveview.ret>
---@return boolean
local function scrolled_now(win, event, last, views)
  local change = (event or {})[tostring(win)]
  return type(change) == "table" and (change.topline ~= 0 or change.topfill ~= 0) and last[win] ~= scroll_of(views[win])
end

---@class duet.walkthrough.MarkerLine
---@field buf integer
---@field win integer
---@field row integer
---@field virt table[]   -- the virtual lines of its steps, in step order (the current step's: its title, its note)
---@field steps integer[] -- its steps' positions
---@field current boolean -- the current step is one of them
---@field wraps boolean   -- a line of it depends on its window's text width: wrapped, or a suffix that may not fit

---Add `text` (a first chunk) to `entry` and `suffix` after it, in `suffix_hl` (else `line_hl`):
---on its line when it fits the text of `win`, else under it, wrapped to `width` as a note is.
---@param entry duet.walkthrough.MarkerLine
---@param win integer
---@param width integer
---@param text string
---@param line_hl string
---@param suffix string
---@param suffix_hl? string
local function add_line(entry, win, width, text, line_hl, suffix, suffix_hl)
  local chunks = { { text, line_hl } }
  entry.virt[#entry.virt + 1] = chunks
  entry.wraps = entry.wraps or suffix ~= ""
  if suffix ~= "" and vim.fn.strdisplaywidth(text .. suffix) <= text_width(win) then
    chunks[2] = { suffix, suffix_hl or line_hl }
  elseif suffix ~= "" then
    -- Cut at the window's edge on its line: under it, wrapped as the note is.
    for _, piece in ipairs(require("duet.buf").wrap(vim.trim(suffix), width)) do
      entry.virt[#entry.virt + 1] = { { NOTE_INDENT .. piece, suffix_hl or line_hl } }
    end
  end
end

-- A failure of the markdown rendering was logged: once only, as every draw would fail alike.
local markdown_failed = false

---The rows of `lines` with their inline markdown drawn (duet.review.markdown), wrapped to
---`width`; nil when the option is off, or the rendering failed (logged, the first time only).
---@param lines string[]
---@param width integer
---@return duet.markdown.Row[]|nil
local function markdown_rows(lines, width)
  if not require("duet.config").get().review.walkthrough.markdown then
    return nil
  end
  local rows, err = require("duet.review.markdown").render(lines, width)
  if not rows and not markdown_failed then
    markdown_failed = true
    require("duet.log").warn("walkthrough: markdown drawn as plain text: %s", err)
  end
  return rows
end

---Add `lines` to `entry`, wrapped to `width` and indented as a note is, in `hl`; with
---`markdown`, their inline markdown drawn (the option on), each span's group over `hl`.
---@param entry duet.walkthrough.MarkerLine
---@param lines string[]
---@param width integer
---@param hl string
---@param markdown? boolean
local function add_wrapped(entry, lines, width, hl, markdown)
  if #lines == 0 then
    return
  end
  entry.wraps = true
  local rows = markdown and markdown_rows(lines, width)
  if not rows then
    for _, piece in ipairs(require("duet.buf").wrap(table.concat(lines, "\n"), width)) do
      entry.virt[#entry.virt + 1] = { { NOTE_INDENT .. piece, hl } }
    end
    return
  end
  for _, row in ipairs(rows) do
    local chunks = {} ---@type table[]
    if row[1][2] then
      chunks[1] = { NOTE_INDENT, hl }
    end
    for i, run in ipairs(row) do
      local text = (i == 1 and not run[2]) and NOTE_INDENT .. run[1] or run[1]
      -- The span's groups over the base: { base, group }, or { base, outer, …, inner } nested.
      local groups = run[2]
      local chunk_hl = hl ---@type string|string[]
      if type(groups) == "table" then
        chunk_hl = vim.list_extend({ hl }, groups)
      elseif groups then
        chunk_hl = { hl, groups }
      end
      chunks[#chunks + 1] = { text, chunk_hl }
    end
    entry.virt[#entry.virt + 1] = chunks
  end
end

---The diff's windows, as the view gives them: `old` and `new`, either missing.
---@alias duet.walkthrough.Windows { old: integer|nil, new: integer|nil }

---What the markers reach of the walkthrough and its review: the owner gives it.
---@class duet.walkthrough.MarkersTarget
---@field windows fun(): duet.walkthrough.Windows|nil the diff's windows; nil while the review is not open
---@field across duet.review.Across the view's across() (duet.review.Pad)
---@field fit duet.review.Fit the view's fit() (duet.review.Pad)
---@field layer fun(): duet.review.Layer|nil the view's filler layer (duet.review.Pad)
---@field at fun(k: integer): { line?: integer, end_line?: integer } where step `k` is now (read only)
---@field current fun(): integer, string|nil the position (0 the overview, k the k-th step) and the file the view shows (nil before the first)
---@field redraw fun() draw the markers again, the owner's way (with what it does around them), when a window's text width changed

---A walkthrough's step markers in the diff's windows, and what keeps the windows in line with
---them: the pad, the blank lines above a window's first line and the scroll sync there.
---@class duet.walkthrough.Markers
---@field walk duet.walkthrough.Walkthrough
---@field steps duet.walkthrough.Step[]
---@field target duet.walkthrough.MarkersTarget
---@field ns integer the markers' extmarks
---@field marked table<integer, true> the buffers the markers are drawn in
---@field scrolled table<integer, string> what show_above_first() last scrolled each window up to, by window
---@field widths table<integer, integer> the text width of each diff window when the markers were last drawn, by window: the current step's note is wrapped to it
---@field wrapped boolean whether the markers last drawn have something to wrap: the current step's note, a group's summary, or an attention and reason (on the title's or a group's name line, or under it, by the width)
---@field top_ns integer the blank lines above the first line of the other diff window, in line with the markers at the top of one, where the pad draws none (above its first line, and among the lines the other window only has filler lines for above its own first line); sync_top() keeps the windows scrolled alike above them
---@field top_bufs table<integer, true> the buffers those blank lines are in
---@field top table<integer, integer>|nil while the diff's two windows have such a marker, each window's first line in line with one of the other (its anchor, by window: 1, or the line after those lines)
---@field wheeled integer|nil the diff window the last key typed scrolled with the mouse wheel, if it was one: the window sync_top() follows, on its next run only
---@field synced table<integer, string> what sync_top() last scrolled a window to, by window, until its next run: not a scroll of the user's
---@field pad duet.review.Pad the blank lines in the other window in line with the markers, after an annotation's text drawn there (the view's fit()), else in a mark of their own
---@field rewrap_pending boolean a rewrap() scheduled after a WinResized
---@field sync_failed boolean a sync_top() on a scroll failed (logged, the first only)
local Markers = {}
Markers.__index = Markers
M.Markers = Markers

---The markers of `steps` (model.steps(walk)) of walkthrough number `nth` (its namespaces'
---names), drawn through `target`; nothing drawn yet.
---@param walk duet.walkthrough.Walkthrough
---@param steps duet.walkthrough.Step[]
---@param nth integer
---@param target duet.walkthrough.MarkersTarget
---@return duet.walkthrough.Markers
function Markers.new(walk, steps, nth, target)
  local self = setmetatable({
    walk = walk,
    steps = steps,
    target = target,
    marked = {},
    scrolled = {},
    widths = {},
    wrapped = false,
    top_bufs = {},
    synced = {},
    rewrap_pending = false,
    sync_failed = false,
  }, Markers)
  self.ns = vim.api.nvim_create_namespace("duet.walkthrough.steps." .. nth)
  self.top_ns = vim.api.nvim_create_namespace("duet.walkthrough.top." .. nth)
  self.pad = require("duet.review.pad").Pad.new(target.across, target.fit, target.layer)
  return self
end

---The diff's windows while the review is open and shows a file, else nil.
---@return duet.walkthrough.Windows|nil
function Markers:windows()
  local _, path = self.target.current()
  return path and self.target.windows() or nil
end

function Markers:clear_top()
  for buf in pairs(self.top_bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.top_ns, 0, -1)
    end
  end
  self.top_bufs = {}
  self.top = nil
  self.synced = {}
end

---Remove everything drawn: the pad, the blank lines above the first lines and the markers.
function Markers:clear()
  self.pad:clear()
  self:clear_top()
  for buf in pairs(self.marked) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
    end
  end
  self.marked = {}
end

---How many lines the markers have above the first `upto` lines of `win`'s buffer.
---@param win integer
---@param upto integer
---@return integer
function Markers:top_rows(win, upto)
  local buf = vim.api.nvim_win_get_buf(win)
  local rows = 0
  local marks = vim.api.nvim_buf_get_extmarks(buf, self.ns, { 0, 0 }, { upto - 1, -1 }, { details = true })
  for _, m in ipairs(marks) do
    rows = rows + #((m[4] or {}).virt_lines or {})
  end
  return rows
end

---Scroll `win` up to the lines above its first one (the markers there), when it shows the
---first line at its top: Neovim shows them only scrolled up to. Once per window, file and count
---of those lines, so a scroll of the user's stays on the next step's draw; with `force` (a move
---to a step there), again.
---@param win integer
---@param force? boolean
function Markers:show_above_first(win, force)
  local buf = vim.api.nvim_win_get_buf(win)
  local above = above_first(win)
  local _, path = self.target.current()
  local key = ("%s\n%d\n%d"):format(path or "", buf, above)
  if not force and self.scrolled[win] == key then
    return
  end
  vim.api.nvim_win_call(win, function()
    local view = vim.fn.winsaveview()
    if view.topline == 1 and above > 0 then
      self.scrolled[win] = key
      view.topfill = above + vim.fn.diff_filler(1)
      vim.fn.winrestview(view)
    end
  end)
end

---Scroll up to the markers above the first line, as a move to a step whose range starts at
---line `first` of `win` does when that line is at the top (the anchor line, else the first):
---`win`, and the other window of `wins` (the diff's) to its blank lines in line with the markers
---there (draw_top()).
---@param win integer
---@param first integer
---@param wins duet.walkthrough.Windows
function Markers:reveal(win, first, wins)
  local top = self.top
  if first > (top and top[win] or 1) then
    return
  end
  for _, other in pairs(wins) do
    if top and other ~= win and vim.api.nvim_win_is_valid(other) then
      self:show_above_first(other, true)
    end
  end
  self:show_above_first(win, true)
end

---The rows `win` shows above its anchor line with the view `view`, or nil when it is scrolled
---past that line.
---@param win integer
---@param view vim.fn.winsaveview.ret
---@return integer|nil
function Markers:shown_above(win, view)
  local anchor = self.top and self.top[win]
  if not anchor or view.topline > anchor then
    return nil
  end
  local rows = view.topfill
  if view.topline < anchor then
    local _, above = line_rows(win, view.topline)
    rows = rows + rows_of(win, view.topline, anchor) - above - (line_rows(win, anchor))
  end
  return rows
end

---The scroll of `win` that shows `rows` rows above its anchor line (all of them at most).
---@param win integer
---@param rows integer
---@return { topline: integer, topfill: integer }
function Markers:scroll_for(win, rows)
  local line = self.top and self.top[win] or 1
  -- The rows above the anchor line with `line` at the top and none of the rows above it.
  local below = 0
  while true do
    local _, above = line_rows(win, line)
    if rows <= below + above or line == 1 then
      return { topline = line, topfill = math.max(0, math.min(rows - below, above)) }
    end
    line = line - 1
    below = below + above + (line_rows(win, line))
  end
end

---The diff windows sync_top() works on, `old` and `new`: nil unless both are valid and have an
---anchor that is still a line of their buffer.
---@return integer|nil old
---@return integer|nil new
function Markers:top_windows()
  local top = self.top
  local wins = top and self:windows()
  if not (top and wins) then
    return nil
  end
  local old, new = wins.old, wins.new
  if not (old and new and top[old] and top[new]) then
    return nil
  end
  if not (vim.api.nvim_win_is_valid(old) and vim.api.nvim_win_is_valid(new)) then
    return nil
  end
  -- An anchor past the end of its buffer (lines joined or deleted since draw_top(), e.g. in
  -- Insert mode): nothing for this scroll. The next `relined` or `shown` sets the anchors again.
  for _, win in ipairs({ old, new }) do
    if top[win] > vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)) then
      return nil
    end
  end
  return old, new
end

---The window sync_top() follows and the one it scrolls: the one the mouse wheel just scrolled
---(`by_wheel`), else the current one, else the current step's; the other one when it alone was
---scrolled, and not to its filler lines only (`fillers`), as diff mode does.
---@param old integer
---@param new integer
---@param views table<integer, vim.fn.winsaveview.ret>
---@param fillers table<integer, integer>
---@param event table<string, any>|nil
---@param last table<integer, string>
---@param by_wheel integer|nil
---@return integer lead
---@return integer follower
function Markers:sync_lead(old, new, views, fillers, event, last, by_wheel)
  local cur = vim.api.nvim_get_current_win()
  local pos, path = self.target.current()
  local step = self.steps[pos]
  local lead = new
  if by_wheel and (by_wheel == old or by_wheel == new) and scrolled_now(by_wheel, event, last, views) then
    lead = by_wheel
  elseif cur == old or cur == new then
    lead = cur
  elseif step and step.file == path and step.side == "-" then
    lead = old
  end
  ---@cast lead integer
  local follower = lead == old and new or old
  if
    lead ~= by_wheel
    and not scrolled_now(lead, event, last, views)
    and scrolled_now(follower, event, last, views)
    and views[follower].topfill ~= fillers[follower]
  then
    lead, follower = follower, lead
  end
  return lead, follower
end

---Keep the diff's two windows scrolled alike above their anchor lines, while both show them
---and a marker is at the top of one (draw_top()): diff mode gives the window it syncs only its
---filler lines, which would hide a note or the blank lines in line with it, and put the sides
---out of line. The window to follow is the one the mouse wheel just scrolled (the wheel
---scrolls the window under the mouse alone, also to its filler lines only), else the current
---one, else the current step's; the other one when it alone was scrolled (`event`: a
---WinScrolled's |v:event|), and not to its filler lines only, as diff mode does (also after a
---scroll of the current window by sync_top() itself). So a scroll of the user's is not undone.
---Nothing while an anchor is no longer a line of its buffer (an edit since draw_top()).
---@param event? table<string, any>
function Markers:sync_top(event)
  local last, by_wheel = self.synced, self.wheeled
  self.synced, self.wheeled = {}, nil
  local old, new = self:top_windows()
  if not (old and new) then
    return
  end
  local views, fillers = {}, {} ---@type table<integer, vim.fn.winsaveview.ret>, table<integer, integer>
  for _, win in ipairs({ old, new }) do
    vim.api.nvim_win_call(win, function()
      views[win] = vim.fn.winsaveview()
      fillers[win] = vim.fn.diff_filler(views[win].topline)
    end)
  end
  local lead, follower = self:sync_lead(old, new, views, fillers, event, last, by_wheel)
  -- As many rows above the lines in line in both.
  local rows = self:shown_above(lead, views[lead])
  if not (rows and self:shown_above(follower, views[follower])) then
    return
  end
  local want = self:scroll_for(follower, rows)
  if want.topline ~= views[follower].topline or want.topfill ~= views[follower].topfill then
    vim.api.nvim_win_call(follower, function()
      vim.fn.winrestview(want)
    end)
    self.synced[follower] = want.topline .. ":" .. want.topfill
  end
end

---Keep the diff's two windows in line below the markers at the top of one, where the pad draws
---no blank lines for them: above its first line, and among the lines the other window has only
---filler lines for above its own first line (lines added, or deleted, at the top of the file).
---The other window gets as many blank lines above its first line (less its own markers at its
---top), and both are scrolled alike. A window shows the lines above its first one only as far as
---it is scrolled up to them ('topfill'), and diff mode syncs the other window's to its filler
---lines only, so sync_top() puts it back.
---@param wins duet.walkthrough.Windows
function Markers:draw_top(wins)
  self:clear_top()
  local old, new = wins.old, wins.new
  if not (old and new and vim.api.nvim_win_is_valid(old) and vim.api.nvim_win_is_valid(new)) then
    return
  end
  -- Each window's first line in line with a line of the other: after the lines the other has
  -- its filler lines above its first line for (none without `filler` in 'diffopt').
  local filler = vim.tbl_contains(vim.split(vim.o.diffopt, ","), "filler")
  local anchors = {} ---@type table<integer, integer>
  local paired = true
  for win, other in pairs({ [old] = new, [new] = old }) do
    anchors[win] = 1
      + (filler and vim.api.nvim_win_call(other, function()
        return vim.fn.diff_filler(1)
      end) or 0)
    paired = paired and anchors[win] <= vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  end
  if not paired or (anchors[old] > 1 and anchors[new] > 1) then
    -- No line in line with the other's first one: the first lines, as they are.
    anchors = { [old] = 1, [new] = 1 }
  end
  local rows = { [old] = self:top_rows(old, anchors[old]), [new] = self:top_rows(new, anchors[new]) }
  if rows[old] == 0 and rows[new] == 0 then
    return
  end
  self.top = anchors
  local blank_hl = require("duet.review.pad").BLANK
  for win, other in pairs({ [old] = new, [new] = old }) do
    local blank = {}
    for i = 1, rows[other] - rows[win] do
      blank[i] = { { "", blank_hl } }
    end
    if #blank > 0 then
      local buf = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_extmark(buf, self.top_ns, 0, 0, { virt_lines = blank, virt_lines_above = true })
      self.top_bufs[buf] = true
    end
  end
  M.scope(self.top_ns, { old, new })
  self:show_above_first(old)
  self:show_above_first(new)
  self:sync_top()
end

---Draw the pad of the markers drawn (only), e.g. again once the sides pair other lines.
function Markers:draw_pad()
  local wins = self:windows()
  if not wins then
    return
  end
  self.pad:draw(self.ns, vim.tbl_values({ old = wins.old, new = wins.new }))
  self:draw_top(wins)
end

---The lines of the diff windows `wins` with step markers, where the steps on the file shown are
---now (target.at(k); a step past the end of the buffer at its last line), in the order of their
---first step. The current step's title has its attention and reason after it, in a chunk of its
---own, and its note's lines follow it, wrapped to its window's text width: before the title of
---the next step on that line. Above the title of a group's first step on code, the group's
---heading (model.heading()): its name line, with the group's attention and reason, and, while
---that step is the current one, its summary, wrapped as the note is.
---@param wins duet.walkthrough.Windows
---@return duet.walkthrough.MarkerLine[]
function Markers:marker_lines(wins)
  local model = require("duet.review.walkthrough.model")
  local sign = require("duet.config").get().review.walkthrough.sign
  local pos, path = self.target.current()
  local note = model.note(self.walk, pos)
  local lines = {} ---@type duet.walkthrough.MarkerLine[]
  local line_of = {} ---@type table<string, integer>
  for k, step in ipairs(self.steps) do
    local line = step.file == path and self.target.at(k).line or nil
    local win = line and wins[step.side == "-" and "old" or "new"]
    if line and win and vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      local row = math.min(line, vim.api.nvim_buf_line_count(buf)) - 1
      local key = buf .. ":" .. row
      if not line_of[key] then
        lines[#lines + 1] = { buf = buf, win = win, row = row, virt = {}, steps = {}, current = false, wraps = false }
        line_of[key] = #lines
      end
      local entry = lines[line_of[key]]
      local hl = k == pos and "DuetWalkthroughStepCurrent" or "DuetWalkthroughStep"
      local width = math.max(NOTE_MIN_WIDTH, text_width(win) - #NOTE_INDENT)
      -- The group's heading, above the title of its first step on code: its name, and its
      -- summary while that step is the current one.
      local heading = model.heading(self.walk, k, pos)
      if heading then
        add_line(entry, win, width, heading.name, "DuetWalkthroughGroup", heading.suffix, heading.suffix_hl)
        add_wrapped(entry, heading.summary, width, "DuetWalkthroughSummary", true)
      end
      local title = ("%s step %d.%d: %s"):format(sign, step.group, step.index, step.title)
      if k == pos and note then
        add_line(entry, win, width, title, hl, note.suffix, note.suffix_hl)
        -- A context step's note starts with the context line: duet's own text, not parsed.
        local body = note.lines
        if step.context and body[1] == model.CONTEXT_NOTE then
          add_wrapped(entry, { body[1] }, width, "DuetWalkthroughNote")
          body = vim.list_slice(body, 2)
        end
        add_wrapped(entry, body, width, "DuetWalkthroughNote", true)
      else
        entry.virt[#entry.virt + 1] = { { title, hl } }
      end
      entry.steps[#entry.steps + 1] = k
      entry.current = entry.current or k == pos
    end
  end
  return lines
end

---Draw the markers of the steps on the file shown, each in the diff window of its side, the
---current step's with its own highlight, after clearing what was drawn. The steps on one line
---share one mark, their virtual lines in step order: Neovim keeps no order among marks at one
---place (#518). Gives the lines drawn (none while the review is not open or shows no file).
---@return duet.walkthrough.MarkerLine[]
function Markers:draw()
  self:clear()
  self.widths = {}
  self.wrapped = false
  local wins = self:windows()
  if not wins then
    return {}
  end
  for _, win in pairs(wins) do
    if vim.api.nvim_win_is_valid(win) then
      self.widths[win] = text_width(win)
    end
  end
  local sign = require("duet.config").get().review.walkthrough.sign
  local drawn_in = {} ---@type table<integer, true>
  -- The windows with a marker above their first line.
  local at_top = {} ---@type table<integer, true>
  local lines = self:marker_lines(wins)
  for _, entry in ipairs(lines) do
    vim.api.nvim_buf_set_extmark(entry.buf, self.ns, entry.row, 0, {
      sign_text = sign,
      sign_hl_group = entry.current and "DuetWalkthroughStepCurrent" or "DuetWalkthroughStep",
      virt_lines = entry.virt,
      virt_lines_above = true,
      priority = MARKER_PRIORITY,
    })
    self.marked[entry.buf] = true
    self.wrapped = self.wrapped or entry.wraps
    drawn_in[entry.win] = true
    if entry.row == 0 then
      at_top[entry.win] = true
    end
  end
  M.scope(self.ns, vim.tbl_keys(drawn_in))
  self:draw_pad()
  -- A marker above the first line shows only scrolled up to: so it is, in a window at its top
  -- (after the annotations of the file shown are drawn, whose lines there count too).
  for win in pairs(at_top) do
    self:show_above_first(win)
  end
  return lines
end

---Whether the markers drawn in `buf` are no longer one mark per line of its steps, with the
---lines of its steps: an edit typed there (lines deleted, an undo) put steps on one line, or
---apart, while their marks moved as extmarks do.
---@param buf integer
---@return boolean
function Markers:stale(buf)
  local wins = self:windows()
  if not (wins and vim.api.nvim_buf_is_valid(buf)) then
    return false
  end
  local want, have = {}, {} ---@type table<integer, integer>, table<integer, integer>
  for _, entry in ipairs(self:marker_lines(wins)) do
    if entry.buf == buf then
      want[entry.row] = #entry.virt
    end
  end
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, self.ns, 0, -1, { details = true })) do
    if have[mark[2]] then
      return true
    end
    have[mark[2]] = #((mark[4] or {}).virt_lines or {})
  end
  return not vim.deep_equal(want, have)
end

---Draw the markers again (the target's redraw()) when the text width of a diff window is no
---longer the one they were drawn for: the current step's note is wrapped to it (and the pad
---follows its rows). Nothing to do where nothing is wrapped (no note, summary, attention or
---reason drawn: titles and name lines only).
function Markers:rewrap()
  local wins = self.wrapped and self:windows()
  if not wins then
    return
  end
  for _, win in pairs(wins) do
    if vim.api.nvim_win_is_valid(win) and self.widths[win] ~= text_width(win) then
      self.target.redraw()
      return
    end
  end
end

---Whether the diff's windows are in the current tab.
---@return boolean
function Markers:in_current_tab()
  for _, win in pairs(self.target.windows() or {}) do
    if vim.api.nvim_win_is_valid(win) then
      return vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
    end
  end
  return false
end

---An OptionSet of `option` (the number, fold, sign or status column's): the note wrapped again
---for the text area they leave.
---@param option string
function Markers:on_option_set(option)
  self:rewrap()
  if option == "statuscolumn" and self.wrapped and self:in_current_tab() then
    -- As wide as its text: known once the window is drawn with it. Only for a note that is
    -- wrapped, in the current tab: the option is set in any window, and a redraw is not free.
    vim.schedule(function()
      if self.target.windows() then
        pcall(vim.cmd.redraw)
        self:rewrap()
      end
    end)
  end
end

---A WinResized of `windows`: the current step's note is wrapped to its window's text width,
---again when it changes (a resize, the panel hidden or shown). On a later turn, after the
---annotator's own WinResized has wrapped the annotations again, whose rows the markers' pad is
---drawn against.
---@param windows integer[]
function Markers:on_resized(windows)
  local wins = self.target.windows()
  if self.rewrap_pending or not wins then
    return
  end
  for _, win in ipairs(windows) do
    if win == wins.old or win == wins.new then
      self.rewrap_pending = true
      vim.schedule(function()
        self.rewrap_pending = false
        self:rewrap()
      end)
      return
    end
  end
end

---A WinScrolled (`event`: its |v:event|): the diff's windows scrolled alike to the markers
---above their first lines. Never an error on a scroll: logged, the first only (one would come
---with every scroll).
---@param event table<string, any>
function Markers:on_scrolled(event)
  local ok, why = pcall(self.sync_top, self, event)
  if not ok and not self.sync_failed then
    self.sync_failed = true
    require("duet.log").warn("walkthrough: windows not scrolled alike: %s", why)
  end
end

---A key typed: a mouse wheel over a diff window that is not the current one scrolls it alone,
---and sync_top() follows it. Any other key: no longer.
---@param key string
function Markers:on_key(key)
  self.wheeled = nil
  if self.top and WHEEL[key] then
    local win = vim.fn.getmousepos().winid
    self.wheeled = self.top[win] and win or nil
  end
end

return M
