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

T["persistence"]["a file saved with invalid UTF-8: text is repaired, a file name refused"] = function()
  local got = lua([[
    vim.fn.mkdir(S.dir(), "p")
    local function put(key, file, text)
      local f = assert(io.open(S.dir() .. "/" .. key .. ".json", "wb"))
      f:write('{"version":1,"key":"' .. key .. '","next_id":2,"annotations":[{"id":1,"file":"' .. file
        .. '","file_level":true,"text":"' .. text .. '","created_at":1}]}')
      f:close()
    end
    put("text", "a.go", "t\255")
    put("name", "caf\233.go", "t")
    local s = assert(open("text"))
    local listed = s:list()[1].text
    assert(s:add({ file = "b.go", file_level = true, text = "new" }))
    assert(s:flush())
    local bad, err = open("name")
    return {
      listed = listed,
      content = table.concat(vim.fn.readfile(s:path(), "b"), "\n"),
      bad = bad,
      err = err,
      path = S.dir() .. "/name.json",
    }
  ]])
  local FFFD = "\239\191\189"
  eq(got.listed, "t" .. FFFD)
  eq(h.is_utf8(got.content), true)
  eq(vim.json.decode(got.content).annotations[1].text, "t" .. FFFD)
  eq(got.bad, nil)
  eq(
    got.err,
    ("store: cannot read %s: store: file name 'caf%s.go' is not valid UTF-8, which the saved review must be"):format(
      got.path,
      FFFD
    )
  )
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

return T
