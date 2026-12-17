---@brief The terminal title (#535): with `title.enabled`, Neovim's 'title' and 'titlestring' show
--- the agent status of this Neovim and a short title of the agent's task, `<icon> <task>`, which a
--- terminal such as Ghostty shows as its tab title. The session shown is the most urgent of all
--- sessions, side sessions left out (M.URGENCY; among those with the same status, the one whose status changed last). The
--- task is the title the agent sets on its own terminal (`b:term_title`, OSC 0/2) without its
--- leading spinner, else `<agent> · <project folder>`, and the text is cut with `…` at
--- `title.width` display cells. duet takes the options over while a session is left (running, or
--- exited with its terminal open) and puts the user's values back once none is. A change the user
--- makes meanwhile is the value put back (OptionSet). No event tells of a change of `b:term_title`,
--- so while duet holds the title it reads it again every second (util.poll); a status change
--- (duet.status's "changed") and a terminal that opens update it at once. duet.setup() loads this
--- module only when the option is on, or was on. See |duet-title|.

local M = {}

---The statuses from the most urgent to the least.
---@type duet.Status[]
M.URGENCY = { "needs_you", "done", "exited", "busy", "idle", "running", "starting" }

-- How often the title is read again while duet holds it, in ms.
local INTERVAL_MS = 1000

-- Neovim's own `b:term_title` of a terminal job starts as its first buffer name.
local DEFAULT_PREFIX = "term://"

local ELLIPSIS = "…"

---@type table<string, integer>
local rank = {}
for i, status in ipairs(M.URGENCY) do
  rank[status] = i
end

---A session to choose from (M.pick()).
---@class duet.title.Entry
---@field status duet.Status
---@field at? number when its status last changed (vim.uv.hrtime()); nil: not since this module listens

---The index of the entry to show: the most urgent status (M.URGENCY), among those the one that
---changed last, then the first in the list. Nil for an empty list.
---@param entries duet.title.Entry[]
---@return integer|nil
function M.pick(entries)
  local best
  for i, entry in ipairs(entries) do
    if not best then
      best = i
    else
      local a, b = rank[entry.status] or #M.URGENCY + 1, rank[entries[best].status] or #M.URGENCY + 1
      if a < b or (a == b and (entry.at or -1) > (entries[best].at or -1)) then
        best = i
      end
    end
  end
  return best
end

---Whether a character is a letter or a digit: an ASCII one (not by 'iskeyword', which
---charclass() reads below 256), else Vim's word class (2) or a class of its own (CJK, kana,
---hangul: 0x3000 and up). Punctuation, symbols, emoji and braille are not.
---@param char string one character
---@return boolean
local function is_word(char)
  if #char == 1 then
    return char:match("%w") ~= nil
  end
  local class = vim.fn.charclass(char)
  return class == 2 or class >= 0x3000
end

---Whether a character is white space: ASCII, or Unicode's (a no-break space: class 0).
---@param char string one character
---@return boolean
local function is_space(char)
  if #char == 1 then
    return char:match("%s") ~= nil
  end
  return vim.fn.charclass(char) == 0
end

---A terminal title as a task: control characters and runs of white space made one space, and
---each leading run of characters that are not letters or digits (a spinner: `◐`, `✳`, `⠂`)
---cut when white space follows it. A title of such characters and spaces only is "".
---@param title string
---@return string
function M.strip(title)
  local chars = {}
  for _, char in ipairs(vim.fn.split((title:gsub("%c", " ")), "\\zs")) do
    local space = is_space(char)
    if not (space and (#chars == 0 or chars[#chars] == " ")) then
      chars[#chars + 1] = space and " " or char
    end
  end
  if chars[#chars] == " " then
    chars[#chars] = nil
  end
  local start = 1
  while true do
    local i = start
    while i <= #chars and chars[i] ~= " " and not is_word(chars[i]) do
      i = i + 1
    end
    if i > #chars then
      return ""
    elseif i == start or chars[i] ~= " " then
      return table.concat(chars, "", start)
    end
    start = i + 1
  end
end

---Whether a terminal title is Neovim's own for the job, not one the agent set: empty, or its
---first buffer name (`term://…`), or the buffer's name now.
---@param title string|nil
---@param name? string the buffer's name
---@return boolean
function M.is_default(title, name)
  return title == nil or title == "" or vim.startswith(title, DEFAULT_PREFIX) or title == name
end

---What a session's task reads.
---@class duet.title.TaskInfo
---@field term_title? string the terminal's `b:term_title`
---@field name? string the terminal buffer's name
---@field agent string the agent's name
---@field root string the session's project root

---The task of a session: the agent's terminal title without its spinner, else (no title of the
---agent's, or nothing left) `<agent> · <project folder>`.
---@param info duet.title.TaskInfo
---@return string
function M.task(info)
  if not M.is_default(info.term_title, info.name) then
    local task = M.strip(info.term_title)
    if task ~= "" then
      return task
    end
  end
  return ("%s · %s"):format(info.agent, vim.fs.basename(vim.fs.normalize(info.root)))
end

---`<icon> <task>` in at most `width` display cells (strdisplaywidth): the task cut with `…`
---when it does not fit. An empty icon: the task alone. An icon too wide for anything after it:
---the icon alone.
---@param icon string
---@param task string
---@param width integer
---@return string
function M.text(icon, task, width)
  local head = icon == "" and "" or icon .. " "
  local room = width - vim.fn.strdisplaywidth(head)
  if vim.fn.strdisplaywidth(task) <= room then
    return head .. task
  elseif room < 1 then
    return icon
  end
  local room_task = room - vim.fn.strdisplaywidth(ELLIPSIS)
  local cut, used = {}, 0
  for _, char in ipairs(vim.fn.split(task, "\\zs")) do
    local w = vim.fn.strdisplaywidth(char)
    if used + w > room_task then
      break
    end
    cut[#cut + 1] = char
    used = used + w
  end
  return head .. vim.trim(table.concat(cut)) .. ELLIPSIS
end

---`text` as a 'titlestring' that shows it as is: each `%` doubled.
---@param text string
---@return string
function M.escape(text)
  return (text:gsub("%%", "%%%%"))
end

-- The user's 'title' and 'titlestring' while duet holds them, nil otherwise.
---@type { title: boolean, titlestring: string }|nil
local held

-- duet is setting an option: its OptionSet is not the user's.
local setting = false

-- When each session's status last changed, by session id.
---@type table<string, number>
local changed_at = {}

---@type duet.Poll|nil
local poll

---@type integer|nil
local augroup

---Set an option of duet's, unless it has that value: not taken for the user's (OptionSet).
---@param name "title"|"titlestring"
---@param value boolean|string
local function set(name, value)
  if vim.o[name] == value then
    return
  end
  setting = true
  local ok, err = pcall(function()
    vim.o[name] = value
  end)
  setting = false
  if not ok then
    error(err, 0)
  end
end

---Put the user's options back and stop reading the title.
local function release()
  if poll then
    poll:cancel()
    poll = nil
  end
  if not held then
    return
  end
  local user = held
  held = nil
  set("titlestring", user.titlestring)
  set("title", user.title)
end

local function start_poll()
  if poll and poll:pending() then
    return
  end
  poll = require("duet.util").poll(nil, function()
    -- A failed update is logged, and the poll goes on: it alone puts the title back after a
    -- release that changes no status.
    local ok, err = pcall(M.update)
    if not ok then
      require("duet.log").error("title: update failed: %s", err)
    end
    return held == nil
  end, function() end, { later = true, interval_ms = INTERVAL_MS, name = "title" })
end

---The task of a session, from its terminal.
---@param session duet.Session
---@return string
local function task_of(session)
  local buf = session.buf
  local valid = buf and vim.api.nvim_buf_is_valid(buf)
  return M.task({
    term_title = valid and vim.b[buf].term_title or nil,
    name = valid and vim.api.nvim_buf_get_name(buf) or nil,
    agent = session.agent.name,
    root = session.root,
  })
end

---Set the title from the sessions now, or put the user's back when the option is off or no
---session is left.
function M.update()
  local opts = require("duet.config").get().title
  local list = {}
  if opts.enabled and package.loaded["duet.terminal"] then
    list = require("duet.terminal").list({ side = false })
  end
  if #list == 0 then
    release()
    return
  end
  local status = require("duet.status")
  local entries = {}
  local alive = {}
  for i, session in ipairs(list) do
    entries[i] = { status = status.get(session), at = changed_at[session.id] }
    alive[session.id] = true
  end
  for id in pairs(changed_at) do
    if not alive[id] then
      changed_at[id] = nil
    end
  end
  local i = assert(M.pick(entries))
  local text = M.text(opts.icons[entries[i].status] or "", task_of(list[i]), opts.width)
  if not held then
    held = { title = vim.o.title, titlestring = vim.o.titlestring }
  end
  set("title", true)
  set("titlestring", M.escape(text))
  start_poll()
end

---Listen to the sessions (once) and update the title: duet.setup() calls it when the option is
---on, and again after a setup() that turned it off, which puts the user's title back.
function M.setup()
  if not augroup then
    augroup = vim.api.nvim_create_augroup("duet.title", { clear = true })
    vim.api.nvim_create_autocmd("TermOpen", {
      group = augroup,
      desc = "duet: the terminal title, for a session that starts",
      callback = function()
        vim.schedule(M.update)
      end,
    })
    vim.api.nvim_create_autocmd("OptionSet", {
      group = augroup,
      pattern = { "title", "titlestring" },
      desc = "duet: the user's title, put back when no session is left",
      callback = function(args)
        if held and not setting then
          held[args.match] = vim.o[args.match]
        end
      end,
    })
    require("duet.status").on("changed", function(data)
      changed_at[data.session_id] = vim.uv.hrtime()
      M.update()
    end)
  end
  M.update()
end

return M
