-- Integration tests of the review view (issue #18), duet.review.ui and the native renderer, in
-- a child Neovim on a fixture repository: the tab and its windows, the file panel, moving
-- through the files, where the cursor is in the diff (cursor_location), reviewed marks and the
-- filter, reload, the file's own buffer on the worktree side, and closing. The rest of the
-- renderer contract (goto, the first change, location_at, hunk_end) is in
-- tests/test_review_ui_renderer.lua. The fixture and the prelude are tests/review_ui_helpers.lua's.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local RANGE = ui.RANGE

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

-- Criterion 1 ------------------------------------------------------------------

T["open"] = MiniTest.new_set()

T["open"]["a new tab: the file panel, then the old and new versions of the first file in diff mode"] = function()
  local tabs = child.lua("return #vim.api.nvim_list_tabpages()")
  eq(child.lua("return _G.open(...)", { RANGE }), "add.txt")
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), tabs + 1)
  local old, new = short("HEAD~1"), short("HEAD")
  -- add.txt, an added file, is alone in the new window.
  eq(child.lua("return _G.wins()"), {
    { name = "duet://review/files", filetype = "duet_review_files", diff = false, modifiable = false },
    { name = ("duet://review/%s/add.txt"):format(new), filetype = "text", diff = false, modifiable = false },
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
  -- mod.lua, a modified file: its old and new versions in diff mode.
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  eq(child.lua("return _G.wins()"), {
    { name = "duet://review/files", filetype = "duet_review_files", diff = false, modifiable = false },
    { name = ("duet://review/%s/mod.lua"):format(old), filetype = "lua", diff = true, modifiable = false },
    { name = ("duet://review/%s/mod.lua"):format(new), filetype = "lua", diff = true, modifiable = false },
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
    _G.v = assert(_G.open_view(src))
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
  -- mod.lua, a modified file: both diff windows.
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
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
  for _, key in ipairs({ "<Tab>", "<S-Tab>", "]c", "<CR>", "click", "f", "r", "F", "R", "q" }) do
    eq({ key, msg:find(" " .. key .. " ", 1, true) ~= nil }, { key, true })
  end
end

-- cursor_location: table-driven over added, removed, changed and context lines -----------

-- mod.lua: old a b c d e g, new a B c d e f g (HEAD~1 HEAD, both sides scratch buffers).
-- work.lua: old x y z, new x Y z w (the worktree: the new side is the file's own buffer).
T["cursor_location"] = MiniTest.new_set()

T["cursor_location"]["lines"] = MiniTest.new_set()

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
    -- The side an added or a removed file does not have has no window: the file is shown alone.
    { "scratch: added file, old: no window", "add.txt", "old", 1, false },
    { "scratch: removed file, new: no window", "del.txt", "new", 1, false },
    { "real buffer: new, changed", "work.lua", "new", 2, { side = "+", line = 2 } },
    { "real buffer: new, added", "work.lua", "new", 4, { side = "+", line = 4 } },
    { "real buffer: new, context", "work.lua", "new", 3, { side = " ", line = 3 } },
    { "real buffer: old, removed", "work.lua", "old", 2, { side = "-", line = 2 } },
    { "real buffer: old, context", "work.lua", "old", 1, { side = " ", line = 1 } },
  },
})

T["cursor_location"]["lines"]["of"]["%s"] = function(_, path, window, line, want)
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
  if want == false then
    eq(child.lua("return _G.v.renderer:windows()[...] == nil", { window }), true)
    return
  end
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

T["reviewed"] = MiniTest.new_set()

T["reviewed"]["r marks the file reviewed and goes to the next one; again unmarks it"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.type_keys("r")
  eq(child.lua("return _G.shown('del.txt')"), "del.txt")
  eq(child.lua("return _G.panel_lines()[3]"), " " .. h.glyph(0xEAB2) .. " A +1 -0 add.txt")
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
    ">" .. h.glyph(0xEAB2) .. " M +2 -1 work.lua",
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

T["close"]["open() without a store or store_error throws, naming them, and opens no tab"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({}, cb)
    end))
    local ok, err = pcall(_G.ui.open, src, { spec = {} })
    return { ok = ok, err = tostring(err), tabs = #vim.api.nvim_list_tabpages(), current = _G.ui.current() == nil }
  ]])
  eq({ got.ok, got.tabs, got.current }, { false, 1, true })
  eq(got.err:find("opts.store or opts.store_error is required", 1, true) ~= nil, true)
end

T["close"]["a view has no q of its own: an owner gives it"] = function()
  child.lua("_G.range = ...", { RANGE })
  child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(_G.range, cb)
    end))
    _G.v = assert(_G.open_view(src, { spec = _G.range, keys = {} }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
  ]])
  local got = child.lua([[
    local function q_in(win)
      local buf = vim.api.nvim_win_get_buf(win)
      return vim.api.nvim_buf_call(buf, function()
        return vim.fn.maparg("q", "n", false, true).buffer == 1
      end)
    end
    local wins = _G.v.renderer:windows()
    local help = table.concat(_G.v:help(), "\n")
    return {
      panel = q_in(_G.v:panel_window()),
      new = q_in(wins.new),
      help_q = help:find("\n  q ", 1, true) ~= nil,
      close_line = help:find("close the review", 1, true) ~= nil,
      this_help = help:find("  ?              this help", 1, true) ~= nil,
    }
  ]])
  eq(got, { panel = false, new = false, help_q = false, close_line = false, this_help = true })
end

-- The help of a view without keys of an owner's, as it was written by hand before the review's
-- keys had one table (duet.review.keys, #567).
local HELP = {
  "duet review keys:",
  "  <Tab> <S-Tab>  next / previous file",
  "  ]c [c          next / previous change",
  "  <CR>           open the file under the cursor (file panel)",
  "  click          open the entry clicked; the focus stays (file panel)",
  "  double-click   open the entry clicked, as <CR> does (file panel)",
  "  f              show or hide the file panel",
  "  r              mark the file reviewed (or not); once reviewed, go to the next one",
  "  F              list only the files not reviewed",
  "  R              reload the changes",
  "  a              annotate the line (Visual mode: the lines selected)",
  "  A              annotate the file",
  "  e  d           edit / delete the annotation under the cursor",
  "  ]a [a          next / previous annotation",
  "  @              list the annotations",
  "  ?              this help",
  "on the file's own buffer: <Tab> <S-Tab> ]a [a, and <LocalLeader> before r a A e d @ R f F ?",
  "in an annotation's input: <C-s> or :w saves, <Esc> or q (Normal mode) cancels",
}

T["close"]["the help lists the review's keys, the panel's only with a panel"] = function()
  -- The worktree: the new side is the file's own buffer.
  child.lua("_G.range = ...", { {} })
  local got = child.lua([[
    local source = require("duet.review.source")
    local out = {}
    for _, panel in ipairs({ true, false }) do
      local src = assert(source.wait(function(cb)
        source.resolve(_G.range, cb)
      end))
      local v = assert(_G.open_view(src, { spec = _G.range, keys = {}, panel = panel }))
      out[#out + 1] = v:help()
      v:close()
    end
    return out
  ]])
  local panel_lines = {
    [HELP[4]] = true,
    [HELP[5]] = true,
    [HELP[6]] = true,
    [HELP[7]] = true,
    [HELP[8]] = true,
    [HELP[9]] = true,
  }
  eq(got[1], HELP)
  -- Without a panel, the file's own buffer has no <LocalLeader>f nor <LocalLeader>F either.
  local no_panel = vim.tbl_map(function(line)
    if line == HELP[17] then
      return "on the file's own buffer: <Tab> <S-Tab> ]a [a, and <LocalLeader> before a A e d @ R ?"
    end
    return line
  end, HELP)
  eq(
    got[2],
    vim.tbl_filter(function(line)
      return not panel_lines[line]
    end, no_panel)
  )
end

-- #624: a review that never shows a file's own buffer has no line of its keys.
T["close"]["the help has no line of the file's own buffer when the review never shows it"] = MiniTest.new_set({
  parametrize = {
    { "commits", RANGE, true },
    { "the worktree, worktree_buffer off", {}, false },
  },
})

T["close"]["the help has no line of the file's own buffer when the review never shows it"]["%s"] = function(
  _,
  range,
  worktree_buffer
)
  child.lua("require('duet').setup({ review = { worktree_buffer = ... } })", { worktree_buffer })
  child.lua("_G.range = ...", { range })
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve(_G.range, cb)
    end))
    -- An owner key the file's own buffer would get after <LocalLeader>: no line of it either.
    local keys = { { lhs = "Q", desc = "discard", run = function() end } }
    local v = assert(_G.open_view(src, { spec = _G.range, keys = keys }))
    local help = v:help()
    v:close()
    return { own = src:own_buffer(), help = help }
  ]])
  eq(got.own, false)
  local want = {}
  for _, line in ipairs(HELP) do
    if line ~= HELP[17] then
      want[#want + 1] = line
    end
    if line == HELP[16] then
      want[#want + 1] = "  Q              discard"
    end
  end
  eq(got.help, want)
end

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
  -- add.txt, an added file, is alone in the new window.
  eq(child.lua("return _G.wins()[2].name"), ("duet://review/%s/add.txt (2)"):format(short("HEAD")))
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
  -- mod.lua, a modified file: both diff windows.
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().old); vim.cmd('quit')")
  child.type_keys("f")
  child.type_keys("f")
  eq(child.lua("return #_G.notes"), 0)
  child.lua("_G.wait(function() return #vim.api.nvim_tabpage_list_wins(0) == 3 end)")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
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
  child.type_keys("<S-Tab>")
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

T["regressions"]["f when the panel is the last window: the diff comes back, and no second panel opens"] = function()
  child.lua("_G.open(...)", { RANGE })
  -- mod.lua, a modified file: both diff windows.
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  child.lua([[
    vim.cmd("tabonly")
    for _, side in ipairs({ "old", "new" }) do
      vim.api.nvim_set_current_win(_G.v.renderer:windows()[side])
      vim.cmd("quit")
    end
    ---The tab's windows: the panel's, then how many diff windows.
    _G.layout = function()
      local panel, diff = 0, 0
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if win == _G.v:panel_window() then
          panel = panel + 1
        elseif vim.wo[win].diff then
          diff = diff + 1
        end
      end
      return { panel = panel, diff = diff }
    end
  ]])
  ---@param want { panel: integer, diff: integer }
  local function wait_layout(want)
    child.lua("local want = ...; _G.wait(function() return vim.deep_equal(_G.layout(), want) end)", { want })
    eq(child.lua("return _G.layout()"), want)
  end
  -- The panel cannot be hidden: f shows the diff again instead (#429).
  child.type_keys("f")
  wait_layout({ panel = 1, diff = 2 })
  -- Then f hides the panel, the one there is, and shows it again.
  child.type_keys("f")
  wait_layout({ panel = 0, diff = 2 })
  child.type_keys("f")
  wait_layout({ panel = 1, diff = 2 })
  eq(child.lua("return vim.tbl_map(function(n) return n.msg end, _G.notes)"), {})
end

T["regressions"]["f when the panel cannot be hidden: a second f opens no second panel"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    _G.v.panel.hide = function()
      return nil, "boom"
    end
  ]])
  child.type_keys("f")
  child.type_keys("f")
  eq(
    child.lua([[
      local panels = 0
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_review_files" then
          panels = panels + 1
        end
      end
      return panels
    ]]),
    1
  )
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
  -- mod.lua, a modified file: both diff windows.
  child.lua("_G.v:open_file(3)")
  eq(child.lua("return _G.shown('mod.lua')"), "mod.lua")
  local before = state()
  child.lua("vim.wo[_G.v.renderer:windows().old].winfixbuf = true; _G.v:open_file(4)")
  child.lua("_G.wait(function() return #_G.notes > 0 end)")
  eq(child.lua("return _G.notes[#_G.notes].msg:find('E1513', 1, true) ~= nil"), true)
  eq(state(), before)
  eq(before.wins, { "mod.lua", "mod.lua" })
  -- Once the window takes buffers again, the next file shows.
  child.lua("vim.wo[_G.v.renderer:windows().old].winfixbuf = false; _G.v:open_file(4)")
  eq(child.lua("return _G.shown('ren_new.txt')"), "ren_new.txt")
  eq(state().wins, { "ren_old.txt", "ren_new.txt" })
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
    _G.v = assert(_G.open_view(src, { spec = {}, panel = false }))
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
    -- The diff windows name the file and their side in a winbar (#528); the header is the label's.
    local winbar = require("duet.review.render.native").winbar
    local old_label, new_label = src:labels()
    local during = {
      old = vim.wo[wins.old].winbar == winbar("work.lua", old_label),
      new = vim.wo[wins.new].winbar == winbar("work.lua", new_label),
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
  eq(got, { during = { old = true, new = true, header = true, rows = true }, tab = "", split = "", name = "work.lua" })
end

T["regressions"]["a view that fails to open while mapping its keys leaves no panel buffer"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({}, cb)
    end))
    local view, err = _G.open_view(src, { keys = { { lhs = "", desc = "bad", run = function() end } } })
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
    _G.v = assert(_G.open_view(src, { spec = {}, panel = false }))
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
    local view, err = _G.open_view(src, {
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
