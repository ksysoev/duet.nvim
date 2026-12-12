-- Acceptance tests of the file panel's icons (issue #598): `:Duet review` with an icon provider
-- stubbed in the child (nvim-web-devicons in `package.loaded`, mini.icons as `_G.MiniIcons`, as
-- they are once loaded), `review.icons`, and the `review` section of `:checkhealth duet`.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local LUA, TXT = h.glyph(0xE620), h.glyph(0xF15C)

-- The project: commit 1 has mod.lua and del.txt; commit 2 (HEAD) changes mod.lua, removes
-- del.txt and adds add.txt.
local function project(child)
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b" }, ["del.txt"] = { "gone" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B" }, ["del.txt"] = false, ["add.txt"] = { "new" } }, message = "change" },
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

---Stub nvim-web-devicons in the child: `.lua` and `.txt` icons, groups `DevLua` and `DevTxt`.
local function stub_devicons()
  child.lua(
    [[
    local icons = ...
    package.loaded["nvim-web-devicons"] = {
      get_icon = function(_, ext)
        return icons[ext], ext == "lua" and "DevLua" or "DevTxt"
      end,
    }
  ]],
    { { lua = LUA, txt = TXT } }
  )
end

---Run `:Duet review HEAD~1 HEAD` and give the panel's lines once its files are listed.
---@return string[]
local function review_panel()
  e.cmd(child, "Duet review HEAD~1 HEAD")
  local function panel()
    return child.lua([[
      local view = require("duet.review.ui").current()
      if not view or not view:panel_window() then
        return {}
      end
      return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(view:panel_window()), 0, -1, false)
    ]])
  end
  h.wait(function()
    local lines = panel()
    return #lines == 5 and not lines[1]:find("loading", 1, true)
  end, e.TIMEOUT)
  return panel()
end

---The highlight groups on the panel's line `row` (1-based), left to right.
---@param row integer
---@return string[]
local function groups(row)
  return child.lua(
    [[
    local row = ...
    local buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():panel_window())
    local marks = vim.api.nvim_buf_get_extmarks(buf, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })
    table.sort(marks, function(a, b) return a[3] < b[3] end)
    local out = {}
    for _, m in ipairs(marks) do
      if m[4].hl_group and m[4].end_row == row - 1 then
        out[#out + 1] = m[4].hl_group
      end
    end
    return out
  ]],
    { row }
  )
end

---`:checkhealth duet`'s text.
---@return string
local function checkhealth()
  e.cmd(child, "checkhealth duet")
  return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

T["the file panel shows nvim-web-devicons' icon before each path, in its group"] = function()
  stub_devicons()
  eq(review_panel(), {
    "HEAD~1..HEAD (1 commit)",
    "? help",
    ">  A +1 -0 " .. TXT .. " add.txt",
    "   D +0 -1 " .. TXT .. " del.txt",
    "   M +1 -1 " .. LUA .. " mod.lua",
  })
  eq(groups(5), { "DuetReviewModified", "DuetReviewAdded", "DuetReviewDeleted", "DevLua" })
end

T["with mini.icons and nvim-web-devicons, mini.icons' icons"] = function()
  stub_devicons()
  child.lua([[
    _G.MiniIcons = { get = function() return "m", "MiniIconsBlue" end }
  ]])
  eq(review_panel()[5], "   M +1 -1 m mod.lua")
  eq(groups(5)[4], "MiniIconsBlue")
end

T["review.icons = false: the panel without icons"] = function()
  stub_devicons()
  e.setup(child, { review = { icons = false } })
  eq(review_panel()[5], "   M +1 -1 mod.lua")
end

T[":checkhealth duet names the panel's icon provider, none, or off"] = function()
  local report = checkhealth()
  eq(report:find("file panel icons: none found", 1, true) ~= nil, true)
  stub_devicons()
  eq(checkhealth():find("OK file panel icons: nvim-web-devicons", 1, true) ~= nil, true)
  child.lua([[_G.MiniIcons = { get = function() return "m" end }]])
  eq(checkhealth():find("OK file panel icons: mini.icons", 1, true) ~= nil, true)
  e.setup(child, { review = { icons = false } })
  eq(checkhealth():find("file panel icons: off (review.icons = false)", 1, true) ~= nil, true)
end

return T
