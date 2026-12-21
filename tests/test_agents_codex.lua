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

local function codex()
  return assert(require("duet.agents").get("codex"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local ENV_VARS = 'mcp_servers.duet.env_vars=["XDG_STATE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", '
  .. '"XDG_CACHE_HOME", "XDG_RUNTIME_DIR", "NVIM_APPNAME", "VIMRUNTIME", "NVIM_LOG_FILE", "DUET_RPC_TIMEOUT_MS"]'

---The `-c` overrides of duet's MCP server `duet` for MCP above, with `extra` between env and the
---approval mode (the tool timeout).
local function mcp_flags(extra)
  local flags = {
    "-c",
    'mcp_servers.duet.command="/bin/nvim"',
    "-c",
    'mcp_servers.duet.args=["-l", "/p/bridge/mcp.lua"]',
    "-c",
    'mcp_servers.duet.env={ NVIM = "/s.sock" }',
    "-c",
    ENV_VARS,
    "-c",
    "mcp_servers.duet.startup_timeout_sec=30",
  }
  vim.list_extend(flags, extra or {})
  return vim.list_extend(flags, { "-c", 'mcp_servers.duet.default_tools_approval_mode="approve"' })
end

---The plan's env without the outer session's variables it unsets.
local function set_env(env)
  local out = {}
  for name, value in pairs(env) do
    if value ~= vim.NIL then
      out[name] = value
    end
  end
  return out
end

---The names the plan's env unsets, sorted.
local function unset_env(env)
  local names = {}
  for name, value in pairs(env) do
    if value == vim.NIL then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "minimal spec", spec = {}, argv = { "codex" } },
  { name = "mcp server", spec = { mcp = MCP }, argv = vim.list_extend({ "codex" }, mcp_flags()) },
  {
    name = "mcp server with a tool timeout in whole seconds",
    spec = { mcp = MCP, tool_timeout_ms = 3600000 },
    argv = vim.list_extend({ "codex" }, mcp_flags({ "-c", "mcp_servers.duet.tool_timeout_sec=3600" })),
  },
  {
    name = "a tool timeout rounded up to the next second",
    spec = { mcp = MCP, tool_timeout_ms = 1001 },
    argv = vim.list_extend({ "codex" }, mcp_flags({ "-c", "mcp_servers.duet.tool_timeout_sec=2" })),
  },
  {
    name = "a large tool timeout, in digits",
    spec = { mcp = MCP, tool_timeout_ms = 1e15 },
    argv = vim.list_extend({ "codex" }, mcp_flags({ "-c", "mcp_servers.duet.tool_timeout_sec=1000000000000" })),
  },
  { name = "a tool timeout without mcp: nothing", spec = { tool_timeout_ms = 1000 }, argv = { "codex" } },
  {
    name = "an mcp server with an empty env",
    spec = { mcp = vim.tbl_extend("force", MCP, { env = {} }) },
    argv = {
      "codex",
      "-c",
      'mcp_servers.duet.command="/bin/nvim"',
      "-c",
      'mcp_servers.duet.args=["-l", "/p/bridge/mcp.lua"]',
      "-c",
      "mcp_servers.duet.env={}",
      "-c",
      ENV_VARS,
      "-c",
      "mcp_servers.duet.startup_timeout_sec=30",
      "-c",
      'mcp_servers.duet.default_tools_approval_mode="approve"',
    },
  },
  {
    name = "system prompt",
    spec = { system_prompt = 'Use duet.\nCall "open_file".' },
    argv = { "codex", "-c", [[developer_instructions="Use duet.\nCall \"open_file\"."]] },
  },
  {
    name = "everything, with user args after cmd and before duet's flags",
    opts = { args = { "--model", "o3" }, env = { EXTRA = "1" } },
    spec = {
      mcp = MCP,
      hooks = { { name = "plan_review", event = "PreToolUse", command = { "hook" } } },
      system_prompt = "hi",
      tool_timeout_ms = 1000,
    },
    argv = vim.list_extend(
      vim.list_extend({ "codex", "--model", "o3" }, mcp_flags({ "-c", "mcp_servers.duet.tool_timeout_sec=1" })),
      { "-c", 'developer_instructions="hi"' }
    ),
    env = { EXTRA = "1" },
  },
  {
    name = "the status hook: one notify, the first entry's command",
    spec = {
      system_prompt = "hi",
      hooks = {
        {
          name = "status",
          event = "agent-turn-complete",
          command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" },
        },
        { name = "status", event = "other", command = { "second" } },
      },
    },
    argv = {
      "codex",
      "-c",
      'developer_instructions="hi"',
      "-c",
      'notify=["/bin/nvim", "-l", "/p/bridge/hook.lua", "status"]',
    },
  },
  {
    name = "a hook other than status: no notify",
    spec = { hooks = { { name = "other", event = "x", command = { "c" } } } },
    argv = { "codex" },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "npx", "@openai/codex" } },
    spec = { system_prompt = "hi" },
    argv = { "npx", "@openai/codex", "-c", 'developer_instructions="hi"' },
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { codex = case.opts } })
    local plan = codex():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(set_env(plan.env), case.env or {})
    eq(plan.files, {})
  end
end

-- Side sessions: a fork (`codex fork <id>` after the user's args, before duet's `-c`) and read-only
-- (the sandbox and approval flags last, the user's own left out). The user's args here hold every
-- sandbox and approval flag Codex has, in each form, among others kept in order.
local PERMISSION_ARGS = {
  "--model",
  "o3",
  "--sandbox",
  "workspace-write",
  "-s",
  "danger-full-access",
  "-sworkspace-write",
  "--yolo",
  "-a",
  "on-request",
  "-a=never",
  "--ask-for-approval=untrusted",
  "--sandbox=danger-full-access",
  "--dangerously-bypass-approvals-and-sandbox",
  "--full-auto",
  "--approve-for-me",
  "--not-so-yolo",
  "-c",
  'sandbox_mode="workspace-write"',
  "--search",
}
local KEPT_ARGS = { "--model", "o3", "-c", 'sandbox_mode="workspace-write"', "--search" }
local READ_ONLY = { "--sandbox", "read-only", "--ask-for-approval", "never" }

local fork_cases = {
  {
    name = "neither: the user's args as they are",
    spec = { mcp = MCP },
    argv = vim.list_extend(vim.list_extend({ "codex" }, PERMISSION_ARGS), mcp_flags()),
  },
  {
    name = "a fork: after the user's args, before duet's -c",
    spec = { mcp = MCP, fork = "m1" },
    argv = vim.list_extend(
      vim.list_extend(vim.list_extend({ "codex" }, PERMISSION_ARGS), { "fork", "m1" }),
      mcp_flags()
    ),
  },
  {
    name = "read-only: the user's sandbox and approval flags out, duet's last",
    spec = { mcp = MCP, read_only = true },
    argv = vim.list_extend(vim.list_extend(vim.list_extend({ "codex" }, KEPT_ARGS), mcp_flags()), READ_ONLY),
  },
  {
    name = "a read-only fork",
    spec = { mcp = MCP, fork = "m1", read_only = true },
    argv = vim.list_extend(
      vim.list_extend(vim.list_extend(vim.list_extend({ "codex" }, KEPT_ARGS), { "fork", "m1" }), mcp_flags()),
      READ_ONLY
    ),
  },
  {
    name = "a fork of a Codex without `codex fork`: fresh, and says why",
    spec = { fork = "m1", read_only = true, version = "codex-cli 0.80.0" },
    argv = vim.list_extend(vim.list_extend({ "codex" }, KEPT_ARGS), READ_ONLY),
    fork_off = "codex 0.80.0 has no `codex fork` (it needs 0.81.0)",
  },
  {
    name = "a fork of the first Codex with it",
    spec = { fork = "m1", version = "codex-cli 0.81.0" },
    argv = vim.list_extend(vim.list_extend({ "codex" }, PERMISSION_ARGS), { "fork", "m1" }),
  },
  {
    name = "a fork of a Codex of an unknown version: tried",
    spec = { fork = "m1", version = "garbage" },
    argv = vim.list_extend(vim.list_extend({ "codex" }, PERMISSION_ARGS), { "fork", "m1" }),
  },
}

for _, case in ipairs(fork_cases) do
  T["launch()"]["side sessions: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = PERMISSION_ARGS } } })
    local plan = codex():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(plan.fork_off, case.fork_off)
  end
end

-- A side session leaves a `resume` or `fork` of the user's args out, with what picks its session;
-- the options around it stay.
local resume_cases = {
  {
    name = "resume --last: out",
    args = { "resume", "--last" },
    argv = { "codex" },
  },
  {
    name = "resume with an id, after root options with values",
    args = { "-m", "o3", "-c", "a=1", "--enable", "x", "resume", "abc", "--search" },
    argv = { "codex", "-m", "o3", "-c", "a=1", "--enable", "x", "--search" },
  },
  {
    name = "resume --last with a prompt and its own options",
    args = { "resume", "--last", "--all", "--include-non-interactive", "-m", "o3", "go on" },
    argv = { "codex", "-m", "o3" },
  },
  {
    name = "resume with an id and a prompt, options in = form",
    args = { "--model=o3", "resume", "abc", "go on", "--cd=/w" },
    argv = { "codex", "--model=o3", "--cd=/w" },
  },
  {
    name = "a user's fork with an image list",
    args = { "fork", "-i", "a.png", "b.png", "--last" },
    argv = { "codex", "-i", "a.png", "b.png" },
  },
  {
    name = "an option's value named resume is not the subcommand",
    args = { "-p", "resume", "--search" },
    argv = { "codex", "-p", "resume", "--search" },
  },
  {
    name = "an image list takes a word named resume",
    args = { "-i", "a.png", "resume", "--last" },
    argv = { "codex", "-i", "a.png", "resume", "--last" },
  },
  {
    name = "a prompt first: no subcommand",
    args = { "--search", "fix it", "resume" },
    argv = { "codex", "--search", "fix it", "resume" },
    -- A fork after the user's own positional words is no valid command line: not checked.
    no_fork = true,
  },
  {
    name = "after --: no subcommand",
    args = { "--", "resume" },
    argv = { "codex", "--", "resume" },
  },
  {
    name = "words after a -- of the subcommand are its positionals",
    args = { "resume", "--", "abc" },
    argv = { "codex" },
  },
}

for _, case in ipairs(resume_cases) do
  T["launch()"]["side sessions: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = case.args } } })
    eq(codex():launch(spec({ side = true })).argv, case.argv)
    if not case.no_fork then
      eq(
        codex():launch(spec({ side = true, fork = "m1" })).argv,
        vim.list_extend(vim.deepcopy(case.argv), { "fork", "m1" })
      )
    end
    eq(codex():launch(spec({})).argv, vim.list_extend({ "codex" }, case.args))
  end
end

-- A restart resumes the project's conversation by id (`resume <id>`, where the user's `resume`
-- was, its options after it) in place of a `resume --last` of the user's; other args stay as they are.
local restart_cases = {
  {
    name = "resume --last: by id",
    args = { "resume", "--last" },
    argv = { "codex", "resume", "m1" },
  },
  {
    name = "resume --last with options and a prompt: its options kept, after the id",
    args = { "-m", "o3", "resume", "--last", "--search", "go on" },
    argv = { "codex", "-m", "o3", "resume", "m1", "--search" },
  },
  {
    -- `--image` takes many values: after it, the id would be one.
    name = "resume --last with a variadic option: the id before it",
    args = { "resume", "--last", "--image", "shot.png" },
    argv = { "codex", "resume", "m1", "--image", "shot.png" },
  },
  {
    name = "a bare resume (the picker): as it is",
    args = { "resume", "--search" },
    argv = { "codex", "resume", "--search" },
  },
  {
    name = "resume of an id of the user's: as it is",
    args = { "resume", "abc" },
    argv = { "codex", "resume", "abc" },
  },
  {
    name = "fork --last: as it is",
    args = { "fork", "--last" },
    argv = { "codex", "fork", "--last" },
  },
  {
    name = "--last after the subcommand's --: as it is",
    args = { "resume", "--", "--last" },
    argv = { "codex", "resume", "--", "--last" },
  },
  {
    name = "no subcommand: as it is",
    args = { "--search", "--last" },
    argv = { "codex", "--search", "--last" },
  },
}

for _, case in ipairs(restart_cases) do
  T["launch()"]["a restart: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = case.args } } })
    eq(codex():launch(spec({ resume = "m1" })).argv, case.argv)
    -- Without a conversation to resume, the user's args as they are.
    eq(codex():launch(spec({})).argv, vim.list_extend({ "codex" }, case.args))
  end
end

T["launch()"]["a restart: by id before duet's -c"] = function()
  require("duet.config").setup({ agents = { codex = { args = { "resume", "--last" } } } })
  eq(codex():launch(spec({ resume = "m1", mcp = MCP })).argv, vim.list_extend({ "codex", "resume", "m1" }, mcp_flags()))
end

T["launch()"]["side sessions: the user's cmd is left as it is"] = function()
  require("duet.config").setup({ agents = { codex = { cmd = { "codex", "--yolo" } } } })
  eq(codex():launch(spec({ read_only = true })).argv, vim.list_extend({ "codex", "--yolo" }, READ_ONLY))
end

T["launch()"]["session variables"] = MiniTest.new_set()

local session_env_cases = {
  { name = "are all unset", set = {}, kept = {} },
  {
    name = "are kept where the user sets them in agents.codex.env",
    opts = { env = { CODEX_SANDBOX = "seatbelt" } },
    set = { CODEX_SANDBOX = "seatbelt" },
    kept = { CODEX_SANDBOX = true },
  },
  {
    name = "keep tmux's where the user sets them in agents.codex.env",
    opts = { env = { TMUX = "/tmp/tmux-1/default,1,0" } },
    set = { TMUX = "/tmp/tmux-1/default,1,0" },
    kept = { TMUX = true },
  },
  {
    name = "leave the user's configuration variables",
    opts = { env = { CODEX_HOME = "/cfg", CODEX_API_KEY = "k" } },
    set = { CODEX_HOME = "/cfg", CODEX_API_KEY = "k" },
    kept = {},
  },
}

for _, case in ipairs(session_env_cases) do
  T["launch()"]["session variables"][case.name] = function()
    require("duet.config").setup({ agents = { codex = case.opts } })
    local plan = codex():launch(spec())
    eq(set_env(plan.env), case.set)
    local want = vim.tbl_filter(function(name)
      return not case.kept[name]
    end, vim.list_extend(vim.list_slice(require("duet.agents.codex").SESSION_ENV), { "TMUX", "TMUX_PANE" }))
    table.sort(want)
    eq(unset_env(plan.env), want)
  end
end

T["launch()"]["escapes TOML strings, keys and env values"] = function()
  local mcp = {
    name = "duet",
    command = { "/My Neovim/nvim", "-l", 'C:\\x\\"q".lua' },
    env = { NVIM = "/tmp/a\tb.sock", ["A B"] = "1", ["Ü"] = "x" },
  }
  local argv = codex():launch(spec({ mcp = mcp, system_prompt = "bell\7 del\127 nl\n cr\r" })).argv
  eq(argv[3], 'mcp_servers.duet.command="/My Neovim/nvim"')
  eq(argv[5], 'mcp_servers.duet.args=["-l", "C:\\\\x\\\\\\"q\\".lua"]')
  eq(argv[7], 'mcp_servers.duet.env={ "A B" = "1", NVIM = "/tmp/a\\tb.sock", "Ü" = "x" }')
  eq(argv[#argv], 'developer_instructions="bell\\u0007 del\\u007F nl\\n cr\\r"')
end

-- Codex splits a -c key on ".", quoted or not: a name that is not one bare part is refused.
T["launch()"]["refuses an MCP server name that is not a bare key"] = MiniTest.new_set({
  parametrize = { { "my duet" }, { "a.b" }, { "" }, { "caf\195\169" } },
})

T["launch()"]["refuses an MCP server name that is not a bare key"]["works"] = function(name)
  local ok, err = pcall(codex().launch, codex(), spec({ mcp = vim.tbl_extend("force", MCP, { name = name }) }))
  eq(ok, false)
  eq(err, ("codex: the MCP server name '%s' is not a bare TOML key (A-Za-z0-9_-)"):format(name))
end

T["toml"] = MiniTest.new_set()

local toml_cases = {
  { "a plain string", "string", "abc", '"abc"' },
  { "an empty string", "string", "", '""' },
  { "quotes and backslashes", "string", [[a"b\c]], [["a\"b\\c"]] },
  { "short escapes", "string", "\b\t\n\f\r", [["\b\t\n\f\r"]] },
  { "other control characters", "string", "\0\1\27\127", [["\u0000\u0001\u001B\u007F"]] },
  { "UTF-8 as it is", "string", "café ✓", '"café ✓"' },
  { "a bare key", "key", "mcp_servers-1", "mcp_servers-1" },
  { "a key with a dot", "key", "a.b", '"a.b"' },
  { "an empty key", "key", "", '""' },
  { "an empty array", "array", {}, "[]" },
  { "an array", "array", { "a", 'b"' }, [=[["a", "b\""]]=] },
  { "an empty table", "table", {}, "{}" },
  { "a table, keys sorted", "table", { b = "2", a = "1" }, '{ a = "1", b = "2" }' },
}

for _, case in ipairs(toml_cases) do
  T["toml"][case[1]] = function()
    eq(require("duet.agents.codex").toml[case[2]](case[3]), case[4])
  end
end

-- Codex reads TOML: every value duet writes must parse back to what was given.
T["toml"]["parses back with vim's TOML-compatible JSON subset"] = function()
  -- A TOML basic string with only these escapes is also a JSON string.
  local text = 'x"y\\z\n\t\1é'
  eq(vim.json.decode(require("duet.agents.codex").toml.string(text)), text)
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "codex: cannot pass mcp_servers.duet.args: '/caf\239\191\189/bridge/mcp.lua' is not valid UTF-8, which a -c value must be",
    },
    {
      "the command",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/x\128/nvim" } }) },
      "codex: cannot pass mcp_servers.duet.command: '/x\239\191\189/nvim' is not valid UTF-8, which a -c value must be",
    },
    {
      "an env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/tmp/\255.sock" } }) },
      "codex: cannot pass mcp_servers.duet.env: '/tmp/\239\191\189.sock' is not valid UTF-8, which a -c value must be",
    },
    {
      "the system prompt",
      { system_prompt = "bad \255" },
      "codex: cannot pass developer_instructions: 'bad \239\191\189' is not valid UTF-8, which a -c value must be",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(codex().launch, codex(), spec(extra))
  eq(ok, false)
  eq(err, want)
  -- duet.launch reports it, and writes nothing.
  local run_dir = vim.fs.joinpath(require("duet.launch").run_root(), "utf8-" .. vim.fn.rand())
  local plan, perr =
    require("duet.launch").prepare(codex(), vim.tbl_extend("force", spec(extra), { run_dir = run_dir }))
  eq(plan, nil)
  eq(perr, "launch: adapter error: " .. want)
  eq(vim.uv.fs_stat(run_dir), nil)
end

-- The hook `status` as duet.launch.spec() gives it to Codex: one entry per event of hook_events.
local HOOK = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" }

---The spec's status hooks, each event of the adapter's hook_events.status.
---@return duet.HookSpec[]
local function status_hooks()
  local hooks = {}
  for _, ev in ipairs(require("duet.agents.codex").hook_events.status) do
    hooks[#hooks + 1] = { name = "status", event = ev.event, command = HOOK, timeout_s = 30, async = true }
  end
  return hooks
end

local NOTIFY = 'notify=["/bin/nvim", "-l", "/p/bridge/hook.lua", "status"]'

---The `-c` override of duet's hook of `event`.
---@param event string
---@return string
local function hook_override(event)
  -- Codex clamps an Interrupt hook's timeout to 3 s (and warns): duet gives it 3.
  local timeout = event == "Interrupt" and 3 or 30
  return ("hooks.%s=[{ hooks = [{ type = %q, command = %q, timeout = %d, async = true }] }]"):format(
    event,
    "command",
    "/bin/nvim -l /p/bridge/hook.lua status",
    timeout
  )
end

local ALL_HOOKS = { "notify" }
for _, event in ipairs({ "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt" }) do
  ALL_HOOKS[#ALL_HOOKS + 1] = event
end

---The `-c` values of `argv`: "notify" for duet's notify, the event for each of duet's hooks, the
---value itself for another override.
---@param argv string[]
---@return string[]
local function overrides(argv)
  local out = {}
  for i, word in ipairs(argv) do
    if argv[i - 1] == "-c" then
      local event = word:match("^hooks%.(%a+)=")
      if word == NOTIFY then
        out[#out + 1] = "notify"
      elseif event and word == hook_override(event) then
        out[#out + 1] = event
      else
        out[#out + 1] = word
      end
    end
  end
  return out
end

-- Criterion 1: duet's Codex hooks from M.HOOKS_SINCE, notify only below it.
local hooks_cases = {
  { name = "0.150.0: every hook", version = "codex-cli 0.150.0", want = ALL_HOOKS },
  { name = "0.178.0: every hook", version = "codex-cli 0.178.0", want = ALL_HOOKS },
  { name = "1.0.0: every hook", version = "codex-cli 1.0.0", want = ALL_HOOKS },
  { name = "0.149.0: notify only", version = "codex-cli 0.149.0", want = { "notify" } },
  { name = "no version: notify only", version = nil, want = { "notify" } },
  { name = "a version duet cannot read: notify only", version = "garbage", want = { "notify" } },
  {
    name = "the user's -c hooks.Stop: notify only",
    version = "codex-cli 0.178.0",
    args = { "-c", "hooks.Stop=[]" },
    want = { "hooks.Stop=[]", "notify" },
  },
  {
    name = "the user's -c hooks: notify only",
    version = "codex-cli 0.178.0",
    args = { "--config=hooks={}" },
    want = { "notify" },
  },
  {
    name = "the user's -c hooks.state: every hook",
    version = "codex-cli 0.178.0",
    args = { "-c", "hooks.state={}" },
    want = vim.list_extend({ "hooks.state={}" }, ALL_HOOKS),
  },
  {
    name = "-c features.hooks=false: notify only",
    version = "codex-cli 0.178.0",
    args = { "-c", "features.hooks=false" },
    want = { "features.hooks=false", "notify" },
  },
  {
    name = "-c features.codex_hooks = false: notify only",
    version = "codex-cli 0.178.0",
    args = { "-c", "features.codex_hooks = false" },
    want = { "features.codex_hooks = false", "notify" },
  },
  {
    name = "-c features.hooks=true: every hook",
    version = "codex-cli 0.178.0",
    args = { "-c", "features.hooks=true" },
    want = vim.list_extend({ "features.hooks=true" }, ALL_HOOKS),
  },
  {
    name = "--disable hooks: notify only",
    version = "codex-cli 0.178.0",
    args = { "--disable", "hooks" },
    want = { "notify" },
  },
  {
    name = "--disable=codex_hooks: notify only",
    version = "codex-cli 0.178.0",
    args = { "--disable=codex_hooks" },
    want = { "notify" },
  },
  {
    name = "--disable of another feature: every hook",
    version = "codex-cli 0.178.0",
    args = { "--disable", "apps" },
    want = ALL_HOOKS,
  },
}

for _, case in ipairs(hooks_cases) do
  T["launch()"]["hooks: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = case.args } } })
    local plan = codex():launch(spec({ version = case.version, hooks = status_hooks() }))
    eq(overrides(plan.argv), case.want)
  end
end

T["launch()"]["hooks: the same command line in two sessions, the session's id in its env only"] = function()
  local launch = require("duet.launch")
  local function argv(id)
    local opts = assert(launch.options(codex(), id, "/work"))
    opts.version = "codex-cli 0.178.0"
    local s = launch.spec(codex(), opts)
    local plan = codex():launch(s)
    return vim.tbl_filter(function(word)
      return vim.startswith(word, "hooks.") or vim.startswith(word, "notify=")
    end, plan.argv)
  end
  local one, two = argv("s1"), argv("s2")
  eq(#one, 6)
  eq(one, two)
  for _, word in ipairs(one) do
    eq(word:find("s1", 1, true), nil)
  end
  -- The command is duet's hook bridge, as a shell string, async, with the status hook's timeout;
  -- then the prompt hook's, synchronous, with its own.
  local toml = require("duet.agents.codex").toml
  local status = toml.string(require("duet.util").shell_join(launch.hook_command("status")))
  local prompt = toml.string(require("duet.util").shell_join(launch.hook_command("prompt_context")))
  eq(
    one[2],
    ("hooks.UserPromptSubmit=[{ hooks = [{ type = %s, command = %s, timeout = 30, async = true }] }, "):format(
      '"command"',
      status
    ) .. ("{ hooks = [{ type = %s, command = %s, timeout = 5 }] }]"):format('"command"', prompt)
  )
end

T["launch()"]["hooks: none on Windows, notify only"] = function()
  local has = vim.fn.has
  -- selene: allow(incorrect_standard_library_use)
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.fn.has = function(feature)
    if feature == "win32" then
      return 1
    end
    return has(feature)
  end
  local ok, plan = pcall(codex().launch, codex(), spec({ version = "codex-cli 0.178.0", hooks = status_hooks() }))
  -- selene: allow(incorrect_standard_library_use)
  vim.fn.has = has
  eq(ok, true)
  eq(overrides(plan.argv), { "notify" })
end

-- The prompt hook (#801): a synchronous UserPromptSubmit hook, in the status hook's `-c`, after it.

local PROMPT_HOOK = {
  name = "prompt_context",
  event = "UserPromptSubmit",
  command = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "prompt_context" },
  timeout_s = 5,
}

---The status hooks and the prompt hook, in the order duet.launch offers them.
local function all_hooks()
  local hooks = status_hooks()
  hooks[#hooks + 1] = PROMPT_HOOK
  return hooks
end

local PROMPT_GROUP = '{ hooks = [{ type = "command", command = "/bin/nvim -l /p/bridge/hook.lua prompt_context", '
  .. "timeout = 5 }] }"

T["launch()"]["hooks: the prompt hook, synchronous, in UserPromptSubmit's -c after the status hook"] = function()
  local plan = codex():launch(spec({ version = "codex-cli 0.178.0", hooks = all_hooks() }))
  local status = hook_override("UserPromptSubmit")
  local want = status:sub(1, -2) .. ", " .. PROMPT_GROUP .. "]"
  local got = vim.tbl_filter(function(word)
    return vim.startswith(word, "hooks.UserPromptSubmit=")
  end, plan.argv)
  eq(got, { want })
  -- The other events are as without it.
  local others = vim.tbl_filter(function(name)
    return name ~= want
  end, overrides(plan.argv))
  eq(
    others,
    vim.tbl_filter(function(name)
      return name ~= "UserPromptSubmit"
    end, ALL_HOOKS)
  )
end

local prompt_hook_off_cases = {
  { name = "0.149.0", version = "codex-cli 0.149.0" },
  { name = "no version", version = nil },
  { name = "the args turn the hooks off", version = "codex-cli 0.178.0", args = { "--disable", "hooks" } },
  { name = "the user's -c hooks", version = "codex-cli 0.178.0", args = { "-c", "hooks.Stop=[]" } },
}

for _, case in ipairs(prompt_hook_off_cases) do
  T["launch()"]["hooks: no prompt hook, " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = case.args } } })
    local plan = codex():launch(spec({ version = case.version, hooks = all_hooks() }))
    for _, word in ipairs(plan.argv) do
      eq(word:find("prompt_context", 1, true), nil)
    end
  end
end

T["launch()"]["hooks: the prompt hook alone"] = function()
  local plan = codex():launch(spec({ version = "codex-cli 0.178.0", hooks = { PROMPT_HOOK } }))
  eq(overrides(plan.argv), { "hooks.UserPromptSubmit=[" .. PROMPT_GROUP .. "]" })
end

T["has_hooks()"] = MiniTest.new_set()

local has_hooks_cases = {
  { "codex-cli 0.150.0", true },
  { "codex-cli 0.178.0", true },
  { "codex-cli 0.150.1", true },
  { "codex-cli 1.0.0", true },
  { "codex-cli 0.149.9", false },
  { "codex-cli 0.150.0-alpha.2", false },
  { "codex-cli 0.150.1-alpha.1", true },
  { "codex-cli 0.150.0+build.7", true },
  { "codex-cli v0.150.0", true },
  { "built 1.2.3 codex-cli 0.149.0", false },
  { "0.178.0", true },
  { "codex-cli 0.99.0", false },
  { "codex-cli", nil },
  { "", nil },
}

for _, case in ipairs(has_hooks_cases) do
  T["has_hooks()"][case[1] == "" and "empty" or case[1]] = function()
    eq(require("duet.agents.codex").has_hooks(case[1]), case[2])
  end
end

T["has_hooks()"]["nil"] = function()
  eq(require("duet.agents.codex").has_hooks(nil), nil)
end

-- The user's own -c notify runs instead of duet's: duet gives its hooks, and no notify of its own;
-- with duet's hooks left out too, the status is off (no hook).
local own_notify_cases = {
  {
    name = "every hook, the user's notify",
    version = "codex-cli 0.178.0",
    args = { "-c", 'notify=["mine"]' },
    want = { 'notify=["mine"]', "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt" },
  },
  {
    name = "in cmd: every hook, the user's notify",
    version = "codex-cli 0.178.0",
    cmd = { "codex", '--config=notify=["mine"]' },
    args = {},
    want = { "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt" },
  },
  {
    name = "an older Codex: the user's notify only",
    version = "codex-cli 0.149.0",
    args = { "-c", 'notify=["mine"]' },
    want = { 'notify=["mine"]' },
  },
  {
    name = "duet's hooks off too: no status hook",
    version = "codex-cli 0.178.0",
    args = { "-c", 'notify=["mine"]', "--disable", "hooks" },
    want = { 'notify=["mine"]' },
    no_hooks = true,
  },
}

for _, case in ipairs(own_notify_cases) do
  T["launch()"]["the user's -c notify: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { cmd = case.cmd, args = case.args } } })
    local launch = require("duet.launch")
    local s = launch.spec(codex(), assert(launch.options(codex(), "s1", "/work")))
    eq(s.hooks == nil, case.no_hooks == true)
    local hooks_only = { run_dir = RUN, version = case.version, hooks = s.hooks and status_hooks() }
    eq(overrides(codex():launch(hooks_only).argv), case.want)
  end
end

T["hook_off()"] = MiniTest.new_set()

-- What hook_off("status") says with `cmd` and `args`: off (true) or not.
local hook_off_cases = {
  { name = "nothing set", args = {}, off = false },
  -- The user's notify alone: duet's hooks report the status.
  { name = "-c notify=…", args = { "-c", 'notify=["x"]' }, off = false },
  { name = "the hooks off alone", args = { "--disable", "hooks" }, off = false },
  -- The user's notify, and duet's hooks left out too: nothing would report.
  { name = "-c notify=… and -c hooks", args = { "-c", 'notify=["x"]', "-c", "hooks.Stop=[]" }, off = true },
  {
    name = "--config notify=… and --disable",
    args = { "--config", 'notify=["x"]', "--disable", "hooks" },
    off = true,
  },
  { name = "-cnotify=… and the feature off", args = { '-cnotify=["x"]', "-c", "features.hooks=false" }, off = true },
  { name = "-c=notify=… and -c hooks", args = { '-c=notify=["x"]', "-c", "hooks={}" }, off = true },
  { name = "--config=notify=… and -c hooks", args = { '--config=notify=["x"]', "-c", "hooks={}" }, off = true },
  { name = "a key with spaces", args = { "-c", ' notify = ["x"]', "--disable=hooks" }, off = true },
  { name = "in cmd", cmd = { "codex", "-c", 'notify=["x"]', "--disable", "hooks" }, args = {}, off = true },
  { name = "-c hooks.state does not count", args = { "-c", 'notify=["x"]', "-c", "hooks.state={}" }, off = false },
  { name = "another key", args = { "-c", 'model="o3"', "--disable", "hooks" }, off = false },
  { name = "a key that starts with notify", args = { "-c", "notify_x=1", "--disable", "hooks" }, off = false },
  {
    name = "a dotted key under notify's name",
    args = { "-c", "tui.notifications=true", "--disable", "hooks" },
    off = false,
  },
  { name = "notify not after -c", args = { "--model", 'notify=["x"]', "--disable", "hooks" }, off = false },
  { name = "-c last", args = { "-c" }, off = false },
}

for _, case in ipairs(hook_off_cases) do
  T["hook_off()"][case.name] = function()
    require("duet.config").setup({ agents = { codex = { cmd = case.cmd, args = case.args } } })
    local reason = codex():hook_off("status")
    eq(reason ~= nil, case.off)
    if reason then
      eq(reason:find("notify", 1, true) ~= nil, true)
    end
  end
end

local prompt_off_cases = {
  { name = "nothing in the args", args = {}, off = false },
  { name = "the hooks off", args = { "--disable", "hooks" }, off = true },
  { name = "the user's -c hooks", args = { "-c", "hooks.Stop=[]" }, off = true },
  { name = "the user's -c notify alone", args = { "-c", 'notify=["x"]' }, off = false },
  { name = "a Codex before 0.150.0", args = {}, version = "codex-cli 0.149.0", off = true },
  { name = "no version", args = {}, version = false, off = true },
  { name = "a version duet cannot read", args = {}, version = "garbage", off = true },
}

for _, case in ipairs(prompt_off_cases) do
  T["hook_off()"]["prompt_context: " .. case.name] = function()
    require("duet.config").setup({ agents = { codex = { args = case.args } } })
    local version = case.version == nil and "codex-cli 0.178.0" or case.version or nil
    eq(codex():hook_off("prompt_context", version) ~= nil, case.off)
    -- Through duet.agents, as duet.launch asks.
    eq(require("duet.agents").hook_off(codex(), "prompt_context", version) ~= nil, case.off)
  end
end

T["hook_off()"]["is nil for another hook"] = function()
  require("duet.config").setup({ agents = { codex = { args = { "-c", 'notify=["x"]' } } } })
  eq(codex():hook_off("plan_review"), nil)
end

T["read_prompt()"] = MiniTest.new_set()

local read_prompt_cases = {
  { name = "the prompt", payload = { prompt = "what does {this} do?" }, want = "what does {this} do?" },
  { name = "an empty prompt", payload = { prompt = "" }, want = "" },
  { name = "an empty agent_id", payload = { prompt = "{this}", agent_id = "" }, want = "{this}" },
  { name = "no prompt", payload = {}, err = "prompt: no prompt in the payload" },
  { name = "a prompt null", payload = { prompt = vim.NIL }, err = "prompt: no prompt in the payload" },
  { name = "a number prompt", payload = { prompt = 5 }, err = "prompt: no prompt in the payload" },
  { name = "a sub-agent's", payload = { prompt = "{this}", agent_id = "a1" }, err = "prompt: a sub-agent's prompt" },
  { name = "no payload", payload = vim.NIL, raw = true, err = "prompt: the payload is not an object" },
}

for _, case in ipairs(read_prompt_cases) do
  T["read_prompt()"][case.name] = function()
    local payload = case.payload
    if not case.raw then
      payload = vim.tbl_extend("force", {
        session_id = "019b0c4e-thread",
        transcript_path = vim.NIL,
        cwd = "/work",
        hook_event_name = "UserPromptSubmit",
        model = "gpt-5.5",
        permission_mode = "default",
        turn_id = "turn-1",
      }, payload)
    end
    eq({ codex():read_prompt(payload) }, case.err and { nil, case.err } or { case.want })
  end
end

T["prompt_context()"] = MiniTest.new_set()

T["prompt_context()"]["adds the text as additionalContext, on one line of JSON"] = function()
  local got = codex():prompt_context("ctx:\n\nthis: a.lua:L1")
  eq(got.exit_code, 0)
  eq(got.stdout:find("\n", 1, true), nil)
  eq(vim.json.decode(got.stdout), {
    hookSpecificOutput = { hookEventName = "UserPromptSubmit", additionalContext = "ctx:\n\nthis: a.lua:L1" },
  })
end

T["prompt_context()"]["keeps a long text whole"] = function()
  local text = ("a"):rep(50000)
  eq(vim.json.decode(codex():prompt_context(text).stdout).hookSpecificOutput.additionalContext, text)
end

T["prompt_context()"]["repairs a text that is not UTF-8"] = function()
  local got = codex():prompt_context("bad \255 byte")
  eq(vim.json.decode(got.stdout).hookSpecificOutput.additionalContext, "bad \239\191\189 byte")
end

T["read_status()"] = MiniTest.new_set()

---A Codex hook's input for `event` (codex-cli 0.178.0, hooks/schema/generated/), with `fields`.
---@param event string
---@param fields? table
---@return table
local function hook_input(event, fields)
  return vim.tbl_extend("force", {
    session_id = "019b0c4e-thread",
    transcript_path = vim.NIL,
    cwd = "/work",
    hook_event_name = event,
    model = "gpt-5.5",
    permission_mode = "default",
    turn_id = "turn-1",
  }, fields or {})
end

-- Criterion 2.
local read_status_cases = {
  {
    name = "UserPromptSubmit: busy",
    payload = hook_input("UserPromptSubmit", { prompt = "hi" }),
    want = "busy",
  },
  {
    name = "PermissionRequest: needs you",
    payload = hook_input("PermissionRequest", { tool_name = "shell", tool_input = { command = { "ls" } } }),
    want = "needs_you",
  },
  {
    name = "PostToolUse: busy",
    payload = hook_input("PostToolUse", {
      tool_name = "shell",
      tool_input = { command = { "ls" } },
      tool_response = "a.lua",
      tool_use_id = "call_1",
    }),
    want = "busy",
  },
  {
    name = "Stop: done",
    payload = hook_input("Stop", { stop_hook_active = false, last_assistant_message = "Done." }),
    want = "done",
  },
  { name = "Interrupt: idle", payload = hook_input("Interrupt"), want = "idle" },
  {
    name = "a sub-agent's UserPromptSubmit: none",
    payload = hook_input("UserPromptSubmit", { prompt = "hi", agent_id = "019b-child", agent_type = "default" }),
    err = "status: a sub-agent's hook",
  },
  {
    name = "a sub-agent's PermissionRequest: needs you (its approval is the user's)",
    payload = hook_input("PermissionRequest", { tool_name = "shell", agent_id = "019b-child" }),
    want = "needs_you",
  },
  {
    name = "a sub-agent's PostToolUse: none",
    payload = hook_input("PostToolUse", { tool_name = "shell", agent_id = "019b-child" }),
    err = "status: a sub-agent's hook",
  },
  {
    name = "an empty agent_id: the root thread's",
    payload = hook_input("UserPromptSubmit", { prompt = "hi", agent_id = "" }),
    want = "busy",
  },
  {
    name = "another hook event",
    payload = hook_input("SessionStart", { source = "startup" }),
    err = 'status: no status for the hook event "SessionStart"',
  },
  {
    name = "a hook event that is not a string",
    payload = { hook_event_name = 1 },
    err = "status: no status for the hook event 1",
  },
  {
    name = "agent-turn-complete: done",
    payload = { type = "agent-turn-complete", ["thread-id"] = "t" },
    want = "done",
  },
  { name = "another type", payload = { type = "other" }, err = 'status: no status for the notification "other"' },
  { name = "no type", payload = {}, err = "status: no status for the notification nil" },
  { name = "null", payload = vim.NIL, err = "status: the payload is not an object" },
  { name = "a string", payload = "x", err = "status: the payload is not an object" },
}

for _, case in ipairs(read_status_cases) do
  T["read_status()"][case.name] = function()
    local event, err = codex():read_status(case.payload)
    eq({ event, err }, { case.want, case.err })
    if case.want then
      eq(require("duet.agents").read_status(codex(), case.payload), case.want)
    end
  end
end

T["read_conversation()"] = MiniTest.new_set()

local conversation_cases = {
  { name = "thread-id", payload = { type = "agent-turn-complete", ["thread-id"] = "T1" }, want = "T1" },
  { name = "a hook's session_id", payload = hook_input("Stop", { session_id = "S1" }), want = "S1" },
  { name = "a hook's empty session_id", payload = hook_input("Stop", { session_id = "" }), want = nil },
  { name = "none", payload = { type = "agent-turn-complete" }, want = nil },
  { name = "empty", payload = { ["thread-id"] = "" }, want = nil },
  { name = "not a string", payload = { ["thread-id"] = 7 }, want = nil },
  { name = "null", payload = { ["thread-id"] = vim.NIL }, want = nil },
  { name = "not an object", payload = vim.NIL, want = nil },
}

for _, case in ipairs(conversation_cases) do
  T["read_conversation()"][case.name] = function()
    eq(codex():read_conversation(case.payload), case.want)
  end
end

T["read_turn()"] = MiniTest.new_set()

local turn_cases = {
  { name = "notify's turn-id", payload = { type = "agent-turn-complete", ["turn-id"] = "U1" }, want = "U1" },
  { name = "a hook's turn_id", payload = hook_input("Stop", { turn_id = "U2" }), want = "U2" },
  { name = "none", payload = { type = "agent-turn-complete" }, want = nil },
  { name = "empty", payload = { ["turn-id"] = "" }, want = nil },
  { name = "not a string", payload = { turn_id = 7 }, want = nil },
  { name = "not an object", payload = vim.NIL, want = nil },
}

for _, case in ipairs(turn_cases) do
  T["read_turn()"][case.name] = function()
    eq(codex():read_turn(case.payload), case.want)
    eq(require("duet.agents").read_turn(codex(), case.payload), case.want)
  end
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  codex():launch({ cwd = "/w", session_id = "s", run_dir = run_dir, mcp = MCP, system_prompt = "x" })
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    codex():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers a Codex session"] = function()
  local launch = require("duet.launch")
  local options = assert(launch.options(codex(), "s1", "/work"))
  options.version = "codex-cli 0.178.0"
  local s = launch.spec(codex(), options)
  eq(#assert(s.hooks, "no hooks"), 7)
  eq({ s.hooks[1].name, s.hooks[1].event }, { "status", "agent-turn-complete" })
  eq(s.hooks[1].command, launch.hook_command("status"))
  eq({ s.hooks[6].event, s.hooks[6].async }, { "Interrupt", true })
  eq({ s.hooks[7].name, s.hooks[7].event, s.hooks[7].async }, { "prompt_context", "UserPromptSubmit", nil })
  eq(s.hooks[7].command, launch.hook_command("prompt_context"))
  eq(s.mcp ~= nil, true)
  eq(type(s.tool_timeout_ms), "number")
  eq(type(s.system_prompt), "string")
end

T["launch()"]["gets no prompt hook from duet.launch for a Codex before 0.150.0, and the line instead"] = function()
  local launch = require("duet.launch")
  -- What `codex --version` prints, whatever Codex this machine has (modules are reset per case).
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub; modules are reset per case
  launch.agent_version = function()
    return "codex-cli 0.149.0"
  end
  local options = assert(launch.options(codex(), "s1", "/work"))
  eq(options.system_prompt:find("call `get_context` with `include`", 1, true) ~= nil, true)
  local s = launch.spec(codex(), options)
  for _, hook in ipairs(assert(s.hooks, "no hooks")) do
    eq(hook.name, "status")
  end
end

T["launch()"]["gets a fork and read-only from duet.launch, its capabilities"] = function()
  local launch = require("duet.launch")
  local options = assert(launch.options(codex(), "s1", "/work"))
  options.fork, options.read_only = "m1", true
  local s = launch.spec(codex(), options)
  eq({ s.fork, s.read_only }, { "m1", true })
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "src/a.lua (lines 10-20)" },
    { "absolute path", { path = "/tmp/x.lua" }, "/tmp/x.lua" },
    { "path with a space", { path = "docs/my notes.md", range = { 3, 5 } }, "docs/my notes.md (lines 3-5)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(codex():format_ref(args.path, args.range), want)
end

T["format_ref()"]["is what a {file} placeholder gives"] = function()
  local ctx = { agent = codex(), cwd = "/work" }
  eq(require("duet.context").ref(ctx, "/work/src/a.lua", { 2, 4 }), "src/a.lua (lines 2-4)")
end

T["submit_text()"] = MiniTest.new_set()

T["submit_text()"]["is not defined: a trailing backslash is sent as it is"] = function()
  eq(codex().submit_text, nil)
  eq(require("duet.agents").submit_text(codex(), [[C:\tmp\]]), [[C:\tmp\]])
end

-- Every capture: read_screen gives the input it shows (the typed text) and whether a turn runs,
-- or why it is not ready. Each ready capture says busy (true, false or unknown), so each was
-- checked (#484).
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input as the typed text: without `› ` on the first row and the two
---spaces of the others. The placeholder `Ask Codex to do anything` alone, whole or cut to the
---width (its start, at least 12 bytes without the `› `: the captures cut it only at the width;
---the reader's width check has its own cases below), is the empty input "".
---@param input string
---@return string
local function typed(input)
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = i == 1 and row:gsub("^\226\128\186 ?", "") or row:gsub("^  ", "")
  end
  local placeholder = "Ask Codex to do anything"
  if #rows == 1 and (rows[1] == placeholder or (#rows[1] >= 12 and vim.startswith(placeholder, rows[1]))) then
    return ""
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("codex")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready Codex capture needs a busy line")
    end
    local want = capture.ready
        and { ready = true, input = typed(assert(capture.input, "a ready capture has an input")), busy = capture.busy }
      or { ready = false, reason = capture.reason }
    eq(codex():read_screen(capture.lines), want)
  end
end

local P = "\226\128\186" -- ›

-- The input of some captures, written out rather than derived by `typed` above.
local capture_input_cases = {
  { slug = "an-empty-composer", input = "" },
  { slug = "the-composer-after-an-interrupted-turn", input = "" },
  { slug = "queued-follow-ups-above-the-composer", input = "" },
  { slug = "typed-text", input = "h" },
}
for _, case in ipairs(capture_input_cases) do
  T["read_screen()"]["the input of capture " .. case.slug] = function()
    eq(codex():read_screen(captures.get("codex", case.slug).lines).input, case.input)
  end
end

-- The composer's placeholders read as the empty input, whole or cut to the width; a typed text
-- that is a short start of one, a start of one that does not reach the width, or more than one,
-- does not. The screen is an-empty-composer's, 100 columns wide (its footer reaches the width),
-- or with `footer` in place of its footer.
local NARROW_FOOTER = "  ? for shortcuts 1" -- 19 characters: a screen 19 columns wide
local placeholder_cases = {
  { name = "the default one", row = "Ask Codex to do anything", want = "" },
  { name = "a side conversation's", row = "Ask a follow-up question", want = "" },
  { name = "a sub-agent's", row = "Viewing sub-agent — direct input is disabled", want = "" },
  { name = "input disabled", row = "Input disabled.", want = "" },
  -- `› ` and 16 characters: one short of the width, the composer's right margin.
  { name = "cut to the width", row = "Input disabled u", footer = NARROW_FOOTER, want = "" },
  -- Cut after a space, which the row's trailing spaces lose.
  { name = "cut to the width after a space", row = "Ask Codex to do", footer = NARROW_FOOTER, want = "" },
  { name = "a short start of one is typed", row = "Ask Codex", want = "Ask Codex" },
  { name = "a start of one short of the width is typed", row = "Ask Codex to do", want = "Ask Codex to do" },
  {
    name = "a start of one on the widest row is typed",
    row = "Ask Codex to do",
    footer = "  ? for shortcuts", -- as wide as the composer's row
    want = "Ask Codex to do",
  },
  { name = "more than one is typed", row = "Ask Codex to do anything else", want = "Ask Codex to do anything else" },
  { name = "typed text", row = "fix the bug", want = "fix the bug" },
}
for _, case in ipairs(placeholder_cases) do
  T["read_screen()"]["a placeholder: " .. case.name] = function()
    local lines = vim.deepcopy(captures.get("codex", "an-empty-composer").lines)
    lines[2] = P .. " " .. case.row
    if case.footer then
      lines[#lines] = case.footer
    end
    eq(codex():read_screen(lines).input, case.want)
  end
end

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "no lines", lines = {}, want = { reason = "no composer on screen: no › row" } },
  { name = "only blank lines", lines = { "", "  ", "" }, want = { reason = "no composer on screen: no › row" } },
  { name = "a bare chevron, its space trimmed", lines = { P }, want = { first = 1, last = 1 } },
  {
    name = "a chevron without a space is not a prompt",
    lines = { P .. "x" },
    want = { reason = "no composer on screen: no › row" },
  },
  {
    name = "an ASCII > is not a prompt",
    lines = { "> 1. Sign in" },
    want = { reason = "no composer on screen: no › row" },
  },
  {
    name = "blank rows below the footer",
    lines = { P .. " hi", "", "  ? for shortcuts", "", "" },
    want = { first = 1, last = 1 },
  },
  {
    name = "continuation rows without a footer run to the bottom",
    lines = { P .. " a", "  b", "  c" },
    want = { first = 1, last = 3 },
  },
  {
    name = "continuation rows, a blank row, then the footer",
    lines = { P .. " a", "  b", "", "  ? for shortcuts" },
    want = { first = 1, last = 2 },
  },
  {
    name = "a numbered row with a hint below is a dialog",
    lines = { P .. " 1. Yes", "", "  enter continue · esc skip" },
    want = { reason = "a dialog is open: 1. Yes" },
  },
  {
    name = "a numbered row alone is input",
    lines = { P .. " 1. Yes", "", "  ? for shortcuts" },
    want = { first = 1, last = 1 },
  },
  {
    name = "a numbered row with options but the composer footer is input",
    lines = { P .. " 1. a", "  2. b", "", "  esc again to edit previous message   100% context left" },
    want = { first = 1, last = 2 },
  },
  {
    name = "the last option selected, another option above",
    lines = { "  1. Yes", P .. " 2. No" },
    want = { reason = "a dialog is open: 2. No" },
  },
  {
    name = "a typed numbered list above the model and folder line is input",
    lines = { P .. " 1. a", "  2. b", "", "  gpt-5 high · ~/dev/x" },
    want = { first = 1, last = 2 },
  },
  {
    name = "a typed numbered list above a Windows folder line is input",
    lines = { P .. " 1. a", "  2. b", "", "  gpt-5 · C:\\dev" },
    want = { first = 1, last = 2 },
  },
  {
    name = "an indented prompt row with an `enter to submit` hint below is a dialog",
    lines = { "  " .. P .. " Type your answer", "", "  enter to submit answer | esc to interrupt" },
    want = { reason = "a dialog is open: Type your answer" },
  },
  {
    name = "typed hint words below a first-column prompt, no footer, are input",
    lines = { P .. " Type your answer", "", "  enter to submit answer | esc to interrupt" },
    want = { first = 1, last = 3 },
  },
  {
    name = "an indented prompt row with its hint off screen is a dialog, not the older prompt above",
    lines = { P .. " run the order tool", "", "  Field 1/5", "  amount", "", "  " .. P .. " 4" },
    want = { reason = "a dialog is open: 4" },
  },
  {
    name = "a numbered option alone, no footer, is a dialog",
    lines = { P .. " 1. Read Only (current)  Codex can read", "                          files" },
    want = { reason = "a dialog is open: 1. Read Only (current)  Codex can read" },
  },
  {
    name = "a numbered option with a hint below is a dialog",
    lines = { P .. " 2. No", "", "  Press enter to confirm" },
    want = { reason = "a dialog is open: 2. No" },
  },
  {
    name = "an indented prompt row above a hint is a dialog",
    lines = { P .. " old", "", "  Field 1/1", "  " .. P .. " 4", "", "  enter to submit | esc to cancel" },
    want = { reason = "a dialog is open: 4" },
  },
  {
    name = "an indented prompt row without a hint is a typed line",
    lines = { P .. " a", "  " .. P .. " b", "", "  ? for shortcuts" },
    want = { first = 1, last = 2 },
  },
  {
    name = "dialog words typed on the composer row, no footer",
    lines = { P .. " how to submit, esc to cancel" },
    want = { first = 1, last = 1 },
  },
  {
    name = "a running task's `esc to interrupt` below is not a hint",
    lines = { P .. " hi", "", "  esc to interrupt" },
    want = { first = 1, last = 3 },
  },
  {
    name = "a bottom group without a footer row is input",
    lines = { P .. " a", "", "  b" },
    want = { first = 1, last = 3 },
  },
  {
    name = "output in the first column below the last prompt",
    lines = { P .. " old", "• reply" },
    want = { reason = "no composer on screen: newer output below the last › row" },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    eq(require("duet.agents.codex.screen").parse(case.lines), case.want)
  end
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the
---adapter's `env`; give its reports as "<kind>: <message>". Codex's config files are in a
---temporary dir (`CODEX_HOME`, unless `env` sets it, the system's and the managed one), with
---`files.home`, `files.system` and `files.managed` as their text (missing without one). A script
---that does not answer `features list` says `hooks  stable  true` to it.
---@param lines string[]
---@param env? table<string, string>
---@param args? string[] the adapter's `args`
---@param files? { home?: string, system?: string, managed?: string, managed_dir?: boolean } `managed_dir`: a directory in the managed file's place
---@param config? table more of duet's config, over the agent's
---@return string[] reports
---@return table<integer, any> advice the advice each report was given, by its index
local function health_reports(lines, env, args, files, config)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/home", "p")
  local script = dir .. "/codex"
  local head = { "#!/bin/sh" }
  if not table.concat(lines, "\n"):find("features list", 1, true) then
    head[#head + 1] = 'case "$*" in *"features list") echo "hooks  stable  true"; exit 0;; esac'
  end
  vim.fn.writefile(vim.list_extend(head, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  files = files or {}
  if files.home then
    h.write_file(dir, "home/config.toml", files.home)
  end
  if files.system then
    h.write_file(dir, "system.toml", files.system)
  end
  if files.managed_dir then
    -- A directory where the file should be: it exists, and is never opened (not a regular file).
    vim.fn.mkdir(dir .. "/managed.toml", "p")
  elseif files.managed then
    h.write_file(dir, "managed.toml", files.managed)
  end
  require("duet.agents.codex").SYSTEM_CONFIG = dir .. "/system.toml"
  require("duet.agents.codex").MANAGED_CONFIG = dir .. "/managed.toml"
  env = vim.tbl_extend("keep", env or {}, { CODEX_HOME = dir .. "/home" })
  require("duet.config").setup(
    vim.tbl_extend("force", { agents = { codex = { cmd = { script }, env = env, args = args } } }, config or {})
  )
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local ok, err = pcall(codex().health, codex())
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice
end

-- What health() says, last, of duet's Codex hooks on a Codex of M.HOOKS_SINCE or later.
local HOOKS_ON = "ok: agent status: busy, needs you, done and idle through duet's Codex hooks. Codex asks once "
  .. 'to trust them ("Hooks need review": answer "Trust all and continue"), and again whenever the hook command '
  .. "changes (Neovim updated or installed elsewhere, duet moved, a Neovim whose path changes on every start such "
  .. 'as an AppImage); "Continue without trusting" leaves done only, through notify, and typed placeholders '
  .. "add no context"

T["health()"]["reports the version and the sign-in (duet.agents reports plan review)"] = function()
  local reports = health_reports({
    -- The adapter's env reaches both checks.
    -- codex-cli 0.173.0 prints its status on stderr.
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using $CODEX_FAKE_HOW" >&2; exit 0; fi',
    'echo "codex-cli $CODEX_FAKE_VERSION"',
  }, { CODEX_FAKE_HOW = "ChatGPT", CODEX_FAKE_VERSION = "9.9.9" })
  eq(reports, {
    "ok: codex version: codex-cli 9.9.9",
    "ok: codex: signed in (ChatGPT)",
    HOOKS_ON,
  })
end

-- Both checks run in the environment the agent gets: without an outer Codex session's
-- variables and tmux's (#503), unless agents.codex.env sets them.
T["health()"]["runs its checks without an outer session's variables"] = function()
  local outer = {
    CODEX_SANDBOX = "seatbelt",
    CODEX_THREAD_ID = "outer",
    TMUX = "/tmp/tmux-1/default,1,0",
    TMUX_PANE = "%1",
  }
  local saved = {}
  for name, value in pairs(outer) do
    saved[name] = vim.env[name] or false
    vim.env[name] = value
  end
  local ok, reports = pcall(health_reports, {
    -- Each check prints what it saw: `-` for an unset variable.
    'seen="${CODEX_SANDBOX:--}/${CODEX_THREAD_ID:--}/${TMUX:--}/${TMUX_PANE:--}"',
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using $seen"; exit 0; fi',
    'echo "codex-cli $seen"',
  }, { CODEX_THREAD_ID = "mine" })
  for name, value in pairs(saved) do
    vim.env[name] = value or nil
  end
  eq(ok, true)
  -- "-/mine/-/-" has a "/" and a "-": not a method duet shows.
  eq(reports, {
    "ok: codex version: codex-cli -/mine/-/-",
    "ok: codex: signed in",
    "info: agent status: done only, through notify: cannot read Codex's version for its hooks (0.150.0 or later)",
  })
end

T["health()"]["says, last, that the agent status is off when args set notify and turn the hooks off"] = function()
  local reports = health_reports({ 'echo "codex-cli 9.9.9"' }, nil, { "-c", 'notify=["x"]', "--disable", "hooks" })
  eq(reports[1], "ok: codex version: codex-cli 9.9.9")
  eq(
    reports[#reports],
    "info: agent status is off: agents.codex.cmd or args set notify with -c, which runs instead of duet's, "
      .. "and duet's Codex hooks are off: agents.codex.cmd or args turn Codex's hooks feature off"
  )
end

T["health()"]["says the status is busy from sends only without duet's hooks when the user's notify runs"] = function()
  local reports, advice = health_reports({
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
    'echo "codex-cli 0.149.9"',
  }, nil, { "-c", 'notify=["x"]' })
  -- Not that duet's hooks report the status: they don't.
  eq(reports[#reports - 1], "info: agents.codex.cmd or args set notify with -c: yours runs instead of duet's")
  eq(reports[#reports], "warn: agent status: busy from duet's sends only: duet's hooks need Codex 0.150.0 or later")
  eq(advice[#reports], { "Update Codex for busy, needs you and idle" })
end

T["health()"]["checks no sign-in when the version check fails"] = function()
  local reports = health_reports({
    'if [ "$1 $2" = "login status" ]; then echo "Not logged in" >&2; exit 1; fi',
    "echo boom >&2; exit 3",
  })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/codex %-%-version exited with 3: boom$") ~= nil, true)
end

T["health()"]["warns when codex is not signed in"] = function()
  local reports = health_reports({
    'if [ "$1 $2" = "login status" ]; then echo "Not logged in" >&2; exit 1; fi',
    'echo "codex-cli 9.9.9"',
  })
  eq(reports, {
    "ok: codex version: codex-cli 9.9.9",
    "warn: codex: not signed in",
    HOOKS_ON,
  })
end

-- Criterion 4: whether duet's Codex hooks are on, and what Codex asks.
local hooks_health_cases = {
  { name = "on from 0.150.0", version = "codex-cli 0.150.0", want = HOOKS_ON },
  {
    name = "an older Codex: a warning",
    version = "codex-cli 0.149.9",
    want = "warn: agent status: done only, through notify: duet's hooks need Codex 0.150.0 or later",
    advice = { "Update Codex for busy, needs you and idle" },
  },
  {
    name = "the user's -c hooks: info",
    version = "codex-cli 0.178.0",
    args = { "-c", "hooks.Stop=[]" },
    want = "info: agent status: done only, through notify: duet's Codex hooks are off: "
      .. "agents.codex.cmd or args set hooks with -c, which duet's own -c hooks would replace",
  },
  {
    name = "the hooks feature off: info",
    version = "codex-cli 0.178.0",
    args = { "--disable", "hooks" },
    want = "info: agent status: done only, through notify: duet's Codex hooks are off: "
      .. "agents.codex.cmd or args turn Codex's hooks feature off",
  },
}

for _, case in ipairs(hooks_health_cases) do
  T["health()"]["says whether duet's hooks are on: " .. case.name] = function()
    local reports, advice = health_reports({
      'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
      "echo " .. vim.fn.shellescape(case.version),
    }, nil, case.args)
    eq(reports[#reports], case.want)
    eq(advice[#reports], case.advice)
  end
end

-- #711: Codex's hooks feature, from `codex features list` (codex-cli 0.178.0).
T["features_hooks()"] = MiniTest.new_set()

local features_hooks_cases = {
  {
    name = "on",
    text = "apps  stable  true\nhooks                                    stable             true\n",
    want = true,
  },
  { name = "off", text = "hooks                                    stable             false\n", want = false },
  { name = "a two-word stage", text = "hooks  under development  false\n", want = false },
  { name = "CRLF and trailing spaces", text = "x  stable  true\r\nhooks  stable  false  \r\n", want = false },
  { name = "no hooks row", text = "apps  stable  true\nplugin_hooks  removed  false\n", want = nil },
  { name = "the old name's row only", text = "codex_hooks  removed  false\n", want = nil },
  { name = "a value that is not a boolean", text = "hooks  stable  maybe\n", want = nil },
  { name = "empty", text = "", want = nil },
}

for _, case in ipairs(features_hooks_cases) do
  T["features_hooks()"][case.name] = function()
    eq(require("duet.agents.codex").features_hooks(case.text), case.want)
  end
end

---A codex of 0.178.0, signed in, whose `features list` prints `features` (with `\n`) and exits
---with `code`; each call of it appends its arguments and its cwd to the file `calls`.
---@param calls string
---@param features string
---@param code? integer
---@return string[]
local function features_script(calls, features, code)
  return {
    ('echo "$*" >> %s; pwd >> %s'):format(vim.fn.shellescape(calls), vim.fn.shellescape(calls)),
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
    ('case "$*" in *"features list") printf "%%b\\n" %s; exit %d;; esac'):format(
      vim.fn.shellescape(features),
      code or 0
    ),
    'echo "codex-cli 0.178.0"',
  }
end

local FEATURES_OFF = "info: agent status: done only, through notify: duet's Codex hooks are off: "
  .. "Codex's configuration (its config files, or the -c, --enable or --disable of agents.codex.args) turns "
  .. "its hooks feature off (`codex features list`: hooks false); turn the "
  .. "feature on (`[features] hooks = true`, or `--enable hooks` in agents.codex.args) for busy, needs you and idle"

-- #801: with the feature off, Codex runs no prompt hook, and duet gives no get_context line.
local PLACEHOLDERS_OFF = "warn: typed placeholders: Codex's hooks feature is off, so a {name} typed in Codex's "
  .. "prompt adds no context, and duet's system prompt does not ask Codex to call get_context for it"

local features_health_cases = {
  {
    name = "hooks false: done only, and placeholders add nothing",
    features = "apps  stable  true\\nhooks  stable  false",
    want = FEATURES_OFF,
    placeholders = true,
  },
  {
    name = "hooks false, placeholders off: done only",
    features = "hooks  stable  false",
    want = FEATURES_OFF,
    config = { placeholders = { enabled = false } },
  },
  { name = "hooks true: on", features = "hooks  stable  true", want = HOOKS_ON },
  {
    name = "features list fails: on, and says it could not ask",
    features = "error: unrecognized subcommand",
    code = 2,
    -- The script prints its error on stdout: no stderr line to add. (After the codex's path.)
    unknown = " features list exited with 2",
    want = HOOKS_ON,
  },
  {
    name = "no hooks row: on, and says it could not ask",
    features = "apps  stable  true",
    unknown = " features list printed no `hooks` row",
    want = HOOKS_ON,
  },
}

for _, case in ipairs(features_health_cases) do
  T["health()"]["asks Codex whether its hooks feature is on: " .. case.name] = function()
    local calls = vim.fn.tempname()
    local script = features_script(calls, case.features, case.code)
    local reports = health_reports(script, nil, nil, nil, case.config)
    vim.fn.delete(calls)
    if case.placeholders then
      eq(table.remove(reports), PLACEHOLDERS_OFF)
    end
    eq(reports[#reports], case.want)
    local unknown = {}
    for _, line in ipairs(reports) do
      if line:find("cannot ask Codex", 1, true) then
        unknown[#unknown + 1] = line
      end
    end
    if case.unknown then
      eq(#unknown, 1)
      eq(reports[#reports - 1], unknown[1])
      eq(vim.startswith(unknown[1], "info: cannot ask Codex whether its hooks feature is on: "), true)
      eq(vim.endswith(unknown[1], case.unknown), true)
    else
      eq(unknown, {})
    end
  end
end

T["health()"]["says it could not ask features list when it exits non-zero, with stderr's first line"] = function()
  local calls = vim.fn.tempname()
  local reports = health_reports({
    ('echo "$*" >> %s'):format(vim.fn.shellescape(calls)),
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
    'case "$*" in *"features list") printf "error: bad flag\\nmore\\n" >&2; exit 2;; esac',
    'echo "codex-cli 0.178.0"',
  })
  vim.fn.delete(calls)
  eq(reports[#reports], HOOKS_ON)
  eq(reports[#reports - 1]:match(" features list exited with 2: error: bad flag$") ~= nil, true)
end

T["health()"]["passes features list the args' -c, --enable, --disable and -C only, in the project's root"] = function()
  local calls = vim.fn.tempname()
  local root = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/sub", "p")
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(root .. "/sub")
  local ok, reports = pcall(health_reports, features_script(calls, "hooks  stable  true"), nil, {
    "-c",
    "features.hooks=true",
    "-m",
    "o3",
    "-p",
    "work",
    "--enable",
    "hooks",
    "-cmodel=o3",
    "--config=a=1",
    "--disable=apps",
    "-c=b=2",
    "--enable=apps",
    "-C",
    "other",
    "--cd=more",
    "--search",
    "-c",
  })
  vim.fn.chdir(cwd)
  local lines = vim.fn.readfile(calls)
  vim.fn.delete(calls)
  vim.fn.delete(root, "rf")
  eq(ok, true)
  eq(reports[#reports], HOOKS_ON)
  -- The profile's file is not checked, and health says so.
  eq(
    reports[#reports - 1],
    "info: agents.codex.args choose a profile (-p): its file is not checked for the hooks feature "
      .. "(`codex features list` takes no profile)"
  )
  -- The calls: --version, login status, features list; each with its cwd.
  eq(
    lines[5],
    "-c features.hooks=true --enable hooks -cmodel=o3 --config=a=1 --disable=apps -c=b=2 --enable=apps "
      .. "-C other --cd=more features list"
  )
  -- The git root, not the editor's cwd below it.
  eq(lines[6], root)
end

T["health()"]["gives the managed notify's warning the verdict of features list"] = function()
  local calls = vim.fn.tempname()
  local reports =
    health_reports(features_script(calls, "hooks  stable  false"), nil, nil, { managed = 'notify = ["audit"]\n' })
  vim.fn.delete(calls)
  local found = false
  for _, line in ipairs(reports) do
    if line:find("managed%.toml:1 sets notify: .*, so Codex's status will not report done$") then
      found = true
    end
  end
  eq(found, true)
  eq(table.remove(reports), PLACEHOLDERS_OFF)
  eq(reports[#reports], FEATURES_OFF)
end

local features_not_asked_cases = {
  { name = "an older Codex", version = "codex-cli 0.149.0" },
  { name = "the args turn the hooks off", version = "codex-cli 0.178.0", args = { "--disable", "hooks" } },
  { name = "an unreadable version", version = "codex-cli" },
}

for _, case in ipairs(features_not_asked_cases) do
  T["health()"]["does not ask features list: " .. case.name] = function()
    local calls = vim.fn.tempname()
    health_reports({
      ('echo "$*" >> %s'):format(vim.fn.shellescape(calls)),
      'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
      'case "$*" in *"features list") exit 0;; esac',
      "echo " .. vim.fn.shellescape(case.version),
    }, nil, case.args)
    local lines = vim.fn.readfile(calls)
    vim.fn.delete(calls)
    eq(lines, { "--version", "login status" })
  end
end

-- #319: whether Codex is signed in, from `codex login status` (codex-cli 0.173.0).
T["auth_report()"] = MiniTest.new_set()

local UNKNOWN = "could not tell whether codex is signed in: "
local auth_cases = {
  {
    name = "signed in: the method",
    result = { code = 0, stdout = "Logged in using ChatGPT\n", stderr = "" },
    want = { level = "ok", message = "codex: signed in (ChatGPT)" },
  },
  {
    name = "signed in, the status on stderr (codex-cli 0.173.0)",
    result = { code = 0, stdout = "", stderr = "Logged in using ChatGPT\n" },
    want = { level = "ok", message = "codex: signed in (ChatGPT)" },
  },
  {
    name = "signed in with an API key on stderr: the key left out",
    result = { code = 0, stdout = "", stderr = "Logged in using an API key - sk-proj-***ABCDE\n" },
    want = { level = "ok", message = "codex: signed in (an API key)" },
  },
  {
    name = "signed in with an API key: the key left out",
    result = { code = 0, stdout = "Logged in using an API key - sk-proj-***ABCDE\n", stderr = "" },
    want = { level = "ok", message = "codex: signed in (an API key)" },
  },
  {
    name = "signed in, a method with other characters: left out",
    result = { code = 0, stdout = "Logged in using someone@example.com\n", stderr = "" },
    want = { level = "ok", message = "codex: signed in" },
  },
  {
    name = "signed in, no method",
    result = { code = 0, stdout = "Logged in\n", stderr = "" },
    want = { level = "ok", message = "codex: signed in" },
  },
  {
    name = "other text, exit 0: cannot tell, the text not shown",
    result = { code = 0, stdout = "Authenticated as someone@example.com\n", stderr = "" },
    want = { level = "info", message = UNKNOWN .. "`codex login status` did not say" },
  },
  {
    name = "a failure with stdout only: stdout not shown",
    result = { code = 1, stdout = "Account: someone@example.com\n", stderr = "" },
    want = { level = "info", message = UNKNOWN .. "`codex login status` exited with 1" },
  },
  {
    name = "not signed in, on stderr",
    result = { code = 1, stdout = "", stderr = "Not logged in\n" },
    want = { level = "warn", message = "codex: not signed in", advice = { "Run `codex login`" } },
  },
  {
    name = "not signed in, on stdout",
    result = { code = 0, stdout = "Not logged in\n", stderr = "" },
    want = { level = "warn", message = "codex: not signed in", advice = { "Run `codex login`" } },
  },
  {
    name = "an old CLI without the subcommand",
    result = { code = 2, stdout = "", stderr = "error: unrecognized subcommand 'status'\n\nUsage: …\n" },
    want = {
      level = "info",
      message = UNKNOWN .. "`codex login status` exited with 2: error: unrecognized subcommand 'status'",
    },
  },
  {
    name = "exit 0, no output",
    result = { code = 0, stdout = "", stderr = "" },
    want = { level = "info", message = UNKNOWN .. "`codex login status` did not say" },
  },
  {
    name = "a timeout",
    result = { code = 124, signal = 9, stdout = "", stderr = "" },
    want = { level = "info", message = UNKNOWN .. "`codex login status` did not answer in time" },
  },
  {
    name = "the command could not run",
    result = "ENOENT: no such file or directory",
    want = { level = "info", message = UNKNOWN .. "ENOENT: no such file or directory" },
  },
}

for _, case in ipairs(auth_cases) do
  T["auth_report()"][case.name] = function()
    eq(require("duet.agents.codex").auth_report(case.result), case.want)
  end
end

-- A codex that says its version and that it is signed in, so a case reads the config check.
local SIGNED_IN = {
  'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
  'echo "codex-cli 9.9.9"',
}

T["health()"]["warns about a notify in Codex's config files that duet's replaces"] = function()
  local reports = health_reports(SIGNED_IN, nil, nil, {
    home = 'model = "o3"\nnotify = ["notify-send", "Codex"]\n',
    system = '# managed\n"notify" = ["x"]\n',
  })
  eq(#reports, 5)
  eq(reports[3]:find("^warn: .*/home/config%.toml:2 sets notify: duet's own notify") ~= nil, true)
  eq(reports[4]:find("^warn: .*/system%.toml:2 sets notify") ~= nil, true)
end

T["health()"]["reads CODEX_HOME from the adapter's env"] = function()
  local dir = vim.fn.tempname()
  h.write_file(dir, "config.toml", "notify = []\n")
  local reports = health_reports(SIGNED_IN, { CODEX_HOME = dir })
  vim.fn.delete(dir, "rf")
  eq(#reports, 4)
  local shown = vim.pesc(vim.fn.fnamemodify(dir, ":~") .. "/config.toml")
  eq(reports[3]:find("^warn: " .. shown .. ":1 sets notify") ~= nil, true)
end

T["health()"]["reads a relative CODEX_HOME in the project's root"] = function()
  local root = vim.fn.resolve(vim.fn.tempname())
  h.write_file(root, "conf/config.toml", "notify = []\n")
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(root)
  local ok, reports = pcall(health_reports, SIGNED_IN, { CODEX_HOME = "conf" })
  vim.fn.chdir(cwd)
  vim.fn.delete(root, "rf")
  eq(ok, true)
  eq(#reports, 4)
  eq(reports[3]:find("/conf/config%.toml:1 sets notify") ~= nil, true)
end

T["health()"]["reports no notify in a profile or another table, nor a missing file"] = function()
  local reports = health_reports(SIGNED_IN, nil, nil, { home = '[profiles.work]\nnotify = ["x"]\n' })
  eq(reports, { "ok: codex version: codex-cli 9.9.9", "ok: codex: signed in (ChatGPT)", HOOKS_ON })
end

-- What health() says, last, when the user's -c notify runs instead of duet's and the hooks are on.
local OWN_NOTIFY = {
  "info: agents.codex.cmd or args set notify with -c: yours runs instead of duet's, so duet's Codex hooks "
    .. "alone report the agent status",
  (HOOKS_ON:gsub("leaves done only, through notify, ", "leaves busy from duet's sends only, ")),
}

T["health()"]["checks no config file when args set notify"] = function()
  local reports = health_reports(SIGNED_IN, nil, { "-c", 'notify=["x"]' }, { home = 'notify = ["mine"]\n' })
  eq(reports, vim.list_extend({ "ok: codex version: codex-cli 9.9.9", "ok: codex: signed in (ChatGPT)" }, OWN_NOTIFY))
end

T["health()"]["warns about a notify in Codex's managed config that replaces duet's"] = function()
  local reports = health_reports(SIGNED_IN, nil, nil, {
    home = 'notify = ["mine"]\n',
    managed = '# set by IT\nmodel = "o3"\nnotify = ["audit"]\n',
  })
  eq(#reports, 5)
  -- The user's config.toml first, as before.
  eq(reports[3]:find("^warn: .*/home/config%.toml:1 sets notify: duet's own notify") ~= nil, true)
  eq(
    reports[4]:find(
      "^warn: .*/managed%.toml:3 sets notify: Codex's managed config replaces duet's own notify %(the agent status%), so Codex reports done only through its Stop hook, once you trust duet's hooks$"
    ) ~= nil,
    true
  )
end

T["health()"]["says a managed notify leaves no done when duet's hooks are off (an older Codex)"] = function()
  local reports = health_reports({
    'if [ "$1 $2" = "login status" ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi',
    'echo "codex-cli 0.149.0"',
  }, nil, nil, { managed = 'notify = ["audit"]\n' })
  local found = false
  for _, line in ipairs(reports) do
    if line:find("managed%.toml:1 sets notify: .*, so Codex's status will not report done$") then
      found = true
    end
  end
  eq(found, true)
end

T["health()"]["gives the managed config's warning the administrator's advice"] = function()
  local reports, advice = health_reports(SIGNED_IN, nil, nil, { managed = "notify = []\n" })
  eq(#reports, 4)
  eq(reports[3]:find("^warn: .*/managed%.toml:1 sets notify") ~= nil, true)
  eq(advice[3], { "The file is managed by an administrator: only they can remove its notify" })
end

local managed_quiet_cases = {
  { name = "no managed file", files = {} },
  { name = "notify only in a table", files = { managed = '[profiles.work]\nnotify = ["x"]\n' } },
  { name = "notify in a comment", files = { managed = '# notify = ["x"]\n' } },
  { name = "notify in a multi-line string", files = { managed = 'x = """\nnotify = ["x"]\n"""\n' } },
}

for _, case in ipairs(managed_quiet_cases) do
  T["health()"]["reports nothing about a managed config: " .. case.name] = function()
    local reports = health_reports(SIGNED_IN, nil, nil, case.files)
    eq(reports, { "ok: codex version: codex-cli 9.9.9", "ok: codex: signed in (ChatGPT)", HOOKS_ON })
  end
end

T["health()"]["warns about a managed config it cannot read"] = function()
  local reports = health_reports(SIGNED_IN, nil, nil, { managed_dir = true })
  eq(#reports, 4)
  eq(reports[3]:find("^warn: cannot read .*managed%.toml: ") ~= nil, true)
end

T["health()"]["checks no managed config when args set notify"] = function()
  local reports = health_reports(SIGNED_IN, nil, { "-c", 'notify=["x"]' }, { managed = 'notify = ["audit"]\n' })
  eq(reports, vim.list_extend({ "ok: codex version: codex-cli 9.9.9", "ok: codex: signed in (ChatGPT)" }, OWN_NOTIFY))
end

T["health()"]["reads no managed config on Windows"] = function()
  local has = vim.fn.has
  -- selene: allow(incorrect_standard_library_use)
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.fn.has = function(feature)
    if feature == "win32" then
      return 1
    end
    return has(feature)
  end
  local ok, reports = pcall(health_reports, SIGNED_IN, nil, nil, { managed = 'notify = ["audit"]\n' })
  -- selene: allow(incorrect_standard_library_use)
  vim.fn.has = has
  eq(ok, true)
  eq(reports, {
    "ok: codex version: codex-cli 9.9.9",
    "ok: codex: signed in (ChatGPT)",
    "info: agent status: done only, through notify: duet's Codex hooks are off: on Windows, Codex runs a hook's "
      .. "command through PowerShell or cmd, and duet's is quoted for a POSIX shell",
  })
end

T["health()"]["warns about a config file it cannot read"] = function()
  -- A directory where the file should be: it exists, and is never opened (not a regular file).
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/config.toml", "p")
  local reports = health_reports(SIGNED_IN, { CODEX_HOME = dir })
  vim.fn.delete(dir, "rf")
  eq(#reports, 4)
  eq(reports[3]:find("^warn: cannot read .*config%.toml: ") ~= nil, true)
end

T["health()"]["never opens a config path that is not a regular file; reads a symlink to one"] = function()
  local target = vim.fn.tempname()
  vim.fn.writefile({ 'notify = ["x"]' }, target)
  local cases = {
    {
      name = "a FIFO",
      make = function(path)
        h.run({ "mkfifo", path })
      end,
      special = true,
    },
    {
      name = "a symlink to /dev/zero",
      make = function(path)
        assert(vim.uv.fs_symlink("/dev/zero", path))
      end,
      special = true,
    },
    {
      name = "a symlink to a regular file",
      make = function(path)
        assert(vim.uv.fs_symlink(target, path))
      end,
    },
  }
  for _, case in ipairs(cases) do
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    case.make(dir .. "/config.toml")
    local reports = health_reports(SIGNED_IN, { CODEX_HOME = dir })
    vim.fn.delete(dir, "rf")
    local shown = vim.pesc(vim.fn.fnamemodify(dir, ":~") .. "/config.toml")
    local want = case.special and "^warn: cannot read " .. shown .. ": not a regular file$"
      or "^warn: " .. shown .. ":1 sets notify: "
    eq({ case.name, #reports, reports[3]:find(want) ~= nil }, { case.name, 4, true })
  end
  vim.fn.delete(target)
end

T["health()"]["keeps the warning of a regular config file it cannot open"] = function()
  local dir = vim.fn.tempname()
  h.write_file(dir, "config.toml", 'notify = ["x"]\n')
  assert(vim.uv.fs_chmod(dir .. "/config.toml", 0))
  if vim.uv.fs_access(dir .. "/config.toml", "R") then
    vim.fn.delete(dir, "rf")
    MiniTest.skip("a mode 000 file is still readable here (root?)")
  end
  local reports = health_reports(SIGNED_IN, { CODEX_HOME = dir })
  vim.fn.delete(dir, "rf")
  eq(#reports, 4)
  eq(reports[3]:find("^warn: cannot read .*config%.toml: ") ~= nil, true)
  eq(reports[3]:find("not a regular file", 1, true), nil)
end

T["health()"]["warns about a config file under a CODEX_HOME it cannot search"] = function()
  local dir = vim.fn.tempname()
  h.write_file(dir, "config.toml", 'notify = ["x"]\n')
  assert(vim.uv.fs_chmod(dir, 0))
  MiniTest.finally(function()
    vim.uv.fs_chmod(dir, tonumber("755", 8))
    vim.fn.delete(dir, "rf")
  end)
  if vim.uv.fs_stat(dir .. "/config.toml") then
    MiniTest.skip("a mode 000 directory is still searchable here (root?)")
  end
  local reports = health_reports(SIGNED_IN, { CODEX_HOME = dir })
  local shown = vim.pesc(vim.fn.fnamemodify(dir, ":~") .. "/config.toml")
  eq(#reports, 4)
  eq(reports[3]:find("^warn: cannot read " .. shown .. ": EACCES: permission denied$") ~= nil, true)
end

T["health()"]["takes a config path under a regular file or a dangling symlink for a missing file"] = function()
  local cases = {
    {
      name = "under a regular file (ENOTDIR)",
      make = function(dir)
        h.write_file(dir, "home", "a file, not a directory\n")
        return dir .. "/home"
      end,
    },
    {
      name = "a dangling symlink",
      make = function(dir)
        vim.fn.mkdir(dir .. "/home", "p")
        assert(vim.uv.fs_symlink(dir .. "/gone.toml", dir .. "/home/config.toml"))
        return dir .. "/home"
      end,
    },
  }
  for _, case in ipairs(cases) do
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local home = case.make(dir)
    local reports = health_reports(SIGNED_IN, { CODEX_HOME = home })
    vim.fn.delete(dir, "rf")
    eq(
      { case.name, reports },
      { case.name, { "ok: codex version: codex-cli 9.9.9", "ok: codex: signed in (ChatGPT)", HOOKS_ON } }
    )
  end
end

T["root_notify()"] = MiniTest.new_set()

local root_notify_cases = {
  { name = "none", text = 'model = "o3"\n', want = nil },
  { name = "an empty file", text = "", want = nil },
  { name = "at the root", text = 'model = "o3"\nnotify = ["a", "b"]\n', want = 2 },
  { name = "indented, no spaces", text = '  notify=["a"]', want = 1 },
  { name = "a quoted key", text = "'notify' = []", want = 1 },
  { name = "after a table header", text = '[tui]\nnotify = ["a"]\n', want = nil },
  { name = "in a profile", text = '[profiles.p]\nnotify = ["a"]\n', want = nil },
  { name = "after an array of tables", text = '[[x]]\nnotify = ["a"]\n', want = nil },
  { name = "a commented-out line", text = '# notify = ["a"]\n', want = nil },
  { name = "a key that starts with notify", text = "notify_x = 1\n", want = nil },
  { name = "a dotted key", text = "tui.notifications = true\n", want = nil },
  {
    name = "after a multi-line array with a nested array",
    text = 'x = [\n  [1, 2],\n  "]",\n]\nnotify = ["a"]\n',
    want = 5,
  },
  { name = "inside a multi-line string", text = 'x = """\nnotify = 1\n[t]\n"""\nnotify = []\n', want = 5 },
  { name = "inside a literal multi-line string", text = "x = '''\n[t]\n'''\nnotify = []\n", want = 4 },
  { name = "a one-line multi-line string", text = 'x = """[a"""\nnotify = []\n', want = 2 },
  { name = "a string with a bracket and an escaped quote", text = 'x = "[\\"#"\nnotify = []\n', want = 2 },
  { name = "a comment with a bracket", text = "x = 1 # [\nnotify = []\n", want = 2 },
  { name = "a multi-line inline value", text = "x = {\n  a = 1 }\nnotify = []\n", want = 3 },
  { name = "CRLF line ends", text = 'model = "o3"\r\nnotify = []\r\n', want = 2 },
  { name = "after a byte order mark", text = "\239\187\191notify = []\n", want = 1 },
  { name = "an escaped quote in a multi-line string", text = 'x = """a \\""" b"""\nnotify = []\n', want = 2 },
  {
    name = "an escaped quote across lines of a multi-line string",
    text = 'x = """\n\\"""\n[t]\n"""\nnotify = []\n',
    want = 5,
  },
  { name = "a multi-line string ending in a quote", text = 'x = """a""""\nnotify = []\n', want = 2 },
}

for _, case in ipairs(root_notify_cases) do
  T["root_notify()"][case.name] = function()
    eq(require("duet.agents.codex").root_notify(case.text), case.want)
  end
end

return T
