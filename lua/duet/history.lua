---@brief Review history (|duet-review-history|): each review handed over (`q`, `O`, and `Q` with
--- annotations) is saved as a markdown file under
--- `stdpath("state")/duet/history/<repo>/`: a small front matter (scope, agent, outcome, date,
--- and `purpose: review` for a walkthrough of changes the agent must not edit) and, after a
--- blank line, the revdiff text of its annotations, byte for byte. Files older than
--- `history.keep_days` days are removed after each write and when |:Duet-history| lists them.
--- `:Duet history` shows one; `:Duet history resend` sends one to the agent again.

local log = require("duet.log")
local util = require("duet.util")

local M = {}

---How the annotations were handed over (`q`, `O`, `Q`), as that step ended: `failed` when the
---owner's on_submit refused them. A send that fails later (the agent exits before it takes the
---prompt) puts them back in the review, and its entry keeps `submit` or `flush`.
---@alias duet.history.Outcome "submit"|"flush"|"discard"|"failed"

---Whose changes a review was of, when it matters to a resend: "review" for a walkthrough of
---changes the user reviews and the agent must not edit (|duet-tools-walkthrough| `purpose`).
---None: the agent's own changes, or any other review.
---@alias duet.history.Purpose "review"

---@class duet.history.Record what record() saves
---@field root string the project's root: the entries of one root share a directory
---@field scope string what was reviewed, e.g. `main...HEAD (2 commits)` or `notes.md`
---@field agent? string the agent's name (default "none")
---@field outcome duet.history.Outcome how the annotations were handed over
---@field text string their revdiff text
---@field time? integer os.time() of the entry (default now)
---@field purpose? duet.history.Purpose saved as `purpose: review` (nil: no key)

---@class duet.history.Entry an entry read back (read(), list())
---@field path string the file
---@field scope string
---@field agent string
---@field outcome string
---@field date string `YYYY-MM-DD HH:MM:SS`, local time
---@field text string the revdiff text, as record() was given it
---@field purpose? duet.history.Purpose the front matter's `purpose` (a value it does not know: nil)

local SECONDS_PER_DAY = 86400

---The directory the history is saved in.
---@return string
function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "duet", "history")
end

---A file-name-safe slug of `text`: each character outside `[%w._-]` an underscore, at most
---`max` bytes, `fallback` when empty.
---@param text string
---@param max integer
---@param fallback string
---@return string
local function slug(text, max, fallback)
  local s = text:gsub("[^%w._-]", "_"):sub(1, max)
  if s == "" or s:match("^%.+$") then
    return fallback
  end
  return s
end

---The directory of the history of the project at `root`: a slug of its name and a hash of the
---root, so projects of the same name do not mix. The root is resolved (symlinks followed, e.g.
---`/tmp` and `/private/tmp` on macOS, so a review saved under git's top level is listed from
---the editor's root), else, when it does not exist, normalized (trailing slashes dropped).
---@param root string
---@return string
function M.repo_dir(root)
  root = vim.uv.fs_realpath(root) or vim.fs.normalize(root)
  if root ~= "/" then
    root = root:gsub("/+$", "")
  end
  local name = slug(vim.fs.basename(root), 40, "root")
  return vim.fs.joinpath(M.dir(), name .. "-" .. vim.fn.sha256(root):sub(1, 8))
end

---One line of front matter: line breaks become spaces.
---@param value string
---@return string
local function one_line(value)
  return (value:gsub("[\r\n]+", " "))
end

---The front matter and the text of an entry, as saved.
---@param entry duet.history.Record
---@param time integer
---@return string
local function render(entry, time)
  local lines = {
    "---",
    "scope: " .. one_line(entry.scope),
    "agent: " .. one_line(entry.agent or "none"),
    "outcome: " .. one_line(entry.outcome),
    "date: " .. os.date("%Y-%m-%d %H:%M:%S", time),
  }
  -- Only the purpose a resend words differently: an entry without the key is resent as before.
  if entry.purpose == "review" then
    lines[#lines + 1] = "purpose: review"
  end
  vim.list_extend(lines, { "---", "", "" })
  return table.concat(lines, "\n") .. entry.text
end

---Create `path` (it must not exist) with `content`, mode 0600.
---@param path string
---@param content string
---@return boolean|nil ok
---@return string|nil err
---@return string|nil code e.g. "EEXIST"
local function create(path, content)
  local fd, open_err, code = vim.uv.fs_open(path, "wx", 384)
  if not fd then
    return nil, open_err, code
  end
  local written, write_err = vim.uv.fs_write(fd, content)
  if not write_err and written ~= #content then
    write_err = ("short write (%d of %d bytes)"):format(written, #content)
  end
  vim.uv.fs_close(fd)
  if write_err then
    vim.uv.fs_unlink(path)
    return nil, write_err
  end
  return true
end

---Save a review handed over, then prune the history (prune()). The file is named after the
---time and the scope, e.g. `20261203-101500-main...HEAD__2_commits_.md`; when that name is
---taken, `~2`, `~3`, … goes before `.md` (`~` is not in a slug, so a scope ending in `-<digits>`
---is not taken for a suffix).
---@param entry duet.history.Record
---@return string|nil path the file written
---@return string|nil err
function M.record(entry)
  vim.validate("entry", entry, "table")
  vim.validate("entry.root", entry.root, "string")
  vim.validate("entry.scope", entry.scope, "string")
  vim.validate("entry.outcome", entry.outcome, "string")
  vim.validate("entry.text", entry.text, "string")
  vim.validate("entry.agent", entry.agent, "string", true)
  vim.validate("entry.purpose", entry.purpose, "string", true)
  local time = entry.time or os.time()
  local dir = M.repo_dir(entry.root)
  local made, mkdir_err = util.mkdir_private(dir)
  if not made then
    return nil, "history: " .. tostring(mkdir_err)
  end
  local base = os.date("%Y%m%d-%H%M%S", time) .. "-" .. slug(entry.scope, 60, "review")
  local content = render(entry, time)
  local path
  for n = 1, 1000 do
    path = vim.fs.joinpath(dir, base .. (n == 1 and "" or ("~" .. n)) .. ".md")
    local ok, err, code = create(path, content)
    if ok then
      -- The entry is saved: a prune that fails is logged, not the record's failure.
      local pruned, prune_err = pcall(M.prune)
      if not pruned then
        log.warn("history: pruning failed: %s", prune_err)
      end
      return path
    end
    if code ~= "EEXIST" then
      return nil, ("history: cannot write %s: %s"):format(path, err)
    end
  end
  return nil, ("history: cannot write %s: too many entries of the same name"):format(path)
end

---Split the text of a history file into its front matter's fields and its revdiff text: a
---first line `---`, the fields (one `key: value` per line), a line `---`, a blank line (none
---before an empty text: an editor may drop it) and the text. Any other line before the first
---`---` after the opening one means the front matter is not closed, e.g. a rule in the text.
---Keys it does not know are ignored, and so is a `purpose` other than "review". Pure.
---@param data string the file's text
---@return { scope: string, agent: string, outcome: string, date: string, text: string, purpose?: duet.history.Purpose }|nil fields
---@return string|nil err "no front matter"
function M.parse(data)
  local head, rest = data:match("^%-%-%-\n(.-\n)%-%-%-\n(.*)$")
  if not head then
    return nil, "no front matter"
  end
  local fields = {}
  for line in head:gmatch("([^\n]*)\n") do
    local key, value = line:match("^(%w+): ?(.*)$")
    if not key then
      return nil, "no front matter"
    end
    fields[key] = value
  end
  return {
    scope = fields.scope or "",
    agent = fields.agent or "none",
    outcome = fields.outcome or "",
    date = fields.date or "",
    purpose = fields.purpose == "review" and "review" or nil,
    text = (rest:gsub("^\n", "", 1)),
  }
end

---Read a history file.
---@param path string
---@return duet.history.Entry|nil entry
---@return string|nil err
function M.read(path)
  local fd, open_err = vim.uv.fs_open(path, "r", 0)
  if not fd then
    return nil, ("history: cannot read %s: %s"):format(path, open_err)
  end
  local stat = vim.uv.fs_fstat(fd)
  local data = stat and vim.uv.fs_read(fd, stat.size, 0) or nil
  vim.uv.fs_close(fd)
  if not data then
    return nil, ("history: cannot read %s"):format(path)
  end
  local fields, err = M.parse(data)
  if not fields then
    return nil, ("history: %s: %s"):format(path, err)
  end
  local entry = fields --[[@as duet.history.Entry]]
  entry.path = path
  return entry
end

---The history files of the directory `dir`, by name.
---@param dir string
---@return string[]
local function files_of(dir)
  local out = {}
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("%.md$") then
      out[#out + 1] = name
    end
  end
  return out
end

---The modification time of `path`, in seconds (fractional), or nil.
---@param path string
---@return number|nil
local function mtime(path)
  local stat = vim.uv.fs_stat(path)
  return stat and (stat.mtime.sec + stat.mtime.nsec / 1e9) or nil
end

---The saved reviews of the project at `root`, newest first: by modification time, so a clock
---set back (e.g. at the end of daylight saving time) does not put new entries below old ones,
---then, for the same time, by the time in the name, the higher ~N suffix and the name. Files
---that cannot be read are left out (logged).
---@param root string
---@return duet.history.Entry[]
function M.list(root)
  local dir = M.repo_dir(root)
  local items = {}
  for _, name in ipairs(files_of(dir)) do
    local path = vim.fs.joinpath(dir, name)
    -- The name starts with the local time, to the second; record() gives ~2, ~3, … to a name
    -- taken.
    items[#items + 1] = {
      name = name,
      time = name:sub(1, 15),
      n = tonumber(name:match("~(%d+)%.md$")) or 1,
      mtime = mtime(path) or 0,
      path = path,
    }
  end
  table.sort(items, function(a, b)
    if a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    if a.time ~= b.time then
      return a.time > b.time
    end
    if a.n ~= b.n then
      return a.n > b.n
    end
    return a.name > b.name
  end)
  local out = {}
  for _, item in ipairs(items) do
    local entry, err = M.read(item.path)
    if entry then
      out[#out + 1] = entry
    else
      log.warn("%s", err)
    end
  end
  return out
end

---Remove the history files (of every project) last modified more than `history.keep_days` days
---before `now`, and the project directories left empty. With `keep_days` 0 nothing is removed.
---Errors are logged.
---@param now? integer os.time() (default now)
---@return integer removed how many files were removed
function M.prune(now)
  local keep_days = require("duet.config").get().history.keep_days
  if keep_days <= 0 then
    return 0
  end
  local cutoff = (now or os.time()) - keep_days * SECONDS_PER_DAY
  local root = M.dir()
  local removed = 0
  for name, kind in vim.fs.dir(root) do
    if kind == "directory" then
      local dir = vim.fs.joinpath(root, name)
      local left = 0
      for _, file in ipairs(files_of(dir)) do
        local path = vim.fs.joinpath(dir, file)
        local t = mtime(path)
        if t and t < cutoff then
          local ok, err = vim.uv.fs_unlink(path)
          if ok then
            removed = removed + 1
          else
            log.warn("history: cannot remove %s: %s", path, err)
            left = left + 1
          end
        else
          left = left + 1
        end
      end
      if left == 0 then
        -- Fails, harmlessly, when the directory holds other files.
        vim.uv.fs_rmdir(dir)
      end
    end
  end
  return removed
end

---How an entry is listed in the picker: `<date>  <scope>  <outcome>, <agent>`.
---@param entry duet.history.Entry
---@return string
local function label(entry)
  return ("%s  %s  %s, %s"):format(entry.date, entry.scope, entry.outcome, entry.agent)
end

---Pick a saved review of the current project, then call `fn` with it.
---@param prompt string
---@param fn fun(entry: duet.history.Entry)
---@return boolean ok
local function pick(prompt, fn)
  M.prune()
  local root = require("duet.terminal").root()
  local entries = M.list(root)
  if #entries == 0 then
    util.notify(("history: no reviews saved for %s"):format(root))
    return true
  end
  vim.ui.select(entries, { prompt = prompt, format_item = label }, function(choice)
    if choice then
      fn(choice)
    end
  end)
  return true
end

---Show a saved review: its file, read-only, through duet.show.
---@param entry duet.history.Entry
function M.show(entry)
  local buf, err = require("duet.show").show({
    title = "history/" .. vim.fs.basename(entry.path),
    path = entry.path,
    focus = true,
  })
  if not buf then
    util.notify(err or "history: cannot show the review", vim.log.levels.ERROR)
  end
end

---Send a saved review's text to the agent again, as a review is sent: the `review.header`
---option, a blank line, the instructions to answer its questions when it has any (and the agent
---has MCP; a text that does not parse has none) and the text. An entry with `purpose` "review"
---(a walkthrough of changes the agent must not edit) is sent as that walkthrough's prompt once
---the agent no longer waits (duet.tools.walkthrough.review_prompt()). A text left pasted but not
---submitted (the agent is asking something) is a warning: Enter in its input box sends it.
---@param entry duet.history.Entry
function M.resend(entry)
  if entry.text == "" then
    util.notify("history: that review has no annotations, nothing sent")
    return
  end
  local prompt
  if entry.purpose == "review" then
    prompt = require("duet.tools.walkthrough").review_prompt(entry.text)
  else
    local deliver = require("duet.review.deliver")
    local records = require("duet.review.format").parse(entry.text)
    prompt = deliver.review_prompt(entry.text, records, deliver.target_agent())
  end
  local ok, err = require("duet").send(prompt, {
    on_done = function(send_err, send_info)
      if send_err and send_info and send_info.pasted then
        util.notify(
          ("history: %s; the review is in the agent's input box: press Enter there to send it"):format(send_err),
          vim.log.levels.WARN
        )
      elseif send_err then
        util.notify("history: sending the review failed: " .. send_err, vim.log.levels.ERROR)
      end
    end,
  })
  if not ok then
    util.notify("history: sending the review failed: " .. tostring(err), vim.log.levels.ERROR)
  end
end

---`:Duet history [resend]`: pick a saved review of the current project and show it, or with
---`resend` send it to the agent again.
---@param args string[]
---@return boolean|nil ok
---@return string|nil err
function M.cmd_history(args)
  if args[1] == nil then
    return pick("Review history", M.show)
  end
  if args[1] == "resend" and args[2] == nil then
    return pick("Resend which review?", M.resend)
  end
  return nil, ("history: unknown argument '%s'"):format(args[1] == "resend" and args[2] or args[1])
end

---Complete `:Duet history`: `resend` as its first word.
---@param arglead string
---@param args? string[] the complete words before it
---@return string[]
function M.complete(arglead, args)
  if args and #args > 0 then
    return {}
  end
  return vim.startswith("resend", arglead) and { "resend" } or {}
end

return M
