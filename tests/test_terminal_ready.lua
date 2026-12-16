-- Reading a session's screen for readiness, and starting a session hidden, in a child Neovim.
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

local T = MiniTest.new_set({
  hooks = {
    pre_case = start,
    post_once = child.stop,
  },
})

T["ready lines"] = MiniTest.new_set()

-- Start an agent that prints "TOP", 80 more lines and "END", with an adapter whose
-- read_screen looks for "TOP" and records how many lines it got, in _G.got (once per read
-- of the screen). The session's start-up poll reads the screen too, until a read has seen the
-- agent ready (#505): a case counts only its own reads, after ready_start() on a screen that
-- is ready, else in one call with _G.reads(fn), which gives fn's result and the reads made in
-- it.
-- `opts` go to Session.new(); with `rows`, the terminal opens in a split that tall. `script`
-- replaces what the agent prints before "END".
-- The agent prints only once Session.new() has returned: Neovim 0.11 drops the rows that
-- scroll off a terminal while it is still opening (fixed in 0.12, neovim/neovim#37573), so
-- in a short split "TOP" could be lost before the test looks (#97). It waits for a line
-- on stdin, then clears the line's echo from the screen.
local function tall_output(opts, rows, script)
  child.lua(
    [[
    local opts, rows, script = ...
    script = script or "echo TOP; i=1; while [ $i -le 80 ]; do echo line $i; i=$((i+1)); done"
    _G.got = {}
    local function top(lines)
      return vim.tbl_contains(lines, "TOP") and "TOP" or nil
    end
    h.fake_agent({
      name = "tall",
      cmd = { "sh", "-c", "read go; printf '\\033[2J\\033[H'; " .. script .. "; echo END; exec cat" },
      read_screen = function(_, lines)
        table.insert(_G.got, #lines)
        local box = top(lines)
        return { ready = box ~= nil, input = box }
      end,
    })
    require("duet").setup({ agent = "tall" })
    if rows then
      vim.cmd(rows .. "split")
      opts.win = vim.api.nvim_get_current_win()
    end
    _G.s = assert(T.Session.new(require("duet.agents").get("tall"), opts))
    _G.reads = function(fn)
      local from = #_G.got
      local result = fn()
      return { result, vim.list_slice(_G.got, from + 1) }
    end
    vim.fn.chansend(s.job, "\n")
    assert(wait(function() return text(s.id):find("END", 1, true) ~= nil end))
  ]],
    { opts, rows or false, script or false }
  )
end

---Wait until the session's start-up poll has seen the agent ready (it reads no more), then
---empty _G.got, so a case counts its own reads.
local function ready_start()
  child.lua([[
    assert(wait(function() return select(2, s:state()).was_ready end))
    _G.got = {}
  ]])
end

T["ready lines"]["see the whole screen when it is taller than READY_LINES"] = function()
  child.o.lines = 120
  tall_output({})
  ready_start()
  eq(child.lua_get("vim.api.nvim_win_get_height(s:window()) > 82"), true)
  eq(child.lua_get("{ s:is_ready(), s:input() }"), { true, "TOP" })
  eq(child.lua_get("_G.got"), { 82, 82 })
end

T["ready lines"]["are the screen's rows on a small screen, not the scrollback above"] = function()
  tall_output({}, 20)
  eq(child.lua_get("vim.api.nvim_win_get_height(s:window())"), 20)
  -- The 20 rows of the screen, less the blank row under END.
  eq(child.lua_get("reads(function() return { s:is_ready(), s:input() == nil } end)"), { { false, true }, { 19, 19 } })
end

T["ready lines"]["follow the tallest window showing the terminal"] = function()
  child.o.lines = 120
  tall_output({}, 20)
  child.lua("vim.cmd('tabnew'); vim.api.nvim_win_set_buf(0, s.buf)")
  -- Neovim resizes the terminal on a later redraw and refreshes its lines after that, so
  -- wait as a send does: until then the lines can be in the middle of a refresh.
  eq(child.lua_get("wait(function() return s:is_ready() end)"), true)
  eq(child.lua_get("_G.got[#_G.got]"), 82)
end

T["ready lines"]["leave no file descriptor open"] = function()
  child.o.lines = 120
  tall_output({})
  -- The exec watch reads the agent's command line with `ps` on macOS: a `ps` still running
  -- at the first count holds pipe fds that are gone by the second (#275).
  eq(child.lua_get("wait(function() return not s.exec_guard:pending() end)"), true)
  child.lua([[
    _G.open_fds = function()
      h.settle(50) -- a closed handle's fd is released on the next loop iteration
      local n = 0
      for fd = 0, 4095 do
        n = n + (vim.uv.fs_fstat(fd) and 1 or 0)
      end
      return n
    end
  ]])
  eq(child.lua_get("s:is_ready()"), true)
  local before = child.lua_get("open_fds()")
  child.lua("for _ = 1, 1000 do s:is_ready() end")
  eq(child.lua_get("open_fds()"), before)
end

T["ready lines"]["follow the tallest window when the pty can't be read"] = function()
  child.o.lines = 120
  tall_output({}, 20)
  child.lua("vim.uv.fs_open = function() return nil, 'ENOENT: stubbed' end")
  eq(child.lua_get("s:is_ready()"), false)
  eq(child.lua_get("{ s.rows, _G.got[#_G.got] }"), { 20, 19 })
  child.lua("vim.cmd('tabnew'); vim.api.nvim_win_set_buf(0, s.buf)")
  eq(child.lua_get("wait(function() return s:is_ready() end)"), true)
  eq(child.lua_get("{ s.rows == vim.api.nvim_win_get_height(0), _G.got[#_G.got] }"), { true, 82 })
end

T["ready lines"]["keep the last screen height while the terminal is hidden"] = function()
  child.o.lines = 120
  tall_output({})
  ready_start()
  eq(child.lua_get("s:is_ready()"), true)
  child.lua("s:hide()")
  eq(child.lua_get("s:is_visible()"), false)
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 82, 82 })
end

T["ready lines"]["start at the screen's top, not in the scrollback, above blank rows"] = function()
  child.o.lines = 120
  -- 200 lines scroll into the scrollback, then the screen is cleared and TOP drawn at its
  -- top with 60 more lines below it, and blank rows under them.
  tall_output(
    {},
    nil,
    "i=1; while [ $i -le 200 ]; do echo old $i; i=$((i+1)); done; printf '\\033[2J\\033[H';"
      .. " echo TOP; i=1; while [ $i -le 60 ]; do echo line $i; i=$((i+1)); done"
  )
  ready_start()
  eq(child.lua_get("vim.api.nvim_buf_line_count(s.buf) > vim.api.nvim_win_get_height(s:window())"), true)
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 62 })
end

T["ready lines"]["leave out a winbar"] = function()
  child.o.lines = 120
  child.o.winbar = "bar"
  tall_output(
    {},
    nil,
    "i=1; while [ $i -le 200 ]; do echo old $i; i=$((i+1)); done; printf '\\033[2J\\033[H';"
      .. " echo TOP; i=1; while [ $i -le 60 ]; do echo line $i; i=$((i+1)); done"
  )
  ready_start()
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 62 })
end

T["ready lines"]["take the height the terminal had when it was hidden"] = function()
  child.o.lines = 120
  tall_output({})
  ready_start()
  eq(child.lua_get("s:is_ready()"), true)
  -- Shrink the terminal's window to 30 rows and hide it, with no readiness check in between.
  child.lua("local win = s:window(); vim.cmd('new'); vim.api.nvim_win_set_height(win, 30); vim.cmd('redraw')")
  child.lua("s:hide()")
  -- Neovim resizes the terminal on a later event, also while it is hidden; until then the
  -- 30 bottom rows are blank, so wait as a send does.
  eq(child.lua_get("wait(function() s:is_ready(); return _G.got[#_G.got] == 29 end)"), true)
  eq(child.lua_get("s:is_ready()"), false)
  eq(child.lua_get("_G.got[1]"), 82)
end

T["ready lines"]["keep a shrunk terminal's height until Neovim resizes it"] = function()
  child.o.lines = 120
  -- Inline output at the top of a 100-row screen, blank rows below it.
  tall_output({}, 100, "echo TOP")
  eq(child.lua_get("s:is_ready()"), true)
  -- Until Neovim's next refresh the buffer still holds the 100-row screen, its bottom 30
  -- rows blank: the old height still finds TOP.
  eq(child.lua_get("(function() vim.api.nvim_win_set_height(s:window(), 30); return s:is_ready() end)()"), true)
  eq(child.lua_get("{ s.rows, _G.got[#_G.got] }"), { 100, 2 })
  -- Once Neovim has resized it, the new height counts.
  eq(child.lua_get("wait(function() s:is_ready(); return s.rows == 30 end)"), true)
  eq(child.lua_get("{ s:is_ready(), vim.api.nvim_buf_line_count(s.buf) }"), { true, 30 })
end

T["ready lines"]["follow resizes no check saw, with the agent idle"] = function()
  child.o.lines = 120
  tall_output({}, 100, "echo TOP")
  child.lua("vim.api.nvim_win_set_height(s:window(), 30)")
  eq(child.lua_get("wait(function() s:is_ready(); return s.rows == 30 end)"), true)
  -- Grow and shrink with no readiness check until Neovim has resized the terminal each time.
  -- The pty's size, read apart from a check (which would record it as `s.rows`).
  child.lua("_G.pty_rows = function() return select(2, require('duet.terminal.screen').pty_size(s)) end")
  for _, height in ipairs({ 60, 10, 60 }) do
    child.lua("vim.api.nvim_win_set_height(s:window(), ...)", { height })
    eq(child.lua("local n = ...; return wait(function() return pty_rows() == n end)", { height }), true)
  end
  eq(child.lua_get("{ s:is_ready(), s.rows }"), { true, 60 })
end

T["ready lines"]["keep a grown terminal's height until Neovim resizes it"] = function()
  child.o.lines = 120
  -- 100 lines scroll into the scrollback of a 20-row screen; after a key the screen is
  -- cleared, with nothing drawn again.
  tall_output(
    {},
    20,
    "i=1; while [ $i -le 100 ]; do echo line $i; i=$((i+1)); done;"
      .. " echo END; read x; printf '\\033[2J\\033[H'; exec cat"
  )
  child.lua("vim.fn.chansend(s.job, '\\r')")
  eq(child.lua_get("wait(function() s:is_ready(); return _G.got[#_G.got] == 0 end)"), true)
  -- Until Neovim's next refresh the screen is still 20 blank rows: the new height would
  -- reach 40 rows into the scrollback.
  -- In one call: a read of the start-up poll would see the new height once Neovim has resized.
  eq(
    child.lua_get(
      "(function() vim.api.nvim_win_set_height(s:window(), 60); s:is_ready(); return { s.rows, _G.got[#_G.got] } end)()"
    ),
    { 20, 0 }
  )
  eq(child.lua_get("wait(function() s:is_ready(); return s.rows == 60 end)"), true)
end

T["ready lines"]["leave out Neovim's autocmd window"] = function()
  child.o.lines = 120
  tall_output({})
  ready_start()
  eq(child.lua_get("s:is_ready()"), true)
  child.lua("s:hide()")
  eq(child.lua_get("vim.api.nvim_buf_call(s.buf, function() return s:is_ready() end)"), true)
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 82, 82, 82 })
end

T["ready lines"]["take the layout's height for a terminal never shown"] = function()
  child.o.lines = 120
  tall_output({ hidden = true })
  ready_start()
  eq(child.lua_get("s:is_visible()"), false)
  eq(child.lua_get("{ s:is_ready(), s:input() }"), { true, "TOP" })
  eq(child.lua_get("_G.got"), { 82, 82 })
end

T["ready lines"]["are none while the screen is blank, not the scrollback's"] = function()
  child.o.lines = 120
  -- TOP and 130 more lines scroll TOP into the scrollback; after a key the screen is cleared,
  -- with nothing drawn again.
  tall_output(
    {},
    nil,
    "echo TOP; i=1; while [ $i -le 130 ]; do echo line $i; i=$((i+1)); done;"
      .. " echo END; read x; printf '\\033[2J\\033[H'; exec cat"
  )
  eq(
    child.lua_get(
      "(function() local r = reads(function() return s:is_ready() end); return { r[1], r[2][1] > 0 } end)()"
    ),
    { false, true }
  )
  child.lua("vim.fn.chansend(s.job, '\\r')")
  eq(child.lua_get("wait(function() s:is_ready(); return _G.got[#_G.got] == 0 end)"), true)
  eq(child.lua_get("{ s:is_ready(), s:input() == nil, _G.got[#_G.got] }"), { false, true, 0 })
  eq(child.lua_get("table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)):find('TOP', 1, true) ~= nil"), true)
end

T["readiness"] = MiniTest.new_set()

-- Start an agent that prints READY, with an adapter that has `methods` (code returning a
-- table of adapter methods), and wait until it runs. Counts pty reads (vim.uv.new_tty) in
-- _G.ttys.
local function ready_agent(methods)
  child.lua(([[
    h.fake_agent(vim.tbl_extend("error", {
      name = "screen",
      cmd = { "sh", "-c", "echo READY; exec cat" },
    }, (function() %s end)()))
    require("duet").setup({ agent = "screen", log_level = "debug" })
    _G.s = assert(T.Session.new(require("duet.agents").get("screen"), {}))
    assert(wait(function() return text(s.id):find("READY", 1, true) ~= nil end))
    _G.ttys = 0
    local new_tty = vim.uv.new_tty
    vim.uv.new_tty = function(...)
      _G.ttys = _G.ttys + 1
      return new_tty(...)
    end
  ]]):format(methods))
end

---Wait until the session's start-up poll (its first ready read, for the status) has read the
---screen, then set `_G.calls` to `empty` and the tty count to 0, so a case counts its own reads.
---@param empty string Lua: the counter's empty value
local function settle_start(empty)
  child.lua(([[
    assert(wait(function() return select(2, s:state()).was_ready end))
    _G.calls = %s
    _G.ttys = 0
  ]]):format(empty))
end

T["readiness"]["read() takes one snapshot and calls read_screen once"] = function()
  ready_agent([[
    _G.calls = {}
    return {
      read_screen = function(_, lines)
        table.insert(_G.calls, vim.deepcopy(lines))
        return { ready = true, input = "> box", reason = "ignored when ready" }
      end,
    }
  ]])
  settle_start("{}")
  eq(child.lua_get("s:read()"), { ready = true, input = "> box" })
  eq(child.lua_get("{ _G.ttys, #_G.calls, _G.calls[1][1] }"), { 1, 1, "READY" })
  eq(child.lua_get("{ s:is_ready(), s:input(), _G.ttys, #_G.calls }"), { true, "> box", 3, 3 })
end

T["readiness"]["read() reports a bad adapter"] = MiniTest.new_set({
  parametrize = {
    { "read_screen fails", "read_screen = function() error('boom') end", "screen read_screen failed: .*boom$" },
    {
      "read_screen returns no table",
      "read_screen = function() return 'yes' end",
      "screen read_screen returned string, not a table$",
    },
  },
})

T["readiness"]["read() reports a bad adapter"]["%s"] = function(_, method, want)
  ready_agent(("return { %s }"):format(method))
  local got = child.lua_get("{ s:read() }")
  eq({ got[1], got[2]:match("^terminal: " .. want) ~= nil }, { vim.NIL, true })
end

T["readiness"]["read() doesn't read the screen of an adapter without read_screen"] = function()
  ready_agent("return {}")
  -- Once its start-up wait is over (see "start-up wait" below).
  settle_start("0")
  eq(child.lua_get("{ s:read(), s:is_ready(), s:input(), _G.ttys }"), { { ready = true }, true, vim.NIL, 0 })
end

T["readiness"]["when_ready gives the ready read, and with later checks after an interval"] = function()
  ready_agent([[
    _G.calls = 0
    return {
      read_screen = function()
        _G.calls = _G.calls + 1
        return { ready = true, input = "> box" }
      end,
    }
  ]])
  settle_start("0")
  child.lua([[
    _G.result = nil
    s:when_ready(1000, function(err, timed_out, state) _G.result = { err or false, timed_out or false, state } end, { later = true })
    _G.calls_at_return = _G.calls
  ]])
  eq(child.lua_get("wait(function() return _G.result ~= nil end)"), true)
  eq(
    child.lua_get("{ _G.calls_at_return, _G.calls, _G.result }"),
    { 0, 1, { false, false, { ready = true, input = "> box" } } }
  )
end

T["readiness"]["a timeout logs the adapter's last reason"] = function()
  ready_agent([[
    return {
      read_screen = function()
        return { ready = false, reason = "dialog open" }
      end,
    }
  ]])
  child.lua([[
    _G.result = nil
    s:when_ready(100, function(err, timed_out) _G.result = { err, timed_out } end)
  ]])
  eq(child.lua_get("wait(function() return _G.result ~= nil end)"), true)
  eq(child.lua_get("_G.result[2]"), true)
  local log = child.lua_get("table.concat(vim.fn.readfile(require('duet.log').path()), '\\n')")
  eq(
    log:match("DEBUG.-session [^:]+: not ready for input after 100 ms: dialog open %(screen: %d+ rows, 1 lines%)")
      ~= nil,
    true
  )
end

-- #319: the error says why the agent is not ready, when the adapter said; else as before.
T["readiness"]["a timeout's error names the adapter's last reason"] = MiniTest.new_set({
  parametrize = {
    { "dialog open", ": dialog open" },
    { vim.NIL, "" },
    -- A long one is cut in the error (cb gets it whole).
    { ("é"):rep(150), ": " .. ("é"):rep(99) .. "…" },
    -- An adapter's own reason that reads like duet's for a box holding text still asks to
    -- answer the prompt: the hint follows what the wait saw, not the reason's words.
    { 'its input box holds text: "x"', ': its input box holds text: "x"' },
  },
})

T["readiness"]["a timeout's error names the adapter's last reason"]["%s"] = function(reason, want)
  ready_agent(([[
    return {
      read_screen = function()
        return { ready = false, reason = %s }
      end,
    }
  ]]):format(reason ~= vim.NIL and vim.inspect(reason) or "nil"))
  child.lua([[
    _G.result = nil
    s:when_ready(100, function(err, timed_out, _, reason)
      _G.result = { err = err, timed_out = timed_out, reason = reason or vim.NIL }
    end)
  ]])
  eq(child.lua_get("wait(function() return _G.result ~= nil end)"), true)
  eq(child.lua_get("_G.result"), {
    err = "terminal: screen is not ready for input after 100 ms"
      .. want
      .. " (answer its prompt in the terminal, then try again)",
    timed_out = true,
    reason = reason,
  })
end

T["readiness"]["stopping with a pending when_ready closes its timer and says why"] = MiniTest.new_set({
  parametrize = { { "stop" }, { "restart" } },
})

T["readiness"]["stopping with a pending when_ready closes its timer and says why"]["%s"] = function(how)
  ready_agent([[
    return {
      read_screen = function()
        return { ready = false, reason = "dialog open" }
      end,
    }
  ]])
  local counts = child.lua(([[
    -- The libuv timers among `timers` that are open (not closing).
    local function open_timers(timers)
      local n = 0
      vim.uv.walk(function(handle)
        if handle:get_type() == "timer" and not handle:is_closing() and timers[handle] then
          n = n + 1
        end
      end)
      return n
    end
    -- The timers when_ready starts.
    local started = {}
    local new_timer = vim.uv.new_timer
    vim.uv.new_timer = function()
      local timer = new_timer()
      started[timer] = true
      return timer
    end
    _G.result = nil
    _G.poll = s:when_ready(60000, function(err, timed_out) _G.result = { err or false, timed_out or false } end)
    vim.uv.new_timer = new_timer
    local waiting = open_timers(started)
    local pending = _G.poll:pending()
    if %q == "stop" then
      assert(s:stop())
    else
      assert(s:restart())
    end
    return { waiting, vim.tbl_count(started), open_timers(started), pending, _G.poll:pending(), _G.result == nil }
  ]]):format(how))
  -- Stopped, the poll waits for its callback, which comes on the next turn.
  eq(counts, { 1, 1, 0, true, true, true })
  eq(child.lua_get("wait(function() return _G.result ~= nil end)"), true)
  eq(child.lua_get("_G.result"), { "terminal: screen was stopped", false })
end

T["readiness"]["a poll cancelled after a stop never calls back"] = function()
  ready_agent([[
    return { read_screen = function() return { ready = false } end }
  ]])
  child.lua([[
    _G.result = nil
    local poll = s:when_ready(60000, function(err) _G.result = err or false end)
    assert(s:stop())
    _G.cancelled = poll:cancel()
  ]])
  child.lua("h.settle(100)")
  eq(child.lua_get("{ _G.cancelled, _G.result == nil }"), { true, true })
end

T["readiness"]["a poll started after a stop ends with why"] = function()
  ready_agent([[
    return { read_screen = function() return { ready = false } end }
  ]])
  child.lua([[
    assert(s:stop())
    _G.result = nil
    s:poll(60000, function() return false end, function(err, timed_out) _G.result = { err or false, timed_out or false } end)
  ]])
  eq(child.lua_get("wait(function() return _G.result ~= nil end)"), true)
  eq(child.lua_get("_G.result"), { "terminal: screen was stopped", false })
end

-- An adapter without read_screen: until the agent is first seen ready, it is starting up
-- until its terminal has drawn some output and then shown nothing new for 300 ms, at most
-- send.ready_timeout_ms (#631).
T["start-up wait"] = MiniTest.new_set()

local QUIET_MS = 300

-- Start `cat` (it prints nothing until it is written to; the pty echoes what is written) with
-- an adapter without read_screen and `send` options, the log at debug level. `_G.write(text)`
-- writes to it and waits until the terminal shows `text`; `_G.state()` reads the screen and
-- gives the read, the lifecycle and the status.
local function blind_agent(send)
  child.lua(
    [[
    local send = ...
    h.fake_agent({ name = "blind", cmd = { "sh", "-c", "exec cat" } })
    require("duet").setup({ agent = "blind", log_level = "debug", send = send })
    _G.started = vim.uv.now()
    _G.s = assert(T.Session.new(require("duet.agents").get("blind"), {}))
    _G.write = function(line)
      assert(s:write(line .. "\n"))
      assert(wait(function() return text(s.id):find(line, 1, true) ~= nil end))
    end
    _G.state = function()
      return { s:read(), s:state(), require("duet.status").get(s) }
    end
  ]],
    { send or vim.empty_dict() }
  )
end

local STARTING = { { ready = false, reason = "starting up" }, "starting", "starting" }
local RUNNING = { { ready = true }, "running", "running" }

---The child's duet.log.
---@return string
local function log()
  return child.lua_get("table.concat(vim.fn.readfile(require('duet.log').path()), '\\n')")
end

T["start-up wait"]["is not ready before the agent draws anything"] = function()
  blind_agent()
  eq(child.lua_get("_G.state()"), STARTING)
  child.lua("h.settle(" .. QUIET_MS * 2 .. ")")
  eq(child.lua_get("_G.state()"), STARTING)
end

T["start-up wait"]["is ready once the output has been quiet for a while, then the status runs"] = function()
  blind_agent()
  child.lua("_G.write('one')")
  eq(child.lua_get("_G.state()"), STARTING)
  -- New output starts the quiet time again: it comes well within the quiet time, with room for
  -- a slow runner.
  child.lua("h.settle(" .. QUIET_MS / 6 .. "); _G.written_at = vim.uv.now(); _G.write('two')")
  eq(child.lua_get("_G.state()"), STARTING)
  eq(
    child.lua(
      "return wait(function() return select(2, s:state()).was_ready end) and vim.uv.now() - _G.written_at >= ...",
      { QUIET_MS }
    ),
    true
  )
  -- The status hears it on a later turn.
  eq(child.lua_get("wait(function() return require('duet.status').get(s) == 'running' end)"), true)
  eq(child.lua_get("_G.state()"), RUNNING)
  eq(log():find("taking the agent as ready", 1, true), nil)
end

T["start-up wait"]["a redraw of the same text, in other colours, is not new output"] = function()
  child.lua([[
    -- Draws READY, then every 50 ms the same text in reverse video or not.
    h.fake_agent({
      name = "blink",
      script = "printf READY; while :; do printf '\\033[H\\033[7mREADY'; sleep 0.05; printf '\\033[H\\033[0mREADY'; sleep 0.05; done",
    })
    require("duet").setup({ agent = "blink", log_level = "debug" })
    _G.s = assert(T.Session.new(require("duet.agents").get("blink"), {}))
    _G.tick = vim.api.nvim_buf_get_changedtick(s.buf)
  ]])
  -- The redraws move the changedtick (what the wait must see past).
  eq(child.lua_get("wait(function() return vim.api.nvim_buf_get_changedtick(s.buf) > _G.tick + 4 end)"), true)
  -- Ready after the quiet time, long before the cap (send.ready_timeout_ms, 10 s).
  eq(child.lua_get("wait(function() return select(2, s:state()).was_ready end)"), true)
  eq(log():find("taking the agent as ready", 1, true), nil)
end

T["start-up wait"]["a screen drawn before jobstart() returns, then unchanged, is ready after the quiet time"] = function()
  child.lua([[
    -- Draws READY once, then nothing.
    h.fake_agent({ name = "early", script = "printf READY; exec cat" })
    require("duet").setup({ agent = "early", log_level = "debug" })
    -- jobstart() returns only once the terminal shows READY, as Neovim's can on a busy machine.
    local jobstart = vim.fn.jobstart
    vim.fn.jobstart = function(...)
      local job = jobstart(...)
      local buf = vim.api.nvim_get_current_buf()
      assert(
        wait(function() return h.terminal_text(buf):find("READY", 1, true) ~= nil end),
        "READY not drawn before jobstart() returned"
      )
      -- The quiet time counts from here, not from before the wait above.
      _G.drawn_at = vim.uv.now()
      return job
    end
    -- A failed start (the stub's assert included) is an error the session returns.
    local ok, s, err = pcall(T.Session.new, require("duet.agents").get("early"), {})
    vim.fn.jobstart = jobstart
    _G.s = assert(ok and s, ok and err or s)
  ]])
  -- Ready after the quiet time, long before the cap (send.ready_timeout_ms, 10 s).
  eq(
    child.lua(
      "return wait(function() return select(2, s:state()).was_ready end) and vim.uv.now() - _G.drawn_at >= ...",
      { QUIET_MS }
    ),
    true
  )
  eq(log():find("taking the agent as ready", 1, true), nil)
end

T["start-up wait"]["no log line with send.ready_timeout_ms = 0"] = function()
  blind_agent({ ready_timeout_ms = 0 })
  eq(child.lua_get("_G.state()[1]"), { ready = true })
  eq(log():find("taking the agent as ready", 1, true), nil)
end

T["start-up wait"]["once seen ready, it is ready right after new output"] = function()
  blind_agent()
  child.lua("_G.write('one')")
  eq(child.lua_get("wait(function() return select(2, s:state()).was_ready end)"), true)
  child.lua("_G.write('two')")
  eq(child.lua_get("_G.state()"), RUNNING)
end

T["start-up wait"]["ends at send.ready_timeout_ms, logged once"] = MiniTest.new_set({
  parametrize = { { "no output", false }, { "output never quiet for 300 ms", true } },
})

T["start-up wait"]["ends at send.ready_timeout_ms, logged once"]["%s"] = function(logged, busy)
  local cap_ms = 800
  blind_agent({ ready_timeout_ms = cap_ms })
  -- A busy agent writes every 50 ms: never quiet for long.
  child.lua(
    [[
    local busy = ...
    if busy then
      _G.ticker = vim.uv.new_timer()
      _G.ticker:start(0, 50, vim.schedule_wrap(function() s:write("x") end))
    end
  ]],
    { busy }
  )
  eq(child.lua_get("_G.state()"), STARTING)
  eq(child.lua_get("wait(function() return select(2, s:state()).was_ready end)"), true)
  eq(child.lua("return vim.uv.now() - _G.started >= ...", { cap_ms }), true)
  eq(child.lua_get("wait(function() return require('duet.status').get(s) == 'running' end)"), true)
  eq(child.lua_get("_G.state()"), RUNNING)
  child.lua("if _G.ticker then _G.ticker:stop() end")
  local line = ("%s after %d ms (send.ready_timeout_ms): taking the agent as ready"):format(logged, cap_ms)
  local _, count = log():gsub(vim.pesc(line), "")
  eq(count, 1)
end

T["hidden start"] = MiniTest.new_set()

-- An agent that prints its terminal's size as "SIZE <rows> <cols>", then waits.
local STTY = { "sh", "-c", "echo SIZE $(stty size); exec cat" }

-- The size the hidden session's agent saw, as { rows, cols }.
local function hidden_size()
  return child.lua([[
    local s = assert(T.Session.new(require("duet.agents").get("fake"), { hidden = true }))
    _G.s = s
    assert(wait(function() return text(s.id):find("SIZE %d+ %d+") ~= nil end))
    local rows, cols = text(s.id):match("SIZE (%d+) (%d+)")
    return { tonumber(rows), tonumber(cols) }
  ]])
end

T["hidden start"]["sizes the terminal like the layout's window"] = MiniTest.new_set({
  parametrize = { { "right" }, { "left" }, { "bottom" }, { "float" } },
})

T["hidden start"]["sizes the terminal like the layout's window"]["%s"] = function(layout)
  fake("fake", STTY, {}, { terminal = { layout = layout } })
  local size = hidden_size()
  local cfg = child.lua([[
    local c = require("duet.config").get().terminal
    local lines = vim.o.lines - vim.o.cmdheight - 1
    return { require("duet.terminal.size").layout_size(c.layout, c, { columns = vim.o.columns, lines = lines }) }
  ]])
  eq(size, { cfg[2], cfg[1] })
  eq(size[1] > 5, true)
end

T["hidden start"]["matches the window it is shown in, with a winbar"] = MiniTest.new_set({
  parametrize = { { "right" }, { "bottom" }, { "float" } },
})

T["hidden start"]["matches the window it is shown in, with a winbar"]["%s"] = function(layout)
  child.o.winbar = "bar"
  fake("fake", STTY, {}, { terminal = { layout = layout } })
  local rows = hidden_size()[1]
  child.lua("s:show()")
  local win = child.lua_get("vim.fn.getwininfo(s:window())[1]")
  eq(rows, win.height)
end

-- A winbar local to the current window (a review's diff window) is not copied to the split the
-- terminal opens (nvim_open_win()), so it does not count.
T["hidden start"]["matches the window it is shown in, with a winbar of the current window only"] = MiniTest.new_set({
  parametrize = { { "right" }, { "bottom" } },
})

T["hidden start"]["matches the window it is shown in, with a winbar of the current window only"]["%s"] = function(
  layout
)
  child.lua("vim.api.nvim_set_option_value('winbar', 'bar', { scope = 'local', win = 0 })")
  fake("fake", STTY, {}, { terminal = { layout = layout } })
  local rows = hidden_size()[1]
  child.lua("s:show()")
  local win = child.lua_get("vim.fn.getwininfo(s:window())[1]")
  eq(child.lua_get("vim.wo[s:window()].winbar"), "")
  eq(rows, win.height)
end

T["hidden start"]["leaves no window behind once the agent runs, and fires no window autocmds"] = function()
  fake("fake", STTY)
  child.lua([[
    _G.events = {}
    vim.api.nvim_create_autocmd(
      { "WinNew", "WinEnter", "WinLeave", "WinClosed", "BufEnter", "BufLeave", "BufWinEnter", "BufWinLeave", "BufHidden" },
      { callback = function(a) table.insert(_G.events, a.event) end }
    )
    _G.wins = #vim.api.nvim_list_wins()
  ]])
  hidden_size()
  -- The hidden float the start kept closes once the exec watch has seen the agent run.
  eq(child.lua_get("wait(function() return #vim.fn.win_findbuf(s.buf) == 0 end)"), true)
  eq(child.lua_get("_G.events"), {})
  eq(child.lua_get("#vim.api.nvim_list_wins() == _G.wins"), true)
  eq(child.lua_get("vim.fn.win_findbuf(s.buf)"), {})
  eq(child.lua_get("s:is_visible()"), false)
  eq(child.lua_get("running(s.job)"), true)
end

-- The float a hidden start keeps until exec (#166) is never the terminal's window: the
-- terminal is not shown, and showing it closes the float.
T["hidden start"]["keeps a hidden float until exec that never counts as shown"] = function()
  fake("fake", CAT)
  local r = child.lua([[
    require("duet.terminal.exec").watch = function() end
    local s = assert(T.Session.new(require("duet.agents").get("fake"), { hidden = true }))
    _G.s = s
    local float = vim.fn.win_findbuf(s.buf)
    local before = {
      wins = #float,
      hide = #float == 1 and vim.api.nvim_win_get_config(float[1]).hide,
      visible = s:is_visible(),
      window = s:window(),
      focus = vim.api.nvim_get_current_win() ~= float[1],
    }
    assert(s:show())
    return { before = before, after = vim.fn.win_findbuf(s.buf), win = s:window() }
  ]])
  eq(r.before, { wins = 1, hide = true, visible = false, focus = true })
  eq(r.after, { r.win })
  eq(child.lua_get("running(s.job)"), true)
end

-- Set up a hidden start whose exec watch the test reports (`_G.report`), with window closes
-- refused while `_G.refuse` is set, as from the command-line window (E11).
local function refused_float()
  fake("fake", CAT)
  child.lua([[
    local exec = require("duet.terminal.exec")
    exec.watch = function(_, cb) _G.report = cb end
    _G.s = assert(T.Session.new(require("duet.agents").get("fake"), { hidden = true }))
    _G.float = vim.fn.win_findbuf(s.buf)[1]
    local cmd = vim.cmd
    _G.refuse = true
    vim.cmd = function(c)
      if _G.refuse and type(c) == "string" and c:find("nvim_win_close", 1, true) then
        error("E11: not allowed here")
      end
      return cmd(c)
    end
  ]])
end

T["hidden start"]["a float that can't be closed yet never counts as shown, and closes later"] = function()
  refused_float()
  child.lua("report('exec')")
  -- Refused on later turns too, until it can be closed.
  eq(child.lua_get("wait(function() return false end, 300)"), false)
  eq(
    child.lua_get("{ vim.api.nvim_win_is_valid(float), s:is_visible(), s.exec_guard:float() == float }"),
    { true, false, true }
  )
  child.lua("_G.refuse = false")
  eq(child.lua_get("wait(function() return #vim.fn.win_findbuf(s.buf) == 0 end)"), true)
  eq(child.lua_get("s.exec_guard:float()"), vim.NIL)
end

-- A show whose close of the float is refused, then a hide before exec: the float is the
-- terminal's only window again, so it stays until the watch reports, and a wipe still waits.
T["hidden start"]["a float left as the only window before exec stays until the watch reports"] = function()
  refused_float()
  child.lua("assert(s:show()); assert(s:hide())")
  child.lua("_G.refuse = false")
  eq(child.lua_get("wait(function() return false end, 300)"), false)
  eq(child.lua_get("{ vim.api.nvim_win_is_valid(float), s:is_visible() }"), { true, false })
  child.lua("report('exec')")
  eq(child.lua_get("#vim.fn.win_findbuf(s.buf)"), 0)
  eq(child.lua_get("{ s.exec_guard:float(), running(s.job) }"), { vim.NIL, true })
end

-- A timeout keeps the agent pending (#167), but no later report comes: the float still
-- closes, once it can be.
T["hidden start"]["a watch timeout still closes the float, later if it must"] = function()
  refused_float()
  child.lua("report('timeout')")
  eq(child.lua_get("{ vim.api.nvim_win_is_valid(float), s.exec_guard:pending() }"), { true, true })
  child.lua("_G.refuse = false")
  eq(child.lua_get("wait(function() return #vim.fn.win_findbuf(s.buf) == 0 end)"), true)
  eq(child.lua_get("{ s.exec_guard:float(), s.exec_guard:pending(), running(s.job) }"), { vim.NIL, true, true })
end

T["hidden start"]["drops the float when the session is stopped"] = function()
  fake("fake", CAT)
  local r = child.lua([[
    require("duet.terminal.exec").watch = function() end
    local wins = #vim.api.nvim_list_wins()
    local s = assert(T.Session.new(require("duet.agents").get("fake"), { hidden = true }))
    local kept = #vim.fn.win_findbuf(s.buf)
    s:stop()
    return { kept = kept, left = #vim.api.nvim_list_wins() - wins }
  ]])
  eq(r, { kept = 1, left = 0 })
end

T["hidden start"]["keeps the job with 'nohidden'"] = function()
  child.o.hidden = false
  fake("fake", STTY)
  local size = hidden_size()
  eq(size[1] > 5, true)
  eq(
    child.lua_get("{ vim.api.nvim_buf_is_loaded(s.buf), running(s.job), vim.bo[s.buf].bufhidden }"),
    { true, true, "hide" }
  )
end

T["hidden start"]["reports a missing binary and cleans up"] = function()
  fake("fake", { "duet-no-such-binary" }, { "mcp.json" })
  local wins = child.lua_get("#vim.api.nvim_list_wins()")
  local result = child.lua("return { T.Session.new(require('duet.agents').get('fake'), { hidden = true }) }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("^terminal: cannot start fake") ~= nil, true)
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("#vim.api.nvim_list_wins()"), wins)
end

T["hidden start"]["falls back to the autocmd window when no float can be opened"] = function()
  child.o.lines = 120
  child.lua([[
    local open = vim.api.nvim_open_win
    vim.api.nvim_open_win = function(buf, enter, cfg)
      if cfg.hide then
        error("no float")
      end
      return open(buf, enter, cfg)
    end
  ]])
  tall_output({ hidden = true })
  eq(child.lua_get("{ running(s.job), s:is_visible() }"), { true, false })
  -- The autocmd window's 5-row screen (its pty's), less the blank row under END. No window gave
  -- the height (the start-up poll's reads record the pty's too).
  eq(child.lua_get("reads(function() return { s:is_ready(), s.rows } end)"), { { false, 5 }, { 4 } })
end

T["hidden start"]["restart of a hidden session keeps the size"] = function()
  fake("fake", STTY)
  hidden_size()
  child.lua("_G.s = assert(s:restart())")
  child.lua([[assert(wait(function() return text(s.id):find("SIZE %d+ %d+") ~= nil end))]])
  local rows = child.lua_get([[tonumber(text(s.id):match("SIZE (%d+)"))]])
  eq(rows, child.lua_get("vim.o.lines - vim.o.cmdheight - 1"))
  eq(child.lua_get("s:is_visible()"), false)
end

return T
