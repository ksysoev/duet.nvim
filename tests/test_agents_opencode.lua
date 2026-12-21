local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local captures = dofile("tests/captures/load.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local RUN = "/run/duet/s1"
local PROMPT_FILE = RUN .. "/system-prompt.md"

local function opencode()
  return assert(require("duet.agents").get("opencode"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

---duet's server entry of MCP above, with `extra` over it.
local function server(extra)
  return vim.tbl_extend("force", {
    type = "local",
    command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" },
    environment = { NVIM = "/s.sock" },
    enabled = true,
  }, extra or {})
end

---The plan's OPENCODE_CONFIG_CONTENT, decoded (nil without one).
local function content(plan)
  local value = (plan.env or {}).OPENCODE_CONFIG_CONTENT
  return value and vim.json.decode(value) or nil
end

---The plan's OPENCODE_CONFIG_CONTENT as it is (it must have one).
---@param plan duet.LaunchPlan
---@return string
local function raw(plan)
  local value = (plan.env or {}).OPENCODE_CONFIG_CONTENT
  assert(type(value) == "string", "no OPENCODE_CONFIG_CONTENT")
  return value
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "nothing offered: no config", spec = {}, config = nil, files = {} },
  {
    name = "an mcp server",
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
    files = {},
  },
  {
    name = "an mcp server with a tool timeout, in ms",
    spec = { mcp = MCP, tool_timeout_ms = 3600000 },
    config = { mcp = { duet = server({ timeout = 3600000 }) } },
    files = {},
  },
  { name = "a tool timeout without mcp: nothing", spec = { tool_timeout_ms = 1000 }, config = nil, files = {} },
  {
    name = "the system prompt: a file in the run dir, in instructions",
    spec = { system_prompt = 'Use duet.\nCall "open_file".' },
    config = { instructions = { PROMPT_FILE } },
    files = { { path = PROMPT_FILE, content = 'Use duet.\nCall "open_file".' } },
  },
  {
    name = "everything, with the user's args after cmd and their env",
    opts = { args = { "--model", "x/y" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, system_prompt = "hi", tool_timeout_ms = 1000 },
    argv = { "opencode", "--model", "x/y" },
    env = { EXTRA = "1" },
    config = { mcp = { duet = server({ timeout = 1000 }) }, instructions = { PROMPT_FILE } },
    files = { { path = PROMPT_FILE, content = "hi" } },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "npx", "opencode-ai" } },
    spec = { mcp = MCP },
    argv = { "npx", "opencode-ai" },
    config = { mcp = { duet = server() } },
    files = {},
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { opencode = case.opts } })
    local plan = opencode():launch(spec(case.spec))
    eq(plan.argv, case.argv or { "opencode" })
    eq(content(plan), case.config)
    local env = vim.deepcopy(plan.env)
    env.OPENCODE_CONFIG_CONTENT = nil
    eq(env, case.env or {})
    eq(plan.files, case.files)
  end
end

T["launch()"]["gives an empty environment as an object"] = function()
  local plan = opencode():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  eq(raw(plan):find('"environment":{}', 1, true) ~= nil, true)
end

T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"] = MiniTest.new_set()

local user_cases = {
  {
    name = "keeps their other keys",
    user = '{"model":"anthropic/x","share":"disabled"}',
    spec = { mcp = MCP },
    config = { model = "anthropic/x", share = "disabled", mcp = { duet = server() } },
  },
  {
    name = "keeps their MCP servers",
    user = '{"mcp":{"other":{"type":"remote","url":"https://x"}}}',
    spec = { mcp = MCP },
    config = { mcp = { other = { type = "remote", url = "https://x" }, duet = server() } },
  },
  {
    name = "replaces their server named like duet's",
    user = '{"mcp":{"duet":{"type":"local","command":["mine"]}}}',
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
  },
  {
    name = "puts their instructions, a string, before duet's",
    user = '{"instructions":"mine.md"}',
    spec = { system_prompt = "hi" },
    config = { instructions = { "mine.md", PROMPT_FILE } },
  },
  {
    name = "puts their instructions, a list, before duet's",
    user = '{"instructions":["a.md","b.md"]}',
    spec = { system_prompt = "hi" },
    config = { instructions = { "a.md", "b.md", PROMPT_FILE } },
  },
  {
    name = "takes null as none",
    user = '{"mcp":null,"instructions":null}',
    spec = { mcp = MCP, system_prompt = "hi" },
    config = { mcp = { duet = server() }, instructions = { PROMPT_FILE } },
  },
  {
    name = "is passed as it is when duet offers nothing",
    user = "{ // mine\n}",
    spec = {},
    raw = "{ // mine\n}",
  },
  {
    name = "is replaced when blank",
    user = "  ",
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
  },
}

for _, case in ipairs(user_cases) do
  T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"][case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    local plan = opencode():launch(spec(case.spec))
    if case.raw then
      eq(plan.env.OPENCODE_CONFIG_CONTENT, case.raw)
    else
      eq(content(plan), case.config)
    end
  end
end

T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"]["keeps an empty object and null as they were"] = function()
  require("duet.config").setup({
    agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = '{"provider":{},"x":null}' } } },
  })
  local plan = opencode():launch(spec({ mcp = MCP }))
  local text = raw(plan)
  eq(text:find('"provider":{}', 1, true) ~= nil, true)
  eq(text:find('"x":null', 1, true) ~= nil, true)
end

-- The key order of the user's objects, kept at every depth: opencode v1's permission rules are
-- ordered (the last that matches wins). duet's own entries (its MCP server, v2's rule and policy)
-- have their keys sorted.
local DUET_SERVER = '"duet":{"command":["/bin/nvim","-l","/p/bridge/mcp.lua"],"enabled":true,'
  .. '"environment":{"NVIM":"/s.sock"},"type":"local"}'
local order_cases = {
  {
    name = "a main session's permission",
    user = '{"permission":{"*":"ask","bash":"allow","edit":"deny","read":"allow"}}',
    spec = { version = "1.19.6", mcp = MCP },
    want = '{"permission":{"*":"ask","bash":"allow","edit":"deny","read":"allow"},"mcp":{' .. DUET_SERVER .. "}}",
  },
  {
    name = "a pattern object and an agent's own permission",
    user = '{"agent":{"build":{"permission":{"*":"deny","read":"allow","bash":{"*":"ask","git *":"allow"}}}},'
      .. '"permission":{"bash":{"*":"ask","git *":"allow","git push *":"deny"},"*":"allow"}}',
    spec = { system_prompt = "hi" },
    want = '{"agent":{"build":{"permission":{"*":"deny","read":"allow","bash":{"*":"ask","git *":"allow"}}}},'
      .. '"permission":{"bash":{"*":"ask","git *":"allow","git push *":"deny"},"*":"allow"},'
      .. '"instructions":["'
      .. PROMPT_FILE
      .. '"]}',
  },
  {
    name = "objects in lists, and an empty object and null",
    user = '{"z":[{"b":1,"a":[{"d":true,"c":null}]}],"y":{},"x":null}',
    spec = { system_prompt = "hi" },
    want = '{"z":[{"b":1,"a":[{"d":true,"c":null}]}],"y":{},"x":null,"instructions":["' .. PROMPT_FILE .. '"]}',
  },
  {
    name = "the keys duet merges into keep their places, a server named like duet's too",
    user = '{"mcp":{"z":{"url":"u","type":"remote"},"duet":{"command":["mine"]},"a":{"type":"remote","url":"v"}},'
      .. '"model":"m","instructions":"a.md"}',
    spec = { version = "1.19.6", mcp = MCP, system_prompt = "hi" },
    want = '{"mcp":{"z":{"url":"u","type":"remote"},'
      .. DUET_SERVER
      .. ',"a":{"type":"remote","url":"v"}},'
      .. '"model":"m","instructions":["a.md","'
      .. PROMPT_FILE
      .. '"]}',
  },
  {
    name = "a read-only v1 session: the user's rules in order, edit replaced by the deny last",
    user = '{"model":"m","permission":{"*":"ask","edit":"allow","bash":{"*":"ask","git *":"allow"}},"theme":"t"}',
    spec = { version = "1.19.6", read_only = true },
    want = '{"model":"m","permission":{"*":"ask","bash":{"*":"ask","git *":"allow"},"edit":"deny"},"theme":"t"}',
  },
  {
    name = "a read-only v1 session: a permission string",
    user = '{"theme":"t","permission":"ask","model":"m"}',
    spec = { version = "1.19.6", read_only = true },
    want = '{"theme":"t","permission":{"*":"ask","edit":"deny"},"model":"m"}',
  },
  {
    name = "a read-only v2 session: the user's rules in their key order",
    user = '{"permissions":[{"resource":"*","effect":"allow","action":"edit"}],"model":"m"}',
    spec = { version = "opencode v2.6.3", read_only = true },
    want = '{"permissions":[{"resource":"*","effect":"allow","action":"edit"},'
      .. '{"action":"edit","effect":"deny","resource":"*"}],"model":"m",'
      .. '"policies":[{"action":"tool.use","effect":"deny","resource":"edit:*"}]}',
  },
}

for _, case in ipairs(order_cases) do
  T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"]["keeps the key order: " .. case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    eq(raw(opencode():launch(spec(case.spec))), case.want)
  end
end

T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"]["keeps the key order: duet's keys after the user's"] = function()
  local user = '{"theme":"t","model":"m","share":"manual","autoupdate":false}'
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local plan = opencode():launch(spec({
    version = "1.19.6",
    mcp = MCP,
    system_prompt = "hi",
    skills = { { name = "x", description = "x", content = "x" } },
    hooks = { { name = "status", event = "session.status", command = { "nvim" } } },
    read_only = true,
  }))
  local text = raw(plan)
  local keys = {}
  for key in text:gmatch('[{,]"(%w+)":') do
    keys[#keys + 1] = key
  end
  -- Each top-level key once, in the order it comes: the user's, then duet's in the order it adds them.
  local top = vim.tbl_filter(function(key)
    return vim.list_contains(
      { "theme", "model", "share", "autoupdate", "mcp", "instructions", "skills", "plugin", "permission" },
      key
    )
  end, keys)
  eq(top, { "theme", "model", "share", "autoupdate", "mcp", "instructions", "skills", "plugin", "permission" })
  eq(vim.endswith(text, ',"permission":{"edit":"deny"}}'), true)
end

T["launch()"]["refuses a user config duet cannot merge"] = MiniTest.new_set({
  parametrize = {
    {
      "JSONC",
      '{"model":"x" // mine\n}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not valid JSON %(comments are not allowed%): ",
    },
    { "an array", '["x"]', "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not a JSON object$" },
    { "a string", '"x"', "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not a JSON object$" },
    {
      "mcp not an object",
      '{"mcp":["x"]}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT: `mcp` is not an object$",
    },
    {
      "instructions not a list",
      '{"instructions":{"a":1}}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT: `instructions` is not a string or a list$",
    },
    {
      "not UTF-8",
      '{"model":"\255"}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not valid UTF%-8, which JSON must be$",
    },
  },
})

T["launch()"]["refuses a user config duet cannot merge"]["works"] = function(_, user, pattern)
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local ok, err = pcall(opencode().launch, opencode(), spec({ mcp = MCP, system_prompt = "hi" }))
  eq(ok, false)
  eq(tostring(err):find(pattern) ~= nil, true)
  -- duet.launch reports it, and writes nothing.
  local run_dir = vim.fs.joinpath(require("duet.launch").run_root(), "user-" .. vim.fn.rand())
  local s = vim.tbl_extend("force", spec({ mcp = MCP, system_prompt = "hi" }), { run_dir = run_dir })
  local plan, perr = require("duet.launch").prepare(opencode(), s)
  eq(plan, nil)
  eq(perr, "launch: adapter error: " .. err)
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "opencode: cannot pass '/caf\239\191\189/bridge/mcp.lua': it is not valid UTF-8, which JSON must be",
    },
    {
      "an env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/tmp/\255.sock" } }) },
      "opencode: cannot pass '/tmp/\239\191\189.sock': it is not valid UTF-8, which JSON must be",
    },
    {
      "the run dir, in instructions",
      { run_dir = "/run/\255", system_prompt = "hi" },
      "opencode: cannot pass '/run/\239\191\189/system-prompt.md': it is not valid UTF-8, which JSON must be",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(opencode().launch, opencode(), spec(extra))
  eq({ ok, err }, { false, want })
end

T["launch()"]["writes every file in the run dir"] = function()
  local plan = opencode():launch(spec({ mcp = MCP, system_prompt = "hi" }))
  for _, file in ipairs(plan.files) do
    eq(vim.startswith(file.path, RUN .. "/"), true)
  end
  for _, path in ipairs(content(plan).instructions) do
    eq(vim.startswith(path, RUN .. "/"), true)
  end
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  opencode():launch({ cwd = "/w", session_id = "s", run_dir = run_dir, mcp = MCP, system_prompt = "x" })
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    opencode():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers an opencode session"] = function()
  -- An opencode that says its version, which duet.launch asks.
  local cli = h.tmp_dir() .. "/opencode"
  vim.fn.writefile({ "#!/bin/sh", 'echo "opencode v2.5.1"' }, cli)
  vim.uv.fs_chmod(cli, tonumber("755", 8))
  require("duet.config").setup({ agents = { opencode = { cmd = { cli } } } })
  local launch = require("duet.launch")
  local s = launch.spec(opencode(), assert(launch.options(opencode(), "s1", h.tmp_dir())))
  -- The hook `status` on each event, which the plugin of v1 or v2 sends, then (v2) the prompt hook.
  local want = vim.tbl_map(function(ev)
    return "status " .. ev.event
  end, opencode().hook_events.status)
  want[#want + 1] = "prompt_context prompt"
  eq(
    vim.tbl_map(function(hook)
      return hook.name .. " " .. hook.event
    end, s.hooks),
    want
  )
  eq(s.version, "opencode v2.5.1")
  local skills = assert(s.skills, "duet.launch offers no skills")
  eq(#skills > 0, true)
  local plan = opencode():launch(s)
  local config = assert(content(plan))
  eq(plan.argv, { cli, "--standalone" })
  eq(config.plugin, nil)
  local plugin_dir = vim.fs.joinpath(s.run_dir, "plugins", "duet-nvim-status")
  eq(config.plugins, { plugin_dir })
  eq(config.mcp.duet.command, s.mcp.command)
  eq(config.mcp.duet.timeout, s.tool_timeout_ms)
  eq(config.instructions, { vim.fs.joinpath(s.run_dir, "system-prompt.md") })
  eq(config.skills, { vim.fs.joinpath(s.run_dir, "skills") })
  eq(plan.files[1], { path = config.instructions[1], content = s.system_prompt })
  eq(#plan.files, 2 + #skills)
  for i, skill in ipairs(skills) do
    eq(plan.files[i + 1].path, vim.fs.joinpath(s.run_dir, "skills", skill.name, "SKILL.md"))
  end
  local plugin = plan.files[#plan.files]
  eq(plugin.path, plugin_dir .. "/index.js")
  eq(plugin.content:find("const command = " .. vim.json.encode(s.hooks[1].command) .. ";", 1, true) ~= nil, true)
end

-- Side sessions: a fork (`--session <id> --fork` after the user's args, without their flags that
-- pick a session; an opencode v1 from 1.1.54 only) and read-only (in the config).
local SIDE_ARGS = {
  "--model",
  "x/y",
  "-c",
  "--session",
  "ses_a",
  "-s",
  "ses_b",
  "--continue",
  "--session=ses_d",
  "--fork",
  "--agent",
  "plan",
}
local fork_cases = {
  {
    name = "neither: the user's args as they are",
    spec = { version = "1.19.6" },
    argv = vim.list_extend({ "opencode" }, SIDE_ARGS),
  },
  {
    name = "a fork: without the user's flags that pick a session",
    spec = { version = "1.19.6", fork = "ses_m" },
    argv = { "opencode", "--model", "x/y", "--agent", "plan", "--session", "ses_m", "--fork" },
  },
  {
    name = "a fork with the first v1 that has one",
    spec = { version = "1.1.54", fork = "ses_m" },
    argv = { "opencode", "--model", "x/y", "--agent", "plan", "--session", "ses_m", "--fork" },
  },
  {
    name = "a v1 without --fork: fresh, and says why",
    spec = { version = "1.1.53", fork = "ses_m" },
    argv = vim.list_extend({ "opencode" }, SIDE_ARGS),
    fork_off = "opencode 1.1.53 has no --fork (it needs 1.1.54)",
  },
  {
    name = "a v2: fresh, and says why",
    spec = { version = "opencode v2.6.3", fork = "ses_m" },
    argv = vim.list_extend({ "opencode", "--standalone" }, SIDE_ARGS),
    fork_off = "opencode v2 has no --fork for its TUI (only `opencode mini` and `opencode run` take one)",
  },
  {
    name = "an unknown version: fresh, and says why",
    spec = { fork = "ses_m" },
    argv = vim.list_extend({ "opencode" }, SIDE_ARGS),
    fork_off = "duet cannot tell opencode's version, so not whether it can fork",
  },
  {
    name = "read-only: the command line as it is",
    spec = { version = "1.19.6", read_only = true },
    argv = vim.list_extend({ "opencode" }, SIDE_ARGS),
  },
  -- A side session leaves the flags that pick a session out, fresh or a fork.
  {
    name = "a side session, fresh: without the user's flags that pick a session",
    spec = { version = "1.19.6", side = true },
    argv = { "opencode", "--model", "x/y", "--agent", "plan" },
  },
  {
    name = "a side fork: the fork's flags after the user's",
    spec = { version = "1.19.6", side = true, fork = "ses_m" },
    argv = { "opencode", "--model", "x/y", "--agent", "plan", "--session", "ses_m", "--fork" },
  },
  {
    name = "a side session of a v1 without --fork: fresh, without them",
    spec = { version = "1.1.53", side = true, fork = "ses_m" },
    argv = { "opencode", "--model", "x/y", "--agent", "plan" },
    fork_off = "opencode 1.1.53 has no --fork (it needs 1.1.54)",
  },
  {
    name = "a side session of a v2: fresh, without them",
    spec = { version = "opencode v2.6.3", side = true, fork = "ses_m" },
    argv = { "opencode", "--standalone", "--model", "x/y", "--agent", "plan" },
    fork_off = "opencode v2 has no --fork for its TUI (only `opencode mini` and `opencode run` take one)",
  },
  {
    name = "a side session of an unknown version: fresh, without them",
    spec = { side = true },
    argv = { "opencode", "--model", "x/y", "--agent", "plan" },
  },
  {
    name = "a main session keeps them",
    spec = { version = "opencode v2.6.3", side = false },
    argv = vim.list_extend({ "opencode", "--standalone" }, SIDE_ARGS),
  },
}

-- What a fork drops of the user's args: only the flags that pick a session, and their values.
T["launch()"]["a fork drops only the flags that pick a session"] = MiniTest.new_set({
  parametrize = {
    { "a value that starts like -s: kept", { "--prompt", "-summarize", "-sX" }, { "--prompt", "-summarize", "-sX" } },
    { "a bare -s before a flag: that flag kept", { "-s", "--model", "x/y" }, { "--model", "x/y" } },
    { "a bare --session last", { "--model", "x/y", "--session" }, { "--model", "x/y" } },
    {
      "the forms with a value and the negations",
      { "-s=ses_a", "--continue=true", "--no-continue", "--fork=true", "--no-fork", "--session=ses_b", "--model", "m" },
      { "--model", "m" },
    },
    {
      "after --: kept, the fork before it",
      { "-c", "--model", "m", "--", "-s", "ses_a" },
      { "--model", "m" },
      { "--", "-s", "ses_a" },
    },
  },
})

T["launch()"]["a fork drops only the flags that pick a session"]["works"] = function(_, args, kept, after)
  require("duet.config").setup({ agents = { opencode = { args = args } } })
  local plan = opencode():launch(spec({ version = "1.19.6", fork = "ses_m" }))
  local want = vim.list_extend(vim.list_extend({ "opencode" }, kept), { "--session", "ses_m", "--fork" })
  eq(plan.argv, vim.list_extend(want, after or {}))
end

for _, case in ipairs(fork_cases) do
  T["launch()"]["side sessions: " .. case.name] = function()
    require("duet.config").setup({ agents = { opencode = { args = SIDE_ARGS } } })
    local plan = opencode():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(plan.fork_off, case.fork_off)
  end
end

-- A restart resumes the project's session by id (`--session <id>`, where a fork's flags go) in
-- place of the user's -c or --continue; without one, their args as they are. v1 and v2 alike.
T["launch()"]["a restart"] = MiniTest.new_set({
  parametrize = {
    {
      "--continue: by id",
      "1.19.6",
      { "--model", "x/y", "--continue" },
      { "opencode", "--model", "x/y", "--session", "ses_m" },
    },
    { "-c of a v2: by id", "opencode v2.6.3", { "-c" }, { "opencode", "--standalone", "--session", "ses_m" } },
    { "an unknown version: by id", false, { "-c" }, { "opencode", "--session", "ses_m" } },
    {
      "before the user's --",
      "1.19.6",
      { "-c", "--model", "m", "--", "-c" },
      { "opencode", "--model", "m", "--session", "ses_m", "--", "-c" },
    },
    {
      "no continue flag: as they are",
      "1.19.6",
      { "--model", "x/y", "-s", "ses_a" },
      { "opencode", "--model", "x/y", "-s", "ses_a" },
    },
    { "after --: as they are", "1.19.6", { "--", "--continue" }, { "opencode", "--", "--continue" } },
  },
})

T["launch()"]["a restart"]["works"] = function(_, version, args, want)
  version = version or nil
  require("duet.config").setup({ agents = { opencode = { args = args } } })
  eq(opencode():launch(spec({ version = version, resume = "ses_m" })).argv, want)
  -- Without a session to resume, the user's args as they are.
  local plain = opencode():launch(spec({ version = version })).argv
  eq(vim.list_slice(plain, #plain - #args + 1), args)
  eq(vim.list_contains(plain, "ses_m"), false)
end

local V2_PERMISSION = { action = "edit", resource = "*", effect = "deny" }
local V2_POLICY = { action = "tool.use", resource = "edit:*", effect = "deny" }

-- Read-only sessions: the config denies the edit tools, merged into the user's inline config.
local read_only_cases = {
  {
    name = "v1, nothing else offered: a config of the deny alone",
    spec = { version = "1.19.6" },
    config = { permission = { edit = "deny" } },
  },
  {
    name = "v1: the user's permission object kept, theirs for edit replaced",
    user = '{"permission":{"*":"allow","bash":{"git *":"allow"},"edit":"allow"},"model":"m"}',
    spec = { version = "1.19.6", mcp = MCP },
    config = {
      permission = { ["*"] = "allow", bash = { ["git *"] = "allow" }, edit = "deny" },
      model = "m",
      mcp = { duet = server() },
    },
  },
  {
    name = "v1: the user's permission string, for every tool",
    user = '{"permission":"allow"}',
    spec = { version = "1.19.6" },
    config = { permission = { ["*"] = "allow", edit = "deny" } },
  },
  {
    name = "v1: the user's empty permission and null",
    user = '{"permission":{},"x":null}',
    spec = { version = "1.19.6" },
    config = { permission = { edit = "deny" }, x = vim.NIL },
  },
  {
    name = "a version that tells neither: v1's form, which v2 reads too",
    spec = { version = "garbage" },
    config = { permission = { edit = "deny" } },
  },
  {
    name = "v2: a permission rule and a policy",
    spec = { version = "opencode v2.6.3" },
    config = { permissions = { V2_PERMISSION }, policies = { V2_POLICY } },
  },
  {
    name = "v2: after the user's own rules and policies, their v1 permission as it is",
    user = '{"permissions":[{"action":"edit","resource":"*","effect":"allow"}],'
      .. '"policies":[{"action":"x","resource":"*","effect":"allow"}],"permission":{"edit":"allow"}}',
    spec = { version = "opencode v2.6.3" },
    config = {
      permissions = { { action = "edit", resource = "*", effect = "allow" }, V2_PERMISSION },
      policies = { { action = "x", resource = "*", effect = "allow" }, V2_POLICY },
      permission = { edit = "allow" },
    },
  },
}

for _, case in ipairs(read_only_cases) do
  T["launch()"]["read-only: " .. case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    local main = opencode():launch(spec(case.spec))
    local main_config = main.env.OPENCODE_CONFIG_CONTENT
    eq(main_config == nil or not raw(main):find('"deny"', 1, true), true)
    local side = opencode():launch(spec(vim.tbl_extend("force", case.spec, { read_only = true })))
    eq(content(side), case.config)
    eq(side.files, main.files)
  end
end

T["launch()"]["read-only: v1's deny is the last rule, after the user's catch-all"] = function()
  local user = '{"permission":{"edit":"allow","*":"allow","read":"allow","bash":"ask","webfetch":"allow"}}'
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local text = raw(opencode():launch(spec({ version = "1.19.6", read_only = true, mcp = MCP })))
  -- The permission object ends with the deny, and has no other `edit`.
  eq(text:find('"edit":"deny"}', 1, true) ~= nil, true)
  local _, edits = text:gsub('"edit":', "")
  eq(edits, 1)
  local permission = text:match('"permission":(%b{})')
  eq(vim.endswith(assert(permission, "no permission"), ',"edit":"deny"}'), true)
  eq(vim.json.decode(text).permission["*"], "allow")
end

T["launch()"]["read-only: refuses a user config duet cannot merge"] = MiniTest.new_set({
  parametrize = {
    { "1.19.6", '{"permission":["x"]}', "`permission` is not an object or a string" },
    { "1.19.6", '{"permission":3}', "`permission` is not an object or a string" },
    { "opencode v2.6.3", '{"permissions":{"a":1}}', "`permissions` is not a list" },
    { "opencode v2.6.3", '{"policies":"x"}', "`policies` is not a list" },
  },
})

T["launch()"]["read-only: refuses a user config duet cannot merge"]["works"] = function(version, user, what)
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local ok, err = pcall(opencode().launch, opencode(), spec({ version = version, read_only = true }))
  eq({ ok, err }, { false, "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: " .. what })
  -- The main session takes it as it is.
  eq(opencode():launch(spec({ version = version })).env.OPENCODE_CONFIG_CONTENT, user)
end

T["launch()"]["gets a fork and read-only from duet.launch, its capabilities"] = function()
  local cli = h.tmp_dir() .. "/opencode"
  vim.fn.writefile({ "#!/bin/sh", 'echo "1.19.6"' }, cli)
  vim.uv.fs_chmod(cli, tonumber("755", 8))
  require("duet.config").setup({ agents = { opencode = { cmd = { cli } } } })
  local launch = require("duet.launch")
  local options = assert(launch.options(opencode(), "s1", h.tmp_dir()))
  options.fork, options.read_only = "ses_m", true
  local s = launch.spec(opencode(), options)
  eq({ s.fork, s.read_only }, { "ses_m", true })
  local plan = opencode():launch(s)
  eq(vim.list_slice(plan.argv, #plan.argv - 2), { "--session", "ses_m", "--fork" })
  eq(assert(content(plan)).permission, { edit = "deny" })
end

T["launch()"]["skills"] = MiniTest.new_set()

local SKILL = { name = "explain", description = "Explain a change", content = "Walk through it." }
local SKILLS_DIR = RUN .. "/skills"
local SKILL_FILE = SKILLS_DIR .. "/explain/SKILL.md"

local skills_cases = {
  { name = "v1: in skills.paths", version = "1.19.6", skills = { paths = { SKILLS_DIR } } },
  { name = "v1 1.1.43, the first with skills", version = "1.1.43", skills = { paths = { SKILLS_DIR } } },
  { name = "v2: a list", version = "opencode v2.5.1", skills = { SKILLS_DIR } },
  { name = "v2 with colour", version = "\27[1mopencode\27[0m v2.5.1", skills = { SKILLS_DIR } },
  {
    name = "a later major: none",
    version = "opencode v3.0.0",
    skills_off = "cannot tell opencode v1 from v2 by its version 'opencode v3.0.0'",
  },
  {
    name = "a notice holding a version before v1's",
    version = "Update available: 2.0.0\n1.19.6\n",
    skills = { paths = { SKILLS_DIR } },
  },
  { name = "no version: none", version = nil, skills_off = "no version from opencode" },
  {
    name = "a version duet cannot read: none",
    version = "garbage",
    skills_off = "cannot tell opencode v1 from v2 by its version 'garbage'",
  },
  {
    name = "v1 older than 1.1.43: none",
    version = "1.1.42",
    skills_off = "opencode v1 1.1.42 is older than 1.1.43, the first to read skills",
  },
  {
    name = "a major 0: none, not a v1 too old",
    version = "0.9.0",
    skills_off = "cannot tell opencode v1 from v2 by its version '0.9.0'",
  },
  {
    name = "a dev build's 0.0.0: none",
    version = "0.0.0-dev-202612151200",
    skills_off = "cannot tell opencode v1 from v2 by its version '0.0.0-dev-202612151200'",
  },
}

for _, case in ipairs(skills_cases) do
  T["launch()"]["skills"][case.name] = function()
    local plan = opencode():launch(spec({ skills = { SKILL }, version = case.version }))
    local config = content(plan)
    if case.skills then
      eq(assert(config).skills, case.skills)
      eq(#plan.files, 1)
      eq(plan.files[1].path, SKILL_FILE)
      eq(plan.files[1].content, require("duet.agents").skill_md(SKILL))
      eq(vim.startswith(plan.files[1].content, '---\nname: "explain"\n'), true)
      eq(plan.skills_off, nil)
    else
      eq(config, nil)
      eq(plan.files, {})
      eq(plan.skills_off, case.skills_off)
    end
  end
end

T["launch()"]["skills"]["none offered: no skills key"] = function()
  local plan = opencode():launch(spec({ mcp = MCP, version = "1.19.6" }))
  eq(assert(content(plan)).skills, nil)
  eq(plan.skills_off, nil)
  eq(plan.files, {})
end

T["launch()"]["skills"]["refuses a skill that is not UTF-8"] = function()
  local bad = vim.tbl_extend("force", SKILL, { description = "caf\233" })
  local ok, err = pcall(opencode().launch, opencode(), spec({ skills = { bad }, version = "1.19.6" }))
  eq({ ok, err }, {
    false,
    "opencode: cannot write skills/explain/SKILL.md: the skill's description is not valid UTF-8",
  })
end

T["launch()"]["skills"]["the user's skills"] = MiniTest.new_set()

local V1, V2 = "1.19.6", "opencode v2.5.1"
local user_skills_cases = {
  { name = "a list, under v2: duet's last", user = { "/mine" }, version = V2, want = { "/mine", SKILLS_DIR } },
  {
    name = "a list, under v1: paths, URLs to urls",
    user = { "/mine", "https://x/skills", "http://y" },
    version = V1,
    want = { paths = { "/mine", SKILLS_DIR }, urls = { "https://x/skills", "http://y" } },
  },
  { name = "an empty list, under v1", user = {}, version = V1, want = { paths = { SKILLS_DIR } } },
  {
    name = "an object, under v1: duet's last in paths, other keys kept",
    user = { paths = { "/mine" }, urls = { "https://x" }, x = 1 },
    version = V1,
    want = { paths = { "/mine", SKILLS_DIR }, urls = { "https://x" }, x = 1 },
  },
  {
    name = "an object of urls only, under v1",
    user = { urls = { "https://x" } },
    version = V1,
    want = { paths = { SKILLS_DIR }, urls = { "https://x" } },
  },
  {
    name = "an object, under v2: paths, then urls, then duet's",
    user = { paths = { "/mine" }, urls = { "https://x" }, x = 1 },
    version = V2,
    want = { "/mine", "https://x", SKILLS_DIR },
  },
  {
    name = "a list, under v1: URLs told apart whatever their case",
    user = { "/mine", "HTTPS://x/skills", "Http://y" },
    version = V1,
    want = { paths = { "/mine", SKILLS_DIR }, urls = { "HTTPS://x/skills", "Http://y" } },
  },
  {
    name = "an object of null urls, under v1: no urls key",
    user = { urls = vim.NIL },
    version = V1,
    want = { paths = { SKILLS_DIR } },
  },
  {
    name = "an object of empty urls, under v1: no urls key",
    user = { urls = {} },
    version = V1,
    want = { paths = { SKILLS_DIR } },
  },
  {
    name = "an object of null paths, under v1",
    user = { paths = vim.NIL, urls = { "https://x" } },
    version = V1,
    want = { paths = { SKILLS_DIR }, urls = { "https://x" } },
  },
  { name = "null, under v2", user = vim.NIL, version = V2, want = { SKILLS_DIR } },
  { name = "null, under v1", user = vim.NIL, version = V1, want = { paths = { SKILLS_DIR } } },
  {
    name = "a list, kept as it is when opencode takes none",
    user = { "/mine" },
    version = "1.1.0",
    want = { "/mine" },
  },
  {
    name = "an object, kept as it is with no version",
    user = { paths = { "/mine" } },
    version = nil,
    want = { paths = { "/mine" } },
  },
}

for _, case in ipairs(user_skills_cases) do
  T["launch()"]["skills"]["the user's skills"][case.name] = function()
    local user = vim.json.encode({ skills = case.user })
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
    local plan = opencode():launch(spec({ skills = { SKILL }, version = case.version, mcp = MCP }))
    eq(assert(content(plan)).skills, case.want)
  end
end

T["launch()"]["skills"]["refuses user skills duet cannot merge"] = MiniTest.new_set({
  parametrize = {
    { "a string", '{"skills":"x"}', "`skills` is not an object or a list" },
    { "a number", '{"skills":1}', "`skills` is not an object or a list" },
    { "paths not a list", '{"skills":{"paths":"x"}}', "`skills.paths` is not a list" },
    { "urls not a list", '{"skills":{"urls":{"a":1}}}', "`skills.urls` is not a list" },
    { "a list entry not a string", '{"skills":[1]}', "`skills` has an entry that is not a string" },
    { "a paths entry not a string", '{"skills":{"paths":[{}]}}', "`skills.paths` has an entry that is not a string" },
  },
})

T["launch()"]["skills"]["refuses user skills duet cannot merge"]["works"] = function(_, user, what)
  local want = "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: " .. what
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  for _, version in ipairs({ V1, V2 }) do
    local ok, err = pcall(opencode().launch, opencode(), spec({ skills = { SKILL }, version = version }))
    eq({ ok, err }, { false, want })
  end
  eq(require("duet.agents.opencode").check_user_config(user), want)
end

T["check_user_config()"] = MiniTest.new_set()

local check_cases = {
  { name = "a bad skills, skills on: an error", user = '{"skills":"x"}', skills = true, bad = "skills" },
  { name = "a bad skills, skills off: passed as it is", user = '{"skills":"x"}', skills = false, bad = nil },
  { name = "a bad mcp, skills off: still an error", user = '{"mcp":[]}', skills = false, bad = "mcp" },
  { name = "a good config, skills on", user = '{"skills":["/mine"]}', skills = true, bad = nil },
  { name = "nothing", user = " ", skills = true, bad = nil },
}

for _, case in ipairs(check_cases) do
  T["check_user_config()"][case.name] = function()
    require("duet.config").setup({ skills = case.skills })
    local want = case.bad
      and ("opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `%s` is not an object%s"):format(
        case.bad,
        case.bad == "skills" and " or a list" or ""
      )
    eq(require("duet.agents.opencode").check_user_config(case.user), want or nil)
  end
end

T["check_user_config()"]["a plugin that is not a list: an error, the status plugin probed"] = function()
  eq(
    require("duet.agents.opencode").check_user_config('{"plugin":"x"}'),
    "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugin` is not a list"
  )
end

-- v2's plugin is probed whether the skills option is on or not.
T["check_user_config()"]["a plugins that is not a list: an error, v2's status plugin probed"] = MiniTest.new_set({
  parametrize = { { true }, { false } },
})

T["check_user_config()"]["a plugins that is not a list: an error, v2's status plugin probed"]["works"] = function(
  skills
)
  require("duet.config").setup({ skills = skills })
  eq(
    require("duet.agents.opencode").check_user_config('{"plugins":"x"}'),
    "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugins` is not a list"
  )
end

-- With the product that runs known (as health knows it), only its merge is checked: v1 reads no
-- `plugins`, v2 takes the `plugin` it reads as it is.
T["check_user_config()"]["checks only the product that runs, when known"] = MiniTest.new_set({
  parametrize = {
    { '{"plugins":"x"}', 1, nil },
    { '{"plugins":"x"}', 2, "`plugins`" },
    { '{"plugin":"x"}', 2, nil },
    { '{"plugin":"x"}', 1, "`plugin`" },
  },
})

T["check_user_config()"]["checks only the product that runs, when known"]["works"] = function(user, major, key)
  local want = key and ("opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: %s is not a list"):format(key)
  eq(require("duet.agents.opencode").check_user_config(user, major), want or nil)
end

T["product()"] = MiniTest.new_set({
  parametrize = {
    { "v1", "1.19.6\n", { major = 1, version = "1.19.6", label = "opencode v1 (opencode-ai)" } },
    { "v2", "opencode v2.5.1\n", { major = 2, version = "2.5.1", label = "opencode v2 (@opencode/cli)" } },
    {
      "v2 with colour",
      "\27[1mopencode\27[0m v2.5.1\27[0m\n",
      { major = 2, version = "2.5.1", label = "opencode v2 (@opencode/cli)" },
    },
    { "a later major: neither", "opencode v3.1.0", nil },
    { "major 3: neither", "3.0.0", nil },
    { "major 0: neither", "0.9.0", nil },
    { "a dev build's 0.0.0: neither", "0.0.0-dev-202612151200", nil },
    {
      "a notice holding a version before the version",
      "Update available: 2.0.0\n1.19.6",
      { major = 1, version = "1.19.6", label = "opencode v1 (opencode-ai)" },
    },
    {
      "a notice before the version",
      "A new version is available\n1.19.6\n",
      { major = 1, version = "1.19.6", label = "opencode v1 (opencode-ai)" },
    },
    { "not a version", "garbage", nil },
    { "nothing", "", nil },
  },
})

T["product()"]["works"] = function(_, output, want)
  eq(require("duet.agents.opencode").product(output), want)
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "src/a.lua (lines 10-20)" },
    { "path with a space", { path = "docs/my notes.md", range = { 3, 5 } }, "docs/my notes.md (lines 3-5)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(opencode():format_ref(args.path, args.range), want)
end

T["format_ref()"]["is what a {file} placeholder gives"] = function()
  local ctx = { agent = opencode(), cwd = "/work" }
  eq(require("duet.context").ref(ctx, "/work/src/a.lua", { 2, 4 }), "src/a.lua (lines 2-4)")
end

T["parse_version()"] = MiniTest.new_set({
  parametrize = {
    { "v1", "1.19.6\n", "1.19.6" },
    { "v2", "opencode v2.5.1\n", "v2.5.1" },
    { "v2 with colour", "\27[1mopencode\27[0m v2.5.1\27[0m\n", "v2.5.1" },
    { "blank lines first", "\n  \n1.2.3\n", "1.2.3" },
    { "a notice before v1's version", "Update available: run opencode upgrade\n1.19.6\n", "1.19.6" },
    { "a notice before v2's version", "notice: new release\n\27[1mopencode\27[0m v2.5.1\n", "v2.5.1" },
    { "a notice holding a version first", "Update available: 2.0.0\n1.19.6", "1.19.6" },
    { "a prerelease", "0.0.0-dev-202612151200\n", "0.0.0-dev-202612151200" },
    { "a build suffix", "opencode v2.5.1+abc.1\n", "v2.5.1+abc.1" },
    { "a later major", "3.0.0\n", "3.0.0" },
    { "CRLF", "1.19.6\r\n", "1.19.6" },
    { "only two parts: none", "1.19\n", nil },
    { "text after the version: none", "1.19.6 (beta)\n", nil },
    { "no version: none", "\n garbage \nmore\n", nil },
    { "an error with a number: none", "error 404", nil },
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.opencode").parse_version(output), want)
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`; give its reports as "<kind>: <message>", and their advice by index. It runs in a temp dir
---`<dir>`, kept away from the user's opencode config: XDG_CONFIG_HOME is `<dir>/xdg` and HOME
---`<dir>/home` (unless `env` sets them), OPENCODE_CONFIG is unset in the editor, and the cwd is
---`<dir>/repo/sub`, in a git repo `<dir>/repo` (the session's root). `{dir}` in a value of `env` is
---`<dir>`.
---@param lines string[]
---@param env? table<string, string>
---@param editor? string the editor's OPENCODE_CONFIG_CONTENT while it runs
---@param opts? table more of duet's config
---@param files? table<string, string> files to write first, by their path relative to `<dir>`
---@return string[] reports
---@return table<integer, any> advice
---@return string dir `<dir>`, deleted by then
local function health_reports(lines, env, editor, opts, files)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/repo/.git", "p")
  -- As the cwd reads it (macOS's /var is /private/var).
  dir = assert(vim.uv.fs_realpath(dir))
  vim.fn.mkdir(dir .. "/repo/sub", "p")
  for rel, text in pairs(files or {}) do
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile(vim.split(text, "\n", { plain = true }), path)
  end
  local script = dir .. "/opencode"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  local agent_env = { XDG_CONFIG_HOME = dir .. "/xdg", HOME = dir .. "/home" }
  for name, value in pairs(env or {}) do
    agent_env[name] = (value:gsub("{dir}", dir))
  end
  require("duet.config").setup(
    vim.tbl_deep_extend("force", { agents = { opencode = { cmd = { script }, env = agent_env } } }, opts or {})
  )
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local before, before_config, cwd = vim.env.OPENCODE_CONFIG_CONTENT, vim.env.OPENCODE_CONFIG, vim.fn.getcwd()
  vim.env.OPENCODE_CONFIG_CONTENT = editor
  vim.env.OPENCODE_CONFIG = nil
  vim.fn.chdir(dir .. "/repo/sub")
  local ok, err = pcall(opencode().health, opencode())
  vim.fn.chdir(cwd)
  vim.env.OPENCODE_CONFIG_CONTENT = before
  vim.env.OPENCODE_CONFIG = before_config
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice, dir
end

T["health()"]["reports the version of v1, with the adapter's env"] = function()
  eq(
    health_reports({ 'echo "$FAKE_VERSION"' }, { FAKE_VERSION = "1.19.6" }),
    { "ok: opencode v1 (opencode-ai) 1.19.6" }
  )
end

T["health()"]["reports the version of v2, without its escapes"] = function()
  eq(health_reports({ [[printf '\033[1mopencode\033[0m v2.5.1\n']] }), { "ok: opencode v2 (@opencode/cli) 2.5.1" })
end

T["health()"]["warns that a v1 older than 1.1.43 gets no skills"] = function()
  local reports, advice = health_reports({ "echo 1.1.42" })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.1.42",
    "warn: skills need opencode v1 1.1.43 or later: duet gives this one none",
  })
  eq(advice[2], { "Update opencode" })
end

T["health()"]["warns that a v1 older than 1.1.1 reports no status"] = function()
  local reports, advice = health_reports({ "echo 1.0.100" }, nil, nil, { skills = false })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.0.100",
    "warn: the agent status needs opencode v1 1.1.1 or later: duet reports none for this one",
  })
  eq(advice[2], { "Update opencode" })
end

T["health()"]["warns when it cannot tell v1 from v2"] = MiniTest.new_set({
  parametrize = {
    { "a later major", "echo 3.0.0", "3.0.0" },
    { "a dev build's 0.0.0", "echo 0.0.0-dev-202612151200", "0.0.0-dev-202612151200" },
  },
})

-- What health says when it cannot tell v1 from v2, with the `skills` option on and off.
local UNKNOWN = {
  [true] = "warn: cannot tell opencode v1 from v2 by its version: duet starts it without --standalone, so opencode 2.x attaches to its background service and gets none of duet's config (MCP server, prompt, skills, status); 1.x gets no skills and no agent status",
  [false] = "warn: cannot tell opencode v1 from v2 by its version: duet starts it without --standalone, so opencode 2.x attaches to its background service and gets none of duet's config (MCP server, prompt, skills, status); 1.x gets no agent status",
}
local UNKNOWN_ADVICE = {
  "If it is opencode 2.x, add --standalone to agents.opencode.args",
  "Or make your cmd print opencode's own `--version` answer",
}

T["health()"]["warns when it cannot tell v1 from v2"]["works"] = function(_, line, version)
  for _, skills in ipairs({ true, false }) do
    local reports, advice = health_reports({ line }, nil, nil, { skills = skills })
    eq(reports, { "ok: opencode version: " .. version, UNKNOWN[skills] })
    eq(advice[2], UNKNOWN_ADVICE)
  end
end

T["health()"]["warns that a version it cannot read leaves opencode 2.x without duet's config"] = MiniTest.new_set({
  parametrize = {
    { "no version", { "echo garbage" }, "^warn: .*/opencode %-%-version printed no version$" },
    { "a failed check", { "echo boom >&2; exit 3" }, "^warn: .*/opencode %-%-version exited with 3: boom$" },
  },
})

T["health()"]["warns that a version it cannot read leaves opencode 2.x without duet's config"]["works"] = function(
  _,
  lines,
  first
)
  for _, skills in ipairs({ true, false }) do
    local reports, advice = health_reports(lines, nil, nil, { skills = skills })
    eq(#reports, 2)
    eq(reports[1]:find(first) ~= nil, true)
    eq(reports[2], UNKNOWN[skills])
    eq(advice[2], UNKNOWN_ADVICE)
  end
end

T["health()"]["warns that a version check that throws leaves opencode 2.x without duet's config"] = function()
  local reports, advice = health_reports({ "echo 1.19.6" }, nil, nil, {
    agents = { opencode = { cmd = { vim.fn.tempname() .. "/no-such-opencode" } } },
  })
  eq(#reports, 2)
  eq(reports[1]:find("^warn: .*/no%-such%-opencode %-%-version failed: ") ~= nil, true)
  eq(reports[2], UNKNOWN[true])
  eq(advice[2], UNKNOWN_ADVICE)
end

T["health()"]["gives no --standalone advice when args give it"] = function()
  local args = { agents = { opencode = { args = { "--standalone" } } } }
  local reports, advice = health_reports({ "echo 3.0.0" }, nil, nil, args)
  eq(reports, {
    "ok: opencode version: 3.0.0",
    "warn: cannot tell opencode v1 from v2 by its version: duet gives it no skills and no agent status",
  })
  eq(advice[2], nil)
  reports = health_reports({ "echo garbage" }, nil, nil, vim.tbl_extend("force", args, { skills = false }))
  eq(reports[2], "warn: cannot tell opencode v1 from v2 by its version: duet gives it no agent status")
end

T["health()"]["warns that --server leaves opencode 2.x without duet's config when it cannot tell"] = MiniTest.new_set({
  parametrize = { { "--server" }, { "--server=http://127.0.0.1:4096" } },
})

T["health()"]["warns that --server leaves opencode 2.x without duet's config when it cannot tell"]["works"] = function(
  flag
)
  local reports, advice = health_reports({ "echo 3.0.0" }, nil, nil, { agents = { opencode = { args = { flag } } } })
  eq(reports, {
    "ok: opencode version: 3.0.0",
    "warn: cannot tell opencode v1 from v2 by its version: duet gives it no skills and no agent status, and opencode 2.x with --server gets none of duet's config (MCP server, prompt, skills, status)",
  })
  eq(advice[2], { "Drop --server from agents.opencode: duet runs opencode 2.x with --standalone" })
end

T["health()"]["warns of no skills only while the skills option is on"] = function()
  eq(#health_reports({ "echo 1.1.42" }), 2)
  eq(health_reports({ "echo 1.1.42" }, nil, nil, { skills = false }), { "ok: opencode v1 (opencode-ai) 1.1.42" })
end

T["health()"]["says a user config duet cannot merge is an error"] = function()
  local reports, advice = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = "[1]" })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT is not a JSON object",
  })
  eq(type(advice[2]), "table")
end

T["health()"]["says a user config whose mcp duet cannot merge is an error"] = function()
  local reports = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = '{"mcp":[]}' })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `mcp` is not an object",
  })
end

-- What only a read-only side session merges: health reports it too, for the product that runs.
T["health()"]["says a user config a side session cannot merge is an error"] = MiniTest.new_set({
  parametrize = {
    {
      "echo 1.19.6",
      '{"permission":["x"]}',
      "ok: opencode v1 (opencode-ai) 1.19.6",
      "`permission` is not an object or a string",
    },
    {
      "echo opencode v2.5.1",
      '{"permissions":{"a":1}}',
      "ok: opencode v2 (@opencode/cli) 2.5.1",
      "`permissions` is not a list",
    },
    { "echo opencode v2.5.1", '{"policies":"x"}', "ok: opencode v2 (@opencode/cli) 2.5.1", "`policies` is not a list" },
  },
})

T["health()"]["says a user config a side session cannot merge is an error"]["works"] = function(cmd, user, ok, what)
  local reports, advice = health_reports({ cmd }, { OPENCODE_CONFIG_CONTENT = user })
  eq(reports, { ok, "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: " .. what })
  local key = what:match("^`(%w+)`")
  local want = key == "permission"
      and "Give `permission` as an object of rules, or as a string for every tool: a review's side conversation adds duet's edit deny to it"
    or ("Give `%s` as a list: a review's side conversation adds duet's edit deny to it"):format(key)
  eq(advice[2], { want })
end

T["check_user_config()"]["probes a read-only side session too"] = MiniTest.new_set({
  parametrize = {
    { '{"permission":3}', 1, "`permission` is not an object or a string" },
    { '{"permission":"allow"}', 1, nil },
    { '{"policies":"x"}', 2, "`policies` is not a list" },
    { '{"policies":"x"}', 1, nil },
  },
})

T["check_user_config()"]["probes a read-only side session too"]["works"] = function(user, major, what)
  local want = what and ("opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: " .. what) or nil
  eq(require("duet.agents.opencode").check_user_config(user, major), want)
end

T["health()"]["gives the shape of skills for a user skills duet cannot merge"] = function()
  local reports, advice = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = '{"skills":"x"}' })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `skills` is not an object or a list",
  })
  eq(advice[2], {
    "Give `skills` as an object of `paths` and `urls`, each a list of strings, or as a list of strings",
  })
end

T["health()"]["gives the shape of plugin for a user plugin duet cannot merge"] = function()
  local reports, advice = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = '{"plugin":"x"}' })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugin` is not a list",
  })
  eq(advice[2], { "Give `plugin` as a list of strings" })
end

T["health()"]["gives the shape of plugins for a user plugins duet cannot merge"] = function()
  local reports, advice = health_reports({ 'echo "opencode v2.5.1"' }, { OPENCODE_CONFIG_CONTENT = '{"plugins":"x"}' })
  eq(reports, {
    "ok: opencode v2 (@opencode/cli) 2.5.1",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugins` is not a list",
  })
  eq(advice[2], { "Give `plugins` as a list" })
end

-- Only the product that runs is checked: v1 reads no `plugins`, so a bad one is no error there.
T["health()"]["says nothing of a bad plugins for opencode v1, which reads none"] = function()
  local reports = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = '{"plugins":"x"}' })
  eq(reports, { "ok: opencode v1 (opencode-ai) 1.19.6" })
end

-- v2 with the user's --server attaches to that server, which has none of duet's config.
local server_cases = {
  { name = "v2 with --server: a warning", version = "opencode v2.5.1", args = { "--server", "http://x" }, warn = true },
  { name = "v2 with --server=: a warning", version = "opencode v2.5.1", args = { "--server=http://x" }, warn = true },
  { name = "v2 with --standalone: none", version = "opencode v2.5.1", args = { "--standalone" }, warn = false },
  { name = "v2 alone: none", version = "opencode v2.5.1", args = {}, warn = false },
  { name = "v1 with --server: none", version = "1.19.6", args = { "--server", "http://x" }, warn = false },
}

for _, case in ipairs(server_cases) do
  T["health()"][case.name] = function()
    local reports, advice = health_reports(
      { 'echo "' .. case.version .. '"' },
      nil,
      nil,
      { skills = false, agents = { opencode = { args = case.args } } }
    )
    local want = { reports[1] }
    if case.warn then
      want[2] = "warn: opencode 2.x with --server gets none of duet's config (MCP server, prompt, skills, status)"
    end
    eq(reports, want)
    if case.warn then
      eq(advice[2], { "Drop --server from agents.opencode: duet runs opencode 2.x with --standalone" })
    end
  end
end

T["health()"]["says nothing of a user config duet can merge"] = function()
  eq(health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = '{"model":"x"}' }, '{"a":1}'), {
    "ok: opencode v1 (opencode-ai) 1.19.6",
  })
end

T["health()"]["warns that duet replaces a config only in the editor's environment"] = function()
  local reports, advice = health_reports({ "echo 1.19.6" }, nil, '{"model":"x"}')
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "warn: OPENCODE_CONFIG_CONTENT is set in Neovim's environment: duet's own config replaces it in the sessions it starts",
  })
  eq(advice[2], { "Set it in agents.opencode.env.OPENCODE_CONFIG_CONTENT instead: duet merges that with its own" })
end

-- opencode v1 replaces the skills.paths of the user's config files with duet's: health warns per
-- file that sets one (relative to the helper's temp dir; the cwd is repo/sub, and duet starts
-- opencode in the session's root, the repo `repo`).
local SKILL_PATHS = '{"skills": {"paths": ["~/my-skills"]}}'
local SKILL_PATHS_ADVICE = {
  "List them in agents.opencode.env.OPENCODE_CONFIG_CONTENT's skills.paths: duet adds its own to them",
}

---The warning health gives for `path`.
---@param path string
---@return string
local function skill_paths_warning(path)
  return ("warn: %s sets skills.paths: opencode 1.x replaces them with duet's, so those skills don't load in duet sessions"):format(
    path
  )
end

local skill_paths_files = {
  { name = "the global config.json", file = "xdg/opencode/config.json" },
  { name = "the global opencode.json", file = "xdg/opencode/opencode.json" },
  { name = "the global opencode.jsonc", file = "xdg/opencode/opencode.jsonc" },
  { name = "the root's opencode.json", file = "repo/opencode.json" },
  { name = "the root's opencode.jsonc", file = "repo/opencode.jsonc" },
  { name = "the root's .opencode/opencode.json", file = "repo/.opencode/opencode.json" },
  { name = "the root's .opencode/opencode.jsonc", file = "repo/.opencode/opencode.jsonc" },
  { name = "the home's .opencode/opencode.json", file = "home/.opencode/opencode.json" },
}

for _, case in ipairs(skill_paths_files) do
  T["health()"]["warns of skills.paths in " .. case.name] = function()
    local reports, advice, dir = health_reports({ "echo 1.19.6" }, nil, nil, nil, { [case.file] = SKILL_PATHS })
    eq(reports, { "ok: opencode v1 (opencode-ai) 1.19.6", skill_paths_warning(dir .. "/" .. case.file) })
    eq(advice[2], SKILL_PATHS_ADVICE)
  end
end

-- v1 lowers v2's list of `skills` to `{ paths, urls }`: an entry that is not a URL is a path.
T["health()"]["warns of a skills list with a path"] = function()
  local reports, advice, dir = health_reports({ "echo 1.19.6" }, nil, nil, nil, {
    ["repo/opencode.json"] = '{"skills": ["https://x", "~/my-skills"]}',
  })
  eq(reports, { "ok: opencode v1 (opencode-ai) 1.19.6", skill_paths_warning(dir .. "/repo/opencode.json") })
  eq(advice[2], SKILL_PATHS_ADVICE)
end

T["health()"]["warns of skills.paths in the file OPENCODE_CONFIG names"] = function()
  local reports, advice, dir = health_reports(
    { "echo 1.19.6" },
    { OPENCODE_CONFIG = "{dir}/custom.json" },
    nil,
    nil,
    { ["custom.json"] = SKILL_PATHS }
  )
  eq(reports, { "ok: opencode v1 (opencode-ai) 1.19.6", skill_paths_warning(dir .. "/custom.json") })
  eq(advice[2], SKILL_PATHS_ADVICE)
end

T["health()"]["warns of skills.paths in each file, in opencode's order"] = function()
  local reports, _, dir = health_reports({ "echo 1.19.6" }, nil, nil, nil, {
    ["home/.opencode/opencode.jsonc"] = SKILL_PATHS,
    ["repo/.opencode/opencode.json"] = SKILL_PATHS,
    ["repo/opencode.json"] = SKILL_PATHS,
    ["xdg/opencode/opencode.json"] = SKILL_PATHS,
  })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    skill_paths_warning(dir .. "/xdg/opencode/opencode.json"),
    skill_paths_warning(dir .. "/repo/opencode.json"),
    skill_paths_warning(dir .. "/repo/.opencode/opencode.json"),
    skill_paths_warning(dir .. "/home/.opencode/opencode.jsonc"),
  })
end

-- duet starts opencode in the git root, from which opencode reads no directory below it.
T["health()"]["reads no project file below the session's root"] = function()
  eq(
    health_reports({ "echo 1.19.6" }, nil, nil, nil, {
      ["repo/sub/opencode.json"] = SKILL_PATHS,
      ["repo/sub/.opencode/opencode.json"] = SKILL_PATHS,
    }),
    { "ok: opencode v1 (opencode-ai) 1.19.6" }
  )
end

T["health()"]["reads no project file with OPENCODE_DISABLE_PROJECT_CONFIG"] = function()
  local files = { ["repo/opencode.json"] = SKILL_PATHS, ["repo/.opencode/opencode.json"] = SKILL_PATHS }
  for _, value in ipairs({ "1", "TRUE" }) do
    eq(
      health_reports({ "echo 1.19.6" }, { OPENCODE_DISABLE_PROJECT_CONFIG = value }, nil, nil, files),
      { "ok: opencode v1 (opencode-ai) 1.19.6" }
    )
  end
  eq(#health_reports({ "echo 1.19.6" }, { OPENCODE_DISABLE_PROJECT_CONFIG = "0" }, nil, nil, files), 3)
end

T["health()"]["reads no project file above the git root"] = function()
  eq(health_reports({ "echo 1.19.6" }, nil, nil, nil, { ["opencode.json"] = SKILL_PATHS }), {
    "ok: opencode v1 (opencode-ai) 1.19.6",
  })
end

T["health()"]["reads a config file with comments and trailing commas"] = function()
  local text = table.concat({
    "// duet's skills hide these",
    "{",
    '  "$schema": "https://opencode.ai/config.json", // a URL',
    '  /* skills */ "skills": {',
    '    "paths": ["~/a", "~/b",],',
    "  },",
    "}",
  }, "\n")
  local reports, _, dir = health_reports({ "echo 1.19.6" }, nil, nil, nil, { ["repo/opencode.jsonc"] = text })
  eq(reports, { "ok: opencode v1 (opencode-ai) 1.19.6", skill_paths_warning(dir .. "/repo/opencode.jsonc") })
end

T["health()"]["says once that a config file does not parse, and goes on"] = function()
  local reports, _, dir = health_reports({ "echo 1.19.6" }, { OPENCODE_CONFIG_CONTENT = "[1]" }, nil, nil, {
    ["xdg/opencode/opencode.json"] = '{"skills": ',
    ["repo/opencode.json"] = SKILL_PATHS,
  })
  eq(#reports, 4)
  eq(vim.startswith(reports[2], "info: cannot read the opencode config " .. dir .. "/xdg/opencode/opencode.json"), true)
  eq(reports[3], skill_paths_warning(dir .. "/repo/opencode.json"))
  eq(reports[4], "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT is not a JSON object")
end

T["health()"]["says once that a config file cannot be read"] = function()
  local reports, _, dir = health_reports({ "echo 1.19.6" }, nil, nil, nil, { ["repo/opencode.json/x"] = "" })
  eq(reports, {
    "ok: opencode v1 (opencode-ai) 1.19.6",
    "info: cannot read the opencode config "
      .. dir
      .. "/repo/opencode.json, so not whether it sets skills.paths: is a directory",
  })
end

local no_skill_paths_cases = {
  { name = "with the skills option off", version = "1.19.6", text = SKILL_PATHS, opts = { skills = false } },
  { name = "for opencode v2, which joins the lists", version = "opencode v2.5.1", text = SKILL_PATHS },
  { name = "for a v1 older than 1.1.43", version = "1.1.42", text = SKILL_PATHS, skip = 1 },
  { name = "for an empty skills.paths", version = "1.19.6", text = '{"skills": {"paths": []}}' },
  { name = "for skills.urls alone", version = "1.19.6", text = '{"skills": {"urls": ["https://x"]}}' },
  { name = "for a config without skills", version = "1.19.6", text = '{"model": "x"}' },
  { name = "for a skills list of URLs alone", version = "1.19.6", text = '{"skills": ["https://x", "HTTP://y"]}' },
}

for _, case in ipairs(no_skill_paths_cases) do
  T["health()"]["gives no skills.paths warning " .. case.name] = function()
    local reports = health_reports(
      { 'echo "' .. case.version .. '"' },
      nil,
      nil,
      case.opts,
      { ["xdg/opencode/opencode.json"] = case.text, ["repo/opencode.json"] = case.text }
    )
    -- The version, and for an old v1 its own warning of no skills.
    for _, report in ipairs(reports) do
      eq(report:find("skills.paths", 1, true), nil)
    end
    eq(#reports, 1 + (case.skip or 0))
  end
end

T["config_files()"] = MiniTest.new_set()

T["config_files()"]["lists the files opencode v1 reads, up to the filesystem's root outside a repo"] = function()
  local dir = assert(vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/"))) --[[@as string]]
  local files = require("duet.agents.opencode").config_files(dir, { HOME = "/h", OPENCODE_CONFIG = "c.json" })
  eq(vim.list_slice(files, 1, 4), {
    "/h/.config/opencode/config.json",
    "/h/.config/opencode/opencode.json",
    "/h/.config/opencode/opencode.jsonc",
    dir .. "/c.json",
  })
  eq(files[5], "/opencode.json")
  eq(vim.list_slice(files, #files - 2), {
    dir .. "/.opencode/opencode.jsonc",
    "/h/.opencode/opencode.json",
    "/h/.opencode/opencode.jsonc",
  })
end

T["capabilities"] = function()
  local agent = opencode()
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
  eq(agent.capabilities.status, { "busy", "done", "needs_you", "idle" })
  eq({ agent.capabilities.fork, agent.capabilities.read_only }, { true, true })
end

-- Every capture: read_screen gives the input it shows (without the box's `┃` margin) and
-- whether a turn runs, or why the box is not live.
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input without the box's margin: the indent, `┃` and the two spaces
---after it. The placeholder (`Ask anything… "…"`, one row) is the empty input "".
---@param input string
---@return string
local function unmargined(input)
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = row:gsub("^ *\226\148\131", ""):gsub("^  ?", "")
  end
  if #rows == 1 and vim.startswith(rows[1], 'Ask anything… "') then
    return ""
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("opencode")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready opencode capture needs a busy line")
    end
    local want = capture.ready
        and {
          ready = true,
          input = unmargined(assert(capture.input, "a ready capture has an input")),
          busy = capture.busy,
        }
      or { ready = false, reason = capture.reason }
    eq(opencode():read_screen(capture.lines), want)
  end
end

-- The box's placeholders, normal and shell mode's, cut to the width or not, read as the empty
-- input; a typed text, or a placeholder's words on two rows, does not.
local placeholder_cases = {
  { name = "the normal one", rows = { 'Ask anything… "Fix broken tests"' }, want = "" },
  { name = "cut to the width", rows = { 'Ask anything… "What is the tech' }, want = "" },
  { name = "shell mode's", rows = { 'Run a command… "ls -la"' }, want = "" },
  { name = "typed text", rows = { "Ask anything" }, want = "Ask anything" },
  { name = "two rows", rows = { 'Ask anything… "x"', "more" }, want = 'Ask anything… "x"\nmore' },
}
for _, case in ipairs(placeholder_cases) do
  T["read_screen()"]["a placeholder: " .. case.name] = function()
    local lines = vim.deepcopy(captures.get("opencode", "real-2.5.1-session-idle").lines)
    -- The box's one input row is row 35; a second one goes below it.
    lines[35] = "  \226\148\131  " .. case.rows[1]
    if case.rows[2] then
      table.insert(lines, 36, "  \226\148\131  " .. case.rows[2])
      table.remove(lines, 1)
    end
    eq(opencode():read_screen(lines).input, case.want)
  end
end

-- With 'ambiwidth' "double", `┃`, `╹` and `▀` take two columns each: the box is still read.
T["read_screen()"]["the sidebar with 'ambiwidth' double"] = function()
  local capture = captures.get("opencode", "real-1.19.6-wide-sidebar")
  local saved = vim.o.ambiwidth
  vim.o.ambiwidth = "double"
  local ok, state = pcall(opencode().read_screen, opencode(), capture.lines)
  vim.o.ambiwidth = saved
  eq(ok, true)
  eq({ state.ready, state.input, state.busy }, { true, "", false })
end

local B = "\226\148\131" -- ┃
local EDGE = "\226\149\185" .. ("\226\150\128"):rep(30) -- ╹ and 30 ▀: 31 cells
local HALVES = ("\226\150\128"):rep(6) -- ▀▀▀▀▀▀

---A box at `indent` holding `rows` (each `┃  <row>`, a blank one `┃`), its edge, and the footer
---`footer` (none when nil).
---@param indent string
---@param rows string[]
---@param footer? string
---@return string[]
local function box(indent, rows, footer)
  local lines = { indent .. B }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = indent .. B .. (row == "" and "" or ("  " .. row))
  end
  vim.list_extend(lines, { indent .. B, indent .. B .. "  Build · Big Pickle OpenCode", indent .. EDGE })
  if footer then
    lines[#lines + 1] = footer
  end
  return lines
end

---`lines` after `above`.
---@param above string[]
---@param lines string[]
---@return string[]
local function after(above, lines)
  return vim.list_extend(vim.deepcopy(above), lines)
end

---A popup row at indent `  ` holding `text`, closed by a `┃` at the box's right end (33
---characters, as long as box()'s edge).
---@param text string
---@return string
local function popup(text)
  return "  " .. B .. text .. (" "):rep(29 - #text) .. B
end

local IDLE = "   ~/project:main          ctrl+p commands"

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "no lines", lines = {}, want = { reason = "no input box on screen" } },
  { name = "only blank lines", lines = { "", "  " }, want = { reason = "no input box on screen" } },
  {
    name = "a box of one input row",
    lines = box("  ", { "hi" }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "the edge without a box above it",
    lines = { "", "  " .. EDGE, IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a box of three rows: no input row",
    lines = { "  " .. B, "  " .. B, "  " .. B .. "  Build", "  " .. EDGE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a corner without a run is no edge",
    lines = { "  " .. B, "  " .. B .. "  hi", "  " .. B, "  " .. B .. "  Build", "  \226\149\185" },
    want = { reason = "no input box on screen" },
  },
  {
    name = "rows at another indent are not the box's",
    lines = { "  " .. B, "  " .. B .. "  hi", "   " .. B, "  " .. B .. "  Build", "  " .. EDGE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a row with no space after the bar is not the box's",
    lines = after({ "  " .. B .. "x" }, box("  ", { "hi" })),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "the popup's rows above the box are not its own",
    lines = after(
      { popup(" /agents      Switch agent"), popup(" /compact     Compact session") },
      box("  ", { "/" }, IDLE)
    ),
    want = { edge = 7, first = 4, last = 4, width = 33 },
  },
  {
    name = "an input row that ends in a bar short of the box's end is the box's",
    lines = box("  ", { "a " .. B }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a cold start: the model row empty",
    lines = { "  " .. B, "  " .. B .. "  Ask anything", "  " .. B, "  " .. B, "  " .. EDGE, IDLE },
    want = { reason = "no model yet: starting up" },
  },
  {
    name = "a cold start: no provider selected",
    lines = {
      "  " .. B,
      "  " .. B .. "  Ask anything",
      "  " .. B,
      "  " .. B .. "  Build · No provider selected Connect a provider",
      "  " .. EDGE,
      IDLE,
    },
    want = { reason = "no provider selected" },
  },
  {
    name = "the sidebar's text right of an empty model row is not a model",
    lines = { "  " .. B, "  " .. B .. "  hi", "  " .. B, "  " .. B .. (" "):rep(40) .. "main", "  " .. EDGE },
    want = { reason = "no model yet: starting up" },
  },
  {
    name = "a transcript prompt above the box, a blank row between",
    lines = after({ "  " .. B, "  " .. B .. "  an earlier prompt", "  " .. B, "" }, box("  ", { "" }, IDLE)),
    want = { edge = 9, first = 6, last = 6, width = 33 },
  },
  {
    name = "a multi-line input with a blank row, in the first column",
    lines = box("", { "one", "", "three" }, IDLE),
    want = { edge = 7, first = 2, last = 4, width = 31 },
  },
  {
    name = "the sidebar's text after the edge",
    lines = box("  ", { "hi" }, IDLE),
    edit = function(lines)
      lines[5] = lines[5] .. "     ~/project:main"
    end,
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a dialog's title row in a session view, the box intact",
    lines = after({ "     a reply                 Sessions                     esc" }, box("  ", { "" }, IDLE)),
    want = { reason = "a dialog is open: Sessions" },
  },
  {
    name = "a dialog's title row over the transcript's text, trailing spaces",
    lines = after({ "     a reply   Select model    esc   " }, box("  ", { "" }, IDLE)),
    want = { reason = "a dialog is open: Select model" },
  },
  {
    name = "a dialog's title row over a transcript prompt's bar row, the box intact",
    lines = after(
      { "  " .. B, "  " .. B .. "  Use the bash tool    Select model        esc", "  " .. B, "" },
      box("  ", { "" }, IDLE)
    ),
    want = { reason = "a dialog is open: Select model" },
  },
  {
    name = "a later input row that ends in two spaces and esc is no title",
    lines = box("  ", { "first line", "then press  esc" }, IDLE),
    want = { edge = 6, first = 2, last = 3, width = 33 },
  },
  {
    name = "a row that ends in esc after one space is no title",
    lines = after({ "     to stop it, press esc" }, box("  ", { "" }, IDLE)),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "a row that is only esc is no title",
    lines = after({ "                    esc" }, box("  ", { "" }, IDLE)),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "input that ends in two spaces and esc is no title",
    lines = box("  ", { "press it  esc" }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a broken edge: a dialog drawn over the box",
    lines = {
      "  " .. B,
      "  " .. B .. "  hi",
      "  " .. B,
      "  " .. B .. "  Buil",
      "  " .. EDGE .. "    Hide tips    " .. HALVES,
    },
    want = { reason = "a dialog is open" },
  },
  {
    name = "a permission request",
    lines = { "  " .. B, "  " .. B .. "  △ Permission required", "  " .. B .. "   Allow once   Reject" },
    want = { reason = "a permission request is open" },
  },
  {
    name = "a question",
    lines = { "  " .. B, "  " .. B .. "  Red or blue?", "  " .. B .. "  ↑↓ select  enter submit  esc dismiss" },
    want = { reason = "a question is open" },
  },
  {
    name = "a question's hint words outside a bar row",
    lines = { "     enter submit  esc dismiss" },
    want = { reason = "no input box on screen" },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    local lines = vim.deepcopy(case.lines)
    if case.edit then
      case.edit(lines)
    end
    eq(require("duet.agents.opencode.screen").parse(lines), case.want)
  end
end

T["input()"] = MiniTest.new_set()

T["input()"]["drops the sidebar's text right of the box"] = function()
  local lines = box("  ", { "hi", "there" }, IDLE)
  lines[2] = lines[2] .. (" "):rep(40) .. "Context"
  lines[3] = lines[3] .. (" "):rep(40) .. "14,481 tokens"
  local screen = require("duet.agents.opencode.screen")
  eq(screen.input(lines, screen.parse(lines)), "hi\nthere")
end

T["input()"]["cuts a row of wide characters at the box's end"] = function()
  local lines = box("  ", { ("日"):rep(14) .. "x" }, IDLE)
  local screen = require("duet.agents.opencode.screen")
  -- 33 cells: the indent, the bar, two spaces and 14 wide characters; `x` is past the end.
  eq(screen.input(lines, screen.parse(lines)), ("日"):rep(14))
end

T["busy()"] = MiniTest.new_set()

local busy_cases = {
  { name = "an idle footer", footer = IDLE, want = false },
  {
    name = "the progress bar and esc interrupt",
    footer = "   ■■■■⬝⬝⬝⬝  esc interrupt     tab agents",
    want = true,
  },
  { name = "after one Esc", footer = "   ⬝⬝⬝⬝⬝⬝⬝⬝  esc again to interrupt", want = true },
  {
    name = "a remapped interrupt key: the progress bar",
    footer = "   ⬝⬝■■■■⬝⬝  ctrl+c interrupt",
    want = true,
  },
  { name = "another key's hint without the bar", footer = "   ctrl+c again to interrupt", want = true },
  { name = "no footer: the edge is the last row", want = nil },
  { name = "a blank row below the edge", footer = "   ", want = nil },
}

for _, case in ipairs(busy_cases) do
  T["busy()"][case.name] = function()
    local lines = box("  ", { "" }, case.footer)
    local screen = require("duet.agents.opencode.screen")
    eq(screen.busy(lines, screen.parse(lines)), case.want)
  end
end

T["read_screen()"]["gives the box's input and busy"] = function()
  local lines = box("  ", { "hi" }, "   ⬝⬝⬝⬝■■■■ esc interrupt")
  eq(opencode():read_screen(lines), { ready = true, input = "hi", busy = true })
end

return T
