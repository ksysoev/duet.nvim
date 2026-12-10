---@brief A walkthrough on a review view (|duet-tools-walkthrough|): the agent's tour of its
--- changes (duet.review.walkthrough.model) shown on a review session (duet.review.session) of
--- them. The panel lists the overview, the groups and their steps in the order given; the view's
--- description shows the overview, or the current step when it has no line (a text step, one on
--- a whole file), and nothing for a step on code, whose note is in the diff. It opens at the overview on the first
--- step's file (of the first step that names one), the panel focused. The step keys
--- (|duet-config-review-walkthrough|, `]s` and `[s` by default) move through the steps, each
--- showing its file at its range, marked by the line number of every line of it
--- (DuetWalkthroughRangeNr) where 'number' or 'relativenumber' is on in the review's window, else
--- by a sign-column bar `▎` in DuetWalkthroughRangeNr's colours on every line of it, read again
--- on an OptionSet of either; no background on its text, which the diff's colours keep
--- (DuetWalkthroughRangeLine, empty by default, on the text of every line: an underline a user
--- opts into); a context step's file, not in
--- the diff, read-only in one pane, its label marked ` [context]`); `<CR>` on a panel entry
--- goes to it (a click too, the focus staying in the panel), and `r` marks a step reviewed. The
--- group keys (`]g` and `[g` by default) go to the first step of the next and the previous
--- group, and `gR` marks every step of a group reviewed (or not), the group's panel line too.
--- The range is marked while the view shows the current step's file (another file shown by
--- any key, it goes; back on that file, it comes back), in the review's window only. Each step
--- on the file shown has a marker at its first
--- line, in the diff window of its side: a sign and a virtual line above, `<sign> step 1.2: <title>`
--- (|duet-config-review-walkthrough-sign|; DuetWalkthroughStep, the current step's
--- DuetWalkthroughStepCurrent), in an extmark namespace of the walkthrough's own, so the markers
--- are never annotations. The current step's marker is its title, with its attention and reason
--- after it (` [focus: <reason>]`, the step's, else its group's; under the title, wrapped as the
--- note is, when the title's line has no room for them), then its note
--- (DuetWalkthroughNote): `Not in the diff, shown for context.` for a context step and its body,
--- line breaks kept, indented and wrapped at spaces to the width of the window's text area, and
--- again when that width changes (WinResized, the number, fold, sign and status columns'
--- options); the other steps keep their title line. Above the title of a group's first step on
--- code (a file and a line), whichever step is current, the group's name line, `Group 2/4:
--- <title>` with the group's attention and reason (DuetWalkthroughGroup), and under it, while
--- that step is the current one, the group's summary, wrapped as the note is
--- (DuetWalkthroughSummary).
--- Blank lines in the other window keep the sides in line with them
--- (duet.review.pad), drawn again when the sides may pair other lines (the session's `relined`:
--- an edit of the file's own buffer, another 'diffopt'). Above the first line, and among the
--- lines the other window has only filler lines for above its own first line (lines added or
--- deleted at the top of the file), where the pad draws none, the walkthrough draws them itself,
--- above the other window's first line, and keeps both windows scrolled alike there (WinScrolled;
--- it follows the window the user scrolled, the one under a mouse wheel too). They go when the
--- walkthrough ends.
--- A step on the file's own buffer follows the edits made to it in the review (typed, in Normal
--- or Insert mode): its marker, its range and the line a step key goes to move with its lines
--- (an extmark of its own tracks them while its file is shown); one whose lines are deleted goes
--- to the nearest line. The file read again from disk (|:checktime|) keeps each step's line number.
--- Annotations are the review's, handed over as any review's are (the session's `q`, `Q`, `O`).

local M = {}

-- How many walkthroughs have opened: each has namespaces of its own for its markers and its
-- current step's range highlight, drawn in its view's windows only.
local opened = 0

-- The priority of a marker's sign: below an annotation's (the default, 4096), so a line with both
-- shows the annotation's in a sign column of one sign.
local MARKER_PRIORITY = 100

-- The indent of the current step's note under its title, and the least width it is wrapped to.
local NOTE_INDENT = "  "
local NOTE_MIN_WIDTH = 20

---The width of the text area of `win`: without the sign, number and fold columns.
---@param win integer
---@return integer
local function text_width(win)
  local info = vim.fn.getwininfo(win)[1]
  return info.width - info.textoff
end

-- The range's bar, in a window without line numbers, and its sign's priority: below a marker's
-- and an annotation's, so a line the range shares with either shows theirs in a sign column of
-- one sign.
local RANGE_BAR = "▎"
local RANGE_PRIORITY = 10

-- The keys of the mouse wheel that scroll the window under the mouse, as Neovim reads them.
local WHEEL = {} ---@type table<string, true>
for _, mod in ipairs({ "", "S-", "C-" }) do
  for _, dir in ipairs({ "Up", "Down" }) do
    WHEEL[vim.keycode(("<%sScrollWheel%s>"):format(mod, dir))] = true
  end
end

---DuetWalkthroughRangeNr's default: Visual's attributes, with Normal's foreground where Visual
---has a background but no foreground. A number highlight is drawn over LineNr, and the default
---colorschemes' Visual background is LineNr's foreground: a link to Visual hides the numbers.
---@return vim.api.keyset.highlight
local function range_nr()
  local visual = vim.api.nvim_get_hl(0, { name = "Visual", link = false, create = false })
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false, create = false })
  local spec = vim.deepcopy(visual) --[[@as vim.api.keyset.highlight]]
  if spec.bg and not spec.fg then
    spec.fg = normal.fg
  end
  if spec.ctermbg and not spec.ctermfg then
    spec.ctermfg = normal.ctermfg
  end
  spec.default = true
  return spec
end

local function define_highlights()
  for group, link in pairs({
    DuetWalkthroughGroup = "Title",
    DuetWalkthroughFocus = "WarningMsg",
    DuetWalkthroughSkim = "Comment",
    DuetWalkthroughContext = "Comment",
    DuetWalkthroughStep = "Comment",
    DuetWalkthroughStepCurrent = "Title",
    DuetWalkthroughNote = "Comment",
    DuetWalkthroughSummary = "Comment",
  }) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
  -- The range shows by its line numbers, or a bar (DuetWalkthroughRangeNr): a background on its
  -- text would mix with the diff's colours. Nothing on the text by default, which an underline
  -- would make hard to read; a user may set one (it combines with the diff's).
  vim.api.nvim_set_hl(0, "DuetWalkthroughRangeLine", { default = true })
  vim.api.nvim_set_hl(0, "DuetWalkthroughRangeNr", range_nr())
end

-- The ColorScheme autocmd that defines the highlights again: `:colorscheme` clears them (`:hi
-- clear`), and a step shown stays drawn with them.
local hl_autocmd

---Define the highlights, and again after each `:colorscheme`.
local function ensure_highlights()
  define_highlights()
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("duet.review.walkthrough.hl", { clear = true }),
      desc = "duet: define the walkthrough highlights",
      callback = define_highlights,
    })
  end
end

---Draw the extmarks of `namespace` in `wins` only, not in other windows of the file's own
---buffer (as the annotations; nvim__ns_set is experimental: without it, in every window).
---@param namespace integer
---@param wins integer[]
local function scope(namespace, wins)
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

---Add `lines` to `entry`, joined, wrapped to `width` and indented as a note is, in `hl`.
---@param entry duet.walkthrough.MarkerLine
---@param lines string[]
---@param width integer
---@param hl string
local function add_wrapped(entry, lines, width, hl)
  if #lines == 0 then
    return
  end
  entry.wraps = true
  for _, piece in ipairs(require("duet.buf").wrap(table.concat(lines, "\n"), width)) do
    entry.virt[#entry.virt + 1] = { { NOTE_INDENT .. piece, hl } }
  end
end

---A walkthrough on its review session: where it is, the steps reviewed, where each step's lines
---are now, and what it has drawn in the diff's windows.
---@class duet.review.Walkthrough
---@field walk duet.walkthrough.Walkthrough
---@field steps duet.walkthrough.Step[]
---@field pos integer where the walkthrough is: 0 the overview, k the k-th step of `steps`
---@field reviewed table<integer, true> the steps marked reviewed, by their position
---@field entries duet.review.OutlineEntry[] the outline last made
---@field kinds duet.walkthrough.EntryKind[] what each entry of the outline is
---@field at table<integer, { line?: integer, end_line?: integer }> where each step is now, by its position: its lines as given, moved by the edits of the file's own buffer typed in the review (follow()); the model's steps stay as given
---@field session duet.review.ReviewSession|nil
---@field shown { buf: integer, win: integer, ids: integer[], numbers: boolean }|nil the mark of the current step's range: its buffer, its window, its extmarks (the text's group, the line numbers or the bar) and whether the window showed line numbers then
---@field nth integer this walkthrough's number, for its namespaces and autocmds
---@field markers_ns integer
---@field range_ns integer
---@field track_ns integer the extmarks that track the lines of the steps on the file shown, in a buffer that can be edited (no decoration)
---@field tracks table<integer, { buf: integer, id: integer, span?: integer }> by the step's position: its buffer and extmark, and, for a range whose end is past the buffer's end (tracked from its first line only), how many lines it spans after its first
---@field marked table<integer, true> the buffers the markers are drawn in
---@field shown_path string|nil the file the view shows (nil before the first)
---@field scrolled table<integer, string> what show_above_first() last scrolled each window up to, by window
---@field widths table<integer, integer> the text width of each diff window when the markers were last drawn, by window: the current step's note is wrapped to it
---@field wrapped boolean whether the markers last drawn have something to wrap: the current step's note, a group's summary, or an attention and reason (on the title's or a group's name line, or under it, by the width)
---@field top_ns integer the blank lines above the first line of the other diff window, in line with the markers at the top of one, where the pad draws none (above its first line, and among the lines the other window only has filler lines for above its own first line); sync_top() keeps the windows scrolled alike above them
---@field top_bufs table<integer, true> the buffers those blank lines are in
---@field top table<integer, integer>|nil while the diff's two windows have such a marker, each window's first line in line with one of the other (its anchor, by window: 1, or the line after those lines)
---@field wheeled integer|nil the diff window the last key typed scrolled with the mouse wheel, if it was one: the window sync_top() follows, on its next run only
---@field synced table<integer, string> what sync_top() last scrolled a window to, by window, until its next run: not a scroll of the user's
---@field pad duet.review.Pad the blank lines in the other window in line with the markers, after an annotation's text drawn there (the view's fit()), else in a mark of their own
---@field group integer|nil the augroup of its autocmds, once its session opened
---@field wheel_ns integer|nil the namespace of its vim.on_key() handler, once its session opened
---@field rewrap_pending boolean a rewrap() scheduled after a WinResized
---@field sync_failed boolean a sync_top() on a scroll failed (logged, the first only)
local Walkthrough = {}
Walkthrough.__index = Walkthrough
M.Walkthrough = Walkthrough

---A walkthrough of `walk`, at its overview, with no session yet (start() opens it).
---@param walk duet.walkthrough.Walkthrough
---@return duet.review.Walkthrough
function Walkthrough.new(walk)
  local model = require("duet.review.walkthrough.model")
  ensure_highlights()
  local self = setmetatable({
    walk = walk,
    steps = model.steps(walk),
    pos = 0,
    reviewed = {},
    at = {},
    tracks = {},
    marked = {},
    scrolled = {},
    widths = {},
    wrapped = false,
    top_bufs = {},
    synced = {},
    rewrap_pending = false,
    sync_failed = false,
  }, Walkthrough)
  self.entries, self.kinds = model.outline(walk, self.reviewed)
  for k, step in ipairs(self.steps) do
    self.at[k] = { line = step.line, end_line = step.end_line }
  end
  opened = opened + 1
  self.nth = opened
  self.markers_ns = vim.api.nvim_create_namespace("duet.walkthrough.steps." .. self.nth)
  self.range_ns = vim.api.nvim_create_namespace("duet.walkthrough.range." .. self.nth)
  self.track_ns = vim.api.nvim_create_namespace("duet.walkthrough.track." .. self.nth)
  self.top_ns = vim.api.nvim_create_namespace("duet.walkthrough.top." .. self.nth)
  self.pad = require("duet.review.pad").Pad.new(function(win, gap)
    return self.session and self.session.view:across(win, gap) or nil
  end, function(buf, row, blank, tag)
    return self.session ~= nil and self.session.view:fit(buf, row, blank, tag)
  end, function()
    return self.session and self.session.view:layer() or nil
  end)
  return self
end

function Walkthrough:clear_top()
  for buf in pairs(self.top_bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.top_ns, 0, -1)
    end
  end
  self.top_bufs = {}
  self.top = nil
  self.synced = {}
end

function Walkthrough:clear_markers()
  self.pad:clear()
  self:clear_top()
  -- An edit whose relined has not come yet (one made while the buffer is not the current one,
  -- through the API, …) is not lost when the markers are drawn again. A reload keeps the
  -- extmarks' rows, and puts the tracks back (retrack()): it moves no step.
  for buf in pairs(self.marked) do
    self:follow(buf)
  end
  for buf in pairs(self.marked) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.markers_ns, 0, -1)
      vim.api.nvim_buf_clear_namespace(buf, self.track_ns, 0, -1)
    end
  end
  self.marked = {}
  self.tracks = {}
end

---Track the lines of step `k` in `buf` from where it is now (at[k]): an extmark from its first
---line to the start of the line after its last, which moves with the lines typed above and
---inside them, not with one put after it. A step past the end of the buffer (drawn at its last
---line) gets none: it keeps its line number; a range past it, its span.
---@param k integer
---@param buf integer
function Walkthrough:track(k, buf)
  local first, last = self.at[k].line, self.at[k].end_line
  local count = vim.api.nvim_buf_line_count(buf)
  if not (first and vim.bo[buf].modifiable and first <= count) then
    return
  end
  local extent = {} ---@type vim.api.keyset.set_extmark
  local span ---@type integer|nil
  if last and last > count then
    span = last - first
  elseif last and last > first then
    -- The end is the start of the next line (the buffer's end after its last line), and stays
    -- before a line put there.
    extent.end_row = last
    extent.end_col = 0
    extent.end_right_gravity = false
  end
  self.tracks[k] =
    { buf = buf, id = vim.api.nvim_buf_set_extmark(buf, self.track_ns, first - 1, 0, extent), span = span }
  self.marked[buf] = true
end

---The steps tracked in `buf` take the lines their tracks moved to: edits typed in the review
---(a deleted step's mark is on the nearest line, the buffer's last one at most, so the step
---keeps a track). With `reload` (the file read again, which keeps the extmarks' rows, also
---past a shorter buffer's end) not clamped: a step past the end keeps its line number.
---@param buf integer
---@param reload? boolean
function Walkthrough:follow(buf, reload)
  for k, t in pairs(self.tracks) do
    if t.buf == buf and vim.api.nvim_buf_is_valid(buf) then
      local mark = vim.api.nvim_buf_get_extmark_by_id(buf, self.track_ns, t.id, { details = true })
      if mark[1] then
        local count = reload and math.huge or vim.api.nvim_buf_line_count(buf)
        local first = math.min(mark[1] + 1, count)
        local last = self.at[k].end_line
        local details = mark[3] or {}
        if t.span then
          last = first + t.span
        elseif last and details.end_row then
          -- The end is exclusive: the start of the line after the range.
          last = details.end_row + ((details.end_col or 0) > 0 and 1 or 0)
          last = math.max(first, math.min(last, count))
        elseif last then
          last = first
        end
        self.at[k] = { line = first, end_line = last }
      end
    end
  end
end

---Put the tracks in `buf` back where the steps are, e.g. after the file was read again, which
---must not move them (nor a later edit take a place the reading moved). An edit whose relined
---has not come yet (through the API) is taken first: the reading kept the rows.
---@param buf integer
function Walkthrough:retrack(buf)
  self:follow(buf, true)
  local again = {} ---@type integer[]
  for k, t in pairs(self.tracks) do
    if t.buf == buf then
      again[#again + 1] = k
    end
  end
  for _, k in ipairs(again) do
    pcall(vim.api.nvim_buf_del_extmark, buf, self.track_ns, self.tracks[k].id)
    self.tracks[k] = nil
    if vim.api.nvim_buf_is_valid(buf) then
      self:track(k, buf)
    end
  end
end

---How many lines the markers have above the first `upto` lines of `win`'s buffer.
---@param win integer
---@param upto integer
---@return integer
function Walkthrough:top_rows(win, upto)
  local buf = vim.api.nvim_win_get_buf(win)
  local rows = 0
  local marks = vim.api.nvim_buf_get_extmarks(buf, self.markers_ns, { 0, 0 }, { upto - 1, -1 }, { details = true })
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
function Walkthrough:show_above_first(win, force)
  local buf = vim.api.nvim_win_get_buf(win)
  local above = above_first(win)
  local key = ("%s\n%d\n%d"):format(self.shown_path or "", buf, above)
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

---The rows `win` shows above its anchor line with the view `view`, or nil when it is scrolled
---past that line.
---@param win integer
---@param view vim.fn.winsaveview.ret
---@return integer|nil
function Walkthrough:shown_above(win, view)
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
function Walkthrough:scroll_for(win, rows)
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
function Walkthrough:top_windows()
  local top, session = self.top, self.session
  if not (top and session and not session.closed and self.shown_path) then
    return nil
  end
  local wins = session.view:windows()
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
function Walkthrough:sync_lead(old, new, views, fillers, event, last, by_wheel)
  local cur = vim.api.nvim_get_current_win()
  local step = self.steps[self.pos]
  local lead = new
  if by_wheel and (by_wheel == old or by_wheel == new) and scrolled_now(by_wheel, event, last, views) then
    lead = by_wheel
  elseif cur == old or cur == new then
    lead = cur
  elseif step and step.file == self.shown_path and step.side == "-" then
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
function Walkthrough:sync_top(event)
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
---@param wins { old?: integer, new?: integer }
function Walkthrough:draw_top(wins)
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
  scope(self.top_ns, { old, new })
  self:show_above_first(old)
  self:show_above_first(new)
  self:sync_top()
end

---Draw the pad of the markers drawn (only), e.g. again once the sides pair other lines.
function Walkthrough:draw_pad()
  local session = self.session
  if not (session and not session.closed and self.shown_path) then
    return
  end
  local wins = session.view:windows()
  self.pad:draw(self.markers_ns, vim.tbl_values({ old = wins.old, new = wins.new }))
  self:draw_top(wins)
end

---The lines of the diff windows with step markers, where the steps on the file shown are now
---(at[k]; a step past the end of the buffer at its last line), in the order of their first step.
---The current step's title has its attention and reason after it, in a chunk of its own, and
---its note's lines follow it, wrapped to its window's text width: before the title of the next
---step on that line. Above the title of a group's first step on code, the group's heading
---(model.heading()): its name line, with the group's attention and reason, and, while that step
---is the current one, its summary, wrapped as the note is.
---@param view duet.review.View
---@return duet.walkthrough.MarkerLine[]
function Walkthrough:marker_lines(view)
  local model = require("duet.review.walkthrough.model")
  local sign = require("duet.config").get().review.walkthrough.sign
  local wins = view:windows()
  local pos = self.pos
  local note = model.note(self.walk, pos)
  local lines = {} ---@type duet.walkthrough.MarkerLine[]
  local line_of = {} ---@type table<string, integer>
  for k, step in ipairs(self.steps) do
    local line = step.file == self.shown_path and self.at[k].line or nil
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
        add_wrapped(entry, heading.summary, width, "DuetWalkthroughSummary")
      end
      local title = ("%s step %d.%d: %s"):format(sign, step.group, step.index, step.title)
      if k == pos and note then
        add_line(entry, win, width, title, hl, note.suffix, note.suffix_hl)
        add_wrapped(entry, note.lines, width, "DuetWalkthroughNote")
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
---current step's with its own highlight. The steps on one line share one mark, their virtual
---lines in step order: Neovim keeps no order among marks at one place (#518).
function Walkthrough:draw_markers()
  self:clear_markers()
  self.widths = {}
  self.wrapped = false
  local session = self.session
  if not (session and not session.closed and self.shown_path) then
    return
  end
  define_highlights()
  for _, win in pairs(session.view:windows()) do
    if vim.api.nvim_win_is_valid(win) then
      self.widths[win] = text_width(win)
    end
  end
  local sign = require("duet.config").get().review.walkthrough.sign
  local drawn_in = {} ---@type table<integer, true>
  -- The windows with a marker above their first line.
  local at_top = {} ---@type table<integer, true>
  for _, entry in ipairs(self:marker_lines(session.view)) do
    vim.api.nvim_buf_set_extmark(entry.buf, self.markers_ns, entry.row, 0, {
      sign_text = sign,
      sign_hl_group = entry.current and "DuetWalkthroughStepCurrent" or "DuetWalkthroughStep",
      virt_lines = entry.virt,
      virt_lines_above = true,
      priority = MARKER_PRIORITY,
    })
    self.marked[entry.buf] = true
    self.wrapped = self.wrapped or entry.wraps
    for _, k in ipairs(entry.steps) do
      self:track(k, entry.buf)
    end
    drawn_in[entry.win] = true
    if entry.row == 0 then
      at_top[entry.win] = true
    end
  end
  scope(self.markers_ns, vim.tbl_keys(drawn_in))
  self:draw_pad()
  -- A marker above the first line shows only scrolled up to: so it is, in a window at its top
  -- (after the annotations of the file shown are drawn, whose lines there count too).
  for win in pairs(at_top) do
    self:show_above_first(win)
  end
end

---Whether the markers drawn in `buf` are no longer one mark per line of its steps, with the
---lines of its steps: an edit typed there (lines deleted, an undo) put steps on one line, or
---apart, while their marks moved as extmarks do.
---@param buf integer
---@return boolean
function Walkthrough:markers_stale(buf)
  local session = self.session
  if not (session and not session.closed and self.shown_path and vim.api.nvim_buf_is_valid(buf)) then
    return false
  end
  local want, have = {}, {} ---@type table<integer, integer>, table<integer, integer>
  for _, entry in ipairs(self:marker_lines(session.view)) do
    if entry.buf == buf then
      want[entry.row] = #entry.virt
    end
  end
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, self.markers_ns, 0, -1, { details = true })) do
    if have[mark[2]] then
      return true
    end
    have[mark[2]] = #((mark[4] or {}).virt_lines or {})
  end
  return not vim.deep_equal(want, have)
end

---Draw the markers again when the text width of a diff window is no longer the one they were
---drawn for: the current step's note is wrapped to it (and the pad follows its rows). Nothing
---to do where nothing is wrapped (no note, summary, attention or reason drawn: titles and name lines only).
function Walkthrough:rewrap()
  local session = self.session
  if not (self.wrapped and session and not session.closed and self.shown_path) then
    return
  end
  for _, win in pairs(session.view:windows()) do
    if vim.api.nvim_win_is_valid(win) and self.widths[win] ~= text_width(win) then
      self:draw_markers()
      return
    end
  end
end

---Whether the walkthrough's diff windows are in the current tab.
---@return boolean
function Walkthrough:in_current_tab()
  local session = self.session
  if not (session and not session.closed) then
    return false
  end
  for _, win in pairs(session.view:windows()) do
    if vim.api.nvim_win_is_valid(win) then
      return vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
    end
  end
  return false
end

---Remove the mark of the current step's range.
function Walkthrough:clear_range()
  local shown = self.shown
  if shown and vim.api.nvim_buf_is_valid(shown.buf) then
    for _, id in ipairs(shown.ids) do
      pcall(vim.api.nvim_buf_del_extmark, shown.buf, self.range_ns, id)
    end
  end
  self.shown = nil
end

---Mark the range of step `k` (where it is now) in the diff window of its side, once it shows the
---step's file; with `scroll`, scroll up to the markers above the first line when the range
---starts there.
---@param k integer
---@param scroll boolean
function Walkthrough:mark(k, scroll)
  self:clear_range()
  -- Again each time: a :colorscheme clears them.
  define_highlights()
  local step = self.steps[k]
  local line = self.at[k].line
  local session = self.session
  if not (session and line) then
    return
  end
  local win = session.view:windows()[step.side == "-" and "old" or "new"]
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  -- The renderer's buffers hold the file's lines, line for line.
  local buf = vim.api.nvim_win_get_buf(win)
  local count = vim.api.nvim_buf_line_count(buf)
  local first = math.min(line, count)
  local last = math.min(self.at[k].end_line or line, count)
  -- DuetWalkthroughRangeLine on every line (empty by default), up to the window's edge.
  -- Recorded as they are made, so clear_range() removes the first should a later one fail.
  local numbers = require("duet.util").has_numbers(win)
  local shown = { buf = buf, win = win, ids = {}, numbers = numbers }
  self.shown = shown
  shown.ids[#shown.ids + 1] = vim.api.nvim_buf_set_extmark(buf, self.range_ns, first - 1, 0, {
    end_row = last,
    end_col = 0,
    hl_group = "DuetWalkthroughRangeLine",
    hl_eol = true,
    -- Above the review's own extmarks (a file shown alone is colored).
    priority = 200,
  })
  -- The line numbers of the range, or without them its bar in the sign column. A mark's number
  -- highlight and sign are on every line from its start to its end row, so it ends on the last
  -- line (at its end, so an edit on that line keeps it there).
  local last_text = vim.api.nvim_buf_get_lines(buf, last - 1, last, true)[1]
  local extent = { end_row = last - 1, end_col = #last_text } ---@type vim.api.keyset.set_extmark
  if numbers then
    extent.number_hl_group = "DuetWalkthroughRangeNr"
    extent.priority = 200
  else
    extent.sign_text = RANGE_BAR
    extent.sign_hl_group = "DuetWalkthroughRangeNr"
    extent.priority = RANGE_PRIORITY
  end
  shown.ids[#shown.ids + 1] = vim.api.nvim_buf_set_extmark(buf, self.range_ns, first - 1, 0, extent)
  scope(self.range_ns, { win })
  local top = self.top
  if scroll and first <= (top and top[win] or 1) then
    -- The other window too, to its blank lines in line with the markers here (draw_top()).
    for _, other in pairs(session.view:windows()) do
      if top and other ~= win and vim.api.nvim_win_is_valid(other) then
        self:show_above_first(other, true)
      end
    end
    self:show_above_first(win, true)
  end
end

---Go to position `p`: make its entry current, describe it and, for a step on a file, show the
---file at its range (with `how.focus = false`, the focus stays where it is).
---@param p integer
---@param how? duet.review.SelectOpts
function Walkthrough:go(p, how)
  local session = self.session
  if not session or session.closed then
    return
  end
  local model = require("duet.review.walkthrough.model")
  self.pos = p
  local view = session.view
  view:set_current(model.entry_of(self.kinds, p))
  view:set_description(model.description(self.walk, p))
  -- The current step's marker, if its file is shown; else once it is ("shown").
  self:draw_markers()
  local step = self.steps[p]
  if not (step and step.file) then
    self:clear_range()
    return
  end
  ---@cast step -?
  view:show(step.file, step.side, self.at[p].line, function(ok)
    if self.pos ~= p then
      return
    end
    -- Not shown: the previous step's range goes all the same.
    if ok then
      self:mark(p, true)
    else
      self:clear_range()
    end
  end, { focus = not (how and how.focus == false) })
end

---Move `delta` steps (1 or -1), without wrapping: before the first step is the overview.
---@param delta integer
function Walkthrough:move(delta)
  local util = require("duet.util")
  local p = self.pos + delta
  if p > #self.steps then
    util.notify("walkthrough: this is the last step")
  elseif p < 0 then
    util.notify("walkthrough: this is the overview")
  else
    self:go(p)
  end
end

---The group of the current step (0 at the overview).
---@return integer
function Walkthrough:current_group()
  return self.pos > 0 and self.steps[self.pos].group or 0
end

---Go to the first step of the group `delta` groups away (1 or -1), without wrapping: from the
---overview the next group is the first one.
---@param delta integer
function Walkthrough:move_group(delta)
  local util = require("duet.util")
  local g = self:current_group() + delta
  if g > #self.walk.groups then
    util.notify("walkthrough: this is the last group")
  elseif g < 1 and self.pos == 0 then
    util.notify("walkthrough: this is the overview")
  elseif g < 1 then
    util.notify("walkthrough: this is the first group")
  else
    self:go((require("duet.review.walkthrough.model").group_steps(self.walk, g)))
  end
end

---The outline with the reviewed marks, its current entry `current` (nil: none).
---@param current integer|nil
---@return duet.review.Outline
function Walkthrough:outline(current)
  return {
    entries = self.entries,
    current = current,
    on_select = function(index, how)
      self:select(index, how)
    end,
  }
end

---The outline again, with the reviewed marks, its current entry the one of `pos`; with
---`keep_cursor`, the panel's cursor stays on the entry it is on.
---@param keep_cursor boolean
function Walkthrough:redraw(keep_cursor)
  local model = require("duet.review.walkthrough.model")
  local session = self.session
  ---@cast session -? -- a key runs on an open session
  self.entries, self.kinds = model.outline(self.walk, self.reviewed)
  session.view:set_outline(self:outline(model.entry_of(self.kinds, self.pos)), { keep_cursor = keep_cursor })
end

---The panel's entry `index` selected: go to its position.
---@param index integer
---@param how duet.review.SelectOpts
function Walkthrough:select(index, how)
  local kind = self.kinds[index]
  if kind then
    self:go(require("duet.review.walkthrough.model").position_of(self.walk, kind), how)
  end
end

---The entry of the panel's cursor, when the panel is the current window: true and its kind (nil
---on no entry); else false.
---@return boolean in_panel
---@return duet.walkthrough.EntryKind|nil kind
function Walkthrough:panel_kind()
  local session = self.session
  ---@cast session -?
  if vim.api.nvim_get_current_win() ~= session.view:panel_window() then
    return false, nil
  end
  local index = session.view:entry_under_cursor()
  return true, index and self.kinds[index] or nil
end

---Mark the step under the panel's cursor (else the current one) reviewed, or not; once the
---current step is reviewed, go to the next one.
function Walkthrough:toggle()
  if not self.session then
    return
  end
  local target
  local in_panel, kind = self:panel_kind()
  if in_panel then
    -- In the panel: the step under its cursor, none on the overview or a group.
    target = kind and kind.kind == "step" and kind.step or nil
  elseif self.pos > 0 then
    target = self.pos
  end
  if not target then
    require("duet.util").notify("walkthrough: no step here to mark reviewed", vim.log.levels.WARN)
    return
  end
  local reviewed = self.reviewed
  reviewed[target] = (not reviewed[target]) or nil
  -- Another step than the current one (the panel's cursor on it): the cursor stays there.
  self:redraw(target ~= self.pos)
  if reviewed[target] and target == self.pos and self.pos < #self.steps then
    self:go(self.pos + 1)
  end
end

---Go to the first step of the first group after `group` with a step not reviewed (none: stay).
---@param group integer
function Walkthrough:go_unreviewed_after(group)
  local model = require("duet.review.walkthrough.model")
  for g = group + 1, #self.walk.groups do
    local g_first, g_last = model.group_steps(self.walk, g)
    for k = g_first, g_last do
      if not self.reviewed[k] then
        self:go(g_first)
        return
      end
    end
  end
end

---Mark every step of the group under the panel's cursor (else the current step's group)
---reviewed, or, when they all are, not; once the current step's group is reviewed, go to the
---first step of the next group with a step not reviewed (none: stay).
function Walkthrough:toggle_group()
  if not self.session then
    return
  end
  local target
  local in_panel, kind = self:panel_kind()
  if in_panel then
    -- In the panel: the group of the entry under its cursor (a group or one of its steps).
    target = kind and kind.group or nil
  elseif self.pos > 0 then
    target = self:current_group()
  end
  if not target then
    require("duet.util").notify("walkthrough: no group here to mark reviewed", vim.log.levels.WARN)
    return
  end
  local first, last = require("duet.review.walkthrough.model").group_steps(self.walk, target)
  local reviewed = self.reviewed
  local all = true
  for k = first, last do
    all = all and reviewed[k] == true
  end
  for k = first, last do
    reviewed[k] = (not all) or nil
  end
  local here = self:current_group()
  -- Another group than the current step's (the panel's cursor on it): the cursor stays there.
  self:redraw(target ~= here)
  if all or target ~= here then
    return
  end
  self:go_unreviewed_after(target)
end

---The walkthrough's keys on its review, after the owner's `owner_keys`: the step keys, `r` and
---the group keys of `keys` (config.walkthrough_keys()); a group key left out (its default yields
---to a step key the user set, or it clashes with the leaders of now) is not mapped.
---@param owner_keys duet.review.ExtraKey[]|nil
---@param keys table<string, string|nil>
---@return duet.review.ExtraKey[]
function Walkthrough:keys(owner_keys, keys)
  return vim.list_extend(
    vim.list_extend({}, owner_keys or {}),
    vim.tbl_filter(function(key)
      return key.lhs ~= nil
    end, {
      {
        lhs = keys.next_step,
        desc = "next step of the walkthrough",
        run = function()
          self:move(1)
        end,
      },
      {
        lhs = keys.prev_step,
        desc = "previous step of the walkthrough (before the first: the overview)",
        run = function()
          self:move(-1)
        end,
      },
      {
        lhs = require("duet.review.keys").lhs.mark,
        desc = "mark the step reviewed (or not); once reviewed, go to the next one",
        run = function()
          self:toggle()
        end,
      },
      {
        lhs = keys.next_group,
        desc = "next group of the walkthrough",
        run = function()
          self:move_group(1)
        end,
      },
      {
        lhs = keys.prev_group,
        desc = "previous group of the walkthrough",
        run = function()
          self:move_group(-1)
        end,
      },
      {
        lhs = keys.mark_group,
        desc = "mark the group's steps reviewed (or not); once reviewed, go to the next group not reviewed",
        run = function()
          self:toggle_group()
        end,
      },
    })
  )
end

---The view has shown file `path`: the markers on it, and the current step's range while the
---view shows its file (another file shown by <Tab>, ]a, <CR>, …: not), drawn again on the
---buffers shown.
---@param path string
function Walkthrough:on_shown(path)
  self.shown_path = path
  self:draw_markers()
  local step = self.steps[self.pos]
  if step and step.file == path then
    self:mark(self.pos, false)
  else
    self:clear_range()
  end
end

---An edit of the file's own buffer or another 'diffopt' may pair other lines: the markers'
---pad, in line with them, again. The markers and the range are extmarks that move with
---their lines: they stay, unless steps now share a line their marks do not (#518), or no
---longer do: the markers are drawn again. A typed edit moves the steps on that buffer with
---them (the next draw, and a step key, take their lines from there); the file read again
---does not: their tracks go back to the steps' line numbers.
---@param event { path: string, buf?: integer, typed: boolean }
function Walkthrough:on_relined(event)
  if event.buf and event.typed then
    self:follow(event.buf)
  elseif event.buf then
    self:retrack(event.buf)
  end
  if event.buf and self:markers_stale(event.buf) then
    self:draw_markers()
  else
    self:draw_pad()
  end
  -- The current step's range, again where its lines are now: its line numbers' mark ends on
  -- its last line, which a deleted last line would move to the line after the range (#526).
  if event.buf and self.shown and self.shown.buf == event.buf then
    self:mark(self.pos, false)
  end
end

---An OptionSet of `option` (the number, fold, sign or status column's): the note wrapped again
---for the text area they leave, and the range's line numbers, or its bar, following 'number'
---and 'relativenumber' of its window (set there by any command: the window's own values are
---read, not the one the event is for).
---@param option string
function Walkthrough:on_option_set(option)
  -- The number, fold, sign and status columns take from the text area the note is wrapped to.
  self:rewrap()
  if option == "statuscolumn" and self.wrapped and self:in_current_tab() then
    -- As wide as its text: known once the window is drawn with it. Only for a note that is
    -- wrapped, in the current tab: the option is set in any window, and a redraw is not free.
    vim.schedule(function()
      if self.session and not self.session.closed then
        pcall(vim.cmd.redraw)
        self:rewrap()
      end
    end)
  end
  -- Only while the window still shows the range's buffer and the view the step's file: else
  -- a pending show()'s callback, or the `shown` event, marks it.
  local shown, step = self.shown, self.steps[self.pos]
  if
    shown
    and vim.api.nvim_win_is_valid(shown.win)
    and vim.api.nvim_win_get_buf(shown.win) == shown.buf
    and step
    and step.file == self.shown_path
    and require("duet.util").has_numbers(shown.win) ~= shown.numbers
  then
    self:mark(self.pos, false)
  end
end

---A WinResized of `windows`: the current step's note is wrapped to its window's text width,
---again when it changes (a resize, the panel hidden or shown). On a later turn, after the
---annotator's own WinResized has wrapped the annotations again, whose rows the markers' pad is
---drawn against.
---@param windows integer[]
function Walkthrough:on_resized(windows)
  local session = self.session
  if self.rewrap_pending or not session or session.closed then
    return
  end
  local wins = session.view:windows()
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
function Walkthrough:on_scrolled(event)
  local ok, why = pcall(self.sync_top, self, event)
  if not ok and not self.sync_failed then
    self.sync_failed = true
    require("duet.log").warn("walkthrough: windows not scrolled alike: %s", why)
  end
end

---A key typed: a mouse wheel over a diff window that is not the current one scrolls it alone,
---and sync_top() follows it. Any other key: no longer.
---@param key string
function Walkthrough:on_key(key)
  self.wheeled = nil
  if self.top and WHEEL[key] then
    local win = vim.fn.getmousepos().winid
    self.wheeled = self.top[win] and win or nil
  end
end

---Watch what the walkthrough follows while its session is open: the options of the range's line
---numbers and the note's width, the diff windows' size and scroll, the mouse wheel.
function Walkthrough:watch()
  local group = vim.api.nvim_create_augroup("duet.review.walkthrough.range." .. self.nth, { clear = true })
  self.group = group
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "number", "relativenumber", "numberwidth", "foldcolumn", "signcolumn", "statuscolumn" },
    desc = "duet: the walkthrough range's line numbers or bar, its note's width",
    callback = function(args)
      self:on_option_set(args.match)
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: wrap the walkthrough's note again for the windows' new width",
    callback = function()
      self:on_resized(vim.v.event.windows or {})
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: the diff's windows scrolled alike to the walkthrough's markers above their first lines",
    callback = function()
      self:on_scrolled(vim.v.event)
    end,
  })
  self.wheel_ns = vim.api.nvim_create_namespace("duet.walkthrough.wheel." .. self.nth)
  vim.on_key(function(key)
    self:on_key(key)
  end, self.wheel_ns)
end

---The session has ended: nothing watched, nothing drawn.
function Walkthrough:on_ended()
  vim.on_key(nil, self.wheel_ns)
  pcall(vim.api.nvim_del_augroup_by_id, self.group)
  self:clear_range()
  self:clear_markers()
end

---Open the walkthrough's review session from `opts`, with its outline, description and keys,
---and start following it.
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil session
---@return string|nil err
function Walkthrough:start(opts)
  local model = require("duet.review.walkthrough.model")
  -- The keys checked again with the leaders of now: one that clashes is left out (a warning once
  -- the walkthrough opens).
  local keys, left_out = require("duet.config").walkthrough_keys()
  local session, err = require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", opts, {
    outline = self:outline(1),
    description = model.description(self.walk, 0),
    keys = self:keys(opts.keys, keys),
  }))
  self.session = session
  if not session then
    return nil, err
  end
  if #left_out > 0 then
    require("duet.util").notify(
      ("walkthrough: %s left out, with no key here:\n%s"):format(
        #left_out == 1 and "a key" or (#left_out .. " keys"),
        table.concat(left_out, "\n")
      ),
      vim.log.levels.WARN
    )
  end
  session:on("shown", function(event)
    self:on_shown(event.path)
  end)
  session:on("relined", function(event)
    self:on_relined(event)
  end)
  -- The walkthrough starts at the overview, on the first step's file (else the view would show
  -- the first file of its list), the cursor at its line and the panel focused.
  for _, step in ipairs(self.steps) do
    if step.file then
      session.view:show(step.file, step.side, step.line, nil, { focus = false })
      break
    end
  end
  self:watch()
  session:on("ended", function()
    self:on_ended()
  end)
  return session
end

---Open `walk` on a review session made from `opts` (duet.review.SessionOpts: the source, the
---owner's hooks, …), with the walkthrough's outline, description and keys.
---@param walk duet.walkthrough.Walkthrough
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil session
---@return string|nil err
function M.open(walk, opts)
  return Walkthrough.new(walk):start(opts)
end

return M
