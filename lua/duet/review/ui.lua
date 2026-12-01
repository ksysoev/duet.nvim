---@brief The review view: a new tab with a file panel on the left (`duet://review/files`,
--- filetype `duet_review_files`) and a renderer (|duet.Renderer|) on the right, which shows
--- the diff of the file chosen. Opened by |:Duet-diff|. The panel lists the changed files
--- with their status, `+N -M`, a ✓ once reviewed and the number of annotations; its first
--- line is the source's label (`source:describe()`), then the view's description, if any (e.g.
--- what the agent changed, for a review it asked for). Reviewed marks live in the view.

local M = {}

---A renderer shows one file of the review at a time, its old and new versions, and says
---where the cursor is in it. Annotations do not depend on which renderer is in use.
---@class duet.Renderer
---@field open fun(self, file: duet.review.File, old_lines: string[], new_lines: string[], ctx: duet.review.OpenCtx): boolean|nil, string|nil
---@field cursor_location fun(self): { side: duet.Side, line: integer }|nil nil outside the diff windows or on a side with no lines
---@field goto fun(self, side: duet.Side, line: integer): boolean|nil, string|nil a keyword: call it as `r["goto"](r, …)`
---@field windows fun(self): { old: integer, new: integer }
---@field close fun(self): boolean|nil, string|nil leave the windows, without the review's buffers; on an error, nothing is closed

---Makes the renderer of a view, in the window it is given (see duet.review.NativeOpts).
---@alias duet.RendererFactory fun(opts: duet.review.NativeOpts): duet.Renderer

---@class duet.review.ViewOpts
---@field renderer? duet.RendererFactory default: the native renderer
---@field spec? duet.review.Spec what `source` was resolved from: `R` resolves it again
---@field description? string shown in the panel under the label, one row per line
---@field keys? duet.review.ExtraKey[] more Normal-mode keys on the panel and the diff's scratch
---buffers, mapped after the view's own ones, so they replace them (e.g. `q`); `?` lists them
---@field on_teardown? fun(view: duet.review.View) called once when the view lets go (see View:teardown())
---@field exclusive? boolean no other view of the same annotation store may be open with this one:
---it does not open while one is, and none opens while it is (see View:set_exclusive())
---@field guard_ms? integer for this long after opening, every key typed in the view's tab is
---ignored, with one notice, e.g. keys typed for the window it took the focus from (0 or nil:
---none; see View:start_guard())

---A key a view's owner adds (see duet.review.ViewOpts).
---@class duet.review.ExtraKey
---@field lhs string
---@field desc string
---@field run fun(view: duet.review.View)

---What a view shows, for a status line (see View:status()).
---@class duet.review.Status
---@field label string the source's label, or "loading…"
---@field index? integer the current file, nil before one is chosen
---@field total? integer how many files are listed, nil until listed
---@field annotations integer how many annotations the review has (0 without a store)

-- The panel's width: a quarter of the editor, at most PANEL_WIDTH and at least PANEL_MIN.
local PANEL_WIDTH = 40
local PANEL_MIN = 20
local PANEL_NAME = "duet://review/files"

-- The views, by tab handle.
---@type table<integer, duet.review.View>
local views = {}

local augroup
local ns = vim.api.nvim_create_namespace("duet.review")

---@class duet.review.Key
---@field mode string
---@field lhs string
---@field desc string
---@field run fun(view: duet.review.View)
---@field plain? boolean an annotation key without <LocalLeader> on the file's own buffer
---@field extra? string the lhs of a key of the view's owner it runs (REAL_EXTRA)

---@param fn fun(a: duet.review.Annotator)
---@return fun(view: duet.review.View)
local function annotating(fn)
  return function(view)
    view:annotate(fn)
  end
end

-- The annotation keys (duet.review.annotate). On the file's own buffer, those not `plain`
-- follow <LocalLeader>: there the plain keys edit the file.
---@type duet.review.Key[]
local ANNOTATE_KEYS = {
  {
    mode = "n",
    lhs = "a",
    desc = "annotate the line",
    run = annotating(function(a)
      a:add_line()
    end),
  },
  {
    mode = "x",
    lhs = "a",
    desc = "annotate the lines selected",
    run = annotating(function(a)
      a:add_visual()
    end),
  },
  {
    mode = "n",
    lhs = "A",
    desc = "annotate the file",
    run = annotating(function(a)
      a:add_file()
    end),
  },
  {
    mode = "n",
    lhs = "e",
    desc = "edit the annotation",
    run = annotating(function(a)
      a:edit()
    end),
  },
  {
    mode = "n",
    lhs = "d",
    desc = "delete the annotation",
    run = annotating(function(a)
      a:delete()
    end),
  },
  {
    mode = "n",
    lhs = "@",
    desc = "list the annotations",
    run = annotating(function(a)
      a:list()
    end),
  },
  {
    mode = "n",
    lhs = "]a",
    plain = true,
    desc = "next annotation",
    run = annotating(function(a)
      a:next(1)
    end),
  },
  {
    mode = "n",
    lhs = "[a",
    plain = true,
    desc = "previous annotation",
    run = annotating(function(a)
      a:next(-1)
    end),
  },
}

-- The keys a review maps on the file's own buffer it shows on the new side.
---@type duet.review.Key[]
local REAL_KEYS = {
  {
    mode = "n",
    lhs = "<Tab>",
    desc = "next file",
    run = function(view)
      view:step(1)
    end,
  },
  {
    mode = "n",
    lhs = "<S-Tab>",
    desc = "previous file",
    run = function(view)
      view:step(-1)
    end,
  },
}
for _, key in ipairs(ANNOTATE_KEYS) do
  REAL_KEYS[#REAL_KEYS + 1] = {
    mode = key.mode,
    lhs = key.plain and key.lhs or ("<LocalLeader>" .. key.lhs),
    desc = key.desc,
    run = key.run,
  }
end

-- The keys a view's owner may add (duet.review.ViewOpts.keys) that the file's own buffer gets
-- after <LocalLeader>: there they run the view's key of that lhs; a view without one leaves
-- them to what they were (see map_real()).
local REAL_EXTRA = { "q", "Q", "O" }
for _, lhs in ipairs(REAL_EXTRA) do
  REAL_KEYS[#REAL_KEYS + 1] = {
    mode = "n",
    lhs = "<LocalLeader>" .. lhs,
    desc = "the review's " .. lhs,
    extra = lhs,
    run = function(view)
      local key = view:extra_key(lhs)
      if key then
        key.run(view)
      end
    end,
  }
end

-- The file's own buffers the reviews show, by buffer: the views that show it, and the
-- buffer's own mappings of REAL_KEYS (by mode and lhs), put back once none does (see
-- map_real()).
---@type table<integer, { holders: table<duet.review.View, true>, saved: table<string, table>, keys: { mode: string, lhs: string }[] }>
local real_bufs = {}

local STATUS_HL = {
  A = "DuetReviewAdded",
  M = "DuetReviewModified",
  D = "DuetReviewDeleted",
  R = "DuetReviewRenamed",
}

local HELP = {
  "duet review keys:",
  "  <Tab> <S-Tab>  next / previous file",
  "  ]c [c          next / previous change",
  "  <CR>           open the file under the cursor (file panel)",
  "  f              show or hide the file panel",
  "  r              mark the file reviewed (or not); once reviewed, go to the next one",
  "  F              list only the files not reviewed",
  "  R              reload the changes",
  "  a              annotate the line (Visual mode: the lines selected)",
  "  A              annotate the file",
  "  e  d           edit / delete the annotation under the cursor",
  "  ]a [a          next / previous annotation",
  "  @              list the annotations",
  "  ?              this help",
  "  q              close the review",
  "on the file's own buffer: <Tab> <S-Tab> ]a [a, and <LocalLeader> before a A e d @",
  "in an annotation's input: <C-s> or :w saves, <Esc> or q (Normal mode) cancels",
}

local function define_highlights()
  for group, link in pairs({
    DuetReviewHeader = "Title",
    DuetReviewAdded = "Added",
    DuetReviewModified = "Changed",
    DuetReviewDeleted = "Removed",
    DuetReviewRenamed = "Changed",
    DuetReviewReviewed = "Comment",
    DuetReviewDescription = "Comment",
  }) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.review", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    desc = "duet: lay out the review of the current tab for the editor's new size",
    callback = function()
      local view = M.current()
      if view then
        view:layout()
      end
    end,
  })
  -- VimResized resizes the current tab only: Neovim resizes another tab when it is entered,
  -- giving its last window what the editor gained or lost.
  vim.api.nvim_create_autocmd("TabEnter", {
    group = augroup,
    desc = "duet: lay out a review whose tab was not current when the editor was resized",
    callback = function()
      local view = M.current()
      if view and not view:laid_out() then
        view:layout()
      end
    end,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    desc = "duet: let go of the reviews whose tab is closed",
    callback = function()
      for tab, view in pairs(views) do
        if not vim.api.nvim_tabpage_is_valid(tab) then
          view:teardown()
        end
      end
    end,
  })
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

---What a review is of, for the key of its annotation store: the mode, the refs and the
---filter. The refs are as given, so a review of `main...HEAD` keeps its annotations as HEAD
---moves on, except in a range between two commits (`A B`, `A..B`): its lines mean something
---only in those commits, so it is keyed by the commits the refs resolved to, and a review of
---`HEAD~1 HEAD` after another commit does not show the last one's annotations.
---@param source duet.review.Source
---@return string
local function scope_of(source)
  local filter = source.filter or {}
  local base, against = source.base or "", source.against or ""
  if source.mode == "range" and not source.symmetric then
    base, against = source.old.rev, source.new.rev
  end
  return table.concat({
    "diff",
    source.mode,
    base,
    against,
    source.symmetric and "..." or "..",
    source.untracked and "untracked" or "",
    table.concat(filter.files or {}, "\31"),
    table.concat(filter.include or {}, "\31"),
    table.concat(filter.exclude or {}, "\31"),
  }, "\n")
end

---The label of a side's buffers: a short hash, `index` or `worktree`.
---@param side duet.review.Side
---@return string
local function side_label(side)
  if side.kind == "rev" then
    return side.rev:sub(1, 7)
  end
  return side.kind
end

---@class duet.review.View
---@field tab integer
---@field source duet.review.Source
---@field spec? duet.review.Spec
---@field renderer duet.Renderer
---@field files? duet.review.File[] nil until listed
---@field index? integer the current file
---@field shown? string the path of the file the renderer shows
---@field stale? boolean what the renderer shows is of the list before the last load: `<CR>`
---on it shows it again
---@field reviewed table<string, true> by path
---@field filter boolean list only the files not reviewed
---@field store? duet.Store the review's annotations, nil when its file cannot be read
---@field annotator? duet.review.Annotator nil without a store
---@field store_error? string why there is no store
---@field closed boolean
---@field store_key? string the key of the review's annotation store, nil when it cannot be made
---@field exclusive boolean no other view of the same store opens while this one is open
---@field guard_until? number keys typed in the view's tab are ignored until this hrtime
---(ViewOpts.guard_ms)
---@field superseded boolean a newer review took its place (see View:supersede())
---@field private guard_ns? integer the on_key namespace of the key guard
---@field private guard_poll? duet.Poll ends the key guard
---@field private label? string
---@field private description? string
---@field private error? string
---@field package panel_buf integer
---@field private panel_win? integer
---@field private rows table<integer, integer> panel line -> file index
---@field private load_gen integer
---@field private file_gen integer
---@field private reload_gen integer
---@field private mapped table<integer, true> real buffers with the view's keys
---@field private laid_size? integer[] the editor's `{ columns, lines }` at the last layout()
---@field private keys duet.review.ExtraKey[]
---@field private on_teardown? fun(view: duet.review.View)
local View = {}
View.__index = View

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

---@package
function View:panel_buffer()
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
  self.panel_buf = buf
  self:map_keys(buf, true)
end

---Whether the panel is shown in the view's tab.
---@return boolean
function View:panel_shown()
  local win = self.panel_win
  return win ~= nil
    and vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_win_get_tabpage(win) == self.tab
    and vim.api.nvim_win_get_buf(win) == self.panel_buf
end

---The panel's window, or nil while it is hidden.
---@return integer|nil
function View:panel_window()
  return self:panel_shown() and self.panel_win or nil
end

---Open the panel window left of the diff.
---@package
---@param focus boolean
function View:show_panel(focus)
  if not vim.api.nvim_buf_is_valid(self.panel_buf) then
    self:panel_buffer()
  end
  -- Left of the old window, or of the tab's first one when the user closed it.
  local anchor = self.renderer:windows().old
  local gone = not self:in_tab(anchor) or not self:in_tab(self.renderer:windows().new)
  if not self:in_tab(anchor) then
    anchor = vim.api.nvim_tabpage_list_wins(self.tab)[1]
  end
  local win = vim.api.nvim_open_win(self.panel_buf, focus, { split = "left", win = anchor, width = panel_width() })
  self.panel_win = win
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
  self:layout()
  self:render(true)
  if gone and self.index then
    -- The renderer opens its windows again when it shows the file.
    self:open_file(self.index)
  end
end

---Whether the view's tab is laid out for the editor's size (see layout()).
---@return boolean
function View:laid_out()
  local size = self.laid_size
  return size ~= nil and size[1] == vim.o.columns and size[2] == vim.o.lines
end

---Lay out the view's tab for the editor's size: the panel gets panel_width() columns and
---the diff windows share the rest equally. Only while the tab is current: another tab is laid
---out when it is entered (see the TabEnter autocommand).
function View:layout()
  if self.closed or vim.api.nvim_get_current_tabpage() ~= self.tab then
    return
  end
  local panel = self:panel_window()
  local ok, err = pcall(function()
    if panel then
      vim.api.nvim_win_set_width(panel, panel_width())
    end
    -- The panel has 'winfixwidth': the other windows share the rest.
    vim.cmd("wincmd =")
  end)
  if not ok then
    require("duet.log").debug("review: layout: %s", err)
  end
  self.laid_size = { vim.o.columns, vim.o.lines }
  if self.description then
    -- Wrapped to the panel's width.
    self:render()
  end
end

---Whether `win` is a valid window of the view's tab.
---@private
---@param win? integer
---@return boolean
function View:in_tab(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == self.tab
end

---Show or hide the file panel (`f`).
function View:toggle_panel()
  if self:panel_shown() then
    if vim.api.nvim_get_current_win() == self.panel_win then
      pcall(vim.api.nvim_set_current_win, self.renderer:windows().new)
    end
    local ok, err = pcall(vim.api.nvim_win_close, self.panel_win, false)
    if not ok then
      -- The panel is still shown: forgetting it would open a second one on the next `f`.
      local util = require("duet.util")
      util.notify(util.error_line("review: cannot hide the file panel", err), vim.log.levels.ERROR)
      return
    end
    self.panel_win = nil
  else
    self:show_panel(false)
  end
end

---Open the store of the review's annotations and its annotator; when it cannot be read,
---the counts are blank and the annotation keys say why.
---@package
function View:open_store()
  local store = require("duet.review.store")
  self.store_key = nil
  local ok, result, err = pcall(function()
    self.store_key = store.key(self.source.root, scope_of(self.source))
    return store.Store.new(self.store_key)
  end)
  if self.annotator then
    self.annotator:detach()
    self.annotator = nil
  end
  self.store = ok and result or nil
  if not self.store then
    self.store_error = tostring(ok and err or result)
    require("duet.log").debug("review: no annotation counts: %s", self.store_error)
    return
  end
  self.store_error = nil
  self.annotator = require("duet.review.annotate").Annotator.new(self.store, self:annotate_target())
  -- The file shown keeps its annotations, of the new store, until another one is shown, even
  -- when listing the files or showing one fails.
  self.annotator:render()
end

---Run `fn` with the view's annotator, or say why there is none.
---@param fn fun(a: duet.review.Annotator)
function View:annotate(fn)
  if not self.annotator then
    require("duet.util").notify(
      "review: annotations are unavailable: " .. (self.store_error or "no store"),
      vim.log.levels.WARN
    )
    return
  end
  fn(self.annotator)
end

---Where lines are in the view, for its annotator.
---@private
---@return duet.review.AnnotateTarget
function View:annotate_target()
  local function location(row)
    if not row then
      return self.renderer:cursor_location()
    end
    local win = vim.api.nvim_get_current_win()
    local saved = vim.fn.winsaveview()
    local ok, loc = pcall(function()
      vim.api.nvim_win_set_cursor(win, { row, 0 })
      return self.renderer:cursor_location()
    end)
    vim.fn.winrestview(saved)
    return ok and loc or nil
  end
  local function go(side, line, done)
    local ok, err = self.renderer["goto"](self.renderer, side or "+", line or 1)
    if not ok then
      return require("duet.util").notify(err or "review: cannot go there", vim.log.levels.ERROR)
    end
    if done then
      done()
    end
  end
  return {
    file = function()
      return self.shown
    end,
    location = location,
    windows = function()
      return self.renderer:windows()
    end,
    files = function()
      return vim.tbl_map(function(file)
        return file.path
      end, self.files or {})
    end,
    show = function(file, side, line, done)
      if self.shown == file and not self.stale then
        return go(side, line, done)
      end
      local index = self:index_of(file)
      if not index then
        return require("duet.util").notify(("review: %s is not in this review"):format(file), vim.log.levels.WARN)
      end
      self:open_file(index, function(ok)
        if ok then
          go(side, line, done)
        end
      end)
    end,
    hunk_end = function(side, line)
      local win = self.renderer:windows()[side == "-" and "old" or "new"]
      if not win or not vim.api.nvim_win_is_valid(win) then
        return nil
      end
      return vim.api.nvim_win_call(win, function()
        local last
        for row = line, vim.api.nvim_buf_line_count(0) do
          local loc = location(row)
          if not loc or loc.side ~= side then
            break
          end
          last = loc.line
        end
        return last
      end)
    end,
    changed = function()
      self:render()
    end,
  }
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

---Draw the panel. With `follow`, its cursor goes to the current file.
---@param follow? boolean
function View:render(follow)
  local buf = self.panel_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local lines = { self.label or "loading…" }
  local marks = { { 0, 0, -1, "DuetReviewHeader" } }
  local description = vim.trim(self.description or "")
  if description ~= "" then
    -- The panel does not wrap: the description is wrapped to its width, again on a resize.
    local width = self:panel_shown() and vim.api.nvim_win_get_width(self.panel_win) or panel_width()
    for _, line in ipairs(vim.split(description, "\n", { plain = true })) do
      for _, row in ipairs(wrap(line, width)) do
        lines[#lines + 1] = row
        marks[#marks + 1] = { #lines - 1, 0, -1, "DuetReviewDescription" }
      end
    end
  end
  lines[#lines + 1] = "? help" .. (self.filter and "  [unreviewed]" or "")
  self.rows = {}
  local current_row
  if self.error then
    lines[#lines + 1] = "error: " .. self.error
  elseif not self.files then
    lines[#lines + 1] = "loading files…"
  elseif #self.files == 0 then
    lines[#lines + 1] = "no changes"
  else
    local counts = {}
    if self.store then
      for _, a in ipairs(self.store:list()) do
        counts[a.file] = (counts[a.file] or 0) + 1
      end
    end
    local stats, width = {}, 0
    for i, file in ipairs(self.files) do
      stats[i] = file.binary and "bin" or ("+%d -%d"):format(file.added, file.removed)
      width = math.max(width, #stats[i])
    end
    for i, file in ipairs(self.files) do
      local reviewed = self.reviewed[file.path] == true
      if not self.filter or not reviewed or i == self.index then
        local prefix = (i == self.index and ">" or " ") .. (reviewed and "✓" or " ") .. " "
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
        if i == self.index then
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
  if follow and current_row and self:panel_shown() then
    vim.api.nvim_win_set_cursor(self.panel_win, { current_row, 0 })
  end
end

---The new side of `file` as the file's own buffer: its path, when `review.worktree_buffer` is
---on, the new side is the worktree and the file is a regular one there.
---@private
---@param file duet.review.File
---@return string|nil
function View:real_path(file)
  if not require("duet.config").get().review.worktree_buffer or self.source.new.kind ~= "worktree" then
    return nil
  end
  if file.status == "D" or file.binary or file.submodule then
    return nil
  end
  local path = vim.fs.joinpath(self.source.root, file.path)
  local stat = vim.uv.fs_lstat(path)
  return stat and stat.type == "file" and path or nil
end

---Show the file at `index` in the renderer, once its contents are read. A file asked for
---later wins over one still being read: then `done` is not called.
---@param index integer
---@param done? fun(ok: boolean) once the file is shown, or could not be
function View:open_file(index, done)
  local file = self.files and self.files[index]
  if not file or self.closed then
    return
  end
  self.index = index
  self.file_gen = self.file_gen + 1
  local gen = self.file_gen
  -- The reads and the labels come from the same source, even if `R` replaces it meanwhile.
  local source = self.source
  self:render(true)
  local real = self:real_path(file)
  local old, new
  local left, failed = real and 1 or 2, false
  local function got(which)
    return function(lines, err)
      if failed or self.closed or gen ~= self.file_gen then
        return
      end
      if not lines then
        failed = true
        -- The renderer still shows the file it showed: so does the panel.
        self.index = self:index_of(self.shown) or self.index
        self:render(true)
        require("duet.util").notify(("review: %s: %s"):format(file.path, err), vim.log.levels.ERROR)
        if done then
          done(false)
        end
        return
      end
      if which == "old" then
        old = lines
      else
        new = lines
      end
      left = left - 1
      if left > 0 then
        return
      end
      local called, ok, open_err = pcall(self.renderer.open, self.renderer, file, old, new or {}, {
        old_label = side_label(source.old),
        new_label = side_label(source.new),
        real_path = real,
      })
      if not called then
        ok, open_err = nil, require("duet.util").error_line("review: cannot show the file", ok)
      end
      if ok then
        self.shown, self.stale = file.path, false
        if self.annotator then
          self.annotator:render()
        end
      else
        -- The renderer still shows the file it showed: so does the panel.
        self.index = self:index_of(self.shown) or self.index
        self:render(true)
        require("duet.util").notify(open_err or "review: cannot show the file", vim.log.levels.ERROR)
      end
      if done then
        done(ok == true)
      end
    end
  end
  source:old_lines(file, got("old"))
  if not real then
    source:new_lines(file, got("new"))
  end
end

---The index of the file at `path`, if listed.
---@private
---@param path? string
---@return integer|nil
function View:index_of(path)
  for i, file in ipairs(self.files or {}) do
    if file.path == path then
      return i
    end
  end
  return nil
end

---The next file from `from`, `step` 1 or -1, wrapping; with the filter on, the next one not
---reviewed. Nil when there is none.
---@private
---@param from integer
---@param step integer
---@return integer|nil
function View:next_index(from, step)
  local n = self.files and #self.files or 0
  for k = 1, n do
    local i = (from - 1 + k * step) % n + 1
    if not self.filter or not self.reviewed[self.files[i].path] then
      return i
    end
  end
  return nil
end

---Go to the next file (`step` 1) or the previous one (-1).
---@param step integer
function View:step(step)
  if not self.files or #self.files == 0 then
    return
  end
  local i = self:next_index(self.index or 0, step)
  if not i then
    require("duet.util").notify("review: every file is reviewed")
  elseif i ~= self.index then
    self:open_file(i)
  end
end

---The file index under the panel's cursor, when the panel is the current window.
---@private
---@return integer|nil
function View:panel_index()
  if self:panel_shown() and vim.api.nvim_get_current_win() == self.panel_win then
    return self.rows[vim.api.nvim_win_get_cursor(self.panel_win)[1]]
  end
  return nil
end

---Open the file under the panel's cursor and go to its diff (`<CR>`).
function View:open_under_cursor()
  local index = self:panel_index()
  if not index then
    return
  end
  pcall(vim.api.nvim_set_current_win, self.renderer:windows().new)
  if index ~= self.index or self.stale or self.shown ~= self.files[index].path then
    self:open_file(index)
  end
end

---Mark the file reviewed, or not (`r`): the one under the panel's cursor, else the current
---one. Once marked, the next file opens.
function View:toggle_reviewed()
  local index = self:panel_index() or self.index
  local file = index and self.files and self.files[index]
  if not file then
    return
  end
  ---@cast index -? -- `file` needs it
  self.reviewed[file.path] = (not self.reviewed[file.path]) or nil
  if not self.reviewed[file.path] then
    return self:render(true)
  end
  local i = self:next_index(index, 1)
  if i and i ~= self.index then
    self:open_file(i)
  else
    self:render(true)
  end
end

---List only the files not reviewed, or all of them (`F`).
function View:toggle_filter()
  self.filter = not self.filter
  self:render(true)
end

---List the files again and show the current one, or the first. Reviewed marks of the files
---still listed are kept.
---@package
function View:load()
  self.load_gen = self.load_gen + 1
  local gen = self.load_gen
  local keep = self.files and self.index and self.files[self.index] and self.files[self.index].path
  self.source:describe(function(description, err)
    if self.closed or gen ~= self.load_gen then
      return
    end
    self.label = description and description.label or ("error: " .. tostring(err))
    self:render()
  end)
  self.source:files(function(files, err)
    if self.closed or gen ~= self.load_gen then
      return
    end
    if not files then
      self.error = err
      require("duet.util").notify(err or "review: cannot list the files", vim.log.levels.ERROR)
      return self:render()
    end
    self.error = nil
    local reviewed, index = {}, nil
    for i, file in ipairs(files) do
      reviewed[file.path] = self.reviewed[file.path]
      if file.path == keep then
        index = i
      end
    end
    -- The renderer still shows its file, of the old list, until it shows another one: a
    -- failure to show one marks that one in the panel.
    self.files, self.reviewed, self.index, self.stale = files, reviewed, nil, self.shown ~= nil
    -- A file still being read is of the old list.
    self.file_gen = self.file_gen + 1
    if #files == 0 then
      -- Nothing to show: the diff of a file no longer listed goes.
      local closed, close_err = self:close_renderer()
      if closed then
        self.shown, self.stale = nil, false
        if self.annotator then
          self.annotator:render()
        end
      else
        ---@cast close_err string
        require("duet.util").notify(close_err, vim.log.levels.ERROR)
      end
      return self:render()
    end
    -- The same file, else the first one (not reviewed, with the filter on).
    self:open_file(index or self:next_index(0, 1) or 1)
  end)
end

---Resolve the spec again (when the view has one) and list the changes again (`R`).
function View:reload()
  if not self.spec then
    return self:load()
  end
  self.reload_gen = self.reload_gen + 1
  local gen = self.reload_gen
  require("duet.review.source").resolve(self.spec, function(source, err)
    -- A later `R` wins over this one.
    if self.closed or gen ~= self.reload_gen then
      return
    end
    if not source then
      require("duet.util").notify(err or "review: cannot reload", vim.log.levels.ERROR)
      return
    end
    self.source = source
    self:open_store()
    self:load()
  end)
end

---Where the cursor is in the review (see |duet.Renderer|), nil outside the diff windows
---or on a side with no lines.
---@return { side: duet.Side, line: integer }|nil
function View:cursor_location()
  return self.renderer:cursor_location()
end

---Map the view's keys on `buf`: the panel (`panel`) or a scratch diff buffer.
---@package
---@param buf integer
---@param panel boolean
function View:map_keys(buf, panel)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  map("<Tab>", function()
    self:step(1)
  end, "next file of the review")
  map("<S-Tab>", function()
    self:step(-1)
  end, "previous file of the review")
  if panel then
    map("<CR>", function()
      self:open_under_cursor()
    end, "open the file under the cursor")
  end
  map("f", function()
    self:toggle_panel()
  end, "show or hide the file panel")
  map("r", function()
    self:toggle_reviewed()
  end, "mark the file reviewed")
  map("F", function()
    self:toggle_filter()
  end, "list only the files not reviewed")
  map("R", function()
    self:reload()
  end, "reload the review")
  map("?", function()
    require("duet.util").notify(table.concat(self:help(), "\n"))
  end, "review keys")
  for _, key in ipairs(ANNOTATE_KEYS) do
    vim.keymap.set(key.mode, key.lhs, function()
      key.run(self)
    end, { buffer = buf, nowait = true, desc = "duet: " .. key.desc })
  end
  map("q", function()
    self:close()
  end, "close the review")
  for _, key in ipairs(self.keys) do
    map(key.lhs, function()
      key.run(self)
    end, key.desc)
  end
end

---The lines of the help (`?`): HELP with the keys of the view's owner in place of `q` (the
---default `q` goes when they replace it).
---@return string[]
function View:help()
  local lines, extra, replaced, real = {}, {}, false, {}
  for _, key in ipairs(self.keys) do
    extra[#extra + 1] = ("  %-15s%s"):format(key.lhs, key.desc)
    replaced = replaced or key.lhs == "q"
    if vim.tbl_contains(REAL_EXTRA, key.lhs) then
      real[#real + 1] = key.lhs
    end
  end
  for _, line in ipairs(HELP) do
    if line:match("^  q ") then
      if not replaced then
        lines[#lines + 1] = line
      end
      vim.list_extend(lines, extra)
    else
      lines[#lines + 1] = line
      if #real > 0 and vim.startswith(line, "on the file's own buffer:") then
        lines[#lines + 1] = "  and <LocalLeader> before " .. table.concat(real, " ")
      end
    end
  end
  return lines
end

---Whether the view's key guard lasts (duet.review.ViewOpts.guard_ms).
---@return boolean
function View:guarding()
  return not self.closed and self.guard_until ~= nil and vim.uv.hrtime() < self.guard_until
end

---Ignore every key typed while the view's tab is the current one, for `ms` from now
---(duet.review.ViewOpts.guard_ms), with one notice: the keys may be meant for the window the
---view took the focus from. Keys typed in another tab pass. A key a typed one maps to is
---ignored with it; other keys that are not typed (`:normal`, the view's own work) pass. The
---guard ends after `ms` and when the view goes (stop_guard()).
---@package
---@param ms integer
function View:start_guard(ms)
  local util = require("duet.util")
  self.guard_until = vim.uv.hrtime() + ms * 1e6
  local noticed = false
  -- After a typed key is ignored, until the main loop turns: the keys of its mapping.
  local draining = false
  self.guard_ns = vim.on_key(function(_, typed)
    if not self:guarding() or vim.api.nvim_get_current_tabpage() ~= self.tab then
      return nil
    end
    if typed == "" and not draining then
      return nil
    end
    if not draining then
      draining = true
      vim.schedule(function()
        draining = false
      end)
    end
    if not noticed then
      noticed = true
      -- Not from inside on_key: notify may draw.
      vim.schedule(function()
        util.notify("review: keys ignored for a moment: the review opened while you were typing")
      end)
    end
    return ""
  end)
  self.guard_poll = util.poll(nil, function()
    return not self:guarding()
  end, function()
    self:stop_guard()
  end, { later = true, name = "review: key guard" })
end

---End the view's key guard, if any (see start_guard()). Idempotent.
---@private
function View:stop_guard()
  if self.guard_ns then
    vim.on_key(nil, self.guard_ns)
    self.guard_ns = nil
  end
  if self.guard_poll then
    self.guard_poll:cancel()
    self.guard_poll = nil
  end
end

---The key of the view's owner (duet.review.ViewOpts.keys) mapped to `lhs`, if any.
---@param lhs string
---@return duet.review.ExtraKey|nil
function View:extra_key(lhs)
  for _, key in ipairs(self.keys) do
    if key.lhs == lhs then
      return key
    end
  end
  return nil
end

---What the view shows, for a status line: the source's label, the current file of how many,
---and the number of annotations.
---@return duet.review.Status
function View:status()
  return {
    label = self.label or "loading…",
    index = self.index,
    total = self.files and #self.files or nil,
    annotations = self.store and self.store:count() or 0,
  }
end

---Run the mapping `map` of `lhs` (a maparg() dict), or the key itself without one. The keys
---fed get the count typed before `lhs`, as a mapping's keys do.
---@param lhs string
---@param map? table
local function run_mapping(lhs, map)
  local count = vim.v.count > 0 and tostring(vim.v.count) or ""
  if not map then
    vim.api.nvim_feedkeys(count .. vim.keycode(lhs), "ni", false)
    return
  end
  local keys
  if map.callback then
    keys = map.callback()
    if map.expr ~= 1 then
      return
    end
  elseif map.expr == 1 then
    keys = vim.api.nvim_eval(map.rhs)
  else
    keys = map.rhs
  end
  if type(keys) ~= "string" or keys == "" then
    return
  end
  if map.expr ~= 1 or map.replace_keycodes == 1 then
    keys = vim.keycode(keys)
  end
  vim.api.nvim_feedkeys(count .. keys, map.noremap == 1 and "ni" or "mi", false)
end

---The global mapping of `lhs` in `mode`, if any.
---@param mode string
---@param lhs string
---@return table|nil
local function global_mapping(mode, lhs)
  local raw = vim.keycode(lhs)
  for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
    if (map.lhsraw or vim.keycode(map.lhs)) == raw then
      return map
    end
  end
  return nil
end

---Map REAL_KEYS on the file's own buffer `buf`, which the views of `holders` show on their
---new side: in the tab of one of them, they act on its review (`<Tab>` moves through its
---files, …); elsewhere they are what they were: the buffer's own mapping, saved here, else
---the global one, else the key itself.
---@param buf integer
---@param holders table<duet.review.View, true>
---@return table<string, table> saved the buffer's own mappings of the keys, by mode and lhs
---@return { mode: string, lhs: string }[] mapped the keys as mapped, <LocalLeader> as it was then
local function map_real(buf, holders)
  -- <LocalLeader> as it is now: the keys are deleted by what they were mapped as, even when
  -- 'maplocalleader' changes meanwhile.
  local leader = vim.fn.keytrans(vim.keycode("<LocalLeader>"))
  local keys = {}
  for _, key in ipairs(REAL_KEYS) do
    keys[#keys + 1] =
      { mode = key.mode, lhs = (key.lhs:gsub("^<LocalLeader>", function()
        return leader
      end)), key = key }
  end
  local saved = {}
  vim.api.nvim_buf_call(buf, function()
    for _, k in ipairs(keys) do
      local map = vim.fn.maparg(k.lhs, k.mode, false, true)
      if map.buffer == 1 then
        saved[k.mode .. k.lhs] = map
      end
    end
  end)
  local mapped = {}
  for _, k in ipairs(keys) do
    vim.keymap.set(k.mode, k.lhs, function()
      local view = M.current()
      if view and holders[view] and (not k.key.extra or view:extra_key(k.key.extra)) then
        return k.key.run(view)
      end
      run_mapping(k.lhs, saved[k.mode .. k.lhs] or global_mapping(k.mode, k.lhs))
    end, { buffer = buf, desc = "duet: " .. k.key.desc .. ", in the review's tab" })
    mapped[#mapped + 1] = { mode = k.mode, lhs = k.lhs }
  end
  return saved, mapped
end

---Show the view's keys on the file's own buffer `buf`, shown on its new side (see
---map_real()).
---@package
---@param buf integer
function View:map_real(buf)
  if self.mapped[buf] then
    return
  end
  local entry = real_bufs[buf]
  if not entry then
    entry = { holders = {} }
    entry.saved, entry.keys = map_real(buf, entry.holders)
    real_bufs[buf] = entry
  end
  entry.holders[self] = true
  self.mapped[buf] = true
end

---The view no longer shows the file's own buffer `buf`: once no view does, the keys are
---what they were.
---@package
---@param buf integer
function View:unmap_real(buf)
  if not self.mapped[buf] then
    return
  end
  self.mapped[buf] = nil
  local entry = real_bufs[buf]
  if not entry then
    return
  end
  entry.holders[self] = nil
  if next(entry.holders) then
    return
  end
  real_bufs[buf] = nil
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  for _, key in ipairs(entry.keys) do
    pcall(vim.keymap.del, key.mode, key.lhs, { buffer = buf })
  end
  vim.api.nvim_buf_call(buf, function()
    for mode_lhs, map in pairs(entry.saved) do
      local ok, err = pcall(vim.fn.mapset, mode_lhs:sub(1, 1), false, map)
      if not ok then
        require("duet.log").warn("review: cannot put back the mapping of %s: %s", map.lhs, err)
      end
    end
  end)
end

---Close the renderer: it leaves its windows with empty buffers.
---@private
---@return boolean|nil ok
---@return string|nil err e.g. leaving a modified file's buffer failed ('nohidden'): nothing is closed
function View:close_renderer()
  local ok, closed, err = pcall(self.renderer.close, self.renderer)
  if not ok then
    return nil, "review: closing the diff failed: " .. tostring(closed)
  end
  if closed == nil and err then
    return nil, err
  end
  return true
end

---Let go of the view: its renderer, its panel buffer and its keys on real buffers. The tab
---is left alone (see close()). Idempotent.
function View:teardown()
  if self.closed then
    return
  end
  self.closed = true
  self:stop_guard()
  if views[self.tab] == self then
    views[self.tab] = nil
  end
  if self.on_teardown then
    local ok, err = pcall(self.on_teardown, self)
    if not ok then
      require("duet.log").warn("review: on_teardown: %s", err)
    end
  end
  if self.annotator then
    self.annotator:detach()
  end
  if self.store then
    -- Saved now, not after the debounce: the store stays open (another view may hold it,
    -- and a review opened again gets it), but its file is up to date once the review closes.
    local flushed, flush_err = self.store:flush()
    if not flushed then
      require("duet.log").warn("%s", flush_err)
    end
  end
  local ok, err = self:close_renderer()
  if not ok then
    require("duet.log").warn("review: %s", err)
  end
  for buf in pairs(self.mapped) do
    self:unmap_real(buf)
  end
  if vim.api.nvim_buf_is_valid(self.panel_buf) then
    pcall(vim.api.nvim_buf_delete, self.panel_buf, { force = true })
  end
end

---Close the review and its tab (`q`). In the last tab, an empty buffer is left instead.
---@return boolean|nil ok
---@return string|nil err
function View:close()
  if self.closed then
    return true
  end
  local tab = self.tab
  if vim.api.nvim_tabpage_is_valid(tab) then
    if #vim.api.nvim_list_tabpages() > 1 then
      local ok, err = pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(tab))
      if not ok then
        local util = require("duet.util")
        local msg = util.error_line("review: cannot close the tab", err)
        util.notify(msg, vim.log.levels.ERROR)
        return nil, msg
      end
    else
      -- The renderer first: it puts empty scratch buffers in its windows, which enew leaves.
      -- When it cannot (a modified file's buffer with 'nohidden'), the review stays as it is.
      local closed, close_err = self:close_renderer()
      if not closed then
        ---@cast close_err string
        require("duet.util").notify(close_err, vim.log.levels.ERROR)
        return nil, close_err
      end
      self:teardown()
      local ok, err = pcall(function()
        vim.api.nvim_set_current_win(vim.api.nvim_tabpage_list_wins(tab)[1])
        vim.cmd.enew()
        vim.cmd("silent! only")
      end)
      if not ok then
        require("duet.log").warn("review: cannot clear the last tab: %s", err)
      end
    end
  end
  self:teardown()
  return true
end

---Make the view exclusive, or no longer: while it is, no other view of its annotation store
---opens (see duet.review.ViewOpts.exclusive).
---@param on boolean
function View:set_exclusive(on)
  self.exclusive = on and true or false
end

---Mark the view superseded: a newer review of its owner took its place, though the view could
---not close. It no longer stands in the way of others (see M.conflict()) and is not exclusive.
function View:supersede()
  self.superseded = true
  self.exclusive = false
end

---Why a view of `source` cannot open now: an open view of the same annotation store is
---exclusive, or `exclusive` is asked for and such a view is open. nil when it can. open()
---checks it; an owner asks first to fail before it changes anything else. Views in `alongside`
---(unless exclusive) and superseded views (View:supersede()) are not in the way.
---@param source duet.review.Source
---@param exclusive boolean
---@param alongside? duet.review.View[] views that do not stand in the way of an exclusive one,
---e.g. those its owner closes or supersedes before it opens
---@return string|nil err
---@return duet.review.View|nil view the view in the way
function M.conflict(source, exclusive, alongside)
  alongside = alongside or {}
  local ok, key = pcall(require("duet.review.store").key, source.root, scope_of(source))
  if not ok then
    return nil
  end
  for tab, view in pairs(views) do
    local allowed = view.superseded or (vim.tbl_contains(alongside, view) and not view.exclusive)
    if not view.closed and not allowed and view.store_key == key and vim.api.nvim_tabpage_is_valid(tab) then
      local number = vim.api.nvim_tabpage_get_number(tab)
      if view.exclusive then
        return ("review: an agent waits for a review of the same changes in tab %d: finish it first"):format(number),
          view
      elseif exclusive then
        return ("review: the same changes are open for review in tab %d: close it first"):format(number), view
      end
    end
  end
  return nil
end

---Open the review of `source` in a new tab, with the focus on the file panel. The files and
---their contents load in the background. Fails, without a tab, when the view and an open view
---of the same annotation store cannot be open together (duet.review.ViewOpts.exclusive).
---@param source duet.review.Source
---@param opts? duet.review.ViewOpts
---@return duet.review.View|nil view
---@return string|nil err
function M.open(source, opts)
  opts = opts or {}
  local conflict_err = M.conflict(source, opts.exclusive == true)
  if conflict_err then
    return nil, conflict_err
  end
  ensure_autocmds()
  define_highlights()
  local prev_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd.tabnew()
  local tab = vim.api.nvim_get_current_tabpage()
  local win = vim.api.nvim_get_current_win()
  local empty = vim.api.nvim_win_get_buf(win)
  local self = setmetatable({
    tab = tab,
    source = source,
    spec = opts.spec,
    description = opts.description,
    reviewed = {},
    filter = false,
    closed = false,
    rows = {},
    load_gen = 0,
    file_gen = 0,
    reload_gen = 0,
    mapped = {},
    keys = opts.keys or {},
    on_teardown = opts.on_teardown,
    exclusive = opts.exclusive == true,
    superseded = false,
  }, View)
  local ok, err = pcall(function()
    -- The diff windows show an empty scratch buffer until the first file opens.
    local placeholder = vim.api.nvim_create_buf(false, true)
    vim.bo[placeholder].bufhidden = "wipe"
    vim.api.nvim_win_set_buf(win, placeholder)
    if vim.api.nvim_buf_get_name(empty) == "" and not vim.bo[empty].modified and #vim.fn.win_findbuf(empty) == 0 then
      pcall(vim.api.nvim_buf_delete, empty, { force = true })
    end
    self:panel_buffer()
    local factory = opts.renderer or require("duet.review.render.native").new
    self.renderer = factory({
      win = win,
      on_buffer = function(buf, real)
        if real then
          self:map_real(buf)
        else
          self:map_keys(buf, false)
        end
      end,
      on_release = function(buf)
        self:unmap_real(buf)
      end,
    })
    self:open_store()
    self:show_panel(true)
  end)
  if not ok then
    if self.renderer then
      self:teardown()
    elseif vim.api.nvim_buf_is_valid(self.panel_buf or -1) then
      pcall(vim.api.nvim_buf_delete, self.panel_buf, { force = true })
    end
    if vim.api.nvim_tabpage_is_valid(tab) then
      pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(tab))
    end
    if vim.api.nvim_tabpage_is_valid(prev_tab) then
      pcall(vim.api.nvim_set_current_tabpage, prev_tab)
    end
    return nil, require("duet.util").error_line("review: cannot open the review", err)
  end
  views[tab] = self
  if (opts.guard_ms or 0) > 0 then
    self:start_guard(opts.guard_ms)
  end
  self:load()
  return self
end

---The review in `tab` (default: the current one), if any.
---@param tab? integer
---@return duet.review.View|nil
function M.current(tab)
  local view = views[tab or vim.api.nvim_get_current_tabpage()]
  return view and not view.closed and view or nil
end

---Draw the annotations and the panel's counts again in every open view whose annotations are
---`store`, e.g. once its owner cleared it or put annotations back.
---@param store duet.Store
function M.redraw_store(store)
  for _, view in pairs(views) do
    if not view.closed and view.store == store then
      if view.annotator then
        view.annotator:render()
      end
      view:render()
    end
  end
end

---Whether `win` is a diff window of a review. duet.open never opens a file in one (see
---duet.open.facts); it is still a code window when it shows the file's own buffer, so the
---editor's context (`{this}`, `{selection}`, get_context) reads it.
---@param win integer
---@return boolean
function M.is_review_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local view = M.current(vim.api.nvim_win_get_tabpage(win))
  if not view or not view.renderer then
    return false
  end
  local wins = view.renderer:windows()
  return win == wins.old or win == wins.new
end

---`:Duet diff [base] [against] [flags]`: resolve the arguments into a source and open its
---review. Errors (bad arguments, not a repository, a bad ref) are shown.
---@param args string[]
---@return boolean|nil ok
---@return string|nil err
function M.cmd_diff(args)
  local spec, err = require("duet.review.args").parse(args)
  if not spec then
    return nil, err
  end
  -- `R` resolves the spec again, from this directory.
  spec.cwd = vim.fn.getcwd()
  require("duet.review.source").resolve(spec, function(source, resolve_err)
    if not source then
      require("duet.util").notify(resolve_err or "review: cannot resolve the diff", vim.log.levels.ERROR)
      return
    end
    local _, open_err = M.open(source, { spec = spec })
    if open_err then
      require("duet.util").notify(open_err, vim.log.levels.ERROR)
    end
  end)
  return true
end

return M
