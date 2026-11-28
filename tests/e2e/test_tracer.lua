-- Tracer for the acceptance suite: duet driven from :Duet through the fake agent's terminal
-- and back, on every CI target.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T, child = e.new_set()

T["tracer"] = MiniTest.new_set()

T["tracer"]["opens the agent, sends a text and shows the agent's echo"] = function()
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "fake>")

  -- The default layout: the agent's terminal in a split on the right of the code window.
  local layout = e.layout(child)
  eq(layout.floats, {})
  eq(layout.layout[1], "row")
  local wins = layout.layout[2]
  eq(#wins, 2)
  eq({ wins[1][1], wins[1][2].buftype, wins[1][2].duet }, { "leaf", "", false })
  eq({ wins[2][1], wins[2][2].buftype, wins[2][2].duet }, { "leaf", "terminal", true })

  e.cmd(child, "Duet send hello")
  e.wait_for_terminal(child, "echo: hello")
  e.wait_for_screen(child, "echo: hello")

  -- One bracketed paste, then Enter.
  eq(e.record(child), "\27[200~hello\27[201~\r")
  eq(e.notes(child), {})
end

T["tracer"]["sends a text longer than the terminal is wide"] = function()
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "fake>")
  local width = child.lua_get("vim.api.nvim_win_get_width(require('duet.terminal').current():window())")
  -- Wraps the input box over several rows.
  local text = ("0123456789"):rep(math.ceil(width * 2.5 / 10))

  e.cmd(child, "Duet send " .. text)
  e.wait_for_terminal(child, "echo: " .. text)

  eq(e.record(child), "\27[200~" .. text .. "\27[201~\r")
  eq(e.notes(child), {})
end

-- A hangup that reaches a job's process before it has run exec ends the editor (see the
-- jobstart() wait in tests/e2e/helpers.lua). The harness must keep a case that does this
-- from killing its child.
T["tracer"]["stopping the agent right after starting it leaves the editor running"] = function()
  for _ = 1, 10 do
    -- One call: the stop comes before the editor has run its event loop again.
    child.lua("vim.cmd('Duet'); vim.cmd('Duet! close')")
    eq(child.lua_get("1 + 1"), 2)
  end
  -- Every start spawned the agent, and the harness waited for each to run exec.
  eq(child.lua_get("{ _G.exec_wait.jobs, _G.exec_wait.timeouts }"), { 10, 0 })
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
  eq(e.notes(child), {})
end

-- TEMP (#98): fails on purpose to show the failure artifacts in CI; removed in the next commit.
T["tracer"]["TEMP fails on purpose"] = function()
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "fake>")
  e.cmd(child, "Duet send boom")
  e.wait_for_terminal(child, "echo: boom")
  e.wait_for_terminal(child, "text that never appears", 500)
end

return T
