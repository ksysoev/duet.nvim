---@brief Three-way merge of a review store's annotations (pure): this editor's (mine) and the
--- ones another editor saved in the store's file (theirs), against the version this editor last
--- read or wrote (base). Used by duet.review.store when its file changed on disk.
---
--- An annotation is the same in two versions when its id, created_at, file, file_level and side
--- (the fields that never change) are. Its text, start line and end line may change. A change
--- made on one side only is taken; when both sides changed an annotation (or annotated one
--- place), this editor's version is kept and counted as a conflict.

local M = {}

---@class duet.review.MergeTheirs the store's file as it is now
---@field annotations duet.Annotation[]
---@field next_id integer

---@class duet.review.MergeResult
---@field items duet.Annotation[] copies: mine's order, then the ones new in theirs
---@field next_id integer
---@field added integer annotations taken from theirs that were new there
---@field changed integer annotations whose text or lines were taken from theirs
---@field removed integer annotations removed as theirs deleted them
---@field conflicts integer annotations both sides changed: mine kept (or left deleted)

---The place of an annotation as a key (revdiff's file, line and type): two annotations with the
---same key are on the same place, and a new one there replaces the old one.
---@param a duet.AnnotationPlace
---@return string
function M.place_key(a)
  -- `== true`, as the record keeps it (Store:add()), so a lookup and the record agree.
  if a.file_level == true then
    return a.file .. "\0file"
  end
  return table.concat({ a.file, tostring(a.side), tostring(a.start_line) }, "\0")
end

---Whether `a` and `b` are versions of one annotation.
---@param a? duet.Annotation
---@param b? duet.Annotation
---@return boolean
local function same(a, b)
  return a ~= nil
    and b ~= nil
    and a.id == b.id
    and a.created_at == b.created_at
    and a.file == b.file
    and (a.file_level == true) == (b.file_level == true)
    and a.side == b.side
end

---Whether the text or lines of `a` and `b` differ.
---@param a duet.Annotation
---@param b duet.Annotation
---@return boolean
local function differs(a, b)
  return a.text ~= b.text or a.start_line ~= b.start_line or a.end_line ~= b.end_line
end

---Merge `mine` and `theirs` against `base`. The inputs are not changed.
---@param base table<integer, duet.Annotation> by id: the version this store last read or wrote
---@param mine duet.Annotation[] this store's annotations, in order
---@param theirs? duet.review.MergeTheirs the file now; nil when it was removed
---@param next_id integer this store's next id
---@return duet.review.MergeResult
function M.merge(base, mine, theirs, next_id)
  theirs = theirs or { annotations = {}, next_id = 1 }
  local result = { items = {}, added = 0, changed = 0, removed = 0, conflicts = 0 }
  local theirs_by_id = {}
  for _, t in ipairs(theirs.annotations) do
    theirs_by_id[t.id] = t
  end

  -- Mine, without what theirs deleted; theirs' changes wait until every kept place is known.
  local kept, pending, mine_ids = {}, {}, {}
  for _, m in ipairs(mine) do
    local b = base[m.id]
    local copy = vim.deepcopy(m)
    if same(b, m) then
      ---@cast b duet.Annotation
      mine_ids[m.id] = true
      local t = theirs_by_id[m.id]
      if not same(t, b) then
        t = nil
      end
      local mine_changed = differs(b, m)
      if not t then
        if mine_changed then
          result.conflicts = result.conflicts + 1
          kept[#kept + 1] = copy
        else
          result.removed = result.removed + 1
        end
      else
        ---@cast t duet.Annotation
        kept[#kept + 1] = copy
        if differs(b, t) and differs(m, t) then
          if mine_changed then
            result.conflicts = result.conflicts + 1
          else
            pending[#pending + 1] = { item = copy, theirs = t }
          end
        end
      end
    else
      kept[#kept + 1] = copy
    end
  end

  -- Deleted here, changed there: stays deleted.
  for id, b in pairs(base) do
    local t = theirs_by_id[id]
    if not mine_ids[id] and same(t, b) and differs(b, t) then
      result.conflicts = result.conflicts + 1
    end
  end

  local by_place, ids = {}, {}
  for _, a in ipairs(kept) do
    by_place[M.place_key(a)] = a
    ids[a.id] = true
  end

  for _, p in ipairs(pending) do
    local a, t = p.item, p.theirs
    local old_key, new_key = M.place_key(a), M.place_key(t)
    local there = by_place[new_key]
    if there and there ~= a then
      result.conflicts = result.conflicts + 1
    else
      a.text, a.start_line, a.end_line = t.text, t.start_line, t.end_line
      if by_place[old_key] == a then
        by_place[old_key] = nil
      end
      by_place[new_key] = a
      result.changed = result.changed + 1
    end
  end

  local added = {}
  for _, t in ipairs(theirs.annotations) do
    if not same(base[t.id], t) then
      local key = M.place_key(t)
      local there = by_place[key]
      if there then
        if there.text ~= t.text or there.end_line ~= t.end_line then
          result.conflicts = result.conflicts + 1
        end
      else
        local a = vim.deepcopy(t)
        added[#added + 1] = a
        by_place[key] = a
        result.added = result.added + 1
      end
    end
  end
  -- Theirs' ids are kept where free, so both editors end with the same ids; one taken here is
  -- numbered after every id in use.
  local new_id = math.max(next_id, theirs.next_id)
  for _, a in ipairs(kept) do
    new_id = math.max(new_id, a.id + 1)
  end
  for _, a in ipairs(added) do
    new_id = math.max(new_id, a.id + 1)
  end
  for _, a in ipairs(added) do
    if ids[a.id] then
      a.id = new_id
      new_id = new_id + 1
    end
    ids[a.id] = true
  end

  for _, a in ipairs(kept) do
    result.items[#result.items + 1] = a
  end
  for _, a in ipairs(added) do
    result.items[#result.items + 1] = a
  end
  result.next_id = new_id
  return result
end

return M
