-- Shared test helpers. Load with `local h = dofile("tests/helpers.lua")`.
--
-- The same file serves both processes: the test runner, and every child Neovim made by
-- `H.new_child()`, which loads it as `_G.h` when it starts. Child-side fixtures (the
-- notify recorder, `wait`, fake agents, terminal text) are called there as `h.*`.
-- mini.test is required lazily, so a plain `nvim -l` process can load this file too.
-- Tests use these helpers rather than copies of their own.

local H = {}

---The UTF-8 text of a code point, so a test spells a glyph (duet's Nerd Font icons, #557) by its
---code point and reads the same whatever the font: `h.glyph(0xEA6B)`.
---@param codepoint integer
---@return string
function H.glyph(codepoint)
  return vim.fn.nr2char(codepoint)
end

---Help tag of a `config.schema` key in doc/duet.txt: `*` segments dropped (they are
---documented at the map they belong to), the rest joined with `-`.
---@param key string e.g. "agents.*.cmd"
---@return string e.g. "duet-config-agents-cmd"
function H.config_tag(key)
  local parts = vim.tbl_filter(function(part)
    return part ~= "*"
  end, vim.split(key, ".", { plain = true }))
  return "duet-config-" .. table.concat(parts, "-")
end

---Default wait timeout in milliseconds, before scaling.
H.TIMEOUT = 3000

---A timeout scaled by `$DUET_TEST_TIMEOUT_SCALE` (a number, default 1), for slow runners.
---@param ms? integer default `H.TIMEOUT`
---@return integer
function H.timeout(ms)
  local scale = tonumber(vim.env.DUET_TEST_TIMEOUT_SCALE)
  if not scale or scale <= 0 then
    scale = 1
  end
  return math.max(1, math.floor((ms or H.TIMEOUT) * scale))
end

---A vim.notify replacement that appends `{ msg, level }` to `list`.
---@param list { msg: string, level: integer }[]
---@return fun(msg: string, level?: integer)
local function recorder(list)
  return function(msg, level)
    table.insert(list, { msg = msg, level = level })
  end
end

---Replace vim.notify with a recorder (in-process tests).
---@return { messages: { msg: string, level: integer }[], restore: fun() }
function H.capture_notify()
  local original = vim.notify
  local capture = { messages = {} }
  -- selene: allow(incorrect_standard_library_use) -- the recorder replaces vim.notify
  vim.notify = recorder(capture.messages)
  function capture.restore()
    -- selene: allow(incorrect_standard_library_use) -- the recorder replaces vim.notify
    vim.notify = original
  end
  return capture
end

-- selene: allow(global_usage)
---Replace vim.notify with a recorder into `_G.notes` (in a child; its bootstrap calls this).
function H.record_notify()
  _G.notes = {}
  -- selene: allow(incorrect_standard_library_use) -- the recorder replaces vim.notify
  vim.notify = recorder(_G.notes)
end

---Wait until `fn` returns true, for at most `ms` (scaled, see `H.timeout`).
---@param fn fun(): any
---@param ms? integer default `H.TIMEOUT`
---@return boolean ok, integer? code as vim.wait() returns them
function H.wait(fn, ms)
  return vim.wait(H.timeout(ms), fn, 10)
end

---Wait until the event loop's time (vim.uv.now()) has moved past the current millisecond, so no
---later Session:read_once() reuses a read of an agent's screen made before (it reuses one of the
---same millisecond while the terminal shows nothing new): for a fake agent whose read_screen
---changes its answer without new output in the terminal.
---@return boolean ok
function H.next_ms()
  local t = vim.uv.now()
  return H.wait(function()
    vim.uv.update_time()
    return vim.uv.now() > t
  end)
end

---Let `ms` pass (scaled, see `H.timeout`), running the event loop, for a check that nothing
---happens: a key that must not act, a write that must not come. Not a way to wait for
---something: use `H.wait` with the condition. `tests/test_waits.lua` allows no other bare wait.
---@param ms integer
function H.settle(ms)
  vim.wait(H.timeout(ms)) -- wait-ok: the one bare wait, scaled
end

---@class duet.test.FakeAgent
---@field name? string default "fake"
---@field cmd? string[] argv; or use `script`
---@field script? string run as `{ "sh", "-c", script }` when `cmd` is not set
---@field env? table<string, string> launch env, default {}
---@field files? string[] files the launch plan writes: names in the run dir, or absolute paths;
---  each holds "content of <name>"
---@field capabilities? { mcp: boolean, plan_hook: boolean, system_prompt: boolean, skills?: boolean, status?: duet.StatusEvent[], screen_busy?: boolean, status_trust?: boolean, fork?: boolean, read_only?: boolean } default all false
---@field launch? fun(self: duet.Agent, spec: duet.LaunchSpec): duet.LaunchPlan replaces the default launch
---@field read_screen? fun(self: duet.Agent, lines: string[]): duet.ScreenState
---@field hook_events? table<string, duet.HookEvent[]> default: `plan_review` on an event "plan" with `plan_hook`,
---  `status` on an event "status" with `capabilities.status`
---@field read_plan? fun(self: duet.Agent, payload: any): duet.HookPlan|nil, string|nil
---@field plan_decision? fun(self: duet.Agent, decision?: string, reason?: string, payload?: any): duet.broker.HookResult
---@field read_questions? fun(self: duet.Agent, payload: any): table|nil, string|nil
---@field question_answer? fun(self: duet.Agent, answers?: table<string, string>, reason?: string, payload?: any): duet.broker.HookResult
---@field read_status? fun(self: duet.Agent, payload: any): duet.StatusEvent|nil, string|nil default with
---  `capabilities.status`: the payload's `status`
---@field read_conversation? fun(self: duet.Agent, payload: any): string|nil, boolean|nil default with
---  `capabilities.status`: the payload's `conversation` and `empty`
---@field read_turn? fun(self: duet.Agent, payload: any): string|nil default with `capabilities.status`:
---  the payload's `turn`
---@field hook_off? fun(self: duet.Agent, name: string): string|false|nil

---Register a fake agent adapter. Its default launch runs `cmd` and the user's `args`, with
---`env` and the user's `env` over it (`agents.<name>` in setup()), and writes `files`.
---Tests register adapters with it; only tests/test_agents.lua, whose subject is the registry,
---registers them itself.
---@param spec duet.test.FakeAgent
function H.fake_agent(spec)
  assert(spec.cmd or spec.script, "fake_agent: cmd or script required")
  local files = spec.files or {}
  local env = spec.env or {}
  local capabilities = spec.capabilities or { mcp = false, plan_hook = false, system_prompt = false, skills = false }
  local hook_events = spec.hook_events
  if hook_events == nil and (capabilities.plan_hook or capabilities.status) then
    hook_events = {}
    if capabilities.plan_hook then
      hook_events.plan_review = { { event = "plan" } }
    end
    if capabilities.status then
      hook_events.status = { { event = "status" } }
    end
  end
  local read_status = spec.read_status
  if read_status == nil and capabilities.status then
    read_status = function(_, payload)
      return type(payload) == "table" and payload.status or nil
    end
  end
  local read_conversation = spec.read_conversation
  if read_conversation == nil and capabilities.status then
    read_conversation = function(_, payload)
      if type(payload) == "table" then
        return payload.conversation, payload.empty
      end
      return nil
    end
  end
  local read_turn = spec.read_turn
  if read_turn == nil and capabilities.status then
    read_turn = function(_, payload)
      return type(payload) == "table" and payload.turn or nil
    end
  end
  require("duet.agents").register({
    name = spec.name or "fake",
    cmd = spec.cmd or { "sh", "-c", spec.script },
    capabilities = capabilities,
    hook_events = hook_events,
    launch = spec.launch or function(self, launch_spec)
      local list = {}
      for _, f in ipairs(files) do
        local path = vim.startswith(f, "/") and f or vim.fs.joinpath(launch_spec.run_dir, f)
        list[#list + 1] = { path = path, content = "content of " .. f }
      end
      -- As adapters do: the user's `args` after `cmd`, their `env` over the adapter's.
      local argv = vim.list_extend(vim.deepcopy(self.cmd), self.args or {})
      return { argv = argv, env = vim.tbl_extend("force", env, self.env or {}), files = list }
    end,
    read_screen = spec.read_screen,
    read_plan = spec.read_plan,
    plan_decision = spec.plan_decision,
    read_questions = spec.read_questions,
    question_answer = spec.question_answer,
    read_status = read_status,
    read_conversation = read_conversation,
    read_turn = read_turn,
    hook_off = spec.hook_off,
  })
end

---A terminal buffer's text with its lines joined, so wrapped output reads as one line.
---@param buf integer
---@return string
function H.terminal_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "")
end

---Wait until a terminal buffer's text (see `H.terminal_text`) contains `needle`.
---@param buf integer
---@param needle string
---@param ms? integer default `H.TIMEOUT`
---@return boolean found
function H.wait_for_text(buf, needle, ms)
  local found = H.wait(function()
    return H.terminal_text(buf):find(needle, 1, true) ~= nil
  end, ms)
  return found
end

---Unload all duet modules so the next require starts from a clean state.
function H.reset_modules()
  for name in pairs(package.loaded) do
    if name == "duet" or vim.startswith(name, "duet.") then
      package.loaded[name] = nil
    end
  end
end

---Create a fresh temporary directory.
---@return string path absolute, symlinks resolved
function H.tmp_dir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return vim.uv.fs_realpath(dir) or dir
end

---Create a fresh temporary directory with a short path, for a process's isolated env: a
---server socket under its XDG_RUNTIME_DIR must fit in sun_path (104 bytes on macOS), and
---tempname() is long there. Unlike tempname()'s, it is not removed when Neovim exits by
---itself, so this process removes it on exit.
---@return string path absolute, symlinks resolved
function H.short_tmp_dir()
  local dir = assert(vim.uv.fs_mkdtemp("/tmp/duet-XXXXXX"))
  vim.api.nvim_create_autocmd("VimLeavePre", {
    once = true,
    callback = function()
      vim.fn.delete(dir, "rf")
    end,
  })
  return vim.uv.fs_realpath(dir) or dir
end

---Environment that keeps a Neovim process away from the developer's real stdpaths and HOME:
---HOME and every XDG base dir point at a new directory under `dir`, created here.
---@param dir string
---@return table<string, string> env
function H.isolated_env(dir)
  local env = {
    HOME = dir .. "/home",
    XDG_CONFIG_HOME = dir .. "/config",
    XDG_DATA_HOME = dir .. "/data",
    XDG_STATE_HOME = dir .. "/state",
    XDG_CACHE_HOME = dir .. "/cache",
    XDG_RUNTIME_DIR = dir .. "/run",
  }
  for key, path in pairs(env) do
    ---@diagnostic disable-next-line: param-type-mismatch -- {prot} is a number; the runtime's annotation says string
    vim.fn.mkdir(path, "p", tonumber(key == "XDG_RUNTIME_DIR" and "700" or "755", 8))
  end
  return env
end

---Run a command synchronously (tests only) and fail the test on a non-zero exit.
---@param cmd string[]
---@param cwd? string
---@param env? table<string, string> added to this process's environment
---@return string stdout
function H.run(cmd, cwd, env)
  local result = vim.system(cmd, { cwd = cwd, env = env, text = true }):wait()
  if result.code ~= 0 then
    error(("command failed (%d): %s\n%s"):format(result.code, table.concat(cmd, " "), result.stderr or ""))
  end
  return result.stdout or ""
end

---Run git in `root` (commit signing off) and fail the test on a non-zero exit.
---@param root string
---@param ... string arguments
---@return string stdout
function H.git(root, ...)
  return H.run({ "git", "-c", "commit.gpgsign=false", ... }, root)
end

---Stage everything in `root` and commit it with `message`.
---@param root string
---@param message string
function H.commit(root, message)
  H.git(root, "add", "-A")
  H.git(root, "commit", "-q", "-m", message)
end

---Write the file `rel` under `root`, creating its parent directories. `content` is written
---as is (binary) when a string, and a list of lines with `writefile()`; `false` deletes the
---file.
---@param root string
---@param rel string
---@param content string|string[]|false
---@return string path absolute
function H.write_file(root, rel, content)
  local path = vim.fs.joinpath(root, rel)
  if content == false then
    vim.fn.delete(path)
    return path
  end
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  if type(content) == "table" then
    assert(vim.fn.writefile(content, path) == 0, "cannot write " .. path)
    return path
  end
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
  return path
end

---One step of `H.git_repo`: files written (or deleted, `false`), then committed with
---`message` when it is set.
---@class duet.test.GitStep
---@field files? table<string, string|string[]|false> relative path -> content (`H.write_file`)
---@field message? string commit message; without one the changes stay in the worktree

---Options of `H.git_repo`.
---@class duet.test.GitRepoOpts
---@field root? string an existing directory to make the repository in (e.g. `child.project`);
---  default a new temporary one
---@field branch? string the branch HEAD is on (default "main")

---Create a git repository (user name and email set, HEAD on `opts.branch`, core.autocrlf off)
---and run `steps` in order.
---@param steps? duet.test.GitStep[]
---@param opts? duet.test.GitRepoOpts
---@return string root
function H.git_repo(steps, opts)
  opts = opts or {}
  local root = opts.root or H.tmp_dir()
  H.git(root, "init", "-q")
  H.git(root, "config", "user.name", "duet-test")
  H.git(root, "config", "user.email", "duet-test@example.invalid")
  H.git(root, "symbolic-ref", "HEAD", "refs/heads/" .. (opts.branch or "main"))
  H.git(root, "config", "core.autocrlf", "false")
  for _, step in ipairs(steps or {}) do
    for rel, content in pairs(step.files or {}) do
      H.write_file(root, rel, content)
    end
    if step.message then
      H.commit(root, step.message)
    end
  end
  return root
end

---Create a temporary git repository with optional files, not committed (`H.git_repo`).
---@param files? table<string, string> relative path -> content
---@return string root
function H.tmp_git_repo(files)
  return H.git_repo({ { files = files } })
end

---A fake `git` that never answers one subcommand (`H.slow_git`).
---@class duet.test.SlowGit
---@field bin string the directory to put first on PATH
---@field dir string where each hung call leaves a file: its pid for a name, its child's pid inside
local SlowGit = {}
SlowGit.__index = SlowGit

---The pids of the hung calls so far and of the child each started.
---@return integer[]
function SlowGit:pids()
  local pids = {}
  for name in vim.fs.dir(self.dir) do
    local f = io.open(vim.fs.joinpath(self.dir, name))
    pids[#pids + 1] = tonumber(name)
    pids[#pids + 1] = f and tonumber(f:read("*l"))
    if f then
      f:close()
    end
  end
  return pids
end

---Whether `n` calls hang by now (default: at least one).
---@param n? integer
---@return boolean
function SlowGit:hung(n)
  return #self:pids() >= 2 * (n or 1)
end

---Whether every hung call and its child are gone (a zombie counts until it is reaped).
---@return boolean
function SlowGit:gone()
  for _, pid in ipairs(self:pids()) do
    if vim.uv.kill(pid, 0) == 0 then
      return false
    end
  end
  return true
end

---Kill what is left of the hung calls, so a failed case leaves no process behind.
function SlowGit:kill()
  for _, pid in ipairs(self:pids()) do
    vim.uv.kill(pid, "sigkill")
  end
end

---Write a fake `git` into a new directory under `dir`: the real one (found on PATH now), but a
---call with the argument `subcommand` hangs instead, having started a child that hangs too. It is
---run once here, so the system's check of a new script is not part of a case's deadline.
---@param dir string
---@param subcommand string e.g. "diff"
---@return duet.test.SlowGit
function H.slow_git(dir, subcommand)
  local self = setmetatable({ bin = dir .. "/slow-git/bin", dir = dir .. "/slow-git/pids" }, SlowGit)
  vim.fn.mkdir(self.bin, "p")
  vim.fn.mkdir(self.dir, "p")
  local path = self.bin .. "/git"
  H.write_file(self.bin, "git", {
    "#!/bin/sh",
    'case " $* " in',
    ('*" %s "*)'):format(subcommand),
    "  sleep 60 &",
    ('  echo $! > "%s/../$$" && mv "%s/../$$" "%s/$$"'):format(self.dir, self.dir, self.dir),
    "  wait",
    "  exit 1",
    "  ;;",
    "esac",
    ("exec '%s' \"$@\""):format(vim.fn.exepath("git")),
  })
  assert(vim.uv.fs_chmod(path, tonumber("755", 8)))
  H.run({ path, "--version" })
  return self
end

-- Runs in each child right after it starts.
local BOOTSTRAP = [[
  _G.h = dofile("tests/helpers.lua")
  h.record_notify()
  _G.wait = h.wait
]]

---Create a child Neovim. Every child of the suite is made here.
---
---`child.setup()` (re)starts it with the test init, in an isolated environment (see
---`H.isolated_env`) under a fresh per-case directory, `child.home`, overlaid by `env`. The
---child then has `_G.h` (this file), a notify recorder into `_G.notes` and `_G.wait`.
---`child.stop()` also removes `child.home`.
---@param env? table<string, string> environment variables for the child process
---@return table child MiniTest child Neovim
function H.new_child(env)
  ---@class duet.test.Child: MiniTest.child
  ---@field home? string the per-case directory, while the child runs
  ---@field setup fun() (re)start the child
  local child = require("mini.test").new_child_neovim()
  local start, stop = child.start, child.stop

  ---Stop the child and remove its directory.
  function child.stop()
    stop()
    if child.home then
      vim.fn.delete(child.home, "rf")
      child.home = nil
    end
  end

  ---Restart the child with the test init, a fresh directory and `env`.
  function child.setup()
    child.stop()
    child.home = H.short_tmp_dir()
    local child_env = vim.tbl_extend("force", H.isolated_env(child.home), env or {})
    -- The child inherits this process's environment, so set it around the start.
    local saved = {}
    for key, value in pairs(child_env) do
      saved[key] = vim.env[key] or false
      vim.env[key] = value
    end
    -- Restore it even when the start fails, or the runner keeps the child's dirs.
    local ok, err = pcall(start, { "-u", "tests/minimal_init.lua" })
    for key, value in pairs(saved) do
      vim.env[key] = value or nil
    end
    if not ok then
      error(err, 0)
    end
    child.lua(BOOTSTRAP)
  end

  return child
end

---Wait until the child's mode is `want`, and return the mode it has then (the last one seen when
---the wait times out). A mode change (startinsert, stopinsert) takes effect only when the child is
---back in its main loop, so poll from here: a wait that runs in the child keeps it out of that
---loop, and never sees the change when it starts first (a child with other events to handle).
---@param child table MiniTest child Neovim
---@param want string e.g. "t"
---@param ms? integer default 2000
---@return string mode
function H.mode_becomes(child, want, ms)
  local mode
  vim.wait(H.timeout(ms or 2000), function()
    mode = child.api.nvim_get_mode().mode
    return mode == want
  end, 10)
  return mode
end

---Wait for `needle` in the terminal of the child's `_G.s` session and click it with `key`.
---@param child table MiniTest child Neovim, with the session in `_G.s`
---@param needle string
---@param key? string default "<C-LeftMouse>"
---@param offset? integer cells after the start of `needle`
---@param rest? string keys sent after the press at the same place, e.g. "<C-LeftDrag>"
function H.click(child, needle, key, offset, rest)
  local eq = require("mini.test").expect.equality
  -- Where `needle` is on the screen, as {row, col} for nvim_input() (0-based). Taken
  -- again for each probe: a float laid out again after it opened has moved.
  child.lua([[_G.locate = function(needle, offset)
      local row
      wait(function()
        row = vim.iter(ipairs(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false))):find(function(_, line)
          return line:find(needle, 1, true) ~= nil
        end)
        return row ~= nil
      end)
      assert(row, "not in the terminal: " .. needle)
      local col = vim.api.nvim_buf_get_lines(s.buf, row - 1, row, false)[1]:find(needle, 1, true)
      local pos = vim.fn.screenpos(s:window(), row, col)
      return { pos.row - 1, pos.col - 1 + offset }
    end]])
  local pos
  -- A click lands in a window only once the screen shows it: until then it goes to the
  -- window below (a new floating terminal), which a slow runner can be clicking. Probe
  -- with a button no test uses until a probe lands in the terminal's window.
  -- A probe that misses can leave Terminal mode or focus another window: put both back
  -- before the next one, as they were before probing.
  child.lua([[
    _G.probed = nil
    _G.modes = {}
    _G.probe_from = { win = vim.api.nvim_get_current_win(), terminal = vim.api.nvim_get_mode().mode == "t" }
    _G.probe_au = vim.api.nvim_create_autocmd("ModeChanged", {
      callback = function()
        table.insert(_G.modes, vim.v.event.old_mode .. ">" .. vim.v.event.new_mode)
      end,
    })
    vim.keymap.set({ "t", "n" }, "<X1Mouse>", function()
      _G.probed = vim.fn.getmousepos().winid
    end, { buffer = s.buf })
    _G.unprobe = function()
      _G.probed = nil
      local mode = vim.api.nvim_get_mode().mode
      if mode ~= "n" and mode ~= "t" then
        vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-N>"), "nx", false)
      end
      if vim.api.nvim_win_is_valid(_G.probe_from.win) then
        vim.api.nvim_set_current_win(_G.probe_from.win)
      end
      if _G.probe_from.terminal and vim.api.nvim_get_mode().mode ~= "t" then
        vim.cmd.startinsert()
      end
      return _G.probe_from.terminal
    end
  ]])
  local landed = false
  for _ = 1, 100 do
    pos = child.lua_get("_G.locate(...)", { needle, offset or 0 })
    child.api.nvim_input(("<X1Mouse><%d,%d>"):format(pos[2], pos[1]))
    if child.lua_get("wait(function() return _G.probed ~= nil end, 100) and _G.probed == s:window()") then
      landed = true
      break
    end
    if child.lua_get("_G.unprobe()") then
      H.mode_becomes(child, "t", 500)
    end
    H.settle(20) -- a pause between probes, so 100 of them span a slow runner's redraw
  end
  child.lua("vim.keymap.del({ 't', 'n' }, '<X1Mouse>', { buffer = s.buf }); vim.api.nvim_del_autocmd(_G.probe_au)")
  if not landed then
    -- What the probes saw, for a runner where they never land.
    landed = child.lua_get(
      [[vim.inspect({
        pos = ...,
        win = s:window(),
        config = s:window() and vim.api.nvim_win_get_config(s:window()),
        mode = vim.api.nvim_get_mode().mode,
        modes = _G.modes,
        current = vim.api.nvim_get_current_win(),
        mouse = vim.o.mouse,
        wins = vim.api.nvim_tabpage_list_wins(0),
        probed = _G.probed,
      })]],
      { pos }
    )
  end
  eq({ needle, landed }, { needle, true })
  local keys = vim.iter({ key or "<C-LeftMouse>", rest and vim.split(rest, " ") or nil }):flatten():totable()
  for _, k in ipairs(keys) do
    child.api.nvim_input(("%s<%d,%d>"):format(k, pos[2], pos[1]))
  end
  -- Time for a click that should do nothing to do something; others are waited for. The
  -- child reads the keys on its own while this process waits (a wait inside the child would
  -- hold its typeahead back).
  H.settle(50)
end

-- The well-formed UTF-8 sequences of more than one byte (RFC 3629, table 3-7 of Unicode).
local UTF8_SEQUENCES = {
  "[\194-\223][\128-\191]",
  "\224[\160-\191][\128-\191]",
  "[\225-\236\238\239][\128-\191][\128-\191]",
  "\237[\128-\159][\128-\191]",
  "\240[\144-\191][\128-\191][\128-\191]",
  "[\241-\243][\128-\191][\128-\191][\128-\191]",
  "\244[\128-\143][\128-\191][\128-\191]",
}

---Whether `s` is valid UTF-8, checked apart from `duet.utf8`'s `repair`: with every
---well-formed sequence replaced by an ASCII byte (so no two bytes join), no byte above 0x7F is left.
---@param s string
---@return boolean
function H.is_utf8(s)
  for _, pattern in ipairs(UTF8_SEQUENCES) do
    s = s:gsub(pattern, "x")
  end
  return s:find("[\128-\255]") == nil
end

---Whether the running Neovim's markdown_inline highlights query conceals a backslash escape's
---backslash (it shows it up to 0.12, hides it from 0.13): what an explanation page shows, so
---tests of the page's widths expect what the query does.
---@return boolean
function H.query_hides_escape()
  local text = "\\*"
  local tree = vim.treesitter.get_string_parser(text, "markdown_inline"):parse()[1]
  local query = assert(vim.treesitter.query.get("markdown_inline", "highlights"))
  for id, node, metadata in query:iter_captures(tree:root(), text) do
    local conceal = metadata.conceal
    if conceal == nil and metadata[id] then
      conceal = metadata[id].conceal
    end
    if node:type() == "backslash_escape" and conceal ~= nil then
      return true
    end
  end
  return false
end

return H
