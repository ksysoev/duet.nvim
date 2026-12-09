-- Shared by the review view tests that drive a child Neovim (tests/test_review_ui.lua,
-- tests/test_review_ui_renderer.lua, tests/test_review_ui_renderer_splits.lua and tests/test_review_ui_context.lua):
-- the fixture repository and the child's
-- prelude; and by every test that opens a view without a review session: `_G.open_view` (M.install()). Not a test
-- file.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")

local M = {}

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

-- In the child: `_G.open_view(source, opts?)` opens a review view of `source` as its one owner, the review
-- session, does (duet.review.ui.open() requires it): the annotation store first (ui.open_store()), given with
-- `opts`, and a `q` that closes the view unless `opts.keys` gives the keys (`{}`: none). Gives what ui.open() gives.
local OPEN_VIEW = [[
  _G.open_view = function(source, opts)
    local ui = require("duet.review.ui")
    local store, err = ui.open_store(source)
    opts = vim.tbl_extend("force", { store = store, store_error = err }, opts or {})
    if opts.keys == nil then
      opts.keys = {
        {
          lhs = "q",
          desc = "close the review",
          run = function(view)
            view:close()
          end,
        },
      }
    end
    return ui.open(source, opts)
  end
]]

-- In the child: `_G.open(spec)` resolves `spec` and opens its review in `_G.v`, then waits
-- for its first file; `_G.shown(path)` waits until the diff shows `path`.
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  _G.root = root
  _G.ui = require("duet.review.ui")
  -- `_G.collapse(on)` sets review.collapse_empty_side (#429). Off unless a case turns it on: the
  -- cases of an added or a deleted file (the fixture's first) are of the two-pane diff.
  _G.collapse = function(on)
    require("duet.config").get().review.collapse_empty_side = on
  end
  _G.collapse(false)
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

-- The range most cases review: the last commit.
M.RANGE = { base = "HEAD~1", against = "HEAD" }

---A set whose cases each start `child` on a new fixture repository, given to `on_root`, with
---the prelude run; the repository is removed after the case.
---@param child table
---@param on_root fun(root: string)
---@return table set
function M.new_set(child, on_root)
  local root
  return MiniTest.new_set({
    hooks = {
      pre_case = function()
        child.setup()
        root = fixture()
        on_root(root)
        M.install(child)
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
end

---Define `_G.open_view(source, opts?)` in `child` (started), for a test that opens a review view without a
---review session: see OPEN_VIEW.
---@param child table
function M.install(child)
  child.lua(OPEN_VIEW)
end

---The short hash of `rev` in the fixture repository `root`.
---@param root string
---@param rev string
---@return string
function M.short(root, rev)
  return vim.trim(h.git(root, "rev-parse", "--short=7", rev))
end

return M
