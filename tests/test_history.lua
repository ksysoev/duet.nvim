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
    kind = "review",
    time = 0,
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

-- read_only: only true is written, after the date; read() gives it back.
local read_only_cases = {
  { name = "true is saved", read_only = true, line = "read_only: true\n", want = true },
  { name = "false: no key", read_only = false, line = "", want = vim.NIL },
  { name = "none: no key", line = "", want = vim.NIL },
}

for _, case in ipairs(read_only_cases) do
  T["record()"]["read_only: " .. case.name] = function()
    local got = lua(
      ([[
      local path = assert(H.record({ root = "/p/proj", scope = "s", agent = "claude", outcome = "discard",
        text = "x", time = %s, read_only = ... }))
      local entry = H.read(path)
      return { content(path), entry.read_only == nil and vim.NIL or entry.read_only }
    ]]):format(TIME),
      case.read_only
    )
    eq(got, {
      "---\nscope: s\nagent: claude\noutcome: discard\ndate: 2026-12-03 10:15:00\n" .. case.line .. "---\n\nx",
      case.want,
    })
  end
end

-- kind (#439): "plan" and "explain" are written after the date (before read_only); a review
-- has no key. read() gives the kind back.
local kind_cases = {
  { name = "plan is saved", kind = "plan", line = "kind: plan\n", want = "plan" },
  { name = "explain is saved", kind = "explain", line = "kind: explain\n", want = "explain" },
  { name = "notes is saved", kind = "notes", line = "kind: notes\n", want = "notes" },
  { name = "review: no key", kind = "review", line = "", want = "review" },
  { name = "none: no key", line = "", want = "review" },
  {
    name = "a read_only explanation: kind, then read_only",
    kind = "explain",
    read_only = true,
    line = "kind: explain\nread_only: true\n",
    want = "explain",
  },
}

for _, case in ipairs(kind_cases) do
  T["record()"]["kind: " .. case.name] = function()
    local got = lua(
      ([[
      local kind, read_only = ...
      local path = assert(H.record({ root = "/p/proj", scope = "s", agent = "claude", outcome = "submit",
        text = "x", time = %s, kind = kind, read_only = read_only }))
      return { content(path), H.read(path).kind }
    ]]):format(TIME),
      case.kind,
      case.read_only
    )
    eq(got, {
      "---\nscope: s\nagent: claude\noutcome: submit\ndate: 2026-12-03 10:15:00\n" .. case.line .. "---\n\nx",
      case.want,
    })
  end
end

T["record()"]["a kind it does not know is a programmer error"] = function()
  local ok, err = unpack(lua([[
    local ok, err = pcall(H.record, { root = "/p/proj", scope = "s", outcome = "submit", text = "x", kind = "plans" })
    return { ok, tostring(err) }
  ]]))
  eq(ok, false)
  eq(err:find("entry.kind", 1, true) ~= nil, true)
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

-- parse(): the text of a history file (|:Duet-review| --annotations reads one, #316).
local FIELDS = "---\nscope: s\nagent: claude\noutcome: discard\ndate: d\n---\n"
local parse_cases = {
  { name = "as record() writes it", data = FIELDS .. "\n" .. TEXT, want = { "s", "claude", "discard", "d", TEXT } },
  { name = "an empty text", data = FIELDS .. "\n", want = { "s", "claude", "discard", "d", "" } },
  { name = "no blank line before an empty text", data = FIELDS, want = { "s", "claude", "discard", "d", "" } },
  {
    name = "no blank line before the text",
    data = FIELDS .. "## a.lua:1 (+)\nx\n",
    want = { "s", "claude", "discard", "d", "## a.lua:1 (+)\nx\n" },
  },
  {
    name = "a --- line in the text stays",
    data = FIELDS .. "\n## a.lua:1 (+)\n---\n",
    want = { "s", "claude", "discard", "d", "## a.lua:1 (+)\n---\n" },
  },
  {
    name = "missing fields get their defaults",
    data = "---\nother: x\n---\n\nt",
    want = { "", "none", "", "", "t" },
  },
  {
    name = "read_only true",
    data = FIELDS:gsub("---\n$", "read_only: true\n---\n") .. "\nt",
    want = { "s", "claude", "discard", "d", "t", true },
  },
  {
    name = "a read_only other than true is none",
    data = FIELDS:gsub("---\n$", "read_only: false\n---\n") .. "\nt",
    want = { "s", "claude", "discard", "d", "t" },
  },
  {
    name = "an empty read_only is none",
    data = FIELDS:gsub("---\n$", "read_only:\n---\n") .. "\nt",
    want = { "s", "claude", "discard", "d", "t" },
  },
  {
    name = "an older purpose review is no flag",
    data = FIELDS:gsub("---\n$", "purpose: review\n---\n") .. "\nt",
    want = { "s", "claude", "discard", "d", "t" },
  },
  { name = "no front matter", data = "## a.lua:1 (+)\nx\n", err = "no front matter" },
  { name = "a front matter not closed", data = "---\nscope: s\n\n## a.lua:1 (+)\nx\n", err = "no front matter" },
  { name = "a closing line not on its own", data = "---\nscope: s\n---x\n", err = "no front matter" },
  {
    name = "not closed, with a --- line in the text",
    data = "---\nscope: s\n\n## a.lua:1 (+)\nsee below\n---\n",
    err = "no front matter",
  },
  { name = "an empty front matter", data = "---\n---\n\nt", err = "no front matter" },
  { name = "empty", data = "", err = "no front matter" },
}

T["parse()"] = MiniTest.new_set({ parametrize = vim.tbl_map(function(c)
  return { c }
end, parse_cases) })

T["parse()"]["splits the front matter and the text"] = function(case)
  local got = lua(
    [[
    local entry, err = H.parse(...)
    if not entry then
      return { err = err }
    end
    return { entry.scope, entry.agent, entry.outcome, entry.date, entry.text, entry.read_only }
  ]],
    case.data
  )
  eq(got, case.err and { err = case.err } or case.want)
end

-- The kind of an entry read back (#439): the `kind` key's, else from `read_only`, else "review".
local parse_kind_cases = {
  { name = "kind plan", lines = "kind: plan\n", want = "plan" },
  { name = "kind explain", lines = "kind: explain\n", want = "explain" },
  { name = "kind notes", lines = "kind: notes\n", want = "notes" },
  { name = "kind notes wins over read_only", lines = "kind: notes\nread_only: true\n", want = "notes" },
  { name = "an older kind walkthrough is a kind it does not know", lines = "kind: walkthrough\n", want = "review" },
  {
    name = "an older kind walkthrough, read_only true",
    lines = "kind: walkthrough\nread_only: true\n",
    want = "explain",
  },
  { name = "no kind", lines = "", want = "review" },
  { name = "no kind, read_only true", lines = "read_only: true\n", want = "explain" },
  { name = "no kind, an older purpose review is a review", lines = "purpose: review\n", want = "review" },
  { name = "kind plan wins over read_only", lines = "kind: plan\nread_only: true\n", want = "plan" },
  { name = "a kind it does not know is a review", lines = "kind: other\n", want = "review" },
  { name = "kind review is a review", lines = "kind: review\n", want = "review" },
}

T["parse() kind"] = MiniTest.new_set({ parametrize = vim.tbl_map(function(c)
  return { c }
end, parse_kind_cases) })

T["parse() kind"]["comes from kind, else read_only"] = function(case)
  local data = FIELDS:gsub("---\n$", case.lines .. "---\n") .. "\nt"
  eq(lua("return H.parse(...).kind", data), case.want)
end

-- list() -------------------------------------------------------------------------

T["list()"] = MiniTest.new_set()

T["list()"]["gives the project's entries, newest first, without unreadable files or other projects"] = function()
  local got = lua([[
    local base = os.time({ year = 2026, month = 12, day = 3, hour = 10, min = 0, sec = 0 })
    -- Each file modified when its entry was saved.
    local function record(entry)
      local path = assert(H.record(entry))
      assert(vim.uv.fs_utime(path, entry.time, entry.time))
    end
    record({ root = "/p/proj", scope = "one", outcome = "submit", text = "1", time = base })
    record({ root = "/p/proj", scope = "three", outcome = "submit", text = "3", time = base + 120 })
    record({ root = "/p/proj", scope = "two", outcome = "discard", text = "2", time = base + 60 })
    record({ root = "/p/other", scope = "x", outcome = "submit", text = "x", time = base })
    vim.fn.writefile({ "garbage" }, H.repo_dir("/p/proj") .. "/20261203-110000-bad.md")
    return vim.tbl_map(function(e) return e.text end, H.list("/p/proj"))
  ]])
  eq(got, { "3", "2", "1" })
end

-- The modification time orders the files, newest first (`mtimes`: seconds after a base, per
-- file; default all the same). For the same one, the time in the name, then the ~N suffix
-- record() gives a name taken, numerically (no suffix is 1); a scope's own -N is not a suffix.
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
  {
    name = "the clock set back: the file modified last first, whatever its name says",
    files = { "20261025-023000-old.md", "20261025-021000-new.md" },
    mtimes = { 0, 1800 },
    want = { "20261025-021000-new.md", "20261025-023000-old.md" },
  },
  {
    name = "a file of an earlier second modified later comes first",
    files = { "20261203-101501-s.md", "20261203-101500-s~5.md" },
    mtimes = { 0, 1 },
    want = { "20261203-101500-s~5.md", "20261203-101501-s.md" },
  },
}

for _, case in ipairs(order_cases) do
  T["list()"]["order: " .. case.name] = function()
    local got = lua(
      [[
      local files, mtimes = ...
      local dir = H.repo_dir("/p/proj")
      vim.fn.mkdir(dir, "p")
      local t = os.time() - 7200
      for i, name in ipairs(files) do
        local path = dir .. "/" .. name
        vim.fn.writefile({ "---", "scope: s", "---", "", name }, path)
        local m = t + (mtimes and mtimes[i] or 0)
        assert(vim.uv.fs_utime(path, m, m))
      end
      return vim.tbl_map(function(e) return vim.fs.basename(e.path) end, H.list("/p/proj"))
    ]],
      case.files,
      case.mtimes
    )
    eq(got, case.want)
  end
end

T["list()"]["a review saved under a symlinked root is listed under the real one, and the other way round"] = function()
  local got = lua([[
    local base = vim.fn.tempname()
    local real = base .. "-real/proj"
    vim.fn.mkdir(real, "p")
    local link = base .. "-link"
    assert(vim.uv.fs_symlink(base .. "-real", link))
    H.record({ root = link .. "/proj", scope = "via link", outcome = "submit", text = "1" })
    H.record({ root = real .. "/", scope = "via real", outcome = "submit", text = "2" })
    local function scopes(root)
      local out = vim.tbl_map(function(e) return e.scope end, H.list(root))
      table.sort(out)
      return out
    end
    return {
      same = H.repo_dir(link .. "/proj") == H.repo_dir(real),
      real = scopes(real),
      link = scopes(link .. "/proj/"),
    }
  ]])
  eq(got, { same = true, real = { "via link", "via real" }, link = { "via link", "via real" } })
end

T["list()"]["gives each entry its file's modification time as time"] = function()
  local got = lua([[
    local path = assert(H.record({ root = "/p/proj", scope = "s", outcome = "submit", text = "t" }))
    assert(vim.uv.fs_utime(path, 1700000000.5, 1700000000.5))
    local stat = vim.uv.fs_stat(path)
    return { H.list("/p/proj")[1].time, stat.mtime.sec + stat.mtime.nsec / 1e9 }
  ]])
  eq(got[1], got[2])
  eq(math.floor(got[1]), 1700000000)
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

T["cmd_history()"]["completes resend as the first word only, then the titles of the documents shown, nothing after resend"] = function()
  eq(lua("return { H.complete('', {}), H.complete('re', {}), H.complete('x', {}), H.complete('', { 'resend' }) }"), {
    { "resend" },
    { "resend" },
    {},
    {},
  })
  lua([[
    assert(require("duet.show").show({ title = "My doc", content = "a" }))
    assert(require("duet.show").show({ title = "resend notes", content = "b" }))
  ]])
  eq(
    lua([[return {
      H.complete('', {}), H.complete('M', {}), H.complete('My', {}), H.complete('d', { 'My' }), H.complete('re', {}),
      H.complete('n', { 'resend' }),
    }]]),
    {
      { "resend", "resend notes", "My doc" },
      { "My doc" },
      { "My doc" },
      { "doc" },
      { "resend", "resend notes" },
      -- `resend` takes no arguments: a title starting with it is not completed after it.
      {},
    }
  )
end

-- resend() -------------------------------------------------------------------------

T["resend()"] = MiniTest.new_set()

local resend_cases = {
  {
    name = "a send left pasted but not submitted: a warning, Enter in the input box sends it",
    info = { pasted = true },
    msg = "[duet] history: send: claude is asking something; the review is in the agent's input box: "
      .. "press Enter there to send it",
    level = vim.log.levels.WARN,
  },
  {
    name = "a send that fails: an error",
    msg = "[duet] history: sending the review failed: send: claude is asking something",
    level = vim.log.levels.ERROR,
  },
}

for _, case in ipairs(resend_cases) do
  T["resend()"][case.name] = function()
    local got = lua(
      [[
      local info = ...
      require("duet").send = function(text, opts)
        _G.sent = text
        opts.on_done("send: claude is asking something", info)
        return true
      end
      H.resend({ path = "/x.md", scope = "s", agent = "claude", outcome = "submit", date = "", text = "## a:1 (+)\nx\n" })
      local last = _G.notes[#_G.notes]
      return { sent = _G.sent ~= nil, msg = last.msg, level = last.level }
    ]],
      case.info
    )
    eq(got, { sent = true, msg = case.msg, level = case.level })
  end
end

-- The instructions to answer questions need `show`, an MCP tool: only an agent with MCP gets them.
local resend_question_cases = {
  { name = "an agent with MCP gets the instructions", mcp = true, block = true },
  { name = "an agent without MCP does not", mcp = false, block = false },
}

for _, case in ipairs(resend_question_cases) do
  T["resend()"]["a review with a question: " .. case.name] = function()
    local got = lua(
      [[
      local mcp = ...
      h.fake_agent({ name = "plain", cmd = { "true" }, capabilities = { mcp = mcp, plan_hook = false, system_prompt = false } })
      require("duet").setup({ agent = "plain" })
      require("duet").send = function(text)
        _G.sent = text
        return true
      end
      H.resend({ path = "/x.md", scope = "s", agent = "plain", outcome = "submit", date = "", text = "## a:1 (+)\nwhy??\n" })
      local cfg = require("duet.config").get().review
      return { _G.sent:find(cfg.questions.instructions, 1, true) ~= nil, vim.endswith(_G.sent, "## a:1 (+)\nwhy??\n") }
    ]],
      case.mcp
    )
    eq(got, { case.block, true })
  end
end

-- read_only: a read-only explanation's entry is resent with that explanation's wording.
local resend_read_only_cases = {
  { name = "true: the read-only explanation's prompt", read_only = true },
  { name = "none: review.header and the questions instructions" },
}

for _, case in ipairs(resend_read_only_cases) do
  T["resend()"]["read_only " .. case.name] = function()
    local got = lua(
      [[
      local read_only = ...
      h.fake_agent({ name = "plain", cmd = { "true" }, capabilities = { mcp = true, plan_hook = false, system_prompt = false } })
      require("duet").setup({ agent = "plain" })
      require("duet").send = function(text)
        _G.sent = text
        return true
      end
      local text = "## a:1 (+)\nwhy??\n"
      H.resend({ path = "/x.md", scope = "s", agent = "plain", outcome = "submit", date = "", text = text,
        read_only = read_only })
      local explain = require("duet.tools.explain")
      local deliver = require("duet.review.deliver")
      local records = require("duet.review.format").parse(text)
      return {
        _G.sent,
        explain.read_only_prompt(text),
        deliver.review_prompt(text, records, deliver.target_agent()),
      }
    ]],
      case.read_only
    )
    eq(got[1], case.read_only and got[2] or got[3])
    eq(got[2] ~= got[3], true)
    if case.read_only then
      local config = child.lua_get("require('duet.config').get().review")
      eq(got[1]:find(config.header, 1, true), nil)
      eq(got[1]:find("apply the change requests", 1, true), nil)
    end
  end
end

T["cmd_history()"]["resend takes no arguments; any other argument is a document's title"] = function()
  eq(
    lua("return { H.cmd_history({ 'bogus' }, { rest = ' bogus ' }) }"),
    { vim.NIL, "history: no document named 'bogus'" }
  )
  eq(lua("return { H.cmd_history({ 'resend', 'x' }) }"), { vim.NIL, "history: resend takes no arguments" })
  lua([[assert(require("duet.show").show({ title = "My doc", content = "a" }))]])
  eq(lua("return { H.cmd_history({ 'My', 'doc' }, { rest = 'My   doc' }) }"), { true })
  eq(lua("return vim.api.nvim_buf_get_name(0):match('[^/]*$')"), "My doc")
end

return T
