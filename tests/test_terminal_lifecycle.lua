local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local lifecycle = require("duet.terminal.lifecycle")

local T = MiniTest.new_set()

local START_FOCUS = { act = "start", show = "focus" }
local KEEP_FOCUS = { act = "keep", show = "focus" }
local RESTART_FOCUS = { act = "restart", show = "focus" }
local HIDE = { act = "hide" }
local START = { act = "start" }
local KEEP = { act = "keep" }
local RESTART = { act = "restart" }
local FAIL = { act = "fail", show = "show" }
local START_SHOW = { act = "start", show = "show" }
local RESTART_SHOW = { act = "restart", show = "show" }

-- Every request in every state, hidden and shown in the current tab. "none" and "released"
-- have no window of their own, so only their hidden row is reachable; the shown row is
-- there to pin that a stray `visible` changes nothing.
-- { request, state, decision when hidden, decision when shown }
local CASES = {
  { "open", "none", START_FOCUS, START_FOCUS },
  { "open", "released", START_FOCUS, START_FOCUS },
  { "open", "starting", KEEP_FOCUS, KEEP_FOCUS },
  { "open", "running", KEEP_FOCUS, KEEP_FOCUS },
  { "open", "exited", KEEP_FOCUS, KEEP_FOCUS },
  { "open", "exited_seen", RESTART_FOCUS, RESTART_FOCUS },

  { "toggle", "none", START_FOCUS, START_FOCUS },
  { "toggle", "released", START_FOCUS, START_FOCUS },
  { "toggle", "starting", KEEP_FOCUS, HIDE },
  { "toggle", "running", KEEP_FOCUS, HIDE },
  { "toggle", "exited", KEEP_FOCUS, HIDE },
  { "toggle", "exited_seen", RESTART_FOCUS, HIDE },

  { "ensure", "none", START, START },
  { "ensure", "released", START, START },
  { "ensure", "starting", KEEP, KEEP },
  { "ensure", "running", KEEP, KEEP },
  { "ensure", "exited", FAIL, FAIL },
  { "ensure", "exited_seen", RESTART, RESTART },

  { "send", "none", START_SHOW, START_SHOW },
  { "send", "released", START_SHOW, START_SHOW },
  { "send", "starting", KEEP, KEEP },
  { "send", "running", KEEP, KEEP },
  { "send", "exited", FAIL, FAIL },
  { "send", "exited_seen", RESTART_SHOW, RESTART_SHOW },
}

T["decide"] = MiniTest.new_set()

T["decide"]["per state"] = MiniTest.new_set({ parametrize = CASES })

T["decide"]["per state"]["gives the action for the request in the state"] = function(request, state, hidden, shown)
  eq(lifecycle.decide(request, state, false), hidden)
  eq(lifecycle.decide(request, state, true), shown)
end

T["decide"]["covers every request and state"] = function()
  local seen = {}
  for _, case in ipairs(CASES) do
    seen[case[1] .. " " .. case[2]] = true
  end
  for _, request in ipairs({ "open", "toggle", "ensure", "send" }) do
    for _, state in ipairs({ "none", "starting", "running", "exited", "exited_seen", "released" }) do
      eq(seen[request .. " " .. state], true)
    end
  end
end

T["decide"]["gives a new table each time"] = function()
  local first = lifecycle.decide("open", "running", false)
  first.show = nil
  eq(lifecycle.decide("toggle", "running", false), KEEP_FOCUS)
  eq(lifecycle.decide("open", "running", false), KEEP_FOCUS)
end

T["decide"]["throws on an unknown request or state"] = function()
  eq(pcall(lifecycle.decide, "close", "running", false), false)
  eq(pcall(lifecycle.decide, "open", "gone", false), false)
end

return T
