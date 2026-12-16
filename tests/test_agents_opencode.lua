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
  -- The hook `status` on each event, which only a v1 gets (its plugin): none for v2.
  eq(
    vim.tbl_map(function(hook)
      return hook.name .. " " .. hook.event
    end, s.hooks),
    vim.tbl_map(function(ev)
      return "status " .. ev.event
    end, opencode().hook_events.status)
  )
  eq(s.version, "opencode v2.5.1")
  local skills = assert(s.skills, "duet.launch offers no skills")
  eq(#skills > 0, true)
  local plan = opencode():launch(s)
  local config = assert(content(plan))
  eq(config.plugin, nil)
  eq(config.mcp.duet.command, s.mcp.command)
  eq(config.mcp.duet.timeout, s.tool_timeout_ms)
  eq(config.instructions, { vim.fs.joinpath(s.run_dir, "system-prompt.md") })
  eq(config.skills, { vim.fs.joinpath(s.run_dir, "skills") })
  eq(plan.files[1], { path = config.instructions[1], content = s.system_prompt })
  eq(#plan.files, 1 + #skills)
  for i, skill in ipairs(skills) do
    eq(plan.files[i + 1].path, vim.fs.joinpath(s.run_dir, "skills", skill.name, "SKILL.md"))
  end
end

T["launch()"]["the status plugin"] = MiniTest.new_set()

local PLUGIN_FILE = RUN .. "/plugin/duet-nvim-status.js"
local PLUGIN_URL = "file://" .. PLUGIN_FILE
local HOOK_CMD = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" }

---The spec's hooks of the status hook, on each of the adapter's events, each with HOOK_CMD.
---@return duet.HookSpec[]
local function status_hooks()
  return vim.tbl_map(function(ev)
    return { name = "status", event = ev.event, command = HOOK_CMD, timeout_s = 30, async = true }
  end, opencode().hook_events.status)
end

---The plan's file at `path`, nil without one.
---@param plan duet.LaunchPlan
---@param path string
---@return string|nil
local function file_at(plan, path)
  for _, file in ipairs(plan.files or {}) do
    if file.path == path then
      return file.content
    end
  end
  return nil
end

local plugin_cases = {
  { name = "v1 1.19.6: the plugin", version = "1.19.6", plugin = true },
  { name = "v1 1.1.1, the first with permission.asked: the plugin", version = "1.1.1", plugin = true },
  { name = "v1 1.0.100, too old: none", version = "1.0.100", plugin = false },
  { name = "v2: none", version = "opencode v2.5.1", plugin = false },
  { name = "no version: none", version = nil, plugin = false },
  { name = "a version duet cannot read: none", version = "garbage", plugin = false },
  { name = "a version of neither product: none", version = "3.0.0", plugin = false },
}

for _, case in ipairs(plugin_cases) do
  T["launch()"]["the status plugin"][case.name] = function()
    local plan = opencode():launch(spec({ hooks = status_hooks(), version = case.version }))
    if case.plugin then
      eq(content(plan), { plugin = { PLUGIN_URL } })
      local source = assert(file_at(plan, PLUGIN_FILE), "no plugin file")
      eq(source:find("const command = " .. vim.json.encode(HOOK_CMD) .. ";", 1, true) ~= nil, true)
    else
      eq(content(plan), nil)
      eq(file_at(plan, PLUGIN_FILE), nil)
    end
  end
end

T["launch()"]["the status plugin"]["none without the status hook"] = function()
  local plan = opencode():launch(spec({ mcp = MCP, version = "1.19.6" }))
  eq(content(plan).plugin, nil)
  eq(plan.files, {})
end

T["launch()"]["the status plugin"]["a file URL, percent-encoded"] = function()
  local run = "/run/my duet/s1"
  local plan = opencode():launch(spec({ run_dir = run, hooks = status_hooks(), version = "1.19.6" }))
  eq(content(plan).plugin, { "file:///run/my%20duet/s1/plugin/duet-nvim-status.js" })
  eq(plan.files[1].path, run .. "/plugin/duet-nvim-status.js")
end

local user_plugin_cases = {
  { name = "keeps theirs first", user = '{"plugin":["mine","/my/p.js"]}', want = { "mine", "/my/p.js", PLUGIN_URL } },
  { name = "takes null as none", user = '{"plugin":null}', want = { PLUGIN_URL } },
  { name = "an empty list", user = '{"plugin":[]}', want = { PLUGIN_URL } },
  { name = "adds duet's once", user = vim.json.encode({ plugin = { PLUGIN_URL, "x" } }), want = { PLUGIN_URL, "x" } },
}

for _, case in ipairs(user_plugin_cases) do
  T["launch()"]["the status plugin"]["the user's plugin: " .. case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    local plan = opencode():launch(spec({ hooks = status_hooks(), version = "1.19.6" }))
    eq(content(plan).plugin, case.want)
  end
end

T["launch()"]["the status plugin"]["refuses a user plugin that is not a list"] = MiniTest.new_set({
  parametrize = {
    { "a string", '{"plugin":"x"}' },
    { "an object", '{"plugin":{"a":1}}' },
    { "an empty object", '{"plugin":{}}' },
  },
})

T["launch()"]["the status plugin"]["refuses a user plugin that is not a list"]["works"] = function(_, user)
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local ok, err = pcall(opencode().launch, opencode(), spec({ hooks = status_hooks(), version = "1.19.6" }))
  eq({ ok, err }, { false, "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugin` is not a list" })
  -- Without the plugin (v2) duet passes it as it is.
  local plan = opencode():launch(spec({ hooks = status_hooks(), version = "opencode v2.5.1" }))
  eq(plan.env.OPENCODE_CONFIG_CONTENT, user)
end

T["launch()"]["the status plugin"]["refuses a hook command that is not UTF-8"] = function()
  local hooks = status_hooks()
  hooks[1].command = { "/caf\233/nvim" }
  local ok, err = pcall(opencode().launch, opencode(), spec({ hooks = hooks, version = "1.19.6" }))
  eq(ok, false)
  eq(
    err,
    "opencode: cannot write plugin/duet-nvim-status.js: '/caf\239\191\189/nvim' is not valid UTF-8, which it must be"
  )
end

T["launch()"]["the status plugin"]["gets what duet.launch offers an opencode v1 session"] = function()
  local cli = h.tmp_dir() .. "/opencode"
  vim.fn.writefile({ "#!/bin/sh", 'echo "1.19.6"' }, cli)
  vim.uv.fs_chmod(cli, tonumber("755", 8))
  require("duet.config").setup({ agents = { opencode = { cmd = { cli } } } })
  local launch = require("duet.launch")
  local s = launch.spec(opencode(), assert(launch.options(opencode(), "s1", h.tmp_dir())))
  local plan = opencode():launch(s)
  local path = vim.fs.joinpath(s.run_dir, "plugin", "duet-nvim-status.js")
  eq(content(plan).plugin, { vim.uri_from_fname(path) })
  local source = assert(file_at(plan, path), "no plugin file")
  eq(s.hooks[1].command[#s.hooks[1].command], "status")
  eq(source:find("const command = " .. vim.json.encode(s.hooks[1].command) .. ";", 1, true) ~= nil, true)
end

T["plugin_source()"] = MiniTest.new_set()

T["plugin_source()"]["runs the hook's command for the hook's events, with one export and no npm import"] = function()
  local source = require("duet.agents.opencode").plugin_source(spec({ hooks = status_hooks() }))
  local events = vim.tbl_map(function(ev)
    return ev.event
  end, opencode().hook_events.status)
  eq(source:find("const command = " .. vim.json.encode(HOOK_CMD) .. ";", 1, true) ~= nil, true)
  eq(source:find("const events = new Set(" .. vim.json.encode(events) .. ");", 1, true) ~= nil, true)
  -- No console window for the hook on Windows.
  eq(source:find("windowsHide: true,", 1, true) ~= nil, true)
  local imports, exports = {}, {}
  for line in source:gmatch("[^\n]+") do
    if line:find("^import ") then
      imports[#imports + 1] = line
    end
    if line:find("^export ") then
      exports[#exports + 1] = line
    end
  end
  eq(imports, { 'import { spawn } from "node:child_process";' })
  eq(exports, { "export const DuetStatus = async () => {" })
end

T["plugin_source()"]["throws without a status hook"] = function()
  MiniTest.expect.error(function()
    require("duet.agents.opencode").plugin_source(spec({}))
  end, "no status hook")
end

-- The hook's time limit: the spec's timeout_s, in ms, and 30 s without one.
T["plugin_source()"]["embeds the hook's timeout"] = MiniTest.new_set({
  parametrize = { { "the spec's", 7, "7000" }, { "the default without one", false, "30000" } },
})

T["plugin_source()"]["embeds the hook's timeout"]["works"] = function(_, timeout_s, want)
  local hooks = vim.tbl_map(function(hook)
    hook.timeout_s = timeout_s or nil
    return hook
  end, status_hooks())
  local source = require("duet.agents.opencode").plugin_source(spec({ hooks = hooks }))
  eq(source:find("const timeoutMs = " .. want .. ";", 1, true) ~= nil, true)
end

local S, C = "ses_main", "ses_child"

---A session.status event of opencode 1.19.6.
---@param session string
---@param kind string busy, retry or idle
---@return table
local function status_event(session, kind)
  return { type = "session.status", properties = { sessionID = session, status = { type = kind } } }
end

---Run the plugin under node with a hook command (a sh stub) that appends `start <payload>` to a
---log as it starts and `end` as it ends, after a short sleep; a payload with `slow` in it sleeps 5 s
---instead and writes no end. `steps` drives it: each step's `send` events go to the plugin's handler
---(each awaited, as opencode does not), then the driver waits for `starts` start lines or `ends` end
---lines in the log; at the end it lets 300 ms pass, so a hook started after the last is seen. A
---step with `instance` first calls the export again, as opencode does for a new instance in the
---same process, and its events (and the later steps') go to that instance's handler.
---@param steps { instance?: boolean, send?: table[], starts?: integer, ends?: integer }[]
---@param opts? { timeout_s?: integer, slow?: string }
---@return string[] log "start <type> <sessionID> [<status>]" or "end", in the order written
local function run_under_node(steps, opts)
  opts = opts or {}
  local dir = h.tmp_dir()
  local log = dir .. "/log"
  local stub = table.concat({
    'payload=$(cat); printf "start %s\\n" "$payload" >> "$1"',
    'case $payload in *"$2"*) exec sleep 5 ;; esac',
    'sleep 0.6; printf "end\\n" >> "$1"',
  }, "\n")
  local hooks = vim.tbl_map(function(hook)
    hook.command = { "/bin/sh", "-c", stub, "sh", log, opts.slow or "no-slow-hook" }
    hook.timeout_s = opts.timeout_s or hook.timeout_s
    return hook
  end, status_hooks())
  vim.fn.writefile(
    vim.split(require("duet.agents.opencode").plugin_source(spec({ hooks = hooks })), "\n"),
    dir .. "/duet.mjs"
  )
  local driver = dir .. "/drive.mjs"
  vim.fn.writefile({
    'import { readFileSync } from "node:fs";',
    'import { DuetStatus } from "./duet.mjs";',
    "const [log, deadline] = [" .. vim.json.encode(log) .. ", " .. h.timeout(8000) .. "];",
    "const count = (word) => {",
    "  try {",
    '    return readFileSync(log, "utf8").split("\\n").filter((l) => l.split(" ")[0] === word).length;',
    "  } catch {",
    "    return 0;",
    "  }",
    "};",
    "const until = async (word, n) => {",
    "  const end = Date.now() + deadline;",
    "  while (count(word) < n) {",
    "    if (Date.now() > end) throw new Error(`no ${n} ${word} lines: ${readFileSync(log, 'utf8')}`);",
    "    await new Promise((r) => setTimeout(r, 10));",
    "  }",
    "};",
    "let hooks = await DuetStatus({});",
    "for (const step of " .. vim.json.encode(steps) .. ") {",
    "  if (step.instance) hooks = await DuetStatus({});",
    "  for (const event of step.send || []) await hooks.event({ event });",
    '  if (step.starts) await until("start", step.starts);',
    '  if (step.ends) await until("end", step.ends);',
    "}",
    "await new Promise((r) => setTimeout(r, 300));",
  }, driver)
  local result = vim.system({ "node", driver }, { text = true }):wait(h.timeout(15000))
  eq({ result.code, result.stderr }, { 0, "" })
  local lines = {}
  for _, line in ipairs(vim.fn.readfile(log)) do
    local payload = line:match("^start (.*)$")
    if payload then
      local event = vim.json.decode(payload)
      local props = event.properties
      local kind = props.status and (" " .. props.status.type) or ""
      lines[#lines + 1] = ("start %s %s%s"):format(event.type, tostring(props.sessionID), kind)
    else
      lines[#lines + 1] = line
    end
  end
  return lines
end

-- What opencode 1.19.6 would send the plugin (its event shapes), and what reaches the hook: one
-- hook at a time, in the events' order (each starts after the one before has ended).
T["plugin_source()"]["under node: one hook at a time, in order, no subagent's status"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log = run_under_node({
    {
      send = {
        { type = "session.created", properties = { sessionID = S, info = { id = S } } },
        status_event(S, "busy"),
        { type = "session.created", properties = { sessionID = C, info = { id = C, parentID = S } } },
        status_event(C, "busy"),
        { type = "permission.asked", properties = { id = "per_1", sessionID = C, permission = "bash" } },
        status_event(C, "idle"),
        { type = "message.updated", properties = { sessionID = S } },
        { type = "session.idle", properties = { sessionID = S } },
        status_event(S, "idle"),
      },
      ends = 4,
    },
  })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.status ses_main busy",
    "end",
    "start permission.asked ses_child",
    "end",
    "start session.status ses_main idle",
    "end",
  })
end

-- A busy is sent again once the one before it has started (duet's screen check may have ended
-- that one), but one queued behind a busy still waiting to start is dropped.
T["plugin_source()"]["under node: a repeated busy, sent unless one alike waits"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log = run_under_node({
    -- duet.started runs, the first busy waits: the second is dropped, a retry too (busy).
    { send = { status_event(S, "busy"), status_event(S, "busy"), status_event(S, "retry") }, starts = 2 },
    -- That busy runs, none waits: this one is sent; the next waits behind it, dropped.
    { send = { status_event(S, "busy"), status_event(S, "busy") }, starts = 3 },
    -- An idle between two busies keeps both.
    { send = { status_event(S, "idle"), status_event(S, "busy") }, ends = 5 },
  })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.status ses_main busy",
    "end",
    "start session.status ses_main busy",
    "end",
    "start session.status ses_main idle",
    "end",
    "start session.status ses_main busy",
    "end",
  })
end

-- A hook still running after the hook's timeout_s is killed, and the next one starts.
T["plugin_source()"]["under node: kills a hook that outlives its timeout"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local started = vim.uv.hrtime()
  local log = run_under_node({ { send = { status_event(S, "busy") }, ends = 1 } }, {
    timeout_s = 1,
    slow = "duet.started",
  })
  eq(log, { "start duet.started nil", "start session.status ses_main busy", "end" })
  -- Not after the slow hook's 5 s.
  eq((vim.uv.hrtime() - started) / 1e6 < 4000, true)
end

-- opencode may call the export again in the same process (a new instance, e.g. an instance reload
-- mid-turn): no second duet.started (a false idle), and one queue, so no two hooks at once.
T["plugin_source()"]["under node: a second instance sends no duet.started and shares the queue"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log = run_under_node({
    -- The busy has started and still runs when the new instance sends its idle.
    { send = { status_event(S, "busy") }, starts = 2 },
    { instance = true, send = { status_event(S, "idle") }, ends = 3 },
  })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.status ses_main busy",
    "end",
    "start session.status ses_main idle",
    "end",
  })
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
---`env`; give its reports as "<kind>: <message>", and their advice by index.
---@param lines string[]
---@param env? table<string, string>
---@param editor? string the editor's OPENCODE_CONFIG_CONTENT while it runs
---@param opts? table more of duet's config
---@return string[] reports
---@return table<integer, any> advice
local function health_reports(lines, env, editor, opts)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script = dir .. "/opencode"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup(
    vim.tbl_extend("force", { agents = { opencode = { cmd = { script }, env = env } } }, opts or {})
  )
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

T["health()"]["warns when it cannot tell v1 from v2"]["works"] = function(_, line, version)
  eq(health_reports({ line }), {
    "ok: opencode version: " .. version,
    "warn: cannot tell opencode v1 from v2 by its version: duet gives it no skills",
  })
end

T["health()"]["says when it printed no version"] = function()
  local reports = health_reports({ "echo garbage" })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/opencode %-%-version printed no version %(duet gives it no skills%)$") ~= nil, true)
  reports = health_reports({ "echo garbage" }, nil, nil, { skills = false })
  eq(reports[1]:find("^warn: .*/opencode %-%-version printed no version$") ~= nil, true)
end

T["health()"]["warns of no skills only while the skills option is on"] = MiniTest.new_set({
  parametrize = {
    { "a v1 older than 1.1.43", "echo 1.1.42", "ok: opencode v1 (opencode-ai) 1.1.42" },
    { "a major 0", "echo 0.9.0", "ok: opencode version: 0.9.0" },
    { "a version that tells neither", "echo 3.0.0", "ok: opencode version: 3.0.0" },
  },
})

T["health()"]["warns of no skills only while the skills option is on"]["works"] = function(_, line, ok)
  eq(#health_reports({ line }), 2)
  eq(health_reports({ line }, nil, nil, { skills = false }), { ok })
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/opencode %-%-version exited with 3: boom %(duet gives it no skills%)$") ~= nil, true)
  reports = health_reports({ "echo boom >&2; exit 3" }, nil, nil, { skills = false })
  eq(reports[1]:find("^warn: .*/opencode %-%-version exited with 3: boom$") ~= nil, true)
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

T["capabilities"] = function()
  local agent = opencode()
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
  eq(agent.capabilities.status, { "busy", "done", "needs_you", "idle" })
end

-- Payloads of the hook `status`: the events opencode 1.19.6 gave duet's plugin (abbreviated:
-- ids shortened, long fields left out), and the plugin's own duet.started.
local SES = "ses_d82aac84dffetcrxU53hrP8uNt"
local EVENTS = {
  busy = { id = "evt_27d5537d3", type = "session.status", properties = { sessionID = SES, status = { type = "busy" } } },
  retry = {
    id = "evt_1",
    type = "session.status",
    properties = { sessionID = SES, status = { type = "retry", attempt = 1, message = "Overloaded", next = 1 } },
  },
  idle = { id = "evt_27d556bce", type = "session.status", properties = { sessionID = SES, status = { type = "idle" } } },
  permission_asked = {
    id = "evt_27d554fed",
    type = "permission.asked",
    properties = {
      id = "per_27d554fed",
      sessionID = SES,
      permission = "bash",
      patterns = { "touch x.txt" },
      metadata = { command = "touch x.txt" },
      always = { "touch *" },
    },
  },
  permission_replied = {
    id = "evt_27d55632e",
    type = "permission.replied",
    properties = { sessionID = SES, requestID = "per_27d554fed", reply = "once" },
  },
  question_asked = {
    id = "evt_27d5642e4",
    type = "question.asked",
    properties = {
      id = "que_27d5642e3",
      sessionID = SES,
      questions = { { question = "Do you prefer tea or coffee?", header = "Drink", options = {} } },
    },
  },
  question_replied = {
    id = "evt_27d565cdd",
    type = "question.replied",
    properties = { sessionID = SES, requestID = "que_27d5642e3", answers = { { "Tea" } } },
  },
  question_rejected = {
    id = "evt_2",
    type = "question.rejected",
    properties = { sessionID = SES, requestID = "que_27d5642e3" },
  },
  started = { type = "duet.started", properties = vim.empty_dict() },
  error = {
    id = "evt_27d56a26a",
    type = "session.error",
    properties = { sessionID = SES, error = { name = "MessageAbortedError", data = { message = "Aborted" } } },
  },
  session_idle = { id = "evt_27d556bcf", type = "session.idle", properties = { sessionID = SES } },
}

T["read_status()"] = MiniTest.new_set()

local status_cases = {
  { name = "session.status busy: busy", payload = EVENTS.busy, want = "busy" },
  { name = "session.status retry: busy", payload = EVENTS.retry, want = "busy" },
  { name = "session.status idle: done", payload = EVENTS.idle, want = "done" },
  { name = "permission.asked: needs you", payload = EVENTS.permission_asked, want = "needs_you" },
  { name = "permission.replied: busy", payload = EVENTS.permission_replied, want = "busy" },
  { name = "question.asked: needs you", payload = EVENTS.question_asked, want = "needs_you" },
  { name = "question.replied: busy", payload = EVENTS.question_replied, want = "busy" },
  { name = "question.rejected: busy", payload = EVENTS.question_rejected, want = "busy" },
  { name = "duet.started: idle", payload = EVENTS.started, want = "idle" },
  {
    name = "session.error: none",
    payload = EVENTS.error,
    err = 'status: no status for the event "session.error"',
  },
  {
    name = "the deprecated session.idle: none",
    payload = EVENTS.session_idle,
    err = 'status: no status for the event "session.idle"',
  },
  {
    name = "session.status of another type: none",
    payload = { type = "session.status", properties = { sessionID = SES, status = { type = "paused" } } },
    err = 'status: no status for session.status of type "paused"',
  },
  {
    name = "session.status without a status: none",
    payload = { type = "session.status", properties = { sessionID = SES } },
    err = "status: no status for session.status of type nil",
  },
  { name = "no type: none", payload = { properties = {} }, err = "status: no status for the event nil" },
  { name = "a null type: none", payload = { type = vim.NIL }, err = "status: no status for the event nil" },
  { name = "not an object", payload = "x", err = "status: the payload is not an object" },
}

for _, case in ipairs(status_cases) do
  T["read_status()"][case.name] = function()
    local event, err = opencode():read_status(case.payload)
    eq({ event, err }, { case.want, case.err })
    -- What the core gets through the wrapper.
    eq(require("duet.agents").read_status(opencode(), case.payload), case.want)
  end
end

T["read_conversation()"] = MiniTest.new_set()

local conversation_cases = {
  { name = "session.status busy", payload = EVENTS.busy, want = SES },
  { name = "session.status idle", payload = EVENTS.idle, want = SES },
  -- A subagent's permission or question has the subagent's session id.
  { name = "permission.asked: none", payload = EVENTS.permission_asked, want = nil },
  { name = "question.asked: none", payload = EVENTS.question_asked, want = nil },
  { name = "duet.started: none", payload = EVENTS.started, want = nil },
  { name = "an empty id", payload = { type = "session.status", properties = { sessionID = "" } }, want = nil },
  { name = "no properties", payload = { type = "session.status" }, want = nil },
  { name = "not an object", payload = 1, want = nil },
}

for _, case in ipairs(conversation_cases) do
  T["read_conversation()"][case.name] = function()
    eq(opencode():read_conversation(case.payload), case.want)
  end
end

-- Every capture: read_screen gives the input it shows (without the box's `┃` margin) and
-- whether a turn runs, or why the box is not live.
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input without the box's margin: the indent, `┃` and the two spaces
---after it.
---@param input string
---@return string
local function unmargined(input)
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = row:gsub("^ *\226\148\131", ""):gsub("^  ?", "")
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
