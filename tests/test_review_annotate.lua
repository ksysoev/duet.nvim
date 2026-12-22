-- Integration tests of the annotations of a review (issue #19), duet.review.annotate through
-- the review view, in a child Neovim on a fixture repository: where an annotation goes, the
-- input float, editing and deleting, the "hunk" keyword, moving between annotations, the
-- list, drawing them, and their lines following edits of the file's own buffer. The pure
-- helper mentions_hunk is tested in process (wrap, in test_buf.lua).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Commit 1: mod.lua (a b c d e g), hunk.lua (h1 … h6), work.lua (x y z), grown.txt (empty).
-- Commit 2 (HEAD): mod.lua changes b to B and adds f after e; hunk.lua changes h2, h3 and h4;
-- grown.txt gets a line, so its old side, in a window of its own, has no lines; add.txt comes.
-- So `HEAD~1 HEAD` lists add.txt, grown.txt, hunk.lua, mod.lua.
-- Worktree: work.lua changes y to Y and adds w, so `{}` lists work.lua.
local function fixture()
  return h.git_repo({
    {
      files = {
        ["mod.lua"] = "a\nb\nc\nd\ne\ng\n",
        ["hunk.lua"] = "h1\nh2\nh3\nh4\nh5\nh6\n",
        ["work.lua"] = "x\ny\nz\n",
        ["grown.txt"] = "",
      },
      message = "initial",
    },
    {
      files = {
        ["mod.lua"] = "a\nB\nc\nd\ne\nf\ng\n",
        ["hunk.lua"] = "h1\nH2\nH3\nH4\nh5\nh6\n",
        ["add.txt"] = "new\n",
        ["grown.txt"] = "grown\n",
      },
      message = "change",
    },
    { files = { ["work.lua"] = "x\nY\nz\nw\n" } },
  })
end

-- In the child: `_G.open(spec)` opens the review of `spec` in `_G.v`; `_G.show(path)` shows a
-- file and waits until it is; `_G.at(window, row)` puts the cursor there; `_G.list()` gives the
-- store's annotations as `{ file, side or "file", start, end, text }`; `_G.input()` the input
-- float, if the current window is one.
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
    _G.v = assert(_G.open_view(src, { spec = spec }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
    return _G.v.shown
  end
  -- It waits for this open to finish, not for `shown`: the file may be shown already (e.g.
  -- by open()), and an open still on its way would put the cursor on the first change later.
  _G.show = function(path)
    local result
    for i, file in ipairs(_G.v.files) do
      if file.path == path then
        _G.v:open_file(i, function(ok)
          result = ok
        end)
      end
    end
    assert(_G.wait(function()
      return result ~= nil
    end) and result and _G.v.shown == path, "not shown: " .. path)
  end
  _G.at = function(window, row)
    local win = _G.v.renderer:windows()[window]
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { row, 0 })
  end
  _G.list = function()
    return vim.tbl_map(function(a)
      return { a.file, a.file_level and "file" or a.side, a.start_line or false, a.end_line or false, a.text }
    end, _G.v.store:list())
  end
  _G.input = function()
    local buf = vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_get_name(buf):find("^duet://review/annotation") then
      return vim.NIL
    end
    local config = vim.api.nvim_win_get_config(0)
    local title = config.title and config.title[1] and config.title[1][1] or config.title
    return {
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      mode = vim.api.nvim_get_mode().mode,
      filetype = vim.bo[buf].filetype,
      title = title,
      float = config.relative ~= "",
    }
  end
  -- The window kind the cursor is in.
  _G.focus = function()
    local win = vim.api.nvim_get_current_win()
    local wins = _G.v.renderer:windows()
    return win == wins.old and "old" or win == wins.new and "new" or win == _G.v:panel_window() and "panel" or "?"
  end
]]

local root

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      rh.install(child)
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

local RANGE = { base = "HEAD~1", against = "HEAD" }

---Open the review of `spec` and show `path`.
---@param spec table
---@param path string
local function open(spec, path)
  child.lua("_G.open(...)", { spec })
  child.lua("_G.show(...)", { path })
end

---Add an annotation with keys: `keys` at `row` of `window`, then type `text` and save.
local function annotate(window, row, keys, text)
  child.lua("_G.at(...)", { window, row })
  child.type_keys(keys)
  child.type_keys(text, "<C-s>")
end

local function notes()
  return child.lua("return _G.notes")
end

-- Where an annotation goes -------------------------------------------------------

-- mod.lua in `HEAD~1 HEAD`: old a b c d e g, new a B c d e f g.
T["where"] = MiniTest.new_set({
  parametrize = {
    { "a on a changed line of the new window", "new", 2, { "a" }, { "mod.lua", "+", 2, false, "t" } },
    { "a on an added line", "new", 6, { "a" }, { "mod.lua", "+", 6, false, "t" } },
    { "a on a removed line of the old window", "old", 2, { "a" }, { "mod.lua", "-", 2, false, "t" } },
    { "a on a context line of the new window", "new", 7, { "a" }, { "mod.lua", " ", 7, false, "t" } },
    { "a on a context line of the old window, new numbering", "old", 6, { "a" }, { "mod.lua", " ", 7, false, "t" } },
    { "a on a selection of context and changed lines", "new", 1, { "V", "j", "a" }, { "mod.lua", "+", 1, 2, "t" } },
    { "a on a selection of context lines", "new", 3, { "V", "j", "a" }, { "mod.lua", " ", 3, 4, "t" } },
    { "a on a selection of one line", "new", 2, { "V", "a" }, { "mod.lua", "+", 2, false, "t" } },
    { "A, the file", "new", 4, { "A" }, { "mod.lua", "file", false, false, "t" } },
    { "A from the old window", "old", 4, { "A" }, { "mod.lua", "file", false, false, "t" } },
  },
})

T["where"]["%s"] = function(_, window, row, keys, want)
  open(RANGE, "mod.lua")
  annotate(window, row, keys, "t")
  eq(child.lua("return _G.list()"), { want })
  eq(child.lua("return _G.focus()"), window)
  eq(child.lua("return vim.api.nvim_get_mode().mode"), "n")
end

T["where"]["a selection of removed and context lines is refused"] = function()
  open(RANGE, "mod.lua")
  child.lua("_G.at('old', 2)")
  child.type_keys("V", "j", "a")
  eq(child.lua("return _G.input()"), vim.NIL)
  eq(child.lua("return _G.list()"), {})
  eq(notes(), { { msg = "[duet] review: a range must not mix removed and other lines", level = vim.log.levels.ERROR } })
end

T["where"]["a in the panel, or on a side with no lines, says there is no line"] = function()
  open(RANGE, "grown.txt")
  child.lua("vim.api.nvim_set_current_win(_G.v:panel_window())")
  child.type_keys("a")
  -- The old side of a file that was empty has no lines.
  child.lua("_G.at('old', 1)")
  child.type_keys("a")
  eq(child.lua("return _G.input()"), vim.NIL)
  eq(notes(), {
    { msg = "[duet] review: no line here", level = vim.log.levels.WARN },
    { msg = "[duet] review: no line here", level = vim.log.levels.WARN },
  })
end

T["where"]["the keys work from the panel too: A annotates the file shown"] = function()
  open(RANGE, "mod.lua")
  child.lua("vim.api.nvim_set_current_win(_G.v:panel_window())")
  child.type_keys("A", "whole", "<C-s>")
  eq(child.lua("return _G.list()"), { { "mod.lua", "file", false, false, "whole" } })
  eq(child.lua("return _G.focus()"), "panel")
end

-- The input ------------------------------------------------------------------------

T["input"] = MiniTest.new_set()

T["input"]["a float with a markdown buffer, in Insert mode, titled with the place"] = function()
  open(RANGE, "mod.lua")
  child.lua("_G.at('new', 2)")
  child.type_keys("a")
  eq(child.lua("return _G.input()"), {
    lines = { "" },
    mode = "i",
    filetype = "markdown",
    title = " annotation: mod.lua:2 (+) ",
    float = true,
  })
  eq(child.lua("return vim.bo.buftype"), "acwrite")
end

T["input"]["saves with"] = MiniTest.new_set({
  parametrize = {
    { "<C-s> in Insert mode", { "two", "<CR>", "lines", "<C-s>" } },
    { "<C-s> in Normal mode", { "two", "<CR>", "lines", "<Esc>", "<C-s>" } },
    { ":w", { "two", "<CR>", "lines", "<Esc>", ":w<CR>" } },
    { ":wq", { "two", "<CR>", "lines", "<Esc>", ":wq<CR>" } },
    { ":x", { "two", "<CR>", "lines", "<Esc>", ":x<CR>" } },
    { "trailing blank lines dropped", { "two", "<CR>", "lines", "<CR>", "<CR>", "<C-s>" } },
  },
})

T["input"]["saves with"]["%s"] = function(_, keys)
  open(RANGE, "mod.lua")
  child.lua("_G.at('new', 2)")
  child.type_keys("a")
  child.type_keys(unpack(keys))
  child.lua("_G.wait(function() return _G.input() == vim.NIL end)")
  eq(child.lua("return _G.list()"), { { "mod.lua", "+", 2, false, "two\nlines" } })
  eq(
    child.lua("return { _G.focus(), vim.api.nvim_win_get_cursor(0)[1], vim.api.nvim_get_mode().mode }"),
    { "new", 2, "n" }
  )
  -- The input buffer is gone.
  eq(child.lua("return vim.fn.bufexists('duet://review/annotation')"), 0)
end

T["input"]["cancels with"] = MiniTest.new_set({
  parametrize = {
    { "<Esc> in Normal mode", { "text", "<Esc>", "<Esc>" } },
    { "q in Normal mode", { "text", "<Esc>", "q" } },
    { "an empty text", { "<C-s>" } },
    { "blank lines only", { "<CR>", "<CR>", "<C-s>" } },
    { ":q!", { "text", "<Esc>", ":q!<CR>" } },
    { ":q on a changed text", { "text", "<Esc>", ":q<CR>" } },
  },
})

T["input"]["cancels with"]["%s"] = function(_, keys)
  open(RANGE, "mod.lua")
  child.lua("_G.at('new', 2)")
  child.type_keys("a")
  child.type_keys(unpack(keys))
  child.lua("_G.wait(function() return _G.input() == vim.NIL end)")
  eq(child.lua("return _G.list()"), {})
  eq(child.lua("return _G.focus()"), "new")
  eq(
    child.lua(
      "return #vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end, vim.api.nvim_list_wins())"
    ),
    0
  )
end

T["input"]["e opens the annotation under the cursor filled in, in Normal mode"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 1, { "V", "j", "a" }, "first<CR>second")
  child.lua("_G.at('new', 2)")
  child.type_keys("e")
  eq(child.lua("return _G.input()"), {
    lines = { "first", "second" },
    mode = "n",
    filetype = "markdown",
    title = " annotation: mod.lua:1-2 (+) ",
    float = true,
  })
  child.type_keys("A", " more", "<C-s>")
  eq(child.lua("return _G.list()"), { { "mod.lua", "+", 1, 2, "first\nsecond more" } })
end

T["input"]["a on an annotated line edits it, keeping its range"] = function()
  open(RANGE, "hunk.lua")
  annotate("new", 2, { "V", "j", "a" }, "one")
  child.lua("_G.at('new', 2)")
  child.type_keys("a")
  eq(child.lua("return _G.input().lines"), { "one" })
  child.type_keys("A", "!", "<C-s>")
  eq(child.lua("return _G.list()"), { { "hunk.lua", "+", 2, 3, "one!" } })
end

T["input"]["A on an annotated file edits its annotation"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 3, { "A" }, "file")
  child.lua("_G.at('new', 5)")
  child.type_keys("A")
  eq(child.lua("return _G.input().lines"), { "file" })
  child.type_keys("<Esc>")
end

T["input"]["e on row 1 without a line annotation edits the file's"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 3, { "A" }, "file")
  child.lua("_G.at('new', 1)")
  child.type_keys("e")
  eq(child.lua("return _G.input().lines"), { "file" })
end

T["input"]["e and d where there is none say so"] = function()
  open(RANGE, "mod.lua")
  child.lua("_G.at('new', 3)")
  child.type_keys("e")
  child.type_keys("d")
  eq(notes(), {
    { msg = "[duet] review: no annotation here", level = vim.log.levels.WARN },
    { msg = "[duet] review: no annotation here", level = vim.log.levels.WARN },
  })
end

-- Deleting ---------------------------------------------------------------------------

T["delete"] = MiniTest.new_set()

T["delete"]["d deletes a one-line annotation at once"] = function()
  open(RANGE, "mod.lua")
  annotate("old", 2, { "a" }, "gone")
  annotate("new", 2, { "a" }, "kept")
  child.lua("_G.at('old', 2)")
  child.type_keys("d")
  eq(child.lua("return _G.list()"), { { "mod.lua", "+", 2, false, "kept" } })
end

T["delete"]["d asks first for an annotation of more lines"] = MiniTest.new_set({
  parametrize = { { "Delete", {} }, { "Keep", { { "mod.lua", "+", 2, false, "a\nb" } } } },
})

T["delete"]["d asks first for an annotation of more lines"]["%s"] = function(choice, want)
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, "a<CR>b")
  child.lua(
    [[
    local choice = ...
    _G.asked = {}
    vim.ui.select = function(items, opts, cb)
      _G.asked = { items = items, prompt = opts.prompt }
      cb(choice)
    end
  ]],
    { choice }
  )
  child.lua("_G.at('new', 2)")
  child.type_keys("d")
  eq(child.lua("return _G.asked"), { items = { "Delete", "Keep" }, prompt = "Delete the annotation (2 lines)?" })
  eq(child.lua("return _G.list()"), want)
end

-- The hunk keyword ----------------------------------------------------------------------

-- hunk.lua: old h1 h2 h3 h4 h5 h6, new h1 H2 H3 H4 h5 h6: lines 2 to 4 changed.
T["hunk"] = MiniTest.new_set({
  parametrize = {
    { "the word on a changed line: to the hunk's end", "new", 2, "fix this hunk", 4 },
    { "in any case", "new", 2, "HUNK please", 4 },
    { "from the middle of the hunk", "new", 3, "the hunk.", 4 },
    { "on a removed line: the old side's end", "old", 3, "hunk", 4 },
    { "on the hunk's last line: no range", "new", 4, "this hunk", false },
    { "on a context line: no range", "new", 5, "this hunk", false },
    { "chunk is not the word", "new", 2, "a chunk", false },
    { "hunks is not the word", "new", 2, "two hunks", false },
  },
})

T["hunk"]["%s"] = function(_, window, row, text, want_end)
  open(RANGE, "hunk.lua")
  annotate(window, row, { "a" }, text)
  local got = child.lua("return _G.list()[1]")
  eq({ got[3], got[4] }, { row, want_end })
end

T["hunk"]["a selection keeps its range"] = function()
  open(RANGE, "hunk.lua")
  annotate("new", 2, { "V", "j", "a" }, "this hunk")
  eq(child.lua("return _G.list()"), { { "hunk.lua", "+", 2, 3, "this hunk" } })
end

-- Moving between annotations ---------------------------------------------------------------

---The file and the cursor's place after `keys`.
local function after(keys)
  child.type_keys(keys)
  child.lua("_G.wait(function() return true end)")
  return child.lua([[
    local loc = _G.v:cursor_location()
    return { _G.v.shown, _G.focus(), loc and loc.side or vim.NIL, loc and loc.line or vim.NIL }
  ]])
end

---Wait until `keys` lead to `want`.
local function expect_after(keys, want)
  child.type_keys(keys)
  local ok = h.wait(function()
    local got = child.lua([[
      local loc = _G.v:cursor_location()
      return { _G.v.shown, _G.focus(), loc and loc.side or vim.NIL, loc and loc.line or vim.NIL }
    ]])
    return vim.deep_equal(got, want)
  end)
  if not ok then
    error(("after %s: want %s, got %s"):format(keys, vim.inspect(want), vim.inspect(after({}))), 2)
  end
end

T["next"] = MiniTest.new_set()

T["next"]["]a and [a go through the files in the review's order, wrapping around"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    local s = _G.v.store
    s:add({ file = "mod.lua", side = "+", start_line = 6, text = "f" })
    s:add({ file = "mod.lua", side = "-", start_line = 2, text = "b" })
    s:add({ file = "add.txt", file_level = true, text = "file" })
    s:add({ file = "hunk.lua", side = "+", start_line = 3, text = "h" })
    s:add({ file = "gone.lua", side = "+", start_line = 1, text = "not in the review" })
  ]])
  child.lua("_G.at('new', 1)")
  expect_after("]a", { "hunk.lua", "new", "+", 3 })
  expect_after("]a", { "mod.lua", "old", "-", 2 })
  expect_after("]a", { "mod.lua", "new", "+", 6 })
  -- Around to the file-level one: the first line of the new side.
  expect_after("]a", { "add.txt", "new", "+", 1 })
  expect_after("[a", { "mod.lua", "new", "+", 6 })
  expect_after("[a", { "mod.lua", "old", "-", 2 })
  expect_after("[a", { "hunk.lua", "new", "+", 3 })
end

T["next"]["without annotations, ]a says so"] = function()
  open(RANGE, "mod.lua")
  child.type_keys("]a")
  eq(notes(), { { msg = "[duet] review: no annotations", level = vim.log.levels.INFO } })
end

T["next"]["@ lists the annotations and goes to the one chosen"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    local s = _G.v.store
    s:add({ file = "mod.lua", side = "-", start_line = 2, end_line = 3, text = "b\nmore" })
    s:add({ file = "add.txt", file_level = true, text = "file" })
    s:add({ file = "gone.lua", side = "+", start_line = 1, text = "elsewhere" })
    _G.pick = 2
    vim.ui.select = function(items, opts, cb)
      _G.asked = { prompt = opts.prompt, items = vim.tbl_map(opts.format_item, items) }
      cb(items[_G.pick])
    end
  ]])
  child.type_keys("@")
  eq(child.lua("return _G.asked"), {
    prompt = "Annotations",
    items = {
      "add.txt (file-level) file",
      "gone.lua:1 (+) elsewhere",
      "mod.lua:2-3 (-) b",
    },
  })
  eq(notes(), { { msg = "[duet] review: gone.lua is not in this review", level = vim.log.levels.WARN } })
  child.lua("_G.pick = 3")
  expect_after("@", { "mod.lua", "old", "-", 2 })
end

T["next"]["the target's hidden(): ]a skips the annotation, @ says why, none left says so"] = function()
  child.lua("_G.open(...)", { RANGE })
  child.lua([[
    local s = _G.v.store
    s:add({ file = "mod.lua", side = "-", start_line = 2, text = "hidden" })
    s:add({ file = "mod.lua", side = "+", start_line = 6, text = "f" })
    _G.v.annotator.target.hidden = function(a)
      return a.text == "hidden" and "review: hidden for the test" or nil
    end
    vim.ui.select = function(items, _, cb)
      cb(items[1])
    end
  ]])
  child.lua("_G.at('new', 1)")
  expect_after("]a", { "mod.lua", "new", "+", 6 })
  expect_after("]a", { "mod.lua", "new", "+", 6 })
  child.type_keys("@")
  eq(notes(), { { msg = "[duet] review: hidden for the test", level = vim.log.levels.WARN } })
  child.lua("_G.v.store:delete(_G.v.store:list()[2].id)")
  child.type_keys("]a")
  eq(notes()[2], { msg = "[duet] review: no annotation can be shown here (@ lists them)", level = vim.log.levels.INFO })
end

-- Drawing ---------------------------------------------------------------------------------

---The annotate marks of the buffer `window` shows: `{ row, sign, virt_lines text, above }`.
local function marks(window)
  return child.lua(
    [[
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows()[...])
    local ns = _G.v.annotator.ns
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      local d = m[4]
      local text = {}
      for _, line in ipairs(d.virt_lines or {}) do
        text[#text + 1] = line[1][1]
      end
      out[#out + 1] = {
        row = m[2],
        sign = d.sign_text and vim.trim(d.sign_text) or vim.NIL,
        text = #text > 0 and text or vim.NIL,
        above = d.virt_lines_above or false,
      }
    end
    return out
  ]],
    { window }
  )
end

T["render"] = MiniTest.new_set()

T["render"]["a sign and the text below, '-' in the old window only, the others in the new one"] = function()
  child.lua("require('duet').setup({ review = { annotation_sign = 'AN' } })")
  open(RANGE, "mod.lua")
  annotate("old", 2, { "a" }, "old b")
  annotate("new", 6, { "a" }, "new f<CR>second line")
  annotate("new", 3, { "A" }, "whole")
  eq(marks("old"), {
    { row = 1, sign = "AN", text = vim.NIL, above = false },
    { row = 1, sign = vim.NIL, text = { "  AN old b" }, above = false },
  })
  eq(marks("new"), {
    { row = 0, sign = "AN", text = { "  AN whole" }, above = true },
    { row = 5, sign = "AN", text = vim.NIL, above = false },
    { row = 5, sign = vim.NIL, text = { "  AN new f", "     second line" }, above = false },
  })
  eq(child.lua("return vim.api.nvim_get_hl(0, { name = 'DuetAnnotation' }).link"), "DiagnosticInfo")
end

T["render"]["a range: the text below its last line"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 1, { "V", "jj", "a" }, "range")
  eq(marks("new"), {
    { row = 0, sign = h.glyph(0xEA6B), text = vim.NIL, above = false },
    { row = 2, sign = vim.NIL, text = { "  " .. h.glyph(0xEA6B) .. " range" }, above = false },
  })
end

T["render"]["the marks follow the file shown"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, "on mod")
  child.lua("_G.show('hunk.lua')")
  eq(marks("new"), {})
  child.lua("_G.show('mod.lua')")
  eq(#marks("new"), 2)
end

T["render"]["the panel counts the annotations as they change"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, "one")
  annotate("old", 2, { "a" }, "two")
  eq(
    child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.v:panel_window()), 5, 6, false)[1]"),
    ">  M +2 -1 mod.lua  [2]"
  )
  child.lua("_G.at('old', 2)")
  child.type_keys("d")
  eq(
    child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.v:panel_window()), 5, 6, false)[1]"),
    ">  M +2 -1 mod.lua  [1]"
  )
end

T["render"]["each render keeps one WinResized, and a resize renders once (#548)"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, "on mod")
  -- Renders: files shown, an input opened and closed, files shown again.
  child.lua("_G.show('hunk.lua')")
  child.lua("_G.show('mod.lua')")
  child.lua("_G.at('new', 2)")
  child.type_keys("e")
  child.type_keys("q")
  child.lua("_G.wait(function() return _G.input() == vim.NIL end)")
  child.lua("_G.show('hunk.lua')")
  child.lua("_G.show('mod.lua')")
  local function resized()
    return child.lua([[
      local n = 0
      for _, au in ipairs(vim.api.nvim_get_autocmds({ group = _G.v.annotator.group })) do
        n = n + (au.event == "WinResized" and 1 or 0)
      end
      return n
    ]])
  end
  eq(resized(), 1)
  -- Each resize of a diff window renders once, and leaves one WinResized.
  child.lua([[
    _G.renders = 0
    local a = _G.v.annotator
    a.render = function(self)
      _G.renders = _G.renders + 1
      return getmetatable(self).__index.render(self)
    end
  ]])
  for i = 1, 3 do
    child.lua(
      "vim.api.nvim_win_set_width(_G.v.renderer:windows().new, vim.api.nvim_win_get_width(_G.v.renderer:windows().new) - 2)"
    )
    eq(child.lua("return _G.wait(function() return _G.renders >= " .. i .. " end)"), true)
    h.settle(50)
    eq({ child.lua("return _G.renders"), resized() }, { i, 1 })
  end
end

T["render"]["mentions_hunk() is revdiff's whole word, in any case"] = function()
  local mentions = require("duet.review.annotate").mentions_hunk
  local got = {}
  for _, text in ipairs({ "hunk", "the Hunk.", "(HUNK)", "hunk_x", "chunk", "hunks", "x_hunk", "hunk2" }) do
    got[#got + 1] = mentions(text)
  end
  eq(got, { true, true, true, false, false, false, false, false })
end

-- The file's own buffer --------------------------------------------------------------------

T["real buffer"] = MiniTest.new_set()

T["real buffer"]["<LocalLeader>a annotates its line; a still edits the file"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  child.lua("_G.at('new', 2)")
  child.type_keys(",a", "on Y", "<C-s>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 2, false, "on Y" } })
  child.type_keys("a", "!", "<Esc>")
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "x", "Y!", "z", "w" })
end

T["real buffer"]["<LocalLeader>a on a selection, <LocalLeader>e, <LocalLeader>d, ]a"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  child.lua("_G.at('new', 1)")
  child.type_keys("V", "j", ",a", "r", "<C-s>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 1, 2, "r" } })
  child.type_keys(",e")
  eq(child.lua("return _G.input().lines"), { "r" })
  child.type_keys("A", "2", "<C-s>")
  child.lua("_G.at('new', 4)")
  child.type_keys("]a")
  eq(child.lua("return vim.api.nvim_win_get_cursor(0)[1]"), 1)
  child.type_keys(",d")
  eq(child.lua("return _G.list()"), {})
end

T["real buffer"]["edits move the annotations, and the store gets their new lines"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "on Y")
  annotate("new", 3, { "V", "j", ",a" }, "z and w")
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new 1', 'new 2' })")
  child.lua("vim.cmd.doautocmd('TextChanged')")
  eq(child.lua("return _G.list()"), {
    { "work.lua", "+", 4, false, "on Y" },
    { "work.lua", "+", 5, 6, "z and w" },
  })
  -- A line typed inside the range makes it longer.
  child.lua("_G.at('new', 5)")
  child.type_keys("o", "inside", "<Esc>")
  eq(child.lua("return _G.list()[2]"), { "work.lua", "+", 5, 7, "z and w" })
  eq(marks("new")[1].row, 3)
end

T["real buffer"]["an annotation past the end of the file is drawn on the last line and keeps its place"] = function()
  open({}, "work.lua")
  child.lua([[
    _G.v.store:add({ file = "work.lua", side = "+", start_line = 10, text = "far" })
    _G.v.annotator:render()
  ]])
  eq(marks("new")[1].row, 3)
  child.lua("_G.at('new', 1)")
  child.type_keys("O", "top", "<Esc>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 10, false, "far" } })
end

T["real buffer"]["deleting the lines of an annotation keeps its place; undo brings them back"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "on Y")
  annotate("new", 4, { ",a" }, "on w")
  child.lua("_G.at('new', 2)")
  child.type_keys("dd")
  -- The one below moved up; the one deleted did not move onto the next line.
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 2, false, "on Y" }, { "work.lua", "+", 3, false, "on w" } })
  child.type_keys("u")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 2, false, "on Y" }, { "work.lua", "+", 4, false, "on w" } })
  -- Its marks came back with its line, not a line off: both move with the next edit.
  child.lua("_G.at('new', 1)")
  child.type_keys("O", "top", "<Esc>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 3, false, "on Y" }, { "work.lua", "+", 5, false, "on w" } })
end

-- work.lua: x Y z w. J on line 2 joins line 3 (z) into it; undo splits them again.
T["real buffer"]["J then u leaves an annotation of the joined line where it was"] = MiniTest.new_set({
  parametrize = {
    { "a range starting on the joined line", { side = " ", start_line = 3, end_line = 4 }, { 3, 4 }, { 4, 5 } },
    { "a line annotation on the joined line", { side = " ", start_line = 3 }, { 3, false }, { 4, false } },
  },
})

T["real buffer"]["J then u leaves an annotation of the joined line where it was"]["%s"] = function(_, at, stored, moved)
  open({}, "work.lua")
  child.lua(
    [[
    local at = ...
    _G.v.store:add(vim.tbl_extend("force", { file = "work.lua", text = "note" }, at))
    _G.v.annotator:render()
  ]],
    { at }
  )
  local function place()
    local a = child.lua("return _G.list()[1]")
    return { a[3], a[4] }
  end
  child.lua("_G.at('new', 2)")
  child.type_keys("J")
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "x", "Y z", "w" })
  -- Not written at the line it was joined into.
  eq(place(), stored)
  child.type_keys("u")
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "x", "Y", "z", "w" })
  eq(place(), stored)
  -- Drawn at its line again: it moves with it.
  child.lua("_G.at('new', 1)")
  child.type_keys("O", "top", "<Esc>")
  eq(place(), moved)
  eq(notes(), {})
end

-- Lower level than e2e: the anchor of a joined line is kept (not drawn again) only while the
-- join stands, a state reached here with J and the store's update, as the input float does.
T["real buffer"]["a kept anchor's sign follows its text and the sign options"] = function()
  open({}, "work.lua")
  child.lua([[
    _G.id = _G.v.store:add({ file = "work.lua", side = " ", start_line = 3, text = "note" }).id
    _G.v.annotator:render()
  ]])
  local function sign()
    for _, m in ipairs(marks("new")) do
      if m.sign ~= vim.NIL then
        return m.sign
      end
    end
  end
  child.lua("_G.at('new', 2)")
  child.type_keys("J")
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "x", "Y z", "w" })
  eq(sign(), h.glyph(0xEA6B))
  -- Its text becomes a question: the question's sign, on the kept anchor.
  child.lua("_G.v.store:update(_G.id, { text = 'why??' }); _G.v.annotator:render()")
  eq(child.lua("return _G.list()"), { { "work.lua", " ", 3, false, "why??" } })
  eq(sign(), h.glyph(0xEB32))
  -- The option changes, the highlight stays: the new sign.
  child.lua("require('duet').setup({ review = { questions = { sign = 'Q!' } } }); _G.v.annotator:render()")
  eq(sign(), "Q!")
  -- The same sign for both: a text that is no longer a question switches the highlight only.
  local function sign_hl()
    return child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.v.annotator.ns, 0, -1, { details = true })) do
        if m[4].sign_text then
          return { vim.trim(m[4].sign_text), m[4].sign_hl_group }
        end
      end
    ]])
  end
  child.lua("require('duet').setup({ review = { annotation_sign = 'Q!', questions = { sign = 'Q!' } } })")
  child.lua("_G.v.annotator:render()")
  eq(sign_hl(), { "Q!", "DuetAnnotationQuestion" })
  child.lua("_G.v.store:update(_G.id, { text = 'note' }); _G.v.annotator:render()")
  eq(sign_hl(), { "Q!", "DuetAnnotation" })
  eq(notes(), {})
end

T["real buffer"]["the marks show in the review's windows only, not in another window of the buffer"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "scoped note")
  local function screen()
    return table.concat(
      vim.tbl_map(function(row)
        return table.concat(row)
      end, child.get_screenshot().text),
      "\n"
    )
  end
  eq(screen():find("scoped note", 1, true) ~= nil, true)
  child.cmd("tabnew")
  child.cmd("edit work.lua")
  eq(screen():find("scoped note", 1, true), nil)
  eq(screen():find(h.glyph(0xEA6B), 1, true), nil)
end

T["real buffer"]["R that finds no changes clears the annotations from the file's own buffer"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "on Y")
  child.lua("_G.buf = vim.api.nvim_get_current_buf()")
  eq(child.lua("return #vim.api.nvim_buf_get_extmarks(_G.buf, _G.v.annotator.ns, 0, -1, {})"), 2)
  child.lua("vim.fn.writefile({ 'x', 'y', 'z' }, 'work.lua')")
  child.lua("_G.v:reload()")
  child.lua("_G.wait(function() return _G.v.files and #_G.v.files == 0 end)")
  eq(child.lua("return #vim.api.nvim_buf_get_extmarks(_G.buf, _G.v.annotator.ns, 0, -1, {})"), 0)
end

-- #617: the panel's keys (f, F, r) after <LocalLeader> need a panel; without one, they are what
-- they were, and the help does not list them.
T["real buffer"]["without a panel, <LocalLeader>f, F and r are the buffer's own, and the help leaves them out"] = function()
  child.lua("vim.g.maplocalleader = ','")
  child.cmd("edit work.lua")
  for _, key in ipairs({ "f", "F", "r" }) do
    child.cmd(("nnoremap <buffer> ,%s <Cmd>let g:own = get(g:, 'own', '') .. '%s'<CR>"):format(key, key))
  end
  child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({}, cb)
    end))
    _G.v = assert(_G.open_view(src, { spec = {}, panel = false }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
  ]])
  child.lua("_G.show(...)", { "work.lua" })
  child.lua("_G.at('new', 1)")
  eq(child.lua("return vim.api.nvim_buf_get_name(0)"), child.lua("return vim.fn.getcwd()") .. "/work.lua")
  child.type_keys(",f", ",F", ",r")
  eq(child.lua("return { vim.g.own, _G.v:panel_window() or false, vim.tbl_count(_G.v.reviewed) }"), { "fFr", false, 0 })
  local help = child.lua("return _G.v:help()")
  eq(
    vim.tbl_filter(function(line)
      return line:find("<LocalLeader>", 1, true) ~= nil
    end, help),
    -- The q of _G.open_view(), the view's owner here.
    {
      "on the file's own buffer: <Tab> <S-Tab> ]a [a, and <LocalLeader> before a A e d @ R ?",
      "  and <LocalLeader> before q",
    }
  )
end

T["real buffer"]["the <LocalLeader> keys go once the review closes, though maplocalleader changed"] = function()
  child.lua("vim.g.maplocalleader = ','")
  child.cmd("edit work.lua")
  child.lua("vim.keymap.set('n', ',a', function() end, { buffer = true, desc = 'mine' })")
  open({}, "work.lua")
  child.lua("_G.buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)")
  child.lua("vim.g.maplocalleader = ';'")
  child.lua("_G.v:close()")
  eq(
    child.lua([[
      return vim.api.nvim_buf_call(_G.buf, function()
        return { vim.fn.maparg(",a", "n", false, true).desc, vim.fn.maparg(",A", "n"), vim.fn.maparg(";a", "n") }
      end)
    ]]),
    { "mine", "", "" }
  )
end

T["real buffer"]["reloading the file from disk does not move the annotations"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 3, { ",a" }, "on z")
  child.lua([[
    vim.fn.writefile({ "x" }, "work.lua")
    vim.cmd("checktime")
    vim.cmd("edit!")
    vim.cmd.doautocmd("TextChanged")
  ]])
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "x" })
  eq(child.lua("return _G.list()"), { { "work.lua", " ", 3, false, "on z" } })
end

T["real buffer"]["two reviews of one buffer keep each other's marks"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "first review")
  child.lua("_G.first = _G.v")
  -- Another review (another store) of the same worktree file, in another tab.
  open({ untracked = true }, "work.lua")
  child.lua("_G.v.annotator:render()")
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.first.renderer:windows().new)
      return #vim.api.nvim_buf_get_extmarks(buf, _G.first.annotator.ns, 0, -1, {})
    ]]),
    2
  )
end

T["real buffer"]["leaving the input for another window cancels it, and keeps Insert mode there"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  child.lua("_G.at('new', 2)")
  child.type_keys(",a", "draft", "<C-o>", "<C-w>p")
  child.lua(
    "_G.wait(function() return #vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end, vim.api.nvim_list_wins()) == 0 end)"
  )
  eq(child.lua("return { _G.focus(), vim.api.nvim_get_mode().mode }"), { "new", "i" })
  eq(child.lua("return _G.list()"), {})
end

T["input"]["e in the old window, on a context line, edits the annotation of that line"] = function()
  open(RANGE, "mod.lua")
  -- Old line 6 (g) is new line 7.
  annotate("new", 7, { "a" }, "on g")
  child.lua("_G.at('old', 6)")
  child.type_keys("e")
  eq(child.lua("return _G.input().lines"), { "on g" })
end

T["input"]["e on the last line edits an annotation drawn there past the end of the file"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  child.lua([[
    _G.v.store:add({ file = "work.lua", side = "+", start_line = 10, text = "far" })
    _G.v.annotator:render()
  ]])
  child.lua("_G.at('new', 4)")
  child.type_keys(",e")
  eq(child.lua("return _G.input().lines"), { "far" })
end

T["render"]["a file's text scrolls into view once, a scroll of the user's stays"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 3, { "A" }, "whole")
  eq(child.lua("return vim.fn.winsaveview().topfill"), 1)
  child.type_keys("gg", "<C-e>")
  eq(child.lua("return vim.fn.winsaveview().topfill"), 0)
  annotate("new", 2, { "a" }, "line")
  child.lua("_G.at('new', 1)")
  eq(child.lua("return { vim.fn.winsaveview().topline, vim.fn.winsaveview().topfill }"), { 1, 0 })
end

T["render"]["the text wraps again when the window is resized"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, ("word "):rep(30))
  -- 80 columns: the new window is 29 wide, the text 23.
  eq(#marks("new")[2].text, 8)
  child.o.columns = 200
  h.wait(function()
    return #marks("new")[2].text < 8
  end)
  -- 200 columns: 79 wide, the text 73.
  eq(#marks("new")[2].text, 3)
end

T["real buffer"]["outside the review's tab, <LocalLeader>a is what it was"] = function()
  child.lua("vim.g.maplocalleader = ','")
  child.lua("vim.keymap.set('n', ',a', function() vim.g.user_a = true end)")
  open({}, "work.lua")
  child.cmd("tabprevious")
  child.cmd("edit work.lua")
  child.type_keys(",a")
  eq(child.lua("return vim.g.user_a"), true)
  eq(child.lua("return _G.list()"), {})
end

-- The store -----------------------------------------------------------------------------

-- Review round 3 -------------------------------------------------------------------------

---The id of the annotation with `text`.
local function id_of(text)
  return child.lua("for _, a in ipairs(_G.v.store:list()) do if a.text == ... then return a.id end end", { text })
end

---Annotations "on Y" at + 2 and "on z" at + 3 of work.lua, then line 2 deleted: "on z" cannot
---move onto the place of "on Y", whose lines are gone.
local function stuck()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  child.lua([[
    _G.v.store:add({ file = "work.lua", side = "+", start_line = 2, text = "on Y" })
    _G.v.store:add({ file = "work.lua", side = "+", start_line = 3, text = "on z" })
    _G.v.annotator:render()
  ]])
  child.lua("_G.at('new', 2)")
  child.type_keys("dd")
end

T["round 3"] = MiniTest.new_set()

---The texts drawn (not hidden) in the new window: `{ row, first line }`.
local function shown_texts()
  return child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.v.annotator.ns, 0, -1, { details = true })) do
      if m[4].virt_lines and not m[4].invalid then
        out[#out + 1] = { m[2], m[4].virt_lines[1][1][1] }
      end
    end
    return out
  ]])
end

T["round 3"]["a stuck annotation warns once, not on each edit"] = function()
  stuck()
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 2, false, "on Y" }, { "work.lua", "+", 3, false, "on z" } })
  child.lua("_G.at('new', 1)")
  child.type_keys("A", "!", "<Esc>")
  child.type_keys("A", "?", "<Esc>")
  eq(#notes(), 1)
  eq(notes()[1].level, vim.log.levels.WARN)
end

T["round 3"]["a stuck annotation shows its new text, and is drawn at its place once saved again"] = function()
  stuck()
  child.lua("_G.v.store:update(..., { text = 'changed' }); _G.v.annotator:render()", { id_of("on z") })
  -- Kept where the edit put it (row 1, with "z"), with the new text.
  eq(shown_texts(), { { 1, "  " .. h.glyph(0xEA6B) .. " changed" } })
  -- Edited with e: saved at its stored line (3), and drawn there.
  child.lua("_G.at('new', 2)")
  child.type_keys(",e", "A", "!", "<C-s>")
  eq(child.lua("return _G.list()[2]"), { "work.lua", "+", 3, false, "changed!" })
  eq(shown_texts(), { { 2, "  " .. h.glyph(0xEA6B) .. " changed!" } })
end

T["round 3"]["deleting the last line of a range shortens it, and its text shows on the line before"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 1, { "V", "j", ",a" }, "x and Y")
  child.lua("_G.at('new', 2)")
  child.type_keys("dd")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 1, false, "x and Y" } })
  eq(shown_texts(), { { 0, "  " .. h.glyph(0xEA6B) .. " x and Y" } })
end

T["round 3"]["an edit saved after the file moved it changes it where it is now, no duplicate"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 4, { ",a" }, "on w")
  child.lua("_G.at('new', 4)")
  child.type_keys(",e")
  child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "top" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  ]])
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 5, false, "on w" } })
  child.type_keys("A", "!", "<C-s>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 5, false, "on w!" } })
end

T["round 3"]["a new one saved after another moved onto its place replaces nothing; the input opens again"] = function()
  child.lua("vim.g.maplocalleader = ','")
  open({}, "work.lua")
  annotate("new", 2, { ",a" }, "on Y")
  child.lua("_G.at('new', 4)")
  child.type_keys(",a", "on w")
  -- While the input is open, "on Y" moves onto line 4 (as a reload or another editor may).
  child.lua("_G.v.store:update(..., { start_line = 4 }); _G.v.annotator:render()", { id_of("on Y") })
  local before = #notes()
  child.type_keys("<C-s>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 4, false, "on Y" } })
  local got = notes()
  eq({ #got - before, got[#got].level, got[#got].msg }, {
    1,
    vim.log.levels.ERROR,
    "[duet] review: another annotation moved onto work.lua:4 (+): not saved",
  })
  local input = child.lua("return _G.input()")
  eq({ input.lines, input.float }, { { "on w" }, true })
  -- Cancelled, nothing changes.
  child.type_keys("<Esc>")
  eq(child.lua("return _G.list()"), { { "work.lua", "+", 4, false, "on Y" } })
end

T["round 3"]["the text wraps to the window's text area, without the number column"] = function()
  child.o.columns = 200
  open(RANGE, "mod.lua")
  -- A word as wide as the text area after "  <sign> " (the window less its sign and fold columns).
  local room = child.lua([[
    local info = vim.fn.getwininfo(_G.v.renderer:windows().new)[1]
    return info.width - info.textoff - 5
  ]])
  annotate("new", 2, { "a" }, ("x"):rep(room))
  eq(#marks("new")[2].text, 1)
  child.lua("vim.wo[_G.v.renderer:windows().new].number = true; _G.v.annotator:render()")
  eq(#marks("new")[2].text, 2)
end

T["round 3"]["e and d on the first line choose between the line's annotation and the file's"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 1, { "a" }, "on a")
  annotate("new", 3, { "A" }, "file")
  child.lua([[
    _G.pick = 2
    vim.ui.select = function(items, opts, cb)
      _G.asked = { prompt = opts.prompt, items = vim.tbl_map(opts.format_item, items) }
      cb(items[_G.pick])
    end
  ]])
  child.lua("_G.at('new', 1)")
  child.type_keys("e")
  eq(
    child.lua("return _G.asked"),
    { prompt = "Which annotation?", items = { "mod.lua:1 ( ) on a", "mod.lua (file-level) file" } }
  )
  eq(child.lua("return _G.input().lines"), { "file" })
  child.type_keys("<Esc>")
  child.lua("_G.pick = 1")
  child.type_keys("d")
  eq(child.lua("return _G.list()"), { { "mod.lua", "file", false, false, "file" } })
end

T["store"] = MiniTest.new_set()

T["store"]["closing the review saves the annotations; opening it again shows them"] = function()
  open(RANGE, "mod.lua")
  annotate("new", 2, { "a" }, "kept")
  local path = child.lua("return _G.v.store:path()")
  child.lua("_G.v:close()")
  eq(child.lua("return vim.uv.fs_stat(...) ~= nil", { path }), true)
  -- Another editor's view of the file: a store opened anew reads it.
  child.lua("require('duet.review.store').Store.new(vim.fn.fnamemodify(..., ':t:r')):close()", { path })
  open(RANGE, "mod.lua")
  eq(child.lua("return _G.list()"), { { "mod.lua", "+", 2, false, "kept" } })
  eq(#marks("new"), 2)
end

T["store"]["without a store, the keys say why"] = function()
  -- A store whose file cannot be read.
  child.lua([[
    require("duet.review.store").Store.new = function()
      return nil, "store: cannot read x.json: malformed store"
    end
  ]])
  open(RANGE, "mod.lua")
  eq(child.lua("return _G.v.annotator"), vim.NIL)
  child.lua("_G.at('new', 2)")
  child.type_keys("a")
  local got = notes()
  eq(#got, 1)
  eq(got[1].msg, "[duet] review: annotations are unavailable: store: cannot read x.json: malformed store")
end

return T
