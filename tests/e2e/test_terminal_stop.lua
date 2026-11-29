-- Acceptance tests of stopping the agent right after starting it (issue #125). Neovim forks
-- a terminal job's process, which keeps Neovim's signal handlers until it runs exec: a hangup
-- then ends the editor ("Caught deadly signal 'SIGHUP'"). duet kills such a process with
-- SIGKILL instead (see duet.terminal.exec; tests/test_terminal.lua checks how each stop
-- reaches the process). The child's jobstart() does not wait for exec here
-- (`exec_wait = false`), unlike in the other e2e sets.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T, child = e.new_set({ exec_wait = false })

---Run `code` in the child `n` times, one call each, so a stop in it comes before the editor
---has run its event loop again, and check the editor still answers after each.
---@param code string
---@param n integer
local function cycles(code, n)
  for i = 1, n do
    child.lua(code)
    eq({ i, child.lua_get("1 + 1") }, { i, 2 })
  end
  eq(child.lua_get("_G.exec_wait"), vim.NIL)
  eq(e.session(child), nil)
  eq(e.notes(child), {})
end

T["stopping the agent right after starting it never kills the editor"] = function()
  cycles("vim.cmd('Duet'); vim.cmd('Duet! close')", 200)
end

T["restarting the agent right after starting it never kills the editor"] = function()
  -- The restart stops the first agent, the close the second.
  cycles("vim.cmd('Duet'); vim.cmd('Duet restart'); vim.cmd('Duet! close')", 50)
end

return T
