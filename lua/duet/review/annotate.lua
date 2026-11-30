---@brief Annotations in a review: add, edit, delete, list and move between them, and show
--- them in the windows of the file shown, a sign on their lines and their text in virtual
--- lines below. They live in a |duet.Store|. Where a line is comes from a target
--- (duet.review.AnnotateTarget) the view gives, so the annotator knows nothing of diffs or
--- renderers: a document review can give its own.
---
--- The annotations of the file shown are anchored with extmarks in its buffers: when the
--- file's own buffer is edited, their new lines are written back to the store.

local format = require("duet.review.format")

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

local INPUT_NAME = "duet://review/annotation"
local HL = "DuetAnnotation"
-- revdiff's `(?i)\bhunk\b`, on the lowered text.
local HUNK = "%f[%w_]hunk%f[^%w_]"

-- Makes each annotator's augroup unique.
local count = 0

---@param msg string
---@param level? integer
local function notify(msg, level)
  require("duet.util").notify(msg, level)
end

---The buffer named `name`, if any (bufnr() would take it as a pattern).
---@param name string
---@return integer|nil
local function buf_named(name)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf) == name then
      return buf
    end
  end
  return nil
end

---The place of an annotation as its header names it, without `## `.
---@param a duet.AnnotationRecord|duet.AnnotationInput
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

---`text` cut into lines of at most `width` cells, at spaces where it can (a longer word is
---cut where it must).
---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
  width = math.max(width, 1)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local cur = ""
    local function push(word)
      while vim.fn.strdisplaywidth(word) > width do
        if cur ~= "" then
          out[#out + 1] = cur
          cur = ""
        end
        local n = vim.fn.strchars(word)
        local take = n
        while take > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(word, 0, take)) > width do
          take = take - 1
        end
        out[#out + 1] = vim.fn.strcharpart(word, 0, take)
        word = vim.fn.strcharpart(word, take)
      end
      if cur == "" then
        cur = word
      elseif vim.fn.strdisplaywidth(cur .. " " .. word) <= width then
        cur = cur .. " " .. word
      else
        out[#out + 1] = cur
        cur = word
      end
    end
    for word in line:gmatch("%S+") do
      push(word)
    end
    out[#out + 1] = cur
  end
  return out
end

---@class duet.review.Annotator
---@field store duet.Store
---@field target duet.review.AnnotateTarget
---@field ns integer the extmark namespace of its marks, its own: two reviews may show one buffer
---@field private group integer
---@field private marks table<integer, table<integer, { id: integer, clamped: boolean }>> by buffer: anchor extmark -> its annotation
---@field private input? { win: integer, buf: integer, finish: fun(save: boolean, focus: boolean) }
---@field private last? { id: integer, file: string, win: integer, row: integer } where show() went last
local Annotator = {}
Annotator.__index = Annotator
M.Annotator = Annotator

---An annotator of the annotations in `store`, for the view that gives `target`.
---@param store duet.Store
---@param target duet.review.AnnotateTarget
---@return duet.review.Annotator
function Annotator.new(store, target)
  count = count + 1
  return setmetatable({
    store = store,
    target = target,
    ns = vim.api.nvim_create_namespace("duet.review.annotate." .. count),
    group = vim.api.nvim_create_augroup("duet.review.annotate." .. count, { clear = true }),
    marks = {},
  }, Annotator)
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
---@param a duet.AnnotationInput
---@return duet.Annotation|nil
function Annotator:at_place(a)
  for _, b in ipairs(self.store:list(a.file)) do
    if b.file_level == (a.file_level == true) and b.side == a.side and b.start_line == a.start_line then
      return b
    end
  end
  return nil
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

---The annotation under the cursor: of the file shown, in the cursor's window ("-" in the
---old one, "+" and " " in the new one), whose lines hold the cursor's line; on the first
---line, else the file-level one.
---@return duet.Annotation|nil
function Annotator:at_cursor()
  local file = self.target.file()
  local window = self:window()
  if not file or not window then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local found, file_level
  for _, a in ipairs(self.store:list(file)) do
    if a.file_level then
      file_level = a
    elseif (a.side == "-") == (window == "old") and row >= a.start_line and row <= (a.end_line or a.start_line) then
      -- The innermost one: the latest start.
      if not found or a.start_line >= found.start_line then
        found = a
      end
    end
  end
  if not found and row == 1 then
    return file_level
  end
  return found
end

---Open the input of an annotation in a float under the cursor. `on_save` gets the text,
---without trailing blank lines, unless it is empty.
---@private
---@param text string
---@param title string
---@param on_save fun(text: string)
function Annotator:open_input(text, title, on_save)
  if self.input then
    self.input.finish(false, false)
  end
  local from = vim.api.nvim_get_current_win()
  local lines = vim.split(text, "\n", { plain = true })
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  local name, n = INPUT_NAME, 1
  while buf_named(name) do
    n = n + 1
    name = ("%s (%d)"):format(INPUT_NAME, n)
  end
  vim.api.nvim_buf_set_name(buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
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
    title = " annotation: " .. title .. " ",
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
      on_save(saved)
    end
  end
  self.input = { win = win, buf = buf, finish = finish }

  local function map(modes, lhs, save, desc)
    vim.keymap.set(modes, lhs, function()
      finish(save, true)
    end, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  map({ "n", "i" }, "<C-s>", true, "save the annotation")
  map("n", "<Esc>", false, "cancel the annotation")
  map("n", "q", false, "cancel the annotation")
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = self.group,
    buffer = buf,
    desc = "duet: save the annotation",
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
    desc = "duet: cancel the annotation once its window is left",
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

---Save `input` with `text`: added (replacing the one at its place), with the range of its
---hunk when the text asks for it (see mentions_hunk()).
---@private
---@param input duet.AnnotationInput
---@param text string
function Annotator:save(input, text)
  input = vim.deepcopy(input)
  input.text = text
  if not input.file_level and not input.end_line and input.side ~= " " and self.target.hunk_end then
    if M.mentions_hunk(text) then
      local last = self.target.hunk_end(input.side, input.start_line)
      if last and last > input.start_line then
        input.end_line = last
      end
    end
  end
  local _, err = self.store:add(input)
  if err then
    notify("review: " .. err, vim.log.levels.ERROR)
    return
  end
  self:changed()
end

---Open the input of an annotation at `input`'s place, with the text of the one there.
---@private
---@param input duet.AnnotationInput
function Annotator:input_at(input)
  local existing = self:at_place(input)
  if existing and input.end_line == nil then
    input.end_line = existing.end_line
  end
  self:open_input(existing and existing.text or "", place(input), function(text)
    self:save(input, text)
  end)
end

---Annotate the line under the cursor (`a`).
function Annotator:add_line()
  local file, loc = self.target.file(), self.target.location()
  if not file or not loc then
    return notify("review: no line here", vim.log.levels.WARN)
  end
  self:input_at({ file = file, side = loc.side, start_line = loc.line })
end

---Annotate rows `first` to `last` of the current window (`a` on a selection). Both ends
---must be removed lines, or neither: "-" lines have old-file numbers, the others new ones.
---@param first integer
---@param last integer
function Annotator:add_range(first, last)
  if first > last then
    first, last = last, first
  end
  local file = self.target.file()
  local a, b = self.target.location(first), self.target.location(last)
  if not file or not a or not b then
    return notify("review: no line here", vim.log.levels.WARN)
  end
  if (a.side == "-") ~= (b.side == "-") then
    return notify("review: a range must not mix removed and other lines", vim.log.levels.ERROR)
  end
  local side = (a.side == "+" or b.side == "+") and "+" or a.side
  local start, stop = math.min(a.line, b.line), math.max(a.line, b.line)
  self:input_at({ file = file, side = side, start_line = start, end_line = stop > start and stop or nil })
end

---Annotate the lines of the Visual selection, leaving Visual mode (`a` in Visual mode).
function Annotator:add_visual()
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  vim.cmd("normal! \27")
  self:add_range(first, last)
end

---Annotate the file shown as a whole (`A`).
function Annotator:add_file()
  local file = self.target.file()
  if not file then
    return notify("review: no file here", vim.log.levels.WARN)
  end
  self:input_at({ file = file, file_level = true })
end

---Edit the annotation under the cursor (`e`).
function Annotator:edit()
  local a = self:at_cursor()
  if not a then
    return notify("review: no annotation here", vim.log.levels.WARN)
  end
  self:open_input(a.text, place(a), function(text)
    self:save(a, text)
  end)
end

---Delete the annotation under the cursor (`d`), once confirmed when its text has more
---than one line.
function Annotator:delete()
  local a = self:at_cursor()
  if not a then
    return notify("review: no annotation here", vim.log.levels.WARN)
  end
  local function delete()
    self.store:delete(a.id)
    self:changed()
  end
  local n = #vim.split(a.text, "\n", { plain = true })
  if n == 1 then
    return delete()
  end
  vim.ui.select({ "Delete", "Keep" }, { prompt = ("Delete the annotation (%d lines)?"):format(n) }, function(choice)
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
    if index[a.file] then
      all[#all + 1] = a
    end
  end
  if #all == 0 then
    return notify("review: no annotations")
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
    return notify("review: no annotations")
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
    if not files[a.file] then
      return notify(("review: %s is not in this review"):format(a.file), vim.log.levels.WARN)
    end
    self:show(a)
  end)
end

---Write the lines the anchors of `buf` moved to back to the store (the buffer was edited).
---@private
---@param buf integer
function Annotator:sync(buf)
  local pending = {}
  for mark, anchor in pairs(self.marks[buf] or {}) do
    local id = anchor.id
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns, mark, { details = true })
    local a = self.store:get(id)
    -- A clamped one was drawn on another line than its own, and the lines of a deleted one
    -- are gone (undo brings them back): both keep their place.
    if a and pos[1] and not anchor.clamped and not pos[3].invalid then
      local start = pos[1] + 1
      local stop = math.max(start, (pos[3].end_row or pos[1]) + 1)
      if start ~= a.start_line or stop ~= (a.end_line or a.start_line) then
        pending[#pending + 1] = { id = id, start_line = start, end_line = stop > start and stop or false }
      end
    end
  end
  if #pending == 0 then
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
      else
        p.err = err
        left[#left + 1] = p
      end
    end
    pending = left
  end
  for _, p in ipairs(pending) do
    require("duet.log").debug("review: annotation %d stays: %s", p.id, p.err)
  end
  self:changed()
end

---Clear what render() drew and its autocommands.
---@private
function Annotator:clear()
  for buf in pairs(self.marks) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
    end
  end
  self.marks = {}
  local input = self.input and self.input.buf
  for _, au in ipairs(vim.api.nvim_get_autocmds({ group = self.group })) do
    if au.buffer ~= input then
      pcall(vim.api.nvim_del_autocmd, au.id)
    end
  end
end

---Draw the annotations of the file shown in its windows: a sign on their lines and their
---text below them (a file-level one above the first line), "-" in the old window and the
---others in the new one.
function Annotator:render()
  vim.api.nvim_set_hl(0, HL, { link = "DiagnosticInfo", default = true })
  self:clear()
  local file = self.target.file()
  if not file then
    return
  end
  local wins = self.target.windows()
  local function valid(win)
    return win and vim.api.nvim_win_is_valid(win) and win or nil
  end
  local old, new = valid(wins.old), valid(wins.new)
  local sign = require("duet.config").get().review.annotation_sign
  -- The text starts with the sign, under the line's text; the lines after it, under that.
  local first = "  " .. sign .. " "
  local indent = (" "):rep(vim.fn.strdisplaywidth(first))
  for _, a in ipairs(self.store:list(file)) do
    local win
    if a.file_level then
      win = new or old
    else
      win = a.side == "-" and old or new
    end
    if win then
      local buf = vim.api.nvim_win_get_buf(win)
      local last = vim.api.nvim_buf_line_count(buf) - 1
      local virt = {}
      local text = vim.split(a.text, "\n", { plain = true })
      local width = vim.api.nvim_win_get_width(win) - 2 - #indent
      local wrapped = M.wrap(table.concat(text, "\n"), math.max(20, width))
      for i, piece in ipairs(wrapped) do
        virt[i] = { { (i == 1 and first or indent) .. piece, HL } }
      end
      self.marks[buf] = self.marks[buf] or {}
      if a.file_level then
        vim.api.nvim_buf_set_extmark(buf, self.ns, 0, 0, {
          sign_text = sign,
          sign_hl_group = HL,
          virt_lines = virt,
          virt_lines_above = true,
        })
        -- Lines above the first one show only when the window is scrolled up to them.
        vim.api.nvim_win_call(win, function()
          local view = vim.fn.winsaveview()
          if view.topline == 1 then
            view.topfill = #virt
            vim.fn.winrestview(view)
          end
        end)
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
          sign_text = sign,
          sign_hl_group = HL,
        })
        vim.api.nvim_buf_set_extmark(buf, self.ns, end_row, 0, { virt_lines = virt, invalidate = true })
        self.marks[buf][anchor] = { id = a.id, clamped = row ~= a.start_line - 1 or end_row ~= stop }
      end
    end
  end
  for buf in pairs(self.marks) do
    if vim.bo[buf].modifiable then
      vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        group = self.group,
        buffer = buf,
        desc = "duet: write the lines of the annotations back to the store",
        callback = function()
          self:sync(buf)
        end,
      })
    end
  end
  vim.api.nvim_create_autocmd("WinResized", {
    group = self.group,
    desc = "duet: wrap the annotations again for the windows' new width",
    callback = function()
      for _, win in ipairs(vim.v.event.windows or {}) do
        if win == old or win == new then
          return self:render()
        end
      end
    end,
  })
end

---Clear the annotations drawn, close the input and drop the autocommands.
function Annotator:detach()
  if self.input then
    self.input.finish(false, false)
  end
  self:clear()
  pcall(vim.api.nvim_del_augroup_by_id, self.group)
end

return M
