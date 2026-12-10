-- Acceptance tests of the annotations of a review (issue #19), the way a user annotates a
-- diff: `:Duet review` in a git project, then the review's keys and the annotation's input. No
-- agent is involved: a review is closed with its tab, which keeps its annotations. The
-- annotations are read through the API (`require("duet.review.ui").current().store`).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The project: commit 1 has mod.lua (a b c d e g), hunk.lua (h1 … h4) and work.lua (x y z);
-- commit 2 (HEAD) changes b to B and adds f in mod.lua, changes h2 and h3 in hunk.lua and
-- adds add.txt; the worktree changes y to Y in work.lua and adds w.
local function project(child)
  h.git_repo({
    {
      files = {
        ["mod.lua"] = { "a", "b", "c", "d", "e", "g" },
        ["hunk.lua"] = { "h1", "h2", "h3", "h4" },
        ["work.lua"] = { "x", "y", "z" },
      },
      message = "initial",
    },
    {
      files = {
        ["mod.lua"] = { "a", "B", "c", "d", "e", "f", "g" },
        ["hunk.lua"] = { "h1", "H2", "H3", "h4" },
        ["add.txt"] = { "new" },
      },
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

---The annotations of the current review: `{ file, side or "file", start, end, text }`.
---@return table[]
local function annotations()
  return child.lua([[
    return vim.tbl_map(function(a)
      return { a.file, a.file_level and "file" or a.side, a.start_line or false, a.end_line or false, a.text }
    end, require("duet.review.ui").current().store:list())
  ]])
end

---What the current review shows and where the cursor is: `{ file, window, row }`.
---@return table
local function where()
  return child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local win = vim.api.nvim_get_current_win()
    local wins = view.renderer:windows()
    local kind = win == wins.old and "old" or win == wins.new and "new" or win == view:panel_window() and "panel"
      or "?"
    return { view.shown or vim.NIL, kind, vim.api.nvim_win_get_cursor(win)[1] }
  ]])
end

---Wait until `where()` is `want`.
---@param want table
local function wait_where(want)
  if not h.wait(function()
    return vim.deep_equal(where(), want)
  end, e.TIMEOUT) then
    error(("want %s, got %s"):format(vim.inspect(want), vim.inspect(where())), 2)
  end
end

---`:Duet review <args>` and show `path` in the new window, the cursor on its first line. With
---`resume`, the review's store holds that many saved annotations: answer the question that
---comes first with Resume.
---@param args string
---@param path string
---@param resume? integer
local function open(args, path, resume)
  e.cmd(child, "Duet review " .. args)
  if resume then
    -- The default vim.ui.select asks with a numbered list.
    e.wait_for_screen(child, ("Resume %d annotation"):format(resume))
    e.type(child, "1<CR>")
  end
  if not h.wait(function()
    local w = where()
    return w ~= vim.NIL and w[1] ~= vim.NIL
  end, e.TIMEOUT) then
    error("the review shows no file", 2)
  end
  e.search(child, path)
  e.type(child, "<CR>")
  if not h.wait(function()
    local w = where()
    return w[1] == path and w[2] == "new"
  end, e.TIMEOUT) then
    error(("the review does not show %s: %s"):format(path, vim.inspect(where())), 2)
  end
end

---Type `text` into the annotation's input (in Insert mode) and save it with <C-s>.
---@param text string
local function save(text)
  e.type(child, text, "<C-s>")
end

---The input float as the user sees it: its lines and the mode, nil when it is not open.
---@return table|nil
local function input()
  return child.lua([[
    local buf = vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_get_name(buf):find("^duet://review/annotation") then
      return vim.NIL
    end
    return { lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false), mode = vim.api.nvim_get_mode().mode }
  ]])
end

---The panel's lines.
---@return string[]
local function panel()
  return child.lua([[
    local win = require("duet.review.ui").current():panel_window()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  ]])
end

-- Criterion 1 ------------------------------------------------------------------------

T["a on an added line annotates it with side + and its new-file line"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "6G", "a")
  eq(input(), { lines = { "" }, mode = "i" })
  save("why f?")
  eq(annotations(), { { "mod.lua", "+", 6, false, "why f?" } })
  wait_where({ "mod.lua", "new", 6 })
  eq(e.mode(child), "n")
end

T["a on a removed line in the old window annotates it with side - and its old-file line"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "<C-w>h", "2G", "a")
  save("b was better")
  eq(annotations(), { { "mod.lua", "-", 2, false, "b was better" } })
end

T["a in Visual mode annotates the lines selected"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "3G", "V", "2j", "a")
  save("c to e")
  eq(annotations(), { { "mod.lua", " ", 3, 5, "c to e" } })
end

T["A annotates the file"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "4G", "A")
  save("the whole file")
  eq(annotations(), { { "mod.lua", "file", false, false, "the whole file" } })
end

T["e edits the annotation under the cursor, filled in"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("first")
  e.type(child, "e")
  eq(input(), { lines = { "first" }, mode = "n" })
  e.type(child, "A", " and second", "<Esc>", ":w<CR>")
  h.wait(function()
    return input() == vim.NIL
  end)
  eq(annotations(), { { "mod.lua", "+", 2, false, "first and second" } })
end

T["d deletes the annotation under the cursor; one of more lines once confirmed"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("one line")
  e.type(child, "6G", "a")
  save("two<CR>lines")
  e.type(child, "2G", "d")
  eq(annotations(), { { "mod.lua", "+", 6, false, "two\nlines" } })
  -- The default vim.ui.select asks with a numbered list: 2 keeps it, 1 deletes it.
  e.type(child, "6G", "d")
  e.wait_for_screen(child, "Delete the annotation (2 lines)?")
  e.type(child, "2<CR>")
  eq(annotations(), { { "mod.lua", "+", 6, false, "two\nlines" } })
  e.type(child, "d")
  e.wait_for_screen(child, "Delete the annotation (2 lines)?")
  e.type(child, "1<CR>")
  eq(annotations(), {})
end

T["the input: <Esc> and q cancel, an empty text adds nothing"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a", "draft", "<Esc>", "<Esc>")
  eq(input(), vim.NIL)
  e.type(child, "a", "draft", "<Esc>", "q")
  eq(input(), vim.NIL)
  e.type(child, "a", "<C-s>")
  eq(input(), vim.NIL)
  eq(annotations(), {})
  wait_where({ "mod.lua", "new", 2 })
end

T["the word hunk in the text annotates the change hunk to its end"] = function()
  open("HEAD~1 HEAD", "hunk.lua")
  e.type(child, "2G", "a")
  save("rename this Hunk")
  eq(annotations(), { { "hunk.lua", "+", 2, 3, "rename this Hunk" } })
end

-- Criterion 2 ------------------------------------------------------------------------

---The screen rows and columns (1-based cells) where `needle` is shown.
---@param needle string
---@return integer[][] { row, col }
local function on_screen(needle)
  local chars = vim.fn.split(needle, "\\zs")
  local found = {}
  for r, row in ipairs(child.get_screenshot().text) do
    for c = 1, #row - #chars + 1 do
      local match = true
      for k, ch in ipairs(chars) do
        if row[c + k - 1] ~= ch then
          match = false
          break
        end
      end
      if match then
        found[#found + 1] = { r, c }
      end
    end
  end
  return found
end

---Which diff window the screen cell `{ row, col }` is in.
---@param cell integer[]
---@return string
local function window_at(cell)
  return child.lua(
    [[
    local row, col = ...
    local wins = require("duet.review.ui").current().renderer:windows()
    for _, kind in ipairs({ "old", "new" }) do
      local win = wins[kind]
      local pos = vim.api.nvim_win_get_position(win)
      local height, width = vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_width(win)
      if row > pos[1] and row <= pos[1] + height and col > pos[2] and col <= pos[2] + width then
        return kind
      end
    end
    return "?"
  ]],
    cell
  )
end

T["the text of an annotation shows below its line in its side's window only"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "6G", "a")
  save("note on new f")
  e.type(child, "<C-w>h", "2G", "a")
  save("note on old b")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " note on new f")
  local new, old = on_screen(h.glyph(0xEA6B) .. " note on new f"), on_screen(h.glyph(0xEA6B) .. " note on old b")
  eq(#new, 1)
  eq(#old, 1)
  eq(window_at(new[1]), "new")
  eq(window_at(old[1]), "old")
  -- The sign on the annotated lines.
  eq(
    child.lua([[
      local wins = require("duet.review.ui").current().renderer:windows()
      local out = {}
      for _, kind in ipairs({ "old", "new" }) do
        local buf = vim.api.nvim_win_get_buf(wins[kind])
        local ns = require("duet.review.ui").current().annotator.ns
        out[kind] = {}
        for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          if m[4].sign_text then
            out[kind][#out[kind] + 1] = { m[2] + 1, vim.trim(m[4].sign_text) }
          end
        end
      end
      return out
    ]]),
    { old = { { 2, h.glyph(0xEA6B) } }, new = { { 6, h.glyph(0xEA6B) } } }
  )
end

T["the lines below an annotation's text stay in line in both windows (#367)"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  ---The screen rows of old line `old` and new line `new`.
  local function rows(old, new)
    return child.lua(
      [[
        vim.cmd("redraw")
        local old, new = ...
        local wins = require("duet.review.ui").current().renderer:windows()
        return { vim.fn.screenpos(wins.old, old, 1).row, vim.fn.screenpos(wins.new, new, 1).row }
      ]],
      { old, new }
    )
  end
  -- c (old 3, new 3) and g (old 6, new 7).
  local before = { rows(3, 3), rows(6, 7) }
  eq(before[1][1], before[1][2])
  eq(before[2][1], before[2][2])
  -- On B (new 2, changed), on b (old 2), and on f (new 6, added: filler on the old side).
  e.type(child, "2G", "a")
  save("note on B")
  e.type(child, "6G", "a")
  save("note on f")
  e.type(child, "<C-w>h", "2G", "a")
  save("note on b")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " note on b")
  local c, g = rows(3, 3), rows(6, 7)
  eq(c[1], c[2])
  eq(g[1], g[2])
  -- Each text pushed the lines below it down, on both sides; the notes on b and B, paired
  -- lines, share their rows (#378). The note on f, an added line facing a filler line, faces a
  -- blank row, and a blank row below it faces the filler line (#506): two rows.
  eq(c[1], before[1][1] + 1)
  eq(g[1], before[2][1] + 3)
end

T["review.annotation_sign sets the sign"] = function()
  e.setup(child, { review = { annotation_sign = "!!" } })
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("x")
  -- In the sign column of the new window, on line 2, and before the text below it.
  local cells = on_screen("!!")
  eq(#cells, 2)
  eq({ window_at(cells[1]), window_at(cells[2]) }, { "new", "new" })
  eq(cells[2][1], cells[1][1] + 1)
  eq(#on_screen("!! x"), 1)
end

-- Questions (issue #25) -----------------------------------------------------------------

---The new window's signs and the highlight of each annotation's text below its line:
---`{ line, sign, sign highlight, text highlight }`, by line.
---@return table[]
local function new_signs()
  return child.lua([=[
    local view = require("duet.review.ui").current()
    local buf = vim.api.nvim_win_get_buf(view.renderer:windows().new)
    local ns = view.annotator.ns
    local signs, texts = {}, {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      local d = m[4]
      if d.sign_text then
        signs[#signs + 1] = { m[2] + 1, vim.trim(d.sign_text), d.sign_hl_group }
      end
      if d.virt_lines then
        texts[m[2] + 1] = d.virt_lines[1][1][2]
      end
    end
    table.sort(signs, function(a, b)
      return a[1] < b[1]
    end)
    for _, s in ipairs(signs) do
      s[4] = texts[s[1]] or vim.NIL
    end
    return signs
  ]=])
end

T["a question annotation has its own sign and highlight"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("rename B")
  e.type(child, "3G", "a")
  save("why this??")
  e.type(child, "4G", "a")
  save("Explain d")
  e.wait_for_screen(child, h.glyph(0xEB32) .. " why this??")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " rename B")
  e.wait_for_screen(child, h.glyph(0xEB32) .. " Explain d")
  eq(new_signs(), {
    { 2, h.glyph(0xEA6B), "DuetAnnotation", "DuetAnnotation" },
    { 3, h.glyph(0xEB32), "DuetAnnotationQuestion", "DuetAnnotationQuestion" },
    { 4, h.glyph(0xEB32), "DuetAnnotationQuestion", "DuetAnnotationQuestion" },
  })
  -- Its own highlight group, linked by default.
  eq(child.lua("return vim.api.nvim_get_hl(0, { name = 'DuetAnnotationQuestion' }).link"), "DiagnosticHint")
  -- An edit that makes it a change request gives it the annotation's sign again.
  e.type(child, "3G", "e")
  e.type(child, "ggdGi", "rename c")
  e.type(child, "<C-s>")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " rename c")
  eq(new_signs()[2], { 3, h.glyph(0xEA6B), "DuetAnnotation", "DuetAnnotation" })
end

T["review.questions sets the question sign and rules"] = function()
  e.setup(child, { review = { questions = { sign = "Q!", contains = { "why" }, starts_with = {} } } })
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("why B")
  e.type(child, "3G", "a")
  save("Explain c??")
  e.wait_for_screen(child, "Q! why B")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " Explain c??")
  eq(new_signs(), {
    { 2, "Q!", "DuetAnnotationQuestion", "DuetAnnotationQuestion" },
    { 3, h.glyph(0xEA6B), "DuetAnnotation", "DuetAnnotation" },
  })
end

-- Criterion 3 ------------------------------------------------------------------------

T["annotations last when the review's tab is closed and it is opened again"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "6G", "a")
  save("kept")
  e.type(child, "A")
  save("file note")
  e.cmd(child, "tabclose")
  eq(where(), vim.NIL)
  eq(child.lua("return #vim.fn.glob(require('duet.review.store').dir() .. '/*.json', false, true)"), 1)
  open("HEAD~1 HEAD", "mod.lua", 2)
  eq(annotations(), { { "mod.lua", "file", false, false, "file note" }, { "mod.lua", "+", 6, false, "kept" } })
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " kept")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " file note")
end

-- Navigation and the panel --------------------------------------------------------------

---Wait until the review shows `path`.
---@param path string
local function wait_shown(path)
  if not h.wait(function()
    return where()[1] == path
  end, e.TIMEOUT) then
    error(("the review does not show %s: %s"):format(path, vim.inspect(where())), 2)
  end
end

T["]a and [a move between the annotations across the files; @ lists them"] = function()
  open("HEAD~1 HEAD", "hunk.lua")
  e.type(child, "2G", "a")
  save("in hunk")
  e.type(child, "<Tab>")
  wait_shown("mod.lua")
  e.type(child, "6G", "a")
  save("in mod")
  e.type(child, "<Tab>")
  wait_shown("add.txt")
  e.type(child, "A")
  save("in add")
  e.type(child, "]a")
  wait_where({ "hunk.lua", "new", 2 })
  e.type(child, "]a")
  wait_where({ "mod.lua", "new", 6 })
  -- Around to the first one, the file's: the cursor goes to its first line.
  e.type(child, "]a")
  wait_where({ "add.txt", "new", 1 })
  e.type(child, "[a")
  wait_where({ "mod.lua", "new", 6 })
  e.type(child, "[a")
  wait_where({ "hunk.lua", "new", 2 })
  -- The default vim.ui.select asks with a numbered list.
  e.type(child, "@")
  e.wait_for_screen(child, "3: mod.lua:6 (+) in mod")
  e.type(child, "3<CR>")
  wait_where({ "mod.lua", "new", 6 })
end

T["the panel counts the annotations of each file as they are added"] = function()
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "2G", "a")
  save("one")
  eq(panel()[5], ">  M +2 -1 mod.lua  [1]")
  e.type(child, "6G", "a")
  save("two")
  eq(panel()[5], ">  M +2 -1 mod.lua  [2]")
end

-- The file's own buffer ---------------------------------------------------------------------

T["on the file's own buffer, <LocalLeader>a annotates and editing moves the annotation"] = function()
  e.cmd(child, "let maplocalleader = ','")
  open("--worktree", "work.lua")
  e.type(child, "2G", ",a")
  save("on Y")
  eq(annotations(), { { "work.lua", "+", 2, false, "on Y" } })
  -- a is the file's own key there: it appends.
  e.type(child, "1G", "O", "top", "<Esc>")
  eq(e.buffer_lines(child, "work.lua"), { "top", "x", "Y", "z", "w" })
  eq(annotations(), { { "work.lua", "+", 3, false, "on Y" } })
  e.type(child, "a", "!", "<Esc>")
  eq(e.buffer_lines(child, "work.lua"), { "top!", "x", "Y", "z", "w" })
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " on Y")
end

-- Resumed (issue #27) ------------------------------------------------------------------

---The rows of the annotation signs in the old and the new window, and whether they are in
---diff mode.
---@return table
local function marks()
  return child.lua([[
    local view = require("duet.review.ui").current()
    local wins = view.renderer:windows()
    local out = { diff = vim.wo[wins.new].diff }
    for kind, win in pairs({ old = wins.old, new = wins.new }) do
      local rows = {}
      local buf = vim.api.nvim_win_get_buf(win)
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, view.annotator.ns, 0, -1, { details = true })) do
        if m[4].sign_text then
          rows[#rows + 1] = m[2] + 1
        end
      end
      table.sort(rows)
      out[kind] = rows
    end
    return out
  ]])
end

---The annotations of the current review (see annotations()), by text.
---@return table[]
local function by_text()
  local list = annotations()
  table.sort(list, function(a, b)
    return a[5] < b[5]
  end)
  return list
end

T["an annotation is at the same place when the review is resumed"] = function()
  -- An added line, a removed one, and a context line of the old window, which is in new-file
  -- numbering.
  open("HEAD~1 HEAD", "mod.lua")
  e.type(child, "6G", "a")
  save("on f")
  e.type(child, "<C-w>h", "2G", "a")
  save("on b")
  e.type(child, "6G", "a")
  save("on g")
  local want = {
    { "mod.lua", "-", 2, false, "on b" },
    { "mod.lua", "+", 6, false, "on f" },
    { "mod.lua", " ", 7, false, "on g" },
  }
  eq(by_text(), want)
  eq(marks(), { diff = true, old = { 2 }, new = { 6, 7 } })
  e.cmd(child, "tabclose")

  -- Resumed: the same places, and ]a goes to each.
  open("HEAD~1 HEAD", "mod.lua", 3)
  eq(by_text(), want)
  eq(marks(), { diff = true, old = { 2 }, new = { 6, 7 } })
  e.type(child, "gg", "]a")
  wait_where({ "mod.lua", "old", 2 })
  e.type(child, "]a")
  wait_where({ "mod.lua", "new", 6 })
  e.type(child, "]a")
  wait_where({ "mod.lua", "new", 7 })
  -- One more, on a context line of the new window.
  e.type(child, "3G", "a")
  save("on c")
  e.cmd(child, "tabclose")

  -- Resumed again.
  open("HEAD~1 HEAD", "mod.lua", 4)
  table.insert(want, 2, { "mod.lua", " ", 3, false, "on c" })
  eq(by_text(), want)
  eq(marks(), { diff = true, old = { 2 }, new = { 3, 6, 7 } })
end

return T
