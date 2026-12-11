-- duet.review.keys: the one table of the review's keys (#567), data only.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local keys = require("duet.review.keys")

local child = h.new_child()

local T = MiniTest.new_set()

T["table"] = MiniTest.new_set()

T["table"]["requires nothing"] = function()
  local path = assert(vim.api.nvim_get_runtime_file("lua/duet/review/keys.lua", false)[1], "no keys.lua")
  local requires = {}
  for line in io.lines(path) do
    if line:find("require", 1, true) and not vim.startswith(vim.trim(line), "--") then
      requires[#requires + 1] = line
    end
  end
  eq(requires, {})
end

T["table"]["each key has a name and an lhs of its own"] = function()
  local names, lhs = {}, {}
  for _, key in ipairs(keys.list) do
    eq({ key.name, names[key.name], lhs[key.lhs] }, { key.name, nil, nil })
    names[key.name], lhs[key.lhs] = true, true
    eq(keys.lhs[key.name], key.lhs)
  end
end

T["table"]["the walkthrough's key names: the step keys, the group keys, then the diagram key"] = function()
  eq(keys.walkthrough, { "next_step", "prev_step", "next_group", "prev_group", "mark_group", "diagram" })
end

T["setup()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
    end,
    post_case = child.stop,
  },
})

T["setup()"]["loads no review UI module"] = function()
  local got = child.lua([[
    require("duet").setup({})
    local loaded = {}
    for _, name in ipairs({ "duet.review.ui", "duet.review.session", "duet.review.walkthrough" }) do
      loaded[name] = package.loaded[name] ~= nil
    end
    return loaded
  ]])
  eq(got, { ["duet.review.ui"] = false, ["duet.review.session"] = false, ["duet.review.walkthrough"] = false })
end

return T
