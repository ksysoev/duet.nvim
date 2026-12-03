local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local merge = require("duet.review.store.merge")

-- An annotation on a.go's new side: `id`, its line and text, uid "u<id>"; `opts` overrides fields.
local function ann(id, line, text, opts)
  local a = {
    id = id,
    uid = "u" .. id,
    file = "a.go",
    file_level = false,
    side = "+",
    start_line = line,
    text = text,
    created_at = 100,
  }
  for k, v in pairs(opts or {}) do
    a[k] = v
  end
  return a
end

-- A file-level annotation on a.go.
local function file_ann(id, text, uid)
  return { id = id, uid = uid or ("u" .. id), file = "a.go", file_level = true, text = text, created_at = 100 }
end

local function by_uid(list)
  local out = {}
  for _, a in ipairs(list) do
    out[a.uid] = a
  end
  return out
end

-- `{ id, line, text }` of each result annotation, in order.
local function brief(items)
  return vim.tbl_map(function(a)
    return { a.id, a.start_line, a.text }
  end, items)
end

local T = MiniTest.new_set()

-- Each case: base, mine, theirs (nil: the file was removed), next ids (default 2); the result
-- as `{ id, line, text }`, its next id (default 2) and counts (added, changed, removed, conflicts).
local cases = {
  {
    name = "nothing changed",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x") },
    theirs = { ann(1, 1, "x") },
    want = { { 1, 1, "x" } },
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "rule 1: theirs deleted, mine unchanged: removed",
    base = { ann(1, 1, "x"), ann(2, 2, "y") },
    mine = { ann(1, 1, "x"), ann(2, 2, "y") },
    theirs = { ann(2, 2, "y") },
    next_id = 3,
    theirs_next = 3,
    want = { { 2, 2, "y" } },
    next = 3,
    counts = { 0, 0, 1, 0 },
  },
  {
    name = "rule 1: theirs deleted, mine changed: mine kept, a conflict",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "mine") },
    theirs = {},
    want = { { 1, 1, "mine" } },
    counts = { 0, 0, 0, 1 },
  },
  {
    name = "rule 1: both deleted",
    base = { ann(1, 1, "x") },
    mine = {},
    theirs = {},
    want = {},
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "rule 2: theirs changed text and lines, mine unchanged: taken",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x") },
    theirs = { ann(1, 3, "theirs", { end_line = 5 }) },
    want = { { 1, 3, "theirs" } },
    counts = { 0, 1, 0, 0 },
  },
  {
    name = "rule 2: theirs moved onto a place mine holds: mine kept, a conflict",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x"), ann(2, 3, "new here") },
    theirs = { ann(1, 3, "x") },
    next_id = 3,
    want = { { 1, 1, "x" }, { 2, 3, "new here" } },
    next = 3,
    counts = { 0, 0, 0, 1 },
  },
  {
    name = "rule 2: theirs changed, mine deleted: stays deleted, a conflict",
    base = { ann(1, 1, "x") },
    mine = {},
    theirs = { ann(1, 1, "theirs") },
    want = {},
    counts = { 0, 0, 0, 1 },
  },
  {
    name = "rule 2: both changed: mine kept, a conflict",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "mine") },
    theirs = { ann(1, 1, "theirs") },
    want = { { 1, 1, "mine" } },
    counts = { 0, 0, 0, 1 },
  },
  {
    name = "rule 2: both made the same change: no conflict",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "same") },
    theirs = { ann(1, 1, "same") },
    want = { { 1, 1, "same" } },
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "rule 3: mine changed, theirs did not: mine",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 2, "mine") },
    theirs = { ann(1, 1, "x") },
    want = { { 1, 2, "mine" } },
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "rules 4 and 5: new on both sides, both kept, theirs after mine with a fresh id",
    base = {},
    mine = { ann(1, 1, "mine") },
    theirs = { ann(2, 2, "theirs") },
    theirs_next = 3,
    want = { { 1, 1, "mine" }, { 3, 2, "theirs" } },
    next = 4,
    counts = { 1, 0, 0, 0 },
  },
  {
    name = "rule 5: theirs new get fresh ids after every id given out, theirs' too",
    base = {},
    mine = { ann(1, 1, "mine") },
    theirs = { ann(1, 2, "theirs", { uid = "t1" }), ann(4, 4, "four") },
    theirs_next = 5,
    want = { { 1, 1, "mine" }, { 5, 2, "theirs" }, { 6, 4, "four" } },
    next = 7,
    counts = { 2, 0, 0, 0 },
  },
  {
    name = "rule 5: theirs new at a place mine holds: mine kept, a conflict",
    base = {},
    mine = { ann(1, 1, "mine") },
    theirs = { ann(1, 1, "theirs", { uid = "t1" }) },
    want = { { 1, 1, "mine" } },
    counts = { 0, 0, 0, 1 },
  },
  {
    name = "rule 5: the same new annotation on both sides: no conflict",
    base = {},
    mine = { ann(1, 1, "same") },
    theirs = { ann(3, 1, "same") },
    theirs_next = 4,
    want = { { 1, 1, "same" } },
    next = 4,
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "rule 5: theirs moved off a place, a new one there: both taken",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x") },
    theirs = { ann(1, 2, "x"), ann(2, 1, "new there") },
    theirs_next = 3,
    want = { { 1, 2, "x" }, { 3, 1, "new there" } },
    next = 4,
    counts = { 1, 1, 0, 0 },
  },
  {
    name = "identity by uid: the same id with another uid is another annotation",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x") },
    theirs = { ann(1, 2, "other", { uid = "other" }) },
    want = { { 2, 2, "other" } },
    next = 3,
    counts = { 1, 0, 1, 0 },
  },
  {
    name = "identity by uid: another id there, mine keeps its id",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x") },
    theirs = { ann(7, 1, "theirs", { uid = "u1" }) },
    theirs_next = 8,
    want = { { 1, 1, "theirs" } },
    next = 8,
    counts = { 0, 1, 0, 0 },
  },
  {
    name = "identity by uid: created in the same second at the same id, both kept",
    base = {},
    mine = { ann(1, 1, "one", { uid = "a" }) },
    theirs = { ann(1, 5, "two", { uid = "b" }) },
    want = { { 1, 1, "one" }, { 2, 5, "two" } },
    next = 3,
    counts = { 1, 0, 0, 0 },
  },
  {
    name = "mine's ids never change, whatever ids theirs hold",
    base = { ann(5, 1, "x") },
    mine = { ann(5, 1, "x"), ann(6, 2, "new here") },
    theirs = { ann(1, 1, "x", { uid = "u5" }), ann(6, 3, "theirs", { uid = "t6" }) },
    next_id = 7,
    theirs_next = 7,
    want = { { 5, 1, "x" }, { 6, 2, "new here" }, { 7, 3, "theirs" } },
    next = 8,
    counts = { 1, 0, 0, 0 },
  },
  {
    name = "theirs removed (nil): mine unchanged removed, mine new kept",
    base = { ann(1, 1, "x") },
    mine = { ann(1, 1, "x"), ann(2, 2, "new here") },
    theirs = nil,
    next_id = 3,
    want = { { 2, 2, "new here" } },
    next = 3,
    counts = { 0, 0, 1, 0 },
  },
  {
    name = "rule 6: next id from theirs when higher",
    base = {},
    mine = {},
    theirs = {},
    next_id = 3,
    theirs_next = 9,
    want = {},
    next = 9,
    counts = { 0, 0, 0, 0 },
  },
  {
    name = "file-level annotations: one place per file",
    base = {},
    mine = { file_ann(1, "mine") },
    theirs = { file_ann(2, "theirs") },
    theirs_next = 3,
    want = { { 1, nil, "mine" } },
    next = 3,
    counts = { 0, 0, 0, 1 },
  },
}

T["merge()"] = MiniTest.new_set()

for _, case in ipairs(cases) do
  T["merge()"][case.name] = function()
    local base, mine = by_uid(case.base), case.mine
    local theirs = case.theirs and { annotations = case.theirs, next_id = case.theirs_next or 2 } or nil
    local before = vim.deepcopy({ base, mine, theirs })
    local got = merge.merge(base, mine, theirs, case.next_id or 2)
    eq(brief(got.items), case.want)
    eq(got.next_id, case.next or 2)
    eq({ got.added, got.changed, got.removed, got.conflicts }, case.counts)
    -- The inputs are left alone, and the result holds copies.
    eq({ base, mine, theirs }, before)
    for _, a in ipairs(got.items) do
      for _, m in ipairs(mine) do
        eq(rawequal(a, m), false)
      end
    end
  end
end

T["merge()"]["a copy renumbered here is known by its uid: theirs' later delete is taken"] = function()
  -- Here: mine 1; there: theirs 1 (another uid), taken as 2. There, it is then deleted.
  local first = merge.merge(
    {},
    { ann(1, 1, "mine") },
    { annotations = { ann(1, 5, "t", { uid = "t" }) }, next_id = 2 },
    2
  )
  eq(brief(first.items), { { 1, 1, "mine" }, { 2, 5, "t" } })
  local theirs = { annotations = { ann(1, 1, "mine"), ann(1, 5, "t", { uid = "t" }) }, next_id = 2 }
  -- The base is the file as read; theirs deletes "t".
  local second =
    merge.merge(by_uid(theirs.annotations), first.items, { annotations = { ann(1, 1, "mine") }, next_id = 2 }, 3)
  eq(brief(second.items), { { 1, 1, "mine" } })
  eq(second.removed, 1)
end

T["same_content()"] = MiniTest.new_set()

local same_cases = {
  {
    name = "ids and order aside",
    a = { ann(1, 1, "x"), ann(2, 2, "y") },
    b = { ann(2, 2, "y", { id = 9 }), ann(1, 1, "x") },
    want = true,
  },
  { name = "a text differs", a = { ann(1, 1, "x") }, b = { ann(1, 1, "z") }, want = false },
  { name = "a line differs", a = { ann(1, 1, "x") }, b = { ann(1, 2, "x") }, want = false },
  { name = "another uid", a = { ann(1, 1, "x") }, b = { ann(1, 1, "x", { uid = "v" }) }, want = false },
  { name = "one more", a = { ann(1, 1, "x") }, b = { ann(1, 1, "x"), ann(2, 2, "y") }, want = false },
}

for _, case in ipairs(same_cases) do
  T["same_content()"][case.name] = function()
    eq(merge.same_content(case.a, case.b), case.want)
  end
end

T["place_key()"] = MiniTest.new_set()

T["place_key()"]["by file, side and start line; a file-level one by file"] = function()
  local k = merge.place_key
  eq(k(ann(1, 4, "x")) == k(ann(2, 4, "y", { end_line = 9 })), true)
  eq(k(ann(1, 4, "x")) == k(ann(1, 4, "x", { side = "-" })), false)
  eq(k({ file = "a.go", file_level = true }) == k({ file = "a.go", file_level = true, text = "z" }), true)
  eq(k({ file = "a.go", file_level = true }) == k(ann(1, 1, "x")), false)
end

return T
