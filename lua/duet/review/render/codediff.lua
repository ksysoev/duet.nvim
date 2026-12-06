---@brief The codediff renderer of the review view (|duet.Renderer|), with codediff.nvim
--- (https://github.com/esmuellert/codediff.nvim, v4.0.8 or later): two windows side by side,
--- the old version on the left and the new one on the right, with VSCode's diff (line and
--- character highlights, filler lines where the other side has lines) instead of Neovim's diff
--- mode. The windows scroll together ('scrollbind'); `]c` and `[c` go to the next and previous
--- change. Both sides are read-only scratch buffers: it never shows the file's own buffer
--- (`capabilities.real_buffer = false`). Its diff options are codediff's
--- (`require("codediff").setup({ diff = … })`: `max_computation_time_ms`,
--- `ignore_trim_whitespace`, `compute_moves`), and so are its highlights (`CodeDiff*`). Where a
--- line is in the review comes from codediff's changes, as hunks of duet.review.diff, so the
--- sides and lines are the native renderer's.
---
--- Built on the native renderer's class (duet.review.render.native): it replaces how the diff
--- is shown and where the hunks come from.

local native = require("duet.review.render.native")

local M = {}

-- The file of codediff.nvim that computes the diff: on 'runtimepath' means installed.
local MODULE = "lua/codediff/core/diff.lua"

---codediff's modules once loaded (see load()).
---@type table<string, any>|nil
local mods

---Why the last load() failed to load codediff's modules (nil before a try, and after a load).
---@type string|nil
local failure

-- Why load() does not load codediff when its installer says its library needs an update.
local LIBRARY = "codediff.nvim's diff library is missing or out of date: run :CodeDiff install, then :checkhealth duet"

-- codediff's modules load() requires, the diff module (which loads the library) first.
local MODULES = {
  { "diff", "codediff.core.diff" },
  { "core", "codediff.ui.core" },
  { "highlights", "codediff.ui.highlights" },
  { "config", "codediff.config" },
}

-- The renderers made, for the names of their augroups.
local made = 0

---Whether the last check found codediff's library missing (see library_missing()): kept for
---the Neovim session, so each review does not check again (on Linux it runs `ldconfig -p`).
local missing = false

---@class duet.review.Codediff: duet.review.Native
---@field protected cache? { new: integer, diffopt: string, hunks: duet.review.Hunk[], new_count: integer, result?: table } with codediff's diff of the file shown
---@field private augroup? integer its ColorScheme autocmd, while it shows a file
---@field package id integer its number, for the augroup's name
---@field private saved? table<integer, table<string, boolean>> each window's own options before show()
local Codediff = setmetatable({}, { __index = native.Native })
Codediff.__index = Codediff
Codediff.capabilities = { real_buffer = false }

---The file of codediff's diff module on 'runtimepath', nil when it is not there.
---@return string|nil
local function module_file()
  return vim.api.nvim_get_runtime_file(MODULE, false)[1]
end

---Whether codediff.nvim is installed (on 'runtimepath') and can run here (it needs LuaJIT's
---ffi), without loading its diff module. A plugin manager that adds it to 'runtimepath' when
---one of its modules is required (lazy.nvim) is asked to, with its smallest module.
---@return boolean installed
---@return string|nil why not
function M.installed()
  if not module_file() then
    pcall(require, "codediff.version")
    if not module_file() then
      return false, "codediff.nvim is not installed (not on 'runtimepath')"
    end
  end
  if not pcall(require, "ffi") then
    return false, "codediff.nvim needs LuaJIT's ffi, which this Neovim does not have"
  end
  return true
end

---Whether codediff's installer says its diff library is missing or out of date
---(`needs_update()`: its library files, and libgomp on Linux). False when it cannot tell. A
---missing library is not checked again until refresh().
---@return boolean
local function library_missing()
  if missing then
    return true
  end
  local ok, installer = pcall(require, "codediff.core.installer.libvscode_diff")
  if not ok or type(installer) ~= "table" or type(installer.needs_update) ~= "function" then
    return false
  end
  local checked, needs = pcall(installer.needs_update)
  missing = checked and needs == true
  return missing
end

---Check codediff's library again on the next load() or usable(), once it was found missing
---(|:checkhealth| does: `:CodeDiff install`, then `:checkhealth duet`, and reviews use it).
function M.refresh()
  missing = false
end

---Require codediff's modules with `$VSCODE_DIFF_NO_AUTO_INSTALL` set, so its diff module never
---runs codediff's installer (a download that blocks the editor); the variable is restored.
---@return table<string, any>|nil mods
---@return string|nil why not
local function require_modules()
  local env = vim.env.VSCODE_DIFF_NO_AUTO_INSTALL
  vim.env.VSCODE_DIFF_NO_AUTO_INSTALL = "1"
  local loaded, why = {}, nil
  for _, mod in ipairs(MODULES) do
    local ok, got = pcall(require, mod[2])
    if not ok then
      -- LuaJIT keeps a marker of each failed load: a later require would not try again.
      for name, value in pairs(package.loaded) do
        if type(name) == "string" and name:find("^codediff%.") and type(value) ~= "table" then
          package.loaded[name] = nil
        end
      end
      package.loaded[mod[2]] = nil
      loaded, why = nil, require("duet.util").error_line(("cannot load %s"):format(mod[2]), got)
      break
    end
    loaded[mod[1]] = got
  end
  vim.env.VSCODE_DIFF_NO_AUTO_INSTALL = env
  return loaded, why
end

---Load codediff.nvim's modules, once. It never downloads codediff's library: when codediff's
---installer says it is missing or out of date, it fails without loading (`:CodeDiff install`
---gets it; that verdict is kept until refresh()). Another failure is tried again on the next
---call.
---@return boolean ok
---@return string|nil why not
function M.load()
  if mods then
    return true
  end
  local installed, why = M.installed()
  if not installed then
    return false, why
  end
  if library_missing() then
    return false, LIBRARY
  end
  mods, failure = require_modules()
  if not mods then
    return false, failure
  end
  return true
end

---Whether a review could use codediff now, without loading its diff module: it is installed,
---its library is there, and the last load() did not fail.
---@return boolean usable
---@return string|nil why not
function M.usable()
  local installed, why = M.installed()
  if not installed then
    return false, why
  end
  if mods then
    return true
  end
  if library_missing() then
    return false, LIBRARY
  end
  if failure then
    return false, failure
  end
  return true
end

---codediff.nvim's version, nil when it is not installed or has none.
---@return string|nil
function M.version()
  if not M.installed() then
    return nil
  end
  local ok, version = pcall(require, "codediff.version")
  return ok and type(version) == "table" and version.VERSION or nil
end

---The hunks (duet.review.diff) of codediff's changes: each has an `original` and a `modified`
---range `{ start_line, end_line }`, 1-based and end-exclusive; an empty range starts at the
---line before which the other side's lines go, a hunk's start the line after which they go.
---@param changes { original: { start_line: integer, end_line: integer }, modified: { start_line: integer, end_line: integer } }[]
---@return duet.review.Hunk[]
function M.hunks(changes)
  local out = {}
  for _, change in ipairs(changes or {}) do
    local old_count = change.original.end_line - change.original.start_line
    local new_count = change.modified.end_line - change.modified.start_line
    out[#out + 1] = {
      change.original.start_line - (old_count == 0 and 1 or 0),
      old_count,
      change.modified.start_line - (new_count == 0 and 1 or 0),
      new_count,
    }
  end
  return out
end

---A codediff renderer in `opts.win`, split into the old window (left) and the new one (right).
---It throws when codediff.nvim cannot be loaded (see load()): the view calls its factory under
---pcall, and resolve() loads codediff before.
---@param opts duet.review.NativeOpts
---@return duet.review.Codediff
function M.new(opts)
  local ok, why = M.load()
  if not ok then
    error("review: the codediff renderer: " .. why, 0)
  end
  made = made + 1
  local self = native.make(Codediff, opts) --[[@as duet.review.Codediff]]
  self.id = made
  return self
end

-- The window options show() sets, which unshow() puts back.
local WIN_OPTS = { "scrollbind", "cursorbind", "wrap" }

---Set window option `name` of `win` for that window only (as :setlocal), never the global
---value a window split from it would take.
---@param win integer
---@param name string
---@param value boolean
local function set_local(win, name, value)
  vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
end

---Keep the window options of `win` that show() sets, once until unshow() puts them back.
---@private
---@param win integer
function Codediff:save_options(win)
  self.saved = self.saved or {}
  if self.saved[win] then
    return
  end
  local values = {}
  for _, name in ipairs(WIN_OPTS) do
    values[name] = vim.api.nvim_get_option_value(name, { scope = "local", win = win })
  end
  self.saved[win] = values
end

---Define codediff's highlights when they are missing: its plugin/ script defines them, and
---again on :colorscheme, but does not run with --noplugin.
---@param m table<string, any> codediff's modules
local function define_highlights(m)
  if next(vim.api.nvim_get_hl(0, { name = "CodeDiffLineInsert" })) == nil then
    m.highlights.setup()
  end
end

---The hunks of the file shown, from codediff's diff (computed once per open(), in show(): a
---diff that fails throws there, which fails the open()).
---@protected
---@return duet.review.Hunk[]
function Codediff:hunks()
  if not self.new_buf or not vim.api.nvim_buf_is_valid(self.new_buf) then
    return {}
  end
  if not self.cache then
    local opts = (mods and mods.config.options or {}).diff or {}
    local result = assert(mods, "codediff is not loaded").diff.compute_diff(self.old_lines, self.new_lines, {
      max_computation_time_ms = opts.max_computation_time_ms,
      ignore_trim_whitespace = opts.ignore_trim_whitespace,
      compute_moves = opts.compute_moves,
    })
    if type(result) ~= "table" then
      error("codediff computed no diff", 0)
    end
    -- codediff finds no change when one side has no lines (an added or a deleted file): every
    -- line of the other side is one.
    local old_n, new_n = #self.old_lines, #self.new_lines
    if (old_n == 0) ~= (new_n == 0) then
      result = {
        changes = {
          {
            original = { start_line = 1, end_line = old_n + 1 },
            modified = { start_line = 1, end_line = new_n + 1 },
            inner_changes = {},
          },
        },
        moves = {},
        -- The side shown as a whole (see show()).
        whole = old_n == 0 and "modified" or "original",
      }
    end
    self.cache = {
      new = 0,
      diffopt = "",
      hunks = M.hunks(result.changes),
      new_count = #self.new_lines,
      result = result,
    }
  end
  return self.cache.hunks
end

---Move the cursor of window `kind` to the start of the next (`dir` 1) or previous (-1) change
---of its side, `count` times; it stays at the last one.
---@private
---@param kind "old"|"new"
---@param dir 1|-1
---@param count integer
function Codediff:jump(kind, dir, count)
  local win = vim.api.nvim_get_current_win()
  local starts = {}
  for _, hunk in ipairs(self:hunks()) do
    local start = kind == "old" and hunk[1] or hunk[3]
    local len = kind == "old" and hunk[2] or hunk[4]
    starts[#starts + 1] = math.max(len > 0 and start or start + 1, 1)
  end
  local line = vim.api.nvim_win_get_cursor(win)[1]
  for _ = 1, count do
    local target
    for i = dir == 1 and 1 or #starts, dir == 1 and #starts or 1, dir do
      if (dir == 1 and starts[i] > line) or (dir == -1 and starts[i] < line) then
        target = starts[i]
        break
      end
    end
    if not target then
      break
    end
    line = target
  end
  line = math.min(line, vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)))
  vim.api.nvim_win_set_cursor(win, { line, 0 })
end

---Map `]c` and `[c` on `buf`, shown in window `kind`.
---@private
---@param buf integer
---@param kind "old"|"new"
function Codediff:map_jumps(buf, kind)
  for lhs, dir in pairs({ ["]c"] = 1, ["[c"] = -1 }) do
    vim.keymap.set("n", lhs, function()
      self:jump(kind, dir, vim.v.count1)
    end, { buffer = buf, desc = dir == 1 and "duet: next change" or "duet: previous change" })
  end
end

---Put the cursor of `win` on `line`, within its buffer.
---@param win integer
---@param line integer
local function set_cursor(win, line)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(line, count)), 0 })
end

---The lines of the first change, where show() puts the cursors, and whether they are the
---windows' baseline: a change at the top that only adds or removes lines gives the line after
---it on each side, where the fillers above are seen; else the baseline is the first lines.
---@private
---@return integer old_line
---@return integer new_line
---@return boolean anchored
function Codediff:first_change()
  local result = self.cache and self.cache.result
  local first = result and result.changes and result.changes[1]
  if not first then
    return 1, 1, false
  end
  local old_line, new_line = first.original.start_line, first.modified.start_line
  -- The side without lines in the change has a line after it (not an added or a deleted file,
  -- whose change is every line of the other side: there, line 1).
  local old_after = first.original.start_line >= first.original.end_line and first.original.end_line <= #self.old_lines
  local new_after = first.modified.start_line >= first.modified.end_line and first.modified.end_line <= #self.new_lines
  if (old_line == 1 or new_line == 1) and (old_after or new_after) then
    return first.original.end_line, first.modified.end_line, true
  end
  return old_line, new_line, false
end

---Scroll the windows together from their baseline (see first_change()), then put their
---cursors on `old_line` and `new_line`.
---@private
---@param old_line integer
---@param new_line integer
function Codediff:bind(old_line, new_line)
  local base_old, base_new, anchored = self:first_change()
  set_local(self.old_win, "scrollbind", false)
  set_local(self.new_win, "scrollbind", false)
  if anchored then
    set_cursor(self.old_win, base_old)
    set_cursor(self.new_win, base_new)
  else
    -- The windows' baseline is their first lines.
    set_cursor(self.old_win, 1)
    set_cursor(self.new_win, 1)
  end
  set_local(self.old_win, "scrollbind", true)
  set_local(self.new_win, "scrollbind", true)
  if anchored then
    vim.api.nvim_win_call(self.new_win, function()
      vim.cmd("syncbind")
    end)
  end
  set_cursor(self.old_win, old_line)
  set_cursor(self.new_win, new_line)
end

---Draw codediff's highlights and fillers in the windows, scroll them together, and put both
---cursors on the first change (as codediff does: a change at the top that only adds or removes
---lines puts them on the first line after it, where the fillers above are seen). An added or
---a deleted file (with review.collapse_empty_side off: else it is shown alone, see
---duet.review.render.native) has its side highlighted as a whole (codediff's whole-file rendering) and no
---fillers on the empty side.
---@protected
function Codediff:show()
  self:hunks()
  local m = assert(mods, "codediff is not loaded")
  define_highlights(m)
  if not self.augroup then
    -- A :colorscheme clears them; defined again while the review shows a file.
    self.augroup = vim.api.nvim_create_augroup(("duet.review.codediff.%d"):format(self.id), { clear = true })
    vim.api.nvim_create_autocmd("ColorScheme", {
      group = self.augroup,
      callback = function()
        define_highlights(m)
      end,
    })
  end
  local old_buf, new_buf = vim.api.nvim_win_get_buf(self.old_win), vim.api.nvim_win_get_buf(self.new_win)
  local result = assert(self.cache and self.cache.result, "no diff")
  if result.whole then
    -- An added or a deleted file: render_diff() would put every filler above the empty side's
    -- one line, where none is seen.
    m.core.render_whole_file(result.whole == "original" and old_buf or new_buf, result.whole)
  else
    m.core.render_diff(old_buf, new_buf, self.old_lines, self.new_lines, result)
  end
  self:map_jumps(old_buf, "old")
  self:map_jumps(new_buf, "new")
  for _, win in ipairs({ self.old_win, self.new_win }) do
    self:save_options(win)
    set_local(win, "diff", false)
    set_local(win, "cursorbind", false)
    set_local(win, "wrap", false)
  end
  self:fix_signcolumn()
  self:bind(self:first_change())
  for _, win in ipairs({ self.old_win, self.new_win }) do
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zv")
    end)
  end
end

---Stop scrolling `win` with the other window: its 'scrollbind', 'cursorbind', 'wrap' and
---'signcolumn' are what they were before show().
---@protected
---@param win integer
function Codediff:unshow(win)
  self:restore_signcolumn(win)
  local values = self.saved and self.saved[win]
  if not values then
    return
  end
  self.saved[win] = nil
  if vim.api.nvim_win_is_valid(win) then
    for _, name in ipairs(WIN_OPTS) do
      set_local(win, name, values[name])
    end
  end
end

---Leave the windows (duet.review.Native's close()), and stop defining codediff's highlights
---on :colorscheme.
---@return boolean|nil ok
---@return string|nil err
function Codediff:close()
  local ok, err = native.Native.close(self)
  if ok and self.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
    self.augroup = nil
  end
  return ok, err
end

---Scroll the windows together again after a failed open(), from their baseline as show()
---does; the cursors stay where they are.
---@protected
function Codediff:reshow()
  if not vim.api.nvim_win_is_valid(self.old_win) or not vim.api.nvim_win_is_valid(self.new_win) then
    return
  end
  for _, win in ipairs({ self.old_win, self.new_win }) do
    self:save_options(win)
    set_local(win, "wrap", false)
  end
  self:fix_signcolumn()
  self:hunks()
  self:bind(vim.api.nvim_win_get_cursor(self.old_win)[1], vim.api.nvim_win_get_cursor(self.new_win)[1])
end

return M
