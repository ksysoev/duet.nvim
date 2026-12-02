-- The exec guard on its own, without a session (see duet.terminal.exec_guard): a terminal job
-- started in the guard's hidden float, with duet.terminal.exec's watch, check and wait stubbed
-- where a case needs the process to look just forked. Each case first waits (with the real
-- exec.wait()) until the process has run exec, so no hangup or wipe here reaches a process
-- that still has Neovim's signal handlers.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local function start()
  child.setup()
  child.lua([[
    require("duet").setup({ log_level = "debug" })
    _G.exec = require("duet.terminal.exec")
    _G.real_wait = exec.wait
    _G.running = function(job)
      return vim.fn.jobwait({ job }, 0)[1] == -1
    end
    -- The log's text, "" before anything was logged.
    _G.log = function()
      local path = require("duet.log").path()
      return vim.fn.filereadable(path) == 1 and table.concat(vim.fn.readfile(path), "\n") or ""
    end
    -- Start `cmd` in a new terminal buffer, hidden in a guard's float, and let the guard
    -- follow it.
    _G.start = function(cmd)
      local buf = vim.api.nvim_create_buf(false, false)
      local guard = require("duet.terminal.exec_guard").new({ buf = buf, label = "session test (fake)" })
      local ok, job, opened = guard:call_hidden(function()
        return vim.fn.jobstart(cmd, { term = true })
      end, 80, 24)
      assert(ok and type(job) == "number" and job > 0, "the job did not start")
      local float = guard:float()
      guard:start(job)
      return guard, buf, job, opened, float
    end
    -- Wait until the job's process has run exec, with the real wait.
    _G.ran_exec = function(job, timeout_ms)
      assert(real_wait(vim.fn.jobpid(job), { timeout_ms = timeout_ms }) == "exec", "the agent did not run exec")
    end
  ]])
end

-- To the guard, the process stays just forked: the watch never reports and a stop can't look.
local function never_seen()
  child.lua([[
    exec.watch = function() end
    exec.check = function() return nil end
  ]])
end

local CAT = { "sh", "-c", "cat" }

---A command that writes "hup" to a new file on a hangup or termination, and "started" to the
---terminal once the trap is set.
---@return string[] cmd
---@return string trap the file
local function trapping()
  local trap = vim.fs.joinpath(h.tmp_dir(), "trapped")
  local script = ('trap "echo hup > %s; exit 0" HUP TERM; echo started; while :; do sleep 0.05; done'):format(trap)
  return { "sh", "-c", script }, trap
end

---What reached the process `pid`: the trapped signal ("" for none) once it is gone.
---@param pid integer
---@param trap string
---@param expect_trap boolean
---@return { trapped: string, alive: boolean }
local function outcome(pid, trap, expect_trap)
  h.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, 5000)
  -- A trapped hangup writes once the shell's sleep returns.
  h.wait(function()
    return (vim.fn.filereadable(trap) == 1) == expect_trap
  end, 1000)
  return {
    trapped = vim.fn.filereadable(trap) == 1 and vim.fn.readfile(trap)[1] or "",
    alive = vim.uv.kill(pid, 0) == 0,
  }
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = start,
    post_once = child.stop,
  },
})

T["stop"] = MiniTest.new_set()

T["stop"]["kills a process not seen to run exec"] = function()
  never_seen()
  local cmd, trap = trapping()
  local r = child.lua(
    [[
    local cmd, timeout_ms = ...
    local guard, buf, job = start(cmd)
    ran_exec(job, timeout_ms)
    assert(wait(function() return h.terminal_text(buf):find("started", 1, true) ~= nil end), "no trap")
    local pid = vim.fn.jobpid(job)
    guard:stop(job)
    return { pid = pid, pending = guard:pending() }
  ]],
    { cmd, h.timeout(5000) }
  )
  eq(r.pending, true)
  eq(outcome(r.pid, trap, false), { trapped = "", alive = false })
  eq(
    child.lua_get("log():find('session test (fake): stopped before its agent ran exec, killed it', 1, true) ~= nil"),
    true
  )
end

T["stop"]["hangs up a process the watch saw run exec"] = function()
  local cmd, trap = trapping()
  local r = child.lua(
    [[
    local cmd = ...
    local guard, buf, job = start(cmd)
    assert(wait(function() return not guard:pending() end), "the watch did not see exec")
    assert(wait(function() return h.terminal_text(buf):find("started", 1, true) ~= nil end), "no trap")
    local pid = vim.fn.jobpid(job)
    local float = guard:float()
    guard:stop(job)
    return { pid = pid, float = float }
  ]],
    { cmd }
  )
  eq(r.float, nil)
  eq(outcome(r.pid, trap, true), { trapped = "hup", alive = false })
  eq(child.lua_get("log():find('killed it', 1, true)"), vim.NIL)
end

-- A timeout has not seen exec (#167): the guard stays pending, the float still closes, and a
-- stop without /proc waits for exec briefly itself.
T["watch timeout"] = function()
  local cmd, trap = trapping()
  local r = child.lua(
    [[
    local cmd, timeout_ms = ...
    exec.watch = function(_, cb) vim.schedule(function() cb("timeout"); _G.reported = true end) end
    exec.check = function() return nil end
    local guard, buf, job, _, float = start(cmd)
    assert(wait(function() return _G.reported end), "the watch did not report")
    local after = { pending = guard:pending(), float = guard:float(), float_open = vim.api.nvim_win_is_valid(float) }
    ran_exec(job, timeout_ms)
    assert(wait(function() return h.terminal_text(buf):find("started", 1, true) ~= nil end), "no trap")
    local waits = {}
    exec.wait = function(p, o)
      waits[#waits + 1] = { p, o.timeout_ms }
      return "exec"
    end
    local pid = vim.fn.jobpid(job)
    guard:stop(job)
    return { after = after, pid = pid, waits = waits, pending = guard:pending() }
  ]],
    { cmd, h.timeout(5000) }
  )
  eq(r.after, { pending = true, float_open = false })
  eq(r.waits, { { r.pid, 100 } })
  eq(r.pending, false)
  eq(outcome(r.pid, trap, true), { trapped = "hup", alive = false })
  eq(
    child.lua_get(
      "log():find('session test (fake): agent not seen to run exec in time, still treated as not run', 1, true) ~= nil"
    ),
    true
  )
end

-- Shown in a window of its own, the terminal no longer needs the float: that window's
-- BufWinLeave settles the guard (called here as the session's autocmd would).
T["hide and show before exec"] = MiniTest.new_set({
  parametrize = { { "exec", false }, { "timeout", true }, { "unknown", true } },
})

T["hide and show before exec"]["wait says %s"] = function(result, pending)
  never_seen()
  local r = child.lua(
    [[
    local cmd, result, timeout_ms = ...
    local guard, buf, job, opened, float = start(cmd)
    ran_exec(job, timeout_ms)
    local before = { opened = opened, held = guard:float() == float, is_float = guard:is_float(float) }
    vim.cmd("split")
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    guard:shown(win)
    local shown = {
      float = guard:float(),
      float_open = vim.api.nvim_win_is_valid(float),
      is_float = guard:is_float(win),
      wins = vim.fn.win_findbuf(buf),
    }
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return result
    end
    guard:settle(job)
    return {
      before = before,
      shown = shown,
      win = win,
      pid = vim.fn.jobpid(job),
      waited = waited,
      pending = guard:pending(),
      running = running(job),
    }
  ]],
    { CAT, result, h.timeout(5000) }
  )
  eq(r.before, { opened = true, held = true, is_float = true })
  eq(r.shown, { float_open = false, is_float = false, wins = { r.win } })
  eq({ r.waited, r.pending, r.running }, { { r.pid }, pending, true })
end

-- A wipe hangs the process up before BufUnload; the float gives the buffer a window, so its
-- BufWinLeave (the session's autocmd, set here by the test) waits for exec first (#166).
T["wipe while the float is open waits for exec before the buffer goes"] = function()
  never_seen()
  local r = child.lua(
    [[
    local cmd, timeout_ms = ...
    local guard, buf, job, _, float = start(cmd)
    ran_exec(job, timeout_ms)
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = { p, vim.api.nvim_buf_is_valid(buf) }
      return "exec"
    end
    vim.api.nvim_create_autocmd("BufWinLeave", {
      buffer = buf,
      callback = function()
        guard:settle(job)
      end,
    })
    local pid = vim.fn.jobpid(job)
    local held = guard:float() == float
    vim.cmd("bwipeout! " .. buf)
    return { held = held, pid = pid, waited = waited, pending = guard:pending(), buf_valid = vim.api.nvim_buf_is_valid(buf) }
  ]],
    { CAT, h.timeout(5000) }
  )
  eq({ r.held, r.waited, r.pending, r.buf_valid }, { true, { { r.pid, true } }, false, false })
  eq(child.lua_get("1 + 1"), 2)
end

T["float"] = MiniTest.new_set()

T["float"]["release closes it and ends the waits"] = function()
  never_seen()
  local r = child.lua(
    [[
    local cmd, timeout_ms = ...
    local guard, _, job, _, float = start(cmd)
    ran_exec(job, timeout_ms)
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return "exec"
    end
    guard:release()
    guard:settle(job)
    return { float = guard:float(), float_open = vim.api.nvim_win_is_valid(float), waited = waited, pending = guard:pending() }
  ]],
    { CAT, h.timeout(5000) }
  )
  eq(r, { float_open = false, waited = {}, pending = true })
end

T["float"]["a job that fails to start leaves no float"] = function()
  local r = child.lua([[
    local buf = vim.api.nvim_create_buf(false, false)
    local guard = require("duet.terminal.exec_guard").new({ buf = buf, label = "session test (fake)" })
    local ok, err, opened = guard:call_hidden(function() error("boom") end, 80, 24)
    return { ok = ok, failed = tostring(err):find("boom", 1, true) ~= nil, opened = opened, float = guard:float(), wins = vim.fn.win_findbuf(buf) }
  ]])
  eq(r, { ok = false, failed = true, opened = false, wins = {} })
end

T["hand over skips the wait until taken back"] = function()
  never_seen()
  local r = child.lua(
    [[
    local cmd, timeout_ms = ...
    local guard, _, job = start(cmd)
    ran_exec(job, timeout_ms)
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return "timeout"
    end
    guard:hand_over(true)
    guard:settle(job)
    local during = #waited
    guard:hand_over(false)
    guard:settle(job)
    return { during = during, after = #waited }
  ]],
    { CAT, h.timeout(5000) }
  )
  eq(r, { during = 0, after = 1 })
end

return T
