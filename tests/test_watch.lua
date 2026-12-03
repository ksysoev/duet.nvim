local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()
local dir

-- watch_state() (the query functions of duet.watch) when nothing is watched.
local IDLE = {
  active = false,
  dirs = {},
  failed = {},
  missing = {},
  native = false,
  pending = {},
  poll = false,
  timer = false,
}

-- Start a child with a fake agent and a temporary project with two files in two dirs.
-- Neovim 0.13+ watches 'autoread' files itself, and duet then leaves it to Neovim: remove
-- Neovim's watching so duet's own is tested, unless `native` is set.
local function start(opts, native)
  child.setup()
  if not native then
    child.lua("pcall(vim.api.nvim_del_augroup_by_name, 'nvim.autoread')")
  end
  dir = h.tmp_dir()
  vim.fn.mkdir(dir .. "/sub", "p")
  vim.fn.writefile({ "one" }, dir .. "/a.txt")
  vim.fn.writefile({ "two" }, dir .. "/sub/b.txt")
  child.lua(
    [[
    local opts, root = ...
    for _, name in ipairs({ "fake", "other" }) do
      h.fake_agent({ name = name, cmd = { "sh", "-c", "cat" } })
    end
    require("duet").setup(vim.tbl_deep_extend("force", { agent = "fake" }, opts))
    _G.W = require("duet.watch")
    -- What duet.watch tells of its state, as one table (IDLE when nothing is watched).
    _G.watch_state = function()
      return {
        active = W.is_active(),
        dirs = W.watched_dirs(),
        failed = W.failed_dirs(),
        missing = W.missing_dirs(),
        native = W.is_native_mode(),
        pending = W.pending_dirs(),
        poll = W.is_polling(),
        timer = W.has_timer(),
        augroup = W.augroup(),
        saved_autoread = W.saved_autoread(),
      }
    end
    _G.T = require("duet.terminal")
    _G.root = root
    -- Start a hidden session of `name` (default "fake") or one with another command. With
    -- `fake_watch`, the watchers are fakes that no write reaches: no probe.
    _G.session = function(name, cmd, fake_watch)
      local agent = assert(require("duet.agents").get(name or "fake"))
      if cmd then
        agent.cmd = cmd
      end
      local s = assert(T.Session.new(agent, { root = root, hidden = true }))
      -- libuv starts FSEvents streams (macOS) on another thread: a write right after the
      -- watch starts can be missed, and nothing tells when it has started. Real sessions run
      -- long before the agent writes. Write a probe in each watched directory, again only if
      -- its watcher has not seen it after a while, then flush until no event comes for a
      -- settle (a write can be reported more than once), so the case starts with nothing
      -- pending and no probe event still on its way.
      for _, d in ipairs(fake_watch and {} or W.watched_dirs()) do
        local deadline = vim.uv.hrtime() + h.timeout(3000) * 1e6
        local n, seen = 0, false
        repeat
          n = n + 1
          write(d .. '/.duet-probe', tostring(n))
          seen = h.wait(function() return vim.tbl_contains(W.pending_dirs(), d) end, 200)
        until seen or vim.uv.hrtime() > deadline
        assert(seen, 'no event from the watch of ' .. d)
        deadline = vim.uv.hrtime() + h.timeout(3000) * 1e6
        local quiet
        repeat
          W.flush()
          h.settle(100)
          quiet = #W.pending_dirs() == 0
        until quiet or vim.uv.hrtime() > deadline
        assert(quiet, 'events from the probe go on')
      end
      return s
    end
    _G.write = function(path, text)
      h.write_file(vim.fs.dirname(path), vim.fs.basename(path), text)
    end
    _G.lines = function(buf)
      return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    end
  ]],
    { opts or {}, dir }
  )
end

local T = MiniTest.new_set({
  hooks = {
    post_once = child.stop,
  },
})

-- Pure helpers ------------------------------------------------------------------

T["dir_of"] = MiniTest.new_set()

local dir_cases = {
  { name = "file", args = { "/p/a/b.lua", "", true }, want = "/p/a" },
  { name = "file with spaces", args = { "/p/my dir/b.lua", "", true }, want = "/p/my dir" },
  { name = "file at the root", args = { "/b.lua", "", true }, want = "/" },
  { name = "unnamed", args = { "", "", true }, want = nil },
  { name = "unlisted", args = { "/p/a/b.lua", "", false }, want = nil },
  { name = "terminal", args = { "term://~//1:sh", "terminal", true }, want = nil },
  { name = "nofile", args = { "/p/a/b.lua", "nofile", true }, want = nil },
  { name = "help", args = { "/p/doc/x.txt", "help", true }, want = nil },
  { name = "duet buffer", args = { "duet://claude/1", "", true }, want = nil },
  { name = "oil", args = { "oil:///p/a/", "", true }, want = nil },
  { name = "fugitive", args = { "fugitive:///p/.git//0/a.lua", "", true }, want = nil },
}

for _, case in ipairs(dir_cases) do
  T["dir_of"][case.name] = function()
    ---@diagnostic disable-next-line: param-type-mismatch -- each case's args, unpacked
    eq(require("duet.watch").dir_of(unpack(case.args)), case.want)
  end
end

T["dir_of"]["relative name is made absolute"] = function()
  eq(require("duet.watch").dir_of("x/b.lua", "", true), vim.fs.normalize(vim.fn.getcwd() .. "/x"))
end

T["busy"] = MiniTest.new_set()

local busy_cases = {
  { name = "normal", mode = { mode = "n", blocking = false }, cmdwin = false, want = false },
  { name = "terminal", mode = { mode = "t", blocking = false }, cmdwin = false, want = false },
  { name = "command line", mode = { mode = "c", blocking = false }, cmdwin = false, want = true },
  { name = "command-line window", mode = { mode = "n", blocking = false }, cmdwin = true, want = true },
  { name = "hit-enter prompt", mode = { mode = "r", blocking = false }, cmdwin = false, want = true },
  { name = "more prompt", mode = { mode = "rm", blocking = false }, cmdwin = false, want = true },
  { name = "shell command", mode = { mode = "!", blocking = false }, cmdwin = false, want = true },
  { name = "waiting for a key", mode = { mode = "n", blocking = true }, cmdwin = false, want = true },
}

for _, case in ipairs(busy_cases) do
  T["busy"][case.name] = function()
    eq(require("duet.watch").busy(case.mode, case.cmdwin), case.want)
  end
end

T["typing"] = MiniTest.new_set()

local typing_cases = {
  { mode = "n", want = false },
  { mode = "nt", want = false },
  { mode = "v", want = false },
  { mode = "niI", want = false },
  { mode = "t", want = true },
  { mode = "i", want = true },
  { mode = "ic", want = true },
  { mode = "R", want = true },
  { mode = "no", want = true },
  { mode = "nov", want = true },
}

for _, case in ipairs(typing_cases) do
  T["typing"][case.mode] = function()
    eq(require("duet.watch").typing(case.mode), case.want)
  end
end

-- Lifecycle -----------------------------------------------------------------------

T["lifecycle"] = MiniTest.new_set({ hooks = { pre_case = start } })

T["lifecycle"]["nothing is watched without a session"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt')")
  eq(child.lua_get("watch_state()"), IDLE)
end

T["lifecycle"]["a session watches the dirs of listed file buffers"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); vim.cmd.badd(root .. '/sub/b.txt'); session()")
  local st = child.lua_get("watch_state()")
  eq(st.active, true)
  eq(st.timer, true)
  eq(st.dirs, { dir, dir .. "/sub" })
  eq(child.lua_get("#vim.api.nvim_get_autocmds({ group = 'duet.watch' }) > 0"), true)
end

T["lifecycle"]["follows buffers added and deleted"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); session()")
  eq(child.lua_get("W.watched_dirs()"), { dir })
  child.lua("vim.cmd.edit(root .. '/sub/b.txt')")
  eq(child.lua_get("wait(function() return #W.watched_dirs() == 2 end)"), true)
  child.lua("vim.cmd.bdelete()")
  eq(child.lua_get("wait(function() return #W.watched_dirs() == 1 end)"), true)
  eq(child.lua_get("W.watched_dirs()"), { dir })
end

T["lifecycle"]["follows a buffer renamed with :file"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); session()")
  child.lua("vim.cmd.file(vim.fn.fnameescape(root .. '/sub/a.txt'))")
  eq(child.lua_get("wait(function() return W.watched_dirs()[1] == root .. '/sub' end)"), true)
  eq(child.lua_get("W.watched_dirs()"), { dir .. "/sub" })
end

T["lifecycle"]["polls for a directory that does not exist"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); vim.cmd.badd(root .. '/missing/c.txt'); session()")
  eq(child.lua_get("W.watched_dirs()"), { dir })
  eq(child.lua_get("W.missing_dirs()"), { dir .. "/missing" })
  eq(child.lua_get("W.is_polling()"), true)
  vim.fn.mkdir(dir .. "/missing", "p")
  eq(child.lua_get("wait(function() return #W.watched_dirs() == 2 end, 3000)"), true)
  eq(child.lua_get("W.missing_dirs()"), {})
  eq(child.lua_get("W.is_polling()"), false)
end

T["lifecycle"]["an event about the directory itself watches it again"] = function()
  -- Fake watchers: a directory removed and created again may get the same inode (ext4),
  -- so only the event tells that the old watch is dead.
  child.lua([[
    _G.fakes = {}
    vim.uv.new_fs_event = function()
      local fake = {}
      function fake:start(_, _, cb) self.cb = cb; return 0 end
      function fake:stop() return 0 end
      function fake:close() self.closed = true end
      function fake:is_closing() return self.closed == true end
      table.insert(_G.fakes, fake)
      return fake
    end
    vim.cmd.edit(root .. '/a.txt')
    session(nil, nil, true)
  ]])
  eq(child.lua_get("#fakes"), 1)
  -- A file renamed inside the directory keeps the watch.
  child.lua("fakes[1].cb(nil, 'a.txt', { rename = true })")
  child.lua("h.settle(300)")
  eq(child.lua_get("#fakes"), 1)
  -- inotify reports the directory's own removal under its own name.
  child.lua("fakes[1].cb(nil, vim.fs.basename(root), { rename = true })")
  eq(child.lua_get("wait(function() return #fakes == 2 end)"), true)
  eq(child.lua_get("fakes[1].closed"), true)
  eq(child.lua_get("W.watched_dirs()"), { dir })
end

T["lifecycle"]["a timer that cannot be created leaves watching off"] = function()
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    local agent = assert(require("duet.agents").get("fake"))
    -- Only around the start: Neovim itself creates timers too.
    local new_timer = vim.uv.new_timer
    vim.uv.new_timer = function() return nil, "EMFILE: too many open files" end
    local ok, s = pcall(T.Session.new, agent, { root = root, hidden = true })
    vim.uv.new_timer = new_timer
    _G.s = assert(ok and s, s)
  ]])
  eq(child.lua_get("s:is_running()"), true)
  eq(child.lua_get("watch_state()"), IDLE)
end

T["lifecycle"]["no watchers remain after all sessions stop"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); _G.s1 = session('fake'); _G.s2 = session('other')")
  child.lua("s1:stop()")
  eq(child.lua_get("W.is_active()"), true)
  eq(child.lua_get("W.watched_dirs()"), { dir })
  child.lua("s2:stop()")
  eq(child.lua_get("watch_state()"), IDLE)
  -- The augroup is deleted.
  eq(child.lua_get("pcall(vim.api.nvim_get_autocmds, { group = 'duet.watch' })"), false)
end

T["lifecycle"]["stops when the agent exits by itself"] = function()
  -- The agent exits once told to, not after a fixed time that session()'s probe can outlast.
  child.lua([[
    _G.quit_file = root .. '/quit'
    vim.cmd.edit(root .. '/a.txt')
    session(nil, { 'sh', '-c', 'while [ ! -e "$0" ]; do sleep 0.02; done', quit_file })
  ]])
  eq(child.lua_get("W.is_active()"), true)
  child.lua("write(quit_file, '')")
  eq(child.lua_get("wait(function() return not W.is_active() end)"), true)
  eq(child.lua_get("watch_state()"), IDLE)
end

T["lifecycle"]["keeps watching across a restart"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); _G.s1 = session(); _G.s2 = assert(s1:restart())")
  eq(child.lua_get("W.is_active()"), true)
  child.lua("s2:stop()")
  eq(child.lua_get("W.is_active()"), false)
end

T["lifecycle"]["stops on VimLeavePre"] = function()
  child.lua("vim.cmd.edit(root .. '/a.txt'); session()")
  child.lua("T.stop_all()")
  eq(child.lua_get("watch_state()"), IDLE)
end

T["lifecycle"]["follows a buffer that becomes listed"] = function()
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.b = vim.api.nvim_create_buf(false, false)
    vim.api.nvim_buf_set_name(b, root .. '/sub/b.txt')
    session()
  ]])
  eq(child.lua_get("W.watched_dirs()"), { dir })
  child.lua("vim.bo[b].buflisted = true")
  eq(child.lua_get("wait(function() return #W.watched_dirs() == 2 end)"), true)
  child.lua("vim.bo[b].buftype = 'nofile'")
  eq(child.lua_get("wait(function() return #W.watched_dirs() == 1 end)"), true)
end

T["lifecycle"]["a directory that cannot be watched is logged once"] = function()
  child.lua([[
    _G.warns = 0
    local log = require("duet.log")
    local warn = log.warn
    log.warn = function(...) _G.warns = _G.warns + 1; return warn(...) end
    _G.new_fs_event = vim.uv.new_fs_event
    vim.uv.new_fs_event = function() return nil, "ENOSPC: no space left on device" end
    vim.cmd.edit(root .. '/a.txt')
    session()
    W.sync(); W.sync()
    vim.cmd.write()
    h.settle(50)
  ]])
  eq(child.lua_get("warns"), 1)
  eq(child.lua_get("W.failed_dirs()"), { dir })
  eq(child.lua_get("W.watched_dirs()"), {})
  child.lua("vim.uv.new_fs_event = new_fs_event; T.stop_all()")
  -- Watching again tries again.
  eq(child.lua_get("W.failed_dirs()"), {})
  child.lua("session()")
  eq(child.lua_get("W.watched_dirs()"), { dir })
end

-- :checkhealth duet ---------------------------------------------------------------

---The "watch" section of `:checkhealth duet` in the child.
---@return string
local function watch_report()
  child.cmd("checkhealth duet")
  local section
  for _, line in ipairs(child.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:match("^%S.* ~$") then
      -- Up to the next section's header.
      if section then
        break
      end
      section = line == "watch ~" and {} or nil
    elseif section then
      section[#section + 1] = line
    end
  end
  assert(section, "no watch section")
  return table.concat(section, "\n")
end

T["health"] = MiniTest.new_set({ hooks = { pre_case = start } })

T["health"]["warns about a directory that cannot be watched"] = function()
  -- The watch of the second directory fails to start, as at the inotify limit.
  child.lua([[
    local new_fs_event = vim.uv.new_fs_event
    vim.uv.new_fs_event = function()
      local handle = new_fs_event()
      return setmetatable({
        start = function(_, path, ...)
          if path == root .. "/sub" then
            return nil, "ENOSPC: no space left on device"
          end
          return handle:start(path, ...)
        end,
      }, {
        __index = function(_, key)
          return function(_, ...)
            return handle[key](handle, ...)
          end
        end,
      })
    end
    vim.cmd.edit(root .. "/a.txt")
    vim.cmd.edit(root .. "/sub/b.txt")
    session()
  ]])
  eq(child.lua_get("W.failed_dirs()"), { dir .. "/sub" })
  local report = watch_report()
  for _, needle in ipairs({
    "mode: duet watches the directories of file buffers",
    "OK watching 1 directory",
    "WARNING cannot watch " .. dir .. "/sub: ENOSPC: no space left on device",
    "Its buffers are still checked when you leave the agent's terminal",
  }) do
    eq({ needle = needle, found = report:find(needle, 1, true) ~= nil }, { needle = needle, found = true })
  end
  local linux = child.lua_get("vim.fn.has('linux') == 1")
  local advice = "raise `fs.inotify.max_user_watches`, e.g. `sudo sysctl fs.inotify.max_user_watches=524288`"
  eq(report:find(advice, 1, true) ~= nil, linux)
end

T["health"]["leaves out a failed directory no buffer needs any more"] = function()
  child.lua([[
    vim.uv.new_fs_event = function() return nil, "ENOSPC: no space left on device" end
    vim.cmd.edit(root .. "/sub/b.txt")
    session()
  ]])
  eq(child.lua_get("W.failed_dirs()"), { dir .. "/sub" })
  eq(watch_report():find("WARNING cannot watch", 1, true) ~= nil, true)
  child.lua("vim.cmd.bwipeout(vim.fn.bufnr(root .. '/sub/b.txt'))")
  local report = watch_report()
  eq(report:find("WARNING cannot watch", 1, true), nil)
  eq(report:find("OK watching 0 directories", 1, true) ~= nil, true)
end

T["health"]["says nothing is watched without a session"] = function()
  local report = watch_report()
  eq(report:find("no agent session runs: nothing is watched now", 1, true) ~= nil, true)
  eq(report:find("OK watching", 1, true), nil)
end

T["lifecycle disabled"] = function()
  start({ watch = { enabled = false } })
  child.lua("vim.cmd.edit(root .. '/a.txt'); session()")
  eq(child.lua_get("watch_state()"), IDLE)
end

T["native"] = MiniTest.new_set()

T["native"]["leaves watching to Neovim, and only turns on 'autoread'"] = function()
  start({}, true)
  -- A stand-in on Neovim versions that don't watch 'autoread' files themselves.
  child.lua("if not W.native() then vim.api.nvim_create_augroup('nvim.autoread', {}) end")
  child.lua("vim.go.autoread = false; vim.cmd.edit(root .. '/a.txt'); _G.s = session()")
  local st = child.lua_get("watch_state()")
  eq({ st.active, st.native, st.dirs, st.timer }, { true, true, {}, false })
  eq(child.lua_get("vim.go.autoread"), true)
  -- No watchers come and go with buffers either.
  child.lua("vim.cmd.edit(root .. '/sub/b.txt'); W.sync(); W.checktime()")
  child.lua("h.settle(50)")
  eq(child.lua_get("W.watched_dirs()"), {})
  child.lua("s:stop()")
  eq(child.lua_get("vim.go.autoread"), false)
  eq(child.lua_get("watch_state()"), IDLE)
end

---Start a native session (with the stand-in where needed) over a.txt with unsaved changes,
---then enter Insert mode: a.txt is held.
local function held_in_insert()
  start({}, true)
  child.lua("if not W.native() then vim.api.nvim_create_augroup('nvim.autoread', {}) end")
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'mine' })
    _G.s = session()
  ]])
  child.type_keys("i")
  eq(child.api.nvim_get_mode().mode, "i")
  eq(child.lua_get("vim.bo[buf].autoread"), false)
end

-- Issue #197: buffers with unsaved changes are held while the user types.
T["native"]["is let go of with the local 'autoread' put back"] = function()
  held_in_insert()
  child.type_keys("<Esc>")
  eq(child.lua_get("wait(function() return vim.bo[buf].autoread == nil end)"), true)
  child.lua("s:stop()")
end

T["native"]["a held buffer keeps the 'autoread' the user sets, and is still checked"] = function()
  held_in_insert()
  child.lua("write(root .. '/a.txt', 'theirs\\n'); vim.cmd('setlocal autoread')")
  child.type_keys("<Esc>")
  eq(child.lua_get("wait(function() return vim.v.warningmsg:match('^W12') ~= nil end)"), true)
  eq(child.lua_get("vim.bo[buf].autoread"), true)
  child.lua("s:stop()")
end

T["native"]["held buffers are checked once the user stops typing after the session stops"] = function()
  held_in_insert()
  child.lua("write(root .. '/a.txt', 'theirs\\n'); s:stop()")
  eq(child.lua_get("vim.bo[buf].autoread"), vim.NIL)
  eq(child.lua_get("vim.v.warningmsg"), "")
  child.type_keys("<Esc>")
  eq(child.lua_get("wait(function() return vim.v.warningmsg:match('^W12') ~= nil end)"), true)
  eq(child.lua_get("lines(buf)"), "mine")
end

-- autoread ------------------------------------------------------------------------

T["autoread"] = MiniTest.new_set()

T["autoread"]["is turned on while watching and restored after"] = function()
  start()
  child.lua("vim.go.autoread = false; _G.s = session()")
  eq(child.lua_get("vim.go.autoread"), true)
  child.lua("s:stop()")
  eq(child.lua_get("vim.go.autoread"), false)
end

T["autoread"]["stays off if turned off while watching"] = function()
  start()
  child.lua("vim.go.autoread = false; _G.s = session(); vim.go.autoread = false; s:stop()")
  eq(child.lua_get("vim.go.autoread"), false)
end

T["autoread"]["keeps the value the user set while watching"] = function()
  start()
  child.lua("vim.go.autoread = false; _G.s = session(); vim.cmd('set noautoread'); vim.cmd('set autoread'); s:stop()")
  eq(child.lua_get("vim.go.autoread"), true)
end

T["autoread"]["is left on if it was on"] = function()
  start()
  child.lua("vim.go.autoread = true; _G.s = session(); s:stop()")
  eq(child.lua_get("vim.go.autoread"), true)
end

T["autoread"]["is left alone with watch.autoread = false"] = function()
  start({ watch = { autoread = false } })
  child.lua("vim.go.autoread = false; _G.s = session()")
  eq(child.lua_get("vim.go.autoread"), false)
  eq(child.lua_get("W.is_active()"), true)
  child.lua("s:stop()")
  eq(child.lua_get("vim.go.autoread"), false)
end

-- Reloading -----------------------------------------------------------------------

T["reload"] = MiniTest.new_set()

T["reload"]["a file changed on disk updates its buffer within 1 s"] = function()
  start()
  child.lua("vim.cmd.edit(root .. '/a.txt'); _G.buf = vim.api.nvim_get_current_buf(); session()")
  child.lua("write(root .. '/a.txt', 'changed by the agent\\n')")
  eq(child.lua_get("wait(function() return lines(buf) == 'changed by the agent' end, 1000)"), true)
end

T["reload"]["a file replaced by a rename updates its buffer"] = function()
  start()
  child.lua("vim.cmd.edit(root .. '/a.txt'); _G.buf = vim.api.nvim_get_current_buf(); session()")
  child.lua("write(root .. '/a.txt.tmp', 'renamed over\\n'); assert(os.rename(root .. '/a.txt.tmp', root .. '/a.txt'))")
  eq(child.lua_get("wait(function() return lines(buf) == 'renamed over' end)"), true)
  -- The buffer still follows later writes.
  child.lua("write(root .. '/a.txt', 'written again\\n')")
  eq(child.lua_get("wait(function() return lines(buf) == 'written again' end)"), true)
end

T["reload"]["a buffer in another dir updates"] = function()
  start()
  child.lua("vim.cmd.edit(root .. '/sub/b.txt'); _G.buf = vim.api.nvim_get_current_buf(); session()")
  child.lua("write(root .. '/sub/b.txt', 'sub changed\\n')")
  eq(child.lua_get("wait(function() return lines(buf) == 'sub changed' end)"), true)
end

T["reload"]["a modified buffer is not overwritten"] = function()
  start()
  -- With a FileChangedShell autocmd, Neovim neither prompts nor reloads: it records why.
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved edit" })
    _G.reasons = {}
    vim.api.nvim_create_autocmd("FileChangedShell", {
      callback = function() table.insert(_G.reasons, vim.v.fcs_reason) end,
    })
    session()
    write(root .. '/a.txt', 'changed by the agent\n')
  ]])
  eq(child.lua_get("wait(function() return #reasons > 0 end)"), true)
  eq(child.lua_get("reasons"), { "conflict" })
  eq(child.lua_get("lines(buf)"), "unsaved edit")
  eq(child.lua_get("vim.bo[buf].modified"), true)
end

T["reload"]["a burst of writes is checked once"] = function()
  start({ watch = { debounce_ms = 200 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    _G.reloads = 0
    vim.api.nvim_create_autocmd("FileChangedShellPost", {
      callback = function() _G.reloads = _G.reloads + 1 end,
    })
    session()
    write(root .. '/a.txt', 'x\n')
    write(root .. '/a.txt', 'xx\n')
    write(root .. '/a.txt', 'xxx\n')
  ]])
  eq(child.lua_get("wait(function() return lines(buf) == 'xxx' end)"), true)
  child.lua("h.settle(300)")
  eq(child.lua_get("reloads"), 1)
end

T["reload"]["waits while the command line is open"] = function()
  start({ watch = { debounce_ms = 20 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function() return { mode = "c", blocking = false } end
    write(root .. '/a.txt', 'later\n')
  ]])
  eq(child.lua_get("wait(function() return #W.pending_dirs() > 0 end)"), true)
  child.lua("h.settle(300)")
  eq(child.lua_get("lines(buf)"), "one")
  child.lua("vim.api.nvim_get_mode = get_mode")
  eq(child.lua_get("wait(function() return lines(buf) == 'later' end)"), true)
end

T["reload"]["leaving the agent terminal checks the files"] = function()
  -- A long debounce: only the TermLeave check can reload in time.
  start({ watch = { debounce_ms = 60000 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    _G.s = session()
    write(root .. '/a.txt', 'seen on leave\n')
  ]])
  child.lua("h.settle(200)")
  eq(child.lua_get("lines(buf)"), "one")
  child.lua("vim.api.nvim_exec_autocmds('TermLeave', { buffer = s.buf })")
  eq(child.lua_get("wait(function() return lines(buf) == 'seen on leave' end)"), true)
end

T["reload"]["a directory removed and created again is watched again"] = function()
  start()
  vim.fn.mkdir(dir .. "/gen", "p")
  vim.fn.writefile({ "generated" }, dir .. "/gen/x.txt")
  child.lua([[
    vim.cmd.edit(root .. '/gen/x.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    vim.fn.delete(root .. '/gen', 'rf')
    vim.fn.mkdir(root .. '/gen')
    write(root .. '/gen/x.txt', 'generated again\n')
  ]])
  eq(child.lua_get("wait(function() return lines(buf) == 'generated again' end)"), true)
  eq(
    h.wait(function()
      return vim.deep_equal(child.lua_get("W.watched_dirs()"), { dir .. "/gen" })
    end),
    true
  )
  -- And stays so.
  child.lua("h.settle(200)")
  eq(child.lua_get("W.watched_dirs()"), { dir .. "/gen" })
  -- The new directory is watched.
  child.lua("write(root .. '/gen/x.txt', 'and changed later\\n')")
  eq(child.lua_get("wait(function() return lines(buf) == 'and changed later' end)"), true)
end

T["reload"]["a directory gone for a while is watched again when it returns"] = function()
  start()
  vim.fn.mkdir(dir .. "/gen", "p")
  vim.fn.writefile({ "generated" }, dir .. "/gen/x.txt")
  child.lua([[
    vim.cmd.edit(root .. '/gen/x.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    vim.fn.delete(root .. '/gen', 'rf')
  ]])
  eq(child.lua_get("wait(function() return W.missing_dirs()[1] == root .. '/gen' end)"), true)
  child.lua("vim.fn.mkdir(root .. '/gen'); write(root .. '/gen/x.txt', 'back again\\n')")
  eq(child.lua_get("wait(function() return lines(buf) == 'back again' end, 3000)"), true)
  eq(child.lua_get("W.watched_dirs()"), { dir .. "/gen" })
end

T["reload"]["a file created in a new directory is noticed"] = function()
  start()
  child.lua([[
    vim.cmd.edit(root .. '/later/x.txt')
    session()
    vim.v.warningmsg = ''
    vim.fn.mkdir(root .. '/later')
    write(root .. '/later/x.txt', 'created by the agent\n')
  ]])
  -- Neovim warns (W13) rather than loading it, as with :checktime by hand.
  eq(child.lua_get("wait(function() return vim.v.warningmsg:find('W13', 1, true) ~= nil end, 3000)"), true)
end

T["reload"]["while typing, a deleted file waits"] = function()
  -- :checktime on a deleted file pauses the editor for a second (E211).
  start()
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    _G.reasons = {}
    vim.api.nvim_create_autocmd("FileChangedShell", {
      buffer = buf,
      callback = function() table.insert(_G.reasons, vim.v.fcs_reason) end,
    })
    session()
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function() return { mode = "t", blocking = false } end
    os.remove(root .. '/a.txt')
  ]])
  eq(child.lua_get("wait(function() return #W.pending_dirs() > 0 end)"), true)
  child.lua("h.settle(200)")
  eq(child.lua_get("reasons"), {})
  child.lua("vim.api.nvim_get_mode = get_mode; vim.api.nvim_exec_autocmds('ModeChanged', {})")
  eq(child.lua_get("wait(function() return #reasons > 0 end)"), true)
  eq(child.lua_get("reasons"), { "deleted" })
end

T["reload"]["a buffer wiped by a failing check does not stop the others"] = function()
  start()
  vim.fn.writefile({ "three" }, dir .. "/c.txt")
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.a = vim.api.nvim_get_current_buf()
    -- Without 'autoread' the change goes to FileChangedShell.
    vim.cmd('setlocal noautoread')
    vim.cmd.edit(root .. '/c.txt')
    _G.c = vim.api.nvim_get_current_buf()
    vim.api.nvim_create_autocmd("FileChangedShell", {
      buffer = a,
      callback = function()
        pcall(vim.api.nvim_buf_delete, a, { force = true })
        error("boom")
      end,
    })
    session()
    write(root .. '/a.txt', 'changed by the agent\n')
    write(root .. '/c.txt', 'c changed\n')
  ]])
  eq(child.lua_get("wait(function() return lines(c) == 'c changed' end)"), true)
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].msg:match("watch: cannot check .*a%.txt") ~= nil, true)
end

T["reload"]["changes while the editor is busy do not bring retries forward"] = function()
  start({ watch = { debounce_ms = 0 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    _G.calls = 0
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function()
      _G.calls = _G.calls + 1
      return { mode = "c", blocking = false }
    end
    -- A log written every 5 ms, for longer than the deadline.
    _G.noise = vim.uv.new_timer()
    noise:start(0, 5, function()
      local f = io.open(root .. '/noise.log', 'a')
      f:write('x')
      f:close()
    end)
  ]])
  child.lua("vim.wait(1500)") -- wait-ok: the noise runs this long, unscaled: calls are counted over it
  child.lua("noise:stop(); noise:close(); vim.api.nvim_get_mode = get_mode")
  -- Retries every 100 ms: about 15, not one per write.
  eq(child.lua_get("calls < 40"), true)
end

T["reload"]["while typing, a created file waits like a modified buffer"] = function()
  start()
  child.lua([[
    vim.cmd.edit(root .. '/new.txt')
    session()
    vim.v.warningmsg = ''
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function() return { mode = "t", blocking = false } end
    write(root .. '/new.txt', 'created by the agent\n')
  ]])
  eq(child.lua_get("wait(function() return #W.pending_dirs() > 0 end)"), true)
  child.lua("h.settle(200)")
  eq(child.lua_get("vim.v.warningmsg"), "")
  child.lua("vim.api.nvim_get_mode = get_mode; vim.api.nvim_exec_autocmds('ModeChanged', {})")
  eq(child.lua_get("wait(function() return vim.v.warningmsg:find('W13', 1, true) ~= nil end)"), true)
end

T["reload"]["a directory that keeps changing does not hold back the others"] = function()
  start({ watch = { debounce_ms = 200 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    vim.cmd.edit(root .. '/sub/b.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    -- A log written every 50 ms, faster than the debounce.
    _G.noise = vim.uv.new_timer()
    noise:start(0, 50, function()
      local f = io.open(root .. '/noise.log', 'a')
      f:write('x')
      f:close()
    end)
    h.settle(300) -- the noise goes on for longer than the debounce
    write(root .. '/sub/b.txt', 'b changed\n')
  ]])
  eq(child.lua_get("wait(function() return lines(buf) == 'b changed' end, 3000)"), true)
  child.lua("noise:stop(); noise:close()")
end

T["reload"]["waiting with no debounce does not spin"] = function()
  start({ watch = { debounce_ms = 0 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    _G.calls = 0
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function()
      _G.calls = _G.calls + 1
      return { mode = "c", blocking = false }
    end
    write(root .. '/a.txt', 'later\n')
  ]])
  child.lua("vim.wait(500)") -- wait-ok: unscaled, calls are counted over it
  child.lua("vim.api.nvim_get_mode = get_mode")
  eq(child.lua_get("calls > 0 and calls < 20"), true)
  eq(child.lua_get("wait(function() return lines(buf) == 'later' end)"), true)
end

T["reload"]["while typing, only buffers that reload without asking are checked"] = function()
  start()
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.a = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(a, 0, -1, false, { "unsaved edit" })
    vim.cmd.edit(root .. '/sub/b.txt')
    _G.b = vim.api.nvim_get_current_buf()
    _G.reasons = {}
    vim.api.nvim_create_autocmd("FileChangedShell", {
      buffer = a,
      callback = function() table.insert(_G.reasons, vim.v.fcs_reason) end,
    })
    session()
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function() return { mode = "t", blocking = false } end
    write(root .. '/a.txt', 'changed by the agent\n')
    write(root .. '/sub/b.txt', 'b changed\n')
  ]])
  eq(child.lua_get("wait(function() return lines(b) == 'b changed' end)"), true)
  child.lua("h.settle(200)")
  -- The modified buffer would prompt: it waits for the user to stop typing.
  eq(child.lua_get("reasons"), {})
  eq(child.lua_get("W.pending_dirs()"), { dir })
  child.lua("vim.api.nvim_get_mode = get_mode; vim.api.nvim_exec_autocmds('ModeChanged', {})")
  eq(child.lua_get("wait(function() return #reasons > 0 end)"), true)
  eq(child.lua_get("reasons"), { "conflict" })
  eq(child.lua_get("lines(a)"), "unsaved edit")
end

T["reload"]["focus gained waits while the command line is open"] = function()
  start({ watch = { debounce_ms = 60000 } })
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session()
    write(root .. '/a.txt', 'seen on focus\n')
    _G.get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function() return { mode = "c", blocking = false } end
    vim.api.nvim_exec_autocmds('FocusGained', {})
  ]])
  eq(child.lua_get("wait(function() return #W.pending_dirs() > 0 end)"), true)
  child.lua("h.settle(200)")
  eq(child.lua_get("lines(buf)"), "one")
  child.lua("vim.api.nvim_get_mode = get_mode; vim.api.nvim_exec_autocmds('ModeChanged', {})")
  eq(child.lua_get("wait(function() return lines(buf) == 'seen on focus' end)"), true)
end

T["reload"]["a check that fails is reported, not retried"] = function()
  -- Without 'autoread' the change goes to FileChangedShell, which fails here.
  start({ watch = { debounce_ms = 20, autoread = false } })
  child.lua([[
    vim.go.autoread = false
    vim.cmd.edit(root .. '/a.txt')
    _G.calls = 0
    vim.api.nvim_create_autocmd("FileChangedShell", {
      buffer = 0,
      callback = function() _G.calls = _G.calls + 1; error("boom") end,
    })
    session()
    write(root .. '/a.txt', 'changed by the agent\n')
  ]])
  eq(child.lua_get("wait(function() return calls > 0 end)"), true)
  child.lua("h.settle(300)")
  eq(child.lua_get("calls"), 1)
  eq(child.lua_get("W.pending_dirs()"), {})
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].msg:match("watch: cannot check .*a%.txt: .*boom") ~= nil, true)
  eq(notes[1].level, vim.log.levels.WARN)
end

T["reload"]["nothing reloads once sessions stop"] = function()
  start()
  child.lua([[
    vim.cmd.edit(root .. '/a.txt')
    _G.buf = vim.api.nvim_get_current_buf()
    session():stop()
    write(root .. '/a.txt', 'unseen\n')
  ]])
  child.lua("h.settle(300)")
  eq(child.lua_get("lines(buf)"), "one")
end

return T
