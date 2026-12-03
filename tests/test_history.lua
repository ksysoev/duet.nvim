-- Unit tests of duet.history (issue #26): the files record() writes, read() and list() give
-- back, and prune() removes.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The child has an isolated stdpath("state"), where the history is saved.
local child = h.new_child()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua([[
        _G.H = require("duet.history")
        _G.content = function(path)
          local fd = assert(vim.uv.fs_open(path, "r", 0))
          local data = vim.uv.fs_read(fd, vim.uv.fs_fstat(fd).size, 0)
          vim.uv.fs_close(fd)
          return data
        end
        _G.mode = function(path)
          return vim.uv.fs_stat(path).mode % 512
        end
        -- Set the modification time of `path` `days` days back.
        _G.age = function(path, days)
          local t = os.time() - days * 86400
          assert(vim.uv.fs_utime(path, t, t))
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

local TEXT = "## a.lua:2 (+)\nrename\n\n## a.lua:6 (-)\n## not a header\n"
-- 2026-12-03 10:15:00 in the child's local time.
local TIME = "os.time({ year = 2026, month = 12, day = 3, hour = 10, min = 15, sec = 0 })"

-- record() and read() ----------------------------------------------------------

T["record()"] = MiniTest.new_set()

T["record()"]["writes the front matter and the text exactly, mode 0600, and read() gives them back"] = function()
  local got = lua(
    ([[
    local path = assert(H.record({ root = "/p/proj", scope = "main...HEAD (2 commits)", agent = "claude",
      outcome = "submit", text = ..., time = %s }))
    return { vim.fs.basename(path), vim.fs.basename(vim.fs.dirname(path)), content(path), mode(path), H.read(path) }
  ]]):format(TIME),
    TEXT
  )
  eq(got[1], "20261203-101500-main...HEAD__2_commits_.md")
  eq(got[2]:match("^proj%-%x%x%x%x%x%x%x%x$") ~= nil, true)
  eq(
    got[3],
    "---\nscope: main...HEAD (2 commits)\nagent: claude\noutcome: submit\ndate: 2026-12-03 10:15:00\n---\n\n" .. TEXT
  )
  eq(got[4], 384)
  local entry = got[5]
  entry.path = nil
  eq(entry, {
    scope = "main...HEAD (2 commits)",
    agent = "claude",
    outcome = "submit",
    date = "2026-12-03 10:15:00",
    text = TEXT,
  })
end

local name_cases = {
  { name = "slashes and spaces", scope = "document: docs/plan v2.md", file = "document__docs_plan_v2.md" },
  { name = "a line break", scope = "a\nb", file = "a_b", front = "a b" },
  { name = "empty", scope = "", file = "review" },
  { name = "long", scope = ("x"):rep(100), file = ("x"):rep(60) },
}

for _, case in ipairs(name_cases) do
  T["record()"]["scope: " .. case.name] = function()
    local got = lua(
      ([[
      local path = assert(H.record({ root = "/p/proj", scope = ..., outcome = "flush", text = "x", time = %s }))
      return { vim.fs.basename(path), H.read(path) }
    ]]):format(TIME),
      case.scope
    )
    eq(got[1], "20261203-101500-" .. case.file .. ".md")
    eq(got[2].scope, case.front or case.scope)
    eq(got[2].agent, "none")
    eq(got[2].text, "x")
  end
end

T["record()"]["a name taken gets ~2, then ~3, also for a scope ending in -<digits>"] = function()
  local got = lua(([[
    local out = {}
    for _, scope in ipairs({ "s", "s", "s", "s-2", "s-2" }) do
      local path = assert(H.record({ root = "/p/proj", scope = scope, outcome = "submit", text = "t", time = %s }))
      out[#out + 1] = vim.fs.basename(path)
    end
    return out
  ]]):format(TIME))
  eq(got, {
    "20261203-101500-s.md",
    "20261203-101500-s~2.md",
    "20261203-101500-s~3.md",
    "20261203-101500-s-2.md",
    "20261203-101500-s-2~2.md",
  })
end

T["record()"]["projects of the same name have their own directory"] = function()
  local got = lua([[
    return { H.repo_dir("/a/proj"), H.repo_dir("/b/proj"), H.repo_dir("/a/proj/") }
  ]])
  eq(got[1] ~= got[2], true)
  eq(got[1], got[3])
end

T["read()"] = MiniTest.new_set()

T["read()"]["a file without front matter is an error"] = function()
  local got = lua([[
    local path = vim.fn.tempname()
    vim.fn.writefile({ "just text" }, path)
    return { H.read(path) }
  ]])
  eq(got[1], vim.NIL)
  eq(got[2]:find("no front matter", 1, true) ~= nil, true)
end

-- list() -------------------------------------------------------------------------

T["list()"] = MiniTest.new_set()

T["list()"]["gives the project's entries, newest first, without unreadable files or other projects"] = function()
  local got = lua([[
    local base = os.time({ year = 2026, month = 12, day = 3, hour = 10, min = 0, sec = 0 })
    H.record({ root = "/p/proj", scope = "one", outcome = "submit", text = "1", time = base })
    H.record({ root = "/p/proj", scope = "three", outcome = "submit", text = "3", time = base + 120 })
    H.record({ root = "/p/proj", scope = "two", outcome = "discard", text = "2", time = base + 60 })
    H.record({ root = "/p/other", scope = "x", outcome = "submit", text = "x", time = base })
    vim.fn.writefile({ "garbage" }, H.repo_dir("/p/proj") .. "/20261203-110000-bad.md")
    return vim.tbl_map(function(e) return e.text end, H.list("/p/proj"))
  ]])
  eq(got, { "3", "2", "1" })
end

-- Files of one second, all with the same modification time: the ~N suffix record() gives a
-- name taken orders them, numerically (no suffix is 1); a scope's own -N is not a suffix.
local order_cases = {
  {
    name = "no suffix, ~2, ~3",
    files = { "20261203-101500-s.md", "20261203-101500-s~3.md", "20261203-101500-s~2.md" },
    want = { "20261203-101500-s~3.md", "20261203-101500-s~2.md", "20261203-101500-s.md" },
  },
  {
    name = "~10 after ~9",
    files = { "20261203-101500-s~9.md", "20261203-101500-s~10.md", "20261203-101500-s.md" },
    want = { "20261203-101500-s~10.md", "20261203-101500-s~9.md", "20261203-101500-s.md" },
  },
  {
    name = "a scope ending in -<digits> has no suffix",
    files = { "20261203-101500-b-9.md", "20261203-101500-a~2.md" },
    want = { "20261203-101500-a~2.md", "20261203-101500-b-9.md" },
  },
  {
    name = "a later second first, whatever its suffix",
    files = { "20261203-101500-s~5.md", "20261203-101501-s.md" },
    want = { "20261203-101501-s.md", "20261203-101500-s~5.md" },
  },
}

for _, case in ipairs(order_cases) do
  T["list()"]["within one second, by the ~N suffix: " .. case.name] = function()
    local got = lua(
      [[
      local files = ...
      local dir = H.repo_dir("/p/proj")
      vim.fn.mkdir(dir, "p")
      local t = os.time()
      for _, name in ipairs(files) do
        local path = dir .. "/" .. name
        vim.fn.writefile({ "---", "scope: s", "---", "", name }, path)
        assert(vim.uv.fs_utime(path, t, t))
      end
      return vim.tbl_map(function(e) return vim.fs.basename(e.path) end, H.list("/p/proj"))
    ]],
      case.files
    )
    eq(got, case.want)
  end
end

T["list()"]["is empty for a project without history"] = function()
  eq(lua("return H.list('/p/none')"), {})
end

-- prune() --------------------------------------------------------------------------

T["prune()"] = MiniTest.new_set()

T["prune()"]["removes files older than keep_days and empty directories, keeps newer ones"] = function()
  local got = lua([[
    local old = assert(H.record({ root = "/p/a", scope = "old", outcome = "submit", text = "o" }))
    local new = assert(H.record({ root = "/p/a", scope = "new", outcome = "submit", text = "n" }))
    local gone = assert(H.record({ root = "/p/b", scope = "old", outcome = "submit", text = "g" }))
    age(old, 31)
    age(new, 29)
    age(gone, 40)
    local removed = H.prune()
    return {
      removed,
      vim.uv.fs_stat(old) ~= nil,
      vim.uv.fs_stat(new) ~= nil,
      vim.uv.fs_stat(gone) ~= nil,
      vim.uv.fs_stat(H.repo_dir("/p/b")) ~= nil,
    }
  ]])
  eq(got, { 2, false, true, false, false })
end

T["prune()"]["record() prunes after writing"] = function()
  local got = lua([[
    local old = assert(H.record({ root = "/p/a", scope = "old", outcome = "submit", text = "o" }))
    age(old, 40)
    H.record({ root = "/p/a", scope = "new", outcome = "submit", text = "n" })
    return vim.uv.fs_stat(old) ~= nil
  ]])
  eq(got, false)
end

T["prune()"]["a prune that throws does not fail record(): the entry is saved, the error logged"] = function()
  local got = lua([[
    H.prune = function() error("boom") end
    local path, err = H.record({ root = "/p/a", scope = "s", outcome = "submit", text = "t" })
    local log = table.concat(vim.fn.readfile(require("duet.log").path()), "\n")
    return { path ~= nil and vim.uv.fs_stat(path) ~= nil, err, log:find("history: pruning failed", 1, true) ~= nil }
  ]])
  eq(got, { true, vim.NIL, true })
end

T["prune()"]["keep_days = 0 removes nothing"] = function()
  local got = lua([[
    require("duet").setup({ history = { keep_days = 0 } })
    local old = assert(H.record({ root = "/p/a", scope = "old", outcome = "submit", text = "o" }))
    age(old, 4000)
    return { H.prune(), vim.uv.fs_stat(old) ~= nil }
  ]])
  eq(got, { 0, true })
end

T["prune()"]["without a history directory removes nothing"] = function()
  eq(lua("return H.prune()"), 0)
end

-- complete() and the command's arguments ----------------------------------------------------

T["cmd_history()"] = MiniTest.new_set()

T["cmd_history()"]["completes resend as the first word only"] = function()
  eq(lua("return { H.complete('', {}), H.complete('re', {}), H.complete('x', {}), H.complete('', { 'resend' }) }"), {
    { "resend" },
    { "resend" },
    {},
    {},
  })
end

T["cmd_history()"]["an unknown argument is an error"] = function()
  eq(lua("return { H.cmd_history({ 'bogus' }) }"), { vim.NIL, "history: unknown argument 'bogus'" })
  eq(lua("return { H.cmd_history({ 'resend', 'x' }) }"), { vim.NIL, "history: unknown argument 'x'" })
end

return T
