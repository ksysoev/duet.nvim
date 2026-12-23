-- Integration tests of notes (duet.notes, duet.notes.draw) in a child Neovim: the store of each
-- project root, which windows take notes and draw them (not a scratch buffer, a terminal, a
-- float, a document the agent showed or a review's window), :Duet note's words, browsing them
-- (next/prev, the quickfix list, the toggle of their text), and the restore of plugin/duet.lua,
-- which loads no duet module while no note is saved.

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
    local before = #assert(N.store(N.root())):list()
    vim.cmd("Duet note add")
    -- The input's float: its text saved with :write.
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    vim.cmd("write")
    _G.wait(function()
      return #assert(N.store(N.root())):list() > before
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
      "a diff window",
      "vim.cmd.edit('a.lua'); vim.cmd('diffthis')",
      "notes: not in a diff window: take notes on the file in a window without 'diff'",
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

T["draw"]["a buffer no window shows keeps its annotator; shown again, its notes are drawn again"] = function()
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

-- The rows (1-based) with a note's sign in the buffer of a.lua, its marks valid.
local SIGNED = [[
  local buf = vim.fn.bufnr(project .. "/a.lua")
  local rows = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    if m[4].sign_text and not m[4].invalid then
      rows[#rows + 1] = m[2] + 1
    end
  end
  return rows
]]

T["draw"]["a note follows the edits of its buffer while no window shows it"] = function()
  prelude()
  local got = child.lua(
    [[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd.enew()
    flush()
    local buf = vim.fn.bufnr(project .. "/a.lua")
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- one", "-- two" })
    vim.cmd("buffer a.lua")
    flush()
    return { assert(N.store(N.root())):list()[1].start_line, (loadstring(...))() }
  ]],
    { SIGNED }
  )
  eq(got, { 5, { 5 } })
end

T["draw"]["a note whose line is deleted stays hidden across :bnext, and undo brings it back"] = function()
  prelude()
  local got = child.lua(
    [[
    vim.fn.writefile({ "x" }, project .. "/b.lua")
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("second line")
    vim.cmd("2delete")
    flush()
    local signed = loadstring(...)
    local deleted = signed()
    vim.cmd.edit("b.lua")
    flush()
    vim.cmd("buffer a.lua")
    flush()
    local back = signed()
    vim.cmd("undo")
    vim.cmd("doautocmd TextChanged")
    flush()
    return { deleted, back, signed(), assert(N.store(N.root())):list()[1].start_line }
  ]],
    { SIGNED }
  )
  eq(got, { {}, {}, { 2 }, 2 })
end

T["draw"]["a diff window draws no note; with 'diff' off, it does again"] = function()
  prelude()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("noted line")
    vim.cmd.vsplit()
    flush()
    local before = on_screen("noted line")
    local win = vim.api.nvim_get_current_win()
    vim.cmd("diffthis")
    flush()
    local diff = { on_screen("noted line"), require("duet.notes.draw").accepts(win) }
    vim.cmd("diffoff")
    flush()
    return { before, diff, on_screen("noted line") }
  ]])
  eq(got, { 2, { 1, false }, 2 })
end

T["draw"]["an edit without TextChanged (a buffer not the current one) is followed at the next draw"] = function()
  prelude()
  local got = child.lua(
    [[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd.vsplit()
    vim.cmd.enew()
    flush()
    -- a.lua shows in the other window: an LSP edit there fires no TextChanged.
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(project .. "/a.lua"), 0, 0, false, { "-- one" })
    vim.cmd.split()
    flush()
    return { assert(N.store(N.root())):list()[1].start_line, (loadstring(...))() }
  ]],
    { SIGNED }
  )
  eq(got, { 4, { 4 } })
end

T["draw"]["an edit without TextChanged, then a resize of its window: the note stays on its moved line"] = function()
  prelude()
  child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd.vsplit()
    vim.cmd.enew()
    flush()
    -- a.lua shows in the other window: an LSP edit there fires no TextChanged.
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(project .. "/a.lua"), 0, 0, false, { "-- one" })
    vim.api.nvim_win_set_width(vim.fn.win_getid(vim.fn.winnr("l")), 30)
  ]])
  -- WinResized comes once the main loop is back to waiting for input.
  local got = child.lua(
    [[
    flush()
    return { assert(N.store(N.root())):list()[1].start_line, (loadstring(...))() }
  ]],
    { SIGNED }
  )
  eq(got, { 4, { 4 } })
end

T["draw"]["a hidden buffer's note keeps following its edits after a send that wrote its line back"] = function()
  prelude()
  local got = child.lua(
    [[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd.enew()
    flush()
    local buf = vim.fn.bufnr(project .. "/a.lua")
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- one" })
    -- No agent runs: the send fails, its lines written back first.
    local _, err = N.cmd({ "send" }, {})
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- two" })
    vim.cmd("buffer a.lua")
    flush()
    return { err, assert(N.store(N.root())):list()[1].start_line, (loadstring(...))() }
  ]],
    { SIGNED }
  )
  eq(got, { "notes: no agent runs in this project: :Duet open starts one", 5, { 5 } })
end

T["draw"]["a note follows the edits of a buffer shown only in a diff window"] = function()
  prelude()
  local got = child.lua(
    [[
    vim.cmd.edit("a.lua")
    vim.cmd("3")
    add("last line")
    vim.cmd("diffthis")
    local diff_win = vim.api.nvim_get_current_win()
    vim.cmd.split()
    vim.cmd.enew()
    flush()
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(project .. "/a.lua"), 0, 1, false, {})
    vim.cmd.close()
    vim.api.nvim_set_current_win(diff_win)
    vim.cmd("diffoff")
    flush()
    return { assert(N.store(N.root())):list()[1].start_line, (loadstring(...))() }
  ]],
    { SIGNED }
  )
  eq(got, { 2, { 2 } })
end

T["draw"][":diffthis hides the notes of its window, :diffoff draws them again"] = function()
  prelude()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("noted line")
    flush()
    local before = on_screen("noted line")
    local function shown(n)
      return wait(function()
        return on_screen("noted line") == n
      end) and n or on_screen("noted line")
    end
    vim.cmd("diffthis")
    local diff = shown(0)
    vim.cmd("diffoff")
    return { before, diff, shown(1) }
  ]])
  eq(got, { 1, 0, 1 })
end

T["draw"]["a float opened, shown another buffer and closed"] = MiniTest.new_set({
  parametrize = { { "that takes the focus", true }, { "that does not take the focus", false } },
})

T["draw"]["a float opened, shown another buffer and closed"]["does not draw the notes again"] = function(_, enter)
  prelude()
  local got = child.lua(
    [[
    local enter = ...
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("noted line")
    flush()
    local buf = vim.api.nvim_get_current_buf()
    -- The ids of the note's extmarks: a render clears them and sets new ones.
    local function ids()
      return vim.tbl_map(function(m)
        return m[1]
      end, vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, {}))
    end
    local before = ids()
    local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), enter, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 20,
      height = 3,
    })
    flush()
    local opened = ids()
    vim.api.nvim_win_set_buf(float, vim.api.nvim_create_buf(false, true))
    flush()
    local shown = ids()
    vim.api.nvim_win_close(float, true)
    flush()
    local closed = ids()
    -- A code window's events still draw them again.
    vim.cmd.vsplit()
    flush()
    return {
      marks = #before > 0,
      opened = vim.deep_equal(opened, before),
      shown = vim.deep_equal(shown, before),
      closed = vim.deep_equal(closed, before),
      split = vim.deep_equal(ids(), before),
      on_screen = on_screen("noted line"),
    }
  ]],
    { enter }
  )
  eq(got, { marks = true, opened = true, shown = true, closed = true, split = false, on_screen = 2 })
end

T["draw"]["a float made a split in the turn it opens draws the notes of its file"] = function()
  prelude()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    add("noted line")
    flush()
    local before = on_screen("noted line")
    -- No event tells of the float made a split.
    local win = vim.api.nvim_open_win(vim.api.nvim_get_current_buf(), false, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 20,
      height = 3,
    })
    vim.api.nvim_win_set_config(win, { split = "right", win = vim.api.nvim_get_current_win() })
    wait(function()
      return on_screen("noted line") == 2
    end)
    return { before, on_screen("noted line") }
  ]])
  eq(got, { 1, 2 })
end

-- :Duet note send ---------------------------------------------------------------------------

-- In the child: duet.send() stubbed (`_G.sends` its calls; it returns `_G.send_result`, default
-- ok, and never calls on_done), and the sessions duet.terminal knows set by `_G.sessions(list,
-- target)`, each `{ name, running, root? }` (default root: the project's).
local SEND_STUBS = [[
  _G.sends = {}
  require("duet").send = function(text, opts)
    sends[#sends + 1] = { text = text, opts = opts }
    if _G.send_result then
      return nil, _G.send_result
    end
    return true
  end
  local terminal = require("duet.terminal")
  _G.sessions = function(list, target)
    local made = {}
    for i, s in ipairs(list) do
      local running = s[2]
      made[i] = {
        root = s[3] or project,
        agent = { name = s[1] },
        is_running = function()
          return running
        end,
      }
    end
    terminal.list = function()
      return made
    end
    terminal.target = function()
      return target and made[target] or nil
    end
  end
  _G.send = function(bang)
    local ok, err = N.cmd({ "send" }, { bang = bang })
    return ok or err
  end
  vim.cmd.edit("a.lua")
]]

T["send"] = MiniTest.new_set()

T["send"]["picks a running session of the project, the target first; errors when none runs"] = function()
  prelude()
  child.lua(SEND_STUBS)
  child.lua([[
    vim.cmd("2")
    add("noted line")
  ]])
  local got = child.lua([[
    local out = {}
    local function try(list, target)
      sessions(list, target)
      _G.sends = {}
      local r = send(false)
      if r == true then
        out[#out + 1] = sends[1].opts.session.agent.name
        sends[1].opts.on_done("kept: not sent")
      else
        out[#out + 1] = r
      end
    end
    try({ { "exited", false }, { "running", true } }, 1)
    try({ { "other", true, "/elsewhere" }, { "target", true }, { "first", true } }, 2)
    try({ { "first", true }, { "target", true } }, 2)
    try({ { "gone", false }, { "also", false } }, nil)
    try({ { "other", true, "/elsewhere" } }, 1)
    return out
  ]])
  eq(got, {
    "running",
    "target",
    "target",
    "notes: gone has exited: :Duet open shows its output",
    "notes: no agent runs in this project: :Duet open starts one",
  })
end

T["send"]["a second send while one waits is refused; once it ends, a send goes again"] = function()
  prelude()
  child.lua(SEND_STUBS)
  local got = child.lua([[
    vim.cmd("2")
    add("noted line")
    sessions({ { "agent", true } }, 1)
    local first = send(false)
    local second = send(false)
    sends[1].opts.on_done("failed")
    local third = send(false)
    sends[2].opts.on_done("failed")
    -- One that fails at once ends at once too.
    _G.send_result = "send: refused"
    local fourth = send(false)
    _G.send_result = nil
    local fifth = send(false)
    return { first, second, third, fourth, fifth, #sends }
  ]])
  eq(got, {
    true,
    "notes: the notes are being sent: wait until the agent has them",
    true,
    "send: refused",
    true,
    4,
  })
end

T["send"]["clears the notes sent, also one moved, not one edited while the send waited"] = function()
  prelude()
  child.lua(SEND_STUBS)
  local got = child.lua([[
    vim.cmd("1")
    add("first")
    vim.cmd("2")
    add("second")
    vim.cmd("3")
    add("third")
    sessions({ { "agent", true } }, 1)
    assert(send(false) == true)
    local store = assert(N.store(N.root()))
    local list = store:list()
    -- While it waits: the second note's text changes, the third moves down a line.
    assert(store:update(list[2].id, { text = "second, edited" }))
    vim.api.nvim_buf_set_lines(0, 2, 2, false, { "-- a new third line" })
    vim.cmd("doautocmd TextChanged")
    sends[1].opts.on_done()
    return vim.tbl_map(function(a)
      return { a.start_line, a.text }
    end, store:list())
  ]])
  eq(got, { { 2, "second, edited" } })
end

-- Browsing ---------------------------------------------------------------------------------

-- In the child, after the prelude: b.lua and c.lua (5 lines each) in the project, `_G.note(cmd,
-- lines)`, which runs `cmd` (a :Duet note word that opens the input) and saves `lines` as the
-- note's text, and `_G.go(word)`, which runs :Duet note `word` and gives `{ file, line }` of the
-- cursor and the messages shown since the last go().
local BROWSE = [[
  for _, name in ipairs({ "b.lua", "c.lua" }) do
    vim.fn.writefile({ "1", "2", "3", "4", "5" }, project .. "/" .. name)
  end
  _G.note = function(cmd, lines)
    local before = #assert(N.store(N.root())):list()
    vim.cmd(cmd)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.cmd("write")
    _G.wait(function()
      return #assert(N.store(N.root())):list() > before
    end)
  end
  _G.go = function(word)
    -- Emptied in place: the recorder holds the table.
    for i = #_G.notes, 1, -1 do
      _G.notes[i] = nil
    end
    local ok, err = N.cmd({ word })
    assert(ok, err)
    flush()
    return {
      vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"),
      vim.fn.line("."),
      vim.tbl_map(function(n)
        return n.msg
      end, _G.notes),
    }
  end
]]

T["browse"] = MiniTest.new_set()

T["browse"]["next and prev: a file's note, its line notes, files in order, wrapping with a message"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    vim.cmd.edit("c.lua")
    vim.cmd("3")
    note("Duet note add", { "c3" })
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    note("Duet note add", { "a2" })
    note("Duet note file", { "whole a" })
    local out = {}
    -- From a buffer with no file: the first note, no message.
    vim.cmd.enew()
    out[#out + 1] = go("next")
    -- On line 1, the file's note is passed: the next one is the line note.
    out[#out + 1] = go("next")
    out[#out + 1] = go("next")
    out[#out + 1] = go("next")
    -- Back at the file's note on line 1; prev from it wraps to the last.
    out[#out + 1] = go("prev")
    -- From b.lua (no notes, between a.lua and c.lua).
    vim.cmd.edit("b.lua")
    out[#out + 1] = go("next")
    vim.cmd.edit("b.lua")
    out[#out + 1] = go("prev")
    out[#out + 1] = go("prev")
    return out
  ]])
  eq(got, {
    { "a.lua", 1, {} },
    { "a.lua", 2, {} },
    { "c.lua", 3, {} },
    { "a.lua", 1, { "[duet] notes: back at the first note" } },
    { "c.lua", 3, { "[duet] notes: back at the last note" } },
    { "c.lua", 3, {} },
    { "a.lua", 2, {} },
    { "a.lua", 1, {} },
  })
end

T["browse"]["next and prev from the first line of a range note moved to by hand pass it"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    vim.cmd.edit("c.lua")
    note("2,3Duet note add", { "range" })
    vim.cmd("4")
    note("Duet note add", { "a4" })
    local out = {}
    vim.cmd("2")
    out[#out + 1] = go("next")
    vim.cmd("2")
    out[#out + 1] = go("prev")
    return out
  ]])
  eq(got, {
    { "c.lua", 4, {} },
    { "c.lua", 4, { "[duet] notes: back at the last note" } },
  })
end

T["browse"]["next from a diff window opens the note in another code window, the diff kept"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    vim.cmd.edit("c.lua")
    vim.cmd("3")
    note("Duet note add", { "c3" })
    vim.cmd.edit("b.lua")
    local plain = vim.api.nvim_get_current_win()
    vim.cmd("vsplit a.lua")
    vim.cmd("diffthis")
    local diff_win = vim.api.nvim_get_current_win()
    local moved = go("next")
    return {
      moved,
      vim.api.nvim_get_current_win() == plain,
      vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(diff_win)), ":t"),
    }
  ]])
  eq(got, { { "c.lua", 3, {} }, true, "a.lua" })
end

T["browse"]["list: a file outside the root by its path, a range's end line, the text's first line"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    local outside = vim.fs.dirname(project) .. "/outside.lua"
    vim.fn.writefile({ "x", "y", "z" }, outside)
    vim.cmd.edit(outside)
    note("Duet note add", { "out there" })
    vim.cmd.edit("a.lua")
    note("2,3Duet note add", { "", "  first  ", "second" })
    local ok = N.cmd({ "list" })
    local items = vim.tbl_map(function(item)
      return { vim.api.nvim_buf_get_name(item.bufnr) == outside or vim.fn.bufname(item.bufnr), item.lnum, item.end_lnum, item.text }
    end, vim.fn.getqflist())
    return { ok, items, vim.fn.getqflist({ title = 1 }).title, vim.bo.buftype }
  ]])
  -- In the order they are sent: the absolute path sorts first.
  eq(got, { true, { { true, 1, 0, "out there" }, { "a.lua", 2, 3, "first" } }, "duet notes", "quickfix" })
end

T["browse"]["next into another file with 'nohidden' and a modified buffer is an error"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    vim.cmd.edit("c.lua")
    note("Duet note add", { "c1" })
    vim.cmd.edit("a.lua")
    vim.o.hidden = false
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
    local ok, err = N.cmd({ "next" })
    return { ok, err:match("^notes: .*E37") ~= nil, vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t") }
  ]])
  eq(got, { vim.NIL, true, "a.lua" })
end

T["browse"]["toggle: a line note and a file's note keep their signs, lose their text, and get it back"] = function()
  prelude()
  child.lua(BROWSE)
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("2")
    note("Duet note add", { "on two" })
    note("Duet note file", { "whole a" })
    local function marks()
      local buf = vim.fn.bufnr(project .. "/a.lua")
      local signs, texts = 0, 0
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        signs = signs + (m[4].sign_text and 1 or 0)
        texts = texts + #(m[4].virt_lines or {})
      end
      return { signs, texts, on_screen("whole a") + on_screen("on two") }
    end
    local out = { marks() }
    N.cmd({ "toggle" })
    out[#out + 1] = marks()
    out[#out + 1] = require("duet.notes.draw").text_shown()
    N.cmd({ "toggle" })
    out[#out + 1] = marks()
    flush()
    out[#out + 1] = vim.tbl_map(function(n)
      return n.msg
    end, _G.notes)
    return out
  ]])
  eq(got, {
    { 2, 2, 2 },
    { 2, 0, 0 },
    false,
    { 2, 2, 2 },
    { "[duet] notes: comments hidden, signs kept", "[duet] notes: comments shown" },
  })
end

T["send"]["is saved in the history: failed while the notes are kept, else submit; a save that fails warns"] = function()
  prelude()
  child.lua(SEND_STUBS)
  local got = child.lua([[
    vim.cmd("2")
    add("noted line")
    sessions({ { "agent", true } }, 1)
    local H = require("duet.history")
    local function outcomes()
      return vim.tbl_map(function(e)
        return table.concat({ e.outcome, e.kind, e.scope, e.agent, e.text }, "|")
      end, H.list(project))
    end
    local out = {}
    -- Fails at once, then later: the notes are kept.
    _G.send_result = "send: refused"
    send(false)
    _G.send_result = nil
    out[#out + 1] = outcomes()
    send(false)
    sends[2].opts.on_done("the agent exited")
    out[#out + 1] = #H.list(project)
    -- Left pasted: handed over, cleared.
    send(true)
    sends[3].opts.on_done("a dialog opened", { pasted = true })
    out[#out + 1] = outcomes()[1]
    out[#out + 1] = #assert(N.store(N.root())):list()
    -- The history cannot be saved: the notes are cleared all the same, with a warning.
    add("again")
    local seen = #_G.notes
    H.record = function()
      error("disk full", 0)
    end
    send(false)
    sends[4].opts.on_done()
    out[#out + 1] = #assert(N.store(N.root())):list()
    local note = _G.notes[seen + 1]
    out[#out + 1] = { note.msg, note.level }
    return out
  ]])
  eq(got, {
    { "failed|notes|notes|agent|## a.lua:2 ( )\nnoted line\n" },
    2,
    "submit|notes|notes|agent|## a.lua:2 ( )\nnoted line\n",
    0,
    0,
    { "[duet] history: cannot save the notes: disk full", vim.log.levels.WARN },
  })
end

-- :Duet note --------------------------------------------------------------------------------

T["cmd()"] = MiniTest.new_set({
  parametrize = {
    { {}, "notes: usage: :Duet note add|file|edit|delete|list|next|prev|send|clear|toggle" },
    { { "nope" }, "notes: usage: :Duet note add|file|edit|delete|list|next|prev|send|clear|toggle" },
    { { "list", "all" }, "notes: list takes no arguments" },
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
  eq(child.lua("return { N.complete(''), N.complete('d'), N.complete('p'), N.complete('', { 'add' }) }"), {
    { "add", "file", "edit", "delete", "list", "next", "prev", "send", "clear", "toggle" },
    { "delete" },
    { "prev" },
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
