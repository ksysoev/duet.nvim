-- Acceptance tests of one review kept by two Neovims at once (issue #304): both annotate the
-- same `:Duet review`, whose annotations are saved in one file (they share stdpath("state")), and
-- neither save loses the other's annotations.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The second editor: its stdpath("state") is the first one's, set before each start.
local other_env = { DUET_LOG_LEVEL = "debug" }
local other = h.new_child(other_env)
other.e2e = {}

-- Declared first: the hooks refer to the child.
local T, child
T, child = e.new_set({
  hooks = {
    pre_case = function()
      -- mod.lua: commit 2 (HEAD) changes b to B and adds f.
      h.git_repo({
        { files = { ["mod.lua"] = { "a", "b", "c", "d", "e", "g" } }, message = "initial" },
        { files = { ["mod.lua"] = { "a", "B", "c", "d", "e", "f", "g" } }, message = "change" },
      }, { root = child.project })
      other_env.XDG_STATE_HOME = child.home .. "/state"
      e.start(other)
      other.fn.chdir(child.project)
    end,
    post_case = function()
      other.stop()
    end,
  },
})

---`:Duet review HEAD~1 HEAD` in `c`, showing mod.lua's new side. With `resume`, the review's
---store holds that many saved annotations: answer the question that comes first with Resume.
---@param c table a child
---@param resume? integer
local function open(c, resume)
  e.cmd(c, "Duet review HEAD~1 HEAD")
  if resume then
    -- The default vim.ui.select asks with a numbered list.
    e.wait_for_screen(c, ("Resume %d annotation"):format(resume))
    e.type(c, "1<CR>")
  end
  local function shown(in_new)
    return c.lua(
      [[
      local in_new = ...
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "mod.lua"
        and (not in_new or vim.api.nvim_get_current_win() == view.renderer:windows().new)
    ]],
      { in_new }
    )
  end
  if not h.wait(function()
    return shown(false)
  end, e.TIMEOUT) then
    error("the review shows no file", 2)
  end
  e.search(c, "mod.lua")
  e.type(c, "<CR>")
  if not h.wait(function()
    return shown(true)
  end, e.TIMEOUT) then
    error("the review does not show mod.lua", 2)
  end
end

---Annotate line `line` of the new side in `c` with `text`.
---@param c table
---@param line integer
---@param text string
local function annotate(c, line, text)
  e.type(c, line .. "G", "a")
  e.type(c, text, "<C-s>")
end

---The annotations of `c`'s current review: `{ start line, text }`.
---@param c table
---@return table[]
local function annotations(c)
  return c.lua([[
    return vim.tbl_map(function(a)
      return { a.start_line, a.text }
    end, require("duet.review.ui").current().store:list())
  ]])
end

---The annotation texts drawn in the current tab of `c` (the virtual lines of its windows).
---@param c table
---@return string
local function drawn(c)
  return c.lua([[
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        for _, chunks in ipairs(m[4].virt_lines or {}) do
          for _, chunk in ipairs(chunks) do
            out[#out + 1] = chunk[1]
          end
        end
      end
    end
    return table.concat(out, "\n")
  ]])
end

T["both editors annotate one review, and neither save loses the other's annotations"] = function()
  open(child)
  open(other)
  annotate(child, 6, "from one")
  annotate(other, 2, "from two")
  -- Each review closes, and saves: the first, then the second.
  e.cmd(child, "tabclose")
  e.cmd(other, "tabclose")
  -- Opened again, the first editor's review shows both.
  open(child, 2)
  eq(annotations(child), { { 2, "from two" }, { 6, "from one" } })
  h.wait(function()
    return drawn(child):find("from two", 1, true) ~= nil
  end, e.TIMEOUT)
  eq(drawn(child):find("from two", 1, true) ~= nil, true)
  eq(drawn(child):find("from one", 1, true) ~= nil, true)
end

T["an open review takes in the other editor's save when it saves, and draws it"] = function()
  open(child)
  open(other)
  annotate(other, 2, "from two")
  e.cmd(other, "tabclose")
  -- The first editor's next save merges the file: its view draws the other's annotation.
  annotate(child, 6, "from one")
  local function both()
    local text = drawn(child)
    return text:find("from two", 1, true) ~= nil and text:find("from one", 1, true) ~= nil
  end
  if not h.wait(both, e.TIMEOUT) then
    error("drawn: " .. drawn(child))
  end
  eq(annotations(child), { { 2, "from two" }, { 6, "from one" } })
  eq(e.notes(child), {})
end

T["the review opened again while it is open takes in the other editor's save, and the open one draws it"] = function()
  open(child)
  annotate(child, 6, "from one")
  -- Saved: nothing of this editor's is left unsaved for the open below.
  e.cmd(child, "lua require('duet.review.ui').current().store:flush()")
  open(other, 1)
  annotate(other, 2, "from two")
  e.cmd(other, "tabclose")
  -- The same review again, in a new tab: its store is the open one (Store.new), which takes in
  -- the other editor's save; the first tab's view is drawn again.
  e.cmd(child, "Duet review HEAD~1 HEAD")
  e.cmd(child, "tabfirst")
  local function both()
    local text = drawn(child)
    return text:find("from two", 1, true) ~= nil and text:find("from one", 1, true) ~= nil
  end
  if not h.wait(both, e.TIMEOUT) then
    error("drawn: " .. drawn(child))
  end
  eq(annotations(child), { { 2, "from two" }, { 6, "from one" } })
end

return T
