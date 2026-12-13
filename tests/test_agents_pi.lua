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
local EXTENSION = RUN .. "/pi/duet.ts"
local SKILLS = RUN .. "/skills"

local function pi()
  return assert(require("duet.agents").get("pi"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local SKILL = { name = "walkthrough", description = 'Walk "them" through', content = "Do it.\n" }
local SKILL_MD = '---\nname: "walkthrough"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n'

local DESCRIPTION = "duet.nvim: the Neovim this pi runs in: open files, show documents, ask for reviews"

---duet's server config of MCP above, as the extension registers it, with `extra` over it.
local function server(extra)
  return vim.tbl_extend("force", {
    command = "/bin/nvim",
    args = { "-l", "/p/bridge/mcp.lua" },
    env = { NVIM = "/s.sock" },
    exposure = "direct",
    description = DESCRIPTION,
  }, extra or {})
end

---The plan's files by path.
---@param plan duet.LaunchPlan
---@return table<string, string>
local function files(plan)
  local by_path = {}
  for _, file in ipairs(plan.files or {}) do
    by_path[file.path] = file.content
  end
  return by_path
end

---The server config in an extension's source (its `const server = <json>;` line), decoded.
---@param source string
---@return table
local function registered(source)
  local value = source:match("\nconst server = ([^\n]*);\n")
  assert(value, "no `const server = …;` line in the extension")
  return vim.json.decode(value)
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "nothing offered: no flags, no files", spec = {}, argv = { "pi" }, files = {} },
  {
    name = "the system prompt: --append-system-prompt <file in the run dir>",
    spec = { system_prompt = 'Use duet.\nCall "open_file".' },
    argv = { "pi", "--append-system-prompt", PROMPT_FILE },
    files = { [PROMPT_FILE] = 'Use duet.\nCall "open_file".' },
  },
  {
    name = "an mcp server: -e <extension in the run dir>",
    spec = { mcp = MCP },
    argv = { "pi", "-e", EXTENSION },
    server = server(),
  },
  {
    name = "an mcp server with a tool timeout, in seconds, exact",
    spec = { mcp = MCP, tool_timeout_ms = 3600001 },
    argv = { "pi", "-e", EXTENSION },
    server = server({ timeout = 3600.001 }),
  },
  {
    -- Rounded up, 2147484 s is past Node's largest timer (2^31 - 1 ms), which then fires at once.
    name = "the largest tool timeout stays within Node's largest timer",
    spec = { mcp = MCP, tool_timeout_ms = 2147483647 },
    argv = { "pi", "-e", EXTENSION },
    server = server({ timeout = 2147483.647 }),
  },
  { name = "a tool timeout without mcp: nothing", spec = { tool_timeout_ms = 1000 }, argv = { "pi" }, files = {} },
  {
    name = "skills: --skill <dir in the run dir> each",
    spec = { skills = { SKILL, { name = "review-pr", description = "d", content = "c" } } },
    argv = { "pi", "--skill", SKILLS .. "/walkthrough", "--skill", SKILLS .. "/review-pr" },
    files = {
      [SKILLS .. "/walkthrough/SKILL.md"] = SKILL_MD,
      [SKILLS .. "/review-pr/SKILL.md"] = '---\nname: "review-pr"\ndescription: "d"\n---\n\nc\n',
    },
  },
  { name = "no skills: no flag", spec = { skills = {} }, argv = { "pi" }, files = {} },
  {
    name = "everything, with the user's args after cmd and their env",
    opts = { args = { "--model", "sonnet" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, system_prompt = "hi", skills = { SKILL }, tool_timeout_ms = 1000 },
    argv = {
      "pi",
      "--model",
      "sonnet",
      "--append-system-prompt",
      PROMPT_FILE,
      "-e",
      EXTENSION,
      "--skill",
      SKILLS .. "/walkthrough",
    },
    env = { EXTRA = "1" },
    server = server({ timeout = 1 }),
    files = { [PROMPT_FILE] = "hi", [SKILLS .. "/walkthrough/SKILL.md"] = SKILL_MD },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "npx", "-y", "-p", "@earendil-works/pi-coding-agent", "pi" } },
    spec = { system_prompt = "hi" },
    argv = { "npx", "-y", "-p", "@earendil-works/pi-coding-agent", "pi", "--append-system-prompt", PROMPT_FILE },
    files = { [PROMPT_FILE] = "hi" },
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { pi = case.opts } })
    local plan = pi():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(plan.env, case.env or {})
    local by_path = files(plan)
    if case.server then
      local source = assert(by_path[EXTENSION], "no extension")
      eq(registered(source), case.server)
      by_path[EXTENSION] = nil
    else
      eq(by_path[EXTENSION], nil)
    end
    eq(by_path, case.files or {})
  end
end

T["launch()"]["the extension registers the server under its name, and tells a pi without MCP"] = function()
  local source = files(pi():launch(spec({ mcp = MCP })))[EXTENSION]
  eq(source:find('\nconst name = "duet";\n', 1, true) ~= nil, true)
  eq(source:find("\nexport default function (pi) {\n", 1, true) ~= nil, true)
  eq(source:find('if (typeof pi.registerMcpServer !== "function") {', 1, true) ~= nil, true)
  eq(source:find("ctx.ui.notify(", 1, true) ~= nil, true)
  eq(source:find("\n  pi.registerMcpServer(name, server);\n", 1, true) ~= nil, true)
  eq(require("duet.agents.pi").extension_source(spec({ mcp = MCP })), source)
end

T["launch()"]["gives an empty environment as an object"] = function()
  local plan = pi():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  eq(files(plan)[EXTENSION]:find('"env":{}', 1, true) ~= nil, true)
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "pi: cannot write pi/duet.ts: '/caf\239\191\189/bridge/mcp.lua' is not valid UTF-8, which it must be",
    },
    {
      "an env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/tmp/\255.sock" } }) },
      "pi: cannot write pi/duet.ts: '/tmp/\239\191\189.sock' is not valid UTF-8, which it must be",
    },
    {
      "a skill's content",
      { skills = { { name = "tour", description = "d", content = "\255" } } },
      "pi: cannot write skills/tour/SKILL.md: the skill's content is not valid UTF-8",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(pi().launch, pi(), spec(extra))
  eq({ ok, err }, { false, want })
end

T["launch()"]["writes every file in the run dir"] = function()
  local plan = pi():launch(spec({ mcp = MCP, skills = { SKILL }, system_prompt = "hi" }))
  eq(#plan.files, 3)
  for _, file in ipairs(plan.files) do
    eq(vim.startswith(file.path, RUN .. "/"), true)
  end
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  pi():launch({
    cwd = "/w",
    session_id = "s",
    run_dir = run_dir,
    mcp = MCP,
    skills = { SKILL },
    system_prompt = "x",
  })
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    pi():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers a pi session"] = function()
  local launch = require("duet.launch")
  local s = launch.spec(pi(), assert(launch.options(pi(), "s1", "/work")))
  eq(s.hooks, nil)
  local names = vim.tbl_map(function(skill)
    return skill.name
  end, s.skills or {})
  table.sort(names)
  eq(names, { "review-pr", "walkthrough" })
  local plan = pi():launch(s)
  local by_path = files(plan)
  local config = registered(by_path[vim.fs.joinpath(s.run_dir, "pi/duet.ts")])
  eq(vim.list_extend({ config.command }, config.args), s.mcp.command)
  eq(config.env, s.mcp.env)
  eq(config.timeout, s.tool_timeout_ms / 1000)
  eq(config.exposure, "direct")
  eq(by_path[vim.fs.joinpath(s.run_dir, "system-prompt.md")], s.system_prompt)
  eq(by_path[vim.fs.joinpath(s.run_dir, "skills/walkthrough/SKILL.md")] ~= nil, true)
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
  eq(pi():format_ref(args.path, args.range), want)
end

T["format_ref()"]["is what a {file} placeholder gives"] = function()
  local ctx = { agent = pi(), cwd = "/work" }
  eq(require("duet.context").ref(ctx, "/work/src/a.lua", { 2, 4 }), "src/a.lua (lines 2-4)")
end

T["parse_version()"] = MiniTest.new_set({
  parametrize = {
    { "plain", "1.10.0\n", "1.10.0" },
    { "with a prefix", "pi v0.99.2\n", "0.99.2" },
    { "with colour", "\27[1m1.10.0\27[0m\n", "1.10.0" },
    { "no number: the first line", "\n  dev build\n", "dev build" },
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.pi").parse_version(output), want)
end

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`; give its reports as "<kind>: <message>", and their advice by index.
---@param lines string[]
---@param env? table<string, string>
---@return string[] reports
---@return table<integer, any> advice
local function health_reports(lines, env)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script = dir .. "/pi"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup({ agents = { pi = { cmd = { script }, env = env } } })
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local ok, err = pcall(pi().health, pi())
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice
end

T["health()"] = MiniTest.new_set()

local health_cases = {
  {
    name = "reports the version, with the adapter's env",
    lines = { 'echo "$FAKE_VERSION"' },
    env = { FAKE_VERSION = "1.10.0" },
    reports = { "ok: pi version: 1.10.0" },
  },
  { name = "takes 0.99 as having MCP", lines = { "echo 0.99.0" }, reports = { "ok: pi version: 0.99.0" } },
  {
    name = "warns about a version without MCP",
    lines = { "echo 0.98.3" },
    reports = {
      "ok: pi version: 0.98.3",
      "warn: pi 0.98.3 has no MCP support: duet's tools are off in its sessions (it needs 0.99.0)",
    },
    advice = { [2] = { "Update pi (`pi update`)" } },
  },
  { name = "warns when it prints no version", lines = { "true" } },
}

for _, case in ipairs(health_cases) do
  T["health()"][case.name] = function()
    local reports, advice = health_reports(case.lines, case.env)
    if case.reports then
      eq(reports, case.reports)
    else
      eq(#reports, 1)
      eq(reports[1]:find("^warn: .*/pi %-%-version printed no version$") ~= nil, true)
    end
    eq(advice, case.advice or {})
  end
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/pi %-%-version exited with 3: boom$") ~= nil, true)
end

return T
