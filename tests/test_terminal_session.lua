-- Agent sessions in a child Neovim: open, show and hide, failed starts, state (duet.terminal).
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
      under_root = vim.fs.dirname(s.run_dir) == run_root(),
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

T["session"]["rejects files outside the run dir"] = function()
  local outside = vim.fs.joinpath(h.tmp_dir(), "evil.json")
  fake("fake", CAT, { outside })
  local result = child.lua("return { T.open() }")
  eq(result[1], vim.NIL)
  eq(result[2]:match("outside the run dir") ~= nil, true)
  eq(vim.uv.fs_stat(outside), nil)
  eq(child.lua_get("#T.list()"), 0)
  eq(child.lua_get("vim.uv.fs_stat(run_root()) == nil or #run_entries() == 0"), true)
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
      entries = vim.uv.fs_stat(run_root()) and #run_entries() or 0,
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
  child.lua("vim.fn.mkdir(run_root(), 'p', 448); vim.uv.fs_chmod(run_root(), 320)")
  local info = open_leftovers()
  child.lua("vim.uv.fs_chmod(run_root(), 448)")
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

-- A restart resumes the conversation of the session it replaces, once that has had a turn, with an
-- agent that can (capabilities.resume).
T["session"]["a restart resumes the session's conversation by id"] = MiniTest.new_set({
  parametrize = {
    { "a known conversation with a turn", "resumes", "s.conversation_id = 'm1'", "m1" },
    {
      "after the agent exited",
      "resumes",
      "s.conversation_id = 'm1' vim.fn.jobstop(s.job) assert(wait(function() return s.exit_code ~= nil end))",
      "m1",
    },
    { "no conversation id", "resumes", "", false },
    { "an empty conversation", "resumes", "s.conversation_id, s.conversation_empty = 'm1', true", false },
    { "an agent without the capability", "plain", "s.conversation_id = 'm1'", false },
  },
})

T["session"]["a restart resumes the session's conversation by id"]["works"] = function(_, agent, change, want)
  local got = child.lua(
    ([[
    local function adapter(name, more)
      h.fake_agent({
        name = name,
        cmd = { "sh" },
        capabilities = vim.tbl_extend("force", { mcp = false, plan_hook = false, system_prompt = false }, more),
        read_conversation = function() end,
        launch = function(_, spec)
          _G.resume = spec.resume or false
          return { argv = { "sh", "-c", "cat" } }
        end,
      })
    end
    adapter("resumes", { resume = true })
    adapter("plain", {})
    local s = assert(T.ensure(...))
    _G.resume = nil
    %s
    assert(s:restart())
    return _G.resume
  ]]):format(change),
    { agent }
  )
  eq(got, want)
end

-- A restart of a restart resumes the same conversation while no hook has reported one (Codex,
-- opencode and Kiro report it only with a turn); a reported one wins, also an empty one.
T["session"]["a second restart resumes what the first did"] = MiniTest.new_set({
  parametrize = {
    { "no report in between", "", "m1" },
    { "a reported empty conversation in between", "s.conversation_id, s.conversation_empty = 'm2', true", false },
    { "a reported conversation with a turn in between", "s.conversation_id = 'm2'", "m2" },
  },
})

T["session"]["a second restart resumes what the first did"]["works"] = function(_, change, want)
  local got = child.lua(([[
    h.fake_agent({
      name = "resumes",
      cmd = { "sh" },
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, resume = true },
      read_conversation = function() end,
      launch = function(_, spec)
        _G.resume = spec.resume or false
        return { argv = { "sh", "-c", "cat" } }
      end,
    })
    local s = assert(T.ensure("resumes"))
    s.conversation_id = "m1"
    s = assert(s:restart())
    _G.resume = nil
    %s
    assert(s:restart())
    return _G.resume
  ]]):format(change))
  eq(got, want)
end

T["session"]["state follows the session's lifecycle"] = function()
  -- It draws a line at start: an adapter without read_screen is ready once its output goes quiet.
  fake("fake", { "sh", "-c", "echo READY; exec cat" })
  local states = child.lua([[
    local states = {}
    local function record(s)
      local state, detail = s:state()
      states[#states + 1] = { state, detail.code, detail.stopped, detail.was_ready, s:is_running() }
    end
    local s = assert(T.open())
    record(s)
    -- The fake adapter can't read the screen: ready once its output has gone quiet.
    assert(wait(function() return select(2, s:state()).was_ready end))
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
  eq(th.leave_cmdwin(child), true)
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
  eq(th.leave_cmdwin(child), true)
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
  eq(th.leave_cmdwin(child), true)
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
  eq(th.leave_cmdwin(child), true)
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
  eq(child.fn.getcompletion("Duet close o", "cmdline"), { "one", "opencode" })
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

T["session"]["write sends to the agent, then fails with the session's wording"] = function()
  fake("fake", CAT, {})
  child.lua("_G.s = assert(T.open())")
  eq(child.lua_get("{ s:write('hello-write\\n') }"), { true })
  eq(child.lua_get("h.wait_for_text(s.buf, 'hello-write')"), true)
  child.lua("s:stop()")
  eq(child.lua_get("{ s:write('more\\n') }"), { vim.NIL, "terminal: fake was stopped" })
end

T["session"]["a restorable hide brings back the float beside a split, or shows the session"] = function()
  fake("fake", CAT, {}, { terminal = { layout = "right" } })
  local info = child.lua([[
    local s = assert(T.open())
    local split = s:window()
    local config = { relative = "editor", row = 2, col = 3, width = 30, height = 8 }
    local float = vim.api.nvim_open_win(s.buf, false, config)
    local restore = assert(s:hide_restorable(float))
    local gone = not vim.api.nvim_win_is_valid(float)
    local again = assert(restore())
    local got = vim.api.nvim_win_get_config(again)
    local floated = { got.relative, got.row, got.col, got.width, got.height, vim.api.nvim_win_is_valid(split) }
    -- The only window: back through show(), with the configured layout.
    vim.api.nvim_win_close(again, true)
    local restore_split = assert(s:hide_restorable(split))
    local hidden = not s:is_visible()
    local shown = assert(restore_split())
    return { gone = gone, floated = floated, hidden = hidden, layout = T.layout_of(shown) }
  ]])
  eq(info.gone, true)
  eq(info.floated, { "editor", 2, 3, 30, 8, true })
  eq({ info.hidden, info.layout }, { true, "right" })
end

return T
