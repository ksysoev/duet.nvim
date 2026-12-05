---@brief The native renderer of the review view (|duet.Renderer|): two windows side by side in
--- Neovim's diff mode, the old version on the left and the new one on the right. Each side is
--- a read-only scratch buffer named `duet://review/<rev>/<path>`, with the filetype of its
--- path; the new side of a worktree file may be the file's own buffer instead, which you can
--- edit. Where the cursor is in the review comes from the hunks of |vim.diff()|
--- (duet.review.diff), not from the highlighting. A context file (duet.review.File's `context`:
--- unchanged, listed for a walkthrough's context step) is shown in one pane: the old window is
--- closed, the new one shows its lines read-only, every line on the new side (`"+"`); the next
--- file of the diff opens the old window again.

local diff = require("duet.review.diff")

local M = {}

-- The renderers made, for the names of their autocmd groups.
local made = 0

---What a renderer's factory is given (|duet.RendererFactory|). A factory may lay out the
---windows it needs from `win`, e.g. split it.
---@class duet.review.NativeOpts
---@field win integer the window to take over: it becomes the old side, and the new side is split right of it
---@field on_buffer? fun(buf: integer, real: boolean) called for each buffer shown, e.g. to map keys
---@field on_release? fun(buf: integer) called when a real buffer leaves the review

---@class duet.review.OpenCtx
---@field old_label string names the old side's buffer, e.g. a short commit hash
---@field new_label string names the new side's buffer: a short hash, `index` or `worktree`
---@field real_path? string show this file's own buffer on the new side (only given to a
---renderer whose `capabilities.real_buffer` is not false)

---@class duet.review.Native: duet.Renderer
---@field protected opts duet.review.NativeOpts
---@field protected tab integer the tab of the windows
---@field protected old_win integer
---@field protected new_win integer
---@field protected old_buf? integer
---@field protected new_buf? integer
---@field protected real? boolean the new side is a real buffer
---@field protected old_lines string[]
---@field protected new_lines string[] the new side's lines, when it is a scratch buffer
---@field protected cache? { new: integer, diffopt: string, hunks: duet.review.Hunk[], new_count: integer }
---@field protected context? boolean a context file is shown, in the new window only
---@field private signcolumn? table<integer, string> each diff window's own 'signcolumn', while fix_signcolumn() has replaced it
---@field private signcolumn_group? integer the autocmds that keep the fixed value in the diff windows (see watch_signcolumn())
local Native = {}
Native.__index = Native
Native.capabilities = { real_buffer = true }

-- The class, for a renderer of two windows that shows the diff another way
-- (duet.review.render.codediff): it overrides show(), unshow(), reshow() and hunks().
M.Native = Native

---The fixed sign column a window's 'signcolumn' value `value` allows at most, for a diff window:
---`auto` gives `yes:1`, `auto:N` `yes:N` and `auto:N-M` `yes:M`. Nil for an explicit value
---(`yes`, `yes:N`, `no`, `number`), which already gives both sides the same width.
---@param value string
---@return string|nil
function M.fixed_signcolumn(value)
  if value == "auto" then
    return "yes:1"
  end
  local most = value:match("^auto:(%d)$") or value:match("^auto:%d%-(%d)$")
  return most and ("yes:" .. most) or nil
end

---A read-only scratch buffer with `lines` and the filetype of `path`, wiped once hidden. It
---gets its name once it is shown (see name()), when the buffers it replaces are gone.
---@param path string
---@param lines string[]
---@return integer buf
local function scratch(path, lines)
  local buf = require("duet.buf").scratch({ lines = lines, bufhidden = "wipe" })
  vim.bo[buf].readonly = true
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
  require("duet.buf").set_unique_name(buf, ("duet://review/%s/%s"):format(label, path))
end

---The buffer of the file at `path`, loaded (without the swap file's prompt: see
---duet.buf.load_file()). The view loads it first and shows a copy when it can't.
---@param path string
---@return integer|nil buf
---@return string|nil err
local function real_buffer(path)
  local buf, err = require("duet.buf").load_file(path)
  if not buf then
    return nil, require("duet.util").error_line(("review: cannot load %s"):format(path), err)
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

---A renderer of class `class` (Native, or a class built on it) in `opts.win`, split into the
---old window (left) and the new one (right), both showing what `opts.win` shows until a file
---is opened.
---@param class table
---@param opts duet.review.NativeOpts
---@return duet.review.Native
function M.make(class, opts)
  local old_win = opts.win
  local new_win = vim.api.nvim_open_win(vim.api.nvim_win_get_buf(old_win), false, { split = "right", win = old_win })
  return setmetatable({
    opts = opts,
    tab = vim.api.nvim_win_get_tabpage(old_win),
    old_win = old_win,
    new_win = new_win,
    old_lines = {},
    new_lines = {},
  }, class)
end

---A native renderer in `opts.win` (see make()).
---@param opts duet.review.NativeOpts
---@return duet.review.Native
function M.new(opts)
  return M.make(Native, opts)
end

---The first line of the first change on one side (`s`: 1 the old side, 3 the new one): where
---it starts, or, for a change without lines on that side, the line its other side's lines go
---after (at least 1). linematch (see duet.review.diff.options()) splits a change into hunks
---that touch: one with no lines on the side may come first, and the side's lines start right
---after it, in a later hunk (a hunk of another change starts after a context line).
---@param hunks duet.review.Hunk[]
---@param s integer
---@return integer
local function first_line(hunks, s)
  local first = hunks[1]
  if not first then
    return 1
  end
  if first[s + 1] > 0 then
    return first[s]
  end
  for _, hunk in ipairs(hunks) do
    if hunk[s + 1] > 0 and hunk[s] == first[s] + 1 then
      return hunk[s]
    end
  end
  return math.max(first[s], 1)
end

---Give both diff windows a sign column of the same width: an `auto` 'signcolumn' shows one only
---while the window has a sign, so a sign on one side only (an annotation, a step marker) would
---move its text sideways against the other side's. Each window's own value is kept until
---restore_signcolumn(); a window whose value is explicit is left alone (see
---fixed_signcolumn()). Called by show() and reshow(), of every renderer of two windows.
---@protected
function Native:fix_signcolumn()
  self.signcolumn = self.signcolumn or {}
  self:watch_signcolumn()
  for _, win in ipairs({ self.old_win, self.new_win }) do
    if vim.api.nvim_win_is_valid(win) and not self.signcolumn[win] then
      local own = vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win })
      local fixed = M.fixed_signcolumn(own)
      if fixed then
        self.signcolumn[win] = own
        vim.api.nvim_set_option_value("signcolumn", fixed, { scope = "local", win = win })
      end
    end
  end
end

---Keep the fixed 'signcolumn' in the diff windows: Neovim keeps a buffer's window options when
---it leaves a window, and gives them to a window that shows it later. So a diff window closed
---with the fixed value (`:tabclose`, `q`, `:q`) gets its own value back first (WinClosed comes
---before the window is freed), and another window that shows the file's own buffer while the
---review does, and takes the fixed value from it, gets the diff window's own value.
---@private
function Native:watch_signcolumn()
  if self.signcolumn_group then
    return
  end
  made = made + 1
  local group = vim.api.nvim_create_augroup(("duet.review.signcolumn.%d"):format(made), { clear = true })
  self.signcolumn_group = group
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win then
        self:restore_signcolumn(win)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      local win = vim.api.nvim_get_current_win()
      local own = self.signcolumn and self.signcolumn[self.new_win]
      if not own or not self.real or ev.buf ~= self.new_buf or win == self.new_win or win == self.old_win then
        return
      end
      local value = vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win })
      if value == M.fixed_signcolumn(own) then
        vim.api.nvim_set_option_value("signcolumn", own, { scope = "local", win = win })
      end
    end,
  })
end

---Stop watch_signcolumn()'s autocmds (on close()).
---@private
function Native:unwatch_signcolumn()
  if self.signcolumn_group then
    pcall(vim.api.nvim_del_augroup_by_id, self.signcolumn_group)
    self.signcolumn_group = nil
  end
end

---Give `win` its own 'signcolumn' again, if fix_signcolumn() replaced it. Called by unshow(),
---when the file leaves the window.
---@protected
---@param win integer
function Native:restore_signcolumn(win)
  local own = self.signcolumn and self.signcolumn[win]
  if not own then
    return
  end
  self.signcolumn[win] = nil
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_option_value("signcolumn", own, { scope = "local", win = win })
  end
end

---Put the windows in diff mode, and both cursors on the first change. Called by open() once
---the windows show the file's buffers; an error fails the open.
---@protected
function Native:show()
  win_cmd(self.old_win, "diffthis")
  win_cmd(self.new_win, "diffthis")
  self:fix_signcolumn()
  -- Both windows to the first change: the old one would stay where it was (e.g. after `R`).
  local hunks = self:hunks()
  for _, side in ipairs({ { self.old_win, 1 }, { self.new_win, 3 } }) do
    local win = side[1]
    local line = first_line(hunks, side[2])
    line = math.min(line, vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)))
    vim.api.nvim_win_set_cursor(win, { line, 0 })
    win_cmd(win, "normal! zv")
  end
end

---Take the diff off a window (before another file is shown in it, and on close()), and give it
---its own 'signcolumn' again.
---@protected
---@param win integer
function Native:unshow(win)
  win_cmd(win, "diffoff")
  self:restore_signcolumn(win)
end

---Show the diff of the buffers shown before again, after a failed open().
---@protected
function Native:reshow()
  win_cmd(self.old_win, "diffthis")
  win_cmd(self.new_win, "diffthis")
  self:fix_signcolumn()
end

---Whether `win` is a valid window of the renderer's tab.
---@protected
---@param win integer
---@return boolean
function Native:valid(win)
  return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == self.tab
end

---Open the diff windows the user closed again (e.g. with `:q`), or the old one a context file
---closed, next to the one left, or right of the tab's last window when both are gone. They show
---an empty buffer. With `new_only` (for a context file), the new window is enough.
---@protected
---@param new_only? boolean
---@return boolean|nil ok
---@return string|nil err
function Native:ensure_windows(new_only)
  local old_ok, new_ok = self:valid(self.old_win), self:valid(self.new_win)
  if new_ok and (old_ok or new_only) then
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
---@protected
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

---Show a context file in the new window, alone: the cursor on its first line, no diff.
---@protected
function Native:show_context()
  vim.api.nvim_win_set_cursor(self.new_win, { 1, 0 })
end

---Show `file`: `old_lines` on the left, and on the right `new_lines`, or the buffer of
---`ctx.real_path`, in diff mode; the cursors of both windows go to the first change. A context
---file (`file.context`) is shown in the new window alone, `new_lines` read-only (the old window
---is closed; `old_lines` and `ctx.real_path` are not read). When a step fails (e.g. leaving a
---modified real buffer with 'nohidden', E37, or an autocommand), the windows show what they
---showed before.
---@param file duet.review.File
---@param old_lines string[]
---@param new_lines string[]
---@param ctx duet.review.OpenCtx
---@return boolean|nil ok
---@return string|nil err
function Native:open(file, old_lines, new_lines, ctx)
  local context = file.context == true
  -- The old window a context file closed: opened again here, closed again if the open fails.
  local reopened = not context and self.context == true and not self:valid(self.old_win)
  local win_ok, win_err = self:ensure_windows(context)
  if not win_ok then
    return nil, win_err
  end
  local new_buf, real = nil, false
  if not context and ctx.real_path and self.capabilities.real_buffer ~= false then
    local err
    new_buf, err = real_buffer(ctx.real_path)
    if not new_buf then
      return nil, err
    end
    real = true
    old_lines = as_read_by(new_buf, old_lines)
  end
  local old_buf = not context and scratch(file.old_path or file.path, old_lines) or nil
  new_buf = new_buf or scratch(file.path, new_lines)

  local prev = {
    old_buf = self.old_buf,
    new_buf = self.new_buf,
    real = self.real,
    old_lines = self.old_lines,
    new_lines = self.new_lines,
    cache = self.cache,
    context = self.context,
  }
  -- The windows shown now: the old one is closed while a context file is shown.
  local wins = { self.new_win }
  if self:valid(self.old_win) then
    wins[#wins + 1] = self.old_win
  end
  local shown = {} ---@type table<integer, integer>
  for _, win in ipairs(wins) do
    shown[win] = vim.api.nvim_win_get_buf(win)
  end
  local held = hold(wins)
  for _, win in ipairs(wins) do
    self:unshow(win)
  end
  local ok, err = pcall(function()
    -- The new side first: leaving a modified real buffer fails with 'nohidden' (E37).
    vim.api.nvim_win_set_buf(self.new_win, new_buf)
    if old_buf then
      vim.api.nvim_win_set_buf(self.old_win, old_buf)
    end
    self.new_buf, self.real, self.context = new_buf, real, context
    self.old_lines, self.new_lines, self.cache = old_buf and old_lines or {}, real and {} or new_lines, nil
    if context then
      self:show_context()
      -- One pane: the old window goes (ensure_windows() opens it again for a file of the diff).
      if self:valid(self.old_win) then
        vim.api.nvim_win_close(self.old_win, true)
      end
    else
      self:show()
    end
  end)
  if not ok then
    self.new_buf, self.real, self.context = prev.new_buf, prev.real, prev.context
    self.old_lines, self.new_lines, self.cache = prev.old_lines, prev.new_lines, prev.cache
    for _, win in ipairs(wins) do
      pcall(self.unshow, self, win)
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(shown[win]) then
        pcall(vim.api.nvim_win_set_buf, win, shown[win])
      end
    end
    if reopened and self:valid(self.old_win) then
      -- The context file is still shown alone.
      pcall(vim.api.nvim_win_close, self.old_win, true)
    end
    for _, buf in ipairs({ old_buf or false, not real and new_buf or false }) do
      if buf and vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    release(held)
    if prev.new_buf and not prev.context then
      pcall(self.reshow, self)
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
  if old_buf then
    name(old_buf, ctx.old_label, file.old_path or file.path)
  end
  if not real then
    name(new_buf, ctx.new_label, file.path)
  end
  if self.opts.on_buffer then
    if old_buf then
      self.opts.on_buffer(old_buf, false)
    end
    self.opts.on_buffer(new_buf, real)
  end
  return true
end

---The hunks between the two sides as they are now (a real buffer may have been edited).
---@protected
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

---Where row `row` of window `win` is in the review: its side and line (see
---duet.review.diff), or nil when `win` is neither diff window, or its side has no lines. On a
---context file, every line is on the new side (`"+"`). The cursor does not move.
---@param win integer
---@param row integer
---@return { side: duet.Side, line: integer }|nil
function Native:location_at(win, row)
  if self.context then
    if win ~= self.new_win or not self.new_buf or row < 1 or row > #self.new_lines then
      return nil
    end
    return { side = "+", line = row }
  end
  local window = (win == self.old_win and "old") or (win == self.new_win and "new") or nil
  if not window or not self.new_buf then
    return nil
  end
  local hunks = self:hunks()
  -- An added file's old side, or a deleted file's new side, has no lines.
  local count = window == "old" and #self.old_lines or (self.cache and self.cache.new_count or 0)
  return diff.locate(hunks, window, row, count)
end

---The gap of the other diff window in line with gap `gap` of `win` (see
---duet.review.diff.across(): gap g is below line g), clamped to that window's lines. Nil for
---a window not its own, and above the first line: diff mode syncs the other window's
---'topfill' to its filler lines only, so virtual lines there would never show. Nil on a context
---file, shown alone.
---@param win integer
---@param gap integer
---@return { win: integer, gap: integer }|nil
function Native:across(win, gap)
  local window = (win == self.old_win and "old") or (win == self.new_win and "new") or nil
  if not window or not self.new_buf or gap < 1 or self.context then
    return nil
  end
  local other = window == "old" and self.new_win or self.old_win
  if not vim.api.nvim_win_is_valid(other) then
    return nil
  end
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(other))
  local line = math.min(diff.across(self:hunks(), window, gap), count)
  if line < 1 then
    return nil
  end
  return { win = other, gap = line }
end

---Where the cursor is in the review: location_at() of the current window's cursor.
---@return { side: duet.Side, line: integer }|nil
function Native:cursor_location()
  local win = vim.api.nvim_get_current_win()
  return self:location_at(win, vim.api.nvim_win_get_cursor(win)[1])
end

---The last line of the change `line` of `side` is in (see duet.review.diff.hunk_end()); nil on
---a context file, which has no changes.
---@param side duet.Side
---@param line integer
---@return integer|nil
function Native:hunk_end(side, line)
  if self.context then
    return nil
  end
  return diff.hunk_end(self:hunks(), side, line)
end

---Move the cursor to `line` of `side`: the old window for `"-"`, the new one otherwise (and
---for every side on a context file).
---(`goto` is a keyword: call it as `renderer["goto"](renderer, side, line)`.)
---@param side duet.Side
---@param line integer
---@return boolean|nil ok
---@return string|nil err
Native["goto"] = function(self, side, line)
  local window = diff.position(side, line)
  local win = (window == "old" and not self.context) and self.old_win or self.new_win
  if not vim.api.nvim_win_is_valid(win) then
    return nil, "review: the diff window is gone"
  end
  vim.api.nvim_set_current_win(win)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(line, count)), 0 })
  vim.cmd("normal! zv")
  return true
end

---The windows: no `old` while a context file is shown.
---@return { old?: integer, new: integer }
function Native:windows()
  if self.context then
    return { new = self.new_win }
  end
  return { old = self.old_win, new = self.new_win }
end

---Leave diff mode and wipe the scratch buffers; a real buffer stays loaded. The windows stay.
---When the new side cannot be left (a modified file's buffer with 'nohidden', E37), nothing
---is closed.
---@return boolean|nil ok
---@return string|nil err
function Native:close()
  -- The windows' own 'signcolumn' before their buffers leave them, which keep the value they
  -- leave with (see watch_signcolumn()).
  self:restore_signcolumn(self.new_win)
  self:restore_signcolumn(self.old_win)
  -- Wiping a buffer a window shows would close the window: an empty one takes its place. The
  -- new side first: it is the one that can fail.
  for _, win in ipairs({ self.new_win, self.old_win }) do
    if vim.api.nvim_win_is_valid(win) then
      local empty = placeholder()
      local ok, err = pcall(vim.api.nvim_win_set_buf, win, empty)
      if not ok then
        pcall(vim.api.nvim_buf_delete, empty, { force = true })
        if not self.context then
          self:fix_signcolumn()
        end
        return nil, require("duet.util").error_line("review: cannot close the diff", err)
      end
    end
  end
  self:unshow(self.old_win)
  self:unshow(self.new_win)
  self:unwatch_signcolumn()
  local old, new, real = self.old_buf, self.new_buf, self.real
  self.old_buf, self.new_buf, self.real, self.cache, self.context = nil, nil, nil, nil, nil
  self:drop(old, new, real)
  return true
end

return M
