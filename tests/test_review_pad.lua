-- Integration tests of the pads of a review's diff (issue #367), duet.review.pad through the
-- annotator and the view, in a child Neovim on a fixture repository: an annotation's text on
-- one side is matched by blank lines on the other, so the lines below it are on the same rows
-- in both windows. The gap arithmetic itself (duet.review.diff.across) is tested in
-- test_review_diff.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Commit 1: mod.lua (a b c d e g). Commit 2 (HEAD): b changed to B, f added after e. So
-- `HEAD~1 HEAD` pairs old b with new B, has a filler line for f on the old side, and old c, d,
-- e, g are new 3, 4, 5, 7. wide.lua (a b c) has b changed to b2, x and y: new 3 and 4 are past
-- the old side's count, opposite filler lines below b. Worktree: work.lua (x y z) changes y to Y and adds w.
local function fixture()
  return h.git_repo({
    {
      files = {
        ["mod.lua"] = "a\nb\nc\nd\ne\ng\n",
        ["work.lua"] = "x\ny\nz\n",
        ["other.lua"] = "1\n2\n",
        ["wide.lua"] = "a\nb\nc\n",
      },
      message = "initial",
    },
    {
      files = {
        ["mod.lua"] = "a\nB\nc\nd\ne\nf\ng\n",
        ["other.lua"] = "1\n2\n3\n",
        ["wide.lua"] = "a\nb2\nx\ny\nc\n",
      },
      message = "change",
    },
    { files = { ["work.lua"] = "x\nY\nz\nw\n" } },
  })
end

-- In the child: `_G.open(spec, path)` opens the review of `spec` in `_G.v` and shows `path`;
-- `_G.add(a)` adds an annotation of the file shown and draws it; `_G.row(window, line)` is the
-- screen row of `line` of the `"old"` or `"new"` window; `_G.pads(window)` the pads drawn in
-- it, `{ line, height }` (below `line`).
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  local source = require("duet.review.source")
  _G.open = function(spec, path)
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    -- _G.renderer: the renderer of the case, else review.renderer's.
    local renderer = _G.renderer and assert(require("duet.review.render").resolve(_G.renderer))
    _G.v = assert(require("duet.review.ui").open(src, { spec = spec, renderer = renderer }))
    assert(_G.wait(function()
      return _G.v.files ~= nil
    end), "no files")
    local done
    for i, file in ipairs(_G.v.files) do
      if file.path == path then
        _G.v:open_file(i, function(ok)
          done = ok
        end)
      end
    end
    assert(_G.wait(function()
      return done ~= nil
    end) and done and _G.v.shown == path, "not shown: " .. path)
  end
  _G.add = function(a)
    a.file = a.file or _G.v.shown
    assert(_G.v.store:add(a))
    _G.v.annotator:render()
  end
  _G.win = function(window)
    return _G.v.renderer:windows()[window]
  end
  _G.row = function(window, line)
    vim.cmd("redraw")
    return vim.fn.screenpos(_G.win(window), line, 1).row
  end
  _G.pads = function(window)
    local buf = vim.api.nvim_win_get_buf(_G.win(window))
    local ns = _G.v.annotator.pad.ns
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      out[#out + 1] = { m[2] + 1, #m[4].virt_lines }
    end
    return out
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

local RANGE = { base = "HEAD~1", against = "HEAD" }

---The screen rows of the pairs `{ old line, new line }`, as `{ old row, new row }` each.
---@param pairs integer[][]
---@return integer[][]
local function rows(pairs)
  return vim.tbl_map(function(p)
    return { child.lua("return _G.row('old', ...)", { p[1] }), child.lua("return _G.row('new', ...)", { p[2] }) }
  end, pairs)
end

---Expect each pair of lines on one row in both windows.
---@param pairs integer[][]
local function in_line(pairs)
  for i, r in ipairs(rows(pairs)) do
    if r[1] == 0 or r[1] ~= r[2] then
      error(("old %d and new %d are on rows %d and %d"):format(pairs[i][1], pairs[i][2], r[1], r[2]), 2)
    end
  end
end

-- old c, d, e, g and new c, d, e, g.
local BELOW = { { 3, 3 }, { 4, 4 }, { 5, 5 }, { 6, 7 } }

T["pads"] = MiniTest.new_set({ parametrize = { { "native" }, { "codediff" } } })

T["pads"]["the sides stay in line below an annotation of either side, each place of the diff"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  in_line(BELOW)
  -- A changed line: padded below the line paired with it.
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  in_line(BELOW)
  -- A context line, a range.
  child.lua("_G.add({ side = ' ', start_line = 3, end_line = 4, text = 'c and d' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 }, { 4, 1 } })
  in_line(BELOW)
  -- An added line, the old side's filler opposite: below the old side's line before it.
  child.lua("_G.add({ side = '+', start_line = 6, text = 'f' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 2 }, { 4, 1 }, { 5, 1 } })
  in_line(BELOW)
end

T["pads"]["a file-level annotation, above the first line, has none"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ file_level = true, text = 'about the file' })")
  eq(child.lua("return _G.pads('old')"), {})
  eq(child.lua("return _G.pads('new')"), {})
end

---The rows between line `line` of `window` and the line after it (its virtual lines and pads).
---@param window "old"|"new"
---@param line integer
---@return integer
local function between(window, line)
  return child.lua("return _G.row(...)", { window, line + 1 }) - child.lua("return _G.row(...)", { window, line }) - 1
end

-- Issue #378: notes on both sides of paired lines take as many rows as the taller one.
T["pads"]["paired lines annotated on both sides: each side shows the taller note's rows"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'one\\ntwo\\nthree' })")
  child.lua("_G.add({ side = '-', start_line = 2, text = 'four' })")
  -- Old b: one line of its own, two blank; new B: three of its own, none.
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  in_line(BELOW)
  -- Drawn again after another file was shown.
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  in_line(BELOW)
end

T["pads"]["paired lines annotated with notes as tall: no blank rows"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'one\\ntwo' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'three\\nfour' })")
  eq(child.lua("return _G.pads('old')"), {})
  eq(child.lua("return _G.pads('new')"), {})
  eq({ between("old", 2), between("new", 2) }, { 2, 2 })
  in_line(BELOW)
end

T["pads"]["a line past the other side's count in a change: padded in full"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "wide.lua" })
  -- y (new 4) is in line with old b's gap, which is paired with b2's: no pairing back to y.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  child.lua("_G.add({ side = '+', start_line = 4, text = 'on y\\nmore' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  eq(child.lua("return _G.pads('old')"), { { 2, 2 } })
  -- Old c and new c.
  in_line({ { 3, 5 } })
end

-- A second owner of virtual lines (as the walkthrough's step markers): its pad and the
-- annotator's add up at a place.
T["pads"]["an annotation facing another owner's lines: the two pads add up"] = function(name)
  if name == "codediff" then
    h.require_codediff(child)
  end
  child.lua("_G.renderer = ...", { name })
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on b' })")
  -- A marker above new c (line 3): the gap below B, paired with old b's.
  child.lua([[
    local ns = vim.api.nvim_create_namespace("test.marker")
    local new = _G.win("new")
    vim.api.nvim_buf_set_extmark(vim.api.nvim_win_get_buf(new), ns, 2, 0, {
      virt_lines = { { { "marker" } } },
      virt_lines_above = true,
    })
    _G.marker_pad = require("duet.review.pad").Pad.new(function(win, gap)
      return _G.v:across(win, gap)
    end)
    _G.marker_pad:draw(ns, { _G.win("old"), new })
  ]])
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.win("old"))
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.marker_pad.ns, 0, -1, { details = true })) do
        out[#out + 1] = { m[2] + 1, #m[4].virt_lines }
      end
      return out
    ]]),
    { { 2, 1 } }
  )
  eq({ between("old", 2), between("new", 2) }, { 2, 2 })
  in_line(BELOW)
end

T["follow"] = MiniTest.new_set()

T["follow"]["a deleted annotation takes its pad; another file shown has its own"] = function()
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = 'B' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 1 } })
  child.lua([[
    _G.v.store:delete(_G.v.store:list()[1].id)
    _G.v.annotator:render()
  ]])
  eq(child.lua("return _G.pads('old')"), {})
  in_line(BELOW)
  child.lua("_G.add({ side = '+', start_line = 2, text = 'B' })")
  child.lua("_G.open(...)", { RANGE, "other.lua" })
  eq(child.lua("return _G.pads('old')"), {})
  child.lua("_G.add({ side = '+', start_line = 3, text = '3' })")
  eq(child.lua("return _G.pads('old')"), { { 2, 1 } })
end

T["follow"]["a text wrapped again after a resize: the pad has its height"] = function()
  child.o.columns = 160
  child.lua("_G.open(...)", { RANGE, "mod.lua" })
  child.lua("_G.add({ side = '+', start_line = 2, text = ('word '):rep(30) })")
  local before = child.lua("return _G.pads('old')")[1][2]
  child.lua("vim.api.nvim_win_set_width(_G.win('new'), 40)")
  -- The annotator's WinResized handler, which Neovim runs on its next redraw.
  h.wait(function()
    return child.lua("return _G.pads('old')")[1][2] > before
  end)
  local after = child.lua("return _G.pads('old')")[1][2]
  eq(after > before, true)
  -- The height of the text drawn.
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.win('new'))
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.v.annotator.ns, 0, -1, { details = true })) do
        if m[4].virt_lines then
          return #m[4].virt_lines
        end
      end
    ]]),
    after
  )
  in_line(BELOW)
end

T["follow"]["edits of the file's own buffer: the pads move with the lines the sides pair"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  -- y is paired with Y: padded below Y.
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  in_line({ { 3, 3 } })
  -- Two lines on top: below Y still, now line 4.
  child.lua([[
    vim.api.nvim_set_current_win(_G.win('new'))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'n1', 'n2' })
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
  -- Y deleted: y is removed, padded below the line before it.
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 3, 4, false, {})
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 3, 1 } })
  in_line({ { 3, 4 } })
end

T["follow"]["edits of the file's own buffer: paired notes still take the taller one's rows"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y\\nmore\\nand more' })")
  child.lua("_G.add({ side = '+', start_line = 2, text = 'on Y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 2 } })
  eq(child.lua("return _G.pads('old')"), {})
  eq({ between("old", 2), between("new", 2) }, { 3, 3 })
  -- Two lines on top: Y is line 4.
  child.lua([[
    vim.api.nvim_set_current_win(_G.win('new'))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'n1', 'n2' })
    vim.cmd('doautocmd TextChanged')
  ]])
  eq(child.lua("return _G.pads('new')"), { { 4, 2 } })
  eq(child.lua("return _G.pads('old')"), {})
  eq({ between("old", 2), between("new", 4) }, { 3, 3 })
  in_line({ { 3, 5 } })
end

T["follow"]["typed in Insert mode: the pads move once it ends"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  child.lua("vim.api.nvim_set_current_win(_G.win('new'))")
  child.type_keys("gg", "O", "n1", "<CR>", "n2", "<Esc>")
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
end

T["follow"]["the file read again while another window is current (:checktime): the pads move"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 2, text = 'on y' })")
  eq(child.lua("return _G.pads('new')"), { { 2, 1 } })
  child.lua("vim.api.nvim_set_current_win(_G.win('old'))")
  -- Its mtime changes with its size: a second later is not needed for :checktime to see it.
  h.write_file(root, "work.lua", "n1\nn2\nx\nY\nz\nw\n")
  child.lua("vim.o.autoread = true")
  child.cmd("checktime")
  eq(child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.win('new')), 0, -1, false)")[1], "n1")
  eq(child.lua("return _G.pads('new')"), { { 4, 1 } })
  in_line({ { 3, 5 } })
end

T["follow"]["the pads show in the review's windows only, not in another window of the buffer"] = function()
  child.lua("_G.open(...)", { {}, "work.lua" })
  child.lua("_G.add({ side = '-', start_line = 1, text = 'on x' })")
  eq(child.lua("return _G.pads('new')"), { { 1, 1 } })
  child.cmd("tabnew")
  child.cmd("edit work.lua")
  child.cmd("redraw")
  eq(child.lua("return vim.fn.screenpos(0, 2, 1).row - vim.fn.screenpos(0, 1, 1).row"), 1)
end

return T
