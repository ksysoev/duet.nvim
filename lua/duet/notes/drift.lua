---@brief Notes after their file changed outside their buffer (a git pull, the agent's edit, an
--- edit while Neovim was closed) or after unsaved edits were thrown away (`:e!`, `:qa!`): each
--- note keeps `saved` (duet.AnnotationSaved), its place and the text of its lines in the file on
--- disk as last known, and is put back where that text is now (duet.notes.match), or, when the
--- text is gone, marked `stale`: drawn at its old line with a sign of its own, still sent there.
--- A file-level note has no lines and is never stale.
---
--- When each runs (duet.notes.draw and duet.notes call them):
--- - snapshot(): after a write of the buffer (BufWritePost): the lines of the notes that are not
---   stale are their reference, a stale one's saved place is where it is now;
---   make_current(): after a note is added or its text saved, so a new or stale note's lines (as
---   the buffer has them) are the reference, and a stale one is current again where it is drawn.
--- - check(): when an annotator is made for a buffer that is not modified (the buffer is first
---   loaded, also in a new Neovim after `:qa!`), and when the buffer is read again
---   (`:checktime`, duet's watcher, also over unsaved changes) or reloaded (`:e!`). A note
---   without `saved` (saved before there was one) takes its stored place as its reference.
---   Lines are compared as the store keeps them: valid UTF-8.
--- - written(): after a write: a stale note whose text is in the buffer now is current there.
--- - check_missing(): notes of a file that is gone from disk (not a new file a buffer holds,
---   new_file()) are stale (`:Duet note list`, `send`, `next`, `prev`, and when Neovim sees a
---   file changed outside it).
--- - warn(): the notes that went stale in one turn of the main loop get one warning.

local utf8 = require("duet.utf8")
local util = require("duet.util")

local M = {}

-- The notes that went stale this turn, to warn of once (warn()).
---@type duet.Annotation[]
local pending = {}

-- The buffers that hold a new file, not written yet (new_file()).
---@type table<integer, true>
local new_files = {}

---The lines of `buf` from row `first` (0-based, default 0) up to row `last` (excluded, default
---the end) as the store keeps a note's saved lines: each valid UTF-8 (U+FFFD for an invalid
---sequence), so the two compare.
---@param buf integer
---@param first? integer
---@param last? integer
---@return string[]
local function buf_lines(buf, first, last)
  return vim.tbl_map(utf8.repair, vim.api.nvim_buf_get_lines(buf, first or 0, last or -1, false))
end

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

---Apply `changes` to the notes of `store`. The notes that move leave their places first, so two
---may trade places; one that cannot move (another note stays on its new place, or another one
---moves there too) stays where it is, stale: two notes never end up on one place.
---@param store duet.Store
---@param file string the file of the notes changed
---@param changes duet.notes.Change[]
---@return duet.Annotation[] newly the notes that went stale (were not before)
local function apply(store, file, changes)
  local before = {} ---@type table<integer, boolean>
  local moves = {} ---@type table<integer, duet.notes.Change>
  local others = {} ---@type duet.notes.Change[]
  for _, change in ipairs(changes) do
    local a = store:find(change.id)
    if a then
      before[change.id] = a.stale == true
      if change.start_line ~= a.start_line then
        moves[change.id] = change
      else
        others[#others + 1] = change
      end
    end
  end
  -- The places taken by the notes that stay; each move onto one, or onto the place of another
  -- move, stays too, which takes its own place: again until none does.
  local blocked = true
  while blocked do
    blocked = false
    local taken = {} ---@type table<string, integer>
    for _, a in ipairs(store:list(file)) do
      if not a.file_level and not moves[a.id] then
        taken[a.side .. a.start_line] = a.id
      end
    end
    local wanted = {} ---@type table<string, integer>
    for id, change in pairs(moves) do
      local k = assert(store:find(id)).side .. change.start_line
      wanted[k] = (wanted[k] or 0) + 1
    end
    for id, change in pairs(moves) do
      local k = assert(store:find(id)).side .. change.start_line
      if taken[k] or wanted[k] > 1 then
        require("duet.log").debug("notes: note %d cannot move onto another note's place: stale", id)
        moves[id] = nil
        store:update(id, { stale = true })
        blocked = true
      end
    end
  end
  -- Off their places first (past every line of the file), then each onto its new one.
  local past = 0
  for _, a in ipairs(store:list(file)) do
    past = math.max(past, a.end_line or a.start_line or 0)
  end
  for _, change in pairs(moves) do
    past = math.max(past, change.start_line, change.end_line or 0)
  end
  for id in pairs(moves) do
    past = past + 1
    assert(store:update(id, { start_line = past, end_line = false }))
  end
  for _, change in pairs(moves) do
    others[#others + 1] = change
  end
  for _, change in ipairs(others) do
    local fields = fields_of(assert(store:find(change.id)), change)
    if fields then
      local _, err = store:update(change.id, fields)
      if err then
        require("duet.log").debug("notes: note %d: %s", change.id, err)
      end
    end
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
---store has it, unless `skip` says so or its lines are not all in the buffer. A stale one keeps
---its saved lines (they are not in the file), saved at its place now, which edits may have
---moved, so the next check() looks for them from there and puts it back there. For the buffer
---just written, so it is the file on disk.
---@param store duet.Store
---@param file string
---@param buf integer
---@param skip? fun(id: integer): boolean
function M.snapshot(store, file, buf, skip)
  local lines = buf_lines(buf)
  for _, a in ipairs(store:list(file)) do
    if not a.file_level and not (skip and skip(a.id)) then
      local start, stop = range(a)
      local ref
      if a.stale then
        ref = a.saved and reference(start, start + #a.saved.lines - 1, a.saved.lines)
      else
        local got = slice(lines, start, stop)
        ref = got and reference(start, stop, got)
      end
      if ref and not vim.deep_equal(ref, a.saved) then
        store:update(a.id, { saved = ref })
      end
    end
  end
end

---Make note `id` current where it is drawn in `buf` (after it was added or its text saved): its
---place past the end of the buffer is moved onto the last line, it is no longer stale, and its
---lines there are its reference when it was stale, had none (a new note) or its range changed (added
---again over other lines). One that was current keeps its reference: the buffer may have unsaved edits, not the file on disk.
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
  local fields = { start_line = start, end_line = stop > start and stop or false, stale = false }
  -- A new range (a note added again over its lines with more or fewer) takes its lines too.
  if a.stale or not a.saved or #a.saved.lines ~= stop - start + 1 then
    fields.saved = reference(start, stop, buf_lines(buf, start - 1, stop))
  end
  local _, err = store:update(id, fields)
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
  local lines = buf_lines(buf)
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
  return apply(store, file, changes)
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
  local lines = buf_lines(buf)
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
  apply(store, file, changes)
  local changed = false
  for _, change in ipairs(changes) do
    local a = store:find(change.id)
    changed = changed or (a ~= nil and not a.stale)
  end
  M.snapshot(store, file, buf, skip)
  return changed
end

---Say whether `buf` holds a new file, not written yet (`:edit` of a file that is not on disk):
---check_missing() leaves its notes alone.
---@param buf integer
---@param is_new boolean
function M.new_file(buf, is_new)
  new_files[buf] = is_new or nil
end

---Mark stale the notes of the project at `root` whose file is gone from disk (not file-level
---ones: they are never stale, nor those of a new file a buffer holds, see new_file()).
---@param store duet.Store
---@param root string
---@return duet.Annotation[] newly the notes that went stale (copies)
function M.check_missing(store, root)
  local notes = require("duet.notes")
  local gone = {} ---@type table<string, boolean>
  for buf in pairs(new_files) do
    local file = vim.api.nvim_buf_is_loaded(buf) and notes.file_of(buf, root)
    if file then
      gone[file] = false
    end
  end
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
