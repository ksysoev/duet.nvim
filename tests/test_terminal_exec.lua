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

return T
