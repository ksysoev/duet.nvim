-- Acceptance tests of a review of a file that has a swap file (issue #292): another Neovim
-- edits it, or a session crashed. `:Duet review` shows its new side as a
-- read-only copy read from disk, with one warning and without the swap file's ATTENTION
-- prompt; it can be annotated and sent; duet's load leaves the swap file as it was, and the
-- user's own `:edit` of the file still gets the prompt. The agent is the Claude-like fake.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."

local WARNING = "[duet] review: work.lua has a swap file (another Neovim, or a crashed session); showing a read-only copy. "
  .. ":edit it to recover or delete the swap file"

-- Declared first: the hook refers to the child.
local T, child

---The project, on main: work.lua (x y z), changed in the worktree to x Y z w; then a swap
---file for work.lua, as another Neovim would leave it, in the child's swap directory
---(`_G.swap_dir`), with 'swapfile' on.
local function project()
  h.git_repo({
    { files = { ["work.lua"] = { "x", "y", "z" } }, message = "initial" },
    { files = { ["work.lua"] = { "x", "Y", "z", "w" } } },
  }, { root = child.project })
  child.lua([[
    _G.swap_dir = vim.fn.stdpath("state") .. "/test-swap/"
    vim.fn.mkdir(_G.swap_dir, "p")
    vim.o.directory = _G.swap_dir .. "/"
    vim.o.swapfile = true
    vim.o.updatecount = 200
    vim.cmd.edit("work.lua")
    vim.cmd.preserve()
    local swap = vim.fn.swapname("%")
    local copy = vim.fn.readblob(swap)
    vim.cmd("bwipeout!")
    vim.fn.writefile(copy, swap)
    _G.path = vim.fn.getcwd() .. "/work.lua"
    -- The swap directory's files and their bytes.
    _G.swaps = function()
      local got = {}
      for _, name in ipairs(vim.fn.readdir(_G.swap_dir)) do
        got[name] = vim.fn.readblob(_G.swap_dir .. name)
      end
      return got
    end
    _G.before = _G.swaps()
    vim.cmd("messages clear")
  ]])
end

T, child = e.new_set({ claude = true, hooks = { pre_case = project } })

---What the current review shows: the file shown and the focused window's kind; nil without
---a review.
---@return table|nil
local function where()
  local w = child.lua([[
    local view = require("duet.review.ui").current()
    if not view then
      return vim.NIL
    end
    local win = vim.api.nvim_get_current_win()
    local wins = view.renderer:windows()
    local kind = win == wins.old and "old" or win == wins.new and "new" or win == view:panel_window() and "panel"
      or "?"
    return { view.shown or vim.NIL, kind }
  ]])
  return w ~= vim.NIL and w or nil
end

---Wait until the review shows work.lua.
local function wait_shown()
  if not h.wait(function()
    local w = where()
    return w ~= nil and w[1] == "work.lua"
  end, e.TIMEOUT) then
    error("the review does not show work.lua: " .. vim.inspect(where()), 2)
  end
end

---The notifications about the swap file.
---@return string[]
local function warnings()
  return vim.tbl_map(
    function(note)
      return note.msg
    end,
    vim.tbl_filter(function(note)
      return note.msg:find("swap file", 1, true) ~= nil
    end, e.notes(child))
  )
end

---The user's `:edit` of work.lua, its prompt answered Quit: how many prompts it got.
---@return integer
local function user_edit()
  return child.lua([[
    local prompts = 0
    vim.api.nvim_create_autocmd("SwapExists", {
      callback = function()
        prompts = prompts + 1
        vim.v.swapchoice = "q"
      end,
    })
    pcall(vim.cmd.edit, _G.path)
    return prompts
  ]])
end

-- Criteria 1, 3 and 4 ------------------------------------------------------------------

T[":Duet review --worktree shows a file with a swap file as a read-only copy, with one warning and no prompt"] = function()
  e.cmd(child, "Duet review --worktree")
  wait_shown()
  local got = child.lua([[
    local wins = require("duet.review.ui").current().renderer:windows()
    local function side(win)
      local buf = vim.api.nvim_win_get_buf(win)
      return {
        lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
        own = vim.api.nvim_buf_get_name(buf) == _G.path,
        modifiable = vim.bo[buf].modifiable,
      }
    end
    return { old = side(wins.old), new = side(wins.new) }
  ]])
  eq(got, {
    old = { lines = { "x", "y", "z" }, own = false, modifiable = false },
    new = { lines = { "x", "Y", "z", "w" }, own = false, modifiable = false },
  })
  eq(warnings(), { WARNING })
  -- No ATTENTION prompt, no E325, and the file's own buffer was not left behind.
  eq(e.mode(child), "n")
  local messages = child.fn.execute("messages")
  eq({ messages:find("E325", 1, true), messages:find("ATTENTION", 1, true) }, { nil, nil })
  eq(child.lua_get("vim.fn.bufexists(_G.path)"), 0)
  -- Shown again in the same review (e.g. back from another file): no second warning.
  child.lua([[
    _G.again = false
    require("duet.review.ui").current():open_file(1, function(ok)
      _G.again = ok
    end)
  ]])
  h.wait(function()
    return child.lua_get("_G.again") == true
  end, e.TIMEOUT)
  eq(child.lua_get("_G.again"), true)
  eq(warnings(), { WARNING })

  e.type(child, "q")
  h.wait(function()
    return where() == nil
  end, e.TIMEOUT)
  eq(where(), nil)
  eq(child.lua_get("vim.deep_equal(_G.swaps(), _G.before)"), true)
  eq(user_edit(), 1)
end

-- Criteria 2, 3 and 4 ------------------------------------------------------------------

T[":Duet review annotates the copy and q sends the annotations with their lines"] = function()
  e.cmd(child, "Duet review")
  wait_shown()
  e.search(child, "work.lua")
  e.type(child, "<CR>")
  h.wait(function()
    local w = where()
    return w ~= nil and w[2] == "new"
  end, e.TIMEOUT)
  eq(where(), { "work.lua", "new" })
  e.type(child, "4G", "a", "and w", "<C-s>")
  e.type(child, "2G", "a", "why Y", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## work.lua:2 (+)\nwhy Y\n\n## work.lua:4 (+)\nand w\n" })
  eq(warnings(), { WARNING })
  eq(child.lua_get("vim.deep_equal(_G.swaps(), _G.before)"), true)
  eq(user_edit(), 1)
end

return T
