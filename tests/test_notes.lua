-- Integration tests of notes (duet.notes, duet.notes.draw) in a child Neovim: the store of each
-- project root, which windows take notes and draw them (not a scratch buffer, a terminal, a
-- float, a document the agent showed or a review's window), :Duet note's words, and the restore
-- of plugin/duet.lua, which loads no duet module while no note is saved.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a project with a.lua, open in the first window; `_G.N` the notes module and
-- `_G.add(text)`, which adds a note on the cursor line of the current window.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project, "p")
  vim.fn.writefile({ "local a = 1", "local b = 2", "return a + b" }, project .. "/a.lua")
  vim.cmd.cd(project)
  _G.project = vim.fs.normalize(project)
  _G.N = require("duet.notes")
  _G.add = function(text)
    vim.cmd("Duet note add")
    -- The input's float: its text saved with :write.
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    vim.cmd("write")
    _G.wait(function()
      return #assert(N.store(N.root())):list() > 0
    end)
  end
  -- Let the callbacks scheduled so far run.
  _G.flush = function()
    local done = false
    vim.schedule(function()
      done = true
    end)
    _G.wait(function()
      return done
    end)
  end
  -- How many times the screen shows `text`.
  _G.on_screen = function(text)
    vim.cmd("redraw")
    local n = 0
    for row = 1, vim.o.lines do
      local line = {}
      for col = 1, vim.o.columns do
        line[#line + 1] = vim.fn.screenstring(row, col)
      end
      local _, count = table.concat(line):gsub(vim.pesc(text), "")
      n = n + count
    end
    return n
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.o.columns, child.o.lines = 120, 30
    end,
    post_once = child.stop,
  },
})

---Run the prelude in the child, in its project.
local function prelude()
  child.lua(PRELUDE, { child.home .. "/project" })
end

-- Stores ------------------------------------------------------------------------------------

T["store"] = MiniTest.new_set()

T["store"]["one store per project root, saved in the notes directory; a file named from its root"] = function()
  prelude()
  local got = child.lua([[
    vim.fn.mkdir(project .. "/sub", "p")
    local here = assert(N.store(project))
    local other = assert(N.store(project .. "/sub"))
    local buf = vim.fn.bufadd(project .. "/sub/x.lua")
    return {
      root = N.root() == project,
      same = rawequal(here, assert(N.store(project))),
      apart = not rawequal(here, other),
      dir = N.dir() == vim.fn.stdpath("state") .. "/duet/notes",
      path = vim.fs.dirname(here:path()) == N.dir(),
      inside = N.file_of(buf, project),
      outside = N.file_of(buf, project .. "/sub/deeper") == project .. "/sub/x.lua",
      scratch = N.file_of(vim.api.nvim_create_buf(false, true), project) or false,
    }
  ]])
  eq(got, {
    root = true,
    same = true,
    apart = true,
    dir = true,
    path = true,
    inside = "sub/x.lua",
    outside = true,
    scratch = false,
  })
end

-- Windows -----------------------------------------------------------------------------------

T["place()"] = MiniTest.new_set({
  parametrize = {
    { "a file in a code window", "vim.cmd.edit('a.lua')", true },
    { "a scratch buffer", "vim.cmd.enew()", "notes: this buffer has no file: a note goes on the lines of a file" },
    {
      "a terminal",
      "vim.cmd.terminal()",
      "notes: this buffer has no file: a note goes on the lines of a file",
    },
    {
      "a duet:// buffer",
      "vim.cmd.edit('duet://doc/a.lua')",
      "notes: this buffer has no file: a note goes on the lines of a file",
    },
    {
      "a float",
      "vim.api.nvim_open_win(vim.fn.bufadd('a.lua'), true, { relative = 'editor', row = 1, col = 1, width = 20, height = 3 })",
      "notes: not in a floating window",
    },
    {
      "a document the agent showed",
      "require('duet.show').show({ title = 'A', path = 'a.lua', focus = true })",
      "notes: not in a document the agent showed: open its file to take notes on it",
    },
  },
})

T["place()"]["takes a code window with a file only"] = function(_, code, want)
  prelude()
  local got = child.lua(
    [[
    local code = ...
    loadstring(code)()
    local ok, err = N.place(vim.api.nvim_get_current_win())
    return ok or err
  ]],
    { code }
  )
  eq(got, want)
end

T["draw"] = MiniTest.new_set()

T["draw"]["a note shows in every code window of its buffer, and not in a review's window of it"] = function()
  vim.fn.mkdir(child.home .. "/project", "p")
  h.git_repo({ { files = { ["a.lua"] = "local a = 1\nlocal b = 2\nreturn a + b\n" }, message = "initial" } }, {
    root = child.home .. "/project",
  })
  prelude()
  child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("noted line")
    vim.cmd.vsplit()
    flush()
  ]])
  eq(child.lua_get("on_screen('noted line')"), 2)
  -- A review of the worktree shows the file's own buffer in its new window: not the note.
  child.lua([[
    vim.fn.writefile({ "local a = 1", "local b = 3", "return a + b" }, project .. "/a.lua")
    vim.cmd("checktime")
    vim.cmd("Duet review --worktree")
    wait(function()
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "a.lua"
    end)
  ]])
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    local win = view.renderer:windows().new
    vim.api.nvim_set_current_win(win)
    flush()
    local _, err = N.place(win)
    return {
      own_buffer = vim.api.nvim_win_get_buf(win) == vim.fn.bufnr(project .. "/a.lua"),
      accepts = require("duet.notes.draw").accepts(win),
      err = err,
      shown = on_screen("noted line"),
    }
  ]])
  eq(got, {
    own_buffer = true,
    accepts = false,
    err = "notes: not in a review: annotate it with the review's keys",
    shown = 0,
  })
  -- Back in the first tab, both windows draw it again.
  child.lua([[
    vim.cmd("tabfirst")
    flush()
  ]])
  eq(child.lua_get("on_screen('noted line')"), 2)
end

T["draw"]["a buffer no window shows drops its annotator; shown again, its notes are drawn again"] = function()
  prelude()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd.enew()
    flush()
    local hidden = on_screen("last line")
    vim.cmd("buffer a.lua")
    flush()
    return { hidden, on_screen("last line"), assert(N.store(N.root())):list()[1].start_line }
  ]])
  eq(got, { 0, 1, 3 })
end

-- :Duet note --------------------------------------------------------------------------------

T["cmd()"] = MiniTest.new_set({
  parametrize = {
    { {}, "notes: usage: :Duet note add|file|edit|delete|send|clear" },
    { { "list" }, "notes: usage: :Duet note add|file|edit|delete|send|clear" },
    { { "add", "now" }, "notes: add takes no arguments" },
    { { "send", "all" }, "notes: send takes no arguments" },
  },
})

T["cmd()"]["refuses a missing or unknown word, and words after one"] = function(args, want)
  prelude()
  eq(child.lua("return { N.cmd(...) }", { args }), { vim.NIL, want })
end

T["complete()"] = function()
  prelude()
  eq(child.lua("return { N.complete(''), N.complete('d'), N.complete('', { 'add' }) }"), {
    { "add", "file", "edit", "delete", "send", "clear" },
    { "delete" },
    {},
  })
end

-- The restore of plugin/duet.lua ------------------------------------------------------------

T["restore"] = MiniTest.new_set()

T["restore"]["opening a file loads no duet module without saved notes; with some, draws them"] = function()
  local project = child.home .. "/project"
  vim.fn.mkdir(project, "p")
  vim.fn.writefile({ "x", "y" }, project .. "/a.lua")
  child.lua("vim.cmd.cd(...)", { project })
  child.cmd("edit a.lua")
  child.lua("vim.schedule(function() _G.ticked = true end)")
  child.lua("wait(function() return _G.ticked end)")
  local loaded = child.lua_get([[vim.tbl_filter(function(name)
    return name == "duet" or vim.startswith(name, "duet.")
  end, vim.tbl_keys(package.loaded))]])
  eq(loaded, {})
  -- A note saved by an earlier session: drawn once a window shows its file.
  child.lua(
    [[
    local project = ...
    local store_mod = require("duet.review.store")
    local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "duet", "notes")
    local store = assert(store_mod.Store.new(store_mod.key(vim.fs.normalize(project), "notes"), { dir = dir }))
    store:add({ file = "a.lua", side = " ", start_line = 2, text = "from before" })
    assert(store:close())
    package.loaded["duet.review.store"] = nil
    vim.cmd.split()
    vim.cmd.edit("a.lua")
    wait(function()
      return package.loaded["duet.notes.draw"] ~= nil
    end)
  ]],
    { project }
  )
  eq(
    child.lua_get([[wait(function()
      return #vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, {}) == 2
    end) and vim.tbl_map(function(m)
      return { m[2] + 1, m[4].sign_text ~= nil, m[4].virt_lines and m[4].virt_lines[1][1][1]:match("from before$") or false }
    end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))]]),
    { { 2, true, false }, { 2, false, "from before" } }
  )
end

return T
