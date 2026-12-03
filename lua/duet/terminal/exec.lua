---@brief Whether a just-started terminal job's process has run exec yet.
--- Neovim starts a terminal job with forkpty(). The child resets the signal handlers it
--- inherited (SIGHUP, SIGTERM, …) only after forkpty() returns, then runs exec. A signal that
--- reaches it in between runs Neovim's own (libuv's) handler in the child, which writes to the
--- signal pipe the child shares with Neovim: Neovim reads it as its own signal and exits with
--- "Caught deadly signal 'SIGHUP'". jobstop() sends exactly that hangup, so stopping an agent
--- right after starting it can end the editor. A SIGKILL can't be caught, so it is safe in
--- that window; the terminal uses it for a process this module has not seen run exec.
---
--- Until exec, the process's command line is Neovim's own; it changes at exec (to "" for an
--- instant on Linux while exec runs). It is read from /proc where there is one, else with ps.
--- Windows starts jobs without fork (ConPTY), so a job there counts as exec'd at once.
---
--- watch() follows a job from its start without blocking. wait() blocks for a few
--- milliseconds, for a terminal about to be wiped: Neovim closes its pty (a hangup) before
--- any event duet could kill the process in (see Session's BufWinLeave in duet.terminal).

local M = {}

-- How often a watch checks the process, and how long it waits at most by default.
local POLL_MS = 10
local TIMEOUT_MS = 2000

---@alias duet.ExecState "exec"|"forked"|"gone"
---@alias duet.ExecResult "exec"|"gone"|"timeout"|"unknown"
---@alias duet.ExecWaitResult duet.ExecResult

---What a process's command line says about it, given Neovim's own.
---@param own string Neovim's command line
---@param now string|nil the process's command line, nil if it is gone (or a zombie)
---@return duet.ExecState state "forked": not run exec yet (or inside it); "exec": runs its program
function M.classify(own, now)
  if now == nil then
    return "gone"
  elseif now == "" or now == own then
    return "forked"
  end
  return "exec"
end

---@param path string
---@return string|nil
local function read(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

---The command line of `pid` from /proc, nil once it is gone or a zombie.
---@param pid integer
---@return string|nil
local function proc_cmdline(pid)
  local text = read("/proc/" .. pid .. "/cmdline")
  if text == "" then
    -- Inside exec, or a zombie.
    local stat = read("/proc/" .. pid .. "/stat") or ""
    -- The state follows the last ")": the command name in between may hold one.
    if stat == "" or stat:match(".*%) (%a)") == "Z" then
      return nil
    end
  end
  return text
end

---Parse `ps -o pid=,args=` output into command lines by pid.
---@param out string
---@return table<integer, string>
local function parse_ps(out)
  local lines = {}
  for line in vim.gsplit(out, "\n", { plain = true }) do
    -- A process inside exec has an empty command line, and ps may drop the space after its pid.
    local pid, args = line:match("^%s*(%d+)%s*(.-)%s*$")
    if pid then
      lines[tonumber(pid)] = args
    end
  end
  return lines
end

---@return "proc"|"ps"|"none"
local function default_backend()
  if vim.fn.has("win32") == 1 then
    return "none"
  end
  return vim.uv.fs_stat("/proc/self/cmdline") and "proc" or "ps"
end

---Whether a job started here can be caught before exec: false on Windows, which starts jobs
---without fork.
---@return boolean
function M.needed()
  return vim.fn.has("win32") == 0
end

---What `pid` is doing now, read at once where that is cheap (/proc), for a stop that must
---decide on the spot. Nil where it can't be read so (no /proc, or Neovim's own command line
---can't be read): the caller decides without it.
---@param pid integer
---@return duet.ExecState|nil
function M.check(pid)
  if default_backend() ~= "proc" then
    return nil
  end
  local own = proc_cmdline(vim.uv.os_getpid())
  if not own or own == "" then
    return nil
  end
  return M.classify(own, proc_cmdline(pid))
end

---@class duet.ExecWatchOpts
---@field timeout_ms? integer give up after this long (default 2000)
---@field backend? "proc"|"ps" how to read command lines (default: /proc where there is one, else ps)

---Watch the process `pid`, just started by Neovim, until it has run exec or is gone. Never
---blocks: it checks on the next event-loop turn, then on a util.poll() every few
---milliseconds, on the main loop, and calls `cb` once, never inside a check (a pcall) and
---always after this function has returned: "exec", "gone", "timeout" (the command lines were
---read, and the process was still forked at the deadline) or "unknown" (no read came
---through by then). When the command lines can't be read (ps is missing or fails), it stops
---checking but still reports "unknown" only at the deadline, so the process counts as not
---exec'd until then; so does a read that throws. When the poll itself fails (no timer to
---check on), it reports "unknown" at once, on a later turn: nothing will tell.
---
---A timeout means "not seen", never "exec'd": the terminal keeps treating the process as
---not run exec yet (#167). Counting it as exec'd would let a stop send the hangup that ends
---the editor if the process really is still in the fork (a very busy machine), to spare an
---agent that has run exec a SIGKILL instead of a hangup. So after a timeout the terminal
---keeps asking: a stop reads the process with check() (/proc) or, without /proc, a short
---wait(); each time the terminal leaves its last window it waits for exec with wait() (at
---most 500 ms). Either one's "exec" or "gone" ends it; a stop that still can't tell kills
---with SIGKILL, and the agent misses its cleanup. "unknown" is different: nothing will ever
---tell, so the terminal counts the process as exec'd past the deadline, as it always did.
---The start's hidden float closes on either, so a later wipe of a terminal started hidden is
---not covered.
---@param pid integer
---@param cb fun(result: duet.ExecResult)
---@param opts? duet.ExecWatchOpts
function M.watch(pid, cb, opts)
  opts = opts or {}
  local backend = opts.backend or default_backend()
  if backend == "none" then
    vim.schedule(function()
      cb("exec")
    end)
    return
  end
  local own_pid = vim.uv.os_getpid()
  local deadline = vim.uv.hrtime() + (opts.timeout_ms or TIMEOUT_MS) * 1e6
  -- seen: a read has shown the process still forked, so a deadline is a timeout, not unknown.
  -- failed: nothing to tell exec by, so the watch stops reading and reports "unknown" at the
  -- deadline.
  -- result: the watch is over with it. reported: `cb` has been called, or is scheduled.
  local busy, failed, seen, reported = false, false, false, false
  local result ---@type duet.ExecResult|nil
  local poll ---@type duet.Poll|nil

  -- The watch is over: a check returns true, and its caller reports.
  ---@param state duet.ExecResult
  local function finish(state)
    result = result or state
  end

  -- Call `cb` once with the result, outside any check, and stop the poll.
  local function report()
    if reported or not result then
      return
    end
    reported = true
    if poll then
      poll:cancel()
    end
    cb(result)
  end

  -- The poll failed (no timer to check on): nothing will tell. Reported on a later turn, so
  -- after watch() has returned.
  local function report_unknown()
    if reported then
      return
    end
    reported = true
    if poll then
      poll:cancel()
    end
    vim.schedule(function()
      cb("unknown")
    end)
  end

  -- Nothing to tell exec by: stop reading, and report "unknown" at the deadline.
  local function give_up()
    failed = true
  end

  ---@param own string|nil
  ---@param now string|nil
  local function classify(own, now)
    if not own or own == "" then
      give_up()
      return
    end
    local state = M.classify(own, now)
    if state ~= "forked" then
      finish(state --[[@as "exec"|"gone"]])
      return
    end
    seen = true
    if vim.uv.hrtime() > deadline then
      finish("timeout")
    end
  end

  local own_proc = backend == "proc" and proc_cmdline(own_pid) or nil
  -- One read of the command lines: at once (/proc), or a ps whose answer classifies.
  local function read_once()
    if backend == "proc" then
      return classify(own_proc, proc_cmdline(pid))
    end
    busy = true
    local ok = pcall(
      vim.system,
      { "ps", "-ww", "-o", "pid=,args=", "-p", own_pid .. "," .. pid },
      { text = true },
      function(res)
        vim.schedule(function()
          busy = false
          if result or reported or failed then
            return
          end
          local lines = parse_ps(res.stdout or "")
          if not lines[own_pid] then
            -- ps failed, or can't show us: nothing to tell exec by.
            return give_up()
          end
          classify(lines[own_pid], lines[pid])
          -- Outside the poll's check: report at once.
          report()
        end)
      end
    )
    if not ok then
      busy = false
      give_up()
    end
  end

  -- One check of the poll: true once the watch is over. A read that throws is logged and
  -- counts as nothing to tell exec by: "unknown" at the deadline, never earlier.
  local function check()
    if result or reported then
      return true
    end
    -- Before the in-flight read: a ps that never answers must not hold the watch open.
    if vim.uv.hrtime() > deadline then
      finish((seen and not failed) and "timeout" or "unknown")
      return true
    end
    if failed or busy then
      return false
    end
    local ok, err = pcall(read_once)
    if not ok then
      require("duet.log").error("exec watch: check failed: %s", tostring(err))
      busy = false
      give_up()
    end
    return result ~= nil
  end

  -- The first check on the next turn, as a watch always started; the poll checks after it.
  vim.schedule(function()
    if not reported and check() then
      report()
    end
  end)
  -- The poll calls back outside its check: once the watch is over, or with an error, which it
  -- gives at once when it can't make a timer.
  poll = require("duet.util").poll(nil, check, function(err)
    if err then
      return report_unknown()
    end
    report()
  end, { later = true, interval_ms = POLL_MS, name = "exec watch" })
end

-- How long wait() blocks the editor at most by default. The child resets its handlers as
-- soon as it runs, so this is a few milliseconds unless the machine is very busy.
local WAIT_TIMEOUT_MS = 500

---Run ps for `own_pid` and `pid` and wait for its output until `deadline` (hrtime) at most.
---A ps still running then is killed and not waited for (SystemObj:wait() would wait again
---after its own timeout). Empty output when ps fails to start or fails.
---@param own_pid integer
---@param pid integer
---@param deadline number
---@return table<integer, string>|nil lines nil at the deadline
local function ps_until(own_pid, pid, deadline)
  local res
  local ok, proc = pcall(vim.system, { "ps", "-ww", "-o", "pid=,args=", "-p", own_pid .. "," .. pid }, {
    text = true,
  }, function(r)
    res = r
  end)
  if not ok then
    return {}
  end
  local left_ms = math.max(0, math.ceil((deadline - vim.uv.hrtime()) / 1e6))
  -- Fast events only (ps's exit among them), as SystemObj:wait() does: no RPC request,
  -- scheduled callback or timer runs while a window closes. vim.wait() can fail where it is
  -- not allowed (a fast callback): then this is the deadline.
  pcall(vim.wait, left_ms, function()
    return res ~= nil
  end, 1, true)
  if not res then
    pcall(function()
      proc:kill("sigkill")
    end)
    return nil
  end
  return parse_ps(res.stdout or "")
end

---@class duet.ExecWaitOpts
---@field timeout_ms? integer give up after this long (default 500)
---@field backend? "proc"|"ps" how to read command lines (default: /proc where there is one, else ps)

---Wait, blocking the editor, until `pid` has run exec or is gone, for at most `timeout_ms`.
---For the one moment that can't wait for a watch: a terminal buffer about to be wiped, whose
---pty Neovim closes (hanging its process up) before any later event runs. "exec" at once
---where jobs start without fork (Windows); "unknown" at once when the command lines can't be
---read (ps fails or can't show us, or Neovim's own is unreadable), as there is nothing to
---wait on. It never blocks past the deadline: a ps still running then is killed.
---@param pid integer
---@param opts? duet.ExecWaitOpts
---@return duet.ExecWaitResult
function M.wait(pid, opts)
  opts = opts or {}
  local backend = opts.backend or default_backend()
  if backend == "none" then
    return "exec"
  end
  local own_pid = vim.uv.os_getpid()
  local deadline = vim.uv.hrtime() + (opts.timeout_ms or WAIT_TIMEOUT_MS) * 1e6
  local own = backend == "proc" and proc_cmdline(own_pid) or nil
  while true do
    local now
    if backend == "proc" then
      now = proc_cmdline(pid)
    else
      local lines = ps_until(own_pid, pid, deadline)
      if not lines then
        return "timeout"
      end
      own, now = lines[own_pid], lines[pid]
    end
    if not own or own == "" then
      -- Nothing to tell exec by.
      return "unknown"
    end
    local state = M.classify(own, now)
    if state ~= "forked" then
      return state --[[@as "exec"|"gone"]]
    end
    if vim.uv.hrtime() > deadline then
      return "timeout"
    end
    vim.uv.sleep(1)
  end
end

return M
