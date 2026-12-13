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
local MCP_FILE = RUN .. "/mcp.json"
local PLUGIN = RUN .. "/plugin"
local INSTRUCTIONS = RUN .. "/instructions"
local PROMPT_FILE = INSTRUCTIONS .. "/.github/instructions/duet.instructions.md"
local ENV = "COPILOT_CUSTOM_INSTRUCTIONS_DIRS"

local function copilot()
  return assert(require("duet.agents").get("copilot"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local SKILL = { name = "walkthrough", description = 'Walk "them" through', content = "Do it.\n" }

local PLUGIN_JSON = { name = "duet", description = "duet.nvim's skills and hooks for this session" }
local HOOKS_FILE = PLUGIN .. "/hooks.json"

-- The hook bridge's command, with a word the shell must quote.
local HOOK_CMD = { "/bin/nvim", "-l", "/p p/hook.lua", "status" }
local HOOK_BASH = "/bin/nvim -l '/p p/hook.lua' status"

---A status hook of the spec on `event`.
---@param event string
---@param extra? table
---@return duet.HookSpec
local function hook(event, extra)
  return vim.tbl_extend("force", { name = "status", event = event, command = HOOK_CMD, timeout_s = 30 }, extra or {})
end

---duet's server entry of MCP above, with `extra` over it.
local function server(extra)
  return vim.tbl_extend("force", {
    type = "local",
    command = "/bin/nvim",
    args = { "-l", "/p/bridge/mcp.lua" },
    env = { NVIM = "/s.sock" },
    tools = { "*" },
  }, extra or {})
end

---The plan's files by path.
---@param plan duet.LaunchPlan
---@return table<string, string>
local function files(plan)
  local out = {}
  for _, file in ipairs(plan.files or {}) do
    out[file.path] = file.content
  end
  return out
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "nothing offered", spec = {}, argv = { "copilot" }, files = {} },
  {
    name = "an mcp server: --additional-mcp-config @<file in the run dir>",
    spec = { mcp = MCP },
    argv = { "copilot", "--additional-mcp-config", "@" .. MCP_FILE },
    files = { [MCP_FILE] = { mcpServers = { duet = server() } } },
  },
  {
    name = "an mcp server with a tool timeout, in ms",
    spec = { mcp = MCP, tool_timeout_ms = 3600000 },
    argv = { "copilot", "--additional-mcp-config", "@" .. MCP_FILE },
    files = { [MCP_FILE] = { mcpServers = { duet = server({ timeout = 3600000 }) } } },
  },
  {
    name = "skills: --plugin-dir <plugin in the run dir>",
    spec = { skills = { SKILL } },
    argv = { "copilot", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [PLUGIN .. "/skills/walkthrough/SKILL.md"] = '---\nname: "walkthrough"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n',
    },
  },
  { name = "no skills: no plugin", spec = { skills = {} }, argv = { "copilot" }, files = {} },
  { name = "no skills, no hooks: no plugin", spec = { skills = {}, hooks = {} }, argv = { "copilot" }, files = {} },
  {
    name = "hooks without skills: the plugin with hooks.json, --plugin-dir",
    spec = { hooks = { hook("UserPromptSubmit"), hook("Stop"), hook("Stop", { timeout_s = 5 }) } },
    argv = { "copilot", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [HOOKS_FILE] = {
        version = 1,
        hooks = {
          UserPromptSubmit = { { type = "command", bash = HOOK_BASH, timeoutSec = 30 } },
          Stop = {
            { type = "command", bash = HOOK_BASH, timeoutSec = 30 },
            { type = "command", bash = HOOK_BASH, timeoutSec = 5 },
          },
        },
      },
    },
  },
  {
    name = "a hook without a timeout: no timeoutSec",
    spec = { hooks = { { name = "status", event = "Notification", command = HOOK_CMD } } },
    argv = { "copilot", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [HOOKS_FILE] = { version = 1, hooks = { Notification = { { type = "command", bash = HOOK_BASH } } } },
    },
  },
  {
    name = "skills and hooks: one plugin, one --plugin-dir",
    spec = { skills = { SKILL }, hooks = { hook("SessionStart") } },
    argv = { "copilot", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [PLUGIN .. "/skills/walkthrough/SKILL.md"] = '---\nname: "walkthrough"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n',
      [HOOKS_FILE] = {
        version = 1,
        hooks = { SessionStart = { { type = "command", bash = HOOK_BASH, timeoutSec = 30 } } },
      },
    },
  },
  {
    name = "hooks and an mcp server: each hook gets the server's env",
    spec = { mcp = MCP, hooks = { hook("Stop"), hook("Notification") } },
    argv = { "copilot", "--additional-mcp-config", "@" .. MCP_FILE, "--plugin-dir", PLUGIN },
    files = {
      [MCP_FILE] = { mcpServers = { duet = server() } },
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [HOOKS_FILE] = {
        version = 1,
        hooks = {
          Stop = { { type = "command", bash = HOOK_BASH, timeoutSec = 30, env = { NVIM = "/s.sock" } } },
          Notification = { { type = "command", bash = HOOK_BASH, timeoutSec = 30, env = { NVIM = "/s.sock" } } },
        },
      },
    },
  },
  {
    name = "hooks and an mcp server with no env: no env",
    spec = { mcp = vim.tbl_extend("force", MCP, { env = {} }), hooks = { hook("Stop") } },
    argv = { "copilot", "--additional-mcp-config", "@" .. MCP_FILE, "--plugin-dir", PLUGIN },
    files = {
      [MCP_FILE] = { mcpServers = { duet = server({ env = {} }) } },
      [PLUGIN .. "/plugin.json"] = PLUGIN_JSON,
      [HOOKS_FILE] = { version = 1, hooks = { Stop = { { type = "command", bash = HOOK_BASH, timeoutSec = 30 } } } },
    },
  },
  {
    name = "the system prompt: an instructions file in the run dir, its directory in the env",
    spec = { system_prompt = "Use duet." },
    argv = { "copilot" },
    env = { [ENV] = INSTRUCTIONS },
    files = { [PROMPT_FILE] = '---\napplyTo: "**"\n---\n\nUse duet.' },
  },
  {
    name = "the user's instruction directories first, then duet's",
    opts = { env = { [ENV] = "/mine,/theirs, ,," } },
    spec = { system_prompt = "x" },
    argv = { "copilot" },
    env = { [ENV] = "/mine,/theirs," .. INSTRUCTIONS },
    files = { [PROMPT_FILE] = '---\napplyTo: "**"\n---\n\nx' },
  },
  {
    name = "the user's instruction directories as they are without a system prompt",
    opts = { env = { [ENV] = "/mine" } },
    spec = {},
    argv = { "copilot" },
    env = { [ENV] = "/mine" },
    files = {},
  },
  {
    name = "everything, with the user's args after cmd and their env",
    opts = { args = { "--model", "gpt-5" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, skills = { SKILL }, system_prompt = "hi", tool_timeout_ms = 1000 },
    argv = { "copilot", "--model", "gpt-5", "--additional-mcp-config", "@" .. MCP_FILE, "--plugin-dir", PLUGIN },
    env = { EXTRA = "1", [ENV] = INSTRUCTIONS },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "npx", "@github/copilot" } },
    spec = { mcp = MCP },
    argv = { "npx", "@github/copilot", "--additional-mcp-config", "@" .. MCP_FILE },
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { copilot = case.opts } })
    local plan = copilot():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    local want =
      vim.tbl_extend("force", { TMUX = vim.NIL, TMUX_PANE = vim.NIL }, case.env or (case.opts or {}).env or {})
    eq(plan.env, want)
    if case.files then
      local got = files(plan)
      for path, content in pairs(got) do
        if vim.endswith(path, ".json") then
          got[path] = vim.json.decode(content)
        end
      end
      eq(got, case.files)
    end
  end
end

-- Copilot in tmux wraps its OSC 7501 in tmux's passthrough, which Neovim's terminal shows as text.
T["launch()"]["unsets tmux's variables, unless the user sets them"] = function()
  local plan = copilot():launch(spec())
  eq({ plan.env.TMUX, plan.env.TMUX_PANE }, { vim.NIL, vim.NIL })
  require("duet.config").setup({ agents = { copilot = { env = { TMUX = "/tmp/tmux-1/default,1,0" } } } })
  plan = copilot():launch(spec())
  eq({ plan.env.TMUX, plan.env.TMUX_PANE }, { "/tmp/tmux-1/default,1,0", vim.NIL })
end

T["launch()"]["gives an empty environment as an object"] = function()
  local plan = copilot():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  eq(files(plan)[MCP_FILE]:find('"env":{}', 1, true) ~= nil, true)
end

T["launch()"]["writes every file in the run dir"] = function()
  local plan = copilot():launch(spec({ mcp = MCP, skills = { SKILL }, system_prompt = "hi" }))
  eq(#plan.files, 4)
  for _, file in ipairs(plan.files) do
    eq(vim.startswith(file.path, RUN .. "/"), true)
  end
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "an mcp env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/s\255" } }) },
      "copilot: cannot write mcp.json: '/s\239\191\189' is not valid UTF-8, which a JSON file must be",
    },
    {
      "a skill's content",
      { skills = { { name = "tour", description = "d", content = "\255" } } },
      "copilot: cannot write plugin/skills/tour/SKILL.md: the skill's content is not valid UTF-8",
    },
    {
      "a hook command, named as given",
      { hooks = { hook("Stop", { command = { "/bin/nvim", "/h\255 x" } }) } },
      "copilot: cannot write hooks.json: '/h\239\191\189 x' is not valid UTF-8, which a JSON file must be",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(copilot().launch, copilot(), spec(extra))
  eq({ ok, err }, { false, want })
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  copilot():launch({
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
    copilot():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers a copilot session"] = function()
  local launch = require("duet.launch")
  local s = launch.spec(copilot(), assert(launch.options(copilot(), "s1", "/work")))
  local events = vim.tbl_map(function(spec_hook)
    return spec_hook.name .. " " .. spec_hook.event
  end, s.hooks or {})
  eq(events, {
    "status UserPromptSubmit",
    "status Stop",
    "status Notification",
    "status SessionStart",
    "status PostToolUse",
    "status PostToolUseFailure",
  })
  local names = vim.tbl_map(function(skill)
    return skill.name
  end, s.skills or {})
  table.sort(names)
  eq(names, { "review-pr", "walkthrough" })
  local plan = copilot():launch(s)
  local by_path = files(plan)
  local mcp = vim.json.decode(by_path[vim.fs.joinpath(s.run_dir, "mcp.json")]).mcpServers.duet
  eq(vim.list_extend({ mcp.command }, mcp.args), s.mcp.command)
  eq(mcp.timeout, s.tool_timeout_ms)
  eq(mcp.env, s.mcp.env)
  local prompt = vim.fs.joinpath(s.run_dir, "instructions/.github/instructions/duet.instructions.md")
  eq(by_path[prompt], require("duet.agents.copilot").instructions_file(s.system_prompt))
  eq(plan.env[ENV], vim.fs.joinpath(s.run_dir, "instructions"))
  eq(by_path[vim.fs.joinpath(s.run_dir, "plugin/skills/walkthrough/SKILL.md")] ~= nil, true)
  local hooks = vim.json.decode(by_path[vim.fs.joinpath(s.run_dir, "plugin/hooks.json")])
  eq(hooks.version, 1)
  local stop = hooks.hooks.Stop[1]
  eq(vim.endswith(stop.bash, "hook.lua status"), true)
  eq(stop.timeoutSec, s.hooks[2].timeout_s)
  eq(stop.env, s.mcp.env)
  local plugin_dirs = vim.tbl_filter(function(word)
    return word == "--plugin-dir"
  end, plan.argv)
  eq(#plugin_dirs, 1)
end

local function payload(event, extra)
  return vim.tbl_extend("force", {
    session_id = "abc",
    timestamp = "2026-12-13T10:00:00.000Z",
    cwd = "/work",
    hook_event_name = event,
  }, extra or {})
end

T["read_status()"] = MiniTest.new_set({
  parametrize = {
    { "a prompt: busy", payload("UserPromptSubmit", { prompt = "hi" }), { "busy" } },
    { "the turn's end: done", payload("Stop", { stop_reason = "end_turn" }), { "done" } },
    { "the session's start: idle", payload("SessionStart", { source = "new" }), { "idle" } },
    { "a tool call's end: busy", payload("PostToolUse", { tool_name = "bash" }), { "busy" } },
    { "a failed tool call's end: busy", payload("PostToolUseFailure", { tool_name = "bash" }), { "busy" } },
    {
      "a permission prompt: needs you",
      { sessionId = "abc", hook_event_name = "Notification", notification_type = "permission_prompt" },
      { "needs_you" },
    },
    {
      "a question: needs you",
      { hook_event_name = "Notification", notification_type = "elicitation_dialog" },
      { "needs_you" },
    },
    {
      "a background agent's end: nothing",
      { hook_event_name = "Notification", notification_type = "agent_completed" },
      { nil, 'status: no status for the notification "agent_completed"' },
    },
    {
      "a background agent idle: nothing",
      { hook_event_name = "Notification", notification_type = "agent_idle" },
      { nil, 'status: no status for the notification "agent_idle"' },
    },
    {
      "a shell's end: nothing",
      { hook_event_name = "Notification", notification_type = "shell_completed" },
      { nil, 'status: no status for the notification "shell_completed"' },
    },
    {
      "a notification without a type",
      { hook_event_name = "Notification", notification_type = vim.NIL },
      { nil, "status: no status for the notification nil" },
    },
    {
      "a subagent's tool call's end: nothing",
      payload("PostToolUse", { tool_name = "bash", agentId = "sub-1", agentType = "explore" }),
      { nil, "status: PostToolUse of a subagent" },
    },
    {
      "a subagent's failed tool call's end: nothing",
      payload("PostToolUseFailure", { tool_name = "bash", agent_id = "sub-1" }),
      { nil, "status: PostToolUseFailure of a subagent" },
    },
    {
      "a tool call's end with a parent agent id: nothing",
      payload("PostToolUse", { parentAgentId = "main" }),
      { nil, "status: PostToolUse of a subagent" },
    },
    {
      "a tool call's end with a snake_case parent agent id: nothing",
      payload("PostToolUse", { parent_agent_id = "main" }),
      { nil, "status: PostToolUse of a subagent" },
    },
    {
      "a tool call's end with an empty or null agent id: busy",
      payload("PostToolUse", { agentId = "", agent_id = vim.NIL }),
      { "busy" },
    },
    { "a subagent's prompt: busy", payload("UserPromptSubmit", { agentId = "sub-1" }), { "busy" } },
    {
      "a camelCase notification: needs you",
      { sessionId = "abc", hookEventName = "Notification", notificationType = "permission_prompt" },
      { "needs_you" },
    },
    {
      "a camelCase notification of background work: nothing",
      { hookEventName = "Notification", notificationType = "agent_completed" },
      { nil, 'status: no status for the notification "agent_completed"' },
    },
    {
      "snake_case first",
      { hook_event_name = "Stop", hookEventName = "UserPromptSubmit" },
      { "done" },
    },
    {
      "a null snake_case name: the camelCase one",
      { hook_event_name = vim.NIL, hookEventName = "Stop" },
      { "done" },
    },
    { "another event", payload("PreToolUse"), { nil, 'status: no status for the hook event "PreToolUse"' } },
    {
      "a camelCase payload (no event name)",
      { sessionId = "abc", prompt = "hi" },
      { nil, "status: no status for the hook event nil" },
    },
    { "null", vim.NIL, { nil, "status: the payload is not an object" } },
    { "a string", "Stop", { nil, "status: the payload is not an object" } },
  },
})

T["read_status()"]["works"] = function(_, input, want)
  local got, err = copilot():read_status(input)
  eq({ got, err }, want)
end

T["read_status()"]["through duet.agents, for every event the adapter declares"] = function()
  local agents = require("duet.agents")
  local adapter = copilot()
  for _, ev in ipairs(adapter.hook_events.status) do
    local fields = ev.event == "Notification" and { notification_type = "permission_prompt" } or nil
    local got = agents.read_status(adapter, payload(ev.event, fields))
    eq(type(got), "string")
  end
end

T["read_conversation()"] = MiniTest.new_set({
  parametrize = {
    { "session_id", { session_id = "s-1", hook_event_name = "Stop" }, "s-1" },
    { "a notification's sessionId", { sessionId = "s-2", hook_event_name = "Notification" }, "s-2" },
    { "session_id first", { session_id = "s-1", sessionId = "s-2" }, "s-1" },
    { "an empty session_id: sessionId", { session_id = "", sessionId = "s-2" }, "s-2" },
    { "none", { hook_event_name = "Stop" }, nil },
    { "not a string", { session_id = 42 }, nil },
    { "null", vim.NIL, nil },
  },
})

T["read_conversation()"]["works"] = function(_, input, want)
  eq(copilot():read_conversation(input), want)
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "@src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "@src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "@src/a.lua (lines 10-20)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(copilot():format_ref(args.path, args.range), want)
end

T["format_ref()"]["is what a {file} placeholder gives"] = function()
  local ctx = { agent = copilot(), cwd = "/work" }
  eq(require("duet.context").ref(ctx, "/work/src/a.lua", { 2, 4 }), "@src/a.lua (lines 2-4)")
end

T["parse_version()"] = MiniTest.new_set({
  parametrize = {
    { "1.0", "GitHub Copilot CLI 1.0.114.\nRun 'copilot version' to check for updates.\n", "1.0.114" },
    { "a prerelease", "GitHub Copilot CLI 1.0.10-1.\n", "1.0.10-1" },
    { "with colour", "\27[1mGitHub Copilot CLI\27[0m 1.0.3.\n", "1.0.3" },
    { "no number: the first line", "\n  dev build\n", "dev build" },
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.copilot").parse_version(output), want)
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`; give its reports as "<kind>: <message>".
---@param lines string[]
---@param env? table<string, string>
---@param editor? string the editor's COPILOT_CUSTOM_INSTRUCTIONS_DIRS while it runs
---@param config? table more of duet's config
---@return string[] reports
local function health_reports(lines, env, editor, config)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script = dir .. "/copilot"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup(
    vim.tbl_extend("force", { agents = { copilot = { cmd = { script }, env = env } } }, config or {})
  )
  local reports = {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg)
      reports[#reports + 1] = kind .. ": " .. msg
    end
  end
  local before = vim.env[ENV]
  vim.env[ENV] = editor
  local ok, err = pcall(copilot().health, copilot())
  vim.env[ENV] = before
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports
end

local SIGN_IN =
  "info: copilot sign-in not checked: sign in with `copilot login` or `/login` before you use it from duet"

T["health()"]["reports the version, with the adapter's env"] = function()
  eq(
    health_reports({ 'echo "GitHub Copilot CLI $FAKE_VERSION."' }, { FAKE_VERSION = "1.0.119" }),
    { "ok: copilot version: 1.0.119", SIGN_IN }
  )
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 2)
  eq(reports[1]:find("^warn: .*/copilot %-%-version exited with 3: boom$") ~= nil, true)
end

local OLD = "warn: copilot %s reports no agent status: it needs 1.0.21 (1.0.119 in a folder you have not trusted)"
local TRUSTED = "info: copilot %s reports the agent status only in a folder you trust: in another it needs 1.0.119"

T["health()"]["tells a version too old for the agent status"] = MiniTest.new_set({
  parametrize = {
    {
      "before 1.0.21: warns",
      "GitHub Copilot CLI 1.0.20.",
      { "ok: copilot version: 1.0.20", OLD:format("1.0.20"), SIGN_IN },
    },
    {
      "a prerelease before it: warns",
      "GitHub Copilot CLI 1.0.10-1.",
      { "ok: copilot version: 1.0.10-1", OLD:format("1.0.10-1"), SIGN_IN },
    },
    {
      "1.0.21: a folder you trust",
      "GitHub Copilot CLI 1.0.21.",
      { "ok: copilot version: 1.0.21", TRUSTED:format("1.0.21"), SIGN_IN },
    },
    {
      "1.0.118: a folder you trust",
      "GitHub Copilot CLI 1.0.118.",
      { "ok: copilot version: 1.0.118", TRUSTED:format("1.0.118"), SIGN_IN },
    },
    { "1.0.119: nothing", "GitHub Copilot CLI 1.0.119.", { "ok: copilot version: 1.0.119", SIGN_IN } },
    { "a later one: nothing", "GitHub Copilot CLI 2.0.0.", { "ok: copilot version: 2.0.0", SIGN_IN } },
    { "no version number: nothing", "dev build", { "ok: copilot version: dev build", SIGN_IN } },
  },
})

T["health()"]["tells a version too old for the agent status"]["works"] = function(_, output, want)
  -- The fake prints `output` as `copilot --version` would.
  eq(health_reports({ ('echo "%s"'):format(output) }), want)
end

T["health()"]["says nothing of instruction directories in agents.copilot.env"] = function()
  eq(health_reports({ "echo 1.0.121" }, { [ENV] = "/mine" }, "/editor"), { "ok: copilot version: 1.0.121", SIGN_IN })
end

T["health()"]["warns that duet replaces instruction directories only in the editor's environment"] = function()
  eq(health_reports({ "echo 1.0.121" }, nil, "/editor"), {
    "ok: copilot version: 1.0.121",
    SIGN_IN,
    "warn: COPILOT_CUSTOM_INSTRUCTIONS_DIRS is set in Neovim's environment: duet's own replaces it in the sessions it starts",
  })
end

T["health()"]["says nothing of the editor's instruction directories without a system prompt"] = function()
  eq(
    health_reports({ "echo 1.0.121" }, nil, "/editor", { system_prompt = false }),
    { "ok: copilot version: 1.0.121", SIGN_IN }
  )
end

T["health()"]["runs the version check without tmux's variables, as a session's agent"] = function()
  local before = { vim.env.TMUX, vim.env.TMUX_PANE }
  vim.env.TMUX, vim.env.TMUX_PANE = "/tmp/tmux-1/default,1,0", "%1"
  local reports = health_reports({ 'echo "GitHub Copilot CLI 1.0.${TMUX:+9}${TMUX_PANE:+9}0."' })
  vim.env.TMUX, vim.env.TMUX_PANE = before[1], before[2]
  eq(reports[1], "ok: copilot version: 1.0.0")
end

T["capabilities"] = function()
  local agent = copilot()
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
end

-- Every capture: read_screen gives the input it shows (without the box's `┃` margin) and
-- whether a turn runs, or why the box is not live.
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input without the box's margin: what comes before the `┃` (the
---sidebar), the `┃` and the space after it.
---@param input string
---@return string
local function unmargined(input)
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = row:gsub("^.-\226\148\131", ""):gsub("^ ", "")
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("copilot")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready copilot capture needs a busy line")
    end
    local want = capture.ready
        and {
          ready = true,
          input = unmargined(assert(capture.input, "a ready capture has an input")),
          busy = capture.busy,
        }
      or { ready = false, reason = capture.reason }
    eq(copilot():read_screen(capture.lines), want)
  end
end

-- With 'ambiwidth' "double", the box's glyphs take two columns each: the box is still read.
T["read_screen()"]["the sidebar with 'ambiwidth' double"] = function()
  local capture = captures.get("copilot", "real-1.0.125-sidebar-open")
  local saved = vim.o.ambiwidth
  vim.o.ambiwidth = "double"
  local ok, state = pcall(copilot().read_screen, copilot(), capture.lines)
  vim.o.ambiwidth = saved
  eq(ok, true)
  eq({ state.ready, state.input, state.busy }, { true, "", false })
end

local SIDE = "\226\148\130" -- │
local B = "\226\148\131" -- ┃
local TOP = "\226\149\187" .. ("\226\150\132"):rep(20) -- ╻ and 20 ▄
local EDGE = "\226\149\185" .. ("\226\150\128"):rep(20) -- ╹ and 20 ▀
local IDLE = " Interactive · Manual Approval · / commands"

---A box after `prefix` (the sidebar's, or "") holding `rows` (each `┃ <row>`, a blank one `┃`),
---and the footer `footer` (none when nil).
---@param prefix string
---@param rows string[]
---@param footer? string
---@return string[]
local function box(prefix, rows, footer)
  local lines = { prefix .. TOP }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = prefix .. B .. (row == "" and "" or (" " .. row))
  end
  lines[#lines + 1] = prefix .. EDGE
  if footer then
    lines[#lines + 1] = footer
  end
  return lines
end

---`lines` after `above`.
---@param above string[]
---@param lines string[]
---@return string[]
local function after_rows(above, lines)
  return vim.list_extend(vim.deepcopy(above), lines)
end

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "no lines", lines = {}, want = { reason = "no input box on screen" } },
  {
    name = "a box of one input row",
    lines = box("", { "hi" }, IDLE),
    want = { edge = 3, first = 2, last = 2, sidebar = false },
  },
  {
    name = "a box right of the sidebar, its text before the border",
    lines = box(" a session  " .. SIDE, { "hi", "there" }, "       " .. SIDE .. IDLE),
    want = { edge = 4, first = 2, last = 3, sidebar = true },
  },
  {
    name = "a box right of the sidebar whose text holds `│`, `┃` and their pair",
    lines = box(" a " .. SIDE .. " t" .. B .. " " .. SIDE .. B .. "x " .. SIDE, { "hi" }, "          " .. SIDE .. IDLE),
    want = { edge = 3, first = 2, last = 2, sidebar = true },
  },
  {
    name = "the edge without a top row",
    lines = { B .. " hi", EDGE, IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "the edge right under the top row: no input row",
    lines = { TOP, EDGE, IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a transcript prompt alone (no corners) is no box",
    lines = { " " .. ("▄"):rep(20), "  ❯ an earlier prompt", " " .. ("▀"):rep(20), IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a corner after text other than the sidebar's border is no edge",
    lines = { TOP, B .. " hi", " x" .. EDGE, IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a row with no space after the bar is not the box's",
    lines = { TOP, B .. "x", B .. " hi", EDGE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "the popup's rows above the top row are not the box's",
    lines = after_rows({ B .. " ❯ /add-dir   Allow file access" }, box("", { "/add-dir" }, IDLE)),
    want = { edge = 4, first = 3, last = 3, sidebar = false },
  },
  {
    name = "the sidebar focused",
    lines = box("    " .. SIDE, { "" }, " x close · n new " .. SIDE .. " → focus timeline · ? sidebar help"),
    want = { reason = "the sidebar has focus" },
  },
  {
    name = "the sidebar focused during a turn: its key hints in the footer, no focus timeline",
    lines = box(
      "    " .. SIDE,
      { "" },
      " ↑/↓ · enter open " .. SIDE .. " ◎ Working · 1.8 KiB ctrl+c interrupt"
    ),
    want = { reason = "the sidebar has focus" },
  },
  {
    name = "an unfocused sidebar's session in the footer row is no focus",
    lines = box("    " .. SIDE, { "" }, "  ●  Write 60-Line Sea Poem " .. SIDE .. IDLE),
    want = { edge = 3, first = 2, last = 2, sidebar = true },
  },
  {
    name = "an unfocused sidebar's path row in the footer row is no focus",
    lines = box("    " .. SIDE, { "" }, "     ~/code/sandbox/copilot/runs/…  " .. SIDE .. " ◎ Working"),
    want = { edge = 3, first = 2, last = 2, sidebar = true },
  },
  {
    name = "a permission request",
    lines = {
      SIDE .. " Run it " .. SIDE,
      SIDE .. " Do you want to run this command? " .. SIDE,
      SIDE .. " enter to select · esc to cancel " .. SIDE,
    },
    want = { reason = "a permission request is open" },
  },
  {
    name = "a question",
    lines = { " Copilot needs information.", " Red or blue?", " ↑/↓ select · esc cancel" },
    want = { reason = "a question is open" },
  },
  {
    name = "a boxed dialog: its title",
    lines = {
      "╭" .. ("─"):rep(10) .. "╮",
      SIDE .. " Confirm it " .. SIDE,
      SIDE .. " enter to select · esc to cancel " .. SIDE,
    },
    want = { reason = "a dialog is open: Confirm it" },
  },
  {
    name = "a dialog's hint wrapped over two rows",
    lines = { " Search models", " enter to select · esc  ", " to cancel" },
    want = { reason = "a dialog is open" },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    eq(require("duet.agents.copilot.screen").parse(case.lines), case.want)
  end
end

T["busy()"] = MiniTest.new_set()

local busy_cases = {
  { name = "an idle footer", footer = IDLE, want = false },
  { name = "ctrl+c again to exit", footer = " ctrl+c again to exit", want = false },
  { name = "working", footer = " ● Working ctrl+c interrupt", want = true },
  { name = "Working alone", footer = " ◎ Working", want = true },
  { name = "text typed during a turn", footer = " ● ctrl+c interrupt · ctrl+enter enqueue", want = true },
  { name = "a narrow footer, both busy words cut", footer = " ◉ W ctrl+c in…", want = true },
  { name = "a narrow footer, the spinner glyph alone and …", footer = " ◉ …", want = true },
  { name = "the spinner glyph alone", footer = " ○", want = true },
  {
    name = "Working only in the model label on the right: idle",
    footer = " Interactive · Manual Approval · / commands     Working Model · Standard",
    want = false,
  },
  {
    name = "ctrl+c interrupt only in the model label on the right: idle",
    footer = " ctrl+c again to exit     ctrl+c interrupt model",
    want = false,
  },
  { name = "a glyph in the model label only: idle", footer = " Interactive · / commands     ● Model", want = false },
  { name = "no footer: the edge is the last row", want = nil },
  { name = "a blank row below the edge", footer = "   ", want = nil },
}

for _, case in ipairs(busy_cases) do
  T["busy()"][case.name] = function()
    local lines = box("", { "" }, case.footer)
    local screen = require("duet.agents.copilot.screen")
    eq(screen.busy(lines, screen.parse(lines)), case.want)
  end
end

T["busy()"]["reads the footer right of the sidebar's border"] = function()
  local lines = box("  " .. SIDE, { "" }, " Working on it  " .. SIDE .. " ← use sidebar")
  local screen = require("duet.agents.copilot.screen")
  eq(screen.busy(lines, { edge = 3, first = 2, last = 2, sidebar = true }), false)
end

T["busy()"]["splits the footer at the sidebar's border, its first `│`"] = function()
  local lines = box("  " .. SIDE, { "" }, "                " .. SIDE .. " ● Working " .. SIDE .. " model")
  local screen = require("duet.agents.copilot.screen")
  local parsed = screen.parse(lines)
  eq(parsed.sidebar, true)
  eq(screen.busy(lines, parsed), true)
end

T["read_screen()"]["gives the input right of the sidebar whose text holds `│`, `┃` and their pair"] = function()
  local prefix = " a " .. SIDE .. " t" .. B .. " " .. SIDE .. B .. "x " .. SIDE
  local lines = box(prefix, { "one " .. B .. " two", "" }, "          " .. SIDE .. IDLE)
  eq(copilot():read_screen(lines), { ready = true, input = "one " .. B .. " two\n", busy = false })
end

T["read_screen()"]["is ready, busy from Copilot's part, under an unfocused sidebar's session list"] = MiniTest.new_set({
  parametrize = {
    {
      "a session's title, busy",
      "  ●  Write 60-Line Sea Poem         ",
      " ◎ Working · 1.8 KiB ctrl+c interrupt",
      true,
    },
    {
      "a session's path, idle",
      "     ~/code/sandbox/copilot/runs/…  ",
      " ← use sidebar · → close sidebar",
      false,
    },
  },
})

T["read_screen()"]["is ready, busy from Copilot's part, under an unfocused sidebar's session list"]["works"] = function(
  _,
  side,
  main,
  busy
)
  -- A sidebar row is 36 columns, as in the captures.
  local lines = box("                                    " .. SIDE, { "" }, side .. SIDE .. main)
  eq(copilot():read_screen(lines), { ready = true, input = "", busy = busy })
end

T["read_screen()"]["gives the box's input and busy"] = function()
  local lines = box("", { "one", "", "three" }, " ● Working ctrl+c interrupt")
  eq(copilot():read_screen(lines), { ready = true, input = "one\n\nthree", busy = true })
end

return T
