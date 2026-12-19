local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local captures = dofile("tests/captures/load.lua")
local eq = MiniTest.expect.equality

local saved_home, saved_marker

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
      saved_home, saved_marker = vim.env.KIRO_HOME, vim.env.DUET_KIRO_HOME
      vim.env.KIRO_HOME, vim.env.DUET_KIRO_HOME = nil, nil
    end,
    post_case = function()
      vim.env.KIRO_HOME, vim.env.DUET_KIRO_HOME = saved_home, saved_marker
    end,
  },
})

local RUN = "/run/duet/s1"
local HOME = RUN .. "/kiro-home"
local AGENT_FILE = HOME .. "/agents/duet-nvim.json"
local SKILLS = RUN .. "/skills"

---The user's default Kiro home.
---@return string
local function default_home()
  return vim.fs.joinpath(vim.fs.normalize(assert(vim.uv.os_homedir())), ".kiro")
end

local function kiro()
  return assert(require("duet.agents").get("kiro"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local SKILL = { name = "explain", description = 'Walk "them" through', content = "Do it.\n" }
local SKILL_MD = '---\nname: "explain"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n'

local DESCRIPTION = "duet.nvim: the Neovim this Kiro runs in: open files, show documents, ask for reviews"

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

---The agent file of `plan`, decoded.
---@param plan duet.LaunchPlan
---@return table
local function agent_file(plan)
  local text = assert(files(plan)[AGENT_FILE], "no agent file")
  return vim.json.decode(text)
end

---Kiro's default agent's resources, then the user home's skills, then `extra`.
---@param user_home string
---@param extra? string[]
---@return string[]
local function resources(user_home, extra)
  return vim.list_extend({
    "file://AmazonQ.md",
    "file://AGENTS.md",
    "file://README.md",
    "skill://.kiro/skills/*/SKILL.md",
    "skill://" .. user_home .. "/skills/*/SKILL.md",
  }, extra or {})
end

---The agent file for `user_home`, with `extra` over it.
---@param user_home string
---@param extra? table
---@return table
local function config(user_home, extra)
  return vim.tbl_extend("force", {
    name = "duet-nvim",
    description = DESCRIPTION,
    mcpServers = {},
    tools = { "*" },
    includeMcpJson = true,
    resources = resources(user_home),
    permissions = { rules = { { capability = "fs_read", match = { "./**" }, effect = "allow" } } },
  }, extra or {})
end

---The plan's mirrors for the user's Kiro home `user_home`.
---@param user_home string
---@return duet.LaunchMirror[]
local function mirrors(user_home)
  return {
    { path = HOME, source = user_home },
    { path = HOME .. "/agents", source = user_home .. "/agents" },
  }
end

T["launch()"] = MiniTest.new_set()

local ARGV = { "kiro-cli", "chat", "--v3", "--agent", "duet-nvim" }

local launch_cases = {
  {
    name = "nothing offered: duet's agent with no server, prompt or skill",
    spec = {},
    argv = ARGV,
    config = config(default_home()),
  },
  {
    name = "the system prompt: the agent's prompt",
    spec = { system_prompt = 'Use duet.\nCall "open_file".' },
    argv = ARGV,
    config = config(default_home(), { prompt = 'Use duet.\nCall "open_file".' }),
  },
  {
    name = "an mcp server: the agent's mcpServers, with no timeout",
    spec = { mcp = MCP, tool_timeout_ms = 1000 },
    argv = ARGV,
    config = config(default_home(), {
      mcpServers = {
        duet = { command = "/bin/nvim", args = { "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } },
      },
    }),
  },
  {
    name = "skills: SKILL.md files in the run dir, each a skill:// resource",
    spec = { skills = { SKILL, { name = "other-skill", description = "d", content = "c" } } },
    argv = ARGV,
    config = config(default_home(), {
      resources = resources(default_home(), {
        "skill://" .. SKILLS .. "/explain/SKILL.md",
        "skill://" .. SKILLS .. "/other-skill/SKILL.md",
      }),
    }),
    files = {
      [SKILLS .. "/explain/SKILL.md"] = SKILL_MD,
      [SKILLS .. "/other-skill/SKILL.md"] = '---\nname: "other-skill"\ndescription: "d"\n---\n\nc\n',
    },
  },
  {
    name = "everything, with the user's args after chat's and their env",
    opts = { args = { "--model", "claude-sonnet-4" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, system_prompt = "hi", skills = { SKILL }, tool_timeout_ms = 1000 },
    argv = vim.list_extend(vim.deepcopy(ARGV), { "--model", "claude-sonnet-4" }),
    env = { EXTRA = "1" },
    config = config(default_home(), {
      prompt = "hi",
      mcpServers = {
        duet = { command = "/bin/nvim", args = { "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } },
      },
      resources = resources(default_home(), { "skill://" .. SKILLS .. "/explain/SKILL.md" }),
    }),
    files = { [SKILLS .. "/explain/SKILL.md"] = SKILL_MD },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "/opt/kiro/bin/kiro-cli" } },
    spec = {},
    argv = { "/opt/kiro/bin/kiro-cli", "chat", "--v3", "--agent", "duet-nvim" },
    config = config(default_home()),
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { kiro = case.opts } })
    local plan = kiro():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(plan.env, vim.tbl_extend("force", case.env or {}, { KIRO_HOME = HOME, DUET_KIRO_HOME = default_home() }))
    eq(agent_file(plan), case.config)
    local by_path = files(plan)
    by_path[AGENT_FILE] = nil
    eq(by_path, case.files or {})
    eq(plan.mirrors, mirrors(default_home()))
    -- Kiro refuses a link for its session-relationships: the session home has its own.
    eq(plan.dirs, { HOME .. "/session-relationships" })
  end
end

T["launch()"]["writes no V2-only field, and empty objects as objects"] = function()
  local plan = kiro():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  local text = files(plan)[AGENT_FILE]
  eq(text:find('"env":{}', 1, true) ~= nil, true)
  for _, field in ipairs({ "toolsSettings", "allowedTools", "toolAliases", "hooks", "prompt" }) do
    eq({ field, text:find('"' .. field .. '"', 1, true) }, { field, nil })
  end
  eq(files(kiro():launch(spec()))[AGENT_FILE]:find('"mcpServers":{}', 1, true) ~= nil, true)
end

---`word` quoted for a POSIX shell, as the adapter quotes a hook command's words.
---@param word string
---@return string
local function sh_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

-- A hook command whose words need quoting: a space and a quote in its paths.
local HOOK_CMD = { "/opt/my nvim/bin/nvim", "-l", "/p/it's/hook.lua", "status" }
local HOOK_LINE = [['/opt/my nvim/bin/nvim' -l '/p/it'\''s/hook.lua' status]]

---The spec's hooks of the status hook on `events`, each with HOOK_CMD.
---@param events string[]
---@return duet.HookSpec[]
local function status_hooks(events)
  return vim.tbl_map(function(event)
    return { name = "status", event = event, command = HOOK_CMD, timeout_s = 30, async = true }
  end, events)
end

---The agent's `hooks` entry of the status hook on `event`.
---@param event string
---@return table
local function status_entry(event)
  return {
    name = "duet-status-" .. event,
    trigger = event,
    timeout = 30,
    action = { type = "command", command = HOOK_LINE },
  }
end

T["launch()"]["writes each hook as an entry of the agent's hooks, its command quoted for the shell"] = function()
  local hooks = status_hooks({ "UserPromptSubmit", "Stop" })
  hooks[#hooks + 1] = { name = "other", event = "PreToolUse", matcher = "shell", command = { "/bin/x" } }
  local plan = kiro():launch(spec({ hooks = hooks }))
  eq(agent_file(plan).hooks, {
    status_entry("UserPromptSubmit"),
    status_entry("Stop"),
    {
      name = "duet-other-PreToolUse",
      trigger = "PreToolUse",
      matcher = "shell",
      action = { type = "command", command = "/bin/x" },
    },
  })
  -- No env: Kiro runs a hook in its own environment, which has duet's variables.
  eq(files(plan)[AGENT_FILE]:find('"env"', 1, true), nil)
end

T["launch()"]["the hook command runs as given through a shell"] = function()
  local line = agent_file(kiro():launch(spec({ hooks = status_hooks({ "Stop" }) }))).hooks[1].action.command
  local result = vim.system({ "sh", "-c", "printf '%s\\n' " .. line }):wait()
  eq(result.stdout, table.concat(HOOK_CMD, "\n") .. "\n")
end

-- Each case: its name, `spec.version` (false: none) and the events of the agent's hooks.
T["launch()"]["leaves PermissionRequest out of a Kiro before 3.4.0"] = MiniTest.new_set({
  parametrize = {
    { "3.3.0", "kiro-cli 3.3.0", { "UserPromptSubmit", "Stop", "PostToolUse" } },
    { "3.4.0", "kiro-cli 3.4.0", { "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" } },
    { "3.10.2", "kiro-cli 3.10.2", { "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" } },
    { "unknown", false, { "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" } },
    { "no version in it", "kiro-cli dev", { "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" } },
  },
})

T["launch()"]["leaves PermissionRequest out of a Kiro before 3.4.0"]["works"] = function(_, version, want)
  local hooks = status_hooks({ "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" })
  local plan = kiro():launch(spec({ hooks = hooks, version = version or nil }))
  eq(
    vim.tbl_map(function(entry)
      return entry.trigger
    end, agent_file(plan).hooks),
    want
  )
end

T["launch()"]["refuses a hook command that is not UTF-8"] = function()
  local hooks = { { name = "status", event = "Stop", command = { "/p/\255/hook" } } }
  local ok, err = pcall(kiro().launch, kiro(), spec({ hooks = hooks }))
  eq(ok, false)
  eq(tostring(err):find("is not valid UTF-8", 1, true) ~= nil, true)
end

T["launch()"]["writes args as an array for a one-word mcp command"] = function()
  local plan = kiro():launch(spec({ mcp = vim.tbl_extend("force", MCP, { command = { "/bin/duet-mcp" } }) }))
  eq(files(plan)[AGENT_FILE]:find('"args":[]', 1, true) ~= nil, true)
  eq(agent_file(plan).mcpServers.duet, { command = "/bin/duet-mcp", args = {}, env = { NVIM = "/s.sock" } })
end

-- The user's Kiro home, as Kiro finds it: the session home mirrors it.
local home_cases = {
  { name = "unset: ~/.kiro", want = default_home },
  { name = "the editor's $KIRO_HOME", vim_env = "/data/kiro", want = "/data/kiro" },
  {
    name = "agents.kiro.env's KIRO_HOME, over the editor's",
    env = "/cfg/kiro/",
    vim_env = "/data/kiro",
    want = "/cfg/kiro",
  },
  { name = "a relative path: ~/.kiro", vim_env = "kiro", want = default_home },
  { name = "/: ~/.kiro", vim_env = "/", want = default_home },
  {
    name = "the home dir: ~/.kiro",
    vim_env = function()
      return assert(vim.uv.os_homedir())
    end,
    want = default_home,
  },
  -- The session home of an outer duet session, which an agent's terminal inherits with the
  -- marker, DUET_KIRO_HOME: the home that session mirrors.
  {
    name = "an outer duet session's home, with the marker: the marker's",
    vim_env = "/run/duet/s0/kiro-home",
    vim_marker = "/cfg/kiro",
    want = "/cfg/kiro",
  },
  {
    name = "agents.kiro.env's outer session home and marker, over the editor's",
    env = "/run/duet/s0/kiro-home",
    marker = "/cfg/kiro/",
    vim_env = "/data/kiro",
    vim_marker = "/data/kiro",
    want = "/cfg/kiro",
  },
  {
    name = "agents.kiro.env's outer session home, the editor's marker",
    env = "/run/duet/s0/kiro-home",
    vim_marker = "/data/kiro",
    want = "/data/kiro",
  },
  -- An outer session's Neovim may have another run root than this one's: its home is known by its shape.
  {
    name = "a session home under another run root, with the marker: the marker's",
    vim_env = "/var/folders/x/nvim.u/OTHER/duet/abc/kiro-home",
    vim_marker = "/cfg/kiro",
    want = "/cfg/kiro",
  },
  -- The shape alone changes nothing: a user's own home may have it.
  {
    name = "a session-shaped home without the marker: kept",
    vim_env = "/run/duet/s0/kiro-home",
    want = "/run/duet/s0/kiro-home",
  },
  {
    name = "a session-shaped home with a relative marker: kept",
    vim_env = "/run/duet/s0/kiro-home",
    vim_marker = "kiro",
    want = "/run/duet/s0/kiro-home",
  },
  {
    name = "a session-shaped home with the home dir as the marker: kept",
    vim_env = "/run/duet/s0/kiro-home",
    vim_marker = function()
      return assert(vim.uv.os_homedir())
    end,
    want = "/run/duet/s0/kiro-home",
  },
  -- The marker matters only for a session-shaped home.
  {
    name = "a home not session-shaped, with the marker: kept",
    vim_env = "/data/kiro",
    vim_marker = "/cfg/kiro",
    want = "/data/kiro",
  },
  { name = "unset, with the marker: ~/.kiro", vim_marker = "/cfg/kiro", want = default_home },
  { name = "a sibling of duet's run root: kept", vim_env = "/run/duet-other/kiro", want = "/run/duet-other/kiro" },
  { name = "a path ending in kiro-home only: kept", vim_env = "/data/kiro-home", want = "/data/kiro-home" },
  {
    name = "kiro-home not under duet/<id>: kept",
    vim_env = "/data/other/abc/kiro-home",
    want = "/data/other/abc/kiro-home",
  },
}

for _, case in ipairs(home_cases) do
  T["launch()"]["the session home mirrors the user's Kiro home: " .. case.name] = function()
    local function value(v)
      return type(v) == "function" and v() or v
    end
    vim.env.KIRO_HOME = value(case.vim_env)
    vim.env.DUET_KIRO_HOME = value(case.vim_marker)
    local env = (case.env or case.marker) and { KIRO_HOME = case.env, DUET_KIRO_HOME = case.marker } or nil
    require("duet.config").setup({ agents = { kiro = { env = env } } })
    local plan = kiro():launch(spec({ skills = { SKILL } }))
    local want = value(case.want)
    eq(plan.mirrors, mirrors(want))
    -- duet's KIRO_HOME wins over the user's, which is the mirror's source; the marker names it.
    eq(plan.env.KIRO_HOME, HOME)
    eq(plan.env.DUET_KIRO_HOME, want)
    eq(agent_file(plan).resources[5], "skill://" .. want .. "/skills/*/SKILL.md")
  end
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "kiro: cannot write kiro-home/agents/duet-nvim.json: '/caf\239\191\189/bridge/mcp.lua' is not valid UTF-8, which it must be",
    },
    {
      "the system prompt",
      { system_prompt = "\255" },
      "kiro: cannot write kiro-home/agents/duet-nvim.json: '\239\191\189' is not valid UTF-8, which it must be",
    },
    {
      "a skill's content",
      { skills = { { name = "tour", description = "d", content = "\255" } } },
      "kiro: cannot write skills/tour/SKILL.md: the skill's content is not valid UTF-8",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(kiro().launch, kiro(), spec(extra))
  eq({ ok, err }, { false, want })
end

T["launch()"]["writes every file, mirror and dir in the run dir"] = function()
  local plan = kiro():launch(spec({ mcp = MCP, skills = { SKILL }, system_prompt = "hi" }))
  eq(#plan.files, 2)
  for _, file in ipairs(plan.files) do
    eq(vim.startswith(file.path, RUN .. "/"), true)
  end
  for _, mirror in ipairs(plan.mirrors) do
    eq(vim.startswith(mirror.path, RUN .. "/"), true)
  end
  local checked = assert(require("duet.launch").check(plan, RUN))
  eq(checked.mirrors, plan.mirrors)
  eq(checked.dirs, plan.dirs)
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  local plan = kiro():launch({
    cwd = "/w",
    session_id = "s",
    run_dir = run_dir,
    mcp = MCP,
    skills = { SKILL },
    system_prompt = "x",
  })
  eq(vim.uv.fs_stat(run_dir), nil)
  eq(plan.mirrors[1].path, run_dir .. "/kiro-home")
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    kiro():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers a Kiro session"] = function()
  -- A Kiro home of no agent and no setting: Kiro's default agent.
  vim.env.KIRO_HOME = h.tmp_dir()
  -- A kiro-cli that says its version, which duet.launch asks.
  local cli = h.tmp_dir() .. "/kiro-cli"
  vim.fn.writefile({ "#!/bin/sh", 'echo "kiro-cli 3.10.2"' }, cli)
  vim.uv.fs_chmod(cli, tonumber("755", 8))
  require("duet.config").setup({ agents = { kiro = { cmd = { cli } } } })
  local launch = require("duet.launch")
  local s = launch.spec(kiro(), assert(launch.options(kiro(), "s1", h.tmp_dir())))
  eq(s.config, nil)
  eq(s.version, "kiro-cli 3.10.2")
  local hook = assert(s.hooks)[1].command
  eq(
    vim.tbl_map(function(spec_hook)
      return { spec_hook.name, spec_hook.event }
    end, s.hooks),
    {
      { "status", "UserPromptSubmit" },
      { "status", "Stop" },
      { "status", "PermissionRequest" },
      { "status", "PostToolUse" },
    }
  )
  local plan = kiro():launch(s)
  local by_path = files(plan)
  local agent = vim.json.decode(by_path[vim.fs.joinpath(s.run_dir, "kiro-home/agents/duet-nvim.json")])
  local command = table.concat(vim.tbl_map(sh_quote, hook), " ")
  eq(agent.hooks, {
    {
      name = "duet-status-UserPromptSubmit",
      trigger = "UserPromptSubmit",
      timeout = 30,
      action = { type = "command", command = command },
    },
    { name = "duet-status-Stop", trigger = "Stop", timeout = 30, action = { type = "command", command = command } },
    {
      name = "duet-status-PermissionRequest",
      trigger = "PermissionRequest",
      timeout = 30,
      action = { type = "command", command = command },
    },
    {
      name = "duet-status-PostToolUse",
      trigger = "PostToolUse",
      timeout = 30,
      action = { type = "command", command = command },
    },
  })
  local server = agent.mcpServers.duet
  eq(vim.list_extend({ server.command }, server.args), s.mcp.command)
  eq(server.env, s.mcp.env)
  eq(agent.prompt, s.system_prompt)
  eq(vim.tbl_contains(agent.resources, "skill://" .. s.run_dir .. "/skills/explain/SKILL.md"), true)
  eq(vim.tbl_contains(agent.resources, "skill://" .. s.run_dir .. "/skills/review-pr/SKILL.md"), false)
  eq(by_path[vim.fs.joinpath(s.run_dir, "skills/explain/SKILL.md")] ~= nil, true)
end

-- The user's agent -----------------------------------------------------------------

-- Each case: its name, the args, the agent's name (false: none) and the args left.
T["split_agent_arg()"] = MiniTest.new_set({
  parametrize = {
    { "none", { "--model", "m" }, false, { "--model", "m" } },
    { "--agent <name>", { "--model", "m", "--agent", "x", "--resume" }, "x", { "--model", "m", "--resume" } },
    { "--agent=<name>", { "--agent=x", "--resume" }, "x", { "--resume" } },
    { "the last one, all taken out", { "--agent", "a", "--agent=b" }, "b", {} },
    { "an --agent with nothing after it: kept, for Kiro", { "--resume", "--agent" }, false, { "--resume", "--agent" } },
    { "an --agent before a flag: kept, for Kiro", { "--agent", "--resume" }, false, { "--agent", "--resume" } },
    { "an empty --agent=: kept, for Kiro", { "--agent=" }, false, { "--agent=" } },
    { "an empty --agent= keeps an earlier name", { "--agent", "a", "--agent=" }, "a", { "--agent=" } },
    { "an empty --agent keeps an earlier name", { "--agent=a", "--agent", "" }, "a", { "--agent", "" } },
    { "after --: kept", { "--agent", "a", "--", "--agent", "b" }, "a", { "--", "--agent", "b" } },
  },
})

T["split_agent_arg()"]["works"] = function(_, args, name, rest)
  local got_name, got_rest = require("duet.agents.kiro").split_agent_arg(args)
  eq({ got_name or false, got_rest }, { name, rest })
end

T["launch()"]["takes the user's --agent out of the command line"] = MiniTest.new_set({
  parametrize = {
    { "--agent <name>", { "--agent", "mine", "--model", "m" } },
    { "--agent=<name>", { "--model", "m", "--agent=mine" } },
  },
})

T["launch()"]["takes the user's --agent out of the command line"]["works"] = function(_, args)
  require("duet.config").setup({ agents = { kiro = { args = args } } })
  eq(kiro():launch(spec()).argv, vim.list_extend(vim.deepcopy(ARGV), { "--model", "m" }))
end

-- A user's agent with a field of each kind.
local USER_AGENT = {
  name = "mine",
  description = "My agent",
  prompt = "Be terse.",
  model = "claude-sonnet-4",
  tools = { "read", "@git" },
  allowedTools = { "read" },
  permissions = { rules = { { capability = "fs_write", effect = "ask" } } },
  hooks = { agentSpawn = { { command = "git status" } } },
  mcpServers = { git = { command = "git-mcp" } },
  resources = { "file://NOTES.md" },
  includeMcpJson = false,
  kiroUpgrade = { from = "v2" },
}

local DUET_SERVER = { command = "/bin/nvim", args = { "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

T["launch()"]["bases duet's agent on the user's: theirs kept, duet's added"] = function()
  local user = vim.deepcopy(USER_AGENT)
  local plan = kiro():launch(spec({
    config = { name = "mine", path = "/h/agents/mine.json", agent = user },
    mcp = MCP,
    system_prompt = "duet's",
    skills = { SKILL },
  }))
  eq(agent_file(plan), {
    name = "duet-nvim",
    description = "My agent",
    prompt = "Be terse.\n\nduet's",
    model = "claude-sonnet-4",
    tools = { "read", "@git", "@duet" },
    allowedTools = { "read" },
    permissions = { rules = { { capability = "fs_write", effect = "ask" } } },
    hooks = { agentSpawn = { { command = "git status" } } },
    mcpServers = { git = { command = "git-mcp" }, duet = DUET_SERVER },
    resources = { "file://NOTES.md", "skill://" .. SKILLS .. "/explain/SKILL.md" },
    includeMcpJson = false,
  })
  -- The user's agent as it was: a copy is changed.
  eq(user, USER_AGENT)
end

-- duet's additions to a user's agent: the agent `user`, the spec's `extra`, and what the fields
-- `want` names come out as.
local based_cases = {
  { name = "no tools: duet's only", user = { name = "mine" }, want = { tools = { "@duet" } } },
  { name = "all tools: kept", user = { tools = { "*" } }, want = { tools = { "*" } } },
  { name = "@duet already: kept", user = { tools = { "@duet", "read" } }, want = { tools = { "@duet", "read" } } },
  { name = "an empty tools list: duet's", user = { tools = {} }, want = { tools = { "@duet" } } },
  {
    name = "a server of theirs named duet: theirs, and no @duet",
    user = { tools = { "read" }, mcpServers = { duet = { command = "theirs" } } },
    want = { tools = { "read" }, mcpServers = { duet = { command = "theirs" } } },
  },
  {
    name = "no MCP server offered: tools as they are",
    user = { tools = { "read" } },
    extra = { mcp = false },
    want = { tools = { "read" } },
  },
  {
    name = "no prompt of theirs: duet's",
    user = {},
    extra = { system_prompt = "duet's" },
    want = { prompt = "duet's" },
  },
  { name = "no system prompt: theirs", user = { prompt = "Be terse." }, want = { prompt = "Be terse." } },
  { name = "neither prompt: none", user = {}, want = { prompt = vim.NIL } },
  { name = "no description: duet's", user = {}, want = { description = DESCRIPTION } },
  {
    name = "no resources: duet's skills",
    user = {},
    extra = { skills = { SKILL } },
    want = { resources = { "skill://" .. SKILLS .. "/explain/SKILL.md" } },
  },
  {
    name = "a server of theirs named duet: no skills of duet's (they call duet's tools)",
    user = { resources = { "file://A.md" }, mcpServers = { duet = { command = "theirs" } } },
    extra = { skills = { SKILL } },
    want = { resources = { "file://A.md" } },
  },
  {
    name = "their keyboardShortcut: left out (Kiro warns about a shortcut twice)",
    user = { keyboardShortcut = "ctrl+shift+r" },
    want = { keyboardShortcut = vim.NIL },
  },
  {
    name = "a null field: left out (Kiro refuses a null)",
    user = { hooks = vim.NIL, model = vim.NIL, tools = vim.NIL },
    want = { hooks = vim.NIL, model = vim.NIL, tools = { "@duet" } },
  },
  {
    name = "no hooks of theirs: duet's",
    user = {},
    extra = { hooks = status_hooks({ "Stop" }) },
    want = { hooks = { status_entry("Stop") } },
  },
  {
    name = "a null hooks: duet's",
    user = { hooks = vim.NIL },
    extra = { hooks = status_hooks({ "Stop" }) },
    want = { hooks = { status_entry("Stop") } },
  },
  {
    name = "their hooks a list (V3): duet's after theirs",
    user = { hooks = { { name = "lint", trigger = "Stop", action = { type = "command", command = "make lint" } } } },
    extra = { hooks = status_hooks({ "UserPromptSubmit", "Stop" }) },
    want = {
      hooks = {
        { name = "lint", trigger = "Stop", action = { type = "command", command = "make lint" } },
        status_entry("UserPromptSubmit"),
        status_entry("Stop"),
      },
    },
  },
  {
    name = "their hooks an object (V2): theirs alone",
    user = { hooks = { agentSpawn = { { command = "git status" } } } },
    extra = { hooks = status_hooks({ "Stop" }) },
    want = { hooks = { agentSpawn = { { command = "git status" } } } },
  },
  {
    name = "no hooks offered: theirs as they are",
    user = { hooks = { { name = "lint", trigger = "Stop", action = { type = "command", command = "make lint" } } } },
    want = { hooks = { { name = "lint", trigger = "Stop", action = { type = "command", command = "make lint" } } } },
  },
}

for _, case in ipairs(based_cases) do
  T["launch()"]["bases duet's agent on the user's: " .. case.name] = function()
    local extra = vim.tbl_extend("force", { mcp = MCP }, case.extra or {})
    if extra.mcp == false then
      extra.mcp = nil
    end
    extra.config = { name = "mine", path = "/h/agents/mine.json", agent = case.user }
    local agent = agent_file(kiro():launch(spec(extra)))
    for field, want in pairs(case.want) do
      eq({ field, agent[field] }, { field, want ~= vim.NIL and want or nil })
    end
    eq(agent.name, "duet-nvim")
  end
end

T["launch()"]["bases duet's agent on the user's: empty objects stay objects"] = function()
  local user = vim.json.decode('{"name":"mine","mcpServers":{},"toolsSettings":{},"tools":[]}')
  local text = files(kiro():launch(spec({ config = { name = "mine", path = "/x", agent = user } })))[AGENT_FILE]
  eq(text:find('"mcpServers":{}', 1, true) ~= nil, true)
  eq(text:find('"toolsSettings":{}', 1, true) ~= nil, true)
  eq(text:find('"tools":[]', 1, true) ~= nil, true)
end

T["launch()"]["bases duet's agent on the user's: an empty hooks object or list is duet's"] = function()
  for _, text in ipairs({ '{"name":"mine","hooks":{}}', '{"name":"mine","hooks":[]}' }) do
    local user = vim.json.decode(text)
    local plan =
      kiro():launch(spec({ hooks = status_hooks({ "Stop" }), config = { name = "mine", path = "/x", agent = user } }))
    eq({ text, agent_file(plan).hooks }, { text, { status_entry("Stop") } })
  end
end

T["launch()"]["bases duet's agent on the user's: writes no null"] = function()
  local user = { name = "mine", hooks = vim.NIL, welcomeMessage = vim.NIL }
  local text = files(kiro():launch(spec({ config = { name = "mine", path = "/x", agent = user } })))[AGENT_FILE]
  eq(text:find("null", 1, true), nil)
end

-- Read-only side sessions: duet's agent file without Kiro's write tools and with a deny of every
-- file write, last; the main session's file as it was.
local WRITE_TOOLS = { "fs_write", "fs_append", "str_replace", "delete_file" }
local WRITE_DENY = { capability = "fs_write", match = { "**" }, effect = "deny" }
local READ_ALLOW = { capability = "fs_read", match = { "./**" }, effect = "allow" }

local read_only_cases = {
  {
    name = "the built-in default agent: after its read allow",
    want = { tools = { "*" }, excludedTools = WRITE_TOOLS, permissions = { rules = { READ_ALLOW, WRITE_DENY } } },
  },
  {
    name = "a user agent with every tool, no exclusions or rules",
    user = { name = "mine", tools = { "*" } },
    want = { tools = { "*" }, excludedTools = WRITE_TOOLS, permissions = { rules = { WRITE_DENY } } },
  },
  {
    name = "a user agent's exclusions and rules first, a tool excluded once",
    user = {
      name = "mine",
      tools = { "*" },
      excludedTools = { "web_fetch", "fs_write" },
      permissions = { mode = "x", rules = { { capability = "shell", effect = "allow" } } },
    },
    want = {
      tools = { "*" },
      excludedTools = { "web_fetch", "fs_write", "fs_append", "str_replace", "delete_file" },
      permissions = { mode = "x", rules = { { capability = "shell", effect = "allow" }, WRITE_DENY } },
    },
  },
  {
    name = "a V2 user agent: both added, its V2 fields kept",
    user = {
      name = "mine",
      tools = { "*" },
      allowedTools = { "fs_read" },
      toolsSettings = { fs_write = { allowedPaths = { "docs/**" } } },
    },
    want = { tools = { "*" }, excludedTools = WRITE_TOOLS, permissions = { rules = { WRITE_DENY } } },
    keep = { allowedTools = { "fs_read" }, toolsSettings = { fs_write = { allowedPaths = { "docs/**" } } } },
  },
  {
    name = "a user agent's values that are not lists: replaced",
    user = { name = "mine", tools = { "*" }, excludedTools = "fs_write", permissions = { rules = { a = 1 } } },
    want = { tools = { "*" }, excludedTools = WRITE_TOOLS, permissions = { rules = { WRITE_DENY } } },
  },
  {
    name = "a user agent's permissions that is not an object: replaced",
    user = { name = "mine", tools = { "*" }, permissions = { "x" } },
    want = { tools = { "*" }, excludedTools = WRITE_TOOLS, permissions = { rules = { WRITE_DENY } } },
  },
}

for _, case in ipairs(read_only_cases) do
  T["launch()"]["read-only: " .. case.name] = function()
    local user = case.user and { name = "mine", path = "/x", agent = case.user } or nil
    local main = agent_file(kiro():launch(spec({ config = vim.deepcopy(user) })))
    local agent = agent_file(kiro():launch(spec({ config = vim.deepcopy(user), read_only = true })))
    eq({ tools = agent.tools, excludedTools = agent.excludedTools, permissions = agent.permissions }, case.want)
    -- The rest as the main session's, which has none of it.
    eq(main.excludedTools, case.user and case.user.excludedTools)
    for _, rule in ipairs(main.permissions and main.permissions.rules or {}) do
      eq(rule.effect == "deny", false)
    end
    for key, value in pairs(case.keep or {}) do
      eq(agent[key], value)
    end
    agent.excludedTools, agent.permissions, main.excludedTools, main.permissions = nil, nil, nil, nil
    eq(agent, main)
  end
end

T["launch()"]["read-only: the command line as the main session's"] = function()
  require("duet.config").setup({ agents = { kiro = { args = { "--model", "m", "--trust-all-tools" } } } })
  local main = kiro():launch(spec())
  local side = kiro():launch(spec({ read_only = true }))
  eq(side.argv, main.argv)
  eq(side.fork_off, nil)
end

-- A side session leaves out the user's flags that reopen a conversation; a main one keeps them.
local side_cases = {
  { name = "--resume", args = { "--resume", "--model", "m" }, side = { "--model", "m" } },
  { name = "-r and --resume-picker", args = { "-r", "--resume-picker", "--model", "m" }, side = { "--model", "m" } },
  {
    name = "--resume-id with its value, and an = form",
    args = { "--resume-id", "k9", "--resume-id=k8", "--trust-all-tools" },
    side = { "--trust-all-tools" },
  },
  { name = "from a --, kept", args = { "--resume", "--", "--resume" }, side = { "--", "--resume" } },
}

for _, case in ipairs(side_cases) do
  T["launch()"]["a side session: " .. case.name] = function()
    require("duet.config").setup({ agents = { kiro = { args = case.args } } })
    local main = kiro():launch(spec())
    local start = vim.list_slice(main.argv, 1, #main.argv - #case.args)
    eq(vim.list_slice(main.argv, #start + 1), case.args)
    eq(kiro():launch(spec({ side = true })).argv, vim.list_extend(vim.deepcopy(start), case.side))
    -- A fork it cannot make changes nothing.
    eq(kiro():launch(spec({ side = true, fork = "k1" })).argv, vim.list_extend(vim.deepcopy(start), case.side))
  end
end

-- A restart resumes the project's conversation by id (`--resume-id <id>`, after the user's args) in
-- place of their -r or --resume; without one, their args as they are.
local restart_cases = {
  {
    name = "--resume and -r: by id",
    args = { "-r", "--model", "m", "--resume" },
    argv = { "--model", "m", "--resume-id", "k1" },
  },
  { name = "the picker: as it is", args = { "--resume-picker" }, argv = { "--resume-picker" } },
  { name = "a --resume-id of the user's: as it is", args = { "--resume-id", "k9" }, argv = { "--resume-id", "k9" } },
  { name = "-r before --: by id, before it", args = { "-r", "--", "x" }, argv = { "--resume-id", "k1", "--", "x" } },
}

for _, case in ipairs(restart_cases) do
  T["launch()"]["a restart: " .. case.name] = function()
    require("duet.config").setup({ agents = { kiro = { args = case.args } } })
    local main = kiro():launch(spec())
    local start = vim.list_slice(main.argv, 1, #main.argv - #case.args)
    eq(vim.list_slice(main.argv, #start + 1), case.args)
    eq(kiro():launch(spec({ resume = "k1" })).argv, vim.list_extend(vim.deepcopy(start), case.argv))
  end
end

T["launch()"]["gets read-only but no fork from duet.launch, its capabilities"] = function()
  vim.env.KIRO_HOME = h.tmp_dir()
  local cli = h.tmp_dir() .. "/kiro-cli"
  vim.fn.writefile({ "#!/bin/sh", 'echo "kiro-cli 3.10.2"' }, cli)
  vim.uv.fs_chmod(cli, tonumber("755", 8))
  require("duet.config").setup({ agents = { kiro = { cmd = { cli } } } })
  local launch = require("duet.launch")
  local options = assert(launch.options(kiro(), "s1", "/work"))
  options.fork, options.read_only = "k1", true
  local s = launch.spec(kiro(), options)
  eq({ s.fork, s.read_only }, { nil, true })
end

---The adapter, with `args` and its Kiro home `<root>/home`, after writing `user_files` under a
---new temp dir `root` (each path relative to it, `{ws}` and `{home}` in a content replaced).
---@param user_files table<string, string>
---@param args? string[]
---@return duet.Agent adapter
---@return string ws the workspace, `<root>/ws`
---@return string home
local function user_setup(user_files, args)
  local root = h.tmp_dir()
  local ws, home = root .. "/ws", root .. "/home"
  for rel, content in pairs(user_files) do
    h.write_file(root, rel, (content:gsub("{ws}", ws):gsub("{home}", home)))
  end
  vim.fn.mkdir(ws, "p")
  require("duet.config").setup({ agents = { kiro = { args = args, env = { KIRO_HOME = home } } } })
  return kiro(), ws, home
end

local FALLBACK = "; duet uses Kiro's default agent"
local NOT_COPIED = " (a project's .kiro/agents are not copied: they would skip Kiro's folder trust)"

-- read_agent() and read_config() over a workspace `ws/` and a Kiro home `home/`: the agent they
-- find (`want`: its name, its path and its fields) or none, and the start of each warning's whole
-- text (read_agent(); read_config() gives their short lines).
---@type { name: string, files: table<string, string>, args?: string[], want?: { name: string, path: string, agent: table }, warnings?: string[] }[]
local read_cases = {
  { name = "nothing set: Kiro's default agent, no warning", files = {}, want = nil, warnings = {} },
  {
    name = "--agent: a JSON agent of the Kiro home",
    files = { ["home/agents/mine.json"] = '{"name":"mine","prompt":"Be terse.","model":"m"}' },
    args = { "--agent", "mine" },
    want = {
      name = "mine",
      path = "home/agents/mine.json",
      agent = { name = "mine", prompt = "Be terse.", model = "m" },
    },
  },
  {
    name = "--agent=: the same",
    files = { ["home/agents/mine.json"] = '{"name":"mine"}' },
    args = { "--agent=mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { name = "mine" } },
  },
  {
    name = "a Markdown agent: its front matter, its body the prompt",
    files = { ["home/agents/mine.md"] = "---\nname: mine\nmodel: m\ntools: [read]\n---\n\nBe terse.\n\nAlways.\n" },
    args = { "--agent", "mine" },
    want = {
      name = "mine",
      path = "home/agents/mine.md",
      agent = { name = "mine", model = "m", tools = { "read" }, prompt = "Be terse.\n\nAlways." },
    },
  },
  {
    name = "a Markdown agent without front matter: named by its file",
    files = { ["home/agents/mine.md"] = "Be terse.\n" },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.md", agent = { prompt = "Be terse." } },
  },
  {
    name = "found by its name field, not its file name",
    files = { ["home/agents/a.json"] = '{"name":"bee"}' },
    args = { "--agent", "bee" },
    want = { name = "bee", path = "home/agents/a.json", agent = { name = "bee" } },
  },
  {
    name = "a file named like it with another name field is not it",
    files = { ["home/agents/bee.json"] = '{"name":"other"}' },
    args = { "--agent", "bee" },
    warnings = { "kiro: your agent 'bee' is not found in {home}/agents" .. NOT_COPIED .. FALLBACK },
  },
  {
    name = "found by its file name without a name field",
    files = { ["home/agents/mine.json"] = '{"prompt":"p"}' },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { prompt = "p" } },
  },
  {
    name = "a project's agent is not copied: the Kiro home's of the same name",
    files = {
      ["ws/.kiro/agents/mine.json"] = '{"name":"mine","model":"ws"}',
      ["home/agents/mine.json"] = '{"name":"mine","model":"home"}',
    },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { name = "mine", model = "home" } },
  },
  {
    name = "an agent only a project has: not found",
    files = { ["ws/.kiro/agents/mine.json"] = '{"name":"mine"}' },
    args = { "--agent", "mine" },
    warnings = { "kiro: your agent 'mine' is not found in {home}/agents" .. NOT_COPIED .. FALLBACK },
  },
  {
    name = "the default agent of the Kiro home's settings",
    files = {
      ["home/settings/cli.json"] = '{"chat.defaultAgent":"mine","chat.defaultModel":"m"}',
      ["home/agents/mine.json"] = '{"name":"mine"}',
    },
    want = { name = "mine", path = "home/agents/mine.json", agent = { name = "mine" } },
  },
  {
    name = "a project's default agent setting is not read: the Kiro home's",
    files = {
      ["ws/.kiro/settings/cli.json"] = '{"chat.defaultAgent":"a"}',
      ["home/settings/cli.json"] = '{"chat.defaultAgent":"b"}',
      ["home/agents/a.json"] = '{"name":"a"}',
      ["home/agents/b.json"] = '{"name":"b"}',
    },
    want = { name = "b", path = "home/agents/b.json", agent = { name = "b" } },
  },
  {
    name = "a project's default agent setting alone: Kiro's default agent, no warning",
    files = { ["ws/.kiro/settings/cli.json"] = '{"chat.defaultAgent":"a"}', ["home/agents/a.json"] = '{"name":"a"}' },
    warnings = {},
  },
  {
    name = "--agent over the default agent setting",
    files = {
      ["home/settings/cli.json"] = '{"chat.defaultAgent":"b"}',
      ["home/agents/a.json"] = '{"name":"a"}',
      ["home/agents/b.json"] = '{"name":"b"}',
    },
    args = { "--agent", "a" },
    want = { name = "a", path = "home/agents/a.json", agent = { name = "a" } },
  },
  {
    name = "a default agent setting of kiro_default: the built-in, no warning",
    files = { ["home/settings/cli.json"] = '{"chat.defaultAgent":"kiro_default"}' },
    warnings = {},
  },
  {
    name = "--agent default: the built-in, no warning",
    files = {},
    args = { "--agent", "default" },
    warnings = {},
  },
  {
    name = "a missing agent: a warning",
    files = { ["home/settings/cli.json"] = '{"chat.defaultAgent":"nope"}' },
    warnings = { "kiro: your agent 'nope' is not found in {home}/agents" .. NOT_COPIED .. FALLBACK },
  },
  {
    name = "invalid JSON: a warning",
    files = { ["home/agents/mine.json"] = '{"name":' },
    args = { "--agent", "mine" },
    warnings = { "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): invalid JSON: " },
  },
  {
    name = "a JSON array: a warning",
    files = { ["home/agents/mine.json"] = "[1]" },
    args = { "--agent", "mine" },
    warnings = { "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): not a JSON object" .. FALLBACK },
  },
  {
    name = "invalid YAML: a warning with the file's line",
    files = { ["home/agents/mine.md"] = "---\nname: mine\nmodel: &a m\n---\nBe terse.\n" },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.md): invalid front matter: line 3: anchors, "
        .. "aliases and tags are not supported"
        .. FALLBACK,
    },
  },
  {
    name = "an unclosed front matter: a warning",
    files = { ["home/agents/mine.md"] = "---\nname: mine\n" },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.md): line 1: the front matter has no closing '---'"
        .. FALLBACK,
    },
  },
  {
    name = "a file:// prompt relative to the agent's file",
    files = {
      ["home/agents/mine.json"] = '{"prompt":"file://prompts/p.md"}',
      ["home/agents/prompts/p.md"] = "From a file.\n",
    },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { prompt = "From a file.\n" } },
  },
  {
    name = "a file:// prompt in a parent directory",
    files = { ["home/agents/mine.json"] = '{"prompt":"file://../p.md"}', ["home/p.md"] = "Up." },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { prompt = "Up." } },
  },
  {
    name = "an absolute file:// prompt: a warning, as Kiro refuses the agent",
    files = { ["home/agents/mine.json"] = '{"prompt":"file://{ws}/p.md"}', ["ws/p.md"] = "Absolute." },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): its prompt file://{ws}/p.md is an absolute "
        .. "file:// URI, which Kiro refuses in an agent"
        .. FALLBACK,
    },
  },
  {
    name = "a file://~ prompt: a warning, as Kiro refuses the agent",
    files = { ["home/agents/mine.json"] = '{"prompt":"file://~/p.md"}' },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): its prompt file://~/p.md is an absolute "
        .. "file:// URI, which Kiro refuses in an agent"
        .. FALLBACK,
    },
  },
  {
    name = "a number JSON cannot hold: a warning",
    files = { ["home/agents/mine.md"] = "---\nname: mine\nlimit: 1e999\n---\n" },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.md): a number in it is too large for JSON" .. FALLBACK,
    },
  },
  {
    name = "a file:// prompt it cannot read: a warning",
    files = { ["home/agents/mine.json"] = '{"prompt":"file://nope.md"}' },
    args = { "--agent", "mine" },
    warnings = {
      -- The path once: not again in the reason.
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): cannot read its prompt {home}/agents/nope.md: "
        .. "ENOENT: no such file or directory"
        .. FALLBACK,
    },
  },
  {
    name = "Kiro's other built-in agents: a warning",
    files = {},
    args = { "--agent", "kiro_planner" },
    warnings = { "kiro: Kiro's built-in agent 'kiro_planner' has no file to copy" .. FALLBACK },
  },
  {
    name = "an agent named duet-nvim: a warning",
    files = { ["home/agents/duet-nvim.json"] = '{"name":"duet-nvim"}' },
    args = { "--agent", "duet-nvim" },
    warnings = { "kiro: your agent 'duet-nvim' has the name of duet's own" .. FALLBACK },
  },
  {
    name = "a settings file it cannot read: a warning, Kiro's default agent",
    files = { ["home/settings/cli.json"] = "nope", ["home/agents/mine.json"] = '{"name":"mine"}' },
    warnings = { "kiro: cannot read your Kiro settings {home}/settings/cli.json: invalid JSON: " },
  },
  {
    name = "tools that is not a list: a warning",
    files = { ["home/agents/mine.json"] = '{"tools":"read"}' },
    args = { "--agent", "mine" },
    warnings = { "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): its tools is not a list" .. FALLBACK },
  },
  {
    name = "resources that is an object: a warning",
    files = { ["home/agents/mine.json"] = '{"resources":{}}' },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): its resources is not a list" .. FALLBACK,
    },
  },
  {
    name = "mcpServers that is a list: a warning",
    files = { ["home/agents/mine.md"] = "---\nmcpServers: []\n---\n" },
    args = { "--agent", "mine" },
    warnings = {
      "kiro: cannot read your agent 'mine' ({home}/agents/mine.md): its mcpServers is not an object" .. FALLBACK,
    },
  },
  {
    name = "empty fields of a Markdown agent: null, so unset",
    files = { ["home/agents/mine.md"] = "---\nname: mine\nhooks:\ntools:\nmcpServers:\n---\n" },
    args = { "--agent", "mine" },
    want = {
      name = "mine",
      path = "home/agents/mine.md",
      agent = { name = "mine", hooks = vim.NIL, tools = vim.NIL, mcpServers = vim.NIL },
    },
  },
  {
    name = "an MCP server of theirs named duet: a warning",
    files = { ["home/agents/mine.json"] = '{"mcpServers":{"duet":{"command":"x"}}}' },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/mine.json", agent = { mcpServers = { duet = { command = "x" } } } },
    warnings = {
      "kiro: your agent 'mine' has an MCP server named 'duet': it stays, and duet's tools are not in the session",
    },
  },
  {
    name = "a broken file of another agent: skipped",
    files = { ["home/agents/broken.json"] = "{", ["home/agents/x.json"] = '{"name":"mine"}' },
    args = { "--agent", "mine" },
    want = { name = "mine", path = "home/agents/x.json", agent = { name = "mine" } },
  },
  {
    name = "not UTF-8: a warning",
    files = { ["home/agents/mine.json"] = '{"prompt":"caf\233"}' },
    args = { "--agent", "mine" },
    warnings = { "kiro: cannot read your agent 'mine' ({home}/agents/mine.json): '" },
  },
  {
    name = "*.json.example and *.bak files are not agents",
    files = { ["home/agents/mine.json.example"] = '{"name":"mine"}', ["home/agents/mine.json.bak"] = '{"name":"mine"}' },
    args = { "--agent", "mine" },
    warnings = { "kiro: your agent 'mine' is not found in {home}/agents" .. NOT_COPIED .. FALLBACK },
  },
}

T["read_config()"] = MiniTest.new_set()

for _, case in ipairs(read_cases) do
  T["read_config()"][case.name] = function()
    local adapter, ws, home = user_setup(case.files, case.args)
    local root = vim.fs.dirname(ws)
    local kiro_adapter = require("duet.agents.kiro")
    local got, warnings = kiro_adapter.read_agent(adapter)
    local from_config, shorts = adapter:read_config(ws)
    shorts = assert(shorts, "no warnings list")
    local want_agent = case.want
      and { name = case.want.name, path = root .. "/" .. case.want.path, agent = case.want.agent }
    eq(got, want_agent)
    eq(from_config, want_agent)
    local want = vim.tbl_map(function(w)
      return (w:gsub("{ws}", ws):gsub("{home}", home))
    end, case.warnings or {})
    eq(#warnings, #want)
    eq(#shorts, #want)
    for i, start in ipairs(want) do
      eq(warnings[i].full:sub(1, #start), start)
      eq(warnings[i].full:find("\n"), nil)
      -- Short enough for a notification that does not wrap into a hit-enter prompt.
      eq(shorts[i], warnings[i].short)
      eq({ shorts[i], #shorts[i] < 100 }, { shorts[i], true })
      eq(vim.startswith(shorts[i], "kiro: "), true)
    end
  end
end

T["read_config()"]["a file:// prompt that names a FIFO: not a regular file, without hanging"] = function()
  local adapter, _, home = user_setup({ ["home/agents/mine.json"] = '{"prompt":"file://p.md"}' }, { "--agent", "mine" })
  h.run({ "mkfifo", home .. "/agents/p.md" })
  local _, warnings = require("duet.agents.kiro").read_agent(adapter)
  eq(#warnings, 1)
  eq(
    warnings[1].full:find("cannot read its prompt " .. home .. "/agents/p.md: not a regular file", 1, true) ~= nil,
    true
  )
end

T["read_config()"]["settings it cannot read: the whole warning says duet uses Kiro's default agent"] = function()
  local adapter = user_setup({ ["home/settings/cli.json"] = "nope" })
  local _, warnings = require("duet.agents.kiro").read_agent(adapter)
  eq(#warnings, 1)
  eq(vim.endswith(warnings[1].full, FALLBACK), true)
end

T["read_config()"]["logs each warning whole, and the agent it is based on"] = function()
  local adapter, _, home = user_setup({ ["home/agents/mine.json"] = '{"name":"mine"}' }, { "--agent", "nope" })
  local log = require("duet.log")
  local warn, debug, logged = log.warn, log.debug, {}
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  log.warn = function(fmt, ...)
    logged[#logged + 1] = "warn: " .. fmt:format(...)
  end
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  log.debug = function(fmt, ...)
    logged[#logged + 1] = "debug: " .. fmt:format(...)
  end
  local ok, err = pcall(function()
    local _, shorts = adapter:read_config("/w")
    eq(shorts, { "kiro: your agent 'nope' is not found: duet uses Kiro's default agent (:checkhealth duet)" })
    require("duet.config").setup({ agents = { kiro = { args = { "--agent", "mine" }, env = { KIRO_HOME = home } } } })
    eq(select(2, kiro():read_config("/w")), {})
  end)
  log.warn, log.debug = warn, debug
  assert(ok, err)
  eq(logged, {
    ("warn: kiro: your agent 'nope' is not found in %s/agents (a project's .kiro/agents are not copied: "):format(home)
      .. "they would skip Kiro's folder trust); duet uses Kiro's default agent",
    ("debug: kiro: duet's agent is based on your agent 'mine' (%s/agents/mine.json)"):format(home),
  })
end

T["read_config()"]["a Markdown agent comes out as duet's JSON agent"] = function()
  local adapter, ws = user_setup({
    ["home/agents/mine.md"] = "---\nname: mine\nmodel: claude-sonnet-4\ntools:\n  - read\n---\nBe terse.\n",
  }, { "--agent", "mine", "--resume" })
  local launch = require("duet.launch")
  local capture = h.capture_notify()
  local s = launch.spec(adapter, assert(launch.options(adapter, "s1", ws)))
  capture.restore()
  eq(capture.messages, {})
  local plan = adapter:launch(s)
  eq(vim.list_slice(plan.argv, 2), { "chat", "--v3", "--agent", "duet-nvim", "--resume" })
  local agent = vim.json.decode(files(plan)[vim.fs.joinpath(s.run_dir, "kiro-home/agents/duet-nvim.json")])
  eq(agent.name, "duet-nvim")
  eq(agent.model, "claude-sonnet-4")
  eq(agent.tools, { "read", "@duet" })
  eq(agent.prompt, "Be terse.\n\n" .. s.system_prompt)
  eq(agent.mcpServers.duet.env, s.mcp.env)
  eq(vim.tbl_contains(agent.resources, "skill://" .. s.run_dir .. "/skills/explain/SKILL.md"), true)
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "src/a.lua (lines 10-20)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(kiro():format_ref(args.path, args.range), want)
end

-- Kiro CLI 3.10.2's hook inputs, as its hooks got them.
local PAYLOADS = {
  UserPromptSubmit = { session_id = "k-1", hook_event_name = "UserPromptSubmit", cwd = "/w", prompt = "hi" },
  Stop = { session_id = "k-1", hook_event_name = "Stop", cwd = "/w", running_jobs = {} },
  -- Its Stop while a background subagent runs: Kiro resumes the turn once it ends.
  StopSubagent = {
    session_id = "k-1",
    hook_event_name = "Stop",
    cwd = "/w",
    running_jobs = { { job_id = "j1", kind = "subagent" } },
  },
  PermissionRequest = {
    session_id = "k-1",
    hook_event_name = "PermissionRequest",
    cwd = "/w",
    tool_name = "shell",
    tool_input = { command = "ls" },
    permission = { capability = "shell", resource = "ls", command = "ls" },
  },
  PostToolUse = {
    session_id = "k-1",
    hook_event_name = "PostToolUse",
    cwd = "/w",
    tool_name = "shell",
    tool_input = { command = "ls" },
    tool_response = { output = "a" },
  },
  PreToolUse = { session_id = "k-1", hook_event_name = "PreToolUse", cwd = "/w", tool_name = "shell" },
  SessionStart = { session_id = "k-1", hook_event_name = "SessionStart", cwd = "/w" },
}

-- Each case: its name, the payload, the status event (false: none) and the error.
T["read_status()"] = MiniTest.new_set({
  parametrize = {
    { "UserPromptSubmit: busy", PAYLOADS.UserPromptSubmit, "busy", false },
    { "PermissionRequest: needs you", PAYLOADS.PermissionRequest, "needs_you", false },
    { "PostToolUse: busy", PAYLOADS.PostToolUse, "busy", false },
    { "Stop: done", PAYLOADS.Stop, "done", false },
    { "Stop without running_jobs: done", { session_id = "k-1", hook_event_name = "Stop" }, "done", false },
    {
      "Stop with a job that is not a subagent: done",
      { hook_event_name = "Stop", running_jobs = { { job_id = "j2", kind = "shell" } } },
      "done",
      false,
    },
    {
      "Stop with a subagent still running: none (Kiro resumes the turn, then Stops again)",
      PAYLOADS.StopSubagent,
      false,
      "status: Stop with a subagent still running",
    },
    {
      "SessionStart: none (it runs at the first prompt, and for subagents)",
      PAYLOADS.SessionStart,
      false,
      'status: no status for the hook event "SessionStart"',
    },
    { "PreToolUse: none", PAYLOADS.PreToolUse, false, 'status: no status for the hook event "PreToolUse"' },
    {
      "SubagentStop: none",
      { session_id = "k-2", hook_event_name = "SubagentStop" },
      false,
      'status: no status for the hook event "SubagentStop"',
    },
    { "no event name", { session_id = "k-1" }, false, "status: no status for the hook event nil" },
    { "a null event name", { hook_event_name = vim.NIL }, false, "status: no status for the hook event nil" },
    { "an event name not a string", { hook_event_name = 1 }, false, "status: no status for the hook event 1" },
    { "not an object", "Stop", false, "status: the payload is not an object" },
    { "null", vim.NIL, false, "status: the payload is not an object" },
  },
})

T["read_status()"]["works"] = function(_, payload, want, err)
  local got, got_err = kiro():read_status(payload)
  eq({ got or false, got_err or false }, { want, err })
end

T["read_conversation()"] = MiniTest.new_set({
  parametrize = {
    { "Stop: its session_id", PAYLOADS.Stop, "k-1" },
    { "Stop with a subagent still running: its session_id", PAYLOADS.StopSubagent, "k-1" },
    -- A subagent runs these with its own session_id: only Stop is the main agent's alone.
    { "UserPromptSubmit: none", PAYLOADS.UserPromptSubmit, false },
    { "PermissionRequest: none", PAYLOADS.PermissionRequest, false },
    { "PostToolUse: none", PAYLOADS.PostToolUse, false },
    { "SessionStart: none", PAYLOADS.SessionStart, false },
    { "SubagentStop: none", { session_id = "k-2", hook_event_name = "SubagentStop" }, false },
    { "none", { hook_event_name = "Stop" }, false },
    { "empty", { session_id = "", hook_event_name = "Stop" }, false },
    { "null", { session_id = vim.NIL, hook_event_name = "Stop" }, false },
    { "not a string", { session_id = 1, hook_event_name = "Stop" }, false },
    { "not an object", "k-1", false },
  },
})

T["read_conversation()"]["works"] = function(_, payload, want)
  eq(kiro():read_conversation(payload) or false, want)
end

T["hook_events"] = MiniTest.new_set()

T["hook_events"]["each event of the hook status has a status Kiro reports"] = function()
  for _, ev in ipairs(kiro().hook_events.status) do
    local got = kiro():read_status(PAYLOADS[ev.event])
    eq({ ev.event, vim.tbl_contains(kiro().capabilities.status, got) }, { ev.event, true })
  end
end

T["parse_version()"] = MiniTest.new_set({
  parametrize = {
    { "kiro-cli's", "kiro-cli 3.10.2\n", "3.10.2" },
    { "with colour", "\27[1mkiro-cli 3.10.2\27[0m\n", "3.10.2" },
    { "no number: the first line", "\n  dev build\n", "dev build" },
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.kiro").parse_version(output), want)
end

T["parse_version() past a notice line"] = MiniTest.new_set({
  parametrize = {
    { "an older number, with the prefix", "Update available: node 0.5.1\nkiro-cli 3.10.2\n" },
    { "a newer number, with the prefix", "Now using node v22.1.0\nkiro-cli 3.10.2\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n3.10.2\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\nv3.10.2\n" },
  },
})

T["parse_version() past a notice line"]["works"] = function(_, output)
  eq(require("duet.agents.kiro").parse_version(output), "3.10.2")
end

T["launch()"]["a notice before the version leaves the plan as it is"] = MiniTest.new_set({
  parametrize = {
    { "an older number", "Update available: node 0.5.1\n", "kiro-cli 3.4.0\n" },
    { "a newer number", "Now using node v22.1.0\n", "kiro-cli 3.3.0\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n", "3.4.0\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\n", "3.3.0\n" },
  },
})

T["launch()"]["a notice before the version leaves the plan as it is"]["works"] = function(_, notice, version)
  local hooks = status_hooks({ "UserPromptSubmit", "Stop", "PermissionRequest", "PostToolUse" })
  eq(
    kiro():launch(spec({ hooks = hooks, version = notice .. version })),
    kiro():launch(spec({ hooks = hooks, version = version }))
  )
end

T["auth_report()"] = MiniTest.new_set({
  parametrize = {
    {
      "signed in: the method, not the account",
      { code = 0, stdout = "Logged in with Builder ID\nEmail: someone@example.com\n", stderr = "" },
      { level = "ok", message = "kiro-cli: signed in (Builder ID)" },
    },
    {
      "signed in, a method it cannot show",
      { code = 0, stdout = "Logged in with someone@example.com\n", stderr = "" },
      { level = "ok", message = "kiro-cli: signed in" },
    },
    {
      "a non-zero exit: not confirmed, with stderr's first line, never stdout",
      { code = 1, stdout = "someone@example.com\n", stderr = "Not logged in\nmore\n" },
      {
        level = "warn",
        message = "could not confirm the Kiro sign-in (`kiro-cli whoami` exited with 1: Not logged in)",
        advice = { "Run `kiro-cli login`" },
      },
    },
    {
      "timed out",
      { code = 124, signal = 9, stdout = "", stderr = "" },
      {
        level = "info",
        message = "could not tell whether kiro-cli is signed in: `kiro-cli whoami` did not answer in time",
      },
    },
    {
      "could not run",
      "ENOENT: no such file\nmore",
      { level = "info", message = "could not tell whether kiro-cli is signed in: ENOENT: no such file" },
    },
  },
})

T["auth_report()"]["works"] = function(_, result, want)
  eq(require("duet.agents.kiro").auth_report(result), want)
end

T["auth_report()"]["no answer in time (nil)"] = function()
  eq(require("duet.agents.kiro").auth_report(nil), {
    level = "info",
    message = "could not tell whether kiro-cli is signed in: `kiro-cli whoami` did not answer in time",
  })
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
  local script = dir .. "/kiro-cli"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup({ agents = { kiro = { cmd = { script }, env = env } } })
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local ok, err = pcall(kiro().health, kiro())
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice
end

---A fake kiro-cli: `--version` prints `version`, `whoami` runs `whoami`.
---@param version string
---@param whoami string
---@return string[]
local function fake_cli(version, whoami)
  return {
    'case "$1" in',
    '  --version) echo "kiro-cli ' .. version .. '" ;;',
    "  whoami) " .. whoami .. " ;;",
    "  *) exit 2 ;;",
    "esac",
  }
end

local SIGNED_IN = "printf 'Logged in with Builder ID\\nEmail: someone@example.com\\n'"
local SIGNED_OUT = "echo 'Not logged in' >&2; exit 1"

T["health()"] = MiniTest.new_set()

T["health()"]["reports the version, the sign-in and the Kiro home sessions mirror"] = function()
  local home = h.tmp_dir()
  local reports, advice = health_reports(fake_cli("3.10.2", SIGNED_IN), { KIRO_HOME = home })
  eq(reports, {
    "ok: kiro-cli version: 3.10.2",
    "ok: kiro-cli: signed in (Builder ID)",
    "info: sessions mirror your Kiro home " .. home,
    "info: sessions base duet's agent on Kiro's default agent",
  })
  eq(advice, {})
end

T["health()"]["warns about a version before 3.0 and a missing sign-in; says the home is missing"] = function()
  local home = h.tmp_dir() .. "/never"
  local reports, advice = health_reports(fake_cli("2.9.0", SIGNED_OUT), { KIRO_HOME = home })
  eq(reports, {
    "ok: kiro-cli version: 2.9.0",
    "warn: kiro-cli 2.9.0 is older than 3.0.0: duet's agent file is in the V3 format",
    "warn: could not confirm the Kiro sign-in (`kiro-cli whoami` exited with 1: Not logged in)",
    "info: your Kiro home " .. home .. " does not exist yet: sessions start with duet's agent only",
    "info: sessions base duet's agent on Kiro's default agent",
  })
  eq(advice, { [2] = { "Update Kiro CLI (`kiro-cli update`)" }, [3] = { "Run `kiro-cli login`" } })
end

T["health()"]["notes that a version before 3.4.0 reports no needs you"] = function()
  local home = h.tmp_dir()
  local reports, advice = health_reports(fake_cli("3.3.1", SIGNED_IN), { KIRO_HOME = home })
  eq(reports[1], "ok: kiro-cli version: 3.3.1")
  eq(reports[2], "info: kiro-cli 3.3.1 reports no needs you (its PermissionRequest hook is from 3.4.0)")
  eq(reports[3], "ok: kiro-cli: signed in (Builder ID)")
  eq(advice, {})
end

T["health()"]["notes that duet adds no status hooks to an agent with V2 hooks"] = function()
  local home = h.tmp_dir()
  h.write_file(home, "agents/old.json", '{"name":"old","hooks":{"agentSpawn":[{"command":"git status"}]}}')
  h.write_file(home, "agents/new.json", '{"name":"new","hooks":[]}')
  h.write_file(home, "settings/cli.json", '{"chat.defaultAgent":"old"}')
  local reports = health_reports(fake_cli("3.10.2", SIGNED_IN), { KIRO_HOME = home })
  eq(vim.list_slice(reports, 4), {
    ("info: sessions base duet's agent on your agent 'old' (%s/agents/old.json)"):format(home),
    "info: your agent 'old' has hooks in the V2 format: duet adds no status hooks to it",
  })
  h.write_file(home, "settings/cli.json", '{"chat.defaultAgent":"new"}')
  reports = health_reports(fake_cli("3.10.2", SIGNED_IN), { KIRO_HOME = home })
  eq(vim.list_slice(reports, 4), {
    ("info: sessions base duet's agent on your agent 'new' (%s/agents/new.json)"):format(home),
  })
end

T["health()"]["reports the marker's home for an outer duet session's KIRO_HOME"] = function()
  local home = h.tmp_dir()
  local outer = vim.fs.joinpath(require("duet.launch").run_root(), "s0", "kiro-home")
  local reports = health_reports(fake_cli("3.10.2", SIGNED_IN), { KIRO_HOME = outer, DUET_KIRO_HOME = home })
  eq(reports[3], "info: sessions mirror your Kiro home " .. home)
end

T["health()"]["keeps a session-shaped KIRO_HOME without the marker"] = function()
  local outer = vim.fs.joinpath(require("duet.launch").run_root(), "s0", "kiro-home")
  local reports = health_reports(fake_cli("3.10.2", SIGNED_IN), { KIRO_HOME = outer })
  eq(reports[3]:find(outer, 1, true) ~= nil, true)
end

---Run health_reports() with vim.system stubbed: a command whose last word is a key of `results`
---gives that result from wait() (nil: it did not answer in time).
---@param results table<string, vim.SystemCompleted|false>
---@return string[]
local function stubbed_health_reports(results)
  local system = vim.system
  -- selene: allow(incorrect_standard_library_use)
  vim.system = function(argv)
    return {
      wait = function()
        return results[argv[#argv]] or nil
      end,
    }
  end
  local ok, reports = pcall(health_reports, { "exit 0" }, { KIRO_HOME = h.tmp_dir() })
  -- selene: allow(incorrect_standard_library_use)
  vim.system = system
  eq(ok, true)
  return reports
end

T["health()"]["warns when the version check does not answer in time; still reports the agent"] = function()
  local reports = stubbed_health_reports({ ["--version"] = false })
  eq(#reports, 3)
  eq(reports[1]:find("^warn: .*/kiro%-cli %-%-version did not answer in time$") ~= nil, true)
  eq(reports[3], "info: sessions base duet's agent on Kiro's default agent")
end

T["health()"]["says it cannot tell the sign-in when whoami does not answer in time"] = function()
  local reports = stubbed_health_reports({
    ["--version"] = { code = 0, signal = 0, stdout = "kiro-cli 3.10.2\n", stderr = "" },
    whoami = false,
  })
  eq(reports[1], "ok: kiro-cli version: 3.10.2")
  eq(reports[2], "info: could not tell whether kiro-cli is signed in: `kiro-cli whoami` did not answer in time")
end

T["health()"]["warns when the version check fails; still reports the agent, its warnings whole"] = function()
  local home = h.tmp_dir()
  local reports = health_reports({ "echo boom >&2; exit 3" }, { KIRO_HOME = home })
  eq(#reports, 3)
  eq(reports[1]:find("^warn: .*/kiro%-cli %-%-version exited with 3: boom$") ~= nil, true)
  eq(reports[2], "info: sessions mirror your Kiro home " .. home)
  eq(reports[3], "info: sessions base duet's agent on Kiro's default agent")
  -- No agent is set: no warning. With one that is missing, the whole warning:
  h.write_file(home, "settings/cli.json", '{"chat.defaultAgent":"nope"}')
  reports = health_reports({ "echo boom >&2; exit 3" }, { KIRO_HOME = home })
  eq(
    reports[3],
    ("warn: kiro: your agent 'nope' is not found in %s/agents (a project's .kiro/agents are not copied: "):format(home)
      .. "they would skip Kiro's folder trust); duet uses Kiro's default agent"
  )
end

T["health()"]["warns when it prints no version"] = function()
  local reports = health_reports({ "true" })
  eq(reports[1]:find("^warn: .*/kiro%-cli %-%-version printed no version$") ~= nil, true)
  eq(reports[#reports], "info: sessions base duet's agent on Kiro's default agent")
end

T["capabilities"] = function()
  local agent = kiro()
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
end

-- Every capture: read_screen gives the input it shows (without the `›` margin) and whether a
-- turn runs, or why the box is not live.
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input without the box's margin: `›` and a space on the first row, two
---spaces on the others. A placeholder in the prompt row (`›` and two spaces: idle, working or
---starting up), all its rows, is the empty input "", as the adapter reads it.
---@param input string
---@return string
local function unmargined(input)
  if input:find("^\226\128\186  %S") then
    return ""
  end
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = i == 1 and row:gsub("^\226\128\186 ?", "") or row:gsub("^  ", "")
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("kiro")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready kiro capture needs a busy line")
    end
    local want = capture.ready
        and {
          ready = true,
          input = unmargined(assert(capture.input, "a ready capture has an input")),
          busy = capture.busy,
        }
      or { ready = false, reason = capture.reason }
    eq(kiro():read_screen(capture.lines), want)
  end
end

local RULE = ("─"):rep(40)
local STATUS = "duet-nvim · auto · ◔ 1%"
local FOLDER = "/work · (main)"
local IDLE = "›  ask a question or describe a task ↵"
local WORKING = "›  Kiro is working · 3s · Type to steer · Ctrl+S to queue"
-- The idle placeholder wrapped in a narrow window.
local IDLE_WRAPPED = { "›  ask a question or describe a", "   task ↵" }

---The box under `above` (the transcript's rows), its prompt rows `prompt`, and `below` under it.
---@param above string[]
---@param prompt string[]
---@param below? string[]
---@return string[]
local function screen_of(above, prompt, below)
  local lines = vim.deepcopy(above)
  vim.list_extend(lines, { RULE, STATUS, FOLDER, "" })
  vim.list_extend(lines, prompt)
  return vim.list_extend(lines, below or {})
end

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "no lines: starting", lines = {}, want = { reason = "Kiro is starting" } },
  { name = "blank rows: starting", lines = { "", "   " }, want = { reason = "Kiro is starting" } },
  { name = "an idle box", lines = screen_of({}, { IDLE }), want = { rule = 1, first = 5, last = 5 } },
  {
    name = "trailing spaces on its rows",
    lines = { RULE .. "   ", STATUS .. "  ", FOLDER .. "  ", "  ", "› hi   ", "  there   ", "   " },
    want = { rule = 1, first = 5, last = 6 },
  },
  {
    name = "a blank row between input rows",
    lines = screen_of({}, { "› one", "", "  three" }),
    want = { rule = 1, first = 5, last = 7 },
  },
  {
    name = "an unknown row below the prompt row: fail closed",
    lines = screen_of({}, { IDLE }, { "Something new" }),
    want = { reason = "no input box at the bottom of the screen" },
  },
  {
    name = "a picker below the prompt row",
    lines = screen_of({}, { "› /model" }, { "Select model:   type to search", RULE, " esc to close" }),
    want = { reason = "a picker is open" },
  },
  {
    name = "the hint after a Ctrl+C",
    lines = screen_of({}, { IDLE }, { " Press Ctrl+C or Ctrl+D again to exit" }),
    want = { rule = 1, first = 5, last = 5 },
  },
  {
    name = "the hint after a Ctrl+C and more: fail closed",
    lines = screen_of({}, { IDLE }, { " Press Ctrl+C or Ctrl+D again to exit", "x" }),
    want = { reason = "no input box at the bottom of the screen" },
  },
  {
    name = "a transcript rule not followed by a status row is no box",
    lines = { RULE, "  an earlier prompt", "", IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a rule too short is no rule",
    lines = { ("─"):rep(19), STATUS, FOLDER, "", IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "an indented rule is no rule",
    lines = { " " .. RULE, STATUS, FOLDER, "", IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "an indented status row is no status row",
    lines = { RULE, "  " .. STATUS, FOLDER, "", IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "the start-up placeholder",
    lines = screen_of({}, { "›  Initializing · type to queue a message" }),
    want = { reason = "Kiro is starting" },
  },
  {
    name = "a permission request",
    lines = { RULE, " Run it requires approval", " ❯ Allow once", RULE, " esc to close" },
    want = { reason = "a permission request is open" },
  },
  {
    name = "a permission request, its description wrapped",
    lines = { RULE, " Create an empty file in the repo requires", " approval", " ❯ Allow once", "   Deny once" },
    want = { reason = "a permission request is open" },
  },
  {
    name = "a permission request, wrapped, by its hint",
    lines = { RULE, " Run it requires", " approval", RULE, " esc to close · ↑↓ to navigate · Tab to edit" },
    want = { reason = "a permission request is open" },
  },
  {
    name = "text typed during the start-up",
    lines = screen_of({ "• Initializing..." }, { "› hello" }),
    want = { reason = "Kiro is starting" },
  },
  {
    name = "text typed under a reply's row that starts like the start-up's",
    lines = screen_of({ "• Initializing a git repository..." }, { "› hello" }),
    want = { rule = 2, first = 6, last = 6 },
  },
  {
    name = "text typed during the start-up's first frame, no status row",
    lines = { "• Initializing...", RULE, "              /work", "› hello" },
    want = { reason = "Kiro is starting" },
  },
  {
    name = "the idle placeholder wrapped",
    lines = screen_of({}, IDLE_WRAPPED),
    want = { rule = 1, first = 5, last = 6 },
  },
  {
    name = "the folder trust",
    lines = { " Trust this workspace?", " ❯ Trust, continue", " esc to exit" },
    want = { reason = "the folder trust dialog is open" },
  },
  {
    name = "something else",
    lines = { "Welcome", "  ❯ choose" },
    want = { reason = "no input box on screen" },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    eq(require("duet.agents.kiro.screen").parse(case.lines), case.want)
  end
end

T["busy()"] = MiniTest.new_set()

local busy_cases = {
  { name = "the idle placeholder", above = { "• hi" }, prompt = IDLE, want = false },
  { name = "Kiro is working", above = { "• hi" }, prompt = WORKING, want = true },
  { name = "typed after a turn's end", above = { "▸ Credits: turn 0.1 • session 0.2 | Time: 3s" }, want = false },
  { name = "typed after a cancelled turn", above = { "▸ Time: 5s", "• Cancelled streaming", "" }, want = false },
  { name = "typed while a reply streams", above = { "• The Sea", "  waves" }, want = nil },
  { name = "typed with a Credits row without its time", above = { "▸ Credits: turn 0.1" }, want = nil },
  { name = "typed while thinking", above = { "ᗢ Thinking... (esc to cancel)", "  └ Tip: …" }, want = true },
  {
    name = "typed while a tool runs",
    above = { "◦ ran 1 command   1.0s", "  └ running Pause   ctrl+b to background" },
    want = true,
  },
  {
    name = "a done tool, the idle placeholder",
    above = { "▸ ran 1 command  2s", "• done" },
    prompt = IDLE,
    want = false,
  },
  {
    name = "the idle placeholder under a stale running tool",
    above = { "◦ ran 1 command   1.0s", "  └ running Pause   ctrl+b to background" },
    prompt = IDLE,
    want = false,
  },
  {
    name = "the idle placeholder under a quoted Thinking",
    above = { "• It shows Thinking... (esc to cancel)" },
    prompt = IDLE,
    want = false,
  },
  {
    name = "typed after a turn's end, a Thinking quoted above it",
    above = { "• It shows Thinking... (esc to cancel)", "▸ Time: 1s" },
    want = false,
  },
  {
    name = "typed after a turn's end, a stale running tool above it",
    above = { "◦ ran 1 command   1.0s", "  └ running Pause", "▸ Time: 5s", "• Cancelled streaming" },
    want = false,
  },
  { name = "the idle placeholder wrapped", above = { "• hi" }, prompt = IDLE_WRAPPED, want = false },
  {
    name = "a running tool of an earlier turn, above the transcript's rule",
    above = { "◦ ran 1 command", "  └ running x", RULE, "  next prompt", "", "• hi" },
    want = nil,
  },
}

for _, case in ipairs(busy_cases) do
  T["busy()"][case.name] = function()
    local prompt = case.prompt or "› typed"
    local lines = screen_of(case.above, type(prompt) == "table" and prompt or { prompt })
    local screen = require("duet.agents.kiro.screen")
    eq(screen.busy(lines, screen.parse(lines)), case.want)
  end
end

T["read_screen()"]["gives the box's input and busy"] = function()
  local lines = screen_of({ "▸ Time: 1s" }, { "› one", "", "  three   " })
  eq(kiro():read_screen(lines), { ready = true, input = "one\n\nthree", busy = false })
end

T["read_screen()"]["reads a placeholder, all its rows, as the empty input"] = MiniTest.new_set({
  parametrize = {
    { "idle", { IDLE } },
    { "idle, wrapped", IDLE_WRAPPED },
    { "working", { WORKING } },
    { "working, wrapped", { "›  Kiro is working · 1s · Type to steer · Ctrl+S", "   to queue" } },
  },
})

T["read_screen()"]["reads a placeholder, all its rows, as the empty input"]["works"] = function(_, prompt)
  eq(kiro():read_screen(screen_of({ "• hi" }, prompt)).input, "")
end

T["read_screen()"]["the working placeholder's ticking seconds read as the same input"] = function()
  local before = kiro():read_screen(screen_of({ "• hi" }, { WORKING }))
  local after = kiro():read_screen(screen_of({ "• hi" }, { (WORKING:gsub("3s", "4s")) }))
  eq(after.input, before.input)
  eq(require("duet.send.box").paste_shown(after.input, before.input, "hello"), false)
end

return T
