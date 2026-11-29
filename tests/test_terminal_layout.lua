local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local layout = require("duet.terminal.layout")

-- The facts of a resize: nothing changed in the room and no window was entered, unless
-- `facts` says otherwise.
local function resize(facts)
  return vim.tbl_extend("force", { room_changed = false, enlarging = false, entered_grew = false }, facts)
end

local T = MiniTest.new_set()

T["resize_kind()"] = MiniTest.new_set({
  parametrize = {
    {
      "room changed wins over enlarging and hand",
      resize({ room_changed = true, enlarging = true, entered_grew = true, recorded = 40, size = 30 }),
      "relayout",
    },
    { "room changed with the same size", resize({ room_changed = true, recorded = 40, size = 40 }), "relayout" },
    { "room changed, for the event", resize({ room_changed = true }), "relayout" },
    {
      "enlarging with a changed size",
      resize({ enlarging = true, entered_grew = true, recorded = 40, size = 30 }),
      "duet",
    },
    {
      "enlarging with the same size",
      resize({ enlarging = true, entered_grew = true, recorded = 40, size = 40 }),
      "duet",
    },
    {
      "enlarging, but the entered window did not grow",
      resize({ enlarging = true, recorded = 40, size = 30 }),
      "hand",
    },
    {
      "enlarging, the entered window did not grow, same size",
      resize({ enlarging = true, recorded = 40, size = 40 }),
      false,
    },
    { "a size other than the recorded one", resize({ recorded = 40, size = 30 }), "hand" },
    { "no recorded size", resize({ size = 30 }), "hand" },
    { "the recorded size", resize({ recorded = 40, size = 40 }), false },
    { "enlarging, the entered window did not grow, for the event", resize({ enlarging = true }), false },
    { "nothing changed, for the event", resize({}), false },
  },
})

T["resize_kind()"]["%s"] = function(_, facts, want)
  eq(layout.resize_kind(facts) or false, want)
end

return T
