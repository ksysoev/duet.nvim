-- The rows the Claude-like fake agent takes from capture files
-- (tests/e2e/fixtures/claude_screen.lua). The fake checks them only when it starts, where a
-- bad capture shows as an e2e timeout; loading the module here fails with its message.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function screen()
  return dofile("tests/e2e/fixtures/claude_screen.lua")
end

T["claude_screen"] = MiniTest.new_set()

T["claude_screen"]["loads the rows it takes from captures"] = function()
  local ok, err = pcall(screen)
  eq({ ok, ok or err }, { true, true })
end

T["claude_screen"]["takes three logo rows, the last one with the cwd"] = function()
  local logo = screen().LOGO
  eq(#logo, 3)
  eq(logo[1]:find("Claude Code v", 1, true) ~= nil, true)
  eq(select(2, logo[3]:gsub("%%s", "")), 1)
end

T["claude_screen"]["takes the folder-trust dialog with two one-row choices"] = function()
  local trust = screen().TRUST
  eq(#trust.choices, 2)
  for _, choice in ipairs(trust.choices) do
    eq(#choice, 1)
  end
  local filled = 0
  for _, row in ipairs(trust.head) do
    filled = filled + select(2, row:gsub("%%s", ""))
  end
  eq(filled, 1)
end

return T
