---@brief The header of a review view without a file panel (duet.review.ui, ViewOpts.panel):
--- a window across the top of the review's tab with a buffer `duet://review/header` (filetype
--- `duet_review_header`). Its first line is the source's label, the help key and the state of
--- the list in the panel's words (`loading files…`, `no changes`, `error: …`), then the
--- view's description. A window of its own, not a 'winbar': the diff windows keep the same
--- rows, and the file's own buffer gets no window option of the review's. It draws what its
--- view's `model()` gives (duet.review.PanelModel).

local M = {}

local HEADER_NAME = "duet://review/header"

local ns = vim.api.nvim_create_namespace("duet.review.header")

---@class duet.review.HeaderOpts
---@field model fun(): duet.review.PanelModel
---@field on_buffer fun(buf: integer) called for the header buffer, e.g. to map keys on it

---@class duet.review.Header
---@field private opts duet.review.HeaderOpts
---@field private buf integer
---@field private win? integer
local Header = {}
Header.__index = Header
M.Header = Header

---`s` on one line: its line breaks, and the blanks around them, as one space.
---@param s string
---@return string
local function one_line(s)
  return (s:gsub("%s*\n%s*", " "))
end

---The header's lines: the label, the help key and the state, then the description.
---@param model duet.review.PanelModel
---@return string[] lines
---@return integer label_len the label's length in bytes, on the first line
local function lines_of(model)
  local label = one_line(model.label)
  local first = label .. "  ? help"
  local state
  if model.error then
    state = "error: " .. one_line(model.error)
  elseif not model.files then
    state = "loading files…"
  elseif #model.files == 0 then
    state = "no changes"
  end
  if state then
    first = first .. "  " .. state
  end
  local lines = { first }
  local description = vim.trim(model.description or "")
  if description ~= "" then
    vim.list_extend(lines, vim.split(description, "\n", { plain = true }))
  end
  return lines, #label
end

---A header with its buffer; its window opens with show().
---@param opts duet.review.HeaderOpts
---@return duet.review.Header
function Header.new(opts)
  local self = setmetatable({ opts = opts }, Header)
  local buf = require("duet.buf").scratch({ name = HEADER_NAME, filetype = "duet_review_header" })
  self.buf = buf
  local ok, err = pcall(opts.on_buffer, buf)
  if not ok then
    -- The view never gets the header: its buffer would be left behind.
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    error(err, 0)
  end
  return self
end

---The header's buffer.
---@return integer
function Header:buffer()
  return self.buf
end

---The header's window, nil once closed.
---@return integer|nil
function Header:window()
  local win = self.win
  if win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == self.buf then
    return win
  end
  return nil
end

---Open the header's window across the top of the current tab, without the focus, and draw it.
function Header:show()
  local win = vim.api.nvim_open_win(self.buf, false, { split = "above", win = -1, height = 1 })
  self.win = win
  local wo = vim.wo[win][0]
  wo.winfixheight = true
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.spell = false
  wo.list = false
  wo.wrap = true
  wo.linebreak = true
  self:render()
end

---The windows of `tab` that are not floating.
---@param tab integer
---@return integer[]
local function non_floats(tab)
  local util = require("duet.util")
  return vim.tbl_filter(function(win)
    return not util.is_float(win)
  end, vim.api.nvim_tabpage_list_wins(tab))
end

---Draw the header from the view's model and fit its window's height to it: the rows its lines
---take, at most a quarter of the editor.
function Header:render()
  local buf = self.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local lines, label_len = lines_of(self.opts.model())
  require("duet.buf").set_lines(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_col = label_len, hl_group = "DuetReviewHeader" })
  if #lines > 1 then
    vim.api.nvim_buf_set_extmark(buf, ns, 1, 0, { end_row = #lines, end_col = 0, hl_group = "DuetReviewDescription" })
  end
  local win = self:window()
  -- Alone in its tab (the review's other windows closed; floats do not count), its height is the
  -- editor's: setting it would grow 'cmdheight' instead.
  if win and #non_floats(vim.api.nvim_win_get_tabpage(win)) > 1 then
    local rows = vim.api.nvim_win_text_height(win, {}).all
    local height = math.max(1, math.min(rows, math.floor(vim.o.lines / 4)))
    pcall(vim.api.nvim_win_set_height, win, height)
  end
end

---Wipe the header's buffer, which closes its window (the view lets go).
function Header:delete()
  if vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
end

return M
