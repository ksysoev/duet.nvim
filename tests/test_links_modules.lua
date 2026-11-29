-- The split of duet.links into modules: the pure ones load alone, and the facade keeps
-- every public function.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({
  hooks = {
    pre_case = child.setup,
    post_once = child.stop,
  },
})

---The duet modules loaded in the child, sorted.
---@return string[]
local function loaded_modules()
  return child.lua_get([[(function()
    local names = vim.tbl_filter(function(name)
      return name == "duet" or vim.startswith(name, "duet.")
    end, vim.tbl_keys(package.loaded))
    table.sort(names)
    return names
  end)()]])
end

---Whether the child has a terminal buffer.
---@return boolean
local function has_terminal()
  return child.lua_get([[#vim.tbl_filter(function(buf)
    return vim.bo[buf].buftype == "terminal"
  end, vim.api.nvim_list_bufs()) > 0]])
end

T["pure modules"] = MiniTest.new_set()

local pure_cases = {
  {
    name = "parse loads alone",
    run = [[return #require("duet.links.parse").parse("see a.lua:3")]],
    count = 1,
    loaded = { "duet.links.parse" },
  },
  {
    name = "find loads with parse only",
    run = [[return #require("duet.links.find").find({ "a.lua:3" }, {
      resolve = function(path)
        return "/x/" .. path
      end,
      is_file = function()
        return true
      end,
    })]],
    count = 1,
    loaded = { "duet.links.find", "duet.links.parse" },
  },
}

for _, case in ipairs(pure_cases) do
  T["pure modules"][case.name] = function()
    eq(child.lua(case.run), case.count)
    eq(loaded_modules(), case.loaded)
    eq(has_terminal(), false)
  end
end

-- The facade requires every sub-module when it loads: one that required the facade back
-- at load would make loading it fail (a loop in require).
T["sub-modules"] = MiniTest.new_set({
  parametrize = {
    { "duet.links.parse" },
    { "duet.links.resolve" },
    { "duet.links.find" },
    { "duet.links.osc8" },
    { "duet.links.mouse" },
  },
})

T["sub-modules"]["load without the facade"] = function(module)
  child.lua("require(...)", { module })
  eq(vim.tbl_contains(loaded_modules(), "duet.links"), false)
  MiniTest.expect.no_error(function()
    child.lua([[require("duet.links")]])
  end)
end

local PUBLIC = {
  "parse_ref",
  "parse",
  "resolve",
  "resolver",
  "cwd",
  "find",
  "cell_to_byte",
  "at",
  "at_cursor",
  "at_mouse",
  "visible",
  "open",
  "follow",
  "click_keys",
  "counted_clicks",
  "click",
  "jump",
  "highlight",
  "attach_highlighter",
  "health",
  "attach_osc8",
}

T["facade"] = MiniTest.new_set()

T["facade"]["keeps every public function"] = function()
  local types = child.lua_get(
    [[(function(names)
      local links = require("duet.links")
      local types = {}
      for _, name in ipairs(names) do
        types[name] = type(links[name])
      end
      return types
    end)(...)]],
    { PUBLIC }
  )
  for _, name in ipairs(PUBLIC) do
    eq({ name, types[name] }, { name, "function" })
  end
end

local reexports = {
  { name = "parse", module = "duet.links.parse" },
  { name = "parse_ref", module = "duet.links.parse" },
  { name = "resolve", module = "duet.links.resolve" },
  { name = "resolver", module = "duet.links.resolve" },
  { name = "find", module = "duet.links.find" },
  { name = "cell_to_byte", module = "duet.links.osc8" },
  { name = "attach_osc8", module = "duet.links.osc8" },
  { name = "click", module = "duet.links.mouse" },
  { name = "click_keys", module = "duet.links.mouse" },
  { name = "counted_clicks", module = "duet.links.mouse" },
  { name = "health", module = "duet.links.mouse" },
}

for _, case in ipairs(reexports) do
  T["facade"]["re-exports " .. case.name .. " from " .. case.module] = function()
    local same = child.lua_get(
      [[(function(name, module)
        local fn = require("duet.links")[name]
        return fn ~= nil and fn == require(module)[name]
      end)(...)]],
      { case.name, case.module }
    )
    eq(same, true)
  end
end

return T
