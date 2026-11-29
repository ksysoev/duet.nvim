---@brief Documents shown to the user: scratch buffers named `duet://show/<title>` (or a real
--- file, read-only), placed in one document window per tab, and the list of recent ones for
--- `:Duet shown`. Used by the `show` MCP tool. See |duet.show()| and |:Duet-shown|.

local M = {}

-- How many documents `:Duet shown` lists. A module field so tests can lower it.
M.max_history = 20

---@class duet.ShowOpts
---@field title string names the document: `duet://show/<title>`, and the entry in `:Duet shown`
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

local PREFIX = "duet://show/"

---Check the options.
---@param opts any
---@return string|nil err
local function check(opts)
  if type(opts) ~= "table" then
    return "show: opts must be a table"
  end
  if type(opts.title) ~= "string" or opts.title == "" then
    return "show: title must be a non-empty string"
  end
  if opts.title:find("[\r\n]") then
    return "show: title must be one line"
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

---Lines of `content`; a final newline ends the last line rather than adding an empty one.
---@param content string
---@return string[]
local function split_lines(content)
  local lines = vim.split(content, "\n", { plain = true })
  if #lines > 1 and lines[#lines] == "" then
    lines[#lines] = nil
  end
  return lines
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

---Set the `q` mapping of a content buffer: close the window it is in.
---@param buf integer
local function map_q_content(buf)
  vim.keymap.set("n", "q", function()
    M.close(vim.api.nvim_get_current_win())
  end, { buffer = buf, nowait = true, desc = "duet: close the document" })
end

---Set the `q` mapping of a file duet loaded: close the document window when it is the
---current one, else `q` as usual (macros keep working).
---@param buf integer
local function map_q_file(buf)
  vim.keymap.set("n", "q", function()
    if is_doc_window(vim.api.nvim_get_current_win()) then
      return "<Cmd>lua require('duet.show').close()<CR>"
    end
    return "q"
  end, { buffer = buf, expr = true, desc = "duet: close the document, in the document window" })
end

---Put `lines` in the content buffer `buf`, which is not modifiable otherwise.
---@param buf integer
---@param lines string[]
---@param filetype string
local function set_content(buf, lines, filetype)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  if vim.bo[buf].filetype ~= filetype then
    vim.bo[buf].filetype = filetype
  end
end

---The content buffer for `title`: the last one, with the content replaced, when `reuse`;
---else a new one, named `duet://show/<title>`, or with ` (2)`, ` (3)`, … when that name is
---taken.
---@param title string
---@param content string
---@param filetype string
---@param reuse boolean
---@return integer buf
---@return boolean replaced the content of a buffer shown before was replaced
local function content_buffer(title, content, filetype, reuse)
  local lines = split_lines(content)
  local buf = docs[title]
  if reuse and buf and vim.api.nvim_buf_is_valid(buf) then
    set_content(buf, lines, filetype)
    return buf, true
  end
  buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  local name, n = PREFIX .. title, 1
  while buf_named(name) do
    n = n + 1
    name = ("%s%s (%d)"):format(PREFIX, title, n)
  end
  vim.api.nvim_buf_set_name(buf, name)
  set_content(buf, lines, filetype)
  map_q_content(buf)
  docs[title] = buf
  return buf, false
end

---The buffer of the file at `path`: one the user has loaded is used as it is; else duet
---loads it read-only (as `:view` does) and maps `q`.
---@param path string absolute
---@return integer|nil buf
---@return string|nil err
local function file_buffer(path)
  local buf = vim.fn.bufadd(path)
  if vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  local ok, err = pcall(vim.fn.bufload, buf)
  if not ok then
    return nil, ("show: cannot load %s: %s"):format(path, err)
  end
  vim.bo[buf].buflisted = true
  vim.bo[buf].readonly = true
  map_q_file(buf)
  return buf
end

---The absolute path of `path`, which must name a file.
---@param path string
---@param root? string
---@return string|nil path
---@return string|nil err
local function resolve(path, root)
  path = vim.fs.normalize(path)
  if vim.fn.isabsolutepath(path) == 0 then
    path = vim.fs.normalize(vim.fs.joinpath(root or require("duet.terminal").root(), path))
  end
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil, ("show: no such file: %s"):format(path)
  elseif stat.type == "directory" then
    return nil, ("show: %s is a directory, not a file"):format(path)
  end
  return path
end

---Hide the agent terminals that float in the current tab, so a split document is not
---behind them.
---@return boolean hidden whether one was
---@return string|nil err
local function hide_floating_terminals()
  local terminal = package.loaded["duet.terminal"]
  if not terminal then
    return false
  end
  local util = require("duet.util")
  local hidden = false
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local session = vim.api.nvim_win_is_valid(win)
      and util.is_float(win)
      and terminal.session_of(vim.api.nvim_win_get_buf(win))
    if session then
      local ok, err = session:hide(win)
      if not ok then
        return hidden, err
      end
      hidden = true
    end
  end
  return hidden
end

---A window to split for the "split" layout: the code window, else the tab's first window
---that does not float.
---@return integer win
local function split_from()
  local util = require("duet.util")
  local win = util.code_window()
  if not util.is_float(win) then
    return win
  end
  for _, id in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not util.is_float(id) then
      return id
    end
  end
  return win
end

---Open a new tab showing `buf`, without leaving the empty buffer `:tabnew` makes.
---@param buf integer
---@return integer win
local function open_tab(buf)
  vim.cmd.tabnew()
  local win = vim.api.nvim_get_current_win()
  local empty = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_win_set_buf(win, buf)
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
    vim.api.nvim_set_current_tabpage(doc_tab)
    win = doc_window(doc_tab)
  end
  local util = require("duet.util")
  -- A document in a split of this tab: a floating terminal would hide it.
  local hidden = false
  if
    (win and not util.is_float(win) and vim.api.nvim_win_get_tabpage(win) == tab) or (not win and cfg.layout == "split")
  then
    local err
    hidden, err = hide_floating_terminals()
    if err then
      return nil, ("show: %s"):format(err)
    end
  end
  if win then
    if vim.api.nvim_win_get_buf(win) ~= buf then
      local ok, err = pcall(vim.api.nvim_win_set_buf, win, buf)
      if not ok then
        return nil, ("show: cannot show %s: %s"):format(title, err)
      end
    end
    if util.is_float(win) and vim.api.nvim_win_get_config(win).title then
      pcall(vim.api.nvim_win_set_config, win, { title = " " .. title .. " ", title_pos = "center" })
    end
    return win, hidden or util.is_float(win) or vim.api.nvim_win_get_tabpage(win) ~= tab
  end

  local ok, result, focus = true, nil, true
  if cfg.layout == "float" then
    local editor = require("duet.terminal.layout").editor_size()
    local config = require("duet.terminal.size").win_config("float", { float = cfg.float }, editor, " " .. title .. " ")
    ok, result = pcall(vim.api.nvim_open_win, buf, false, config)
  elseif cfg.layout == "tab" then
    ok, result = pcall(open_tab, buf)
  else
    focus = hidden
    ok, result = pcall(vim.api.nvim_open_win, buf, false, { split = "right", win = split_from() })
  end
  if not ok then
    return nil, ("show: cannot open a window for %s: %s"):format(title, result)
  end
  windows[vim.api.nvim_win_get_tabpage(result)] = result
  return result, focus
end

---Go back to window `prev`, in `mode` (mode() when the call came), unless it is gone or in
---another tab. Terminal mode is entered again in a terminal. (As tools/open_file.lua does.)
---@param prev integer
---@param mode string
local function restore_focus(prev, mode)
  if
    not vim.api.nvim_win_is_valid(prev) or vim.api.nvim_win_get_tabpage(prev) ~= vim.api.nvim_get_current_tabpage()
  then
    return
  end
  if vim.api.nvim_get_current_win() ~= prev then
    vim.api.nvim_set_current_win(prev)
  end
  local buf = vim.api.nvim_win_get_buf(prev)
  if vim.bo[buf].buftype ~= "terminal" then
    return
  end
  if mode:sub(1, 1) == "t" and vim.api.nvim_get_mode().mode ~= "t" then
    vim.cmd.startinsert()
  elseif mode == "nt" then
    vim.cmd.stopinsert()
  end
end

---Put `entry` first in the history, in place of an entry with its title.
---@param entry duet.show.Entry
local function remember(entry)
  for i = #history, 1, -1 do
    if history[i].title == entry.title then
      table.remove(history, i)
    end
  end
  table.insert(history, 1, entry)
  while #history > M.max_history do
    history[#history] = nil
  end
end

---Show `buf` and remember it as `entry`.
---@param buf integer
---@param entry duet.show.Entry
---@param focus boolean
---@param top boolean put the cursor on the first line
---@return integer|nil buf
---@return string|nil err
local function display(buf, entry, focus, top)
  local prev = vim.api.nvim_get_current_win()
  local mode = vim.api.nvim_get_mode().mode
  doc_bufs[buf] = true
  local win, took = place(buf, entry.title)
  if not win then
    restore_focus(prev, mode)
    return nil, took --[[@as string]]
  end
  vim.wo[win][0].wrap = true
  vim.wo[win][0].linebreak = true
  if top then
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
  end
  if focus or took then
    vim.api.nvim_set_current_win(win)
  else
    restore_focus(prev, mode)
  end
  entry.buf = buf
  remember(entry)
  return buf
end

---Show a document: `opts.content` in a scratch buffer named `duet://show/<title>`, or the
---file at `opts.path`, read-only. It goes in the current tab's document window, else in a
---window `show.layout` opens. See |duet.show()|.
---@param opts duet.ShowOpts
---@return integer|nil buf
---@return string|nil err e.g. "show: no such file: …"
function M.show(opts)
  local err = check(opts)
  if err then
    return nil, err
  end
  local reuse = opts.reuse ~= false
  if opts.content then
    local filetype = opts.filetype or "markdown"
    local buf = content_buffer(opts.title, opts.content, filetype, reuse)
    return display(
      buf,
      { title = opts.title, content = opts.content, filetype = filetype, buf = buf },
      opts.focus == true,
      true
    )
  end
  local path, path_err = resolve(opts.path, opts.root)
  if not path then
    return nil, path_err
  end
  local buf, load_err = file_buffer(path)
  if not buf then
    return nil, load_err
  end
  return display(
    buf,
    { title = opts.title, path = path, filetype = vim.bo[buf].filetype, buf = buf },
    opts.focus == true,
    false
  )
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
  if windows[tab] == win then
    windows[tab] = nil
  end
  local ok, err = pcall(vim.api.nvim_win_close, win, false)
  if ok then
    return true
  end
  if tostring(err):find("E444", 1, true) then
    ok, err = pcall(vim.api.nvim_win_call, win, vim.cmd.enew)
    if ok then
      return true
    end
  end
  return nil, ("show: cannot close the document: %s"):format(err)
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
    return display(entry.buf, vim.deepcopy(entry), true, false)
  end
  if entry.content then
    return M.show({ title = title, content = entry.content, filetype = entry.filetype, focus = true })
  end
  return M.show({ title = title, path = entry.path, focus = true })
end

---Label of an entry in `:Duet shown`'s picker.
---@param entry duet.show.Entry
---@return string
local function label(entry)
  if entry.path then
    return ("%s (%s)"):format(entry.title, vim.fn.fnamemodify(entry.path, ":~:."))
  end
  return entry.title
end

---`:Duet shown [{title}]`: reopen the document `title`, or pick one of the recent ones.
---@param args string[]
---@param opts duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd_shown(args, opts)
  if #args > 0 then
    local buf, err = M.reopen(vim.trim(opts.rest or table.concat(args, " ")))
    return buf ~= nil, err
  end
  if #history == 0 then
    require("duet.util").notify("no documents shown yet")
    return true
  end
  vim.ui.select(M.list(), { prompt = "Shown documents", format_item = label }, function(choice)
    if not choice then
      return
    end
    local buf, err = M.reopen(choice.title)
    if not buf then
      require("duet.util").notify(err or "show: cannot reopen", vim.log.levels.ERROR)
    end
  end)
  return true
end

---Complete `:Duet shown`: the titles that start with `arglead`.
---@param arglead string
---@return string[]
function M.complete(arglead)
  local out = {}
  for _, entry in ipairs(history) do
    if vim.startswith(entry.title, arglead) then
      out[#out + 1] = entry.title
    end
  end
  return out
end

return M
