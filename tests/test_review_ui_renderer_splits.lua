-- The renderer's diff mode in windows split from its diff windows (#538), and in such splits
-- moved into another tab (#540), split from tests/test_review_ui_renderer.lua, in a child
-- Neovim on the fixture repository of tests/review_ui_helpers.lua.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local child = dofile("tests/helpers.lua").new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local RANGE = ui.RANGE

local T = ui.new_set(child, function(_) end)

T["diff"] = MiniTest.new_set()

-- In the child: `_G.unfolded(win)` gives the window's 'diff', 'foldmethod', 'foldcolumn' and
-- 'wrap', and whether no line of it is folded; `_G.record(wins)` the filler lines and the
-- highlight of each line of the diff windows (diff_filler(), diff_hlID()).
local DIFF = [[
  function _G.unfolded(win)
    local open = vim.api.nvim_win_call(win, function()
      for l = 1, vim.api.nvim_buf_line_count(0) do
        if vim.fn.foldclosed(l) ~= -1 then
          return false
        end
      end
      return true
    end)
    return { vim.wo[win].diff, vim.wo[win].foldmethod, vim.wo[win].foldcolumn, vim.wo[win].wrap, open }
  end
  function _G.record(wins)
    local out = {}
    for _, win in ipairs({ wins.old, wins.new }) do
      out[#out + 1] = vim.api.nvim_win_call(win, function()
        local lines = {}
        for l = 1, vim.api.nvim_buf_line_count(0) + 1 do
          lines[#lines + 1] = { vim.fn.diff_filler(l), vim.fn.diff_hlID(l, 1) }
        end
        return lines
      end)
    end
    return out
  end
  function _G.index_of(path)
    for i, file in ipairs(_G.v.files) do
      if file.path == path then
        return i
      end
    end
  end
]]

-- A window opened from a diff window into another tab would be a lone diff window there, with
-- the fold column, `nowrap` and the folds of diff mode: 'diff' goes off at once, the fold and
-- wrap values from before back (#538).
T["diff"]["a window split into another tab: no diff, no folds, during and after"] = MiniTest.new_set({
  -- The old side's buffer is a scratch one: wiped on close, the window with it.
  parametrize = {
    { "tab split of old", "gone" },
    { "tab split of new", true },
    { "tab split in nvim_win_call", true },
    { "nvim_open_win", true },
  },
})

T["diff"]["a window split into another tab: no diff, no folds, during and after"]["%s"] = function(how, after)
  child.lua(DIFF)
  -- The file's own buffer on the new side: a window of it outlives the review.
  eq(child.lua("return _G.open(...)", { {} }), "work.lua")
  local got = child.lua(
    [[
    local how = ...
    local want = { false, vim.go.foldmethod, vim.go.foldcolumn, vim.go.wrap, true }
    local wins = _G.v.renderer:windows()
    local before = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      before[w] = true
    end
    if how == "tab split of old" or how == "tab split of new" then
      vim.api.nvim_set_current_win(how == "tab split of old" and wins.old or wins.new)
      vim.cmd("tab split")
    elseif how == "tab split in nvim_win_call" then
      vim.api.nvim_win_call(wins.new, function()
        vim.cmd("tab split")
      end)
    else
      local review = vim.api.nvim_get_current_tabpage()
      vim.cmd("tabnew")
      local other = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_tabpage(review)
      vim.api.nvim_open_win(vim.api.nvim_win_get_buf(wins.new), false, { split = "right", win = other })
    end
    local made
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if not before[w] and vim.api.nvim_win_get_tabpage(w) ~= vim.api.nvim_win_get_tabpage(wins.new) then
        made = w
      end
    end
    assert(made, "a window in another tab")
    local out = { during = vim.deep_equal(_G.unfolded(made), want), review = { vim.wo[wins.old].diff, vim.wo[wins.new].diff } }
    _G.v:close()
    out.after = not vim.api.nvim_win_is_valid(made) and "gone" or vim.deep_equal(_G.unfolded(made), want)
    return out
  ]],
    { how }
  )
  eq(got, { during = true, review = { true, true }, after = after })
end

-- A user's own diff in another tab is no split of the review's: a split of it keeps 'diff'.
T["diff"]["a split of a user's own diff in another tab keeps its diff"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua("_G.v:open_file(3)")
  child.lua("_G.shown('mod.lua')")
  local got = child.lua([[
    vim.cmd("tabnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    vim.cmd("diffthis")
    vim.cmd("vnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "B", "c" })
    vim.cmd("diffthis")
    vim.cmd("split")
    local split = vim.api.nvim_get_current_win()
    vim.cmd("tab split")
    return { vim.wo[split].diff, vim.wo.diff }
  ]])
  eq(got, { true, true })
end

-- The user's own diff of the file the review shows, in another tab: a window split from it
-- without entering it (nvim_win_call(), nvim_open_win() with `win`) joins that diff, though the
-- window entered last is the review's diff window of that file, and keeps 'diff'. A `:tab split`
-- of the review's diff window made without entering it is alone in its tab and has 'diff' off,
-- though the user diffs that file elsewhere (#538).
T["diff"]["the user's own diff of the review's file in another tab: its splits keep diff, the review's not"] = function()
  child.lua(DIFF)
  eq(child.lua("return _G.open(...)", { {} }), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local review = vim.api.nvim_get_current_tabpage()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    vim.cmd("tabnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "other" })
    vim.cmd("diffthis")
    vim.cmd("vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    vim.cmd("diffthis")
    local own = vim.api.nvim_get_current_win()
    local function made(fn)
      local before = {}
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        before[w] = true
      end
      fn()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if not before[w] then
          return w
        end
      end
    end
    local out = {}
    vim.api.nvim_set_current_tabpage(review)
    vim.api.nvim_set_current_win(wins.new)
    local split = made(function()
      vim.api.nvim_win_call(own, function()
        vim.cmd("split")
      end)
    end)
    out.win_call = { vim.api.nvim_win_get_tabpage(split) ~= review, vim.wo[split].diff }
    local opened = made(function()
      vim.api.nvim_open_win(buf, false, { split = "below", win = own })
    end)
    out.open_win = { vim.api.nvim_win_get_tabpage(opened) ~= review, vim.wo[opened].diff }
    -- The cursor in a window of another buffer: the review's diff window split without entering it.
    vim.api.nvim_set_current_win(wins.old)
    local tabbed = made(function()
      vim.api.nvim_win_call(wins.new, function()
        vim.cmd("tab split")
      end)
    end)
    out.tabbed = { vim.api.nvim_win_get_buf(tabbed) == buf, vim.wo[tabbed].diff }
    return out
  ]])
  eq(got, { win_call = { true, true }, open_win = { true, true }, tabbed = { true, false } })
end

-- The file shown again alone (deleted, `R`): the split of its own buffer no longer diffs,
-- though its path is the same (#538).
T["diff"]["a split in the review's tab: the same path shown alone, no diff"] = function()
  child.lua("_G.collapse(true)")
  eq(child.lua("return _G.open(...)", { {} }), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local split = vim.api.nvim_get_current_win()
    local out = { before = vim.wo[split].diff }
    vim.fn.delete(_G.root .. "/work.lua")
    _G.v:reload()
    _G.wait(function()
      return _G.v.shown == "work.lua" and _G.v.renderer:windows().new == nil
    end)
    out.alone = _G.v.renderer:windows().new == nil
    out.after = { vim.api.nvim_win_is_valid(split), vim.api.nvim_win_is_valid(split) and vim.wo[split].diff }
    return out
  ]])
  eq(got, { before = true, alone = true, after = { true, false } })
end

-- The same file shown again (`R`) keeps a split of it a diff view (#538).
T["diff"]["a split in the review's tab: the same file shown again keeps it a diff view"] = function()
  child.lua(DIFF)
  eq(child.lua("return _G.open(...)", { {} }), "work.lua")
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local split = vim.api.nvim_get_current_win()
    local done
    _G.v:open_file(_G.index_of("work.lua"), function(ok)
      done = ok
    end)
    _G.wait(function()
      return done ~= nil
    end)
    return { done, vim.wo[split].diff, vim.wo[wins.old].diff, vim.wo[wins.new].diff }
  ]])
  eq(got, { true, true, true, true })
end

-- A split of a diff window in the review's tab is a diff view of the file while it is shown;
-- once the review shows another file, or closes, it is a plain window of the old file, and the
-- next file's diff is the renderer's two windows only (#538).
T["diff"]["a split in the review's tab: a diff view of its file, a plain window after it"] = function()
  child.lua(DIFF)
  child.lua("_G.open(...)", { { base = "HEAD~1" } })
  local got = child.lua([[
    local wins = _G.v.renderer:windows()
    local mod, work = _G.index_of("mod.lua"), _G.index_of("work.lua")
    assert(mod and work, "mod.lua and work.lua in the review")
    _G.v:open_file(mod)
    _G.shown("mod.lua")
    local alone = _G.record(wins)
    _G.v:open_file(work)
    _G.shown("work.lua")
    local buf = vim.api.nvim_win_get_buf(wins.new)
    local splits = {}
    for _, cmd in ipairs({ "split", "vsplit" }) do
      vim.api.nvim_set_current_win(wins.new)
      vim.cmd(cmd)
      splits[#splits + 1] = vim.api.nvim_get_current_win()
    end
    splits[#splits + 1] = vim.api.nvim_open_win(0, false, { split = "below", win = wins.new })
    local out = { during = {}, after = {} }
    for _, w in ipairs(splits) do
      out.during[#out.during + 1] = vim.wo[w].diff
    end
    _G.v:open_file(mod)
    _G.shown("mod.lua")
    for _, w in ipairs(splits) do
      local valid = vim.api.nvim_win_is_valid(w)
      out.after[#out.after + 1] = { valid, valid and vim.wo[w].diff, valid and vim.api.nvim_win_get_buf(w) == buf }
    end
    out.same = vim.deep_equal(_G.record(wins), alone)
    -- Closed while a split diffs its file.
    _G.v:open_file(work)
    _G.shown("work.lua")
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local last = vim.api.nvim_get_current_win()
    out.shown = vim.wo[last].diff
    -- The renderer's close (the view's closes its tab, the split with it).
    assert(_G.v.renderer:close())
    out.closed = { vim.api.nvim_win_is_valid(last), vim.wo[last].diff }
    return out
  ]])
  eq(got, {
    during = { true, true, true },
    after = { { true, false, true }, { true, false, true }, { true, false, true } },
    same = true,
    shown = true,
    closed = { true, false },
  })
end

-- In the child, after DIFF: `_G.moved(base)` opens the review (`base`: a spec with mod.lua and
-- work.lua, else work.lua alone, its own buffer on the new side) on work.lua, splits its new
-- window and moves that split with nvim_win_set_config() into a new tab (or `into`, a window of
-- another tab), back in the review's tab; it gives `{ split, tab, want }`: the tab moved into,
-- and the 'diff', fold and wrap values of a window that does not diff (see _G.unfolded()).
local MOVED = [[
  function _G.moved(base, into)
    _G.open(base and { base = "HEAD~1" } or {})
    if base then
      _G.v:open_file(_G.index_of("work.lua"))
      _G.shown("work.lua")
    end
    local wins = _G.v.renderer:windows()
    local review = vim.api.nvim_get_current_tabpage()
    if not into then
      vim.cmd("tabnew")
      into = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_tabpage(review)
    end
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local split = vim.api.nvim_get_current_win()
    assert(vim.wo[split].diff, "the split diffs")
    vim.api.nvim_set_current_win(wins.new)
    vim.api.nvim_win_set_config(split, { split = "right", win = into })
    local tab = vim.api.nvim_win_get_tabpage(split)
    assert(tab ~= review, "the split moved")
    return {
      split = split,
      tab = tab,
      want = { false, vim.go.foldmethod, vim.go.foldcolumn, vim.go.wrap, true },
    }
  end
  function _G.enter(tab)
    vim.cmd("tabnext " .. vim.api.nvim_tabpage_get_number(tab))
  end
]]

-- A split of a diff window moved into another tab with nvim_win_set_config(), which fires no
-- event, still diffs there until that tab is entered: then 'diff' goes off, the fold and wrap
-- values from before back (#540).
T["diff"]["a split moved into a background tab: no diff once that tab is entered"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    local m = _G.moved(false)
    local out = { moved = vim.wo[m.split].diff }
    _G.enter(m.tab)
    out.entered = vim.deep_equal(_G.unfolded(m.split), m.want)
    out.review = { vim.wo[_G.v.renderer:windows().old].diff, vim.wo[_G.v.renderer:windows().new].diff }
    return out
  ]])
  eq(got, { moved = true, entered = true, review = { true, true } })
end

-- Not entered: the review showing another file, or closing, turns it off (#540).
T["diff"]["a split moved into another tab: no diff once the review"] = MiniTest.new_set({
  parametrize = { { "shows another file" }, { "closes" } },
})

T["diff"]["a split moved into another tab: no diff once the review"]["%s"] = function(how)
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua(
    [[
    local m = _G.moved(true)
    local out = { moved = vim.wo[m.split].diff }
    if ... == "closes" then
      assert(_G.v.renderer:close())
    else
      _G.v:open_file(_G.index_of("mod.lua"))
      _G.shown("mod.lua")
    end
    out.after = vim.deep_equal(_G.unfolded(m.split), m.want)
    return out
  ]],
    { how }
  )
  eq(got, { moved = true, after = true })
end

-- Moved into a tab where it joins the user's own diff: it keeps 'diff' (#540).
T["diff"]["a split moved into a tab with a diff of the user's keeps its diff"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    local review = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c" })
    vim.cmd("diffthis")
    vim.cmd("vnew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "B", "c" })
    vim.cmd("diffthis")
    local into = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_tabpage(review)
    local m = _G.moved(true, into)
    local out = {}
    _G.enter(m.tab)
    out.entered = vim.wo[m.split].diff
    vim.api.nvim_set_current_tabpage(review)
    _G.v:open_file(_G.index_of("mod.lua"))
    _G.shown("mod.lua")
    out.other = vim.wo[m.split].diff
    assert(_G.v.renderer:close())
    out.closed = vim.wo[m.split].diff
    return out
  ]])
  eq(got, { entered = true, other = true, closed = true })
end

-- In the child, after DIFF and MOVED: `_G.two()` opens review A on work.lua (the worktree) and
-- review B, in a tab of its own, on mod.lua (`range`), with `closed` closes B's renderer and
-- diffs its two windows again as the user would (`:diffthis`), with `own` splits B's new window
-- in B's tab (`own` in what it gives); it splits A's new window and
-- moves that split with nvim_win_set_config() into B's tab, next to B's new window, back in
-- A's tab; it gives `{ a, b, split, tab, want, before }` (B's tab, the values of a window that
-- does not diff, B's diff recorded before the move: _G.record()).
local TWO = [[
  function _G.two(range, closed, own)
    _G.open({})
    local a = _G.v
    local review = vim.api.nvim_get_current_tabpage()
    _G.open(range)
    local b = _G.v
    b:open_file(_G.index_of("mod.lua"))
    _G.shown("mod.lua")
    local tab = vim.api.nvim_get_current_tabpage()
    assert(tab ~= review, "two tabs")
    if closed then
      local wins = b.renderer:windows()
      assert(b.renderer:close())
      for _, win in ipairs({ wins.old, wins.new }) do
        vim.api.nvim_win_call(win, function()
          vim.cmd("diffthis")
        end)
      end
    end
    local before = _G.record(b.renderer:windows())
    if own then
      vim.api.nvim_set_current_win(b.renderer:windows().new)
      vim.cmd("split")
      own = vim.api.nvim_get_current_win()
      assert(vim.wo[own].diff, "B's split diffs")
    end
    vim.api.nvim_set_current_tabpage(review)
    local wins = a.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local split = vim.api.nvim_get_current_win()
    assert(vim.wo[split].diff, "the split diffs")
    vim.api.nvim_set_current_win(wins.new)
    vim.api.nvim_win_set_config(split, { split = "right", win = b.renderer:windows().new })
    assert(vim.api.nvim_win_get_tabpage(split) == tab, "the split moved into B's tab")
    return {
      a = a,
      b = b,
      split = split,
      tab = tab,
      want = { false, vim.go.foldmethod, vim.go.foldcolumn, vim.go.wrap, true },
      before = before,
      own = own,
    }
  end
  -- The windows of `tab` that diff.
  function _G.diffing(tab)
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      if vim.wo[win].diff then
        out[#out + 1] = win
      end
    end
    return out
  end
]]

-- Two reviews in two tabs: a split of A's moved into B's tab does not join B's diff, which
-- would compare three buffers: it loses 'diff' once a tab is entered, and B's diff stays as it
-- was, its two windows only (#542).
T["diff"]["a split moved into another review's tab: no diff once a tab is entered, the other diff kept"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  child.lua(TWO)
  local got = child.lua(
    [[
    local t = _G.two(...)
    local wins = t.b.renderer:windows()
    local out = { moved = vim.wo[t.split].diff }
    _G.enter(t.tab)
    out.entered = vim.deep_equal(_G.unfolded(t.split), t.want)
    out.diffing = vim.deep_equal(_G.diffing(t.tab), { wins.old, wins.new })
      or vim.deep_equal(_G.diffing(t.tab), { wins.new, wins.old })
    out.same = vim.deep_equal(_G.record(wins), t.before)
    return out
  ]],
    { RANGE }
  )
  eq(got, { moved = true, entered = true, diffing = true, same = true })
end

-- B's own split of its diff in its tab is B's too, not a diff of the user's: a split of A's
-- moved there still loses 'diff' once a tab is entered (#542).
T["diff"]["a split moved into another review's tab with a split of its own: no diff once a tab is entered"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  child.lua(TWO)
  local got = child.lua(
    [[
    local t = _G.two(...)
    local wins = t.b.renderer:windows()
    local out = { moved = vim.wo[t.split].diff }
    _G.enter(t.tab)
    out.entered = vim.deep_equal(_G.unfolded(t.split), t.want)
    out.b = { vim.wo[wins.old].diff, vim.wo[wins.new].diff, vim.wo[t.own].diff }
    return out
  ]],
    { RANGE, false, true }
  )
  eq(got, { moved = true, entered = true, b = { true, true, true } })
end

-- A review closed no longer counts: its windows, diffed again by the user, are a diff of the
-- user's, which a split of A's moved there joins and keeps (#542).
T["diff"]["a split moved into a closed review's tab, its windows a diff of the user's, keeps its diff"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  child.lua(TWO)
  local got = child.lua(
    [[
    local t = _G.two(...)
    local wins = t.b.renderer:windows()
    _G.enter(t.tab)
    return { split = vim.wo[t.split].diff, own = { vim.wo[wins.old].diff, vim.wo[wins.new].diff } }
  ]],
    { RANGE, true }
  )
  eq(got, { split = true, own = { true, true } })
end

-- Two splits moved into one tab: no diff of the user's there, only the review's file against
-- itself. Both lose 'diff' once a tab is entered (#540).
T["diff"]["two splits moved into one tab: no diff once that tab is entered"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    local m = _G.moved(false)
    local wins = _G.v.renderer:windows()
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    local second = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(wins.new)
    vim.api.nvim_win_set_config(second, { split = "below", win = m.split })
    assert(vim.api.nvim_win_get_tabpage(second) == m.tab, "both in one tab")
    local out = { moved = { vim.wo[m.split].diff, vim.wo[second].diff } }
    _G.enter(m.tab)
    out.entered = { vim.deep_equal(_G.unfolded(m.split), m.want), vim.deep_equal(_G.unfolded(second), m.want) }
    return out
  ]])
  eq(got, { moved = { true, true }, entered = { true, true } })
end

-- A split of a moved split, made in its tab before any check: not a diff of the user's, both
-- lose 'diff' once a tab is entered (#540).
T["diff"]["a split of a moved split: no diff once that tab is entered"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    local m = _G.moved(false)
    local before = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      before[w] = true
    end
    vim.api.nvim_win_call(m.split, function()
      vim.cmd("split")
    end)
    local made
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if not before[w] then
        made = w
      end
    end
    assert(made and vim.api.nvim_win_get_tabpage(made) == m.tab, "a split in the tab moved into")
    local out = { split = { vim.wo[m.split].diff, vim.wo[made].diff } }
    _G.enter(m.tab)
    out.entered = { vim.deep_equal(_G.unfolded(m.split), m.want), vim.deep_equal(_G.unfolded(made), m.want) }
    return out
  ]])
  eq(got, { split = { true, true }, entered = { true, true } })
end

-- The user's own lone diff window of the review's file in another tab, never a split of the
-- review's windows: duet leaves it alone (#540).
T["diff"]["the user's own lone diff of the review's file in another tab keeps its diff"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    _G.open({ base = "HEAD~1" })
    _G.v:open_file(_G.index_of("work.lua"))
    _G.shown("work.lua")
    local review = vim.api.nvim_get_current_tabpage()
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
    vim.cmd("tabnew")
    local own = vim.api.nvim_get_current_win()
    local tab = vim.api.nvim_get_current_tabpage()
    vim.api.nvim_win_set_buf(own, buf)
    vim.cmd("diffthis")
    local out = {}
    vim.api.nvim_set_current_tabpage(review)
    _G.enter(tab)
    out.entered = vim.wo[own].diff
    vim.api.nvim_set_current_tabpage(review)
    _G.v:open_file(_G.index_of("mod.lua"))
    _G.shown("mod.lua")
    out.other = vim.wo[own].diff
    assert(_G.v.renderer:close())
    out.closed = vim.wo[own].diff
    return out
  ]])
  eq(got, { entered = true, other = true, closed = true })
end

-- A split moved into another tab, then closed before any check: no error (#540).
T["diff"]["a split moved into another tab and closed: no error"] = function()
  child.lua(DIFF)
  child.lua(MOVED)
  local got = child.lua([[
    vim.v.errmsg = ""
    local m = _G.moved(true)
    local review = vim.api.nvim_get_current_tabpage()
    local other = vim.api.nvim_tabpage_list_wins(m.tab)[1]
    vim.api.nvim_win_close(m.split, true)
    _G.enter(m.tab)
    vim.api.nvim_set_current_tabpage(review)
    local done
    _G.v:open_file(_G.index_of("mod.lua"), function(ok)
      done = ok
    end)
    _G.wait(function()
      return done ~= nil
    end)
    local closed = _G.v.renderer:close()
    return { done, closed, vim.v.errmsg, vim.api.nvim_win_is_valid(other), #_G.notes }
  ]])
  eq(got, { true, true, "", true, 0 })
end

-- `<C-w>T` on a split of a diff window moves it into a new tab: a new window there, split from
-- it (WinNew), which has 'diff' off at once, the fold and wrap values from before back (#538).
T["diff"]["<C-w>T on a split of a diff window: no diff in the new tab"] = function()
  child.lua(DIFF)
  eq(child.lua("return _G.open(...)", { {} }), "work.lua")
  child.lua([[
    local wins = _G.v.renderer:windows()
    _G.review = vim.api.nvim_get_current_tabpage()
    _G.want = { false, vim.go.foldmethod, vim.go.foldcolumn, vim.go.wrap, true }
    vim.api.nvim_set_current_win(wins.new)
    vim.cmd("split")
    _G.split = vim.api.nvim_get_current_win()
  ]])
  child.type_keys("<C-w>T")
  local got = child.lua([[
    local win = vim.api.nvim_get_current_win()
    local wins = _G.v.renderer:windows()
    return {
      tab = vim.api.nvim_get_current_tabpage() ~= _G.review,
      split = vim.api.nvim_win_is_valid(_G.split) and vim.api.nvim_win_get_tabpage(_G.split) == _G.review,
      buf = vim.api.nvim_win_get_buf(win) == vim.api.nvim_win_get_buf(wins.new),
      off = vim.deep_equal(_G.unfolded(win), _G.want),
      review = { vim.wo[wins.old].diff, vim.wo[wins.new].diff },
    }
  ]])
  eq(got, { tab = true, split = false, buf = true, off = true, review = { true, true } })
end

return T
