---@brief Three-way merge of a review store's annotations (pure): this editor's (mine) and the
--- ones another editor saved in the store's file (theirs), against the version this editor last
--- read or wrote (base). Used by duet.review.store when its file changed on disk.
---
--- An annotation is the same in two versions when its `uid` is (saved with it, never changed);
--- ids are local to each editor: mine keep theirs, and one new in theirs gets a fresh id here.
--- Its text and its position (start and end line) are merged apart: a change made on one side
--- only is taken, and when both sides changed the same one differently, this editor's is kept
--- (a conflict). A note's `saved` and `stale` go with its lines and are no change of their own
--- (a save takes a note's lines again, an edit marks it stale): they come from the side whose
--- lines are taken, and when both sides hold the same lines, from the side that changed them.
--- So they never make a conflict, nor keep one removed or deleted on the other side. Places are checked on the merged set: only where two annotations end up at one
--- place is a move taken from theirs undone (or an annotation new in theirs left out).

local M = {}

---@class duet.review.MergeTheirs the store's file as it is now
---@field annotations duet.Annotation[]
---@field next_id integer

---@class duet.review.MergeResult
---@field items duet.Annotation[] copies: mine's order, then the ones new in theirs
---@field next_id integer
---@field added integer annotations taken from theirs that were new there
---@field changed integer annotations whose text or position (or a note's saved lines and stale
---  mark) was taken from theirs
---@field removed integer annotations removed as theirs deleted them
---@field conflicts integer annotations both sides changed (or one place annotated on both):
---  this editor's version kept
---@field dropped integer annotations deleted here that theirs changed: left deleted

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

---Whether `a` and `b` are on the same lines.
---@param a duet.Annotation
---@param b duet.Annotation
---@return boolean
local function same_position(a, b)
  return a.start_line == b.start_line and a.end_line == b.end_line
end

---Whether a note's saved lines and stale mark are the same in `a` and `b`.
---@param a duet.Annotation
---@param b duet.Annotation
---@return boolean
local function same_reference(a, b)
  return a.stale == b.stale and vim.deep_equal(a.saved, b.saved)
end

---Whether the text or position of `a` and `b` differ (their saved lines and stale mark aside).
---@param a duet.Annotation
---@param b duet.Annotation
---@return boolean
local function differs(a, b)
  return a.text ~= b.text or not same_position(a, b)
end

---One field group of a three-way merge: which side's value the result takes.
---@param mine_same_base boolean mine did not change it
---@param theirs_same_base boolean theirs did not change it
---@param theirs_same_mine boolean both hold the same value
---@return "mine"|"theirs" take
---@return boolean conflict both changed it to different values
local function pick(mine_same_base, theirs_same_base, theirs_same_mine)
  if theirs_same_base or theirs_same_mine then
    return "mine", false
  end
  if mine_same_base then
    return "theirs", false
  end
  return "mine", true
end

---Merge `mine` and `theirs` against `base`. The inputs are not changed.
---@param base table<string, duet.Annotation> by uid: the version this store last read or wrote
---@param mine duet.Annotation[] this store's annotations, in order
---@param theirs? duet.review.MergeTheirs the file now; nil when it was removed
---@param next_id integer this store's next id
---@return duet.review.MergeResult
function M.merge(base, mine, theirs, next_id)
  theirs = theirs or { annotations = {}, next_id = 1 }
  local result = { items = {}, added = 0, changed = 0, removed = 0, conflicts = 0, dropped = 0 }
  local theirs_by_uid = {}
  for _, t in ipairs(theirs.annotations) do
    theirs_by_uid[t.uid] = t
  end
  local conflict = {} -- uids counted as conflicts
  -- Per merged record: `moved` = mine's position (start, end, saved, stale), while it holds one
  -- taken from theirs; `took_reference`: theirs' saved and stale at mine's lines.
  local moved, took_text, took_reference = {}, {}, {}

  -- 1. Each of mine, merged with theirs' version.
  local kept, mine_uids = {}, {}
  for _, m in ipairs(mine) do
    mine_uids[m.uid] = true
    local b, t = base[m.uid], theirs_by_uid[m.uid]
    local a = vim.deepcopy(m)
    if not b then
      kept[#kept + 1] = a
    elseif not t then
      if differs(b, m) then
        conflict[m.uid] = true
        kept[#kept + 1] = a
      else
        result.removed = result.removed + 1
      end
    else
      kept[#kept + 1] = a
      local text, text_conflict = pick(m.text == b.text, t.text == b.text, t.text == m.text)
      local pos, pos_conflict = pick(same_position(m, b), same_position(t, b), same_position(t, m))
      if text_conflict or pos_conflict then
        conflict[m.uid] = true
      end
      if text == "theirs" then
        a.text, took_text[a] = t.text, true
      end
      if pos == "theirs" then
        moved[a] = { m.start_line, m.end_line, vim.deepcopy(m.saved), m.stale }
        a.start_line, a.end_line, a.saved, a.stale = t.start_line, t.end_line, vim.deepcopy(t.saved), t.stale
      elseif same_position(t, m) and same_reference(m, b) and not same_reference(t, b) then
        a.saved, a.stale, took_reference[a] = vim.deepcopy(t.saved), t.stale, true
      end
    end
  end

  -- Deleted here, changed there: stays deleted.
  for uid, b in pairs(base) do
    local t = theirs_by_uid[uid]
    if not mine_uids[uid] and t and differs(b, t) then
      result.dropped = result.dropped + 1
    end
  end

  -- 2. New in theirs.
  local added, new = {}, {}
  for _, t in ipairs(theirs.annotations) do
    if not base[t.uid] and not mine_uids[t.uid] then
      local a = vim.deepcopy(t)
      added[#added + 1] = a
      new[a] = true
    end
  end

  -- 3. Places, on the merged set. A record at its own place here (mine's position) stays; one
  -- moved by theirs onto it goes back to mine's position, which may free or take another
  -- place, so this runs until nothing changes. One new in theirs where another stays is left
  -- out.
  local function own(a)
    return not new[a] and not moved[a]
  end
  local gone = {}
  local settled = false
  while not settled do
    settled = true
    local at = {}
    for _, list in ipairs({ kept, added }) do
      for _, a in ipairs(list) do
        if not gone[a] then
          local key = M.place_key(a)
          at[key] = at[key] or {}
          table.insert(at[key], a)
        end
      end
    end
    for _, here in pairs(at) do
      if #here > 1 then
        local stay = here[1]
        for _, a in ipairs(here) do
          if own(a) then
            stay = a
            break
          end
        end
        for _, a in ipairs(here) do
          if a ~= stay then
            settled = false
            if moved[a] then
              a.start_line, a.end_line, a.saved, a.stale = moved[a][1], moved[a][2], moved[a][3], moved[a][4]
              moved[a] = nil
              conflict[a.uid] = true
            else
              gone[a] = true
              -- The same annotation made on both sides is no conflict.
              if a.text ~= stay.text or a.end_line ~= stay.end_line then
                conflict[a.uid] = true
              end
            end
          end
        end
        if not settled then
          break
        end
      end
    end
  end

  local new_id = math.max(next_id, theirs.next_id)
  for _, a in ipairs(kept) do
    new_id = math.max(new_id, a.id + 1)
    result.items[#result.items + 1] = a
    if took_text[a] or moved[a] or took_reference[a] then
      result.changed = result.changed + 1
    end
  end
  -- After mine, each with a fresh id (never one this store gave out).
  for _, a in ipairs(added) do
    if not gone[a] then
      a.id = new_id
      new_id = new_id + 1
      result.items[#result.items + 1] = a
      result.added = result.added + 1
    end
  end
  for _ in pairs(conflict) do
    result.conflicts = result.conflicts + 1
  end
  result.next_id = new_id
  return result
end

---Whether `a` and `b` hold the same annotations, ids and order aside: the same uids, each with
---the same place and text, and a note the same saved lines and stale mark.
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
    if not x or differs(x, y) or not same_reference(x, y) or M.place_key(x) ~= M.place_key(y) then
      return false
    end
  end
  return true
end

return M
