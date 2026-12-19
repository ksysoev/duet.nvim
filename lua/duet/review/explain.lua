---@brief An explanation on a review view (|duet-tools-explain|): the agent's tour of its
--- changes (duet.review.explain.model) shown on a review session (duet.review.session) of
--- them. The panel lists the overview, the groups and their steps in the order given; the
--- overview (not empty) and a text step (no file) are shown on a page, in the diff area in place
--- of a file (duet.review.explain.page): their whole text, its markdown drawn, each ```mermaid
--- fence's diagram rendered in its place; the view's description is then empty. It shows a step
--- on a whole file, and nothing for a step on code, whose note is in the diff. It opens at the
--- overview: its page, focused, or for an empty overview the first step's file (of the first step
--- that names one), the panel focused; a step key or `<CR>` that goes to a page moves the focus
--- into it. The step keys
--- (|duet-config-review-explain|, `]s` and `[s` by default) move through the steps, each
--- showing its file at its range, marked by the line number of every line of it
--- (DuetExplainRangeNr) where 'number' or 'relativenumber' is on in the review's window, else
--- by a sign-column bar `▎` in DuetExplainRangeNr's colours on every line of it, read again
--- on an OptionSet of either; no background on its text, which the diff's colours keep
--- (DuetExplainRangeLine, empty by default, on the text of every line: an underline a user
--- opts into); a context step's file, not in
--- the diff, read-only in one pane, its label marked ` [context]`); `<CR>` on a panel entry
--- goes to it (a click too, the focus staying in the panel), and `r` marks a step reviewed. The
--- group keys (`]g` and `[g` by default) go to the first step of the next and the previous
--- group, and `gR` marks every step of a group reviewed (or not), the group's panel line too.
--- The range is marked while the view shows the current step's file (another file shown by
--- any key, it goes; back on that file, it comes back), in the review's window only. Each step
--- on the file shown has a marker at its first
--- line, in the diff window of its side: a sign and a virtual line above, `<sign> step 1.2: <title>`
--- (|duet-config-review-explain-sign|; DuetExplainStep, the current step's
--- DuetExplainStepCurrent), in an extmark namespace of the explanation's own, so the markers
--- are never annotations. The current step's marker is its title, with its attention and reason
--- after it (` [focus: <reason>]`, the step's, else its group's; under the title, wrapped as the
--- note is, when the title's line has no room for them), then its note
--- (DuetExplainNote): `Not in the diff, shown for context.` for a context step and its body,
--- line breaks kept, indented and wrapped at spaces to the width of the window's text area, and
--- again when that width changes (WinResized, the number, fold, sign and status columns'
--- options); the other steps keep their title line. Above the title of a group's first step on
--- code (a file and a line), whichever step is current, the group's name line, `Group 2/4:
--- <title>` with the group's attention and reason (DuetExplainGroup), and under it, while
--- that step is the current one, the group's summary, wrapped as the note is
--- (DuetExplainSummary).
--- Blank lines in the other window keep the sides in line with them
--- (duet.review.pad), drawn again when the sides may pair other lines (the session's `relined`:
--- an edit of the file's own buffer, another 'diffopt'). Above the first line, and among the
--- lines the other window has only filler lines for above its own first line (lines added or
--- deleted at the top of the file), where the pad draws none, the explanation draws them itself,
--- above the other window's first line, and keeps both windows scrolled alike there (WinScrolled;
--- it follows the window the user scrolled, the one under a mouse wheel too). They go when the
--- explanation ends.
--- A step on the file's own buffer follows the edits made to it in the review (typed, in Normal
--- or Insert mode): its marker, its range and the line a step key goes to move with its lines
--- (an extmark of its own tracks them while its file is shown); one whose lines are deleted goes
--- to the nearest line. The file read again from disk (|:checktime|) keeps each step's line number.
--- While a page is shown, no file is: no marker, range or pad is drawn, and the next file shown
--- gets its own. In a page, the step, group and `r` keys, the review's help, `q`, `Q` and `c` (about
--- the page's position, as from its panel entry) work; `a` and `A` say a page cannot be annotated.
--- Annotations are the review's, handed over as any review's are (the session's `q`, `Q`, `O`).

local M = {}

-- How many explanations have opened: each has namespaces of its own for its markers and its
-- current step's range highlight, drawn in its view's windows only.
local opened = 0

-- The range's bar, in a window without line numbers, and its sign's priority: below a marker's
-- and an annotation's, so a line the range shares with either shows theirs in a sign column of
-- one sign.
local RANGE_BAR = "▎"
local RANGE_PRIORITY = 10

---DuetExplainRangeNr's default: Visual's attributes, with Normal's foreground where Visual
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
    DuetExplainGroup = "Title",
    DuetExplainFocus = "WarningMsg",
    DuetExplainSkim = "Comment",
    DuetExplainContext = "Comment",
    DuetExplainStep = "Comment",
    DuetExplainStepCurrent = "Title",
    DuetExplainNote = "Comment",
    DuetExplainSummary = "Comment",
    -- duet's own lines on a page (the title, the position), a diagram's `rendering…` and the
    -- page's cut marks, and a failed render's reason.
    DuetExplainPageHead = "Title",
    DuetDiagramHint = "Special",
    DuetDiagramError = "Comment",
  }) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
  -- The range shows by its line numbers, or a bar (DuetExplainRangeNr): a background on its
  -- text would mix with the diff's colours. Nothing on the text by default, which an underline
  -- would make hard to read; a user may set one (it combines with the diff's).
  vim.api.nvim_set_hl(0, "DuetExplainRangeLine", { default = true })
  vim.api.nvim_set_hl(0, "DuetExplainRangeNr", range_nr())
  -- The spans of the notes' and summaries' inline markdown.
  require("duet.review.markdown").define_highlights()
end

---Whether an explanation's text draws its markdown (review.explain.markdown): the notes and
---summaries in the diff, and the description in the panel or header (its page reads it itself).
---@return boolean
local function markdown_on()
  return require("duet.config").get().review.explain.markdown == true
end

-- The ColorScheme autocmd that defines the highlights again: `:colorscheme` clears them (`:hi
-- clear`), and a step shown stays drawn with them.
local hl_autocmd

---Define the highlights, and again after each `:colorscheme`.
local function ensure_highlights()
  define_highlights()
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("duet.review.explain.hl", { clear = true }),
      desc = "duet: define the explanation highlights",
      callback = define_highlights,
    })
  end
end

---An explanation on its review session: where it is, the steps reviewed, where each step's lines
---are now, and what it has drawn in the diff's windows.
---@class duet.review.Explain
---@field walk duet.explain.Explanation
---@field steps duet.explain.Step[]
---@field pos integer where the explanation is: 0 the overview, k the k-th step of `steps`
---@field reviewed table<integer, true> the steps marked reviewed, by their position
---@field entries duet.review.OutlineEntry[] the outline last made
---@field kinds duet.explain.EntryKind[] what each entry of the outline is
---@field at table<integer, { line?: integer, end_line?: integer }> where each step is now, by its position: its lines as given, moved by the edits of the file's own buffer typed in the review (follow()); the model's steps stay as given
---@field session duet.review.ReviewSession|nil
---@field shown { buf: integer, win: integer, ids: integer[], numbers: boolean }|nil the mark of the current step's range: its buffer, its window, its extmarks (the text's group, the line numbers or the bar) and whether the window showed line numbers then
---@field nth integer this explanation's number, for its namespaces and autocmds
---@field markers duet.explain.Markers the step markers, drawn in the diff's windows (duet.review.explain.markers)
---@field range_ns integer
---@field track_ns integer the extmarks that track the lines of the steps on the file shown, in a buffer that can be edited (no decoration)
---@field tracks table<integer, { buf: integer, id: integer, span?: integer }> by the step's position: its buffer and extmark, and, for a range whose end is past the buffer's end (tracked from its first line only), how many lines it spans after its first
---@field tracked table<integer, true> the buffers with tracks
---@field shown_path string|nil the file the view shows (nil before the first)
---@field group integer|nil the augroup of its autocmds, once its session opened
---@field wheel_ns integer|nil the namespace of its vim.on_key() handler, once its session opened
---@field walk_keys duet.config.Explain|nil its keys (config.explain_keys()), once it started
---@field page duet.explain.Page|nil its pages in the diff area (duet.review.explain.page), once its session opened
local Explain = {}
Explain.__index = Explain
M.Explain = Explain

---An explanation of `walk`, at its overview, with no session yet (start() opens it).
---@param walk duet.explain.Explanation
---@return duet.review.Explain
function Explain.new(walk)
  local model = require("duet.review.explain.model")
  ensure_highlights()
  local self = setmetatable({
    walk = walk,
    steps = model.steps(walk),
    pos = 0,
    reviewed = {},
    at = {},
    tracks = {},
    tracked = {},
  }, Explain)
  self.entries, self.kinds = model.outline(walk, self.reviewed)
  for k, step in ipairs(self.steps) do
    self.at[k] = { line = step.line, end_line = step.end_line }
  end
  opened = opened + 1
  self.nth = opened
  self.markers = require("duet.review.explain.markers").Markers.new(walk, self.steps, self.nth, {
    windows = function()
      local session = self.session
      -- No file's windows while a page is shown: nothing of the markers in it.
      return session and not session.closed and not session.view:page_shown() and session.view:windows() or nil
    end,
    across = function(win, gap)
      return self.session and self.session.view:across(win, gap) or nil
    end,
    fit = function(buf, row, blank, tag)
      return self.session ~= nil and self.session.view:fit(buf, row, blank, tag)
    end,
    layer = function()
      return self.session and self.session.view:layer() or nil
    end,
    at = function(k)
      local at = self.at[k]
      return { line = at.line, end_line = at.end_line }
    end,
    current = function()
      return self.pos, self.shown_path
    end,
    redraw = function()
      self:draw_markers()
    end,
  })
  self.range_ns = vim.api.nvim_create_namespace("duet.explain.range." .. self.nth)
  self.track_ns = vim.api.nvim_create_namespace("duet.explain.track." .. self.nth)
  return self
end

---Stop tracking the steps' lines, once the steps took the lines their tracks moved to.
function Explain:untrack()
  -- An edit whose relined has not come yet (one made while the buffer is not the current one,
  -- through the API, …) is not lost when the markers are drawn again. A reload keeps the
  -- extmarks' rows, and puts the tracks back (retrack()): it moves no step.
  for buf in pairs(self.tracked) do
    self:follow(buf)
  end
  for buf in pairs(self.tracked) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.track_ns, 0, -1)
    end
  end
  self.tracked = {}
  self.tracks = {}
end

---Remove the markers and the steps' tracks.
function Explain:clear_markers()
  self:untrack()
  self.markers:clear()
end

---Draw the markers of the steps on the file shown (duet.review.explain.markers), and track
---the lines of the steps drawn, so they follow the edits typed in the file's own buffer.
function Explain:draw_markers()
  self:untrack()
  -- Again each time: a :colorscheme clears them.
  define_highlights()
  for _, entry in ipairs(self.markers:draw()) do
    for _, k in ipairs(entry.steps) do
      self:track(k, entry.buf)
    end
  end
end

---Track the lines of step `k` in `buf` from where it is now (at[k]): an extmark from its first
---line to the start of the line after its last, which moves with the lines typed above and
---inside them, not with one put after it. A step past the end of the buffer (drawn at its last
---line) gets none: it keeps its line number; a range past it, its span.
---@param k integer
---@param buf integer
function Explain:track(k, buf)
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
  self.tracked[buf] = true
end

---The steps tracked in `buf` take the lines their tracks moved to: edits typed in the review
---(a deleted step's mark is on the nearest line, the buffer's last one at most, so the step
---keeps a track). With `reload` (the file read again, which keeps the extmarks' rows, also
---past a shorter buffer's end) not clamped: a step past the end keeps its line number.
---@param buf integer
---@param reload? boolean
function Explain:follow(buf, reload)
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
function Explain:retrack(buf)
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

---Remove the mark of the current step's range.
function Explain:clear_range()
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
function Explain:mark(k, scroll)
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
  -- DuetExplainRangeLine on every line (empty by default), up to the window's edge.
  -- Recorded as they are made, so clear_range() removes the first should a later one fail.
  local numbers = require("duet.util").has_numbers(win)
  local shown = { buf = buf, win = win, ids = {}, numbers = numbers }
  self.shown = shown
  shown.ids[#shown.ids + 1] = vim.api.nvim_buf_set_extmark(buf, self.range_ns, first - 1, 0, {
    end_row = last,
    end_col = 0,
    hl_group = "DuetExplainRangeLine",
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
    extent.number_hl_group = "DuetExplainRangeNr"
    extent.priority = 200
  else
    extent.sign_text = RANGE_BAR
    extent.sign_hl_group = "DuetExplainRangeNr"
    extent.priority = RANGE_PRIORITY
  end
  shown.ids[#shown.ids + 1] = vim.api.nvim_buf_set_extmark(buf, self.range_ns, first - 1, 0, extent)
  require("duet.review.explain.markers").scope(self.range_ns, { win })
  if scroll then
    self.markers:reveal(win, first, session.view:windows())
  end
end

---The description at position `p` as the view draws it: in parts, its markdown while the option
---is on (read now, as the markers do), so only the agent's text is markdown (not the titles);
---none at a position with a page (model.page_parts()), whose text is on the page.
---@param p integer
---@return string text the parts' texts joined by line breaks
---@return { markdown: boolean, parts: duet.markdown.Part[] } opts
function Explain:description_of(p)
  local model = require("duet.review.explain.model")
  if model.page_parts(self.walk, p) then
    return "", { markdown = markdown_on(), parts = {} }
  end
  local parts = model.description_parts(self.walk, p)
  local texts = {} ---@type string[]
  for i, part in ipairs(parts) do
    texts[i] = part.text
  end
  -- The view draws a part's markdown only while `markdown` is on.
  return table.concat(texts, "\n"), { markdown = markdown_on(), parts = parts }
end

---The name of position `p`'s page, its winbar: `Overview`, or `Step <g>.<i> · <title>`.
---@param p integer
---@return string
function Explain:page_name(p)
  local step = self.steps[p]
  return step and ("Step %d.%d · %s"):format(step.group, step.index, step.title) or "Overview"
end

---Describe position `p` in the view (description_of()) and show its page in the diff area, if
---it has one, in place of the file shown (whose markers and range go): with `focus`, the page
---focused; with `visit` (a step key, <CR>, a click: go()), a diagram of its page that failed is
---rendered again.
---@param p integer
---@param focus? boolean
---@param visit? boolean
function Explain:describe(p, focus, visit)
  local session = self.session
  ---@cast session -?
  local model = require("duet.review.explain.model")
  session.view:set_description(self:description_of(p))
  if self.page then
    -- The file's markers and range go once the page shows (show below), also one shown later
    -- (the command-line window open).
    self.page:set(p, model.page_parts(self.walk, p), self:page_name(p), { focus = focus, visit = visit })
  end
end

---Go to position `p`: make its entry current, describe it (a page shown in the diff area) and,
---for a step on a file, show the file at its range; the focus goes to its page or the diff (with
---`how.focus = false`, a click, it stays where it is).
---@param p integer
---@param how? duet.review.SelectOpts
function Explain:go(p, how)
  local session = self.session
  if not session or session.closed then
    return
  end
  local model = require("duet.review.explain.model")
  self.pos = p
  local focus = not (how and how.focus == false)
  local view = session.view
  view:set_current(model.entry_of(self.kinds, p))
  -- Its markdown drawn while the option is on (read now, as the markers do); its page.
  self:describe(p, focus, true)
  -- The current step's marker, if its file is shown; else once it is ("shown").
  self:draw_markers()
  local step = self.steps[p]
  if not (step and step.file) then
    self:clear_range()
    -- No page here either (an empty overview): the first step's file, as the explanation opens
    -- with, in place of the page shown before.
    if view:page_shown() and not model.page_parts(self.walk, p) then
      self:show_first_file(focus)
    end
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
  end, { focus = focus })
end

---Show the file of the first step that names one, at its line (none: nothing), the focus there
---with `focus`, else where it is.
---@param focus boolean
function Explain:show_first_file(focus)
  for _, step in ipairs(self.steps) do
    if step.file then
      self.session.view:show(step.file, step.side, step.line, nil, { focus = focus })
      return
    end
  end
end

---Move `delta` steps (1 or -1), without wrapping: before the first step is the overview.
---@param delta integer
function Explain:move(delta)
  local util = require("duet.util")
  local p = self.pos + delta
  if p > #self.steps then
    util.notify("explanation: this is the last step")
  elseif p < 0 then
    util.notify("explanation: this is the overview")
  else
    self:go(p)
  end
end

---The group of the current step (0 at the overview).
---@return integer
function Explain:current_group()
  return self.pos > 0 and self.steps[self.pos].group or 0
end

---Go to the first step of the group `delta` groups away (1 or -1), without wrapping: from the
---overview the next group is the first one.
---@param delta integer
function Explain:move_group(delta)
  local util = require("duet.util")
  local g = self:current_group() + delta
  if g > #self.walk.groups then
    util.notify("explanation: this is the last group")
  elseif g < 1 and self.pos == 0 then
    util.notify("explanation: this is the overview")
  elseif g < 1 then
    util.notify("explanation: this is the first group")
  else
    self:go((require("duet.review.explain.model").group_steps(self.walk, g)))
  end
end

---The outline with the reviewed marks, its current entry `current` (nil: none).
---@param current integer|nil
---@return duet.review.Outline
function Explain:outline(current)
  return {
    entries = self.entries,
    current = current,
    on_select = function(index, how)
      self:select(index, how)
    end,
    about = function(index)
      local kind = self.kinds[index]
      return kind and require("duet.review.explain.model").subject(self.walk, kind, self.at[kind.step])
    end,
  }
end

---The outline again, with the reviewed marks, its current entry the one of `pos`; with
---`keep_cursor`, the panel's cursor stays on the entry it is on.
---@param keep_cursor boolean
function Explain:redraw(keep_cursor)
  local model = require("duet.review.explain.model")
  local session = self.session
  ---@cast session -? -- a key runs on an open session
  self.entries, self.kinds = model.outline(self.walk, self.reviewed)
  session.view:set_outline(self:outline(model.entry_of(self.kinds, self.pos)), { keep_cursor = keep_cursor })
end

---The panel's entry `index` selected: go to its position.
---@param index integer
---@param how duet.review.SelectOpts
function Explain:select(index, how)
  local kind = self.kinds[index]
  if kind then
    self:go(require("duet.review.explain.model").position_of(self.walk, kind), how)
  end
end

---The entry of the panel's cursor, when the panel is the current window: true and its kind (nil
---on no entry); else false.
---@return boolean in_panel
---@return duet.explain.EntryKind|nil kind
function Explain:panel_kind()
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
function Explain:toggle()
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
    require("duet.util").notify("explanation: no step here to mark reviewed", vim.log.levels.WARN)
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
function Explain:go_unreviewed_after(group)
  local model = require("duet.review.explain.model")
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
function Explain:toggle_group()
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
    require("duet.util").notify("explanation: no group here to mark reviewed", vim.log.levels.WARN)
    return
  end
  local first, last = require("duet.review.explain.model").group_steps(self.walk, target)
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

---The explanation's keys on its review, after the owner's `owner_keys`: the step keys, `r` and the
---group keys of `keys` (config.explain_keys()); a key left out (a group key's default yields to a
---key the user set, or it clashes with the leaders of now) is not mapped.
---@param owner_keys duet.review.ExtraKey[]|nil
---@param keys duet.config.Explain
---@return duet.review.ExtraKey[]
function Explain:keys(owner_keys, keys)
  return vim.list_extend(
    vim.list_extend({}, owner_keys or {}),
    vim.tbl_filter(function(key)
      return key.lhs ~= nil
    end, {
      {
        lhs = keys.next_step,
        desc = "next step of the explanation",
        run = function()
          self:move(1)
        end,
      },
      {
        lhs = keys.prev_step,
        desc = "previous step of the explanation (before the first: the overview)",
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
        desc = "next group of the explanation",
        run = function()
          self:move_group(1)
        end,
      },
      {
        lhs = keys.prev_group,
        desc = "previous group of the explanation",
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

---The keys of a page's buffer (`keys`: config.explain_keys()): the explanation's own, the
---review's help, and the session's keys as in the diff: submit (`q`), quit (`Q`) and, in a
---review with a side conversation, `c` (about the page's position, as from its panel entry); the
---view's next and previous file, panel, filter and reload keys; `a` and `A` say a page cannot be
---annotated and change nothing; <C-o> does nothing.
---@param session duet.review.ReviewSession
---@param keys duet.config.Explain
---@return duet.explain.PageKey[]
function Explain:page_keys(session, keys)
  local lhs = require("duet.review.keys").lhs
  local util = require("duet.util")
  local out = {} ---@type duet.explain.PageKey[]
  ---@param key duet.review.ExtraKey
  local function add(key)
    out[#out + 1] = {
      lhs = key.lhs,
      desc = key.desc,
      run = function()
        if not session.closed then
          key.run(session.view)
        end
      end,
    }
  end
  for _, key in ipairs(self:keys(nil, keys)) do
    add(key)
  end
  out[#out + 1] = {
    lhs = lhs.help,
    desc = "review keys",
    run = function()
      if not session.closed then
        util.notify(table.concat(session.view:help(), "\n"))
      end
    end,
  }
  for _, name in ipairs({ "submit", "discard", "ask" }) do
    local key = session.view:extra_key(lhs[name])
    if key then
      add(key)
    end
  end
  -- The review's file, panel and reload keys, as in the diff: a file in place of the page.
  for _, name in ipairs({ "next_file", "prev_file", "panel", "filter", "reload" }) do
    local key = session.view:view_key(name)
    if key then
      out[#out + 1] = {
        lhs = lhs[name],
        desc = key.desc,
        run = function()
          if not session.closed then
            key.run(session.view)
          end
        end,
      }
    end
  end
  -- <C-o> does nothing: it would put a file's buffer in the page's window behind the review's
  -- back (<C-i> is <Tab>, the next file, above).
  out[#out + 1] = { lhs = "<C-o>", desc = "nothing in a page", run = function() end }
  for _, name in ipairs({ "annotate", "annotate_file" }) do
    out[#out + 1] = {
      lhs = lhs[name],
      desc = "a page cannot be annotated",
      run = function()
        util.notify("explanation: a page cannot be annotated", vim.log.levels.WARN)
      end,
    }
  end
  return out
end

---The view has shown file `path`: the markers on it, and the current step's range while the
---view shows its file (another file shown by <Tab>, ]a, <CR>, …: not), drawn again on the
---buffers shown.
---@param path string
function Explain:on_shown(path)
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
function Explain:on_relined(event)
  if event.buf and event.typed then
    self:follow(event.buf)
  elseif event.buf then
    self:retrack(event.buf)
  end
  if event.buf and self.markers:stale(event.buf) then
    self:draw_markers()
  else
    self.markers:draw_pad()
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
function Explain:on_option_set(option)
  -- The number, fold, sign and status columns take from the text area the note is wrapped to.
  self.markers:on_option_set(option)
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

---Watch what the explanation follows while its session is open: the options of the range's line
---numbers and the note's width, the diff windows' size and scroll, the mouse wheel.
function Explain:watch()
  local group = vim.api.nvim_create_augroup("duet.review.explain.range." .. self.nth, { clear = true })
  self.group = group
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "number", "relativenumber", "numberwidth", "foldcolumn", "signcolumn", "statuscolumn" },
    desc = "duet: the explanation range's line numbers or bar, its note's width",
    callback = function(args)
      self:on_option_set(args.match)
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: wrap the explanation's note again for the windows' new width",
    callback = function()
      self.markers:on_resized(vim.v.event.windows or {})
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: the diff's windows scrolled alike to the explanation's markers above their first lines",
    callback = function()
      self.markers:on_scrolled(vim.v.event)
    end,
  })
  self.wheel_ns = vim.api.nvim_create_namespace("duet.explain.wheel." .. self.nth)
  vim.on_key(function(key)
    self.markers:on_key(key)
  end, self.wheel_ns)
end

---The session has ended: nothing watched, nothing drawn.
function Explain:on_ended()
  vim.on_key(nil, self.wheel_ns)
  pcall(vim.api.nvim_del_augroup_by_id, self.group)
  self:clear_range()
  self:clear_markers()
end

---Open the explanation's review session from `opts`, with its outline, description and keys,
---and start following it.
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil session
---@return string|nil err
function Explain:start(opts)
  -- The keys checked again with the leaders of now: one that clashes is left out (a warning once
  -- the explanation opens).
  local keys, left_out = require("duet.config").explain_keys()
  self.walk_keys = keys
  local session, err = require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", opts, {
    outline = self:outline(1),
    description = (self:description_of(0)),
    -- The overview's text, also when its page shows it.
    side_description = require("duet.review.explain.model").description(self.walk, 0),
    keys = self:keys(opts.keys, keys),
  }))
  self.session = session
  if not session then
    return nil, err
  end
  self.page = require("duet.review.explain.page").Page.new(self.nth, {
    -- In place of the file shown: its markers and range go with it.
    show = function(buf, name)
      local ok, show_err = session.view:show_page(buf, name)
      if ok then
        self.shown_path = nil
        self:clear_range()
        self:clear_markers()
      end
      return ok, show_err
    end,
    window = function()
      return not session.closed and session.view:page_shown() and session.view:windows().new or nil
    end,
    tab = function()
      return not session.closed and session.view.tab or nil
    end,
    keys = function()
      return self:page_keys(session, keys)
    end,
  })
  -- Its buffer and autocmds go with the session, however the steps below go.
  session:on("ended", function()
    self.page:close()
  end)
  -- The overview's page, focused; an empty overview: its title in the description, the panel
  -- focused (its first step's file shown below).
  self:describe(0, true, true)
  if #left_out > 0 then
    require("duet.util").notify(
      ("explanation: %s left out, with no key here:\n%s"):format(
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
  -- The explanation starts at the overview: its page, else the first step's file (else the view
  -- would show the first file of its list), the cursor at its line and the panel focused.
  if not session.view:page_shown() then
    self:show_first_file(false)
  end
  self:watch()
  session:on("ended", function()
    self:on_ended()
  end)
  return session
end

---Open `walk` on a review session made from `opts` (duet.review.SessionOpts: the source, the
---owner's hooks, …), with the explanation's outline, description and keys.
---@param walk duet.explain.Explanation
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil session
---@return string|nil err
function M.open(walk, opts)
  return Explain.new(walk):start(opts)
end

return M
