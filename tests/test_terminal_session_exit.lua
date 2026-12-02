-- A session's agent exiting or stopped, in a child Neovim (terminal/exit.lua, terminal/exec.lua).
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local th = dofile("tests/terminal_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local function start()
  th.start(child)
end

local function fake(name, cmd, files, opts)
  th.fake(child, name, cmd, files, opts)
end

local CAT = th.CAT

local function mode_becomes(want)
  return th.mode_becomes(child, want)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = start,
    post_once = child.stop,
  },
})

T["exit"] = MiniTest.new_set()

T["exit"]["a clean exit closes the terminal quietly"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 0" })
  local info = child.lua([[
    local code_win = vim.api.nvim_get_current_win()
    local s = assert(T.open())
    local win = s:window()
    wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)
    return {
      buf_valid = vim.api.nvim_buf_is_valid(s.buf), win_valid = vim.api.nvim_win_is_valid(win),
      listed = T.get(s.id) ~= nil, current = T.current() ~= nil,
      back = vim.api.nvim_get_current_win() == code_win, id = s.id,
    }
  ]])
  eq(info.buf_valid, false)
  eq(info.win_valid, false)
  eq({ info.listed, info.current }, { false, false })
  eq(info.back, true)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("run_entries()"), {})
  -- The next :Duet starts a new session.
  child.cmd("Duet")
  eq(child.lua_get("T.current() ~= nil and T.current().id ~= ...", { info.id }), true)
end

T["exit"]["a clean exit closes the panel even when wiping would keep the window"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 0" })
  local info = child.lua([[
    -- When autocommands stop the current window from closing (as a snacks.nvim dashboard
    -- next to it does with a UI attached), :bwipeout puts an empty buffer in the window
    -- and keeps it. Emulate that.
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function(buf, opts)
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
      end
      return delete(buf, opts)
    end
    local s = assert(T.open())
    local win = s:window()
    wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)
    vim.api.nvim_buf_delete = delete
    return { win_valid = vim.api.nvim_win_is_valid(win), wins = #vim.api.nvim_tabpage_list_wins(0) }
  ]])
  eq(info, { win_valid = false, wins = 1 })
end

T["exit"]["a clean exit in the last window leaves a normal buffer there"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 0" })
  local info = child.lua([[
    local s = assert(T.open())
    vim.cmd("only")
    local win = s:window()
    wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)
    local buf = vim.api.nvim_win_get_buf(win)
    return { win_valid = vim.api.nvim_win_is_valid(win), buftype = vim.bo[buf].buftype, listed = T.get(s.id) ~= nil }
  ]])
  eq(info, { win_valid = true, buftype = "", listed = false })
end

T["exit"]["an error exit keeps the window and reports the last output"] = function()
  fake("fake", { "sh", "-c", "read _; echo one; echo; echo 'boom   '; exit 3" })
  child.lua("_G.s = assert(T.open()); _G.win = s:window()")
  eq(mode_becomes("t"), "t")
  child.type_keys("<CR>")
  child.lua("wait(function() return s.exit_code ~= nil end)")
  local info = child.lua_get("{ shown = s:window() == win, listed = T.get(s.id) ~= nil, running = s:is_running() }")
  eq(info, { shown = true, listed = true, running = false })
  -- Terminal mode is left, so the next key does not close the exited terminal.
  eq(mode_becomes("nt"), "nt")
  child.type_keys("k")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(s.buf) and s:window() == win"), true)
  eq(child.lua_get("_G.notes"), {
    {
      msg = "[duet] fake exited with code 3: see the terminal output\none\nboom\nIn the terminal, press i to restart the agent or q to close it.",
      level = vim.log.levels.ERROR,
    },
  })
end

T["exit"]["q closes an exited terminal"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" })
  local info = child.lua([[
    local code = vim.api.nvim_get_current_win()
    _G.s = assert(T.open())
    _G.win = s:window()
    wait(function() return s.exit_code ~= nil end)
    return { code = code }
  ]])
  child.type_keys("q")
  eq(
    child.lua_get([[{
      win = vim.api.nvim_win_is_valid(win), buf = vim.api.nvim_buf_is_valid(s.buf), listed = T.get(s.id) ~= nil,
      wins = #vim.api.nvim_tabpage_list_wins(0), current = vim.api.nvim_get_current_win(),
    }]]),
    { win = false, buf = false, listed = false, wins = 1, current = info.code }
  )
  eq(#child.lua_get("_G.notes"), 1)
end

T["exit"]["i or a restarts an exited agent in the same window"] = MiniTest.new_set({
  parametrize = { { "i" }, { "a" } },
})

T["exit"]["i or a restarts an exited agent in the same window"]["%s"] = function(key)
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" })
  child.lua([[
    _G.s = assert(T.open())
    _G.win = s:window()
    wait(function() return s.exit_code ~= nil end)
  ]])
  eq(mode_becomes("nt"), "nt")
  child.type_keys(key)
  child.lua("wait(function() return T.current() ~= nil and T.current() ~= s end)")
  local info = child.lua_get([[{
    old = T.get(s.id) ~= nil, same_win = T.current():window() == win,
    running = T.current():is_running(), current = vim.api.nvim_get_current_win() == win,
  }]])
  eq(info, { old = false, same_win = true, running = true, current = true })
  eq(mode_becomes("t"), "t")
end

T["exit"]["entering terminal mode another way keeps the exited terminal"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" })
  child.lua([[
    _G.s = assert(T.open())
    _G.win = s:window()
    wait(function() return s.exit_code ~= nil end)
  ]])
  child.cmd("startinsert")
  child.type_keys("j")
  eq(mode_becomes("nt"), "nt")
  eq(
    child.lua_get("{ T.current() == s, vim.api.nvim_win_get_buf(win) == s.buf, s:is_running() }"),
    { true, true, false }
  )
end

T["exit"]["a terminal shown only in another tab is not seen"] = function()
  fake("fake", { "sh", "-c", "read _; echo crash-output; exit 1" })
  local info = child.lua([[
    vim.cmd("tabnew")
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("tabprevious")
    vim.fn.chansend(s.job, "\n")
    wait(function() return s.exit_code ~= nil end)
    local first = assert(T.open())
    return { first_same = first == s, buf = vim.api.nvim_buf_is_valid(s.buf) }
  ]])
  eq({ info.first_same, info.buf }, { true, true })
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(
    vim.endswith(notes[1].msg, "Run :Duet open to see the output, then press i to restart the agent or q to close it."),
    true
  )
  -- Seen now, so opening again restarts.
  eq(child.lua_get("T.open() ~= s"), true)
end

T["exit"]["entering the terminal in another tab counts as seeing it"] = function()
  fake("fake", { "sh", "-c", "read _; echo out; exit 1" })
  child.lua([[
    vim.cmd("tabnew")
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("tabprevious")
    vim.fn.chansend(s.job, "\n")
    wait(function() return s.exit_code ~= nil end)
    vim.cmd("tabnext")
    vim.api.nvim_set_current_win(s:window())
  ]])
  eq(child.lua_get("T.open() ~= s and T.current():is_running()"), true)
end

T["exit"]["the hint names only the keys duet mapped"] = MiniTest.new_set({
  parametrize = {
    { "defaults", {}, "In the terminal, press i to restart the agent or q to close it." },
    { "q = hide", { q = "hide" }, "In the terminal, press i to restart the agent." },
    { "i = hide", { i = "hide" }, "In the terminal, press a to restart the agent or q to close it." },
    { "q = open_link", { q = "open_link" }, "In the terminal, press i to restart the agent." },
  },
})

T["exit"]["the hint names only the keys duet mapped"]["%s"] = function(_, keys, hint)
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" }, {}, { terminal = { keys = keys } })
  child.lua("local s = assert(T.open()); wait(function() return s.exit_code ~= nil end)")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(vim.split(notes[1].msg, "\n")[2], hint)
end

T["exit"]["closing the last window does not pile up empty buffers"] = function()
  fake("fake", CAT)
  local counts = child.lua([[
    local function listed() return #vim.fn.getbufinfo({ buflisted = 1 }) end
    local before = listed()
    for _ = 1, 3 do
      local s = assert(T.open())
      vim.cmd("only")
      assert(s:stop())
    end
    return { before = before, after = listed() }
  ]])
  eq(counts.after, counts.before)
end

T["exit"]["a clean exit in the command-line window closes the terminal once it is left"] = function()
  fake("fake", { "sh", "-c", "read _; exit 0" })
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("wincmd p")
  ]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua("vim.fn.chansend(s.job, '\\n'); wait(function() return s.exit_code ~= nil end); h.settle(50)")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(s.buf)"), true)
  eq(th.leave_cmdwin(child), true)
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
  eq(
    child.lua_get(
      "{ buf = vim.api.nvim_buf_is_valid(s.buf), listed = T.get(s.id) ~= nil, cmdwin = vim.fn.getcmdwintype() }"
    ),
    {
      buf = false,
      listed = false,
      cmdwin = "",
    }
  )
  eq(child.lua_get("_G.notes"), {})
end

-- #239: the exit's wait checks again that no command-line window is open, as the wipe does.
T["exit"]["a clean exit waits for a command-line window opened right after the first closes"] = function()
  fake("fake", { "sh", "-c", "read _; exit 0" })
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("wincmd p")
  ]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua("vim.fn.chansend(s.job, '\\n'); wait(function() return s.exit_code ~= nil end); h.settle(50)")
  -- The keys are read before the main loop runs the wait's check: the first window closes
  -- and the second opens in between. (Not <C-c>: it flushes the keys typed after it.)
  child.type_keys(":quit<CR>q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua("h.settle(100)")
  eq(child.lua_get("{ buf = vim.api.nvim_buf_is_valid(s.buf), state = s:state() }"), { buf = true, state = "exited" })
  eq(th.leave_cmdwin(child), true)
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
  eq(
    child.lua_get(
      "{ buf = vim.api.nvim_buf_is_valid(s.buf), listed = T.get(s.id) ~= nil, cmdwin = vim.fn.getcmdwintype() }"
    ),
    { buf = false, listed = false, cmdwin = "" }
  )
  eq(child.lua_get("_G.notes"), {})
end

T["exit"]["keys from terminal.keys keep their action"] = MiniTest.new_set({
  parametrize = {
    { "q = hide", { q = "hide" }, "q", "hide" },
    { "q = false", { q = false }, "q", "close" },
    { "i = hide", { i = "hide" }, "i", "hide" },
    { "a = hide, i restarts", { a = "hide" }, "i", "restart" },
    { "q = normal_mode, q still closes", { q = "normal_mode" }, "q", "close" },
  },
})

T["exit"]["keys from terminal.keys keep their action"]["%s"] = function(_, keys, key, expected)
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" }, {}, { terminal = { keys = keys } })
  child.lua([[
    _G.s = assert(T.open())
    wait(function() return s.exit_code ~= nil end)
  ]])
  child.type_keys(key)
  local function info()
    return child.lua_get([[{
      visible = s:is_visible(), listed = T.get(s.id) ~= nil,
      restarted = T.current() ~= nil and T.current() ~= s and T.current():is_running(),
    }]])
  end
  local want = ({
    hide = { visible = false, listed = true, restarted = false },
    close = { visible = false, listed = false, restarted = false },
    restart = { visible = false, listed = false, restarted = true },
  })[expected]
  h.wait(function()
    return vim.deep_equal(info(), want)
  end)
  h.settle(50) -- and it stays there
  eq(info(), want)
end

T["exit"]["stopping closes the panel even when wiping would keep the window"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    -- See "a clean exit closes the panel even when wiping would keep the window".
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function(buf, opts)
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
      end
      return delete(buf, opts)
    end
    local s = assert(T.open())
    local win = s:window()
    assert(s:stop())
    vim.api.nvim_buf_delete = delete
    return { win_valid = vim.api.nvim_win_is_valid(win), wins = #vim.api.nvim_tabpage_list_wins(0) }
  ]])
  eq(info, { win_valid = false, wins = 1 })
end

T["exit"]["reports the reason"] = MiniTest.new_set({
  parametrize = {
    { "sh -c 'kill -INT $$'", { "sh", "-c", "sleep 0.2; kill -INT $$" }, "exited with code 130: interrupted (SIGINT)" },
    {
      "a missing command",
      { "sh", "-c", "sleep 0.2; exec duet-no-such-command" },
      "exited with code 127: command not found",
    },
  },
})

T["exit"]["reports the reason"]["%s"] = function(_, cmd, expected)
  fake("fake", cmd)
  child.lua("local s = assert(T.open()); wait(function() return s.exit_code ~= nil end)")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].level, child.lua_get("vim.log.levels.ERROR"))
  eq(notes[1].msg:find(expected, 1, true) ~= nil, true)
end

T["exit"]["close_on_exit"] = MiniTest.new_set({
  parametrize = {
    { "never", 0, true, 0 },
    { "never", 3, true, 1 },
    { "always", 0, false, 0 },
    { "always", 3, false, 1 },
    { "success", 0, false, 0 },
    { "success", 3, true, 1 },
  },
})

T["exit"]["close_on_exit"]["%s, code %d"] = function(policy, code, kept, notes)
  fake("fake", { "sh", "-c", "sleep 0.2; exit " .. code }, {}, { terminal = { close_on_exit = policy } })
  local info = child.lua(
    [[
    local kept = ...
    local s = assert(T.open())
    wait(function() return s.exit_code ~= nil end)
    if kept then
      h.settle(50)
    else
      wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)
    end
    return { buf = vim.api.nvim_buf_is_valid(s.buf), win = s:window() ~= nil }
  ]],
    { kept }
  )
  eq(info, { buf = kept, win = kept })
  local got = child.lua_get("_G.notes")
  eq(#got, notes)
  -- The terminal is gone, so there is nothing to open.
  if notes > 0 and not kept then
    eq(got[1].msg:find("press i", 1, true), nil)
  end
end

T["exit"]["an error exit while hidden says how to see the output"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; echo boom; exit 3" })
  child.lua("local s = assert(T.open()); s:hide(); wait(function() return s.exit_code ~= nil end)")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(
    vim.endswith(
      notes[1].msg,
      "boom\nRun :Duet open to see the output, then press i to restart the agent or q to close it."
    ),
    true
  )
end

T["exit"]["exits caused by duet are quiet"] = MiniTest.new_set({
  parametrize = { { "stop" }, { "restart" }, { "stop_all" } },
})

T["exit"]["exits caused by duet are quiet"]["%s"] = function(action)
  fake("fake", CAT)
  child.lua(
    [[
    local s = assert(T.open())
    local job = s.job
    if ... == "stop" then s:stop() elseif ... == "restart" then assert(T.restart()) else T.stop_all() end
    wait(function() return not running(job) end)
    h.settle(50)
  ]],
    { action }
  )
  eq(child.lua_get("_G.notes"), {})
end

-- How a stop reaches the agent's process (see duet.terminal.exec): one not seen to run exec
-- is killed with SIGKILL, one that runs its program gets the hangup. The agent records a
-- hangup or termination in a file; a SIGKILL leaves it empty. Every stop duet makes goes
-- through the same release. Wiping the buffer is not one of them: Neovim closes the
-- terminal's pty, which hangs its process up, before BufUnload runs (buf_freeall()).
T["stop"] = MiniTest.new_set()

---Start an agent that traps the hangup, wait until it runs, then stop it with `action`.
---@param action string
---@param pending boolean whether the exec watch never reports (the process looks just forked)
---@return { trapped: string, alive: boolean, logged: boolean }
local function stop_agent(action, pending)
  local trap = vim.fs.joinpath(h.tmp_dir(), "trapped")
  local script = ('trap "echo hup > %s; exit 0" HUP TERM; echo started; while :; do sleep 0.05; done'):format(trap)
  fake("fake", { "sh", "-c", script }, {}, { log_level = "debug" })
  if pending then
    -- Nor does the stop's own look (/proc): to duet, the process is still just forked.
    child.lua([[
      local exec = require('duet.terminal.exec')
      exec.watch = function() end
      exec.check = function() return nil end
    ]])
  end
  local pid = child.lua(
    [[
    local s = assert(T.open())
    local action, pending = ...
    wait(function() return text(s.id):find("started", 1, true) ~= nil end)
    if not pending then
      -- The real watch has seen the trap's shell run.
      assert(wait(function() return not s.exec_guard:pending() end), "the watch did not see exec")
    end
    local pid = vim.fn.jobpid(s.job)
    if action == "stop" then
      s:stop()
    elseif action == "restart" then
      assert(T.restart())
    elseif action == "wipe" then
      vim.cmd("bwipeout! " .. s.buf)
    else
      T.stop_all()
    end
    return pid
  ]],
    { action, pending }
  )
  h.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, 5000)
  -- A trapped hangup writes once the shell's sleep returns.
  h.wait(function()
    return (vim.fn.filereadable(trap) == 1) ~= pending
  end, 1000)
  local log = child.lua_get("vim.fn.readfile(require('duet.log').path())")
  return {
    trapped = vim.fn.filereadable(trap) == 1 and vim.fn.readfile(trap)[1] or "",
    alive = vim.uv.kill(pid, 0) == 0,
    logged = table.concat(log, "\n"):find("stopped before its agent ran exec, killed it", 1, true) ~= nil,
  }
end

T["stop"]["kills an agent not seen to run exec"] = MiniTest.new_set({
  parametrize = { { "stop" }, { "restart" }, { "stop_all" } },
})

T["stop"]["kills an agent not seen to run exec"]["%s"] = function(action)
  eq(stop_agent(action, true), { trapped = "", alive = false, logged = true })
end

T["stop"]["hangs up an agent that runs its program"] = MiniTest.new_set({
  parametrize = { { "stop" }, { "restart" }, { "wipe" }, { "stop_all" } },
})

T["stop"]["hangs up an agent that runs its program"]["%s"] = function(action)
  eq(stop_agent(action, false), { trapped = "hup", alive = false, logged = false })
end

-- The watch looks on a timer, so a stop in the same event-loop turn as the start finds it
-- pending. Where /proc can be read at once, the stop looks itself: an agent that has run
-- exec by then gets the hangup.
T["stop"]["hangs up an agent that ran exec before the watch looked"] = function()
  if not vim.uv.fs_stat("/proc/self/cmdline") then
    MiniTest.skip("needs /proc")
  end
  local dir = h.tmp_dir()
  local trap, ready = vim.fs.joinpath(dir, "trapped"), vim.fs.joinpath(dir, "ready")
  local script = ('trap "echo hup > %s; exit 0" HUP TERM; : > %s; while :; do sleep 0.05; done'):format(trap, ready)
  fake("fake", { "sh", "-c", script }, {}, { log_level = "debug" })
  local result = child.lua(
    [[
    local ready, timeout_ms = ...
    local s = assert(T.open())
    -- Wait without running the event loop, so the watch's timer can't fire.
    local deadline = vim.uv.hrtime() + timeout_ms * 1e6
    while not vim.uv.fs_stat(ready) and vim.uv.hrtime() < deadline do
      vim.uv.sleep(5) -- wait-ok: the event loop must not run here
    end
    local pending = s.exec_guard:pending()
    local pid = vim.fn.jobpid(s.job)
    s:stop()
    return { pending = pending, pid = pid }
  ]],
    { ready, h.timeout(5000) }
  )
  eq(result.pending, true)
  h.wait(function()
    return vim.fn.filereadable(trap) == 1
  end, 5000)
  eq(vim.fn.readfile(trap), { "hup" })
  local log = child.lua_get("vim.fn.readfile(require('duet.log').path())")
  eq(table.concat(log, "\n"):find("killed it", 1, true), nil)
end

-- A wipe hangs the terminal's process up before BufUnload (see above): for a shown terminal
-- whose agent is not seen to run exec yet, BufWinLeave waits for exec first (#153). The
-- watch never reports here, and exec.wait() is a stub that records the pid it got. Each
-- case first waits (with the real exec.wait()) until the agent has run exec, so no wipe or
-- hangup here reaches a process that still has Neovim's signal handlers.
T["wait for exec"] = MiniTest.new_set()

---Start an agent the watch never sees run exec, do `action` to it, and say what exec.wait()
---was called with.
---@param action string
---@return { waited: integer[], pid: integer, pending: boolean, running: boolean, buf_valid: boolean }
local function leave_window(action)
  fake("fake", CAT)
  return child.lua(
    [[
    local action, timeout_ms = ...
    local exec = require('duet.terminal.exec')
    local real_wait = exec.wait
    exec.watch = function() end
    exec.check = function() return nil end
    local s
    if action == "wipe hidden" then
      s = assert(T.Session.new(require("duet.agents").get("fake"), { hidden = true }))
    else
      s = assert(T.open())
    end
    local pid = vim.fn.jobpid(s.job)
    assert(real_wait(pid, { timeout_ms = timeout_ms }) == "exec", "the agent did not run exec")
    if action == "wipe, not pending" then
      -- The real wait sees exec: the guard is no longer pending.
      s.exec_guard:settle(s.job)
    end
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return ({ ["hide, timeout"] = "timeout", ["hide, unknown"] = "unknown" })[action] or "exec"
    end
    local job = s.job
    if action == "stop" then
      s:stop()
    elseif action == "restart" then
      assert(T.restart())
    elseif vim.startswith(action, "hide") then
      assert(s:hide())
    else
      vim.cmd("bwipeout! " .. s.buf)
    end
    return {
      waited = waited,
      pid = pid,
      pending = s.exec_guard:pending(),
      running = running(job),
      buf_valid = vim.api.nvim_buf_is_valid(s.buf),
    }
  ]],
    { action, h.timeout(5000) }
  )
end

T["wait for exec"]["a wipe of a shown terminal waits for exec before the buffer goes"] = function()
  local r = leave_window("wipe")
  eq({ r.waited, r.pending, r.buf_valid }, { { r.pid }, false, false })
end

-- A terminal started hidden is in a hidden float until exec, so a wipe closes a window of
-- it first (#166).
T["wait for exec"]["a wipe of a terminal started hidden waits for exec before the buffer goes"] = function()
  local r = leave_window("wipe hidden")
  eq({ r.waited, r.pending, r.buf_valid }, { { r.pid }, false, false })
end

T["wait for exec"]["a hide waits for exec and keeps the agent running"] = function()
  local r = leave_window("hide")
  eq({ r.waited, r.pending, r.running, r.buf_valid }, { { r.pid }, false, true, true })
end

T["wait for exec"]["a hide that times out keeps the agent running and pending"] = function()
  local r = leave_window("hide, timeout")
  eq({ r.waited, r.pending, r.running }, { { r.pid }, true, true })
end

T["wait for exec"]["a hide that can't tell keeps the agent running and pending"] = function()
  local r = leave_window("hide, unknown")
  eq({ r.waited, r.pending, r.running }, { { r.pid }, true, true })
end

T["wait for exec"]["does not wait"] = MiniTest.new_set({
  parametrize = {
    { "wipe, not pending" },
    -- duet's own stop kills the process itself; a restart releases (kills) it next.
    { "stop" },
    { "restart" },
  },
})

T["wait for exec"]["does not wait"]["%s"] = function(action)
  local r = leave_window(action)
  eq({ r.waited, r.buf_valid }, { {}, false })
end

-- Neovim leaves the terminal's window on the way out too, with v:exiting set; stop_all()
-- kills the agents then.
T["wait for exec"]["does not wait while Neovim exits"] = function()
  fake("fake", CAT)
  local marker = vim.fs.joinpath(h.tmp_dir(), "waited")
  child.lua(
    [[
    local marker, timeout_ms = ...
    local exec = require('duet.terminal.exec')
    local real_wait = exec.wait
    exec.watch = function() end
    exec.check = function() return nil end
    local s = assert(T.open())
    assert(real_wait(vim.fn.jobpid(s.job), { timeout_ms = timeout_ms }) == "exec", "the agent did not run exec")
    exec.wait = function()
      vim.fn.writefile({ "waited" }, marker)
      return "exec"
    end
  ]],
    { marker, h.timeout(5000) }
  )
  child.api.nvim_input([[<C-\><C-n>:qa!<CR>]])
  eq(vim.fn.jobwait({ child.job.id }, h.timeout(5000))[1] ~= -1, true)
  eq(vim.fn.filereadable(marker), 0)
end

-- A watch that times out has not seen exec (#167): the agent stays pending, so a stop kills
-- it, and the next time the terminal leaves its last window the wait for exec settles it.
T["watch timeout"] = MiniTest.new_set()

-- Without /proc to look at once, a stop after a timeout waits for exec itself, briefly
-- (stubbed here): exec seen, the agent gets the hangup; still not seen, it is killed.
T["watch timeout"]["keeps the agent pending: a stop waits briefly, then hangs up or kills"] = MiniTest.new_set({
  parametrize = { { "exec", "hup", false }, { "timeout", "", true } },
})

T["watch timeout"]["keeps the agent pending: a stop waits briefly, then hangs up or kills"]["wait says %s"] = function(
  waited,
  trapped,
  killed
)
  local trap = vim.fs.joinpath(h.tmp_dir(), "trapped")
  local script = ('trap "echo hup > %s; exit 0" HUP TERM; echo started; while :; do sleep 0.05; done'):format(trap)
  fake("fake", { "sh", "-c", script }, {}, { log_level = "debug" })
  local r = child.lua(
    [[
    local waited = ...
    local exec = require('duet.terminal.exec')
    exec.watch = function(_, cb) vim.schedule(function() cb("timeout"); _G.reported = true end) end
    exec.check = function() return nil end
    local waits = {}
    exec.wait = function(p, o)
      waits[#waits + 1] = { p, o.timeout_ms }
      return waited
    end
    local s = assert(T.open())
    wait(function() return text(s.id):find("started", 1, true) ~= nil end)
    assert(wait(function() return _G.reported end), "the watch did not report")
    local pending = s.exec_guard:pending()
    local pid = vim.fn.jobpid(s.job)
    s:stop()
    return { pending = pending, pid = pid, waits = waits }
  ]],
    { waited }
  )
  eq(r.pending, true)
  eq(r.waits, { { r.pid, 100 } })
  h.wait(function()
    return vim.uv.kill(r.pid, 0) ~= 0
  end, 5000)
  h.wait(function()
    return (vim.fn.filereadable(trap) == 1) == (trapped ~= "")
  end, 1000)
  eq(vim.fn.filereadable(trap) == 1 and vim.fn.readfile(trap)[1] or "", trapped)
  local log = table.concat(child.lua_get("vim.fn.readfile(require('duet.log').path())"), "\n")
  eq(log:find("not seen to run exec in time", 1, true) ~= nil, true)
  eq(log:find("stopped before its agent ran exec, killed it", 1, true) ~= nil, killed)
end

-- Where the command lines can't be read, nothing will tell: past the deadline the agent
-- counts as exec'd, as before, and gets the hangup without a wait.
T["watch timeout"]["an unknown result counts as exec'd"] = function()
  fake("fake", CAT, {}, { log_level = "debug" })
  local r = child.lua([[
    local exec = require('duet.terminal.exec')
    exec.watch = function(_, cb) vim.schedule(function() cb("unknown"); _G.reported = true end) end
    local s = assert(T.open())
    assert(wait(function() return _G.reported end), "the watch did not report")
    return s.exec_guard:pending()
  ]])
  eq(r, false)
  local log = table.concat(child.lua_get("vim.fn.readfile(require('duet.log').path())"), "\n")
  eq(log:find("not seen to run exec in time", 1, true), nil)
end

T["watch timeout"]["a later hide waits for exec and ends the pending state"] = function()
  fake("fake", CAT)
  local r = child.lua(
    [[
    local timeout_ms = ...
    local exec = require('duet.terminal.exec')
    local real_wait = exec.wait
    exec.watch = function(_, cb) vim.schedule(function() cb("timeout"); _G.reported = true end) end
    exec.check = function() return nil end
    local s = assert(T.open())
    assert(wait(function() return _G.reported end), "the watch did not report")
    local before = s.exec_guard:pending()
    local pid = vim.fn.jobpid(s.job)
    assert(real_wait(pid, { timeout_ms = timeout_ms }) == "exec", "the agent did not run exec")
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return "exec"
    end
    assert(s:hide())
    return { before = before, waited = waited, pid = pid, after = s.exec_guard:pending(), running = running(s.job) }
  ]],
    { h.timeout(5000) }
  )
  eq({ r.before, r.waited, r.after, r.running }, { true, { r.pid }, false, true })
end

return T
