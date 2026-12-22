---@brief Annotations in a review: add, edit, delete, list and move between them, and show
--- them in the windows of the file shown, a sign on their lines and their text in virtual
--- lines below. They live in a |duet.Store|. Where a line is comes from a target
--- (duet.review.AnnotateTarget) the view gives, so the annotator knows nothing of diffs or
--- renderers: a document review can give its own.
---
--- The annotations of the file shown are anchored with extmarks in its buffers: when the
--- file's own buffer is edited, their new lines are written back to the store.
---
--- The annotations' text is kept in line in the other window by a pad of the annotator's
--- (duet.review.pad), drawn again after each render and each edit. Another owner's pad puts its
--- blank lines in a note's mark through fit(), after the note's text. A "-" annotation is drawn
--- only when there is an old window.
---
--- A target with a buffer() (duet.notes) keeps its annotations anchored there while no window
--- shows them: render() then places their marks "bare" (no sign, no text), so they follow the
--- edits of the buffer and a kept one comes back on undo, though nothing of them shows. A target whose
--- show_text() is false gets their signs only, no virtual lines. A target's mark() gives an
--- annotation a sign and highlight of its own (a stale note's), and its saved() hears of each
--- annotation added or whose text was saved (duet.notes takes its lines then).

local format = require("duet.review.format")
local util = require("duet.util")

local M = {}

---Where lines are in the view that shows the review, given by the view. "-" is shown in the
---old window, "+" and " " in the new one.
---@class duet.review.AnnotateTarget
---@field file fun(): string|nil the file shown, its path as annotated; nil: none
---@field location fun(row?: integer): { side: duet.Side, line: integer }|nil where row `row` (default: the cursor's) of the current window is; nil outside the annotated windows or on a side with no lines
---@field windows fun(): { old?: integer, new?: integer }
---@field files fun(): string[] the files of the review in order, for next()
---@field show fun(file: string, side?: duet.Side, line?: integer, done?: fun()) show `file` (switching to it if needed, maybe later) with the cursor on `line` of `side` (none: the first line of the new side), then call `done`
---@field hunk_end? fun(side: duet.Side, line: integer): integer|nil the last line of the change hunk `line` of `side` is in
---@field changed? fun() called after each change of the annotations, e.g. to draw the counts
---@field hidden? fun(a: duet.Annotation): string|nil why annotation `a` cannot be shown (e.g. its file is not listed), nil when it can: next() skips it and list() says why; default: shown when its file is in files()
---@field across? duet.review.Across the gap of the other window in line with a gap of one (the renderer's across()): the annotations' text is padded there with blank lines, so the sides stay in line
---@field layer? fun(): duet.review.Layer|nil the view's filler layer (duet.review.pad), which lays out the blocks facing filler lines for the annotations' text and the other owners' lines; nil: none
---@field drawn? fun(): integer[] the windows the annotations show in (their namespace is scoped to them), and whose resize wraps their text again; default: the old and new windows()
---@field buffer? fun(): integer|nil the buffer the annotations are anchored in while windows() gives no window: render() places their marks there bare (no sign, no text: seen in no window), so they follow its edits and the kept ones stay; default: none, nothing is placed then
---@field words? duet.review.AnnotateWords the words of the messages and the input's title; default `{ context = "review", noun = "annotation" }`
---@field show_text? fun(): boolean whether the annotations' text (their virtual lines) is drawn; default true: false draws their signs only
---@field mark? fun(a: duet.Annotation): duet.review.AnnotateMark|nil the sign and highlight of annotation `a` in place of the default (or a question's) ones; nil: those
---@field saved? fun(id: integer) called after annotation `id` was added or its text saved, before it is drawn again and changed()

---The sign of an annotation and the highlight of its sign and text (duet.review.AnnotateTarget `mark`).
---@class duet.review.AnnotateMark
---@field sign string
---@field hl string

---The words an annotator's messages use: "<context>: no <noun> here".
---@class duet.review.AnnotateWords
---@field context string the prefix of its messages, e.g. "review"
---@field noun string what an annotation is called, e.g. "annotation"

---@type duet.review.AnnotateWords
local WORDS = { context = "review", noun = "annotation" }

local INPUT_NAME = "duet://review/annotation"
local HL = "DuetAnnotation"
-- An annotation that asks a question (duet.review.format.is_question()).
local QUESTION_HL = "DuetAnnotationQuestion"
-- revdiff's `(?i)\bhunk\b`, on the lowered text.
local HUNK = "%f[%w_]hunk%f[^%w_]"

-- Makes each annotator's augroup unique.
local count = 0

---The place of an annotation as its header names it, without `## `.
---@param a duet.AnnotationRecord|duet.AnnotationPlace
---@return string
local function place(a)
  if a.file_level then
    return ("%s (file-level)"):format(a.file)
  end
  if a.end_line then
    return ("%s:%d-%d (%s)"):format(a.file, a.start_line, a.end_line, a.side)
  end
  return ("%s:%d (%s)"):format(a.file, a.start_line, a.side)
end

---Whether the text asks for the whole hunk: the word "hunk", in any case.
---@param text string
---@return boolean
function M.mentions_hunk(text)
  return text:lower():find(HUNK) ~= nil
end

---@class duet.review.Anchor
---@field id integer the annotation's
---@field virt integer the extmark of its text
---@field clamped boolean drawn on another line than its own (past the end of the buffer)

---The blank lines of another owner's pad, in an annotation's text mark or a mark of their own.
---@class duet.review.Guest
---@field row integer where they are: the pad's row, then where their mark moved with the edits
---@field blank table[]
---@field mark? integer the mark they are in (nil while none is drawn)
---@field own? boolean the mark is their own, not an annotation's text
---@field hidden? integer the text mark they were in when its lines were deleted (rehome_guests())

---@class duet.review.Annotator
---@field store duet.Store
---@field target duet.review.AnnotateTarget
---@field ns integer the extmark namespace of its marks, its own: two reviews may show one buffer
---@field private pad duet.review.Pad the blank lines in line with the annotations' text, in the other window
---@field private guests table<string, table<integer, table<integer, duet.review.Guest>>> by pad tag, buffer and the row the pad gave: the blank lines another owner's pad fitted (fit())
---@field private group integer
---@field private marks table<integer, table<integer, duet.review.Anchor>> by buffer: anchor extmark -> its annotation
---@field private kept table<integer, { buf: integer, anchor: integer, virt: integer, stuck?: boolean, joined?: integer }> by
---annotation id: anchors whose lines were deleted, or that could not move (`stuck`: another
---annotation is there): render() keeps them where they are rather than drawing them at their
---stored lines
---@field private topfill_key? string the file-level text render() last scrolled up to
---@field private input? { win: integer, buf: integer, finish: fun(save: boolean, focus: boolean) }
---@field private last? { id: integer, file: string, win: integer, row: integer } where show() went last
local Annotator = {}
Annotator.__index = Annotator
M.Annotator = Annotator

---The text drawn below row `row` of `buf` (the latest annotation's there), or nil.
---@private
---@param buf integer
---@param row integer
---@return { id: integer, col: integer, virt_lines: table[] }|nil
function Annotator:text_at(buf, row)
  local found
  for _, m in pairs(self.marks[buf] or {}) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, m.virt, { details = true })
    local details = pos[3]
    if
      pos[1] == row
      and details
      and details.virt_lines
      and not details.virt_lines_above
      and not details.invalid
      and (not found or m.virt > found.id)
    then
      found = { id = m.virt, col = pos[2], virt_lines = details.virt_lines }
    end
  end
  return found
end

---Put the blank lines `blank` of the pad tagged `tag` after the text of the annotation drawn
---below row `row` of `buf`, in place of those of that pad it had (see duet.review.Fit): in the
---text's own mark, so they come after it on screen.
---
---Another owner's pad (the explanation's, through the view's fit()) is a guest: its lines are
---always taken, after the text there, else in a mark of their own, and kept until that pad drops
---them: render() puts them back after the text it draws, so a note added, edited or deleted
---there has them after it (or, gone, leaves them in a mark of their own).
---@param buf integer
---@param row integer
---@param blank table[]
---@param tag string
---@return boolean taken whether an annotation's text is drawn there, or the pad is a guest
function Annotator:fit(buf, row, blank, tag)
  if tag == self.pad.tag then
    local found = self:text_at(buf, row)
    if found then
      self:set_text_lines(buf, found.id, require("duet.review.pad").refit(found.virt_lines, blank, tag))
    end
    return found ~= nil
  end
  local bufs = self.guests[tag] or {}
  self.guests[tag] = bufs
  bufs[buf] = bufs[buf] or {}
  local guest = bufs[buf][row]
  if guest then
    self:unplace(buf, guest, tag)
  end
  bufs[buf][row] = nil
  if #blank > 0 and vim.api.nvim_buf_is_valid(buf) then
    guest = { row = row, blank = blank }
    bufs[buf][row] = guest
    self:place(buf, guest, tag)
  end
  return true
end

---Set the lines of text mark `id` of `buf` to `virt`, where it is.
---@private
---@param buf integer
---@param id integer
---@param virt table[]
function Annotator:set_text_lines(buf, id, virt)
  local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, id, {})
  if pos[1] then
    vim.api.nvim_buf_set_extmark(buf, self.ns, pos[1], pos[2], { id = id, virt_lines = virt, invalidate = true })
  end
end

---Draw the blank lines of `guest` (of the pad tagged `tag`) after the text drawn below its row
---of `buf`, else in a mark of their own.
---@private
---@param buf integer
---@param guest duet.review.Guest
---@param tag string
function Annotator:place(buf, guest, tag)
  local found = self:text_at(buf, guest.row)
  if found then
    self:set_text_lines(buf, found.id, require("duet.review.pad").refit(found.virt_lines, guest.blank, tag))
    guest.mark, guest.own = found.id, false
  else
    local row = math.min(guest.row, vim.api.nvim_buf_line_count(buf) - 1)
    guest.mark = vim.api.nvim_buf_set_extmark(buf, self.ns, row, 0, { virt_lines = guest.blank })
    guest.own = true
  end
end

---Take the blank lines of `guest` (of the pad tagged `tag`) out of the mark they are in, where
---it moved with the edits: its row is where they were.
---@private
---@param buf integer
---@param guest duet.review.Guest
---@param tag string
function Annotator:unplace(buf, guest, tag)
  local id = guest.mark
  guest.mark = nil
  if not (id and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, id, { details = true })
  if not pos[1] then
    return
  end
  guest.row = pos[1]
  -- Moved out of a text whose lines were deleted (rehome_guests()): back at it once undo brought
  -- them back.
  local hidden = guest.hidden and vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, guest.hidden, { details = true })
  if hidden and hidden[1] and not (hidden[3] and hidden[3].invalid) then
    guest.row, guest.hidden = hidden[1], nil
  end
  if guest.own then
    vim.api.nvim_buf_del_extmark(buf, self.ns, id)
  elseif pos[3] and pos[3].virt_lines and not pos[3].invalid then
    self:set_text_lines(buf, id, require("duet.review.pad").refit(pos[3].virt_lines, {}, tag))
  end
end

---Move the guests' blank lines in `buf` out of an annotation's text whose lines were deleted
---(its mark invalid: hidden with it) into a mark of their own where it is, so they still show.
---The hidden copy goes when the text is drawn again (undo brings the lines back: render()).
---@private
---@param buf integer
function Annotator:rehome_guests(buf)
  for _, bufs in pairs(self.guests) do
    for _, guest in pairs(bufs[buf] or {}) do
      if guest.mark and not guest.own then
        local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, guest.mark, { details = true })
        if pos[1] and pos[3] and pos[3].invalid then
          guest.row, guest.hidden = pos[1], guest.mark
          local row = math.min(guest.row, vim.api.nvim_buf_line_count(buf) - 1)
          guest.mark = vim.api.nvim_buf_set_extmark(buf, self.ns, row, 0, { virt_lines = guest.blank })
          guest.own = true
        end
      end
    end
  end
end

---Put the guests' blank lines (see fit()) back on the buffers `shown`, after the text drawn
---again.
---@private
---@param shown table<integer, true>
function Annotator:refit_guests(shown)
  for tag, bufs in pairs(self.guests) do
    for buf, guests in pairs(bufs) do
      if shown[buf] and vim.api.nvim_buf_is_valid(buf) then
        for _, guest in pairs(guests) do
          self:place(buf, guest, tag)
        end
      end
    end
  end
end

---An annotator of the annotations in `store`, for the view that gives `target`.
---@param store duet.Store
---@param target duet.review.AnnotateTarget
---@return duet.review.Annotator
function Annotator.new(store, target)
  count = count + 1
  local self = setmetatable({
    store = store,
    target = target,
    ns = vim.api.nvim_create_namespace("duet.review.annotate." .. count),
    group = vim.api.nvim_create_augroup("duet.review.annotate." .. count, { clear = true }),
    marks = {},
    kept = {},
    guests = {},
  }, Annotator)
  self.pad = require("duet.review.pad").Pad.new(function(win, gap)
    return target.across and target.across(win, gap) or nil
  end, function(buf, row, blank, tag)
    return self:fit(buf, row, blank, tag)
  end, function()
    return target.layer and target.layer() or nil
  end)
  return self
end

---The words of the messages (duet.review.AnnotateTarget.words).
---@private
---@return duet.review.AnnotateWords
function Annotator:words()
  return self.target.words or WORDS
end

---Draw again and tell the view.
---@private
function Annotator:changed()
  self:render()
  if self.target.changed then
    self.target.changed()
  end
end

---The annotation of the file shown at `a`'s place (same side and start line, or the
---file-level one), if any.
---@private
---@param a duet.AnnotationPlace
---@return duet.Annotation|nil
function Annotator:at_place(a)
  return self.store:at(a)
end

---The window the cursor is in: "old", "new" or nil.
---@private
---@return "old"|"new"|nil
function Annotator:window()
  local win = vim.api.nvim_get_current_win()
  local wins = self.target.windows()
  if win == wins.old then
    return "old"
  elseif win == wins.new then
    return "new"
  end
  return nil
end

---The annotations under the cursor: of the file shown, one drawn in the cursor's window
---whose lines (as drawn) hold the cursor's line, or in the old window on a context line,
---one of that line in the new one; on the first line, also the file-level one.
---@return duet.Annotation[]
function Annotator:under_cursor()
  local out = {}
  local a = self:line_under_cursor()
  if a then
    out[1] = a
  end
  local file = self.target.file()
  if file and self:window() and vim.api.nvim_win_get_cursor(0)[1] == 1 then
    for _, b in ipairs(self.store:list(file)) do
      if b.file_level then
        out[#out + 1] = b
      end
    end
  end
  return out
end

---The annotation under the cursor (see under_cursor()): the line's, else the file's.
---@return duet.Annotation|nil
function Annotator:at_cursor()
  return self:under_cursor()[1]
end

---Call `fn` with the annotation under the cursor, chosen with vim.ui.select() when both a
---line's and the file's are there; say so when there is none.
---@private
---@param fn fun(a: duet.Annotation)
function Annotator:with_cursor(fn)
  local all = self:under_cursor()
  local words = self:words()
  if #all == 0 then
    util.notify(("%s: no %s here"):format(words.context, words.noun), vim.log.levels.WARN)
    return
  end
  if #all == 1 then
    fn(all[1])
    return
  end
  vim.ui.select(all, {
    prompt = ("Which %s?"):format(words.noun),
    format_item = function(a)
      return place(a) .. " " .. vim.split(a.text, "\n", { plain = true })[1]
    end,
  }, function(a)
    if a then
      fn(a)
    end
  end)
end

---The line annotation under the cursor (see under_cursor()).
---@private
---@return duet.Annotation|nil
function Annotator:line_under_cursor()
  local file = self.target.file()
  local window = self:window()
  if not file or not window then
    return nil
  end
  local buf = vim.api.nvim_get_current_buf()
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local found, found_start
  local function consider(a, start, stop)
    -- The innermost one: the latest start.
    if row >= start and row <= stop and (not found or start >= found_start) then
      found, found_start = a, start
    end
  end
  for mark, anchor in pairs(self.marks[buf] or {}) do
    local a = self.store:find(anchor.id)
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, mark, { details = true })
    if a and pos[1] and not pos[3].invalid then
      consider(a, pos[1] + 1, (pos[3].end_row or pos[1]) + 1)
    end
  end
  local loc = window == "old" and not found and self.target.location()
  if loc and loc.side == " " then
    row = loc.line
    for a in self.store:each(file) do
      if a.side == " " then
        consider(a, a.start_line, a.end_line or a.start_line)
      end
    end
  end
  -- A copy: `found` is the store's own record (Store:find()), which the caller may keep.
  return found and vim.deepcopy(found) or nil
end

---Open the input of an annotation, or of the `what` given, in a float under the cursor. `on_save`
---gets the text, without trailing blank lines, unless it is empty (then `on_empty` is called, if
---given); when it returns false (nothing saved), the input opens again with that text. A
---cancelled input calls neither.
---@private
---@param text string
---@param title string
---@param on_save fun(text: string): boolean|nil
---@param opts? { what?: string, on_empty?: fun() }
function Annotator:open_input(text, title, on_save, opts)
  opts = opts or {}
  local what = opts.what or self:words().noun
  if self.input then
    self.input.finish(false, false)
  end
  local from = vim.api.nvim_get_current_win()
  local lines = vim.split(text, "\n", { plain = true })
  -- Hidden, not wiped, when its window closes: `:q` on a changed text closes it (and so
  -- cancels) rather than failing with E37. finish() wipes it.
  local buf = require("duet.buf").scratch({
    name = INPUT_NAME,
    lines = lines,
    buftype = "acwrite",
    bufhidden = "hide",
    modifiable = true,
  })
  pcall(function()
    vim.bo[buf].filetype = "markdown"
  end)
  vim.bo[buf].modified = false
  local width = math.max(20, math.min(80, vim.api.nvim_win_get_width(from) - 4))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = math.min(10, math.max(3, #lines)),
    border = "rounded",
    title = (" %s: %s "):format(what, title),
    style = "minimal",
  })
  vim.wo[win][0].wrap = true

  local done = false
  ---@param save boolean
  ---@param focus boolean go back to the window the input came from
  ---@param got? string[] the text, when the buffer may be gone (`:wq`)
  local function finish(save, focus, got)
    if done then
      return
    end
    done = true
    self.input = nil
    got = got or (vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false)) or {}
    pcall(vim.api.nvim_clear_autocmds, { group = self.group, buffer = buf })
    -- Insert mode ends only when the float has it: leaving the float for another window
    -- (which cancels) keeps the mode the user has there.
    local current = vim.api.nvim_get_current_win() == win
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    if focus and vim.api.nvim_win_is_valid(from) then
      vim.api.nvim_set_current_win(from)
    end
    if current then
      vim.cmd.stopinsert()
    end
    if not save then
      return
    end
    while #got > 0 and vim.trim(got[#got]) == "" do
      got[#got] = nil
    end
    local saved = table.concat(got, "\n")
    if vim.trim(saved) ~= "" then
      if on_save(saved) == false then
        self:open_input(saved, title, on_save, opts)
      end
    elseif opts.on_empty then
      opts.on_empty()
    end
  end
  self.input = { win = win, buf = buf, finish = finish }

  local function map(modes, lhs, save, desc)
    vim.keymap.set(modes, lhs, function()
      finish(save, true)
    end, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  map({ "n", "i" }, "<C-s>", true, "save the " .. what)
  map("n", "<Esc>", false, "cancel the " .. what)
  map("n", "q", false, "cancel the " .. what)
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = self.group,
    buffer = buf,
    desc = "duet: save the " .. what,
    callback = function()
      vim.bo[buf].modified = false
      -- Closing the window from the autocommand of :w fails: on the next turn, with the text
      -- read now, as `:wq` wipes the buffer before then.
      local got = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.schedule(function()
        finish(true, true, got)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = self.group,
    buffer = buf,
    desc = ("duet: cancel the %s once its window is left"):format(what),
    callback = function()
      vim.schedule(function()
        finish(false, false)
      end)
    end,
  })

  if text == "" then
    vim.cmd.startinsert()
  else
    vim.api.nvim_win_set_cursor(win, { #lines, math.max(0, #lines[#lines] - 1) })
  end
end

---Save an annotation at `at` with `text`: added (replacing the one at its place), with the range of its
---hunk when the text asks for it (see mentions_hunk()).
---@private
---@param at duet.AnnotationPlace
---@param text string
function Annotator:save(at, text)
  local input = vim.deepcopy(at) --[[@as duet.AnnotationInput]]
  input.text = text
  if not input.file_level and not input.end_line and input.side ~= " " and self.target.hunk_end then
    if M.mentions_hunk(text) then
      local last = self.target.hunk_end(input.side, input.start_line)
      if last and last > input.start_line then
        input.end_line = last
      end
    end
  end
  local saved, err = self.store:add(input)
  if not saved then
    util.notify(util.error_line(self:words().context, err), vim.log.levels.ERROR)
    return
  end
  self:saved(saved.id)
end

---After annotation `id` was saved: drawn anew at its stored place.
---@private
---@param id integer
function Annotator:saved(id)
  local kept = self.kept[id]
  if kept then
    self.kept[id] = nil
    if vim.api.nvim_buf_is_valid(kept.buf) then
      pcall(vim.api.nvim_buf_del_extmark, kept.buf, self.ns, kept.anchor)
      pcall(vim.api.nvim_buf_del_extmark, kept.buf, self.ns, kept.virt)
    end
  end
  if self.target.saved then
    self.target.saved(id)
  end
  self:changed()
end

---Whether annotation `id`'s anchor is kept off its stored place (its lines deleted or joined,
---or it could not move onto another one's line): its stored lines are not where its text is.
---@param id integer
---@return boolean
function Annotator:is_kept(id)
  return self.kept[id] ~= nil
end

---Save the edited text of annotation `a` (`e`): where it is now (an edit of the file may have
---moved it while the input was open), else, when it is gone, added at `a`'s place.
---@private
---@param a duet.Annotation
---@param text string
function Annotator:save_edit(a, text)
  local now = self.store:get(a.id)
  if not now then
    self:save(a, text)
    return
  end
  local fields = { text = text }
  if not now.file_level and not now.end_line and now.side ~= " " and self.target.hunk_end then
    if M.mentions_hunk(text) then
      local last = self.target.hunk_end(now.side, now.start_line)
      if last and last > now.start_line then
        fields.end_line = last
      end
    end
  end
  local saved, err = self.store:update(a.id, fields)
  if not saved then
    util.notify(util.error_line(self:words().context, err), vim.log.levels.ERROR)
    return
  end
  self:saved(saved.id)
end

---Open the input of an annotation at `input`'s place, with the text of the one there. When
---another annotation came to the place while the input was open (an edit or a reload of the
---file moved it there, or another editor's store), it is not replaced: nothing is saved, with
---an error, and the input opens again with its text.
---@private
---@param input duet.AnnotationPlace
function Annotator:input_at(input)
  local existing = self:at_place(input)
  if existing and input.end_line == nil then
    input.end_line = existing.end_line
  end
  local id = existing and existing.id
  self:open_input(existing and existing.text or "", place(input), function(text)
    local now = self:at_place(input)
    if now and now.id ~= id then
      local words = self:words()
      util.notify(
        ("%s: another %s moved onto %s: not saved"):format(words.context, words.noun, place(input)),
        vim.log.levels.ERROR
      )
      return false
    end
    self:save(input, text)
  end)
end

---The place of the line under the cursor; nil, said to the user, without one.
---@private
---@return duet.AnnotationPlace|nil
function Annotator:line_place()
  local file, loc = self.target.file(), self.target.location()
  if not file or not loc then
    util.notify(self:words().context .. ": no line here", vim.log.levels.WARN)
    return nil
  end
  return { file = file, side = loc.side, start_line = loc.line }
end

---The place of rows `first` to `last` of the current window. Both ends must be removed lines,
---or neither: "-" lines have old-file numbers, the others new ones. Nil, said to the user, when
---they are not a place.
---@private
---@param first integer
---@param last integer
---@return duet.AnnotationPlace|nil
function Annotator:range_place(first, last)
  if first > last then
    first, last = last, first
  end
  local file = self.target.file()
  local a, b = self.target.location(first), self.target.location(last)
  if not file or not a or not b then
    util.notify(self:words().context .. ": no line here", vim.log.levels.WARN)
    return nil
  end
  if (a.side == "-") ~= (b.side == "-") then
    util.notify(self:words().context .. ": a range must not mix removed and other lines", vim.log.levels.ERROR)
    return nil
  end
  local side = (a.side == "+" or b.side == "+") and "+" or a.side
  local start, stop = math.min(a.line, b.line), math.max(a.line, b.line)
  return { file = file, side = side, start_line = start, end_line = stop > start and stop or nil }
end

---The place of the lines of the Visual selection (see range_place()), leaving Visual mode.
---@private
---@return duet.AnnotationPlace|nil
function Annotator:visual_place()
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  vim.cmd("normal! \27")
  return self:range_place(first, last)
end

---Annotate the line under the cursor (`a`).
function Annotator:add_line()
  local at = self:line_place()
  if at then
    self:input_at(at)
  end
end

---Annotate rows `first` to `last` of the current window (see range_place()).
---@param first integer
---@param last integer
function Annotator:add_range(first, last)
  local at = self:range_place(first, last)
  if at then
    self:input_at(at)
  end
end

---Annotate the lines of the Visual selection, leaving Visual mode (`a` in Visual mode).
function Annotator:add_visual()
  local at = self:visual_place()
  if at then
    self:input_at(at)
  end
end

---Annotate the file shown as a whole (`A`).
function Annotator:add_file()
  local file = self.target.file()
  if not file then
    return util.notify(self:words().context .. ": no file here", vim.log.levels.WARN)
  end
  self:input_at({ file = file, file_level = true })
end

---A question about a place of the review (not an annotation: it is not saved).
---@class duet.review.Question
---@field place string the place as an annotation's header names it, e.g. `lua/a.lua:43-67 (+)`; or
---what the question is about, in words, when that has no place (duet.review.Subject.name)
---@field lines string[] the lines asked about, as the window shows them, or the text without a
---place; none for a whole file
---@field text string the question; "" when the input was left empty
---@field context? duet.review.Subject what the review is at, when the question is about a place

---Open the input of a question, titled `title`, about `name`, then call `cb` with it on a later
---turn, also with an empty text.
---@private
---@param title string
---@param name string the question's `place`
---@param lines string[] the lines to quote
---@param cb fun(question: duet.review.Question)
function Annotator:ask_about(title, name, lines, cb)
  local function done(text)
    -- On the next turn: the Insert mode of the input ends first, so `cb` may go to a terminal and
    -- enter Terminal mode there.
    vim.schedule(function()
      cb({ place = name, lines = lines, text = text })
    end)
  end
  self:open_input("", title, done, {
    what = "question",
    on_empty = function()
      done("")
    end,
  })
end

---Ask about the place `at` (see ask_about()).
---@private
---@param at duet.AnnotationPlace
---@param lines string[] the lines to quote
---@param cb fun(question: duet.review.Question)
function Annotator:ask_at(at, lines, cb)
  local name = place(at)
  self:ask_about(name, name, lines, cb)
end

---Ask about `subject`, which has no place in the code (see ask_about()).
---@param subject duet.review.Subject
---@param cb fun(question: duet.review.Question)
function Annotator:ask_subject(subject, cb)
  self:ask_about(subject.label, subject.name, subject.lines, cb)
end

---Ask about rows `first` to `last` of the current window, whose place is `at` (nil: nothing). The
---lines quoted are those rows as shown now, not read by the place: from the old window, a place
---between unchanged lines has new-file numbers, though removed lines were selected with them.
---@private
---@param at duet.AnnotationPlace|nil
---@param first integer
---@param last integer
---@param cb fun(question: duet.review.Question)
function Annotator:ask_rows(at, first, last, cb)
  if at then
    self:ask_at(at, vim.api.nvim_buf_get_lines(0, first - 1, last, false), cb)
  end
end

---Ask about the line under the cursor (see ask_at()).
---@param cb fun(question: duet.review.Question)
function Annotator:ask_line(cb)
  local row = vim.fn.line(".")
  self:ask_rows(self:line_place(), row, row, cb)
end

---Ask about the lines of the Visual selection, leaving Visual mode (see ask_at()).
---@param cb fun(question: duet.review.Question)
function Annotator:ask_visual(cb)
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  self:ask_rows(self:visual_place(), math.min(first, last), math.max(first, last), cb)
end

---Ask about the file `file` as a whole (see ask_at()).
---@param file string
---@param cb fun(question: duet.review.Question)
function Annotator:ask_file(file, cb)
  self:ask_at({ file = file, file_level = true }, {}, cb)
end

---Edit the annotation under the cursor (`e`).
function Annotator:edit()
  self:with_cursor(function(a)
    self:open_input(a.text, place(a), function(text)
      self:save_edit(a, text)
    end)
  end)
end

---Delete the annotation under the cursor (`d`), once confirmed when its text has more
---than one line.
function Annotator:delete()
  self:with_cursor(function(a)
    self:delete_one(a)
  end)
end

---Delete `a`, once confirmed when its text has more than one line.
---@private
---@param a duet.Annotation
function Annotator:delete_one(a)
  local function delete()
    self.store:delete(a.id)
    self:changed()
  end
  local n = #vim.split(a.text, "\n", { plain = true })
  if n == 1 then
    delete()
    return
  end
  local prompt = ("Delete the %s (%d lines)?"):format(self:words().noun, n)
  vim.ui.select({ "Delete", "Keep" }, { prompt = prompt }, function(choice)
    if choice == "Delete" then
      delete()
    end
  end)
end

---Show annotation `a`.
---@private
---@param a duet.Annotation
function Annotator:show(a)
  local function done()
    local win = vim.api.nvim_get_current_win()
    self.last = { id = a.id, file = a.file, win = win, row = vim.api.nvim_win_get_cursor(win)[1] }
  end
  if a.file_level then
    self.target.show(a.file, nil, nil, done)
  else
    self.target.show(a.file, a.side, a.start_line, done)
  end
end

---Why annotation `a` cannot be shown, nil when it can: the target's hidden(), else whether its
---file is among `files` (a set of the target's files()).
---@private
---@param a duet.Annotation
---@param files table<string, any>
---@return string|nil
function Annotator:hidden(a, files)
  if self.target.hidden then
    return self.target.hidden(a)
  end
  if not files[a.file] then
    return ("review: %s is not in this review"):format(a.file)
  end
  return nil
end

---Go to the next annotation (`step` 1, `]a`) or the previous one (-1, `[a`), across the
---files of the review in order, wrapping around.
---@param step integer
function Annotator:next(step)
  local index = {}
  for i, path in ipairs(self.target.files()) do
    index[path] = i
  end
  local all = {}
  for _, a in ipairs(self.store:list()) do
    if index[a.file] and not self:hidden(a, index) then
      all[#all + 1] = a
    end
  end
  if #all == 0 then
    util.notify(
      self.store:count() > 0 and "review: no annotation can be shown here (@ lists them)" or "review: no annotations"
    )
    return
  end
  local function before(a, b)
    if a.file ~= b.file then
      return (index[a.file] or 0) < (index[b.file] or 0)
    end
    return format.compare(a, b)
  end
  table.sort(all, before)
  local file = self.target.file() or ""
  -- Where the last move went, while the cursor stays there: a file-level annotation is shown
  -- on a line of the file, which would come after it.
  local last, cursor = self.last, nil
  local win = vim.api.nvim_get_current_win()
  if last and last.file == file and last.win == win and last.row == vim.api.nvim_win_get_cursor(win)[1] then
    cursor = self.store:get(last.id)
  end
  if not cursor then
    local loc = self.target.location()
    cursor = { file = file, file_level = loc == nil, side = loc and loc.side, start_line = loc and loc.line }
  end
  local pick
  if step > 0 then
    for _, a in ipairs(all) do
      if before(cursor, a) then
        pick = a
        break
      end
    end
    pick = pick or all[1]
  else
    for i = #all, 1, -1 do
      if before(all[i], cursor) then
        pick = all[i]
        break
      end
    end
    pick = pick or all[#all]
  end
  self:show(pick)
end

---List every annotation and go to the one chosen (`@`).
function Annotator:list()
  local all = self.store:list()
  if #all == 0 then
    return util.notify("review: no annotations")
  end
  local files = {}
  for _, path in ipairs(self.target.files()) do
    files[path] = true
  end
  vim.ui.select(all, {
    prompt = "Annotations",
    format_item = function(a)
      return place(a) .. " " .. vim.split(a.text, "\n", { plain = true })[1]
    end,
  }, function(a)
    if not a then
      return
    end
    local why = self:hidden(a, files)
    if why then
      return util.notify(why, vim.log.levels.WARN)
    end
    self:show(a)
  end)
end

---Write the lines the anchors of `buf` moved to back to the store (the buffer was edited).
---@private
---@param buf integer
function Annotator:sync(buf)
  self:rehome_guests(buf)
  local pending = {}
  local changed = false
  for mark, anchor in pairs(self.marks[buf] or {}) do
    local id = anchor.id
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, mark, { details = true })
    local a = self.store:find(id)
    -- A clamped one was drawn on another line than its own: it keeps its place. So does one
    -- whose lines are deleted, and its marks stay where they are, so undo brings them back.
    if a and pos[1] and pos[3].invalid then
      self.kept[id] = { buf = buf, anchor = mark, virt = anchor.virt }
    elseif a and pos[1] and pos[2] ~= 0 and not anchor.clamped then
      -- Its first line was joined to the one above (`J`): its place stays as stored and its
      -- marks where the join put them, until the join is undone (undo does not move them
      -- back): then it is drawn at its place again.
      local seq = vim.api.nvim_buf_call(buf, function()
        return vim.fn.undotree().seq_cur
      end)
      local kept = self.kept[id]
      if not (kept and kept.joined) then
        self.kept[id] = { buf = buf, anchor = mark, virt = anchor.virt, joined = seq }
      elseif seq < kept.joined then
        self.kept[id] = nil
        changed = true
      end
    elseif a and pos[1] and not anchor.clamped then
      local start = pos[1] + 1
      -- The text's mark is on the last line; when that line is deleted (it is invalid), the
      -- anchor's end went to the start of the next one: the range ends on the line before.
      local virt = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, anchor.virt, { details = true })
      local end_row
      if virt[1] and not virt[3].invalid then
        end_row = virt[1]
      else
        end_row = pos[3].end_row or pos[1]
        if (pos[3].end_col or 0) == 0 and end_row > pos[1] then
          end_row = end_row - 1
        end
        -- Its text is drawn again on the new last line.
        changed = true
      end
      local stop = math.max(start, end_row + 1)
      if start ~= a.start_line or stop ~= (a.end_line or a.start_line) then
        pending[#pending + 1] = { id = id, start_line = start, end_line = stop > start and stop or false }
        pending[#pending].kept = { buf = buf, anchor = mark, virt = anchor.virt, stuck = true }
        pending[#pending].warned = self.kept[id] and self.kept[id].stuck
      elseif self.kept[id] then
        -- Back where it was stored (e.g. undo).
        self.kept[id] = nil
        changed = true
      end
    end
  end
  if #pending == 0 then
    if changed then
      self:changed()
    end
    return
  end
  -- One moving onto the old place of another goes once that one has moved.
  local moved = true
  while moved and #pending > 0 do
    moved = false
    local left = {}
    for _, p in ipairs(pending) do
      local ok, err = self.store:update(p.id, { start_line = p.start_line, end_line = p.end_line })
      if ok then
        moved = true
        self.kept[p.id] = nil
      else
        p.err = err
        left[#left + 1] = p
      end
    end
    pending = left
  end
  -- Those that cannot move stay where the edit put them, and in the store where they were;
  -- the user is told once, not on each edit while they stay stuck.
  local new = 0
  for _, p in ipairs(pending) do
    require("duet.log").debug("review: annotation %d stays: %s", p.id, p.err)
    self.kept[p.id] = p.kept
    if not p.warned then
      new = new + 1
    end
  end
  if new > 0 then
    local words = self:words()
    util.notify(
      ("%s: %d %s(s) cannot move onto the line of another one: saved at their old lines"):format(
        words.context,
        new,
        words.noun
      ),
      vim.log.levels.WARN
    )
  end
  self:changed()
end

---Write the lines the anchors moved to back to the store now, in every buffer the
---annotations are drawn in that can be edited: before the store is read (e.g. to submit
---the annotations), as TextChanged may not have come yet after an edit.
function Annotator:sync_all()
  local bufs = {}
  for buf in pairs(self.marks) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modifiable then
      bufs[#bufs + 1] = buf
    end
  end
  for _, buf in ipairs(bufs) do
    self:sync(buf)
  end
end

---Clear what render() drew and its autocommands, but the marks of the kept anchors.
---@private
function Annotator:clear()
  -- First, while the marks are known: a kept text drops the pad's blank lines.
  self.pad:clear()
  -- Other pads' blank lines out of their marks, each where its mark moved to (render() draws
  -- them again there); those of a buffer gone, dropped.
  for tag, bufs in pairs(self.guests) do
    for buf, guests in pairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        for _, guest in pairs(guests) do
          self:unplace(buf, guest, tag)
        end
      else
        bufs[buf] = nil
      end
    end
  end
  local keep = {}
  for _, k in pairs(self.kept) do
    keep[k.anchor], keep[k.virt] = true, true
  end
  for buf in pairs(self.marks) do
    if vim.api.nvim_buf_is_valid(buf) then
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, self.ns, 0, -1, {})) do
        if not keep[m[1]] then
          vim.api.nvim_buf_del_extmark(buf, self.ns, m[1])
        end
      end
    end
  end
  self.marks = {}
  -- All but the input's own (buffer-local) ones. A global autocmd has no `buffer`: it goes too,
  -- input open or not, or each render would add a WinResized that renders again (#548).
  local input = self.input and self.input.buf
  for _, au in ipairs(vim.api.nvim_get_autocmds({ group = self.group })) do
    ---@diagnostic disable-next-line: undefined-field -- Neovim 0.11 has only `buffer` (0.12 adds `buf`)
    if not (input and au.buflocal and au.buffer == input) then
      pcall(vim.api.nvim_del_autocmd, au.id)
    end
  end
end

---The text of an annotation as drawn in `win`: wrapped to its text area (without the sign,
---number and fold columns), the first line after `first`, the others after `indent`.
---@param text string
---@param win integer
---@param first string
---@param indent string
---@param hl string
---@return table[]
local function text_lines(text, win, first, indent, hl)
  local info = vim.fn.getwininfo(win)[1]
  local width = info.width - info.textoff - #indent
  local virt = {}
  for i, piece in ipairs(require("duet.buf").wrap(text, math.max(20, width))) do
    virt[i] = { { (i == 1 and first or indent) .. piece, hl } }
  end
  return virt
end

---The window annotation `a` is drawn in and its buffer: a file-level one in the new window (else
---the old), a "-" one in the old (none without one, a context file's: not drawn), the others in
---the new; with no window, a line's annotation of the new side goes bare in `bare`.
---@param a duet.Annotation
---@param old integer|nil
---@param new integer|nil
---@param bare integer|nil
---@return integer|nil win
---@return integer|nil buf
local function drawn_in(a, old, new, bare)
  local win
  if a.file_level then
    win = new or old
  elseif a.side == "-" then
    win = old
  else
    win = new
  end
  if win then
    return win, vim.api.nvim_win_get_buf(win)
  end
  if not a.file_level and a.side ~= "-" then
    return nil, bare
  end
  return nil, nil
end

---The target's buffer() to place the marks bare in (duet.review.AnnotateTarget), when valid.
---@private
---@return integer|nil
function Annotator:bare_buffer()
  local buf = self.target.buffer and self.target.buffer()
  return buf and vim.api.nvim_buf_is_valid(buf) and buf or nil
end

---Drop the kept anchors (and their marks) but those of an annotation of `file` in a buffer
---`shown`, whose mark is still there.
---@private
---@param file string|nil
---@param shown table<integer, true>
function Annotator:drop_kept(file, shown)
  for id, k in pairs(self.kept) do
    local a = self.store:find(id)
    local valid_mark = vim.api.nvim_buf_is_valid(k.buf)
      and vim.api.nvim_buf_get_extmark_by_id(k.buf, self.ns, k.anchor, {})[1] ~= nil
    if not a or a.file ~= file or not shown[k.buf] or not valid_mark then
      self.kept[id] = nil
      if vim.api.nvim_buf_is_valid(k.buf) then
        pcall(vim.api.nvim_buf_del_extmark, k.buf, self.ns, k.anchor)
        pcall(vim.api.nvim_buf_del_extmark, k.buf, self.ns, k.virt)
      end
    end
  end
end

---Draw a kept anchor's text and sign as they are now in `buf`; bare (`virt` nil, no `sign`),
---neither.
---@private
---@param buf integer
---@param kept { anchor: integer, virt: integer }
---@param virt table[]|nil
---@param sign string|nil
---@param hl string|nil
function Annotator:redraw_kept(buf, kept, virt, sign, hl)
  -- Its text as it is now (while its lines are there: else it shows once undo brings them).
  local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, kept.virt, { details = true })
  if pos[1] and not pos[3].invalid then
    vim.api.nvim_buf_set_extmark(buf, self.ns, pos[1], 0, { id = kept.virt, virt_lines = virt, invalidate = true })
  end
  -- Its sign as its text and the options are now (an edit can make it a question, or no
  -- longer one; bare, none). An invalid anchor (its lines deleted) is left as it is: set
  -- again, it would show; the render after undo brings its lines back updates it.
  local anchor = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, kept.anchor, { details = true })
  local details = anchor[3]
  if not anchor[1] or not details or details.invalid then
    return
  end
  local had = details.sign_text and vim.trim(details.sign_text) or nil
  if had ~= (sign and vim.trim(sign) or nil) or details.sign_hl_group ~= hl then
    vim.api.nvim_buf_set_extmark(buf, self.ns, anchor[1], anchor[2], {
      id = kept.anchor,
      end_row = details.end_row,
      end_col = details.end_col,
      end_right_gravity = false,
      invalidate = true,
      sign_text = sign,
      sign_hl_group = hl,
    })
  end
end

---Draw the annotations of the file shown in its windows: a sign on their lines and their
---text below them (a file-level one above the first line), "-" in the old window and the
---others in the new one.
function Annotator:render()
  vim.api.nvim_set_hl(0, HL, { link = "DiagnosticInfo", default = true })
  vim.api.nvim_set_hl(0, QUESTION_HL, { link = "DiagnosticHint", default = true })
  local file = self.target.file()
  local wins = file and self.target.windows() or {}
  local function valid(win)
    return win and vim.api.nvim_win_is_valid(win) and win or nil
  end
  local old, new = valid(wins.old), valid(wins.new)
  -- A kept anchor stays while its buffer is shown and its annotation is of the file shown.
  local shown, shown_wins = {}, {}
  for _, win in pairs({ old = old, new = new }) do
    shown[vim.api.nvim_win_get_buf(win)] = true
    shown_wins[win] = true
  end
  -- No window: the marks go bare in the target's buffer, if it gives one (see buffer).
  local bare = file and not old and not new and self:bare_buffer() or nil
  if bare then
    shown[bare] = true
  end
  self:drop_kept(file, shown)
  self:clear()
  if not file then
    self.topfill_key = nil
    return
  end
  -- Drawn in the review's windows only, not in other windows of the file's own buffer.
  -- nvim__ns_set is experimental (Neovim 0.11): without it they show in every window.
  local drawn = self:drawn(shown_wins)
  if vim.api.nvim__ns_set then
    local ok, err = pcall(vim.api.nvim__ns_set, self.ns, { wins = drawn })
    if not ok then
      require("duet.log").debug("review: annotations in every window: %s", err)
    end
  end
  local review = require("duet.config").get().review
  -- Their text, unless the target hides it (signs only).
  local with_text = self.target.show_text == nil or self.target.show_text()
  for _, a in ipairs(self.store:list(file)) do
    -- A question has a sign and highlight of its own.
    local question = require("duet.review.format").is_question(a.text, review.questions)
    local sign = question and review.questions.sign or review.annotation_sign
    local hl = question and QUESTION_HL or HL
    -- The target's own, when it gives one.
    local mark = self.target.mark and self.target.mark(a)
    if mark then
      sign, hl = mark.sign, mark.hl
    end
    -- The text starts with the sign, under the line's text; the lines after it, under that.
    local first = "  " .. sign .. " "
    local indent = (" "):rep(vim.fn.strdisplaywidth(first))
    local win, buf = drawn_in(a, old, new, bare)
    if buf then
      local last = vim.api.nvim_buf_line_count(buf) - 1
      local virt = win and with_text and text_lines(a.text, win, first, indent, hl) or {}
      -- Bare: no sign either.
      local mark_sign, mark_hl = win and sign or nil, win and hl or nil
      self.marks[buf] = self.marks[buf] or {}
      local kept = self.kept[a.id]
      if kept and kept.buf == buf then
        self.marks[buf][kept.anchor] = { id = a.id, virt = kept.virt, clamped = false }
        self:redraw_kept(buf, kept, win and virt or nil, mark_sign, mark_hl)
      elseif a.file_level and win then
        vim.api.nvim_buf_set_extmark(buf, self.ns, 0, 0, {
          sign_text = sign,
          sign_hl_group = hl,
          virt_lines = virt,
          virt_lines_above = true,
        })
        -- Lines above the first one show only when the window is scrolled up to them: once
        -- when the text is new, so a scroll of the user's stays.
        local key = ("%s\n%d\n%d"):format(file, a.id, #virt)
        if key ~= self.topfill_key then
          self.topfill_key = key
          vim.api.nvim_win_call(win, function()
            local view = vim.fn.winsaveview()
            if view.topline == 1 then
              view.topfill = #virt + vim.fn.diff_filler(1)
              vim.fn.winrestview(view)
            end
          end)
        end
      else
        local stop = (a.end_line or a.start_line) - 1
        local row = math.min(a.start_line - 1, last)
        local end_row = math.max(row, math.min(stop, last))
        -- The anchor spans its lines, to the end of the last one: deleting them all
        -- invalidates it (hidden until undo, see sync()).
        local end_line = vim.api.nvim_buf_get_lines(buf, end_row, end_row + 1, false)[1] or ""
        local anchor = vim.api.nvim_buf_set_extmark(buf, self.ns, row, 0, {
          end_row = end_row,
          end_col = #end_line,
          end_right_gravity = false,
          invalidate = true,
          sign_text = mark_sign,
          sign_hl_group = mark_hl,
        })
        local virt_mark = vim.api.nvim_buf_set_extmark(
          buf,
          self.ns,
          end_row,
          0,
          { virt_lines = win and virt or nil, invalidate = true }
        )
        self.marks[buf][anchor] = { id = a.id, virt = virt_mark, clamped = row ~= a.start_line - 1 or end_row ~= stop }
      end
    end
  end
  self:refit_guests(shown)
  self:watch_edits(shown)
  if bare then
    return
  end
  self:draw_pads()
  vim.api.nvim_create_autocmd("WinResized", {
    group = self.group,
    desc = "duet: wrap the annotations again for the windows' new width",
    callback = function()
      for _, win in ipairs(vim.v.event.windows or {}) do
        if vim.tbl_contains(drawn, win) then
          -- Their lines first: an edit that fired no TextChanged (of a buffer not the current
          -- one) moved the marks, which render() would put back at the stored lines.
          self:sync_all()
          return self:render()
        end
      end
    end,
  })
end

---The windows the annotations show in: the target's drawn(), else `shown` (the old and new
---windows).
---@private
---@param shown table<integer, true>
---@return integer[]
function Annotator:drawn(shown)
  if self.target.drawn then
    return self.target.drawn()
  end
  return vim.tbl_keys(shown)
end

---Follow the typing in Insert mode in the buffers that can be edited, of the annotations and
---those `shown`: the lines of their annotations are written back to the store on each change.
---The other edits come through relined(), which the view calls.
---@private
---@param shown table<integer, true> the buffers the windows show
function Annotator:watch_edits(shown)
  local edited = vim.tbl_extend("keep", {}, shown)
  for buf in pairs(self.marks) do
    edited[buf] = true
  end
  for buf in pairs(edited) do
    if vim.bo[buf].modifiable then
      vim.api.nvim_create_autocmd("TextChangedI", {
        group = self.group,
        buffer = buf,
        desc = "duet: write the lines of the annotations back to the store",
        callback = function()
          if self.marks[buf] then
            self:sync(buf)
          end
        end,
      })
    end
  end
end

---The sides of the diff may pair other lines (the view's triggers, duet.review.ViewOpts
---`on_relined`): after a change of `buf` in Normal mode (`changed`) the lines of its annotations
---are written back to the store; then their text is padded again. The view calls it after a
---change in Normal mode, when Insert mode ends (not on each key typed), when the file is read
---again (|:checktime|, which triggers no TextChanged while the buffer is not the current one)
---and on another 'diffopt' or 'fillchars'.
---@param buf? integer the buffer that changed, nil for none (a 'diffopt' or 'fillchars')
---@param changed? boolean `buf`'s text changed in Normal mode (TextChanged)
function Annotator:relined(buf, changed)
  if changed and buf and self.marks[buf] then
    self:sync(buf)
  end
  self:draw_pads()
end

---Pad the annotations' text in the other window of the file shown (see duet.review.pad).
---@private
function Annotator:draw_pads()
  local wins = self.target.file() and self.target.windows() or {}
  local list = {}
  for _, win in ipairs({ wins.old or false, wins.new or false }) do
    if win then
      list[#list + 1] = win
    end
  end
  self.pad:draw(self.ns, list)
end

---Clear the annotations drawn, the kept anchors among them, and the autocommands but the
---input's, which stays open: the next render() draws them at their stored lines (e.g. after
---their buffer was read again, which left the marks where they were, not with their lines).
function Annotator:reset()
  self.kept = {}
  self:clear()
  self.guests = {}
end

---Clear the annotations drawn, close the input and drop the autocommands.
function Annotator:detach()
  if self.input then
    self.input.finish(false, false)
  end
  self:reset()
  pcall(vim.api.nvim_del_augroup_by_id, self.group)
end

return M
