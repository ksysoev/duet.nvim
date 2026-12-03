-- TEMPORARY (#331, removed before merge): the case "CTRL-click from a code window | from the
-- command-line window does Neovim's own click" of test_links_mouse.lua, 30 times in a row.
local MiniTest = require("mini.test")

local NAME = "from the command-line window does Neovim's own click"
local sub = dofile("tests/e2e/test_links_mouse.lua")["CTRL-click from a code window"]
local case = sub[NAME]
assert(case, "no such case")
for key in pairs(sub) do
  sub[key] = nil
end
for i = 1, 30 do
  sub[("%s #%02d"):format(NAME, i)] = case
end

local T = MiniTest.new_set()
T["CTRL-click from a code window"] = sub
return T
