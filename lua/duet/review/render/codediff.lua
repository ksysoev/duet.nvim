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

---Why codediff.nvim last failed to load, and its library files then (see libraries()): load()
---tries again only once they change (e.g. after `:CodeDiff install`), not on each review,
---since each try may download the library.
---@type { why: string, libs: string }|nil
local failure

-- The renderers made, for the names of their augroups.
local made = 0

---@class duet.review.Codediff: duet.review.Native
---@field private result? table codediff's diff of the file shown
---@field private augroup? integer its ColorScheme autocmd, while it shows a file
---@field package id integer its number, for the augroup's name
local Codediff = setmetatable({}, { __index = native.Native })
Codediff.__index = Codediff
Codediff.capabilities = { real_buffer = false }

---The file of codediff's diff module on 'runtimepath', nil when it is not there.
---@return string|nil
local function module_file()
  return vim.api.nvim_get_runtime_file(MODULE, false)[1]
end

---The library files (`libvscode_diff*`) in codediff.nvim's directory, one per line.
---@return string
local function libraries()
  local file = module_file()
  if not file then
    return ""
  end
  return vim.fn.glob(vim.fn.fnamemodify(file, ":h:h:h:h") .. "/libvscode_diff*", true)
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

---Load codediff.nvim's modules, once. Loading its diff module may download its library
---(codediff's own installer), unless `$VSCODE_DIFF_NO_AUTO_INSTALL` is set. After a failure
---it gives the same error without trying again, until codediff's library files change.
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
  if failure and failure.libs == libraries() then
    return false, failure.why
  end
  local loaded = {}
  for key, name in pairs({
    diff = "codediff.core.diff",
    core = "codediff.ui.core",
    highlights = "codediff.ui.highlights",
    config = "codediff.config",
  }) do
    local ok, mod = pcall(require, name)
    if not ok then
      -- LuaJIT keeps a marker of the failed load: a later require would not try again.
      package.loaded[name] = nil
      failure = { why = require("duet.util").error_line(("cannot load %s"):format(name), mod), libs = libraries() }
      return false, failure.why
    end
    loaded[key] = mod
  end
  mods = loaded
  failure = nil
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
---It fails when codediff.nvim cannot be loaded (see load()).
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

---Define codediff's highlights when they are missing: its plugin/ script defines them, and
---again on :colorscheme, but does not run with --noplugin.
---@param m table<string, any> codediff's modules
local function define_highlights(m)
  if next(vim.api.nvim_get_hl(0, { name = "CodeDiffLineInsert" })) == nil then
    m.highlights.setup()
  end
end

---The hunks of the file shown, from codediff's diff (computed once per open()).
---@protected
---@return duet.review.Hunk[]
function Codediff:hunks()
  if not self.new_buf then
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
      }
    end
    self.result = result
    self.cache = { new = 0, diffopt = "", hunks = M.hunks(result.changes), new_count = #self.new_lines }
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

---Draw codediff's highlights and fillers in the windows, scroll them together, and put both
---cursors on the first change (as codediff does: a change at the top that only adds or removes
---lines puts them on the first line after it, where the fillers above are seen).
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
  m.core.render_diff(old_buf, new_buf, self.old_lines, self.new_lines, self.result)
  self:map_jumps(old_buf, "old")
  self:map_jumps(new_buf, "new")
  for _, win in ipairs({ self.old_win, self.new_win }) do
    vim.wo[win].diff = false
    vim.wo[win].scrollbind = false
    vim.wo[win].cursorbind = false
    vim.wo[win].wrap = false
  end
  local first = self.result.changes and self.result.changes[1]
  local old_line, new_line, anchored = 1, 1, false
  if first then
    old_line, new_line = first.original.start_line, first.modified.start_line
    -- The side without lines in the change has a line after it (not an added or a deleted
    -- file, whose change is every line of the other side: there, line 1).
    local old_after = first.original.start_line >= first.original.end_line
      and first.original.end_line <= #self.old_lines
    local new_after = first.modified.start_line >= first.modified.end_line
      and first.modified.end_line <= #self.new_lines
    if (old_line == 1 or new_line == 1) and (old_after or new_after) then
      old_line, new_line, anchored = first.original.end_line, first.modified.end_line, true
    end
  end
  local cursors = { [self.old_win] = old_line, [self.new_win] = new_line }
  local function set(win, line)
    local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
    vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(line, count)), 0 })
  end
  if not anchored then
    -- The windows' baseline is their first lines.
    set(self.old_win, 1)
    set(self.new_win, 1)
  else
    set(self.old_win, old_line)
    set(self.new_win, new_line)
  end
  vim.wo[self.old_win].scrollbind = true
  vim.wo[self.new_win].scrollbind = true
  if anchored then
    vim.api.nvim_win_call(self.new_win, function()
      vim.cmd("syncbind")
    end)
  end
  for win, line in pairs(cursors) do
    set(win, line)
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zv")
    end)
  end
end

---Stop scrolling `win` with the other window; its 'wrap' is the global value again.
---@protected
---@param win integer
function Codediff:unshow(win)
  if vim.api.nvim_win_is_valid(win) then
    vim.wo[win].scrollbind = false
    vim.wo[win].wrap = vim.go.wrap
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

---Scroll the windows together again, after a failed open().
---@protected
function Codediff:reshow()
  for _, win in ipairs({ self.old_win, self.new_win }) do
    if vim.api.nvim_win_is_valid(win) then
      vim.wo[win].wrap = false
      vim.wo[win].scrollbind = true
    end
  end
end

return M
