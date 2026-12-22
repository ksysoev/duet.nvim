local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local function launch()
  return require("duet.launch")
end

local NONE = { mcp = false, plan_hook = false, system_prompt = false, skills = false }

-- The fake agent runs the plan hook on one event.
local EVENTS = { plan_review = { { event = "BeforePlan", matcher = "plan" } } }

local function agent(capabilities, launch_fn)
  return {
    name = "fake",
    cmd = { "fake" },
    capabilities = capabilities or NONE,
    hook_events = EVENTS,
    launch = launch_fn or function(_, spec)
      return { argv = { "fake" }, env = { FAKE = "1" }, files = { { path = spec.run_dir .. "/a.json", content = "a" } } }
    end,
  }
end

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

local function mode(path)
  return vim.uv.fs_stat(path).mode % 512
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

-- spec() ---------------------------------------------------------------------

T["spec()"] = MiniTest.new_set()

local MCP = { name = "duet", command = { "nvim", "-l", "mcp.lua" }, env = { A = "1" } }
local OFFER = { name = "plan_review", command = { "nvim", "-l", "hook.lua" }, timeout_s = 5 }
-- The spec's hook of OFFER on the fake agent's event.
local HOOK = vim.tbl_extend("force", OFFER, { event = "BeforePlan", matcher = "plan" })
local ALL = {
  cwd = "/w",
  session_id = "s1",
  mcp = MCP,
  hooks = { OFFER },
  system_prompt = "be nice",
  skills = { { name = "tour", description = "When asked for a tour", content = "Give the tour." } },
  tool_timeout_ms = 1000,
  fork = "c1",
  resume = "m1",
  read_only = true,
}
-- The base fields every spec has; the run dir is always under run_root(), so remove() can delete it.
local function base()
  return { cwd = "/w", session_id = "s1", run_dir = vim.fs.joinpath(launch().run_root(), "s1") }
end

local spec_cases = {
  { name = "no capabilities keeps only the base fields", caps = NONE, want = {} },
  {
    name = "mcp keeps mcp and tool_timeout_ms",
    caps = { mcp = true, plan_hook = false, system_prompt = false },
    want = { mcp = MCP, tool_timeout_ms = 1000 },
  },
  {
    name = "plan_hook keeps the plan hook, on the adapter's event",
    caps = { mcp = false, plan_hook = true, system_prompt = false },
    want = { hooks = { HOOK } },
  },
  {
    name = "system_prompt keeps system_prompt",
    caps = { mcp = false, plan_hook = false, system_prompt = true },
    want = { system_prompt = "be nice" },
  },
  {
    name = "skills keeps skills",
    caps = { mcp = false, plan_hook = false, system_prompt = false, skills = true },
    want = { skills = ALL.skills },
  },
  {
    name = "fork keeps fork",
    caps = { mcp = false, plan_hook = false, system_prompt = false, fork = true },
    want = { fork = "c1" },
  },
  {
    name = "resume keeps resume",
    caps = { mcp = false, plan_hook = false, system_prompt = false, resume = true },
    want = { resume = "m1" },
  },
  {
    name = "read_only keeps read_only",
    caps = { mcp = false, plan_hook = false, system_prompt = false, read_only = true },
    want = { read_only = true },
  },
  {
    name = "all capabilities keep every part",
    caps = {
      mcp = true,
      plan_hook = true,
      system_prompt = true,
      skills = true,
      fork = true,
      resume = true,
      read_only = true,
    },
    want = {
      mcp = MCP,
      tool_timeout_ms = 1000,
      hooks = { HOOK },
      system_prompt = "be nice",
      skills = ALL.skills,
      fork = "c1",
      resume = "m1",
      read_only = true,
    },
  },
  {
    name = "an adapter without capabilities.skills gets no skills",
    caps = { mcp = true, plan_hook = true, system_prompt = true },
    want = { mcp = MCP, tool_timeout_ms = 1000, hooks = { HOOK }, system_prompt = "be nice" },
  },
}

for _, case in ipairs(spec_cases) do
  T["spec()"][case.name] = function()
    eq(launch().spec(agent(case.caps), ALL), vim.tbl_extend("force", base(), case.want))
  end
end

-- `side` is information, not a demand: every adapter gets it, whatever its capabilities.
T["spec()"]["keeps side, without a capability"] = MiniTest.new_set({
  parametrize = { { NONE }, { { mcp = true, plan_hook = true, system_prompt = true, fork = true } } },
})

T["spec()"]["keeps side, without a capability"]["works"] = function(_, caps)
  eq(launch().spec(agent(caps), vim.tbl_extend("force", ALL, { side = true })).side, true)
  eq(launch().spec(agent(caps), vim.tbl_extend("force", ALL, { side = false })).side, false)
  eq(launch().spec(agent(caps), ALL).side, nil)
end

local PLAN = { mcp = false, plan_hook = true, system_prompt = false }
local ASK_OFFER = { name = "ask_user", command = { "nvim", "-l", "hook.lua", "ask_user" }, timeout_s = 3600 }
local STATUS_OFFER = { name = "status", command = { "nvim", "-l", "hook.lua", "status" }, timeout_s = 30, async = true }
local PROMPT_OFFER =
  { name = "prompt_context", command = { "nvim", "-l", "hook.lua", "prompt_context" }, timeout_s = 5 }

-- spec.hooks of an agent with `caps` and `hook_events`, offered `offers`.
local hook_cases = {
  { name = "no plan_hook: no hooks", caps = NONE, events = EVENTS, offers = { OFFER }, want = nil },
  { name = "plan_hook but no event for the hook: none", caps = PLAN, events = nil, offers = { OFFER }, want = nil },
  {
    name = "plan_hook but events of other hooks only: none",
    caps = PLAN,
    events = { status = { { event = "Stop" } } },
    offers = { OFFER },
    want = nil,
  },
  {
    name = "two events: an entry each, in order",
    caps = PLAN,
    events = { plan_review = { { event = "A", matcher = "m" }, { event = "B" } } },
    offers = { OFFER },
    want = {
      vim.tbl_extend("force", OFFER, { event = "A", matcher = "m" }),
      vim.tbl_extend("force", OFFER, { event = "B" }),
    },
  },
  {
    name = "a hook no capability gates: left out",
    caps = PLAN,
    events = vim.tbl_extend("force", EVENTS, { unknown = { { event = "X" } } }),
    offers = { { name = "unknown", command = { "u" } }, OFFER },
    want = { HOOK },
  },
  {
    name = "async and no timeout carried as offered",
    caps = PLAN,
    events = EVENTS,
    offers = { { name = "plan_review", command = { "c" }, async = true } },
    want = { { name = "plan_review", event = "BeforePlan", matcher = "plan", command = { "c" }, async = true } },
  },
  { name = "no offers: none", caps = PLAN, events = EVENTS, offers = {}, want = nil },
  {
    name = "status: kept with capabilities.status, async carried",
    caps = { mcp = false, plan_hook = false, system_prompt = false, status = { "busy", "done" } },
    events = { status = { { event = "Stop" }, { event = "Note", matcher = "ask" } } },
    offers = { OFFER, STATUS_OFFER },
    want = {
      vim.tbl_extend("force", STATUS_OFFER, { event = "Stop" }),
      vim.tbl_extend("force", STATUS_OFFER, { event = "Note", matcher = "ask" }),
    },
  },
  {
    name = "status: left out without capabilities.status",
    caps = PLAN,
    events = vim.tbl_extend("force", EVENTS, { status = { { event = "Stop" } } }),
    offers = { OFFER, STATUS_OFFER },
    want = { HOOK },
  },
  {
    name = "ask_user: kept with capabilities.question_hook, on the adapter's event",
    caps = { mcp = false, plan_hook = false, system_prompt = false, question_hook = true },
    events = { ask_user = { { event = "BeforeAsk", matcher = "Ask" } } },
    offers = { OFFER, ASK_OFFER },
    want = { vim.tbl_extend("force", ASK_OFFER, { event = "BeforeAsk", matcher = "Ask" }) },
  },
  {
    name = "ask_user: left out without capabilities.question_hook",
    caps = PLAN,
    events = vim.tbl_extend("force", EVENTS, { ask_user = { { event = "BeforeAsk" } } }),
    offers = { OFFER, ASK_OFFER },
    want = { HOOK },
  },
  {
    name = "prompt_context: kept with capabilities.prompt_hook",
    caps = { mcp = false, plan_hook = false, system_prompt = false, prompt_hook = true },
    events = { prompt_context = { { event = "Submit" } } },
    offers = { OFFER, PROMPT_OFFER },
    want = { vim.tbl_extend("force", PROMPT_OFFER, { event = "Submit" }) },
  },
  {
    name = "prompt_context: left out without capabilities.prompt_hook",
    caps = PLAN,
    events = vim.tbl_extend("force", EVENTS, { prompt_context = { { event = "Submit" } } }),
    offers = { OFFER, PROMPT_OFFER },
    want = { HOOK },
  },
  {
    name = "status: none without hook_events.status",
    caps = { mcp = false, plan_hook = false, system_prompt = false, status = { "busy" } },
    events = EVENTS,
    offers = { STATUS_OFFER },
    want = nil,
  },
}

for _, case in ipairs(hook_cases) do
  T["spec()"]["hooks: " .. case.name] = function()
    local a = agent(case.caps)
    a.hook_events = case.events
    local spec = launch().spec(a, { cwd = "/w", session_id = "s1", hooks = case.offers })
    eq(spec.hooks, case.want)
  end
end

T["spec()"]["hooks: left out where the adapter's hook_off gives a reason"] = function()
  local a = agent({ mcp = false, plan_hook = true, system_prompt = false, status = { "done" } })
  a.hook_events = vim.tbl_extend("force", EVENTS, { status = { { event = "Stop" } } })
  local asked = {}
  a.hook_off = function(_, name)
    asked[#asked + 1] = name
    return name == "status" and "notify is the user's" or nil
  end
  local spec = launch().spec(a, { cwd = "/w", session_id = "s1", hooks = { OFFER, STATUS_OFFER } })
  eq(spec.hooks, { HOOK })
  eq(asked, { "plan_review", "status" })
end

T["spec()"]["hooks: hook_off gets the agent's version"] = function()
  local a = agent({ mcp = false, plan_hook = false, system_prompt = false, prompt_hook = true })
  a.version_args = { "--version" }
  a.hook_events = { prompt_context = { { event = "Submit" } } }
  local asked = {}
  a.hook_off = function(_, name, version)
    asked[#asked + 1] = { name, version }
    return version ~= "2.0.0" and "no prompt hook before 2" or nil
  end
  local offer = { name = "prompt_context", command = { "nvim", "-l", "hook.lua", "prompt_context" }, timeout_s = 5 }
  local function hooks(version)
    return launch().spec(a, { cwd = "/w", session_id = "s1", hooks = { offer }, version = version }).hooks
  end
  eq(hooks("2.0.0"), { vim.tbl_extend("force", offer, { event = "Submit" }) })
  eq(hooks("1.0.0"), nil)
  eq(hooks(nil), nil)
  eq(asked, { { "prompt_context", "2.0.0" }, { "prompt_context", "1.0.0" }, { "prompt_context", nil } })
end

T["spec()"]["hooks: copies the offer's command"] = function()
  local offer = vim.deepcopy(OFFER)
  local spec = launch().spec(agent(PLAN), { cwd = "/w", session_id = "s1", hooks = { offer } })
  assert(spec.hooks, "no hooks")[1].command[1] = "changed"
  eq(offer.command[1], "nvim")
end

T["spec()"]["keeps no optional part the caller did not pass"] = function()
  local all = { mcp = true, plan_hook = true, system_prompt = true, skills = true }
  eq(launch().spec(agent(all), { cwd = "/w", session_id = "s1" }), base())
end

T["spec()"]["puts the run dir under run_root()"] = function()
  local spec = launch().spec(agent(), { cwd = "/w", session_id = "s1" })
  eq(spec.run_dir, vim.fs.joinpath(launch().run_root(), "s1"))
  eq(launch().run_root(), vim.fs.joinpath(vim.fn.stdpath("run"), "duet"))
end

-- check() --------------------------------------------------------------------

T["check()"] = MiniTest.new_set()

local RUN = "/run/duet/s1"

local check_errors = {
  { name = "plan not a table", plan = "argv", err = "launch: adapter returned no launch plan" },
  { name = "plan nil", plan = nil, err = "launch: adapter returned no launch plan" },
  { name = "argv missing", plan = { env = {} }, err = "launch: plan has an empty argv" },
  { name = "argv empty", plan = { argv = {} }, err = "launch: plan has an empty argv" },
  { name = "argv not a list", plan = { argv = "fake" }, err = "launch: plan has an empty argv" },
  { name = "argv word not a string", plan = { argv = { "fake", 1 } }, err = "launch: plan argv must be strings" },
  { name = "env wrong type", plan = { argv = { "fake" }, env = "A=1" }, err = "launch: plan env must be a table" },
  {
    name = "env value not a string",
    plan = { argv = { "fake" }, env = { A = 1 } },
    err = "launch: plan env must map names to strings or vim.NIL",
  },
  {
    name = "env name not a string",
    plan = { argv = { "fake" }, env = { "A=1" } },
    err = "launch: plan env must map names to strings or vim.NIL",
  },
  { name = "files wrong type", plan = { argv = { "fake" }, files = "a" }, err = "launch: plan files must be a list" },
  {
    name = "file entry not a table",
    plan = { argv = { "fake" }, files = { "a" } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file without a path",
    plan = { argv = { "fake" }, files = { { content = "a" } } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file content not a string",
    plan = { argv = { "fake" }, files = { { path = RUN .. "/a", content = 1 } } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file outside the run dir",
    plan = { argv = { "fake" }, files = { { path = "/tmp/evil.json", content = "a" } } },
    err = "launch: file '/tmp/evil.json' is outside the run dir " .. RUN,
  },
  {
    name = "file path escaping the run dir",
    plan = { argv = { "fake" }, files = { { path = RUN .. "/../s2/a", content = "a" } } },
    err = ("launch: file '%s/../s2/a' is outside the run dir %s"):format(RUN, RUN),
  },
  {
    name = "file path equal to the run dir",
    plan = { argv = { "fake" }, files = { { path = RUN, content = "a" } } },
    err = ("launch: file '%s' is outside the run dir %s"):format(RUN, RUN),
  },
  {
    name = "mirrors wrong type",
    plan = { argv = { "fake" }, mirrors = "a" },
    err = "launch: plan mirrors must be a list",
  },
  {
    name = "mirror entry not a table",
    plan = { argv = { "fake" }, mirrors = { "a" } },
    err = "launch: plan has a malformed mirror entry",
  },
  {
    name = "mirror without a source",
    plan = { argv = { "fake" }, mirrors = { { path = RUN .. "/home" } } },
    err = "launch: plan has a malformed mirror entry",
  },
  {
    name = "mirror path outside the run dir",
    plan = { argv = { "fake" }, mirrors = { { path = "/home/u/.kiro", source = "/tmp" } } },
    err = "launch: mirror '/home/u/.kiro' is outside the run dir " .. RUN,
  },
  {
    name = "mirror path equal to the run dir",
    plan = { argv = { "fake" }, mirrors = { { path = RUN, source = "/home/u/.kiro" } } },
    err = ("launch: mirror '%s' is outside the run dir %s"):format(RUN, RUN),
  },
  {
    name = "mirror source not absolute",
    plan = { argv = { "fake" }, mirrors = { { path = RUN .. "/home", source = ".kiro" } } },
    err = "launch: mirror source '.kiro' is not an absolute path",
  },
  {
    name = "dirs wrong type",
    plan = { argv = { "fake" }, dirs = "a" },
    err = "launch: plan dirs must be a list",
  },
  {
    name = "dir entry not a string",
    plan = { argv = { "fake" }, dirs = { { path = RUN .. "/a" } } },
    err = "launch: plan has a malformed dir entry",
  },
  {
    name = "dir outside the run dir",
    plan = { argv = { "fake" }, dirs = { "/home/u/.kiro/session-relationships" } },
    err = "launch: dir '/home/u/.kiro/session-relationships' is outside the run dir " .. RUN,
  },
  {
    name = "dir equal to the run dir",
    plan = { argv = { "fake" }, dirs = { RUN } },
    err = ("launch: dir '%s' is outside the run dir %s"):format(RUN, RUN),
  },
  {
    name = "skills_off not a string",
    plan = { argv = { "fake" }, skills_off = true },
    err = "launch: plan skills_off must be a string",
  },
  {
    name = "skills_off empty",
    plan = { argv = { "fake" }, skills_off = "" },
    err = "launch: plan skills_off must be a string",
  },
  {
    name = "fork_off not a string",
    plan = { argv = { "fake" }, fork_off = true },
    err = "launch: plan fork_off must be a string",
  },
  {
    name = "fork_off empty",
    plan = { argv = { "fake" }, fork_off = "" },
    err = "launch: plan fork_off must be a string",
  },
}

for _, case in ipairs(check_errors) do
  T["check()"]["rejects " .. case.name] = function()
    eq({ launch().check(case.plan, RUN) }, { nil, case.err })
  end
end

T["check()"]["defaults env, files, mirrors and dirs to empty tables"] = function()
  eq(
    launch().check({ argv = { "fake", "-x" } }, RUN),
    { argv = { "fake", "-x" }, env = {}, files = {}, mirrors = {}, dirs = {} }
  )
end

T["check()"]["keeps the dirs, in a new list"] = function()
  local dirs = { RUN .. "/home/session-relationships" }
  local checked = assert(launch().check({ argv = { "fake" }, dirs = dirs }, RUN))
  eq(checked.dirs, dirs)
  eq(checked.dirs ~= dirs, true)
end

T["check()"]["keeps the mirrors, in order"] = function()
  local mirrors = {
    { path = RUN .. "/home", source = "/home/u/.kiro" },
    { path = RUN .. "/home/agents", source = "/home/u/.kiro/agents" },
  }
  local checked = assert(launch().check({ argv = { "fake" }, mirrors = mirrors }, RUN))
  eq(checked.mirrors, mirrors)
  eq(checked.mirrors ~= mirrors, true)
end

T["check()"]["returns a new plan and leaves the adapter's alone"] = function()
  local plan = { argv = { "fake" }, files = { { path = RUN .. "/a", content = "a" } } }
  local copy = vim.deepcopy(plan)
  local checked = assert(launch().check(plan, RUN))
  eq(checked, { argv = copy.argv, env = {}, files = copy.files, mirrors = {}, dirs = {} })
  eq(checked ~= plan, true)
  eq(plan, copy)
  table.insert(checked.argv, "--more")
  table.insert(checked.files, { path = RUN .. "/b", content = "b" })
  eq(plan, copy)
end

T["check()"]["keeps skills_off"] = function()
  eq(launch().check({ argv = { "fake" }, skills_off = "too old" }, RUN).skills_off, "too old")
end

T["check()"]["keeps fork_off"] = function()
  eq(launch().check({ argv = { "fake" }, fork_off = "too old" }, RUN).fork_off, "too old")
end

T["check()"]["keeps vim.NIL in env"] = function()
  eq(launch().check({ argv = { "fake" }, env = { A = "1", B = vim.NIL } }, RUN).env, { A = "1", B = vim.NIL })
end

-- job_env() ------------------------------------------------------------------

T["job_env()"] = MiniTest.new_set()

local ENVIRON = {
  HOME = "/home/u",
  A = "outer",
  B = "outer",
  -- Neovim sets or drops these for a terminal job.
  TERM = "tmux-256color",
  COLORTERM = "truecolor",
  COLORFGBG = "15;0",
  COLUMNS = "80",
  LINES = "24",
  TERMCAP = "x",
  VIM = "/vim",
  VIMRUNTIME = "/vim/runtime",
  NVIM = "/outer.sock",
}

local job_env_cases = {
  { name = "empty env", env = {}, want = {}, clear = false },
  { name = "only set variables", env = { A = "1", C = "2" }, want = { A = "1", C = "2" }, clear = false },
  {
    name = "unsetting a variable the editor has gives the inherited environment without it",
    env = { A = "1", B = vim.NIL, NVIM = "/s.sock" },
    want = { HOME = "/home/u", A = "1", NVIM = "/s.sock" },
    clear = true,
  },
  {
    name = "unsetting only variables the editor does not have changes nothing",
    env = { A = "1", MISSING = vim.NIL },
    want = { A = "1" },
    clear = false,
  },
  {
    name = "COLORTERM is truecolor with 'termguicolors', as Neovim sets it",
    env = { B = vim.NIL },
    truecolor = true,
    want = { HOME = "/home/u", A = "outer", COLORTERM = "truecolor" },
    clear = true,
  },
  {
    name = "the plan's COLORTERM wins over 'termguicolors'",
    env = { B = vim.NIL, COLORTERM = "24bit" },
    truecolor = true,
    want = { HOME = "/home/u", A = "outer", COLORTERM = "24bit" },
    clear = true,
  },
  {
    name = "the plan may set a variable Neovim would set",
    env = { B = vim.NIL, TERM = "dumb" },
    want = { HOME = "/home/u", A = "outer", TERM = "dumb" },
    clear = true,
  },
}

for _, case in ipairs(job_env_cases) do
  T["job_env()"][case.name] = function()
    local environ = vim.deepcopy(ENVIRON)
    eq({ launch().job_env(case.env, environ, case.truecolor) }, { case.want, case.clear })
    eq(environ, ENVIRON)
  end
end

-- write() --------------------------------------------------------------------

T["write()"] = MiniTest.new_set()

T["write()"]["writes nested files with mode 0600 in a run dir with mode 0700"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local ok = launch().write(run_dir, {
    { path = run_dir .. "/a.json", content = "a" },
    { path = run_dir .. "/sub/b.json", content = "b" },
  })
  eq(ok, true)
  eq(mode(run_dir), tonumber("700", 8))
  eq(mode(run_dir .. "/sub"), tonumber("700", 8))
  eq(mode(run_dir .. "/a.json"), tonumber("600", 8))
  eq(vim.fn.readfile(run_dir .. "/sub/b.json"), { "b" })
end

T["write()"]["removes the run dir when a file cannot be written"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  -- `a` is written as a file first, so `a/b` cannot be.
  local ok, err = launch().write(run_dir, {
    { path = run_dir .. "/a", content = "a" },
    { path = run_dir .. "/a/b", content = "b" },
  })
  eq(ok, nil)
  ---@cast err string
  eq(vim.startswith(err, ("launch: cannot write %s/a/b: "):format(run_dir)), true)
  eq(exists(run_dir), false)
end

-- Runs `fn` with vim.uv.fs_write writing (and returning) one byte fewer than asked for `short`'s
-- content, as a full filesystem may; a full filesystem cannot be set up in a test.
local function with_short_write(short, fn)
  local fs_write = vim.uv.fs_write
  -- selene: allow(incorrect_standard_library_use)
  vim.uv.fs_write = function(fd, data, ...)
    if data == short then
      return fs_write(fd, data:sub(1, #data - 1), ...)
    end
    return fs_write(fd, data, ...)
  end
  local ok, err = pcall(fn)
  -- selene: allow(incorrect_standard_library_use)
  vim.uv.fs_write = fs_write
  if not ok then
    error(err, 0)
  end
end

local SHORT = "a long enough content"

local short_write_cases = {
  { name = "removes a run dir it created", existed = false },
  { name = "keeps a run dir that existed", existed = true },
}

for _, case in ipairs(short_write_cases) do
  T["write()"]["fails on a short write and " .. case.name] = function()
    local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
    if case.existed then
      assert(vim.uv.fs_mkdir(run_dir, tonumber("700", 8)))
    end
    local ok, err
    with_short_write(SHORT, function()
      ok, err = launch().write(run_dir, {
        { path = run_dir .. "/a.json", content = "a" },
        { path = run_dir .. "/sub/b.json", content = SHORT },
      })
    end)
    eq({ ok, err }, {
      nil,
      ("launch: cannot write %s/sub/b.json: short write (%d of %d bytes)"):format(run_dir, #SHORT - 1, #SHORT),
    })
    eq(exists(run_dir), case.existed)
  end
end

T["write()"]["reports a run dir it cannot create"] = function()
  local parent = h.tmp_dir()
  vim.uv.fs_chmod(parent, tonumber("500", 8))
  local run_dir = vim.fs.joinpath(parent, "s1")
  local ok, err = launch().write(run_dir, { { path = run_dir .. "/a", content = "a" } })
  vim.uv.fs_chmod(parent, tonumber("700", 8))
  eq(ok, nil)
  ---@cast err string
  eq(vim.startswith(err, ("launch: cannot create run dir %s: "):format(run_dir)), true)
  eq(exists(run_dir), false)
end

---What `path` is, without following a link: "link -> <target>", "file: <content>", "directory"
---or nil when nothing is there.
---@param path string
---@return string|nil
local function entry(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    return nil
  end
  if stat.type == "link" then
    return "link -> " .. assert(vim.uv.fs_readlink(path))
  end
  if stat.type == "file" then
    return "file: " .. table.concat(vim.fn.readfile(path), "\n")
  end
  return stat.type
end

---A user's home of `files` (relative path -> content) in a new temporary directory.
---@param files table<string, string>
---@return string
local function user_home(files)
  local home = h.tmp_dir()
  for rel, content in pairs(files) do
    h.write_file(home, rel, content)
  end
  return home
end

local USER_FILES = {
  ["settings/cli.json"] = "{}",
  ["steering/style.md"] = "mine",
  ["agents/mine.json"] = "user's mine",
  ["agents/duet.json"] = "user's duet",
}

---Every file of `files` under `home` still has its content.
---@param home string
---@param files table<string, string>
local function intact(home, files)
  for rel, content in pairs(files) do
    eq({ rel, entry(vim.fs.joinpath(home, rel)) }, { rel, "file: " .. content })
  end
end

T["write()"]["links each entry of a mirror's source, in a directory with mode 0700"] = function()
  local home = user_home(USER_FILES)
  assert(vim.uv.fs_symlink(home .. "/nowhere", home .. "/dangling"))
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  eq({ launch().write(run_dir, {}, { { path = path, source = home } }) }, { true })
  eq(mode(path), tonumber("700", 8))
  for _, name in ipairs({ "settings", "steering", "agents", "dangling" }) do
    eq(entry(path .. "/" .. name), "link -> " .. home .. "/" .. name)
  end
  eq(vim.fn.readfile(path .. "/steering/style.md"), { "mine" })
  intact(home, USER_FILES)
end

T["write()"]["never writes a file of the plan through a link: the name is the plan's"] = function()
  local home = user_home(USER_FILES)
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  local ok = launch().write(run_dir, {
    { path = path .. "/agents/duet.json", content = "duet's" },
    { path = path .. "/steering", content = "duet's steering" },
  }, {
    { path = path, source = home },
    { path = path .. "/agents", source = home .. "/agents" },
  })
  eq(ok, true)
  -- A real directory, with the plan's file and a link to each other entry of the user's.
  eq(entry(path .. "/agents"), "directory")
  eq(mode(path .. "/agents"), tonumber("700", 8))
  eq(entry(path .. "/agents/duet.json"), "file: duet's")
  eq(mode(path .. "/agents/duet.json"), tonumber("600", 8))
  eq(entry(path .. "/agents/mine.json"), "link -> " .. home .. "/agents/mine.json")
  eq(entry(path .. "/steering"), "file: duet's steering")
  eq(entry(path .. "/settings"), "link -> " .. home .. "/settings")
  intact(home, USER_FILES)
  eq(entry(home .. "/steering"), "directory")
end

T["write()"]["never replaces a name with a link: the first mirror's link stays"] = function()
  local first = user_home({ x = "first", a = "a" })
  local second = user_home({ x = "second", b = "b" })
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  local ok = launch().write(run_dir, {}, { { path = path, source = first }, { path = path, source = second } })
  eq(ok, true)
  eq(entry(path .. "/x"), "link -> " .. first .. "/x")
  eq(entry(path .. "/a"), "link -> " .. first .. "/a")
  eq(entry(path .. "/b"), "link -> " .. second .. "/b")
end

T["write()"]["makes a plan's dirs empty, mode 0700, and a mirror links nothing over them"] = function()
  local home = user_home(USER_FILES)
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  local ok = launch().write(run_dir, {}, { { path = path, source = home } }, { path .. "/steering" })
  eq(ok, true)
  eq(entry(path .. "/steering"), "directory")
  eq(mode(path .. "/steering"), tonumber("700", 8))
  eq(vim.fn.readdir(path .. "/steering"), {})
  eq(entry(path .. "/settings"), "link -> " .. home .. "/settings")
  intact(home, USER_FILES)
end

T["write()"]["fails on a dir it cannot make, and removes the run dir"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local dir = run_dir .. "/home/session-relationships"
  -- A directory that cannot be made in a fresh run dir cannot be set up in a test: stub it.
  local util = require("duet.util")
  local mkdir_private = util.mkdir_private
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  util.mkdir_private = function(path)
    if path == dir then
      return nil, "EACCES: permission denied"
    end
    return mkdir_private(path)
  end
  local ok, result, err = pcall(launch().write, run_dir, {}, {}, { dir })
  util.mkdir_private = mkdir_private
  eq(ok, true)
  eq({ result, err }, { nil, ("launch: cannot create %s: EACCES: permission denied"):format(dir) })
  eq(exists(run_dir), false)
end

T["write()"]["a missing source links nothing"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  local missing = h.tmp_dir() .. "/never"
  local ok = launch().write(run_dir, { { path = path .. "/agents/duet.json", content = "duet's" } }, {
    { path = path, source = missing },
    { path = path .. "/agents", source = missing .. "/agents" },
  })
  eq(ok, true)
  eq(vim.fn.readdir(path), { "agents" })
  eq(vim.fn.readdir(path .. "/agents"), { "duet.json" })
  eq(exists(missing), false)
end

T["write()"]["a source that is not a directory links nothing"] = function()
  local not_dir = user_home({ f = "a file" }) .. "/f"
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local path = run_dir .. "/home"
  local ok = launch().write(run_dir, {}, { { path = path, source = not_dir } })
  eq(ok, true)
  eq(vim.fn.readdir(path), {})
  eq(entry(not_dir), "file: a file")
end

T["write()"]["fails on a source it cannot read, and removes the run dir, not what its links point to"] = function()
  local home = user_home(USER_FILES)
  local unreadable = user_home({ f = "a file" })
  vim.uv.fs_chmod(unreadable, 0)
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local ok, err = launch().write(run_dir, {}, {
    { path = run_dir .. "/home", source = home },
    { path = run_dir .. "/other", source = unreadable },
  })
  vim.uv.fs_chmod(unreadable, tonumber("700", 8))
  eq(ok, nil)
  ---@cast err string
  eq(vim.startswith(err, ("launch: cannot link %s: "):format(unreadable)), true)
  eq(exists(run_dir), false)
  intact(home, USER_FILES)
  eq(entry(unreadable .. "/f"), "file: a file")
end

T["write()"]["fails on an error reading a source's entries, and removes the run dir"] = function()
  local home = user_home(USER_FILES)
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  -- A read error in the middle of a directory cannot be set up in a test: stub it.
  local fs_scandir_next = vim.uv.fs_scandir_next
  -- selene: allow(incorrect_standard_library_use)
  vim.uv.fs_scandir_next = function()
    return nil, "EIO: i/o error"
  end
  local ok, result, err = pcall(launch().write, run_dir, {}, { { path = run_dir .. "/home", source = home } })
  -- selene: allow(incorrect_standard_library_use)
  vim.uv.fs_scandir_next = fs_scandir_next
  eq(ok, true)
  eq({ result, err }, { nil, ("launch: cannot link %s: EIO: i/o error"):format(home) })
  eq(exists(run_dir), false)
  intact(home, USER_FILES)
end

-- prepare() ------------------------------------------------------------------

local saved_level

-- Each case may set $DUET_LOG_LEVEL before duet.log loads (it reads it once); put it back after.
local level_hooks = {
  pre_case = function()
    saved_level = vim.env.DUET_LOG_LEVEL
  end,
  post_case = function()
    vim.env.DUET_LOG_LEVEL = saved_level
  end,
}

T["prepare()"] = MiniTest.new_set({ hooks = level_hooks })

local function spec_in_tmp()
  return { cwd = "/w", session_id = "s1", run_dir = vim.fs.joinpath(h.tmp_dir(), "s1") }
end

T["prepare()"]["writes the files and adds $NVIM, $DUET_SESSION, $DUET_LUA_DIR and $DUET_LOG_LEVEL to the adapter's env"] = function()
  vim.env.DUET_LOG_LEVEL = nil
  require("duet.config").setup({ log_level = "warn" })
  local spec = spec_in_tmp()
  local plan, err = launch().prepare(agent(), spec)
  eq(err, nil)
  eq(plan, {
    argv = { "fake" },
    -- The agent's hooks inherit them: they reach the editor through them (hook_command()), and
    -- log at the editor's level.
    env = {
      FAKE = "1",
      NVIM = vim.v.servername,
      DUET_SESSION = "s1",
      DUET_LOG_LEVEL = "warn",
      DUET_LUA_DIR = vim.fs.normalize(vim.fn.getcwd()) .. "/lua",
    },
    files = { { path = spec.run_dir .. "/a.json", content = "a" } },
    mirrors = {},
    dirs = {},
  })
  eq(vim.v.servername ~= "", true)
  eq(mode(spec.run_dir), tonumber("700", 8))
  eq(mode(spec.run_dir .. "/a.json"), tonumber("600", 8))
end

T["prepare()"]["$NVIM, $DUET_SESSION and $DUET_LUA_DIR override the adapter's"] = function()
  local plan = assert(launch().prepare(
    agent(nil, function()
      return { argv = { "fake" }, env = { NVIM = "/elsewhere", DUET_SESSION = "other", DUET_LUA_DIR = "/x" } }
    end),
    spec_in_tmp()
  ))
  eq(plan.env, {
    NVIM = launch().servername(),
    DUET_SESSION = "s1",
    DUET_LOG_LEVEL = require("duet.log").level_name(),
    DUET_LUA_DIR = launch().lua_dir(),
  })
end

T["prepare()"]["$DUET_LOG_LEVEL: the agent env's, else the editor's, unless the plan sets it"] = function()
  vim.env.DUET_LOG_LEVEL = nil
  require("duet.config").setup({ log_level = "info" })
  local cases = {
    { name = "the editor's level", env = nil, plan = {}, want = "info" },
    { name = "agents.<name>.env's", env = { DUET_LOG_LEVEL = "trace" }, plan = {}, want = "trace" },
    { name = "the plan's", env = { DUET_LOG_LEVEL = "trace" }, plan = { DUET_LOG_LEVEL = "error" }, want = "error" },
    { name = "unset by the plan", env = nil, plan = { DUET_LOG_LEVEL = vim.NIL }, want = vim.NIL },
  }
  for _, case in ipairs(cases) do
    local a = agent(nil, function()
      return { argv = { "fake" }, env = case.plan }
    end)
    a.env = case.env
    local plan = assert(launch().prepare(a, spec_in_tmp()))
    eq({ case.name, plan.env.DUET_LOG_LEVEL }, { case.name, case.want })
  end
end

T["prepare()"]["logs a plan's fork_off, once, when the spec asks for a fork"] = function()
  local a = agent(nil, function()
    return { argv = { "fake" }, fork_off = "too old" }
  end)
  local cases = {
    { name = "fork asked", fork = "c1", want = 1 },
    { name = "none asked", fork = nil, want = 0 },
  }
  local log = require("duet.log")
  for _, case in ipairs(cases) do
    local debug, debugged = log.debug, {}
    ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
    log.debug = function(fmt, ...)
      debugged[#debugged + 1] = fmt:format(...)
    end
    local spec = spec_in_tmp()
    spec.fork = case.fork
    local ok, plan = pcall(launch().prepare, a, spec)
    log.debug = debug
    assert(ok, plan)
    eq({ case.name, assert(plan).fork_off }, { case.name, "too old" })
    local found = vim.tbl_filter(function(line)
      return line == "launch: fake starts fresh, not a fork: too old"
    end, debugged)
    eq({ case.name, #found }, { case.name, case.want })
  end
end

T["prepare()"]["logs a plan's skills_off, once, when the spec offers skills"] = function()
  local a = agent(nil, function()
    return { argv = { "fake" }, skills_off = "too old" }
  end)
  local cases = {
    { name = "skills offered", skills = { { name = "explain", description = "d", content = "c" } }, want = 1 },
    { name = "none offered", skills = nil, want = 0 },
  }
  local log = require("duet.log")
  for _, case in ipairs(cases) do
    local debug, debugged = log.debug, {}
    ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
    log.debug = function(fmt, ...)
      debugged[#debugged + 1] = fmt:format(...)
    end
    local spec = spec_in_tmp()
    spec.skills = case.skills
    local ok, plan = pcall(launch().prepare, a, spec)
    log.debug = debug
    assert(ok, plan)
    eq({ case.name, assert(plan).skills_off }, { case.name, "too old" })
    local found = vim.tbl_filter(function(line)
      return line == "launch: fake takes no skills: too old"
    end, debugged)
    eq({ case.name, #found }, { case.name, case.want })
  end
end

local prepare_errors = {
  {
    name = "an adapter whose launch throws",
    launch = function()
      error("boom")
    end,
    err = "^launch: adapter error: .*boom",
  },
  {
    name = "a bad plan",
    launch = function()
      return { argv = {} }
    end,
    err = "^launch: plan has an empty argv$",
  },
  {
    name = "a file that cannot be written",
    launch = function(_, spec)
      return {
        argv = { "fake" },
        files = { { path = spec.run_dir .. "/a", content = "a" }, { path = spec.run_dir .. "/a/b", content = "b" } },
      }
    end,
    err = "^launch: cannot write ",
  },
}

for _, case in ipairs(prepare_errors) do
  T["prepare()"]["fails with no run dir left for " .. case.name] = function()
    local spec = spec_in_tmp()
    local plan, err = launch().prepare(agent(nil, case.launch), spec)
    eq(plan, nil)
    ---@cast err string
    eq(err:match(case.err) ~= nil, true)
    eq(exists(spec.run_dir), false)
  end
end

T["prepare()"]["fails with no run dir left for a short write"] = function()
  local spec = spec_in_tmp()
  local launch_fn = function(_, s)
    return { argv = { "fake" }, files = { { path = s.run_dir .. "/a.json", content = SHORT } } }
  end
  local plan, err
  with_short_write(SHORT, function()
    plan, err = launch().prepare(agent(nil, launch_fn), spec)
  end)
  eq({ plan, err }, {
    nil,
    ("launch: cannot write %s/a.json: short write (%d of %d bytes)"):format(spec.run_dir, #SHORT - 1, #SHORT),
  })
  eq(exists(spec.run_dir), false)
end

T["prepare()"]["fails with no run dir left when the RPC server cannot start"] = function()
  local spec = spec_in_tmp()
  local L = launch()
  local servername = L.servername
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  L.servername = function()
    error("Vim:E5555: no socket", 0)
  end
  local plan, err = L.prepare(agent(), spec)
  L.servername = servername
  eq(plan, nil)
  eq(err, "launch: cannot start the RPC server: E5555: no socket")
  eq(exists(spec.run_dir), false)
end

-- options() ------------------------------------------------------------------

T["options()"] = MiniTest.new_set({ hooks = level_hooks })

local EVERY = { mcp = true, plan_hook = true, system_prompt = true, skills = true }

---options() for an agent with every capability, session "s1" in "/w", after setup(`config`)
---and, with `env`, $DUET_LOG_LEVEL set.
---@param config? table
---@param env? string
---@return duet.LaunchOpts
local function options(config, env)
  -- Before duet.log loads: it reads $DUET_LOG_LEVEL once.
  vim.env.DUET_LOG_LEVEL = env
  require("duet.config").setup(config or {})
  local opts, err = launch().options(agent(EVERY), "s1", "/w")
  eq(err, nil)
  return assert(opts, "no options")
end

T["options()"]["names the bridge, run by this Neovim, with the socket, the session and the modules in its env"] = function()
  local opts = options()
  local root = vim.fs.normalize(vim.fn.getcwd())
  local script = root .. "/bridge/mcp.lua"
  eq(opts.mcp, {
    name = "duet",
    command = { vim.v.progpath, "-l", script },
    env = { NVIM = vim.v.servername, DUET_SESSION = "s1", DUET_LOG_LEVEL = "warn", DUET_LUA_DIR = root .. "/lua" },
  })
  eq(vim.v.servername ~= "", true)
  eq(vim.fn.filereadable(script), 1)
  eq(launch().plugin_root(), root)
  eq(launch().lua_dir(), root .. "/lua")
  -- The git layout: the bridge next to the Lua modules.
  eq(launch().bridge_dir(), root .. "/bridge")
  eq(launch().bridge_path(), script)
  eq({ opts.cwd, opts.session_id }, { "/w", "s1" })
end

local option_cases = {
  {
    name = "the defaults: an hour's tool timeout and the built-in prompt",
    want = { tool_timeout_ms = 3600000, prompt = "`duet_ping` checks the connection", level = "warn" },
  },
  {
    name = "tool_timeout_ms, system_prompt and log_level from setup()",
    config = { tool_timeout_ms = 5000, system_prompt = "mine", log_level = "debug" },
    want = { tool_timeout_ms = 5000, prompt = "^mine$", level = "debug" },
  },
  {
    name = "system_prompt = false sends none",
    config = { system_prompt = false },
    want = { tool_timeout_ms = 3600000, level = "warn" },
  },
  {
    name = "an empty system_prompt sends none",
    config = { system_prompt = "" },
    want = { tool_timeout_ms = 3600000, level = "warn" },
  },
  {
    name = "$DUET_LOG_LEVEL wins over log_level for the bridge",
    config = { log_level = "debug" },
    env = "ERROR",
    want = { tool_timeout_ms = 3600000, prompt = "duet_ping", level = "error" },
  },
}

for _, case in ipairs(option_cases) do
  T["options()"][case.name] = function()
    local opts = options(case.config, case.env)
    eq(opts.tool_timeout_ms, case.want.tool_timeout_ms)
    eq(opts.mcp.env.DUET_LOG_LEVEL, case.want.level)
    if case.want.prompt then
      eq({ opts.system_prompt, opts.system_prompt:find(case.want.prompt) ~= nil }, { opts.system_prompt, true })
    else
      eq(opts.system_prompt, nil)
    end
  end
end

T["options()"]["leaves out the hooks that are off"] = function()
  require("duet.config").setup({})
  local function names(hooks_off)
    local opts = assert(launch().options(agent(EVERY), "s1", "/w", hooks_off))
    return vim.tbl_map(function(hook)
      return hook.name
    end, opts.hooks)
  end
  eq(names(), { "plan_review", "ask_user", "status", "prompt_context" })
  eq(names({ "plan_review" }), { "ask_user", "status", "prompt_context" })
  eq(names({ "status", "plan_review", "ask_user", "unknown" }), { "prompt_context" })
  eq(names({ "status", "plan_review", "ask_user", "prompt_context", "unknown" }), {})
end

T["options()"]["adds registered parts to the built-in prompt, in order, a replaced one in its place"] = function()
  local L = launch()
  L.register_system_prompt("one", "first part")
  L.register_system_prompt("two", function()
    return "second part"
  end)
  L.register_system_prompt("none", function()
    return nil
  end)
  L.register_system_prompt("boom", function()
    error("broken part")
  end)
  L.register_system_prompt("one", "first part, replaced")
  local parts = vim.split(options().system_prompt, "\n\n", { plain = true })
  -- The built-in parts (duet's, the review loop's, explain's, ask's, the typed placeholders'),
  -- then the registered ones.
  eq(#parts, 7)
  eq(parts[1]:find("duet_ping", 1, true) ~= nil, true)
  eq(parts[2]:find("request_review", 1, true) ~= nil, true)
  eq(parts[3]:find("`explain`", 1, true) ~= nil, true)
  eq(parts[4]:find("`ask_user`", 1, true) ~= nil, true)
  eq(parts[5]:find("`get_context`", 1, true) ~= nil, true)
  eq({ parts[6], parts[7] }, { "first part, replaced", "second part" })
  -- No part on review-pr, which is gone.
  eq(options().system_prompt:find("review-pr", 1, true), nil)
  -- A string option replaces them all.
  eq(options({ system_prompt = "only this" }).system_prompt, "only this")
end

T["options()"]["the ask part prefers the agent's own question tool, and is left out with ask.enabled = false"] = function()
  local prompt = assert(options().system_prompt, "no system prompt")
  local part = vim.split(prompt, "\n\n", { plain = true })[4]
  eq(part:find("your own tool for questions", 1, true) ~= nil, true)
  eq(part:find("`ask_user`", 1, true) ~= nil, true)
  local off = assert(options({ ask = { enabled = false } }).system_prompt, "no system prompt")
  eq(off:find("ask_user", 1, true), nil)
  eq(#vim.split(off, "\n\n", { plain = true }), 4)
end

---The system prompt's part on typed placeholders for `a`, after setup(`config`), with the hooks
---`hooks_off` off: nil when it has none.
---@param a duet.Agent
---@param config? table
---@param hooks_off? string[]
---@return string|nil
local function placeholders_part(a, config, hooks_off)
  require("duet.config").setup(config or {})
  local opts = assert(launch().options(a, "s1", "/w", hooks_off), "no options")
  return vim.iter(vim.split(opts.system_prompt or "", "\n\n", { plain = true })):find(function(part)
    return part:find("placeholders", 1, true) ~= nil
  end)
end

---An agent with every capability and the prompt hook, which runs on one event; `hook_off`
---gives the reason it cannot run it, if any.
---@param why? string
---@return duet.Agent
local function prompt_hook_agent(why)
  local a = agent(vim.tbl_extend("force", EVERY, { prompt_hook = true }))
  a.hook_events = { prompt_context = { { event = "Submit" } } }
  a.hook_off = function()
    return why
  end
  return a
end

T["options()"]["duet's part says placeholders the added context answers need no get_context call, for every agent"] = function()
  local sentence = "Placeholders in the user's prompt (such as `{this}`) that the editor context duet added "
    .. "to the prompt already answers need no `get_context` call"
  for _, a in ipairs({ agent(EVERY), prompt_hook_agent() }) do
    local opts = assert(launch().options(a, "s1", "/w"), "no options")
    local part = vim.split(opts.system_prompt or "", "\n\n", { plain = true })[1]
    eq(part:find("duet_ping", 1, true) ~= nil, true)
    eq(part:find(sentence, 1, true) ~= nil, true)
  end
end

T["options()"]["the placeholders part names every registered placeholder, for an agent without the prompt hook"] = function()
  require("duet.context").register("ticket", function()
    return { text = "T-1", data = {} }
  end)
  local part = assert(placeholders_part(agent(EVERY)), "no placeholders part")
  require("duet.context").unregister("ticket")
  eq(part:find("call `get_context` with `include`", 1, true) ~= nil, true)
  for _, name in ipairs(require("duet.context").names()) do
    eq({ name, part:find("`{" .. name .. "}`", 1, true) ~= nil }, { name, true })
  end
  eq(part:find("`{ticket}`", 1, true) ~= nil, true)
end

T["options()"]["the placeholders part: none when the agent runs the prompt hook, or placeholders.enabled is false"] = function()
  eq(placeholders_part(prompt_hook_agent()), nil)
  eq(placeholders_part(agent(EVERY), { placeholders = { enabled = false } }), nil)
  eq(placeholders_part(prompt_hook_agent(), { placeholders = { enabled = false } }), nil)
end

T["options()"]["the placeholders part: there when an agent with the prompt hook does not run it"] = function()
  -- Its hook_off gives a reason (Claude Code: the user's args pass --settings).
  eq(placeholders_part(prompt_hook_agent("the user's --settings")) ~= nil, true)
  -- A side session without it.
  eq(placeholders_part(prompt_hook_agent(), nil, { "prompt_context" }) ~= nil, true)
  -- No event to run it on.
  local a = prompt_hook_agent()
  a.hook_events = {}
  eq(placeholders_part(a) ~= nil, true)
end

T["options()"]["the placeholders part follows the agent's version, as the spec's hooks do"] = function()
  ---The options and spec of an agent with the prompt hook from version 2, whose CLI prints
  ---`version`, and whether its system prompt has the placeholders part.
  local function start(version)
    local a = prompt_hook_agent()
    a.cmd = { "sh", "-c", "echo " .. version, "sh" }
    a.version_args = { "--version" }
    a.hook_off = function(_, _, v)
      return not (v and vim.startswith(v, "2.")) and "no prompt hook before 2" or nil
    end
    -- A root that exists: the CLI runs there.
    local opts = assert(launch().options(a, "s1", vim.fn.getcwd()), "no options")
    local part = (opts.system_prompt or ""):find("call `get_context` with `include`", 1, true) ~= nil
    return opts, launch().spec(a, opts), part
  end
  local opts, spec, part = start("2.0.0")
  eq({ opts.version, part }, { "2.0.0", false })
  eq(
    vim.tbl_map(function(hook)
      return hook.name
    end, spec.hooks or {}),
    { "prompt_context" }
  )
  opts, spec, part = start("1.0.0")
  eq({ opts.version, part, spec.hooks }, { "1.0.0", true, nil })
end

T["options()"]["a function part gets the session's agent and the duet hooks it runs"] = function()
  local L = launch()
  local got
  L.register_system_prompt("agent", function(a, hooks)
    got = { a, hooks }
    return nil
  end)
  local a = agent(EVERY)
  assert(L.options(a, "s1", "/w"), "no options")
  -- The fake runs plan_review alone: no status or prompt_hook capability.
  eq(got, { a, { "plan_review" } })
  local p = prompt_hook_agent()
  assert(L.options(p, "s1", "/w"), "no options")
  eq(got[2], { "prompt_context" })
  L.system_prompt()
  eq(got, {})
end

T["options()"]["the explain part asks for the tour and the notes the protocol asks for"] = function()
  -- #551: the always-loaded part says what the explanation protocol and the tool's description
  -- say (#547), in their words, and nothing of the guidance they replaced.
  local explain = vim.split(options().system_prompt, "\n\n", { plain = true })[3]
  local protocol = require("duet.review.explain.prompt").text()
  local tool = vim.iter(require("duet.broker").list_tools()):find(function(t)
    return t.name == "explain"
  end).description
  local function where(text)
    local found = {}
    for name, source in pairs({ part = explain, protocol = protocol, tool = tool }) do
      found[name] = source:find(text, 1, true) ~= nil
    end
    return found
  end
  local all = { part = true, protocol = true, tool = true }
  eq(where("related changes together"), all)
  eq(where("1 to 3 sentences of prose"), all)
  -- Markdown (#577), no longer forbidden.
  eq(where("`code` for identifiers"), all)
  eq(where("**bold** for the one thing"), all)
  -- Any markdown on a page; the subset elsewhere (#783).
  eq(where("any markdown"), all)
  eq(where("block quotes"), all)
  eq(where("no headings or tables"), all)
  eq(where("each span on one line"), all)
  eq(where("short headings"), { part = false, protocol = false, tool = false })
  eq(where("small tables"), { part = false, protocol = false, tool = false })
  -- A page anywhere in the tour, between groups too (#783).
  eq(where("anywhere in the tour"), all)
  eq(where("at the start or the end of a group"), all)
  eq(where("plain prose"), { part = false, protocol = false, tool = false })
  eq(where("no markdown"), { part = false, protocol = false, tool = false })
  eq(where("what a part depends on before"), all)
  eq(where("core or riskiest group as early as"), { part = true, protocol = true, tool = false })
  eq(where("a context step on a file the changes leave unchanged"), { part = true, protocol = true, tool = false })
  eq(where("right before"), all)
  eq(where("never a restatement of the diff"), { part = true, protocol = false, tool = true })
  eq({ explain:find("the broad view first", 1, true), explain:find("an explanation in `body`", 1, true) }, {})
end

T["options()"]["the explain part leaves a read-only explanation to its answer"] = function()
  -- "apply the annotations" holds for the agent's own changes only; with `read_only` the
  -- answer's instructions decide: answer with `show`, never edit or post.
  local parts = vim.split(options().system_prompt, "\n\n", { plain = true })
  local explain = parts[3]
  eq(
    explain:find("apply the annotations it returns the same way, except on changes that are not yours", 1, true) ~= nil,
    true
  )
  -- Asked to review a pull request or a teammate's branch with them: a read_only explanation.
  eq(explain:find("a pull request or a teammate's branch they ask you to review", 1, true) ~= nil, true)
  eq(explain:find("call it with `read_only` true, never edit the code, never post anything", 1, true) ~= nil, true)
  eq(explain:find("purpose", 1, true), nil)
  local instructions = require("duet.tools.explain").READ_ONLY_INSTRUCTIONS
  eq(instructions:find("never edit the code, and never post anything", 1, true) ~= nil, true)
  eq(instructions:find("call `show` once", 1, true) ~= nil, true)
  for _, word in ipairs({ "draft", "concern", "gh api", "review_document" }) do
    eq(instructions:find(word, 1, true), nil)
  end
end

T["options()"]["no text sent to the agent names a walkthrough"] = function()
  -- The agent knows the feature as explain: the tools and prompts it lists, the prompt and the
  -- protocol, the skill, the system prompt, the tool's fixed answers and its argument errors.
  local broker = require("duet.broker")
  local tool = require("duet.tools.explain")
  local model = require("duet.review.explain.model")
  local opts = options()
  local _, not_object = model.parse("nope")
  local _, no_groups = model.parse({ title = "t", overview = "" })
  local prompt = broker.get_prompt("explain", { what = "PR 123" })
  ---@cast prompt string
  ---@type table<string, string>
  local texts = {
    tools = vim.json.encode(broker.list_tools()),
    prompts = vim.json.encode(broker.list_prompts()),
    prompt = prompt,
    protocol = require("duet.review.explain.prompt").skill(),
    system_prompt = opts.system_prompt,
    skills = vim.json.encode(opts.skills),
    answers = table.concat({
      tool.APPROVED,
      tool.CLOSED,
      tool.NO_STORE,
      tool.READ_ONLY_APPROVED,
      tool.READ_ONLY_CLOSED,
      tool.read_only_prompt("## a.lua:1 (+)\nwhy?"),
    }, "\n"),
    errors = tostring(not_object) .. "\n" .. tostring(no_groups),
  }
  local hits = {}
  for name, text in pairs(texts) do
    -- Not vacuous: each text is there, and each that names the feature names explain.
    eq({ name, type(text) == "string" and #text > 0 }, { name, true })
    if text:lower():find("walkthrough", 1, true) then
      hits[#hits + 1] = name
    end
  end
  table.sort(hits)
  eq(hits, {})
  for _, name in ipairs({ "tools", "prompts", "prompt", "protocol", "system_prompt", "skills", "errors" }) do
    eq({ name, texts[name]:find("explain", 1, true) ~= nil }, { name, true })
  end
  eq(no_groups, "explain: no groups")
end

T["options()"]["fails when the RPC server cannot start"] = function()
  local L = launch()
  local servername = L.servername
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  L.servername = function()
    error("Vim:E5555: no socket", 0)
  end
  local opts, err = L.options(agent(EVERY), "s1", "/w")
  L.servername = servername
  eq({ opts, err }, { nil, "launch: cannot start the RPC server: E5555: no socket" })
end

T["options()"]["give Claude Code the bridge in mcp.json, the plan hook, the skills, the prompt and the tool timeout"] = function()
  local opts = options({ tool_timeout_ms = 7000, plan = { timeout = 120 } })
  local claude = assert(require("duet.agents").get("claude"))
  local spec = launch().spec(claude, opts)
  local plan = claude:launch(spec)
  local config = spec.run_dir .. "/mcp.json"
  local settings = spec.run_dir .. "/settings.json"
  local plugin = spec.run_dir .. "/plugin"
  eq(plan.argv, {
    "claude",
    "--mcp-config",
    config,
    "--settings",
    settings,
    "--plugin-dir",
    plugin,
    "--append-system-prompt",
    opts.system_prompt,
  })
  eq(plan.env.MCP_TOOL_TIMEOUT, "7000")
  eq(plan.env.CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT, "7000")
  eq(plan.env.CLAUDECODE, vim.NIL)
  eq(#plan.files, 4)
  -- The built-in skill, explain, in the plugin duet: its body is the protocol.
  eq(plan.files[3].path, plugin .. "/.claude-plugin/plugin.json")
  eq(vim.json.decode(plan.files[3].content).name, "duet")
  eq(plan.files[4].path, plugin .. "/skills/explain/SKILL.md")
  local skill = plan.files[4].content
  eq(vim.startswith(skill, '---\nname: "explain"\ndescription: "Explain the changes'), true)
  eq(skill:find(require("duet.review.explain.prompt").text(), 1, true) ~= nil, true)
  eq(plan.files[2].path, settings)
  local hook = vim.json.decode(plan.files[2].content).hooks.PreToolUse[1]
  eq(hook.matcher, "ExitPlanMode")
  eq(hook.hooks[1].timeout, 120)
  eq(vim.endswith(hook.hooks[1].command, "/bridge/hook.lua plan_review"), true)
  eq(plan.files[1].path, config)
  eq(vim.json.decode(plan.files[1].content), {
    mcpServers = {
      duet = {
        type = "stdio",
        command = vim.v.progpath,
        args = { "-l", opts.mcp.command[3] },
        env = {
          NVIM = vim.v.servername,
          DUET_SESSION = "s1",
          DUET_LOG_LEVEL = "warn",
          DUET_LUA_DIR = vim.fs.normalize(vim.fn.getcwd()) .. "/lua",
        },
      },
    },
  })
end

local plan_cases = {
  { name = "the plan hook by default: the hook bridge's plan_review, an hour", timeout_s = 3600 },
  { name = "plan.timeout is the hook's timeout", config = { plan = { timeout = 90 } }, timeout_s = 90 },
  { name = "plan.enabled = false: no plan hook", config = { plan = { enabled = false } } },
}

for _, case in ipairs(plan_cases) do
  T["options()"][case.name] = function()
    local opts = options(case.config)
    -- The status hook is always offered, after the plan hook and the question hook: in the
    -- background, 30 s; then the prompt hook (placeholders.enabled by default), synchronous, 5 s.
    local ask = { name = "ask_user", command = launch().hook_command("ask_user"), timeout_s = 3600 }
    local status = { name = "status", command = launch().hook_command("status"), timeout_s = 30, async = true }
    local prompt = { name = "prompt_context", command = launch().hook_command("prompt_context"), timeout_s = 5 }
    if case.timeout_s then
      eq(opts.hooks, {
        { name = "plan_review", command = launch().hook_command("plan_review"), timeout_s = case.timeout_s },
        ask,
        status,
        prompt,
      })
      eq(opts.hooks[1].command[4], "plan_review")
    else
      eq(opts.hooks, { ask, status, prompt })
    end
  end
end

local ask_cases = {
  { name = "the question hook by default: the hook bridge's ask_user, an hour", timeout_s = 3600 },
  { name = "ask.timeout is the question hook's timeout", config = { ask = { timeout = 120 } }, timeout_s = 120 },
  { name = "ask.enabled = false: no question hook", config = { ask = { enabled = false } } },
}

for _, case in ipairs(ask_cases) do
  T["options()"][case.name] = function()
    local opts = options(case.config)
    local names = vim.tbl_map(function(hook)
      return hook.name
    end, opts.hooks)
    if case.timeout_s then
      eq(names, { "plan_review", "ask_user", "status", "prompt_context" })
      eq(opts.hooks[2], { name = "ask_user", command = launch().hook_command("ask_user"), timeout_s = case.timeout_s })
      eq(opts.hooks[2].command[4], "ask_user")
    else
      eq(names, { "plan_review", "status", "prompt_context" })
    end
  end
end

T["options()"]["placeholders.enabled = false: no prompt hook"] = function()
  local opts = options({ placeholders = { enabled = false } })
  eq(
    vim.tbl_map(function(hook)
      return hook.name
    end, opts.hooks),
    { "plan_review", "ask_user", "status" }
  )
end

T["options()"]["give an agent without the capabilities none of them"] = function()
  local spec = launch().spec(agent(NONE), options())
  eq(spec, base())
end

-- redact() -------------------------------------------------------------------

local LONG = string.rep("x", 201)

T["redact()"] = MiniTest.new_set({
  parametrize = {
    { "a plain command line", { "claude", "--model", "opus" }, { "claude", "--model", "opus" } },
    { "the value after --api-key", { "a", "--api-key", "sk-1", "b" }, { "a", "--api-key", "<redacted>", "b" } },
    { "the value after a flag, in any case", { "a", "-TOKEN", "t" }, { "a", "-TOKEN", "<redacted>" } },
    { "a --flag=value", { "--auth-token=abc", "--x=1" }, { "--auth-token=<redacted>", "--x=1" } },
    { "a NAME=value", { "env", "MY_SECRET=s", "PATH=/bin" }, { "env", "MY_SECRET=<redacted>", "PATH=/bin" } },
    { "a password flag at the end", { "a", "--password" }, { "a", "--password" } },
    -- Not a NAME=value word, but a secret-like name before "=": hidden whole (|:Duet-info|).
    { "a word with key= after a space", { "a key=b c" }, { "<redacted>" } },
    { "a word with = and spaces", { "a b=c d" }, { "a b=c d" } },
    { "a long word, cut", { "a", LONG }, { "a", string.rep("x", 60) .. "… (201 bytes)" } },
    { "200 bytes, kept", { string.rep("y", 200) }, { string.rep("y", 200) } },
    -- "я" is 2 bytes: 60 bytes would end inside one, so the cut takes 59.
    {
      "a long word of UTF-8, cut between characters",
      { "x" .. string.rep("я", 150) },
      { "x" .. string.rep("я", 29) .. "… (301 bytes)" },
    },
    {
      "a flag after a secret-named flag",
      { "--no-auth", "--model", "opus" },
      { "--no-auth", "--model", "opus" },
    },
    {
      "a value with a leading - after a secret-named flag",
      { "--api-key", "-Xk3y", "x" },
      { "--api-key", "<redacted>", "x" },
    },
    {
      "a secret-named flag after a secret-named flag",
      { "--no-auth", "--token", "t", "x" },
      { "--no-auth", "--token", "<redacted>", "x" },
    },
    {
      "a header value of a plain flag",
      { "--header", "Authorization: Bearer abc", "--header", "Accept: text/plain" },
      { "--header", "<redacted>", "--header", "Accept: text/plain" },
    },
    {
      "a JSON value with a token",
      { "--mcp", '{"env":{"GITHUB_TOKEN":"ghp_1"}}', '{"env":{"HOME":"/h"}}' },
      { "--mcp", "<redacted>", '{"env":{"HOME":"/h"}}' },
    },
    { "a --flag=header", { "--header=Authorization: x" }, { "<redacted>" } },
    { "a URL", { "https://example.com/a" }, { "https://example.com/a" } },
    -- Names are split into segments: only a whole secret segment (or one ending in key or
    -- token) counts, and a name that starts with "no" turns something off.
    {
      "flags that only contain a secret name",
      { "--author", "me", "--keybindings", "vim", "--no-auth", "x" },
      { "--author", "me", "--keybindings", "vim", "--no-auth", "x" },
    },
    { "an API key flag", { "--api-key", "k" }, { "--api-key", "<redacted>" } },
    { "an API key variable", { "OPENAI_API_KEY=k" }, { "OPENAI_API_KEY=<redacted>" } },
    { "a header-like flag", { "--x-auth-token", "t" }, { "--x-auth-token", "<redacted>" } },
    {
      "a segment ending in key",
      { "--apikey", "k", "--authToken", "t" },
      { "--apikey", "<redacted>", "--authToken", "<redacted>" },
    },
  },
})

T["redact()"]["%s"] = function(_, argv, want)
  eq(launch().redact(argv), want)
end

T["options()"]["the built-in prompt is not redacted by redact(), only cut"] = function()
  local prompt = assert(options().system_prompt, "no system prompt")
  -- Longer than a shown word: cut, with its start as it is.
  local shown = launch().redact({ "--append-system-prompt", prompt })
  eq(shown[1], "--append-system-prompt")
  eq(shown[2]:match("^(.-)… %((%d+) bytes%)$") ~= nil, true)
  eq(vim.startswith(prompt, (shown[2]:match("^(.-)… "))), true)
  eq(tonumber(shown[2]:match("(%d+) bytes")), #prompt)
  -- No word of it looks secret.
  local words = vim.split(prompt, "%s+")
  eq(launch().redact(words), words)
end

T["options()"]["the bridge gets the level duet.log writes at, not $DUET_LOG_LEVEL set later"] = function()
  vim.env.DUET_LOG_LEVEL = nil
  require("duet.config").setup({ log_level = "info" })
  eq(require("duet.log").level_name(), "info")
  -- duet.log read the variable when it loaded: a later change does not reach it.
  vim.env.DUET_LOG_LEVEL = "error"
  local opts = assert(launch().options(agent(EVERY), "s1", "/w"), "no options")
  eq(opts.mcp.env.DUET_LOG_LEVEL, "info")
end

---Run `fn` with duet.log's warnings recorded, and return them.
---@param fn fun()
---@return string[]
local function warnings(fn)
  local log = require("duet.log")
  local warn, got = log.warn, {}
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after fn
  log.warn = function(fmt, ...)
    got[#got + 1] = fmt:format(...)
  end
  local ok, err = pcall(fn)
  log.warn = warn
  assert(ok, err)
  return got
end

T["options()"]["a DUET_LOG_LEVEL in the agent's env sets the bridge's level"] = function()
  require("duet.config").setup({ log_level = "info" })
  local with_env = agent(EVERY)
  with_env.env = { DUET_LOG_LEVEL = "trace" }
  eq(assert(launch().options(with_env, "s1", "/w"), "no options").mcp.env.DUET_LOG_LEVEL, "trace")
  eq(assert(launch().options(agent(EVERY), "s1", "/w"), "no options").mcp.env.DUET_LOG_LEVEL, "info")
end

---An agent with every capability whose read_config is `fn`, and the calls it got.
---@param fn fun(self: duet.Agent, cwd: string): any, string[]|nil
---@return duet.Agent agent
---@return { self: duet.Agent, cwd: string }[] calls
local function reading_agent(fn)
  local calls = {}
  local with_reader = agent(EVERY)
  with_reader.read_config = function(self, cwd)
    calls[#calls + 1] = { self = self, cwd = cwd }
    return fn(self, cwd)
  end
  return with_reader, calls
end

T["options()"]["read_config: called with the root once; its value is spec.config"] = function()
  require("duet.config").setup({})
  local reader, calls = reading_agent(function()
    return { agent = "mine" }
  end)
  local capture = h.capture_notify()
  local opts = launch().options(reader, "s1", "/w")
  capture.restore()
  opts = assert(opts, "no options")
  eq(#calls, 1)
  eq({ calls[1].self == reader, calls[1].cwd }, { true, "/w" })
  eq(opts.config, { agent = "mine" })
  eq(launch().spec(reader, opts).config, { agent = "mine" })
  eq(capture.messages, {})
end

T["options()"]["read_config: each warning notified, one line each, and logged at debug only"] = function()
  require("duet.config").setup({})
  local reader = reading_agent(function()
    return nil, { "kiro: first", "two\n  lines", 3 }
  end)
  local capture = h.capture_notify()
  local log = require("duet.log")
  local debug, debugged = log.debug, {}
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  log.debug = function(fmt, ...)
    debugged[#debugged + 1] = fmt:format(...)
  end
  local opts
  local ok, logged = pcall(warnings, function()
    opts = launch().options(reader, "s1", "/w")
  end)
  log.debug = debug
  capture.restore()
  assert(ok, logged)
  eq(assert(opts, "no options").config, nil)
  -- Not at warn: the adapter logs its own detail there.
  eq(logged, {})
  eq(vim.tbl_contains(debugged, "launch: kiro: first"), true)
  eq(vim.tbl_contains(debugged, "launch: two lines"), true)
  eq(capture.messages, {
    { msg = "[duet] kiro: first", level = vim.log.levels.WARN },
    { msg = "[duet] two lines", level = vim.log.levels.WARN },
  })
end

T["options()"]["read_config: a throw is one warning, and no config"] = function()
  require("duet.config").setup({})
  local reader = reading_agent(function()
    error("boom\nstack", 0)
  end)
  local capture = h.capture_notify()
  local opts
  local ok, logged = pcall(warnings, function()
    opts = launch().options(reader, "s1", "/w")
  end)
  capture.restore()
  assert(ok, logged)
  eq(assert(opts, "no options").config, nil)
  eq(capture.messages, {
    { msg = "[duet] fake: cannot read your config: boom", level = vim.log.levels.WARN },
  })
  -- A throw is logged at warn.
  eq(vim.tbl_contains(logged, "launch: fake: cannot read your config: boom"), true)
end

T["options()"]["read_config: read without a bridge too"] = function()
  local L = launch()
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub of a fresh module
  L.bridge_dir = function()
    return nil
  end
  require("duet.config").setup({})
  local reader = reading_agent(function()
    return "found"
  end)
  local capture = h.capture_notify()
  local opts = L.options(reader, "s1", "/w")
  capture.restore()
  eq(assert(opts, "no options").config, "found")
end

T["options()"]["spec() keeps config only for an adapter with read_config"] = function()
  local opts = { cwd = "/w", session_id = "s1", config = { agent = "mine" } }
  eq(launch().spec(agent(EVERY), opts).config, nil)
  local reader = reading_agent(function() end)
  eq(launch().spec(reader, opts).config, { agent = "mine" })
end

---A plugin dir under a new temp dir with `files` (paths relative to it, written empty).
---@param files string[]
---@return string dir
local function plugin_dir(files)
  local dir = vim.fs.normalize(h.tmp_dir())
  for _, rel in ipairs(files) do
    vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. rel), "p")
    vim.fn.writefile({}, dir .. "/" .. rel)
  end
  return dir
end

local DUET_FILES = { "bridge/mcp.lua", "bridge/hook.lua", "bridge/boot.lua", "plugin/duet.lua" }

---bridge_dir(), hook_path() and the bridge options() gives with `dirs` first on 'runtimepath' and
---no bridge next to the Lua modules, as in a LuaRocks install.
---@param dirs string[]
---@return table
local function lookup(dirs)
  local L = launch()
  local filereadable = vim.fn.filereadable
  local rtp = vim.o.runtimepath
  -- selene: allow(incorrect_standard_library_use)
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.fn.filereadable = function(path)
    return vim.startswith(path, L.plugin_root() .. "/") and 0 or filereadable(path)
  end
  vim.opt.runtimepath:prepend(table.concat(dirs, ","))
  local capture = h.capture_notify()
  local ok, got = pcall(function()
    local opts = assert(L.options(agent(EVERY), "s1", "/w"), "no options")
    return { dir = L.bridge_dir() or false, hook = L.hook_path(), mcp = opts.mcp and opts.mcp.command[3] or false }
  end)
  capture.restore()
  -- selene: allow(incorrect_standard_library_use)
  vim.fn.filereadable = filereadable
  vim.o.runtimepath = rtp
  assert(ok, got)
  return got
end

T["options()"]["finds duet's bridge on 'runtimepath' when it is not next to the Lua modules"] = function()
  local rock = plugin_dir(DUET_FILES)
  eq(lookup({ rock }), { dir = rock .. "/bridge", hook = rock .. "/bridge/hook.lua", mcp = rock .. "/bridge/mcp.lua" })
end

T["options()"]["skips another plugin's bridge/mcp.lua on 'runtimepath'"] = function()
  -- Earlier on 'runtimepath': a bridge/ of the same names, but no plugin/duet.lua.
  local foreign = plugin_dir({ "bridge/mcp.lua", "bridge/hook.lua", "bridge/boot.lua", "plugin/other.lua" })
  local rock = plugin_dir(DUET_FILES)
  eq(lookup({ foreign, rock }).dir, rock .. "/bridge")
  -- Only the foreign one: no bridge.
  eq(lookup({ foreign }).dir, false)
end

T["options()"]["without a bridge: no MCP server, hooks, skills or built-in prompt, and one notification"] = function()
  local L = launch()
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub of a fresh module
  L.bridge_dir = function()
    return nil
  end
  local capture = h.capture_notify()
  local opts
  local ok, got = pcall(warnings, function()
    opts = options()
  end)
  capture.restore()
  assert(ok, got)
  eq(#got, 1)
  eq(got[1]:find("the MCP bridge (bridge/mcp.lua) is neither", 1, true) ~= nil, true)
  eq({ opts.mcp, opts.hooks, opts.skills, opts.system_prompt }, { nil, nil, nil, nil })
  eq({ opts.cwd, opts.session_id }, { "/w", "s1" })
  eq(#capture.messages, 1)
  eq(L.bridge_path(), nil)
  eq(L.bridge_command(), nil)
end

T["options()"]["without a bridge: the system_prompt option's string stays"] = function()
  local L = launch()
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub of a fresh module
  L.bridge_dir = function()
    return nil
  end
  local capture = h.capture_notify()
  local ok, opts = pcall(options, { system_prompt = "mine" })
  capture.restore()
  assert(ok, opts)
  eq(opts.system_prompt, "mine")
end

T["options()"]["warns in the log about a prompt part that is not a string"] = function()
  local L = launch()
  L.register_system_prompt("number", function()
    ---@diagnostic disable-next-line: return-type-mismatch -- a part of the wrong type, on purpose
    return 42
  end)
  local prompt
  local got = warnings(function()
    prompt = options().system_prompt
  end)
  eq(got, { "launch: system prompt part number gave a number, not a string: left out" })
  eq(prompt:find("42", 1, true), nil)
end

T["options()"]["builds no system prompt for an agent without the capability"] = function()
  local L = launch()
  local calls = 0
  L.register_system_prompt("counted", function()
    calls = calls + 1
    return "counted part"
  end)
  local opts = assert(L.options(agent(NONE), "s1", "/w"), "no options")
  eq({ opts.system_prompt, calls }, { nil, 0 })
  opts = assert(L.options(agent(EVERY), "s1", "/w"), "no options")
  eq({ opts.system_prompt:find("counted part", 1, true) ~= nil, calls }, { true, 1 })
end

-- skills ---------------------------------------------------------------------

---The names of the skills options() gives, after setup(`config`).
---@param config? table
---@return string[]|nil
local function skill_names(config)
  local skills = options(config).skills
  return skills and vim.tbl_map(function(skill)
    return skill.name
  end, skills)
end

T["options()"]["the built-in skill explain: its description and the explain protocol"] = function()
  local skills = assert(options().skills, "no skills")
  eq(skills[1].name, "explain")
  eq(skills[1].description:find("walk them through", 1, true) ~= nil, true)
  eq(skills[1].content, require("duet.review.explain.prompt").skill())
  eq(vim.startswith(skills[1].content, require("duet.review.explain.prompt").text()), true)
end

T["options()"]["explain is the one built-in skill; it covers a pull request"] = function()
  eq(skill_names(), { "explain" })
  local skills = assert(options().skills, "no skills")
  eq(skills[1].description:find("a pull request", 1, true) ~= nil, true)
  -- A request to review one with the user loads it too.
  eq(skills[1].description:find("review a pull request", 1, true) ~= nil, true)
end

T["options()"]["skills = false gives none"] = function()
  eq(skill_names({ skills = false }), nil)
end

T["options()"]["adds registered skills, in order, a replaced one in its place"] = function()
  local L = launch()
  L.register_skill("one", { description = "first", content = "first skill" })
  L.register_skill("two", {
    description = "second",
    content = function()
      return "second skill"
    end,
  })
  L.register_skill("none", {
    description = "none",
    content = function()
      return nil
    end,
  })
  L.register_skill("boom", {
    description = "boom",
    content = function()
      error("broken skill")
    end,
  })
  L.register_skill("one", { description = "first, replaced", content = "first skill, replaced" })
  local skills = assert(options().skills, "no skills")
  eq(vim.list_slice(skills, #skills - 1), {
    { name = "one", description = "first, replaced", content = "first skill, replaced" },
    { name = "two", description = "second", content = "second skill" },
  })
  eq(skills[1].name, "explain")
  eq(#skills, 3)
end

T["options()"]["warns in the log about a skill that is not a string"] = function()
  local L = launch()
  L.register_skill("number", {
    description = "a number",
    content = function()
      ---@diagnostic disable-next-line: return-type-mismatch -- a skill of the wrong type, on purpose
      return 42
    end,
  })
  local names
  local got = warnings(function()
    names = skill_names()
  end)
  eq(got, { "launch: skill number gave a number, not a string: left out" })
  eq(vim.tbl_contains(names, "number"), false)
end

T["options()"]["builds no skills for an agent without the capability"] = function()
  local L = launch()
  local calls = 0
  L.register_skill("counted", {
    description = "counted",
    content = function()
      calls = calls + 1
      return "counted skill"
    end,
  })
  local opts =
    assert(L.options(agent({ mcp = true, plan_hook = true, system_prompt = true }), "s1", "/w"), "no options")
  eq({ opts.skills, calls }, { nil, 0 })
  -- Nor for one without duet's tools, which the skills call.
  opts = assert(L.options(agent({ mcp = false, skills = true }), "s1", "/w"), "no options")
  eq({ opts.skills, calls }, { nil, 0 })
  local names = vim.tbl_map(function(skill)
    return skill.name
  end, assert(L.options(agent(EVERY), "s1", "/w"), "no options").skills)
  eq({ vim.tbl_contains(names, "counted"), calls }, { true, 1 })
end

local bad_skills = {
  { "an empty name", "", { description = "d", content = "c" } },
  { "an upper-case name", "Tour", { description = "d", content = "c" } },
  { "a name with a slash", "a/b", { description = "d", content = "c" } },
  { "a name starting with -", "-a", { description = "d", content = "c" } },
  { "a name ending with -", "tour-", { description = "d", content = "c" } },
  { "a name with --", "a--b", { description = "d", content = "c" } },
  { "a name of 65 bytes", string.rep("a", 65), { description = "d", content = "c" } },
  { "no description", "a", { content = "c" } },
  { "a blank description", "a", { description = " ", content = "c" } },
  { "content not a string or function", "a", { description = "d", content = 1 } },
  { "no table", "a", "c" },
}

T["register_skill()"] = MiniTest.new_set({ parametrize = bad_skills })

T["register_skill()"]["rejects %s"] = function(_, name, skill)
  eq(pcall(launch().register_skill, name, skill), false)
end

-- plugin_root() is fixed when duet.launch loads, so a relative 'runtimepath' entry and a later
-- :cd don't move the bridge.
local rel_child = h.new_child()

T["plugin_root()"] = MiniTest.new_set({ hooks = { pre_case = rel_child.setup, post_case = rel_child.stop } })

T["plugin_root()"]["stays the plugin's after a :cd, with a relative 'runtimepath' entry"] = function()
  local repo = vim.fs.normalize(vim.fn.getcwd())
  local got = rel_child.lua(
    [[
    local repo, elsewhere = ...
    vim.fn.chdir(repo)
    for name in pairs(package.loaded) do
      if name == "duet" or name:find("^duet%.") then
        package.loaded[name] = nil
      end
    end
    -- First on 'runtimepath', so `require` finds the module through it: a relative source.
    vim.opt.runtimepath:prepend(".")
    local L = require("duet.launch")
    local source = debug.getinfo(L.plugin_root, "S").source
    vim.fn.chdir(elsewhere)
    return { source = source, root = L.plugin_root(), bridge = L.bridge_command()[3] }
  ]],
    { repo, h.tmp_dir() }
  )
  -- The case means something only if the module was loaded through the relative entry.
  eq(vim.startswith(got.source, "@./") or vim.startswith(got.source, "@lua/"), true)
  eq(got.root, repo)
  eq(got.bridge, repo .. "/bridge/mcp.lua")
end

-- hook_command() -------------------------------------------------------------

T["hook_command()"] = MiniTest.new_set()

T["hook_command()"]["runs the hook bridge with this Neovim, the hook's name its argument"] = function()
  local script = vim.fs.normalize(vim.fn.getcwd()) .. "/bridge/hook.lua"
  eq(launch().hook_path(), script)
  eq(launch().hook_command("plan_review"), { vim.v.progpath, "-l", script, "plan_review" })
  eq(vim.fn.filereadable(script), 1)
  eq(pcall(launch().hook_command, nil), false)
end

-- remove() -------------------------------------------------------------------

local child = h.new_child()

T["remove()"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["remove()"]["deletes a run dir under run_root() and nothing outside it"] = function()
  local outside = h.tmp_dir()
  local result = child.lua(
    [[
    local L = require("duet.launch")
    local inside = vim.fs.joinpath(L.run_root(), "s1")
    vim.fn.mkdir(inside, "p")
    L.remove(inside)
    L.remove(...)
    L.remove(L.run_root())
    return {
      inside = vim.uv.fs_stat(inside) ~= nil,
      root = vim.uv.fs_stat(L.run_root()) ~= nil,
    }
  ]],
    { outside }
  )
  eq(result, { inside = false, root = true })
  eq(exists(outside), true)
end

T["remove()"]["removes the links of a run dir, never what they point to"] = function()
  local home = user_home(USER_FILES)
  local result = child.lua(
    [[
    local L = require("duet.launch")
    local run_dir = vim.fs.joinpath(L.run_root(), "s1")
    local home = ...
    local ok, err = L.write(run_dir, { { path = run_dir .. "/home/agents/duet.json", content = "duet's" } }, {
      { path = run_dir .. "/home", source = home },
      { path = run_dir .. "/home/agents", source = home .. "/agents" },
    })
    local linked = vim.uv.fs_lstat(run_dir .. "/home/settings").type
    L.remove(run_dir)
    return { ok = ok, err = err, linked = linked, gone = vim.uv.fs_lstat(run_dir) == nil }
  ]],
    { home }
  )
  eq(result, { ok = true, linked = "link", gone = true })
  intact(home, USER_FILES)
  eq(vim.fn.readdir(home), { "agents", "settings", "steering" })
  eq(vim.fn.readdir(home .. "/agents"), { "duet.json", "mine.json" })
end

-- agent_version() --------------------------------------------------------------

T["agent_version()"] = MiniTest.new_set()

-- The session root the probe runs in.
local CWD = vim.fn.getcwd()

---An agent whose `cmd` is a shell script: it appends a line to `<dir>/calls` each time it
---runs, then runs `body` with its arguments in "$@".
---@param body string
---@param extra? table fields over the agent's
---@return table agent
---@return string calls the calls file
local function versioned(body, extra)
  local dir = h.tmp_dir()
  local calls = dir .. "/calls"
  local script = ('echo "$*" >> %s; %s'):format(vim.fn.shellescape(calls), body)
  local a = vim.tbl_extend("force", agent(), { cmd = { "sh", "-c", script, "sh" }, version_args = { "--version" } })
  return vim.tbl_extend("force", a, extra or {}), calls
end

local function calls_of(path)
  return vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
end

T["agent_version()"]["what cmd plus version_args prints, trimmed, asked once"] = function()
  local a, calls = versioned('echo "  2.1.337 (Claude Code)"')
  eq(launch().agent_version(a, CWD), "2.1.337 (Claude Code)")
  eq(launch().agent_version(a, CWD), "2.1.337 (Claude Code)")
  eq(calls_of(calls), { "--version" })
end

T["agent_version()"]["none for an adapter without version_args, which runs nothing"] = function()
  local a, calls = versioned("echo 1.0.0", { version_args = false })
  a.version_args = nil
  eq(launch().agent_version(a, CWD), nil)
  eq(calls_of(calls), {})
end

T["agent_version()"]["asked again for another env"] = function()
  local a, calls = versioned('echo "$V"', { env = { V = "1.0.0" } })
  eq(launch().agent_version(a, CWD), "1.0.0")
  local b = vim.tbl_extend("force", a, { env = { V = "2.0.0" } })
  eq(launch().agent_version(b, CWD), "2.0.0")
  eq(launch().agent_version(a, CWD), "1.0.0")
  eq(#calls_of(calls), 2)
end

T["agent_version()"]["runs in the session's root, asked again for another"] = function()
  local a, calls = versioned("pwd")
  ---@param path string
  ---@return string
  local function real(path)
    return assert(vim.uv.fs_realpath(path)) --[[@as string]]
  end
  local dir = real(h.tmp_dir())
  eq(real(assert(launch().agent_version(a, dir))), dir)
  eq(real(assert(launch().agent_version(a, CWD))), real(CWD))
  eq(launch().agent_version(a, dir) ~= nil, true)
  eq(#calls_of(calls), 2)
end

T["agent_version()"]["none, and not asked again, when the command fails"] = function()
  local a, calls = versioned("echo 1.0.0; exit 3")
  eq(launch().agent_version(a, CWD), nil)
  eq(launch().agent_version(a, CWD), nil)
  eq(#calls_of(calls), 1)
end

T["agent_version()"]["none when it prints nothing"] = function()
  local a = versioned("true")
  eq(launch().agent_version(a, CWD), nil)
end

T["agent_version()"]["none when the command cannot run"] = function()
  local a = vim.tbl_extend("force", agent(), { cmd = { "/nonexistent/duet-agent" }, version_args = { "--version" } })
  eq(launch().agent_version(a, CWD), nil)
end

---Call agent_version() and return its result and how long it took, in milliseconds.
---@param a table the agent
---@return string|nil version
---@return number ms
local function timed_version(a)
  local start = vim.uv.hrtime()
  local version = launch().agent_version(a, CWD)
  return version, (vim.uv.hrtime() - start) / 1e6
end

---Wait until agent_version() no longer has a probe running for `a` in CWD.
---@param a table the agent
local function wait_settled(a)
  eq(
    h.wait(function()
      local misses = launch().version_misses(a)
      return #misses == 0 or not misses[1].pending
    end, 5000),
    true
  )
end

T["agent_version()"]["none at first when it answers late, then the late answer without waiting"] = function()
  launch().VERSION_TIMEOUT_MS = 100
  local a, calls = versioned("sleep 0.5; echo 1.2.3")
  local version, ms = timed_version(a)
  eq(version, nil)
  eq(ms < h.timeout(1000), true)
  eq(launch().version_misses(a), { { cwd = CWD, reason = "still answering after 0.1 s", pending = true } })
  wait_settled(a)
  version, ms = timed_version(a)
  eq(version, "1.2.3")
  eq(ms < 50, true)
  eq(launch().version_misses(a), {})
  eq(#calls_of(calls), 1)
end

T["agent_version()"]["none at once while the late answer is pending, with no second probe"] = function()
  launch().VERSION_TIMEOUT_MS = 100
  local a, calls = versioned("sleep 1; echo 1.2.3")
  eq(launch().agent_version(a, CWD), nil)
  local version, ms = timed_version(a)
  eq(version, nil)
  eq(ms < 50, true)
  wait_settled(a)
  eq(launch().agent_version(a, CWD), "1.2.3")
  eq(#calls_of(calls), 1)
end

T["agent_version()"]["none, and not asked again, when it fails or prints nothing"] = MiniTest.new_set({
  parametrize = {
    { "exit 3 at once", "echo 1.0.0; exit 3", "exit 3" },
    { "nothing at once", "true", "printed nothing" },
    { "exit 3 late", "sleep 0.5; echo 1.0.0; exit 3", "exit 3" },
    { "nothing late", "sleep 0.5", "printed nothing" },
  },
})

T["agent_version()"]["none, and not asked again, when it fails or prints nothing"]["%s"] = function(_, body, reason)
  launch().VERSION_TIMEOUT_MS = 100
  local a, calls = versioned(body)
  eq(launch().agent_version(a, CWD), nil)
  wait_settled(a)
  eq(launch().agent_version(a, CWD), nil)
  eq(launch().version_misses(a), { { cwd = CWD, reason = reason, pending = false } })
  eq(#calls_of(calls), 1)
end

---The reason version_misses() gives for a probe the bound killed.
---@return string
local function no_answer()
  return ("no answer in %g s"):format(launch().VERSION_LATE_TIMEOUT_MS / 1000)
end

T["agent_version()"]["keeps the version a wrapper printed before its child held the output past the bound"] = function()
  launch().VERSION_TIMEOUT_MS = 100
  launch().VERSION_LATE_TIMEOUT_MS = h.timeout(500)
  -- It answers and exits, but a background child (an update check) keeps its output open.
  local a = versioned("echo 1.2.3; sleep 60 &")
  eq(launch().agent_version(a, CWD), nil)
  wait_settled(a)
  eq(launch().agent_version(a, CWD), "1.2.3")
end

T["agent_version()"]["kills a probe that never answers after the bound, and keeps none"] = function()
  launch().VERSION_TIMEOUT_MS = 100
  -- Long enough for the shell to write its pids on a slow runner.
  launch().VERSION_LATE_TIMEOUT_MS = h.timeout(500)
  local dir = h.tmp_dir()
  local pid_file = dir .. "/pid"
  local a = versioned(("echo $$ > %s; exec sleep 60"):format(vim.fn.shellescape(pid_file)))
  eq(launch().agent_version(a, CWD), nil)
  eq(
    h.wait(function()
      return #calls_of(pid_file) == 1
    end, 2000),
    true
  )
  local pid = assert(tonumber(calls_of(pid_file)[1]))
  wait_settled(a)
  eq(launch().version_misses(a), { { cwd = CWD, reason = no_answer(), pending = false } })
  -- The process is gone (killed, then reaped).
  eq(
    h.wait(function()
      return vim.uv.kill(pid, 0) ~= 0
    end, 2000),
    true
  )
  eq(launch().agent_version(a, CWD), nil)
end

T["agent_version()"]["kills the children of a wrapper that never answers too"] = function()
  launch().VERSION_TIMEOUT_MS = 100
  -- Long enough for the shell to write its pids on a slow runner.
  launch().VERSION_LATE_TIMEOUT_MS = h.timeout(500)
  local pids_file = h.tmp_dir() .. "/pids"
  -- A shim that runs the CLI without exec: its child holds the output open.
  local a = versioned(("sleep 60 & echo $$ $! > %s; wait"):format(vim.fn.shellescape(pids_file)))
  eq(launch().agent_version(a, CWD), nil)
  eq(
    h.wait(function()
      return #calls_of(pids_file) == 1
    end, 2000),
    true
  )
  local pids = vim.split(calls_of(pids_file)[1], " ")
  wait_settled(a)
  eq(launch().version_misses(a), { { cwd = CWD, reason = no_answer(), pending = false } })
  for _, pid in ipairs(pids) do
    eq(
      h.wait(function()
        return vim.uv.kill(assert(tonumber(pid)), 0) ~= 0
      end, 2000),
      true
    )
  end
end

T["agent_version()"]["version_misses() lists the roots without a version, of this agent only"] = function()
  local a = versioned("echo 1.0.0; exit 3")
  local b = versioned("echo 2.0.0")
  local dir = h.tmp_dir()
  eq(launch().agent_version(a, dir), nil)
  eq(launch().agent_version(a, CWD), nil)
  eq(launch().agent_version(b, CWD), "2.0.0")
  local want = { { cwd = dir, reason = "exit 3", pending = false }, { cwd = CWD, reason = "exit 3", pending = false } }
  table.sort(want, function(x, y)
    return x.cwd < y.cwd
  end)
  eq(launch().version_misses(a), want)
  eq(launch().version_misses(b), {})
  eq(launch().version_misses(agent()), {})
end

T["agent_version()"]["options() asks it, and spec() keeps it for an adapter with version_args"] = function()
  require("duet.config").setup({})
  local a = versioned("echo 2.1.78")
  local opts = assert(launch().options(a, "s1", CWD))
  eq(opts.version, "2.1.78")
  eq(launch().spec(a, opts).version, "2.1.78")
  local plain = agent()
  eq(launch().options(plain, "s2", "/w").version, nil)
  eq(launch().spec(plain, { cwd = "/w", session_id = "s3", version = "9.9.9" }).version, nil)
end

return T
