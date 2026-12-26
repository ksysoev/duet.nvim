---@brief What duet.open.plan decides on, read from the editor: the tab's windows, the
--- options `:edit` follows and the file to open. It changes nothing.

local M = {}

---The file id of `name` ("dev:ino"), or nil when it can't be read.
---@param name string
---@return string|nil
local function file_id(name)
  local stat = vim.uv.fs_stat(name)
  -- "%.0f": exact for any number fs_stat() gives, where "%d" may overflow.
  return stat and ("%.0f:%.0f"):format(stat.dev, stat.ino) or nil
end

---Whether the file name `name` (a buffer's, or an autocommand's <amatch>) is for the file
---`abs`, as it is or as another name for the same file (see names_file()).
---@param name string
---@param abs string normalized absolute path
---@return boolean
function M.name_is_file(name, abs)
  -- A URI name (`duet://…`, `oil://…`) is not a path, so it never names `abs`.
  local path = require("duet.util").path_of_name(name)
  if path == nil then
    return false
  end
  if path == abs then
    return true
  end
  local id = file_id(name)
  return id ~= nil and id == file_id(abs)
end

---Whether `buf` is for the file `abs`, under this name or another one for the same file
---(a symlink, a hard link, or `/var` for `/private/var` on macOS). Like `:edit`, which
---finds a file's buffer by file id, it compares device and inode.
---@param buf integer
---@param abs string normalized absolute path
---@return boolean
function M.names_file(buf, abs)
  -- Any 'buftype': `:edit` reuses a buffer by its name whatever kind it is.
  return M.name_is_file(vim.api.nvim_buf_get_name(buf), abs)
end

---The file to open.
---@param abs string normalized absolute path
---@return duet.open.Target
function M.target(abs)
  return { path = abs, file_id = file_id(abs) }
end

---What the planner knows of `win`, a window in the current tab.
---@param win integer
---@return duet.open.WinFacts
function M.window(win)
  local util = require("duet.util")
  local terminal = require("duet.terminal")
  local buf = vim.api.nvim_win_get_buf(win)
  local name = vim.api.nvim_buf_get_name(buf)
  local path = util.path_of_name(name)
  -- Before duet.review.ui loads there are no reviews.
  local review = package.loaded["duet.review.ui"]
  -- Before duet.show loads there are no documents.
  local show = package.loaded["duet.show"]
  local of = terminal.session_of(buf)
  -- Not the hidden float a session starts in (Session:window() leaves it out too): it is
  -- not shown, and Session:show() would show it after a failed open.
  local session = of ~= nil and not of.exec_guard:is_float(win)
  return {
    win = win,
    code = util.is_code_window(win),
    review = review ~= nil and review.is_review_window(win),
    document = show ~= nil and show.is_document_window(win),
    float = util.is_float(win),
    zindex = vim.api.nvim_win_get_config(win).zindex or 0,
    winfixbuf = vim.wo[win].winfixbuf,
    terminal = of ~= nil or vim.bo[buf].buftype == "terminal",
    session = session,
    modified = vim.bo[buf].modified,
    shown_elsewhere = #vim.fn.win_findbuf(buf) > 1,
    bufhidden = vim.bo[buf].bufhidden,
    readonly = vim.bo[buf].readonly,
    named = name ~= "",
    filetype = vim.bo[buf].filetype,
    width = vim.api.nvim_win_get_width(win),
    height = vim.api.nvim_win_get_height(win),
    layout = terminal.layout_of(win),
    path = path,
    file_id = path and file_id(name) or nil,
  }
end

---The options the window choice depends on, as they are now.
---@return { hidden: boolean, autowriteall: boolean, write: boolean } options
---@return string[] replace_filetypes `links.replace_filetypes`
function M.options()
  local options = { hidden = vim.o.hidden, autowriteall = vim.o.autowriteall, write = vim.o.write }
  return options, require("duet.config").get().links.replace_filetypes
end

---The windows of the current tab and what the window choice depends on.
---@param from? duet.Session the terminal the request comes from
---@return duet.open.Snapshot
function M.snapshot(from)
  local current = vim.api.nvim_get_current_win()
  local wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    table.insert(wins, M.window(win))
  end
  local nr = vim.fn.winnr("#")
  local from_win
  if from then
    from_win = vim.api.nvim_win_get_buf(current) == from.buf and current or from:window()
  end
  local options, replace_filetypes = M.options()
  return {
    wins = wins,
    current = current,
    last = require("duet.util").last_code_window(),
    previous = nr ~= 0 and vim.fn.win_getid(nr) or nil,
    from_win = from_win,
    options = options,
    replace_filetypes = replace_filetypes,
  }
end

return M
