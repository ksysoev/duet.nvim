local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The child has an isolated stdpath("state"), where the stores are saved.
local child = h.new_child()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua([[
        _G.S = require("duet.review.store")
        -- A store that saves only when flushed (in a test's time).
        _G.open = function(key, opts)
          return S.Store.new(key or "k", opts or { debounce_ms = 60000 })
        end
        -- The texts saved in the file of `key`, nil when there is none.
        _G.saved = function(key)
          local path = S.dir() .. "/" .. key .. ".json"
          if not vim.uv.fs_stat(path) then
            return nil
          end
          local data = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
          return vim.tbl_map(function(a) return a.text end, data.annotations)
        end
        _G.mode = function(path)
          local stat = vim.uv.fs_stat(path)
          return stat and stat.mode % 512 or nil
        end
        -- Another editor's save of `key`: `change` gets the saved data (`next_id`, `annotations`)
        -- and changes it; it is written through a file renamed over the store's, as a Store does.
        _G.other_save = function(key, change)
          local path = S.dir() .. "/" .. key .. ".json"
          local data = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"), { luanil = { object = true } })
          change(data)
          vim.fn.writefile({ vim.json.encode(data) }, path .. ".other")
          assert(vim.uv.fs_rename(path .. ".other", path))
        end
        -- An annotation another editor added.
        _G.theirs = function(id, line, text)
          return { id = id, file = "a.go", file_level = false, side = "+", start_line = line, text = text, created_at = 1 }
        end
      ]])
    end,
    post_once = child.stop,
  },
})

-- Run `code` in the child with `...` as its arguments and return its value.
local function lua(code, ...)
  return child.lua(code, { ... })
end

-- key() ----------------------------------------------------------------------

T["key()"] = MiniTest.new_set()

local key_cases = {
  { name = "plain root", root = "/p/duet.nvim", scope = "main..HEAD", slug = "duet.nvim" },
  { name = "unsafe characters", root = "/p/my proj (1)", scope = "x", slug = "my_proj__1_" },
  { name = "long name", root = "/p/" .. ("a"):rep(60), scope = "x", slug = ("a"):rep(40) },
  { name = "filesystem root", root = "/", scope = "x", slug = "review" },
  { name = "trailing slash", root = "/p/duet.nvim/", scope = "x", slug = "duet.nvim" },
}

for _, case in ipairs(key_cases) do
  T["key()"][case.name] = function()
    local key = lua("return S.key(...)", case.root, case.scope)
    eq(key:match("^[%w._-]+$") ~= nil, true)
    eq(key:sub(1, #case.slug + 1), case.slug .. "-")
    eq(#key, #case.slug + 1 + 16)
    eq(lua("return S.key(...)", case.root, case.scope), key)
  end
end

T["key()"]["differs by root and by scope"] = function()
  local keys = lua([[return { S.key("/p/a", "x"), S.key("/q/a", "x"), S.key("/p/a", "y") }]])
  eq(keys[1] ~= keys[2], true)
  eq(keys[1] ~= keys[3], true)
end

local same_root_cases = {
  { name = "trailing slash", root = "/p/a/" },
  { name = "trailing slashes", root = "/p/a//" },
  { name = "double slash", root = "/p//a" },
}

for _, case in ipairs(same_root_cases) do
  T["key()"]["normalizes the root: " .. case.name] = function()
    eq(lua("return S.key(...)", case.root, "x"), lua([[return S.key("/p/a", "x")]]))
  end
end

T["key()"]["a key that is not filename-safe is a programmer error"] = function()
  eq(lua([[return (pcall(S.Store.new, "a/b"))]]), false)
end

-- The model ------------------------------------------------------------------

T["model"] = MiniTest.new_set()

T["model"]["add() gives ids and the fields; get() returns a copy"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, text = "x" })
    local b = s:add({ file = "a.go", file_level = true, text = "f" })
    local copy = s:get(a.id)
    copy.text = "changed"
    return { a = a, b = b, get = s:get(a.id), count = s:count(), missing = s:get(99) or false }
  ]])
  eq(got.a.id, 1)
  eq(got.b.id, 2)
  eq(type(got.a.created_at), "number")
  eq({ got.a.file, got.a.file_level, got.a.side, got.a.start_line, got.a.text }, { "a.go", false, "+", 4, "x" })
  eq({ got.b.file_level, got.b.side, got.b.start_line }, { true, nil, nil })
  eq(got.get, got.a)
  eq(got.count, 2)
  eq(got.missing, false)
end

T["model"]["add() at the same place replaces the text and range, keeping the id"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, end_line = 9, text = "old" })
    s:add({ file = "a.go", side = "-", start_line = 4, text = "other side" })
    s:add({ file = "a.go", file_level = true, text = "file" })
    local b = s:add({ file = "a.go", side = "+", start_line = 4, text = "new" })
    local c = s:add({ file = "a.go", file_level = true, text = "file 2" })
    return { a = a, b = b, c = c, count = s:count() }
  ]])
  eq(got.b.id, got.a.id)
  eq({ got.b.text, got.b.end_line }, { "new", nil })
  eq({ got.c.id, got.c.text }, { 3, "file 2" })
  eq(got.count, 3)
end

T["model"]["update() changes the text and end line only"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, text = "x" })
    local r = {}
    r.text = s:update(a.id, { text = "y" })
    r.range = s:update(a.id, { end_line = 8 })
    r.no_range = s:update(a.id, { end_line = false })
    r.side = { s:update(a.id, { side = "-" }) }
    r.bad_end = { s:update(a.id, { end_line = 2 }) }
    r.missing = { s:update(42, { text = "z" }) }
    r.after = s:get(a.id)
    return r
  ]])
  eq({ got.text.text, got.text.end_line }, { "y", nil })
  eq(got.range.end_line, 8)
  eq(got.no_range.end_line, nil)
  eq(got.side, { vim.NIL, "store: cannot update field 'side'" })
  eq(got.bad_end[1], vim.NIL)
  eq(got.bad_end[2]:find("bad end line", 1, true) ~= nil, true)
  eq(got.missing, { vim.NIL, "store: no annotation 42" })
  eq({ got.after.text, got.after.end_line }, { "y", nil })
end

T["model"]["update() sets and removes a note's saved lines and stale mark, checked"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = " ", start_line = 4, text = "x" })
    local f = s:add({ file = "a.go", file_level = true, text = "f" })
    local r = {}
    r.set = s:update(a.id, { saved = { start_line = 4, end_line = 5, lines = { "four", "five\255" } }, stale = true })
    r.no_stale = s:update(a.id, { stale = false })
    r.no_saved = s:update(a.id, { saved = false })
    local function err(fields)
      return select(2, s:update(a.id, fields))
    end
    r.errors = {
      err({ stale = "yes" }),
      err({ saved = "x" }),
      err({ saved = { start_line = 0, lines = { "a" } } }),
      err({ saved = { start_line = 4, end_line = 3, lines = { "a" } } }),
      err({ saved = { start_line = 4, lines = {} } }),
      err({ saved = { start_line = 4, lines = { 1 } } }),
      select(2, s:update(f.id, { stale = true })),
    }
    r.after = s:get(a.id)
    return r
  ]])
  local FFFD = "\239\191\189"
  eq({ got.set.saved, got.set.stale }, { { start_line = 4, end_line = 5, lines = { "four", "five" .. FFFD } }, true })
  eq({ got.no_stale.stale, got.no_stale.saved ~= nil }, { nil, true })
  eq(got.no_saved.saved, nil)
  eq(got.errors, {
    'store: bad stale "yes" (must be true or absent)',
    "store: saved must be a table",
    "store: bad saved start line 0",
    "store: bad saved end line 3",
    "store: saved lines must be a list of strings, not empty",
    "store: saved lines must be a list of strings, not empty",
    "store: a file-level annotation has no saved lines and is never stale",
  })
  eq({ got.after.saved, got.after.stale }, { nil, nil })
end

T["model"]["update() moves the start line, never onto another annotation"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, end_line = 6, text = "x" })
    local b = s:add({ file = "a.go", side = "+", start_line = 10, text = "y" })
    local c = s:add({ file = "a.go", side = "-", start_line = 3, text = "z" })
    local f = s:add({ file = "a.go", file_level = true, text = "f" })
    local r = {}
    r.moved = s:update(a.id, { start_line = 5 })
    r.both = s:update(a.id, { start_line = 7, end_line = 9 })
    r.onto = { s:update(a.id, { start_line = 10, end_line = false }) }
    r.before_start = { s:update(a.id, { start_line = 12 }) }
    -- Another side of the same line is another place.
    r.other_side = s:update(c.id, { start_line = 10 })
    r.file_level = { s:update(f.id, { start_line = 1 }) }
    r.after = s:list()
    return r
  ]])
  eq({ got.moved.start_line, got.moved.end_line }, { 5, 6 })
  eq({ got.both.start_line, got.both.end_line }, { 7, 9 })
  eq(got.onto, { vim.NIL, "store: another annotation is at a.go:10" })
  eq(got.before_start[1], vim.NIL)
  eq(got.before_start[2]:find("bad end line", 1, true) ~= nil, true)
  eq(got.other_side.start_line, 10)
  eq(got.file_level[1], vim.NIL)
  eq(
    vim.tbl_map(function(a)
      return { a.text, a.start_line or false, a.end_line or false }
    end, got.after),
    { { "f", false, false }, { "x", 7, 9 }, { "z", 10, false }, { "y", 10, false } }
  )
end

T["model"]["delete()"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, text = "x" })
    s:add({ file = "b.go", side = "+", start_line = 1, text = "y" })
    return { s:delete(a.id), s:delete(a.id), s:count(), s:get(a.id) or false }
  ]])
  eq(got, { true, false, 1, false })
end

T["model"]["list() is sorted as format() writes it, files() in the same order"] = function()
  local got = lua([[
    local s = open()
    s:add({ file = "b.go", side = "+", start_line = 1, text = "b" })
    s:add({ file = "a.go", side = "+", start_line = 9, text = "a9" })
    s:add({ file = "a.go", side = "-", start_line = 2, text = "a2" })
    s:add({ file = "a.go", file_level = true, text = "af" })
    local texts = function(list)
      return vim.tbl_map(function(a) return a.text end, list)
    end
    local list = s:list()
    list[1].text = "mutated"
    return { all = texts(s:list()), a = texts(s:list("a.go")), files = s:files() }
  ]])
  eq(got.all, { "af", "a2", "a9", "b" })
  eq(got.a, { "af", "a2", "a9" })
  eq(got.files, { "a.go", "b.go" })
end

local invalid_cases = {
  { name = "not a table", input = "x", err = "must be a table" },
  { name = "no file", input = { side = "+", start_line = 1, text = "x" }, err = "needs a file" },
  { name = "empty file", input = { file = "", side = "+", start_line = 1, text = "x" }, err = "needs a file" },
  { name = "newline in file", input = { file = "a\nb", side = "+", start_line = 1, text = "x" }, err = "line break" },
  {
    name = "carriage return in file",
    input = { file = "a\rb", side = "+", start_line = 1, text = "x" },
    err = "line break",
  },
  { name = "no text", input = { file = "a", side = "+", start_line = 1 }, err = "text must be a string" },
  { name = "bad side", input = { file = "a", side = "x", start_line = 1, text = "x" }, err = "bad side" },
  { name = "no side", input = { file = "a", start_line = 1, text = "x" }, err = "bad side" },
  { name = "no start line", input = { file = "a", side = "+", text = "x" }, err = "bad start line" },
  { name = "line zero", input = { file = "a", side = "+", start_line = 0, text = "x" }, err = "bad start line" },
  {
    name = "fractional line",
    input = { file = "a", side = "+", start_line = 1.5, text = "x" },
    err = "bad start line",
  },
  {
    name = "end line before start",
    input = { file = "a", side = "+", start_line = 3, end_line = 2, text = "x" },
    err = "bad end line",
  },
  {
    name = "file-level with a line",
    input = { file = "a", file_level = true, start_line = 3, text = "x" },
    err = "no side or lines",
  },
  {
    name = "file-level not a boolean",
    input = { file = "a", file_level = 1, text = "x" },
    err = "bad file_level 1",
  },
  {
    name = "file-level a string",
    input = { file = "a", file_level = "true", side = "+", start_line = 1, text = "x" },
    err = "must be a boolean",
  },
}

for _, case in ipairs(invalid_cases) do
  T["model"]["add() rejects bad input: " .. case.name] = function()
    local got = lua(
      [[
      local s = open()
      local a, err = s:add(...)
      return { a or false, err, s:count() }
    ]],
      case.input
    )
    eq(got[1], false)
    eq(vim.startswith(got[2], "store: "), true)
    eq(got[2]:find(case.err, 1, true) ~= nil, true)
    eq(got[3], 0)
  end
end

T["model"]["add() takes a one-line range, as parse() gives it"] = function()
  local got = lua([[
    local s = open()
    local a = assert(s:add({ file = "a", side = "+", start_line = 3, end_line = 3, text = "x" }))
    return require("duet.review.format").format(s:list())
  ]])
  eq(got, "## a:3-3 (+)\nx\n")
end

T["model"]["at() finds the annotation at a place, after moves and deletes too"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "a.go", side = "+", start_line = 4, text = "x" })
    local f = s:add({ file = "a.go", file_level = true, text = "f" })
    s:add({ file = "a.go", side = "-", start_line = 4, text = "old" })
    local r = {}
    local function text(place)
      local found = s:at(place)
      return found and found.text or false
    end
    r.line = text({ file = "a.go", side = "+", start_line = 4 })
    r.other_side = text({ file = "a.go", side = "-", start_line = 4 })
    r.file_level = text({ file = "a.go", file_level = true })
    r.other_file = text({ file = "b.go", side = "+", start_line = 4 })
    r.none = text({ file = "a.go", side = "+", start_line = 5 })
    s:update(a.id, { start_line = 9 })
    r.moved_from = text({ file = "a.go", side = "+", start_line = 4 })
    r.moved_to = text({ file = "a.go", side = "+", start_line = 9 })
    s:delete(f.id)
    r.deleted = text({ file = "a.go", file_level = true })
    -- A copy: changing it changes nothing in the store.
    s:at({ file = "a.go", side = "+", start_line = 9 }).text = "changed"
    r.copy = text({ file = "a.go", side = "+", start_line = 9 })
    s:clear()
    r.cleared = text({ file = "a.go", side = "-", start_line = 4 })
    return r
  ]])
  eq(got, {
    line = "x",
    other_side = "old",
    file_level = "f",
    other_file = false,
    none = false,
    moved_from = false,
    moved_to = "x",
    deleted = false,
    copy = "x",
    cleared = false,
  })
end

T["model"]["find() and each() read the annotations without copies"] = function()
  local got = lua([[
    local s = open()
    local a = s:add({ file = "b.go", side = "+", start_line = 4, text = "x" })
    s:add({ file = "a.go", side = "+", start_line = 1, text = "y" })
    s:add({ file = "b.go", file_level = true, text = "f" })
    local texts = function(file)
      local out = {}
      for x in s:each(file) do
        out[#out + 1] = x.text
      end
      return out
    end
    local found = s:find(a.id)
    local same = found == s:find(a.id)
    s:update(a.id, { text = "new" })
    return { same, found.text, texts(), texts("b.go"), texts("c.go"), s:find(99) or false }
  ]])
  -- In the order they were added; find() gives the stored record, so it sees the update.
  eq(got, { true, "new", { "new", "y", "f" }, { "new", "f" }, {}, false })
end

T["model"]["restore() puts annotations back, not over a place annotated since"] = function()
  local got = lua([[
    local s = open()
    s:add({ file = "a.go", side = "+", start_line = 2, end_line = 3, text = "one" })
    s:add({ file = "a.go", file_level = true, text = "file" })
    s:add({ file = "b.go", side = "-", start_line = 1, text = "two" })
    local handed = s:list()
    s:clear()
    -- Annotated again since: this one stays.
    s:add({ file = "b.go", side = "-", start_line = 1, text = "newer" })
    local skipped = s:restore(handed)
    local bad = s:restore({ { file = "", side = "+", start_line = 1, text = "x" }, 42 })
    return { skipped, bad, require("duet.review.format").format(s:list()) }
  ]])
  eq(got, {
    1,
    0,
    "## a.go (file-level)\nfile\n\n## a.go:2-3 (+)\none\n\n## b.go:1 (-)\nnewer\n",
  })
end

T["model"]["the index follows a store loaded from its file"] = function()
  local got = lua([[
    local s = open("idx")
    local a = s:add({ file = "a.go", side = "+", start_line = 4, text = "x" })
    assert(s:close())
    local t = open("idx")
    local r = { t ~= s, t:get(a.id).text, t:at({ file = "a.go", side = "+", start_line = 4 }).text }
    -- Adding at the same place replaces it, as before the reload.
    local b = t:add({ file = "a.go", side = "+", start_line = 4, text = "y" })
    r[#r + 1] = b.id == a.id
    r[#r + 1] = t:count()
    return r
  ]])
  eq(got, { true, "x", "x", true, 1 })
end

-- One store per key ---------------------------------------------------------------

T["registry"] = MiniTest.new_set()

T["registry"]["Store.new() gives the store open under a key, so no change is lost"] = function()
  local got = lua([[
    local a = open("r")
    local b = open("r")
    a:add({ file = "a.go", side = "+", start_line = 1, text = "from a" })
    b:add({ file = "b.go", side = "+", start_line = 1, text = "from b" })
    assert(a:flush())
    return { rawequal(a, b), rawequal(a, open("other")), saved("r") }
  ]])
  eq(got, { true, false, { "from a", "from b" } })
end

T["registry"]["after close(), Store.new() loads the key from its file again"] = function()
  local got = lua([[
    local a = open("r")
    a:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(a:close())
    local b = open("r")
    return { rawequal(a, b), b:count(), b:list()[1].text }
  ]])
  eq(got, { false, 1, "x" })
end

T["registry"]["a close() that cannot save keeps the store open"] = function()
  local got = lua([[
    vim.fn.mkdir(vim.fs.dirname(S.dir()), "p")
    vim.fn.writefile({}, S.dir())
    local a = open("r")
    a:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    local ok = a:close()
    return { ok or false, rawequal(a, open("r")) }
  ]])
  eq(got, { false, true })
end

-- Persistence ------------------------------------------------------------------

T["persistence"] = MiniTest.new_set()

T["persistence"]["flush() saves; a new Store with the same key lists the same annotations"] = function()
  local got = lua([[
    local s = open("proj-1")
    s:add({ file = "a.go", side = "+", start_line = 4, end_line = 6, text = "range\n## body" })
    s:add({ file = "a.go", file_level = true, text = "file" })
    local gone = s:add({ file = "b.go", side = "-", start_line = 2, text = "gone" })
    s:add({ file = "c.go", side = " ", start_line = 1, text = "ctx" })
    s:delete(gone.id)
    local before = s:list()
    local saved = vim.uv.fs_stat(s:path()) ~= nil
    assert(s:close())
    local again = assert(open("proj-1"))
    local next = again:add({ file = "z.go", side = "+", start_line = 1, text = "z" })
    return {
      saved_before_flush = saved,
      path = s:path(),
      mode = mode(s:path()),
      dir_mode = mode(S.dir()),
      before = before,
      after = again:list(),
      next_id = next.id,
      other = assert(open("proj-2")):count(),
    }
  ]])
  eq(got.saved_before_flush, false)
  eq(got.path, lua([[return vim.fn.stdpath("state") .. "/duet/reviews/proj-1.json"]]))
  eq(got.mode, 384)
  eq(got.dir_mode, 448)
  table.insert(got.before, got.after[#got.after])
  eq(got.after, got.before)
  eq(got.next_id, 5)
  eq(got.other, 0)
end

T["persistence"]["with `dir`, the store is saved there and loaded from there again"] = function()
  local got = lua([[
    local dir = vim.fn.stdpath("state") .. "/duet/elsewhere"
    local s = open("d", { debounce_ms = 60000, dir = dir })
    s:add({ file = "a.go", side = " ", start_line = 2, text = "here" })
    assert(s:close())
    local again = assert(open("d", { dir = dir }))
    return {
      path = s:path(),
      mode = mode(s:path()),
      in_reviews = vim.uv.fs_stat(S.dir() .. "/d.json") ~= nil,
      texts = vim.tbl_map(function(a) return a.text end, again:list()),
    }
  ]])
  eq(got, {
    path = lua([[return vim.fn.stdpath("state") .. "/duet/elsewhere/d.json"]]),
    mode = 384,
    in_reviews = false,
    texts = { "here" },
  })
end

T["persistence"]["the saved file is valid UTF-8: a comment is repaired, a file name refused"] = function()
  local got = lua([[
    local s = open("utf8")
    local a = assert(s:add({ file = "café.go", side = "+", start_line = 1, text = "caf\233 \255" }))
    local edited = assert(s:update(a.id, { text = "x\128" }))
    local bad, err = s:add({ file = "caf\233.go", side = "+", start_line = 1, text = "t" })
    assert(s:flush())
    local content = table.concat(vim.fn.readfile(s:path(), "b"), "\n")
    return { text = a.text, edited = edited.text, bad = bad, err = err, content = content, count = s:count() }
  ]])
  local FFFD = "\239\191\189"
  eq(got.text, "caf" .. FFFD .. " " .. FFFD)
  eq(got.edited, "x" .. FFFD)
  eq(got.bad, nil)
  eq(got.err, "store: file name 'caf" .. FFFD .. ".go' is not valid UTF-8, which the saved review must be")
  eq(got.count, 1)
  eq(h.is_utf8(got.content), true)
  eq(lua([[return saved("utf8")]]), { "x" .. FFFD })
end

T["persistence"]["a file saved with invalid UTF-8: text is repaired, a bad file name left out"] = function()
  local got = lua([[
    vim.fn.mkdir(S.dir(), "p")
    local path = S.dir() .. "/old.json"
    local f = assert(io.open(path, "wb"))
    f:write('{"version":1,"key":"old","next_id":3,"annotations":['
      .. '{"id":1,"file":"a.go","file_level":true,"text":"t\255","created_at":1},'
      .. '{"id":2,"file":"caf\233.go","file_level":true,"text":"x","created_at":1}]}')
    f:close()
    local s = assert(open("old"))
    local listed = vim.tbl_map(function(a) return { a.file, a.text } end, s:list())
    assert(s:add({ file = "b.go", file_level = true, text = "new" }))
    assert(s:flush())
    return { listed = listed, content = table.concat(vim.fn.readfile(path, "b"), "\n"), notes = _G.notes, path = path }
  ]])
  local FFFD = "\239\191\189"
  eq(got.listed, { { "a.go", "t" .. FFFD } })
  eq(h.is_utf8(got.content), true)
  local data = vim.json.decode(got.content)
  eq(#data.annotations, 2)
  eq(data.annotations[1].text, "t" .. FFFD)
  eq(data.next_id, 4)
  eq(#got.notes, 1)
  eq(
    got.notes[1].msg,
    ("[duet] store: %s: left out 1 annotation(s) on files whose names are not valid UTF-8: caf%s.go"):format(
      got.path,
      FFFD
    )
  )
end

T["persistence"]["a note's saved lines and stale mark are saved and loaded; malformed ones are dropped"] = function()
  local got = lua([[
    local s = open("notes-1")
    local a = s:add({ file = "a.go", side = " ", start_line = 4, text = "x" })
    s:update(a.id, { saved = { start_line = 4, lines = { "four" } }, stale = true })
    assert(s:close())
    local again = assert(open("notes-1"))
    local loaded = again:get(a.id)
    assert(again:close())
    vim.fn.mkdir(S.dir(), "p")
    local path = S.dir() .. "/bad.json"
    local f = assert(io.open(path, "wb"))
    f:write('{"version":1,"key":"bad","next_id":4,"annotations":['
      .. '{"id":1,"file":"a.go","side":" ","start_line":2,"text":"t","created_at":1,'
      .. '"saved":{"start_line":2,"lines":[]},"stale":true},'
      .. '{"id":2,"file":"a.go","file_level":true,"text":"f","created_at":1,"stale":true},'
      .. '{"id":3,"file":"a.go","side":" ","start_line":5,"text":"u","created_at":1,'
      .. '"saved":{"start_line":5,"lines":["five"]}}]}')
    f:close()
    local bad = assert(open("bad"))
    return {
      loaded = { loaded.saved, loaded.stale },
      bad = vim.tbl_map(function(b) return { b.id, b.saved or false, b.stale or false } end, bad:list()),
    }
  ]])
  eq(got.loaded, { { start_line = 4, lines = { "four" } }, true })
  eq(got.bad, {
    { 2, false, false },
    { 1, false, false },
    { 3, { start_line = 5, lines = { "five" } }, false },
  })
end

T["persistence"]["a change is saved after the debounce, without flush()"] = function()
  lua([[
    _G.s = open("timed", { debounce_ms = 20 })
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
  ]])
  lua([[wait(function() return vim.uv.fs_stat(s:path()) ~= nil end)]])
  eq(lua([[return saved("timed")]]), { "x" })
  -- A later change is saved too.
  lua([[s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })]])
  eq(lua([[return wait(function() return #(saved("timed") or {}) == 2 end)]]), true)
end

T["persistence"]["changes are flushed when Neovim exits"] = function()
  local path = lua([[
    local s = open("exit")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    return s:path()
  ]])
  eq(vim.uv.fs_stat(path), nil)
  -- Keep the child's dirs: child.stop() would remove them with the file.
  local home = child.home
  child.home = nil
  child.stop()
  eq(vim.uv.fs_stat(path) ~= nil, true)
  vim.fn.delete(home, "rf")
end

T["persistence"]["clear() removes the file at once"] = function()
  local got = lua([[
    local s = open("c")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    local before = vim.uv.fs_stat(s:path()) ~= nil
    assert(s:clear())
    local cleared = vim.uv.fs_stat(s:path()) == nil
    assert(s:close())
    return { before, cleared, vim.uv.fs_stat(s:path()) == nil, assert(open("c")):count() }
  ]])
  eq(got, { true, true, true, 0 })
end

T["persistence"]["deleting the last annotation keeps the file, so ids are not reused"] = function()
  local got = lua([[
    local s = open("d")
    local a = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    s:delete(a.id)
    assert(s:close())
    local kept = vim.uv.fs_stat(s:path()) ~= nil
    local again = assert(open("d"))
    local b = again:add({ file = "a.go", side = "+", start_line = 1, text = "y" })
    return { kept, saved("d"), a.id, b.id }
  ]])
  eq(got, { true, {}, 1, 2 })
end

local text_cases = {
  { name = "trailing newline", text = "a\n", want = "a" },
  { name = "trailing newlines", text = "a\n\n\n", want = "a" },
  { name = "CRLF line ends", text = "a\r\nb\r\n", want = "a\nb" },
  { name = "CR at the end", text = "a\r", want = "a" },
  { name = "CR inside a line kept", text = "a\rb", want = "a\rb" },
  { name = "blank lines inside kept", text = "a\n\nb", want = "a\n\nb" },
}

for _, case in ipairs(text_cases) do
  T["persistence"]["text is kept as the format reads it back: " .. case.name] = function()
    local got = lua(
      [[
      local text = ...
      local F = require("duet.review.format")
      local s = open()
      local a = s:add({ file = "z.go", side = "+", start_line = 1, text = text })
      local b = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
      b = s:update(b.id, { text = text })
      local back = {}
      for _, r in ipairs(assert(F.parse(F.format(s:list())))) do
        back[#back + 1] = r.text
      end
      return { a.text, b.text, back }
    ]],
      case.text
    )
    eq(got, { case.want, case.want, { case.want, case.want } })
  end
end

local corrupt_cases = {
  { name = "not JSON", content = "{nope" },
  { name = "wrong version", content = [[{"version":2,"next_id":1,"annotations":[]}]] },
  { name = "no annotations", content = [[{"version":1,"next_id":1}]] },
  {
    name = "bad annotation",
    content = [[{"version":1,"next_id":2,"annotations":[{"id":1,"created_at":0,"file":"a","side":"?","start_line":1,"text":"x"}]}]],
  },
  {
    name = "a null in the list",
    content = [[{"version":1,"next_id":3,"annotations":[null,{"id":2,"created_at":0,"file":"a","file_level":true,"text":"x"}]}]],
  },
  { name = "annotations not a list", content = [[{"version":1,"next_id":1,"annotations":{"a":1}}]] },
  {
    name = "duplicate id",
    content = [[{"version":1,"next_id":3,"annotations":[{"id":1,"created_at":0,"file":"a","file_level":true,"text":"x"},{"id":1,"created_at":0,"file":"b","file_level":true,"text":"y"}]}]],
  },
  {
    name = "two at one place",
    content = [[{"version":1,"next_id":3,"annotations":[{"id":1,"created_at":0,"file":"a","side":"+","start_line":4,"text":"x"},{"id":2,"created_at":0,"file":"a","side":"+","start_line":4,"text":"y"}]}]],
  },
  {
    name = "id not below next_id",
    content = [[{"version":1,"next_id":1,"annotations":[{"id":1,"created_at":0,"file":"a","file_level":true,"text":"x"}]}]],
  },
}

for _, case in ipairs(corrupt_cases) do
  T["persistence"]["a file that cannot be read is an error and is kept: " .. case.name] = function()
    local got = lua(
      [[
      local content = ...
      local path = S.dir() .. "/bad.json"
      vim.fn.mkdir(S.dir(), "p")
      vim.fn.writefile({ content }, path)
      local s, err = open("bad")
      return { s or false, err, vim.fn.readfile(path)[1] }
    ]],
      case.content
    )
    eq(got[1], false)
    eq(vim.startswith(got[2], "store: cannot read "), true)
    eq(got[3], case.content)
  end
end

T["persistence"]["a timed save that fails warns again only after a save succeeded"] = function()
  local got = lua([[
    local function block()
      vim.fn.delete(S.dir(), "rf")
      vim.fn.mkdir(vim.fs.dirname(S.dir()), "p")
      vim.fn.writefile({}, S.dir())
    end
    block()
    local s = open("w", { debounce_ms = 10 })
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    wait(function() return #notes > 0 end)
    vim.fn.delete(S.dir())
    assert(s:flush())
    block()
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    wait(function() return #notes > 1 end)
    return #notes
  ]])
  eq(got, 2)
end

T["persistence"]["a timed save that fails warns once"] = function()
  local got = lua([[
    -- A file where the store's directory should be.
    vim.fn.mkdir(vim.fs.dirname(S.dir()), "p")
    vim.fn.writefile({}, S.dir())
    local s = open("w", { debounce_ms = 10 })
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    wait(function() return #notes > 0 end)
    -- Count the timed save's attempts, and wait for the second.
    local attempts, flush = 0, s.flush
    s.flush = function(self)
      attempts = attempts + 1
      return flush(self)
    end
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    assert(wait(function() return attempts > 0 end))
    s.flush = nil
    local ok, err = s:flush()
    return { #notes, notes[1].level, ok or false, err }
  ]])
  eq(got[1], 1)
  eq(got[2], vim.log.levels.WARN)
  eq(got[3], false)
  eq(vim.startswith(got[4], "store: cannot write "), true)
end

-- Another editor saved the same store --------------------------------------------

T["another editor"] = MiniTest.new_set()

T["another editor"]["a save keeps the annotations both editors added"] = function()
  local got = lua([[
    local s = open("two")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "mine 1" })
    assert(s:flush())
    s:add({ file = "a.go", side = "+", start_line = 2, text = "mine 2" })
    other_save("two", function(data)
      table.insert(data.annotations, theirs(2, 5, "theirs"))
      data.next_id = 3
    end)
    assert(s:flush())
    return { saved("two"), vim.tbl_map(function(a) return { a.id, a.text } end, s:list()), #notes }
  ]])
  eq(got[1], { "mine 1", "mine 2", "theirs" })
  -- Their id 2 was taken here: theirs is numbered after it.
  eq(got[2], { { 1, "mine 1" }, { 2, "mine 2" }, { 3, "theirs" } })
  eq(got[3], 0)
end

T["another editor"]["the save on exit merges too"] = function()
  local path = lua([[
    local s = open("exit2")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "mine 1" })
    assert(s:flush())
    s:add({ file = "a.go", side = "+", start_line = 2, text = "mine 2" })
    other_save("exit2", function(data)
      table.insert(data.annotations, theirs(2, 5, "theirs"))
      data.next_id = 3
    end)
    return s:path()
  ]])
  local home = child.home
  child.home = nil
  child.stop()
  local data = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  vim.fn.delete(home, "rf")
  eq(
    vim.tbl_map(function(a)
      return a.text
    end, data.annotations),
    { "mine 1", "mine 2", "theirs" }
  )
end

T["another editor"]["its deletes and edits are taken where this editor changed nothing"] = function()
  local got = lua([[
    local s = open("de")
    local a = s:add({ file = "a.go", side = "+", start_line = 1, text = "deleted there" })
    local b = s:add({ file = "a.go", side = "+", start_line = 2, text = "edited there" })
    s:add({ file = "a.go", side = "+", start_line = 3, text = "kept" })
    assert(s:flush())
    other_save("de", function(data)
      table.remove(data.annotations, 1)
      data.annotations[1].text = "edit"
      data.annotations[1].start_line = 7
    end)
    s:add({ file = "a.go", side = "+", start_line = 4, text = "new here" })
    assert(s:flush())
    local moved = s:get(b.id)
    return { saved("de"), s:get(a.id) or false, moved.start_line, #notes }
  ]])
  eq(got, { { "edit", "kept", "new here" }, false, 7, 0 })
end

T["another editor"]["when both changed one annotation, this editor's is kept, with one warning"] = function()
  local got = lua([[
    local s = open("both")
    local a = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    local b = s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    assert(s:flush())
    other_save("both", function(data)
      data.annotations[1].text = "theirs x"
      table.remove(data.annotations, 2)
    end)
    s:update(a.id, { text = "mine x" })
    s:update(b.id, { text = "mine y" })
    assert(s:flush())
    return { saved("both"), #notes, notes[1] and notes[1].level, notes[1] and notes[1].msg }
  ]])
  eq(got[1], { "mine x", "mine y" })
  eq(got[2], 1)
  eq(got[3], vim.log.levels.WARN)
  eq(
    got[4]:find("2 annotation(s) changed both in this editor and in another one: this editor's version kept", 1, true)
      ~= nil,
    true
  )
end

T["another editor"]["a conflict while Neovim exits is logged, not shown"] = function()
  lua([[
    local s = open("bye")
    local a = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    other_save("bye", function(data)
      data.annotations[1].text = "theirs"
    end)
    s:update(a.id, { text = "mine" })
  ]])
  local path = lua([[return S.dir() .. "/bye.json"]])
  local log = lua([[return vim.fn.stdpath("log") .. "/duet.log"]])
  local notes_file = lua([[return vim.fn.stdpath("state") .. "/notes.json"]])
  -- Write the notes shown up to the end, after the store's flush on exit (VimLeavePre).
  lua(
    [[
    local file = ...
    vim.api.nvim_create_autocmd("VimLeave", {
      callback = function()
        vim.fn.writefile({ vim.json.encode(notes) }, file)
      end,
    })
  ]],
    notes_file
  )
  local home = child.home
  child.home = nil
  child.stop()
  local saved_data = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  local shown = vim.json.decode(table.concat(vim.fn.readfile(notes_file), "\n"))
  local logged = table.concat(vim.fn.readfile(log), "\n")
  vim.fn.delete(home, "rf")
  eq(saved_data.annotations[1].text, "mine")
  eq(#shown, 0)
  eq(logged:find("changed both in this editor and in another one", 1, true) ~= nil, true)
end

T["another editor"]["ids of this editor's annotations never change; theirs get fresh ones"] = function()
  local got = lua([[
    local s = open("ids")
    local a = s:add({ file = "a.go", side = "+", start_line = 1, text = "one" })
    assert(s:flush())
    local b = s:add({ file = "a.go", side = "+", start_line = 2, text = "two" })
    -- The other editor created its own id 1 and 2 in the same second as these.
    other_save("ids", function(data)
      data.annotations = {
        { id = 1, uid = "there-1", file = "a.go", file_level = false, side = "+", start_line = 5, text = "five", created_at = a.created_at },
        { id = 2, uid = "there-2", file = "a.go", file_level = false, side = "+", start_line = 6, text = "six", created_at = b.created_at },
      }
      data.next_id = 3
    end)
    assert(s:flush())
    local out = {}
    for x in s:each() do
      out[#out + 1] = { x.id, x.text }
    end
    return { out, s:get(a.id) == nil, s:get(b.id).text }
  ]])
  -- "one" is gone: the other editor's save does not hold it, and this editor did not change it.
  eq(got[1], { { 2, "two" }, { 3, "five" }, { 4, "six" } })
  eq({ got[2], got[3] }, { true, "two" })
end

T["another editor"]["a copy taken in on reopen is known: its later delete there is taken"] = function()
  local got = lua([[
    local s = open("re")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    other_save("re", function(data)
      table.insert(data.annotations, theirs(2, 5, "theirs"))
      data.next_id = 3
    end)
    -- Opened again: "theirs" is taken in (as id 3: 2 is "y" here), not yet saved.
    open("re")
    local before = vim.tbl_map(function(a) return { a.id, a.text } end, s:list())
    other_save("re", function(data)
      table.remove(data.annotations, 2)
    end)
    assert(s:flush())
    return { before, saved("re") }
  ]])
  eq(got[1], { { 1, "x" }, { 2, "y" }, { 3, "theirs" } })
  eq(got[2], { "x", "y" })
end

T["another editor"]["each annotation is saved with a uid; one saved without gets one on load"] = function()
  local got = lua([[
    local path = S.dir() .. "/uid.json"
    vim.fn.mkdir(S.dir(), "p")
    vim.fn.writefile({ [=[{"version":1,"next_id":2,"annotations":[{"id":1,"created_at":7,"file":"a.go","side":"+","start_line":1,"text":"old"}]}]=] }, path)
    local s = open("uid")
    local legacy = s:get(1).uid
    local a = s:add({ file = "a.go", side = "+", start_line = 2, text = "new" })
    assert(s:flush())
    local data = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
    return { legacy, a.uid, data.annotations[1].uid, data.annotations[2].uid }
  ]])
  eq(type(got[1]), "string")
  eq(vim.startswith(got[1], "legacy-1-7-"), true)
  eq(type(got[2]) == "string" and got[2] ~= "" and got[2] ~= got[1], true)
  eq({ got[3], got[4] }, { got[1], got[2] })
end

T["another editor"]["a review opened again takes in its save, and tells on_merge()"] = function()
  local got = lua([[
    local s = open("reopen")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "mine" })
    assert(s:flush())
    _G.merged = 0
    s:on_merge(function() merged = merged + 1 end)
    local off = s:on_merge(function() merged = merged + 100 end)
    off()
    other_save("reopen", function(data)
      table.insert(data.annotations, theirs(2, 5, "theirs"))
      data.next_id = 3
    end)
    local again = open("reopen")
    wait(function() return merged > 0 end)
    return { rawequal(s, again), vim.tbl_map(function(a) return a.text end, again:list()), merged }
  ]])
  eq(got, { true, { "mine", "theirs" }, 1 })
end

T["another editor"]["clear() keeps what it added since, and removes the rest"] = function()
  local got = lua([[
    local s = open("cl")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "known" })
    assert(s:flush())
    other_save("cl", function(data)
      table.insert(data.annotations, theirs(2, 5, "theirs"))
      data.next_id = 3
    end)
    assert(s:clear())
    return { saved("cl"), s:count() }
  ]])
  eq(got, { { "theirs" }, 1 })
end

T["another editor"]["a changed file that cannot be read is not overwritten"] = function()
  local got = lua([[
    local s = open("bad2")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    local path = s:path()
    vim.fn.writefile({ "not json" }, path .. ".other")
    assert(vim.uv.fs_rename(path .. ".other", path))
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    local ok, err = s:flush()
    return { ok or false, err, vim.fn.readfile(path), s:count() }
  ]])
  eq(got[1], false)
  eq(
    vim.startswith(got[2], "store: " .. lua([[return S.dir()]]) .. "/bad2.json changed on disk and cannot be read: "),
    true
  )
  eq(got[3], { "not json" })
  eq(got[4], 2)
end

T["another editor"]["clear() does not remove a changed file that cannot be read"] = function()
  local got = lua([[
    local s = open("bad3")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    local path = s:path()
    vim.fn.writefile({ '{"version":2}' }, path .. ".other")
    assert(vim.uv.fs_rename(path .. ".other", path))
    local ok, err = s:clear()
    -- A later save fails the same way, and leaves the file too.
    local flushed = s:flush()
    return { ok or false, err, vim.fn.readfile(path), s:count(), flushed or false }
  ]])
  eq(got[1], false)
  eq(got[2]:find("bad3.json changed on disk and cannot be read: unsupported version 2", 1, true) ~= nil, true)
  eq(got[3], { '{"version":2}' })
  eq(got[4], 0)
  eq(got[5], false)
end

local dropped_cases = {
  {
    name = "a delete",
    act = "s:delete(a.id); assert(s:flush())",
    want = "review: 1 annotation(s) deleted in this editor had been changed in another one: still deleted",
  },
  {
    name = "clear()",
    act = "assert(s:clear())",
    want = "review: 1 removed annotation(s) had been changed in another editor: those changes are removed too",
  },
}

for _, case in ipairs(dropped_cases) do
  T["another editor"]["removed here, changed there: the warning says so: " .. case.name] = function()
    local got = lua(
      [[
      local act = ...
      _G.s = open("drop")
      _G.a = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
      assert(s:flush())
      other_save("drop", function(data)
        data.annotations[1].text = "theirs"
      end)
      assert(loadstring(act))()
      return { #notes, notes[1] and notes[1].msg or "", saved("drop") or false }
    ]],
      case.act
    )
    eq(got[1], 1)
    eq(got[2]:find(case.want, 1, true) ~= nil, true)
    eq(got[2]:find("version kept", 1, true), nil)
  end
end

T["another editor"]["a save right after this editor's rename is not taken for its own"] = function()
  local got = lua([[
    local s = open("race")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    -- The other editor saves just after this editor's write renamed its file into place.
    local rename = vim.uv.fs_rename
    vim.uv.fs_rename = function(from, to)
      local ok, err = rename(from, to)
      vim.uv.fs_rename = rename
      other_save("race", function(data)
        table.insert(data.annotations, theirs(9, 5, "theirs"))
        data.next_id = 10
      end)
      return ok, err
    end
    assert(s:flush())
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    assert(s:flush())
    return saved("race")
  ]])
  eq(got, { "x", "y", "theirs" })
end

T["another editor"]["clear(handed) keeps one merged in after the hand-over took its list"] = function()
  local got = lua([[
    local s = open("hand")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "A1" })
    assert(s:flush())
    other_save("hand", function(data)
      table.insert(data.annotations, theirs(9, 5, "B-N"))
      data.next_id = 10
    end)
    s:add({ file = "a.go", side = "+", start_line = 2, text = "A2 unsaved" })
    -- The hand-over takes the list, the view's teardown saves (merging B-N in), then clears.
    local handed = s:list()
    assert(s:flush())
    local merged = s:count()
    assert(s:clear(handed))
    return { #handed, merged, vim.tbl_map(function(a) return a.text end, s:list()), saved("hand") }
  ]])
  eq(got, { 2, 3, { "B-N" }, { "B-N" } })
end

T["persistence"]["clear(handed) removes only those; clear() all, and the file once none is left"] = function()
  local got = lua([[
    local s = open("part")
    local x = s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    assert(s:flush())
    assert(s:clear({ x }))
    local after_part = { s:count(), saved("part") }
    assert(s:clear())
    return { after_part, s:count(), saved("part") or false }
  ]])
  eq(got, { { 1, { "y" } }, 0, false })
end

T["another editor"]["an unchanged file is not read again"] = function()
  local got = lua([[
    local s = open("same")
    s:add({ file = "a.go", side = "+", start_line = 1, text = "x" })
    assert(s:flush())
    local reads, io_open = 0, io.open
    io.open = function(path, ...)
      if path == s:path() then
        reads = reads + 1
      end
      return io_open(path, ...)
    end
    local merged = 0
    s:on_merge(function() merged = merged + 1 end)
    s:add({ file = "a.go", side = "+", start_line = 2, text = "y" })
    assert(s:flush())
    open("same")
    assert(s:clear())
    io.open = io_open
    return { reads, merged, saved("same") or false }
  ]])
  eq(got, { 0, 0, false })
end

return T
