---@brief Buffers duet makes for itself (`duet://…`) and the text it puts in them: a unique
--- buffer name, a scratch buffer, the lines of a read-only buffer, text split into lines and
--- word wrap; a file's own buffer loaded without the swap file's prompt. Pure functions where it
--- can; it loads no other duet module.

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

---@class duet.buf.ScratchOpts
---@field name? string the name, made unique (see unique_name()); none when nil
---@field lines? string[] the buffer's lines
---@field filetype? string set last, when not nil or ""
---@field buftype? string default "nofile"
---@field bufhidden? string default "hide"
---@field modifiable? boolean default false

---A new unlisted scratch buffer without a swap file, unmodified, with the given name, lines
---and options. A step that fails (e.g. a filetype plugin) wipes the buffer and raises.
---@param opts? duet.buf.ScratchOpts
---@return integer buf
function M.scratch(opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  local ok, err = pcall(function()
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

-- One augroup per load_file(): a load nested in another's autocommands keeps its own.
local loads = 0

---The buffer of the file at `path`, loaded, as `:edit` loads it but without the swap file's
---ATTENTION prompt: when the file has a swap file (another Neovim edits it, or a session that
---crashed left it), it is answered Quit for this load only (|v:swapchoice| "q"), so the
---buffer stays unloaded, no swap file is made, and the user's own `:edit` asks as ever. A
---buffer duet added for the load is wiped again when it fails. Loaded, the buffer is listed,
---as `:edit` makes it. (`bufload()` gives no such
---choice: it shows the prompt, fails with E325 and makes a new swap file.)
---@param path string absolute
---@return integer|nil buf
---@return string|nil err "swap file", or the error of the load
---@return "swap"|"error"|nil kind
function M.load_file(path)
  local existed = vim.fn.bufexists(path) == 1
  local buf = vim.fn.bufadd(path)
  if vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":p")
  local swap = false
  loads = loads + 1
  local group = vim.api.nvim_create_augroup("duet.buf.load." .. loads, { clear = true })
  -- Only for this file: a file an autocommand of the load opens asks as ever. The event
  -- gives no buffer (ev.buf is 0): its file is <amatch>.
  vim.api.nvim_create_autocmd("SwapExists", {
    group = group,
    callback = function(ev)
      if vim.fn.fnamemodify(ev.match, ":p") == name then
        swap = true
        vim.v.swapchoice = "q"
      end
    end,
  })
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent keepalt keepjumps edit")
  end)
  pcall(vim.api.nvim_del_augroup_by_id, group)
  if not swap and vim.api.nvim_buf_is_loaded(buf) then
    -- Loaded, though an autocommand of the load may have failed: as `:edit`, the file is
    -- there all the same.
    return buf
  end
  if not existed and vim.api.nvim_buf_is_valid(buf) and not vim.api.nvim_buf_is_loaded(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if swap then
    return nil, "swap file", "swap"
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
        local n = vim.fn.strchars(word)
        local take = n
        while take > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(word, 0, take)) > room do
          take = take - 1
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
