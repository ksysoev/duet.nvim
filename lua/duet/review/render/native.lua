---@brief The native renderer of the review view (|duet.Renderer|): two windows side by side in
--- Neovim's diff mode, the old version on the left and the new one on the right. Each side is
--- a read-only scratch buffer named `duet://review/<rev>/<path>`, with the filetype of its
--- path; the new side of a worktree file may be the file's own buffer instead, which you can
--- edit. Where the cursor is in the review comes from the hunks of |vim.diff()|
--- (duet.review.diff), not from the highlighting. A context file (duet.review.File's `context`:
--- unchanged, listed for an explanation's context step) is shown in one pane: the old window is
--- closed, the new one shows its lines read-only, every line on the new side (`"+"`). An
--- added file is shown so too (the file's own buffer for a worktree file), every line with
--- |hl-DuetReviewFileAdded|, and a deleted file in the old window alone, every line on the
--- old side (`"-"`) with |hl-DuetReviewFileDeleted|.
--- The next file of the diff opens the other window again. An owner's page (an explanation's
--- overview or text step, Native:page()) is shown so too, in the new window, but it is no file:
--- no coloring, no diff, no location, and its winbar is the page's name.
--- Each diff window that shows a file gets a 'winbar' that names it and its side,
--- `<path> · <label>` (see M.winbar()): the old path of a renamed file in the old window, the
--- word `context` for a context file. The window's own 'winbar' comes back once the file leaves.
--- While the diff windows show a file, an `auto` 'signcolumn' is fixed at its widest so both sides
--- keep their width, and put back after. A window split from a diff window into another tab, where
--- it would diff alone, gets 'diff' off, also when it is moved there later.

local diff = require("duet.review.diff")

local M = {}

-- The renderers made, for the names of their autocmd groups.
local made = 0

-- The renderers made, for the names of their namespaces of the one-pane coloring.
local colored = 0

-- The priority of the one-pane coloring: under the explanation's range (200) and the
-- annotations' marks, over nothing of the diff's (no diff mode in one pane).
local COLOR_PRIORITY = 50

-- The highlight of every line of a file shown alone, by its kind.
local COLOR = { added = "DuetReviewFileAdded", deleted = "DuetReviewFileDeleted" }

-- The live renderers: each from its show() (a diff shown) to its close(), whatever review it
-- belongs to. Their diff windows are no diff a split of another review joins (see
-- Native:review_window()). Weak, so a renderer dropped without close() goes too.
---@type table<duet.review.Native, true>
local live = setmetatable({}, { __mode = "k" })

---How a file is shown in one pane (see M.alone()): the side of its lines (`"+"`: the new
---window, `"-"`: the old one) and why; `"page"` for an owner's page (Native:page()), in the new
---window, which is no file.
---@class duet.review.Alone
---@field side "+"|"-"
---@field kind "context"|"added"|"deleted"|"page"

---Whether `file` is shown in one pane, and how: a context file (its new side), an added file
---(status `A`) on its new side and a deleted one (`D`) on its old side; nil for two panes.
---@param file duet.review.File
---@return duet.review.Alone|nil
function M.alone(file)
  if file.context == true then
    return { side = "+", kind = "context" }
  end
  if file.status == "A" then
    return { side = "+", kind = "added" }
  end
  if file.status == "D" then
    return { side = "-", kind = "deleted" }
  end
  return nil
end

---What a renderer's factory is given (|duet.RendererFactory|). A factory may lay out the
---windows it needs from `win`, e.g. split it.
---@class duet.review.NativeOpts
---@field win integer the window to take over: it becomes the old side, and the new side is split right of it
---@field on_buffer? fun(buf: integer, real: boolean) called for each buffer shown, e.g. to map keys
---@field on_release? fun(buf: integer) called when a real buffer leaves the review

---@class duet.review.OpenCtx
---@field old_label string names the old side's buffer, e.g. a short commit hash
---@field new_label string names the new side's buffer: a short hash, `index` or `worktree`
---@field real_path? string show this file's own buffer on the new side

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
---@field protected shown_path? string the path of the file shown (see alone_side())
---@field protected alone? duet.review.Alone the file is shown in one pane: the new window (`"+"`) or the old one (`"-"`)
---@field private color_group? integer the autocmds that draw the coloring again after a reload (see color())
---@field private color_ns integer the namespace of the one-pane coloring (see color())
---@field private color_mark? { buf: integer, id: integer } the coloring of the file shown alone
---@field private signcolumn? table<integer, { own: string, fixed?: string }> each diff window's own 'signcolumn' and the value fix_signcolumn() gave it (nil: none now, `number` with line numbers), while it may replace it
---@field private entered? integer the window entered last, while watch_signcolumn() runs (see its WinNew)
---@field private signcolumn_group? integer the autocmds that keep the fixed value in the diff windows (see watch_signcolumn())
---@field private splits? table<integer, true> the windows seen diffing in the review's tab but the renderer's two, wherever they are now (see check_moved_splits())
---@field private winbar_own? table<integer, string> each diff window's own 'winbar' (its local value), while set_winbar() has replaced it
---@field private bars table<integer, string> the 'winbar' set_winbar() gave each window of the file shown
---@field private winbar_group? integer the autocmds that keep the review's 'winbar' in the diff windows (see watch_winbar())
local Native = {}
Native.__index = Native

---The side a file is shown alone on, if it is: the file shown, as it is shown; another one as
---it would be (see M.alone()). Annotations of the other side cannot be
---shown with it (see duet.Renderer's alone_side).
---@param file duet.review.File
---@return "+"|"-"|nil
function Native:alone_side(file)
  if self.shown_path ~= nil and self.shown_path == file.path then
    return self.alone and self.alone.side or nil
  end
  local alone = M.alone(file)
  return alone and alone.side or nil
end

---The fixed sign column a window's 'signcolumn' value `value` allows at most, for a diff window:
---`auto` gives `yes:1`, `auto:N` `yes:N` and `auto:N-M` `yes:M`, and `number` `yes:1` in a
---window without line numbers (`numbers` false), where it shows signs as `auto` does. Nil for
---an explicit value (`yes`, `yes:N`, `no`, `number` with line numbers), which already gives both
---sides the same width.
---@param value string
---@param numbers boolean the window shows line numbers ('number' or 'relativenumber')
---@return string|nil
function M.fixed_signcolumn(value, numbers)
  if value == "auto" or (value == "number" and not numbers) then
    return "yes:1"
  end
  local most = value:match("^auto:(%d)$") or value:match("^auto:%d%-(%d)$")
  return most and ("yes:" .. most) or nil
end

---Escape `text` for a 'statusline' expression: `%` doubled.
---@param text string
---@return string
local function escape(text)
  return (text:gsub("%%", "%%%%"))
end

---The 'winbar' of a diff window that shows `path` on the side `label` names (a short hash,
---`index`, `worktree`, or `context` for a context file): `<path> · <label>`, the file name (the
---last segment) in |hl-DuetReviewWinbarName| and the rest in |hl-DuetReviewWinbarPath|. A path
---too long for the window is cut at its start (`%<`), so the name and the label stay.
---@param path string
---@param label string
---@return string
function M.winbar(path, label)
  local dir, base = path:match("^(.*/)([^/]*)$")
  if not dir then
    dir, base = "", path
  end
  return ("%%#DuetReviewWinbarPath#%%<%s%%#DuetReviewWinbarName#%s%%#DuetReviewWinbarPath# · %s%%*"):format(
    escape(dir),
    escape(base),
    escape(label)
  )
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
local function own_buffer(path)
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

---A native renderer in `opts.win`, split into the old window (left) and the new one (right),
---both showing what `opts.win` shows until a file is opened.
---@param opts duet.review.NativeOpts
---@return duet.review.Native
function M.new(opts)
  local old_win = opts.win
  local new_win = vim.api.nvim_open_win(vim.api.nvim_win_get_buf(old_win), false, { split = "right", win = old_win })
  colored = colored + 1
  return setmetatable({
    opts = opts,
    color_ns = vim.api.nvim_create_namespace(("duet.review.file.%d"):format(colored)),
    tab = vim.api.nvim_win_get_tabpage(old_win),
    old_win = old_win,
    new_win = new_win,
    old_lines = {},
    new_lines = {},
    bars = {},
  }, Native)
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
---fixed_signcolumn()). A `number` value is kept track of with line numbers too, as 'number' and
---'relativenumber' may change while the file is shown (see watch_signcolumn()). Called by show()
---and reshow().
---@protected
function Native:fix_signcolumn()
  self.signcolumn = self.signcolumn or {}
  self:watch_signcolumn()
  for _, win in ipairs({ self.old_win, self.new_win }) do
    if vim.api.nvim_win_is_valid(win) and not self.signcolumn[win] then
      local own = vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win })
      if M.fixed_signcolumn(own, false) then
        local fixed = M.fixed_signcolumn(own, require("duet.util").has_numbers(win))
        self.signcolumn[win] = { own = own, fixed = fixed }
        if fixed then
          vim.api.nvim_set_option_value("signcolumn", fixed, { scope = "local", win = win })
        end
      end
    end
  end
end

---Keep the fixed 'signcolumn' in the diff windows: Neovim keeps a buffer's window options when
---it leaves a window, and gives them to a window that shows it later. So a diff window closed
---with the fixed value (`:tabclose`, `q`, `:q`) gets its own value back first (WinClosed comes
---before the window is freed), and another window that shows the file's own buffer while the
---review does, and takes the fixed value from it, or a window split from a diff window, gets
---the diff window's own value. A diff window whose own value is `number` follows its line
---numbers: `yes:1` without them, `number` with them. A window split from a diff window into
---another tab gets 'diff' off too (see split_off_diff()), and so does one moved there later once
---a tab is entered (see check_moved_splits()).
---@private
function Native:watch_signcolumn()
  if self.signcolumn_group then
    return
  end
  made = made + 1
  local group = vim.api.nvim_create_augroup(("duet.review.signcolumn.%d"):format(made), { clear = true })
  self.signcolumn_group = group
  self.entered = vim.api.nvim_get_current_win()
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
      local entry = self.signcolumn and self.signcolumn[self.new_win]
      if not entry or not entry.fixed or not self.real or ev.buf ~= self.new_buf then
        return
      end
      if win == self.new_win or win == self.old_win then
        return
      end
      local value = vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win })
      if value == entry.fixed then
        vim.api.nvim_set_option_value("signcolumn", entry.own, { scope = "local", win = win })
      end
    end,
  })
  -- A window split from a diff window (`:split`, `:tab split`, nvim_open_win() with `win`)
  -- copies its options: the fixed value would stay on it, in another tab after the review too.
  -- At WinNew it is current and shows the buffer of the window split: the window entered last
  -- when that one shows it (a split of the current window; its WinEnter comes later), a diff
  -- window or another with the same value, else the diff window that does (nvim_open_win()
  -- with `win` enters neither). The value is checked too, so a diff window's own explicit
  -- value stays.
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      self.entered = vim.api.nvim_get_current_win()
    end,
  })
  vim.api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if win == self.new_win or win == self.old_win then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      local value = vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win })
      local from = self.entered
      local split = from and vim.api.nvim_win_is_valid(from) and vim.api.nvim_win_get_buf(from) == buf
      if
        split
        and from ~= self.new_win
        and from ~= self.old_win
        and vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = from }) == value
      then
        return
      end
      if not split or (from ~= self.new_win and from ~= self.old_win) then
        from = nil
        for _, diff_win in ipairs({ self.old_win, self.new_win }) do
          if self:valid(diff_win) and vim.api.nvim_win_get_buf(diff_win) == buf then
            from = diff_win
          end
        end
      end
      if not from or (from ~= self.new_win and from ~= self.old_win) then
        return
      end
      local entry = self.signcolumn and self.signcolumn[from]
      if not entry or not entry.fixed then
        return
      end
      if value == entry.fixed then
        vim.api.nvim_set_option_value("signcolumn", entry.own, { scope = "local", win = win })
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function()
      self:split_off_diff(vim.api.nvim_get_current_win())
    end,
  })
  -- A split moved into another tab with nvim_win_set_config() fires no event: checked once
  -- a tab is entered, any tab (see check_moved_splits()).
  vim.api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      self:check_moved_splits()
    end,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "number", "relativenumber" },
    callback = function()
      self:follow_numbers()
    end,
  })
end

---Whether the renderer still holds `win`'s 'signcolumn': the window has the value it was left
---with (the fixed one, else its own). A value the user set meanwhile is theirs: the entry goes,
---and the window is left alone; so does the entry of a window closed.
---@private
---@param win integer
---@return boolean
function Native:holds_signcolumn(win)
  local entry = self.signcolumn and self.signcolumn[win]
  if not entry then
    return false
  end
  if
    not vim.api.nvim_win_is_valid(win)
    or vim.api.nvim_get_option_value("signcolumn", { scope = "local", win = win }) ~= (entry.fixed or entry.own)
  then
    self.signcolumn[win] = nil
    return false
  end
  return true
end

---Give each diff window whose own 'signcolumn' is `number` the value its line numbers allow
---now (see fixed_signcolumn()): `yes:1` without them, `number` with them; not a window whose
---value the user set meanwhile (see holds_signcolumn()). On an OptionSet of 'number' or
---'relativenumber', which any window's command may set: each window is read.
---@private
function Native:follow_numbers()
  for _, win in ipairs({ self.old_win, self.new_win }) do
    local entry = self.signcolumn and self.signcolumn[win]
    if entry and entry.own == "number" and self:holds_signcolumn(win) then
      local want = M.fixed_signcolumn(entry.own, require("duet.util").has_numbers(win))
      if want ~= entry.fixed then
        entry.fixed = want
        vim.api.nvim_set_option_value("signcolumn", want or entry.own, { scope = "local", win = win })
      end
    end
  end
end

---Whether `win` diffs and no other window of its tab does: a lone diff window, with the fold
---column, `nowrap` and the folds of diff mode, as Neovim's diff is per tab.
---@param win integer
---@return boolean
local function diffs_alone(win)
  if not vim.wo[win].diff then
    return false
  end
  for _, other in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
    if other ~= win and vim.wo[other].diff then
      return false
    end
  end
  return true
end

---Turn 'diff' off in `win`, a new window in another tab that diffs alone there, when it was
---split from a window of the review's tab that diffs (`:tab split`, also run with
---nvim_win_call()): Neovim's diff is per tab, so it would be a lone diff window, with the fold
---column, `nowrap` and the folds of diff mode. `diffoff` puts back the fold and wrap values from
---before. A window that joins a diff of its tab (a split of the user's own diff) is left alone.
---The window split from is the window entered last when that one shows the same buffer (a
---window outside the review's tab: the user's, left alone), else, split without entering it, any
---window of the review's tab that diffs the buffer. A new window that diffs in the review's
---tab, or split from a split moved out of it (one of check_moved_splits()'s, in its tab, of its
---buffer), is noted for check_moved_splits(). Called on WinNew.
---@private
---@param win integer
function Native:split_off_diff(win)
  if win == self.new_win or win == self.old_win then
    return
  end
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return
  end
  if vim.api.nvim_win_get_tabpage(win) == self.tab then
    -- A split of a diff window there: it may be moved into another tab later.
    if vim.wo[win].diff then
      self.splits = self.splits or {}
      self.splits[win] = true
    end
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  -- A split of a split moved out of the review's tab, which still diffs there: one of the group
  -- check_moved_splits() turns off, not a diff of the user's.
  if vim.wo[win].diff then
    for _, other in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
      if other ~= win and self.splits and self.splits[other] and vim.api.nvim_win_get_buf(other) == buf then
        self.splits[win] = true
        return
      end
    end
  end
  if not diffs_alone(win) then
    return
  end
  local from = self.entered
  local entered = from ~= nil and vim.api.nvim_win_is_valid(from) and vim.api.nvim_win_get_buf(from) == buf
  local sources = entered and { from } or vim.api.nvim_tabpage_list_wins(self.tab)
  for _, source in ipairs(sources) do
    if self:valid(source) and vim.api.nvim_win_get_buf(source) == buf and vim.wo[source].diff then
      win_cmd(win, "diffoff")
      return
    end
  end
end

---Turn 'diff' off in every window of the review's tab that diffs but the renderer's two: a
---split of a diff window there is a diff view of the file while it is shown, and would add a
---third buffer to the next file's diff. The window stays, with the file it shows. Called by
---place() and close() when the file leaves.
---@private
function Native:diffoff_splits()
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(self.tab)) do
    if win ~= self.old_win and win ~= self.new_win and vim.wo[win].diff then
      win_cmd(win, "diffoff")
    end
  end
end

---Note every window of the review's tab that diffs but the renderer's two (see
---check_moved_splits()): a window split there before the check is known to it, though made
---without a WinNew it saw.
---@private
function Native:track_splits()
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(self.tab)) do
    if win ~= self.old_win and win ~= self.new_win and vim.wo[win].diff then
      self.splits = self.splits or {}
      self.splits[win] = true
    end
  end
end

---Turn 'diff' off in each window track_splits() and split_off_diff() noted that has since been
---moved into another tab (nvim_win_set_config() with `win` in another tab, which fires no
---event) and diffs there with no window but other such splits and the windows of live
---renderers (another review's tab, #542: see review_window()): the review's splits moved
---together do not make a diff of their own (one buffer against itself), and another review's
---diff is not one the split joins; `diffoff` puts back the fold and wrap values from before.
---One that joins a diff of its tab (a window of no review's) is left alone, and checked again
---while the review is open; one in the review's tab is diffoff_splits()'s. A window closed, or no longer diffing, is forgotten. Called by place(),
---close() and on TabEnter (any tab entered).
---@private
function Native:check_moved_splits()
  local splits = self.splits or {}
  local off = {}
  for win in pairs(splits) do
    if not vim.api.nvim_win_is_valid(win) or not vim.wo[win].diff then
      splits[win] = nil
    else
      local tab = vim.api.nvim_win_get_tabpage(win)
      local joins = false
      for _, other in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
        if not splits[other] and vim.wo[other].diff and not self:review_window(other) then
          joins = true
        end
      end
      if tab ~= self.tab and not joins then
        off[#off + 1] = win
      end
    end
  end
  for _, win in ipairs(off) do
    win_cmd(win, "diffoff")
    splits[win] = nil
  end
end

---Whether `win` is a window of a live renderer (see `live`), of this review or another one: one
---of its two diff windows, or a split of them it noted (see check_moved_splits()), such as
---another review's split of its own diff in its tab.
---@private
---@param win integer
---@return boolean
function Native:review_window(win)
  for renderer in pairs(live) do
    if win == renderer.old_win or win == renderer.new_win or (renderer.splits and renderer.splits[win]) then
      return true
    end
  end
  return false
end

---Stop watch_signcolumn()'s autocmds (on close()).
---@private
function Native:unwatch_signcolumn()
  if self.signcolumn_group then
    pcall(vim.api.nvim_del_augroup_by_id, self.signcolumn_group)
    self.signcolumn_group = nil
  end
  self.entered = nil
end

---Give `win` its own 'signcolumn' again, if fix_signcolumn() replaced it and the user has not
---set it since (see holds_signcolumn()). Called by unshow(), when the file leaves the window.
---@protected
---@param win integer
function Native:restore_signcolumn(win)
  if not self:holds_signcolumn(win) then
    return
  end
  local entry = self.signcolumn[win]
  self.signcolumn[win] = nil
  vim.api.nvim_set_option_value("signcolumn", entry.own, { scope = "local", win = win })
end

---Give `win` the 'winbar' `text` (see M.winbar()), in that window only (its local value); its
---own value is kept until restore_winbar(). Called once the window shows the file's buffer: a
---buffer that enters a window brings the window options it had there.
---@private
---@param win integer
---@param text string
function Native:set_winbar(win, text)
  if not self:valid(win) then
    return
  end
  self.winbar_own = self.winbar_own or {}
  self:watch_winbar()
  if self.winbar_own[win] == nil then
    self.winbar_own[win] = vim.api.nvim_get_option_value("winbar", { scope = "local", win = win })
  end
  vim.api.nvim_set_option_value("winbar", text, { scope = "local", win = win })
  self.bars[win] = text
end

---Name the file shown in the winbar of each window it is shown in (see M.winbar()): the old
---path (a renamed file's) and the old label in the old window, the path and the new label in
---the new one; a context file shown alone reads `context`.
---@private
---@param file duet.review.File
---@param ctx duet.review.OpenCtx
---@param alone? duet.review.Alone
function Native:show_winbars(file, ctx, alone)
  -- Each time a file is shown. A :colorscheme keeps them: default links survive its :hi clear.
  vim.api.nvim_set_hl(0, "DuetReviewWinbarName", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "DuetReviewWinbarPath", { link = "Comment", default = true })
  self.bars = {}
  local old_bar = M.winbar(file.old_path or file.path, ctx.old_label)
  local new_bar = M.winbar(file.path, alone and alone.kind == "context" and "context" or ctx.new_label)
  if not alone or alone.side == "-" then
    self:set_winbar(self.old_win, old_bar)
  end
  if not alone or alone.side == "+" then
    self:set_winbar(self.new_win, new_bar)
  end
end

---Keep the review's 'winbar' in the diff windows (see watch_signcolumn(), the same reasons): a
---diff window closed gets its own value back first, and another window that shows the file's
---own buffer while the review does, and takes the review's winbar from it, or a window split
---from a diff window, gets the diff window's own value.
---@private
function Native:watch_winbar()
  if self.winbar_group then
    return
  end
  made = made + 1
  local group = vim.api.nvim_create_augroup(("duet.review.winbar.%d"):format(made), { clear = true })
  self.winbar_group = group
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if win then
        self:restore_winbar(win)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      local win = vim.api.nvim_get_current_win()
      local own = self.winbar_own and self.winbar_own[self.new_win]
      local bar = self.bars[self.new_win]
      if own == nil or not bar or not self.real or ev.buf ~= self.new_buf then
        return
      end
      if win == self.new_win or win == self.old_win then
        return
      end
      if vim.api.nvim_get_option_value("winbar", { scope = "local", win = win }) == bar then
        vim.api.nvim_set_option_value("winbar", own, { scope = "local", win = win })
      end
    end,
  })
  -- A window split from a diff window (`:split`, `:tab split`) copies its options: the review's
  -- winbar would stay on it, in another tab after the review too.
  vim.api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if win == self.new_win or win == self.old_win then
        return
      end
      local value = vim.api.nvim_get_option_value("winbar", { scope = "local", win = win })
      for from, bar in pairs(self.bars) do
        local own = self.winbar_own and self.winbar_own[from]
        if own ~= nil and value == bar then
          vim.api.nvim_set_option_value("winbar", own, { scope = "local", win = win })
          return
        end
      end
    end,
  })
end

---Stop watch_winbar()'s autocmds (on close()).
---@private
function Native:unwatch_winbar()
  if self.winbar_group then
    pcall(vim.api.nvim_del_augroup_by_id, self.winbar_group)
    self.winbar_group = nil
  end
end

---Give `win` its own 'winbar' again, if set_winbar() replaced it. Called by unshow(), when the
---file leaves the window, before its buffer does.
---@private
---@param win integer
function Native:restore_winbar(win)
  local own = self.winbar_own and self.winbar_own[win]
  if own == nil then
    return
  end
  self.winbar_own[win] = nil
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_option_value("winbar", own, { scope = "local", win = win })
  end
end

---Put the windows in diff mode, and both cursors on the first change. Called by open() once
---the windows show the file's buffers; an error fails the open.
---@protected
function Native:show()
  live[self] = true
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
---its own 'signcolumn' and 'winbar' again.
---@protected
---@param win integer
function Native:unshow(win)
  win_cmd(win, "diffoff")
  self:restore_signcolumn(win)
  self:restore_winbar(win)
end

---Show the diff of the buffers shown before again, after a failed open().
---@protected
function Native:reshow()
  live[self] = true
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

---Open the diff windows the user closed again (e.g. with `:q`), or the one a file shown alone
---closed, next to the one left, or right of the tab's last window when both are gone. They show
---an empty buffer. With `keep` (for a file shown alone), that window is enough.
---@protected
---@param keep? "old"|"new"
---@return boolean|nil ok
---@return string|nil err
function Native:ensure_windows(keep)
  local old_ok, new_ok = self:valid(self.old_win), self:valid(self.new_win)
  local need_old = not old_ok and keep ~= "new"
  local need_new = not new_ok and keep ~= "old"
  if not need_old and not need_new then
    return true
  end
  if not vim.api.nvim_tabpage_is_valid(self.tab) then
    return nil, "review: the review's tab is gone"
  end
  local ok, err = pcall(function()
    -- The tab's last window, not a float: a split cannot be made from one.
    local function last()
      local util = require("duet.util")
      local wins = vim.tbl_filter(function(win)
        return not util.is_float(win)
      end, vim.api.nvim_tabpage_list_wins(self.tab))
      return wins[#wins]
    end
    if need_old then
      if new_ok then
        self.old_win = vim.api.nvim_open_win(placeholder(), false, { split = "left", win = self.new_win })
      else
        self.old_win = vim.api.nvim_open_win(placeholder(), false, { split = "right", win = last() })
      end
    end
    if need_new then
      local left = self:valid(self.old_win) and self.old_win or last()
      self.new_win = vim.api.nvim_open_win(placeholder(), false, { split = "right", win = left })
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

---The window of a file shown alone (see M.alone()): the old one for its `"-"` side, else the
---new one.
---@private
---@param alone duet.review.Alone
---@return integer
function Native:pane(alone)
  return alone.side == "-" and self.old_win or self.new_win
end

---Show a file alone in its window (see pane()): the cursor on its first line, no diff.
---@protected
function Native:show_alone()
  vim.api.nvim_win_set_cursor(self:pane(assert(self.alone, "no file shown alone")), { 1, 0 })
end

---Close the window a file shown alone does not use (ensure_windows() opens it again for a file
---of the diff). The cursor in it goes to the file's window, not to the one Neovim picks.
---@private
---@param alone duet.review.Alone
function Native:close_other(alone)
  local other = alone.side == "-" and self.new_win or self.old_win
  if not self:valid(other) then
    return
  end
  if vim.api.nvim_get_current_win() == other then
    vim.api.nvim_set_current_win(self:pane(alone))
  end
  vim.api.nvim_win_close(other, true)
end

---Remove the coloring of the file shown alone, if any.
---@private
function Native:uncolor()
  local mark = self.color_mark
  self.color_mark = nil
  if self.color_group then
    pcall(vim.api.nvim_clear_autocmds, { group = self.color_group })
  end
  if mark and vim.api.nvim_buf_is_valid(mark.buf) then
    pcall(vim.api.nvim_buf_del_extmark, mark.buf, self.color_ns, mark.id)
  end
end

---Color every line of an added or a deleted file shown alone (|hl-DuetReviewFileAdded|,
---|hl-DuetReviewFileDeleted|), in its window only: one mark from the first line to the end, which
---grows with the lines typed into it (the file's own buffer), at the start too. A context file
---has none. The coloring of the file shown before is removed.
---@private
function Native:color()
  self:uncolor()
  local alone = self.alone
  local group = alone and COLOR[alone.kind]
  if not alone or not group then
    return
  end
  -- Again each time: a :colorscheme clears them.
  vim.api.nvim_set_hl(0, "DuetReviewFileAdded", { link = "DiffAdd", default = true })
  vim.api.nvim_set_hl(0, "DuetReviewFileDeleted", { link = "DiffDelete", default = true })
  local win = self:pane(alone)
  local buf = vim.api.nvim_win_get_buf(win)
  local id = vim.api.nvim_buf_set_extmark(buf, self.color_ns, 0, 0, {
    end_row = vim.api.nvim_buf_line_count(buf),
    end_col = 0,
    hl_group = group,
    hl_eol = true,
    priority = COLOR_PRIORITY,
    right_gravity = false,
    end_right_gravity = true,
  })
  self.color_mark = { buf = buf, id = id }
  -- A reload from disk (the agent changed the file: :checktime, autoread, :e!) replaces its
  -- lines, and the mark keeps its old rows: drawn again over the lines read.
  self.color_group = self.color_group
    or vim.api.nvim_create_augroup(("duet.review.file.%d"):format(self.color_ns), { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "FileChangedShellPost" }, {
    group = self.color_group,
    buffer = buf,
    callback = function()
      vim.schedule(function()
        local mark = self.color_mark
        if mark and mark.buf == buf and vim.api.nvim_buf_is_valid(buf) then
          self:color()
        end
      end)
    end,
  })
  -- In the review's window only, not in other windows of the file's own buffer.
  -- nvim__ns_set is experimental (Neovim 0.11): without it the coloring shows in every window.
  if vim.api.nvim__ns_set then
    local ok, err = pcall(vim.api.nvim__ns_set, self.color_ns, { wins = { win } })
    if not ok then
      require("duet.log").debug("review: the file's coloring in every window: %s", err)
    end
  end
end

---Show `file`: `old_lines` on the left, and on the right `new_lines`, or the buffer of
---`ctx.real_path`, in diff mode; the cursors of both windows go to the first change. A file shown
---alone (see M.alone()) has one window, the
---other is closed: a context file shows `new_lines` read-only in the new window (`old_lines`
---and `ctx.real_path` are not read), an added file `new_lines` or the buffer of
---`ctx.real_path` in the new window, a deleted file `old_lines` in the old window; an added or
---a deleted file's lines are colored (see color()). When a step fails (e.g. leaving a modified
---real buffer with 'nohidden', E37, or an autocommand), the windows show what they showed
---before.
---@param file duet.review.File
---@param old_lines string[]
---@param new_lines string[]
---@param ctx duet.review.OpenCtx
---@return boolean|nil ok
---@return string|nil err
function Native:open(file, old_lines, new_lines, ctx)
  local alone = M.alone(file)
  local side = alone and alone.side
  local win_ok, win_err = self:ensure_windows(side == "+" and "new" or side == "-" and "old" or nil)
  if not win_ok then
    return nil, win_err
  end
  local new_buf, real = nil, false
  if side ~= "-" and file.context ~= true and ctx.real_path then
    local err
    new_buf, err = own_buffer(ctx.real_path)
    if not new_buf then
      return nil, err
    end
    real = true
    old_lines = as_read_by(new_buf, old_lines)
  end
  local old_buf = side ~= "+" and scratch(file.old_path or file.path, old_lines) or nil
  if side ~= "-" then
    new_buf = new_buf or scratch(file.path, new_lines)
  end
  return self:place(file, ctx, alone, { old = old_buf, new = new_buf, real = real }, old_lines, new_lines)
end

---The rest of open(): show `bufs` (the old and the new side's buffers, `real` when the new one
---is the file's own) in the windows, or put back what they showed when a step fails.
---@private
---@param file duet.review.File
---@param ctx duet.review.OpenCtx
---@param alone? duet.review.Alone
---@param bufs { old?: integer, new?: integer, real: boolean }
---@param old_lines string[]
---@param new_lines string[]
---@return boolean|nil ok
---@return string|nil err
function Native:place(file, ctx, alone, bufs, old_lines, new_lines)
  local old_buf, new_buf, real = bufs.old, bufs.new, bufs.real

  local prev = {
    old_buf = self.old_buf,
    new_buf = self.new_buf,
    real = self.real,
    old_lines = self.old_lines,
    new_lines = self.new_lines,
    cache = self.cache,
    alone = self.alone,
    bars = self.bars,
  }
  -- The windows shown now: one of them is closed while a file is shown alone.
  local wins = {}
  for _, win in ipairs({ self.new_win, self.old_win }) do
    if self:valid(win) then
      wins[#wins + 1] = win
    end
  end
  local shown = {} ---@type table<integer, integer>
  for _, win in ipairs(wins) do
    shown[win] = vim.api.nvim_win_get_buf(win)
  end
  local held = hold(wins)
  for _, win in ipairs(wins) do
    self:unshow(win)
  end
  self:track_splits()
  -- A split of a diff window leaves the diff with its file (a failed open does not put it back);
  -- the same file shown again as a diff (`R`) keeps it.
  if file.path ~= self.shown_path or alone then
    self:diffoff_splits()
  end
  self:check_moved_splits()
  local ok, err = pcall(function()
    -- The new side first: leaving a modified real buffer fails with 'nohidden' (E37).
    if new_buf then
      vim.api.nvim_win_set_buf(self.new_win, new_buf)
    elseif self:valid(self.new_win) then
      -- Deleted here when it cannot be shown (E37): never shown, 'bufhidden' would not wipe it.
      local empty = placeholder()
      local set_ok, set_err = pcall(vim.api.nvim_win_set_buf, self.new_win, empty)
      if not set_ok then
        pcall(vim.api.nvim_buf_delete, empty, { force = true })
        error(set_err, 0)
      end
    end
    if old_buf then
      vim.api.nvim_win_set_buf(self.old_win, old_buf)
    end
    self.new_buf, self.real, self.alone = new_buf, real, alone
    self.old_lines, self.new_lines, self.cache =
      old_buf and old_lines or {}, new_buf and not real and new_lines or {}, nil
    if alone then
      self:show_alone()
      -- One pane: the other window goes.
      self:close_other(alone)
    else
      self:show()
    end
    self:show_winbars(file, ctx, alone)
  end)
  if not ok then
    self.new_buf, self.real, self.alone = prev.new_buf, prev.real, prev.alone
    self.old_lines, self.new_lines, self.cache = prev.old_lines, prev.new_lines, prev.cache
    for _, win in ipairs(wins) do
      pcall(self.unshow, self, win)
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(shown[win]) then
        pcall(vim.api.nvim_win_set_buf, win, shown[win])
      end
    end
    if prev.alone then
      -- The file shown alone before still is: the window opened again for this one goes.
      pcall(self.close_other, self, prev.alone)
    end
    for _, buf in ipairs({ old_buf or false, not real and new_buf or false }) do
      if buf and vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    release(held)
    if prev.new_buf and not prev.alone then
      pcall(self.reshow, self)
    end
    -- The winbars of the file still shown.
    self.bars = {}
    for win, bar in pairs(prev.bars) do
      pcall(self.set_winbar, self, win, bar)
    end
    return nil, require("duet.util").error_line(("review: cannot show %s"):format(file.path), err)
  end
  if real then
    vim.bo[new_buf].buflisted = true
  end
  self.old_buf, self.shown_path = old_buf, file.path
  self:color()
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
  if new_buf and not real then
    name(new_buf, ctx.new_label, file.path)
  end
  if self.opts.on_buffer then
    if old_buf then
      self.opts.on_buffer(old_buf, false)
    end
    if new_buf then
      self.opts.on_buffer(new_buf, real)
    end
  end
  return true
end

---Show `buf`, a page of the view's owner (an explanation's overview or text step: not a file of
---the review, nor a buffer of the renderer's), alone in the new window as an added file is, but
---with no coloring: the old window is closed, the window has no diff mode, scrollbind,
---cursorbind, folds or wrap (in that buffer only), and its winbar is `bar` in place of a file's
---path. The file shown before goes (its buffers dropped as open() drops them); no file is shown
---until open(). The page's buffer is never wiped or given to `on_buffer`: it stays its owner's,
---also after close(). When a step fails, the windows show what they showed before.
---@param buf integer
---@param bar string
---@return boolean|nil ok
---@return string|nil err
function Native:page(buf, bar)
  local win_ok, win_err = self:ensure_windows("new")
  if not win_ok then
    return nil, win_err
  end
  local prev =
    { old_buf = self.old_buf, new_buf = self.new_buf, real = self.real, alone = self.alone, bars = self.bars }
  local wins = {}
  for _, win in ipairs({ self.new_win, self.old_win }) do
    if self:valid(win) then
      wins[#wins + 1] = win
    end
  end
  local shown = {} ---@type table<integer, integer>
  for _, win in ipairs(wins) do
    shown[win] = vim.api.nvim_win_get_buf(win)
  end
  local held = hold(wins)
  for _, win in ipairs(wins) do
    self:unshow(win)
  end
  self:track_splits()
  self:diffoff_splits()
  self:check_moved_splits()
  local alone = { side = "+", kind = "page" } ---@type duet.review.Alone
  local ok, err = pcall(function()
    -- Leaving a modified real buffer fails with 'nohidden' (E37).
    vim.api.nvim_win_set_buf(self.new_win, buf)
    -- In this buffer only: a file shown in the window again has its own.
    local wo = vim.wo[self.new_win][0]
    wo.diff = false
    wo.scrollbind = false
    wo.cursorbind = false
    wo.foldenable = false
    wo.wrap = false
    self.alone = alone
    self:close_other(alone)
    vim.api.nvim_set_hl(0, "DuetReviewWinbarName", { link = "Title", default = true })
    self.bars = {}
    self:set_winbar(self.new_win, "%#DuetReviewWinbarName#" .. escape(bar) .. "%*")
  end)
  if not ok then
    self.alone = prev.alone
    for _, win in ipairs(wins) do
      pcall(self.unshow, self, win)
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(shown[win]) then
        pcall(vim.api.nvim_win_set_buf, win, shown[win])
      end
    end
    if prev.alone then
      pcall(self.close_other, self, prev.alone)
    end
    release(held)
    if prev.new_buf and not prev.alone then
      pcall(self.reshow, self)
    end
    self.bars = {}
    for win, prev_bar in pairs(prev.bars or {}) do
      pcall(self.set_winbar, self, win, prev_bar)
    end
    return nil, require("duet.util").error_line("review: cannot show the page", err)
  end
  self:uncolor()
  self.old_buf, self.new_buf, self.real = nil, nil, false
  self.old_lines, self.new_lines, self.cache = {}, {}, nil
  self.shown_path = nil
  self:drop(prev.old_buf, prev.new_buf, prev.real)
  release(held)
  return true
end

---The lines of the new side's buffer as they are now (a real buffer may have been edited):
---none for an empty buffer, which has one empty line.
---@private
---@return string[]
function Native:buffer_lines()
  local new = vim.api.nvim_buf_get_lines(self.new_buf, 0, -1, false)
  -- An empty buffer has one empty line too; a file of one blank line has a byte.
  if #new == 1 and new[1] == "" then
    local bytes = vim.api.nvim_buf_call(self.new_buf, function()
      return vim.fn.wordcount().bytes
    end)
    if bytes == 0 then
      new = {}
    end
  end
  return new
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
  local new = self.real and self:buffer_lines() or self.new_lines
  if vim.o.diffexpr ~= "" or not vim.tbl_contains(vim.split(diffopt, ","), "internal") then
    require("duet.log").debug("review: the hunks follow the internal diff, diff mode uses an external one")
  end
  local hunks = diff.hunks(self.old_lines, new, diff.options(diffopt))
  self.cache = { new = tick, diffopt = diffopt, hunks = hunks, new_count = #new }
  return hunks
end

---The lines of the file shown alone, on its side: the old side's of a deleted file, the new
---side's (as the file's own buffer has them now) of a context or an added one; 0 for none.
---@protected
---@return integer
function Native:alone_count()
  local alone = self.alone
  if not alone then
    return 0
  elseif alone.side == "-" then
    return #self.old_lines
  elseif self.new_buf and vim.api.nvim_buf_is_valid(self.new_buf) then
    return self.real and #self:buffer_lines() or #self.new_lines
  end
  return 0
end

---Where row `row` of window `win` is in the review: its side and line (see
---duet.review.diff), or nil when `win` is neither diff window, or its side has no lines. On a
---file shown alone, every line is on its side: the new one (`"+"`) for a context or an added
---file, the old one (`"-"`) for a deleted file. The cursor does not move.
---@param win integer
---@param row integer
---@return { side: duet.Side, line: integer }|nil
function Native:location_at(win, row)
  local alone = self.alone
  if alone and alone.kind == "page" then
    -- A page is no file: no line of it is in the review.
    return nil
  elseif alone then
    local count = win == self:pane(alone) and self:alone_count() or 0
    if row < 1 or row > count then
      return nil
    end
    return { side = alone.side, line = row }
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
---'topfill' to its filler lines only, so virtual lines there would never show. Nil on a file
---shown alone.
---@param win integer
---@param gap integer
---@return { win: integer, gap: integer }|nil
function Native:across(win, gap)
  local window = (win == self.old_win and "old") or (win == self.new_win and "new") or nil
  if not window or not self.new_buf or gap < 1 or self.alone then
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
---a file shown alone, which has no changes.
---@param side duet.Side
---@param line integer
---@return integer|nil
function Native:hunk_end(side, line)
  local alone = self.alone
  if alone and alone.kind == "page" then
    return nil
  elseif alone then
    -- A context file has no change; an added or a deleted file is one, its whole side (as in
    -- two panes, so a "hunk" annotation is the same with either).
    if alone.kind == "context" or side ~= alone.side then
      return nil
    end
    local count = self:alone_count()
    return line <= count and count or nil
  end
  return diff.hunk_end(self:hunks(), side, line)
end

---Move the cursor to `line` of `side`: the old window for `"-"`, the new one otherwise (on a
---file shown alone, its window for every side).
---(`goto` is a keyword: call it as `renderer["goto"](renderer, side, line)`.)
---@param side duet.Side
---@param line integer
---@return boolean|nil ok
---@return string|nil err
Native["goto"] = function(self, side, line)
  local win
  if self.alone then
    win = self:pane(self.alone)
  else
    win = diff.position(side, line) == "old" and self.old_win or self.new_win
  end
  if not vim.api.nvim_win_is_valid(win) then
    return nil, "review: the diff window is gone"
  end
  vim.api.nvim_set_current_win(win)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(line, count)), 0 })
  vim.cmd("normal! zv")
  return true
end

---The windows: only `new` while a context or an added file (or a page) is shown alone, only
---`old` while a deleted file is.
---@return { old?: integer, new?: integer }
function Native:windows()
  local alone = self.alone
  if alone and alone.side == "-" then
    return { old = self.old_win }
  elseif alone then
    return { new = self.new_win }
  end
  return { old = self.old_win, new = self.new_win }
end

---Leave diff mode and wipe the scratch buffers; a real buffer stays loaded, without the
---coloring of a file shown alone, and a page shown is left to its owner. The windows stay. When the new side cannot be left (a
---modified file's buffer with 'nohidden', E37), nothing is closed.
---@return boolean|nil ok
---@return string|nil err
function Native:close()
  -- The windows' own 'signcolumn' before their buffers leave them, which keep the value they
  -- leave with (see watch_signcolumn()).
  self:restore_signcolumn(self.new_win)
  self:restore_signcolumn(self.old_win)
  local bars = self.bars
  self:restore_winbar(self.new_win)
  self:restore_winbar(self.old_win)
  -- Wiping a buffer a window shows would close the window: an empty one takes its place. The
  -- new side first: it is the one that can fail.
  for _, win in ipairs({ self.new_win, self.old_win }) do
    if vim.api.nvim_win_is_valid(win) then
      local empty = placeholder()
      local ok, err = pcall(vim.api.nvim_win_set_buf, win, empty)
      if not ok then
        pcall(vim.api.nvim_buf_delete, empty, { force = true })
        if not self.alone then
          self:fix_signcolumn()
        end
        for bar_win, bar in pairs(bars) do
          self:set_winbar(bar_win, bar)
        end
        return nil, require("duet.util").error_line("review: cannot close the diff", err)
      end
    end
  end
  self:unshow(self.old_win)
  self:unshow(self.new_win)
  self:track_splits()
  self:diffoff_splits()
  self:check_moved_splits()
  self.splits = nil
  live[self] = nil
  self:unwatch_signcolumn()
  self:unwatch_winbar()
  self.bars = {}
  self:uncolor()
  local old, new, real = self.old_buf, self.new_buf, self.real
  self.old_buf, self.new_buf, self.real, self.cache, self.alone = nil, nil, nil, nil, nil
  self.shown_path = nil
  self:drop(old, new, real)
  return true
end

return M
