-- The renderer contract of the review view (issue #27), split from tests/test_review_ui.lua:
-- goto, the first change, location_at and hunk_end, a context file (#342) and the sign column
-- (#379), for each renderer, in a child Neovim on the fixture repository of tests/review_ui_helpers.lua. The
-- codediff cases are skipped when the child cannot load codediff.nvim (see
-- $DUET_TEST_CODEDIFF in tests/minimal_init.lua).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local RANGE, RENDERERS = ui.RANGE, ui.RENDERERS

-- The fixture repository of the case running (see ui.new_set()).
local root

local T = ui.new_set(child, function(r)
  root = r
end)

---The short hash of `rev` in the fixture.
---@param rev string
---@return string
local function short(rev)
  return ui.short(root, rev)
end

---Open the case's reviews with the renderer `name` (see ui.use()).
---@param name string
local function use(name)
  ui.use(child, name)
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

T["first change split by linematch: both cursors on its first line (#367)"] = MiniTest.new_set({
  parametrize = {
    -- linematch pairs b with Z: the change's first hunk has no old line.
    { "lines of the new side first", "a\nb\nc\n", "a\nX\nY\nZ\nc\n" },
    -- linematch pairs bar2 with bar2x: the change's first hunk has no new line.
    { "lines of the old side first", "a\nfoo1\nbar2\nqqq\nc\n", "a\nbar2x\nc\n" },
  },
})

T["first change split by linematch: both cursors on its first line (#367)"]["%s"] = function(_, old, new)
  local repo = h.git_repo({
    { files = { ["f.txt"] = old }, message = "initial" },
    { files = { ["f.txt"] = new }, message = "change" },
  })
  child.lua("vim.cmd.cd(...)", { repo })
  child.o.diffopt = "internal,filler,closeoff,linematch:40"
  child.lua("_G.open(...)", { RANGE })
  local cursors = [[
    local wins = _G.v.renderer:windows()
    return { vim.api.nvim_win_get_cursor(wins.old)[1], vim.api.nvim_win_get_cursor(wins.new)[1] }
  ]]
  local got = { child.lua(cursors) }
  -- Again with `R` in the old window, which then leads the windows' cursors.
  child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.old)
    vim.api.nvim_win_set_cursor(wins.old, { 3, 0 })
    _G.before = vim.api.nvim_win_get_buf(wins.old)
  ]])
  child.type_keys("R")
  child.lua([[
    _G.wait(function()
      return vim.api.nvim_win_get_buf(_G.v.renderer:windows().old) ~= _G.before and _G.v.shown ~= nil
    end)
  ]])
  got[2] = child.lua(cursors)
  vim.fn.delete(repo, "rf")
  eq(got, { { 2, 2 }, { 2, 2 } })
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

-- With an `auto` 'signcolumn', a sign on one side only would move its text sideways: both diff
-- windows get the widest sign column the value allows while they show a file, and their own
-- value back once the file leaves them (#379). An explicit value is left alone.
T["signcolumn"] = MiniTest.new_set({ parametrize = RENDERERS })

T["signcolumn"]["of both diff windows"] = MiniTest.new_set({
  parametrize = {
    { "auto", "yes:1" },
    { "auto:2", "yes:2" },
    { "auto:1-3", "yes:3" },
    { "no", "no" },
    { "yes:2", "yes:2" },
    { "number", "number" },
  },
})

T["signcolumn"]["of both diff windows"]["the widest an auto value allows; its own value back once the file leaves"] = function(
  renderer,
  own,
  want
)
  use(renderer)
  child.lua("vim.o.signcolumn = ...", { own })
  child.lua("_G.open(...)", { { base = "HEAD~1", against = "HEAD", context = { "work.lua" } } })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  -- A sign on the new side only.
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local ns = vim.api.nvim_create_namespace("test.signcolumn")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(wins.new), ns, 0, 0, { sign_text = "S" })
    vim.cmd("redraw")
    return {
      old = vim.wo[wins.old].signcolumn,
      new = vim.wo[wins.new].signcolumn,
      textoff = vim.fn.getwininfo(wins.old)[1].textoff == vim.fn.getwininfo(wins.new)[1].textoff,
    }
  ]])
  -- `number` without 'number' shows signs as `auto` does: an explicit choice, left alone.
  eq(got, { old = want, new = want, textoff = own ~= "number" or got.textoff })
  -- A context file, shown alone: its window is no diff side.
  child.lua("_G.v:open_file(5)")
  child.lua("_G.shown('work.lua')")
  eq(child.lua("return vim.wo[_G.v.renderer:windows().new].signcolumn"), own)
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  eq(child.lua("return vim.wo[_G.v.renderer:windows().old].signcolumn"), want)
  -- The review closing.
  eq(
    child.lua([[
      local r = _G.v.renderer
      local wins = r:windows()
      assert(r:close())
      return { vim.wo[wins.old].signcolumn, vim.wo[wins.new].signcolumn }
    ]]),
    { own, own }
  )
end

-- The file's own buffer keeps the options of the windows it leaves, and gives them to a window
-- that shows it later: a review closed with `q` (its tab closed with the fixed value), or a
-- window that shows the file while the review does, must not get the review's `yes:1` (#379).
T["signcolumn"]["the file's own buffer: no fixed value in other windows, during or after"] = function(renderer)
  if renderer ~= "native" then
    -- codediff shows the worktree as a scratch buffer.
    return
  end
  use(renderer)
  child.lua("vim.o.signcolumn = 'auto'")
  child.lua("_G.open(...)", { {} })
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    local out = { real = vim.api.nvim_buf_get_name(buf) == _G.root .. "/work.lua", review = vim.wo[wins.new].signcolumn }
    -- Another tab shows the file while the review does.
    vim.cmd("tabnew")
    vim.api.nvim_win_set_buf(0, buf)
    out.during = vim.wo.signcolumn
    vim.cmd("tabclose")
    -- The review closed with q, then the file in a new window.
    _G.v:close()
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    out.after = vim.wo.signcolumn
    return out
  ]])
  eq(got, { real = true, review = "yes:1", during = "auto", after = "auto" })
end

-- The table of fixed_signcolumn(), the value a diff window gets.
T["fixed_signcolumn"] = function()
  eq(
    child.lua([[
      local f = require("duet.review.render.native").fixed_signcolumn
      local out = {}
      for _, v in ipairs({ "auto", "auto:1", "auto:9", "auto:2-4", "auto:1-9", "yes", "yes:3", "no", "number" }) do
        out[#out + 1] = f(v) or "keep"
      end
      return out
    ]]),
    { "yes:1", "yes:1", "yes:9", "yes:4", "yes:9", "keep", "keep", "keep", "keep" }
  )
end

return T
