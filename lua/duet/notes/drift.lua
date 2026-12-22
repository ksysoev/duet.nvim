---@brief Notes after their file changed outside their buffer (a git pull, the agent's edit, an
--- edit while Neovim was closed) or after unsaved edits were thrown away (`:e!`, `:qa!`): each
--- note keeps `saved` (duet.AnnotationSaved), its place and the text of its lines in the file on
--- disk as last known, and is put back where that text is now (duet.notes.match), or, when the
--- text is gone, marked `stale`: drawn at its old line with a sign of its own, still sent there.
--- A file-level note has no lines and is never stale.
---
--- When each runs (duet.notes.draw and duet.notes call them):
--- - snapshot(): after a write of the buffer (BufWritePost), for the notes that are not stale;
---   make_current(): after a note is added or its text saved, so its lines (as the buffer has
---   them) are the reference, and a stale one is current again where it is drawn.
--- - check(): when an annotator is made for a buffer that is not modified: the buffer is first
---   loaded (also in a new Neovim, after `:qa!`), read again (`:checktime`, duet's watcher) or
---   reloaded (`:e!`). A note without `saved` (saved before there was one) takes its stored place
---   as its reference.
--- - written(): after a write: a stale note whose text is in the buffer now is current there.
--- - check_missing(): notes of a file that is gone from disk are stale (`:Duet note list`,
---   `send`, `next`, `prev`, and when Neovim sees a file changed outside it).
--- - warn(): the notes that went stale in one turn of the main loop get one warning.

local util = require("duet.util")

local M = {}

-- The notes that went stale this turn, to warn of once (warn()).
---@type duet.Annotation[]
local pending = {}

---The lines `start` to `stop` of `lines`, nil when they are not all there.
---@param lines string[]
---@param start integer
---@param stop integer
---@return string[]|nil
local function slice(lines, start, stop)
  if start < 1 or stop > #lines then
    return nil
  end
  return vim.list_slice(lines, start, stop)
end

---The first and last line of line note `a` (not a file-level one).
---@param a duet.Annotation
---@return integer start
---@return integer stop
local function range(a)
  local start = assert(a.start_line, "notes: a line note has a start line")
  return start, a.end_line or start
end

---The reference of a note at lines `start` to `stop` that has `lines`.
---@param start integer
---@param stop integer
---@param lines string[]
---@return duet.AnnotationSaved
local function reference(start, stop, lines)
  return { start_line = start, end_line = stop > start and stop or nil, lines = lines }
end

---A change of a note: its new place, reference and mark.
---@class duet.notes.Change
---@field id integer
---@field start_line integer
---@field end_line integer|false
---@field saved? duet.AnnotationSaved nil: kept as it is
---@field stale boolean

---The fields of `change` that differ from note `a`, nil when none does.
---@param a duet.Annotation
---@param change duet.notes.Change
---@return table|nil
local function fields_of(a, change)
  local fields = {}
  local stop = change.end_line or change.start_line
  if change.start_line ~= a.start_line or stop ~= (a.end_line or a.start_line) then
    fields.start_line, fields.end_line = change.start_line, change.end_line
  end
  if change.saved and not vim.deep_equal(change.saved, a.saved) then
    fields.saved = change.saved
  end
  if change.stale ~= (a.stale == true) then
    fields.stale = change.stale
  end
  return next(fields) and fields or nil
end

---Apply `changes` to the notes of `store`. One moving onto the old place of another goes once
---that one has moved; one that cannot move (another note stays there) stays where it is,
---stale: two notes never end up on one place.
---@param store duet.Store
---@param changes duet.notes.Change[]
---@return duet.Annotation[] newly the notes that went stale (were not before)
local function apply(store, changes)
  local before = {} ---@type table<integer, boolean>
  local left = {}
  for _, change in ipairs(changes) do
    local a = store:find(change.id)
    if a then
      before[change.id] = a.stale == true
      left[#left + 1] = change
    end
  end
  local moved = true
  while moved and #left > 0 do
    moved = false
    local next_left = {}
    for _, change in ipairs(left) do
      local a = assert(store:find(change.id))
      local fields = fields_of(a, change)
      local ok = true
      if fields then
        ok = store:update(change.id, fields) ~= nil
      end
      if ok then
        moved = true
      else
        next_left[#next_left + 1] = change
      end
    end
    left = next_left
  end
  for _, change in ipairs(left) do
    require("duet.log").debug("notes: note %d cannot move onto another note's place: stale", change.id)
    store:update(change.id, { stale = true })
  end
  local newly = {}
  for id, was in pairs(before) do
    local a = store:find(id)
    if a and a.stale and not was then
      newly[#newly + 1] = vim.deepcopy(a)
    end
  end
  return newly
end

---Take the lines of the notes of `file` in `buf` as their reference (`saved`): each where the
---store has it, unless it is stale, `skip` says so, or its lines are not all in the buffer. For
---the buffer just written, so it is the file on disk.
---@param store duet.Store
---@param file string
---@param buf integer
---@param skip? fun(id: integer): boolean
function M.snapshot(store, file, buf, skip)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for _, a in ipairs(store:list(file)) do
    if not a.file_level and not a.stale and not (skip and skip(a.id)) then
      local start, stop = range(a)
      local got = slice(lines, start, stop)
      local ref = got and reference(start, stop, got)
      if ref and not vim.deep_equal(ref, a.saved) then
        store:update(a.id, { saved = ref })
      end
    end
  end
end

---Make note `id` current where it is drawn in `buf` (after it was added or its text saved): its
---place past the end of the buffer is moved onto the last line, it is no longer stale, and its
---lines there are its reference.
---@param store duet.Store
---@param id integer
---@param buf integer
function M.make_current(store, id, buf)
  local a = store:find(id)
  if not a or a.file_level or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local first, last = range(a)
  local start, stop = math.min(first, count), math.min(last, count)
  local lines = vim.api.nvim_buf_get_lines(buf, start - 1, stop, false)
  local _, err = store:update(id, {
    start_line = start,
    end_line = stop > start and stop or false,
    saved = reference(start, stop, lines),
    stale = false,
  })
  if err then
    require("duet.log").debug("notes: note %d stays stale: %s", id, err)
  end
end

---Put the notes of `file` where their saved lines are in `buf`, which holds the file as it is
---on disk (not modified): each moves to the place duet.notes.match finds, and takes it as its
---reference; one whose lines are not found goes back to its saved place (an unsaved move is
---undone) and is stale. A note without a reference takes its stored place as one (stale when
---its lines are not all in the buffer).
---@param store duet.Store
---@param file string
---@param buf integer
---@return duet.Annotation[] newly the notes that went stale (copies)
function M.check(store, file, buf)
  local match = require("duet.notes.match")
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local changes = {} ---@type duet.notes.Change[]
  for _, a in ipairs(store:list(file)) do
    if not a.file_level then
      local ref = a.saved
      if not ref then
        local start, stop = range(a)
        local got = slice(lines, start, stop)
        changes[#changes + 1] = {
          id = a.id,
          start_line = start,
          end_line = a.end_line or false,
          saved = got and reference(start, stop, got) or nil,
          stale = got == nil,
        }
      else
        local at = match.find(lines, ref.lines, ref.start_line)
        if at then
          local stop = at + #ref.lines - 1
          changes[#changes + 1] = {
            id = a.id,
            start_line = at,
            end_line = stop > at and stop or false,
            saved = reference(at, stop, ref.lines),
            stale = false,
          }
        else
          changes[#changes + 1] =
            { id = a.id, start_line = ref.start_line, end_line = ref.end_line or false, stale = true }
        end
      end
    end
  end
  return apply(store, changes)
end

---After `buf` (the file of `file`) was written: a stale note whose saved lines are in it now is
---current there (moved onto them); then the others take their lines as their reference
---(snapshot()). A note `skip` says so (its anchor kept off its stored place) is left alone.
---@param store duet.Store
---@param file string
---@param buf integer
---@param skip fun(id: integer): boolean
---@return boolean changed a stale note is current again
function M.written(store, file, buf, skip)
  local match = require("duet.notes.match")
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local changes = {} ---@type duet.notes.Change[]
  for _, a in ipairs(store:list(file)) do
    if a.stale and a.saved and not skip(a.id) then
      local at = match.find(lines, a.saved.lines, a.saved.start_line)
      if at then
        local stop = at + #a.saved.lines - 1
        changes[#changes + 1] = {
          id = a.id,
          start_line = at,
          end_line = stop > at and stop or false,
          saved = reference(at, stop, a.saved.lines),
          stale = false,
        }
      end
    end
  end
  apply(store, changes)
  local changed = false
  for _, change in ipairs(changes) do
    local a = store:find(change.id)
    changed = changed or (a ~= nil and not a.stale)
  end
  M.snapshot(store, file, buf, skip)
  return changed
end

---Mark stale the notes of the project at `root` whose file is gone from disk (not file-level
---ones: they are never stale).
---@param store duet.Store
---@param root string
---@return duet.Annotation[] newly the notes that went stale (copies)
function M.check_missing(store, root)
  local notes = require("duet.notes")
  local gone = {} ---@type table<string, boolean>
  local ids = {}
  for a in store:each() do
    if not a.file_level and not a.stale then
      if gone[a.file] == nil then
        gone[a.file] = vim.uv.fs_stat(notes.path(a.file, root)) == nil
      end
      if gone[a.file] then
        ids[#ids + 1] = a.id
      end
    end
  end
  local newly = {}
  for _, id in ipairs(ids) do
    local a = store:update(id, { stale = true })
    if a then
      newly[#newly + 1] = a
    end
  end
  return newly
end

---Warn of the notes `newly` gone stale: once per turn of the main loop, however many calls, on
---the next turn.
---@param newly duet.Annotation[]
function M.warn(newly)
  if #newly == 0 then
    return
  end
  local first = #pending == 0
  vim.list_extend(pending, newly)
  if not first then
    return
  end
  vim.schedule(function()
    local list = pending
    pending = {}
    local files, seen = {}, {}
    for _, a in ipairs(list) do
      if not seen[a.file] then
        seen[a.file] = true
        files[#files + 1] = a.file
      end
    end
    local msg = ("notes: %d note%s went stale, %s lines are gone (%s): still sent at %s old lines"):format(
      #list,
      #list == 1 and "" or "s",
      #list == 1 and "its" or "their",
      table.concat(files, ", "),
      #list == 1 and "its" or "their"
    )
    require("duet.log").debug("%s", msg)
    util.notify(msg, vim.log.levels.WARN)
  end)
end

return M
