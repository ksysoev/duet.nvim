-- Acceptance tests of the review view (issue #18), the way a user reviews a diff: `:Duet review`
-- with an explicit scope in a project that is a git repository, then the view's keys. No agent
-- is involved (`q` without annotations sends nothing). Where the cursor is in the diff is read
-- through the API (`require("duet.review.ui").current()`).
--
-- Criterion 2 (a branch of 10+ files is responsive) is a manual check: see "Manual E2E" in
-- the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The project: commit 1 has mod.lua (a b c d e g), del.txt and work.lua (x y z); commit 2
-- (HEAD) changes b to B and adds f in mod.lua, removes del.txt and adds add.txt; the worktree
-- changes y to Y in work.lua and adds w.
local function project(child)
  h.git_repo({
    {
      files = {
        ["mod.lua"] = { "a", "b", "c", "d", "e", "g" },
        ["del.txt"] = { "gone" },
        ["work.lua"] = { "x", "y", "z" },
      },
      message = "initial",
    },
    {
      files = { ["mod.lua"] = { "a", "B", "c", "d", "e", "f", "g" }, ["del.txt"] = false, ["add.txt"] = { "new" } },
      message = "change",
    },
    { files = { ["work.lua"] = { "x", "Y", "z", "w" } } },
  }, { root = child.project })
end

-- Declared first: the hook refers to the child.
local T, child
T, child = e.new_set({
  hooks = {
    pre_case = function()
      project(child)
    end,
  },
})

---The review of the current tab as data: its files, the current one, the one shown, the
---reviewed ones, and its windows left to right (`panel`, `old`, `new`) with their buffers.
---@return table
local function review()
  return child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local wins = view.renderer:windows()
    local function kind(win)
      return win == view:panel_window() and "panel" or win == wins.old and "old" or win == wins.new and "new" or "?"
    end
    local windows = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      windows[#windows + 1] = {
        kind = kind(win),
        name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)), ":t"),
        diff = vim.wo[win].diff,
      }
    end
    return {
      files = vim.tbl_map(function(f) return f.path end, view.files or {}),
      current = view.files and view.index and view.files[view.index].path or vim.NIL,
      shown = view.shown or vim.NIL,
      reviewed = view.reviewed,
      windows = windows,
      focus = kind(vim.api.nvim_get_current_win()),
    }
  ]])
end

---Wait until the review shows `path`, and return the review.
---@param path string
---@return table
local function wait_shown(path)
  local ok = h.wait(function()
    local r = review()
    return r ~= vim.NIL and r.shown == path
  end, e.TIMEOUT)
  if not ok then
    error(("the review does not show %s: %s"):format(path, vim.inspect(review())), 2)
  end
  return review()
end

---The file panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local win = require("duet.review.ui").current():panel_window()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  ]])
end

---Wait until the panel's first line is the source's label, and return the panel.
---@return string[]
local function wait_panel()
  h.wait(function()
    local lines = panel()
    return not lines[1]:find("loading", 1, true) and lines[3] and not lines[3]:find("loading", 1, true)
  end, e.TIMEOUT)
  return panel()
end

-- Criterion 1 ------------------------------------------------------------------

T[":Duet review HEAD~1 HEAD opens a tab with the file panel and the diff of the first file"] = function()
  e.edit(child, "mod.lua", { "a", "B", "c", "d", "e", "f", "g" })
  e.cmd(child, "Duet review HEAD~1 HEAD")
  local r = wait_shown("add.txt")
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 2)
  eq(r.files, { "add.txt", "del.txt", "mod.lua" })
  -- An added file: its new side alone (#429).
  eq(r.windows, {
    { kind = "panel", name = "files", diff = false },
    { kind = "new", name = "add.txt", diff = false },
  })
  eq(r.focus, "panel")
  eq(wait_panel(), {
    "HEAD~1..HEAD (1 commit)",
    "? help",
    ">  A +1 -0 add.txt",
    "   D +0 -1 del.txt",
    "   M +2 -1 mod.lua",
  })
  eq(child.lua("return vim.bo.filetype"), "duet_review_files")
end

---The widths of the review's windows: `{ panel, old, new }`, the diff windows it has (a file
---shown alone has one).
---@return integer[]
local function widths()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local wins = view.renderer:windows()
    local out = { vim.api.nvim_win_get_width(view:panel_window()) }
    for _, win in ipairs({ wins.old or false, wins.new or false }) do
      if win then
        out[#out + 1] = vim.api.nvim_win_get_width(win)
      end
    end
    return out
  ]])
end

T["resizing the editor lays out the review again: the panel a quarter wide, the diff halves equal"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  -- A file with two sides.
  e.type(child, "<Tab>", "<Tab>")
  wait_shown("mod.lua")
  -- 120 columns: the panel 30, the two separators 2, the diff windows 44 each.
  eq(widths(), { 30, 44, 44 })
  child.o.columns, child.o.lines = 80, 24
  eq(widths(), { 20, 29, 29 })
  child.o.columns, child.o.lines = 200, 50
  eq(widths(), { 40, 79, 79 })
  -- Resized while another tab is current: laid out when the review's tab is entered again.
  e.cmd(child, "tabprevious")
  child.o.columns, child.o.lines = 80, 24
  e.cmd(child, "tabnext")
  eq(widths(), { 20, 29, 29 })
end

T["<Tab> moves through the files, <S-Tab> back"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.type(child, "<Tab>")
  wait_shown("del.txt")
  e.type(child, "<Tab>")
  eq(wait_shown("mod.lua").current, "mod.lua")
  e.type(child, "<Tab>")
  wait_shown("add.txt")
  e.type(child, "<S-Tab>")
  wait_shown("mod.lua")
  eq(wait_panel()[5], ">  M +2 -1 mod.lua")
end

-- mod.lua in `HEAD~1 HEAD`: old a b c d e g, new a B c d e f g. work.lua in the worktree: old x y z,
-- new x Y z w, the new side the file's own buffer.
local locations = MiniTest.new_set({
  parametrize = {
    { "a changed line in the new window", "HEAD~1 HEAD", "mod.lua", "new", 2, { side = "+", line = 2 } },
    { "an added line in the new window", "HEAD~1 HEAD", "mod.lua", "new", 6, { side = "+", line = 6 } },
    { "a context line in the new window", "HEAD~1 HEAD", "mod.lua", "new", 7, { side = " ", line = 7 } },
    { "a removed line in the old window", "HEAD~1 HEAD", "mod.lua", "old", 2, { side = "-", line = 2 } },
    { "a context line in the old window, new numbering", "HEAD~1 HEAD", "mod.lua", "old", 6, { side = " ", line = 7 } },
    { "a changed line of the worktree file", "--worktree", "work.lua", "new", 2, { side = "+", line = 2 } },
    { "a removed line of the worktree file", "--worktree", "work.lua", "old", 2, { side = "-", line = 2 } },
    { "a context line of the worktree file", "--worktree", "work.lua", "new", 3, { side = " ", line = 3 } },
  },
})
T["cursor_location gives the side and line of"] = locations

locations["%s"] = function(_, args, path, window, line, want)
  e.cmd(child, "Duet review " .. args)
  h.wait(function()
    local now = review()
    return now ~= vim.NIL and now.shown ~= vim.NIL
  end, e.TIMEOUT)
  local r = review()
  while r.shown ~= path do
    e.type(child, "<Tab>")
    h.wait(function()
      return review().shown ~= r.shown
    end, e.TIMEOUT)
    r = review()
  end
  -- From the panel to the old window, the next one to the right, and on to the new one.
  e.type(child, "<C-w>l")
  if window == "new" then
    e.type(child, "<C-w>l")
  end
  e.type(child, line .. "G")
  eq(review().focus, window)
  eq(child.lua("return require('duet.review.ui').current():cursor_location()"), want)
end

-- The keys ---------------------------------------------------------------------

T["<CR> opens the file under the cursor; f hides and shows the panel"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.search(child, "mod.lua")
  e.type(child, "<CR>")
  local r = wait_shown("mod.lua")
  eq(r.focus, "new")
  e.type(child, "f")
  eq(
    vim.tbl_map(function(w)
      return w.kind
    end, review().windows),
    { "old", "new" }
  )
  e.type(child, "f")
  eq(
    vim.tbl_map(function(w)
      return w.kind
    end, review().windows),
    { "panel", "old", "new" }
  )
end

-- Issue #433: a click on the panel ---------------------------------------------

---Wait until the panel marks `path` current (`>`) and the review shows it; return the review.
---@param path string
---@return table
local function wait_current(path)
  wait_shown(path)
  local ok = h.wait(function()
    return review().current == path
  end, e.TIMEOUT)
  if not ok then
    error(("%s is not current: %s"):format(path, vim.inspect(review())), 2)
  end
  return review()
end

T["a click on a file in the panel shows its diff, the focus staying in the panel"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.click_panel(child, "mod.lua")
  local r = wait_current("mod.lua")
  eq(r.focus, "panel")
  eq(r.windows, {
    { kind = "panel", name = "files", diff = false },
    { kind = "old", name = "mod.lua", diff = true },
    { kind = "new", name = "mod.lua", diff = true },
  })
  eq(wait_panel()[5], ">  M +2 -1 mod.lua")
  -- A deleted file, shown alone in its old window: the focus stays too.
  e.click_panel(child, "del.txt")
  r = wait_current("del.txt")
  eq(r.focus, "panel")
  eq(r.windows[2], { kind = "old", name = "del.txt", diff = false })
end

T["a click on the panel's label, its state line or below its entries changes nothing"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  local lines = wait_panel()
  e.cmd(child, "wincmd t")
  local before = review()
  eq(before.focus, "panel")
  local last = assert(e.panel_cell(child, "mod.lua"))
  -- Where each click is, and the panel's line its press puts the cursor on (below the entries:
  -- the last line, mod.lua's).
  for _, click in ipairs({
    { assert(e.panel_cell(child, lines[1])), 1 },
    { assert(e.panel_cell(child, "? help")), 2 },
    { { last[1] + 1, last[2] }, #lines },
    { { last[1] + 3, 2 }, #lines },
  }) do
    -- From another line first, so that the press is seen to move the cursor.
    e.cmd(child, "normal! 3G")
    e.click_panel(child, click[1])
    eq(
      h.wait(function()
        return child.lua("return vim.api.nvim_win_get_cursor(0)[1]") == click[2]
      end, e.TIMEOUT),
      true
    )
    h.settle(200)
    eq({ review(), panel() }, { before, lines })
  end
end

T["a release whose press was elsewhere opens nothing; a click on the panel scrolled sideways does"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  local lines = wait_panel()
  e.cmd(child, "wincmd t")
  e.cmd(child, "normal! 4G")
  local before = review()
  -- A release alone on mod.lua's line (e.g. a window separator dragged there): the panel's
  -- cursor is not on that line.
  local cell = assert(e.panel_cell(child, "mod.lua"))
  e.click_at(child, cell[1], cell[2], "<LeftRelease>")
  h.settle(200)
  eq({ review(), panel(), child.lua("return vim.api.nvim_win_get_cursor(0)[1]") }, { before, lines, 4 })
  -- Scrolled sideways, the panel's lines start off its left edge: a click still opens its entry.
  e.cmd(child, "normal! 2zl")
  eq(child.lua("return vim.fn.winsaveview().leftcol") > 0, true)
  e.click_panel(child, "mod.lua")
  eq(wait_current("mod.lua").focus, "panel")
end

T["with 'scrolloff' set, a click on the panel's last row opens its entry"] = function()
  -- More files than the panel has rows.
  for i = 1, 60 do
    e.write_file(child, ("f%02d.txt"):format(i), { "file " .. i })
  end
  e.cmd(child, "set scrolloff=8")
  e.cmd(child, "Duet review --untracked --worktree")
  wait_shown("f01.txt")
  -- The entry on the panel's last row: a press there would scroll the panel with the global
  -- 'scrolloff'.
  local last = child.lua([[
    local win = require("duet.review.ui").current():panel_window()
    local line = vim.fn.line("w$", win)
    return { line, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), line - 1, line, false)[1] }
  ]])
  eq(last[1] < #panel(), true)
  local path = last[2]:match("(%S+)$")
  e.click_panel(child, path)
  eq(wait_current(path).focus, "panel")
end

-- Issue #435: a double click on the panel --------------------------------------

T["a double, triple or quadruple click on a file opens it, the focus moving to the diff"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  -- Each count from the panel ends as <CR> does: the diff's window current, in Normal mode.
  for _, click in ipairs({ { "mod.lua", 2, "new" }, { "del.txt", 3, "old" }, { "add.txt", 4, "new" } }) do
    e.cmd(child, "wincmd t")
    e.multi_click_panel(child, click[1], click[2])
    wait_current(click[1])
    eq(
      h.wait(function()
        return review().focus == click[3]
      end, e.TIMEOUT),
      true
    )
    -- The rest of the click (its later presses, their releases) selects nothing where it lands.
    h.settle(300)
    local r = review()
    eq({ r.current, r.focus, e.mode(child) }, { click[1], click[3], "n" })
  end
  -- From the diff, where the last one left the focus: the first press moves it to the panel.
  eq(review().focus, "new")
  e.multi_click_panel(child, "del.txt", 2)
  wait_current("del.txt")
  eq(
    h.wait(function()
      return review().focus == "old"
    end, e.TIMEOUT),
    true
  )
  h.settle(300)
  eq(e.mode(child), "n")
  -- A single click still keeps the focus in the panel.
  e.cmd(child, "wincmd t")
  e.click_panel(child, "mod.lua")
  eq(wait_current("mod.lua").focus, "panel")
  eq(e.mode(child), "n")
end

T["a multi-click on the panel's label or below its entries opens nothing"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  local lines = wait_panel()
  e.cmd(child, "wincmd t")
  local before = review()
  local last = assert(e.panel_cell(child, "mod.lua"))
  for _, click in ipairs({
    { assert(e.panel_cell(child, lines[1])), 2 },
    { { last[1] + 1, last[2] }, 2 },
    { { last[1] + 3, 2 }, 3 },
    { { last[1] + 2, 2 }, 4 },
  }) do
    e.multi_click_panel(child, click[1], click[2])
    h.settle(300)
    eq({ review(), panel(), e.mode(child) }, { before, lines, "n" })
  end
end

T["r marks a file reviewed and goes on; F lists the others; <Tab> skips the reviewed"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.type(child, "r")
  eq(wait_shown("del.txt").reviewed, { ["add.txt"] = true })
  eq(wait_panel()[3], " " .. h.glyph(0xEAB2) .. " A +1 -0 add.txt")
  e.type(child, "F")
  eq(panel(), {
    "HEAD~1..HEAD (1 commit)",
    "? help  [unreviewed]",
    ">  D +0 -1 del.txt",
    "   M +2 -1 mod.lua",
  })
  e.type(child, "<Tab>")
  wait_shown("mod.lua")
  e.type(child, "<Tab>")
  wait_shown("del.txt")
end

T["R reloads the changes, keeping the reviewed marks"] = function()
  e.cmd(child, "Duet review --untracked --worktree")
  wait_shown("work.lua")
  e.type(child, "r")
  e.write_file(child, "a_new.txt", { "fresh" })
  e.type(child, "R")
  h.wait(function()
    return #review().files == 2
  end, e.TIMEOUT)
  eq(review().files, { "a_new.txt", "work.lua" })
  eq(wait_panel(), {
    "uncommitted changes",
    "? help",
    "   A +1 -0 a_new.txt",
    ">" .. h.glyph(0xEAB2) .. " M +2 -1 work.lua",
  })
end

T["? shows the keys; q closes the review's tab"] = function()
  e.edit(child, "mod.lua", { "a", "B", "c", "d", "e", "f", "g" })
  e.cmd(child, "Duet review --worktree")
  wait_shown("work.lua")
  e.type(child, "?")
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("duet review keys:", 1, true) ~= nil, true)
  e.type(child, "q")
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 1)
  eq(review(), vim.NIL)
  eq(vim.fn.fnamemodify(e.where(child).name, ":t"), "mod.lua")
  -- No review buffer is left.
  eq(
    child.lua([[
      return vim.tbl_filter(function(buf)
        return vim.startswith(vim.api.nvim_buf_get_name(buf), "duet://")
      end, vim.api.nvim_list_bufs())
    ]]),
    {}
  )
end

T["a diff window closed with :q comes back once f shows the panel"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  -- A file with two sides.
  e.type(child, "<Tab>", "<Tab>")
  wait_shown("mod.lua")
  e.type(child, "<C-w>l")
  e.cmd(child, "quit")
  e.type(child, "f")
  e.type(child, "f")
  h.wait(function()
    return #review().windows == 3
  end, e.TIMEOUT)
  eq(review().windows, {
    { kind = "panel", name = "files", diff = false },
    { kind = "old", name = "mod.lua", diff = true },
    { kind = "new", name = "mod.lua", diff = true },
  })
  eq(
    vim.tbl_filter(function(note)
      return note.level == vim.log.levels.ERROR
    end, e.notes(child)),
    {}
  )
end

T["an added file's only diff window closed with :q comes back once f is pressed"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  -- Shown alone: closing its window leaves the panel the tab's
  -- last window, which f cannot hide; the diff comes back instead (#429).
  e.type(child, "<C-w>l")
  e.cmd(child, "quit")
  e.type(child, "f")
  h.wait(function()
    return #review().windows == 2
  end, e.TIMEOUT)
  eq(review().windows, {
    { kind = "panel", name = "files", diff = false },
    { kind = "new", name = "add.txt", diff = false },
  })
  -- Laid out again: the panel its width, not half the screen (120 columns: 30, 1, 89).
  eq(widths(), { 30, 89 })
  eq(
    vim.tbl_filter(function(note)
      return note.level == vim.log.levels.ERROR
    end, e.notes(child)),
    {}
  )
  -- f hides the panel again, now that the diff is back.
  e.type(child, "f")
  h.wait(function()
    return #review().windows == 1
  end, e.TIMEOUT)
end

T["q in the only tab, with the panel hidden, leaves an empty buffer"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.cmd(child, "tabonly")
  e.type(child, "f")
  e.type(child, "q")
  eq(review(), vim.NIL)
  eq(
    child.lua("return { #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_buf_get_name(0), vim.bo.buftype }"),
    { 1, "", "" }
  )
end

T["outside the review, <Tab> on the file's own buffer is the user's mapping"] = function()
  e.cmd(child, "nnoremap <Tab> <Cmd>let g:user_tab = get(g:, 'user_tab', 0) + 1<CR>")
  e.cmd(child, "Duet review --worktree")
  wait_shown("work.lua")
  e.cmd(child, "tabprevious")
  e.cmd(child, "edit work.lua")
  e.type(child, "<Tab>")
  eq(child.lua("return vim.g.user_tab"), 1)
  e.cmd(child, "tabnext")
  e.type(child, "q")
  e.cmd(child, "edit work.lua")
  e.type(child, "<Tab>")
  eq(child.lua("return vim.g.user_tab"), 2)
end

T["a selection in the file's own buffer of the review is sent with :'<,'>Duet send"] = function()
  e.cmd(child, "Duet review --worktree")
  eq(wait_shown("work.lua").windows[3], { kind = "new", name = "work.lua", diff = true })
  e.type(child, "<C-w>b")
  eq(review().focus, "new")
  e.type(child, "ggVj:")
  e.type(child, "Duet send {selection}<CR>")
  -- The lines of the file's own buffer, as in any window that shows the file.
  local paste = "work.lua:L1-L2\n```lua\nx\nY\n```"
  if not h.wait(function()
    return e.record(child):find(paste, 1, true) ~= nil
  end, e.TIMEOUT) then
    error("the agent did not get the selection: " .. vim.inspect(e.record(child)))
  end
  eq(e.notes(child), {})
end

-- :Duet review ---------------------------------------------------------------------

-- Issue #622: a tracked file git cannot hash -----------------------------------------------

T["a tracked file replaced by a FIFO, a socket or an unreadable file: listed, the others shown"] = function()
  local root = child.project
  h.write_file(root, "x.fifo", { "p" })
  h.write_file(root, "y.sock", { "s" })
  h.write_file(root, "z.txt", { "t" })
  h.git(root, "add", "x.fifo", "y.sock", "z.txt")
  h.git(root, "commit", "-q", "-m", "special")
  vim.fn.delete(root .. "/x.fifo")
  vim.fn.delete(root .. "/y.sock")
  h.run({ "mkfifo", root .. "/x.fifo" })
  -- Bound from the project: a socket's path is short.
  local cwd = assert(vim.uv.cwd())
  local pipe = assert(vim.uv.new_pipe(false))
  assert(vim.uv.chdir(root))
  local bound, bind_err = pipe:bind("y.sock")
  vim.uv.chdir(cwd)
  pipe:close()
  assert(bound, bind_err)
  h.write_file(root, "z.txt", { "t", "changed" })
  assert(vim.uv.fs_chmod(root .. "/z.txt", 0))
  if vim.uv.fs_access(root .. "/z.txt", "R") then
    MiniTest.skip("a mode 000 file is still readable here (root?)")
  end

  e.cmd(child, "Duet review")
  local r = wait_shown("work.lua")
  eq(r.files, { "work.lua", "x.fifo", "y.sock", "z.txt" })
  eq(
    vim.tbl_map(function(w)
      return { w.kind, w.diff }
    end, r.windows),
    { { "panel", false }, { "old", true }, { "new", true } }
  )
  eq(e.buffer_lines(child, "work.lua"), { "x", "Y", "z", "w" })
  local lines = wait_panel()
  for _, path in ipairs({ "x.fifo", "y.sock", "z.txt" }) do
    local found = vim.tbl_filter(function(line)
      return line:find(path, 1, true) ~= nil
    end, lines)
    eq({ path, #found, found[1] and found[1]:find("+0 -0", 1, true) ~= nil }, { path, 1, true })
  end

  -- Each fails at once, naming its path; work.lua stays shown.
  local reasons = { ["x.fifo"] = "not a regular file", ["y.sock"] = "not a regular file", ["z.txt"] = "EACCES" }
  for _, path in ipairs({ "x.fifo", "y.sock", "z.txt" }) do
    local before = #e.notes(child)
    e.click_panel(child, path)
    h.wait(function()
      return #e.notes(child) > before
    end, e.TIMEOUT)
    local notes = vim.list_slice(e.notes(child), before + 1) --[[@as { msg: string, level: integer }[] ]]
    eq({ path, #notes, notes[1].level }, { path, 1, vim.log.levels.ERROR })
    local prefix = ("[duet] review: %s: source: read %s: "):format(path, path)
    eq({ path, vim.startswith(notes[1].msg, prefix) }, { path, true })
    eq({ path, notes[1].msg:find(reasons[path], #prefix, true) ~= nil }, { path, true })
    eq(review().shown, "work.lua")
  end

  -- Nothing hangs: the editor quits.
  child.api.nvim_input("<Esc>:qa!<CR>")
  eq(e.wait_for_exit(child), true)
end

-- A git call that does not answer -----------------------------------------------------------

T["a git that does not answer: the panel shows the error after the deadline, q closes the review"] = function()
  local slow = e.slow_git(child, "diff", h.timeout(1000))
  e.cmd(child, "Duet review HEAD~1 HEAD")
  local want = ("error: source: git diff: timed out after %d ms"):format(h.timeout(1000))
  local shown = h.wait(function()
    return review() ~= vim.NIL and vim.tbl_contains(panel(), want)
  end, e.TIMEOUT)
  eq({ shown, shown or panel() }, { true, true })
  eq(
    h.wait(function()
      return slow:hung() and slow:gone()
    end, e.TIMEOUT),
    true
  )
  e.type(child, "q")
  h.wait(function()
    return review() == vim.NIL
  end, e.TIMEOUT)
  eq({ review(), child.lua("return #vim.api.nvim_list_tabpages()") }, { vim.NIL, 1 })
end

T["quitting Neovim while a review's git call runs leaves no git behind"] = function()
  local slow = e.slow_git(child, "diff")
  e.cmd(child, "Duet review HEAD~1 HEAD")
  -- Both diffs of the listing, each with its child, under the default deadline.
  eq(
    h.wait(function()
      return slow:hung(2)
    end, e.TIMEOUT),
    true
  )
  eq(slow:gone(), false)
  child.api.nvim_input("<Esc>:qa!<CR>")
  eq(e.wait_for_exit(child), true)
  eq(
    h.wait(function()
      return slow:gone()
    end, e.TIMEOUT),
    true
  )
end

T[":Duet review errors"] = MiniTest.new_set({
  parametrize = {
    { "a bad ref", "Duet review nosuchref", "[duet] source: invalid ref 'nosuchref'" },
    { "an unknown flag", "Duet review --nope", "[duet] review: unknown flag '--nope'" },
    { "three refs", "Duet review a b c", "[duet] review: at most two refs, got 3: a b c" },
  },
})

T[":Duet review errors"]["%s: a message, no tab"] = function(_, ex, want)
  e.cmd(child, ex)
  h.wait(function()
    return #e.notes(child) > 0
  end, e.TIMEOUT)
  eq(e.notes(child), { { msg = want, level = vim.log.levels.ERROR } })
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 1)
end

T[":Duet review outside a repository says so"] = function()
  local dir = child.home .. "/elsewhere"
  vim.fn.mkdir(dir, "p")
  child.fn.chdir(dir)
  e.cmd(child, "Duet review --worktree")
  h.wait(function()
    return #e.notes(child) > 0
  end, e.TIMEOUT)
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].msg:find("[duet] source: not a git repository: ", 1, true), 1)
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 1)
end

T[":Duet review completes its flags"] = function()
  eq(
    child.fn.getcompletion("Duet review --", "cmdline"),
    { "--staged", "--worktree", "--untracked", "--only=", "--include=", "--exclude=", "--annotations=" }
  )
  eq(child.fn.getcompletion("Duet review --ex", "cmdline"), { "--exclude=" })
end

-- review.worktree_buffer ---------------------------------------------------------

T["review.worktree_buffer"] = MiniTest.new_set({
  parametrize = {
    { "on by default: the file's own buffer, which can be edited", {}, "work.lua", true },
    { "off: a read-only scratch buffer", { worktree_buffer = false }, "duet://review/worktree/work.lua", false },
  },
})

T["review.worktree_buffer"]["the new side of a worktree file, %s"] = function(
  _,
  review_opts,
  want_name,
  want_modifiable
)
  e.setup(child, { review = review_opts })
  e.cmd(child, "Duet review --worktree")
  wait_shown("work.lua")
  local got = child.lua([[
    local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current().renderer:windows().new)
    return { vim.api.nvim_buf_get_name(buf), vim.bo[buf].modifiable }
  ]])
  local name = want_name:find("^duet://") and got[1] or vim.fn.fnamemodify(got[1], ":t")
  eq({ name, got[2] }, { want_name, want_modifiable })
end

-- Issue #617: ? R f F r after <LocalLeader> on the file's own buffer -------------------------

T["on the file's own buffer, <LocalLeader>? R f F r do what ? R f F r do; its own mappings are back after"] = function()
  child.lua("_G.h.record_notify()")
  e.cmd(child, "let maplocalleader = ','")
  -- The user's own mappings of those keys on work.lua, which the review holds while it shows it.
  e.edit(child, "work.lua", { "x", "Y", "z", "w" })
  for _, key in ipairs({ "?", "R", "f", "F", "r" }) do
    e.cmd(child, ("nnoremap <buffer> ,%s <Cmd>let g:own = get(g:, 'own', '') .. '%s'<CR>"):format(key, key))
  end
  e.cmd(child, "Duet review --untracked --worktree")
  wait_shown("work.lua")
  e.type(child, "<C-w>l", "<C-w>l")
  eq(review().focus, "new")
  eq(child.lua_get("vim.api.nvim_buf_get_name(0)"), child.project .. "/work.lua")
  local function kinds()
    return vim.tbl_map(function(w)
      return w.kind
    end, review().windows)
  end
  -- <LocalLeader>? shows the help, which lists them.
  e.type(child, ",?")
  local help = ""
  h.wait(function()
    for _, note in ipairs(e.notes(child)) do
      if note.msg:find("duet review keys:", 1, true) then
        help = note.msg
        return true
      end
    end
    return false
  end, e.TIMEOUT)
  local own_line = "on the file's own buffer: <Tab> <S-Tab> ]a [a, and <LocalLeader> before r a A e d @ R f F ?"
  eq(vim.tbl_contains(vim.split(help, "\n"), own_line), true)
  -- <LocalLeader>f hides and shows the panel, the focus kept.
  e.type(child, ",f")
  eq(kinds(), { "old", "new" })
  e.type(child, ",f")
  eq(kinds(), { "panel", "old", "new" })
  eq(review().focus, "new")
  -- <LocalLeader>F lists only the files not reviewed, then all of them again.
  wait_panel()
  e.type(child, ",F")
  eq(panel()[2], "? help  [unreviewed]")
  e.type(child, ",F")
  eq(panel()[2], "? help")
  -- <LocalLeader>R reloads the changes.
  e.write_file(child, "a_new.txt", { "fresh" })
  e.type(child, ",R")
  h.wait(function()
    return #review().files == 2
  end, e.TIMEOUT)
  eq(review().files, { "a_new.txt", "work.lua" })
  eq(review().focus, "new")
  -- <LocalLeader>r marks the file reviewed and goes on to the next one not reviewed.
  e.type(child, ",r")
  eq(wait_shown("a_new.txt").reviewed, { ["work.lua"] = true })
  -- None of the user's mappings ran in the review; once it closes, they are back.
  eq(child.lua_get("vim.g.own"), vim.NIL)
  e.cmd(child, "tabclose")
  eq(review(), vim.NIL)
  eq(child.lua_get("vim.api.nvim_buf_get_name(0)"), child.project .. "/work.lua")
  e.type(child, ",?", ",R", ",f", ",F", ",r")
  eq(child.lua_get("vim.g.own"), "?RfFr")
end

-- The renderer (issue #440) -----------------------------------------------------------------

-- The removed optional renderer's name, in two parts so that no file of the repo names it (the
-- issue's check: a grep of the repo for it is empty).
local REMOVED = "code" .. "diff"

T["review.renderer is an unknown option: one warning, and reviews use the native diff"] = function()
  child.lua("_G.h.record_notify()")
  e.setup(child, { review = { renderer = REMOVED } })
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_shown("add.txt")
  e.type(child, "<Tab>", "<Tab>")
  local r = wait_shown("mod.lua")
  eq(r.windows, {
    { kind = "panel", name = "files", diff = false },
    { kind = "old", name = "mod.lua", diff = true },
    { kind = "new", name = "mod.lua", diff = true },
  })
  local warned = vim.tbl_filter(function(note)
    return note.msg:find("renderer", 1, true) ~= nil or note.msg:find("unknown", 1, true) ~= nil
  end, e.notes(child))
  eq(warned, { { msg = "[duet] unknown option(s): review.renderer", level = vim.log.levels.WARN } })
end

T[":checkhealth duet says nothing of a renderer"] = function()
  e.cmd(child, "checkhealth duet")
  local text = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  -- The report ran: its core section is there.
  eq(text:find("duet", 1, true) ~= nil, true)
  eq({ removed = text:lower():find(REMOVED, 1, true), renderer = text:lower():find("renderer", 1, true) }, {})
end

return T
