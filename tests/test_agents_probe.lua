local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

---@return table the module
local function probe()
  return require("duet.agents.probe")
end

---The calls of a stubbed vim.system and the health warnings, while `fn` runs. `given` is what
---wait() gives (false: nil, no answer), or `{ throw = <err> }` for a command that could not run.
---The clock (vim.uv.hrtime) is stubbed too: each wait() lasts `elapsed_ms` (default 0).
---@param given table|false
---@param fn fun(): any
---@param elapsed_ms? integer
---@param spawn_ms? integer how long vim.system takes to start the command (default 0)
---@return any value what `fn` gave
---@return table[] calls each `{ argv, opts, ms }`
---@return string[] warnings
local function stubbed(given, fn, elapsed_ms, spawn_ms)
  local system, warn, hrtime = vim.system, vim.health.warn, vim.uv.hrtime
  local calls, warnings = {}, {}
  local now = 0
  rawset(vim.uv, "hrtime", function()
    return now
  end)
  -- selene: allow(incorrect_standard_library_use)
  vim.system = function(argv, opts)
    if given and given.throw then
      error(given.throw, 0)
    end
    local call = { argv, opts }
    table.insert(calls, call)
    now = now + (spawn_ms or 0) * 1e6
    return {
      wait = function(_, ms)
        call[3] = ms
        now = now + (elapsed_ms or 0) * 1e6
        return given or nil
      end,
    }
  end
  rawset(vim.health, "warn", function(msg)
    table.insert(warnings, msg)
  end)
  local ok, value = pcall(fn)
  -- selene: allow(incorrect_standard_library_use)
  vim.system = system
  rawset(vim.health, "warn", warn)
  rawset(vim.uv, "hrtime", hrtime)
  eq({ ok, ok or value }, { true, true })
  return value, calls, warnings
end

local AGENT = { name = "fake", cmd = { "env", "A=1", "my cli" }, args = { "--never" } }
local LABEL = "env A=1 'my cli' --version"
local NO_ANSWER = { code = 124, signal = 9, stdout = "", stderr = "" }

-- Each case: what wait() gives, then the result of version() (`result` "given": as given), and
-- its warning.
T["version()"] = MiniTest.new_set({
  parametrize = {
    {
      "success",
      { code = 0, signal = 0, stdout = "cli 1.2.3\n", stderr = "" },
      { out = "cli 1.2.3\n", result = "given" },
      {},
    },
    {
      "success with no output",
      { code = 0, signal = 0, stderr = "" },
      { out = "", result = "given" },
      {},
    },
    {
      "cannot run",
      { throw = "ENOENT: no such file or directory\nat the spawn" },
      {
        failure = LABEL .. " failed: ENOENT: no such file or directory",
        result = "ENOENT: no such file or directory\nat the spawn",
      },
      { LABEL .. " failed: ENOENT: no such file or directory\nat the spawn" },
    },
    {
      "a nil result",
      false,
      { failure = LABEL .. " did not answer in time", result = NO_ANSWER },
      { LABEL .. " did not answer in time" },
    },
    {
      "124 with signal 9",
      { code = 124, signal = 9, stdout = "partial", stderr = "half" },
      { failure = LABEL .. " did not answer in time", result = NO_ANSWER },
      { LABEL .. " did not answer in time" },
    },
    {
      "a real exit 124",
      { code = 124, signal = 0, stdout = "", stderr = "timed out upstream\n" },
      { failure = LABEL .. " exited with 124: timed out upstream", result = "given" },
      { LABEL .. " exited with 124: timed out upstream" },
    },
    {
      "exit N with stderr",
      { code = 3, signal = 0, stdout = "", stderr = "boom\n" },
      { failure = LABEL .. " exited with 3: boom", result = "given" },
      { LABEL .. " exited with 3: boom" },
    },
    {
      "exit N without stderr",
      { code = 2, signal = 0, stdout = "out" },
      { failure = LABEL .. " exited with 2", result = "given" },
      { LABEL .. " exited with 2" },
    },
    {
      "multi-line stderr",
      { code = 1, signal = 0, stdout = "", stderr = "\n  \n  first line  \nsecond line\n" },
      { failure = LABEL .. " exited with 1: first line", result = "given" },
      { LABEL .. " exited with 1: first line  \nsecond line" },
    },
  },
})

T["version()"]["%s"] = function(_, given, want, want_warnings)
  local result, calls, warnings = stubbed(given, function()
    return probe().new(AGENT):version()
  end)
  if want.result == "given" then
    want = vim.tbl_extend("force", want, { result = given })
  end
  eq(result, vim.tbl_extend("force", { label = LABEL }, want))
  eq(warnings, want_warnings)
  eq((result.out == nil) ~= (result.failure == nil), true)
  if not (given and given.throw) then
    eq(calls[1][1], { "env", "A=1", "my cli", "--version" })
  end
end

-- Each case: what wait() gives, how long it took (the bound is 3000 ms), and the failure, if
-- any. A wait that lasts the whole bound did not answer, whatever it gave (Neovim 0.13's
-- vim.system stops a CLI with SIGTERM, and gives a wrapper that exited its own exit code).
T["the bound ran out"] = MiniTest.new_set({
  parametrize = {
    { "124 with signal 15", { code = 124, signal = 15, stdout = "part", stderr = "" }, 3000, "no answer" },
    { "124 with signal 0", { code = 124, signal = 0, stdout = "", stderr = "" }, 3001, "no answer" },
    { "exit 0, its child keeping stdout open", { code = 0, signal = 0, stdout = "now\n" }, 3000, "no answer" },
    { "exit 3", { code = 3, signal = 0, stdout = "", stderr = "boom" }, 3500, "no answer" },
    { "a quick 124 with signal 15", { code = 124, signal = 15, stderr = "" }, 2999, "exited with 124" },
    { "exit 0 just in time", { code = 0, signal = 0, stdout = "cli 1.0\n" }, 2999, nil },
  },
})

T["the bound ran out"]["%s"] = function(_, given, elapsed_ms, want)
  local result, _, warnings = stubbed(given, function()
    return probe().new(AGENT):version()
  end, elapsed_ms)
  if want == "no answer" then
    eq(result, { label = LABEL, failure = LABEL .. " did not answer in time", result = NO_ANSWER })
    eq(warnings, { LABEL .. " did not answer in time" })
  elseif want then
    eq(result.failure, ("%s %s"):format(LABEL, want))
    eq(result.result, given)
  else
    eq(result, { label = LABEL, out = given.stdout, result = given })
    eq(warnings, {})
  end
end

T["run()"] = MiniTest.new_set()

T["run()"]["reports nothing; runs cmd plus the words, never the agent's args"] = function()
  local given = { code = 1, signal = 0, stdout = "", stderr = "not signed in\n" }
  local result, calls, warnings = stubbed(given, function()
    return probe().new(AGENT):run({ "whoami", "--json" })
  end)
  eq(warnings, {})
  eq(result, {
    label = "env A=1 'my cli' whoami --json",
    failure = "env A=1 'my cli' whoami --json exited with 1: not signed in",
    result = given,
  })
  eq(calls[1][1], { "env", "A=1", "my cli", "whoami", "--json" })
end

T["run()"]["gives an error string or a timed-out result, never nil"] = function()
  local result = stubbed({ throw = "spawn failed" }, function()
    return probe().new(AGENT):run({ "whoami" })
  end)
  eq(result.result, "spawn failed")
  result = stubbed(false, function()
    return probe().new(AGENT):run({ "whoami" })
  end)
  eq(result.result, NO_ANSWER)
end

T["run()"]["runs in cwd, the editor's when none is given"] = function()
  local ok = { code = 0, signal = 0, stdout = "", stderr = "" }
  local _, calls = stubbed(ok, function()
    local cli = probe().new(AGENT)
    cli:run({ "a" }, "/some/project")
    cli:run({ "b" })
  end)
  eq(calls[1][2].cwd, "/some/project")
  eq(calls[2][2].cwd, nil)
end

-- Each case: the probe's options, then the bound wait() gets.
T["the bound"] = MiniTest.new_set({
  parametrize = {
    { "the default", false, 3000 },
    { "no timeout given", { unset = {} }, 3000 },
    { "a given one", { timeout_ms = 50 }, 50 },
  },
})

T["the bound"]["%s"] = function(_, opts, want)
  local _, calls = stubbed({ code = 0, signal = 0, stdout = "" }, function()
    local cli = probe().new(AGENT, opts or nil)
    cli:version()
    cli:run({ "whoami" })
  end)
  eq({ calls[1][3], calls[2][3] }, { want, want })
end

T["env"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.env.DUET_PROBE_A, vim.env.DUET_PROBE_B, vim.env.DUET_PROBE_C = "editor", "editor", "editor"
    end,
    post_case = function()
      vim.env.DUET_PROBE_A, vim.env.DUET_PROBE_B, vim.env.DUET_PROBE_C = nil, nil, nil
    end,
  },
})

T["env"]["is the editor's without unset, plus the agent's env, which wins"] = function()
  local agent = { name = "fake", cmd = { "cli" }, env = { DUET_PROBE_B = "mine", DUET_PROBE_D = "new" } }
  local before = vim.deepcopy(agent)
  local cli, calls = stubbed({ code = 0, signal = 0, stdout = "" }, function()
    local made = probe().new(agent, { unset = { "DUET_PROBE_A", "DUET_PROBE_B" } })
    made:version()
    return made
  end)
  eq(cli.env.DUET_PROBE_A, nil)
  eq(cli.env.DUET_PROBE_B, "mine")
  eq(cli.env.DUET_PROBE_C, "editor")
  eq(cli.env.DUET_PROBE_D, "new")
  eq(cli.env.PATH, vim.env.PATH)
  eq(calls[1][2].env, cli.env)
  eq(calls[1][2].clear_env, true)
  eq(calls[1][2].text, true)
  eq(agent, before)
end

T["env"]["is built once, when the probe is made"] = function()
  local cli = probe().new({ name = "fake", cmd = { "cli" } })
  vim.env.DUET_PROBE_A = "later"
  eq(cli.env.DUET_PROBE_A, "editor")
end

T["a slow spawn does not count toward the bound"] = function()
  local given = { code = 0, signal = 0, stdout = "cli 1.0\n" }
  local result, _, warnings = stubbed(given, function()
    return probe().new(AGENT):version()
  end, 2700, 400)
  eq(result, { label = LABEL, out = given.stdout, result = given })
  eq(warnings, {})
end

T["a real wrapper whose child keeps stdout open did not answer in time"] = function()
  local dir = h.tmp_dir()
  local script = dir .. "/wrapper"
  local pid_file = dir .. "/child.pid"
  -- The wrapper exits at once; its child holds stdout until long after the bound, and says its
  -- pid so the case can end it.
  vim.fn.writefile({
    "#!/bin/sh",
    "sleep 60 &",
    "echo $! > " .. vim.fn.shellescape(pid_file),
    "echo now",
  }, script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  -- Long enough for the wrapper to start (a new script can take a while on macOS), so the bound
  -- runs out on the child, not on a wrapper still starting.
  local result = probe().new({ name = "fake", cmd = { script } }, { timeout_ms = 1000 }):run({ "--version" })
  local pid = vim.fn.filereadable(pid_file) == 1 and tonumber(vim.fn.readfile(pid_file)[1]) or nil
  if pid then
    vim.uv.kill(pid, "sigkill")
  end
  local label = require("duet.util").shell_join({ script, "--version" })
  eq({ ran = pid ~= nil, result = result }, {
    ran = true,
    result = { label = label, failure = label .. " did not answer in time", result = NO_ANSWER },
  })
end

T["is loaded only when a health check runs"] = function()
  require("duet.agents")
  require("duet.agents.kiro")
  eq(package.loaded["duet.agents.probe"], nil)
end

return T
