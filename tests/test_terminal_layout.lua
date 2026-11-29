local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local layout = require("duet.terminal.layout")

local T = MiniTest.new_set()

T["resize_kind()"] = MiniTest.new_set({
  parametrize = {
    {
      "room changed wins over enlarging and hand",
      { room_changed = true, enlarging = true, recorded = 40, size = 30 },
      "relayout",
    },
    {
      "room changed with the same size",
      { room_changed = true, enlarging = false, recorded = 40, size = 40 },
      "relayout",
    },
    { "enlarging with a changed size", { room_changed = false, enlarging = true, recorded = 40, size = 30 }, "duet" },
    { "enlarging with the same size", { room_changed = false, enlarging = true, recorded = 40, size = 40 }, "duet" },
    {
      "a size other than the recorded one",
      { room_changed = false, enlarging = false, recorded = 40, size = 30 },
      "hand",
    },
    { "no recorded size", { room_changed = false, enlarging = false, size = 30 }, "hand" },
    { "the recorded size", { room_changed = false, enlarging = false, recorded = 40, size = 40 }, false },
  },
})

T["resize_kind()"]["%s"] = function(_, facts, want)
  eq(layout.resize_kind(facts) or false, want)
end

return T
