local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local function checkhealth()
  child.cmd("checkhealth duet")
  return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

local function has(text, needle)
  return text:find(needle, 1, true) ~= nil
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = child.setup,
    post_once = child.stop,
  },
})

T["shows the Neovim version and git"] = function()
  local report = checkhealth()
  eq(has(report, "OK Neovim " .. child.lua_get("tostring(vim.version())")), true)
  eq(has(report, "OK git found on PATH"), true)
  eq(has(report, "OK setup() not called, using the default config"), true)
  eq(has(report, "log file: "), true)
  eq(has(report, "OK MCP bridge: " .. vim.fs.normalize(vim.fn.getcwd()) .. "/bridge/mcp.lua"), true)
  -- A checkout's version.
  eq(has(report, "version: dev"), true)
  -- #557: the icons' font is said, not checked.
  eq(
    has(
      report,
      "duet's icons (signs, statusline, terminal title) need a Nerd Font (v3) in your terminal: "
        .. "see :help |duet-requirements| to use plain characters instead"
    ),
    true
  )
end

T["reports no MCP bridge as an error"] = function()
  child.lua([[
    require("duet.launch").bridge_dir = function()
      return nil
    end
  ]])
  local report = checkhealth()
  local beside = vim.fs.normalize(vim.fn.getcwd()) .. "/bridge"
  eq(
    has(
      report,
      "ERROR MCP bridge not found: no bridge/mcp.lua next to duet's Lua modules ("
        .. beside
        .. ") nor in duet's directory on 'runtimepath'"
    ),
    true
  )
  eq(has(report, "with LuaRocks, check that the rock's directory is on 'runtimepath'"), true)
end

T["reports config problems"] = MiniTest.new_set({
  parametrize = {
    { "unknown keys", "{ foo = 1 }", "WARNING unknown option(s): foo" },
    { "invalid values", "{ terminal = 'x' }", "ERROR invalid config: terminal: expected table, got string" },
    { "a valid config", "{ agent = 'claude' }", "OK config is valid" },
  },
})

T["reports config problems"]["%s"] = function(_, opts, expected)
  child.lua("require('duet').setup(" .. opts .. ")")
  eq(has(checkhealth(), expected), true)
end

T["reports opening links with a click"] = MiniTest.new_set({
  parametrize = {
    { "the mouse on", "a", "{}", "OK <C-LeftMouse> opens links ('mouse' is \"a\")" },
    {
      "the mouse off",
      "",
      "{}",
      "WARNING 'mouse' is \"\", so the terminal gets no mouse clicks and <C-LeftMouse> cannot open links",
    },
    {
      "the mouse only in Insert mode",
      "i",
      "{}",
      "WARNING 'mouse' is \"i\", so the terminal gets no mouse clicks and <C-LeftMouse> cannot open links",
    },
    { "the mouse in Normal mode", "n", "{}", "OK <C-LeftMouse> opens links ('mouse' is \"n\")" },
    {
      "the click turned off",
      "",
      "{ terminal = { keys = { ['<C-LeftMouse>'] = false } } }",
      "no key in terminal.keys opens a link with a mouse click",
    },
  },
})

T["reports opening links with a click"]["with %s"] = function(_, mouse, opts, expected)
  child.o.mouse = mouse
  child.lua("require('duet').setup(" .. opts .. ")")
  local report = checkhealth()
  eq({ expected, has(report, expected) }, { expected, true })
  -- Without a key to click, an empty 'mouse' is no problem.
  eq(has(report, "WARNING 'mouse'"), not mouse:find("[an]") and opts == "{}")
end

T["warns about a key that opens links but is not a click"] = function()
  child.lua("require('duet').setup({ terminal = { keys = { gf = 'open_link_mouse' } } })")
  eq(has(checkhealth(), "WARNING gf opens the link under the mouse but is not a mouse click"), true)
end

T["gh"] = MiniTest.new_set({
  parametrize = {
    { "found", true },
    { "missing", false },
  },
})

-- gh is optional: an ok line with its path when it is on PATH, info otherwise, never a warning.
T["gh"]["is reported on PATH or as optional"] = function(_, found)
  -- PATH is only the case's bin dir, so a gh installed on the machine is not found.
  local bin = h.tmp_dir()
  if found then
    h.write_file(bin, "gh", "#!/bin/sh\nexit 0\n")
    vim.uv.fs_chmod(vim.fs.joinpath(bin, "gh"), tonumber("755", 8))
  end
  child.lua("vim.env.PATH = ...", { bin })
  local report = checkhealth()
  local gh = vim.fs.joinpath(bin, "gh")
  eq(has(report, "OK gh found: " .. gh), found)
  eq(
    has(report, "gh not found on PATH: an agent walking you through a pull request reads it with git alone"),
    not found
  )
  eq(report:find("WARNING gh", 1, true), nil)
  eq(report:find("ERROR gh", 1, true), nil)
end

T["a failing check does not hide the others"] = function()
  child.lua([[
    local health = require("duet.health")
    health.register("broken", function() error("oops") end)
    health.register("after", function() vim.health.ok("still runs") end)
  ]])
  local report = checkhealth()
  eq(has(report, "check failed:"), true)
  eq(has(report, "oops"), true)
  eq(has(report, "OK still runs"), true)
  eq(has(report, "OK git found on PATH"), true)
end

T["register() replaces a check with the same name"] = function()
  child.lua([[
    local health = require("duet.health")
    health.register("extra", function() vim.health.ok("first") end)
    health.register("extra", function() vim.health.ok("second") end)
  ]])
  local report = checkhealth()
  eq(has(report, "OK first"), false)
  eq(has(report, "OK second"), true)
end

T["agents"] = MiniTest.new_set()

---Write an executable script and return its path.
---@param lines string[] script body, after the shebang
---@return string path
local function script(lines)
  local path = h.tmp_dir() .. "/fake-claude"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), path)
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return path
end

---Write an executable script that prints `output` and exits with `code`.
local function fake_bin(output, code)
  return script({ ("echo '%s'"):format(output), ("exit %d"):format(code or 0) })
end

local function setup_child(opts)
  child.lua("require('duet').setup(...)", { opts })
end

T["agents"]["reports a missing binary as an error"] = function()
  setup_child({ agents = { claude = { cmd = { "duet-no-such-binary" } } } })
  local report = checkhealth()
  eq(has(report, "ERROR claude (default): `duet-no-such-binary` not found on PATH"), true)
  eq(has(report, "set `agents.claude.cmd` to the full path"), true)
end

T["agents"]["reports a full path that is not executable as an error"] = function()
  local missing = h.tmp_dir() .. "/no-such-claude"
  setup_child({ agents = { claude = { cmd = { missing } } } })
  local report = checkhealth()
  eq(has(report, ("ERROR claude (default): `%s` is not an executable file"):format(missing)), true)
  eq(has(report, "Check `agents.claude.cmd`"), true)
  eq(has(report, ("`%s` not found on PATH"):format(missing)), false)
end

T["agents"]["reports the binary and its version"] = function()
  local bin = fake_bin("9.9.9 (Claude Code)")
  setup_child({ agents = { claude = { cmd = { bin } } } })
  local report = checkhealth()
  eq(has(report, ("OK claude (default): `%s` → %s"):format(bin, vim.fn.exepath(bin))), true)
  eq(has(report, "OK claude version: 9.9.9 (Claude Code)"), true)
end

T["agents"]["warns when --version fails"] = function()
  local bin = fake_bin("boom", 3)
  setup_child({ agents = { claude = { cmd = { bin } } } })
  local report = checkhealth()
  eq(has(report, ("WARNING %s --version exited with 3"):format(bin)), true)
  -- The sign-in is not checked then: one warning is enough.
  eq(has(report, "signed in"), false)
end

T["agents"]["runs the whole cmd for the version, without args"] = function()
  -- A wrapper: it prints the version only when called as `<bin> wrapped --version`.
  local bin = script({
    'if [ "$1" = wrapped ] && [ "$2" = --version ] && [ "$#" -eq 2 ]; then',
    "  echo '9.9.9 (Claude Code)'; exit 0",
    "fi",
    'echo "unexpected: $*" >&2; exit 1',
  })
  setup_child({ agents = { claude = { cmd = { bin, "wrapped" }, args = { "--model", "opus" } } } })
  eq(has(checkhealth(), "OK claude version: 9.9.9 (Claude Code)"), true)
end

---Ask the launch's version probe for claude in `cwd`, as a session start there does.
---@param cwd string
---@return string|nil version
local function launch_version(cwd)
  local version =
    child.lua_get("require('duet.launch').agent_version(require('duet.agents').get('claude'), ...)", { cwd })
  return version ~= vim.NIL and version or nil
end

T["agents"]["warns about a root whose sessions started without the version the CLI says now"] = function()
  -- The first `--version` fails (as a slow first run does), the next ones answer.
  local marker = h.tmp_dir() .. "/asked"
  local bin = script({
    ("if [ ! -e %s ]; then touch %s; exit 1; fi"):format(marker, marker),
    "echo '9.9.9 (Claude Code)'",
  })
  setup_child({ agents = { claude = { cmd = { bin } } } })
  local root = h.tmp_dir()
  eq(launch_version(root), nil)
  local report = checkhealth()
  eq(
    has(
      report,
      ("WARNING claude: no version from `%s --version` when a session started in %s (exit 1), though it answers now: "):format(
        bin,
        root
      ) .. "sessions started there lacked the parts that need the version"
    ),
    true
  )
  eq(has(report, "duet keeps the failure until Neovim restarts, then asks again"), true)
end

T["agents"]["warns about a probe still answering, and not about a root with the version"] = function()
  -- The first `--version` in `slow` (the launch's) answers late; the others at once.
  local slow = h.tmp_dir()
  local marker = h.tmp_dir() .. "/asked"
  local bin = script({
    ('if [ "$(pwd -P)" = "%s" ] && [ ! -e %s ]; then touch %s; sleep 30; fi'):format(
      assert(vim.uv.fs_realpath(slow)),
      marker,
      marker
    ),
    "echo '9.9.9 (Claude Code)'",
  })
  setup_child({ agents = { claude = { cmd = { bin } } } })
  local fast = h.tmp_dir()
  eq(launch_version(fast), "9.9.9 (Claude Code)")
  child.lua("require('duet.launch').VERSION_TIMEOUT_MS = 100")
  eq(launch_version(slow), nil)
  -- The launch's probe is the first in `slow`, so health's own answers at once.
  eq(
    h.wait(function()
      return vim.uv.fs_stat(marker) ~= nil
    end, 2000),
    true
  )
  local report = checkhealth()
  eq(has(report, ("when a session started in %s (still answering after 0.1 s)"):format(slow)), true)
  eq(has(report, "It is still answering: the next session there gets the version once it has"), true)
  eq(has(report, "when a session started in " .. fast), false)
end

T["agents"]["gives no warning when every root has the version"] = function()
  local bin = fake_bin("9.9.9 (Claude Code)")
  setup_child({ agents = { claude = { cmd = { bin } } } })
  eq(launch_version(h.tmp_dir()), "9.9.9 (Claude Code)")
  eq(has(checkhealth(), "no version from"), false)
end

-- #319: `claude auth status` (JSON), run as the agent runs: the whole cmd, with its env.
T["agents"]["says whether claude is signed in, never the account"] = function()
  local bin = script({
    'if [ "$1" = wrapped ] && [ "$2 $3" = "auth status" ] && [ "$#" -eq 3 ]; then',
    [[  printf '{"loggedIn":%s,"authMethod":"claude.ai","email":"someone@example.com"}\n' "$FAKE_LOGGED_IN"]],
    '  [ "$FAKE_LOGGED_IN" = true ]; exit $?',
    "fi",
    "echo '9.9.9 (Claude Code)'",
  })
  local cases = {
    { logged_in = "true", want = "OK claude: signed in (claude.ai)" },
    { logged_in = "false", want = "WARNING claude: not signed in" },
  }
  for _, case in ipairs(cases) do
    setup_child({
      agents = { claude = { cmd = { bin, "wrapped" }, args = { "--x" }, env = { FAKE_LOGGED_IN = case.logged_in } } },
    })
    local report = checkhealth()
    eq({ case.logged_in, has(report, case.want), has(report, "example.com") }, { case.logged_in, true, false })
    if case.logged_in == "false" then
      eq(has(report, "Run `claude auth login`"), true)
    end
  end
end

T["agents"]["says when it cannot tell whether claude is signed in"] = function()
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  local report = checkhealth()
  eq(has(report, "could not tell whether claude is signed in: `claude auth status` gave no JSON"), true)
  -- Its stdout is not shown (it may name the account).
  eq(has(report, "gave no JSON:"), false)
end

-- `claude auth status` came with 2.1.40: an older claude does not get it.
T["agents"]["checks no sign-in with a Claude Code older than 2.1.40, or a version it cannot read"] = function()
  local dir = h.tmp_dir()
  local cases = {
    {
      version = "2.1.39 (Claude Code)",
      want = "sign-in not checked: `claude auth status` needs Claude Code 2.1.40 or later",
    },
    { version = "Claude Code", want = "sign-in not checked: cannot read the version" },
  }
  for i, case in ipairs(cases) do
    local args = ("%s/args-%d"):format(dir, i)
    local bin = script({
      ('echo "$*" >> %s'):format(args),
      ("echo '%s'"):format(case.version),
    })
    setup_child({ agents = { claude = { cmd = { bin } } } })
    local report = checkhealth()
    eq({ case.version, has(report, case.want), has(report, "signed in:") }, { case.version, true, false })
    -- Then `--help`, for --plugin-dir (the skills).
    eq(vim.fn.readfile(args), { "--version", "--help" })
  end
end

-- #478: StopFailure came with 2.1.78: an older claude's status stays busy after an API error.
T["agents"]["says when claude is too old for StopFailure"] = function()
  local info = "agent status: a turn that an API error ends stays busy until the next one: "
    .. "StopFailure needs Claude Code 2.1.78 or later"
  local cases = {
    { version = "2.1.77 (Claude Code)", want = true },
    { version = "2.1.78 (Claude Code)", want = false },
    { version = "Claude Code", want = false },
    -- duet's hooks are off with the user's --settings: said so instead.
    { version = "2.1.77 (Claude Code)", args = { "--settings", "/mine.json" }, want = false },
  }
  for _, case in ipairs(cases) do
    setup_child({ agents = { claude = { cmd = { fake_bin(case.version) }, args = case.args } } })
    eq({ case.version, case.args, has(checkhealth(), info) }, { case.version, case.args, case.want })
  end
end

-- #476: PostToolUseFailure came with 2.1.119: with an older claude, a granted tool that fails
-- leaves needs you until the screen shows work or the turn ends.
T["agents"]["says when claude is too old for PostToolUseFailure"] = function()
  local info = "agent status: needs you stays until the screen shows work or the turn ends when a granted tool fails: "
    .. "PostToolUseFailure needs Claude Code 2.1.119 or later"
  local cases = {
    { version = "2.1.118 (Claude Code)", want = true },
    { version = "2.1.119 (Claude Code)", want = false },
    { version = "Claude Code", want = false },
    -- duet's hooks are off with the user's --settings: said so instead.
    { version = "2.1.118 (Claude Code)", args = { "--settings", "/mine.json" }, want = false },
  }
  for _, case in ipairs(cases) do
    setup_child({ agents = { claude = { cmd = { fake_bin(case.version) }, args = case.args } } })
    eq({ case.version, case.args, has(checkhealth(), info) }, { case.version, case.args, case.want })
  end
end

-- #344: duet's skills need `--plugin-dir`, which `claude --help` lists.
T["agents"]["warns when claude has no --plugin-dir for the skills"] = function()
  local bin = script({
    'if [ "$1" = --help ]; then echo "  $FAKE_HELP"; exit 0; fi',
    "echo '9.9.9 (Claude Code)'",
  })
  local warning = "WARNING this Claude Code has no `--plugin-dir`: a session with duet's skills cannot start"
  local cases = {
    { help = "--plugin-dir <path>  Load a plugin", ok = true, warn = false },
    { help = "--plugin-url <url>  Fetch a plugin", ok = false, warn = true },
    { help = "--plugin-url <url>", skills = false, ok = false, warn = false },
  }
  for _, case in ipairs(cases) do
    setup_child({ skills = case.skills, agents = { claude = { cmd = { bin }, env = { FAKE_HELP = case.help } } } })
    local report = checkhealth()
    eq(
      { case.help, has(report, "OK skills: `--plugin-dir` loads duet's plugin"), has(report, warning) },
      { case.help, case.ok, case.warn }
    )
    if case.warn then
      eq(has(report, "set `skills = false`"), true)
    end
  end
end

-- Both checks run in the environment the agent gets: without an outer Claude Code session's
-- variables, unless agents.claude.env sets them, and with agents.claude.env.
T["agents"]["runs its checks without an outer session's variables, with agents.claude.env"] = function()
  local dir = h.tmp_dir()
  local bin = script({
    ('env > %s/env-"$1"'):format(dir),
    "if [ \"$1\" = auth ]; then echo '{\"loggedIn\":true}'; else echo '9.9.9 (Claude Code)'; fi",
  })
  child.lua("vim.env.CLAUDECODE = '1'; vim.env.CLAUDE_PID = '42'; vim.env.DUET_KEPT = 'yes'")
  setup_child({ agents = { claude = { cmd = { bin }, env = { CLAUDE_PID = "7", DUET_ADDED = "here" } } } })
  local report = checkhealth()
  eq(has(report, "OK claude version: 9.9.9 (Claude Code)"), true)
  eq(has(report, "OK claude: signed in"), true)
  for _, name in ipairs({ "--version", "auth" }) do
    local env = {}
    for _, line in ipairs(vim.fn.readfile(dir .. "/env-" .. name)) do
      local key, value = line:match("^([%w_]+)=(.*)$")
      if key then
        env[key] = value
      end
    end
    eq({ name, env.CLAUDECODE, env.CLAUDE_PID, env.DUET_KEPT, env.DUET_ADDED }, { name, nil, "7", "yes", "here" })
  end
end

---Write `settings` as JSON to `path` in the child (its directory made).
---@param path string
---@param settings table
local function write_settings(path, settings)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ vim.json.encode(settings) }, path)
end

local PLAN_HOOK = {
  hooks = {
    PreToolUse = { { matcher = "ExitPlanMode", hooks = { { type = "command", command = "plan-check" } } } },
  },
}

T["agents"]["warns about another ExitPlanMode hook in Claude Code's settings, and reads them only"] = function()
  local home = assert(child.home, "the child has no home")
  local config_dir = home .. "/claude-config"
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { config_dir })
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  eq(has(checkhealth(), "OK plan review: no other ExitPlanMode hook found"), true)

  write_settings(config_dir .. "/settings.json", PLAN_HOOK)
  local project = child.lua_get("vim.fn.getcwd()")
  -- The project's files are read in its root (the git root), not in the current directory.
  local dir = h.git_repo()
  vim.fn.mkdir(dir .. "/sub", "p")
  child.lua("vim.cmd.cd(...)", { dir .. "/sub" })
  write_settings(dir .. "/sub/.claude/settings.local.json", PLAN_HOOK)
  write_settings(dir .. "/.claude/settings.local.json", { enabledPlugins = { ["revdiff-planning@umputun"] = true } })
  local before = vim.fn.readfile(config_dir .. "/settings.json")
  local report = checkhealth()
  eq(
    has(
      report,
      ('WARNING %s/settings.json: PreToolUse hook "ExitPlanMode": plan-check runs with duet\'s plan review'):format(
        config_dir
      )
    ),
    true
  )
  eq(has(report, "settings.local.json: plugin revdiff-planning@umputun runs with duet's plan review"), true)
  eq(has(report, "set `plan.enabled = false`"), true)
  eq(has(report, "no other ExitPlanMode hook found"), false)
  eq(has(report, "sub/.claude"), false)
  eq(vim.fn.readfile(config_dir .. "/settings.json"), before)
  child.lua("vim.cmd.cd(...)", { project })

  -- With plan review off, nothing to warn about.
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } }, plan = { enabled = false } })
  report = checkhealth()
  eq(has(report, "plan-check"), false)
  eq(has(report, "plan review:"), false)
end

T["agents"]["a hook of every tool is info, not a warning; ~/.claude/settings.json is read once in ~"] = function()
  local home = child.lua_get("vim.uv.os_homedir()")
  child.lua("vim.env.CLAUDE_CONFIG_DIR = nil; vim.cmd.cd(...)", { home })
  write_settings(home .. "/.claude/settings.json", {
    hooks = {
      PreToolUse = {
        { matcher = "*", hooks = { { type = "command", command = "audit-all" } } },
        { matcher = "ExitPlanMode", hooks = { { type = "command", command = "plan-check" } } },
      },
    },
  })
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  local report = checkhealth()
  local _, infos = report:gsub('%- ~/.claude/settings.json: PreToolUse hook "%*": audit%-all runs for every tool', "")
  local _, warnings = report:gsub('WARNING ~/.claude/settings.json: PreToolUse hook "ExitPlanMode": plan%-check', "")
  eq({ infos, warnings }, { 1, 1 })
  eq(has(report, "audit-all runs with duet's plan review"), false)
end

T["agents"]["warns that --settings in agents.claude.cmd or args turns plan review and status off, and checks no hooks"] = function()
  local bin = fake_bin("9.9.9 (Claude Code)")
  local both = "WARNING plan review and agent status are off: agents.claude.cmd or args pass --settings"
  -- Only the status off (plan review disabled): info, not a warning.
  local status_only = "agent status is off: agents.claude.cmd or args pass --settings"
  local cases = {
    { name = "args", claude = { cmd = { bin }, args = { "--settings=/mine.json" } }, warn = both },
    { name = "a wrapper's cmd", claude = { cmd = { bin, "--settings", "/wrap.json" } }, warn = both },
    {
      name = "plan review disabled",
      claude = { cmd = { bin }, args = { "--settings=/x" } },
      plan = false,
      warn = status_only,
    },
    { name = "other args", claude = { cmd = { bin }, args = { "--model", "opus" } } },
  }
  for _, case in ipairs(cases) do
    setup_child({ agents = { claude = case.claude }, plan = { enabled = case.plan ~= false } })
    local report = checkhealth()
    -- Plan review off: no word about other hooks either.
    local checked = has(report, "OK plan review: no other ExitPlanMode hook found")
    eq({ case.name, has(report, both), has(report, status_only), has(report, "WARNING " .. status_only), checked }, {
      case.name,
      case.warn == both,
      case.warn == status_only,
      false,
      not case.warn and case.plan ~= false,
    })
  end
end

T["agents"]["warns about a settings file it cannot read, and claims no ok then; a blank one is none"] = function()
  local config_dir = assert(child.home, "the child has no home") .. "/claude-config"
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { config_dir })
  vim.fn.mkdir(config_dir, "p")
  vim.fn.writefile({ "{ not json" }, config_dir .. "/settings.json")
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  local report = checkhealth()
  eq(has(report, ("WARNING cannot read %s/settings.json: "):format(config_dir)), true)
  eq(has(report, "no other ExitPlanMode hook found"), false)
  -- A missing file is no warning, nor a blank one.
  for _, content in ipairs({ false, { "", "  " } }) do
    if content then
      vim.fn.writefile(content, config_dir .. "/settings.json")
    else
      vim.fn.delete(config_dir .. "/settings.json")
    end
    report = checkhealth()
    eq(has(report, "cannot read"), false)
    eq(has(report, "OK plan review: no other ExitPlanMode hook found"), true)
  end
end

T["agents"]["never opens a settings path that is not a regular file; reads a symlink to one"] = function()
  local home = assert(child.home, "the child has no home")
  -- No user settings: only the project root's file is checked.
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { home .. "/no-claude-config" })
  local target = home .. "/real-settings.json"
  write_settings(target, PLAN_HOOK)
  local cases = {
    {
      name = "a FIFO",
      make = function(path)
        h.run({ "mkfifo", path })
      end,
      special = true,
    },
    {
      name = "a symlink to /dev/zero",
      make = function(path)
        assert(vim.uv.fs_symlink("/dev/zero", path))
      end,
      special = true,
    },
    {
      name = "a symlink to a regular file",
      make = function(path)
        assert(vim.uv.fs_symlink(target, path))
      end,
    },
  }
  for _, case in ipairs(cases) do
    local root = h.git_repo()
    vim.fn.mkdir(root .. "/.claude", "p")
    local path = root .. "/.claude/settings.json"
    case.make(path)
    child.lua("vim.cmd.cd(...)", { root })
    setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
    local report = checkhealth()
    local shown = child.lua_get("vim.fn.fnamemodify(..., ':~')", { path })
    local hook = ('WARNING %s: PreToolUse hook "ExitPlanMode": plan-check'):format(shown)
    eq({
      case.name,
      has(report, ("WARNING cannot read %s: not a regular file"):format(shown)),
      has(report, hook),
      has(report, "no other ExitPlanMode hook found"),
    }, { case.name, case.special == true, not case.special, false })
  end
end

T["agents"]["keeps the warning of a regular settings file it cannot open"] = function()
  local home = assert(child.home, "the child has no home")
  local config_dir = home .. "/claude-config"
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { config_dir })
  write_settings(config_dir .. "/settings.json", PLAN_HOOK)
  assert(vim.uv.fs_chmod(config_dir .. "/settings.json", 0))
  if vim.uv.fs_access(config_dir .. "/settings.json", "R") then
    MiniTest.skip("a mode 000 file is still readable here (root?)")
  end
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  local report = checkhealth()
  eq(has(report, ("WARNING cannot read %s/settings.json: "):format(config_dir)), true)
  eq(has(report, "not a regular file"), false)
  eq(has(report, "no other ExitPlanMode hook found"), false)
end

T["agents"]["warns about a settings file under a directory it cannot search, and claims no ok then"] = function()
  local home = assert(child.home, "the child has no home")
  -- No user settings: only the project root's files are checked.
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { home .. "/no-claude-config" })
  local root = h.git_repo()
  local dir = root .. "/.claude"
  write_settings(dir .. "/settings.json", PLAN_HOOK)
  assert(vim.uv.fs_chmod(dir, 0))
  MiniTest.finally(function()
    vim.uv.fs_chmod(dir, tonumber("755", 8))
  end)
  if vim.uv.fs_stat(dir .. "/settings.json") then
    MiniTest.skip("a mode 000 directory is still searchable here (root?)")
  end
  child.lua("vim.cmd.cd(...)", { root })
  setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
  local report = checkhealth()
  local shown = child.lua_get("vim.fn.fnamemodify(..., ':~')", { dir .. "/settings.json" })
  eq(has(report, ("WARNING cannot read %s: EACCES: permission denied\n"):format(shown)), true)
  eq(has(report, "no other ExitPlanMode hook found"), false)
end

T["agents"]["takes a path under a regular file or a dangling symlink for a missing settings file"] = function()
  local home = assert(child.home, "the child has no home")
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { home .. "/no-claude-config" })
  local cases = {
    {
      name = "under a regular file (ENOTDIR)",
      make = function(root)
        h.write_file(root, ".claude", "a file, not a directory\n")
      end,
    },
    {
      name = "a dangling symlink",
      make = function(root)
        vim.fn.mkdir(root .. "/.claude", "p")
        assert(vim.uv.fs_symlink(root .. "/gone.json", root .. "/.claude/settings.json"))
      end,
    },
  }
  for _, case in ipairs(cases) do
    local root = h.git_repo()
    case.make(root)
    child.lua("vim.cmd.cd(...)", { root })
    setup_child({ agents = { claude = { cmd = { fake_bin("9.9.9 (Claude Code)") } } } })
    local report = checkhealth()
    eq({
      case.name,
      has(report, "cannot read"),
      has(report, "OK plan review: no other ExitPlanMode hook found"),
    }, { case.name, false, true })
  end
end

T["agents"]["CLAUDE_CONFIG_DIR of agents.claude.env wins over the editor's"] = function()
  local home = assert(child.home, "the child has no home")
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { home .. "/editor-dir" })
  write_settings(home .. "/agent-dir/settings.json", PLAN_HOOK)
  local claude = { cmd = { fake_bin("9.9.9 (Claude Code)") }, env = { CLAUDE_CONFIG_DIR = home .. "/agent-dir" } }
  setup_child({ agents = { claude = claude } })
  eq(has(checkhealth(), ('WARNING %s/agent-dir/settings.json: PreToolUse hook "ExitPlanMode"'):format(home)), true)
end

T["agents"]["reports an unknown default agent as an error"] = function()
  setup_child({ agent = "nope" })
  eq(
    has(checkhealth(), "ERROR agents: unknown agent 'nope' (available: claude, codex, copilot, kiro, opencode, pi)"),
    true
  )
end

T["agents"]["warns about overrides for an unknown agent"] = function()
  setup_child({ agents = { claude = { cmd = { fake_bin("1.0") } }, nope = { args = {} } } })
  eq(
    has(checkhealth(), "WARNING agents: unknown agent 'nope' (available: claude, codex, copilot, kiro, opencode, pi)"),
    true
  )
end

T["agents"]["lists features a registered agent lacks"] = function()
  child.lua([[
    h.fake_agent({
      name = "basic",
      cmd = { "sh" },
      capabilities = { mcp = false, plan_hook = false, system_prompt = true },
      launch = function() end,
    })
  ]])
  setup_child({ agent = "basic" })
  local report = checkhealth()
  -- A bare name shows the file it resolved to on PATH.
  eq(has(report, ("OK basic (default): `sh` → %s"):format(vim.fn.exepath("sh"))), true)
  eq(has(report, "basic: not supported, so disabled: agent → editor tools (MCP), plan review"), true)
end

return T
