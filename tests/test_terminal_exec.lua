local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local exec = require("duet.terminal.exec")

local T = MiniTest.new_set()

T["classify"] = MiniTest.new_set({
  parametrize = {
    -- { case, own, want, now } (`now` last: nil there is the process gone)
    { "gone", "nvim --headless", "gone" },
    { "inside exec", "nvim --headless", "forked", "" },
    { "not yet", "nvim --headless", "forked", "nvim --headless" },
    { "its program", "nvim --headless", "exec", "sh -c cat" },
  },
})

T["classify"]["%s"] = function(_, own, want, now)
  eq(exec.classify(own, now), want)
end

-- The backends this system can read: /proc only where there is one; ps everywhere (forced on
-- Linux too).
local backends = { { "ps" } }
if vim.uv.fs_stat("/proc/self/cmdline") then
  table.insert(backends, 1, { "proc" })
end

---Watch `pid` and wait for the result.
---@param pid integer
---@param opts? duet.ExecWatchOpts
---@return string|nil result, boolean early whether cb ran before watch() returned
local function watch(pid, opts)
  local result
  exec.watch(pid, function(r)
    result = r
  end, opts)
  local early = result ~= nil
  h.wait(function()
    return result ~= nil
  end, 5000)
  return result, early
end

T["watch"] = MiniTest.new_set({ parametrize = backends })

T["watch"]["reports a process that runs its program"] = function(backend)
  local job = vim.fn.jobstart({ "sleep", "5" })
  local pid = vim.fn.jobpid(job)
  local result, early = watch(pid, { backend = backend })
  vim.fn.jobstop(job)
  eq(result, "exec")
  eq(early, false)
end

T["watch"]["times out on a process with Neovim's command line"] = function(backend)
  local result, early = watch(vim.uv.os_getpid(), { backend = backend, timeout_ms = 100 })
  eq(result, "timeout")
  eq(early, false)
end

T["watch"]["reports a process that is gone"] = function(backend)
  local proc = vim.system({ "sh", "-c", "exit 0" })
  local pid = proc.pid
  proc:wait()
  local result, early = watch(pid, { backend = backend })
  eq(result, "gone")
  eq(early, false)
end

-- ps that can't tell: it fails to start, its output lacks Neovim's own line, or it never
-- answers.
T["watch on a failing read"] = MiniTest.new_set({
  parametrize = {
    {
      "ps never answers",
      function()
        return {}
      end,
    },
    {
      "ps fails to start",
      function()
        error("ENOENT: no such file or directory")
      end,
    },
    {
      "ps shows nothing",
      function(_, _, on_exit)
        vim.schedule(function()
          on_exit({ code = 1, stdout = "" })
        end)
        return {}
      end,
    },
  },
})

T["watch on a failing read"]["%s: reports unknown at the deadline, not before"] = function(_, system)
  local real = vim.system
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = system
  local start = vim.uv.hrtime()
  local ok, result = pcall(watch, vim.uv.os_getpid(), { backend = "ps", timeout_ms = 300 })
  local elapsed_ms = (vim.uv.hrtime() - start) / 1e6
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = real
  eq(ok, true)
  eq(result, "unknown")
  eq(elapsed_ms >= 290, true)
end

-- No timer to check on (e.g. out of handles): nothing will tell, so "unknown", after watch()
-- has returned.
T["watch without a timer reports unknown, after it returned"] = function()
  local real = vim.uv.new_timer
  local result
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.uv.new_timer = function()
    return nil, "EMFILE: too many open files"
  end
  local ok, err = pcall(exec.watch, vim.uv.os_getpid(), function(r)
    result = r
  end, { backend = "ps" })
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.uv.new_timer = real
  eq({ ok, err, result }, { true, nil, nil })
  h.wait(function()
    return result ~= nil
  end, 1000)
  eq(result, "unknown")
end

-- The first check comes on the next event-loop turn, not an interval later: a callback
-- scheduled right after watch() runs after it. /proc only, which reads in the check itself.
T["watch checks on the next turn"] = function()
  if not vim.uv.fs_stat("/proc/self/cmdline") then
    MiniTest.skip("needs /proc")
  end
  local job = vim.fn.jobstart({ "sleep", "5" })
  local pid = vim.fn.jobpid(job)
  assert(exec.wait(pid, { timeout_ms = h.timeout(1000) }) == "exec", "the process did not run exec")
  local result, seen
  exec.watch(pid, function(r)
    result = r
  end, { backend = "proc" })
  vim.schedule(function()
    seen = result or "none"
  end)
  h.wait(function()
    return seen ~= nil
  end)
  vim.fn.jobstop(job)
  eq(seen, "exec")
end

-- A read that throws tells nothing: the watch stops reading and reports "unknown" at the
-- deadline, not before, so the process counts as not exec'd until then. /proc only, which
-- classifies in the check itself.
T["watch with a read that throws reports unknown at the deadline"] = function()
  if not vim.uv.fs_stat("/proc/self/cmdline") then
    MiniTest.skip("needs /proc")
  end
  local real = exec.classify
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  exec.classify = function()
    error("boom")
  end
  local result, at
  local start = vim.uv.hrtime()
  exec.watch(vim.uv.os_getpid(), function(r)
    result, at = r, vim.uv.hrtime()
  end, { backend = "proc", timeout_ms = 200 })
  local ok = pcall(h.wait, function()
    return result ~= nil
  end, 5000)
  exec.classify = real
  eq(ok, true)
  eq(result, "unknown")
  eq((at - start) / 1e6 >= 200, true)
end

-- ps prints a process inside exec with an empty command line, and may drop the space after
-- its pid: that is still "forked", not "gone".
T["watch on ps output"] = MiniTest.new_set()

T["watch on ps output"]["a process with no command line is still watched"] = function()
  local real = vim.system
  local own = vim.uv.os_getpid()
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  vim.system = function(_, _, on_exit)
    vim.schedule(function()
      on_exit({ code = 0, stdout = ("  %d nvim --embed\n  999999\n"):format(own) })
    end)
    return {}
  end
  local ok, result = pcall(watch, 999999, { backend = "ps", timeout_ms = 300 })
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = real
  eq(ok, true)
  eq(result, "timeout")
end

---Run exec.wait() and time it.
---@param pid integer
---@param opts? duet.ExecWaitOpts
---@return string result, number elapsed_ms
local function timed_wait(pid, opts)
  local start = vim.uv.hrtime()
  local result = exec.wait(pid, opts)
  return result, (vim.uv.hrtime() - start) / 1e6
end

T["wait"] = MiniTest.new_set({ parametrize = backends })

T["wait"]["returns once a process runs its program"] = function(backend)
  local job = vim.fn.jobstart({ "sleep", "5" })
  local pid = vim.fn.jobpid(job)
  local result = exec.wait(pid, { backend = backend, timeout_ms = h.timeout(2000) })
  vim.fn.jobstop(job)
  eq(result, "exec")
end

T["wait"]["times out on a process with Neovim's command line, within the bound"] = function(backend)
  local result, elapsed_ms = timed_wait(vim.uv.os_getpid(), { backend = backend, timeout_ms = 100 })
  eq(result, "timeout")
  eq(elapsed_ms >= 100, true)
  eq(elapsed_ms < h.timeout(1000), true)
end

T["wait"]["reports a process that is gone"] = function(backend)
  local proc = vim.system({ "sh", "-c", "exit 0" })
  local pid = proc.pid
  proc:wait()
  eq(exec.wait(pid, { backend = backend }), "gone")
end

T["wait on a failing read"] = MiniTest.new_set({
  parametrize = {
    {
      "ps fails to start",
      function()
        error("ENOENT: no such file or directory")
      end,
    },
    {
      "ps shows nothing",
      function(_, _, on_exit)
        on_exit({ code = 1, stdout = "" })
        return { kill = function() end }
      end,
    },
  },
})

T["wait on a failing read"]["%s: says it can't tell, at once"] = function(_, system)
  local real = vim.system
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = system
  local ok, result, elapsed_ms = pcall(timed_wait, vim.uv.os_getpid(), { backend = "ps", timeout_ms = 2000 })
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = real
  eq(ok, true)
  eq(result, "unknown")
  eq(elapsed_ms < h.timeout(500), true)
end

-- A ps that never answers is killed at the deadline, and not waited for after that.
T["wait on a ps that never answers"] = function()
  local real = vim.system
  local killed
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  vim.system = function()
    return {
      kill = function(_, signal)
        killed = signal
      end,
      wait = function()
        error("waited on ps")
      end,
    }
  end
  local ok, result, elapsed_ms = pcall(timed_wait, vim.uv.os_getpid(), { backend = "ps", timeout_ms = 200 })
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the case
  vim.system = real
  eq(ok, true)
  eq(result, "timeout")
  eq(killed, "sigkill")
  eq(elapsed_ms >= 190, true)
  eq(elapsed_ms < h.timeout(400), true)
end

T["check"] = MiniTest.new_set()

T["check"]["reads /proc at once, or says nothing without it"] = function()
  local job = vim.fn.jobstart({ "sleep", "5" })
  local pid = vim.fn.jobpid(job)
  -- Once the watch has seen exec, a check agrees.
  watch(pid)
  local state = exec.check(pid)
  vim.fn.jobstop(job)
  eq(state, vim.uv.fs_stat("/proc/self/cmdline") and "exec" or nil)
end

T["needed"] = function()
  eq(exec.needed(), vim.fn.has("win32") == 0)
end

return T
