-- The hook's `started` from $DUET_HOOK_TIME (bridge/hook_time.lua, pure): the event's time when it
-- is valid, else the bridge's own start and why.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local hook_time = dofile("bridge/hook_time.lua")

local T = MiniTest.new_set()

local OWN = 2064038261305500

local cases = {
  { name = "unset: the bridge's start, nothing to log", value = nil, started = OWN },
  { name = "a time before the start: used", value = "2064038260415333", started = 2064038260415333 },
  { name = "the start itself: used", value = ("%d"):format(OWN), started = OWN },
  { name = "zero: used", value = "0", started = 0 },
  { name = "empty", value = "", started = OWN, why = "$DUET_HOOK_TIME is empty" },
  { name = "a word", value = "soon", started = OWN, why = 'not a decimal integer: "soon"' },
  { name = "negative", value = "-5", started = OWN, why = "not a decimal integer" },
  { name = "a fraction", value = "12.5", started = OWN, why = "not a decimal integer" },
  { name = "spaces around", value = " 12 ", started = OWN, why = "not a decimal integer" },
  { name = "hex", value = "0x10", started = OWN, why = "not a decimal integer" },
  { name = "an exponent", value = "1e3", started = OWN, why = "not a decimal integer" },
  {
    name = "later than the start",
    value = ("%d"):format(OWN + 1),
    started = OWN,
    why = "later than the bridge's start",
  },
  { name = "far too many digits", value = ("9"):rep(40), started = OWN, why = "later than the bridge's start" },
}

for _, case in ipairs(cases) do
  T[case.name] = function()
    local started, why = hook_time.started(case.value, OWN)
    eq(started, case.started)
    if case.why then
      assert(why, "no reason")
      eq({ why, why:find(case.why, 1, true) ~= nil }, { why, true })
    else
      eq(why, nil)
    end
  end
end

return T
