---@brief Review annotations: the model and its persistence. A Store holds the annotations of
--- one review, named by a key (see key()), and saves them as JSON under
--- `stdpath("state")/duet/reviews/<key>.json` (mode 0600), a short while after each change
--- and on exit. A new Store with the same key loads them again.
---
--- A review is kept by one editor at a time: two editors with stores of one key do not
--- merge their changes, and the last save wins.

local format = require("duet.review.format")
local log = require("duet.log")
local utf8 = require("duet.utf8")

local M = {}

---@alias duet.Side "+"|"-"|" "

---@class duet.Annotation: duet.AnnotationRecord, duet.AnnotationPlace
---@field id integer unique in its store
---@field file string path relative to the repo root, as shown in the header
---@field file_level boolean
---@field side? duet.Side nil for a file-level annotation
---@field start_line? integer new-file numbers for "+" and " ", old-file numbers for "-"
---@field end_line? integer end of a range, not before start_line; nil when there is none
---@field text string the comment body
---@field created_at integer os.time() when it was added

---@class duet.AnnotationPlace where an annotation goes
---@field file string
---@field file_level? boolean default false
---@field side? duet.Side required unless file_level
---@field start_line? integer required unless file_level
---@field end_line? integer

---@class duet.AnnotationInput: duet.AnnotationPlace
---@field text string

---@class duet.StoreOpts
---@field debounce_ms? integer delay of the save after a change (default 200)

local VERSION = 1
local DEFAULT_DEBOUNCE_MS = 200
local SIDES = { ["+"] = true, ["-"] = true, [" "] = true }

-- Stores with changes not yet written, flushed on VimLeavePre.
---@type table<duet.Store, true>
local dirty = {}
local exit_hook = false

-- The stores open in this editor, by key: Store.new() gives the open one, so two callers
-- of one review share it rather than overwrite each other's file.
---@type table<string, duet.Store>
local opened = {}

-- Makes each temporary file name unique in this process.
local tmp_count = 0

---The directory the stores are saved in.
---@return string
function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "duet", "reviews")
end

---A filename-safe store key for a review of `scope` in the project at `root`: a readable
---slug of the root's name and a hash of both. The root is normalized first (trailing
---slashes dropped, not resolved), so `/p/a/` and `/p/a` give the same key.
---@param root string project root
---@param scope string what is reviewed, e.g. a git range or a document name
---@return string key
function M.key(root, scope)
  assert(type(root) == "string" and type(scope) == "string", "store: key() takes two strings")
  root = vim.fs.normalize(root)
  if root ~= "/" then
    root = root:gsub("/+$", "")
  end
  local slug = vim.fs.basename(root):gsub("[^%w._-]", "_"):sub(1, 40)
  if slug == "" then
    slug = "review"
  end
  return slug .. "-" .. vim.fn.sha256(root .. "\n" .. scope):sub(1, 16)
end

---@param value any
---@return boolean
local function is_line(value)
  return type(value) == "number" and value >= 1 and value == math.floor(value)
end

---Check the place and text of an annotation.
---@param a table
---@return string|nil err
local function check(a)
  if type(a.file) ~= "string" or a.file == "" then
    return "store: annotation needs a file"
  end
  if a.file:find("[\r\n]") then
    return "store: file must not contain a line break"
  end
  -- A path must stay byte-exact to name its file, so it is refused rather than repaired: the
  -- saved review is JSON, which must be valid UTF-8.
  if not utf8.is_valid(a.file) then
    return ("store: file name '%s' is not valid UTF-8, which the saved review must be"):format(utf8.repair(a.file))
  end
  if type(a.text) ~= "string" then
    return "store: annotation text must be a string"
  end
  if a.file_level then
    if a.side ~= nil or a.start_line ~= nil or a.end_line ~= nil then
      return "store: a file-level annotation has no side or lines"
    end
    return nil
  end
  if not SIDES[a.side] then
    return ("store: bad side %s"):format(vim.inspect(a.side))
  end
  if not is_line(a.start_line) then
    return ("store: bad start line %s"):format(vim.inspect(a.start_line))
  end
  if a.end_line ~= nil and not (is_line(a.end_line) and a.end_line >= a.start_line) then
    return ("store: bad end line %s (must not be before line %d)"):format(vim.inspect(a.end_line), a.start_line)
  end
  return nil
end

---The text as the revdiff format keeps it: line ends "\n", no "\r" before them, no
---trailing newlines (parse() would drop one of the last record's), and valid UTF-8 (each invalid
---sequence becomes U+FFFD), so the saved JSON is valid.
---@param text string
---@return string
local function normalize(text)
  return (utf8.repair(text):gsub("\r\n", "\n"):gsub("\r$", ""):gsub("\n+$", ""))
end

---Whether two annotations are on the same place (revdiff's file, line and type).
---@param a duet.Annotation
---@param b duet.AnnotationPlace
---@return boolean
local function same_place(a, b)
  return a.file == b.file
    and a.file_level == (b.file_level == true)
    and a.side == b.side
    and a.start_line == b.start_line
end

---Flush every store with unsaved changes, once Neovim exits.
local function hook_exit()
  if exit_hook then
    return
  end
  exit_hook = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("duet.review.store", { clear = true }),
    callback = function()
      for store in pairs(dirty) do
        local ok, err = store:flush()
        if not ok then
          log.error("%s", err)
        end
      end
    end,
  })
end

---Create `dir` and its parents with mode 0700.
---@param dir string
---@return boolean|nil ok
---@return string|nil err
local function mkdir(dir)
  local ok, result = pcall(vim.fn.mkdir, dir, "p", 448)
  if not ok then
    return nil, (tostring(result):gsub("^Vim:", ""))
  end
  if result == 0 then
    return nil, "mkdir failed"
  end
  return true
end

---Write `content` to `path` with mode 0600, through a temporary file renamed over it.
---@param path string
---@param content string
---@return boolean|nil ok
---@return string|nil err
local function write_atomic(path, content)
  local made, mkdir_err = mkdir(vim.fs.dirname(path))
  if not made then
    return nil, mkdir_err
  end
  tmp_count = tmp_count + 1
  local tmp = ("%s.%d.%d.tmp"):format(path, vim.uv.os_getpid(), tmp_count)
  local fd, open_err = vim.uv.fs_open(tmp, "wx", 384)
  if not fd then
    return nil, open_err
  end
  local written, write_err = vim.uv.fs_write(fd, content)
  if not write_err and written ~= #content then
    write_err = ("short write (%d of %d bytes)"):format(written, #content)
  end
  local synced, sync_err = vim.uv.fs_fsync(fd)
  if not write_err and not synced then
    write_err = sync_err
  end
  vim.uv.fs_close(fd)
  if write_err then
    vim.uv.fs_unlink(tmp)
    return nil, write_err
  end
  local renamed, rename_err = vim.uv.fs_rename(tmp, path)
  if not renamed then
    vim.uv.fs_unlink(tmp)
    return nil, rename_err
  end
  return true
end

---Read and check a saved store.
---@param path string
---@return table|nil data `{ next_id, annotations, dropped }`, nil when there is no file; `dropped`:
---  the file names (repaired for display) of the annotations left out for not being UTF-8
---@return string|nil err
local function read(path)
  if not vim.uv.fs_stat(path) then
    return nil
  end
  local function fail(why)
    return nil, ("store: cannot read %s: %s"):format(path, why)
  end
  local f, open_err = io.open(path, "rb")
  if not f then
    return fail(open_err)
  end
  local content = f:read("*a")
  f:close()
  -- JSON null in a list stays vim.NIL, so a hole in the annotations is not skipped.
  local ok, data = pcall(vim.json.decode, content, { luanil = { object = true } })
  if not ok then
    return fail(data)
  end
  if type(data) ~= "table" or data.version ~= VERSION then
    return fail(("unsupported version %s"):format(vim.inspect(type(data) == "table" and data.version or nil)))
  end
  if type(data.annotations) ~= "table" or not vim.islist(data.annotations) or not is_line(data.next_id) then
    return fail("malformed store")
  end
  local ids, places = {}, {}
  local kept, dropped = {}, {}
  for _, a in ipairs(data.annotations) do
    if type(a) ~= "table" or not is_line(a.id) or a.id >= data.next_id or type(a.created_at) ~= "number" then
      return fail("malformed annotation")
    end
    a.file_level = a.file_level == true
    local err = check(a)
    if err and type(a.file) == "string" and not utf8.is_valid(a.file) then
      -- Saved before duet refused such a name: drop it alone (see Store.new), not the review.
      dropped[#dropped + 1] = utf8.repair(a.file)
    elseif err then
      return fail(err)
    else
      -- Text saved before duet repaired it: in memory as it will be saved.
      a.text = utf8.repair(a.text)
      kept[#kept + 1] = a
    end
    local place = table.concat({ a.file, tostring(a.file_level), a.side or "", a.start_line or 0 }, "\n")
    if ids[a.id] then
      return fail(("duplicate id %d"):format(a.id))
    end
    if places[place] then
      return fail(("two annotations at one place in %s"):format(a.file))
    end
    ids[a.id], places[place] = true, true
  end
  data.annotations, data.dropped = kept, dropped
  return data
end

---@class duet.Store
---@field key string
---@field private file string
---@field private debounce_ms integer
---@field private items duet.Annotation[]
---@field private next_id integer
---@field private timer? uv.uv_timer_t
---@field private warned boolean
local Store = {}
Store.__index = Store
M.Store = Store

---Open the store named `key`, loading what was saved under it. A store already open under
---`key` in this editor is returned as it is (`opts` then apply only to the first). Throws on
---a key that is not filename-safe (a programmer error: use key()). Another editor's store
---of the same key is not seen: the last save wins.
---@param key string
---@param opts? duet.StoreOpts
---@return duet.Store|nil store
---@return string|nil err the saved file cannot be read (it is left alone)
function Store.new(key, opts)
  assert(type(key) == "string" and key:match("^[%w._-]+$"), "store: key must match [%w._-]+")
  if opened[key] then
    return opened[key]
  end
  opts = opts or {}
  local self = setmetatable({
    key = key,
    file = vim.fs.joinpath(M.dir(), key .. ".json"),
    debounce_ms = opts.debounce_ms or DEFAULT_DEBOUNCE_MS,
    items = {},
    next_id = 1,
    warned = false,
  }, Store)
  local data, err = read(self.file)
  if err then
    return nil, err
  end
  if data then
    self.items, self.next_id = data.annotations, data.next_id
    if #data.dropped > 0 then
      local msg = ("store: %s: left out %d annotation(s) on files whose names are not valid UTF-8: %s"):format(
        self.file,
        #data.dropped,
        table.concat(data.dropped, ", ")
      )
      log.warn("%s", msg)
      require("duet.util").notify(msg, vim.log.levels.WARN)
    end
  end
  opened[key] = self
  return self
end

---The file the store is saved in.
---@return string
function Store:path()
  return self.file
end

---Write the store now. An empty store is written too, so its next id is kept. The JSON is valid
---UTF-8: a file name that is not is refused (check()), and text is repaired (U+FFFD); encode()
---repairs any other string as a last guard.
---@private
---@return boolean|nil ok
---@return string|nil err
function Store:write()
  local content = utf8.encode({
    version = VERSION,
    key = self.key,
    next_id = self.next_id,
    annotations = self.items,
  })
  local ok, err = write_atomic(self.file, content)
  if not ok then
    return nil, ("store: cannot write %s: %s"):format(self.file, err)
  end
  return true
end

---Record a change and (re)start the timed save.
---@private
function Store:changed()
  dirty[self] = true
  hook_exit()
  if not self.timer then
    self.timer = assert(vim.uv.new_timer())
  end
  self.timer:stop()
  self.timer:start(self.debounce_ms, 0, function()
    vim.schedule(function()
      if not dirty[self] then
        return
      end
      local ok, err = self:flush()
      if not ok then
        ---@cast err string
        log.warn("%s", err)
        if not self.warned then
          self.warned = true
          require("duet.util").notify(err, vim.log.levels.WARN)
        end
      end
    end)
  end)
end

---Write unsaved changes now and cancel the timed save.
---@return boolean|nil ok
---@return string|nil err the changes stay unsaved
function Store:flush()
  if self.timer then
    self.timer:stop()
  end
  if not dirty[self] then
    return true
  end
  local ok, err = self:write()
  if not ok then
    return nil, err
  end
  dirty[self] = nil
  self.warned = false
  return true
end

---Flush, stop the timer and, once saved, let go of the store: the next Store.new() with its
---key loads it from the file again. Use that new store rather than this one.
---@return boolean|nil ok
---@return string|nil err
function Store:close()
  local ok, err = self:flush()
  if self.timer then
    self.timer:close()
    self.timer = nil
  end
  -- Unsaved changes keep it open, so the next Store.new() gets them and exit retries.
  if ok and opened[self.key] == self then
    opened[self.key] = nil
  end
  return ok, err
end

---@private
---@param id integer
---@return integer|nil index
function Store:index(id)
  for i, a in ipairs(self.items) do
    if a.id == id then
      return i
    end
  end
  return nil
end

---Add an annotation. One already at the same place (file, side and start line, or the
---file for a file-level one) is replaced, as in revdiff: its text and end line change,
---its id stays.
---@param input duet.AnnotationInput
---@return duet.Annotation|nil annotation a copy
---@return string|nil err bad input
function Store:add(input)
  if type(input) ~= "table" then
    return nil, "store: annotation must be a table"
  end
  local err = check(input)
  if err then
    return nil, err
  end
  local text = normalize(input.text)
  for _, a in ipairs(self.items) do
    if same_place(a, input) then
      a.text, a.end_line = text, input.end_line
      self:changed()
      return (vim.deepcopy(a))
    end
  end
  ---@type duet.Annotation
  local a = {
    id = self.next_id,
    file = input.file,
    file_level = input.file_level == true,
    side = input.side,
    start_line = input.start_line,
    end_line = input.end_line,
    text = text,
    created_at = os.time(),
  }
  self.next_id = self.next_id + 1
  self.items[#self.items + 1] = a
  self:changed()
  return (vim.deepcopy(a))
end

---Change the text, start line or end line of an annotation. `end_line = false` removes the
---range. A start line is for a line annotation (not a file-level one), e.g. when the lines
---above it change; it must not be the place of another annotation.
---@param id integer
---@param fields { text?: string, start_line?: integer, end_line?: integer|false }
---@return duet.Annotation|nil annotation a copy
---@return string|nil err no such annotation, bad fields, or another annotation at the new place
function Store:update(id, fields)
  local i = self:index(id)
  if not i then
    return nil, ("store: no annotation %s"):format(vim.inspect(id))
  end
  if type(fields) ~= "table" then
    return nil, "store: fields must be a table"
  end
  for name in pairs(fields) do
    if name ~= "text" and name ~= "start_line" and name ~= "end_line" then
      return nil, ("store: cannot update field '%s'"):format(tostring(name))
    end
  end
  local new = vim.deepcopy(self.items[i])
  if fields.text ~= nil then
    new.text = fields.text
  end
  if fields.start_line ~= nil then
    new.start_line = fields.start_line
  end
  if fields.end_line == false then
    new.end_line = nil
  elseif fields.end_line ~= nil then
    new.end_line = fields.end_line
  end
  local err = check(new)
  if err then
    return nil, err
  end
  for j, a in ipairs(self.items) do
    if j ~= i and same_place(a, new) then
      return nil, ("store: another annotation is at %s:%d"):format(new.file, new.start_line)
    end
  end
  new.text = normalize(new.text)
  self.items[i] = new
  self:changed()
  return (vim.deepcopy(new))
end

---Delete an annotation.
---@param id integer
---@return boolean deleted false when there is no such annotation
function Store:delete(id)
  local i = self:index(id)
  if not i then
    return false
  end
  table.remove(self.items, i)
  self:changed()
  return true
end

---@param id integer
---@return duet.Annotation|nil annotation a copy
function Store:get(id)
  local i = self:index(id)
  return i and vim.deepcopy(self.items[i]) or nil
end

---The annotations, sorted as format() writes them.
---@param file? string only those of this file
---@return duet.Annotation[] copies
function Store:list(file)
  local out = {}
  for _, a in ipairs(self.items) do
    if file == nil or a.file == file then
      out[#out + 1] = vim.deepcopy(a)
    end
  end
  return format.sorted(out)
end

---@return integer
function Store:count()
  return #self.items
end

---The files with annotations, in the order format() writes them.
---@return string[]
function Store:files()
  local out, seen = {}, {}
  for _, a in ipairs(self:list()) do
    if not seen[a.file] then
      seen[a.file] = true
      out[#out + 1] = a.file
    end
  end
  return out
end

---Remove every annotation and the saved file, at once.
---@return boolean|nil ok
---@return string|nil err
function Store:clear()
  self.items = {}
  if self.timer then
    self.timer:stop()
  end
  local _, unlink_err, code = vim.uv.fs_unlink(self.file)
  if unlink_err and code ~= "ENOENT" then
    dirty[self] = true
    return nil, ("store: cannot remove %s: %s"):format(self.file, unlink_err)
  end
  dirty[self] = nil
  return true
end

return M
