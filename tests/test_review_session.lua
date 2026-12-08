-- Integration tests of the review session (issue #20), duet.review.session, in a child Neovim
-- on a fixture repository: what submit, flush and discard do with the annotations and the
-- view, an on_submit that fails, the status line, and the send of :Duet review failing at
-- once or later. The keys and the prompt the agent gets are in tests/e2e/test_review_session.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Commit 1: mod.lua (a b c). Commit 2 (HEAD): b becomes B, add.txt comes.
local function fixture()
  return h.git_repo({
    { files = { ["mod.lua"] = "a\nb\nc\n" }, message = "initial" },
    { files = { ["mod.lua"] = "a\nB\nc\n", ["add.txt"] = "new\n" }, message = "change" },
  })
end

-- In the child: `_G.open(opts)` opens a session of `HEAD~1 HEAD` in `_G.s` (on_submit records
-- its calls in `_G.calls` and returns `_G.answer`), waits for its first file and adds an
-- annotation on line 2 of mod.lua.
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  _G.session = require("duet.review.session")
  -- review.collapse_empty_side off (#429): the cases on add.txt are of the two-pane diff.
  require("duet.config").get().review.collapse_empty_side = false
  _G.calls, _G.answer = {}, { true }
  local source = require("duet.review.source")
  _G.open = function(opts)
    local spec = { base = "HEAD~1", against = "HEAD" }
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.s = assert(_G.session.ReviewSession.new(vim.tbl_extend("force", {
      source = src,
      spec = spec,
      on_submit = function(text, annotations, info)
        table.insert(_G.calls, { text = text, n = #annotations, final = info.final })
        return unpack(_G.answer)
      end,
    }, opts or {})))
    assert(_G.wait(function()
      return _G.s.view.shown ~= nil
    end), "no file shown")
    _G.s.view.store:clear()
    assert(_G.s.view.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "rename" }))
    _G.s.view:render()
  end
  _G.state = function()
    return {
      open = require("duet.review.ui").current() ~= nil,
      closed = _G.s.closed,
      count = _G.s.view.store:count(),
      tabs = #vim.api.nvim_list_tabpages(),
    }
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      rh.install(child)
      child.lua(PRELUDE, { fixture() })
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["submit"] = MiniTest.new_set()

T["submit"]["hands the revdiff text over, clears the store and closes"] = function()
  child.lua("_G.open()")
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.calls"), { { text = "## mod.lua:2 (+)\nrename\n", n = 1, final = true } })
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
  -- A closed session ignores further calls.
  child.lua("_G.s:submit(); _G.s:flush(); _G.s:discard()")
  eq(#child.lua_get("_G.calls"), 1)
end

local other_cases = {
  { name = "q", act = "_G.s:submit()", calls = 1 },
  { name = "Q", act = "_G.s:discard()", calls = 0 },
}

for _, case in ipairs(other_cases) do
  T["submit"][case.name .. " keeps an annotation another editor saved before the review closed"] = function()
    local got = child.lua(
      [[
      local act = ...
      _G.open()
      -- Q asks first: answer Discard.
      vim.ui.select = function(_, _, cb) cb("Discard") end
      local store = _G.s.view.store
      -- An unsaved change here, then another editor's save: the view's teardown merges it in.
      assert(store:add({ file = "mod.lua", side = "+", start_line = 3, text = "unsaved" }))
      local data = {
        version = 1,
        next_id = 50,
        annotations = {
          { id = 49, uid = "other-1", file = "add.txt", file_level = true, text = "theirs", created_at = 1 },
        },
      }
      vim.fn.mkdir(vim.fs.dirname(store:path()), "p")
      vim.fn.writefile({ vim.json.encode(data) }, store:path() .. ".other")
      assert(vim.uv.fs_rename(store:path() .. ".other", store:path()))
      assert(loadstring(act))()
      local saved = vim.json.decode(table.concat(vim.fn.readfile(store:path()), "\n"))
      return {
        #_G.calls,
        vim.tbl_map(function(a) return a.text end, store:list()),
        vim.tbl_map(function(a) return a.text end, saved.annotations),
      }
    ]],
      { case.act }
    )
    eq(got, { case.calls, { "theirs" }, { "theirs" } })
  end
end

-- #439: the owner's kind is saved with the history entry, so `:Duet history` labels it.
local kind_cases = {
  { name = "plan", kind = "plan", want = "plan" },
  { name = "walkthrough", kind = "walkthrough", want = "walkthrough" },
  { name = "none: a review", want = "review" },
}

for _, case in ipairs(kind_cases) do
  T["submit"]["the history entry has the session's kind: " .. case.name] = function()
    local got = child.lua(
      [[
      _G.open({ kind = ... })
      local root = _G.s.view:root()
      _G.s:submit()
      return vim.tbl_map(function(e) return e.kind end, require("duet.history").list(root))
    ]],
      { case.kind }
    )
    eq(got, { case.want })
  end
end

T["submit"]["a kind it does not know is a programmer error, before any view opens"] = function()
  local got = child.lua([[
    local tabs = #vim.api.nvim_list_tabpages()
    local ok, err = pcall(_G.session.ReviewSession.new, { source = {}, kind = "plans", on_submit = function() end })
    return { ok, tostring(err):find("opts.kind", 1, true) ~= nil, #vim.api.nvim_list_tabpages() == tabs }
  ]])
  eq(got, { false, true, true })
end

T["submit"]["closes the view before on_submit runs, so it runs in the tab the user goes back to"] = function()
  child.lua("_G.open({ on_submit = function() _G.tabs_then = #vim.api.nvim_list_tabpages(); return true end })")
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.tabs_then"), 1)
end

T["submit"]["an on_submit that fails keeps the annotations"] = function()
  child.lua("_G.open()")
  child.lua([[_G.answer = { nil, "review: the agent is gone" }]])
  child.lua("_G.s:submit()")
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 1, tabs = 1 })
  eq(child.lua_get("_G.notes[#_G.notes]"), {
    msg = "[duet] review: the agent is gone; the annotations are kept: open the review again",
    level = vim.log.levels.ERROR,
  })
end

T["submit"]["an on_submit of O that fails or throws keeps the view and the annotations"] = function()
  child.lua("_G.open()")
  child.lua([[_G.answer = { nil, "review: the agent is gone" }]])
  child.lua("_G.s:flush()")
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] review: the agent is gone")
  child.lua([[_G.answer = nil]])
  child.lua("_G.s:flush()")
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  eq(child.lua_get("_G.notes[#_G.notes].level"), vim.log.levels.ERROR)
end

T["submit"]["an on_submit that throws: one line shown, the full error logged"] = function()
  child.lua([[_G.open({ on_submit = function()
    error("boom\nstack traceback:\n\t/p/x.lua:7: in function 'on_submit'", 0)
  end })]])
  child.lua("_G.s:submit()")
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 1, tabs = 1 })
  eq(child.lua_get("_G.notes[#_G.notes]"), {
    msg = "[duet] review: submitting failed: boom; the annotations are kept: open the review again",
    level = vim.log.levels.ERROR,
  })
  local logged = table.concat(child.lua_get("vim.fn.readfile(require('duet.log').path())"), "\n")
  eq(logged:find("review: submitting failed: boom", 1, true) ~= nil, true)
  eq(logged:find("stack traceback", 1, true) ~= nil, true)
end

T["flush"] = MiniTest.new_set()

T["flush"]["hands them over, clears them and keeps the view open"] = function()
  child.lua("_G.open()")
  eq(child.lua_get("vim.api.nvim_buf_get_lines(_G.s.view:panel_buffer(), 3, 4, false)[1]"), "   M +1 -1 mod.lua  [1]")
  child.lua("_G.s:flush()")
  eq(child.lua_get("_G.calls"), { { text = "## mod.lua:2 (+)\nrename\n", n = 1, final = false } })
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 0, tabs = 2 })
  eq(child.lua_get("vim.api.nvim_buf_get_lines(_G.s.view:panel_buffer(), 3, 4, false)[1]"), "   M +1 -1 mod.lua")
end

T["flush"]["another view of the same annotations drops their counts too"] = function()
  child.lua("_G.open(); _G.first = _G.s; _G.open()")
  local row = "vim.api.nvim_buf_get_lines(_G.first.view:panel_buffer(), 3, 4, false)[1]"
  child.lua("_G.first.view:render()")
  eq(child.lua_get(row), "   M +1 -1 mod.lua  [1]")
  child.lua("_G.s:flush()")
  eq(child.lua_get(row), "   M +1 -1 mod.lua")
end

T["exclusive"] = MiniTest.new_set()

-- In the child: try to open a second session of the same scope as `_G.s`; the error, if any.
local TRY_SECOND = [[
  local exclusive = ...
  local spec = { base = "HEAD~1", against = "HEAD" }
  local source = require("duet.review.source")
  local src = assert(source.wait(function(cb)
    source.resolve(spec, cb)
  end))
  local tabs = #vim.api.nvim_list_tabpages()
  local second, err = _G.session.ReviewSession.new({
    source = src,
    spec = spec,
    exclusive = exclusive,
    on_submit = function() return true end,
  })
  _G.second = second
  return { err = err, opened = second ~= nil, new_tabs = #vim.api.nvim_list_tabpages() - tabs }
]]

T["exclusive"]["no other view of the same store opens while an exclusive one is open"] = function()
  child.lua("_G.open({ exclusive = true })")
  eq(child.lua(TRY_SECOND, { false }), {
    err = "review: an agent waits for a review of the same changes or document in tab 2: finish it first",
    opened = false,
    new_tabs = 0,
  })
  -- set_exclusive(false) lifts it: the views share the store.
  child.lua("_G.s:set_exclusive(false)")
  eq(child.lua(TRY_SECOND, { false }), { opened = true, new_tabs = 1 })
  eq(child.lua("return _G.second.view.store == _G.s.view.store"), true)
end

T["exclusive"]["an exclusive view does not open while another view of the same store is"] = function()
  child.lua("_G.open()")
  eq(child.lua(TRY_SECOND, { true }), {
    err = "review: the same changes or document are open for review in tab 2: close it first",
    opened = false,
    new_tabs = 0,
  })
  -- Closed, it no longer stands in the way.
  child.lua("_G.s:submit()")
  eq(child.lua(TRY_SECOND, { true }), { opened = true, new_tabs = 1 })
end

T["exclusive"]["views that are not exclusive share the store"] = function()
  child.lua("_G.open()")
  eq(child.lua(TRY_SECOND, { false }), { opened = true, new_tabs = 1 })
end

T["shown"] = MiniTest.new_set()

T["shown"]["each file the view shows is an event, after its annotations are drawn"] = function()
  child.lua([[
    _G.open()
    _G.events = {}
    _G.s:on("shown", function(event)
      local wins = _G.s.view:windows()
      local buf = vim.api.nvim_win_get_buf(wins.new)
      local drawn = 0
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        if vim.startswith(name, "duet.review.annotate.") then
          drawn = drawn + #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
        end
      end
      table.insert(_G.events, { event.path, drawn > 0 })
    end)
  ]])
  -- The review shows add.txt first; the annotation is on mod.lua.
  eq(child.lua_get("_G.s.view.shown"), "add.txt")
  child.lua('_G.s.view:show("mod.lua")')
  eq(child.lua_get("_G.wait(function() return #_G.events == 1 end)"), true)
  child.lua('_G.s.view:show("add.txt")')
  eq(child.lua_get("_G.wait(function() return #_G.events == 2 end)"), true)
  eq(child.lua_get("_G.events"), { { "mod.lua", true }, { "add.txt", false } })
end

T["relined"] = MiniTest.new_set()

-- In the child: a review of the worktree (mod.lua: a B c → a B c d, the new side its own
-- buffer), `_G.relined` the paths of its "relined" events and `_G.how` how each came (`{ buf =
-- the buffer's or false, typed }`), the new window current. With `opts`
-- the store is left out (`no_store`).
local function open_relined(opts)
  child.lua(
    [[
    local opts = ...
    if opts.no_store then
      require("duet.review.ui").open_store = function()
        return nil, "no store here"
      end
    end
    vim.fn.writefile({ "a", "B", "c", "d" }, "mod.lua")
    local spec = {}
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.s = assert(_G.session.ReviewSession.new({ source = src, spec = spec, on_submit = function()
      return true
    end }))
    assert(_G.wait(function()
      return _G.s.view.shown == "mod.lua"
    end), "no file shown")
    _G.relined = {}
    _G.how = {}
    _G.s:on("relined", function(event)
      table.insert(_G.relined, event.path)
      table.insert(_G.how, { buf = event.buf == vim.api.nvim_win_get_buf(_G.s.view:windows().new), typed = event.typed })
    end)
    vim.api.nvim_set_current_win(_G.s.view:windows().new)
  ]],
    { opts or {} }
  )
end

T["relined"]["a change of the file's own buffer in Normal mode"] = function()
  open_relined()
  child.type_keys("gg", "yyp")
  eq(child.lua_get("_G.wait(function() return #_G.relined > 0 end)"), true)
  eq(child.lua_get("_G.relined"), { "mod.lua" })
  eq(child.lua_get("_G.how"), { { buf = true, typed = true } })
end

T["relined"]["a buffer put in the diff's window after the file was shown, not one elsewhere"] = function()
  open_relined()
  -- The file's own buffer wiped and the file edited again in the new window: a new buffer.
  child.lua([[
    local win = _G.s.view:windows().new
    local old = vim.api.nvim_win_get_buf(win)
    vim.cmd("enew")
    vim.cmd("bwipeout! " .. old)
    vim.api.nvim_set_current_win(win)
    vim.cmd("edit mod.lua")
    assert(vim.api.nvim_win_get_buf(win) ~= old, "the same buffer")
    _G.relined = {}
  ]])
  child.type_keys("gg", "yyp")
  eq(child.lua_get("_G.wait(function() return #_G.relined > 0 end)"), true)
  eq(child.lua_get("_G.relined"), { "mod.lua" })
  -- An edit of a buffer the review does not show: none.
  child.lua([[
    _G.relined = {}
    vim.cmd("tabnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "elsewhere" })
  ]])
  child.type_keys("yyp")
  h.settle(100)
  eq(child.lua_get("_G.relined"), {})
end

T["relined"]["the end of Insert mode, not each key typed"] = function()
  open_relined()
  child.type_keys("o", "x", "y", "z")
  eq(child.fn.mode(), "i")
  eq(child.lua_get("_G.relined"), {})
  child.type_keys("<Esc>")
  eq(child.lua_get("_G.wait(function() return #_G.relined > 0 end)"), true)
  -- One, for the InsertLeave: none for each key, nor a TextChanged after it.
  h.settle(100)
  eq(child.lua_get("_G.relined"), { "mod.lua" })
  eq(child.lua_get("_G.how"), { { buf = true, typed = true } })
end

T["relined"]["the file read again (:checktime), the buffer not the current one"] = function()
  open_relined()
  child.lua([[
    vim.o.autoread = true
    vim.cmd.wincmd("p")
    vim.fn.writefile({ "a", "B", "x", "c", "d" }, "mod.lua")
    vim.cmd("checktime")
  ]])
  eq(child.lua_get("_G.wait(function() return #_G.relined > 0 end)"), true)
  eq(child.lua_get("_G.relined"), { "mod.lua" })
  -- Read again, not typed.
  eq(child.lua_get("_G.how"), { { buf = true, typed = false } })
  eq(child.lua_get("vim.api.nvim_buf_get_lines(vim.fn.bufnr(vim.fn.getcwd() .. '/mod.lua'), 0, -1, false)"), {
    "a",
    "B",
    "x",
    "c",
    "d",
  })
end

T["relined"]["another 'diffopt'"] = function()
  open_relined()
  child.lua("vim.o.diffopt = vim.o.diffopt .. ',icase'")
  eq(child.lua_get("_G.relined"), { "mod.lua" })
  -- No buffer changed.
  eq(child.lua_get("_G.how"), { { buf = false, typed = false } })
end

T["relined"]["none once the view has gone"] = function()
  open_relined()
  child.lua("_G.s:discard()")
  child.lua("vim.o.diffopt = vim.o.diffopt .. ',icase'")
  h.settle(100)
  eq(child.lua_get("_G.relined"), {})
end

T["relined"]["fires in a view without an annotation store"] = function()
  open_relined({ no_store = true })
  eq(child.lua_get("_G.s.view.annotator == nil"), true)
  child.type_keys("gg", "yyp")
  eq(child.lua_get("_G.wait(function() return #_G.relined > 0 end)"), true)
  child.lua("vim.o.diffopt = vim.o.diffopt .. ',icase'")
  eq(child.lua_get("_G.relined"), { "mod.lua", "mod.lua" })
end

T["relined"]["comes after the annotator has padded its annotations' text again"] = function()
  open_relined()
  child.lua([[
    _G.order = {}
    local annotator = _G.s.view.annotator
    local draw_pads = annotator.draw_pads
    annotator.draw_pads = function(a)
      table.insert(_G.order, "pad")
      return draw_pads(a)
    end
    _G.s:on("relined", function()
      table.insert(_G.order, "relined")
    end)
  ]])
  child.lua("vim.o.diffopt = vim.o.diffopt .. ',icase'")
  eq(child.lua_get("_G.order"), { "pad", "relined" })
  child.lua("_G.order = {}")
  child.type_keys("gg", "yyp")
  eq(child.lua_get("_G.wait(function() return #_G.order >= 2 end)"), true)
  eq(child.lua_get("_G.order"), { "pad", "relined" })
end

T["guard_ms"] = MiniTest.new_set()

local GUARD_NOTE = "[duet] review: keys ignored for a moment: the review opened while you were typing"

T["guard_ms"]["every key typed in the review's tab is ignored, with one notice"] = function()
  child.lua("_G.open({ guard_ms = 60000 })")
  child.lua("_G.before_notes = #_G.notes")
  local before = child.lua("return { vim.api.nvim_get_current_win(), _G.s.view.shown, #vim.api.nvim_list_wins() }")
  -- The session's keys, the view's own (annotate, edit, delete, files, panel, reload, help),
  -- and keys the view does not map (window commands, a command line, a buffer edit).
  for _, key in ipairs({
    "q",
    "Q",
    "O",
    "a",
    "A",
    "e",
    "d",
    "@",
    "]a",
    "<Tab>",
    "<S-Tab>",
    "f",
    "r",
    "F",
    "R",
    "?",
    "<C-w>o",
    "<C-w>v",
    ":tabclose<CR>",
    "ZZ",
    "x",
  }) do
    child.type_keys(key)
  end
  eq(child.lua("return _G.wait(function() return #_G.notes > _G.before_notes end)"), true)
  -- One notice for the burst.
  eq(child.lua("return vim.list_slice(_G.notes, _G.before_notes + 1)"), {
    { msg = GUARD_NOTE, level = vim.log.levels.INFO },
  })
  eq(child.lua_get("_G.calls"), {})
  eq(child.lua("return { vim.api.nvim_get_current_win(), _G.s.view.shown, #vim.api.nvim_list_wins() }"), before)
  eq(child.lua_get("vim.fn.getcmdtype()"), "")
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
end

T["guard_ms"]["keys typed in another tab pass"] = function()
  child.lua("_G.open({ guard_ms = 60000 })")
  child.lua("vim.cmd.tabprevious()")
  child.type_keys("<C-w>v")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["guard_ms"]["the guard ends with the view"] = function()
  child.lua("_G.count = vim.on_key()")
  child.lua("_G.open({ guard_ms = 60000 })")
  eq(child.lua_get("vim.on_key() - _G.count"), 1)
  child.lua("_G.s:submit()")
  eq(child.lua_get("vim.on_key() - _G.count"), 0)
end

T["guard_ms"]["past the guard, q submits"] = function()
  -- Counted before opening: a 1 ms guard may be over before the next call.
  child.lua("_G.count = vim.on_key()")
  child.lua("_G.open({ guard_ms = 1 })")
  -- The guard's key handler goes once it is over.
  child.lua("assert(_G.wait(function() return vim.on_key() == _G.count end))")
  child.type_keys("q")
  eq(#child.lua_get("_G.calls"), 1)
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
end

T["guard_ms"]["0: no guard"] = function()
  child.lua("_G.open({ guard_ms = 0 })")
  child.type_keys("q")
  eq(#child.lua_get("_G.calls"), 1)
end

T["discard"] = MiniTest.new_set()

T["discard"]["without annotations closes at once"] = function()
  child.lua("_G.open(); _G.s:on('discarded', function(e) _G.discarded = e.text end)")
  child.lua("_G.s.view.store:clear()")
  child.lua("vim.ui.select = function() error('asked') end")
  child.lua("_G.s:discard()")
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
  eq(child.lua_get("_G.discarded"), "")
  eq(child.lua_get("_G.calls"), {})
end

T["discard"]["with annotations asks; keep reviewing keeps them, Discard clears them"] = function()
  child.lua("_G.open(); _G.s:on('discarded', function(e) _G.discarded = e.text end)")
  child.lua([[
    vim.ui.select = function(items, opts, cb)
      _G.asked = { items = items, prompt = opts.prompt }
      cb(_G.choice)
    end
  ]])
  child.lua("_G.choice = 'Keep reviewing'; _G.s:discard()")
  eq(child.lua_get("_G.asked"), { items = { "Discard", "Keep reviewing" }, prompt = "Discard 1 annotation?" })
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  child.lua("_G.choice = nil; _G.s:discard()")
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  child.lua("_G.choice = 'Discard'; _G.s:discard()")
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
  eq(child.lua_get("_G.discarded"), "## mod.lua:2 (+)\nrename\n")
  eq(child.lua_get("_G.calls"), {})
end

T["discard"]["a view that cannot close keeps its annotations"] = function()
  child.lua("_G.open(); _G.s:on('discarded', function(e) _G.discarded = e.text end)")
  child.lua("vim.ui.select = function(_, _, cb) cb('Discard') end")
  child.lua("_G.s.view.close = function() return nil, 'E37' end")
  child.lua("_G.s:discard()")
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  eq(child.lua_get("_G.discarded"), vim.NIL)
end

T["new()"] = MiniTest.new_set()

T["events"] = MiniTest.new_set()

-- In the child: `_G.listen()` records every event of `_G.s` in `_G.events`, in order: the
-- event's name, and for "handed" its final, ok, text and err.
local LISTEN = [[
  _G.events = {}
  _G.listen = function()
    for _, name in ipairs({ "handed", "discarded", "closed", "ended" }) do
      _G.s:on(name, function(e)
        local entry = { name }
        if name == "handed" then
          entry = { name, e.final, e.ok, e.text, e.err }
        end
        table.insert(_G.events, entry)
      end)
    end
  end
]]

T["events"]["closed and ended when the tab is closed another way; no closed after q or Q"] = function()
  child.lua(LISTEN)
  child.lua("_G.open(); _G.listen()")
  child.cmd("tabclose")
  eq({ child.lua_get("_G.events"), child.lua_get("_G.s.closed") }, { { { "closed" }, { "ended" } }, true })
  child.lua("_G.events = {}; _G.open(); _G.listen()")
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.events"), { { "ended" }, { "handed", true, true, "## mod.lua:2 (+)\nrename\n" } })
  child.lua("_G.events = {}; _G.open(); _G.listen()")
  child.lua("_G.s.view.store:clear(); _G.s:discard()")
  eq({ child.lua_get("_G.events"), child.lua_get("_G.s.closed") }, { { { "ended" }, { "discarded" } }, true })
end

T["events"]["handed tells each O and q and its outcome"] = function()
  child.lua(LISTEN)
  child.lua("_G.open(); _G.listen()")
  child.lua("_G.answer = { nil, 'no agent' }; _G.s:flush()")
  child.lua("_G.answer = { true }; _G.s:flush()")
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.events"), {
    { "handed", false, false, "## mod.lua:2 (+)\nrename\n", "no agent" },
    { "handed", false, true, "## mod.lua:2 (+)\nrename\n" },
    { "ended" },
    { "handed", true, true, "" },
  })
end

T["events"]["off() stops a listener; one that throws is logged and the others still run"] = function()
  child.lua("_G.open()")
  local got = child.lua([[
    local seen = {}
    local twice = function() table.insert(seen, "twice") end
    -- The same function added twice: off() stops one of them.
    _G.s:on("closed", twice)
    local off_twice = _G.s:on("closed", twice)
    off_twice()
    local off = _G.s:on("closed", function() table.insert(seen, "first") end)
    local off_later
    -- Stopped by an earlier listener of the same event: it does not run.
    _G.s:on("closed", function() off_later() end)
    _G.s:on("closed", function() error("boom", 0) end)
    off_later = _G.s:on("closed", function() table.insert(seen, "stopped") end)
    _G.s:on("closed", function() table.insert(seen, "last") end)
    off()
    vim.cmd("tabclose")
    return { seen, _G.s.closed, _G.notes[#_G.notes].msg }
  ]])
  eq(got, { { "twice", "last" }, true, "[duet] review: a closed listener failed: boom" })
  eq(child.lua("return (pcall(_G.s.on, _G.s, 'nope', function() end))"), false)
end

T["new()"]["a view that fails to open: new() returns the error"] = function()
  local got = child.lua([[
    local spec = { base = "HEAD~1", against = "HEAD" }
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    local s, err = _G.session.ReviewSession.new({
      source = src,
      spec = spec,
      -- The panel opens next to the renderer's windows: that fails.
      renderer = function()
        return { windows = function() error("no windows") end, close = function() return true end }
      end,
      on_submit = function() return true end,
    })
    return { s == nil, err:find("no windows", 1, true) ~= nil, #vim.api.nvim_list_tabpages() }
  ]])
  eq(got, { true, true, 1 })
end

T["events"]["set_on_submit() changes what q does"] = function()
  child.lua("_G.open()")
  child.lua([[_G.s:set_on_submit(function(text) _G.other = text; return true end)]])
  child.lua("_G.s:submit()")
  eq({ child.lua_get("_G.other"), child.lua_get("_G.calls") }, { "## mod.lua:2 (+)\nrename\n", {} })
end

T["new()"]["the description is shown under the panel's label"] = function()
  child.lua([[_G.open({ description = "Renamed b.\nWhy: clarity.\n" })]])
  eq(
    child.lua([[
      local win = _G.s.view:panel_window()
      return vim.list_slice(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), 1, 4)
    ]]),
    { "HEAD~1..HEAD (1 commit)", "Renamed b.", "Why: clarity.", "? help" }
  )
end

T["new()"]["a long description is wrapped to the panel's width, again when it is resized"] = function()
  local text = ("word "):rep(30) .. "x" .. ("y"):rep(60)
  child.o.columns = 200
  child.lua("_G.open({ description = ... })", { text })
  local function rows()
    return child.lua([[
      local win = _G.s.view:panel_window()
      local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      local out = {}
      for i = 2, #lines do
        if lines[i] == "? help" then
          break
        end
        out[#out + 1] = lines[i]
      end
      return { out, vim.api.nvim_win_get_width(win) }
    ]])
  end
  local function check()
    local got = rows()
    local described, width = got[1], got[2]
    eq(#described > 1, true)
    for _, row in ipairs(described) do
      eq(vim.fn.strdisplaywidth(row) <= width, true)
    end
    local joined = table.concat(described, " "):gsub("y y", "yy"):gsub("y y", "yy")
    eq(joined, vim.trim(text))
  end
  check()
  local before = rows()
  child.o.columns = 80
  child.cmd("doautocmd VimResized")
  local after = rows()
  eq(after[2] ~= before[2], true)
  check()
end

T["new()"]["title() is the scope on one line until the label has loaded, then the label"] = function()
  local got = child.lua([[
    local spec = { base = "HEAD~1", against = "HEAD" }
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.s = assert(_G.session.ReviewSession.new({ source = src, spec = spec, on_submit = function() return true end }))
    -- Before the source has described itself: what history would save as the scope.
    local before = _G.s.view:title()
    _G.wait(function() return _G.s.view:status().label ~= "loading…" end)
    return { before = before, after = _G.s.view:title() }
  ]])
  -- The scope names the resolved commits.
  eq(got.before:match("^diff range %x+ %x+ %.%.$") ~= nil, true)
  eq(got.after, "HEAD~1..HEAD (1 commit)")
end

T["new()"]["title() is the scope when the source could not describe itself, not the error"] = function()
  local got = child.lua([[
    local spec = { base = "HEAD~1", against = "HEAD" }
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    -- The same source, but describe() fails.
    local failing = setmetatable({
      describe = function(_, cb)
        vim.schedule(function()
          cb(nil, "git: boom")
        end)
      end,
    }, { __index = src })
    _G.s = assert(_G.session.ReviewSession.new({ source = failing, spec = spec, on_submit = function() return true end }))
    _G.wait(function() return _G.s.view:status().label ~= "loading…" end)
    return { label = _G.s.view:status().label, title = _G.s.view:title(), scope = src:scope() }
  ]])
  eq(got.label, "error: git: boom")
  eq(got.title, vim.trim((got.scope:gsub("%c+", " "))))
end

T["statusline()"] = MiniTest.new_set()

T["statusline()"]["the label, the file of how many and the annotations; empty outside a review"] = function()
  eq(child.lua("return _G.session.statusline()"), "")
  child.lua("_G.open()")
  child.lua("_G.wait(function() return _G.s.view:status().label ~= 'loading…' end)")
  -- The first file, add.txt, is shown.
  eq(child.lua("return _G.session.statusline()"), "HEAD~1..HEAD (1 commit)  1/2  1 annotation")
  child.lua("_G.s.view.store:add({ file = 'add.txt', file_level = true, text = '100%' })")
  eq(child.lua("return _G.session.statusline()"), "HEAD~1..HEAD (1 commit)  1/2  2 annotations")
  child.lua("vim.cmd.tabprevious()")
  eq(child.lua("return _G.session.statusline()"), "")
end

T[":Duet review"] = MiniTest.new_set()

-- `:Duet review HEAD~1 HEAD` with duet.send replaced by `send(text, opts)` in the child, then
-- an annotation added.
local function review_with(send)
  child.lua(([[
    require("duet").send = %s
    vim.cmd("Duet review HEAD~1 HEAD")
    assert(_G.wait(function()
      local s = _G.session.current()
      return s and s.view.shown ~= nil
    end))
    _G.s = _G.session.current()
    _G.store = _G.s.view.store
    _G.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "rename" })
  ]]):format(send))
end

T[":Duet review"]["a send that fails at once keeps the annotations"] = function()
  review_with([[function() return nil, "send: no agent" end]])
  child.lua("_G.s:submit()")
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 1, tabs = 1 })
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] send: no agent; the annotations are kept: open it again with :Duet review HEAD~1 HEAD"
  )
end

T[":Duet review"]["a send that fails later puts the annotations back"] = function()
  review_with([[function(text, opts)
    _G.sent = text
    vim.schedule(function() opts.on_done("send: the agent exited") end)
    return true
  end]])
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.s.closed"), true)
  child.lua("_G.wait(function() return _G.store:count() > 0 end)")
  eq(
    child.lua_get("vim.tbl_map(function(a) return { a.file, a.side, a.start_line, a.text } end, _G.store:list())"),
    { { "mod.lua", "+", 2, "rename" } }
  )
  eq(vim.startswith(child.lua_get("_G.sent"), "Please address these review comments."), true)
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] review: sending the annotations failed: send: the agent exited; open it again with :Duet review HEAD~1 HEAD"
      .. " to see them"
  )
end

T[":Duet review"]["a send left pasted but not submitted does not put the annotations back"] = function()
  review_with([[function(_, opts)
    vim.schedule(function()
      opts.on_done("send: fake is asking something: the text was pasted but not submitted", { pasted = true })
    end)
    return true
  end]])
  child.lua("_G.s:submit()")
  child.lua("_G.wait(function() return #_G.notes > 0 and _G.notes[#_G.notes].level == vim.log.levels.WARN end)")
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] review: send: fake is asking something: the text was pasted but not submitted;"
      .. " the annotations are in its input box: press Enter there to send them"
  )
  eq(child.lua_get("_G.store:count()"), 0)
end

T[":Duet review"]["a send that fails later leaves a place annotated again since alone"] = function()
  review_with([[function(_, opts)
    vim.schedule(function()
      _G.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "newer" })
      opts.on_done("send: the agent exited")
    end)
    return true
  end]])
  child.lua("_G.s:submit()")
  child.lua("_G.wait(function() return #_G.notes > 0 and _G.notes[#_G.notes].level == vim.log.levels.ERROR end)")
  eq(child.lua_get("vim.tbl_map(function(a) return a.text end, _G.store:list())"), { "newer" })
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] review: sending the annotations failed: send: the agent exited; open it again with :Duet review HEAD~1 HEAD"
      .. " to see them"
      .. " (1 not put back: their places have newer annotations)"
  )
end

-- A fake agent session for `O`: terminal.target() gives `_G.found` (nil: none) and
-- terminal.ensure() gives `_G.agent`, whose when_ready() keeps its callback in `_G.ready`.
-- duet.send records the texts in `_G.sent`.
local AGENT = [[
  _G.sent = {}
  require("duet").send = function(text, opts)
    table.insert(_G.sent, text:match("## [^\n]*\n[^\n]*"))
    vim.schedule(function() opts.on_done() end)
    return true
  end
  _G.agent = {
    when_ready = function(_, _, cb)
      _G.ready = cb
    end,
  }
  local terminal = require("duet.terminal")
  terminal.target = function() return _G.found end
  terminal.ensure = function()
    _G.ensured = true
    return _G.agent
  end
]]

T[":Duet review"]["a q after an O still waiting for the agent goes after it"] = function()
  review_with([[function() return true end]])
  child.lua(AGENT)
  child.lua("_G.s:flush()")
  child.lua([[_G.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "second" })]])
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.sent"), {})
  child.lua("_G.ready()")
  eq(child.lua_get("_G.sent"), { "## mod.lua:2 (+)\nrename", "## mod.lua:2 (+)\nsecond" })
end

T[":Duet review"]["O: an agent that does not get ready is a failure at once, nothing is sent"] = function()
  review_with([[function() return true end]])
  child.lua(AGENT)
  child.lua("_G.s:flush()")
  child.lua([[_G.ready("terminal: timed out")]])
  eq(child.lua_get("_G.sent"), {})
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] review: sending the annotations failed: terminal: timed out; they are back in the review"
  )
  eq(child.lua_get("_G.store:count()"), 1)
end

T[":Duet review"]["O with an agent that exited says so and does not show it"] = function()
  review_with([[function() return true end]])
  child.lua(AGENT)
  child.lua([[_G.found = { agent = { name = "fake" }, state = function() return "exited" end }]])
  child.lua("_G.s:flush()")
  eq(child.lua_get("_G.ensured"), vim.NIL)
  eq(child.lua("return _G.state()"), { open = true, closed = false, count = 1, tabs = 2 })
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] review: fake has exited: :Duet open shows its output")
end

T["submit"]["reads the lines an edit of the file's own buffer moved the annotations to"] = function()
  child.lua([[
    local root = vim.fn.getcwd()
    local f = assert(io.open(root .. "/mod.lua", "wb"))
    f:write("a\nB\nc\nd\n")
    f:close()
    local spec = {}
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.s = assert(_G.session.ReviewSession.new({
      source = src,
      spec = spec,
      on_submit = function(text)
        _G.text = text
        return true
      end,
    }))
    assert(_G.wait(function()
      return _G.s.view.shown == "mod.lua"
    end), "no file shown")
    local store = _G.s.view.store
    store:clear()
    assert(store:add({ file = "mod.lua", side = "+", start_line = 4, text = "d?" }))
    _G.s.view.annotator:render()
  ]])
  -- The edit and `q` in one go: TextChanged has not come in between.
  child.lua([[
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(vim.fn.getcwd() .. "/mod.lua"), 0, 0, false, { "top" })
    _G.s:submit()
  ]])
  eq(child.lua_get("_G.text"), "## mod.lua:5 (+)\nd?\n")
end

T[":Duet review"]["a send that throws does not hold up the sends after it"] = function()
  review_with([[function() return true end]])
  child.lua(AGENT)
  child.lua([[
    local send = require("duet").send
    _G.throws = 1
    require("duet").send = function(text, opts)
      if _G.throws > 0 then
        _G.throws = _G.throws - 1
        error("boom\nstack traceback:\n\t/p/x.lua:7: in function 'send'", 0)
      end
      return send(text, opts)
    end
  ]])
  child.lua("_G.s:flush()")
  child.lua([[_G.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "second" })]])
  child.lua("_G.s:submit()")
  child.lua("pcall(_G.ready)")
  eq(child.lua_get("_G.sent"), { "## mod.lua:2 (+)\nsecond" })
  -- The first one failed: its annotation is put back, and said so.
  child.lua("_G.wait(function() return _G.store:count() > 0 end)")
  eq(child.lua_get("vim.tbl_map(function(a) return a.text end, _G.store:list())"), { "rename" })
  -- One line of the error (#309), the full error in the log.
  local booms = child.lua_get("vim.tbl_filter(function(n) return n.msg:find('boom', 1, true) ~= nil end, _G.notes)")
  eq(#booms, 1)
  eq(booms[1].msg:find("[duet] review: sending the annotations failed: review: boom; ", 1, true), 1)
  eq(booms[1].msg:find("\n", 1, true), nil)
  local logged = table.concat(child.lua_get("vim.fn.readfile(require('duet.log').path())"), "\n")
  eq(logged:find("stack traceback", 1, true) ~= nil, true)
  -- The queue is free: the next O goes once its agent is ready.
  child.lua("_G.s = nil")
  -- The review's store holds the annotation put back: it asks first, and resumes it.
  child.lua([[vim.ui.select = function(items, opts, cb)
    _G.asked = opts.format_item(items[1])
    cb(items[1])
  end]])
  review_with([[require("duet").send]])
  eq(child.lua_get("_G.asked"), "Resume 1 annotation")
  child.lua("_G.s:flush(); _G.ready()")
  eq(#child.lua_get("_G.sent"), 2)
end

T[":Duet review"]["Start fresh keeps the annotations a review opened while the question was up shows"] = function()
  review_with([[function() return true end]])
  -- Closed with its tab: the annotation stays in the store.
  child.lua("vim.cmd.tabclose()")
  child.lua([[vim.ui.select = function(items, opts, cb)
    _G.asked = opts.format_item(items[1])
    _G.answer_with = cb
  end]])
  child.lua([[vim.cmd("Duet review HEAD~1 HEAD")]])
  child.lua("_G.wait(function() return _G.asked ~= nil end)")
  eq(child.lua_get("_G.asked"), "Resume 1 annotation")
  -- While the question is up, a view of the same store opens.
  child.lua([[
    local source = require("duet.review.source")
    local spec = { base = "HEAD~1", against = "HEAD" }
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    assert(_G.open_view(src, { spec = spec }))
    assert(_G.wait(function() return require("duet.review.ui").store_in_view(_G.store) end))
    _G.answer_with("fresh")
  ]])
  eq(child.lua_get("_G.store:count()"), 1)
  eq(
    child.lua(
      "return #vim.tbl_filter(function(n) return n.msg:find('open in another review and were kept', 1, true) "
        .. "~= nil end, _G.notes)"
    ),
    1
  )
end

T[":Duet review"]["Start fresh saves the annotations as discard once the review opens; a failed open keeps them"] = function()
  review_with([[function() return true end]])
  child.lua("_G.root = _G.s.view:root()")
  child.lua("vim.cmd.tabclose()")
  child.lua([[
    vim.ui.select = function(items, _, cb)
      cb(items[2])
    end
    _G.history = function()
      return vim.tbl_map(function(e)
        return { e.outcome, e.scope, e.text }
      end, require("duet.history").list(_G.root))
    end
    -- The review cannot open: nothing is cleared or saved.
    local ui = require("duet.review.ui")
    _G.real_open = ui.open
    ui.open = function()
      return nil, "review: boom"
    end
    vim.cmd("Duet review HEAD~1 HEAD")
    assert(_G.wait(function()
      return #vim.tbl_filter(function(n) return n.msg:find("review: boom", 1, true) ~= nil end, _G.notes) > 0
    end))
  ]])
  eq(child.lua_get("_G.store:count()"), 1)
  eq(child.lua_get("_G.history()"), {})
  eq(child.lua_get("#vim.api.nvim_list_tabpages()"), 1)
  -- It opens: the annotations are saved as discard, then cleared.
  child.lua([[
    require("duet.review.ui").open = _G.real_open
    vim.cmd("Duet review HEAD~1 HEAD")
    assert(_G.wait(function()
      local s = _G.session.current()
      return s ~= nil and s ~= _G.s and s.view.shown ~= nil
    end))
  ]])
  eq(child.lua_get("_G.store:count()"), 0)
  eq(child.lua_get("_G.session.current().view:annotations()"), {})
  child.lua("_G.wait(function() return #_G.history() > 0 end)")
  local entries = child.lua_get("_G.history()")
  eq(#entries, 1)
  eq(entries[1][1], "discard")
  -- The review's label, as the entries of q and O have, not its scope before it loaded.
  eq(entries[1][2], "HEAD~1..HEAD (1 commit)")
  eq(entries[1][3], "## mod.lua:2 (+)\nrename\n")
end

T[":Duet review"]["Start fresh whose clear fails keeps the annotations and saves nothing"] = function()
  child.lua([[
    _G.open()
    _G.s.view.clear_annotations = function()
      return nil, "review: cannot clear: boom"
    end
    _G.s:start_fresh()
  ]])
  -- Let a describe() the session might wait for come back.
  child.lua("_G.wait(function() return _G.s.view:status().label ~= 'loading…' end)")
  h.settle(100)
  eq(child.lua_get("_G.s.view.store:count()"), 1)
  eq(child.lua_get("#require('duet.history').list(_G.s.view:root())"), 0)
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] review: cannot clear: boom")
end

T[":Duet review"]["the hint to open the review again names its repository when the cwd is elsewhere"] = function()
  review_with([[function() return nil, "send: no agent" end]])
  child.lua("_G.root = vim.fn.getcwd(); local d = vim.fn.tempname(); vim.fn.mkdir(d, 'p'); vim.cmd.cd(d)")
  child.lua("_G.s:submit()")
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    child.lua_get(
      [["[duet] send: no agent; the annotations are kept: open it again with :Duet review HEAD~1 HEAD (from "
      .. _G.s.view.source.root .. ")"]]
    )
  )
end

T["panel = false"] = MiniTest.new_set()

T["panel = false"]["no panel: the label and description in the header, a annotates, q submits"] = function()
  child.lua([[_G.open({ panel = false, description = "Renamed b.\nWhy: 100% clarity.\n" })]])
  local got = child.lua([[
    local wins = _G.s.view.renderer:windows()
    local panels = vim.tbl_filter(function(win)
      return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_review_files"
    end, vim.api.nvim_tabpage_list_wins(0))
    local named = vim.tbl_filter(function(buf)
      return vim.startswith(vim.api.nvim_buf_get_name(buf), "duet://review/files")
    end, vim.api.nvim_list_bufs())
    local header = _G.s.view:header_window()
    local buf = vim.api.nvim_win_get_buf(header)
    _G.wait(function()
      return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find("HEAD~1", 1, true) ~= nil
    end)
    local layout = vim.fn.winlayout()
    return {
      panels = #panels,
      named = #named,
      panel_window = _G.s.view:panel_window() == nil,
      focus = vim.api.nvim_get_current_win() == wins.new,
      header = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      top = layout[1] == "col" and layout[2][1][2] == header,
      -- The diff windows' winbars name the file and side (#528), not the label.
      winbar = {
        vim.wo[wins.old].winbar == require("duet.review.render.native").winbar("add.txt", (_G.s.view.source:labels())),
        vim.wo[wins.new].winbar == require("duet.review.render.native").winbar("add.txt", select(2, _G.s.view.source:labels())),
      },
      shown = _G.s.view.shown,
    }
  ]])
  eq(got, {
    panels = 0,
    named = 0,
    panel_window = true,
    focus = true,
    header = { "HEAD~1..HEAD (1 commit)  ? help", "Renamed b.", "Why: 100% clarity." },
    top = true,
    winbar = { true, true },
    shown = "add.txt",
  })
  -- The panel's keys are not mapped, nor in the help; the others are.
  eq(
    child.lua([[
      local mapped = {}
      for _, lhs in ipairs({ "f", "F", "r", "<CR>", "<LeftRelease>" }) do
        if vim.fn.maparg(lhs, "n", false, true).buffer == 1 then
          mapped[#mapped + 1] = lhs
        end
      end
      local help = vim.tbl_filter(function(line)
        return line:match("^  [fFr] ") or line:match("^  <CR> ") or line:match("^  click ")
      end, _G.s.view:help())
      return { mapped, help, vim.fn.maparg("R", "n", false, true).buffer }
    ]]),
    { {}, {}, 1 }
  )
  child.lua("_G.s.view.store:clear()")
  child.type_keys("a", "looks good", "<C-s>")
  eq(child.lua("return _G.s.view.store:count()"), 1)
  child.type_keys("q")
  eq(child.lua_get("_G.calls"), { { text = "## add.txt:1 (+)\nlooks good\n", n = 1, final = true } })
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
end

T["store"] = MiniTest.new_set()

T["store"]["the session opens the store and gives it to the view"] = function()
  child.lua([[
    local ui = require("duet.review.ui")
    local open = ui.open
    ui.open = function(source, opts)
      _G.given = opts.store
      return open(source, opts)
    end
  ]])
  child.lua("_G.open()")
  eq(child.lua("return _G.given ~= nil and _G.given == _G.s.view.store"), true)
  eq(child.lua("return #assert(_G.s.view:annotations())"), 1)
end

T["store"]["a store that cannot be read: the review opens without one, as before"] = function()
  child.lua([[
    require("duet.review.store").Store.new = function()
      return nil, "store: cannot read x.json: malformed store"
    end
    local spec = { base = "HEAD~1", against = "HEAD" }
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.s = assert(_G.session.ReviewSession.new({
      source = src,
      spec = spec,
      on_submit = function(text, annotations, info)
        table.insert(_G.calls, { text = text, n = #annotations, final = info.final })
        return true
      end,
    }))
    assert(_G.wait(function()
      return _G.s.view.shown ~= nil
    end), "no file shown")
  ]])
  eq(child.lua("return { _G.s.view:annotations() }"), { vim.NIL, "store: cannot read x.json: malformed store" })
  eq(child.lua("return _G.s.view:status().annotations"), 0)
  -- The annotation keys say why, as a view that opened its store itself does.
  child.lua("vim.api.nvim_set_current_win(_G.s.view.renderer:windows().new)")
  child.type_keys("a")
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] review: annotations are unavailable: store: cannot read x.json: malformed store"
  )
  -- q hands over no annotations and closes.
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.calls"), { { text = "", n = 0, final = true } })
  eq(child.lua("return _G.s.closed"), true)
end

T["store"]["no module but the view reads a view's store or annotator"] = function()
  local offenders = {}
  for _, path in ipairs(vim.fn.globpath("lua", "**/*.lua", false, true)) do
    if not path:find("duet/review/ui%.lua$") then
      for n, line in ipairs(vim.fn.readfile(path)) do
        -- `view.store`, not `duet.review.store`.
        if line:find("%f[%w_]view%.store") or line:find("%f[%w_]view%.annotator") then
          offenders[#offenders + 1] = ("%s:%d"):format(path, n)
        end
      end
    end
  end
  eq(offenders, {})
end

T["source"] = MiniTest.new_set()

T["source"]["a source that is not git: two versions of one file in memory, annotated and submitted"] = function()
  child.lua([[
    local function later(cb, ...)
      local args = { ... }
      vim.schedule(function()
        cb(unpack(args))
      end)
    end
    -- Only the methods of duet.review.SourceLike: no mode, refs, filter or side kinds.
    local fake = {
      root = vim.fn.getcwd(),
      scope = function()
        return "fake\nnotes.md"
      end,
      describe = function(_, cb)
        later(cb, { label = "notes.md (draft)" })
      end,
      files = function(_, cb)
        later(cb, { { path = "notes.md", status = "M", added = 1, removed = 1 } })
      end,
      old_lines = function(_, _, cb)
        later(cb, { "one", "two", "three" })
      end,
      new_lines = function(_, _, cb)
        later(cb, { "one", "TWO", "three" })
      end,
      labels = function()
        return "before", "after"
      end,
      real_path = function()
        return nil
      end,
    }
    _G.s = assert(_G.session.ReviewSession.new({
      source = fake,
      on_submit = function(text, annotations, info)
        table.insert(_G.calls, { text = text, n = #annotations, final = info.final })
        return true
      end,
    }))
    assert(_G.wait(function()
      return _G.s.view.shown ~= nil and _G.s.view:status().label == "notes.md (draft)"
    end), "the file is not shown")
    local wins = _G.s.view.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.api.nvim_win_set_cursor(wins.new, { 2, 0 })
  ]])
  eq(
    child.lua([[
      local wins = _G.s.view.renderer:windows()
      local old_buf, new_buf = vim.api.nvim_win_get_buf(wins.old), vim.api.nvim_win_get_buf(wins.new)
      return {
        old = vim.api.nvim_buf_get_lines(old_buf, 0, -1, false),
        new = vim.api.nvim_buf_get_lines(new_buf, 0, -1, false),
        names = { vim.api.nvim_buf_get_name(old_buf), vim.api.nvim_buf_get_name(new_buf) },
        key = _G.s.view.store_key == require("duet.review.store").key(vim.fn.getcwd(), "fake\nnotes.md"),
      }
    ]]),
    {
      old = { "one", "two", "three" },
      new = { "one", "TWO", "three" },
      names = { "duet://review/before/notes.md", "duet://review/after/notes.md" },
      key = true,
    }
  )
  child.type_keys("a", "say why", "<C-s>")
  eq(child.lua("return _G.s.view.store:count()"), 1)
  child.lua("_G.s:submit()")
  eq(child.lua_get("_G.calls"), { { text = "## notes.md:2 (+)\nsay why\n", n = 1, final = true } })
  eq(child.lua("return _G.state()"), { open = false, closed = true, count = 0, tabs = 1 })
end

return T
