local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local RUN = "/run/duet/s1"
local MCP_PATH = RUN .. "/mcp.json"
local SETTINGS_PATH = RUN .. "/settings.json"

local function claude()
  return assert(require("duet.agents").get("claude"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

---Decode the plan's files so tests don't depend on JSON key order.
local function decoded_files(plan)
  local files = {}
  for _, file in ipairs(plan.files) do
    files[file.path] = vim.json.decode(file.content, { luanil = { object = true, array = true } })
  end
  return files
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local function mcp_json(env)
  return {
    mcpServers = {
      duet = { type = "stdio", command = "/bin/nvim", args = { "-l", "/p/bridge/mcp.lua" }, env = env },
    },
  }
end

local function settings_json(command, timeout)
  return {
    hooks = {
      PreToolUse = {
        { matcher = "ExitPlanMode", hooks = { { type = "command", command = command, timeout = timeout } } },
      },
    },
  }
end

local HOOK = {
  name = "plan_review",
  event = "PreToolUse",
  matcher = "ExitPlanMode",
  command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "plan_review" },
}
local HOOK_CMD = "/bin/nvim -l /p/bridge/hook.lua plan_review"

T["launch()"] = MiniTest.new_set()

-- What every session's env sets: prompt suggestions off (see "prompt suggestions" below).
local SUGGESTIONS_OFF = { CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION = "false" }

---`env` with what every session's env sets.
---@param env table<string, string>
---@return table<string, string>
local function with_defaults(env)
  return vim.tbl_extend("force", SUGGESTIONS_OFF, env)
end

local launch_cases = {
  {
    name = "minimal spec",
    spec = {},
    argv = { "claude" },
    env = {},
    files = {},
  },
  {
    name = "mcp server",
    spec = { mcp = MCP },
    argv = { "claude", "--mcp-config", MCP_PATH },
    env = {},
    files = { [MCP_PATH] = mcp_json({ NVIM = "/s.sock" }) },
  },
  {
    name = "plan hook with the default timeout",
    spec = { hooks = { HOOK } },
    argv = { "claude", "--settings", SETTINGS_PATH },
    env = {},
    files = { [SETTINGS_PATH] = settings_json(HOOK_CMD, 3600) },
  },
  {
    name = "plan hook with a timeout",
    spec = { hooks = { vim.tbl_extend("force", HOOK, { timeout_s = 120 }) } },
    argv = { "claude", "--settings", SETTINGS_PATH },
    env = {},
    files = { [SETTINGS_PATH] = settings_json(HOOK_CMD, 120) },
  },
  -- #751: after the user's args, so the fork wins over their --continue; before duet's other flags.
  {
    name = "a fork, read-only",
    opts = { args = { "--continue", "--allowedTools", "Edit", "Write" } },
    spec = { fork = "c1", read_only = true, mcp = MCP },
    argv = vim.list_extend(
      { "claude", "--continue", "--allowedTools", "Edit", "Write", "--resume", "c1", "--fork-session" },
      { "--disallowedTools", "Edit(//**)", "--mcp-config", MCP_PATH }
    ),
    env = {},
    files = { [MCP_PATH] = mcp_json({ NVIM = "/s.sock" }) },
  },
  -- A side session leaves out the user's flags that pick a conversation or its id.
  {
    name = "a side session, fresh: without the user's flags that pick a conversation",
    opts = { args = { "-c", "--resume", "abc", "--model", "x", "--session-id", "u1", "-r", "--verbose" } },
    spec = { side = true },
    argv = { "claude", "--model", "x", "--verbose" },
    env = {},
    files = {},
  },
  {
    name = "a side fork: without the user's flags, then duet's",
    opts = {
      args = {
        "--continue",
        "--fork-session",
        "--from-pr",
        "--teleport=t",
        "--resume=abc",
        "--cloud",
        "s1",
        "--model",
        "x",
      },
    },
    spec = { side = true, fork = "c1" },
    argv = { "claude", "--model", "x", "--resume", "c1", "--fork-session" },
    env = {},
    files = {},
  },
  {
    name = "a main session keeps the user's flags that pick a conversation",
    opts = { args = { "--continue", "--resume", "abc", "--session-id", "u1" } },
    spec = { side = false },
    argv = { "claude", "--continue", "--resume", "abc", "--session-id", "u1" },
    env = {},
    files = {},
  },
  -- A restart resumes the project's conversation by id in place of the user's --continue.
  {
    name = "a restart with --continue: resumes the conversation by id, after the user's args",
    opts = { args = { "--model", "x", "--continue", "-c" } },
    spec = { resume = "c1", mcp = MCP },
    argv = { "claude", "--model", "x", "--resume", "c1", "--mcp-config", MCP_PATH },
    env = {},
    files = { [MCP_PATH] = mcp_json({ NVIM = "/s.sock" }) },
  },
  {
    name = "a restart with -c before --: resumes by id before it",
    opts = { args = { "-c", "--", "x" } },
    spec = { resume = "c1" },
    argv = { "claude", "--resume", "c1", "--", "x" },
    env = {},
    files = {},
  },
  {
    name = "a restart without --continue: the user's args as they are",
    opts = { args = { "--model", "x", "--resume", "--", "-c" } },
    spec = { resume = "c1" },
    argv = { "claude", "--model", "x", "--resume", "--", "-c" },
    env = {},
    files = {},
  },
  {
    name = "--continue without a conversation to resume: kept",
    opts = { args = { "--continue" } },
    spec = {},
    argv = { "claude", "--continue" },
    env = {},
    files = {},
  },
  {
    name = "read-only, fresh",
    spec = { read_only = true },
    argv = { "claude", "--disallowedTools", "Edit(//**)" },
    env = {},
    files = {},
  },
  -- Claude Code takes only the last --settings: the user's own file stays, duet's is left out.
  {
    name = "user args with --settings: no plan hook",
    opts = { args = { "--settings", "/mine.json" } },
    spec = { mcp = MCP, hooks = { HOOK } },
    argv = { "claude", "--settings", "/mine.json", "--mcp-config", MCP_PATH },
    env = {},
    files = { [MCP_PATH] = mcp_json({ NVIM = "/s.sock" }) },
  },
  {
    name = "user args with --settings=: no plan hook",
    opts = { args = { "--settings=/mine.json" } },
    spec = { hooks = { HOOK } },
    argv = { "claude", "--settings=/mine.json" },
    env = {},
    files = {},
  },
  {
    name = "a cmd with --settings (a wrapper): no plan hook",
    opts = { cmd = { "claude", "--settings", "/wrap.json" } },
    spec = { hooks = { HOOK } },
    argv = { "claude", "--settings", "/wrap.json" },
    env = {},
    files = {},
  },
  {
    name = "user args with another flag: the plan hook",
    opts = { args = { "--settings-extra", "x" } },
    spec = { hooks = { HOOK } },
    argv = { "claude", "--settings-extra", "x", "--settings", SETTINGS_PATH },
    env = {},
    files = { [SETTINGS_PATH] = settings_json(HOOK_CMD, 3600) },
  },
  {
    name = "empty hooks table",
    spec = { hooks = {} },
    argv = { "claude" },
    env = {},
    files = {},
  },
  {
    name = "system prompt",
    spec = { system_prompt = "Use duet.\nCall open_file." },
    argv = { "claude", "--append-system-prompt", "Use duet.\nCall open_file." },
    env = {},
    files = {},
  },
  {
    name = "tool timeout",
    spec = { tool_timeout_ms = 3600000 },
    argv = { "claude" },
    env = { MCP_TOOL_TIMEOUT = "3600000", CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "3600000" },
    files = {},
  },
  {
    name = "a large tool timeout, in digits",
    spec = { tool_timeout_ms = 1e15 },
    argv = { "claude" },
    env = {
      MCP_TOOL_TIMEOUT = "1000000000000000",
      CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "1000000000000000",
    },
    files = {},
  },
  {
    name = "everything, with user args after cmd and before duet's flags",
    opts = { args = { "--model", "opus" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, hooks = { HOOK }, system_prompt = "hi", tool_timeout_ms = 1000 },
    argv = {
      "claude",
      "--model",
      "opus",
      "--mcp-config",
      MCP_PATH,
      "--settings",
      SETTINGS_PATH,
      "--append-system-prompt",
      "hi",
    },
    env = { MCP_TOOL_TIMEOUT = "1000", CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "1000", EXTRA = "1" },
    files = { [MCP_PATH] = mcp_json({ NVIM = "/s.sock" }), [SETTINGS_PATH] = settings_json(HOOK_CMD, 3600) },
  },
}

---The plan's env without the outer session's variables it unsets.
local function set_env(env)
  return vim
    .iter(env)
    :filter(function(_, value)
      return value ~= vim.NIL
    end)
    :fold({}, function(acc, name, value)
      acc[name] = value
      return acc
    end)
end

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { claude = case.opts } })
    local plan = claude():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(set_env(plan.env), with_defaults(case.env))
    eq(decoded_files(plan), case.files)
  end
end

---The names the plan's env unsets, sorted.
local function unset_env(env)
  local names = vim
    .iter(env)
    :filter(function(_, value)
      return value == vim.NIL
    end)
    :map(function(name)
      return name
    end)
    :totable()
  table.sort(names)
  return names
end

T["launch()"]["session variables"] = MiniTest.new_set()

local session_env_cases = {
  {
    name = "are all unset",
    set = { MCP_TOOL_TIMEOUT = "1000", CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "1000" },
    kept = {},
  },
  {
    name = "are kept where the user sets them in agents.claude.env",
    opts = { env = { CLAUDECODE = "1", CLAUDE_PID = "42" } },
    set = { MCP_TOOL_TIMEOUT = "1000", CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "1000", CLAUDECODE = "1", CLAUDE_PID = "42" },
    kept = { CLAUDECODE = true, CLAUDE_PID = true },
  },
  {
    name = "leave the user's configuration variables",
    opts = { env = { CLAUDE_CONFIG_DIR = "/cfg", CLAUDE_CODE_USE_BEDROCK = "1" } },
    set = {
      MCP_TOOL_TIMEOUT = "1000",
      CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "1000",
      CLAUDE_CONFIG_DIR = "/cfg",
      CLAUDE_CODE_USE_BEDROCK = "1",
    },
    kept = {},
  },
}

for _, case in ipairs(session_env_cases) do
  T["launch()"]["session variables"][case.name] = function()
    require("duet.config").setup({ agents = { claude = case.opts } })
    local plan = claude():launch(spec({ tool_timeout_ms = 1000 }))
    eq(set_env(plan.env), with_defaults(case.set))
    local want = vim.tbl_filter(function(name)
      return not case.kept[name]
    end, require("duet.agents.claude").SESSION_ENV)
    table.sort(want)
    eq(unset_env(plan.env), want)
  end
end

T["launch()"]["session variables"]["are the ones Claude Code sets, not its configuration"] = function()
  local names = require("duet.agents.claude").SESSION_ENV
  for _, name in ipairs({ "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_PID" }) do
    eq({ name, vim.tbl_contains(names, name) }, { name, true })
  end
  local config = { "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_OAUTH_TOKEN" }
  for _, name in ipairs(config) do
    eq({ name, vim.tbl_contains(names, name) }, { name, false })
  end
end

-- Claude Code draws a prompt suggestion dimmed in the input box, where it reads as typed text:
-- duet turns suggestions off, unless the user's agents.claude.env sets the variable.
local suggestion_cases = {
  { name = "are turned off", want = "false" },
  {
    name = "follow the user's agents.claude.env",
    opts = { env = { CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION = "true" } },
    want = "true",
  },
}
for _, case in ipairs(suggestion_cases) do
  T["launch()"]["prompt suggestions " .. case.name] = function()
    require("duet.config").setup({ agents = { claude = case.opts } })
    local plan = claude():launch(spec({}))
    eq(plan.env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION, case.want)
  end
end

-- Hooks of other events, as a later duet hook would have them.
local PROMPT_HOOK = {
  name = "status",
  event = "UserPromptSubmit",
  command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" },
  timeout_s = 10,
  async = true,
}
local NOTIFY_HOOK = {
  name = "status",
  event = "Notification",
  matcher = "permission_prompt",
  command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" },
}
local STATUS_CMD = "/bin/nvim -l /p/bridge/hook.lua status"

local hook_cases = {
  {
    name = "the plan hook and two more events, one async, one with a matcher",
    hooks = { HOOK, PROMPT_HOOK, NOTIFY_HOOK },
    settings = {
      hooks = {
        PreToolUse = {
          { matcher = "ExitPlanMode", hooks = { { type = "command", command = HOOK_CMD, timeout = 3600 } } },
        },
        UserPromptSubmit = {
          { hooks = { { type = "command", command = STATUS_CMD, timeout = 10, async = true } } },
        },
        Notification = {
          {
            matcher = "permission_prompt",
            hooks = { { type = "command", command = STATUS_CMD, timeout = 3600 } },
          },
        },
      },
    },
  },
  {
    name = "two hooks on one event: one list, in order",
    hooks = { HOOK, vim.tbl_extend("force", PROMPT_HOOK, { event = "PreToolUse", matcher = "Bash", async = false }) },
    settings = {
      hooks = {
        PreToolUse = {
          { matcher = "ExitPlanMode", hooks = { { type = "command", command = HOOK_CMD, timeout = 3600 } } },
          { matcher = "Bash", hooks = { { type = "command", command = STATUS_CMD, timeout = 10 } } },
        },
      },
    },
  },
}

for _, case in ipairs(hook_cases) do
  T["launch()"]["hooks: " .. case.name] = function()
    local plan = claude():launch(spec({ hooks = case.hooks }))
    eq(plan.argv, { "claude", "--settings", SETTINGS_PATH })
    eq(decoded_files(plan), { [SETTINGS_PATH] = case.settings })
  end
end

T["launch()"]["a fork never goes on with the interrupted turn, whatever the user's env says"] = function()
  local agent = claude()
  agent.env = { CLAUDE_CODE_RESUME_INTERRUPTED_TURN = "1" }
  eq(agent:launch(spec({ fork = "c1" })).env.CLAUDE_CODE_RESUME_INTERRUPTED_TURN, vim.NIL)
  eq(agent:launch(spec({})).env.CLAUDE_CODE_RESUME_INTERRUPTED_TURN, "1")
end

T["launch()"]["hooks: none of them with --settings in the user's args"] = function()
  local agent = assert(require("duet.agents").get("claude"))
  agent.args = { "--settings", "/mine.json" }
  local plan = agent:launch(spec({ hooks = { HOOK, PROMPT_HOOK, NOTIFY_HOOK } }))
  eq(plan.argv, { "claude", "--settings", "/mine.json" })
  eq(plan.files, {})
end

T["hook_off()"] = MiniTest.new_set()

-- What hook_off(hook) says with `cmd` and `args`: off (true) or not.
local hook_off_cases = {
  { name = "nothing set", hook = "status", args = {}, off = false },
  { name = "--settings in args: status", hook = "status", args = { "--settings", "/m.json" }, off = true },
  { name = "--settings in args: plan_review", hook = "plan_review", args = { "--settings", "/m.json" }, off = true },
  { name = "--settings= in args", hook = "status", args = { "--settings=/m.json" }, off = true },
  { name = "--settings in cmd", hook = "status", cmd = { "claude", "--settings", "/m.json" }, args = {}, off = true },
  { name = "another flag", hook = "status", args = { "--settings-extra", "x" }, off = false },
  { name = "any other hook", hook = "other", args = { "--settings", "/m.json" }, off = true },
  { name = "another hook, nothing set", hook = "other", args = {}, off = false },
}

for _, case in ipairs(hook_off_cases) do
  T["hook_off()"][case.name] = function()
    require("duet.config").setup({ agents = { claude = { cmd = case.cmd, args = case.args } } })
    local reason = claude():hook_off(case.hook)
    eq(reason ~= nil, case.off)
    if reason then
      eq(reason:find("--settings", 1, true) ~= nil, true)
    end
  end
end

T["hook_off()"]["duet.launch.spec() gives no hooks with --settings in the user's args"] = function()
  require("duet.config").setup({ agents = { claude = { args = { "--settings", "/m.json" } } } })
  local offers = {
    { name = "plan_review", command = HOOK.command, timeout_s = 90 },
    { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true },
  }
  local got = require("duet.launch").spec(claude(), { cwd = "/w", session_id = "s1", hooks = offers })
  eq(got.hooks, nil)
end

T["launch()"]["hooks: the plan hook runs on PreToolUse of ExitPlanMode"] = function()
  eq(claude().hook_events.plan_review, { { event = "PreToolUse", matcher = "ExitPlanMode" } })
end

T["launch()"]["hooks: the status hook, async, on Claude's prompt, stop, notification, start and tool events"] = function()
  local offer = { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true }
  local spec_ = require("duet.launch").spec(claude(), { cwd = "/w", session_id = "s1", hooks = { offer } })
  local plan = claude():launch(spec({ hooks = spec_.hooks }))
  local entry = { type = "command", command = STATUS_CMD, timeout = 30, async = true }
  eq(decoded_files(plan), {
    [SETTINGS_PATH] = {
      hooks = {
        UserPromptSubmit = { { hooks = { entry } } },
        Stop = { { hooks = { entry } } },
        Notification = {
          { matcher = "permission_prompt|elicitation_dialog|agent_needs_input|idle_prompt", hooks = { entry } },
        },
        SessionStart = { { matcher = "startup|resume|clear", hooks = { entry } } },
        -- #476: every tool, no matcher (PostToolUseFailure needs a version: none here).
        PostToolUse = { { hooks = { entry } } },
      },
    },
  })
end

-- StopFailure came with Claude Code 2.1.78: duet names it in the settings from that version on,
-- and leaves it out when the version is older or not known (spec.version).
local stop_failure_cases = {
  { name = "the first release with it", version = "2.1.78 (Claude Code)", want = true },
  { name = "a later release", version = "2.1.337 (Claude Code)", want = true },
  { name = "the release before", version = "2.1.77 (Claude Code)", want = false },
  { name = "an unknown version", version = nil, want = false },
  { name = "an output with no version", version = "Claude Code", want = false },
}

for _, case in ipairs(stop_failure_cases) do
  T["launch()"]["hooks: StopFailure with " .. case.name] = function()
    local offer = { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true }
    local opts = { cwd = "/w", session_id = "s1", hooks = { offer }, version = case.version }
    local spec_ = require("duet.launch").spec(claude(), opts)
    eq(spec_.version, case.version)
    local plan = claude():launch(spec({ hooks = spec_.hooks, version = spec_.version }))
    local hooks = decoded_files(plan)[SETTINGS_PATH].hooks
    local entry = { type = "command", command = STATUS_CMD, timeout = 30, async = true }
    eq(hooks.StopFailure, case.want and { { hooks = { entry } } } or nil)
    -- The other events, whatever the version.
    eq(hooks.Stop, { { hooks = { entry } } })
  end
end

-- #476: PostToolUseFailure from 2.1.119 on (the first version its changelog names), PostToolUse
-- with every version.
local post_tool_use_failure_cases = {
  { name = "the first release with it", version = "2.1.119 (Claude Code)", want = true },
  { name = "a later release", version = "2.1.337 (Claude Code)", want = true },
  { name = "the release before", version = "2.1.118 (Claude Code)", want = false },
  { name = "a release with StopFailure only", version = "2.1.78 (Claude Code)", want = false },
  { name = "an unknown version", version = nil, want = false },
  { name = "an output with no version", version = "Claude Code", want = false },
}

for _, case in ipairs(post_tool_use_failure_cases) do
  T["launch()"]["hooks: PostToolUseFailure with " .. case.name] = function()
    local offer = { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true }
    local opts = { cwd = "/w", session_id = "s1", hooks = { offer }, version = case.version }
    local spec_ = require("duet.launch").spec(claude(), opts)
    local plan = claude():launch(spec({ hooks = spec_.hooks, version = spec_.version }))
    local hooks = decoded_files(plan)[SETTINGS_PATH].hooks
    local entry = { type = "command", command = STATUS_CMD, timeout = 30, async = true }
    eq(hooks.PostToolUseFailure, case.want and { { hooks = { entry } } } or nil)
    eq(hooks.PostToolUse, { { hooks = { entry } } })
  end
end

-- A PreToolUse hook answers AskUserQuestion with `updatedInput` from Claude Code 2.1.85 on: before
-- it, or with no known version, duet leaves the question hook out (the user would answer twice),
-- and the plan hook, on the same event, stays.
local question_hook_cases = {
  { name = "the first release with it", version = "2.1.85 (Claude Code)", want = true },
  { name = "a later release", version = "2.1.337 (Claude Code)", want = true },
  { name = "the release before", version = "2.1.84 (Claude Code)", want = false },
  { name = "an unknown version", version = nil, want = false },
  { name = "an output with no version", version = "Claude Code", want = false },
}

for _, case in ipairs(question_hook_cases) do
  T["launch()"]["hooks: AskUserQuestion with " .. case.name] = function()
    local offers = {
      { name = "plan_review", command = HOOK.command, timeout_s = 90 },
      { name = "ask_user", command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "ask_user" }, timeout_s = 300 },
    }
    local opts = { cwd = "/w", session_id = "s1", hooks = offers, version = case.version }
    local spec_ = require("duet.launch").spec(claude(), opts)
    local plan = claude():launch(spec({ hooks = spec_.hooks, version = spec_.version }))
    local pre = decoded_files(plan)[SETTINGS_PATH].hooks.PreToolUse
    local want = {
      { matcher = "ExitPlanMode", hooks = { { type = "command", command = HOOK_CMD, timeout = 90 } } },
    }
    if case.want then
      local command = "/bin/nvim -l /p/bridge/hook.lua ask_user"
      want[2] = { matcher = "AskUserQuestion", hooks = { { type = "command", command = command, timeout = 300 } } }
    end
    eq(pre, want)
  end
end

-- A notice a wrapper prints before Claude's version (an older and a newer number) changes no plan.
for _, notice in ipairs({ "Update available: node 0.5.1\n", "Now using node v22.1.0\n" }) do
  T["launch()"]["hooks: a notice before the version: " .. vim.trim(notice)] = function()
    local offer = { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true }
    local function plan(version)
      local opts = { cwd = "/w", session_id = "s1", hooks = { offer }, version = version }
      local spec_ = require("duet.launch").spec(claude(), opts)
      return claude():launch(spec({ hooks = spec_.hooks, version = spec_.version }))
    end
    local version = "2.1.200 (Claude Code)\n"
    local with, without = plan(notice .. version), plan(version)
    eq(with, without)
    local hooks = decoded_files(with)[SETTINGS_PATH].hooks
    eq(hooks.StopFailure ~= nil, true)
    eq(hooks.PostToolUseFailure ~= nil, true)
  end
end

T["launch()"]["hooks: no settings file for StopFailure alone, with no version"] = function()
  local hook = { name = "status", event = "StopFailure", command = PROMPT_HOOK.command, timeout_s = 30, async = true }
  local plan = claude():launch(spec({ hooks = { hook } }))
  eq(plan.argv, { "claude" })
  eq(plan.files, {})
end

T["launch()"]["asks the version with --version"] = function()
  eq(claude().version_args, { "--version" })
end

T["read_status()"] = MiniTest.new_set()

-- Claude Code's hook inputs (https://code.claude.com/docs/en/hooks), with the common fields.
local function input(fields)
  return vim.tbl_extend("force", { session_id = "abc", transcript_path = "/t.jsonl", cwd = "/w" }, fields)
end

local read_status_cases = {
  {
    name = "UserPromptSubmit: busy",
    payload = input({ hook_event_name = "UserPromptSubmit", prompt = "hi" }),
    want = { "busy" },
  },
  { name = "Stop: done", payload = input({ hook_event_name = "Stop", stop_hook_active = false }), want = { "done" } },
  -- An API error ended the turn (Claude Code 2.1.78 and later).
  {
    name = "StopFailure: done",
    payload = input({ hook_event_name = "StopFailure", error = "rate_limit", last_assistant_message = "API Error" }),
    want = { "done" },
  },
  -- #476: a tool call ended (one the user granted a permission for among them).
  {
    name = "PostToolUse: busy",
    payload = input({ hook_event_name = "PostToolUse", tool_name = "Bash", tool_input = {}, tool_response = {} }),
    want = { "busy" },
  },
  {
    name = "PostToolUseFailure: busy",
    payload = input({ hook_event_name = "PostToolUseFailure", tool_name = "Bash", tool_input = {}, error = "x" }),
    want = { "busy" },
  },
  {
    name = "SessionStart: idle",
    payload = input({ hook_event_name = "SessionStart", source = "startup" }),
    want = { "idle" },
  },
  {
    name = "a permission prompt: needs you",
    payload = input({ hook_event_name = "Notification", notification_type = "permission_prompt", message = "?" }),
    want = { "needs_you" },
  },
  {
    name = "an elicitation dialog: needs you",
    payload = input({ hook_event_name = "Notification", notification_type = "elicitation_dialog" }),
    want = { "needs_you" },
  },
  {
    name = "an agent that needs input: needs you",
    payload = input({ hook_event_name = "Notification", notification_type = "agent_needs_input" }),
    want = { "needs_you" },
  },
  {
    name = "the idle prompt: idle",
    payload = input({ hook_event_name = "Notification", notification_type = "idle_prompt" }),
    want = { "idle" },
  },
  {
    name = "another notification: none",
    payload = input({ hook_event_name = "Notification", notification_type = "auth_success" }),
    want = { nil, 'status: no status for the notification "auth_success"' },
  },
  {
    name = "another event: none",
    payload = input({ hook_event_name = "PreToolUse" }),
    want = { nil, 'status: no status for the hook event "PreToolUse"' },
  },
  { name = "no event name", payload = input({}), want = { nil, "status: no status for the hook event nil" } },
  { name = "JSON null", payload = vim.NIL, want = { nil, "status: the payload is not an object" } },
  { name = "not an object", payload = "Stop", want = { nil, "status: the payload is not an object" } },
}

for _, case in ipairs(read_status_cases) do
  T["read_status()"][case.name] = function()
    eq({ require("duet.agents").read_status(claude(), case.payload) }, case.want)
  end
end

T["read_conversation()"] = MiniTest.new_set()

local read_conversation_cases = {
  { name = "a prompt", payload = input({ hook_event_name = "UserPromptSubmit" }), want = { "abc", false } },
  {
    name = "a start: empty",
    payload = input({ hook_event_name = "SessionStart", source = "startup" }),
    want = { "abc", true },
  },
  {
    name = "a /clear: empty",
    payload = input({ hook_event_name = "SessionStart", source = "clear" }),
    want = { "abc", true },
  },
  {
    name = "a resume",
    payload = input({ hook_event_name = "SessionStart", source = "resume" }),
    want = { "abc", false },
  },
  -- idle_prompt can come before any prompt: it says nothing about a turn.
  {
    name = "a notification: unknown",
    payload = input({ hook_event_name = "Notification", notification_type = "idle_prompt" }),
    want = { "abc" },
  },
  { name = "no session_id", payload = { hook_event_name = "Stop", session_id = vim.NIL }, want = {} },
  { name = "JSON null", payload = vim.NIL, want = {} },
}

for _, case in ipairs(read_conversation_cases) do
  T["read_conversation()"][case.name] = function()
    eq({ require("duet.agents").read_conversation(claude(), case.payload) }, case.want)
  end
end

T["launch()"]["hooks: duet.launch.spec() gives the plan hook on Claude's event"] = function()
  local offer = { name = "plan_review", command = HOOK.command, timeout_s = 90 }
  local got = require("duet.launch").spec(claude(), { cwd = "/w", session_id = "s1", hooks = { offer } })
  eq(got.hooks, { vim.tbl_extend("force", HOOK, { timeout_s = 90 }) })
end

T["launch()"]["encodes an empty mcp env as an object"] = function()
  local plan = claude():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  eq(plan.files[1].content:find('"env":{}', 1, true) ~= nil, true)
end

T["launch()"]["quotes the hook command for sh"] = function()
  local argv = { "/Applications/My Neovim.app/nvim", "-l", "it's.lua", "$HOME", "plain-word_1.0" }
  local plan = claude():launch(spec({ hooks = { vim.tbl_extend("force", HOOK, { command = argv }) } }))
  local command = vim.json.decode(plan.files[1].content).hooks.PreToolUse[1].hooks[1].command
  eq(command, [['/Applications/My Neovim.app/nvim' -l 'it'\''s.lua' '$HOME' plain-word_1.0]])
  -- The shell splits it back into the original words.
  local script = 'for a in "$@"; do printf "%s\\n" "$a"; done'
  local out = h.run({ "sh", "-c", ("set -- %s; %s"):format(command, script) })
  eq(vim.split(out, "\n", { trimempty = true }), argv)
end

T["launch()"]["refuses a value that is not UTF-8 in a JSON file"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "claude: cannot write the MCP config: '/caf\239\191\189/bridge/mcp.lua' is not valid UTF-8, which a JSON file must be",
    },
    {
      "an env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/tmp/\255.sock" } }) },
      "claude: cannot write the MCP config: '/tmp/\239\191\189.sock' is not valid UTF-8, which a JSON file must be",
    },
    {
      "a hook command",
      { hooks = { vim.tbl_extend("force", HOOK, { command = { "/x\128/nvim" } }) } },
      "claude: cannot write settings.json: '/x\239\191\189/nvim' is not valid UTF-8, which a JSON file must be",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8 in a JSON file"]["works"] = function(_, extra, want)
  local ok, err = pcall(claude().launch, claude(), spec(extra))
  eq(ok, false)
  eq(err, want)
  -- duet.launch reports it, and writes nothing.
  local run_dir = vim.fs.joinpath(require("duet.launch").run_root(), "utf8-" .. vim.fn.rand())
  local plan, perr =
    require("duet.launch").prepare(claude(), vim.tbl_extend("force", spec(extra), { run_dir = run_dir }))
  eq(plan, nil)
  eq(perr, "launch: adapter error: " .. want)
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["writes UTF-8 paths as they are"] = function()
  local mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/café/bridge/mcp.lua" } })
  local plan = claude():launch(spec({ mcp = mcp }))
  eq(decoded_files(plan)[MCP_PATH].mcpServers.duet.args, { "-l", "/café/bridge/mcp.lua" })
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  claude():launch({ cwd = "/w", session_id = "s", run_dir = run_dir, mcp = MCP, hooks = { HOOK } })
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    claude():launch({ cwd = "/w", session_id = "s" })
  end)
end

-- Skills: a plugin of the session's own, in the run dir ----------------------------------------

local PLUGIN = RUN .. "/plugin"
local PLUGIN_JSON = PLUGIN .. "/.claude-plugin/plugin.json"
local TOUR = { name = "tour", description = "Use it when asked for a tour.", content = "# Tour\n\nShow the code." }
local PLUGIN_META = { name = "duet", description = "duet.nvim's skills for this session" }

---The plan's files as a map of path to content: as written, a JSON file decoded (its key order
---is not fixed).
---@param plan duet.LaunchPlan
---@return table<string, string|table>
local function raw_files(plan)
  local files = {}
  for _, file in ipairs(plan.files or {}) do
    files[file.path] = vim.endswith(file.path, ".json") and vim.json.decode(file.content) or file.content
  end
  return files
end

local skill_cases = {
  {
    name = "one skill: the plugin duet and its SKILL.md",
    skills = { TOUR },
    argv = { "claude", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN_JSON] = PLUGIN_META,
      [PLUGIN .. "/skills/tour/SKILL.md"] = '---\nname: "tour"\ndescription: "Use it when asked for a tour."\n---\n\n'
        .. "# Tour\n\nShow the code.\n",
    },
  },
  {
    name = "two skills, a description with quotes, a colon and a newline",
    skills = {
      TOUR,
      { name = "fix-it", description = 'Say "fix": now\\here\nnext', content = "Fix it.\n" },
    },
    argv = { "claude", "--plugin-dir", PLUGIN },
    files = {
      [PLUGIN_JSON] = PLUGIN_META,
      [PLUGIN .. "/skills/tour/SKILL.md"] = '---\nname: "tour"\ndescription: "Use it when asked for a tour."\n---\n\n'
        .. "# Tour\n\nShow the code.\n",
      [PLUGIN .. "/skills/fix-it/SKILL.md"] = '---\nname: "fix-it"\ndescription: "Say \\"fix\\": now\\\\here\\x0anext"\n'
        .. "---\n\nFix it.\n",
    },
  },
  { name = "an empty list: no plugin", skills = {}, argv = { "claude" }, files = {} },
  { name = "no skills: no plugin", argv = { "claude" }, files = {} },
}

for _, case in ipairs(skill_cases) do
  T["launch()"]["skills: " .. case.name] = function()
    local plan = claude():launch(spec({ skills = case.skills }))
    eq(plan.argv, case.argv)
    eq(raw_files(plan), case.files)
  end
end

T["launch()"]["skills: --plugin-dir after the settings, before the system prompt"] = function()
  local plan = claude():launch(spec({ mcp = MCP, hooks = { HOOK }, system_prompt = "hi", skills = { TOUR } }))
  eq(plan.argv, {
    "claude",
    "--mcp-config",
    MCP_PATH,
    "--settings",
    SETTINGS_PATH,
    "--plugin-dir",
    PLUGIN,
    "--append-system-prompt",
    "hi",
  })
end

T["launch()"]["skills: the frontmatter reads back as YAML"] = function()
  local skill = { name = "fix-it", description = 'Say "fix": now\\here\ttab', content = "Fix it." }
  local content = raw_files(claude():launch(spec({ skills = { skill } })))[PLUGIN .. "/skills/fix-it/SKILL.md"] --[[@as string]]
  -- A YAML double-quoted scalar of this kind is a JSON string, but for \x09.
  local line = assert(content:match('\ndescription: (".-")\n%-%-%-\n'))
  eq(vim.json.decode((line:gsub("\\x09", "\\t"))), skill.description)
end

-- YAML prints only some characters as they are: the others are escapes (C1 controls, U+FFFE/U+FFFF).
T["launch()"]["skills: non-printable characters in the description are escaped"] = function()
  local skill = { name = "fix-it", description = "a\194\133b\194\159c\239\191\190d\127é", content = "x" }
  local content = raw_files(claude():launch(spec({ skills = { skill } })))[PLUGIN .. "/skills/fix-it/SKILL.md"]
  eq(vim.split(content --[[@as string]], "\n")[3], [[description: "a\u0085b\u009Fc\uFFFEd\x7fé"]])
end

T["launch()"]["skills: refuses text that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    { "a description", { name = "tour", description = "caf\233", content = "c" }, "the skill's description" },
    { "the content", { name = "tour", description = "d", content = "\255" }, "the skill's content" },
  },
})

T["launch()"]["skills: refuses text that is not UTF-8"]["works"] = function(_, skill, shown)
  local ok, err = pcall(claude().launch, claude(), spec({ skills = { skill } }))
  eq({ ok, err }, { false, ("claude: cannot write plugin/skills/tour/SKILL.md: %s is not valid UTF-8"):format(shown) })
end

-- `claude --help` of Claude Code 2.1.334 lists `--plugin-dir <path>`.
T["has_plugin_dir()"] = MiniTest.new_set({
  parametrize = {
    { "listed", "  --plugin-dir <path>   Load a plugin from a directory", true },
    { "named in another flag's help only", "  --bare   … --settings, --agents, --plugin-dir \n", false },
    { "listed after a line naming it", "  --bare   … --plugin-dir.\n  --plugin-dir <path>  Load", true },
    { "not listed", "  --plugin-url <url>   Fetch a plugin", false },
    { "nothing", "", false },
  },
})

T["has_plugin_dir()"]["%s"] = function(_, output, want)
  eq(require("duet.agents.claude").has_plugin_dir(output), want)
end

-- read_plan(), plan_decision(): the PreToolUse hook of ExitPlanMode ----------------------------

T["read_plan()"] = MiniTest.new_set()

local read_plan_cases = {
  {
    name = "tool_input.plan",
    payload = { tool_input = { plan = "# Plan\n1. a\n" } },
    want = { text = "# Plan\n1. a\n" },
  },
  {
    name = "plan wins over planFilePath",
    payload = { tool_input = { plan = "inline", planFilePath = "plan.md" } },
    want = { text = "inline" },
  },
  { name = "planFilePath", payload = { tool_input = { planFilePath = "plan.md" } }, want = { path = "plan.md" } },
  {
    name = "planFilePath when plan is blank",
    payload = { tool_input = { plan = "  \n", planFilePath = "plan.md" } },
    want = { path = "plan.md" },
  },
  {
    name = "planFilePath when plan is null",
    payload = { tool_input = { plan = vim.NIL, planFilePath = "/abs/plan.md" } },
    want = { path = "/abs/plan.md" },
  },
  { name = "no plan", payload = { tool_input = {} }, err = "plan: no plan in the payload" },
  { name = "a blank plan", payload = { tool_input = { plan = " " } }, err = "plan: no plan in the payload" },
  { name = "a number plan", payload = { tool_input = { plan = 1 } }, err = "plan: no plan in the payload" },
  {
    name = "an empty planFilePath",
    payload = { tool_input = { planFilePath = "" } },
    err = "plan: no plan in the payload",
  },
  { name = "no tool_input", payload = { tool_name = "ExitPlanMode" }, err = "plan: no tool_input in the payload" },
  { name = "tool_input null", payload = { tool_input = vim.NIL }, err = "plan: no tool_input in the payload" },
  { name = "no payload", payload = vim.NIL, err = "plan: no tool_input in the payload" },
}

for _, case in ipairs(read_plan_cases) do
  T["read_plan()"][case.name] = function()
    eq({ claude():read_plan(case.payload) }, case.err and { nil, case.err } or { case.want })
  end
end

-- The JSON of a decision, decoded.
local function decision(kind, reason)
  return {
    hookSpecificOutput = { hookEventName = "PreToolUse", permissionDecision = kind, permissionDecisionReason = reason },
  }
end

T["plan_decision()"] = MiniTest.new_set()

local decision_cases = {
  { name = "no decision: exit 0, no output", args = {}, want = { exit_code = 0 } },
  { name = "deny with a reason", args = { "deny", "fix step 2" }, json = decision("deny", "fix step 2") },
  { name = "allow with a reason", args = { "allow", "ok" }, json = decision("allow", "ok") },
  { name = "a reason of several lines", args = { "deny", "a\n\nb" }, json = decision("deny", "a\n\nb") },
}

for _, case in ipairs(decision_cases) do
  T["plan_decision()"][case.name] = function()
    local got = claude():plan_decision(case.args[1], case.args[2])
    if case.want then
      eq(got, case.want)
      return
    end
    eq(got.exit_code, 0)
    -- One line of JSON: Claude reads one object from stdout.
    eq(got.stdout:find("\n", 1, true), nil)
    eq(vim.json.decode(got.stdout), case.json)
  end
end

-- Claude Code shows its own dialog for ExitPlanMode after an allow without updatedInput.
local INPUT = { plan = "# Plan\n1. step", planFilePath = "/tmp/plan.md" }

local payload_cases = {
  {
    name = "an allow echoes tool_input as updatedInput",
    decision = "allow",
    payload = { tool_input = INPUT },
    input = INPUT,
  },
  { name = "a deny does not", decision = "deny", payload = { tool_input = INPUT } },
  { name = "an allow without a payload", decision = "allow" },
  { name = "an allow with a null payload", decision = "allow", payload = vim.NIL },
  { name = "an allow with tool_input null", decision = "allow", payload = { tool_input = vim.NIL } },
  { name = "an allow with tool_input not a table", decision = "allow", payload = { tool_input = "x" } },
}

for _, case in ipairs(payload_cases) do
  T["plan_decision()"][case.name] = function()
    local got = claude():plan_decision(case.decision, "why", case.payload)
    local want = decision(case.decision, "why")
    want.hookSpecificOutput.updatedInput = case.input
    eq(vim.json.decode(got.stdout), want)
  end
end

T["plan_decision()"]["an empty object in tool_input stays an object"] = function()
  local payload = vim.json.decode('{"tool_input":{"plan":"p","extra":{}}}')
  local got = claude():plan_decision("allow", "ok", payload)
  eq(got.stdout:find('"extra":{}', 1, true) ~= nil, true)
end

T["plan_decision()"]["no decision ignores the payload"] = function()
  eq(claude():plan_decision(nil, nil, { tool_input = INPUT }), { exit_code = 0 })
end

T["plan_decision()"]["repairs a reason that is not UTF-8"] = function()
  local got = claude():plan_decision("deny", "bad \255 byte")
  eq(vim.json.decode(got.stdout).hookSpecificOutput.permissionDecisionReason, "bad \239\191\189 byte")
end

-- read_questions(), question_answer(): the PreToolUse hook of AskUserQuestion -----------------

T["launch()"]["hooks: the question hook runs on PreToolUse of AskUserQuestion"] = function()
  eq(claude().capabilities.question_hook, true)
  eq(claude().hook_events.ask_user, { { event = "PreToolUse", matcher = "AskUserQuestion" } })
end

-- AskUserQuestion's input, as Claude Code 2.1.348 gives it.
local QUESTIONS = {
  {
    question = "Which database?",
    header = "Database",
    options = { { label = "Postgres", description = "the server one" }, { label = "SQLite" } },
    multiSelect = false,
  },
  { question = "Which caches?", header = "Cache", options = { { label = "A" }, { label = "B" } }, multiSelect = true },
}

T["read_questions()"] = MiniTest.new_set()

local read_questions_cases = {
  {
    name = "tool_input.questions in duet's shape, multiSelect as multi_select",
    payload = { tool_input = { questions = QUESTIONS } },
    want = {
      questions = {
        {
          question = "Which database?",
          header = "Database",
          options = QUESTIONS[1].options,
          multi_select = false,
        },
        { question = "Which caches?", header = "Cache", options = QUESTIONS[2].options, multi_select = true },
      },
    },
  },
  {
    name = "an item that is not an object stays as it is",
    payload = { tool_input = { questions = { "q" } } },
    want = { questions = { "q" } },
  },
  { name = "no questions", payload = { tool_input = {} }, err = "ask: no questions in the payload" },
  {
    name = "questions null",
    payload = { tool_input = { questions = vim.NIL } },
    err = "ask: no questions in the payload",
  },
  { name = "no tool_input", payload = { tool_name = "AskUserQuestion" }, err = "ask: no tool_input in the payload" },
  { name = "no payload", payload = vim.NIL, err = "ask: no tool_input in the payload" },
}

for _, case in ipairs(read_questions_cases) do
  T["read_questions()"][case.name] = function()
    eq({ claude():read_questions(case.payload) }, case.err and { nil, case.err } or { case.want })
  end
end

T["read_questions()"]["what duet.agents checks: a malformed question fails"] = function()
  local payload = { tool_input = { questions = { { question = "Q", header = "H", options = { { label = "A" } } } } } }
  eq({ require("duet.agents").read_questions(claude(), payload) }, {
    nil,
    "ask: questions[1].options must be a list of 2 to 4 options (got 1)",
  })
end

T["question_answer()"] = MiniTest.new_set()

T["question_answer()"]["answers: an allow with tool_input and the answers as updatedInput"] = function()
  local payload = { tool_name = "AskUserQuestion", tool_input = { questions = QUESTIONS } }
  local answers = { ["Which database?"] = "SQLite", ["Which caches?"] = "A, B" }
  local got = claude():question_answer(answers, nil, payload)
  eq(got.exit_code, 0)
  eq(got.stdout:find("\n", 1, true), nil)
  eq(vim.json.decode(got.stdout), {
    hookSpecificOutput = {
      hookEventName = "PreToolUse",
      permissionDecision = "allow",
      updatedInput = { questions = QUESTIONS, answers = answers },
    },
  })
  -- The payload is not changed.
  eq(payload.tool_input.answers, nil)
end

T["question_answer()"]["answers without a payload: updatedInput has only the answers"] = function()
  local got = claude():question_answer({ Q = "a" }, nil, vim.NIL)
  eq(vim.json.decode(got.stdout).hookSpecificOutput.updatedInput, { answers = { Q = "a" } })
end

T["question_answer()"]["an empty object in tool_input stays an object"] = function()
  local payload = vim.json.decode('{"tool_input":{"questions":[],"extra":{}}}')
  local got = claude():question_answer({ Q = "a" }, nil, payload)
  eq(got.stdout:find('"extra":{}', 1, true) ~= nil, true)
end

T["question_answer()"]["no answers, a reason: a deny with it"] = function()
  local got =
    claude():question_answer(nil, "The user dismissed the question.", { tool_input = { questions = QUESTIONS } })
  eq(vim.json.decode(got.stdout), decision("deny", "The user dismissed the question."))
end

T["question_answer()"]["neither: no decision"] = function()
  eq(claude():question_answer(nil, nil, { tool_input = { questions = QUESTIONS } }), { exit_code = 0 })
end

-- read_prompt(), prompt_context(): the synchronous UserPromptSubmit hook (#798) ----------------

T["read_prompt()"] = MiniTest.new_set()

local read_prompt_cases = {
  { name = "the prompt", payload = { prompt = "what does {this} do?" }, want = "what does {this} do?" },
  { name = "an empty prompt", payload = { prompt = "" }, want = "" },
  { name = "no prompt", payload = { hook_event_name = "UserPromptSubmit" }, err = "prompt: no prompt in the payload" },
  { name = "a prompt null", payload = { prompt = vim.NIL }, err = "prompt: no prompt in the payload" },
  { name = "a number prompt", payload = { prompt = 5 }, err = "prompt: no prompt in the payload" },
  { name = "no payload", payload = vim.NIL, err = "prompt: no prompt in the payload" },
}

for _, case in ipairs(read_prompt_cases) do
  T["read_prompt()"][case.name] = function()
    eq({ claude():read_prompt(case.payload) }, case.err and { nil, case.err } or { case.want })
  end
end

T["prompt_context()"] = MiniTest.new_set()

T["prompt_context()"]["adds the text as additionalContext, on one line of JSON"] = function()
  local got = claude():prompt_context("ctx:\n\nthis: a.lua:L1")
  eq(got.exit_code, 0)
  eq(got.stdout:find("\n", 1, true), nil)
  eq(vim.json.decode(got.stdout), {
    hookSpecificOutput = { hookEventName = "UserPromptSubmit", additionalContext = "ctx:\n\nthis: a.lua:L1" },
  })
end

T["prompt_context()"]["repairs a text that is not UTF-8"] = function()
  local got = claude():prompt_context("bad \255 byte")
  eq(vim.json.decode(got.stdout).hookSpecificOutput.additionalContext, "bad \239\191\189 byte")
end

---The number of characters Claude Code counts in `s` (UTF-16 code units).
local function utf16_len(s)
  local n = 0
  for char in s:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
    n = n + (#char == 4 and 2 or 1)
  end
  return n
end

local function context_of(text)
  return vim.json.decode(claude():prompt_context(text).stdout).hookSpecificOutput.additionalContext
end

local cap_cases = {
  -- 5 lines of 2,999 ASCII characters and a line end: cut after the third line.
  { name = "ASCII lines: at the last line end", line = ("a"):rep(2999) .. "\n", count = 5, keep = 3 },
  -- 2-byte characters count once: 3 lines of 3,999 of them.
  { name = "2-byte characters: by characters, not bytes", line = ("é"):rep(3999) .. "\n", count = 3, keep = 2 },
  -- One long line of 4-byte characters (2 units each): cut inside it, between characters.
  { name = "a long line of 4-byte characters: inside it", line = ("😀"):rep(6000), count = 1 },
}

for _, case in ipairs(cap_cases) do
  T["prompt_context()"]["over the cap, " .. case.name] = function()
    local m = require("duet.agents.claude")
    local text = case.line:rep(case.count)
    local got = context_of(text)
    eq(utf16_len(got) <= m.MAX_CONTEXT, true)
    eq(require("duet.utf8").is_valid(got), true)
    eq(vim.endswith(got, "\n" .. m.CUT_NOTE), true)
    local kept = got:sub(1, #got - #m.CUT_NOTE - 1)
    if case.keep then
      eq(kept, case.line:rep(case.keep):sub(1, -2))
    else
      eq(vim.startswith(text, kept), true)
      eq(utf16_len(kept) > m.MAX_CONTEXT - #m.CUT_NOTE - 10, true)
    end
  end
end

T["prompt_context()"]["at the cap, unchanged"] = function()
  local text = ("a"):rep(require("duet.agents.claude").MAX_CONTEXT - 2) .. "😀"
  eq(context_of(text), text)
end

T["launch()"]["hooks: the prompt hook, synchronous, on UserPromptSubmit after the status hook"] = function()
  local offers = {
    { name = "status", command = PROMPT_HOOK.command, timeout_s = 30, async = true },
    { name = "prompt_context", command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "prompt_context" }, timeout_s = 5 },
  }
  local spec_ = require("duet.launch").spec(claude(), { cwd = "/w", session_id = "s1", hooks = offers })
  local plan = claude():launch(spec({ hooks = spec_.hooks }))
  local prompt = { type = "command", command = "/bin/nvim -l /p/bridge/hook.lua prompt_context", timeout = 5 }
  eq(decoded_files(plan)[SETTINGS_PATH].hooks.UserPromptSubmit, {
    { hooks = { { type = "command", command = STATUS_CMD, timeout = 30, async = true } } },
    { hooks = { prompt } },
  })
end

T["plan_hook_conflicts()"] = MiniTest.new_set()

---A settings table with one PreToolUse entry of `matcher` running `command`.
local function pre_tool_use(matcher, command)
  return { hooks = { PreToolUse = { { matcher = matcher, hooks = { { type = "command", command = command } } } } } }
end

local RUNS = "runs with duet's plan review"
local EVERY = "runs for every tool, ExitPlanMode too: a deny from it wins over duet's plan review"
local UNKNOWN = "has a matcher duet cannot check: if it matches ExitPlanMode, it runs with duet's plan review"

---What plan_hook_conflicts() gives for the hook `c` of `matcher`.
local function hook(level, matcher, says)
  return { level = level, text = ('PreToolUse hook "%s": c %s'):format(matcher, says) }
end

local conflict_cases = {
  { name = "not a table", settings = "x", want = {} },
  { name = "no hooks", settings = { model = "opus" }, want = {} },
  { name = "ExitPlanMode", matcher = "ExitPlanMode", want = { hook("warn", "ExitPlanMode", RUNS) } },
  { name = "a list with it", matcher = "Edit|ExitPlanMode", want = { hook("warn", "Edit|ExitPlanMode", RUNS) } },
  {
    name = "a list with , and spaces",
    matcher = "Edit, ExitPlanMode",
    want = { hook("warn", "Edit, ExitPlanMode", RUNS) },
  },
  { name = "a name that only contains it", matcher = "ExitPlanModeX", want = {} },
  { name = "a list with a name that contains it", matcher = "Edit|MyExitPlanMode", want = {} },
  { name = "other tools", matcher = "Edit|Write", want = {} },
  { name = "every tool: *", matcher = "*", want = { hook("info", "*", EVERY) } },
  { name = "every tool: empty", matcher = "", want = { hook("info", "", EVERY) } },
  {
    name = "every tool: no matcher",
    settings = { hooks = { PreToolUse = { { hooks = { { type = "command", command = "c" } } } } } },
    want = { hook("info", "", EVERY) },
  },
  { name = "a regex that matches", matcher = "Exit.*", want = { hook("warn", "Exit.*", RUNS) } },
  { name = "a regex that matches, unanchored", matcher = "Plan.ode", want = { hook("warn", "Plan.ode", RUNS) } },
  { name = "a regex that does not match", matcher = "Bash.*", want = {} },
  { name = "a regex Vim cannot compile", matcher = "(", want = { hook("info", "(", UNKNOWN) } },
  -- JavaScript's regexes are case-sensitive: so is the check, whatever 'ignorecase' says.
  { name = "a regex of another case, with 'ignorecase'", matcher = "exitplan.*", ignorecase = true, want = {} },
  {
    name = "a regex with a (?: group: JavaScript only",
    matcher = "(?:Exit)PlanMode",
    want = { hook("info", "(?:Exit)PlanMode", UNKNOWN) },
  },
  {
    name = "a regex with \\b: JavaScript only",
    matcher = "\\bExit.*",
    -- %q doubles the backslash.
    want = { { level = "info", text = 'PreToolUse hook "\\\\bExit.*": c ' .. UNKNOWN } },
  },
  {
    name = "another event",
    settings = { hooks = { PostToolUse = { { matcher = "ExitPlanMode", hooks = { { command = "c" } } } } } },
    want = {},
  },
  {
    name = "the revdiff-planning plugin, enabled",
    settings = { enabledPlugins = { ["revdiff-planning@umputun"] = true, ["revdiff@umputun"] = true } },
    want = { { level = "warn", text = "plugin revdiff-planning@umputun " .. RUNS } },
  },
  {
    name = "the revdiff-planning plugin, disabled",
    settings = { enabledPlugins = { ["revdiff-planning@umputun"] = false } },
    want = {},
  },
}

for _, case in ipairs(conflict_cases) do
  T["plan_hook_conflicts()"][case.name] = function()
    local settings = case.settings or pre_tool_use(case.matcher, "c")
    local ignorecase, smartcase = vim.o.ignorecase, vim.o.smartcase
    vim.o.ignorecase, vim.o.smartcase = case.ignorecase or false, false
    local got = require("duet.agents.claude").plan_hook_conflicts(settings)
    vim.o.ignorecase, vim.o.smartcase = ignorecase, smartcase
    eq(got, case.want)
  end
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "@src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "@src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "@src/a.lua (lines 10-20)" },
    { "absolute path", { path = "/tmp/x.lua" }, "@/tmp/x.lua" },
    { "path with a space", { path = "docs/my notes.md" }, "docs/my notes.md" },
    { "path with a space and lines", { path = "docs/my notes.md", range = { 3, 5 } }, "docs/my notes.md (lines 3-5)" },
    { "path with a tab", { path = "a\tb.lua", range = { 1, 1 } }, "a\tb.lua (line 1)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(claude():format_ref(args.path, args.range), want)
end

T["submit_text()"] = MiniTest.new_set({
  parametrize = {
    { "plain text", "hello", "hello" },
    { "a trailing backslash", [[look at C:\tmp\]], [[look at C:\tmp\ ]] },
    { "two trailing backslashes", [[a\\]], [[a\\ ]] },
    { "a backslash inside", [[a\b]], [[a\b]] },
    { "a backslash, then a space", [[a\ ]], [[a\ ]] },
    { "a backslash ending a line in the middle", "a\\\nb", "a\\\nb" },
    { "a backslash ending the last of several lines", "a\nb\\", "a\nb\\ " },
  },
})

T["submit_text()"]["works"] = function(_, text, want)
  eq(claude():submit_text(text), want)
end

T["classify()"] = MiniTest.new_set()

local NBSP = "\194\160"
local R80 = string.rep("─", 80)

-- A rule with a scroll label, as Claude Code draws it when the input has more lines than
-- the box shows: `─── ↑ 38 more ───…`, `width` characters long in all.
local function scroll_rule(arrow, n, width)
  local head = ("─── %s %d more "):format(arrow, n)
  return head .. string.rep("─", width - vim.fn.strchars(head))
end

local classify_cases = {
  { name = "an empty line", line = "", want = { kind = "blank", indent = 0 } },
  { name = "only spaces", line = "   ", want = { kind = "blank", indent = 3 } },
  { name = "a rule", line = R80, want = { kind = "rule", indent = 0, width = 80 } },
  { name = "a rule with trailing spaces", line = R80 .. "   ", want = { kind = "rule", indent = 0, width = 80 } },
  {
    name = "a rule labelled ↑ N more",
    line = scroll_rule("↑", 38, 80),
    want = { kind = "rule", indent = 0, width = 80, label = "up" },
  },
  {
    name = "a rule labelled ↓ N more",
    line = scroll_rule("↓", 38, 100),
    want = { kind = "rule", indent = 0, width = 100, label = "down" },
  },
  {
    name = "a malformed scroll label with no count is text",
    line = "─── ↑ more ───",
    want = { kind = "rule", indent = 0, width = 14, max_width = 14, label = "text" },
  },
  {
    name = "a malformed scroll label with another word is text",
    line = "─── ↑ 3 lines ───",
    want = { kind = "rule", indent = 0, width = 17, max_width = 17, label = "text" },
  },
  {
    name = "a malformed scroll label in the middle",
    line = "─── x ─── ↓ more ───",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label with another arrow is text",
    line = "─── x 3 more ───",
    want = { kind = "rule", indent = 0, width = 16, max_width = 16, label = "text" },
  },
  {
    name = "a History label",
    line = "─── History 1/1 " .. string.rep("─", 64),
    want = { kind = "rule", indent = 0, width = 80, max_width = 80, label = "text" },
  },
  {
    name = "a name at the right end",
    line = string.rep("─", 65) .. " demo-session ─",
    want = { kind = "rule", indent = 0, width = 80, max_width = 80, label = "text" },
  },
  {
    name = "a name of wide characters: characters to display cells",
    line = string.rep("─", 69) .. " 日本語ab ─",
    want = { kind = "rule", indent = 0, width = 77, max_width = 80, label = "text" },
  },
  {
    name = "a name with a combining mark: display cells to characters",
    line = string.rep("─", 73) .. " cafe\204\129 ─",
    want = { kind = "rule", indent = 0, width = 80, max_width = 81, label = "text" },
  },
  {
    name = "dashes then text with no dash at the end",
    line = "─── " .. string.rep("text ", 400),
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a name cut off, with no dash before it",
    line = " a-very-long-name… ─",
    want = { kind = "rule", indent = 1, width = 20, max_width = 20, label = "text" },
  },
  {
    name = "a ↑ label and a name",
    line = "─── ↑ 26 more " .. string.rep("─", 51) .. " demo-session ─",
    want = { kind = "rule", indent = 0, width = 80, max_width = 80, label = "up" },
  },
  {
    name = "a ↑ label and a name cut off after two spaces",
    line = "─── ↑ 26 more  a-very-long-name… ─",
    want = { kind = "rule", indent = 0, width = 34, max_width = 34, label = "up" },
  },
  {
    name = "a ↓ label and a name",
    line = "─── ↓ 26 more " .. string.rep("─", 51) .. " demo-session ─",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "two text labels",
    line = "─── a ─── b ─",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a title after four dashes",
    line = "──── Title " .. string.rep("─", 69),
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a title after two dashes",
    line = "── Title ──",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label before two dashes",
    line = "──── Title ──",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label with no dash before it and two after it",
    line = " Title ──",
    want = { kind = "other", indent = 1 },
  },
  {
    name = "a ↑ label with no dash before it",
    line = " ↑ 3 more ──",
    want = { kind = "other", indent = 1 },
  },
  {
    name = "a label with two spaces before it",
    line = "───  a ───",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label with no space after it",
    line = "─── a───",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label at the end",
    line = "─── a",
    want = { kind = "other", indent = 0 },
  },
  {
    name = "a label at the start",
    line = "a ───",
    want = { kind = "other", indent = 0 },
  },
  { name = "a prompt", line = "❯ fix the bug", want = { kind = "prompt", indent = 0, command = false } },
  { name = "an empty prompt", line = "❯", want = { kind = "prompt", indent = 0, command = false } },
  {
    name = "a no-break space after the ❯",
    line = "❯" .. NBSP .. "text",
    want = { kind = "prompt", indent = 0, command = false },
  },
  {
    name = "a slash command after a no-break space",
    line = "❯" .. NBSP .. "/clear",
    want = { kind = "prompt", indent = 0, command = true },
  },
  {
    name = "a slash command after a space",
    line = "❯ /clear",
    want = { kind = "prompt", indent = 0, command = true },
  },
  { name = "a shell prompt", line = "!", want = { kind = "prompt", indent = 0, command = false } },
  { name = "a shell prompt and a space", line = "! ls", want = { kind = "prompt", indent = 0, command = false } },
  {
    name = "a shell prompt and a no-break space",
    line = "!" .. NBSP .. "ls",
    want = { kind = "prompt", indent = 0, command = false },
  },
  { name = "a ! that isn't a prompt", line = "!important", want = { kind = "other", indent = 0 } },
  { name = "a choice in the first column", line = "❯ 1. Yes", want = { kind = "choice", indent = 0, menu = false } },
  { name = "a choice after one space", line = " ❯ 1. Yes", want = { kind = "choice", indent = 1, menu = false } },
  { name = "a bordered choice", line = "  │ ❯ Yes │", want = { kind = "choice", indent = 2, menu = false } },
  { name = "a choice indented by two spaces", line = "  ❯ ls", want = { kind = "choice", indent = 2, menu = false } },
  {
    name = "the slash-command menu's entry",
    line = "  ❯ /clear   Start a new session",
    want = { kind = "choice", indent = 2, menu = true },
  },
  { name = "a dialog choice with a slash", line = " ❯ /tmp/a", want = { kind = "choice", indent = 1, menu = false } },
  { name = "a tool result", line = "  ⎿ x", want = { kind = "result", indent = 2 } },
  { name = "a tool result in the first column", line = "⎿ x", want = { kind = "result", indent = 0 } },
  { name = "a ❯ in typed text", line = "  a ❯ b", want = { kind = "indented", indent = 2 } },
  { name = "a ❯ in a status line", line = "  ~/dev ❯ main", want = { kind = "indented", indent = 2 } },
  { name = "a rule-like line inside the box", line = "  ────", want = { kind = "indented", indent = 2 } },
  { name = "the mode footer", line = "  ⏵⏵ auto mode on", want = { kind = "indented", indent = 2 } },
  { name = "output", line = "⏺ an answer", want = { kind = "other", indent = 0 } },
  { name = "dialog text", line = " Do you want to proceed?", want = { kind = "other", indent = 1 } },
}

for _, case in ipairs(classify_cases) do
  T["classify()"][case.name] = function()
    eq(require("duet.agents.claude.screen").classify(case.line), case.want)
  end
end

local captures = dofile("tests/captures/load.lua")

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  {
    name = "a closed box",
    slug = "input-prompt",
    box = { top = 5, first = 6, close = 7, scrolled = false, cut = false },
    below = { first = 8, last = 9 },
  },
  {
    name = "a closed box with nothing below",
    slug = "input-prompt-with-typed-text-and-trailing-spaces",
    box = { top = 1, first = 2, close = 3, scrolled = false, cut = false },
    below = { first = 4, last = 3 },
  },
  {
    name = "a box cut off at the bottom",
    slug = "a-multi-line-input-cut-off-at-the-bottom",
    box = { top = 1, first = 2, scrolled = false, cut = true },
  },
  {
    name = "a scrolled box under a ↑ rule",
    slug = "a-scrolled-input-the-top-rule-is-labelled-up-n-more",
    box = { top = 2, first = 3, close = 6, scrolled = true, cut = false },
    below = { first = 7, last = 7 },
  },
  {
    name = "a scrolled box over a ↓ rule",
    slug = "a-scrolled-input-the-closing-rule-is-labelled-down-n-more",
    box = { top = 1, first = 2, close = 5, scrolled = true, cut = false },
    below = { first = 6, last = 6 },
  },
  {
    name = "a scrolled box with both rules labelled",
    slug = "a-scrolled-input-captured-both-rules-labelled",
    box = { top = 2, first = 3, close = 22, scrolled = true, cut = false },
    below = { first = 23, last = 23 },
  },
  {
    name = "a scrolled box cut off at the bottom",
    slug = "a-scrolled-input-captured-cut-off-at-the-bottom",
    box = { top = 3, first = 4, scrolled = true, cut = true },
  },
  {
    name = "a box under a top rule with a text label",
    slug = "real-2.1.332-name-label",
    box = { top = 35, first = 36, close = 37, scrolled = false, cut = false },
    below = { first = 38, last = 38 },
  },
  {
    name = "a scrolled box under a rule with a ↑ label and a name",
    slug = "real-2.1.332-name-label-scrolled",
    box = { top = 22, first = 23, close = 37, scrolled = true, cut = false },
    below = { first = 38, last = 38 },
  },
  {
    name = "a box cut off at the bottom under a top rule with a text label",
    slug = "a-box-under-a-history-label-cut-off-at-the-bottom",
    box = { top = 2, first = 3, scrolled = false, cut = true },
  },
  { name = "no box", slug = "empty-screen" },
  { name = "a dialog", slug = "a-permission-dialog" },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    local capture = captures.get("claude", case.slug)
    local parsed = require("duet.agents.claude.screen").parse(capture.lines)
    eq(parsed.box, case.box)
    eq(parsed.below, case.below)
    eq(parsed.reason, capture.reason)
    eq(#parsed.lines, #capture.lines)
  end
end

-- Every capture: read_screen gives the input it shows (the typed text) and whether the agent
-- works, or why it is not ready. Each ready capture says busy (true, false or unknown), so each
-- was checked (#479).
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input as the typed text: without the prompt row's `❯` and the space
---(or no-break space) after it, and the two-space indent of the other rows; shell mode's `!`
---stays. A placeholder the captures show (`Try "…"`, `Press up to edit queued messages`) in
---the prompt row, with only blank rows after it, is the empty input "".
---@param box string
---@return string
local function typed(box)
  local rows = vim.split(box, "\n", { plain = true })
  local prompt = vim.startswith(rows[1], "❯") or vim.startswith(rows[1], "!")
  for i, row in ipairs(rows) do
    if i == 1 and prompt then
      rows[i] = row:gsub("^❯\194\160", ""):gsub("^❯ ?", "")
    else
      rows[i] = row:gsub("^  ", "")
    end
  end
  local placeholder = rows[1]:find('^Try ".*"$') or rows[1] == "Press up to edit queued messages"
  if prompt and placeholder and not table.concat(rows, "", 2):find("%S") then
    return ""
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("claude")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready Claude capture needs a busy line")
    end
    local want = capture.ready
        and { ready = true, input = typed(assert(capture.input, "a ready capture has an input")), busy = capture.busy }
      or { ready = false, reason = capture.reason }
    eq(claude():read_screen(capture.lines), want)
  end
end

-- The input of some captures, written out rather than derived by `typed` above.
local capture_input_cases = {
  { slug = "input-prompt", input = "" },
  { slug = "real-2.1.332-ready-start", input = "" },
  { slug = "real-2.1.332-status-line", input = "" },
  { slug = "real-2.1.337-queued-message", input = "" },
  { slug = "real-2.1.332-history-label", input = "!\194\160echo hi" },
  {
    slug = "real-2.1.337-interrupted-thinking",
    input = "Think carefully, then write a 700-word story about a lighthouse. No tools.",
  },
}
for _, case in ipairs(capture_input_cases) do
  T["read_screen()"]["the input of capture " .. case.slug] = function()
    eq(claude():read_screen(captures.get("claude", case.slug).lines).input, case.input)
  end
end

-- The prompt row as the typed text: the placeholder, whole or cut to the width, is the empty
-- input; `❯` and the space or no-break space after it go, shell mode's `!` stays.
local typed_cases = {
  { name = "the placeholder", row = '❯ Try "how do I log an error?"', want = "" },
  { name = "the placeholder shortened", row = '❯ Try "create a util logging.py that…"', want = "" },
  {
    name = "the placeholder wrapped",
    row = '❯ Try "write a test for',
    more = { '  <filepath>"' },
    want = "",
  },
  -- Claude Code wraps its placeholder rather than cut it: without a closing quote or a `…`
  -- it is typed text, on one row or more.
  { name = "a start of the placeholder is typed", row = '❯ Try "write a test for', want = 'Try "write a test for' },
  {
    name = "a draft that starts like the placeholder",
    row = '❯ Try "the fix in a.lua',
    more = { "  then run the tests" },
    want = 'Try "the fix in a.lua\nthen run the tests',
  },
  {
    name = "a placeholder-like paragraph, a blank row, then more",
    row = '❯ Try "a"',
    more = { "", '  "b"' },
    want = 'Try "a"\n\n"b"',
  },
  {
    name = "more rows than a placeholder wraps over",
    row = '❯ Try "one',
    more = { "  two", "  three", '  four"' },
    want = 'Try "one\ntwo\nthree\nfour"',
  },
  { name = "an empty box", row = "❯", want = "" },
  { name = "typed text after a no-break space", row = "❯\194\160fix it", want = "fix it" },
  { name = "typed text after a space", row = "❯ fix it", want = "fix it" },
  { name = "typed text that starts like the placeholder", row = '❯ Try "x" now', want = 'Try "x" now' },
  { name = "shell mode keeps its bang", row = "! ls", want = "! ls" },
  { name = "shell mode, nothing typed", row = "!", want = "!" },
  { name = "queued messages", row = "❯\194\160Press up to edit queued messages", want = "" },
  {
    name = "queued messages, Enter sends them",
    row = "❯\194\160Press up to edit queued messages, Enter to send them now",
    want = "",
  },
  { name = "queued messages cut to the width", row = "❯\194\160Press up to edit queu…", want = "" },
  {
    name = "queued messages wrapped",
    row = "❯\194\160Press up to edit queued messages,",
    more = { "  Enter to send them now" },
    want = "",
  },
  { name = "a placeholder with a blank row after it", row = '❯ Try "fix it"', more = { "" }, want = "" },
  { name = "a message taken back", row = "❯\194\160Taking your message back…", want = "" },
  { name = "a message to a teammate", row = "❯\194\160Message @researcher…", want = "" },
  { name = "the start screen's suggestion", row = "❯\194\160Describe something to build, change, or fix", want = "" },
  { name = "a short start of a placeholder is typed", row = "❯ Press up", want = "Press up" },
  -- A start of a placeholder counts only when shortened with a `…`.
  { name = "a draft that starts a placeholder", row = "❯ Describe something", want = "Describe something" },
  { name = "a longer draft that starts one", row = "❯ Press up to edit queued", want = "Press up to edit queued" },
  { name = "a short start with a `…` is typed", row = "❯ Press up…", want = "Press up…" },
  {
    name = "more than a placeholder is typed",
    row = "❯ Press up to edit queued messages now",
    want = "Press up to edit queued messages now",
  },
  {
    name = "a placeholder then typed rows is typed",
    row = "❯ Press up to edit queued messages",
    more = { "  and more" },
    want = "Press up to edit queued messages\nand more",
  },
}
for _, case in ipairs(typed_cases) do
  T["read_screen()"]["the typed text: " .. case.name] = function()
    local lines = vim.deepcopy(captures.get("claude", "input-prompt").lines)
    lines[6] = case.row
    for i, row in ipairs(case.more or {}) do
      table.insert(lines, 6 + i, row)
    end
    eq(claude():read_screen(lines).input, case.want)
  end
end

-- With 'ambiwidth' "double", "─" and "↑" take two columns each: rules are compared by
-- their length in characters, not their display width.
T["read_screen()"]["a scrolled input with 'ambiwidth' double"] = function()
  local capture = captures.get("claude", "a-scrolled-input-captured-the-top-rule-labelled")
  local saved = vim.o.ambiwidth
  vim.o.ambiwidth = "double"
  local ok, state = pcall(claude().read_screen, claude(), capture.lines)
  vim.o.ambiwidth = saved
  eq(ok, true)
  eq(state.ready, true)
end

-- The same with a name in the top rule: Claude Code counts an ambiguous-width character
-- (Cyrillic, `…`) as one cell, a wide one (CJK) as two, whatever 'ambiwidth' says.
for _, slug in ipairs({
  "real-2.1.332-name-label-scrolled",
  "real-2.1.332-name-label-wide",
  "real-2.1.332-name-label-truncated",
  "real-2.1.332-name-label-truncated-scrolled",
  "a-name-of-ambiguous-width-characters",
}) do
  T["read_screen()"][slug .. " with 'ambiwidth' double"] = function()
    local capture = captures.get("claude", slug)
    local saved = vim.o.ambiwidth
    vim.o.ambiwidth = "double"
    local ok, state = pcall(claude().read_screen, claude(), capture.lines)
    vim.o.ambiwidth = saved
    eq(ok, true)
    eq(state.ready, true)
  end
end

-- #319: whether Claude Code is signed in, from `claude auth status` (2.1.332's JSON).
T["auth_report()"] = MiniTest.new_set()

local NOT_TOLD = "could not tell whether claude is signed in: "
local auth_cases = {
  {
    name = "signed in: the method, never the account",
    result = {
      code = 0,
      stdout = '{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.example","orgName":"Org"}\n',
      stderr = "",
    },
    want = { level = "ok", message = "claude: signed in (claude.ai)" },
  },
  {
    name = "signed in, no method",
    result = { code = 0, stdout = '{"loggedIn":true}', stderr = "" },
    want = { level = "ok", message = "claude: signed in" },
  },
  {
    name = "not signed in (exit 1)",
    result = { code = 1, stdout = '{"loggedIn":false,"authMethod":"none"}\n', stderr = "" },
    want = {
      level = "warn",
      message = "claude: not signed in",
      advice = { "Run `claude auth login`, or run claude in a terminal and sign in" },
    },
  },
  {
    name = "JSON without loggedIn: nothing of it shown",
    result = { code = 0, stdout = '{"email":"a@b.example"}', stderr = "" },
    want = { level = "info", message = NOT_TOLD .. "`claude auth status` gave no loggedIn" },
  },
  {
    name = "an old CLI without the subcommand",
    result = { code = 1, stdout = "", stderr = "error: unknown command 'auth'\nmore\n" },
    want = {
      level = "info",
      message = NOT_TOLD .. "`claude auth status` exited with 1: error: unknown command 'auth'",
    },
  },
  {
    name = "not JSON, exit 0: stdout not shown",
    result = { code = 0, stdout = "\n  Signed in as a@b.example  \n", stderr = "" },
    want = { level = "info", message = NOT_TOLD .. "`claude auth status` gave no JSON" },
  },
  {
    name = "a failure with stdout only: stdout not shown",
    result = { code = 2, stdout = "Account: a@b.example\n", stderr = "" },
    want = { level = "info", message = NOT_TOLD .. "`claude auth status` exited with 2" },
  },
  {
    name = "a timeout",
    result = { code = 124, signal = 9, stdout = "", stderr = "" },
    want = { level = "info", message = NOT_TOLD .. "`claude auth status` did not answer in time" },
  },
  {
    name = "the command could not run",
    result = "ENOENT: no such file or directory\nstack traceback: …",
    want = { level = "info", message = NOT_TOLD .. "ENOENT: no such file or directory" },
  },
}

for _, case in ipairs(auth_cases) do
  T["auth_report()"][case.name] = function()
    eq(require("duet.agents.claude").auth_report(case.result), case.want)
  end
end

-- `claude auth status` came with Claude Code 2.1.40.
T["has_auth_status()"] = MiniTest.new_set({
  parametrize = {
    { "the first release with it", "2.1.40 (Claude Code)\n", true },
    { "the release before", "2.1.39 (Claude Code)\n", false },
    { "a later patch", "2.1.332 (Claude Code)", true },
    { "a later minor", "2.2.0 (Claude Code)", true },
    { "a later major", "3.0.0", true },
    { "an earlier minor, higher patch", "2.0.99 (Claude Code)", false },
    { "an earlier major", "1.9.99", false },
    { "the first version in the output", "claude 2.1.39 (built with node 22.1.0)", false },
    { "no version", "Claude Code", vim.NIL },
    { "two numbers only", "2.1 (Claude Code)", vim.NIL },
    { "nothing", "", vim.NIL },
  },
})

T["has_auth_status()"]["%s"] = function(_, output, want)
  local got = require("duet.agents.claude").has_auth_status(output)
  eq(got == nil and vim.NIL or got, want)
end

-- The hook event StopFailure came with Claude Code 2.1.78.
T["has_stop_failure()"] = MiniTest.new_set({
  parametrize = {
    { "the first release with it", "2.1.78 (Claude Code)\n", true },
    { "the release before", "2.1.77 (Claude Code)\n", false },
    { "a later patch", "2.1.337 (Claude Code)", true },
    { "a later minor", "2.2.0 (Claude Code)", true },
    { "an earlier minor, higher patch", "2.0.99 (Claude Code)", false },
    { "no version", "Claude Code", vim.NIL },
    { "nothing", "", vim.NIL },
  },
})

T["has_stop_failure()"]["%s"] = function(_, output, want)
  local got = require("duet.agents.claude").has_stop_failure(output)
  eq(got == nil and vim.NIL or got, want)
end

-- #476: the changelog names the hook event PostToolUseFailure from Claude Code 2.1.119 on.
T["has_post_tool_use_failure()"] = MiniTest.new_set({
  parametrize = {
    { "the first release with it", "2.1.119 (Claude Code)\n", true },
    { "the release before", "2.1.118 (Claude Code)\n", false },
    { "a later patch", "2.1.337 (Claude Code)", true },
    { "a later minor", "2.2.0 (Claude Code)", true },
    { "an earlier minor, higher patch", "2.0.200 (Claude Code)", false },
    { "no version", "Claude Code", vim.NIL },
    { "nothing", "", vim.NIL },
  },
})

T["has_post_tool_use_failure()"]["%s"] = function(_, output, want)
  local got = require("duet.agents.claude").has_post_tool_use_failure(output)
  eq(got == nil and vim.NIL or got, want)
end

-- A PreToolUse hook answers AskUserQuestion with `updatedInput` from Claude Code 2.1.85 on.
T["has_question_hook()"] = MiniTest.new_set({
  parametrize = {
    { "the first release with it", "2.1.85 (Claude Code)\n", true },
    { "the release before", "2.1.84 (Claude Code)\n", false },
    { "a later patch", "2.1.337 (Claude Code)", true },
    { "a later minor", "2.2.0 (Claude Code)", true },
    { "an earlier minor, higher patch", "2.0.200 (Claude Code)", false },
    { "no version", "Claude Code", vim.NIL },
    { "nothing", "", vim.NIL },
  },
})

T["has_question_hook()"]["%s"] = function(_, output, want)
  local got = require("duet.agents.claude").has_question_hook(output)
  eq(got == nil and vim.NIL or got, want)
end

-- A notice a wrapper prints before Claude's version, with an older or a newer number, changes no
-- answer.
T["version past a notice"] = MiniTest.new_set({
  parametrize = {
    { "has_auth_status", "2.1.40 (Claude Code)\n", true },
    { "has_auth_status", "2.1.39 (Claude Code)\n", false },
    { "has_stop_failure", "2.1.200 (Claude Code)\n", true },
    { "has_stop_failure", "2.1.77 (Claude Code)\n", false },
    { "has_post_tool_use_failure", "2.1.200 (Claude Code)\n", true },
    { "has_post_tool_use_failure", "2.1.118 (Claude Code)\n", false },
    { "has_question_hook", "2.1.200 (Claude Code)\n", true },
    { "has_question_hook", "2.1.84 (Claude Code)\n", false },
  },
})

T["version past a notice"]["works"] = function(fn, version, want)
  local claude_ = require("duet.agents.claude")
  eq(claude_[fn](version), want)
  for _, notice in ipairs({ "Update available: node 0.5.1\n", "Now using node v22.1.0\n" }) do
    eq(claude_[fn](notice .. version), want)
  end
end

return T
