-- Integration tests of the file panel's icons (issue #598), duet.review.icons and the view's file
-- list, in a child Neovim on the fixture repository of tests/review_ui_helpers.lua: each provider
-- stubbed in the child (mini.icons as `_G.MiniIcons`, nvim-web-devicons in `package.loaded`), both,
-- neither, `review.icons = false`, the rows' highlights, renames, context files, a file the
-- provider has no icon for, and an owner's outline (an explanation's), which gets none.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local T = ui.new_set(child, function() end)

-- The stubs' icons: by extension, else the provider's default.
local LUA, TXT, DEFAULT = h.glyph(0xE620), h.glyph(0xF15C), h.glyph(0xF016)

-- The review of HEAD~1..HEAD with work.lua (unchanged there) as a context file.
local SPEC = { base = "HEAD~1", against = "HEAD", context = { "work.lua" } }

-- In the child: `_G.stub_mini(prefix)` and `_G.stub_devicons(prefix)` install a provider whose
-- groups start with `prefix`, recording each call in `_G.calls`; `_G.panel_hl(row)` gives the
-- highlighted texts of a panel line (1-based) as `{ text, group }`, left to right.
local PRELUDE = [[
  _G.calls = {}
  local function icon_of(path, prefix)
    local ext = vim.fn.fnamemodify(path, ":e")
    if ext == "lua" then
      return _G.icons.lua, prefix .. "Lua"
    elseif ext == "txt" then
      return _G.icons.txt, prefix .. "Txt"
    end
    return _G.icons.default, prefix .. "Default"
  end
  _G.stub_mini = function(prefix)
    _G.MiniIcons = {
      get = function(category, path)
        table.insert(_G.calls, { "mini", category, path })
        return icon_of(path, prefix)
      end,
    }
  end
  _G.stub_devicons = function(prefix)
    package.loaded["nvim-web-devicons"] = {
      get_icon = function(name, ext, opts)
        table.insert(_G.calls, { "devicons", name, ext, opts and opts.default })
        -- It knows `.lua` only: another type gets its default icon, when asked for one.
        if ext == "lua" then
          return icon_of(name, prefix)
        elseif opts and opts.default then
          return _G.icons.default, prefix .. "Default"
        end
        return nil, nil
      end,
    }
  end
  _G.panel_hl = function(row)
    local buf = vim.api.nvim_win_get_buf(_G.v:panel_window())
    local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      local d = m[4]
      if d.hl_group and d.end_row == row - 1 then
        out[#out + 1] = { m[3], line:sub(m[3] + 1, d.end_col), d.hl_group }
      end
    end
    table.sort(out, function(a, b)
      return a[1] < b[1]
    end)
    return vim.tbl_map(function(x)
      return { x[2], x[3] }
    end, out)
  end
]]

---Open the review of SPEC and wait until its files are listed; give the panel's lines.
---@return string[]
local function open()
  child.lua("_G.open(...)", { SPEC })
  child.lua([[_G.wait(function() return #_G.panel_lines() > 3 and not _G.panel_lines()[3]:find("loading") end)]])
  return child.lua("return _G.panel_lines()")
end

---The panel's rows with `icons` before the paths (nil: no icons, as before #598).
---@param icons? { add: string, del: string, mod: string, ren: string, work: string }
---@return string[]
local function rows(icons)
  local function i(name)
    return icons and (icons[name] .. " ") or ""
  end
  return {
    "HEAD~1..HEAD (1 commit)",
    "? help",
    ">  A +1 -0 " .. i("add") .. "add.txt",
    "   D +0 -1 " .. i("del") .. "del.txt",
    "   M +2 -1 " .. i("mod") .. "mod.lua",
    "   R +1 -1 " .. i("ren") .. "ren_old.txt → ren_new.txt",
    "           " .. i("work") .. "work.lua [context]",
  }
end

local ICONS = { add = TXT, del = TXT, mod = LUA, ren = TXT, work = LUA }

T["icons"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua("_G.icons = ...", { { lua = LUA, txt = TXT, default = DEFAULT } })
      child.lua(PRELUDE)
    end,
  },
})

T["icons"]["neither provider: the panel as before"] = function()
  eq(open(), rows())
  eq(child.lua("return _G.panel_hl(3)"), {
    { "A", "DuetReviewAdded" },
    { "+1", "DuetReviewAdded" },
    { "-0", "DuetReviewDeleted" },
  })
end

T["icons"]["mini.icons: its icon before each path, in its group; a rename the new path's"] = function()
  child.lua("_G.stub_mini('Mini')")
  eq(open(), rows(ICONS))
  -- The status and counts keep their groups; the icon has the provider's.
  eq(child.lua("return _G.panel_hl(3)"), {
    { "A", "DuetReviewAdded" },
    { "+1", "DuetReviewAdded" },
    { "-0", "DuetReviewDeleted" },
    { TXT, "MiniTxt" },
  })
  eq(child.lua("return _G.panel_hl(5)"), {
    { "M", "DuetReviewModified" },
    { "+2", "DuetReviewAdded" },
    { "-1", "DuetReviewDeleted" },
    { LUA, "MiniLua" },
  })
  eq(child.lua("return _G.panel_hl(6)")[4], { TXT, "MiniTxt" })
  -- A context file: its icon, then the tag in its group.
  eq(child.lua("return _G.panel_hl(7)"), { { LUA, "MiniLua" }, { "[context]", "DuetReviewContext" } })
  -- Asked once per file, by its path (a rename: the new one).
  eq(child.lua("return _G.calls"), {
    { "mini", "file", "add.txt" },
    { "mini", "file", "del.txt" },
    { "mini", "file", "mod.lua" },
    { "mini", "file", "ren_new.txt" },
    { "mini", "file", "work.lua" },
  })
end

T["icons"]["each path asked once across redraws; again for another provider and on reload"] = function()
  child.lua("_G.stub_mini('Mini')")
  eq(open(), rows(ICONS))
  -- The panel drawn again (a file shown, the filter, a redraw): no provider call.
  child.lua("_G.v:show('mod.lua')")
  child.lua([[_G.wait(function() return _G.panel_lines()[5]:sub(1, 1) == ">" end)]])
  child.lua("_G.v:render(); _G.v:render()")
  eq(#child.lua("return _G.calls"), 5)
  -- Another provider (mini.icons set up again: a new table): asked again, its icons drawn.
  child.lua("_G.calls = {}; _G.stub_mini('Again'); _G.v:render()")
  eq(#child.lua("return _G.calls"), 5)
  eq(child.lua("return _G.panel_hl(5)")[4], { LUA, "AgainLua" })
  child.lua("_G.v:render()")
  eq(#child.lua("return _G.calls"), 5)
  -- `R` lists the files again, and asks for their icons again.
  child.lua("_G.calls = {}; _G.v:reload()")
  child.lua([[_G.wait(function() return #_G.calls >= 5 end)]])
  eq(#child.lua("return _G.calls"), 5)
end

T["icons"]["nvim-web-devicons: its icons and groups, the default icon for a type it does not know"] = function()
  child.lua("_G.stub_devicons('Dev')")
  eq(open(), rows({ add = DEFAULT, del = DEFAULT, mod = LUA, ren = DEFAULT, work = LUA }))
  eq(child.lua("return _G.panel_hl(5)")[4], { LUA, "DevLua" })
  eq(child.lua("return _G.panel_hl(3)")[4], { DEFAULT, "DevDefault" })
  -- Asked by the file's name and extension, with its default icon for a type it does not know.
  eq(child.lua("return _G.calls[3]"), { "devicons", "mod.lua", "lua", true })
end

T["icons"]["both loaded: mini.icons wins"] = function()
  child.lua("_G.stub_devicons('Dev'); _G.stub_mini('Mini')")
  eq(open(), rows(ICONS))
  eq(child.lua("return _G.panel_hl(5)")[4], { LUA, "MiniLua" })
  eq(child.lua("return vim.tbl_filter(function(c) return c[1] == 'devicons' end, _G.calls)"), {})
end

T["icons"]["review.icons = false: the panel as before, a provider loaded"] = function()
  child.lua("_G.stub_mini('Mini'); require('duet').setup({ review = { icons = false } })")
  eq(open(), rows())
  eq(child.lua("return _G.calls"), {})
end

T["icons"]["a file the provider gives no icon, and a wider icon: the paths stay in line"] = function()
  -- A CJK character: two cells.
  local wide = h.glyph(0x4E2D)
  child.lua(
    [[
    local wide = ...
    _G.MiniIcons = {
      get = function(_, path)
        if path == "del.txt" then
          error("boom")
        elseif path == "mod.lua" then
          return wide, "Wide"
        end
        return "x", nil
      end,
    }
  ]],
    { wide }
  )
  local lines = open()
  eq(lines[3], ">  A +1 -0 x  add.txt")
  eq(lines[4], "   D +0 -1    del.txt")
  eq(lines[5], "   M +2 -1 " .. wide .. " mod.lua")
  -- No group: no highlight on the icon.
  eq(#child.lua("return _G.panel_hl(3)"), 3)
  eq(child.lua("return _G.panel_hl(5)")[4], { wide, "Wide" })
end

T["icons"]["an owner's outline (an explanation's) has no icons"] = function()
  child.lua("_G.stub_mini('Mini')")
  open()
  child.lua([[
    _G.v:set_outline({
      entries = {
        { label = "Overview" },
        { label = "Step 1: the change", file = "mod.lua", indent = 1 },
      },
    })
  ]])
  eq(child.lua("return { _G.panel_lines()[3], _G.panel_lines()[4] }"), { "  Overview", "    Step 1: the change" })
  eq(child.lua("return _G.panel_hl(4)"), {})
end

return T
