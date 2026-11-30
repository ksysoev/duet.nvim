---@brief The native renderer of the review view (|duet.Renderer|): two windows side by side in
--- Neovim's diff mode, the old version on the left and the new one on the right. Each side is
--- a read-only scratch buffer named `duet://review/<rev>/<path>`, with the filetype of its
--- path; the new side of a worktree file may be the file's own buffer instead, which you can
--- edit. Where the cursor is in the review comes from the hunks of |vim.diff()|
--- (duet.review.diff), not from the highlighting.

local diff = require("duet.review.diff")

local M = {}

---@class duet.review.NativeOpts
---@field win integer the window to take over: it becomes the old side, and the new side is split right of it
---@field on_buffer? fun(buf: integer, real: boolean) called for each buffer shown, e.g. to map keys
---@field on_release? fun(buf: integer) called when a real buffer leaves the review

---@class duet.review.OpenCtx
---@field old_label string names the old side's buffer, e.g. a short commit hash
---@field new_label string names the new side's buffer: a short hash, `index` or `worktree`
---@field real_path? string show this file's own buffer on the new side

---@class duet.review.Native: duet.Renderer
---@field private opts duet.review.NativeOpts
---@field private tab integer the tab of the windows
---@field private old_win integer
---@field private new_win integer
---@field private old_buf? integer
---@field private new_buf? integer
---@field private real? boolean the new side is a real buffer
---@field private old_lines string[]
---@field private new_lines string[] the new side's lines, when it is a scratch buffer
---@field private cache? { new: integer, diffopt: string, hunks: duet.review.Hunk[], new_count: integer }
local Native = {}
Native.__index = Native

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

---A read-only scratch buffer with `lines` and the filetype of `path`, wiped once hidden. It
---gets its name once it is shown (see name()), when the buffers it replaces are gone.
---@param path string
---@param lines string[]
---@return integer buf
local function scratch(path, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.bo[buf].modified = false
  local ok, ft = pcall(vim.filetype.match, { buf = buf, filename = path })
  if ok and ft then
    -- A filetype plugin that fails is no reason not to show the diff.
    local set_ok, err = pcall(function()
      vim.bo[buf].filetype = ft
    end)
    if not set_ok then
      require("duet.log").debug("review: filetype %s of %s: %s", ft, path, err)
    end
  end
  return buf
end

---Name the scratch buffer `buf` `duet://review/<label>/<path>`, or with ` (2)`, … when the
---name is taken, e.g. by another review of the same diff.
---@param buf integer
---@param label string
---@param path string
local function name(buf, label, path)
  local base = ("duet://review/%s/%s"):format(label, path)
  local candidate, n = base, 1
  while buf_named(candidate) do
    n = n + 1
    candidate = ("%s (%d)"):format(base, n)
  end
  vim.api.nvim_buf_set_name(buf, candidate)
end

---The buffer of the file at `path`, loaded.
---@param path string
---@return integer|nil buf
---@return string|nil err
local function real_buffer(path)
  local buf = vim.fn.bufadd(path)
  if not vim.api.nvim_buf_is_loaded(buf) then
    local ok, err = pcall(vim.fn.bufload, buf)
    if not ok then
      return nil, require("duet.util").error_line(("review: cannot load %s"):format(path), err)
    end
  end
  return buf
end

---The old side's `lines` as the file's own buffer `buf` reads its file: without the `\r` of
---each line when its 'fileformat' is dos, without a BOM when it has 'bomb', and converted from
---its 'fileencoding' to 'encoding'. Else the two sides differ on every line.
---@param buf integer
---@param lines string[]
---@return string[]
local function as_read_by(buf, lines)
  local dos = vim.bo[buf].fileformat == "dos"
  local fenc = vim.bo[buf].fileencoding
  local convert = fenc ~= "" and fenc ~= vim.o.encoding
  local bomb = vim.bo[buf].bomb
  if not dos and not convert and not bomb then
    return lines
  end
  local out = {}
  for i, line in ipairs(lines) do
    if dos then
      line = (line:gsub("\r$", ""))
    end
    if convert then
      line = vim.iconv(line, fenc, vim.o.encoding) or line
    end
    out[i] = line
  end
  if bomb and out[1] then
    -- The BOM as read, before conversion: UTF-8's, the one a git blob of a UTF-8 file has.
    out[1] = (out[1]:gsub("^\239\187\191", ""))
  end
  return out
end

---An empty scratch buffer for a window until a file is shown in it, wiped once hidden.
---@return integer buf
local function placeholder()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

---@param win integer
---@param cmd string
local function win_cmd(win, cmd)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_call(win, function()
      vim.cmd(cmd)
    end)
  end
end

---A native renderer in `opts.win`, split into the old window (left) and the new one (right),
---both showing what `opts.win` shows until a file is opened.
---@param opts duet.review.NativeOpts
---@return duet.review.Native
function M.new(opts)
  local old_win = opts.win
  local new_win = vim.api.nvim_open_win(vim.api.nvim_win_get_buf(old_win), false, { split = "right", win = old_win })
  return setmetatable({
    opts = opts,
    tab = vim.api.nvim_win_get_tabpage(old_win),
    old_win = old_win,
    new_win = new_win,
    old_lines = {},
    new_lines = {},
  }, Native)
end

---Whether `win` is a valid window of the renderer's tab.
---@private
---@param win integer
---@return boolean
function Native:valid(win)
  return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == self.tab
end

---Open the diff windows the user closed again (e.g. with `:q`), next to the one left, or
---right of the tab's last window when both are gone. They show an empty buffer.
---@private
---@return boolean|nil ok
---@return string|nil err
function Native:ensure_windows()
  local old_ok, new_ok = self:valid(self.old_win), self:valid(self.new_win)
  if old_ok and new_ok then
    return true
  end
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return nil, "review: the review's tab is gone"
  end
  local ok, err = pcall(function()
    if not old_ok then
      if new_ok then
        self.old_win = vim.api.nvim_open_win(placeholder(), false, { split = "left", win = self.new_win })
      else
        local wins = vim.api.nvim_tabpage_list_wins(self.tab)
        self.old_win = vim.api.nvim_open_win(placeholder(), false, { split = "right", win = wins[#wins] })
      end
    end
    if not new_ok then
      self.new_win = vim.api.nvim_open_win(placeholder(), false, { split = "right", win = self.old_win })
    end
  end)
  if not ok then
    return nil, require("duet.util").error_line("review: cannot open the diff windows again", err)
  end
  return true
end

---Let go of buffers no longer shown: the scratch ones are wiped (if hiding them has not
---already), a real one is given to `on_release` and kept.
---@private
---@param old? integer
---@param new? integer
---@param real? boolean
function Native:drop(old, new, real)
  for _, buf in ipairs({ old, not real and new or nil }) do
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  if real and new and self.opts.on_release then
    self.opts.on_release(new)
  end
end

---Keep the buffers `wins` show from being wiped when they are left ('bufhidden' "wipe"), so
---open() can put them back; release() lets them go.
---@param wins integer[]
---@return table<integer, true> held
local function hold(wins)
  local held = {}
  for _, win in ipairs(wins) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].bufhidden == "wipe" then
      vim.bo[buf].bufhidden = "hide"
      held[buf] = true
    end
  end
  return held
end

---Let go of the buffers hold() kept: wiped once hidden again, and at once when hidden now.
---@param held table<integer, true>
local function release(held)
  for buf in pairs(held) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.bo[buf].bufhidden = "wipe"
      if #vim.fn.win_findbuf(buf) == 0 then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end
end

---Show `file`: `old_lines` on the left, and on the right `new_lines`, or the buffer of
---`ctx.real_path`, in diff mode; the cursors of both windows go to the first change. When a
---step fails (e.g. leaving a modified real buffer with 'nohidden', E37, or an autocommand),
---the windows show what they showed before.
---@param file duet.review.File
---@param old_lines string[]
---@param new_lines string[]
---@param ctx duet.review.OpenCtx
---@return boolean|nil ok
---@return string|nil err
function Native:open(file, old_lines, new_lines, ctx)
  local win_ok, win_err = self:ensure_windows()
  if not win_ok then
    return nil, win_err
  end
  local new_buf, real = nil, false
  if ctx.real_path then
    local err
    new_buf, err = real_buffer(ctx.real_path)
    if not new_buf then
      return nil, err
    end
    real = true
    old_lines = as_read_by(new_buf, old_lines)
  end
  local old_buf = scratch(file.old_path or file.path, old_lines)
  new_buf = new_buf or scratch(file.path, new_lines)

  local prev = {
    old_buf = self.old_buf,
    new_buf = self.new_buf,
    real = self.real,
    old_lines = self.old_lines,
    new_lines = self.new_lines,
    cache = self.cache,
  }
  local shown = { [self.old_win] = vim.api.nvim_win_get_buf(self.old_win) }
  shown[self.new_win] = vim.api.nvim_win_get_buf(self.new_win)
  local held = hold({ self.old_win, self.new_win })
  win_cmd(self.old_win, "diffoff")
  win_cmd(self.new_win, "diffoff")
  local ok, err = pcall(function()
    -- The new side first: leaving a modified real buffer fails with 'nohidden' (E37).
    vim.api.nvim_win_set_buf(self.new_win, new_buf)
    vim.api.nvim_win_set_buf(self.old_win, old_buf)
    self.new_buf, self.real = new_buf, real
    self.old_lines, self.new_lines, self.cache = old_lines, real and {} or new_lines, nil
    win_cmd(self.old_win, "diffthis")
    win_cmd(self.new_win, "diffthis")
    -- Both windows to the first change: the old one would stay where it was (e.g. after `R`).
    local first = self:hunks()[1]
    for _, side in ipairs({ { self.old_win, old_buf, 1 }, { self.new_win, new_buf, 3 } }) do
      local win, buf = side[1], side[2]
      local line = first and math.max(first[side[3]], 1) or 1
      line = math.min(line, vim.api.nvim_buf_line_count(buf))
      vim.api.nvim_win_set_cursor(win, { line, 0 })
      win_cmd(win, "normal! zv")
    end
  end)
  if not ok then
    self.new_buf, self.real = prev.new_buf, prev.real
    self.old_lines, self.new_lines, self.cache = prev.old_lines, prev.new_lines, prev.cache
    for _, win in ipairs({ self.new_win, self.old_win }) do
      pcall(win_cmd, win, "diffoff")
      if vim.api.nvim_buf_is_valid(shown[win]) then
        pcall(vim.api.nvim_win_set_buf, win, shown[win])
      end
    end
    for _, buf in ipairs({ old_buf, not real and new_buf or nil }) do
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    release(held)
    if prev.new_buf then
      pcall(win_cmd, self.old_win, "diffthis")
      pcall(win_cmd, self.new_win, "diffthis")
    end
    return nil, require("duet.util").error_line(("review: cannot show %s"):format(file.path), err)
  end
  if real then
    vim.bo[new_buf].buflisted = true
  end
  self.old_buf = old_buf
  -- The buffers shown before, unless the same real buffer is shown again.
  if prev.real and prev.new_buf == new_buf then
    self:drop(prev.old_buf, nil, false)
  else
    self:drop(prev.old_buf, prev.new_buf, prev.real)
  end
  release(held)
  name(old_buf, ctx.old_label, file.old_path or file.path)
  if not real then
    name(new_buf, ctx.new_label, file.path)
  end
  if self.opts.on_buffer then
    self.opts.on_buffer(old_buf, false)
    self.opts.on_buffer(new_buf, real)
  end
  return true
end

---The hunks between the two sides as they are now (a real buffer may have been edited).
---@private
---@return duet.review.Hunk[]
function Native:hunks()
  if not self.new_buf or not vim.api.nvim_buf_is_valid(self.new_buf) then
    return {}
  end
  -- The old side is set once per open(), which drops the cache; the new side's buffer may be
  -- edited, and 'diffopt' changed.
  local tick = vim.api.nvim_buf_get_changedtick(self.new_buf)
  local diffopt = vim.o.diffopt
  if self.cache and self.cache.new == tick and self.cache.diffopt == diffopt then
    return self.cache.hunks
  end
  local new = self.real and vim.api.nvim_buf_get_lines(self.new_buf, 0, -1, false) or self.new_lines
  -- An empty buffer has one empty line too; a file of one blank line has a byte.
  if self.real and #new == 1 and new[1] == "" then
    local bytes = vim.api.nvim_buf_call(self.new_buf, function()
      return vim.fn.wordcount().bytes
    end)
    if bytes == 0 then
      new = {}
    end
  end
  if vim.o.diffexpr ~= "" or not vim.tbl_contains(vim.split(diffopt, ","), "internal") then
    require("duet.log").debug("review: the hunks follow the internal diff, diff mode uses an external one")
  end
  local hunks = diff.hunks(self.old_lines, new, diff.options(diffopt))
  self.cache = { new = tick, diffopt = diffopt, hunks = hunks, new_count = #new }
  return hunks
end

---Where the cursor is in the review: its side and line (see duet.review.diff), or nil when
---the current window is neither diff window, or its side has no lines.
---@return { side: duet.Side, line: integer }|nil
function Native:cursor_location()
  local win = vim.api.nvim_get_current_win()
  local window = (win == self.old_win and "old") or (win == self.new_win and "new") or nil
  if not window or not self.new_buf then
    return nil
  end
  local hunks = self:hunks()
  -- An added file's old side, or a deleted file's new side, has no lines.
  local count = window == "old" and #self.old_lines or (self.cache and self.cache.new_count or 0)
  return diff.locate(hunks, window, vim.api.nvim_win_get_cursor(win)[1], count)
end

---Move the cursor to `line` of `side`: the old window for `"-"`, the new one otherwise.
---(`goto` is a keyword: call it as `renderer["goto"](renderer, side, line)`.)
---@param side duet.Side
---@param line integer
---@return boolean|nil ok
---@return string|nil err
Native["goto"] = function(self, side, line)
  local window = diff.position(side, line)
  local win = window == "old" and self.old_win or self.new_win
  if not vim.api.nvim_win_is_valid(win) then
    return nil, "review: the diff window is gone"
  end
  vim.api.nvim_set_current_win(win)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(line, count)), 0 })
  vim.cmd("normal! zv")
  return true
end

---@return { old: integer, new: integer }
function Native:windows()
  return { old = self.old_win, new = self.new_win }
end

---Leave diff mode and wipe the scratch buffers; a real buffer stays loaded. The windows stay.
---When the new side cannot be left (a modified file's buffer with 'nohidden', E37), nothing
---is closed.
---@return boolean|nil ok
---@return string|nil err
function Native:close()
  -- Wiping a buffer a window shows would close the window: an empty one takes its place. The
  -- new side first: it is the one that can fail.
  for _, win in ipairs({ self.new_win, self.old_win }) do
    if vim.api.nvim_win_is_valid(win) then
      local empty = placeholder()
      local ok, err = pcall(vim.api.nvim_win_set_buf, win, empty)
      if not ok then
        pcall(vim.api.nvim_buf_delete, empty, { force = true })
        return nil, require("duet.util").error_line("review: cannot close the diff", err)
      end
    end
  end
  win_cmd(self.old_win, "diffoff")
  win_cmd(self.new_win, "diffoff")
  local old, new, real = self.old_buf, self.new_buf, self.real
  self.old_buf, self.new_buf, self.real, self.cache = nil, nil, nil, nil
  self:drop(old, new, real)
  return true
end

return M
