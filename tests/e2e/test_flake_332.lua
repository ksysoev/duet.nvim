-- TEMPORARY (#332, removed before merge): the case "after a tab closes | a multi-line send in
-- the turn the tab closes is submitted after the redraw" of test_claude.lua, 30 times in a row.
local MiniTest = require("mini.test")

local NAME = "a multi-line send in the turn the tab closes is submitted after the redraw"
local sub = dofile("tests/e2e/test_claude.lua")["after a tab closes"]
local case = sub[NAME]
assert(case, "no such case")
for key in pairs(sub) do
  sub[key] = nil
end
for i = 1, 30 do
  sub[("%s #%02d"):format(NAME, i)] = case
end

local T = MiniTest.new_set()
T["after a tab closes"] = sub
return T
