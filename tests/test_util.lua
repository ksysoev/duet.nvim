local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

T["mkdir_private()"] = MiniTest.new_set()

local function mode_of(path)
  return string.format("%o", vim.uv.fs_stat(path).mode % 512)
end

T["mkdir_private()"]["creates nested directories with mode 0700"] = function()
  local base = h.tmp_dir()
  local dir = base .. "/a/b/c"
  eq({ require("duet.util").mkdir_private(dir) }, { true })
  eq({ mode_of(base .. "/a"), mode_of(base .. "/a/b"), mode_of(dir) }, { "700", "700", "700" })
end

T["mkdir_private()"]["succeeds when the directory exists"] = function()
  local dir = h.tmp_dir()
  vim.uv.fs_chmod(dir, tonumber("755", 8))
  eq({ require("duet.util").mkdir_private(dir) }, { true })
  -- Left as it was.
  eq(mode_of(dir), "755")
end

T["mkdir_private()"]["fails with the reason and the path"] = function()
  local base = h.tmp_dir()
  vim.fn.writefile({}, base .. "/file")
  local locked = base .. "/locked"
  vim.fn.mkdir(locked)
  vim.uv.fs_chmod(locked, tonumber("500", 8))
  local cases = {
    { name = "a file in the way", dir = base .. "/file", err = "mkdir: ENOTDIR: not a directory: " .. base .. "/file" },
    {
      name = "a file in the way of a parent",
      dir = base .. "/file/sub",
      err = "mkdir: ENOTDIR: not a directory: " .. base .. "/file",
    },
    {
      name = "no permission",
      dir = locked .. "/sub/dir",
      err = "mkdir: EACCES: permission denied: " .. locked .. "/sub",
    },
  }
  local got = {}
  for _, case in ipairs(cases) do
    local ok, err = require("duet.util").mkdir_private(case.dir)
    got[#got + 1] = { case.name, ok, err }
  end
  -- Before the checks, so the temp dir can be removed either way.
  vim.uv.fs_chmod(locked, tonumber("700", 8))
  for i, case in ipairs(cases) do
    eq(got[i], { case.name, nil, case.err })
  end
end

T["git_root()"] = MiniTest.new_set()

T["git_root()"]["finds the repository root"] = function()
  local root = h.tmp_git_repo({ ["a/b/file.lua"] = "x" })
  local util = require("duet.util")
  local cases = {
    { name = "from the root", path = root },
    { name = "from a nested directory", path = root .. "/a/b" },
    { name = "from a file path", path = root .. "/a/b/file.lua" },
  }
  for _, case in ipairs(cases) do
    eq({ case.name, util.git_root(case.path) }, { case.name, root })
  end
end

T["git_root()"]["keeps $NAME in the path while NAME is set (#189)"] = function()
  local root = h.tmp_dir() .. "/$HOME/proj"
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/a", "p")
  eq(require("duet.util").git_root(root .. "/a"), root)
end

T["git_root()"]["returns nil outside a repository"] = function()
  local dir = h.tmp_dir()
  eq(require("duet.util").git_root(dir), nil)
end

T["git_root()"]["handles a worktree whose .git is a file"] = function()
  local root = h.tmp_git_repo({ ["f.txt"] = "x" })
  h.commit(root, "init")
  local worktree = h.tmp_dir() .. "/wt"
  h.git(root, "worktree", "add", "-q", worktree)
  eq(vim.uv.fs_stat(worktree .. "/.git").type, "file")
  eq(require("duet.util").git_root(worktree .. "/f.txt"), worktree)
end

T["relpath()"] = MiniTest.new_set({
  parametrize = {
    { "inside", "/a/b/c.lua", "/a/b", "c.lua", true },
    { "nested", "/a/b/c/d.lua", "/a/b", "c/d.lua", true },
    { "root with a trailing slash", "/a/b/c.lua", "/a/b/", "c.lua", true },
    { "path with .. segments", "/a/b/x/../c.lua", "/a/b", "c.lua", true },
    { "path equal to root", "/a/b", "/a/b", ".", true },
    { "outside", "/x/y.lua", "/a/b", "/x/y.lua", false },
    { "sibling with a shared prefix", "/a/bc/d.lua", "/a/b", "/a/bc/d.lua", false },
    { "root is /", "/x/y.lua", "/", "x/y.lua", true },
    { "$NAME is kept while NAME is set (#189)", "/a/$HOME/c.lua", "/a", "$HOME/c.lua", true },
    { "$NAME outside is kept (#189)", "/x/$HOME.lua", "/a", "/x/$HOME.lua", false },
  },
})

T["relpath()"]["%s"] = function(_, path, root, expected, inside)
  local rel, is_inside = require("duet.util").relpath(path, root)
  eq(rel, expected)
  eq(is_inside, inside)
end

T["path_of_name()"] = MiniTest.new_set({
  parametrize = {
    { "an absolute path", "/a/b.lua", "/a/b.lua" },
    { "a path to normalize", "/a//c/../b.lua", "/a/b.lua" },
    { "an empty name", "", false },
    { "a duet:// name", "duet://fake/1", false },
    { "another scheme", "oil:///a/b", false },
    { "a file:// URI", "file:///a/b.lua", false },
    { "a scheme with + . -", "git+ssh.x-y://host/a", false },
  },
})

T["path_of_name()"]["%s"] = function(_, name, want)
  eq(require("duet.util").path_of_name(name), want or nil)
end

T["path_of_name()"]["makes a relative name absolute"] = function()
  eq(require("duet.util").path_of_name("x/b.lua"), vim.fs.normalize(vim.fn.getcwd() .. "/x/b.lua"))
end

T["file_path()"] = MiniTest.new_set()

T["file_path()"]["gives the path only for a buffer of a real file"] = function()
  local dir = h.tmp_dir()
  local file = dir .. "/a.lua"
  vim.fn.writefile({ "x" }, file)
  -- Each case makes a buffer and returns it with the expected path (false: nil).
  local cases = {
    {
      name = "normal file",
      make = function()
        vim.cmd.edit(vim.fn.fnameescape(file))
        return vim.api.nvim_get_current_buf(), file
      end,
    },
    {
      name = "unnamed buffer",
      make = function()
        return vim.api.nvim_create_buf(true, false), false
      end,
    },
    {
      name = "duet:// buffer",
      make = function()
        local buf = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(buf, "duet://fake/1")
        return buf, false
      end,
    },
    {
      name = "another scheme",
      make = function()
        local buf = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(buf, "oil://" .. dir .. "/")
        return buf, false
      end,
    },
    {
      name = "terminal",
      make = function()
        -- A plain `sh`, not :terminal, which would start the user's $SHELL.
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_call(buf, function()
          vim.fn.jobstart({ "sh", "-c", "sleep 30" }, { term = true })
        end)
        return buf, false
      end,
    },
    {
      -- No file system check: a directory's buffer gives its path, as before.
      name = "directory",
      make = function()
        local buf = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_name(buf, dir)
        return buf, vim.fs.normalize(dir)
      end,
    },
    {
      name = "help",
      make = function()
        vim.cmd("help help")
        return vim.api.nvim_get_current_buf(), false
      end,
    },
    {
      name = "quickfix",
      make = function()
        vim.fn.setqflist({ { filename = file, lnum = 1, text = "x" } })
        vim.cmd("copen")
        return vim.api.nvim_get_current_buf(), false
      end,
    },
    {
      name = "named buffer with a special buftype",
      make = function()
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_name(buf, file .. ".scratch")
        return buf, false
      end,
    },
  }
  local util = require("duet.util")
  local before = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    before[b] = true
  end
  local win = vim.api.nvim_get_current_win()
  local function clean_up()
    vim.fn.setqflist({})
    vim.cmd("silent! cclose | silent! helpclose")
    vim.api.nvim_set_current_win(win)
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if not before[b] then
        vim.api.nvim_buf_delete(b, { force = true }) -- also stops a terminal's job
      end
    end
  end
  for _, case in ipairs(cases) do
    local ok, err = pcall(function()
      local buf, want = case.make()
      eq({ case.name, util.file_path(buf) }, { case.name, want or nil })
    end)
    clean_up()
    if not ok then
      error(err, 0)
    end
  end
  local wiped = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_delete(wiped, { force = true })
  eq(util.file_path(wiped), nil)
end

T["is_float()"] = MiniTest.new_set()

T["is_float()"]["tells a floating window from a split"] = function()
  local util = require("duet.util")
  local buf = vim.api.nvim_create_buf(false, true)
  local float = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 1, width = 5, height = 2 })
  eq({ util.is_float(0), util.is_float(float) }, { false, true })
  vim.api.nvim_win_close(float, true)
end

-- Errors as pcall() gives them in Neovim 0.12 (probed), tracebacks shortened.
local TRACE =
  "\nstack traceback:\n\t[C]: in function 'error'\n\t/p/x.lua:7: in function </p/x.lua:6>\n\t[C]: in function 'pcall'"

T["error_message()"] = MiniTest.new_set({
  parametrize = {
    {
      "a Lua callback of an autocommand, with a traceback",
      'BufReadPre Autocommands for "*.lua": Vim(append):Lua callback: /p/x.lua:7: boom' .. TRACE,
      "/p/x.lua:7: boom",
    },
    {
      "a Lua callback nested in a Lua chunk",
      'E5113: Lua chunk: nvim_exec2()[1]..WinLeave Autocommands for "*": Vim(append):Lua callback: /p/x.lua:3: no'
        .. TRACE,
      "/p/x.lua:3: no",
    },
    {
      "a Vim error of a Lua chunk",
      "E5108: Error executing lua: /p/x.lua:1: bad" .. TRACE,
      "E5108: Error executing lua: /p/x.lua:1: bad",
    },
    {
      "a Vim error in a Lua callback",
      'BufEnter Autocommands for "*": Vim(append):Lua callback: /p/x.lua:2: Vim:E492: Not an editor command: x'
        .. TRACE,
      "E492: Not an editor command: x",
    },
    {
      "a Vim throw in an autocommand",
      'BufReadPre Autocommands for "*.lua": oops',
      'BufReadPre Autocommands for "*.lua": oops',
    },
    {
      "a Vim error",
      "Vim:E11: Invalid in command-line window; <CR> executes, CTRL-C quits",
      "E11: Invalid in command-line window; <CR> executes, CTRL-C quits",
    },
    {
      "a Vim error of nvim_win_call(), with a traceback",
      'Lua: [string "vim/_core/editor"]:353: nvim_exec2(), line 1: Vim:E11: Invalid in command-line window' .. TRACE,
      "E11: Invalid in command-line window",
    },
    { "a Vim error with its command", "Vim(edit):E37: No write since last change", "E37: No write since last change" },
    { "a Lua error of nvim_win_call()", "Lua: /p/x.lua:26: lua err" .. TRACE, "/p/x.lua:26: lua err" },
    {
      "nested autocommands: the last callback's message",
      'WinLeave Autocommands for "*": Vim(append):Lua callback: /p/a.lua:2: BufReadPre Autocommands for "*": '
        .. "Vim(append):Lua callback: /p/x.lua:3: no"
        .. TRACE,
      "/p/x.lua:3: no",
    },
    {
      "an E<n>: in a plugin's message is not Vim's",
      'BufReadPre Autocommands for "*": Vim(append):Lua callback: /p/x.lua:7: config: E42: bad' .. TRACE,
      "/p/x.lua:7: config: E42: bad",
    },
    {
      "duet's context before a Vim error it already shortened",
      "terminal: cannot hide fake: E11: Invalid in command-line window",
      "terminal: cannot hide fake: E11: Invalid in command-line window",
    },
    { "a plain message", "Invalid window id: 99999", "Invalid window id: 99999" },
    { "a table with a message", { message = "E5555: from a table\nmore" }, "E5555: from a table" },
    { "not a string", 42, "42" },
    {
      "a Lua callback in Neovim 0.11's wording",
      'BufReadPre Autocommands for "*": Vim(append):Error executing lua callback: /p/x.lua:7: boom' .. TRACE,
      "/p/x.lua:7: boom",
    },
    { "an empty message", "", "unknown error" },
    { "only blanks", "  \n\t", "unknown error" },
  },
})

T["error_message()"]["%s"] = function(_, err, want)
  eq(require("duet.util").error_message(err), want)
end

T["shorten()"] = MiniTest.new_set({
  parametrize = {
    { "short enough", "abc", 3, "abc" },
    { "cut, with …", "abcdef", 4, "abc…" },
    { "characters, not bytes", "äöüßé", 3, "äö…" },
    { "empty", "", 1, "" },
  },
})

T["shorten()"]["%s"] = function(_, text, max, want)
  eq(require("duet.util").shorten(text, max), want)
end

T["error_line()"] = MiniTest.new_set({
  parametrize = {
    {
      "a shortened error is logged in full",
      "Vim:E11: no" .. TRACE,
      "show: x: E11: no",
      { "show: x: Vim:E11: no" .. TRACE },
    },
    { "a one-line error is not logged", "Invalid window id: 9", "show: x: Invalid window id: 9", {} },
  },
})

T["error_line()"]["%s"] = function(_, err, want, want_logged)
  local logged = {}
  package.loaded["duet.log"] = {
    warn = function(fmt, ...)
      logged[#logged + 1] = fmt:format(...)
    end,
  }
  eq(require("duet.util").error_line("show: x", err), want)
  eq(logged, want_logged)
end

T["notify()"] = MiniTest.new_set()

T["notify()"]["prefixes the message and defaults to INFO"] = function()
  local capture = h.capture_notify()
  require("duet.util").notify("hello")
  require("duet.util").notify("bad", vim.log.levels.ERROR)
  capture.restore()
  eq(capture.messages, {
    { msg = "[duet] hello", level = vim.log.levels.INFO },
    { msg = "[duet] bad", level = vim.log.levels.ERROR },
  })
end

T["notify()"]["works from a fast event"] = function()
  local capture = h.capture_notify()
  local util = require("duet.util")
  local timer = assert(vim.uv.new_timer())
  timer:start(0, 0, function()
    util.notify("from timer")
  end)
  vim.wait(h.timeout(1000), function()
    return #capture.messages > 0
  end)
  timer:close()
  capture.restore()
  eq(capture.messages, { { msg = "[duet] from timer", level = vim.log.levels.INFO } })
end

T["poll()"] = MiniTest.new_set()

-- Start a poll whose check answers from `answers` in turn (the last one repeats), and
-- record its checks and calls of cb.
local function start_poll(timeout_ms, answers, opts)
  local rec = { checks = 0, calls = {} }
  rec.poll = require("duet.util").poll(timeout_ms, function()
    rec.checks = rec.checks + 1
    local answer = answers[math.min(rec.checks, #answers)]
    if answer == "throw" then
      error("boom")
    end
    return answer[1], answer[2]
  end, function(err, timed_out)
    rec.calls[#rec.calls + 1] = { err = err, timed_out = timed_out }
  end, vim.tbl_extend("force", { interval_ms = 10 }, opts or {}))
  return rec
end

-- The number of libuv timers that are open (not closing).
local function open_timers()
  local n = 0
  vim.uv.walk(function(handle)
    if handle:get_type() == "timer" and not handle:is_closing() then
      n = n + 1
    end
  end)
  return n
end

local function wait_called(rec)
  h.wait(function()
    return #rec.calls > 0
  end)
end

T["poll()"]["ends as the check says"] = MiniTest.new_set({
  parametrize = {
    { "passes at once", { { true } }, {}, 1, {}, false },
    { "fails at once", { { nil, "bad" } }, {}, 1, { err = "bad" }, false },
    { "passes later", { { false }, { false }, { true } }, {}, 3, {}, true },
    { "fails later", { { false }, { nil, "bad" } }, {}, 2, { err = "bad" }, true },
    { "checks after one interval with later", { { true } }, { later = true }, 1, {}, true },
  },
})

T["poll()"]["ends as the check says"]["%s"] = function(_, answers, opts, checks, call, async)
  local rec = start_poll(1000, answers, opts)
  eq(rec.poll:pending(), async)
  wait_called(rec)
  eq(rec.checks, checks)
  eq(rec.calls, { call })
  eq(rec.poll:pending(), false)
  eq(rec.poll:cancel(), false)
end

T["poll()"]["times out"] = function()
  local before = open_timers()
  local rec = start_poll(30, { { false } })
  wait_called(rec)
  eq(rec.calls, { { timed_out = true } })
  eq(rec.checks >= 2, true)
  eq(rec.poll:pending(), false)
  eq(open_timers(), before)
end

T["poll()"]["polls without a timeout until it passes"] = function()
  local rec = start_poll(nil, { { false }, { false }, { false }, { false }, { true } })
  wait_called(rec)
  eq({ rec.checks, rec.calls }, { 5, { {} } })
end

T["poll()"]["a cancelled poll never calls back"] = MiniTest.new_set({
  parametrize = { { "before the first tick", 0 }, { "after the first tick", 1 } },
})

T["poll()"]["a cancelled poll never calls back"]["%s"] = function(_, ticks)
  local before = open_timers()
  -- Far apart, so no second tick comes before the wait below sees the first.
  local rec = start_poll(1000, { { false }, { false }, { true } }, { later = true, interval_ms = 100 })
  eq(open_timers(), before + 1)
  h.wait(function()
    return rec.checks >= ticks
  end)
  eq(rec.checks, ticks)
  eq(rec.poll:cancel(), true)
  eq(rec.poll:pending(), false)
  eq(rec.poll:cancel(), false)
  eq(open_timers(), before)
  -- Long enough for the poll to have passed had it gone on.
  h.settle(300)
  eq(rec.checks, ticks)
  eq(rec.calls, {})
end

T["poll()"]["a check that throws is logged and ends the poll"] = MiniTest.new_set({
  parametrize = { { "at once", {} }, { "later", { later = true } } },
})

T["poll()"]["a check that throws is logged and ends the poll"]["%s"] = function(_, opts)
  local logged = {}
  package.loaded["duet.log"] = {
    error = function(fmt, ...)
      logged[#logged + 1] = fmt:format(...)
    end,
  }
  local before = open_timers()
  local rec = start_poll(1000, { "throw" }, opts)
  wait_called(rec)
  eq(rec.checks, 1)
  eq(#rec.calls, 1)
  eq(rec.calls[1].err:find("poll: check failed: .*boom") ~= nil, true)
  eq(logged, { rec.calls[1].err })
  eq(open_timers(), before)
  h.settle(50)
  eq(rec.checks, 1)
end

T["poll()"]["fail() closes the timer now and calls back on the next turn"] = function()
  local before = open_timers()
  local rec = start_poll(1000, { { false } }, { later = true })
  eq(rec.poll:fail("gone"), true)
  eq(rec.poll:fail("again"), false)
  eq(open_timers(), before)
  eq({ rec.calls, rec.poll:pending() }, { {}, true })
  wait_called(rec)
  eq({ rec.checks, rec.calls, rec.poll:pending() }, { 0, { { err = "gone" } }, false })
end

T["poll()"]["a cancel after fail() keeps the callback from running"] = function()
  local rec = start_poll(1000, { { false } }, { later = true })
  rec.poll:fail("gone")
  eq(rec.poll:cancel(), true)
  h.settle(50)
  eq({ rec.calls, rec.poll:pending() }, { {}, false })
end

T["poll()"]["names the poll in its errors"] = function()
  package.loaded["duet.log"] = { error = function() end }
  local rec = start_poll(1000, { "throw" }, { name = "terminal" })
  eq(rec.calls[1].err:find("^terminal: check failed: .*boom") ~= nil, true)
end

T["shell_quote()"] = MiniTest.new_set({
  parametrize = {
    { "plain", "claude", "claude" },
    { "safe punctuation", "a/b-c_d.e:f=g@h+i,j%k", "a/b-c_d.e:f=g@h+i,j%k" },
    { "a space", "a b", "'a b'" },
    { "a quote", "it's", [['it'\''s']] },
    { "empty", "", "''" },
  },
})

T["shell_quote()"]["quotes a word for a POSIX shell"] = function(_, word, expected)
  eq(require("duet.util").shell_quote(word), expected)
end

T["shell_join()"] = MiniTest.new_set({
  parametrize = {
    { "no words", {}, "" },
    { "plain words", { "claude", "--version" }, "claude --version" },
    { "quoted words", { "sh", "-c", "a b", "" }, "sh -c 'a b' ''" },
  },
})

T["shell_join()"]["joins the quoted words with spaces"] = function(_, argv, expected)
  eq(require("duet.util").shell_join(argv), expected)
end

T["first_line()"] = MiniTest.new_set({
  parametrize = {
    { "nil", nil, nil },
    { "empty", "", nil },
    { "only blank lines", " \n\t\n", nil },
    { "one line", "  v1.2  ", "v1.2" },
    { "blank lines first", "\n  \nsecond\nthird", "second" },
    { "CRLF", "\r\nfirst\r\nsecond\r\n", "first" },
  },
})

T["first_line()"]["gives the first non-blank line, trimmed"] = function(_, text, expected)
  eq(require("duet.util").first_line(text), expected)
end

T["arg()"] = MiniTest.new_set()

T["arg()"]["maps vim.NIL to nil and keeps other values"] = function()
  local arg = require("duet.util").arg
  local tbl = {}
  eq({ arg(vim.NIL), arg("x"), arg(false), arg(0), arg(nil) }, { nil, "x", false, 0, nil })
  eq(arg(tbl) == tbl, true)
end

return T
