---@brief Review annotations: the model and its persistence. A Store holds the annotations of
--- one review, named by a key (see key()), and saves them as JSON under
--- `stdpath("state")/duet/reviews/<key>.json` (mode 0600), a short while after each change
--- and on exit. A new Store with the same key loads them again.
---
--- Two editors may keep one review: before a save, before clear() and when a review is opened
--- again (Store.new() of a key already open), a Store checks whether its file changed since it
--- last read or wrote it (its mtime, size and inode), and if so merges what is there with its own
--- changes (duet.review.store.merge: this editor's version wins a conflict) rather than overwrite
--- it. Each annotation is saved with a `uid`, the same in every editor, which the merge goes by;
--- ids are each editor's own and never change for an annotation it holds. The check and the write that follows are not locked: a save by another editor in that
--- instant can still be lost.
---
--- A note (duet.notes) also keeps `saved`, its place and lines in the file on disk as last known,
--- and `stale`, set while those lines are not found there (duet.notes.drift); a review's
--- annotations have neither. Both are derived data: a malformed one in a saved file is dropped
--- from its annotation (logged), not a failure of the store.

local format = require("duet.review.format")
local log = require("duet.log")
local merge = require("duet.review.store.merge")
local utf8 = require("duet.utf8")

local M = {}

---@alias duet.Side "+"|"-"|" "

---@class duet.Annotation: duet.AnnotationRecord, duet.AnnotationPlace
---@field id integer unique in its store; local to this editor (another editor's ids may differ)
---@field uid string unique across editors, never changed: what tells versions of it apart in a merge
---@field file string path relative to the repo root, as shown in the header
---@field file_level boolean
---@field side? duet.Side nil for a file-level annotation
---@field start_line? integer new-file numbers for "+" and " ", old-file numbers for "-"
---@field end_line? integer end of a range, not before start_line; nil when there is none
---@field text string the comment body
---@field created_at integer os.time() when it was added
---@field saved? duet.AnnotationSaved a note's place and lines in its file on disk as last known
---@field stale? true a note whose saved lines were not found in its file at the last check

---A note's place and the text of its lines in its file on disk, as last known (duet.notes.drift).
---@class duet.AnnotationSaved
---@field start_line integer
---@field end_line? integer not before start_line; nil when there is no range
---@field lines string[] the text of its lines, one per line of its place, not empty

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
---@field dir? string the directory the store's file goes in (default M.dir())

local VERSION = 1
local DEFAULT_DEBOUNCE_MS = 200
local SIDES = { ["+"] = true, ["-"] = true, [" "] = true }
-- The fields update() changes.
local UPDATABLE = { text = true, start_line = true, end_line = true, saved = true, stale = true }

-- Stores with changes not yet written, flushed on VimLeavePre.
---@type table<duet.Store, true>
local dirty = {}
local exit_hook = false
-- Set once Neovim exits (VimLeavePre): no messages then, only the log.
local exiting = false

-- Makes each uid unique in this process.
local uid_count = 0

---A new annotation uid, unique across editors: the time, this process and a counter.
---@return string
local function new_uid()
  uid_count = uid_count + 1
  return ("%.0f-%d-%d"):format(vim.uv.hrtime(), vim.uv.os_getpid(), uid_count)
end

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

---Check a note's `saved` and `stale` (see duet.AnnotationSaved), when present.
---@param a table
---@return string|nil err
local function check_saved(a)
  if a.stale ~= nil and a.stale ~= true then
    return ("store: bad stale %s (must be true or absent)"):format(vim.inspect(a.stale))
  end
  local saved = a.saved
  if saved == nil then
    return nil
  end
  if type(saved) ~= "table" then
    return "store: saved must be a table"
  end
  if not is_line(saved.start_line) then
    return ("store: bad saved start line %s"):format(vim.inspect(saved.start_line))
  end
  if saved.end_line ~= nil and not (is_line(saved.end_line) and saved.end_line >= saved.start_line) then
    return ("store: bad saved end line %s"):format(vim.inspect(saved.end_line))
  end
  local lines = saved.lines
  if type(lines) ~= "table" or not vim.islist(lines) or #lines == 0 then
    return "store: saved lines must be a list of strings, not empty"
  end
  for _, line in ipairs(lines) do
    if type(line) ~= "string" then
      return "store: saved lines must be a list of strings, not empty"
    end
  end
  return nil
end

---A copy of `saved` as the store keeps it: each line valid UTF-8 (U+FFFD for an invalid
---sequence), so the saved JSON is valid.
---@param saved duet.AnnotationSaved
---@return duet.AnnotationSaved
local function repair_saved(saved)
  return {
    start_line = saved.start_line,
    end_line = saved.end_line,
    lines = vim.tbl_map(utf8.repair, saved.lines),
  }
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
  if a.file_level ~= nil and type(a.file_level) ~= "boolean" then
    return ("store: bad file_level %s (must be a boolean)"):format(vim.inspect(a.file_level))
  end
  if a.file_level then
    if a.side ~= nil or a.start_line ~= nil or a.end_line ~= nil then
      return "store: a file-level annotation has no side or lines"
    end
    if a.saved ~= nil or a.stale ~= nil then
      return "store: a file-level annotation has no saved lines and is never stale"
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
  return check_saved(a)
end

---The text as the revdiff format keeps it: line ends "\n", no "\r" before them, no
---trailing newlines (parse() would drop one of the last record's), and valid UTF-8 (each invalid
---sequence becomes U+FFFD), so the saved JSON is valid.
---@param text string
---@return string
local function normalize(text)
  return (utf8.repair(text):gsub("\r\n", "\n"):gsub("\r$", ""):gsub("\n+$", ""))
end

local place_key = merge.place_key

---@class duet.review.StoreSignature what tells that a store's file changed: its stat
---@field sec integer mtime
---@field nsec integer
---@field size integer
---@field ino integer

---The signature of a file from its stat.
---@param stat? uv.fs_stat.result
---@return duet.review.StoreSignature|nil sig nil without a file
local function signature(stat)
  if not stat then
    return nil
  end
  return { sec = stat.mtime.sec, nsec = stat.mtime.nsec, size = stat.size, ino = stat.ino }
end

---@param a? duet.review.StoreSignature
---@param b? duet.review.StoreSignature
---@return boolean
local function same_signature(a, b)
  if a == nil or b == nil then
    return a == b
  end
  return a.sec == b.sec and a.nsec == b.nsec and a.size == b.size and a.ino == b.ino
end

---Copies of `items`, by uid: the base of a later merge.
---@param items duet.Annotation[]
---@return table<string, duet.Annotation>
local function by_uid_copy(items)
  local out = {}
  for _, a in ipairs(items) do
    out[a.uid] = vim.deepcopy(a)
  end
  return out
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
      exiting = true
      for store in pairs(dirty) do
        local ok, err = store:flush()
        if not ok then
          log.error("%s", err)
        end
      end
    end,
  })
end

---Write `content` to `path` with mode 0600, through a temporary file renamed over it.
---@param path string
---@param content string
---@return uv.fs_stat.result|nil stat the written file's, taken before the rename; nil on failure
---@return string|nil err
local function write_atomic(path, content)
  local made, mkdir_err = require("duet.util").mkdir_private(vim.fs.dirname(path))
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
  local stat, stat_err = vim.uv.fs_fstat(fd)
  if not write_err and not stat then
    write_err = stat_err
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
  return stat
end

---Read and check a saved store.
---@param path string
---@return table|nil data `{ next_id, annotations, dropped }`, nil when there is no file; `dropped`:
---  the file names (repaired for display) of the annotations left out for not being UTF-8
---@return string|nil err
---@return uv.fs_stat.result|nil stat the file's, taken before it was read
local function read(path)
  local stat = vim.uv.fs_stat(path)
  if not stat then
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
  local ids, places, uids = {}, {}, {}
  local kept, dropped = {}, {}
  for _, a in ipairs(data.annotations) do
    if
      type(a) ~= "table"
      or not is_line(a.id)
      or a.id >= data.next_id
      or type(a.created_at) ~= "number"
      or (a.uid ~= nil and (type(a.uid) ~= "string" or a.uid == ""))
    then
      return fail("malformed annotation")
    end
    a.file_level = a.file_level == true
    -- Derived data: a malformed one is dropped from its annotation, not the store.
    if a.saved ~= nil or a.stale ~= nil then
      local why = a.file_level and "a file-level annotation" or check_saved(a)
      if why then
        log.debug("store: %s: dropped the saved lines of annotation %s: %s", path, tostring(a.id), why)
        a.saved, a.stale = nil, nil
      end
    end
    local err = check(a)
    if err and type(a.file) == "string" and not utf8.is_valid(a.file) then
      -- Saved before duet refused such a name: drop it alone (see Store.new), not the review.
      dropped[#dropped + 1] = utf8.repair(a.file)
    elseif err then
      return fail(err)
    else
      -- Text saved before duet repaired it: in memory as it will be saved.
      a.text = utf8.repair(a.text)
      if a.saved then
        a.saved = repair_saved(a.saved)
      end
      -- Saved before annotations had a uid: one every editor derives alike from the fields that
      -- never change, so the next merge still knows it.
      if a.uid == nil then
        a.uid = ("legacy-%d-%s-%s"):format(a.id, tostring(a.created_at), vim.fn.sha256(a.file):sub(1, 12))
      end
      if uids[a.uid] then
        return fail(("duplicate uid %s"):format(a.uid))
      end
      uids[a.uid] = true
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
  return data, nil, stat
end

---@class duet.Store
---@field key string
---@field private file string
---@field private debounce_ms integer
---@field private items duet.Annotation[] in the order they were added (the saved order)
---@field private by_id table<integer, duet.Annotation> the same records, by id
---@field private by_place table<string, duet.Annotation> the same records, by place_key()
---@field private next_id integer
---@field private timer? uv.uv_timer_t
---@field private warned boolean
---@field private sig? duet.review.StoreSignature the file's when last read or written; nil: none
---@field private base table<string, duet.Annotation> by uid: the annotations then (copies)
---@field private listeners table<integer, fun()> on_merge() callbacks, by a counter
---@field private listener_count integer
local Store = {}
Store.__index = Store
M.Store = Store

---Open the store named `key`, loading what was saved under it. A store already open under
---`key` in this editor is returned (`opts` then apply only to the first), once it has taken in
---what another editor saved under `key` since (refresh(); a file that cannot be read is
---logged, and the store returned as it is). Throws on a key that is not filename-safe (a
---programmer error: use key()).
---@param key string
---@param opts? duet.StoreOpts
---@return duet.Store|nil store
---@return string|nil err the saved file cannot be read (it is left alone)
function Store.new(key, opts)
  assert(type(key) == "string" and key:match("^[%w._-]+$"), "store: key must match [%w._-]+")
  local open = opened[key]
  if open then
    local ok, err = open:refresh()
    if not ok then
      log.warn("%s", err)
    elseif dirty[open] then
      open:changed()
    end
    return open
  end
  opts = opts or {}
  local self = setmetatable({
    key = key,
    file = vim.fs.joinpath(opts.dir or M.dir(), key .. ".json"),
    debounce_ms = opts.debounce_ms or DEFAULT_DEBOUNCE_MS,
    items = {},
    by_id = {},
    by_place = {},
    next_id = 1,
    warned = false,
    base = {},
    listeners = {},
    listener_count = 0,
  }, Store)
  local data, err, stat = read(self.file)
  if err then
    return nil, err
  end
  if data then
    self.items, self.next_id = data.annotations, data.next_id
    for _, a in ipairs(self.items) do
      self.by_id[a.id], self.by_place[place_key(a)] = a, a
    end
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
  self.sig, self.base = signature(stat), by_uid_copy(self.items)
  opened[key] = self
  return self
end

---The file the store is saved in.
---@return string
function Store:path()
  return self.file
end

---Call `fn` (no arguments) after each merge that took annotations from another editor's save
---(refresh()), on a later turn of the main loop, e.g. to draw them. An error in `fn` is logged.
---@param fn fun()
---@return fun() off stops `fn`
function Store:on_merge(fn)
  self.listener_count = self.listener_count + 1
  local n = self.listener_count
  self.listeners[n] = fn
  return function()
    self.listeners[n] = nil
  end
end

---Whether the merged annotations are not what the file holds, so they must be saved. Ids, the
---order and the next id are this editor's own and do not count.
---@param items duet.Annotation[]
---@param theirs? { annotations: duet.Annotation[], next_id: integer } the file; nil: none
---@return boolean
local function differs_from(items, theirs)
  if not theirs then
    return #items > 0
  end
  return not merge.same_content(items, theirs.annotations)
end

---Show a warning, unless Neovim exits (a message would only hold it up then), and log it with
---the store's file. The message leaves the file out: its long path would make it wrap and wait
---for Enter.
---@param file string
---@param msg string
local function warn(file, msg)
  log.warn("%s (%s)", msg, file)
  if not exiting then
    require("duet.util").notify(msg, vim.log.levels.WARN)
  end
end

---Take in what another editor saved in the store's file since this store last read or wrote it.
---When the file's signature (mtime, size, inode) is unchanged, nothing is read. Otherwise its
---annotations are merged with this store's (duet.review.store.merge): a change made on one side
---is taken, and when both changed one annotation (or annotated one place), this store's version
---is kept, with a warning; so is one deleted here that the other editor changed. A merge whose
---result is not what the file holds leaves the store with unsaved changes; one that took
---something from the file runs the on_merge() callbacks.
---@return boolean|nil ok
---@return string|nil err the file changed and cannot be read: the store is left as it was, and
---  must not overwrite the file
function Store:refresh()
  return self:sync(false)
end

---refresh(), for clear() too (`clearing`: the annotations this store held were just removed, and
---a warning says so).
---@private
---@param clearing boolean
---@return boolean|nil ok
---@return string|nil err
function Store:sync(clearing)
  if same_signature(signature(vim.uv.fs_stat(self.file)), self.sig) then
    return true
  end
  local data, err, stat = read(self.file)
  if err then
    local prefix = ("store: cannot read %s: "):format(self.file)
    local why = vim.startswith(err, prefix) and err:sub(#prefix + 1) or err
    return nil, ("store: %s changed on disk and cannot be read: %s"):format(self.file, why)
  end
  if data and #data.dropped > 0 then
    log.warn("store: %s: left out %d annotation(s) on files whose names are not valid UTF-8", self.file, #data.dropped)
  end
  local theirs = data and { annotations = data.annotations, next_id = data.next_id } or nil
  local result = merge.merge(self.base, self.items, theirs, self.next_id)
  self.items, self.next_id, self.by_id, self.by_place = result.items, result.next_id, {}, {}
  for _, a in ipairs(self.items) do
    self.by_id[a.id], self.by_place[place_key(a)] = a, a
  end
  self.sig, self.base = signature(stat), by_uid_copy(theirs and theirs.annotations or {})
  if differs_from(self.items, theirs) then
    dirty[self] = true
    hook_exit()
  end
  log.debug(
    "store: %s changed on disk: added %d, changed %d, removed %d, conflicts %d, dropped %d",
    self.file,
    result.added,
    result.changed,
    result.removed,
    result.conflicts,
    result.dropped
  )
  if result.conflicts > 0 then
    warn(
      self.file,
      ("review: %d annotation(s) changed both in this editor and in another one: this editor's version kept"):format(
        result.conflicts
      )
    )
  end
  if result.dropped > 0 and clearing then
    warn(
      self.file,
      ("review: %d removed annotation(s) had been changed in another editor: those changes are removed too"):format(
        result.dropped
      )
    )
  elseif result.dropped > 0 then
    warn(
      self.file,
      ("review: %d annotation(s) deleted in this editor had been changed in another one: still deleted"):format(
        result.dropped
      )
    )
  end
  if result.added + result.changed + result.removed > 0 then
    vim.schedule(function()
      for _, fn in pairs(self.listeners) do
        local ok, fn_err = pcall(fn)
        if not ok then
          log.error("store: an on_merge callback failed: %s", fn_err)
        end
      end
    end)
  end
  return true
end

---Write the store now, once it has taken in another editor's changes (refresh()). An empty store
---is written too, so its next id is kept. The JSON is valid UTF-8: a file name that is not is
---refused (check()), and text is repaired (U+FFFD); encode() repairs any other string as a last
---guard.
---@private
---@return boolean|nil ok
---@return string|nil err
function Store:write()
  local refreshed, refresh_err = self:refresh()
  if not refreshed then
    return nil, refresh_err
  end
  local content = utf8.encode({
    version = VERSION,
    key = self.key,
    next_id = self.next_id,
    annotations = self.items,
  })
  local stat, err = write_atomic(self.file, content)
  if not stat then
    return nil, ("store: cannot write %s: %s"):format(self.file, err)
  end
  -- The written file's own stat, not the path's now: a save by another editor right after the
  -- rename is not taken for this one.
  self.sig, self.base = signature(stat), by_uid_copy(self.items)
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
  local existing = self.by_place[place_key(input)]
  if existing then
    existing.text, existing.end_line = text, input.end_line
    self:changed()
    return (vim.deepcopy(existing))
  end
  ---@type duet.Annotation
  local a = {
    id = self.next_id,
    uid = new_uid(),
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
  self.by_id[a.id], self.by_place[place_key(a)] = a, a
  self:changed()
  return (vim.deepcopy(a))
end

---Change the text, start line or end line of an annotation, or a note's `saved` and `stale`.
---`end_line = false` removes the range, `saved = false` the saved lines, `stale = false` the
---mark. A start line is for a line annotation (not a file-level one), e.g. when the lines
---above it change; it must not be the place of another annotation.
---@param id integer
---@param fields { text?: string, start_line?: integer, end_line?: integer|false, saved?: duet.AnnotationSaved|false, stale?: boolean }
---@return duet.Annotation|nil annotation a copy
---@return string|nil err no such annotation, bad fields, or another annotation at the new place
function Store:update(id, fields)
  local current = self.by_id[id]
  if not current then
    return nil, ("store: no annotation %s"):format(vim.inspect(id))
  end
  if type(fields) ~= "table" then
    return nil, "store: fields must be a table"
  end
  for name in pairs(fields) do
    if not UPDATABLE[name] then
      return nil, ("store: cannot update field '%s'"):format(tostring(name))
    end
  end
  -- Checked on a copy: a bad change leaves the annotation as it was.
  local new = vim.deepcopy(current)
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
  if fields.saved == false then
    new.saved = nil
  elseif fields.saved ~= nil then
    new.saved = fields.saved
  end
  if fields.stale ~= nil then
    new.stale = fields.stale or nil
  end
  local err = check(new)
  if err then
    return nil, err
  end
  local old_key, new_key = place_key(current), place_key(new)
  local there = self.by_place[new_key]
  if there and there ~= current then
    return nil, ("store: another annotation is at %s:%d"):format(new.file, new.start_line)
  end
  -- Changed in place, so the list, the index and its saved order stay as they are.
  current.text = normalize(new.text)
  current.start_line, current.end_line = new.start_line, new.end_line
  current.saved = new.saved and repair_saved(new.saved) or nil
  current.stale = new.stale
  if old_key ~= new_key then
    if self.by_place[old_key] == current then
      self.by_place[old_key] = nil
    end
    self.by_place[new_key] = current
  end
  self:changed()
  return (vim.deepcopy(current))
end

---Delete an annotation.
---@param id integer
---@return boolean deleted false when there is no such annotation
function Store:delete(id)
  local a = self.by_id[id]
  if not a then
    return false
  end
  for i, b in ipairs(self.items) do
    if b == a then
      table.remove(self.items, i)
      break
    end
  end
  self.by_id[id] = nil
  local key = place_key(a)
  if self.by_place[key] == a then
    self.by_place[key] = nil
  end
  self:changed()
  return true
end

---@param id integer
---@return duet.Annotation|nil annotation a copy
function Store:get(id)
  local a = self.by_id[id]
  return a and vim.deepcopy(a) or nil
end

---The annotation with `id` as the store holds it, without a copy: for reads in a loop (e.g.
---each anchor on every edit). Read-only: change it through update().
---@param id integer
---@return duet.Annotation|nil annotation not a copy
function Store:find(id)
  return self.by_id[id]
end

---The annotation at `place` (the same file, side and start line, or the file's file-level one):
---the one add() at `place` would replace.
---@param place duet.AnnotationPlace
---@return duet.Annotation|nil annotation a copy
function Store:at(place)
  local a = type(place) == "table" and type(place.file) == "string" and self.by_place[place_key(place)]
  return a and vim.deepcopy(a) or nil
end

---Iterate over the annotations as the store holds them, without copies or sorting (in the
---order they were added): for reads in a loop, e.g. counts. Read-only: change them through
---update(), and not while iterating.
---@param file? string only those of this file
---@return fun(): duet.Annotation|nil
function Store:each(file)
  local i = 0
  local items = self.items
  return function()
    while true do
      i = i + 1
      local a = items[i]
      if a == nil or file == nil or a.file == file then
        return a
      end
    end
  end
end

---Put `annotations` back (e.g. after sending them failed), each with its place, range and text,
---but not at a place that holds an annotation now: the newer one stays. A put-back annotation
---gets a new id. One that cannot be added (a bad place) is logged and left out.
---@param annotations duet.AnnotationInput[]
---@return integer skipped how many were left out for a place taken
function Store:restore(annotations)
  local taken, skipped = {}, 0
  for key in pairs(self.by_place) do
    taken[key] = true
  end
  for _, a in ipairs(annotations) do
    if type(a) ~= "table" then
      log.warn("store: cannot put back an annotation: not a table: %s", vim.inspect(a))
    elseif type(a.file) == "string" and taken[place_key(a)] then
      skipped = skipped + 1
    else
      local _, err = self:add({
        file = a.file,
        file_level = a.file_level,
        side = a.side,
        start_line = a.start_line,
        end_line = a.end_line,
        text = a.text,
      })
      if err then
        log.warn("store: cannot put back an annotation: %s", err)
      end
    end
  end
  return skipped
end

---The annotations, sorted as format() writes them.
---@param file? string only those of this file
---@return duet.Annotation[] copies
function Store:list(file)
  local out = {}
  for a in self:each(file) do
    out[#out + 1] = vim.deepcopy(a)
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

---Remove the annotations, and the saved file once none is left, at once. With `handed` (e.g. the
---annotations a review handed over), only those are removed (by uid): any other, such as one
---another editor saved that a save merged in after `handed` was taken, stays. Annotations another
---editor saved in the file since this store last read or wrote it stay too (refresh()), and the
---file is written with what stays. A changed file that cannot be read is left alone: the
---removal is unsaved, and the error names the file.
---@param handed? duet.Annotation[] the annotations to remove (default: all)
---@return boolean|nil ok
---@return string|nil err
function Store:clear(handed)
  local keep = {}
  if handed then
    local gone = {}
    for _, a in ipairs(handed) do
      if type(a) == "table" and a.uid ~= nil then
        gone[a.uid] = true
      end
    end
    for _, a in ipairs(self.items) do
      if not gone[a.uid] then
        keep[#keep + 1] = a
      end
    end
  end
  self.items, self.by_id, self.by_place = keep, {}, {}
  for _, a in ipairs(keep) do
    self.by_id[a.id], self.by_place[place_key(a)] = a, a
  end
  if self.timer then
    self.timer:stop()
  end
  local refreshed, refresh_err = self:sync(true)
  if not refreshed then
    dirty[self] = true
    hook_exit()
    return nil, refresh_err
  elseif #self.items > 0 then
    local ok, err = self:write()
    if not ok then
      dirty[self] = true
      return nil, err
    end
    dirty[self] = nil
    return true
  end
  local _, unlink_err, code = vim.uv.fs_unlink(self.file)
  if unlink_err and code ~= "ENOENT" then
    dirty[self] = true
    return nil, ("store: cannot remove %s: %s"):format(self.file, unlink_err)
  end
  self.sig, self.base = nil, {}
  dirty[self] = nil
  return true
end

return M
