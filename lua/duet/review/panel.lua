---@brief The file panel of a review view (duet.review.ui): a buffer `duet://review/files`
--- (filetype `duet_review_files`) in a window left of the diff. Its first line is the source's
--- label, then the view's description, if any, wrapped to the panel's width (its markdown drawn
--- when the model says so: an explanation's), then the help key,
--- then the rows of an outline (duet.review.Outline): entries with a label, marks and an indent,
--- each of which targets a file and optionally a line of it. The file list (status, `+N -M`, the
--- reviewed mark (M.REVIEWED) once reviewed and the number of annotations) is one outline, built by the view; an owner may
--- give its own. The panel draws what its view's `model()` gives and reads nothing else of the
--- view.

local M = {}

---The mark of something marked reviewed: a file in the file list, an explanation's step and a group
---whose steps all are (nf-cod-check, a Nerd Font glyph: |duet-requirements|).
M.REVIEWED = "" -- U+EAB2

-- The panel's width: a quarter of the editor, at most PANEL_WIDTH and at least PANEL_MIN.
local PANEL_WIDTH = 40
local PANEL_MIN = 20
local PANEL_NAME = "duet://review/files"

local ns = vim.api.nvim_create_namespace("duet.review")

---One row of an outline: `>` on the current entry, the marks, the indent, then the label.
---@class duet.review.OutlineEntry
---@field label string the row's text after the marks and the indent
---@field marks? string a column before the label (e.g. M.REVIEWED), padded to the widest marks of the
---outline (display width); nil or "" is blank
---@field indent? integer levels, two spaces each, between the marks and the label
---@field highlights? { [1]: integer, [2]: integer, [3]: string }[] byte ranges of the label
---(start, end) and their highlight group
---@field line_hl? string a highlight group for the whole row, under the others
---@field file? string the path of the file it targets (a duet.review.File's path); nil: an entry
---that targets no file (a heading, or text): `<CR>` (or a click) makes it current and shows nothing
---@field side? duet.Side the side of the diff its line is on, default "+" (the new side)
---@field line? integer a line of the file, in the side's numbering; nil: the file is shown and the
---owner's on_select places the cursor (before the files are listed: line 1 until it does)

---What an owner gives the view to list in its panel in place of the files.
---@class duet.review.Outline
---@field entries duet.review.OutlineEntry[]
---@field current? integer the entry marked `>`, which the panel's cursor follows
---@field on_select? fun(index: integer, opts: duet.review.SelectOpts) called after `<CR>` or a
---click made the entry at `index` current (the view has asked to show it); `opts.focus` is false
---for a click, after which the focus stays in the panel
---@field about? fun(index: integer): duet.review.Subject|nil what the entry at `index` is about, for
---a question (View:ask()); nil: nothing to say of it

---What an entry of an owner's outline is about: a text the owner shows, with no place in the code.
---@class duet.review.Subject
---@field label string a few words, for the input's title, e.g. "step 1.2"
---@field name string what it is, in words that go on a sentence, e.g. `the overview of the explanation`
---@field lines string[] its text; may be empty

---What the panel draws.
---@class duet.review.PanelModel
---@field label string the source's label, or "loading…"
---@field description? string
---@field markdown? boolean draw the description's markdown (duet.review.markdown): its markers
---hidden, its spans in their DuetMarkdown* group over DuetReviewDescription; plain when it fails
---@field parts? duet.markdown.Part[] the description in parts (drawn with draw_parts(), with
---`markdown` or not), only those with `markdown` drawn as markdown, those with `hl` in that group
---(nil: all of it as `markdown` says)
---@field filter boolean list only the files not reviewed
---@field state? string the state of the file list (`error: …`, `loading files…`, `no changes`),
---nil once there are files
---@field outline? duet.review.OutlineEntry[] the rows under the state line, if any
---@field current? integer the current entry of `outline`

---@class duet.review.PanelOpts
---@field tab integer the view's tab
---@field model fun(): duet.review.PanelModel
---@field on_buffer fun(buf: integer) called for each panel buffer made, e.g. to map keys on it
---@field anchor fun(): integer|nil the window to open the panel left of (not in the tab: the
---tab's first window)

---@class duet.review.Panel
---@field private opts duet.review.PanelOpts
---@field private buf integer
---@field private win? integer
---@field private rows table<integer, integer> panel line -> outline entry index
---@field private entries duet.review.OutlineEntry[] the outline last drawn
local Panel = {}
Panel.__index = Panel
M.Panel = Panel

---The panel's width for the editor's width: a quarter of it, between PANEL_MIN and
---PANEL_WIDTH columns.
---@return integer
local function panel_width()
  return math.max(PANEL_MIN, math.min(PANEL_WIDTH, math.floor(vim.o.columns / 4)))
end

---A panel of the view in `opts.tab`, with its buffer; its window opens with show().
---@param opts duet.review.PanelOpts
---@return duet.review.Panel
function Panel.new(opts)
  local self = setmetatable({ opts = opts, rows = {}, entries = {} }, Panel)
  self:make_buffer()
  return self
end

---@private
function Panel:make_buffer()
  local buf = require("duet.buf").scratch({ name = PANEL_NAME, filetype = "duet_review_files" })
  self.buf = buf
  local ok, err = pcall(self.opts.on_buffer, buf)
  if not ok then
    -- The view never gets the panel: its buffer would be left behind.
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    error(err, 0)
  end
end

---The panel's buffer (it may have been wiped: show() makes a new one).
---@return integer
function Panel:buffer()
  return self.buf
end

---Whether the panel is shown in the view's tab.
---@return boolean
function Panel:shown()
  local win = self.win
  return win ~= nil
    and vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_win_get_tabpage(win) == self.opts.tab
    and vim.api.nvim_win_get_buf(win) == self.buf
end

---The panel's window, or nil while it is hidden.
---@return integer|nil
function Panel:window()
  return self:shown() and self.win or nil
end

---Open the panel window left of `opts.anchor()`. The view lays out and draws it.
---@param focus boolean
---@return integer win
function Panel:show(focus)
  if not vim.api.nvim_buf_is_valid(self.buf) then
    self:make_buffer()
  end
  -- Left of the anchor (the diff's old window), or of the tab's first one when the user
  -- closed it.
  local anchor = self.opts.anchor()
  if not (anchor and vim.api.nvim_win_is_valid(anchor) and vim.api.nvim_win_get_tabpage(anchor) == self.opts.tab) then
    anchor = vim.api.nvim_tabpage_list_wins(self.opts.tab)[1]
  end
  local win = vim.api.nvim_open_win(self.buf, focus, { split = "left", win = anchor, width = panel_width() })
  self.win = win
  local wo = vim.wo[win][0]
  wo.winfixwidth = true
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = true
  wo.wrap = false
  -- A click near the window's edge must not scroll it: its release is read on the row pressed
  -- (see View:click()).
  wo.scrolloff = 0
  wo.spell = false
  wo.list = false
  return win
end

---Close the panel's window. Moving the focus out of it first is the view's job.
---@return boolean|nil ok
---@return string|nil err the window could not be closed: the panel is still shown
function Panel:hide()
  local ok, err = pcall(vim.api.nvim_win_close, self.win, false)
  if not ok then
    return nil, err
  end
  self.win = nil
  return true
end

---The width the panel's text has: its window's, else what it would get.
---@return integer
function Panel:width()
  return self:shown() and vim.api.nvim_win_get_width(self.win) or panel_width()
end

---Give the panel's window its width for the editor's width, when shown (it has
---'winfixwidth': the other windows share the rest).
function Panel:fit()
  local win = self:window()
  if win then
    vim.api.nvim_win_set_width(win, panel_width())
  end
end

---Draw the panel from the view's model. With `follow`, its cursor goes to the current entry;
---without, a cursor on an entry stays on that entry (by its index in the outline).
---@param follow? boolean
function Panel:render(follow)
  local buf = self.buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local model = self.opts.model()
  local lines = { model.label }
  local marks = { { 0, 0, -1, "DuetReviewHeader" } }
  local description = vim.trim(model.description or "")
  if description ~= "" then
    -- The panel does not wrap: the description is wrapped to its width, again on a resize.
    local width = self:width()
    local function plain(line)
      return require("duet.buf").wrap(vim.trim(line), width)
    end
    local texts, spans
    if model.markdown or model.parts then
      -- Its markdown drawn: each line's indent kept (a list's nesting, a fenced block), each span
      -- over the description's group. In parts, also without markdown: a part's own group.
      texts, spans = require("duet.review.markdown").draw_parts(
        model.parts and require("duet.review.markdown").with_markdown(model.parts, model.markdown == true)
          or { { text = model.description, markdown = true } },
        width,
        plain
      )
    else
      texts, spans =
        require("duet.review.markdown").draw_parts({ { text = description, markdown = false } }, width, plain)
    end
    local first = #lines
    for _, text in ipairs(texts) do
      lines[#lines + 1] = text
      marks[#marks + 1] = { #lines - 1, 0, -1, "DuetReviewDescription" }
    end
    for _, span in ipairs(spans) do
      marks[#marks + 1] = { first + span[1], span[2], span[3], span[4], 119 + span[5] }
    end
  end
  lines[#lines + 1] = "? help" .. (model.filter and "  [unreviewed]" or "")
  -- Without `follow`, the cursor stays on the entry it is on, though the rows above it change
  -- (e.g. a new description).
  local kept
  if not follow and self:shown() then
    kept = self.rows[vim.api.nvim_win_get_cursor(self.win)[1]]
  end
  self.rows = {}
  local current_row, kept_row
  if model.state then
    lines[#lines + 1] = model.state
  end
  local entries = model.outline or {}
  self.entries = entries
  local marks_width = 0
  for _, entry in ipairs(entries) do
    marks_width = math.max(marks_width, vim.fn.strdisplaywidth(entry.marks or ""))
  end
  for i, entry in ipairs(entries) do
    local entry_marks = entry.marks or ""
    local prefix = (i == model.current and ">" or " ")
      .. entry_marks
      .. (" "):rep(marks_width - vim.fn.strdisplaywidth(entry_marks))
      .. " "
      .. ("  "):rep(entry.indent or 0)
    lines[#lines + 1] = prefix .. entry.label
    local row = #lines - 1
    self.rows[#lines] = i
    if i == kept then
      kept_row = #lines
    end
    if i == model.current then
      current_row = #lines
    end
    if entry.line_hl then
      marks[#marks + 1] = { row, 0, -1, entry.line_hl, 100 }
    end
    local col = #prefix
    for _, hl in ipairs(entry.highlights or {}) do
      marks[#marks + 1] = { row, col + hl[1], col + hl[2], hl[3] }
    end
  end
  require("duet.buf").set_lines(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    local row, col, end_col, group = m[1], m[2], m[3], m[4]
    vim.api.nvim_buf_set_extmark(buf, ns, row, col, {
      end_row = end_col == -1 and row + 1 or row,
      end_col = end_col == -1 and 0 or end_col,
      hl_group = group,
      priority = m[5] or 110,
    })
  end
  local row = follow and current_row or kept_row
  if row and self:shown() then
    vim.api.nvim_win_set_cursor(self.win, { row, 0 })
  end
end

---The outline entry under the panel's cursor, when the panel is the current window: its index
---in the outline last drawn, and the entry.
---@return integer|nil index
---@return duet.review.OutlineEntry|nil entry
function Panel:entry_under_cursor()
  if self:shown() and vim.api.nvim_get_current_win() == self.win then
    local index = self.rows[vim.api.nvim_win_get_cursor(self.win)[1]]
    if index then
      return index, self.entries[index]
    end
  end
  return nil, nil
end

---Wipe the panel's buffer (the view lets go).
function Panel:delete()
  if vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
end

return M
