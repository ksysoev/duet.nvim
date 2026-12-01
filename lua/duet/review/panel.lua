---@brief The file panel of a review view (duet.review.ui): a buffer `duet://review/files`
--- (filetype `duet_review_files`) in a window left of the diff. It lists the changed files with
--- their status, `+N -M`, a ✓ once reviewed and the number of annotations; its first line is
--- the source's label, then the view's description, if any, wrapped to the panel's width. The
--- panel draws what its view's `model()` gives and reads nothing else of the view.

local M = {}

-- The panel's width: a quarter of the editor, at most PANEL_WIDTH and at least PANEL_MIN.
local PANEL_WIDTH = 40
local PANEL_MIN = 20
local PANEL_NAME = "duet://review/files"

local ns = vim.api.nvim_create_namespace("duet.review")

local STATUS_HL = {
  A = "DuetReviewAdded",
  M = "DuetReviewModified",
  D = "DuetReviewDeleted",
  R = "DuetReviewRenamed",
}

---What the panel draws.
---@class duet.review.PanelModel
---@field label string the source's label, or "loading…"
---@field description? string
---@field filter boolean list only the files not reviewed
---@field error? string why the files could not be listed
---@field files? duet.review.File[] nil until listed
---@field index? integer the current file
---@field reviewed table<string, true> by path
---@field counts table<string, integer> annotations by path (empty without a store)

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
---@field private rows table<integer, integer> panel line -> file index
local Panel = {}
Panel.__index = Panel
M.Panel = Panel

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

---Lines of the panel buffer, which is not modifiable otherwise.
---@param buf integer
---@param lines string[]
local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  local ok, err = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  if not ok then
    error(err, 0)
  end
end

---The panel's width for the editor's width: a quarter of it, between PANEL_MIN and
---PANEL_WIDTH columns.
---@return integer
local function panel_width()
  return math.max(PANEL_MIN, math.min(PANEL_WIDTH, math.floor(vim.o.columns / 4)))
end

---`line` broken at spaces into rows of at most `width` display cells; a word longer than
---that is cut.
---@param line string
---@param width integer
---@return string[]
local function wrap(line, width)
  width = math.max(width, 1)
  local rows, row = {}, ""
  local function cut(word)
    while vim.fn.strdisplaywidth(word) > width do
      local chars = vim.fn.strchars(word)
      local n = chars
      while n > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(word, 0, n)) > width do
        n = n - 1
      end
      rows[#rows + 1] = vim.fn.strcharpart(word, 0, n)
      word = vim.fn.strcharpart(word, n)
    end
    return word
  end
  for word in line:gmatch("%S+") do
    local joined = row == "" and word or (row .. " " .. word)
    if vim.fn.strdisplaywidth(joined) <= width then
      row = joined
    else
      if row ~= "" then
        rows[#rows + 1] = row
      end
      row = cut(word)
    end
  end
  if row ~= "" or #rows == 0 then
    rows[#rows + 1] = row
  end
  return rows
end

---A panel of the view in `opts.tab`, with its buffer; its window opens with show().
---@param opts duet.review.PanelOpts
---@return duet.review.Panel
function Panel.new(opts)
  local self = setmetatable({ opts = opts, rows = {} }, Panel)
  self:make_buffer()
  return self
end

---@private
function Panel:make_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  local name, n = PANEL_NAME, 1
  while buf_named(name) do
    n = n + 1
    name = ("%s (%d)"):format(PANEL_NAME, n)
  end
  vim.api.nvim_buf_set_name(buf, name)
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "duet_review_files"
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

---Draw the panel from the view's model. With `follow`, its cursor goes to the current file.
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
    for _, line in ipairs(vim.split(description, "\n", { plain = true })) do
      for _, row in ipairs(wrap(line, width)) do
        lines[#lines + 1] = row
        marks[#marks + 1] = { #lines - 1, 0, -1, "DuetReviewDescription" }
      end
    end
  end
  lines[#lines + 1] = "? help" .. (model.filter and "  [unreviewed]" or "")
  self.rows = {}
  local current_row
  if model.error then
    lines[#lines + 1] = "error: " .. model.error
  elseif not model.files then
    lines[#lines + 1] = "loading files…"
  elseif #model.files == 0 then
    lines[#lines + 1] = "no changes"
  else
    local counts = model.counts
    local stats, width = {}, 0
    for i, file in ipairs(model.files) do
      stats[i] = file.binary and "bin" or ("+%d -%d"):format(file.added, file.removed)
      width = math.max(width, #stats[i])
    end
    for i, file in ipairs(model.files) do
      local reviewed = model.reviewed[file.path] == true
      if not model.filter or not reviewed or i == model.index then
        local prefix = (i == model.index and ">" or " ") .. (reviewed and "✓" or " ") .. " "
        local stat = stats[i] .. (" "):rep(width - #stats[i])
        local path = file.old_path and (file.old_path .. " → " .. file.path) or file.path
        local n = counts[file.path] or 0
        lines[#lines + 1] = prefix
          .. file.status
          .. " "
          .. stat
          .. " "
          .. path
          .. (n > 0 and ("  [%d]"):format(n) or "")
        local row = #lines - 1
        self.rows[#lines] = i
        if i == model.index then
          current_row = #lines
        end
        if reviewed then
          marks[#marks + 1] = { row, 0, -1, "DuetReviewReviewed" }
        end
        local col = #prefix
        marks[#marks + 1] = { row, col, col + 1, STATUS_HL[file.status] }
        if not file.binary then
          local added = ("+%d"):format(file.added)
          marks[#marks + 1] = { row, col + 2, col + 2 + #added, "DuetReviewAdded" }
          marks[#marks + 1] = { row, col + 3 + #added, col + 2 + #stats[i], "DuetReviewDeleted" }
        end
      end
    end
  end
  set_lines(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    local row, col, end_col, group = m[1], m[2], m[3], m[4]
    vim.api.nvim_buf_set_extmark(buf, ns, row, col, {
      end_row = end_col == -1 and row + 1 or row,
      end_col = end_col == -1 and 0 or end_col,
      hl_group = group,
      priority = group == "DuetReviewReviewed" and 100 or 110,
    })
  end
  if follow and current_row and self:shown() then
    vim.api.nvim_win_set_cursor(self.win, { current_row, 0 })
  end
end

---The file index under the panel's cursor, when the panel is the current window.
---@return integer|nil
function Panel:index_under_cursor()
  if self:shown() and vim.api.nvim_get_current_win() == self.win then
    return self.rows[vim.api.nvim_win_get_cursor(self.win)[1]]
  end
  return nil
end

---Wipe the panel's buffer (the view lets go).
function Panel:delete()
  if vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
end

return M
