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

local SKILL = { name = "explain", description = 'Walk "them" through', content = "Do it.\n" }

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
      [PLUGIN .. "/skills/explain/SKILL.md"] = '---\nname: "explain"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n',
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
      [PLUGIN .. "/skills/explain/SKILL.md"] = '---\nname: "explain"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n',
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

-- Read-only side sessions: `--deny-tool=write` last, after the user's args and duet's flags; the
-- rest as the main session's.
local read_only_cases = {
  { name = "nothing else", spec = {}, args = {} },
  {
    name = "after duet's flags and the user's args, even an allow-all",
    spec = { mcp = MCP, skills = { SKILL }, system_prompt = "hi" },
    args = { "--model", "x", "--allow-all-tools", "--allow-tool" },
  },
}

for _, case in ipairs(read_only_cases) do
  T["launch()"]["read-only: " .. case.name] = function()
    require("duet.config").setup({ agents = { copilot = { args = case.args } } })
    local main = copilot():launch(spec(case.spec))
    eq(vim.list_contains(main.argv, "--deny-tool=write"), false)
    local side = copilot():launch(spec(vim.tbl_extend("force", case.spec, { read_only = true })))
    eq(side.argv, vim.list_extend(vim.deepcopy(main.argv), { "--deny-tool=write" }))
    eq({ side.env, side.files, side.fork_off }, { main.env, main.files, nil })
  end
end

-- A side session leaves out the user's flags that pick a session or its id; a main one keeps them.
local side_cases = {
  {
    name = "switches and value flags",
    args = { "--continue", "--model", "x", "--session-id", "s9", "--allow-all-tools" },
    side = { "--model", "x", "--allow-all-tools" },
  },
  {
    name = "an optional value, taken or not",
    args = { "--resume", "abc", "-r", "--model", "x", "--connect", "--resume=abc", "--connect=c1" },
    side = { "--model", "x" },
  },
  { name = "from a --, kept", args = { "--continue", "--", "--continue" }, side = { "--", "--continue" } },
}

for _, case in ipairs(side_cases) do
  T["launch()"]["a side session: " .. case.name] = function()
    require("duet.config").setup({ agents = { copilot = { args = case.args } } })
    eq(copilot():launch(spec({ side = true })).argv, vim.list_extend({ "copilot" }, case.side))
    -- A fork it cannot make changes nothing.
    eq(copilot():launch(spec({ side = true, fork = "c1" })).argv, vim.list_extend({ "copilot" }, case.side))
    eq(copilot():launch(spec({ side = false })).argv, vim.list_extend({ "copilot" }, case.args))
  end
end

-- A restart resumes the project's session by id (`--resume=<id>`, after the user's args) in place
-- of their --continue; without it, their args as they are.
local restart_cases = {
  { name = "--continue: by id", args = { "--continue", "--model", "x" }, argv = { "--model", "x", "--resume=c1" } },
  { name = "no --continue: as they are", args = { "--model", "x", "--resume" }, argv = { "--model", "x", "--resume" } },
  { name = "after --: as they are", args = { "--", "--continue" }, argv = { "--", "--continue" } },
  {
    name = "--continue before --: by id, before it",
    args = { "--continue", "--", "x" },
    argv = { "--resume=c1", "--", "x" },
  },
}

for _, case in ipairs(restart_cases) do
  T["launch()"]["a restart: " .. case.name] = function()
    require("duet.config").setup({ agents = { copilot = { args = case.args } } })
    eq(copilot():launch(spec({ resume = "c1" })).argv, vim.list_extend({ "copilot" }, case.argv))
    eq(copilot():launch(spec({})).argv, vim.list_extend({ "copilot" }, case.args))
  end
end

T["launch()"]["gets read-only but no fork from duet.launch, its capabilities"] = function()
  local launch = require("duet.launch")
  local options = assert(launch.options(copilot(), "s1", "/work"))
  options.fork, options.read_only = "c1", true
  local s = launch.spec(copilot(), options)
  eq({ s.fork, s.read_only }, { nil, true })
end

T["launch()"]["gets what duet.launch offers a copilot session"] = function()
  local launch = require("duet.launch")
  local s = launch.spec(copilot(), assert(launch.options(copilot(), "s1", "/work")))
  local events = vim.tbl_map(function(spec_hook)
    return spec_hook.name .. " " .. spec_hook.event
  end, s.hooks or {})
  eq(events, {
    "plan_review PreToolUse",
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
  eq(names, { "explain" })
  local plan = copilot():launch(s)
  local by_path = files(plan)
  local mcp = vim.json.decode(by_path[vim.fs.joinpath(s.run_dir, "mcp.json")]).mcpServers.duet
  eq(vim.list_extend({ mcp.command }, mcp.args), s.mcp.command)
  eq(mcp.timeout, s.tool_timeout_ms)
  eq(mcp.env, s.mcp.env)
  local prompt = vim.fs.joinpath(s.run_dir, "instructions/.github/instructions/duet.instructions.md")
  eq(by_path[prompt], require("duet.agents.copilot").instructions_file(s.system_prompt))
  eq(plan.env[ENV], vim.fs.joinpath(s.run_dir, "instructions"))
  eq(by_path[vim.fs.joinpath(s.run_dir, "plugin/skills/explain/SKILL.md")] ~= nil, true)
  local hooks = vim.json.decode(by_path[vim.fs.joinpath(s.run_dir, "plugin/hooks.json")])
  eq(hooks.version, 1)
  local stop = hooks.hooks.Stop[1]
  eq(vim.endswith(stop.bash, "hook.lua status"), true)
  eq(stop.timeoutSec, s.hooks[3].timeout_s)
  eq(stop.env, s.mcp.env)
  -- The plan hook: on exit_plan_mode, plan.timeout as its timeout.
  local pre = hooks.hooks.PreToolUse
  eq(#pre, 1)
  eq(vim.endswith(pre[1].bash, "hook.lua plan_review"), true)
  eq({ pre[1].matcher, pre[1].timeoutSec }, { "exit_plan_mode", require("duet.config").get().plan.timeout })
  eq(pre[1].env, s.mcp.env)
  local plugin_dirs = vim.tbl_filter(function(word)
    return word == "--plugin-dir"
  end, plan.argv)
  eq(#plugin_dirs, 1)
end

-- The plan hook of the spec: duet's hook bridge on exit_plan_mode, plan.timeout as its timeout.
local PLAN_CMD = { "/bin/nvim", "-l", "/p/hook.lua", "plan_review" }
local PLAN_HOOK = {
  name = "plan_review",
  event = "PreToolUse",
  matcher = "exit_plan_mode",
  command = PLAN_CMD,
  timeout_s = 3600,
}

---The events of the plugin's hooks.json that launch() writes for a spec of the plan hook and a
---status hook (Stop) at `version`, each with its matcher; nil without a hooks.json.
---@param version? string
---@return table<string, string[]>|nil
local function hook_events_at(version)
  local plan = copilot():launch(spec({ version = version, hooks = { PLAN_HOOK, hook("Stop") } }))
  local content = files(plan)[HOOKS_FILE]
  if not content then
    eq(vim.tbl_contains(plan.argv, "--plugin-dir"), false)
    return nil
  end
  local out = {}
  for event, entries in pairs(vim.json.decode(content).hooks) do
    out[event] = vim.tbl_map(function(entry)
      return entry.matcher or ""
    end, entries)
  end
  return out
end

local BOTH = { PreToolUse = { "exit_plan_mode" }, Stop = { "" } }

T["launch()"]["gates the plan and status hooks on spec.version"] = MiniTest.new_set({
  parametrize = {
    { "unknown version: both", vim.NIL, BOTH },
    { "a version that does not parse: both", "dev build", BOTH },
    { "1.0.36: both", "GitHub Copilot CLI 1.0.36.\nRun 'copilot version' to check for updates.", BOTH },
    { "1.0.127: both", "GitHub Copilot CLI 1.0.127.", BOTH },
    { "1.0.35: status only", "GitHub Copilot CLI 1.0.35.", { Stop = { "" } } },
    { "1.0.21: status only", "GitHub Copilot CLI 1.0.21.", { Stop = { "" } } },
    { "1.0.20: none, no plugin", "GitHub Copilot CLI 1.0.20.", vim.NIL },
  },
})

T["launch()"]["gates the plan and status hooks on spec.version"]["works"] = function(_, version, want)
  eq(hook_events_at(version ~= vim.NIL and version or nil), want ~= vim.NIL and want or nil)
end

T["launch()"]["writes the plan hook: PreToolUse, matcher exit_plan_mode, timeoutSec, duet's env"] = function()
  local plan = copilot():launch(spec({ mcp = MCP, hooks = { PLAN_HOOK } }))
  eq(vim.json.decode(files(plan)[HOOKS_FILE]), {
    version = 1,
    hooks = {
      PreToolUse = {
        {
          type = "command",
          bash = "/bin/nvim -l /p/hook.lua plan_review",
          matcher = "exit_plan_mode",
          timeoutSec = 3600,
          env = { NVIM = "/s.sock" },
        },
      },
    },
  })
end

T["launch()"]["keeps the skills' plugin when the version gates every hook out"] = function()
  local plan = copilot():launch(spec({ version = "1.0.20", skills = { SKILL }, hooks = { PLAN_HOOK, hook("Stop") } }))
  eq(plan.argv, { "copilot", "--plugin-dir", PLUGIN })
  eq(files(plan)[HOOKS_FILE], nil)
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

-- The id, and whether the session has had no turn: a SessionStart of a "startup" or "new" source.
T["read_conversation()"] = MiniTest.new_set({
  parametrize = {
    { "session_id", { session_id = "s-1", hook_event_name = "Stop" }, { "s-1", false } },
    -- A Notification, which can come before any prompt, says nothing about a turn.
    { "a notification's sessionId", { sessionId = "s-2", hook_event_name = "Notification" }, { "s-2", nil } },
    { "a notification, camelCase", { sessionId = "s-2", hookEventName = "Notification" }, { "s-2", nil } },
    { "session_id first", { session_id = "s-1", sessionId = "s-2" }, { "s-1", false } },
    { "an empty session_id: sessionId", { session_id = "", sessionId = "s-2" }, { "s-2", false } },
    {
      "a new session's start: empty",
      { session_id = "s-1", hook_event_name = "SessionStart", source = "new" },
      { "s-1", true },
    },
    {
      "a startup's start: empty",
      { session_id = "s-1", hookEventName = "SessionStart", source = "startup" },
      { "s-1", true },
    },
    { "a start without a source", { session_id = "s-1", hookEventName = "SessionStart" }, { "s-1", false } },
    {
      "a start of another source",
      { session_id = "s-1", hook_event_name = "SessionStart", source = "clear" },
      { "s-1", false },
    },
    {
      "a resumed session's start",
      { session_id = "s-1", hook_event_name = "SessionStart", source = "resume" },
      { "s-1", false },
    },
    { "none", { hook_event_name = "Stop" }, { nil, nil } },
    { "not a string", { session_id = 42 }, { nil, nil } },
    { "null", vim.NIL, { nil, nil } },
  },
})

T["read_conversation()"]["works"] = function(_, input, want)
  eq({ copilot():read_conversation(input) }, want)
end

-- What Copilot CLI gives a PreToolUse hook of exit_plan_mode (the PascalCase event's
-- snake_case input), with `extra` over it.
local function plan_payload(extra)
  return vim.tbl_extend("force", {
    hook_event_name = "PreToolUse",
    session_id = "0f6c2a1e-7b1d-4a8e-9a43-1c2d3e4f5a6b",
    timestamp = "2026-12-16T10:00:00.000Z",
    cwd = "/work",
    tool_name = "exit_plan_mode",
    tool_input = { summary = "1. Read\n2. Write", actions = { "autopilot", "interactive" } },
  }, extra or {})
end

local PLAN_ID = "0f6c2a1e-7b1d-4a8e-9a43-1c2d3e4f5a6b"

T["read_plan()"] = MiniTest.new_set({
  parametrize = {
    {
      "exit_plan_mode: plan.md of the session's state in the agent's COPILOT_HOME",
      plan_payload(),
      { COPILOT_HOME = "/agent-home" },
      "/editor-home",
      { { path = "/agent-home/session-state/" .. PLAN_ID .. "/plan.md" } },
    },
    {
      "the editor's COPILOT_HOME without the agent's",
      plan_payload(),
      {},
      "/editor-home",
      { { path = "/editor-home/session-state/" .. PLAN_ID .. "/plan.md" } },
    },
    {
      "a blank COPILOT_HOME of the agent's: the editor's",
      plan_payload(),
      { COPILOT_HOME = " " },
      "/editor-home",
      { { path = "/editor-home/session-state/" .. PLAN_ID .. "/plan.md" } },
    },
    {
      "camelCase toolName and sessionId",
      { hookEventName = "preToolUse", toolName = "exit_plan_mode", sessionId = "s-1", toolArgs = "{}" },
      {},
      "/h",
      { { path = "/h/session-state/s-1/plan.md" } },
    },
    {
      "another tool: no plan",
      plan_payload({ tool_name = "bash" }),
      {},
      "/h",
      { nil, 'plan: not exit_plan_mode but "bash"' },
    },
    {
      "no tool: no plan",
      plan_payload({ tool_name = vim.NIL }),
      {},
      "/h",
      { nil, "plan: not exit_plan_mode but nil" },
    },
    {
      "a session id with a slash: no plan",
      plan_payload({ session_id = "../x" }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    {
      "a session id of a path: no plan",
      plan_payload({ session_id = "a/b" }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    {
      "a session id of dots: no plan",
      plan_payload({ session_id = ".." }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    {
      "a backslash: no plan",
      plan_payload({ session_id = "a\\b" }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    {
      "an empty session id: no plan",
      plan_payload({ session_id = "" }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    {
      "no session id: no plan",
      plan_payload({ session_id = vim.NIL }),
      {},
      "/h",
      { nil, "plan: no valid session id in the payload" },
    },
    { "not a table: no plan", "x", {}, "/h", { nil, "plan: the payload is not an object" } },
  },
})

T["read_plan()"]["works"] = function(_, input, env, editor, want)
  require("duet.config").setup({ agents = { copilot = { env = env } } })
  local before = vim.env.COPILOT_HOME
  vim.env.COPILOT_HOME = editor
  local got = { copilot():read_plan(input) }
  local wrapped = { require("duet.agents").read_plan(copilot(), input) }
  vim.env.COPILOT_HOME = before
  eq(got, want)
  -- Through duet.agents, as plan.lua calls it.
  eq(wrapped[1], want[1])
end

T["read_plan()"]["defaults to ~/.copilot"] = function()
  local before = vim.env.COPILOT_HOME
  vim.env.COPILOT_HOME = nil
  local plan = copilot():read_plan(plan_payload())
  vim.env.COPILOT_HOME = before
  eq(plan, { path = vim.fs.joinpath(vim.uv.os_homedir(), ".copilot", "session-state", PLAN_ID, "plan.md") })
end

T["plan_decision()"] = MiniTest.new_set({
  parametrize = {
    { "nil: no decision", {}, { exit_code = 0 } },
    {
      "allow: Copilot's flat format",
      { decision = "allow", reason = "The user approved the plan in duet." },
      { permissionDecision = "allow", permissionDecisionReason = "The user approved the plan in duet." },
    },
    {
      "deny with a reason",
      { decision = "deny", reason = "## plan.md:4 ( )\nwhich parser?\n" },
      { permissionDecision = "deny", permissionDecisionReason = "## plan.md:4 ( )\nwhich parser?\n" },
    },
  },
})

T["plan_decision()"]["works"] = function(_, args, want)
  local decision, reason = args.decision, args.reason
  for _, result in ipairs({
    copilot():plan_decision(decision, reason),
    require("duet.agents").plan_decision(copilot(), decision, reason, plan_payload()),
  }) do
    eq(result.exit_code, 0)
    if decision then
      eq(vim.json.decode(result.stdout), want)
      eq(result.stdout:find("\n", 1, true), nil)
    else
      eq(result, want)
    end
  end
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

T["parse_version() past a notice line"] = MiniTest.new_set({
  parametrize = {
    { "an older number, with the prefix", "Update available: node 0.5.1\nGitHub Copilot CLI 1.0.114.\n" },
    { "a newer number, with the prefix", "Now using node v22.1.0\nGitHub Copilot CLI 1.0.114.\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n1.0.114\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\nv1.0.114.\n" },
  },
})

T["parse_version() past a notice line"]["works"] = function(_, output)
  eq(require("duet.agents.copilot").parse_version(output), "1.0.114")
end

T["launch()"]["a notice before the version leaves the plan as it is"] = MiniTest.new_set({
  parametrize = {
    { "an older number", "Update available: node 0.5.1\n", "GitHub Copilot CLI 1.0.36.\n" },
    { "a newer number", "Now using node v22.1.0\n", "GitHub Copilot CLI 1.0.20.\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n", "1.0.36\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\n", "1.0.20\n" },
  },
})

T["launch()"]["a notice before the version leaves the plan as it is"]["works"] = function(_, notice, version)
  local hooks = { PLAN_HOOK, hook("Stop") }
  eq(
    copilot():launch(spec({ version = notice .. version, hooks = hooks })),
    copilot():launch(spec({ version = version, hooks = hooks }))
  )
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`, the editor's COPILOT_HOME an empty directory; give its reports as "<kind>: <message>".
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
  local before, home = vim.env[ENV], vim.env.COPILOT_HOME
  vim.env[ENV], vim.env.COPILOT_HOME = editor, dir .. "/home"
  local ok, err = pcall(copilot().health, copilot())
  vim.env[ENV], vim.env.COPILOT_HOME = before, home
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports
end

local SIGN_IN =
  "info: copilot sign-in not checked: sign in with `copilot login` or `/login` before you use it from duet"
local PLAN_OK = "ok: plan review: no other exit_plan_mode hook found"

T["health()"]["reports the version, with the adapter's env"] = function()
  eq(
    health_reports({ 'echo "GitHub Copilot CLI $FAKE_VERSION."' }, { FAKE_VERSION = "1.0.119" }),
    { "ok: copilot version: 1.0.119", SIGN_IN, PLAN_OK }
  )
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 3)
  eq(reports[1]:find("^warn: .*/copilot %-%-version exited with 3: boom$") ~= nil, true)
end

local OLD = "warn: copilot %s reports no agent status: it needs 1.0.21 (1.0.119 in a folder you have not trusted)"
local TRUSTED = "info: copilot %s reports the agent status only in a folder you trust: in another it needs 1.0.119"
local TRUSTED_PLAN =
  "info: copilot %s reports the agent status and reviews plans only in a folder you trust: in another it needs 1.0.119"
local NO_PLAN = "warn: copilot %s has no plan review: it needs 1.0.36"

T["health()"]["tells a version too old for the agent status or plan review"] = MiniTest.new_set({
  parametrize = {
    {
      "before 1.0.21: warns of both",
      "GitHub Copilot CLI 1.0.20.",
      { "ok: copilot version: 1.0.20", OLD:format("1.0.20"), NO_PLAN:format("1.0.20"), SIGN_IN },
    },
    {
      "a prerelease before it: warns of both",
      "GitHub Copilot CLI 1.0.10-1.",
      { "ok: copilot version: 1.0.10-1", OLD:format("1.0.10-1"), NO_PLAN:format("1.0.10-1"), SIGN_IN },
    },
    {
      "1.0.21: a folder you trust, no plan review",
      "GitHub Copilot CLI 1.0.21.",
      { "ok: copilot version: 1.0.21", TRUSTED:format("1.0.21"), NO_PLAN:format("1.0.21"), SIGN_IN },
    },
    {
      "1.0.35: no plan review",
      "GitHub Copilot CLI 1.0.35.",
      { "ok: copilot version: 1.0.35", TRUSTED:format("1.0.35"), NO_PLAN:format("1.0.35"), SIGN_IN },
    },
    {
      "1.0.36: a folder you trust, plan review",
      "GitHub Copilot CLI 1.0.36.",
      { "ok: copilot version: 1.0.36", TRUSTED_PLAN:format("1.0.36"), SIGN_IN, PLAN_OK },
    },
    {
      "1.0.118: a folder you trust",
      "GitHub Copilot CLI 1.0.118.",
      { "ok: copilot version: 1.0.118", TRUSTED_PLAN:format("1.0.118"), SIGN_IN, PLAN_OK },
    },
    { "1.0.119: nothing", "GitHub Copilot CLI 1.0.119.", { "ok: copilot version: 1.0.119", SIGN_IN, PLAN_OK } },
    { "a later one: nothing", "GitHub Copilot CLI 2.0.0.", { "ok: copilot version: 2.0.0", SIGN_IN, PLAN_OK } },
    { "no version number: nothing", "dev build", { "ok: copilot version: dev build", SIGN_IN, PLAN_OK } },
  },
})

T["health()"]["tells a version too old for the agent status or plan review"]["works"] = function(_, output, want)
  -- The fake prints `output` as `copilot --version` would.
  eq(health_reports({ ('echo "%s"'):format(output) }), want)
end

T["health()"]["says nothing of plan review with plan.enabled = false"] = function()
  eq(
    health_reports({ 'echo "GitHub Copilot CLI 1.0.30."' }, nil, nil, { plan = { enabled = false } }),
    { "ok: copilot version: 1.0.30", TRUSTED:format("1.0.30"), SIGN_IN }
  )
end

T["health()"]["says nothing of instruction directories in agents.copilot.env"] = function()
  eq(
    health_reports({ "echo 1.0.121" }, { [ENV] = "/mine" }, "/editor"),
    { "ok: copilot version: 1.0.121", SIGN_IN, PLAN_OK }
  )
end

T["health()"]["warns that duet replaces instruction directories only in the editor's environment"] = function()
  eq(health_reports({ "echo 1.0.121" }, nil, "/editor"), {
    "ok: copilot version: 1.0.121",
    SIGN_IN,
    "warn: COPILOT_CUSTOM_INSTRUCTIONS_DIRS is set in Neovim's environment: duet's own replaces it in the sessions it starts",
    PLAN_OK,
  })
end

T["health()"]["says nothing of the editor's instruction directories without a system prompt"] = function()
  eq(
    health_reports({ "echo 1.0.121" }, nil, "/editor", { system_prompt = false }),
    { "ok: copilot version: 1.0.121", SIGN_IN, PLAN_OK }
  )
end

---Write `value` as JSON to `path`, making its directory.
---@param path string
---@param value any
local function write_json(path, value)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ type(value) == "string" and value or vim.json.encode(value) }, path)
end

---A Copilot hooks file with one PreToolUse entry of `matcher` running `bash`.
---@param matcher? string
---@param bash string
---@return table
local function hooks_file(matcher, bash)
  return { version = 1, hooks = { preToolUse = { { type = "command", bash = bash, matcher = matcher } } } }
end

T["health()"]["reports other exit_plan_mode hooks of the user's hooks dir and installed plugins"] = function()
  local home = vim.fn.tempname()
  write_json(home .. "/hooks/mine.json", hooks_file("exit_plan_mode", "my-plan-review"))
  write_json(home .. "/hooks/other.json", hooks_file("bash", "lint"))
  write_json(home .. "/hooks/broken.json", "{ nope")
  write_json(home .. "/installed-plugins/market/plannotator/hooks.json", hooks_file(nil, "plannotator"))
  write_json(home .. "/installed-plugins/market/x/hooks/hooks.json", hooks_file("exit_plan_mode|bash", "x-review"))
  local reports = health_reports({ "echo 1.0.127" }, { COPILOT_HOME = home })
  vim.fn.delete(home, "rf")
  local shown = vim.fn.fnamemodify(home, ":~")
  -- The JSON decoder's message follows.
  local broken = ("warn: cannot read %s/hooks/broken.json: "):format(shown)
  eq(vim.startswith(reports[3], broken), true)
  eq(vim.list_slice(reports, 4), {
    ('warn: %s/hooks/mine.json: preToolUse hook "exit_plan_mode": my-plan-review runs with duet\'s plan review, and either one can send Copilot back to planning'):format(
      shown
    ),
    ('info: %s/installed-plugins/market/plannotator/hooks.json: preToolUse hook "": plannotator runs for every tool, exit_plan_mode too: a deny from it wins over duet\'s plan review'):format(
      shown
    ),
    ('warn: %s/installed-plugins/market/x/hooks/hooks.json: preToolUse hook "exit_plan_mode|bash": x-review runs with duet\'s plan review, and either one can send Copilot back to planning'):format(
      shown
    ),
  })
end

T["health()"]["reports an exit_plan_mode hook of the project's .github/hooks"] = function()
  local project = vim.fn.tempname()
  write_json(project .. "/.github/hooks/plan.json", {
    version = 1,
    hooks = { PreToolUse = { { type = "command", bash = "team-review", matcher = "exit_plan_mode" } } },
  })
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(project)
  local ok, reports = pcall(health_reports, { "echo 1.0.127" })
  vim.fn.chdir(cwd)
  vim.fn.delete(project, "rf")
  eq(ok, true)
  eq(#reports, 3)
  eq(
    vim.endswith(
      reports[3],
      '/.github/hooks/plan.json: PreToolUse hook "exit_plan_mode": team-review runs with duet\'s plan review, and either one can send Copilot back to planning'
    ),
    true
  )
  eq(vim.startswith(reports[3], "warn: "), true)
end

T["plan_hook_conflicts()"] = MiniTest.new_set({
  parametrize = {
    { "not a table", "x", {} },
    { "no hooks", { version = 1 }, {} },
    { "another event", { hooks = { postToolUse = { { bash = "a" } } } }, {} },
    {
      "the tool by name",
      hooks_file("exit_plan_mode", "a"),
      { { level = "warn", text = 'preToolUse hook "exit_plan_mode": a runs with duet\'s plan review' } },
    },
    {
      "one of several names",
      hooks_file("bash|exit_plan_mode", "a"),
      { { level = "warn", text = 'preToolUse hook "bash|exit_plan_mode": a runs with duet\'s plan review' } },
    },
    -- Copilot reads a matcher as a regex: a comma separates nothing, so this one matches no tool.
    { "names with a comma", hooks_file("bash,exit_plan_mode", "a"), {} },
    -- Copilot's regex must match the whole name.
    { "a regex that matches part of it", hooks_file("plan.*", "a"), {} },
    { "another tool", hooks_file("bash|edit", "a"), {} },
    {
      "a regex that matches it",
      hooks_file("exit_.*", "a"),
      { { level = "warn", text = 'preToolUse hook "exit_.*": a runs with duet\'s plan review' } },
    },
    { "a regex that does not", hooks_file("^bash$", "a"), {} },
    {
      "every tool: no matcher",
      hooks_file(nil, "a"),
      {
        {
          level = "info",
          text = 'preToolUse hook "": a runs for every tool, exit_plan_mode too: a deny from it wins over duet\'s plan review',
        },
      },
    },
    {
      "every tool: *",
      hooks_file("*", "a"),
      {
        {
          level = "info",
          text = 'preToolUse hook "*": a runs for every tool, exit_plan_mode too: a deny from it wins over duet\'s plan review',
        },
      },
    },
    {
      "a matcher Vim cannot compile",
      hooks_file("exit(", "a"),
      {
        {
          level = "info",
          text = 'preToolUse hook "exit(": a has a matcher duet cannot check: if it matches exit_plan_mode, it runs with duet\'s plan review',
        },
      },
    },
    {
      "PascalCase, a powershell command",
      { hooks = { PreToolUse = { { type = "command", powershell = "p.ps1", matcher = "exit_plan_mode" } } } },
      { { level = "warn", text = 'PreToolUse hook "exit_plan_mode": p.ps1 runs with duet\'s plan review' } },
    },
  },
})

T["plan_hook_conflicts()"]["works"] = function(_, config, want)
  eq(require("duet.agents.copilot").plan_hook_conflicts(config), want)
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
