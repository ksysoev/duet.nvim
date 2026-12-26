---@brief Documents shown to the user: scratch buffers named `duet://show/<title>` (or a real
--- file, read-only), placed in one document window per tab, and the list of recent ones, which
--- `:Duet history` lists (M.list(), M.reopen(), M.complete()). A file that has a swap file is shown
--- as a read-only copy. A show with `{ listed = false }` is not one of the recent ones. Used by the
--- `show` MCP tool. See |duet.show()| and |:Duet-history|.

local M = {}

-- How many documents are kept for `:Duet history`. A module field so tests can lower it.
M.max_history = 20

---@class duet.ShowOpts
---@field title string names the document: `duet://show/<title>`, and the entry in `:Duet history`
---@field content? string the text to show (one of `content` and `path`)
---@field path? string a file to show read-only: absolute, `~/…` or relative to `root`
---@field filetype? string the content's filetype (default "markdown"); not used for a file
---@field reuse? boolean replace the content of the document with the same title (default true)
---@field focus? boolean move the focus to the document (default false)
---@field root? string what a relative `path` is relative to (default: the project root)

---A document in the history.
---@class duet.show.Entry
---@field title string
---@field content? string
---@field path? string
---@field filetype string
---@field buf integer
---@field time number when it was last shown: realtime seconds (fractional), comparable with a
---file's modification time

---Options of a show that are duet's own, not the public API's.
---@class duet.show.Internal
---@field listed? boolean put the document in the list of recent ones (default true): false for a
---review file `:Duet history` shows, which it lists already

-- The content buffer of each title, the last one shown.
---@type table<string, integer>
local docs = {}

-- Every buffer show placed, content or file: the window showing one is a document window.
---@type table<integer, true>
local doc_bufs = {}

-- The document window of each tab, by tabpage handle.
---@type table<integer, integer>
local windows = {}

-- The tab show opened for the "tab" layout, reused while its document window lives.
---@type integer|nil
local doc_tab

-- Most recent first.
---@type duet.show.Entry[]
local history = {}

-- The files duet loaded read-only, with the `q` and `a` mappings, until they leave the document
-- window (see release()): the 'readonly' Neovim gave each when it loaded (e.g. true for a
-- file without write permission), which release() puts back.
---@type table<integer, { readonly: boolean }>
local loaded_readonly = {}

---@class duet.show.GiveBack what a document window took the place of, given back on close
---@field buf integer the buffer the window showed
---@field code boolean it was a code window (else a start screen)
---@field view? vim.fn.winsaveview.ret the code window's view (cursor, top line)
---@field alt? integer the code window's alternate buffer, from before the document came

-- The document windows that took a start screen's or a code window's place, with what they
-- took: closing one puts that buffer (or another, or an empty one) back rather than closing
-- the main area.
---@type table<integer, duet.show.GiveBack>
local replaced = {}

-- The document floats show opened, laid out again when the editor is resized.
---@type table<integer, true>
local floats = {}

local augroup

local PREFIX = "duet://show/"

---A title as duet keeps it: trimmed, each run of white space one space, so that what
---`:Duet history` takes (and completes) names it.
---@param title string
---@return string
local function normalize_title(title)
  return vim.trim((title:gsub("%s+", " ")))
end

---Check the options.
---@param opts any
---@return string|nil err
local function check(opts)
  if type(opts) ~= "table" then
    return "show: opts must be a table"
  end
  if type(opts.title) ~= "string" then
    return "show: title must be a non-empty string"
  end
  if opts.title:find("[\r\n]") then
    return "show: title must be one line"
  end
  if normalize_title(opts.title) == "" then
    return "show: title must be a non-empty string"
  end
  if opts.content ~= nil and type(opts.content) ~= "string" then
    return "show: content must be a string"
  end
  if opts.path ~= nil and (type(opts.path) ~= "string" or opts.path == "") then
    return "show: path must be a non-empty string"
  end
  if (opts.content == nil) == (opts.path == nil) then
    return "show: give exactly one of content and path"
  end
  if opts.filetype ~= nil and (type(opts.filetype) ~= "string" or opts.filetype == "") then
    return "show: filetype must be a non-empty string"
  end
  -- The characters Neovim takes in 'filetype' (E474 otherwise).
  if opts.filetype and not opts.filetype:match("^[%w._-]+$") then
    return ("show: filetype %q may have only letters, digits, '.', '_' and '-'"):format(opts.filetype)
  end
  for _, name in ipairs({ "reuse", "focus" }) do
    if opts[name] ~= nil and type(opts[name]) ~= "boolean" then
      return ("show: %s must be a boolean"):format(name)
    end
  end
  if opts.root ~= nil and type(opts.root) ~= "string" then
    return "show: root must be a string"
  end
  return nil
end

---Whether `win` is the document window of its tab, still showing a document.
---@param win integer
---@return boolean
local function is_doc_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  return windows[vim.api.nvim_win_get_tabpage(win)] == win and doc_bufs[vim.api.nvim_win_get_buf(win)] == true
end

---The document window of `tab`, if it still shows a document.
---@param tab integer
---@return integer|nil
local function doc_window(tab)
  local win = windows[tab]
  if win and vim.api.nvim_tabpage_is_valid(tab) and is_doc_window(win) then
    return win
  end
  windows[tab] = nil
  return nil
end

---Close the current window for the `q` mappings, saying why when it cannot be closed.
function M.close_current()
  local ok, err = M.close(vim.api.nvim_get_current_win())
  if not ok then
    require("duet.util").notify(err or "show: cannot close the document", vim.log.levels.ERROR)
  end
end

---Whether a document window of any tab shows `buf`.
---@param buf integer
---@return boolean
local function in_doc_window(buf)
  for tab in pairs(windows) do
    local win = doc_window(tab)
    if win and vim.api.nvim_win_get_buf(win) == buf then
      return true
    end
  end
  return false
end

---Open the document of the current window as a document review (|duet-review-document|), as
---`:Duet annotate` does there, for the `a` mappings; an error is shown.
function M.annotate_current()
  local ok, err = require("duet.review.session").cmd_annotate({})
  if not ok then
    require("duet.util").notify(err or "show: cannot annotate the document", vim.log.levels.ERROR)
  end
end

---Set the `q` and `a` mappings of a content buffer: close the window it is in, and annotate it.
---@param buf integer
local function map_q_content(buf)
  vim.keymap.set("n", "q", M.close_current, { buffer = buf, nowait = true, desc = "duet: close the document" })
  vim.keymap.set("n", "a", M.annotate_current, { buffer = buf, nowait = true, desc = "duet: annotate the document" })
end

---Set the `q` and `a` mappings of a file duet loaded: in the document window, close it and
---annotate the file; elsewhere `q` and `a` as usual (macros keep working).
---@param buf integer
local function map_q_file(buf)
  vim.keymap.set("n", "q", function()
    if is_doc_window(vim.api.nvim_get_current_win()) then
      return "<Cmd>lua require('duet.show').close_current()<CR>"
    end
    return "q"
  end, { buffer = buf, expr = true, nowait = true, desc = "duet: close the document, in the document window" })
  vim.keymap.set("n", "a", function()
    if is_doc_window(vim.api.nvim_get_current_win()) then
      return "<Cmd>lua require('duet.show').annotate_current()<CR>"
    end
    return "a"
  end, { buffer = buf, expr = true, nowait = true, desc = "duet: annotate the document, in the document window" })
end

---Put `lines` in the content buffer `buf`, which is not modifiable otherwise, also when
---setting them fails (raised). Away from a terminal: see duet.buf.away_from_terminal().
---@param buf integer
---@param lines string[]
---@param filetype string
local function set_content(buf, lines, filetype)
  local dbuf = require("duet.buf")
  dbuf.away_from_terminal(function()
    dbuf.set_lines(buf, lines)
    if vim.bo[buf].filetype ~= filetype then
      vim.bo[buf].filetype = filetype
    end
  end)
end

---The content buffer for `title`: the last one, with the content replaced, when `reuse`;
---else a new one, named `duet://show/<title>`, or with ` (2)`, ` (3)`, … when that name is
---taken.
---@param title string
---@param content string
---@param filetype string
---@param reuse boolean
---@param listed boolean false: a buffer of its own, never one of a listed document, and not kept as the title's
---@return integer|nil buf
---@return string|nil err a new buffer that failed is wiped
local function content_buffer(title, content, filetype, reuse, listed)
  local lines = require("duet.buf").lines(content)
  local buf = listed and docs[title] or nil ---@type integer|nil
  -- Unloaded (`:bdelete`), it has lost its lines, options and `q`: made again.
  if buf and vim.api.nvim_buf_is_valid(buf) and not vim.api.nvim_buf_is_loaded(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    docs[title] = nil
    buf = nil
  end
  if reuse and buf and vim.api.nvim_buf_is_valid(buf) then
    local ok, err = pcall(set_content, buf, lines, filetype)
    if not ok then
      return nil, require("duet.util").error_line(("show: cannot show %s"):format(title), err)
    end
    return buf
  end
  buf = nil
  local ok, err = pcall(function()
    buf = require("duet.buf").scratch({ name = PREFIX .. title, lines = lines, filetype = filetype })
    map_q_content(buf)
  end)
  if not ok then
    -- Left named, it would push the title's next buffer to "(2)". (scratch() wipes its own.)
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    return nil, require("duet.util").error_line(("show: cannot show %s"):format(title), err)
  end
  if listed then
    docs[title] = buf
  end
  return buf
end

---The buffer of the file at `path`: one the user has loaded is used as it is; else duet
---loads it read-only (as `:view` does, without the swap file's prompt: see
---duet.buf.load_file()) and maps `q` and `a`.
---@param path string absolute
---@return integer|nil buf
---@return string|boolean loaded_now duet loaded it now; on failure, why
---@return "swap"|"error"|nil kind on failure: a swap file, or another error
local function file_buffer(path)
  -- bufadd() of a name that has a buffer gives that buffer (bufnr() takes a pattern).
  local loaded = vim.fn.bufexists(path) == 1 and vim.api.nvim_buf_is_loaded(vim.fn.bufadd(path))
  local buf, err, kind = require("duet.buf").load_file(path)
  if not buf then
    return nil, require("duet.util").error_line(("show: cannot load %s"):format(path), err), kind
  end
  if loaded then
    return buf, false
  end
  loaded_readonly[buf] = { readonly = vim.bo[buf].readonly }
  vim.bo[buf].buflisted = true
  vim.bo[buf].readonly = true
  map_q_file(buf)
  return buf, true
end

---Give back the file `buf` duet loaded read-only: 'readonly' as Neovim loaded it and no `q` or `a` mapping. For
---when it leaves the document window.
---@param buf integer
local function release(buf)
  local loaded = loaded_readonly[buf]
  if not loaded then
    return
  end
  loaded_readonly[buf] = nil
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.bo[buf].readonly = loaded.readonly
  pcall(vim.keymap.del, "n", "q", { buffer = buf })
  pcall(vim.keymap.del, "n", "a", { buffer = buf })
end

---Let go of the file `buf` after its document window closed, unless a document window of
---another tab still shows it: released (see release()), and, when duet loaded it and no
---window shows it, deleted, so a later show loads it read-only again, with `q`, rather than
---as the user's own buffer.
---@param buf integer
local function let_go(buf)
  if in_doc_window(buf) then
    return
  end
  local ours = loaded_readonly[buf] ~= nil
  release(buf)
  if ours and vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
    doc_bufs[buf] = nil
    pcall(vim.api.nvim_buf_delete, buf, {})
  end
end

---Release (see release()) a file duet loaded once a window that is not a document window
---shows it.
---@param buf integer
local function check_released(buf)
  if not loaded_readonly[buf] then
    return
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    loaded_readonly[buf] = nil
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if not is_doc_window(win) then
      release(buf)
      return
    end
  end
end

---The window config of a document float for the editor's size now.
---@param title? string
---@return vim.api.keyset.win_config
local function float_config(title)
  local editor = require("duet.terminal.layout").editor_size()
  local cfg = require("duet.config").get().show
  return require("duet.terminal.size").win_config(
    "float",
    { float = cfg.float },
    editor,
    title and (" " .. title .. " ")
  )
end

---Lay the document floats out again for the editor's size (VimResized), keeping their
---titles.
local function relayout_floats()
  for win in pairs(floats) do
    if not vim.api.nvim_win_is_valid(win) or not require("duet.util").is_float(win) then
      floats[win] = nil
    else
      local config = float_config()
      local title = vim.api.nvim_win_get_config(win).title
      if title and config.border ~= nil and require("duet.terminal.size").border_size(config.border) > 0 then
        config.title, config.title_pos = title, "center"
      end
      local ok, err = pcall(vim.api.nvim_win_set_config, win, config)
      if not ok then
        require("duet.log").warn("show: cannot lay the document float out again: %s", err)
      end
    end
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.show", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    desc = "duet: lay the document floats out again",
    callback = relayout_floats,
  })
  -- BufWinEnter: the file goes in another window; WinNew/WinEnter: a window split from the
  -- document window (`:split`, `<C-w>v`, `:tab split`) shows it with no BufWinEnter.
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew", "WinEnter" }, {
    group = augroup,
    desc = "duet: a file shown read-only is the user's again outside the document window",
    callback = function(ev)
      local buf = ev.event == "BufWinEnter" and ev.buf or vim.api.nvim_get_current_buf()
      if loaded_readonly[buf] then
        -- On the next turn: place() records the document window after the file entered it.
        vim.schedule(function()
          check_released(buf)
        end)
      end
    end,
  })
  -- close() lets go of the file itself; a document window closed another way (`:q`,
  -- `<C-w>c`, `:only`, `:tabclose`) does it here.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    desc = "duet: a file shown read-only goes with its document window",
    callback = function(ev)
      local win = tonumber(ev.match)
      if not win or not is_doc_window(win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      if loaded_readonly[buf] then
        -- On the next turn: the window still shows the buffer now, and the close may yet
        -- fail (let_go() then finds it still a document window).
        vim.schedule(function()
          let_go(buf)
        end)
      end
    end,
  })
end

---The absolute path of `path`, which must name a file.
---@param path string
---@param root? string
---@return string|nil path
---@return string|nil err
local function resolve(path, root)
  path = vim.fs.normalize(path, { expand_env = false })
  if vim.fn.isabsolutepath(path) == 0 then
    path = vim.fs.normalize(vim.fs.joinpath(root or require("duet.terminal").root(), path), { expand_env = false })
  end
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil, ("show: no such file: %s"):format(path)
  elseif stat.type == "directory" then
    return nil, ("show: %s is a directory, not a file"):format(path)
  elseif stat.type ~= "file" then
    -- A FIFO would block the load, a device such as /dev/zero would never end it.
    return nil, ("show: %s is not a regular file"):format(path)
  end
  return path
end

---Hide the agent terminals that float in the current tab, so a split document is not
---behind them.
---@return boolean had_focus whether one hidden was the current window
---@return string|nil err
local function hide_floating_terminals()
  local terminal = package.loaded["duet.terminal"]
  if not terminal then
    return false
  end
  local util = require("duet.util")
  local current = vim.api.nvim_get_current_win()
  local had_focus = false
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local session = vim.api.nvim_win_is_valid(win)
      and util.is_float(win)
      and terminal.session_of(vim.api.nvim_win_get_buf(win))
    if session then
      local ok, err = session:hide(win)
      if not ok then
        return had_focus, err
      end
      had_focus = had_focus or win == current
    end
  end
  return had_focus
end

-- Buffer types of windows a document never splits from: across the bottom (a list) or
-- not the user's code (help).
local NOT_SPLIT_FROM = { quickfix = true, help = true, prompt = true }

---Whether a document may split from the window: it does not float and is not a terminal, a
---list, help, or a window of duet's own (a review's file panel or header).
---@param facts duet.open.WinFacts
---@return boolean
local function can_split_from(facts)
  local buf = vim.api.nvim_win_get_buf(facts.win)
  return not facts.float
    and not facts.terminal
    and not NOT_SPLIT_FROM[vim.bo[buf].buftype]
    and not vim.startswith(facts.filetype, "duet_")
end

---The widest window in `wins` that `accept` takes.
---@param wins duet.open.WinFacts[]
---@param accept fun(facts: duet.open.WinFacts): boolean
---@return duet.open.WinFacts|nil
local function widest(wins, accept)
  local best
  for _, facts in ipairs(wins) do
    if accept(facts) and (not best or facts.width > best.width) then
      best = facts
    end
  end
  return best
end

---A window to split for the "split" layout, and the side the document goes on: the code
---window that is not a review's diff window; else the widest window a document may split
---from (see can_split_from()) that is not a review's diff window, e.g. a file explorer, so
---the document goes next to the main area and not next to the agent; else the widest
---review diff window; else the agent's terminal, with the document on the side away from
---it; else the tab's first window that does not float.
---@param snap duet.open.Snapshot the current tab (duet.open.facts)
---@return integer win
---@return "left"|"right"|"above" side
local function split_from(snap)
  local util = require("duet.util")
  local review = package.loaded["duet.review.ui"]
  local win, found = util.code_window(function(id)
    return review == nil or not review.is_review_window(id)
  end)
  if found and not util.is_float(win) then
    return win, "right"
  end
  local best = widest(snap.wins, function(facts)
    return can_split_from(facts) and not facts.review
  end) or widest(snap.wins, function(facts)
    return can_split_from(facts) and facts.review == true
  end)
  if best then
    return best.win, "right"
  end
  local terminal = widest(snap.wins, function(facts)
    return facts.terminal and not facts.float
  end)
  if terminal then
    return terminal.win, require("duet.open.plan").split_side(terminal.layout)
  end
  for _, facts in ipairs(snap.wins) do
    if not facts.float then
      return facts.win, "right"
    end
  end
  return win, "right"
end

---Open a new tab showing `buf`, without leaving the empty buffer `:tabnew` makes. When
---`buf` cannot be shown there, the new tab is closed and the error raised.
---@param buf integer
---@return integer win
local function open_tab(buf)
  vim.cmd.tabnew()
  local win = vim.api.nvim_get_current_win()
  local new_tab = vim.api.nvim_get_current_tabpage()
  local empty = vim.api.nvim_win_get_buf(win)
  local ok, err = pcall(vim.api.nvim_win_set_buf, win, buf)
  if not ok then
    if vim.api.nvim_tabpage_is_valid(new_tab) then
      pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(new_tab))
    end
    if vim.api.nvim_buf_is_valid(empty) and #vim.fn.win_findbuf(empty) == 0 then
      pcall(vim.api.nvim_buf_delete, empty, { force = true })
    end
    error(err, 0)
  end
  if
    empty ~= buf
    and vim.api.nvim_buf_is_valid(empty)
    and vim.api.nvim_buf_get_name(empty) == ""
    and not vim.bo[empty].modified
    and #vim.fn.win_findbuf(empty) == 0
  then
    pcall(vim.api.nvim_buf_delete, empty, { force = true })
  end
  doc_tab = vim.api.nvim_get_current_tabpage()
  return win
end

---Remember what the document window `win` took the place of, for close(), forgetting the
---windows that are gone or no longer their tab's document window (e.g. open_file took one).
---@param win integer
---@param give_back duet.show.GiveBack
local function record_replaced(win, give_back)
  for id in pairs(replaced) do
    if not vim.api.nvim_win_is_valid(id) or windows[vim.api.nvim_win_get_tabpage(id)] ~= id then
      replaced[id] = nil
    end
  end
  replaced[win] = give_back
end

---Show `buf` in `win` as `:buffer` does, keeping the window's alternate file and jumplist (so
---that CTRL-^ never leads to a document), and loading `buf` when it is not.
---@param win integer
---@param buf integer
---@return boolean ok
---@return any err
local function set_buf_keepalt(win, buf)
  return pcall(vim.api.nvim_win_call, win, function()
    vim.cmd(("keepjumps keepalt buffer %d"):format(buf))
  end)
end

---Show a new empty buffer in `win`, keeping the window's alternate file.
---@param win integer
---@return boolean ok
---@return any err
local function enew_keepalt(win)
  return pcall(vim.api.nvim_win_call, win, function()
    vim.cmd("keepalt enew")
  end)
end

---Show `buf` in the code window `win` in place of its buffer, saving what close() gives back.
---@param win integer
---@param buf integer
---@return boolean ok false when the buffer can't be set there, or the window closed
---@return duet.show.GiveBack|nil give_back
local function take_code_window(win, buf)
  local old = vim.api.nvim_win_get_buf(win)
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local alt = vim.api.nvim_win_call(win, function()
    return vim.fn.bufnr("#")
  end)
  -- Hidden rather than unloaded (as 'nohidden' would), so that it keeps its undo history.
  local bufhidden = vim.bo[old].bufhidden
  local hide = bufhidden == ""
  if hide then
    vim.bo[old].bufhidden = "hide"
  end
  local ok = set_buf_keepalt(win, buf)
  if hide and vim.api.nvim_buf_is_valid(old) then
    vim.bo[old].bufhidden = bufhidden
  end
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  if not ok or vim.api.nvim_win_get_buf(win) ~= buf then
    -- An autocommand that fails leaves the document there: the code goes back.
    if vim.api.nvim_win_get_buf(win) == buf and vim.api.nvim_buf_is_valid(old) then
      set_buf_keepalt(win, old)
      pcall(vim.api.nvim_win_call, win, function()
        vim.fn.winrestview(view)
      end)
    end
    return false
  end
  return true, { buf = old, code = true, view = view, alt = alt > 0 and alt or nil }
end

---Show `buf` for the "split" layout, in the main editing area: in a start screen's window
---(duet.open.plan's start_screen()), else in the code window (the first of duet.open.plan's
---code_windows() whose buffer can be left), either given back when the document closes;
---else in a split (see split_from()). Raises when it cannot.
---@param buf integer
---@return integer win
local function open_split(buf)
  local snap = require("duet.open.facts").snapshot()
  local plan = require("duet.open.plan")
  local screen = plan.start_screen(snap)
  if screen then
    local old = vim.api.nvim_win_get_buf(screen)
    local ok, err = set_buf_keepalt(screen, buf)
    if not ok then
      error(err, 0)
    end
    if not vim.api.nvim_win_is_valid(screen) then
      error("the start screen's window closed", 0)
    end
    record_replaced(screen, { buf = old, code = false })
    return screen
  end
  -- Leaving a changed buffer under 'nohidden' would write it with 'autowriteall': the
  -- document takes only a window it can leave without writing the user's edits.
  local no_write = vim.deepcopy(snap)
  no_write.options = vim.tbl_extend("force", snap.options, { autowriteall = false })
  -- Not the current window while the user is in another mode than Normal there (typing,
  -- selecting, a command line); not a window in diff mode, nor one that shows `buf` already
  -- (a file shown: the user's window would become the document's).
  local busy = vim.api.nvim_get_mode().mode ~= "n"
  local function can_take(win)
    return vim.api.nvim_win_is_valid(win)
      and not (busy and win == snap.current)
      and not vim.wo[win].diff
      and vim.api.nvim_win_get_buf(win) ~= buf
  end
  for _, candidate in ipairs(plan.code_windows(no_write)) do
    if can_take(candidate.win) then
      local ok, give_back = take_code_window(candidate.win, buf)
      if ok then
        record_replaced(candidate.win, give_back --[[@as duet.show.GiveBack]])
        return candidate.win
      end
    end
  end
  local from, side = split_from(snap)
  return vim.api.nvim_open_win(buf, false, { split = side, win = from })
end

---Show `buf` in the document window: the current tab's, else one the layout opens.
---@param buf integer
---@param title string
---@return integer|nil win
---@return boolean|string took_focus whether the window must take the focus; on failure, why
local function place(buf, title)
  local cfg = require("duet.config").get().show
  local tab = vim.api.nvim_get_current_tabpage()
  local win = doc_window(tab)
  if not win and cfg.layout == "tab" and doc_tab and doc_window(doc_tab) then
    win = doc_window(doc_tab)
  end
  local util = require("duet.util")
  -- A document in a split of this tab: a floating terminal would hide it, so it is hidden
  -- once the document is there. The focus goes to the document only when that terminal
  -- had it.
  local split = (win and not util.is_float(win) and vim.api.nvim_win_get_tabpage(win) == tab)
    or (not win and cfg.layout == "split")
  local function hide()
    if not split then
      return false
    end
    local had_focus, err = hide_floating_terminals()
    if err then
      require("duet.log").warn("show: %s", err)
    end
    return had_focus
  end

  if win then
    if vim.api.nvim_win_get_buf(win) ~= buf then
      -- The document it shows never becomes the alternate file (in a code window a document
      -- took, that stays the code's: see close()).
      local ok, err = set_buf_keepalt(win, buf)
      if not ok then
        return nil, util.error_line(("show: cannot show %s"):format(title), err)
      end
    end
    local other_tab = vim.api.nvim_win_get_tabpage(win) ~= tab
    if other_tab then
      local ok, err = pcall(vim.api.nvim_set_current_tabpage, vim.api.nvim_win_get_tabpage(win))
      if not ok then
        require("duet.log").warn("show: cannot go to the document's tab: %s", err)
      end
    end
    if util.is_float(win) and vim.api.nvim_win_get_config(win).title then
      pcall(vim.api.nvim_win_set_config, win, { title = " " .. title .. " ", title_pos = "center" })
    end
    local had_focus = hide()
    return win, had_focus or util.is_float(win) or other_tab
  end

  local ok, result, focus = true, nil, true
  if cfg.layout == "float" then
    ok, result = pcall(vim.api.nvim_open_win, buf, false, float_config(title))
    if ok then
      floats[result] = true
      ensure_autocmds()
    end
  elseif cfg.layout == "tab" then
    ok, result = pcall(open_tab, buf)
  else
    ok, result = pcall(open_split, buf)
  end
  if not ok then
    return nil, util.error_line(("show: cannot open a window for %s"):format(title), result)
  end
  windows[vim.api.nvim_win_get_tabpage(result)] = result
  if split then
    focus = hide()
  end
  return result, focus
end

---Let go of the content buffer of `old`, an entry that left the history or whose title
---has another buffer now (not `keep`): wiped when no window shows it, else once hidden. A
---file's buffer is the user's and stays.
---@param old duet.show.Entry
---@param keep integer the buffer of the entry that replaced it, if any
local function forget(old, keep)
  local buf = old.buf
  if not old.content or buf == keep or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if docs[old.title] == buf then
    docs[old.title] = nil
  end
  if #vim.fn.win_findbuf(buf) == 0 then
    doc_bufs[buf] = nil
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  else
    vim.bo[buf].bufhidden = "wipe"
  end
end

---Put `entry` first in the history, in place of an entry with its title.
---@param entry duet.show.Entry
local function remember(entry)
  for i = #history, 1, -1 do
    if history[i].title == entry.title then
      forget(table.remove(history, i), entry.buf)
    end
  end
  table.insert(history, 1, entry)
  while #history > M.max_history do
    forget(table.remove(history), entry.buf)
  end
end

---The time now, realtime seconds (fractional).
---@return number
local function now()
  local t = vim.uv.clock_gettime("realtime")
  return t and (t.sec + t.nsec / 1e9) or os.time()
end

---Show `buf` and, when `listed`, remember it as `entry`.
---@param buf integer
---@param entry duet.show.Entry
---@param focus boolean
---@param top boolean put the cursor on the first line
---@param listed boolean
---@return integer|nil buf
---@return string|nil err
local function display(buf, entry, focus, top, listed)
  local prev = vim.api.nvim_get_current_win()
  local mode = vim.api.nvim_get_mode().mode
  local win, took = place(buf, entry.title)
  if win then
    doc_bufs[buf] = true
  else
    -- Back to the tab the call came from (a "tab" layout may have left it).
    if vim.api.nvim_win_is_valid(prev) then
      pcall(vim.api.nvim_set_current_tabpage, vim.api.nvim_win_get_tabpage(prev))
    end
    require("duet.util").restore_focus(prev, mode, "show")
    return nil, took --[[@as string]]
  end
  vim.wo[win][0].wrap = true
  vim.wo[win][0].linebreak = true
  if top then
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
  end
  if focus or took then
    -- The document is shown: a focus that cannot move (e.g. E11 in the command-line
    -- window) is not a failure.
    local ok, err = pcall(vim.api.nvim_set_current_win, win)
    if not ok then
      require("duet.log").warn("show: cannot focus %s: %s", entry.title, err)
    end
  else
    require("duet.util").restore_focus(prev, mode, "show")
  end
  -- Insert or Replace mode from a code buffer would go on in the document (E21 when it is
  -- not modifiable): the focus moved there, or the document took the code window it was
  -- typed in. Terminal mode ends with leaving the terminal.
  local first = mode:sub(1, 1)
  if (first == "i" or first == "R") and vim.api.nvim_get_current_win() == win then
    vim.cmd.stopinsert()
  end
  if listed then
    entry.buf = buf
    entry.time = now()
    remember(entry)
  end
  if not listed and entry.content then
    -- Nothing forgets it (see forget()): it goes once no window shows it.
    vim.bo[buf].bufhidden = "wipe"
  end
  return buf
end

---Show `content` in the content buffer of `title` (see content_buffer()).
---@param title string
---@param content string
---@param filetype string
---@param reuse boolean
---@param focus boolean
---@param listed boolean
---@return integer|nil buf
---@return string|nil err
local function show_content(title, content, filetype, reuse, focus, listed)
  local buf, buf_err = content_buffer(title, content, filetype, reuse, listed)
  if not buf then
    return nil, buf_err
  end
  -- Listed by its own name: with `reuse = false`, "<title> (2)" is another document.
  local name = vim.api.nvim_buf_get_name(buf):sub(#PREFIX + 1)
  return display(
    buf,
    { title = name, content = content, filetype = filetype, buf = buf, time = 0 },
    focus,
    true,
    listed
  )
end

---Show a read-only copy of the file at `path`, read from disk, as a content document, when its
---own buffer is not loaded for its swap file (see file_buffer()), with a warning.
---@param path string
---@param title string
---@param reuse boolean
---@param focus boolean
---@param listed boolean
---@return integer|nil buf
---@return string|nil err
local function show_copy(path, title, reuse, focus, listed)
  local fsread = require("duet.fsread")
  local text, err = fsread.read(path)
  if not text then
    return nil, ("show: cannot read %s: %s"):format(path, err)
  end
  local lines = fsread.text_lines(text)
  -- Each line ends in a newline, so that show_content's buf.lines() reads back the same lines.
  local content = #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
  local ok, ft = pcall(vim.filetype.match, { filename = path, contents = lines })
  local buf, show_err = show_content(title, content, ok and ft or "", reuse, focus, listed)
  if buf then
    require("duet.util").notify(
      ("show: %s has a swap file (another Neovim, or a crashed session); showing a read-only copy. "):format(
        vim.fn.fnamemodify(path, ":~:.")
      ) .. ":edit it to recover or delete the swap file",
      vim.log.levels.WARN
    )
  end
  return buf, show_err
end

---Show a document: `opts.content` in a scratch buffer named `duet://show/<title>`, or the
---file at `opts.path`, read-only. It goes in the current tab's document window, else in a
---window `show.layout` opens. See |duet.show()|.
---@param opts duet.ShowOpts
---@param internal? duet.show.Internal duet's own options
---@return integer|nil buf
---@return string|nil err e.g. "show: no such file: …"
function M.show(opts, internal)
  local err = check(opts)
  if err then
    return nil, err
  end
  local listed = not (internal and internal.listed == false)
  local reuse = opts.reuse ~= false
  local title = normalize_title(opts.title)
  if opts.content then
    return show_content(title, opts.content, opts.filetype or "markdown", reuse, opts.focus == true, listed)
  end
  local path, path_err = resolve(opts.path, opts.root)
  if not path then
    return nil, path_err
  end
  local buf, loaded_now, kind = file_buffer(path)
  if not buf then
    if kind == "swap" then
      return show_copy(path, title, reuse, opts.focus == true, listed)
    end
    return nil, loaded_now --[[@as string]]
  end
  ensure_autocmds()
  local shown, show_err = display(
    buf,
    { title = title, path = path, filetype = vim.bo[buf].filetype, buf = buf, time = 0 },
    opts.focus == true,
    false,
    listed
  )
  if not shown and not in_doc_window(buf) then
    -- Not shown, so not read-only for duet's sake; loaded only for it, it goes.
    release(buf)
    if loaded_now and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
      pcall(vim.api.nvim_buf_delete, buf, {})
    end
  end
  return shown, show_err
end

---Whether `win` is the document window of its tab (see |duet.show()|).
---@param win integer
---@return boolean
function M.is_document_window(win)
  return is_doc_window(win)
end

---Forget that `win` is a document window, once a file was opened in it (|duet.open.open()|):
---it is not its tab's document window any more, closing it gives nothing back, and a file
---duet loaded read-only that it shows is the user's again (writable, no `q` or `a`) unless
---another tab's document window shows it.
---@param win integer
function M.forget_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local tab = vim.api.nvim_win_get_tabpage(win)
  if windows[tab] == win then
    windows[tab] = nil
  end
  replaced[win] = nil
  local buf = vim.api.nvim_win_get_buf(win)
  if loaded_readonly[buf] and not in_doc_window(buf) then
    release(buf)
  end
end

---@class duet.show.Hidden the code a document hides: the buffer of the code window it took
---@field win integer the document window, which took the code window's place
---@field buf integer the buffer that window showed
---@field cursor integer[] `{ line, col }` the window had in `buf`: 1-based line, 0-based byte column

---The code the document window of `tab` hides, for the "split" layout's document window that
---took a code window's place (not a start screen's): that window's buffer and its saved cursor.
---nil without such a window, or once that buffer is gone (wiped, deleted with `:bdelete`, or
---unloaded).
---@param tab integer
---@return duet.show.Hidden|nil
function M.hidden_code(tab)
  local win = doc_window(tab)
  local screen = win and replaced[win]
  if not win or not screen or not screen.code then
    return nil
  end
  local buf = screen.buf
  if not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].buflisted or not vim.api.nvim_buf_is_loaded(buf) then
    return nil
  end
  local cursor = { 1, 0 }
  if screen.view then
    local count = vim.api.nvim_buf_line_count(buf)
    cursor = { math.max(1, math.min(screen.view.lnum, count)), math.max(0, screen.view.col) }
  end
  return { win = win, buf = buf, cursor = cursor }
end

---The title of the content document `buf` (`duet://show/<title>`, ` (2)` included), nil for any other
---buffer, a file shown included.
---@param buf integer
---@return string|nil
function M.content_title(buf)
  if not doc_bufs[buf] or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "nofile" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if not vim.startswith(name, PREFIX) then
    return nil
  end
  return name:sub(#PREFIX + 1)
end

---Whether duet mapped `a` on `buf` (see |duet.show()|): a content document, or a file duet loaded
---(mapped in a document window only); not a file the user had loaded.
---@param buf integer
---@return boolean
function M.annotate_mapped(buf)
  return M.content_title(buf) ~= nil or loaded_readonly[buf] ~= nil
end

---Give the code window `win`, which a document took, back: its buffer with its view and
---alternate buffer again; once that buffer is gone, its alternate buffer (listed, not a
---document); else an empty buffer.
---@param win integer
---@param screen duet.show.GiveBack
---@return boolean ok
---@return any err
local function give_back_code(win, screen)
  local alt = screen.alt
  local alt_ok = alt ~= nil and vim.api.nvim_buf_is_valid(alt) and vim.bo[alt].buflisted and not doc_bufs[alt]
  -- Not a buffer the user deleted (`:bdelete`) while the document hid it.
  if vim.api.nvim_buf_is_valid(screen.buf) and vim.bo[screen.buf].buflisted then
    -- Loaded again when it was unloaded ('bufhidden' "unload").
    local ok, err = set_buf_keepalt(win, screen.buf)
    if ok and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_call, win, function()
        vim.fn.winrestview(screen.view)
      end)
    end
    return ok, err
  end
  if alt_ok then
    return set_buf_keepalt(win, alt --[[@as integer]])
  end
  return enew_keepalt(win)
end

---Close the document window: `win`, or the current tab's. In the last window of the last
---tab, an empty buffer takes its place instead.
---@param win? integer
---@return boolean|nil ok
---@return string|nil err
function M.close(win)
  win = win or doc_window(vim.api.nvim_get_current_tabpage())
  if not win or not vim.api.nvim_win_is_valid(win) then
    return true
  end
  local tab = vim.api.nvim_win_get_tabpage(win)
  local was_doc = windows[tab] == win
  if was_doc then
    windows[tab] = nil
  end
  local buf = vim.api.nvim_win_get_buf(win)
  -- Another tab's document window may show the same file: it stays read-only there.
  local elsewhere = in_doc_window(buf)
  local screen = was_doc and replaced[win] or nil
  local ok, err
  if screen and screen.code then
    ok, err = give_back_code(win, screen)
  elseif screen then
    -- It took a start screen's place: the window stays, with the start screen again, or
    -- an empty buffer once that is gone (e.g. 'bufhidden' "wipe").
    if vim.api.nvim_buf_is_valid(screen.buf) and vim.api.nvim_buf_is_loaded(screen.buf) then
      ok, err = set_buf_keepalt(win, screen.buf)
    end
    if not ok then
      ok, err = enew_keepalt(win)
    end
  else
    ok, err = pcall(vim.api.nvim_win_close, win, false)
    -- The last window (E444), or the last one but floats (E5601): it shows an empty buffer.
    if not ok and (tostring(err):find("E444", 1, true) or tostring(err):find("E5601", 1, true)) then
      ok, err = enew_keepalt(win)
    end
  end
  if not ok then
    -- Still the document window.
    if was_doc and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      windows[tab] = win
    end
    return nil, require("duet.util").error_line("show: cannot close the document", err)
  end
  replaced[win] = nil
  if not elsewhere then
    let_go(buf)
  end
  return true
end

---The documents shown, most recent first (copies).
---@return duet.show.Entry[]
function M.list()
  return vim.deepcopy(history)
end

---Show the document `title` from the history again, and focus it: its buffer, or one made
---again from the content kept (or the file) once it is wiped.
---@param title string
---@return integer|nil buf
---@return string|nil err
function M.reopen(title)
  title = normalize_title(title)
  local entry
  for _, e in ipairs(history) do
    if e.title == title then
      entry = e
      break
    end
  end
  if not entry then
    return nil, ("show: no document named '%s'"):format(title)
  end
  if vim.api.nvim_buf_is_valid(entry.buf) and vim.api.nvim_buf_is_loaded(entry.buf) then
    return display(entry.buf, vim.deepcopy(entry), true, false, true)
  end
  if entry.content then
    return M.show({ title = title, content = entry.content, filetype = entry.filetype, focus = true })
  end
  return M.show({ title = title, path = entry.path, focus = true })
end

---Complete a document's title (`:Duet history {title}`): the titles that start with the text
---typed, the words before `arglead` joined by one space, then `arglead`. A title may have
---spaces, so each match is given from the word being typed on, which is what the completion
---replaces.
---@param arglead string the word being typed
---@param args? string[] the complete words before it
---@return string[]
function M.complete(arglead, args)
  local before = (args and #args > 0) and (table.concat(args, " ") .. " ") or ""
  local typed = before .. arglead
  local out = {}
  for _, entry in ipairs(history) do
    if vim.startswith(entry.title, typed) then
      out[#out + 1] = entry.title:sub(#before + 1)
    end
  end
  return out
end

return M
