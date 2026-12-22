---@brief Buffers duet makes for itself (`duet://…`) and the text it puts in them: a unique
--- buffer name, a scratch buffer, the lines of a read-only buffer, text split into lines and
--- word wrap; a file's own buffer loaded without the swap file's prompt. Pure functions where it
--- can; it loads no other duet module. A scratch buffer, a file's load and duet.show's content are
--- made from a window that shows no terminal (away_from_terminal()): Neovim's autocmd window would
--- resize the current terminal's pty.

local M = {}

---The buffer named exactly `name`, loaded or not (bufnr() would take it as a pattern).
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

---`base` when no buffer has that name, else the first of `base (2)`, `base (3)`, … that none
---has. An unloaded buffer (`:bdelete`) still holds its name.
---@param base string
---@return string
function M.unique_name(base)
  local name, n = base, 1
  while buf_named(name) do
    n = n + 1
    name = ("%s (%d)"):format(base, n)
  end
  return name
end

---Name `buf` `base`, or `base (2)`, … when that is taken (see unique_name()).
---@param buf integer
---@param base string
---@return string name the name given
function M.set_unique_name(buf, base)
  local name = M.unique_name(base)
  vim.api.nvim_buf_set_name(buf, name)
  return name
end

---Put `lines` in `buf`, which is not modifiable otherwise, and mark it unmodified. Raises
---the error of nvim_buf_set_lines() (e.g. E565 under textlock), with `buf` left read-only.
---@param buf integer
---@param lines string[]
function M.set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  local ok, err = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  if not ok then
    error(err, 0)
  end
end

---A window of the current tab that does not show a terminal, one that does not float first.
---@return integer|nil
local function window_without_terminal()
  local float ---@type integer|nil
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].buftype ~= "terminal" then
      if vim.api.nvim_win_get_config(win).relative == "" then
        return win
      end
      float = float or win
    end
  end
  return float
end

---Run `fn` (one return value) with a current window that does not show a terminal, when the
---current one does. An option of a buffer that no window shows, its filetype or its load goes
---through Neovim's autocmd window, which shows the current buffer first and so resizes a
---terminal's pty to the whole editor, until the terminal's window is resized again: the agent
---then draws wider than its window. When every window of the tab shows a terminal, `fn` runs
---as is.
---@param fn function
---@return any value fn's first return value
function M.away_from_terminal(fn)
  if vim.bo.buftype ~= "terminal" then
    return fn()
  end
  local win = window_without_terminal()
  if not win then
    return fn()
  end
  -- nvim_win_call() rewords an error ("Lua: …" and a traceback; a table's message lost), so
  -- fn's own error is raised as it was. It also raises the error of an autocommand fn set off
  -- (a FileType one), which Neovim only shows outside it: shown here too, fn's value kept.
  local res ---@type table|nil
  local ok, err = pcall(vim.api.nvim_win_call, win, function()
    res = { pcall(fn) }
  end)
  if not res then
    error(err, 0)
  elseif not res[1] then
    error(res[2], 0)
  end
  if not ok then
    vim.api.nvim_echo({ { tostring(err), "ErrorMsg" } }, true, { err = true })
  end
  return res[2]
end

---@class duet.buf.ScratchOpts
---@field name? string the name, made unique (see unique_name()); none when nil
---@field lines? string[] the buffer's lines
---@field filetype? string set last, when not nil or ""
---@field buftype? string default "nofile"
---@field bufhidden? string default "hide"
---@field modifiable? boolean default false

---A new unlisted scratch buffer without a swap file, unmodified, with the given name, lines
---and options, made away from a terminal (see away_from_terminal()). A step that fails (e.g. a
---filetype plugin) wipes the buffer and raises.
---@param opts? duet.buf.ScratchOpts
---@return integer buf
function M.scratch(opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  local ok, err = pcall(M.away_from_terminal, function()
    vim.bo[buf].buftype = opts.buftype or "nofile"
    vim.bo[buf].bufhidden = opts.bufhidden or "hide"
    vim.bo[buf].swapfile = false
    if opts.name then
      M.set_unique_name(buf, opts.name)
    end
    if opts.modifiable then
      if opts.lines then
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, opts.lines)
      end
      vim.bo[buf].modified = false
    elseif opts.lines then
      M.set_lines(buf, opts.lines)
    else
      vim.bo[buf].modifiable = false
    end
    if opts.filetype and opts.filetype ~= "" then
      vim.bo[buf].filetype = opts.filetype
    end
  end)
  if not ok then
    -- Left named, it would push the name's next buffer to "(2)".
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    error(err, 0)
  end
  return buf
end

---The 'directory' entry `entry` as a directory, and the names Neovim gives the first swap
---file (".swp") of the file in it: `real` is the file's real path, `given` its path as given
---(Neovim 0.12 names a file in a "//" directory by its real path, 0.11 by the path given).
---@param entry string
---@param real string
---@param given string
---@return string dir
---@return string[] names
local function swap_names(entry, real, given)
  local tail, parent = vim.fs.basename(real), vim.fs.dirname(real)
  if entry == "." then
    return parent, { vim.fs.joinpath(parent, "." .. tail .. ".swp") }
  end
  -- Ending in two separators: the file's full path, each separator a "%".
  local full = entry:match("//$") or entry:match("\\\\$")
  local dir = entry
  if dir:match("^%./") then
    dir = vim.fs.joinpath(parent, dir:sub(3))
  end
  dir = vim.fs.normalize(dir)
  if vim.fn.isabsolutepath(dir) == 0 then
    dir = vim.fs.joinpath(vim.fn.getcwd(), dir)
  end
  if not full then
    return dir, { vim.fs.joinpath(dir, tail .. ".swp") }
  end
  local names = {}
  for _, file in ipairs({ real, given }) do
    local name = vim.fs.joinpath(dir, (file:gsub("[/\\]", "%%")) .. ".swp")
    if not vim.tbl_contains(names, name) then
      names[#names + 1] = name
    end
  end
  return dir, names
end

---Whether Neovim would ask about the swap file `name` of the file `file`, rather than use
---another name (it is another file's) or delete it silently (no changes in it and its
---Neovim gone, on this host).
---@param name string
---@param file string
---@return boolean
local function asks(name, file)
  local info = vim.fn.swapinfo(name)
  if type(info) ~= "table" or info.error then
    return true
  end
  local mine, theirs = vim.uv.fs_stat(file), info.fname and vim.uv.fs_stat(vim.fs.normalize(info.fname))
  if mine and theirs and (mine.dev ~= theirs.dev or mine.ino ~= theirs.ino) then
    return false
  end
  -- Neovim keeps the host name in 39 bytes, and compares it ignoring case.
  local host = (vim.uv.os_gethostname() or ""):sub(1, 39):lower()
  if info.dirty ~= 0 or (info.host or ""):sub(1, 39):lower() ~= host then
    return true
  end
  -- swapinfo() gives pid 0 when its process no longer runs.
  local pid = tonumber(info.pid) or 0
  if pid <= 0 then
    return false
  end
  local ok, err = vim.uv.kill(pid, 0)
  return ok == 0 or (type(err) == "string" and err:find("EPERM", 1, true) ~= nil)
end

---The swap file of the file at `path` that loading it would ask about, if any: what makes
---Neovim's ATTENTION prompt come up (another Neovim edits the file, or a session that
---crashed left it with changes). Neovim makes the swap file in the first 'directory' entry
---that exists and asks about its first name there ("<file>.swp"). None when it would not
---ask: no swap file is made ('noswapfile', `nvim -n`), or 'shortmess' has "A".
---@param path string absolute
---@return string|nil swap
function M.swap_file(path)
  -- The global values, which a buffer loaded now gets.
  if not vim.go.swapfile or vim.go.updatecount == 0 or vim.go.shortmess:find("A", 1, true) then
    return nil
  end
  local real = vim.uv.fs_realpath(path) or path
  for _, entry in ipairs(vim.split(vim.go.directory, ",", { plain = true, trimempty = true })) do
    local dir, names = swap_names(vim.trim(entry), real, path)
    if vim.fn.isdirectory(dir) == 1 then
      for _, name in ipairs(names) do
        if vim.uv.fs_stat(name) and asks(name, real) then
          return name
        end
      end
      return nil
    end
  end
  return nil
end

---The buffer of the file at `path`, loaded (`bufload()`), unless the file has a swap file
---(see swap_file()): then it is not loaded, so neither the ATTENTION prompt nor a new swap
---file comes from duet's load, and the user's own `:edit` asks as ever. A buffer duet added
---for a load that fails is wiped again. It loads away from a terminal (see away_from_terminal()).
---@param path string absolute
---@return integer|nil buf
---@return string|nil err the swap file's name, or the load's error
---@return "swap"|"error"|nil kind
function M.load_file(path)
  local existed = vim.fn.bufexists(path) == 1
  local buf = vim.fn.bufadd(path)
  if vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  local swap = M.swap_file(vim.api.nvim_buf_get_name(buf))
  local ok, err = true, nil
  if not swap then
    ok, err = pcall(M.away_from_terminal, function()
      vim.fn.bufload(buf)
    end)
    -- Loaded, though an autocommand of the load may have failed: the file is there.
    if vim.api.nvim_buf_is_loaded(buf) then
      return buf
    end
  end
  if not existed and vim.api.nvim_buf_is_valid(buf) and not vim.api.nvim_buf_is_loaded(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if swap then
    return nil, swap, "swap"
  end
  return nil, ok and "not loaded" or tostring(err), "error"
end

---The lines of `text`: a final newline ends the last line rather than adding an empty one,
---and empty text has none. Only "\n" splits: a "\r" before it stays, as the text has it.
---@param text string
---@return string[]
function M.lines(text)
  if text == "" then
    return {}
  end
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  return lines
end

---`text` cut into lines of at most `width` cells, at spaces where it can (a longer word is
---cut where it must). A line's leading whitespace (tabs as spaces) starts each of its pieces.
---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local lead = (" "):rep(vim.fn.strdisplaywidth(line:match("^%s*")))
    if not line:find("%S") then
      lead = ""
    end
    local start = #out + 1
    local room = math.max(width - #lead, 1)
    local cur = ""
    local function push(word)
      while vim.fn.strdisplaywidth(word) > room do
        if cur ~= "" then
          out[#out + 1] = cur
          cur = ""
        end
        -- Grow the piece forward while its prefix still fits, measuring the prefix itself (a
        -- sum of character widths miscounts combining marks and joined emoji): one pass.
        local n = vim.fn.strchars(word)
        local take = 1
        while take < n and vim.fn.strdisplaywidth(vim.fn.strcharpart(word, 0, take + 1)) <= room do
          take = take + 1
        end
        out[#out + 1] = vim.fn.strcharpart(word, 0, take)
        word = vim.fn.strcharpart(word, take)
      end
      if cur == "" then
        cur = word
      elseif vim.fn.strdisplaywidth(cur .. " " .. word) <= room then
        cur = cur .. " " .. word
      else
        out[#out + 1] = cur
        cur = word
      end
    end
    for word in line:gmatch("%S+") do
      push(word)
    end
    -- Empty after a cut (a character wider than the room) when the line has rows already.
    if cur ~= "" or #out < start then
      out[#out + 1] = cur
    end
    for i = start, #out do
      out[i] = lead .. out[i]
    end
  end
  return out
end

return M
