-- Acceptance tests of review.collapse_empty_side (issue #429), the way a user reviews a change
-- that adds and deletes files: `:Duet review` in a git project, then the view's
-- keys. An added file is shown in one window, every line highlighted with DuetReviewFileAdded,
-- a deleted one in one window with DuetReviewFileDeleted; a modified file has two. Each case runs
-- with the native and the codediff renderer. The agent is the Claude-like fake, which records
-- each prompt it takes in (`e.prompts`).
--
-- Criterion 5 (a walkthrough step on an added or a deleted file) is in tests/e2e/test_walkthrough.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."

-- The project, on main: commit 1 has gone.txt (1 2 3) and mod.txt (a b); commit 2 (HEAD)
-- deletes gone.txt, changes b to B in mod.txt and adds new.txt (x y z w). The review of
-- `HEAD~1 HEAD` lists gone.txt (D), mod.txt (M), new.txt (A).
local function project(child)
  h.git_repo({
    { files = { ["gone.txt"] = { "1", "2", "3" }, ["mod.txt"] = { "a", "b" } }, message = "initial" },
    {
      files = { ["gone.txt"] = false, ["mod.txt"] = { "a", "B" }, ["new.txt"] = { "x", "y", "z", "w" } },
      message = "change",
    },
  }, { root = child.project })
end

-- The child of the case running: each set's hook sets it.
local child

local T = MiniTest.new_set()

---What the current review shows: the file, and its windows left to right (`panel`, `old`,
---`new`), each diff window with its buffer's line count, whether it is in diff mode and the
---ranges colored as a file shown alone (`{ group, first line, last line }`); nil without a review.
---@return table|nil
local function review()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local wins = view:windows()
    local out = { shown = view.shown or vim.NIL, windows = {} }
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local kind = win == view:panel_window() and "panel" or win == wins.old and "old" or win == wins.new and "new"
        or "?"
      if kind == "panel" then
        out.windows[#out.windows + 1] = { kind = kind }
      else
        local buf = vim.api.nvim_win_get_buf(win)
        local colored = {}
        for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
          local group = m[4].hl_group
          if type(group) == "string" and group:find("^DuetReviewFile") then
            colored[#colored + 1] = { group, m[2] + 1, m[4].end_row }
          end
        end
        out.windows[#out.windows + 1] = {
          kind = kind,
          lines = vim.api.nvim_buf_line_count(buf),
          colored = colored,
        }
      end
    end
    return out
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until the review shows `path`, and return what it shows.
---@param path string
---@return table
local function wait_shown(path)
  if not h.wait(function()
    local r = review()
    return r ~= nil and r.shown == path
  end, e.TIMEOUT) then
    error(("the review does not show %s: %s"):format(path, vim.inspect(review())), 2)
  end
  return assert(review())
end

---Where the cursor is in the review: `{ side, line }`, nil off the diff.
---@return table|nil
local function location()
  local got = child.lua([[
    local loc = require("duet.review.ui").current():cursor_location()
    return loc and { loc.side, loc.line } or vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

-- What the review shows for each file of the project, one pane or two.
local DELETED = {
  shown = "gone.txt",
  windows = { { kind = "panel" }, { kind = "old", lines = 3, colored = { { "DuetReviewFileDeleted", 1, 3 } } } },
}
local MODIFIED = {
  shown = "mod.txt",
  windows = { { kind = "panel" }, { kind = "old", lines = 2, colored = {} }, { kind = "new", lines = 2, colored = {} } },
}
local ADDED = {
  shown = "new.txt",
  windows = { { kind = "panel" }, { kind = "new", lines = 4, colored = { { "DuetReviewFileAdded", 1, 4 } } } },
}

---A set whose cases start in the project, reviewing with `renderer`; a codediff case is skipped
---when codediff.nvim is not installed (see h.require_codediff()).
---@param renderer "native"|"codediff"
---@return table set
local function new_set(renderer)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = { review = { renderer = renderer, key_guard_ms = 0 } },
    hooks = {
      pre_case = function()
        child = own
        project(own)
      end,
    },
  })

  -- Criteria 1, 2 and 3 ------------------------------------------------------------------------

  set["an added and a deleted file are one colored pane; a modified file two, and back"] = function()
    if renderer == "codediff" then
      h.require_codediff(child)
    end
    e.cmd(child, "Duet review HEAD~1 HEAD")
    eq(wait_shown("gone.txt"), DELETED)
    -- The cursor in the one pane: every line on the old side.
    e.type(child, "<C-w>l", "2G")
    eq(location(), { "-", 2 })
    e.type(child, "<Tab>")
    eq(wait_shown("mod.txt"), MODIFIED)
    e.type(child, "<Tab>")
    eq(wait_shown("new.txt"), ADDED)
    e.type(child, "3G")
    eq(location(), { "+", 3 })
    eq(
      child.lua([[return {
        vim.api.nvim_get_hl(0, { name = "DuetReviewFileAdded" }).link,
        vim.api.nvim_get_hl(0, { name = "DuetReviewFileDeleted" }).link,
      }]]),
      { "DiffAdd", "DiffDelete" }
    )
    e.type(child, "<S-Tab>")
    eq(wait_shown("mod.txt"), MODIFIED)
    e.type(child, "<S-Tab>")
    eq(wait_shown("gone.txt"), DELETED)
    e.type(child, "<Tab>", "<Tab>")
    eq(wait_shown("new.txt"), ADDED)
  end

  -- Criterion 4 --------------------------------------------------------------------------------

  set["annotations on an added and a deleted file are + and - lines, and round-trip"] = function()
    if renderer == "codediff" then
      h.require_codediff(child)
    end
    e.cmd(child, "Duet review HEAD~1 HEAD")
    wait_shown("gone.txt")
    e.type(child, "<C-w>l", "2G", "a", "why gone?", "<C-s>")
    e.type(child, "<Tab>", "<Tab>")
    wait_shown("new.txt")
    e.type(child, "3G", "a", "why z?", "<C-s>")
    e.type(child, "q")
    local text = "## gone.txt:2 (-)\nwhy gone?\n\n## new.txt:3 (+)\nwhy z?\n"
    eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n" .. text })
    eq(
      child.lua(
        [[
        return vim.tbl_map(function(a)
          return { a.file, a.side, a.start_line, a.text }
        end, assert(require("duet.review.format").parse(...)))
      ]],
        { text }
      ),
      { { "gone.txt", "-", 2, "why gone?" }, { "new.txt", "+", 3, "why z?" } }
    )
  end

  -- Criterion 6 --------------------------------------------------------------------------------

  set["an added worktree file: its own buffer, editable, typed lines colored; none once it leaves"] = function()
    if renderer == "codediff" then
      h.require_codediff(child)
    end
    e.write_file(child, "fresh.txt", { "1", "2", "3" })
    e.cmd(child, "Duet review --untracked --worktree")
    local r = wait_shown("fresh.txt")
    eq(r.windows, { { kind = "panel" }, { kind = "new", lines = 3, colored = { { "DuetReviewFileAdded", 1, 3 } } } })
    local own_buffer = [[
      local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():windows().new)
      return { vim.api.nvim_buf_get_name(buf) == vim.fn.fnamemodify("fresh.txt", ":p"), vim.bo[buf].modifiable }
    ]]
    if renderer == "codediff" then
      -- codediff shows a read-only copy (capabilities.real_buffer = false).
      eq(child.lua(own_buffer), { false, false })
      return
    end
    eq(child.lua(own_buffer), { true, true })
    -- A line after the last one, and one in the middle.
    e.type(child, "<C-w>l", "G", "o", "four", "<Esc>", "gg", "o", "mid", "<Esc>")
    eq(e.buffer_lines(child, "fresh.txt"), { "1", "mid", "2", "3", "four" })
    eq(review().windows[2], { kind = "new", lines = 5, colored = { { "DuetReviewFileAdded", 1, 5 } } })
    eq(location(), { "+", 2 })
    -- The review closed: the buffer is the user's again, without the coloring.
    e.type(child, "<C-w>h", "q")
    if not h.wait(function()
      return review() == nil
    end, e.TIMEOUT) then
      error("the review is still open")
    end
    eq(
      child.lua([[
        local buf = vim.fn.bufnr(vim.fn.fnamemodify("fresh.txt", ":p"))
        local n = 0
        for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
          if type(m[4].hl_group) == "string" and m[4].hl_group:find("^DuetReviewFile") then
            n = n + 1
          end
        end
        return { vim.api.nvim_buf_is_loaded(buf), vim.bo[buf].modified, n }
      ]]),
      { true, true, 0 }
    )
  end

  -- Criterion 7 --------------------------------------------------------------------------------

  set["review.collapse_empty_side = false: an added and a deleted file have two panes"] = function()
    if renderer == "codediff" then
      h.require_codediff(child)
    end
    child.lua("require('duet').setup(...)", { { review = { renderer = renderer, collapse_empty_side = false } } })
    e.cmd(child, "Duet review HEAD~1 HEAD")
    local two = { { kind = "panel" }, { kind = "old", colored = {} }, { kind = "new", colored = {} } }
    local function panes(r)
      return vim.tbl_map(function(w)
        return { kind = w.kind, colored = w.colored }
      end, r.windows)
    end
    eq(panes(wait_shown("gone.txt")), two)
    e.type(child, "<Tab>", "<Tab>")
    eq(panes(wait_shown("new.txt")), two)
  end

  return set
end

T["native"] = new_set("native")
T["codediff"] = new_set("codediff")

return T
