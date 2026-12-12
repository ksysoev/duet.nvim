local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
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
  local launch = require("duet.launch")
  local s = launch.spec(opencode(), assert(launch.options(opencode(), "s1", "/work")))
  eq(s.hooks, nil)
  eq(s.skills, nil)
  local plan = opencode():launch(s)
  local config = assert(content(plan))
  eq(config.mcp.duet.command, s.mcp.command)
  eq(config.mcp.duet.timeout, s.tool_timeout_ms)
  eq(config.instructions, { vim.fs.joinpath(s.run_dir, "system-prompt.md") })
  eq(plan.files, { { path = config.instructions[1], content = s.system_prompt } })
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
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.opencode").parse_version(output), want)
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`; give its reports as "<kind>: <message>", and their advice by index.
---@param lines string[]
---@param env? table<string, string>
---@param editor? string the editor's OPENCODE_CONFIG_CONTENT while it runs
---@return string[] reports
---@return table<integer, any> advice
local function health_reports(lines, env, editor)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script = dir .. "/opencode"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup({ agents = { opencode = { cmd = { script }, env = env } } })
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local before = vim.env.OPENCODE_CONFIG_CONTENT
  vim.env.OPENCODE_CONFIG_CONTENT = editor
  local ok, err = pcall(opencode().health, opencode())
  vim.env.OPENCODE_CONFIG_CONTENT = before
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice
end

T["health()"]["reports the version of v1, with the adapter's env"] = function()
  eq(health_reports({ 'echo "$FAKE_VERSION"' }, { FAKE_VERSION = "1.19.6" }), { "ok: opencode version: 1.19.6" })
end

T["health()"]["reports the version of v2, without its escapes"] = function()
  eq(health_reports({ [[printf '\033[1mopencode\033[0m v2.5.1\n']] }), { "ok: opencode version: v2.5.1" })
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/opencode %-%-version exited with 3: boom$") ~= nil, true)
end

T["health()"]["says a user config duet cannot merge is an error"] = function()
  local reports, advice = health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = "[1]" })
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT is not a JSON object",
  })
  eq(type(advice[2]), "table")
end

T["health()"]["says a user config whose mcp duet cannot merge is an error"] = function()
  local reports = health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = '{"mcp":[]}' })
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `mcp` is not an object",
  })
end

T["health()"]["says nothing of a user config duet can merge"] = function()
  eq(health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = '{"model":"x"}' }, '{"a":1}'), {
    "ok: opencode version: 1.0.0",
  })
end

T["health()"]["warns that duet replaces a config only in the editor's environment"] = function()
  local reports, advice = health_reports({ "echo 1.0.0" }, nil, '{"model":"x"}')
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "warn: OPENCODE_CONFIG_CONTENT is set in Neovim's environment: duet's own config replaces it in the sessions it starts",
  })
  eq(advice[2], { "Set it in agents.opencode.env.OPENCODE_CONFIG_CONTENT instead: duet merges that with its own" })
end

return T
