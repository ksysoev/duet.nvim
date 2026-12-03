---@brief Three-way merge of a review store's annotations (pure): this editor's (mine) and the
--- ones another editor saved in the store's file (theirs), against the version this editor last
--- read or wrote (base). Used by duet.review.store when its file changed on disk.
---
--- An annotation is the same in two versions when its `uid` is (saved with it, never changed);
--- ids are local to each editor: mine keep theirs, and one new in theirs gets a fresh id here.
--- Its text, start line and end line may change. A change made on one side only is taken; when
--- both sides changed an annotation (or annotated one place), this editor's version is kept
--- and counted as a conflict.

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

---Whether the text or lines of `a` and `b` differ.
---@param a duet.Annotation
---@param b duet.Annotation
---@return boolean
local function differs(a, b)
  return a.text ~= b.text or a.start_line ~= b.start_line or a.end_line ~= b.end_line
end

---Merge `mine` and `theirs` against `base`. The inputs are not changed.
---@param base table<string, duet.Annotation> by uid: the version this store last read or wrote
---@param mine duet.Annotation[] this store's annotations, in order
---@param theirs? duet.review.MergeTheirs the file now; nil when it was removed
---@param next_id integer this store's next id
---@return duet.review.MergeResult
function M.merge(base, mine, theirs, next_id)
  theirs = theirs or { annotations = {}, next_id = 1 }
  local result = { items = {}, added = 0, changed = 0, removed = 0, conflicts = 0 }
  local theirs_by_uid = {}
  for _, t in ipairs(theirs.annotations) do
    theirs_by_uid[t.uid] = t
  end

  -- Mine, without what theirs deleted; theirs' changes wait until every kept place is known.
  local kept, pending, mine_uids = {}, {}, {}
  for _, m in ipairs(mine) do
    mine_uids[m.uid] = true
    local b, t = base[m.uid], theirs_by_uid[m.uid]
    local copy = vim.deepcopy(m)
    if not b then
      kept[#kept + 1] = copy
    elseif not t then
      if differs(b, m) then
        result.conflicts = result.conflicts + 1
        kept[#kept + 1] = copy
      else
        result.removed = result.removed + 1
      end
    else
      kept[#kept + 1] = copy
      if differs(b, t) and differs(m, t) then
        if differs(b, m) then
          result.conflicts = result.conflicts + 1
        else
          pending[#pending + 1] = { item = copy, theirs = t }
        end
      end
    end
  end

  -- Deleted here, changed there: stays deleted.
  for uid, b in pairs(base) do
    local t = theirs_by_uid[uid]
    if not mine_uids[uid] and t and differs(b, t) then
      result.conflicts = result.conflicts + 1
    end
  end

  local by_place = {}
  local new_id = math.max(next_id, theirs.next_id)
  for _, a in ipairs(kept) do
    by_place[M.place_key(a)] = a
    new_id = math.max(new_id, a.id + 1)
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

  -- New in theirs: after mine, each with a fresh id (never one this store gave out).
  local added = {}
  for _, t in ipairs(theirs.annotations) do
    if not base[t.uid] and not mine_uids[t.uid] then
      local key = M.place_key(t)
      local there = by_place[key]
      if there then
        if there.text ~= t.text or there.end_line ~= t.end_line then
          result.conflicts = result.conflicts + 1
        end
      else
        local a = vim.deepcopy(t)
        a.id = new_id
        new_id = new_id + 1
        added[#added + 1] = a
        by_place[key] = a
        result.added = result.added + 1
      end
    end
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

---Whether `a` and `b` hold the same annotations, ids and order aside: the same uids, each with
---the same place and text.
---@param a duet.Annotation[]
---@param b duet.Annotation[]
---@return boolean
function M.same_content(a, b)
  if #a ~= #b then
    return false
  end
  local by_uid = {}
  for _, x in ipairs(a) do
    by_uid[x.uid] = x
  end
  for _, y in ipairs(b) do
    local x = by_uid[y.uid]
    if not x or differs(x, y) or M.place_key(x) ~= M.place_key(y) then
      return false
    end
  end
  return true
end

return M
