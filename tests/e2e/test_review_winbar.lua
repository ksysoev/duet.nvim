-- Acceptance tests of the review's winbar (issue #528): each diff window of `:Duet review` names
-- the file it shows and its side, `<path> · <label>`, read from the screen as the user sees it.
-- The walkthrough's steps (a context step, an added file alone) are in test_walkthrough_context.lua and
-- test_walkthrough.lua;
-- `:Duet annotate` and the plan review, which show none, in test_review_document.lua and test_plan.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local RENAMED = { "r1", "r2", "r3", "r4", "r5", "r6", "r7", "r8", "r9", "r10" }

-- The project: commit 1 has lua/a/b.lua (1 2 3), old/name.txt and work.lua (x y z); commit 2
-- (HEAD) changes 2 to TWO, renames old/name.txt to new/name.txt (r10 to R10) and adds add.txt; the
-- worktree changes y to Y in work.lua. So `HEAD~1 HEAD` lists add.txt, lua/a/b.lua and
-- new/name.txt.
local function project(child)
  local renamed = vim.deepcopy(RENAMED)
  renamed[10] = "R10"
  h.git_repo({
    {
      files = { ["lua/a/b.lua"] = { "1", "2", "3" }, ["old/name.txt"] = RENAMED, ["work.lua"] = { "x", "y", "z" } },
      message = "initial",
    },
    {
      files = {
        ["lua/a/b.lua"] = { "1", "TWO", "3" },
        ["old/name.txt"] = false,
        ["new/name.txt"] = renamed,
        ["add.txt"] = { "new" },
      },
      message = "change",
    },
    { files = { ["work.lua"] = { "x", "Y", "z" } } },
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

---The short hash of `rev` in the project.
---@param rev string
---@return string
local function short(rev)
  return vim.trim(h.git(child.project, "rev-parse", "--short=7", rev))
end

---The winbar of each diff window of the current review, as the screen shows it (trimmed):
---`{ old?, new? }`, the windows it has.
---@return table
local function winbars()
  return child.lua([[
    vim.cmd("redraw")
    local out = {}
    for side, win in pairs(require("duet.review.ui").current():windows()) do
      local info = vim.fn.getwininfo(win)[1]
      if info.winbar == 1 then
        local pos = vim.fn.win_screenpos(win)
        local cells = {}
        for c = pos[2], pos[2] + info.width - 1 do
          cells[#cells + 1] = vim.fn.screenstring(pos[1], c)
        end
        out[side] = vim.trim(table.concat(cells))
      else
        out[side] = ""
      end
    end
    return out
  ]])
end

---Wait until the current review's winbars are `want`; fail with what they are.
---@param want table
local function wait_winbars(want)
  if
    not h.wait(function()
      local ok, got = pcall(winbars)
      return ok and vim.deep_equal(got, want)
    end, e.TIMEOUT)
  then
    error(("the winbars are not %s: %s"):format(vim.inspect(want), vim.inspect(winbars())), 2)
  end
end

T[":Duet review names the file and side in each diff window's winbar; <Tab> and the panel change it"] = function()
  local old, new = short("HEAD~1"), short("HEAD")
  e.cmd(child, "Duet review HEAD~1 HEAD")
  -- add.txt, added: alone in the new window (review.collapse_empty_side).
  wait_winbars({ new = "add.txt · " .. new })
  e.type(child, "<Tab>")
  wait_winbars({ old = "lua/a/b.lua · " .. old, new = "lua/a/b.lua · " .. new })
  -- The file name in DuetReviewWinbarName, the rest in DuetReviewWinbarPath.
  eq(
    child.lua([[
      local win = require("duet.review.ui").current():windows().old
      local got = vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true, highlights = true })
      local out = {}
      for i, hl in ipairs(got.highlights) do
        local stop = got.highlights[i + 1] and got.highlights[i + 1].start or #got.str
        if stop > hl.start then
          out[#out + 1] = { got.str:sub(hl.start + 1, stop), hl.group }
        end
      end
      return out
    ]]),
    {
      { "lua/a/", "DuetReviewWinbarPath" },
      { "b.lua", "DuetReviewWinbarName" },
      { " · " .. old, "DuetReviewWinbarPath" },
    }
  )
  eq(
    child.lua([[return {
      vim.api.nvim_get_hl(0, { name = "DuetReviewWinbarName" }).link,
      vim.api.nvim_get_hl(0, { name = "DuetReviewWinbarPath" }).link,
    }]]),
    { "Title", "Comment" }
  )
  -- A renamed file: its old path in the old window, its new path in the new one.
  e.type(child, "<Tab>")
  wait_winbars({ old = "old/name.txt · " .. old, new = "new/name.txt · " .. new })
  -- A click on a file in the panel.
  e.click_panel(child, "lua/a/b.lua")
  wait_winbars({ old = "lua/a/b.lua · " .. old, new = "lua/a/b.lua · " .. new })
end

T["a window narrower than the path: the path cut at its start, the file name and side shown"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_winbars({ new = "add.txt · " .. short("HEAD") })
  e.type(child, "<Tab>")
  wait_winbars({ old = "lua/a/b.lua · " .. short("HEAD~1"), new = "lua/a/b.lua · " .. short("HEAD") })
  -- 56 columns: the diff windows are narrower than "lua/a/b.lua · <hash>" (21), wider than the
  -- name and side.
  child.o.columns = 56
  local width = child.lua_get("vim.api.nvim_win_get_width(require('duet.review.ui').current():windows().new)")
  eq(width < 21 and width > 16, true)
  local got = winbars()
  local cut = ("lua/a/b.lua"):sub(21 - width + 2)
  eq(got, { old = "<" .. cut .. " · " .. short("HEAD~1"), new = "<" .. cut .. " · " .. short("HEAD") })
end

T["with the winbar on, the lines next to an annotation's text stay in line in both windows"] = function()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_winbars({ new = "add.txt · " .. short("HEAD") })
  e.type(child, "<Tab>")
  wait_winbars({ old = "lua/a/b.lua · " .. short("HEAD~1"), new = "lua/a/b.lua · " .. short("HEAD") })
  e.type(child, "<C-w>l", "2G", "a", "a note", "<C-s>")
  e.wait_for_screen(child, h.glyph(0xEA6B) .. " a note")
  -- Lines 1 and 3, both sides.
  eq(
    child.lua([[
      vim.cmd("redraw")
      local wins = require("duet.review.ui").current():windows()
      local out = {}
      for _, line in ipairs({ 1, 3 }) do
        out[#out + 1] = vim.fn.screenpos(wins.old, line, 1).row == vim.fn.screenpos(wins.new, line, 1).row
      end
      local rows = {}
      for _, win in ipairs({ wins.old, wins.new }) do
        rows[#rows + 1] = vim.fn.getwininfo(win)[1].winbar
      end
      return { out, rows }
    ]]),
    { { true, true }, { 1, 1 } }
  )
end

T["a worktree file in its own buffer: the review's winbar, gone once the review closes"] = function()
  -- A winbar of the user's own: the global value.
  child.o.winbar = "MINE"
  e.cmd(child, "Duet review --worktree")
  wait_winbars({ old = "work.lua · " .. short("HEAD"), new = "work.lua · worktree" })
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():windows().new)
      local name = vim.api.nvim_buf_get_name(buf)
      return { vim.fs.basename(name), vim.startswith(name, "duet://"), vim.bo[buf].modifiable }
    ]]),
    { "work.lua", false, true }
  )
  e.type(child, "q")
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current() == nil")
    end, e.TIMEOUT),
    true
  )
  -- The file's own buffer in a normal window: the user's winbar, not the review's.
  e.cmd(child, "edit work.lua")
  e.cmd(child, "vsplit")
  eq(
    child.lua([[
      vim.cmd("redraw")
      local out = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        out[#out + 1] = {
          vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))),
          vim.api.nvim_get_option_value("winbar", { scope = "local", win = win }),
          vim.fn.screenstring(vim.fn.win_screenpos(win)[1], vim.fn.win_screenpos(win)[2]),
        }
      end
      return out
    ]]),
    { { "work.lua", "", "M" }, { "work.lua", "", "M" } }
  )
end

T["q in the only tab: the diff window left gets its own winbar back"] = function()
  child.o.winbar = "MINE"
  e.cmd(child, "Duet review HEAD~1 HEAD")
  wait_winbars({ new = "add.txt · " .. short("HEAD") })
  e.cmd(child, "tabonly")
  e.type(child, "f")
  e.type(child, "q")
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current() == nil")
    end, e.TIMEOUT),
    true
  )
  eq(
    child.lua([[
      return { #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_get_option_value("winbar", { scope = "local", win = 0 }), vim.wo.winbar }
    ]]),
    { 1, "", "MINE" }
  )
end

return T
