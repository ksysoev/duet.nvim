-- Checks of the e2e harness itself (tests/e2e/helpers.lua and the fake agent): what the
-- acceptance cases rely on.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local STALE = "artifacts from an earlier run are removed"
local stale_dir -- where the stale case's planted artifacts are, if it was collected
local saved_artifacts -- $DUET_E2E_ARTIFACTS of the run (false: unset) while planting elsewhere

---Point $DUET_E2E_ARTIFACTS back at the run's directory, once.
local function restore_artifacts()
  if saved_artifacts ~= nil then
    vim.env.DUET_E2E_ARTIFACTS = saved_artifacts or nil
    saved_artifacts = nil
  end
end

local harness, child = e.new_set({
  hooks = {
    -- Plant what an earlier failed run of the stale case would have left, in a directory of
    -- its own: the run's artifacts directory is left alone. Nothing to plant when a filter
    -- left the case out.
    pre_once = function()
      local case = vim.iter(MiniTest.current.all_cases or {}):find(function(c)
        return c.desc[#c.desc] == STALE
      end)
      if not case then
        return
      end
      saved_artifacts = vim.env.DUET_E2E_ARTIFACTS or false
      vim.env.DUET_E2E_ARTIFACTS = vim.fn.tempname()
      stale_dir = e.case_dir(case)
      vim.fn.mkdir(stale_dir, "p")
      local file = assert(io.open(vim.fs.joinpath(stale_dir, "screen.txt"), "w"))
      file:write("stale")
      file:close()
    end,
    -- After the e2e pre_case, which removes the planted directory: from then on, failures
    -- go to the run's artifacts directory. post_case covers an e2e pre_case that failed.
    pre_case = restore_artifacts,
    post_case = restore_artifacts,
    post_once = restore_artifacts,
  },
})
T["harness"] = harness

harness[STALE] = function()
  eq(vim.uv.fs_stat(stale_dir), nil)
  eq(child.lua_get("1 + 1"), 2)
end

---Send bytes straight into the agent's terminal, as a terminal sends keys.
---@param bytes string
local function send_keys(bytes)
  child.lua("vim.api.nvim_chan_send(require('duet.terminal').current().job, ...)", { bytes })
end

---How many times the fake agent has had `event`.
---@param name string
---@return integer
local function count(name)
  return #vim.tbl_filter(function(event)
    return event == name
  end, e.events(child))
end

-- The fake agent's parser: an SS3 key (F1), a backspace over a two-byte character, and
-- escape sequences that never end (a lone ESC, `ESC [1;`, `ESC O`), each dropped before the
-- next key comes.
harness["the fake agent parses keys as a terminal sends them"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  send_keys("\27OPx" .. "\195\169\127y" .. "\27")
  e.wait_for_event(child, "escape dropped", 1)
  send_keys("z\27[1;")
  e.wait_for_event(child, "escape dropped", 2)
  send_keys("w\27O")
  e.wait_for_event(child, "escape dropped", 3)
  send_keys("v\r")
  e.wait_for_terminal(child, "echo: xyzwv")
  eq(e.record(child), "\27OPx\195\169\127y\27z\27[1;w\27Ov\r")
end

-- A paste whose start marker is split across two writes, further apart than the escape
-- timeout (the agent's `escape kept` event says the timeout has passed), stays a paste.
harness["the fake agent keeps a paste whose marker comes in two parts"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  send_keys("x\27[20")
  e.wait_for_event(child, "escape kept")
  send_keys("0~a\rb\27[201~\r")
  e.wait_for_terminal(child, "echo: xa^Mb")
  eq(count("escape dropped"), 0)
end

-- Control characters in a paste are shown, not written to the terminal as they are.
harness["the fake agent shows control characters of a paste"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  send_keys("\27[200~a\tb\27c\13d\27[201~")
  e.wait_for_terminal(child, "fake> a b^[c^Md")
  send_keys("\r")
  e.wait_for_event(child, "submit")
  -- The terminal shows the tab as blanks.
  e.wait_for_terminal(child, "echo: a")
  local echo = vim.iter(e.terminal_lines(child)):find(function(line)
    return vim.startswith(line, "echo: ")
  end)
  eq(echo:match("^echo: a%s+b%^%[c%^Md$") ~= nil, true)
end

---Dump the artifacts of a made-up case into a temporary directory.
---@return string dir, table<string, string> files name -> content
local function dump_case()
  local saved = vim.env.DUET_E2E_ARTIFACTS
  vim.env.DUET_E2E_ARTIFACTS = vim.fn.tempname()
  local ok, dir = pcall(e.dump, child, { desc = { "dump" }, exec = { fails = { "boom" } } })
  vim.env.DUET_E2E_ARTIFACTS = saved
  assert(ok, dir)
  local files = {}
  for name in vim.fs.dir(dir) do
    local file = assert(io.open(vim.fs.joinpath(dir, name), "rb"))
    files[name] = file:read("*a")
    file:close()
  end
  vim.fn.delete(dir, "rf")
  return dir, files
end

harness["the dump of a child that crashed has what the runner can read"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  child.api.nvim_input("<C-\\><C-N>:qa!<CR>")
  eq(
    h.wait(function()
      return not pcall(child.api.nvim_get_mode)
    end),
    true
  )
  local _, files = dump_case()
  eq(vim.startswith(files["state.txt"], "gone: "), true)
  eq(files["fails.txt"], "boom\n")
  eq(files["duet.log"]:find("started", 1, true) ~= nil, true)
  eq(files["record.bin"], "")
  for _, name in ipairs({ "screen.txt", "terminal.txt", "notes.txt", "messages.txt" }) do
    eq({ name, vim.startswith(files[name], "could not read it: ") }, { name, true })
  end
end

-- A headless child shows no hit-enter prompt, and still answers while it waits in getchar():
-- its dump has everything.
harness["the dump of a child waiting for a key has everything"] = function()
  child.api.nvim_input(":echomsg 'three' | let g:key = getchar()<CR>")
  eq(
    h.wait(function()
      return child.cmd_capture("messages"):find("three", 1, true) ~= nil
    end),
    true
  )
  local _, files = dump_case()
  eq(files["state.txt"], "alive\n")
  eq(files["screen.txt"]:find("could not read it", 1, true), nil)
  eq(files["messages.txt"]:find("three", 1, true) ~= nil, true)
  eq(files["fails.txt"], "boom\n")
end

-- Pairs of cases whose artifact directories must differ.
local CASE_PAIRS = {
  ["same first 100 characters"] = {
    { desc = { "file", ("x"):rep(120) .. "a" } },
    { desc = { "file", ("x"):rep(120) .. "b" } },
  },
  ["same description, other parameters"] = {
    { desc = { "file", "case" }, args = { 1 } },
    { desc = { "file", "case" }, args = { 2 } },
  },
  ["names that sanitize to the same text"] = { { desc = { "file", "a b" } }, { desc = { "file", "a/b" } } },
}

harness["case directories differ"] = MiniTest.new_set()
for name, pair in pairs(CASE_PAIRS) do
  harness["case directories differ"][name] = function()
    local dir_a, dir_b = e.case_dir(pair[1]), e.case_dir(pair[2])
    eq(dir_a ~= dir_b, true)
    for _, dir in ipairs({ dir_a, dir_b }) do
      eq(vim.fs.dirname(dir), (vim.fs.normalize(e.artifacts_dir()):gsub("/$", "")))
      eq(#vim.fs.basename(dir) <= 113, true)
    end
  end
end

-- The info file: what the agent was started with, and its terminal's size.
harness["the fake agent writes its info at start"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  local info = e.wait_for_info(child)
  local session = assert(e.session(child))
  eq(info.pid, child.lua_get("vim.fn.jobpid(...)", { session.job }))
  eq(info.args, {})
  eq(info.cwd, child.project)
  eq(info.env.FAKE_AGENT_INFO, e.info_path(child))
  eq({ info.rows, info.columns }, { 38, 80 })
end

-- The file commands: /write keeps the file's inode, /replace gives it a new one, /later runs
-- its commands after the echo, and a command that fails is an error event.
harness["the fake agent changes files with its file commands"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  local file = child.project .. "/d/e/f.txt"
  e.cmd(child, [[Duet send /mkdir d/e && /write d/e/f.txt one\ntwo]])
  e.wait_for_event(child, "done write d/e/f.txt")
  eq(vim.fn.readfile(file), { "one", "two" })
  local inode = vim.uv.fs_stat(file).ino
  e.cmd(child, "Duet send /write d/e/f.txt three")
  e.wait_for_event(child, "done write d/e/f.txt", 2)
  eq({ vim.fn.readfile(file), vim.uv.fs_stat(file).ino }, { { "three" }, inode })
  e.cmd(child, "Duet send /replace d/e/f.txt four")
  e.wait_for_event(child, "done replace d/e/f.txt")
  eq(vim.fn.readfile(file), { "four" })
  eq(vim.uv.fs_stat(file).ino ~= inode, true)
  eq(vim.fn.readdir(child.project .. "/d/e"), { "f.txt" })
  e.cmd(child, "Duet send /later 50 /rm d && /mkdir d")
  e.wait_for_event(child, "done mkdir d")
  eq(vim.fn.readdir(child.project .. "/d"), {})
  e.cmd(child, "Duet send /rm nosuch")
  e.wait_for_event(child, "fs error")
  e.wait_for_terminal(child, "fake_agent: /rm nosuch: ")
  eq(vim.tbl_contains(e.events(child), "done rm nosuch"), false)
  -- A chain with a part that is not a file command runs nothing.
  e.cmd(child, "Duet send /mkdir x && /nosuch y")
  e.wait_for_event(child, "fs error", 2)
  e.wait_for_terminal(child, [["/nosuch y" is not a file command]])
  eq(vim.uv.fs_stat(child.project .. "/x"), nil)
  -- /mkdir and /rm take a path only.
  e.cmd(child, "Duet send /mkdir x y")
  e.wait_for_event(child, "fs error", 3)
  eq(vim.uv.fs_stat(child.project .. "/x"), nil)
  -- A /replace whose rename fails (over a directory) leaves no temporary file behind.
  e.cmd(child, "Duet send /replace d text")
  e.wait_for_event(child, "fs error", 4)
  eq(vim.fn.readdir(child.project), { "d" })
  -- A /later that fails warns on rows of its own, and the prompt is drawn again below.
  e.cmd(child, "Duet send /later 10 /rm nosuch")
  e.wait_for_event(child, "fs error", 5)
  local lines
  eq(
    h.wait(function()
      lines = vim.tbl_filter(function(line)
        return line ~= ""
      end, e.terminal_lines(child))
      return lines[#lines] == "fake> " and vim.startswith(lines[#lines - 1], "fake_agent: /rm nosuch: ")
    end, e.TIMEOUT),
    true
  )
end

-- Text the agent prints at start without a newline stays on screen: the prompt goes below.
local print_set, print_child = e.new_set({ agent_env = { FAKE_AGENT_PRINT = "a.lua:2" } })
T["print"] = print_set

print_set["keeps printed text without a newline when the prompt is drawn"] = function()
  e.cmd(print_child, "Duet")
  e.wait_for_event(print_child, "ready")
  e.wait_for_terminal(print_child, "fake>")
  local lines = vim.tbl_filter(function(line)
    return line ~= ""
  end, e.terminal_lines(print_child))
  eq(lines, { "a.lua:2", "fake> " })
end

-- A submitted /exit ends the agent without drawing the prompt again.
local exit_set, exit_child = e.new_set({ config = { terminal = { close_on_exit = "never" } } })
T["exit"] = exit_set

exit_set["/exit leaves no prompt behind"] = function()
  e.cmd(exit_child, "Duet")
  e.wait_for_event(exit_child, "ready")
  local session =
    exit_child.lua_get("{ buf = require('duet.terminal').current().buf, job = require('duet.terminal').current().job }")
  local buf = session.buf
  e.cmd(exit_child, "Duet send /exit")
  -- The agent has exited, and its last output (written with the echo) is in the buffer.
  eq(
    exit_child.lua(
      "local job = ...; return wait(function() return vim.fn.jobwait({ job }, 0)[1] ~= -1 end)",
      { session.job }
    ),
    true
  )
  eq(exit_child.lua("return h.wait_for_text(...)", { buf, "echo: /exit" }), true)
  local lines = exit_child.api.nvim_buf_get_lines(buf, 0, -1, false)
  local echo = assert(vim.iter(ipairs(lines)):find(function(_, line)
    return line == "echo: /exit"
  end))
  for i = echo + 1, #lines do
    eq({ i, vim.startswith(lines[i], "fake>") }, { i, false })
  end
end

exit_set["/exit <code> exits with that code"] = function()
  e.cmd(exit_child, "Duet")
  e.wait_for_event(exit_child, "ready")
  e.cmd(exit_child, "Duet send /exit 7")
  eq(
    h.wait(function()
      return (e.session(exit_child) or {}).exit_code == 7
    end, e.TIMEOUT),
    true
  )
end

exit_set["another /exit… is a warning, and no exit"] = function()
  e.cmd(exit_child, "Duet")
  e.wait_for_event(exit_child, "ready")
  local job = assert(e.session(exit_child).job, "no job")
  for _, text in ipairs({ "/exit 256", "/exitx", "/exit  3" }) do
    e.cmd(exit_child, "Duet send " .. text)
    e.wait_for_terminal(exit_child, ("fake_agent: %q: not"):format(text))
  end
  e.cmd(exit_child, "Duet send sentinel")
  e.wait_for_terminal(exit_child, "echo: sentinel")
  eq(e.session(exit_child).exit_code, nil)
  eq(e.job_running(exit_child, job), true)
end

-- The Claude-like mode runs the file commands and `/exit <code>` too, for the cases that use
-- the real Claude adapter.
local claude_set, claude_child = e.new_set({ claude = true, config = { terminal = { close_on_exit = "never" } } })
T["claude mode"] = claude_set

claude_set["the fake agent changes files with its file commands"] = function()
  e.open_claude(claude_child)
  local file = claude_child.project .. "/a.txt"
  e.cmd(claude_child, "Duet send /write a.txt one")
  e.wait_for_event(claude_child, "done write a.txt")
  eq(vim.fn.readfile(file), { "one" })
  -- A warning in this mode is an event, never on the terminal, where it would scroll the
  -- screen into the scrollback.
  e.cmd(claude_child, "Duet send /later 50 /replace a.txt two && /rm nosuch")
  e.wait_for_event(claude_child, "done replace a.txt")
  e.wait_for_event(claude_child, "later drawn")
  eq(vim.fn.readfile(file), { "two" })
  local warnings = vim.tbl_filter(function(name)
    return vim.startswith(name, "warning /rm nosuch: ")
  end, e.events(claude_child))
  eq(#warnings, 1)
  eq(table.concat(e.terminal_lines(claude_child), "\n"):find("fake_agent:", 1, true), nil)
  eq(e.wait_for_prompts(claude_child, 2), { "/write a.txt one", "/later 50 /replace a.txt two && /rm nosuch" })
  e.cmd(claude_child, "Duet send after")
  eq(e.wait_for_prompts(claude_child, 3)[3], "after")
  eq(e.notes(claude_child), {})
end

claude_set["/exit <code> exits with that code"] = function()
  e.open_claude(claude_child)
  e.cmd(claude_child, "Duet send /exit 3")
  eq(
    h.wait(function()
      return (e.session(claude_child) or {}).exit_code == 3
    end, e.TIMEOUT),
    true
  )
  eq(e.prompts(claude_child), { "/exit 3" })
end

-- FAKE_AGENT_READY_FILE: the box shows, and input is taken, only once the file exists.
local ready_file = vim.fn.tempname()
local ready_set, ready_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_READY_FILE = ready_file },
  hooks = {
    pre_case = function()
      vim.fn.delete(ready_file)
    end,
    post_once = function()
      vim.fn.delete(ready_file)
    end,
  },
})
T["ready file"] = ready_set

ready_set["the agent is ready once the file exists, and not before"] = function()
  e.cmd(ready_child, "Duet")
  e.wait_for_terminal(ready_child, "Claude Code v")
  -- Bytes typed now are dropped: it is running, and not ready.
  ready_child.lua("vim.api.nvim_chan_send(require('duet.terminal').current().job, 'x')")
  e.wait_for_event(ready_child, "input before ready")
  eq(vim.tbl_contains(e.events(ready_child), "ready"), false)
  vim.fn.writefile({}, ready_file)
  e.wait_for_event(ready_child, "ready")
  e.cmd(ready_child, "Duet send later")
  eq(e.wait_for_prompts(ready_child, 1), { "later" })
end

-- A bare child: the plugin on 'runtimepath' and nothing else, set up as the other children.
local bare_set, bare_child = e.new_set({ bare = true })
T["bare"] = bare_set

bare_set["loads no duet module, in the project at the screen size"] = function()
  eq(
    bare_child.lua_get([[vim.tbl_filter(function(name)
    return name == "duet" or vim.startswith(name, "duet.")
  end, vim.tbl_keys(package.loaded))]]),
    {}
  )
  eq(bare_child.fn.getcwd(), bare_child.project)
  eq({ bare_child.o.columns, bare_child.o.lines }, { e.COLUMNS, e.LINES })
end

bare_set["claude_on_path puts a claude on PATH that answers --version and auth status"] = function()
  local path = e.claude_on_path(bare_child)
  eq(bare_child.fn.exepath("claude"), path)
  eq(
    bare_child.lua_get("vim.system({ 'claude', '--version' }, { text = true }):wait().stdout"),
    e.CLAUDE_VERSION .. "\n"
  )
  eq(
    bare_child.lua_get("vim.system({ 'claude', 'auth', 'status' }, { text = true }):wait().stdout"),
    e.CLAUDE_AUTH_STATUS .. "\n"
  )
  eq(bare_child.lua_get("vim.env.FAKE_AGENT_MODE"), "claude")
end

return T
