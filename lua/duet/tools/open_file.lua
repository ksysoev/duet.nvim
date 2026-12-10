---@brief The `open_file` MCP tool: the agent shows the user a file, or lines of it, in a code
--- window. The lines are highlighted until the cursor moves there or a few seconds pass,
--- and the focus stays where the user had it. See |duet-tools|.

local M = {}

-- How long the opened lines stay highlighted, in ms. A module field so tests can shorten it.
M.highlight_ms = 5000

local ns = vim.api.nvim_create_namespace("duet.open_file")

---@class duet.tools.OpenFileArgs
---@field path string absolute, `~/…`, or relative to the session's root
---@field line? integer 1-based
---@field end_line? integer last line of the range, at least `line`
---@field focus? boolean move the focus to the file (default: it stays where it was)

---The highlight shown now, if any.
---@class duet.tools.OpenHighlight
---@field buf integer
---@field win integer
---@field pos integer[] the cursor in `win` once the file opened
---@field poll duet.Poll ends the highlight after M.highlight_ms

---@type duet.tools.OpenHighlight|nil
local current

local augroup

local function define_highlights()
  vim.api.nvim_set_hl(0, "DuetOpenRange", { link = "Visual", default = true })
end

local function ensure_setup()
  if augroup then
    return
  end
  define_highlights()
  augroup = vim.api.nvim_create_augroup("duet.tools.open_file", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = augroup,
    desc = "duet: define the open_file highlight",
    callback = define_highlights,
  })
end

---Remove the highlight, if one is shown.
function M.clear_highlight()
  local hl = current
  if not hl then
    return
  end
  current = nil
  hl.poll:cancel()
  if vim.api.nvim_buf_is_valid(hl.buf) then
    vim.api.nvim_buf_clear_namespace(hl.buf, ns, 0, -1)
  end
end

---Highlight lines `first`..`last` of the buffer in `win`, the only highlight there is,
---until the cursor moves in `win`, the buffer is wiped, or M.highlight_ms pass.
---@param win integer
---@param first integer 1-based
---@param last integer 1-based, at least `first`
local function highlight(win, first, last)
  ensure_setup()
  M.clear_highlight()
  local buf = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {
    end_row = last,
    end_col = 0,
    hl_group = "DuetOpenRange",
    hl_eol = true,
    priority = vim.hl.priorities.user,
    -- The row after the last line, which is past the buffer for its last line.
    strict = false,
  })
  local hl = { buf = buf, win = win, pos = vim.api.nvim_win_get_cursor(win) }
  hl.poll = require("duet.util").poll(nil, function()
    return true
  end, function()
    if current == hl then
      M.clear_highlight()
    end
  end, { later = true, interval_ms = M.highlight_ms, name = "open_file: highlight" })
  current = hl
  vim.api.nvim_clear_autocmds({ group = augroup, event = { "CursorMoved", "BufWipeout" } })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = augroup,
    desc = "duet: clear the open_file highlight once the cursor moves",
    callback = function()
      if current ~= hl then
        return true
      end
      -- Entering the window fires CursorMoved too, without a move.
      local win_now = vim.api.nvim_get_current_win()
      if win_now == hl.win and not vim.deep_equal(vim.api.nvim_win_get_cursor(win_now), hl.pos) then
        M.clear_highlight()
        return true
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    buffer = buf,
    desc = "duet: forget the open_file highlight",
    callback = function()
      if current == hl then
        M.clear_highlight()
      end
      return true
    end,
  })
end

---Whether `value` is a positive integer, or missing.
---@param value any
---@return boolean
local function line_number(value)
  return value == nil or (type(value) == "number" and value >= 1 and value == math.floor(value))
end

---Check the arguments.
---@param args table
---@return duet.tools.OpenFileArgs|nil
---@return string|nil err
local function check_args(args)
  local common = require("duet.tools.common")
  local path, path_err = common.check("open_file", args, {
    { name = "path", kind = "string", required = true, non_empty = true, desc = "a non-empty string" },
  })
  if not path then
    return nil, path_err
  end
  local line, end_line = common.arg(args.line), common.arg(args.end_line)
  if not line_number(line) then
    return nil, "open_file: line must be an integer of at least 1"
  end
  if not line_number(end_line) then
    return nil, "open_file: end_line must be an integer of at least 1"
  end
  if end_line and not line then
    return nil, "open_file: end_line needs line"
  end
  if end_line and end_line < line then
    return nil, ("open_file: end_line %d is before line %d"):format(end_line, line)
  end
  local focus, focus_err = common.check("open_file", args, { { name = "focus", kind = "boolean" } })
  if not focus then
    return nil, focus_err
  end
  return { path = path.path, line = line, end_line = end_line, focus = focus.focus }
end

---Run `open_file`: open the file in a code window (see |duet.open.open()|), put the cursor
---on `line` and highlight `line`..`end_line`.
---@param args table the tool's arguments (see duet.tools.OpenFileArgs)
---@param req duet.broker.Request
---@return string|nil text e.g. "opened lua/a.lua:10-20"
---@return string|nil err
function M.call(args, req)
  local opts, err = check_args(require("duet.tools.common").arg(args) or {})
  if not opts then
    return nil, err
  end
  local root, session = require("duet.tools.common").session(req, "fallback", "open_file")
  local path = vim.fs.normalize(opts.path, { expand_env = false })
  if vim.fn.isabsolutepath(path) == 0 then
    path = vim.fs.normalize(vim.fs.joinpath(root, path), { expand_env = false })
  end
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil, ("open_file: no such file: %s"):format(path)
  elseif stat.type == "directory" then
    return nil, ("open_file: %s is a directory, not a file"):format(path)
  elseif stat.type ~= "file" then
    -- `:edit` of a FIFO would block the editor until a writer closes it, a device such as
    -- /dev/zero would never end the read.
    return nil, ("open_file: %s is not a regular file"):format(path)
  end

  local prev = vim.api.nvim_get_current_win()
  local mode = vim.api.nvim_get_mode().mode
  local win, buf_or_err, reason = require("duet.open").open({ path = path, line = opts.line, from = session })
  if not win then
    return nil, ("open_file: cannot open %s: %s"):format(path, reason or tostring(buf_or_err))
  end

  local rel, inside = require("duet.util").relpath(path, root)
  local where = rel
  if opts.line then
    local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
    local first = vim.api.nvim_win_get_cursor(win)[1]
    local last = math.max(first, math.min(opts.end_line or first, count))
    highlight(win, first, last)
    where = first == last and ("%s:%d"):format(rel, first) or ("%s:%d-%d"):format(rel, first, last)
  end
  if not opts.focus then
    require("duet.util").restore_focus(prev, mode, "open_file")
  end
  return ("opened %s%s"):format(where, inside and "" or " (outside the project)")
end

return M
