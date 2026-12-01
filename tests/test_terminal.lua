local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- Start a child with its own stdpaths, a notify recorder and a fake adapter.
local function start()
  child.setup()
  -- Wide enough for the default 80-column panel next to a code window.
  child.o.columns, child.o.lines = 200, 50
  child.lua([[
    -- Register a fake adapter. `files` are names inside the run dir, or absolute paths.
    _G.fake = function(name, cmd, files, opts)
      h.fake_agent({ name = name, cmd = cmd, files = files, env = { FAKE = "1" } })
      require("duet").setup(vim.tbl_deep_extend("force", { agent = name }, opts or {}))
    end
    _G.T = require("duet.terminal")
    -- The terminal's text with lines joined, so wrapped output reads as one line.
    _G.text = function(id)
      return h.terminal_text(T.get(id).buf)
    end
    -- The size the user gave the split in `win` by hand, or nil.
    _G.hand = function(win)
      return (vim.w[win].duet_hand or {}).size
    end
    _G.running = function(job)
      return vim.fn.jobwait({ job }, 0)[1] == -1
    end
    -- Names of the entries in the run root, sorted.
    _G.run_entries = function()
      local entries = {}
      for name in vim.fs.dir(T.run_root()) do
        entries[#entries + 1] = name
      end
      table.sort(entries)
      return entries
    end
  ]])
end

local function fake(name, cmd, files, opts)
  child.lua("_G.fake(...)", { name, cmd, files or {}, opts or {} })
end

local CAT = { "sh", "-c", "cat" }

-- The child's mode once it settles. A mode change (startinsert, stopinsert) takes effect
-- when the child is back in its main loop, after the call that asked for it returns, and
-- nvim_get_mode() answers at once, so poll from here instead of reading it once.
local function mode_becomes(want)
  local mode
  vim.wait(h.timeout(2000), function()
    mode = child.api.nvim_get_mode().mode
    return mode == want
  end, 10)
  return mode
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = start,
    post_once = child.stop,
  },
})

T["session"] = MiniTest.new_set()

T["session"]["opens, hides and shows; the job survives hiding"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  local info = child.lua([[
    local s = assert(T.open())
    local win = s:window()
    return {
      id = s.id, buf = s.buf, job = s.job, visible = s:is_visible(),
      float = vim.api.nvim_win_get_config(win).relative,
      current = vim.api.nvim_get_current_win() == win,
      buftype = vim.bo[s.buf].buftype, filetype = vim.bo[s.buf].filetype,
      var = vim.b[s.buf].duet_session, name = vim.api.nvim_buf_get_name(s.buf),
      bufhidden = vim.bo[s.buf].bufhidden, listed = vim.bo[s.buf].buflisted,
    }
  ]])
  eq(info.visible, true)
  eq(info.float, "editor")
  eq(info.current, true)
  eq(info.buftype, "terminal")
  eq(info.filetype, "duet_terminal")
  eq(info.var, info.id)
  eq(info.name, "duet://fake/" .. info.id)
  eq({ info.bufhidden, info.listed }, { "hide", false })

  child.lua("T.get(...):hide()", { info.id })
  eq(child.lua_get("T.get(...):is_visible()", { info.id }), false)
  eq(child.lua_get("running(...)", { info.job }), true)
  eq(child.lua_get("vim.api.nvim_buf_is_valid(...)", { info.buf }), true)

  child.lua("T.get(...):show()", { info.id })
  eq(child.lua_get("T.get(...):is_visible()", { info.id }), true)
  eq(child.lua_get("{ T.get(...).buf, T.get(...).job }", { info.id }), { info.buf, info.job })
  eq(child.lua_get("running(...)", { info.job }), true)
end

T["session"]["keeps the terminal content across hide and show"] = function()
  fake("fake", { "sh", "-c", "echo hello-from-agent; cat" })
  local id = child.lua_get("T.open().id")
  eq(
    child.lua(
      "local id = ...; return wait(function() return text(id):find('hello-from-agent', 1, true) ~= nil end)",
      { id }
    ),
    true
  )
  child.lua("T.get(...):hide(); T.get(...):show()", { id })
  eq(child.lua_get("text(...):find('hello-from-agent', 1, true) ~= nil", { id }), true)
end

T["session"]["sets $NVIM to the parent's servername"] = function()
  fake("fake", { "sh", "-c", [[echo "<NVIM=$NVIM FAKE=$FAKE>"; cat]] })
  local id = child.lua_get("T.open().id")
  local found = child.lua(
    [[local id = ...
    local found
    wait(function()
      found = text(id):match("<NVIM=.->")
      return found ~= nil
    end)
    return found]],
    { id }
  )
  local servername = child.v.servername
  eq(servername ~= "", true)
  eq(found, ("<NVIM=%s FAKE=1>"):format(servername))
end

T["session"]["starts a server when Neovim has none"] = function()
  -- A headless --clean Neovim has an empty v:servername until something starts a server.
  local out_file = vim.fs.joinpath(h.tmp_dir(), "out.txt")
  local script = vim.fs.joinpath(h.tmp_dir(), "script.lua")
  vim.fn.writefile({
    "vim.opt.rtp:prepend(vim.fn.getcwd())",
    "for _, addr in ipairs(vim.fn.serverlist()) do vim.fn.serverstop(addr) end",
    "local before = vim.v.servername",
    "dofile('tests/helpers.lua').fake_agent({ script = 'echo \"<NVIM=$NVIM>\"; cat' })",
    "local s = assert(require('duet.terminal').open('fake'))",
    "local line",
    "dofile('tests/helpers.lua').wait(function()",
    "  line = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), ''):match('<NVIM=.->')",
    "  return line ~= nil",
    "end)",
    "vim.fn.writefile({ before, vim.v.servername, line or '' }, " .. vim.inspect(out_file) .. ")",
    "require('duet.terminal').stop_all()",
  }, script)
  h.run({ vim.v.progpath, "--headless", "--clean", "-l", script }, nil, h.isolated_env(h.short_tmp_dir()))
  local out = vim.fn.readfile(out_file)
  eq(out[1], "")
  eq(out[2] ~= "", true)
  eq(out[3], "<NVIM=" .. out[2] .. ">")
end

T["session"]["writes the plan's files with mode 0600"] = function()
  fake("fake", CAT, { "mcp.json", "sub/settings.json" })
  local info = child.lua([[
    local s = assert(T.open())
    local file = vim.fs.joinpath(s.run_dir, "mcp.json")
    return {
      under_root = vim.fs.dirname(s.run_dir) == T.run_root(),
      dir_mode = vim.uv.fs_stat(s.run_dir).mode % 512,
      file_mode = vim.uv.fs_stat(file).mode % 512,
      content = vim.fn.readfile(file),
      nested = vim.uv.fs_stat(vim.fs.joinpath(s.run_dir, "sub/settings.json")) ~= nil,
    }
  ]])
  eq(info.under_root, true)
  eq(info.dir_mode, tonumber("700", 8))
  eq(info.file_mode, tonumber("600", 8))
  eq(info.content, { "content of mcp.json" })
  eq(info.nested, true)
end

T["session"]["removes the run dir and keeps the terminal after an error exit"] = function()
  fake("fake", { "sh", "-c", "sleep 0.2; exit 3" }, { "mcp.json" })
  local info = child.lua([[
    local s = assert(T.open())
    local existed = vim.uv.fs_stat(s.run_dir) ~= nil
    wait(function() return s.exit_code ~= nil end)
    return {
      existed = existed, exists = vim.uv.fs_stat(s.run_dir) ~= nil, code = s.exit_code,
      buf_valid = vim.api.nvim_buf_is_valid(s.buf), listed = T.get(s.id) ~= nil,
    }
  ]])
  eq(info.existed, true)
  eq(info.exists, false)
  eq(info.code, 3)
  -- The buffer stays until the user closes it.
  eq(info.buf_valid, true)
  eq(info.listed, true)
  eq(child.lua_get("_G.notes"), {
    {
      msg = "[duet] fake exited with code 3: see the terminal output\nIn the terminal, press i to restart the agent or q to close it.",
      level = vim.log.levels.ERROR,
    },
  })
end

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
  child.type_keys("<C-c>")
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

T["session"]["rejects files outside the run dir"] = function()
  local outside = vim.fs.joinpath(h.tmp_dir(), "evil.json")
  fake("fake", CAT, { outside })
  local result = child.lua("return { T.open() }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("outside the run dir") ~= nil, true)
  eq(vim.uv.fs_stat(outside), nil)
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("vim.uv.fs_stat(T.run_root()) == nil or #run_entries() == 0"), true)
end

T["session"]["reports a missing binary and cleans up"] = function()
  fake("fake", { "duet-no-such-binary" }, { "mcp.json" })
  local wins = child.lua_get("#vim.api.nvim_list_wins()")
  local result = child.lua("return { T.open() }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("^terminal: cannot start fake") ~= nil, true)
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("#vim.api.nvim_list_wins()"), wins)
end

T["session"]["reports an adapter whose launch throws"] = function()
  child.lua([[
    h.fake_agent({ name = "broken", cmd = { "sh" }, launch = function() error("boom") end })
  ]])
  local result = child.lua("return { T.open('broken') }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("^terminal: broken launch failed: .*boom") ~= nil, true)
end

-- What T.open() left behind: buffers, windows, sessions and run dir entries.
local function open_leftovers()
  return child.lua([[
    local bufs, wins = vim.api.nvim_list_bufs(), vim.api.nvim_list_wins()
    local result = { T.open() }
    return {
      started = result[1] ~= nil, err = result[2],
      bufs = #vim.api.nvim_list_bufs() - #bufs, wins = #vim.api.nvim_list_wins() - #wins,
      sessions = #T.list(),
      entries = vim.uv.fs_stat(T.run_root()) and #run_entries() or 0,
    }
  ]])
end

T["session"]["a bad launch plan fails with context and leaves nothing behind"] = function()
  child.lua([[
    h.fake_agent({ name = "bad", cmd = { "sh" }, launch = function() return { argv = {} } end })
    require("duet").setup({ agent = "bad" })
  ]])
  local info = open_leftovers()
  eq(info.err, "terminal: bad launch failed: launch: plan has an empty argv")
  eq({ info.started, info.bufs, info.wins, info.sessions, info.entries }, { false, 0, 0, 0, 0 })
end

T["session"]["an unwritable run dir fails with context and leaves nothing behind"] = function()
  fake("fake", CAT, { "mcp.json" })
  child.lua("vim.fn.mkdir(T.run_root(), 'p', 448); vim.uv.fs_chmod(T.run_root(), 320)")
  local info = open_leftovers()
  child.lua("vim.uv.fs_chmod(T.run_root(), 448)")
  eq(info.err:match("^terminal: fake launch failed: launch: cannot create run dir ") ~= nil, true)
  eq({ info.started, info.bufs, info.wins, info.sessions, info.entries }, { false, 0, 0, 0, 0 })
end

T["session"]["maps <C-q> to leave terminal mode"] = function()
  fake("fake", CAT)
  local map = child.lua([[
    local s = T.open()
    return vim.api.nvim_buf_call(s.buf, function() return vim.fn.maparg("<C-q>", "t", false, true) end)
  ]])
  eq(map.buffer, 1)
  eq(map.rhs, [[<C-\><C-n>]])
end

T["session"]["uses configured keys"] = function()
  fake("fake", CAT, {}, { terminal = { keys = { ["<C-q>"] = false, ["<C-x>"] = "hide" } } })
  local maps = child.lua([[
    local s = T.open()
    return vim.api.nvim_buf_call(s.buf, function()
      return { vim.fn.maparg("<C-q>", "t"), vim.fn.maparg("<C-x>", "t", false, true).buffer }
    end)
  ]])
  eq(maps, { "", 1 })
end

T["session"]["restart starts a new session in the same window"] = function()
  fake("fake", CAT, { "mcp.json" })
  local old = child.lua("local s = T.open(); return { id = s.id, win = s:window(), buf = s.buf, dir = s.run_dir }")
  local new = child.lua("local s = assert(T.restart()); return { id = s.id, win = s:window(), job = s.job }")
  eq(new.id ~= old.id, true)
  eq(new.win, old.win)
  eq(child.lua_get("running(...)", { new.job }), true)
  eq(child.lua_get("vim.api.nvim_buf_is_valid(...)", { old.buf }), false)
  eq(child.lua_get("vim.uv.fs_stat(...) == nil", { old.dir }), true)
  eq(child.lua_get("T.get(...) == nil", { old.id }), true)
  child.lua("h.settle(100)")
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
      assert(wait(function() return not s.exec_pending end), "the watch did not see exec")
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
    local pending = s.exec_pending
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
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return ({ ["hide, timeout"] = "timeout", ["hide, unknown"] = "unknown" })[action] or "exec"
    end
    if action == "wipe, not pending" then
      s.exec_pending = false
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
      pending = s.exec_pending,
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
    local pending = s.exec_pending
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
    return s.exec_pending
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
    local before = s.exec_pending
    local pid = vim.fn.jobpid(s.job)
    assert(real_wait(pid, { timeout_ms = timeout_ms }) == "exec", "the agent did not run exec")
    local waited = {}
    exec.wait = function(p)
      waited[#waited + 1] = p
      return "exec"
    end
    assert(s:hide())
    return { before = before, waited = waited, pid = pid, after = s.exec_pending, running = running(s.job) }
  ]],
    { h.timeout(5000) }
  )
  eq({ r.before, r.waited, r.after, r.running }, { true, { r.pid }, false, true })
end

T["session"]["state follows the session's lifecycle"] = function()
  fake("fake", CAT)
  local states = child.lua([[
    local states = {}
    local function record(s)
      local state, detail = s:state()
      states[#states + 1] = { state, detail.code, detail.stopped, detail.was_ready, s:is_running() }
    end
    local s = assert(T.open())
    record(s)
    -- The fake adapter can't read the screen: the first read finds it ready.
    s:read()
    record(s)
    s:hide()
    vim.fn.jobstop(s.job)
    wait(function() return s.exit_code ~= nil end)
    record(s)
    s:show()
    record(s)
    s:stop()
    record(s)
    -- Stopped while it runs.
    local r = assert(T.open())
    r:stop()
    record(r)
    return states
  ]])
  eq(states[1], { "starting", vim.NIL, false, false, true })
  eq(states[2], { "running", vim.NIL, false, true, true })
  eq({ states[3][1], type(states[3][2]), states[3][5] }, { "exited", "number", false })
  eq(states[4][1], "exited_seen")
  eq({ states[5][1], states[5][3], states[5][5] }, { "released", false, false })
  eq({ states[6][1], states[6][3], states[6][5] }, { "released", true, false })
end

T["session"]["a restart is never found next to the session it replaces"] = function()
  fake("fake", CAT)
  local got = child.lua([[
    local old = assert(T.open())
    local root = old.root
    local seen = {}
    -- Runs while the restart sets up the new session's buffer, before the old one is stopped.
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "duet_terminal",
      once = true,
      callback = function()
        local same = vim.tbl_filter(function(s) return s.root == root end, T.list())
        seen = {
          found = T.find("fake", root).id, current = T.current().id, count = #same,
          old_exited = old.exit_code ~= nil, old_buf = vim.api.nvim_buf_is_valid(old.buf),
          old_state = (old:state()),
        }
      end,
    })
    local new = assert(T.restart())
    local after = { found = T.find("fake", root).id, old_exited = old.exit_code ~= nil }
    return { old = old.id, new = new.id, seen = seen, after = after }
  ]])
  eq(got.new ~= got.old, true)
  eq(got.seen, {
    found = got.new,
    current = got.new,
    count = 1,
    old_exited = false,
    old_buf = true,
    old_state = "released",
  })
  eq(got.after, { found = got.new, old_exited = false })
end

T["session"]["opening an exited session restarts it"] = function()
  fake("fake", { "sh", "-c", "exit 0" })
  local old = child.lua([[
    local s = T.open()
    wait(function() return s.exit_code ~= nil end)
    s:hide()
    return s.id
  ]])
  local new = child.lua_get("T.open().id")
  eq(new ~= old, true)
  eq(child.lua_get("T.get(...) == nil", { old }), true)
end

T["session"]["reopening an agent that exited while hidden shows it, then restarts it"] = function()
  fake("fake", CAT)
  local old = child.lua([[
    local s = T.open()
    s:hide()
    vim.fn.jobstop(s.job)
    wait(function() return s.exit_code ~= nil end)
    return s.id
  ]])
  local function open()
    return child.lua([[
      local s = assert(T.open())
      return {
        id = s.id, running = s:is_running(), visible = s:is_visible(),
        current = vim.api.nvim_get_current_win() == s:window(),
      }
    ]])
  end
  -- First the exited terminal, so its output can be read.
  local first = open()
  eq(first, { id = old, running = false, visible = true, current = true })
  local second = open()
  eq(second.id ~= old, true)
  eq({ second.running, second.visible, second.current }, { true, true, true })
  -- jobstop() sends SIGHUP, which duet did not cause.
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].msg:find("exited with code 129: hangup (SIGHUP)", 1, true) ~= nil, true)
end

T["session"][":Duet shows an agent that exited while hidden, then restarts it"] = function()
  fake("fake", CAT)
  local old = child.lua([[
    local s = T.open()
    s:hide()
    vim.fn.jobstop(s.job)
    wait(function() return s.exit_code ~= nil end)
    return s.id
  ]])
  child.cmd("Duet")
  eq(child.lua_get("{ T.current().id, T.current():is_visible(), T.current():is_running() }"), { old, true, false })
  child.cmd("Duet")
  eq(child.lua_get("T.current():is_visible()"), false)
  child.cmd("Duet")
  eq(child.lua_get("T.current().id ~= ...", { old }), true)
  eq(child.lua_get("T.current():is_visible() and T.current():is_running()"), true)
end

T["session"]["opening an agent that exited while shown restarts it"] = function()
  fake("fake", CAT, {}, { terminal = { close_on_exit = "never" } })
  local old = child.lua([[
    local s = T.open()
    vim.fn.jobstop(s.job)
    wait(function() return s.exit_code ~= nil end)
    vim.cmd.wincmd("p")
    return s.id
  ]])
  eq(child.lua_get("T.open().id ~= ...", { old }), true)
end

T["session"]["an invalid border fails cleanly"] = function()
  fake("fake", CAT, { "mcp.json" }, { terminal = { layout = "float", float = { border = "thick" } } })
  local before = child.lua("return { bufs = #vim.api.nvim_list_bufs(), wins = #vim.api.nvim_list_wins() }")
  local result = child.lua("return { T.open() }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("^terminal: cannot open window: .*border") ~= nil, true)
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua("return { bufs = #vim.api.nvim_list_bufs(), wins = #vim.api.nvim_list_wins() }"), before)
  child.cmd("Duet open")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].level, vim.log.levels.ERROR)
end

T["session"]["a failed restart keeps the running session on screen"] = function()
  fake("fake", CAT, { "mcp.json" })
  local old = child.lua("local s = T.open(); return { id = s.id, win = s:window(), job = s.job }")
  child.lua([[require("duet").setup({ agent = "fake", agents = { fake = { cmd = { "duet-no-such-binary" } } } })]])
  local result = child.lua("return { T.restart() }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("^terminal: cannot start fake") ~= nil, true)
  eq(child.lua_get("T.get(...):window()", { old.id }), old.win)
  eq(child.lua_get("running(...)", { old.job }), true)
  eq(#child.lua_get("run_entries()"), 1)
  eq(child.lua_get("#T.list()"), 1)
end

T["session"]["a failed start keeps the other session on screen"] = function()
  fake("one", CAT)
  fake("two", { "duet-no-such-binary" })
  local one = child.lua_get("T.open('one').id")
  local result = child.lua("return { T.open('two') }")
  eq(result[1], vim.NIL)
  eq(child.lua_get("T.get(...):is_visible()", { one }), true)
end

T["session"]["a failed start in a lent window keeps that window"] = function()
  fake("fake", { "duet-no-such-binary" })
  local info = child.lua([[
    vim.cmd("vsplit")
    local win = vim.api.nvim_get_current_win()
    local scratch = vim.api.nvim_create_buf(false, true)
    vim.bo[scratch].bufhidden = "wipe"
    vim.api.nvim_win_set_buf(win, scratch)
    local s, err = T.Session.new(require("duet.agents").get("fake"), { win = win })
    return { s = s == nil, err = err ~= nil, valid = vim.api.nvim_win_is_valid(win) }
  ]])
  eq(info, { s = true, err = true, valid = true })
end

-- #121: a window that sets 'winfixbuf' refuses the new buffer (E1513).
T["session"]["a restart in a window that sets 'winfixbuf' fails and leaves nothing behind"] = MiniTest.new_set({
  parametrize = { { "Session:restart()" }, { ":Duet restart" } },
})
T["session"]["a restart in a window that sets 'winfixbuf' fails and leaves nothing behind"]["%s"] = function(how)
  fake("fake", CAT, { "mcp.json" })
  local info = child.lua(
    [[
    local s = assert(T.open())
    vim.wo[s:window()].winfixbuf = true
    local bufs, entries = vim.api.nvim_list_bufs(), run_entries()
    local result
    if ... == ":Duet restart" then
      vim.cmd("Duet restart")
      result = { nil, _G.notes[1] and _G.notes[1].msg }
    else
      result = { s:restart() }
    end
    return {
      new = result[1] == nil,
      err = type(result[2]) == "string" and result[2]:match("E1513") ~= nil,
      bufs = vim.deep_equal(vim.api.nvim_list_bufs(), bufs),
      entries = vim.deep_equal(run_entries(), entries),
      list = #T.list() == 1 and T.list()[1] == s,
      current = T.current() == s,
      running = s:is_running(),
      shown = vim.api.nvim_win_get_buf(s:window()) == s.buf,
    }
  ]],
    { how }
  )
  eq(
    info,
    { new = true, err = true, bufs = true, entries = true, list = true, current = true, running = true, shown = true }
  )
end

-- Whether the command-line window refuses window and buffer changes with E11. From Neovim
-- 0.13 it is a normal buffer and window, and they work there (`:help news`).
local function cmdwin_e11()
  return child.fn.has("nvim-0.13") == 0
end

-- The wipes left for later, waiting for the command-line window to be left.
local RETRIES = [[#vim.tbl_filter(function(au)
  return au.desc == "duet: wipe a terminal buffer that could not be wiped"
end, vim.api.nvim_get_autocmds({ group = "duet.terminal" }))]]

-- #121: in the command-line window a failed start can't wipe its buffer at once (E11).
-- Where the command-line window allows the start, it leaves nothing behind either.
T["session"]["a failed start in the command-line window leaves nothing behind once it is left"] = MiniTest.new_set({
  parametrize = { { "restart" }, { "open" } },
})
T["session"]["a failed start in the command-line window leaves nothing behind once it is left"]["%s"] = function(how)
  fake("fake", CAT, { "mcp.json" })
  child.lua(
    [[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    if ... == "open" then s:hide() else vim.cmd("wincmd p") end
    _G.bufs, _G.entries = vim.api.nvim_list_bufs(), run_entries()
  ]],
    { how }
  )
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  local e11 = cmdwin_e11()
  local result = child.lua(
    [[
    local how, e11 = ...
    if e11 then
      -- The buffers the command-line window added are not the session's.
      _G.bufs = vim.list_extend(vim.deepcopy(_G.bufs), { vim.api.nvim_get_current_buf() })
    else
      _G.bufs = vim.api.nvim_list_bufs()
    end
    local new, err
    if how == "open" then
      new, err = T.Session.new(require("duet.agents").get("fake"), {})
    else
      new, err = s:restart()
    end
    _G.new = new
    -- One line from the E11 on (#191): no "Lua: " prefix, no stack traceback.
    return {
      new = new == nil,
      err = type(err) == "string" and err:match(": E11: [^\n]*$") ~= nil and not err:find("Lua: ", 1, true),
    }
  ]],
    { how, e11 }
  )
  eq(result, { new = e11, err = e11 })
  child.type_keys("<C-c>")
  eq(child.lua_get('wait(function() return vim.fn.getcmdwintype() == "" end)'), true)
  if not e11 then
    -- The new session is all that is left: a restart stopped and wiped the old one, an open
    -- added one next to it.
    local restart = how == "restart"
    if restart then
      child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
    end
    eq(
      child.lua_get([[{
        bufs = vim.deep_equal(
          vim.list_extend(vim.tbl_filter(vim.api.nvim_buf_is_valid, _G.bufs), { new.buf }),
          vim.api.nvim_list_bufs()
        ),
        entries = vim.deep_equal(
          run_entries(),
          vim.fn.sort(vim.list_extend(... and {} or vim.deepcopy(_G.entries), { vim.fs.basename(new.run_dir) }))
        ),
        list = #T.list() == (... and 1 or 2) and vim.tbl_contains(T.list(), new),
        new = new:is_running(),
        old = s:is_running(),
        retries = ]] .. RETRIES .. [[,
      }]], { restart }),
      { bufs = true, entries = true, list = true, new = true, old = not restart, retries = 0 }
    )
    return
  end
  child.lua("wait(function() return #vim.api.nvim_list_bufs() == #_G.bufs - 1 end)")
  eq(
    child.lua_get([[{
      bufs = vim.deep_equal(vim.tbl_filter(vim.api.nvim_buf_is_valid, _G.bufs), vim.api.nvim_list_bufs()),
      entries = vim.deep_equal(run_entries(), _G.entries),
      list = #T.list() == 1 and T.list()[1] == s,
      running = s:is_running(),
      retries = #vim.tbl_filter(function(au)
        return au.desc == "duet: wipe a terminal buffer that could not be wiped"
      end, vim.api.nvim_get_autocmds({ group = "duet.terminal" })),
    }]]),
    { bufs = true, entries = true, list = true, running = true, retries = 0 }
  )
end

-- #121: from the command-line window the buffer can't be wiped (E11): it must not stay a
-- duet terminal meanwhile.
T["session"]["a stop in the command-line window forgets the buffer, then wipes it once it is left"] = function()
  fake("fake", CAT, { "mcp.json" })
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("wincmd p")
    _G.job = s.job
  ]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  local info = child.lua([[
    -- duet's mappings (Neovim's own in a terminal, such as `[[`, stay).
    local function duet_maps()
      local n = 0
      for _, mode in ipairs({ "n", "x", "s", "o", "i", "c", "t" }) do
        for _, map in ipairs(vim.api.nvim_buf_get_keymap(s.buf, mode)) do
          if map.desc and vim.startswith(map.desc, "duet:") then n = n + 1 end
        end
      end
      return n
    end
    assert(duet_maps() > 0)
    local ok, err = s:stop()
    local valid = vim.api.nvim_buf_is_valid(s.buf)
    return {
      ok = ok == nil,
      err = type(err) == "string" and err:match("^terminal: cannot close fake's buffer: .*E11") ~= nil,
      valid = valid,
      var = not valid or vim.b[s.buf].duet_session == nil,
      maps = valid and duet_maps() or 0,
      list = #T.list(),
      dir = vim.uv.fs_stat(s.run_dir) == nil,
    }
  ]])
  -- Where the command-line window allows the wipe, the stop wipes the buffer at once.
  local e11 = cmdwin_e11()
  eq(info, { ok = e11, err = e11, valid = e11, var = true, maps = 0, list = 0, dir = true })
  child.type_keys("<C-c>")
  eq(child.lua_get('wait(function() return vim.fn.getcmdwintype() == "" end)'), true)
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
  eq(child.lua_get("{ list = #T.list(), stopped = wait(function() return not running(_G.job) end) }"), {
    list = 0,
    stopped = true,
  })
end

-- #121: a stop that can't wipe the buffer yet takes duet's keys off it, not yours.
T["session"]["a stop in the command-line window keeps your own mappings of the buffer"] = function()
  fake("fake", CAT, { "mcp.json" })
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.keymap.set("n", "Z", "<Nop>", { buffer = s.buf, desc = "mine" })
    vim.keymap.set("t", "<C-z>", "<Nop>", { buffer = s.buf })
    vim.cmd("wincmd p")
  ]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  local maps = child.lua([[
    local function maps()
      local duet, mine = 0, {}
      for _, mode in ipairs({ "n", "x", "s", "o", "i", "c", "t" }) do
        for _, map in ipairs(vim.api.nvim_buf_get_keymap(s.buf, mode)) do
          if map.desc and vim.startswith(map.desc, "duet:") then
            duet = duet + 1
          elseif map.lhs == "Z" or map.lhs == "<C-Z>" then
            mine[#mine + 1] = mode .. " " .. map.lhs
          end
        end
      end
      table.sort(mine)
      return { duet = duet, mine = mine }
    end
    local before = maps()
    local left = s:stop() == nil
    local valid = vim.api.nvim_buf_is_valid(s.buf)
    return { before = before, left = left, valid = valid, after = valid and maps() or nil }
  ]])
  eq(maps.before.duet > 0, true)
  if not cmdwin_e11() then
    -- The command-line window allows the wipe: the stop wipes the buffer at once.
    eq({ maps.left, maps.valid }, { false, false })
    return
  end
  eq({ maps.left, maps.valid }, { true, true })
  eq(maps.after, { duet = 0, mine = { "n Z", "t <C-Z>" } })
  child.type_keys("<C-c>")
  eq(child.lua_get('wait(function() return vim.fn.getcmdwintype() == "" end)'), true)
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
end

-- #121: the wipe left for later must take the terminal's window state with it, as a stop
-- that wipes at once does: a tab's last window keeps no fixed size or layout state.
T["session"]["a stop in the command-line window leaves no terminal state in the tab's last window"] = function()
  fake("fake", CAT)
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("only")
    _G.win = s:window()
    assert(vim.wo[win].winfixwidth or vim.wo[win].winfixheight)
    assert(vim.w[win].duet_layout ~= nil)
  ]])
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  local e11 = cmdwin_e11()
  -- Where the command-line window allows the wipe, the stop wipes the buffer at once. That
  -- window is then a normal one, so the terminal's window may be closed rather than kept:
  -- no window may keep the terminal's state.
  eq(child.lua_get("select(1, s:stop())"), e11 and vim.NIL or true)
  child.type_keys("<C-c>")
  eq(child.lua_get('wait(function() return vim.fn.getcmdwintype() == "" end)'), true)
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(s.buf) end)")
  if not e11 then
    eq(
      child.lua_get([[vim.tbl_filter(function(w)
        return vim.wo[w].winfixwidth or vim.wo[w].winfixheight or vim.w[w].duet_layout ~= nil
      end, vim.api.nvim_list_wins())]]),
      {}
    )
    return
  end
  eq(
    child.lua_get([[{
      valid = vim.api.nvim_win_is_valid(win),
      fixed = vim.wo[win].winfixwidth or vim.wo[win].winfixheight,
      layout = vim.w[win].duet_layout == nil,
    }]]),
    { valid = true, fixed = false, layout = true }
  )
end

-- #121: a stop must not throw when the terminal is its tab's last window and that window
-- can't be looked into for its alternate buffer. No real trigger was found (the command-line
-- window and textlock both let nvim_win_call run), so it fails on purpose here.
T["session"]["a stop whose last window can't be looked into still wipes the terminal"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("only")
    local win = s:window()
    local win_call = vim.api.nvim_win_call
    vim.api.nvim_win_call = function() error("nvim_win_call failed") end
    local ok, stopped, err = pcall(s.stop, s)
    vim.api.nvim_win_call = win_call
    return {
      ok = ok,
      stopped = stopped,
      err = err,
      valid = vim.api.nvim_buf_is_valid(s.buf),
      shown = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) ~= s.buf,
      list = #T.list(),
    }
  ]])
  eq(info, { ok = true, stopped = true, valid = false, shown = true, list = 0 })
end

-- #121: what keeps the last window from being looked into keeps it from showing another
-- buffer too (as E11 in the command-line window would): a hide must make no empty buffer
-- that is then left over. Both fail on purpose here (see the case above).
T["session"]["a hide whose last window can't be looked into makes no buffer"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    -- No empty buffer to reuse: one would be made.
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "text" })
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("only")
    local bufs = vim.api.nvim_list_bufs()
    local win_call, set_buf = vim.api.nvim_win_call, vim.api.nvim_win_set_buf
    vim.api.nvim_win_call = function() error("E11: Invalid in command-line window") end
    vim.api.nvim_win_set_buf = function() error("E11: Invalid in command-line window") end
    local ok, hidden, err = pcall(s.hide, s)
    vim.api.nvim_win_call, vim.api.nvim_win_set_buf = win_call, set_buf
    return {
      ok = ok,
      hidden = hidden,
      err = type(err) == "string" and err:match("^terminal: cannot hide fake: .*E11") ~= nil,
      bufs = vim.deep_equal(vim.api.nvim_list_bufs(), bufs),
      shown = vim.api.nvim_win_get_buf(0) == s.buf,
    }
  ]])
  eq(info, { ok = true, err = true, bufs = true, shown = true })
end

T["session"]["a restart whose old buffer can't be wiped yet warns and wipes it later"] = function()
  fake("fake", CAT)
  -- Wiping the old buffer fails on purpose, as from the command-line window (E11), where
  -- the new session could not take the window.
  local info = child.lua([[
    local old = assert(T.open())
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function(buf, opts)
      if buf == old.buf then error("E11: Invalid in command-line window") end
      return delete(buf, opts)
    end
    local new, err = T.restart()
    vim.api.nvim_buf_delete = delete
    _G.old = old
    return {
      new = new ~= nil and new ~= old and new:is_running(),
      err = err,
      notes = vim.tbl_map(function(n) return { n.level, n.msg:match("^%[duet%] terminal: restarted fake; its old buffer is wiped once it can be: .*E11") ~= nil } end, _G.notes),
      var = vim.b[old.buf].duet_session == nil,
      list = #T.list() == 1 and T.list()[1] == new,
    }
  ]])
  eq(info, { new = true, notes = { { vim.log.levels.WARN, true } }, var = true, list = true })
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(old.buf) end)")
end

-- #121: a restart whose old buffer can't be wiped yet warns, also when the new session then
-- can't be shown (no room for its split, E36): the warning must not be lost.
T["session"]["a restart that can't show the new session still warns"] = MiniTest.new_set({
  parametrize = { { "restart" }, { "open exited" } },
})

T["session"]["a restart that can't show the new session still warns"]["%s"] = function(how)
  if how == "restart" then
    fake("fake", CAT)
    child.lua([[
      _G.old = assert(T.open())
      vim.cmd("stopinsert")
      assert(old:hide())
    ]])
  else
    -- The first agent exits; the one the restart starts keeps running.
    local marker = vim.fs.joinpath(h.tmp_dir(), "started")
    fake("fake", { "sh", "-c", ("test -e %s && exec cat; touch %s; sleep 0.2; exit 3"):format(marker, marker) })
    child.lua([[
      _G.old = assert(T.open())
      wait(function() return old.exit_code ~= nil end)
      vim.cmd("stopinsert")
      assert(old:hide())
      assert(old:state() == "exited_seen")
    ]])
  end
  local info = child.lua(([[
    for i = #_G.notes, 1, -1 do _G.notes[i] = nil end
    -- Wiping the old buffer fails on purpose, as from the command-line window (E11).
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function(buf, opts)
      if buf == old.buf then error("E11: Invalid in command-line window") end
      return delete(buf, opts)
    end
    -- No room for the new session's split.
    vim.o.winwidth = vim.o.columns
    vim.o.winminwidth = vim.o.columns
    local new, err = T.%s()
    vim.api.nvim_buf_delete = delete
    vim.o.winminwidth = 1
    vim.o.winwidth = 20
    return {
      new = new == nil and type(err) == "string" and err:match("E36") ~= nil,
      notes = vim.tbl_map(function(n)
        return { n.level, n.msg:match("^%%[duet%%] terminal: restarted fake; its old buffer is wiped once it can be: .*E11") ~= nil }
      end, _G.notes),
    }
  ]]):format(how == "restart" and "restart" or "open"))
  eq(info, { new = true, notes = { { vim.log.levels.WARN, true } } })
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(old.buf) end)")
end

T["session"]["restarting an exited agent whose old buffer can't be wiped yet warns"] = MiniTest.new_set({
  parametrize = { { "open" }, { "exit key" } },
})

T["session"]["restarting an exited agent whose old buffer can't be wiped yet warns"]["%s"] = function(how)
  -- The first agent exits; the one the restart starts keeps running.
  local marker = vim.fs.joinpath(h.tmp_dir(), "started")
  fake("fake", { "sh", "-c", ("test -e %s && exec cat; touch %s; sleep 0.2; exit 3"):format(marker, marker) })
  child.lua([[
    _G.old = assert(T.open())
    wait(function() return old.exit_code ~= nil end)
    -- Forget the exit's notification (the recorder keeps this table).
    for i = #_G.notes, 1, -1 do _G.notes[i] = nil end
    -- Wiping the old buffer fails once on purpose, as from the command-line window (E11):
    -- the one later try may come before restore().
    local delete, failed = vim.api.nvim_buf_delete, false
    _G.restore = function() vim.api.nvim_buf_delete = delete end
    vim.api.nvim_buf_delete = function(buf, opts)
      if buf == old.buf and not failed then
        failed = true
        error("E11: Invalid in command-line window")
      end
      return delete(buf, opts)
    end
  ]])
  if how == "open" then
    child.lua("assert(T.open())")
  else
    eq(mode_becomes("nt"), "nt")
    child.type_keys("i")
  end
  -- The exit key's restart runs once the key is read: wait for its warning before wiping works.
  child.lua("wait(function() return #_G.notes > 0 end); restore()")
  local info = child.lua([[
    return {
      notes = vim.tbl_map(function(n) return { n.level, n.msg:match("^%[duet%] terminal: restarted fake; its old buffer is wiped once it can be: .*E11") ~= nil } end, _G.notes),
      list = #T.list() == 1 and T.list()[1] == T.current() and T.current() ~= old and T.current():is_running(),
    }
  ]])
  eq(info, { notes = { { vim.log.levels.WARN, true } }, list = true })
  child.lua("wait(function() return not vim.api.nvim_buf_is_valid(old.buf) end)")
end

-- #121: a wipe left for later is tried once more: one that keeps failing (here on purpose)
-- must not be tried again on every event.
-- #121: a stop from an autocommand of the terminal's buffer can't wipe it (E937, which
-- Neovim also gives the command that closed the window). The retry must not wait for
-- SafeState, which never comes while the user types in Terminal mode.
T["session"]["a stop from an autocommand of its buffer wipes it soon, in Terminal mode too"] = function()
  fake("fake", CAT)
  child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    vim.cmd("wincmd p")
    vim.cmd("terminal cat") -- where the user types
    vim.api.nvim_create_autocmd("BufWinLeave", {
      buffer = s.buf,
      once = true,
      callback = function()
        _G.stopped = { s:stop() }
      end,
    })
  ]])
  child.cmd("startinsert")
  eq(mode_becomes("t"), "t")
  local info = child.lua([[
    local closed, close_err = pcall(vim.api.nvim_win_close, s:window(), true)
    return {
      closed = not closed and close_err:find("E937", 1, true) ~= nil,
      ok = stopped[1] == nil,
      err = type(stopped[2]) == "string" and stopped[2]:match("^terminal: cannot close fake's buffer") ~= nil,
      var = vim.b[s.buf].duet_session == nil,
    }
  ]])
  eq(info, { closed = true, ok = true, err = true, var = true })
  -- Polled from here, so the child stays in its main loop, in Terminal mode.
  local gone = vim.wait(h.timeout(2000), function()
    return not child.lua_get("vim.api.nvim_buf_is_valid(s.buf)")
  end, 20)
  eq({ gone = gone, mode = child.api.nvim_get_mode().mode }, { gone = true, mode = "t" })
end

T["session"]["a wipe that fails again is not tried a third time"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    _G.s = assert(T.open())
    vim.cmd("stopinsert")
    local delete = vim.api.nvim_buf_delete
    _G.deletes = 0
    _G.restore = function() vim.api.nvim_buf_delete = delete end
    vim.api.nvim_buf_delete = function(buf, opts)
      if buf == s.buf then
        _G.deletes = _G.deletes + 1
        error("E11: Invalid in command-line window")
      end
      return delete(buf, opts)
    end
    local ok = s:stop()
    return { ok = ok == nil, deletes = _G.deletes }
  ]])
  eq(info, { ok = true, deletes = 1 })
  local function retries()
    return child.lua_get([[#vim.tbl_filter(function(au)
      return au.desc == "duet: wipe a terminal buffer that could not be wiped"
    end, vim.api.nvim_get_autocmds({ group = "duet.terminal" }))]])
  end
  child.lua("wait(function() return _G.deletes >= 2 end)")
  eq(retries(), 0)
  -- More events in the main loop.
  child.type_keys("<Esc>")
  child.type_keys("<Esc>")
  eq(child.lua_get("{ _G.deletes, vim.api.nvim_buf_is_valid(s.buf) }"), { 2, true })
  child.lua("restore(); vim.api.nvim_buf_delete(s.buf, { force = true })")
end

T["session"]["stop returns an error instead of throwing"] = function()
  fake("fake", CAT)
  -- Deleting a buffer can fail (e.g. E11 from the command-line window on Neovim 0.12; the
  -- exact cases vary by version), so make it fail on purpose.
  local stop = child.lua([[
    local s = T.open()
    _G.job = s.job
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function() error("E11: Invalid in command-line window") end
    local result = { T.close({ stop = true }) }
    vim.api.nvim_buf_delete = delete
    vim.api.nvim_buf_delete(s.buf, { force = true })
    return result
  ]])
  eq(stop[1], vim.NIL)
  eq(stop[2]:match("^terminal: cannot close fake's buffer: .*E11") ~= nil, true)
  -- The agent is stopped anyway.
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("wait(function() return not running(_G.job) end)"), true)
end

T["session"][":qa quits with an agent running"] = function()
  -- E947 would refuse :qa while a terminal job runs; check that it doesn't, and that
  -- VimLeavePre cleans up, on every Neovim version CI runs.
  local run = h.short_tmp_dir()
  local marker = vim.fs.joinpath(h.tmp_dir(), "not-quit")
  local script = vim.fs.joinpath(h.tmp_dir(), "script.lua")
  vim.fn.writefile({
    "vim.opt.rtp:prepend(vim.fn.getcwd())",
    "dofile('tests/helpers.lua').fake_agent({ cmd = { 'sh', '-c', 'cat' }, files = { 'f' } })",
    "local s = assert(require('duet.terminal').open('fake'))",
    "assert(vim.uv.fs_stat(s.run_dir .. '/f'))",
    "s:hide()",
    "vim.cmd('qa')",
    "vim.fn.writefile({}, " .. vim.inspect(marker) .. ")",
  }, script)
  local env = h.isolated_env(run)
  local result = vim
    .system({ vim.v.progpath, "--headless", "--clean", "-l", script }, { env = env, text = true })
    :wait(h.timeout(10000))
  eq({ result.code, vim.uv.fs_stat(marker) == nil }, { 0, true })
  eq(vim.fn.glob(vim.fs.joinpath(env.XDG_RUNTIME_DIR, "**", "duet", "*"), true, true), {})
end

T["session"]["glob characters in argv leave other buffers alone"] = function()
  fake("fake", { "sh", "-c", "cat # * ? [a] ~" })
  local user = child.lua([[
    local b = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(b, vim.fn.getcwd() .. "/notes.txt")
    return b
  ]])
  child.lua("assert(T.open())")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(...)", { user }), true)
  local leftovers = child.lua([[
    return vim.tbl_filter(function(b)
      return vim.startswith(vim.api.nvim_buf_get_name(b), "term://")
    end, vim.api.nvim_list_bufs())
  ]])
  eq(leftovers, {})
end

T["session"]["showing one session hides the other"] = function()
  fake("one", CAT)
  fake("two", CAT)
  local a = child.lua_get("T.open('one').id")
  local b = child.lua_get("T.open('two').id")
  eq(child.lua_get("T.get(...):is_visible()", { a }), false)
  eq(child.lua_get("T.get(...):is_visible()", { b }), true)
end

T["session"]["stop_all stops jobs and removes run dirs on VimLeavePre"] = function()
  fake("fake", CAT, { "mcp.json" })
  local job = child.lua_get("T.open().job")
  child.cmd("doautocmd VimLeavePre")
  eq(child.lua("local job = ...; return wait(function() return not running(job) end)", { job }), true)
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("#T.list()"), 0)
end

T["session"]["stop_all stops every session"] = function()
  fake("one", CAT, { "mcp.json" })
  fake("two", CAT, { "mcp.json" })
  fake("three", CAT, { "mcp.json" })
  local jobs = child.lua("return { T.open('one').job, T.open('two').job, T.open('three').job }")
  eq(#child.lua_get("run_entries()"), 3)
  child.cmd("doautocmd VimLeavePre")
  eq(
    child.lua(
      [[local jobs = ...
      return wait(function()
        return not (running(jobs[1]) or running(jobs[2]) or running(jobs[3]))
      end)]],
      { jobs }
    ),
    true
  )
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("#T.list()"), 0)
end

T["session"]["wiping the buffer forgets the session"] = function()
  fake("fake", CAT, { "mcp.json" })
  local s = child.lua("local s = T.open(); return { id = s.id, buf = s.buf, job = s.job }")
  child.cmd("bwipeout! " .. s.buf)
  eq(child.lua_get("T.get(...) == nil", { s.id }), true)
  eq(child.lua("local job = ...; return wait(function() return not running(job) end)", { s.job }), true)
  eq(child.lua_get("run_entries()"), {})
  child.lua("h.settle(100)")
  eq(child.lua_get("_G.notes"), {})
end

T["session"]["deleting or unloading the buffer forgets the session quietly"] = MiniTest.new_set({
  parametrize = { { "bdelete!" }, { "bunload!" }, { "bwipeout!" } },
})

T["session"]["deleting or unloading the buffer forgets the session quietly"]["%s"] = function(cmd)
  fake("fake", CAT, { "mcp.json" })
  local s = child.lua("local s = T.open(); return { id = s.id, buf = s.buf, job = s.job }")
  child.cmd(cmd .. " " .. s.buf)
  eq(child.lua("local job = ...; return wait(function() return not running(job) end)", { s.job }), true)
  child.lua("h.settle(100)")
  eq(child.lua_get("T.get(...) == nil", { s.id }), true)
  eq(child.lua_get("run_entries()"), {})
  eq(child.lua_get("_G.notes"), {})
end

T["ready lines"] = MiniTest.new_set()

-- Start an agent that prints "TOP", 80 more lines and "END", with an adapter whose
-- is_ready and read_input look for "TOP"; read_input records how many lines it got, in _G.got
-- (once per read of the screen: the core calls it on each read, is_ready only on some).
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
      is_ready = function(_, lines)
        return top(lines) ~= nil
      end,
      read_input = function(_, lines)
        table.insert(_G.got, #lines)
        return top(lines)
      end,
    })
    require("duet").setup({ agent = "tall" })
    if rows then
      vim.cmd(rows .. "split")
      opts.win = vim.api.nvim_get_current_win()
    end
    _G.s = assert(T.Session.new(require("duet.agents").get("tall"), opts))
    vim.fn.chansend(s.job, "\n")
    assert(wait(function() return text(s.id):find("END", 1, true) ~= nil end))
  ]],
    { opts, rows or false, script or false }
  )
end

T["ready lines"]["see the whole screen when it is taller than READY_LINES"] = function()
  child.o.lines = 120
  tall_output({})
  eq(child.lua_get("vim.api.nvim_win_get_height(s:window()) > 82"), true)
  eq(child.lua_get("{ s:is_ready(), s:input() }"), { true, "TOP" })
  eq(child.lua_get("_G.got"), { 82, 82 })
end

T["ready lines"]["are the screen's rows on a small screen, not the scrollback above"] = function()
  tall_output({}, 20)
  eq(child.lua_get("vim.api.nvim_win_get_height(s:window())"), 20)
  eq(child.lua_get("{ s:is_ready(), s:input() == nil }"), { false, true })
  -- The 20 rows of the screen, less the blank row under END.
  eq(child.lua_get("_G.got"), { 19, 19 })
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
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 62 })
end

T["ready lines"]["take the height the terminal had when it was hidden"] = function()
  child.o.lines = 120
  tall_output({})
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
  child.lua("vim.api.nvim_win_set_height(s:window(), 60); s:is_ready()")
  eq(child.lua_get("{ s.rows, _G.got[#_G.got] }"), { 20, 0 })
  eq(child.lua_get("wait(function() s:is_ready(); return s.rows == 60 end)"), true)
end

T["ready lines"]["leave out Neovim's autocmd window"] = function()
  child.o.lines = 120
  tall_output({})
  eq(child.lua_get("s:is_ready()"), true)
  child.lua("s:hide()")
  eq(child.lua_get("vim.api.nvim_buf_call(s.buf, function() return s:is_ready() end)"), true)
  eq(child.lua_get("s:is_ready()"), true)
  eq(child.lua_get("_G.got"), { 82, 82, 82 })
end

T["ready lines"]["take the layout's height for a terminal never shown"] = function()
  child.o.lines = 120
  tall_output({ hidden = true })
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
  eq(child.lua_get("{ s:is_ready(), _G.got[1] > 0 }"), { false, true })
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
  eq(child.lua_get("s:read()"), { ready = true, input = "> box" })
  eq(child.lua_get("{ _G.ttys, #_G.calls, _G.calls[1][1] }"), { 1, 1, "READY" })
  eq(child.lua_get("{ s:is_ready(), s:input(), _G.ttys, #_G.calls }"), { true, "> box", 3, 3 })
end

T["readiness"]["read() calls is_ready and read_input on one snapshot"] = function()
  ready_agent([[
    _G.calls = {}
    return {
      is_ready = function(_, lines)
        table.insert(_G.calls, { "is_ready", lines })
        return false
      end,
      read_input = function(_, lines)
        table.insert(_G.calls, { "read_input", lines })
        return "> box"
      end,
    }
  ]])
  eq(child.lua_get("s:read()"), { ready = false, input = "> box", reason = "is_ready returned false" })
  eq(child.lua_get("_G.ttys"), 1)
  eq(child.lua_get("{ _G.calls[1][1], _G.calls[2][1], vim.deep_equal(_G.calls[1][2], _G.calls[2][2]) }"), {
    "is_ready",
    "read_input",
    true,
  })
end

T["readiness"]["read() reports a bad adapter"] = MiniTest.new_set({
  parametrize = {
    { "read_screen fails", "read_screen = function() error('boom') end", "screen read_screen failed: .*boom$" },
    {
      "read_screen returns no table",
      "read_screen = function() return 'yes' end",
      "screen read_screen returned string, not a table$",
    },
    { "is_ready fails", "is_ready = function() error('boom') end", "screen is_ready failed: .*boom$" },
  },
})

T["readiness"]["read() reports a bad adapter"]["%s"] = function(_, method, want)
  ready_agent(("return { %s }"):format(method))
  local got = child.lua_get("{ s:read() }")
  eq({ got[1], got[2]:match("^terminal: " .. want) ~= nil }, { vim.NIL, true })
end

T["readiness"]["read() doesn't read the screen of an adapter without screen methods"] = function()
  ready_agent("return {}")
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

T["readiness"]["a legacy read_input that fails leaves the state"] = function()
  ready_agent([[
    return {
      is_ready = function() return true end,
      read_input = function() error("boom") end,
    }
  ]])
  local got = child.lua_get("{ s:read(), s:input() }")
  eq(got[1].ready, true)
  eq(got[1].input_err:match("^terminal: screen read_input failed: .*boom$") ~= nil, true)
  eq(got[2], vim.NIL)
end

T["readiness"]["input() reads a legacy box when is_ready fails"] = function()
  ready_agent([[
    return {
      is_ready = function() error("boom") end,
      read_input = function() return "> box" end,
    }
  ]])
  eq(child.lua_get("{ s:input(), _G.ttys }"), { "> box", 1 })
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
    return { T.layout_size(c.layout, c, { columns = vim.o.columns, lines = lines }) }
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
    child.lua_get("{ vim.api.nvim_win_is_valid(float), s:is_visible(), s.start_float == float }"),
    { true, false, true }
  )
  child.lua("_G.refuse = false")
  eq(child.lua_get("wait(function() return #vim.fn.win_findbuf(s.buf) == 0 end)"), true)
  eq(child.lua_get("s.start_float"), vim.NIL)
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
  eq(child.lua_get("{ s.start_float, running(s.job) }"), { vim.NIL, true })
end

-- A timeout keeps the agent pending (#167), but no later report comes: the float still
-- closes, once it can be.
T["hidden start"]["a watch timeout still closes the float, later if it must"] = function()
  refused_float()
  child.lua("report('timeout')")
  eq(child.lua_get("{ vim.api.nvim_win_is_valid(float), s.exec_pending }"), { true, true })
  child.lua("_G.refuse = false")
  eq(child.lua_get("wait(function() return #vim.fn.win_findbuf(s.buf) == 0 end)"), true)
  eq(child.lua_get("{ s.start_float, s.exec_pending, running(s.job) }"), { vim.NIL, true, true })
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
  eq(child.lua_get("{ s.rows == nil, running(s.job), s:is_visible() }"), { true, true, false })
  eq(child.lua_get("s:is_ready()"), false)
  -- The autocmd window's 5-row screen (its pty's), less the blank row under END.
  eq(child.lua_get("_G.got"), { 4 })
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

T["session_of() and layout_of()"] = MiniTest.new_set()

T["session_of() and layout_of()"]["tell a duet terminal and its window from others"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right" } })
  local info = child.lua([[
    local code_win, code_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    -- A terminal that is not duet's, with a plain `sh` rather than the user's $SHELL.
    local other_term = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_call(other_term, function()
      vim.fn.jobstart({ "sh", "-c", "sleep 30" }, { term = true })
    end)
    local s = assert(T.open())
    local win = s:window()
    return {
      by_buf = T.session_of(s.buf) == s,
      current = vim.api.nvim_get_current_win() == win and T.session_of(0) == s,
      code = T.session_of(code_buf),
      other_term = T.session_of(other_term),
      layout = T.layout_of(win),
      current_layout = T.layout_of(0),
      code_layout = T.layout_of(code_win),
    }
  ]])
  eq(info, { by_buf = true, current = true, layout = "right", current_layout = "right" })
end

T["session_of() and layout_of()"]["a float has the float layout; no session gives nil"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  local info = child.lua([[
    local s = assert(T.open())
    local layout = T.layout_of(s:window())
    -- A buffer that claims a session duet does not have, e.g. one left after it ended.
    local stale = vim.api.nvim_create_buf(false, true)
    vim.b[stale].duet_session = "no-such-session"
    local wiped = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_delete(wiped, { force = true })
    local closed = vim.api.nvim_open_win(stale, false, { split = "below" })
    vim.api.nvim_win_close(closed, true)
    return {
      layout = layout,
      stale = T.session_of(stale),
      wiped = T.session_of(wiped),
      closed = T.layout_of(closed),
      live = T.session_of(s.buf) == s,
    }
  ]])
  eq(info, { layout = "float", live = true })
end

T["current()"] = MiniTest.new_set()

T["current()"]["follows the project root"] = function()
  fake("fake", CAT)
  local a, b = h.tmp_dir(), h.tmp_dir()
  child.cmd("cd " .. a)
  local id_a = child.lua_get("T.open().id")
  eq(child.lua_get("T.get(...).root", { id_a }), a)
  child.lua("T.get(...):hide()", { id_a })
  child.cmd("cd " .. b)
  eq(child.lua_get("T.current() == nil"), true)
  child.cmd("cd " .. a)
  eq(child.lua_get("T.current().id"), id_a)
end

T["current()"]["uses the git root"] = function()
  local repo = h.tmp_git_repo({ ["sub/file.txt"] = "x" })
  fake("fake", CAT)
  child.cmd("cd " .. vim.fs.joinpath(repo, "sub"))
  eq(child.lua_get("T.open().root"), repo)
end

T["current()"]["prefers the session in the current buffer, then the most recent"] = function()
  fake("one", CAT)
  fake("two", CAT)
  local a = child.lua_get("T.open('one').id")
  local b = child.lua_get("T.open('two').id")
  child.cmd("wincmd p")
  eq(child.lua_get("T.current().id"), b)
  child.lua("T.get(...):focus()", { a })
  eq(child.lua_get("T.current().id"), a)
end

T["commands"] = MiniTest.new_set()

T["commands"][":Duet toggles the same session"] = function()
  fake("fake", CAT)
  child.cmd("Duet")
  local id = child.lua_get("T.current().id")
  eq(child.lua_get("T.current():is_visible()"), true)
  child.cmd("Duet")
  eq(child.lua_get("T.current():is_visible()"), false)
  child.cmd("Duet toggle")
  eq(child.lua_get("T.current().id"), id)
  eq(child.lua_get("T.current():is_visible()"), true)
end

T["commands"][":Duet open, close and :Duet! close"] = function()
  fake("fake", CAT, { "mcp.json" })
  fake("other", CAT)
  child.cmd("Duet open fake")
  local s = child.lua("local s = T.current(); return { id = s.id, job = s.job, name = s.agent.name }")
  eq(s.name, "fake")
  child.cmd("Duet close")
  eq(child.lua_get("T.get(...):is_visible()", { s.id }), false)
  eq(child.lua_get("running(...)", { s.job }), true)
  child.cmd("Duet! close")
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("run_entries()"), {})
end

T["commands"][":Duet! close {agent} stops that agent"] = function()
  fake("one", CAT)
  fake("two", CAT)
  local one = child.lua_get("T.open('one').job")
  local two = child.lua_get("T.open('two').job")
  child.cmd("Duet! close one")
  eq(child.lua_get("T.find('one', T.root()) == nil"), true)
  eq(child.lua_get("running(...)", { two }), true)
  eq(child.lua("local job = ...; return wait(function() return not running(job) end)", { one }), true)
  child.cmd("Duet close nope")
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] terminal: no nope session for this project")
  eq(child.fn.getcompletion("Duet close o", "cmdline"), { "one" })
end

T["commands"][":Duet restart"] = function()
  fake("fake", CAT)
  child.cmd("Duet restart")
  local first = child.lua_get("T.current().id")
  child.cmd("Duet restart")
  local second = child.lua_get("T.current().id")
  eq(first ~= second, true)
  eq(child.lua_get("#T.list()"), 1)
end

T["commands"]["reports an unknown agent"] = function()
  fake("fake", CAT)
  child.cmd("Duet open nope")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].msg:match("unknown agent 'nope'") ~= nil, true)
  eq(notes[1].level, vim.log.levels.ERROR)
end

T["commands"]["complete agent names"] = function()
  fake("fake", CAT)
  eq(child.fn.getcompletion("Duet open f", "cmdline"), { "fake" })
  eq(child.fn.getcompletion("Duet toggle fake ", "cmdline"), {})
end

T["layout"] = MiniTest.new_set()

T["layout"]["the default is an 80-column panel on the right"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    local wo = vim.wo[win]
    local pos = vim.api.nvim_win_get_position(win)
    return {
      relative = vim.api.nvim_win_get_config(win).relative,
      width = vim.api.nvim_win_get_width(win),
      right_edge = pos[2] + vim.api.nvim_win_get_width(win) == vim.o.columns,
      full_height = vim.api.nvim_win_get_height(win) == vim.o.lines - vim.o.cmdheight - 1,
      top = pos[1],
      opts = {
        winfixwidth = wo.winfixwidth, wrap = wo.wrap, list = wo.list, number = wo.number,
        relativenumber = wo.relativenumber, signcolumn = wo.signcolumn, cursorline = wo.cursorline,
        colorcolumn = wo.colorcolumn, statuscolumn = wo.statuscolumn,
      },
    }
  ]])
  eq(info.relative, "")
  eq(info.width, 80)
  eq({ info.right_edge, info.full_height, info.top }, { true, true, 0 })
  eq(info.opts, {
    winfixwidth = true,
    wrap = false,
    list = false,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    cursorline = false,
    colorcolumn = "",
    statuscolumn = "",
  })
end

T["layout"]["the panel is full height with other splits open"] = function()
  fake("fake", CAT)
  child.cmd("split | vsplit")
  local info = child.lua([[
    local win = T.open():window()
    return {
      height = vim.api.nvim_win_get_height(win), lines = vim.o.lines - vim.o.cmdheight - 1,
      right_edge = vim.api.nvim_win_get_position(win)[2] + vim.api.nvim_win_get_width(win) == vim.o.columns,
    }
  ]])
  eq(info.height, info.lines)
  eq(info.right_edge, true)
end

T["layout"]["show() leaves the cursor, open() moves it"] = function()
  fake("fake", CAT)
  local info = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = assert(T.open())
    s:hide()
    vim.api.nvim_set_current_win(code)
    local win = assert(s:show())
    local after_show = vim.api.nvim_get_current_win()
    s:hide()
    T.open()
    return { show_kept = after_show == code, open_moved = vim.api.nvim_get_current_win() == s:window() }
  ]])
  eq(info, { show_kept = true, open_moved = true })
end

T["layout"]["window options stay with the terminal buffer"] = function()
  fake("fake", CAT)
  child.lua("vim.o.wrap = true; vim.o.list = true; vim.o.cursorline = true; vim.o.colorcolumn = '80'")
  local info = child.lua([[
    local win = T.open():window()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_win_set_buf(win, other)
    local wo = vim.wo[win]
    return { wrap = wo.wrap, list = wo.list, cursorline = wo.cursorline, colorcolumn = wo.colorcolumn }
  ]])
  eq(info, { wrap = true, list = true, cursorline = true, colorcolumn = "80" })
end

T["layout"]["a float is still available"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  eq(child.lua_get("vim.api.nvim_win_get_config(T.open():window()).relative"), "editor")
end

T["layout"]["opens a split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 30 } } })
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    return {
      relative = vim.api.nvim_win_get_config(win).relative,
      width = vim.api.nvim_win_get_width(win),
      col = vim.api.nvim_win_get_position(win)[2],
      fix = vim.wo[win].winfixwidth, number = vim.wo[win].number,
    }
  ]])
  eq(info.relative, "")
  eq(info.width, 30)
  eq(info.col > 0, true)
  eq({ info.fix, info.number }, { true, false })
end

T["layout"]["restart keeps the terminal's window options"] = MiniTest.new_set({
  parametrize = { { "right" }, { "float" } },
})

T["layout"]["restart keeps the terminal's window options"]["%s"] = function(layout)
  fake("fake", CAT, {}, { terminal = { layout = layout } })
  -- Neovim's own TermOpen autocmd turns off number and signcolumn for new terminals, but
  -- not spell, and users can remove that autocmd.
  child.lua("vim.o.number = true; vim.o.signcolumn = 'yes'; vim.o.spell = true")
  local info = child.lua([[
    local s = T.open()
    local win = s:window()
    local new = assert(T.restart())
    return {
      same = new:window() == win,
      number = vim.wo[win].number, signcolumn = vim.wo[win].signcolumn, spell = vim.wo[win].spell,
      fix = vim.wo[win].winfixwidth,
    }
  ]])
  eq(info.same, true)
  eq({ info.number, info.signcolumn, info.spell }, { false, "no", false })
  eq(info.fix, layout == "right")
end

T["layout"]["resizing the editor resizes fractional splits and keeps hand sizes"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 0.5 } } })
  local widths = child.lua([[
    local s = T.open()
    local win = s:window()
    vim.o.columns = 120
    vim.cmd("doautocmd VimResized")
    local fraction = vim.api.nvim_win_get_width(win)
    require("duet").setup({ agent = "fake", terminal = { layout = "right", split = { width = 30 } } })
    return fraction
  ]])
  -- A separate call, so WinResized sees the resize by hand before the editor resize.
  child.lua("vim.api.nvim_win_set_width(T.current():window(), 40)")
  local absolute = child.lua([[
    vim.o.columns = 100
    vim.cmd("doautocmd VimResized")
    return vim.api.nvim_win_get_width(T.current():window())
  ]])
  eq({ widths, absolute }, { 60, 40 })
end

T["layout"]["the default panel leaves room for code on an 80-column editor"] = function()
  fake("fake", CAT)
  child.o.columns = 80
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    return { panel = vim.api.nvim_win_get_width(s:window()), code = vim.api.nvim_win_get_width(code) }
  ]])
  eq(widths, { panel = 59, code = 20 })
end

T["layout"]["shrinking the editor shrinks an absolute split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    local win = s:window()
    local function sizes()
      return { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_width(code) }
    end
    local out = { open = sizes() }
    vim.o.columns = 90
    vim.cmd("doautocmd VimResized")
    out.shrunk = sizes()
    vim.o.columns = 200
    vim.cmd("doautocmd VimResized")
    out.grown = sizes()
    return out
  ]])
  eq(widths, { open = { 80, 119 }, shrunk = { 69, 20 }, grown = { 80, 119 } })
end

T["layout"]["a split resized by hand keeps its size until it no longer fits"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.lua("_G.win = T.open():window()")
  -- A separate call, so WinResized sees the resize by hand before the editor resizes.
  child.lua("vim.api.nvim_win_set_width(win, 40)")
  local widths = {}
  for _, columns in ipairs({ 100, 200, 50, 200 }) do
    child.o.columns = columns
    widths[#widths + 1] = child.lua_get("vim.api.nvim_win_get_width(win)")
  end
  eq(widths, { 40, 40, 29, 40 })
end

-- Ways a split goes and comes back: { name, code run with the session `s` }. `s` is the
-- session shown afterwards.
local SHOWN_AGAIN = {
  { "hide and show", "assert(s:hide()); assert(s:show())" },
  { "restart while shown", "_G.s = assert(s:restart())" },
  { "restart while hidden", "assert(s:hide()); _G.s = assert(s:restart()); assert(s:show())" },
}

T["layout"]["a split resized by hand keeps its size when"] = MiniTest.new_set({
  parametrize = {
    { "right, " .. SHOWN_AGAIN[1][1], "right", SHOWN_AGAIN[1][2] },
    { "bottom, " .. SHOWN_AGAIN[1][1], "bottom", SHOWN_AGAIN[1][2] },
    { "right, " .. SHOWN_AGAIN[2][1], "right", SHOWN_AGAIN[2][2] },
    { "right, " .. SHOWN_AGAIN[3][1], "right", SHOWN_AGAIN[3][2] },
  },
})

T["layout"]["a split resized by hand keeps its size when"]["%s"] = function(_, where, again)
  fake("fake", CAT, {}, { terminal = { layout = where, split = { width = 80, height = 20 } } })
  local get = where == "bottom" and "vim.api.nvim_win_get_height(s:window())"
    or "vim.api.nvim_win_get_width(s:window())"
  local set = where == "bottom" and "nvim_win_set_height" or "nvim_win_set_width"
  child.lua("_G.s = T.open()")
  -- A separate call, so WinResized sees the resize by hand.
  child.lua(("vim.api.%s(s:window(), 10)"):format(set))
  child.lua(again)
  eq(child.lua_get(get), 10)
  -- It is still the size the split keeps: it grows back to it, not to the configured one.
  child.o.columns, child.o.lines = 100, 30
  child.o.columns, child.o.lines = 200, 50
  eq(child.lua_get(get), 10)
end

T["layout"]["a hand size kept across hide and show gives way to"] = MiniTest.new_set({
  parametrize = {
    { "a new size", { layout = "right", split = { width = 60 } }, "vim.api.nvim_win_get_width(s:window())", 60 },
    {
      "a layout on the other axis",
      { layout = "bottom", split = { height = 15 } },
      "vim.api.nvim_win_get_height(s:window())",
      15,
    },
  },
})

T["layout"]["a hand size kept across hide and show gives way to"]["%s"] = function(_, terminal, get, size)
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80, height = 15 } } })
  child.lua("_G.s = T.open()")
  child.lua("vim.api.nvim_win_set_width(s:window(), 30)")
  child.lua("assert(s:hide())")
  child.lua("require('duet').setup(...)", { { agent = "fake", terminal = terminal } })
  child.lua("assert(s:show())")
  eq(child.lua_get(get), size)
end

T["layout"]["a hand size dropped by setup() does not come back with the old size"] = function()
  fake("fake", CAT, {}, { terminal = { split = { width = 80 } } })
  child.lua("_G.s = T.open()")
  child.lua("vim.api.nvim_win_set_width(s:window(), 30)")
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 60 } } })]])
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(child.lua_get("vim.api.nvim_win_get_width(s:window())"), 60)
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 80 } } })]])
  child.lua("assert(s:hide()); assert(s:show())")
  eq(child.lua_get("vim.api.nvim_win_get_width(s:window())"), 80)
end

T["layout"]["splits of one terminal in two tabs keep their own hand sizes"] = function()
  fake("fake", CAT)
  child.lua("_G.s = T.open(); _G.one = s:window()")
  child.lua("vim.api.nvim_win_set_width(one, 40)")
  -- A split opened in a new tab starts from the last hand size.
  child.lua("vim.cmd('tabnew'); assert(s:show()); _G.two = s:window()")
  eq(child.lua_get("vim.api.nvim_win_get_width(two)"), 40)
  child.lua("vim.api.nvim_win_set_width(two, 100)")
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(one), vim.api.nvim_win_get_width(two) }"), { 40, 100 })
end

T["layout"]["a split Neovim shrinks by itself grows back"] = MiniTest.new_set({
  parametrize = {
    { "min_code_width = 0", { split = { width = 80, min_code_width = 0 } }, "", 50 },
    { "winminwidth above min_code_width", {}, "vim.o.winwidth = 30; vim.o.winminwidth = 30", 90 },
  },
})

T["layout"]["a split Neovim shrinks by itself grows back"]["%s"] = function(_, terminal, setup, small)
  fake("fake", CAT, {}, { terminal = terminal })
  child.lua(setup)
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.o.columns = small
  local shrunk = child.lua_get("{ vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_width(code) }")
  child.o.columns = 200
  eq(shrunk[1] < 80, true)
  eq(shrunk[1] + shrunk[2] + 1, small)
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["restarting in a window of the user's does not make it a split"] = function()
  fake("fake", CAT)
  child.lua([[
    _G.left = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    _G.right = vim.api.nvim_get_current_win()
    local s = T.open()
    local buf = s.buf
    s:hide()
    vim.api.nvim_win_set_buf(left, buf)
    assert(T.restart())
  ]])
  local info = child.lua_get([[{
    layout = vim.w[left].duet_layout or false,
    fix = vim.wo[left].winfixwidth,
    terminal = vim.api.nvim_win_get_buf(left) == T.current().buf,
  }]])
  eq(info, { layout = false, fix = false, terminal = true })
  -- duet does not size the window as a panel, so the other one is not squeezed.
  child.o.columns = 150
  eq(child.lua_get("vim.api.nvim_win_get_width(left) ~= 80"), true)
  child.o.columns = 60
  eq(child.lua_get("vim.api.nvim_win_get_width(right) > 1"), true)
end

T["layout"]["a window the terminal left is not a split any more"] = function()
  fake("fake", CAT)
  -- open() focuses the panel, so :only leaves it as the tab's last window, and hiding the
  -- session puts another buffer in it instead of closing it.
  child.lua([[
    local s = T.open()
    _G.win, _G.buf = s:window(), s.buf
    vim.cmd("only")
    assert(s:hide())
  ]])
  eq(
    child.lua_get([[{
      valid = vim.api.nvim_win_is_valid(win),
      layout = vim.w[win].duet_layout or false,
      fix = vim.wo[win].winfixwidth,
    }]]),
    { valid = true, layout = false, fix = false }
  )
  child.lua("vim.cmd('vsplit')")
  eq(child.lua_get("hand(win) or false"), false)
  -- Shown there again and restarted, it is not sized as a panel.
  child.lua("vim.api.nvim_win_set_buf(win, buf); assert(T.restart())")
  eq(child.lua_get("{ vim.w[win].duet_layout or false, vim.wo[win].winfixwidth }"), { false, false })
  child.o.columns = 150
  eq(child.lua_get("vim.api.nvim_win_get_width(win) ~= 80"), true)
end

T["layout"]["a window enlarged on enter is not a hand size"] = MiniTest.new_set({
  parametrize = {
    { "defaults on a narrow editor", {}, 30 },
    { "min_code_width below winwidth", { split = { min_code_width = 10 } }, 100 },
  },
})

T["layout"]["a window enlarged on enter is not a hand size"]["%s"] = function(_, terminal, columns)
  fake("fake", CAT, {}, { terminal = terminal })
  child.o.columns = columns
  -- open() focuses the panel; moving back makes Neovim widen the code to 'winwidth'.
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window enlarged on enter, then left in the same command, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- One call, like `:wincmd h | wincmd p`: Neovim widens the code to 'winwidth', then the
  -- panel, which needs no enlargement, is entered before the WinResized.
  child.lua("vim.api.nvim_set_current_win(code); vim.api.nvim_set_current_win(win)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window entered from an autocmd, with no WinEnter, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- An autocmd that is not nested enters the code window: no WinEnter comes, and Neovim still
  -- widens it to 'winwidth'.
  child.lua([[
    _G.entered = 0
    vim.api.nvim_create_autocmd("WinEnter", { callback = function() _G.entered = _G.entered + 1 end })
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetTestEnter",
      callback = function()
        vim.api.nvim_set_current_win(code)
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "DuetTestEnter" })
  ]])
  eq(
    child.lua_get("{ _G.entered, vim.api.nvim_get_current_win() == code, vim.api.nvim_win_get_width(code) }"),
    { 0, true, 20 }
  )
  eq(child.lua_get("hand(win) or false"), false)
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["a window entered from an autocmd, then left with a WinEnter, is not a hand size"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- One call: an autocmd that is not nested enters the code window, which Neovim widens, then
  -- the panel is entered with a WinEnter before the WinResized.
  child.lua([[
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetTestEnter",
      callback = function()
        vim.api.nvim_set_current_win(code)
      end,
    })
    vim.api.nvim_exec_autocmds("User", { pattern = "DuetTestEnter" })
    vim.api.nvim_set_current_win(win)
  ]])
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 20, false })
  child.o.columns = 200
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 80)
end

T["layout"]["the buffer of a session duet let go of gets no hand size"] = function()
  fake("fake", CAT)
  -- The stop fails to wipe the buffer (as E11 does in the command-line window), and so does
  -- the one retry it makes on the next turn, so it survives its session; the panel shows
  -- another buffer meanwhile, so it stays open. The buffer is shown again after the retry,
  -- which would close the windows that show it.
  child.lua([[
    local s = T.open()
    _G.win, _G.buf = s:window(), s.buf
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
    local delete = vim.api.nvim_buf_delete
    vim.api.nvim_buf_delete = function() error("E11: Invalid in command-line window") end
    T.close({ stop = true })
    -- Scheduled after the retry, so it runs once that has failed.
    vim.schedule(function()
      vim.api.nvim_buf_delete = delete
      vim.api.nvim_win_set_buf(win, buf)
      _G.shown = true
    end)
  ]])
  child.lua("wait(function() return _G.shown end)")
  eq(child.lua_get("{ #T.list(), T.session_of(buf) or false, vim.w[win].duet_layout }"), { 0, false, "right" })
  -- A separate call, so WinResized sees the resize.
  child.lua("vim.api.nvim_win_set_width(win, 50)")
  eq(child.lua_get("{ hand(win) or false, vim.b[buf].duet_hand or false }"), { false, false })
end

T["layout"]["a resize by hand after an enlargement is still noticed"] = function()
  fake("fake", CAT)
  child.o.columns = 30
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- Neovim widens the code to 'winwidth' and takes the columns from the panel.
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }"), { 9, false })
  child.lua("vim.api.nvim_win_set_width(win, 5)")
  eq(child.lua_get("hand(win) or false"), 5)
end

T["layout"]["a resize by hand after an enlargement Neovim did not make is noticed"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  -- The code window is narrower than 'winwidth', but already as wide as the editor: Neovim
  -- can't widen it, so no WinResized follows the WinEnter.
  child.lua("vim.api.nvim_set_current_win(code)")
  eq(child.lua_get("{ vim.api.nvim_win_get_width(code), hand(win) or false }"), { 80, false })
  child.lua("vim.api.nvim_win_set_height(win, 5)")
  eq(child.lua_get("hand(win) or false"), 5)
end

T["layout"]["a resize by hand right after entering a window Neovim does not enlarge is noticed"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("_G.taller = vim.api.nvim_win_get_height(win) + 3")
  -- One call: no SafeState comes between entering the code window and the resize, and the
  -- code window gets lower, not wider.
  child.lua("vim.api.nvim_set_current_win(code); vim.api.nvim_win_set_height(win, taller)")
  eq(child.lua_get("hand(win) == taller"), true)
end

T["layout"]["a window entered for its width that grows taller by hand is not enlarged"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  child.o.columns = 80
  child.o.winwidth = 100
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
  child.lua("_G.lower = vim.api.nvim_win_get_height(win) - 3")
  -- One call: Neovim was to widen the code window, which can't grow wider; it grows taller
  -- by hand, and the split gets lower.
  child.lua("vim.api.nvim_set_current_win(code); vim.cmd('resize +3')")
  eq(child.lua_get("{ vim.api.nvim_win_get_height(win) == lower, hand(win) == lower }"), { true, true })
end

T["layout"]["restarting in a sidebar of the user's keeps its fixed width"] = function()
  fake("fake", CAT)
  child.lua([[
    vim.cmd("vsplit")
    _G.side = vim.api.nvim_get_current_win()
    vim.wo[side].winfixwidth = true
    local s = T.open()
    local buf = s.buf
    s:hide()
    vim.api.nvim_win_set_buf(side, buf)
    assert(T.restart())
  ]])
  eq(child.lua_get("{ vim.wo[side].winfixwidth, vim.w[side].duet_layout or false }"), { true, false })
end

T["layout"]["a panel showing another buffer is not tracked"] = function()
  fake("fake", CAT)
  child.lua("_G.win = T.open():window(); vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))")
  -- A separate call, so WinResized sees the resize.
  child.lua("vim.api.nvim_win_set_width(win, 50)")
  eq(child.lua_get("hand(win) or false"), false)
end

T["layout"]["a split in another tab follows editor resizes"] = function()
  fake("fake", CAT)
  child.lua("_G.win = T.open():window(); vim.cmd('tabnew')")
  child.o.columns = 90
  child.lua("vim.cmd('tabprevious')")
  local shrunk = child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }")
  child.lua("vim.cmd('tabnext')")
  child.o.columns = 200
  child.lua("vim.cmd('tabprevious')")
  local grown = child.lua_get("{ vim.api.nvim_win_get_width(win), hand(win) or false }")
  eq({ shrunk, grown }, { { 69, false }, { 80, false } })
end

T["layout"]["a hand size gives way to a size set with setup()"] = MiniTest.new_set({
  parametrize = { { "from a fraction", 0.5 }, { "from an absolute size", 80 } },
})

T["layout"]["a hand size gives way to a size set with setup()"]["%s"] = function(_, width)
  fake("fake", CAT, {}, { terminal = { split = { width = width } } })
  child.lua("_G.win = T.open():window()")
  -- A separate call, so WinResized sees the resize by hand before the editor resizes.
  child.lua("vim.api.nvim_win_set_width(win, 30)")
  child.lua([[require("duet").setup({ agent = "fake", terminal = { split = { width = 100 } } })]])
  child.o.columns = 199
  eq(child.lua_get("vim.api.nvim_win_get_width(win)"), 100)
end

T["layout"]["a tiny editor shares its width with the panel"] = function()
  fake("fake", CAT)
  child.o.columns = 20
  local widths = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    return { panel = vim.api.nvim_win_get_width(s:window()), code = vim.api.nvim_win_get_width(code) }
  ]])
  eq(widths, { panel = 9, code = 10 })
end

T["layout"]["shrinking the editor shrinks an absolute bottom split"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom", split = { height = 30 } } })
  local info = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local s = T.open()
    local win = s:window()
    vim.o.lines = 20
    vim.cmd("doautocmd VimResized")
    return { panel = vim.api.nvim_win_get_height(win), code = vim.api.nvim_win_get_height(code) }
  ]])
  eq(info.code >= 5, true)
  eq(info.panel, child.lua_get("vim.o.lines - vim.o.cmdheight - 1") - 5 - 1)
end

T["layout"]["resizing keeps a float's own border"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  local cfg = child.lua([[
    local s = T.open()
    require("duet").setup({
      agent = "fake",
      terminal = { layout = "float", float = { width = 1, height = 1, border = "rounded" } },
    })
    vim.cmd("doautocmd VimResized")
    local c = vim.api.nvim_win_get_config(s:window())
    return { width = c.width, col = c.col }
  ]])
  eq(cfg, { width = child.o.columns, col = 0 })
end

T["layout"]["a float stays below the tabline"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  child.o.showtabline = 2
  local row = child.lua("local s = T.open(); return vim.api.nvim_win_get_position(s:window())[1]")
  eq(row, 1)
end

T["layout"]["a float moves below a tabline that appears"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float", float = { width = 1, height = 1, border = "none" } } })
  child.lua("_G.win = T.open():window()")
  local before = child.lua_get("vim.api.nvim_win_get_position(win)[1]")
  child.lua("vim.cmd('tabnew')")
  child.lua("vim.cmd('tabprevious')")
  eq({ before, child.lua_get("vim.api.nvim_win_get_position(win)[1]") }, { 0, 1 })
end

T["layout"]["switching sessions gives the new split its full size"] = function()
  fake("one", CAT)
  fake("two", CAT)
  child.o.columns = 120
  -- The new split opens beside the old one, so it gets only what 'winminwidth' leaves.
  child.lua("vim.o.winwidth = 30; vim.o.winminwidth = 30")
  child.lua("_G.code = vim.api.nvim_get_current_win(); assert(T.open('one'))")
  child.lua("_G.win = assert(T.open('two')):window()")
  local function sizes()
    return child.lua_get([[{
      panel = vim.api.nvim_win_get_width(win),
      code = vim.api.nvim_win_get_width(code),
      hand = hand(win) or false,
    }]])
  end
  eq(sizes(), { panel = 80, code = 39, hand = false })
  child.lua("vim.cmd('doautocmd VimResized')")
  eq(sizes(), { panel = 80, code = 39, hand = false })
end

-- Issue #215: the closed split's columns, and those the new split takes as it grows, are
-- shared among the windows beside it, not given to or taken from the one next to it only.
-- The code is about twice as wide as the document; with 'equalalways', closing the old split
-- makes them equal before duet shares the room.
T["layout"]["switching sessions keeps the shares of the windows beside the split"] = MiniTest.new_set({
  parametrize = { { "right", true }, { "right", false }, { "left", true }, { "left", false } },
})
T["layout"]["switching sessions keeps the shares of the windows beside the split"]["%s, 'equalalways' %s"] = function(
  side,
  equalalways
)
  fake("one", CAT, {}, { terminal = { layout = side, split = { width = 80 } } })
  fake("two", CAT, {}, { terminal = { layout = side, split = { width = 80 } } })
  child.o.columns = 200
  child.o.equalalways = equalalways
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow vnew')
    _G.doc = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_width(code, 133)
  ]])
  local opened = child.lua([[
    _G.one = assert(T.open('one'))
    return vim.tbl_map(vim.api.nvim_win_get_width, { code, doc })
  ]])
  local sizes = child.lua([[
    local two = assert(T.open('two'))
    return {
      one = one:is_visible(),
      widths = vim.tbl_map(vim.api.nvim_win_get_width, { code, doc, two:window() }),
    }
  ]])
  -- 200 columns: the terminal's 80, two separators, 118 shared 133 to 66.
  eq(opened, { 79, 39 })
  eq(sizes, { one = false, widths = { 79, 39, 80 } })
end

-- Changes that take lines from the windows without resizing the editor: { name, change, undo }.
-- Each runs in its own call, so WinResized sees what it did. `laststatus` starts at 0.
local LINES_TAKEN = {
  { "a tab page", { "vim.cmd('tabnew')", "vim.cmd('tabprevious')" }, { "vim.cmd('tabnext')", "vim.cmd('tabclose')" } },
  { "showtabline", { "vim.o.showtabline = 2" }, { "vim.o.showtabline = 1" } },
  { "cmdheight", { "vim.o.cmdheight = 2" }, { "vim.o.cmdheight = 1" } },
  { "laststatus", { "vim.o.laststatus = 2" }, { "vim.o.laststatus = 0" } },
}

-- A bottom split on a 41-line editor, with the tabline shown only for 2+ tabs and no status
-- line for the last window.
local function open_bottom(split)
  fake("fake", CAT, {}, { terminal = { layout = "bottom", split = split } })
  child.o.lines = 41
  child.lua("vim.o.showtabline = 1; vim.o.laststatus = 0")
  child.lua("_G.code = vim.api.nvim_get_current_win(); _G.win = T.open():window()")
end

local function run_all(calls)
  for _, call in ipairs(calls) do
    child.lua(call)
  end
end

T["layout"]["the code keeps min_code_height when lines are taken"] = MiniTest.new_set({ parametrize = LINES_TAKEN })

T["layout"]["the code keeps min_code_height when lines are taken"]["%s"] = function(_, change, undo)
  -- An absolute height too large for the editor is capped: the code gets exactly 5 lines.
  open_bottom({ height = 100 })
  local function sizes()
    return child.lua_get("{ vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_height(code) }")
  end
  local opened = sizes()
  run_all(change)
  local taken = sizes()
  run_all(undo)
  eq({ opened[2], taken[2], sizes() }, { 5, 5, opened })
  eq(taken[1] < opened[1], true)
  eq(child.lua_get("hand(win) or false"), false)
end

T["layout"]["a hand size survives lines being taken"] = MiniTest.new_set({ parametrize = LINES_TAKEN })

T["layout"]["a hand size survives lines being taken"]["%s"] = function(_, change, undo)
  -- With no minimum, the split can take every line but the code's 'winminheight'.
  open_bottom({ height = 10, min_code_height = 0 })
  child.lua("vim.api.nvim_win_set_height(win, 100)")
  local hand = child.lua_get("hand(win)")
  eq(hand, child.lua_get("vim.api.nvim_win_get_height(win)"))
  run_all(change)
  eq(child.lua_get("hand(win)"), hand)
  run_all(undo)
  eq(child.lua_get("{ vim.api.nvim_win_get_height(win), hand(win) }"), { hand, hand })
end

T["layout"]["a float moved by hand stays put when the room does not change"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "float" } })
  child.o.showtabline = 2
  child.lua("_G.win = T.open():window()")
  child.lua("vim.api.nvim_win_set_config(win, { relative = 'editor', row = 3, col = 3, width = 20, height = 5 })")
  -- A tab switch and setting an option to the value it has leave the room as it was.
  run_all({ "vim.cmd('tabnew')", "vim.cmd('tabprevious')", "vim.o.cmdheight = vim.o.cmdheight" })
  eq(
    child.lua_get(
      "(function() local c = vim.api.nvim_win_get_config(win) return { c.row, c.col, c.width, c.height } end)()"
    ),
    { 3, 3, 20, 5 }
  )
end

T["layout"]["a change in the room leaves the splits of other tabs alone"] = function()
  open_bottom({ height = 100 })
  child.lua("vim.o.cmdheight = 3")
  local sizes = "{ vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_height(code) }"
  local before = child.lua_get(sizes)
  -- The new tab shows the tabline; 'cmdheight' is local to it.
  child.lua("vim.cmd('tabnew')")
  child.lua("vim.o.cmdheight = 1")
  eq(child.lua_get(sizes), before)
  child.lua("vim.cmd('tabprevious')")
  eq(child.lua_get("{ vim.api.nvim_win_get_height(code), hand(win) or false }"), { 5, false })
end

T["layout"]["entering a tab with its own cmdheight keeps room for code"] = function()
  open_bottom({ height = 100 })
  child.lua("vim.o.cmdheight = 3")
  child.lua("vim.cmd('tabnew')")
  -- 'cmdheight' is local to a tab page: this one does not change the first tab's.
  child.lua("vim.o.cmdheight = 1")
  child.lua("vim.cmd('tabprevious')")
  eq(child.lua_get("{ vim.o.cmdheight, vim.api.nvim_win_get_height(code) }"), { 3, 5 })
end

T["layout"]["hides a split that is the last window"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "bottom" } })
  local info = child.lua([[
    local s = T.open()
    vim.cmd("only")
    s:hide()
    return { visible = s:is_visible(), running = running(s.job), wins = #vim.api.nvim_list_wins() }
  ]])
  eq(info, { visible = false, running = true, wins = 1 })
end

-- A column of two rows right of the code: code | col(row(a | b), row(c | d)). No window
-- resizes the column as a whole.
local COLUMN_OF_ROWS = [[vim.cmd('rightbelow vnew | split | vsplit')
  local a = vim.api.nvim_get_current_win()
  vim.cmd('wincmd l')
  local b = vim.api.nvim_get_current_win()
  vim.cmd('wincmd j | vsplit')
  local c = vim.api.nvim_get_current_win()
  vim.cmd('wincmd l')
  _G.sized = { code, a, b, c, vim.api.nvim_get_current_win() }]]

-- Issue #194: a split opened at the edge takes its room from all the windows beside it, in
-- proportion, not only from the one next to it. `setup` runs before the session opens, with
-- `_G.code` the first window; the case returns the widths (or heights) of `_G.sized`.
T["layout"]["a split opened again shares its room"] = MiniTest.new_set({
  parametrize = {
    {
      "with a window right of the code",
      { layout = "right", split = { width = 80 } },
      120,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      -- 38 columns left (120, 80 and two separators), shared evenly as before: not 37 and 1.
      { 19, 19 },
    },
    {
      "with a window right of the code, on a wide editor",
      { layout = "right", split = { width = 80 } },
      200,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 59, 59 },
    },
    {
      "on the left",
      { layout = "left", split = { width = 80 } },
      120,
      "vim.cmd('rightbelow vnew'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 19, 19 },
    },
    {
      "beside a column of two windows",
      { layout = "right", split = { width = 80 } },
      200,
      "vim.cmd('rightbelow vnew | split'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "width",
      { 59, 59 },
    },
    {
      -- The column's top is a row. The code and the column keep their proportions (66 and 133
      -- before), the column resized through the window below the row; the row's windows keep
      -- theirs too (halves of its 79), not 50 and 28 as Neovim leaves them.
      "beside a column whose top is split again",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('rightbelow vnew | split | vsplit')
        local top = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        local right = vim.api.nvim_get_current_win()
        vim.cmd('wincmd j')
        _G.sized = { code, vim.api.nvim_get_current_win(), top, right }]],
      "width",
      { 39, 79, 39, 39 },
    },
    {
      -- The top frame is a column: the split takes its room from all of it, and the code and
      -- the document share what is left of the row above the bottom window.
      "with a window across the tab below the code",
      { layout = "right", split = { width = 80 } },
      120,
      [[vim.cmd('rightbelow vnew')
        local doc = vim.api.nvim_get_current_win()
        vim.cmd('botright new')
        _G.sized = { code, doc, vim.api.nvim_get_current_win() }]],
      "width",
      { 19, 19, 39 },
    },
    {
      "and leaves a window that fixes its width",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('topleft vnew'); vim.wo.winfixwidth = true; vim.api.nvim_win_set_width(0, 20)
        local side = vim.api.nvim_get_current_win()
        vim.cmd('wincmd p | rightbelow vnew')
        _G.sized = { side, code, vim.api.nvim_get_current_win() }]],
      "width",
      { 20, 49, 48 },
    },
    {
      -- Issue #215: no window resizes the column as a whole; the code is sized, the column
      -- gets the rest, then each row shares its own.
      "beside a column of two rows",
      { layout = "right", split = { width = 80 } },
      200,
      COLUMN_OF_ROWS,
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      "on the left, beside a column of two rows",
      { layout = "left", split = { width = 80 } },
      200,
      COLUMN_OF_ROWS,
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      -- The code, the last, is sized after the others and takes its room from the column
      -- before it.
      "with a column of two rows before the code",
      { layout = "right", split = { width = 80 } },
      200,
      [[vim.cmd('leftabove vnew | split | vsplit')
        local a = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        local b = vim.api.nvim_get_current_win()
        vim.cmd('wincmd j | vsplit')
        local c = vim.api.nvim_get_current_win()
        vim.cmd('wincmd l')
        _G.sized = { code, a, b, c, vim.api.nvim_get_current_win() }]],
      "width",
      { 39, 39, 39, 39, 39 },
    },
    {
      "below",
      { layout = "bottom", split = { height = 20 } },
      120,
      "vim.cmd('rightbelow new'); _G.sized = { code, vim.api.nvim_get_current_win() }",
      "height",
      { 8, 8 },
    },
  },
})

T["layout"]["a split opened again shares its room"]["%s"] = function(_, terminal, columns, setup, axis, want)
  fake("fake", CAT, {}, { terminal = terminal })
  child.o.columns = columns
  child.o.lines = 40
  child.lua("_G.code = vim.api.nvim_get_current_win()")
  child.lua(setup)
  local get = axis == "width" and "nvim_win_get_width" or "nvim_win_get_height"
  local sizes = child.lua(
    [[
    local get = vim.api[...]
    local function sizes()
      return vim.tbl_map(get, sized)
    end
    local s = T.open()
    s:hide()
    assert(s:show())
    return { shown = sizes(), terminal = get(s:window()) }
  ]],
    { get }
  )
  eq(sizes.shown, want)
  eq(sizes.terminal, axis == "width" and 80 or 20)
end

-- A column of rows 9 columns wide, its share of the room would be 5: less than its windows
-- can have, so Neovim would take the rest from the split. The room is not shared then, and
-- the split keeps its size, not taken for one the user gave it.
T["layout"]["a split opened again does not share below what a column of rows can have"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua("_G.code = vim.api.nvim_get_current_win()")
  child.lua(COLUMN_OF_ROWS)
  child.lua("vim.o.winminwidth = 3; vim.api.nvim_win_set_width(code, 190)")
  child.lua("_G.s = T.open()")
  local info = child.lua([[
    s:hide()
    vim.api.nvim_win_set_width(code, 190)
    assert(s:show())
    return { terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(info, { terminal = 80 })
  -- A separate call, so WinResized has run.
  eq(child.lua_get("hand(s:window()) or false"), false)
end

-- Sizing the code, the last, takes cells from the frames after it first: a sidebar column
-- with a window that fixes its width is a frame Neovim does not skip, so nothing is shared.
T["layout"]["a split opened again leaves a fixed column after the code"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "left", split = { width = 80 } } })
  child.o.columns = 200
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('leftabove vnew | split | vsplit | wincmd j | vsplit')
    vim.cmd('wincmd t')
    vim.api.nvim_set_current_win(code)
    vim.cmd('botright vnew')
    _G.tree = vim.api.nvim_get_current_win()
    vim.wo.winfixwidth = true
    vim.cmd('split')
    vim.wo.winfixwidth = false
    vim.api.nvim_win_set_width(tree, 20)
  ]])
  local widths = child.lua([[
    local s = T.open()
    s:hide()
    assert(s:show())
    return { tree = vim.api.nvim_win_get_width(tree), terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(widths, { tree = 20, terminal = 80 })
end

-- A sidebar column between the code and the document: sizing the code would take its cells.
T["layout"]["a split opened again leaves a fixed column between the windows it shares with"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow vnew')
    _G.tree = vim.api.nvim_get_current_win()
    vim.cmd('rightbelow split')
    vim.cmd('botright vnew')
    vim.wo[tree].winfixwidth = true
    vim.api.nvim_win_set_width(tree, 20)
    assert(vim.fn.winlayout()[2][2][1] == "col")
  ]])
  local widths = child.lua([[
    local s = T.open()
    s:hide()
    assert(s:show())
    return { tree = vim.api.nvim_win_get_width(tree), terminal = vim.api.nvim_win_get_width(s:window()) }
  ]])
  eq(widths, { tree = 20, terminal = 80 })
end

T["layout"]["a split opened again at its hand size shares the room of that size"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right", split = { width = 80 } } })
  child.o.columns = 200
  child.lua(
    "_G.code = vim.api.nvim_get_current_win(); vim.cmd('rightbelow vnew'); _G.doc = vim.api.nvim_get_current_win()"
  )
  child.lua("_G.s = T.open()")
  -- A separate call, so WinResized sees the resize by hand.
  child.lua("vim.api.nvim_win_set_width(s:window(), 120)")
  local sizes = child.lua([[
    s:hide()
    assert(s:show())
    return vim.tbl_map(vim.api.nvim_win_get_width, { code, doc, s:window() })
  ]])
  -- 200 columns: 120 for the terminal, two separators, 78 shared evenly.
  eq(sizes, { 39, 39, 120 })
end

local OPTS = {
  float = { width = 0.5, height = 0.5, border = "rounded" },
  split = { width = 0.4, height = 10, min_code_width = 20, min_code_height = 5 },
}

local ABSOLUTE = { float = OPTS.float, split = { width = 80, height = 30, min_code_width = 20, min_code_height = 5 } }

local geometry_cases = {
  {
    name = "float centred with border",
    layout = "float",
    opts = OPTS,
    expected = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      width = 49,
      height = 19,
      row = 9,
      col = 24,
      title = " t ",
      title_pos = "center",
    },
  },
  {
    name = "float without border has no title",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "none" }, split = OPTS.split },
    expected = { relative = "editor", style = "minimal", border = "none", width = 100, height = 40, row = 0, col = 0 },
  },
  {
    name = "float absolute size is clamped",
    layout = "float",
    opts = { float = { width = 500, height = 30, border = "single" }, split = OPTS.split },
    expected = {
      relative = "editor",
      style = "minimal",
      border = "single",
      width = 98,
      height = 30,
      row = 4,
      col = 0,
      title = " t ",
      title_pos = "center",
    },
  },
  {
    name = "float with a shadow pads right and bottom only, no title",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "shadow" }, split = OPTS.split },
    expected = { relative = "editor", style = "minimal", border = "shadow", width = 99, height = 39, row = 0, col = 0 },
  },
  {
    name = "float with a list border without top and bottom edges",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = { "", "", "", "|", "", "", "", "|" } }, split = OPTS.split },
    expected = {
      relative = "editor",
      style = "minimal",
      border = { "", "", "", "|", "", "", "", "|" },
      width = 98,
      height = 40,
      row = 0,
      col = 0,
    },
  },
  {
    name = "float below the tabline",
    layout = "float",
    opts = { float = { width = 1, height = 1, border = "none" }, split = OPTS.split },
    editor = { top = 1 },
    expected = { relative = "editor", style = "minimal", border = "none", width = 100, height = 40, row = 1, col = 0 },
  },
  {
    name = "right split, fraction",
    layout = "right",
    opts = OPTS,
    expected = { split = "right", win = -1, width = 40 },
  },
  { name = "left split", layout = "left", opts = OPTS, expected = { split = "left", win = -1, width = 40 } },
  {
    name = "bottom split, absolute",
    layout = "bottom",
    opts = OPTS,
    expected = { split = "below", win = -1, height = 10 },
  },
  {
    name = "right split, absolute, capped on a small editor",
    layout = "right",
    opts = ABSOLUTE,
    editor = { columns = 80 },
    expected = { split = "right", win = -1, width = 59 },
  },
  {
    name = "left split, absolute, unchanged on a large editor",
    layout = "left",
    opts = ABSOLUTE,
    editor = { columns = 200 },
    expected = { split = "left", win = -1, width = 80 },
  },
  {
    name = "bottom split, absolute, capped on a small editor",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 20 },
    expected = { split = "below", win = -1, height = 14 },
  },
  {
    name = "bottom split, absolute, unchanged on a large editor",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 60 },
    expected = { split = "below", win = -1, height = 30 },
  },
  {
    name = "right split without min_code_width leaves the separator",
    layout = "right",
    opts = { float = OPTS.float, split = { width = 200, height = 0.4 } },
    editor = { columns = 120 },
    expected = { split = "right", win = -1, width = 119 },
  },
  {
    name = "right split, fraction, not capped on a small editor",
    layout = "right",
    opts = { float = OPTS.float, split = { width = 0.9, height = 0.4, min_code_width = 20, min_code_height = 5 } },
    editor = { columns = 30 },
    expected = { split = "right", win = -1, width = 27 },
  },
}

T["win_config()"] = MiniTest.new_set()
for _, case in ipairs(geometry_cases) do
  T["win_config()"][case.name] = function()
    h.reset_modules()
    local editor = vim.tbl_extend("force", { columns = 100, lines = 40 }, case.editor or {})
    eq(require("duet.terminal").win_config(case.layout, case.opts, editor, " t "), case.expected)
  end
end

local layout_size_cases = {
  { name = "float without its border", layout = "float", opts = OPTS, expected = { 49, 19 } },
  { name = "right split, window rows", layout = "right", opts = OPTS, expected = { 40, 40 } },
  { name = "left split, capped", layout = "left", opts = ABSOLUTE, editor = { columns = 80 }, expected = { 59, 40 } },
  { name = "bottom split, editor width", layout = "bottom", opts = OPTS, expected = { 100, 10 } },
  {
    name = "bottom split, capped",
    layout = "bottom",
    opts = ABSOLUTE,
    editor = { lines = 20 },
    expected = { 100, 14 },
  },
  { name = "right split, winbar", layout = "right", opts = OPTS, editor = { winbar = true }, expected = { 40, 39 } },
  { name = "bottom split, winbar", layout = "bottom", opts = OPTS, editor = { winbar = true }, expected = { 100, 9 } },
  {
    name = "float ignores the winbar",
    layout = "float",
    opts = OPTS,
    editor = { winbar = true },
    expected = { 49, 19 },
  },
}

T["layout_size()"] = MiniTest.new_set()
for _, case in ipairs(layout_size_cases) do
  T["layout_size()"][case.name] = function()
    h.reset_modules()
    local editor = vim.tbl_extend("force", { columns = 100, lines = 40 }, case.editor or {})
    eq({ require("duet.terminal").layout_size(case.layout, case.opts, editor) }, case.expected)
  end
end

local size_cases = {
  { name = "fraction", value = 0.5, total = 81, expected = 40 },
  { name = "one is the whole", value = 1, total = 80, expected = 80 },
  { name = "absolute", value = 30, total = 80, expected = 30 },
  { name = "absolute clamped", value = 300, total = 80, expected = 80 },
  { name = "tiny fraction is at least 1", value = 0.001, total = 80, expected = 1 },
}

local border_cases = {
  { name = "none", border = "none", expected = { 0, 0, 0, 0 } },
  { name = "nil", border = nil, expected = { 0, 0, 0, 0 } },
  { name = "named", border = "rounded", expected = { 1, 1, 1, 1 } },
  { name = "shadow", border = "shadow", expected = { 0, 1, 1, 0 } },
  { name = "one part repeats", border = { "x" }, expected = { 1, 1, 1, 1 } },
  { name = "two parts: edges are the second", border = { "+", "" }, expected = { 0, 0, 0, 0 } },
  { name = "four parts", border = { "", "-", "", "|" }, expected = { 1, 1, 1, 1 } },
  { name = "eight parts, left edge only", border = { "", "", "", "", "", "", "", "|" }, expected = { 0, 0, 0, 1 } },
  { name = "part with a highlight", border = { { "", "X" }, { "-", "X" } }, expected = { 1, 1, 1, 1 } },
}

T["border_size()"] = MiniTest.new_set()
for _, case in ipairs(border_cases) do
  T["border_size()"][case.name] = function()
    h.reset_modules()
    eq({ require("duet.terminal").border_size(case.border) }, case.expected)
  end
end

local reason_cases = {
  { name = "generic error", code = 3, expected = "see the terminal output" },
  { name = "not executable", code = 126, expected = "command not executable" },
  { name = "command not found", code = 127, expected = "command not found" },
  { name = "exit 128", code = 128, expected = "see the terminal output" },
  { name = "SIGHUP", code = 129, expected = "hangup (SIGHUP)" },
  { name = "SIGINT", code = 130, expected = "interrupted (SIGINT)" },
  { name = "SIGKILL", code = 137, expected = "killed (SIGKILL)" },
  { name = "SIGTERM", code = 143, expected = "terminated (SIGTERM)" },
  { name = "unnamed signal", code = 138, expected = "signal 10" },
  { name = "highest signal", code = 192, expected = "signal 64" },
  { name = "above signals", code = 193, expected = "see the terminal output" },
  { name = "exit 255", code = 255, expected = "see the terminal output" },
}

T["exit_reason()"] = MiniTest.new_set()
for _, case in ipairs(reason_cases) do
  T["exit_reason()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").exit_reason(case.code), case.expected)
  end
end

local long = string.rep("x", 250)

local tail_cases = {
  { name = "empty", lines = {}, n = 5, expected = {} },
  { name = "drops blank lines and trims", lines = { "a  ", "", "   ", "b\t", "", "" }, n = 5, expected = { "a", "b" } },
  {
    name = "keeps the last n",
    lines = { "1", "2", "3", "4", "5", "6", "7" },
    n = 5,
    expected = { "3", "4", "5", "6", "7" },
  },
  { name = "drops the exit line", lines = { "boom", "", "[Process exited 3]", "" }, n = 5, expected = { "boom" } },
  { name = "cuts long lines", lines = { long }, n = 5, expected = { string.rep("x", 199) .. "…" } },
}

T["tail()"] = MiniTest.new_set()
for _, case in ipairs(tail_cases) do
  T["tail()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").tail(case.lines, case.n), case.expected)
  end
end

local message_cases = {
  {
    name = "no output",
    args = { "claude", 3, {} },
    expected = "claude exited with code 3: see the terminal output",
  },
  {
    name = "with output",
    args = { "claude", 137, { "a", "b" } },
    expected = "claude exited with code 137: killed (SIGKILL)\na\nb",
  },
  {
    name = "with a hint",
    args = { "claude", 1, { "boom" }, "Press i." },
    expected = "claude exited with code 1: see the terminal output\nboom\nPress i.",
  },
}

local hint_cases = {
  {
    name = "both keys, shown",
    keys = { restart = "i", close = "q" },
    hidden = false,
    expected = "In the terminal, press i to restart the agent or q to close it.",
  },
  {
    name = "both keys, hidden",
    keys = { restart = "i", close = "q" },
    hidden = true,
    expected = "Run :Duet open to see the output, then press i to restart the agent or q to close it.",
  },
  {
    name = "restart only",
    keys = { restart = "a" },
    hidden = false,
    expected = "In the terminal, press a to restart the agent.",
  },
  { name = "close only", keys = { close = "q" }, hidden = false, expected = "In the terminal, press q to close it." },
  { name = "no keys, shown", keys = {}, hidden = false, expected = nil },
  { name = "no keys, hidden", keys = {}, hidden = true, expected = "Run :Duet open to see the output." },
}

T["exit_hint()"] = MiniTest.new_set()
for _, case in ipairs(hint_cases) do
  T["exit_hint()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").exit_hint(case.keys, case.hidden), case.expected)
  end
end

T["exit_message()"] = MiniTest.new_set()
for _, case in ipairs(message_cases) do
  T["exit_message()"][case.name] = function()
    h.reset_modules()
    ---@diagnostic disable-next-line: param-type-mismatch -- each case's args, unpacked
    eq(require("duet.terminal").exit_message(unpack(case.args)), case.expected)
  end
end

-- args: total, keep
local split_cap_cases = {
  { name = "leaves keep plus the separator", args = { 80, 20 }, expected = 59 },
  { name = "large editor", args = { 200, 20 }, expected = 179 },
  { name = "keep 0 leaves the separator", args = { 80, 0 }, expected = 79 },
  { name = "at the crossover", args = { 41, 20 }, expected = 20 },
  { name = "too small for both shares evenly", args = { 20, 20 }, expected = 9 },
  { name = "lines too small for both share evenly", args = { 8, 5 }, expected = 3 },
  { name = "a single cell", args = { 1, 20 }, expected = 1 },
  { name = "keep defaults to 0", args = { 80 }, expected = 79 },
}

T["split_cap()"] = MiniTest.new_set()
for _, case in ipairs(split_cap_cases) do
  T["split_cap()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").split_cap(unpack(case.args)), case.expected)
  end
end

-- args: value, total, keep, hand
local split_target_cases = {
  { name = "fraction gets its share", args = { 0.5, 120, 20 }, expected = 60 },
  { name = "fraction ignores a hand size", args = { 0.5, 120, 20, 40 }, expected = 60 },
  { name = "fraction is not capped", args = { 0.9, 30, 20 }, expected = 27 },
  { name = "absolute fits", args = { 80, 200, 20 }, expected = 80 },
  { name = "absolute capped", args = { 80, 80, 20 }, expected = 59 },
  { name = "absolute exactly at the cap", args = { 59, 80, 20 }, expected = 59 },
  { name = "absolute on a tiny editor shares evenly", args = { 80, 20, 20 }, expected = 9 },
  { name = "hand size below the cap", args = { 80, 200, 20, 40 }, expected = 40 },
  { name = "hand size capped", args = { 80, 50, 20, 40 }, expected = 29 },
  { name = "hand size wider than configured", args = { 80, 200, 20, 120 }, expected = 120 },
  { name = "hand size of 1 is not a fraction", args = { 80, 200, 20, 1 }, expected = 1 },
}

T["split_target()"] = MiniTest.new_set()
for _, case in ipairs(split_target_cases) do
  T["split_target()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").split_target(unpack(case.args, 1, 4)), case.expected)
  end
end

-- args: sizes, total
local shares_cases = {
  { name = "even sizes, even total", args = { { 59, 60 }, 38 }, expected = { 19, 19 } },
  { name = "in proportion", args = { { 30, 90 }, 40 }, expected = { 10, 30 } },
  { name = "remainder to the largest fraction", args = { { 10, 20 }, 20 }, expected = { 7, 13 } },
  { name = "remainder on a tie to the leftmost", args = { { 10, 10, 10 }, 20 }, expected = { 7, 7, 6 } },
  { name = "each keeps a cell", args = { { 1, 99 }, 20 }, expected = { 1, 19 } },
  { name = "grows too", args = { { 10, 30 }, 80 }, expected = { 20, 60 } },
  { name = "one frame takes all", args = { { 7 }, 30 }, expected = { 30 } },
  { name = "no room for a cell each", args = { { 5, 5, 5 }, 2 }, expected = { 1, 1, 1 } },
}

T["shares()"] = MiniTest.new_set()
for _, case in ipairs(shares_cases) do
  T["shares()"][case.name] = function()
    h.reset_modules()
    ---@diagnostic disable-next-line: param-type-mismatch -- each case's args, unpacked
    eq(require("duet.terminal.size").shares(unpack(case.args)), case.expected)
  end
end

T["resolve_size()"] = MiniTest.new_set()
for _, case in ipairs(size_cases) do
  T["resolve_size()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal").resolve_size(case.value, case.total), case.expected)
  end
end

return T
