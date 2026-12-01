-- #195: stopping a session right after a write to its agent must not hang the editor.
--
-- Wiping a terminal while a write to its pty is pending makes Neovim's term_delayed_free()
-- put itself back on its queue; inside a nested event loop (vim.wait()) that queue is drained
-- before libuv runs again, and the editor spins forever, ignoring SIGTERM. A child Neovim
-- driven over RPC (h.new_child()) would hang the runner with it, so each case runs a headless
-- Neovim of its own, isolated as a child is (h.isolated_env()), and kills it (SIGKILL) if it
-- has not quit in time.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- Runs in the headless Neovim, from the repo root: a few rounds of open, write, stop. The
-- stop runs inside vim.wait(), a nested event loop, as it does when a plugin waits or in a
-- test's lua_get(). $CASE says how the session is written to and stopped.
local SCENARIO = [==[
local h = dofile("tests/helpers.lua")
local case = vim.env.CASE
local function fail(msg)
  io.stderr:write(msg .. "\n")
  vim.cmd("cquit 3")
end
h.fake_agent({
  -- The agent reads what it gets, or never does (its pty's buffer fills up).
  script = case == "unread" and [[printf 'READY\r\n'; exec sleep 1000]]
    or [[stty raw -echo; printf 'READY\r\n'; exec cat > /dev/null]],
  is_ready = function(_, lines)
    for _, line in ipairs(lines) do
      if line:find("READY", 1, true) then
        return true
      end
    end
    return false
  end,
})
require("duet").setup({ agent = "fake", send = { submit_delay_ms = 20 } })

-- Write to `s` and stop it, calling `done` once it is stopped.
local CASES = {
  -- The issue's case: a no-submit send calls on_done one turn after its last write.
  send = function(s, done)
    require("duet").send("draft", {
      submit = false,
      on_done = function(err)
        if err then
          fail("send: " .. err)
        end
        s:stop()
        done()
      end,
    })
  end,
  -- A write, and the stop on the next turn.
  next_turn = function(s, done)
    vim.api.nvim_chan_send(s.job, "draft")
    vim.schedule(function()
      s:stop()
      done()
    end)
  end,
  -- A write and the stop in the same turn.
  same_turn = function(s, done)
    vim.schedule(function()
      vim.api.nvim_chan_send(s.job, "draft")
      s:stop()
      done()
    end)
  end,
  -- More than the pty holds, to an agent that never reads it.
  unread = function(s, done)
    vim.api.nvim_chan_send(s.job, string.rep("x", 200000))
    vim.schedule(function()
      s:stop()
      done()
    end)
  end,
}

for round = 1, 3 do
  local s = assert(require("duet.terminal").open())
  local ready = nil
  s:when_ready(5000, function(err)
    ready = err or true
  end)
  vim.wait(5000, function()
    return ready ~= nil
  end, 10)
  if ready ~= true then
    fail(("round %d: the agent is not ready: %s"):format(round, tostring(ready)))
  end
  local stopped = false
  CASES[case](s, function()
    stopped = true
  end)
  if not vim.wait(5000, function()
    return stopped
  end, 10) then
    fail(("round %d: not stopped"):format(round))
  end
  if vim.api.nvim_buf_is_valid(s.buf) then
    fail(("round %d: the buffer was not wiped"):format(round))
  end
end
vim.cmd("qa!")
]==]

local T = MiniTest.new_set()

T["a stop right after a write does not hang the editor"] = MiniTest.new_set({
  parametrize = { { "send" }, { "next_turn" }, { "same_turn" }, { "unread" } },
})

T["a stop right after a write does not hang the editor"]["%s"] = function(case)
  local dir = h.short_tmp_dir()
  local script = dir .. "/scenario.lua"
  vim.fn.writefile(vim.split(SCENARIO, "\n", { plain = true }), script)
  local env = vim.tbl_extend("force", h.isolated_env(dir), { CASE = case })
  local proc = vim.system(
    { vim.v.progpath, "--clean", "--headless", "-n", "-u", "tests/minimal_init.lua", "-c", "luafile " .. script },
    { env = env, text = true }
  )
  -- On a timeout, wait() kills it with SIGKILL: a hung editor ignores SIGTERM.
  local res = proc:wait(h.timeout(20000))
  eq({ code = res.code, signal = res.signal, stderr = res.stderr }, { code = 0, signal = 0, stderr = "" })
end

return T
