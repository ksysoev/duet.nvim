---@brief The document renderer of the review view (|duet.Renderer|), for a document review
--- (|duet-review-document|): one window, no diff. The document is a read-only scratch buffer
--- named `duet://doc/<title>` (` (2)`, … when the name is taken), with the document's filetype.
--- Every line is a context line (side `" "`), numbered as in the document, so annotations on
--- it are `## <title>:N ( )`.

local M = {}

---@class duet.review.DocumentRenderOpts
---@field title string names the buffer `duet://doc/<title>`
---@field filetype string

---@class duet.review.DocumentRenderer: duet.Renderer
---@field private opts duet.review.NativeOpts
---@field private doc duet.review.DocumentRenderOpts
---@field private tab integer the tab of the window
---@field private win integer
---@field private buf? integer the document's buffer, once shown
---@field private count integer how many lines it has (an empty buffer has one empty line)
local Renderer = {}
Renderer.__index = Renderer

---An empty scratch buffer for the window while no document is shown, wiped once hidden.
---@return integer buf
local function placeholder()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

---A renderer factory (duet.RendererFactory) of documents with `doc`'s title and filetype.
---@param doc duet.review.DocumentRenderOpts
---@return duet.RendererFactory
function M.factory(doc)
  return function(opts)
    return M.new(opts, doc)
  end
end

---A document renderer in `opts.win`.
---@param opts duet.review.NativeOpts
---@param doc duet.review.DocumentRenderOpts
---@return duet.review.DocumentRenderer
function M.new(opts, doc)
  return setmetatable({
    opts = opts,
    doc = doc,
    tab = vim.api.nvim_win_get_tabpage(opts.win),
    win = opts.win,
    count = 0,
  }, Renderer)
end

---Open the window again when the user closed it (e.g. with `:q`), below the tab's last
---non-floating window (the review's header, across the top of the tab).
---@private
---@return boolean|nil ok
---@return string|nil err
function Renderer:ensure_window()
  if vim.api.nvim_win_is_valid(self.win) and vim.api.nvim_win_get_tabpage(self.win) == self.tab then
    return true
  end
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return nil, "review: the review's tab is gone"
  end
  local ok, err = pcall(function()
    local util = require("duet.util")
    local wins = vim.tbl_filter(function(win)
      return not util.is_float(win)
    end, vim.api.nvim_tabpage_list_wins(self.tab))
    self.win = vim.api.nvim_open_win(placeholder(), false, { split = "below", win = wins[#wins] })
  end)
  if not ok then
    return nil, require("duet.util").error_line("review: cannot open the document's window again", err)
  end
  return true
end

---Show the document: `new_lines` in a read-only scratch buffer, the cursor on its first line.
---@param _ duet.review.File
---@param _old string[]
---@param new_lines string[]
---@param _ctx duet.review.OpenCtx
---@return boolean|nil ok
---@return string|nil err
function Renderer:open(_, _old, new_lines, _ctx)
  local win_ok, win_err = self:ensure_window()
  if not win_ok then
    return nil, win_err
  end
  local ok, result = pcall(function()
    local buf = require("duet.buf").scratch({ lines = new_lines, bufhidden = "wipe" })
    vim.bo[buf].readonly = true
    -- A filetype plugin that fails is no reason not to show the document.
    local ft_ok, ft_err = pcall(function()
      vim.bo[buf].filetype = self.doc.filetype
    end)
    if not ft_ok then
      require("duet.log").debug("review: filetype %s of %s: %s", self.doc.filetype, self.doc.title, ft_err)
    end
    local set_ok, set_err = pcall(vim.api.nvim_win_set_buf, self.win, buf)
    if not set_ok then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
      error(set_err, 0)
    end
    return buf
  end)
  if not ok then
    return nil, require("duet.util").error_line(("review: cannot show %s"):format(self.doc.title), result)
  end
  local buf = result --[[@as integer]]
  local prev = self.buf
  self.buf, self.count = buf, #new_lines
  if prev and prev ~= buf and vim.api.nvim_buf_is_valid(prev) then
    pcall(vim.api.nvim_buf_delete, prev, { force = true })
  end
  -- Named once the buffer it replaces is gone, so `R` keeps the name.
  require("duet.buf").set_unique_name(buf, "duet://doc/" .. self.doc.title)
  vim.wo[self.win].diff = false
  vim.api.nvim_win_set_cursor(self.win, { 1, 0 })
  if self.opts.on_buffer then
    self.opts.on_buffer(buf, false)
  end
  return true
end

---The cursor's line of the document, a context line (`" "`); nil outside its window, or when
---the document has no lines.
---@return { side: duet.Side, line: integer }|nil
function Renderer:cursor_location()
  local win = vim.api.nvim_get_current_win()
  return self:location_at(win, vim.api.nvim_win_get_cursor(win)[1])
end

---Line `row` of the document's window, a context line (`" "`); nil for another window, a row
---past the document's lines, or a document with no lines. The cursor does not move.
---@param win integer
---@param row integer
---@return { side: duet.Side, line: integer }|nil
function Renderer:location_at(win, row)
  if win ~= self.win or not self.buf or vim.api.nvim_win_get_buf(win) ~= self.buf then
    return nil
  end
  if self.count == 0 or row < 1 or row > self.count then
    return nil
  end
  return { side = " ", line = row }
end

---Move the cursor to `line` of the document (every side is the document's).
---(`goto` is a keyword: call it as `renderer["goto"](renderer, side, line)`.)
---@param _ duet.Side
---@param line integer
---@return boolean|nil ok
---@return string|nil err
Renderer["goto"] = function(self, _, line)
  if not vim.api.nvim_win_is_valid(self.win) then
    return nil, "review: the document's window is gone"
  end
  vim.api.nvim_set_current_win(self.win)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(self.win))
  vim.api.nvim_win_set_cursor(self.win, { math.max(1, math.min(line, count)), 0 })
  vim.cmd("normal! zv")
  return true
end

---Only a new window: a document has no old version.
---@return { new: integer }
function Renderer:windows()
  return { new = self.win }
end

---Wipe the document's buffer; the window stays, with an empty buffer.
---@return boolean|nil ok
---@return string|nil err
function Renderer:close()
  if vim.api.nvim_win_is_valid(self.win) then
    local empty = placeholder()
    local ok, err = pcall(vim.api.nvim_win_set_buf, self.win, empty)
    if not ok then
      pcall(vim.api.nvim_buf_delete, empty, { force = true })
      return nil, require("duet.util").error_line("review: cannot close the document", err)
    end
  end
  local buf = self.buf
  self.buf = nil
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  return true
end

return M
