-- Integration tests of the review view (issue #18), duet.review.ui and the native renderer, in
-- a child Neovim on a fixture repository: the tab and its windows, the file panel, moving
-- through the files, where the cursor is in the diff (cursor_location), goto, reviewed marks
-- and the filter, reload, the file's own buffer on the worktree side, and closing. The
-- renderer contract (cursor_location, location_at, hunk_end, goto, the first change) runs for
-- each renderer (issue #27): the codediff cases are skipped when the child cannot load
-- codediff.nvim (see $DUET_TEST_CODEDIFF in tests/minimal_init.lua).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local RENAMED = "r1\nr2\nr3\nr4\nr5\nr6\nr7\nr8\nr9\nr10\n"

-- Commit 1: mod.lua (a b c d e g), del.txt, ren_old.txt, work.lua (x y z).
-- Commit 2 (HEAD): mod.lua changes b to B and adds f after e; del.txt goes; ren_old.txt is
-- renamed to ren_new.txt (r10 to R10); add.txt comes.
-- Worktree: work.lua changes y to Y and adds w (uncommitted).
-- So `HEAD~1 HEAD` lists add.txt, del.txt, mod.lua, ren_new.txt and `{}` lists work.lua.
local function fixture()
  return h.git_repo({
    {
      files = {
        ["mod.lua"] = "a\nb\nc\nd\ne\ng\n",
        ["del.txt"] = "gone\n",
        ["ren_old.txt"] = RENAMED,
        ["work.lua"] = "x\ny\nz\n",
      },
      message = "initial",
    },
    {
      files = {
        ["mod.lua"] = "a\nB\nc\nd\ne\nf\ng\n",
        ["del.txt"] = false,
        ["ren_old.txt"] = false,
        ["ren_new.txt"] = (RENAMED:gsub("r10", "R10")),
        ["add.txt"] = "new\n",
      },
      message = "change",
    },
    { files = { ["work.lua"] = "x\nY\nz\nw\n" } },
  })
end

-- In the child: `_G.open(spec)` resolves `spec` and opens its review in `_G.v`, then waits
-- for its first file; `_G.shown(path)` waits until the diff shows `path`.
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  _G.root = root
  _G.ui = require("duet.review.ui")
  local source = require("duet.review.source")
  _G.open = function(spec)
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    -- _G.renderer: the renderer of the case (see use()), else review.renderer's.
    local renderer = _G.renderer and assert(require("duet.review.render").resolve(_G.renderer))
    _G.v = assert(_G.ui.open(src, { spec = spec, renderer = renderer }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
    return _G.v.shown
  end
  _G.shown = function(path)
    _G.wait(function()
      return _G.v.shown == path
    end)
    return _G.v.shown
  end
  _G.panel_lines = function()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.v:panel_window()), 0, -1, false)
  end
  -- The windows of the current tab, left to right, with what they show.
  _G.wins = function()
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      out[#out + 1] = {
        name = vim.api.nvim_buf_get_name(buf):gsub("^" .. vim.pesc(_G.root) .. "/", ""),
        filetype = vim.bo[buf].filetype,
        diff = vim.wo[win].diff,
        modifiable = vim.bo[buf].modifiable,
      }
    end
    return out
  end
  _G.names = function()
    return vim.tbl_map(function(buf)
      return (vim.api.nvim_buf_get_name(buf):gsub("^" .. vim.pesc(_G.root) .. "/", ""))
    end, vim.api.nvim_list_bufs())
  end
  -- The cursor's place after moving to `line` of the `window` ("old" or "new").
  _G.location = function(window, line)
    local win = _G.v.renderer:windows()[window]
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { line, 0 })
    return _G.v:cursor_location()
  end
]]

local root

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      root = fixture()
      child.lua(PRELUDE, { root })
    end,
    post_case = function()
      child.stop()
      if root then
        vim.fn.delete(root, "rf")
      end
    end,
  },
})

---The short hash of `rev` in the fixture.
local function short(rev)
  return vim.trim(h.git(root, "rev-parse", "--short=7", rev))
end

local RANGE = { base = "HEAD~1", against = "HEAD" }

-- The renderers the contract cases run against, the first parameter of each.
local RENDERERS = { { "native" }, { "codediff" } }

---Open the case's reviews with the renderer `name`. A codediff case is skipped when the child
---cannot load codediff.nvim, and fails then when $DUET_TEST_CODEDIFF says it is there.
---@param name string
local function use(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
end

-- Criterion 1 ------------------------------------------------------------------

T["open"] = MiniTest.new_set()

T["open"]["a new tab: the file panel, then the old and new versions of the first file in diff mode"] = function()
  local tabs = child.lua("return #vim.api.nvim_list_tabpages()")
  eq(child.lua("return _G.open(...)", { RANGE }), "add.txt")
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), tabs + 1)
  local old, new = short("HEAD~1"), short("HEAD")
  eq(child.lua("return _G.wins()"), {
    { name = "duet://review/files", filetype = "duet_review_files", diff = false, modifiable = false },
    { name = ("duet://review/%s/add.txt"):format(old), filetype = "text", diff = true, modifiable = false },
    { name = ("duet://review/%s/add.txt"):format(new), filetype = "text", diff = true, modifiable = false },
  })
  -- The focus is on the panel; it is a quarter of the editor wide (20 to 40 columns) and keeps
  -- its width.
  local columns = child.o.columns
  eq(
    child.lua([[
    local win = _G.v:panel_window()
    return { vim.api.nvim_get_current_win() == win, vim.api.nvim_win_get_width(win), vim.wo[win].winfixwidth }
  ]]),
    { true, math.max(20, math.min(40, math.floor(columns / 4))), true }
  )
  child.lua([[_G.wait(function() return not _G.panel_lines()[1]:find("loading") end)]])
  eq(child.lua("return _G.panel_lines()"), {
    "HEAD~1..HEAD (1 commit)",
    "? help",
    ">  A +1 -0 add.txt",
    "   D +0 -1 del.txt",
    "   M +2 -1 mod.lua",
    "   R +1 -1 ren_old.txt → ren_new.txt",
  })
end

T["open"]["the filetype comes from the path, and the scratch buffers are read-only"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  local got = child.lua([[
    local out = {}
    for _, side in ipairs({ "old", "new" }) do
      local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows()[side])
      out[side] = {
        filetype = vim.bo[buf].filetype,
        readonly = vim.bo[buf].readonly,
        modifiable = vim.bo[buf].modifiable,
        buftype = vim.bo[buf].buftype,
        bufhidden = vim.bo[buf].bufhidden,
        lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      }
    end
    return out
  ]])
  local function want(lines)
    return {
      filetype = "lua",
      readonly = true,
      modifiable = false,
      buftype = "nofile",
      bufhidden = "wipe",
      lines = lines,
    }
  end
  eq(got, {
    old = want({ "a", "b", "c", "d", "e", "g" }),
    new = want({ "a", "B", "c", "d", "e", "f", "g" }),
  })
end

T["open"]["a renamed file: the old side is named by its old path"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(4)")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
  eq(
    vim.tbl_map(function(w)
      return w.name
    end, child.lua("return _G.wins()")),
    {
      "duet://review/files",
      ("duet://review/%s/ren_old.txt"):format(short("HEAD~1")),
      ("duet://review/%s/ren_new.txt"):format(short("HEAD")),
    }
  )
end

T["open"]["no changes: the panel says so"] = function()
  child.lua("vim.fn.writefile({ 'x', 'y', 'z' }, 'work.lua')")
  child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb) source.resolve({}, cb) end))
    _G.v = assert(_G.ui.open(src))
    _G.wait(function() return _G.panel_lines()[3] == "no changes" end)
  ]])
  eq(child.lua("return _G.panel_lines()"), { "uncommitted changes", "? help", "no changes" })
end

T["open"]["the annotation count of each file comes from the review's store"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    _G.v.store:add({ file = "mod.lua", side = "+", start_line = 2, text = "why B?" })
    _G.v.store:add({ file = "mod.lua", file_level = true, text = "ok" })
    _G.v:render()
  ]])
  eq(child.lua("return _G.panel_lines()[5]"), "   M +2 -1 mod.lua  [2]")
end

T["navigation"] = MiniTest.new_set()

T["navigation"]["<Tab> and <S-Tab> move through the files, wrapping around"] = function()
  child.lua("_G.open(...)", { RANGE })
  local seen = {}
  for _ = 1, 4 do
    child.type_keys("<Tab>")
    seen[#seen + 1] = child.lua("return _G.shown(_G.v.files[_G.v.index].path)")
  end
  eq(seen, { "del.txt", "mod.lua", "ren_new.txt", "add.txt" })
  child.type_keys("<S-Tab>")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
  -- The panel marks the current file and keeps its cursor on it.
  eq(child.lua("return { _G.panel_lines()[6], vim.api.nvim_win_get_cursor(_G.v:panel_window())[1] }"), {
    ">  R +1 -1 ren_old.txt → ren_new.txt",
    6,
  })
end

T["navigation"]["<Tab> works in the diff windows too"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().old)")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
end

T["navigation"]["<CR> in the panel opens the file under the cursor and focuses its diff"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  child.type_keys("<CR>")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.v.renderer:windows().new"), true)
end

T["navigation"]["a file asked for while another is read wins"] = function()
  child.lua("_G.open(...)", { RANGE })
  -- Both reads are started on this turn; the first one's result comes back too late.
  child.lua("_G.v:open_file(2); _G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  child.lua("h.settle(100)")
  eq(child.lua("return { _G.v.shown, _G.v.index }"), { "mod.lua", 3 })
end

T["navigation"]["f hides and shows the file panel"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.type_keys("f")
  eq(child.lua("return { _G.v:panel_window(), #vim.api.nvim_tabpage_list_wins(0) }"), { vim.NIL, 2 })
  eq(child.lua("return vim.api.nvim_get_current_win() == _G.v.renderer:windows().new"), true)
  child.type_keys("f")
  eq(child.lua("return { _G.v:panel_window() ~= nil, #vim.api.nvim_tabpage_list_wins(0) }"), { true, 3 })
  eq(child.lua("return vim.fn.winlayout()[2][1][2] == _G.v:panel_window()"), true)
end

T["navigation"]["? lists the keys"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.type_keys("?")
  local msg = child.lua("return _G.notes[#_G.notes].msg")
  for _, key in ipairs({ "<Tab>", "<S-Tab>", "]c", "<CR>", "f", "r", "F", "R", "q" }) do
    eq({ key, msg:find(" " .. key .. " ", 1, true) ~= nil }, { key, true })
  end
end

-- cursor_location: table-driven over added, removed, changed and context lines -----------

-- mod.lua: old a b c d e g, new a B c d e f g (HEAD~1 HEAD, both sides scratch buffers).
-- work.lua: old x y z, new x Y z w (the worktree: the new side is the file's own buffer).
T["cursor_location"] = MiniTest.new_set()

-- Each renderer, then each line: the codediff renderer shows work.lua's new side as a copy, at
-- the same places.
T["cursor_location"]["lines"] = MiniTest.new_set({ parametrize = RENDERERS })

T["cursor_location"]["lines"]["of"] = MiniTest.new_set({
  parametrize = {
    { "scratch: new, context", "mod.lua", "new", 1, { side = " ", line = 1 } },
    { "scratch: new, changed", "mod.lua", "new", 2, { side = "+", line = 2 } },
    { "scratch: new, added", "mod.lua", "new", 6, { side = "+", line = 6 } },
    { "scratch: new, context after the added line", "mod.lua", "new", 7, { side = " ", line = 7 } },
    { "scratch: old, changed", "mod.lua", "old", 2, { side = "-", line = 2 } },
    { "scratch: old, context", "mod.lua", "old", 3, { side = " ", line = 3 } },
    { "scratch: old, context in new numbering", "mod.lua", "old", 6, { side = " ", line = 7 } },
    { "scratch: removed file, old", "del.txt", "old", 1, { side = "-", line = 1 } },
    { "scratch: added file, new", "add.txt", "new", 1, { side = "+", line = 1 } },
    { "scratch: added file, old: no line", "add.txt", "old", 1, vim.NIL },
    { "scratch: removed file, new: no line", "del.txt", "new", 1, vim.NIL },
    { "real buffer: new, changed", "work.lua", "new", 2, { side = "+", line = 2 } },
    { "real buffer: new, added", "work.lua", "new", 4, { side = "+", line = 4 } },
    { "real buffer: new, context", "work.lua", "new", 3, { side = " ", line = 3 } },
    { "real buffer: old, removed", "work.lua", "old", 2, { side = "-", line = 2 } },
    { "real buffer: old, context", "work.lua", "old", 1, { side = " ", line = 1 } },
  },
})

T["cursor_location"]["lines"]["of"]["%s"] = function(renderer, _, path, window, line, want)
  use(renderer)
  local spec = path == "work.lua" and {} or RANGE
  child.lua("_G.open(...)", { spec })
  child.lua(
    [[
    local path = ...
    for i, file in ipairs(_G.v.files) do
      if file.path == path then
        _G.v:open_file(i)
      end
    end
  ]],
    { path }
  )
  eq(child.lua("return _G.shown(...)", { path }), path)
  eq(child.lua("return _G.location(...)", { window, line }), want)
end

T["cursor_location"]["nil in the file panel"] = function()
  child.lua("_G.open(...)", { RANGE })
  eq(child.lua("return _G.v:cursor_location()"), vim.NIL)
end

T["cursor_location"]["follows edits of the file's own buffer"] = function()
  child.lua("_G.open({})")
  -- A line inserted at the top: the changed line Y is line 3 now.
  child.lua("vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(_G.v.renderer:windows().new), 0, 0, false, { 'top' })")
  eq(child.lua("return _G.location('new', 3)"), { side = "+", line = 3 })
  eq(child.lua("return _G.location('new', 2)"), { side = " ", line = 2 })
  eq(child.lua("return _G.location('old', 3)"), { side = " ", line = 4 })
end

T["goto"] = MiniTest.new_set({ parametrize = RENDERERS })

T["goto"]["side"] = MiniTest.new_set({
  parametrize = {
    { "- goes to the old window", "-", 2, "old", 2 },
    { "+ goes to the new window", "+", 6, "new", 6 },
    { "context goes to the new window", " ", 7, "new", 7 },
    { "a line past the end is clamped", "+", 99, "new", 7 },
  },
})

T["goto"]["side"]["%s"] = function(renderer, _, side, line, window, want_line)
  use(renderer)
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua(
      [[
      local side, line = ...
      local r = _G.v.renderer
      assert(r["goto"](r, side, line))
      local wins = r:windows()
      local cur = vim.api.nvim_get_current_win()
      return { cur == wins.old and "old" or cur == wins.new and "new" or "?", vim.api.nvim_win_get_cursor(cur)[1] }
    ]],
      { side, line }
    ),
    { window, want_line }
  )
end

-- Each case opens a file, moves both diff windows' cursors to its last line, and shows it again
-- with `R` (mod.lua: the first change is b → B, line 2 on both sides; work.lua: y → Y).
T["first change"] = MiniTest.new_set({ parametrize = RENDERERS })

T["first change"]["of"] = MiniTest.new_set({
  parametrize = {
    { "a scratch file", RANGE, 3, "mod.lua" },
    { "the file's own buffer on the new side", {}, 1, "work.lua" },
  },
})

T["first change"]["of"]["%s: both cursors go to it on open, and again after R"] = function(
  renderer,
  _,
  spec,
  index,
  path
)
  use(renderer)
  child.lua("_G.open(...)", { spec })
  child.lua("_G.v:open_file(...)", { index })
  child.lua("_G.shown(...)", { path })
  local cursors = [[
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  eq(child.lua(cursors), { 2, 2 })
  child.lua([[
    local wins = _G.v.renderer:windows()
    for _, win in ipairs({ wins.old, wins.new }) do
      vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)), 0 })
    end
    _G.before = vim.api.nvim_win_get_buf(wins.old)
  ]])
  child.type_keys("R")
  child.lua([[
    _G.wait(function()
      return vim.api.nvim_win_get_buf(_G.v.renderer:windows().old) ~= _G.before and _G.v.shown ~= nil
    end)
  ]])
  eq(child.lua(cursors), { 2, 2 })
end

T["first change"]["of an added and a deleted file: both cursors on line 1"] = function(renderer)
  use(renderer)
  local repo = h.git_repo({
    { files = { ["gone.txt"] = "1\n2\n3\n" }, message = "initial" },
    { files = { ["gone.txt"] = false, ["new.txt"] = "x\ny\nz\n" }, message = "change" },
  })
  child.lua("vim.cmd.cd(...)", { repo })
  child.lua("_G.open(...)", { RANGE })
  eq(child.lua("return vim.tbl_map(function(f) return f.status .. ' ' .. f.path end, _G.v.files)"), {
    "D gone.txt",
    "A new.txt",
  })
  local cursors = [[
    _G.v:open_file(...)
    _G.shown(({ "gone.txt", "new.txt" })[...])
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  local got = { child.lua(cursors, { 1 }), child.lua(cursors, { 2 }) }
  vim.fn.delete(repo, "rf")
  eq(got, { { 1, 1 }, { 1, 1 } })
end

-- location_at and hunk_end: any row of either window, the cursor and the focus left alone.
T["location_at"] = MiniTest.new_set({ parametrize = RENDERERS })

T["location_at"]["a row of either window, without moving the cursor"] = function(renderer)
  use(renderer)
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      local function state()
        return {
          vim.api.nvim_get_current_win(),
          vim.api.nvim_win_get_cursor(wins.old),
          vim.api.nvim_win_get_cursor(wins.new),
          vim.api.nvim_win_call(wins.new, vim.fn.winsaveview),
        }
      end
      local before = state()
      local got = {
        r:location_at(wins.old, 2),
        r:location_at(wins.old, 6),
        r:location_at(wins.new, 1),
        r:location_at(wins.new, 6),
        r:location_at(wins.new, 99) or "none",
        r:location_at(_G.v:panel_window(), 2) or "none",
      }
      got[#got + 1] = vim.deep_equal(before, state())
      return got
    ]]),
    {
      { side = "-", line = 2 },
      { side = " ", line = 7 },
      { side = " ", line = 1 },
      { side = "+", line = 6 },
      "none",
      "none",
      true,
    }
  )
end

T["location_at"]["an added file's old side has no lines"] = function(renderer)
  use(renderer)
  child.lua("_G.open(...)", { RANGE })
  eq(child.lua("return _G.shown('add.txt')"), "add.txt")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      return { r:location_at(wins.old, 1) or "none", r:location_at(wins.new, 1) }
    ]]),
    { "none", { side = "+", line = 1 } }
  )
end

T["location_at"]["hunk_end gives the last line of a change, in the side's numbering"] = function(renderer)
  use(renderer)
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      return { r:hunk_end("+", 2), r:hunk_end("-", 2), r:hunk_end("+", 6), r:hunk_end("+", 3) or "none" }
    ]]),
    { 2, 2, 6, "none" }
  )
end

-- work.lua is unchanged between HEAD~1 and HEAD: a context file (#342), listed last.
T["location_at"]["a context file: one read-only pane, every line +; the next file of the diff has two"] = function(
  renderer
)
  use(renderer)
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD", context = { "work.lua" } } })
  child.lua("_G.v:open_file(5)")
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local state = [[
    local r = _G.v.renderer
    local wins = r:windows()
    local got = { old = wins.old ~= nil, count = #vim.api.nvim_tabpage_list_wins(0), tab = _G.wins() }
    if wins.old then
      return got
    end
    got.at = { r:location_at(wins.new, 2), r:location_at(wins.new, 4) or "none", r:hunk_end("+", 2) or "none" }
    assert(r["goto"](r, "-", 3))
    got.cursor = { vim.api.nvim_get_current_win() == wins.new, r:cursor_location() }
    return got
  ]]
  local got = child.lua(state)
  eq({ got.old, got.count, got.tab[2] }, {
    false,
    2,
    { name = ("duet://review/%s/work.lua"):format(short("HEAD")), filetype = "lua", diff = false, modifiable = false },
  })
  eq(got.at, { { side = "+", line = 2 }, "none", "none" })
  eq(got.cursor, { true, { side = "+", line = 3 } })
  -- An open of a file of the diff that fails leaves the context file alone in its pane.
  eq(
    child.lua([[
      local r = _G.v.renderer
      r.show = function()
        error("boom")
      end
      local ok = r:open({ path = "mod.lua", status = "M", added = 1, removed = 1 }, { "a" }, { "b" }, {
        old_label = "old",
        new_label = "new",
      })
      r.show = nil
      return { ok or false, r:windows().old ~= nil, #vim.api.nvim_tabpage_list_wins(0) }
    ]]),
    { false, false, 2 }
  )
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  got = child.lua(state)
  eq({ got.old, got.count, got.tab[2].name, got.tab[3].name }, {
    true,
    3,
    ("duet://review/%s/mod.lua"):format(short("HEAD~1")),
    ("duet://review/%s/mod.lua"):format(short("HEAD")),
  })
end

T["renderer capabilities"] = MiniTest.new_set()

T["renderer capabilities"]["real_buffer = false: the new side is read from the source, no real_path"] = function()
  child.lua([[
    _G.ctxs = {}
    local native = require("duet.review.render.native")
    _G.factory = function(opts)
      local r = native.new(opts)
      r.capabilities = { real_buffer = false }
      local open = r.open
      function r:open(file, old, new, ctx)
        _G.ctxs[#_G.ctxs + 1] = ctx.real_path or "none"
        return open(self, file, old, new, ctx)
      end
      return r
    end
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb) source.resolve({}, cb) end))
    _G.v = assert(_G.ui.open(src, { spec = {}, renderer = _G.factory }))
  ]])
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local new = child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
    return {
      name = vim.api.nvim_buf_get_name(buf),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      buftype = vim.bo[buf].buftype,
    }
  ]])
  eq(new, { name = "duet://review/worktree/work.lua", lines = { "x", "Y", "z", "w" }, buftype = "nofile" })
  eq(child.lua("return _G.ctxs"), { "none" })
end

T["renderer capabilities"]["codediff: its highlights are defined again after :colorscheme, until the review closes"] = function()
  use("codediff")
  -- As without its plugin/ script, which defines them again on :colorscheme.
  child.lua("vim.api.nvim_clear_autocmds({ event = 'ColorScheme' })")
  child.lua("_G.open(...)", { RANGE })
  local defined = "return next(vim.api.nvim_get_hl(0, { name = 'CodeDiffLineInsert' })) ~= nil"
  eq(child.lua(defined), true)
  child.cmd("colorscheme default")
  eq(child.lua(defined), true)
  local ours = [[
    return #vim.tbl_filter(function(au)
      return (au.group_name or ""):find("^duet%.review%.codediff") ~= nil
    end, vim.api.nvim_get_autocmds({ event = "ColorScheme" }))
  ]]
  eq(child.lua(ours), 1)
  child.lua("_G.v:close()")
  eq(child.lua(ours), 0)
end

T["renderer capabilities"]["codediff: the worktree's new side is a read-only copy"] = function()
  use("codediff")
  child.lua("_G.open({})")
  local new = child.lua([[
    local wins = _G.v.renderer:windows()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    return {
      name = vim.api.nvim_buf_get_name(buf),
      modifiable = vim.bo[buf].modifiable,
      diff = vim.wo[wins.new].diff,
      scrollbind = { vim.wo[wins.old].scrollbind, vim.wo[wins.new].scrollbind },
    }
  ]])
  eq(new, { name = "duet://review/worktree/work.lua", modifiable = false, diff = false, scrollbind = { true, true } })
end

T["renderer capabilities"]["codediff: 'wrap' and 'scrollbind' are set for its windows only, and put back"] = function()
  use("codediff")
  child.o.wrap = true
  child.lua("_G.open(...)", { RANGE })
  -- The next file shown from a diff window: options of the current window set as :set would
  -- set the global ones too.
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local wins = _G.v.renderer:windows()
      local shown = { vim.wo[wins.new].wrap, vim.wo[wins.new].scrollbind }
      -- The global values, which other windows take, stay.
      local global = { vim.go.wrap, vim.go.scrollbind }
      _G.v.renderer:unshow(wins.new)
      return { shown, global, { vim.wo[wins.new].wrap, vim.wo[wins.new].scrollbind } }
    ]]),
    { { false, true }, { true, false }, { true, false } }
  )
end

T["renderer capabilities"]["codediff: after a failed open, the windows scroll together from their baseline"] = function()
  use("codediff")
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      -- Out of step, as a failed open() can leave them: the old window scrolled on its own.
      for _, win in ipairs({ wins.old, wins.new }) do
        vim.api.nvim_set_option_value("scrollbind", false, { scope = "local", win = win })
      end
      vim.api.nvim_win_call(wins.old, function()
        vim.api.nvim_win_set_cursor(0, { 4, 0 })
        vim.cmd("normal! zt")
      end)
      r:reshow()
      local function top(win)
        return vim.fn.getwininfo(win)[1].topline
      end
      return {
        { top(wins.old), top(wins.new) },
        vim.api.nvim_win_get_cursor(wins.old)[1],
        { vim.wo[wins.old].scrollbind, vim.wo[wins.new].scrollbind },
      }
    ]]),
    { { 1, 1 }, 4, { true, true } }
  )
end

T["renderer capabilities"]["codediff: an added or a deleted file has no filler lines on its empty side"] = function()
  use("codediff")
  child.lua("_G.open(...)", { RANGE })
  local function fillers()
    return child.lua([[
      local out = {}
      for side, win in pairs(_G.v.renderer:windows()) do
        local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), -1, 0, -1, { details = true })
        out[side] = #vim.tbl_filter(function(mark)
          return mark[4].virt_lines ~= nil
        end, marks)
      end
      return out
    ]])
  end
  eq(fillers(), { old = 0, new = 0 })
  child.lua("_G.v:open_file(2)")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  eq(fillers(), { old = 0, new = 0 })
end

T["renderer capabilities"]["codediff: no hunks once the new side's buffer is gone"] = function()
  use("codediff")
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local r = _G.v.renderer
      local before = #r:hunks()
      vim.api.nvim_buf_delete(r.new_buf, { force = true })
      return { before, r:hunks() }
    ]]),
    { 2, {} }
  )
end

T["renderer capabilities"]["codediff: ]c and [c go to the next and previous change of the window's side"] = function()
  use("codediff")
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(
    child.lua([[
      local wins = _G.v.renderer:windows()
      local rows = {}
      for _, step in ipairs({ { wins.new, 1, "]c" }, { wins.new, nil, "]c" }, { wins.new, nil, "]c" },
        { wins.new, nil, "[c" }, { wins.old, 1, "2]c" } }) do
        vim.api.nvim_set_current_win(step[1])
        if step[2] then
          vim.api.nvim_win_set_cursor(step[1], { step[2], 0 })
        end
        vim.cmd("normal " .. step[3])
        rows[#rows + 1] = vim.api.nvim_win_get_cursor(step[1])[1]
      end
      return rows
    ]]),
    -- New: B (2), f (6), no more; back to 2. Old: b (2), then the line f goes after (5) is no
    -- change of the old side's, but where it is shown: 6, the line after.
    { 2, 6, 6, 2, 6 }
  )
end

T["reviewed"] = MiniTest.new_set()

T["reviewed"]["r marks the file reviewed and goes to the next one; again unmarks it"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.type_keys("r")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  eq(child.lua("return _G.panel_lines()[3]"), " ✓ A +1 -0 add.txt")
  eq(child.lua("return _G.v.reviewed"), { ["add.txt"] = true })
  -- In the panel, r acts on the file under the cursor.
  child.lua("vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  child.type_keys("r")
  eq(child.lua("return { _G.v.reviewed, _G.v.shown }"), { {}, "del.txt" })
  eq(child.lua("return _G.panel_lines()[3]"), "   A +1 -0 add.txt")
end

T["reviewed"]["F lists only the files not reviewed, and <Tab> skips the reviewed ones"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.type_keys("r") -- add.txt reviewed, on to del.txt
  child.lua("_G.shown('del.txt')")
  child.type_keys("r") -- del.txt reviewed, on to mod.lua
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  child.type_keys("F")
  eq(child.lua("return _G.panel_lines()"), {
    "HEAD~1..HEAD (1 commit)",
    "? help  [unreviewed]",
    ">  M +2 -1 mod.lua",
    "   R +1 -1 ren_old.txt → ren_new.txt",
  })
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  child.type_keys("F")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('add.txt')"), "add.txt")
end

T["reviewed"]["with the filter on and every file reviewed, <Tab> says so"] = function()
  child.lua("_G.open({})")
  child.type_keys("F", "r")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.notes[#_G.notes].msg"), "[duet] review: every file is reviewed")
end

T["reload"] = MiniTest.new_set()

T["reload"]["R lists the changes again, keeps the reviewed marks and the current file"] = function()
  child.lua("_G.open({ untracked = true })")
  eq(child.lua("return vim.tbl_map(function(f) return f.path end, _G.v.files)"), { "work.lua" })
  child.lua("vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  child.type_keys("r")
  h.write_file(root, "a_new.txt", "fresh\n")
  child.type_keys("R")
  child.lua("_G.wait(function() return #_G.v.files == 2 end)")
  eq(child.lua("return vim.tbl_map(function(f) return f.path end, _G.v.files)"), { "a_new.txt", "work.lua" })
  eq(child.lua("return { _G.v.reviewed, _G.v.files[_G.v.index].path }"), { { ["work.lua"] = true }, "work.lua" })
  eq(child.lua("return _G.panel_lines()"), {
    "uncommitted changes",
    "? help",
    "   A +1 -0 a_new.txt",
    ">✓ M +2 -1 work.lua",
  })
end

T["worktree buffer"] = MiniTest.new_set()

T["worktree buffer"]["on (default): the new side is the file's own buffer, editable, with <Tab> mapped"] = function()
  child.lua("_G.open({})")
  local got = child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
    local function mapped()
      return vim.fn.maparg("<Tab>", "n", false, true).buffer == 1
    end
    return {
      name = vim.api.nvim_buf_get_name(buf),
      modifiable = vim.bo[buf].modifiable,
      buftype = vim.bo[buf].buftype,
      listed = vim.bo[buf].buflisted,
      tab = vim.api.nvim_buf_call(buf, mapped),
    }
  ]])
  eq(got, { name = root .. "/work.lua", modifiable = true, buftype = "", listed = true, tab = true })
end

T["worktree buffer"]["off: the new side is a scratch buffer"] = function()
  child.lua("require('duet').setup({ review = { worktree_buffer = false } })")
  child.lua("_G.open({})")
  eq(child.lua("return _G.wins()[3]"), {
    name = "duet://review/worktree/work.lua",
    filetype = "lua",
    diff = true,
    modifiable = false,
  })
end

T["worktree buffer"]["<Tab> on the file's buffer outside the review's tab is the usual <Tab>"] = function()
  child.lua("_G.open({})")
  child.lua("vim.cmd('tabprevious'); vim.cmd.edit('work.lua')")
  child.type_keys("<Tab>")
  child.lua("h.settle(50)")
  eq(child.lua("return { _G.v.index, _G.v.shown }"), { 1, "work.lua" })
  eq(child.lua("return #_G.notes"), 0)
end

T["close"] = MiniTest.new_set()

T["close"]["q closes the tab, wipes the review's buffers and keeps the file's own buffer"] = function()
  child.lua("_G.open({})")
  child.type_keys("q")
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 1)
  eq(child.lua("return _G.ui.current()"), vim.NIL)
  local names = child.lua("return _G.names()")
  eq(
    vim.tbl_filter(function(name)
      return vim.startswith(name, "duet://")
    end, names),
    {}
  )
  eq(vim.tbl_contains(names, "work.lua"), true)
  -- Its keys are gone from the file's buffer.
  eq(child.lua("vim.cmd.edit('work.lua'); return vim.fn.maparg('<Tab>', 'n', false, true).buffer"), vim.NIL)
end

T["close"]["the last tab: an empty buffer is left"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.cmd('tabonly')")
  child.type_keys("q")
  eq(
    child.lua(
      "return { #vim.api.nvim_list_tabpages(), #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_buf_get_name(0) }"
    ),
    { 1, 1, "" }
  )
  eq(
    vim.tbl_filter(function(name)
      return vim.startswith(name, "duet://")
    end, child.lua("return _G.names()")),
    {}
  )
end

T["close"]["closing the tab another way lets go of the review"] = function()
  child.lua("_G.open({})")
  child.lua("vim.cmd('tabclose')")
  eq(child.lua("return { _G.ui.current(), _G.v.closed }"), { vim.NIL, true })
  eq(
    vim.tbl_filter(function(name)
      return vim.startswith(name, "duet://")
    end, child.lua("return _G.names()")),
    {}
  )
end

T["close"]["a second review of the same diff gets its own buffer names"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.first = _G.v; _G.open(...)", { RANGE })
  eq(child.lua("return _G.wins()[1].name"), "duet://review/files (2)")
  eq(child.lua("return _G.wins()[2].name"), ("duet://review/%s/add.txt (2)"):format(short("HEAD~1")))
  child.type_keys("q")
  eq(child.lua("return { #vim.api.nvim_list_tabpages(), _G.ui.current() == _G.first }"), { 2, true })
end

-- Review round 1 regressions ---------------------------------------------------

-- In the child: mod.lua changed in the worktree too, so `{}` lists mod.lua and work.lua, both
-- shown as the file's own buffer.
local TWO_REAL = [[
  vim.fn.writefile({ "a", "B", "c", "d", "e", "f", "g", "h" }, "mod.lua")
]]

T["regressions"] = MiniTest.new_set()

T["regressions"]["a diff window gets no file: duet.open opens a file elsewhere"] = function()
  child.lua("_G.open({})")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    local code = require("duet.util").is_code_window(wins.new)
    local win = assert(require("duet.open").open({ path = _G.root .. "/mod.lua" }))
    return {
      code = code,
      other = win ~= wins.new and win ~= wins.old,
      new = vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(wins.new))),
    }
  ]])
  eq(got, { code = true, other = true, new = "work.lua" })
end

T["regressions"]["the file's own buffer of a review is the editor's context"] = function()
  child.lua("_G.open({})")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    local ctx = require("duet.context")
    local state = ctx.editor({ range = 2, line1 = 1, line2 = 2 })
    return {
      current = state.win == wins.new,
      range = state.range and { state.range.start_line, state.range.end_line } or vim.NIL,
    }
  ]])
  eq(got, { current = true, range = { 1, 2 } })
end

T["regressions"]["two reviews of the file's own buffer: <Tab> moves each in its tab, and after one closes"] = function()
  child.lua(TWO_REAL)
  child.lua("_G.open({}); _G.first = _G.v; _G.open({})")
  local function tab_in(view)
    child.lua(
      "local name = ...; vim.api.nvim_set_current_tabpage(_G[name].tab); "
        .. "vim.api.nvim_set_current_win(_G[name].renderer:windows().new)",
      { view }
    )
  end
  tab_in("first")
  child.type_keys("<Tab>")
  child.lua("_G.wait(function() return _G.first.shown == 'work.lua' end)")
  eq(child.lua("return { _G.first.shown, _G.v.shown }"), { "work.lua", "mod.lua" })
  -- The second review closes; its first file was mod.lua, which the first review shows now.
  tab_in("first")
  child.type_keys("<S-Tab>")
  child.lua("_G.wait(function() return _G.first.shown == 'mod.lua' end)")
  -- q is mapped in the panel and the scratch buffers, not on the file's own buffer.
  child.lua("vim.api.nvim_set_current_tabpage(_G.v.tab); vim.api.nvim_set_current_win(_G.v:panel_window())")
  child.type_keys("q")
  tab_in("first")
  child.type_keys("<Tab>")
  child.lua("_G.wait(function() return _G.first.shown == 'work.lua' end)")
  eq(child.lua("return _G.first.shown"), "work.lua")
end

T["regressions"]["the buffer's own <Tab> runs outside the review and is put back when it closes"] = function()
  child.lua([[
    vim.cmd.edit("work.lua")
    vim.keymap.set("n", "<Tab>", function() _G.mine = (_G.mine or 0) + 1 end, { buffer = 0 })
    _G.open({})
    vim.cmd("tabprevious")
  ]])
  child.type_keys("<Tab>")
  eq(child.lua("return _G.mine"), 1)
  child.lua("vim.cmd('tabnext')")
  child.type_keys("q")
  child.lua("vim.cmd.edit('work.lua')")
  child.type_keys("<Tab>")
  eq(child.lua("return { _G.mine, vim.fn.maparg('<Tab>', 'n', false, true).desc == nil }"), { 2, true })
end

T["regressions"]["outside the review, <Tab> and <S-Tab> run the global mappings"] = function()
  child.lua([[
    vim.keymap.set("n", "<Tab>", function() _G.global_tab = vim.v.count1 end)
    vim.cmd("nnoremap <S-Tab> <Cmd>let g:stab = 1<CR>")
    _G.open({})
    vim.cmd("tabprevious")
    vim.cmd.edit("work.lua")
  ]])
  child.type_keys("<Tab>", "<S-Tab>")
  eq(child.lua("return { _G.global_tab, vim.g.stab, _G.v.shown }"), { 1, 1, "work.lua" })
end

T["regressions"]["with 'nohidden', leaving a modified file's buffer fails cleanly"] = function()
  child.lua(TWO_REAL)
  child.lua("_G.open({})")
  child.lua([[
    vim.o.hidden = false
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "edited" })
  ]])
  child.type_keys("<Tab>")
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local duet = vim.tbl_filter(function(name) return vim.startswith(name, "duet://") end, _G.names())
    return {
      err = _G.notes[#_G.notes].msg:find("E37", 1, true) ~= nil,
      shown = _G.v.shown,
      index = _G.v.index,
      new = vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(wins.new))),
      diff = { vim.wo[wins.old].diff, vim.wo[wins.new].diff },
      duet = #duet,
      panel = _G.panel_lines()[3],
    }
  ]])
  eq(got, {
    err = true,
    shown = "mod.lua",
    index = 1,
    new = "mod.lua",
    diff = { true, true },
    duet = 2,
    panel = ">  M +1 -0 mod.lua",
  })
end

T["regressions"]["a diff window closed with :q comes back: f and <Tab> work"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().old); vim.cmd('quit')")
  child.type_keys("f")
  child.type_keys("f")
  eq(child.lua("return #_G.notes"), 0)
  child.lua("_G.wait(function() return #vim.api.nvim_tabpage_list_wins(0) == 3 end)")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  eq(
    child.lua([[
      local wins = _G.v.renderer:windows()
      return { #vim.api.nvim_tabpage_list_wins(0), vim.wo[wins.old].diff, vim.wo[wins.new].diff }
    ]]),
    { 3, true, true }
  )
  -- The new window too, from a <Tab> in the old one.
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new); vim.cmd('quit')")
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().old)")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  eq(child.lua("return #vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["regressions"]["q in the last tab with the panel hidden leaves an empty file buffer"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.cmd('tabonly')")
  child.type_keys("f", "q")
  eq(
    child.lua("return { #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_buf_get_name(0), vim.bo.buftype }"),
    { 1, "", "" }
  )
end

T["regressions"]["R twice: the later reload wins"] = function()
  child.lua("_G.open(...)", { RANGE })
  local got = child.lua([[
    local source = require("duet.review.source")
    local untracked = assert(source.wait(function(cb) source.resolve({ untracked = true }, cb) end))
    local range = assert(source.wait(function(cb) source.resolve({ base = "HEAD~1", against = "HEAD" }, cb) end))
    local resolve, pending = source.resolve, {}
    source.resolve = function(_, cb) pending[#pending + 1] = cb end
    _G.v:reload()
    _G.v:reload()
    source.resolve = resolve
    pending[2](untracked)
    pending[1](range)
    return _G.v.source == untracked
  ]])
  eq(got, true)
end

T["regressions"]["the file's own buffer of one blank line is a line added to an empty file"] = function()
  h.write_file(root, "blank.txt", "")
  h.git(root, "add", "blank.txt")
  h.git(root, "commit", "-q", "-m", "blank")
  h.write_file(root, "blank.txt", "\n")
  child.lua("_G.open({})")
  child.lua("for i, f in ipairs(_G.v.files) do if f.path == 'blank.txt' then _G.v:open_file(i) end end")
  eq(child.lua("return _G.shown('blank.txt')"), "blank.txt")
  eq(child.lua("return _G.location('new', 1)"), { side = "+", line = 1 })
end

-- Review round 2 ---------------------------------------------------------------

T["regressions"]["a CRLF file's own buffer: only the changed line differs, without ^M"] = function()
  h.write_file(root, "crlf.txt", "one\r\ntwo\r\nthree\r\n")
  h.commit(root, "crlf")
  h.write_file(root, "crlf.txt", "one\r\nTWO\r\nthree\r\n")
  child.lua("_G.open({})")
  child.lua("for i, f in ipairs(_G.v.files) do if f.path == 'crlf.txt' then _G.v:open_file(i) end end")
  eq(child.lua("return _G.shown('crlf.txt')"), "crlf.txt")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    return {
      ff = vim.bo[vim.api.nvim_win_get_buf(wins.new)].fileformat,
      old = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(wins.old), 0, -1, false),
      at = { _G.location("new", 1), _G.location("new", 2), _G.location("old", 3) },
    }
  ]])
  eq(got, {
    ff = "dos",
    old = { "one", "two", "three" },
    at = { { side = " ", line = 1 }, { side = "+", line = 2 }, { side = " ", line = 3 } },
  })
end

T["regressions"]["a file that cannot be read: the panel marks the file still shown"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    _G.v.source.old_lines = function(_, _, cb) cb(nil, "boom") end
    _G.v:open_file(3)
  ]])
  eq(child.lua("return { _G.v.shown, _G.v.index, _G.panel_lines()[3]:sub(1, 1), _G.panel_lines()[5]:sub(1, 1) }"), {
    "add.txt",
    1,
    ">",
    " ",
  })
  eq(child.lua("return _G.notes[#_G.notes].msg"), "[duet] review: mod.lua: boom")
end

T["regressions"]["with 'nohidden', q in the last tab on a modified file's buffer keeps the review"] = function()
  child.lua("_G.open({})")
  child.lua([[
    vim.cmd("tabonly")
    vim.o.hidden = false
    vim.api.nvim_set_current_win(_G.v.renderer:windows().new)
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "edited" })
    -- q is the review's key in the panel and the scratch buffers, not in the file's own one.
    vim.api.nvim_set_current_win(_G.v:panel_window())
  ]])
  child.type_keys("q")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    return {
      err = _G.notes[#_G.notes].msg:find("E37", 1, true) ~= nil,
      current = _G.ui.current() == _G.v,
      panel = _G.v:panel_window() ~= nil,
      new = vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(wins.new))),
      diff = { vim.wo[wins.old].diff, vim.wo[wins.new].diff },
      location = _G.location("new", 3),
    }
  ]])
  eq(got, {
    err = true,
    current = true,
    panel = true,
    new = "work.lua",
    diff = { true, true },
    location = { side = "+", line = 3 },
  })
end

T["regressions"]["R finding no changes leaves the diff"] = function()
  child.lua("_G.open({})")
  h.write_file(root, "work.lua", "x\ny\nz\n")
  child.type_keys("R")
  child.lua("_G.wait(function() return _G.panel_lines()[3] == 'no changes' end)")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    return {
      panel = _G.panel_lines()[3],
      location = _G.v:cursor_location() or "none",
      names = { vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(wins.old)), vim.api.nvim_buf_get_name(0) },
      diff = { vim.wo[wins.old].diff, vim.wo[wins.new].diff },
    }
  ]])
  eq(got, { panel = "no changes", location = "none", names = { "", "" }, diff = { false, false } })
end

T["regressions"]["a file read before R is named by its own source"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    local source = require("duet.review.source")
    local range = _G.v.source
    local class = getmetatable(range).__index
    local pending = {}
    for _, fn in ipairs({ "old_lines", "new_lines" }) do
      range[fn] = function(self, file, cb)
        pending[#pending + 1] = function() class[fn](self, file, cb) end
      end
    end
    _G.v:open_file(3)
    -- As `R` does once it resolved the spec again.
    _G.v.source = assert(source.wait(function(cb) source.resolve({}, cb) end))
    for _, run in ipairs(pending) do run() end
  ]])
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  eq(child.lua("return _G.wins()[2].name"), ("duet://review/%s/mod.lua"):format(short("HEAD~1")))
  eq(child.lua("return _G.wins()[3].name"), ("duet://review/%s/mod.lua"):format(short("HEAD")))
end

T["regressions"]["the highlights survive :colorscheme"] = function()
  -- :highlight clear puts back the default links: no ColorScheme autocommand is needed.
  child.lua("_G.open(...)", { RANGE })
  child.lua("vim.cmd.colorscheme('blue')")
  eq(child.lua("return vim.api.nvim_get_hl(0, { name = 'DuetReviewHeader' }).link"), "Title")
end

T["regressions"]["cursor_location follows a change of 'diffopt'"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  eq(child.lua("return _G.location('new', 2)"), { side = "+", line = 2 })
  -- b to B is no change once case is ignored.
  child.lua("vim.o.diffopt = vim.o.diffopt .. ',icase'")
  eq(child.lua("return _G.location('new', 2)"), { side = " ", line = 2 })
end

T["regressions"]["f when the panel cannot be hidden: a second f opens no second panel"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    vim.cmd("tabonly")
    for _, side in ipairs({ "old", "new" }) do
      vim.api.nvim_set_current_win(_G.v.renderer:windows()[side])
      vim.cmd("quit")
    end
  ]])
  child.type_keys("f")
  child.type_keys("f")
  eq(child.lua("return #vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua("return _G.v:panel_window() == vim.api.nvim_get_current_win()"), true)
  eq(child.lua("return _G.notes[#_G.notes].msg:find('cannot hide the file panel', 1, true) ~= nil"), true)
end

-- Review round 3 regressions -----------------------------------------------------

T["regressions"]["a global mapping that starts with <Tab> works on the file's own buffer"] = function()
  child.lua([[
    vim.cmd("nnoremap <Tab>x <Cmd>let g:tabx = 1<CR>")
    _G.open({})
    vim.api.nvim_set_current_win(_G.v.renderer:windows().new)
  ]])
  -- Typed one after the other, as a user does: with <Tab> alone the mappings are ambiguous.
  child.type_keys(20, "<Tab>", "x")
  eq(child.lua("return { vim.g.tabx, vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] }"), { 1, "x" })
end

T["regressions"]["outside the review, a count before <Tab> goes to the global mapping"] = function()
  child.lua([[
    vim.cmd("nnoremap <Tab> :<C-U>let g:tab_count = v:count<CR>")
    _G.open({})
    vim.cmd("tabprevious")
    vim.cmd.edit("work.lua")
  ]])
  child.type_keys("3<Tab>")
  eq(child.lua("return vim.g.tab_count"), 3)
end

T["regressions"]["the old window failing to take its buffer: the diff stays on the file shown"] = function()
  child.lua("_G.open(...)", { RANGE })
  local function state()
    return child.lua([[
      local wins = _G.v.renderer:windows()
      local function name(win)
        return (vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):gsub("^duet://review/[^/]+/", ""))
      end
      local duet = vim.tbl_filter(function(n) return vim.startswith(n, "duet://") end, _G.names())
      return {
        shown = _G.v.shown,
        index = _G.v.index,
        wins = { name(wins.old), name(wins.new) },
        diff = { vim.wo[wins.old].diff, vim.wo[wins.new].diff },
        duet = #duet,
      }
    ]])
  end
  local before = state()
  child.lua("vim.wo[_G.v.renderer:windows().old].winfixbuf = true; _G.v:open_file(2)")
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  eq(child.lua("return _G.notes[#_G.notes].msg:find('E1513', 1, true) ~= nil"), true)
  eq(state(), before)
  eq(before.wins, { "add.txt", "add.txt" })
  -- Once the window takes buffers again, the next file shows.
  child.lua("vim.wo[_G.v.renderer:windows().old].winfixbuf = false; _G.v:open_file(2)")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  eq(state().wins, { "del.txt", "del.txt" })
end

T["regressions"]["a renderer that throws: the panel marks the file still shown"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v.renderer.open = function() error('boom') end; _G.v:open_file(3)")
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  eq(child.lua("return { _G.v.shown, _G.v.index, _G.notes[#_G.notes].msg:find('boom', 1, true) ~= nil }"), {
    "add.txt",
    1,
    true,
  })
end

T["regressions"]["R while a file is read, then failing to show it: the panel marks the file shown"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    -- mod.lua is asked for, and its reads never end.
    _G.v.source.old_lines = function() end
    _G.v.source.new_lines = function() end
    _G.v:open_file(3)
    _G.v.renderer.open = function() return nil, "nope" end
    _G.v:reload()
  ]])
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  eq(child.lua("return { _G.notes[#_G.notes].msg, _G.v.shown, _G.v.index }"), { "[duet] nope", "add.txt", 1 })
end

T["regressions"]["R finding no changes, the diff failing to close: the file is still shown"] = function()
  child.lua("_G.open({})")
  child.lua([[
    vim.o.hidden = false
    vim.api.nvim_set_current_win(_G.v.renderer:windows().new)
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "edited" })
  ]])
  h.write_file(root, "work.lua", "x\ny\nz\n")
  child.lua("_G.v:reload()")
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  eq(child.lua("return { _G.panel_lines()[3], _G.v.shown }"), { "no changes", "work.lua" })
end

T["regressions"]["R with the filter on, the current file gone: the next one not reviewed"] = function()
  h.write_file(root, "add.txt", "newer\n")
  h.write_file(root, "mod.lua", "a\nb\nc\n")
  child.lua("_G.open({})")
  eq(child.lua("return vim.tbl_map(function(f) return f.path end, _G.v.files)"), { "add.txt", "mod.lua", "work.lua" })
  -- add.txt reviewed, mod.lua shown; then mod.lua goes back to HEAD.
  child.type_keys("r", "F")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  h.write_file(root, "mod.lua", "a\nB\nc\nd\ne\nf\ng\n")
  child.type_keys("R")
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
end

T["regressions"]["without a panel, the header stays off the file's own buffer, during and after"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({}, cb)
    end))
    _G.v = assert(_G.ui.open(src, { spec = {}, panel = false }))
    _G.wait(function()
      return _G.v.shown == "work.lua" and _G.v:status().label ~= "loading…"
    end)
    local wins = _G.v.renderer:windows()
    -- The screen row of a window's first text row: below its winbar, if any.
    local function text_row(win)
      vim.cmd("redraw")
      local info = vim.fn.getwininfo(win)[1]
      return info.winrow + info.winbar
    end
    local during = {
      old = vim.wo[wins.old].winbar,
      new = vim.wo[wins.new].winbar,
      header = _G.v.header_window and _G.v:header_window() ~= nil,
      -- The diff's sides start on the same row.
      rows = text_row(wins.old) == text_row(wins.new),
    }
    _G.v:close()
    vim.cmd("tabnew work.lua")
    local tab = vim.wo.winbar
    vim.cmd("split")
    return { during = during, tab = tab, split = vim.wo.winbar, name = vim.fs.basename(vim.api.nvim_buf_get_name(0)) }
  ]])
  eq(got, { during = { old = "", new = "", header = true, rows = true }, tab = "", split = "", name = "work.lua" })
end

T["regressions"]["a view that fails to open while mapping its keys leaves no panel buffer"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({}, cb)
    end))
    local view, err = _G.ui.open(src, { keys = { { lhs = "", desc = "bad", run = function() end } } })
    return {
      view = view == nil,
      err = err ~= nil,
      tabs = #vim.api.nvim_list_tabpages(),
      panels = #vim.tbl_filter(function(name)
        return vim.startswith(name, "duet://review/files")
      end, _G.names()),
    }
  ]])
  eq(got, { view = true, err = true, tabs = 1, panels = 0 })
end

T["no panel"] = MiniTest.new_set()

-- In the child: `_G.header(files)` opens a review of the uncommitted changes without a panel,
-- its source's files() replaced by `files` when given, and gives the first line of its header
-- once it shows the label and `done` (a function of that line) is true.
local HEADER = [[
  _G.header = function(files, done)
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb) source.resolve({}, cb) end))
    if files then
      src.files = files
    end
    _G.v = assert(_G.ui.open(src, { spec = {}, panel = false }))
    local buf = vim.api.nvim_win_get_buf(_G.v:header_window())
    local function first()
      return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    end
    _G.wait(function()
      return vim.startswith(first(), "uncommitted changes") and done(first())
    end)
    return first()
  end
]]

T["no panel"]["the header says the state of the list, as the panel does"] = function()
  child.lua(HEADER)
  local label = "uncommitted changes  ? help"
  eq(child.lua([[return _G.header(function() end, function() return true end)]]), label .. "  loading files…")
  child.lua("_G.v:close()")
  eq(
    child.lua([[return _G.header(function(_, cb) cb(nil, "review: boom\nagain") end, function(bar)
      return bar:find("boom", 1, true)
    end)]]),
    label .. "  error: review: boom again"
  )
  child.lua("_G.v:close()")
  eq(
    child.lua([[return _G.header(function(_, cb) cb(nil) end, function(line)
      return line:find("error", 1, true)
    end)]]),
    label .. "  error: review: cannot list the files"
  )
  child.lua("_G.v:close()")
  child.lua("vim.fn.writefile({ 'x', 'y', 'z' }, 'work.lua')")
  eq(
    child.lua([[return _G.header(nil, function(bar) return bar:find("no changes", 1, true) end)]]),
    label .. "  no changes"
  )
end

T["no panel"]["a renderer without windows before its first file: the focus goes to the tab's window"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb) source.resolve({}, cb) end))
    local view, err = _G.ui.open(src, {
      spec = {},
      panel = false,
      renderer = function(opts)
        _G.given = opts.win
        local r = { wins = {} }
        function r:windows() return self.wins end
        function r:open() self.wins = { old = opts.win, new = opts.win }; return true end
        function r:cursor_location() return nil end
        function r:location_at() return nil end
        function r:close() return true end
        return r
      end,
    })
    return { view ~= nil, err, vim.api.nvim_get_current_win() == _G.given }
  ]])
  eq(got, { true, vim.NIL, true })
end

return T
