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
local EXTENSION = RUN .. "/pi/duet.ts"
local SKILLS = RUN .. "/skills"

local function pi()
  return assert(require("duet.agents").get("pi"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

local SKILL = { name = "explain", description = 'Walk "them" through', content = "Do it.\n" }
local SKILL_MD = '---\nname: "explain"\ndescription: "Walk \\"them\\" through"\n---\n\nDo it.\n'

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

local HOOK = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" }

-- The hook `status` as duet.launch offers it, one per event of the adapter's hook_events.
local HOOKS = vim.tbl_map(function(event)
  return { name = "status", event = event, command = HOOK, timeout_s = 30, async = true }
end, { "input", "agent_settled", "ui_prompt_start", "ui_prompt_end", "session_start" })

-- What the extension runs of HOOKS.
local EXTENSION_HOOKS = vim.tbl_map(function(hook)
  return { event = hook.event, command = HOOK }
end, HOOKS)

---The hooks in an extension's source (its `const hooks = <json>;` line), decoded.
---@param source string
---@return table
local function hooks_of(source)
  local value = source:match("\nconst hooks = ([^\n]*);\n")
  assert(value, "no `const hooks = …;` line in the extension")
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
    spec = { skills = { SKILL, { name = "other-skill", description = "d", content = "c" } } },
    argv = { "pi", "--skill", SKILLS .. "/explain", "--skill", SKILLS .. "/other-skill" },
    files = {
      [SKILLS .. "/explain/SKILL.md"] = SKILL_MD,
      [SKILLS .. "/other-skill/SKILL.md"] = '---\nname: "other-skill"\ndescription: "d"\n---\n\nc\n',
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
      SKILLS .. "/explain",
    },
    env = { EXTRA = "1" },
    server = server({ timeout = 1 }),
    files = { [PROMPT_FILE] = "hi", [SKILLS .. "/explain/SKILL.md"] = SKILL_MD },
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

-- Side sessions: a fork (`--fork <id>`, the user's flags it exits with left out) and read-only (one
-- `--exclude-tools`, with the user's merged in), after the user's args and before duet's flags.
local SIDE_ARGS = {
  "--model",
  "sonnet",
  "--continue",
  "-xt",
  "ls",
  "-r",
  "--session",
  "x.jsonl",
  "--exclude-tools",
  "a, b,write",
  "--session-id",
  "y",
  "-c",
}
local fork_cases = {
  {
    name = "neither: the user's args as they are",
    spec = { system_prompt = "hi" },
    argv = vim.list_extend(vim.list_extend({ "pi" }, SIDE_ARGS), { "--append-system-prompt", PROMPT_FILE }),
  },
  {
    name = "a fork: without the user's flags it exits with",
    spec = { system_prompt = "hi", fork = "p1" },
    argv = {
      "pi",
      "--model",
      "sonnet",
      "-xt",
      "ls",
      "--exclude-tools",
      "a, b,write",
      "--fork",
      "p1",
      "--append-system-prompt",
      PROMPT_FILE,
    },
  },
  {
    name = "read-only: one --exclude-tools, the user's last one merged in",
    spec = { system_prompt = "hi", read_only = true },
    argv = vim.list_extend({
      "pi",
      "--model",
      "sonnet",
      "--continue",
      "-r",
      "--session",
      "x.jsonl",
      "--session-id",
      "y",
      "-c",
      "--exclude-tools",
      "edit,write,a,b",
    }, { "--append-system-prompt", PROMPT_FILE }),
  },
  {
    name = "a read-only fork",
    spec = { system_prompt = "hi", fork = "p1", read_only = true },
    argv = {
      "pi",
      "--model",
      "sonnet",
      "--fork",
      "p1",
      "--exclude-tools",
      "edit,write,a,b",
      "--append-system-prompt",
      PROMPT_FILE,
    },
  },
  {
    name = "both, an unknown version: tried",
    spec = { fork = "p1", read_only = true, version = "garbage" },
    argv = { "pi", "--model", "sonnet", "--fork", "p1", "--exclude-tools", "edit,write,a,b" },
  },
  {
    name = "both, the first versions with them",
    spec = { fork = "p1", read_only = true, version = "0.77.0" },
    argv = { "pi", "--model", "sonnet", "--fork", "p1", "--exclude-tools", "edit,write,a,b" },
  },
  {
    name = "a pi without --exclude-tools: no exclusions",
    spec = { fork = "p1", read_only = true, version = "pi 0.76.0" },
    argv = { "pi", "--model", "sonnet", "-xt", "ls", "--exclude-tools", "a, b,write", "--fork", "p1" },
  },
  {
    name = "a pi without --fork: fresh, and says why",
    spec = { fork = "p1", version = "0.59.0" },
    argv = vim.list_extend({ "pi" }, SIDE_ARGS),
    fork_off = "pi 0.59.0 has no --fork (it needs 0.60.0)",
  },
  -- A side session leaves out the flags that pick a session, and a --fork of the user's.
  {
    name = "a side session, fresh: without the user's flags that pick a session",
    args = { "--continue", "--fork", "old", "--model", "sonnet", "-r", "--session-id", "y" },
    spec = { side = true },
    argv = { "pi", "--model", "sonnet" },
  },
  {
    name = "a side fork: its own --fork only",
    args = { "--fork", "old", "--session", "x.jsonl", "--model", "sonnet" },
    spec = { side = true, fork = "p1" },
    argv = { "pi", "--model", "sonnet", "--fork", "p1" },
  },
  {
    name = "a side session of a pi without --fork: fresh, without them",
    spec = { side = true, fork = "p1", version = "0.59.0" },
    argv = { "pi", "--model", "sonnet", "-xt", "ls", "--exclude-tools", "a, b,write" },
    fork_off = "pi 0.59.0 has no --fork (it needs 0.60.0)",
  },
  {
    name = "a side session keeps --no-session",
    args = { "--no-session", "--continue" },
    spec = { side = true, fork = "p1" },
    argv = { "pi", "--no-session" },
    fork_off = "agents.pi.args pass --no-session: no session of the main one is saved",
  },
  {
    name = "a main session keeps them",
    args = { "--fork", "old", "--continue" },
    spec = { side = false },
    argv = { "pi", "--fork", "old", "--continue" },
  },
  {
    name = "the user's --no-session: fresh, and says why",
    args = { "--no-session", "--continue" },
    spec = { fork = "p1", read_only = true },
    argv = { "pi", "--no-session", "--continue", "--exclude-tools", "edit,write" },
    fork_off = "agents.pi.args pass --no-session: no session of the main one is saved",
  },
}

for _, case in ipairs(fork_cases) do
  T["launch()"]["side sessions: " .. case.name] = function()
    require("duet.config").setup({ agents = { pi = { args = case.args or SIDE_ARGS } } })
    local plan = pi():launch(spec(case.spec))
    eq(plan.argv, case.argv)
    eq(plan.fork_off, case.fork_off)
  end
end

-- A restart resumes the project's session by id (`--session <id>`, where a fork's flags go) in place
-- of the user's -c or --continue; without one, or with their --no-session, their args as they are.
local restart_cases = {
  {
    name = "--continue and -c: by id, before duet's flags",
    args = { "--model", "sonnet", "--continue", "-c" },
    argv = { "pi", "--model", "sonnet", "--session", "p1", "--append-system-prompt", PROMPT_FILE },
  },
  {
    name = "no continue flag: as they are",
    args = { "--model", "sonnet", "-r" },
    argv = { "pi", "--model", "sonnet", "-r", "--append-system-prompt", PROMPT_FILE },
  },
  {
    name = "--no-session: as they are",
    args = { "--no-session", "-c" },
    argv = { "pi", "--no-session", "-c", "--append-system-prompt", PROMPT_FILE },
  },
}

for _, case in ipairs(restart_cases) do
  T["launch()"]["a restart: " .. case.name] = function()
    require("duet.config").setup({ agents = { pi = { args = case.args } } })
    eq(pi():launch(spec({ system_prompt = "hi", resume = "p1" })).argv, case.argv)
    eq(
      pi():launch(spec({ system_prompt = "hi" })).argv,
      vim.list_extend(vim.list_extend({ "pi" }, case.args), { "--append-system-prompt", PROMPT_FILE })
    )
  end
end

-- Every word after the user's `--` is positional: no continue flag or --no-session there.
local restart_dashes_cases = {
  { name = "-c before --: by id, before it", args = { "-c", "--", "x" }, argv = { "--session", "p1", "--", "x" } },
  { name = "-c after --: as they are", args = { "--", "-c" }, argv = { "--", "-c" } },
  {
    name = "--no-session after --: by id",
    args = { "-c", "--", "--no-session" },
    argv = { "--session", "p1", "--", "--no-session" },
  },
}

for _, case in ipairs(restart_dashes_cases) do
  T["launch()"]["a restart: " .. case.name] = function()
    require("duet.config").setup({ agents = { pi = { args = case.args } } })
    eq(
      vim.list_slice(pi():launch(spec({ resume = "p1" })).argv, 1, #case.argv + 1),
      vim.list_extend({ "pi" }, case.argv)
    )
  end
end

T["launch()"]["gets a fork and read-only from duet.launch, its capabilities"] = function()
  local launch = require("duet.launch")
  local options = assert(launch.options(pi(), "s1", "/work"))
  options.fork, options.read_only = "p1", true
  local s = launch.spec(pi(), options)
  eq({ s.fork, s.read_only }, { "p1", true })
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
  eq(
    vim.tbl_map(function(hook)
      return { hook.name, hook.event }
    end, s.hooks or {}),
    {
      { "status", "input" },
      { "status", "agent_settled" },
      { "status", "ui_prompt_start" },
      { "status", "ui_prompt_end" },
      { "status", "session_start" },
    }
  )
  local names = vim.tbl_map(function(skill)
    return skill.name
  end, s.skills or {})
  table.sort(names)
  eq(names, { "explain" })
  local plan = pi():launch(s)
  local by_path = files(plan)
  local config = registered(by_path[vim.fs.joinpath(s.run_dir, "pi/duet.ts")])
  eq(vim.list_extend({ config.command }, config.args), s.mcp.command)
  eq(config.env, s.mcp.env)
  eq(config.timeout, s.tool_timeout_ms / 1000)
  eq(config.exposure, "direct")
  eq(by_path[vim.fs.joinpath(s.run_dir, "system-prompt.md")], s.system_prompt)
  eq(by_path[vim.fs.joinpath(s.run_dir, "skills/explain/SKILL.md")] ~= nil, true)
  eq(
    hooks_of(by_path[vim.fs.joinpath(s.run_dir, "pi/duet.ts")]),
    vim.tbl_map(function(hook)
      return { event = hook.event, command = hook.command }
    end, s.hooks)
  )
end

T["launch()"]["status hooks"] = MiniTest.new_set()

local status_cases = {
  { name = "unknown version: kept", spec = {} },
  { name = "0.84.4: kept", spec = { version = "0.84.4" } },
  { name = "a later version with a prefix: kept", spec = { version = "pi v1.10.0\n" } },
  { name = "a version that does not parse: kept", spec = { version = "dev build" } },
  { name = "0.84.3: left out, no extension", spec = { version = "0.84.3" }, dropped = true },
  { name = "0.84.3 with mcp: the server alone", spec = { version = "0.84.3", mcp = MCP }, dropped = true },
  { name = "with mcp: both", spec = { mcp = MCP } },
}

for _, case in ipairs(status_cases) do
  T["launch()"]["status hooks"][case.name] = function()
    local plan = pi():launch(spec(vim.tbl_extend("force", { hooks = HOOKS }, case.spec)))
    local source = files(plan)[EXTENSION]
    local has_extension = not case.dropped or case.spec.mcp ~= nil
    eq(plan.argv, has_extension and { "pi", "-e", EXTENSION } or { "pi" })
    if not has_extension then
      eq(source, nil)
      return
    end
    assert(source, "no extension")
    eq(source:find("\nconst hooks = ", 1, true) ~= nil, not case.dropped)
    eq(source:find("node:child_process", 1, true) ~= nil, not case.dropped)
    if not case.dropped then
      eq(hooks_of(source), EXTENSION_HOOKS)
      eq(source:find("\n    pi.on(hook.event, (event, ctx) => {\n", 1, true) ~= nil, true)
      eq(source:find("spawn(command[0], [...command.slice(1), JSON.stringify(payload)], {", 1, true) ~= nil, true)
      eq(source:find("detached: true,", 1, true) ~= nil, true)
      eq(source:find("child.unref();", 1, true) ~= nil, true)
      -- The event's time, taken in the handler, in the child's environment only.
      eq(source:find("const at = process.hrtime.bigint();", 1, true) ~= nil, true)
      eq(source:find("env: { ...process.env, DUET_HOOK_TIME: String(at) },", 1, true) ~= nil, true)
      eq(source:find("process.env.DUET_HOOK_TIME", 1, true), nil)
    end
    eq(source:find("pi.registerMcpServer(name, server);", 1, true) ~= nil, case.spec.mcp ~= nil)
    eq(source:find("\nconst server = ", 1, true) ~= nil, case.spec.mcp ~= nil)
  end
end

T["launch()"]["status hooks"]["leaves out hooks other than status"] = function()
  local hooks = { { name = "plan_review", event = "input", command = { "x" } } }
  eq(pi():launch(spec({ hooks = hooks })).argv, { "pi" })
end

---Write the extension `source` and a runner to a temporary directory, and run it with Node: the
---runner calls the extension's default export with a fake `pi`, then each handler of `events`
---(`{ name, event, ctx? }`) with a ctx whose `getSessionId()` gives `pi-1` and `isIdle()` false (for
---`ctx` "idle", true; for "bare", a ctx with neither). Gives what the runner printed (the events
---subscribed to, whether every handler returned undefined, and whether its own environment got
---`DUET_HOOK_TIME`).
---@param source string
---@param events { [1]: string, [2]: table, [3]: "idle"|"bare"|nil }[]
---@return { events: string[], undefined: boolean, leaked: boolean }
local function run_extension(source, events)
  local dir = h.tmp_dir()
  local ext = dir .. "/duet.mjs"
  local runner = dir .. "/runner.mjs"
  vim.fn.writefile(vim.split(source, "\n"), ext)
  vim.fn.writefile({
    "const mod = await import(process.argv[2]);",
    "const handlers = {};",
    "mod.default({ on: (name, fn) => (handlers[name] ??= []).push(fn) });",
    "const ctx = { sessionManager: { getSessionId: () => 'pi-1' }, isIdle: () => false };",
    "let undef = true;",
    "for (const [name, event, mode, entries] of JSON.parse(process.argv[3])) {",
    "  const manager = { ...ctx.sessionManager, getEntries: () => entries };",
    "  const c = mode === 'bare' ? {} : { ...ctx, sessionManager: manager, isIdle: () => mode === 'idle' };",
    "  for (const fn of handlers[name]) undef = fn(event, c) === undefined && undef;",
    "}",
    "const leaked = 'DUET_HOOK_TIME' in process.env;",
    "console.log(JSON.stringify({ events: Object.keys(handlers), undefined: undef, leaked }));",
  }, runner)
  local args = vim.tbl_map(function(e)
    return { e[1], e[2], e[3] or vim.NIL, e[4] or vim.NIL }
  end, events)
  local result = vim.system({ "node", runner, ext, vim.json.encode(args) }, { text = true }):wait(h.timeout(10000))
  eq({ result.code, result.stderr }, { 0, "" })
  return vim.json.decode(result.stdout)
end

T["launch()"]["status hooks"]["the extension runs each hook command with duet's payload (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  local out = h.tmp_dir() .. "/payloads"
  -- `sh -c` with the output file as $0: the payload, the last argument, is $1.
  local command = { "sh", "-c", 'printf "%s\\n" "$1" >> "$0"', out }
  local hooks = vim.tbl_map(function(hook)
    return vim.tbl_extend("force", hook, { command = command })
  end, HOOKS)
  local source = require("duet.agents.pi").extension_source(spec({ hooks = hooks }))
  local ran = run_extension(source, {
    { "input", { type = "input", text = "a secret prompt", source = "interactive" } },
    { "ui_prompt_start", { type = "ui_prompt_start", reason = "ui_prompt", kind = "confirm", title = "Allow?" } },
    { "ui_prompt_end", { type = "ui_prompt_end", reason = "ui_prompt", kind = "confirm" } },
    { "agent_settled", { type = "agent_settled", aborted = true } },
    { "session_start", { type = "session_start", reason = "startup" }, "bare" },
  })
  eq(ran, {
    events = { "input", "agent_settled", "ui_prompt_start", "ui_prompt_end", "session_start" },
    undefined = true,
    leaked = false,
  })
  local lines
  h.wait(function()
    lines = vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}
    return #lines == 5
  end, 5000)
  local payloads = vim.tbl_map(vim.json.decode, lines)
  table.sort(payloads, function(a, b)
    return a.hook_event_name < b.hook_event_name
  end)
  eq(payloads, {
    { hook_event_name = "agent_settled", session_id = "pi-1", idle = false, aborted = true },
    { hook_event_name = "input", session_id = "pi-1", idle = false },
    { hook_event_name = "session_start", reason = "startup" },
    { hook_event_name = "ui_prompt_end", session_id = "pi-1", idle = false, reason = "ui_prompt", kind = "confirm" },
    { hook_event_name = "ui_prompt_start", session_id = "pi-1", idle = false, reason = "ui_prompt", kind = "confirm" },
  })
end

T["launch()"]["status hooks"]["each hook gets its event's time as DUET_HOOK_TIME (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  local out = h.tmp_dir() .. "/times"
  local command = { "sh", "-c", 'printf "%s %s\\n" "${DUET_HOOK_TIME-unset}" "$1" >> "$0"', out }
  local hooks = vim.tbl_map(function(hook)
    return vim.tbl_extend("force", hook, { command = command })
  end, HOOKS)
  local before = vim.uv.hrtime()
  local ran = run_extension(require("duet.agents.pi").extension_source(spec({ hooks = hooks })), {
    { "input", { type = "input" } },
    { "ui_prompt_start", { type = "ui_prompt_start", kind = "confirm" } },
    { "agent_settled", { type = "agent_settled" } },
  })
  local after = vim.uv.hrtime()
  -- The runner's own environment never got it, so a later spawn does not inherit one.
  eq(ran.leaked, false)
  local lines
  h.wait(function()
    lines = vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}
    return #lines == 3
  end, 5000)
  local events = {}
  for _, line in ipairs(lines) do
    local time, payload = line:match("^(%S+) (.*)$")
    -- A decimal integer on the editor's clock (libuv's uv_hrtime), taken while the runner ran.
    eq(time:match("^%d+$") ~= nil, true)
    local at = assert(tonumber(time))
    eq({ at >= before, at <= after }, { true, true })
    events[#events + 1] = { at = at, name = vim.json.decode(payload).hook_event_name }
  end
  -- The hooks may run in any order; their times are the events' order.
  table.sort(events, function(a, b)
    return a.at < b.at
  end)
  eq(
    vim.tbl_map(function(ev)
      return ev.name
    end, events),
    { "input", "ui_prompt_start", "agent_settled" }
  )
end

T["launch()"]["status hooks"]["a prompt taken is not idle until its run settles (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  local out = h.tmp_dir() .. "/payloads"
  local command = { "sh", "-c", 'printf "%s\\n" "$1" >> "$0"', out }
  local hooks = vim.tbl_map(function(hook)
    return vim.tbl_extend("force", hook, { command = command })
  end, HOOKS)
  -- pi idle throughout: another extension's input handler asks before the run starts.
  run_extension(require("duet.agents.pi").extension_source(spec({ hooks = hooks })), {
    { "input", { type = "input", text = "go" }, "idle" },
    { "ui_prompt_start", { type = "ui_prompt_start", kind = "confirm" }, "idle" },
    { "ui_prompt_end", { type = "ui_prompt_end", kind = "confirm" }, "idle" },
    { "agent_settled", { type = "agent_settled", aborted = false }, "idle" },
    { "ui_prompt_start", { type = "ui_prompt_start", kind = "select" }, "idle" },
    { "ui_prompt_end", { type = "ui_prompt_end", kind = "select" }, "idle" },
  })
  local lines
  h.wait(function()
    lines = vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}
    return #lines == 6
  end, 5000)
  local got = vim.tbl_map(function(line)
    local p = vim.json.decode(line)
    return ("%s %s %s"):format(p.hook_event_name, p.kind or "-", tostring(p.idle))
  end, lines)
  table.sort(got)
  eq(got, {
    "agent_settled - true",
    "input - false",
    "ui_prompt_end confirm false",
    "ui_prompt_end select true",
    "ui_prompt_start confirm false",
    "ui_prompt_start select true",
  })
end

T["launch()"]["status hooks"]["a hook command that cannot start does not reach pi (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  local hooks = { { name = "status", event = "input", command = { h.tmp_dir() .. "/no-such-command" } } }
  local ran = run_extension(
    require("duet.agents.pi").extension_source(spec({ hooks = hooks })),
    { { "input", { type = "input" } } }
  )
  eq(ran, { events = { "input" }, undefined = true, leaked = false })
end

T["launch()"]["status hooks"]["session_start says whether the session has a message to fork (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  local out = h.tmp_dir() .. "/payloads"
  local command = { "sh", "-c", 'printf "%s\\n" "$1" >> "$0"', out }
  local hooks = { { name = "status", event = "session_start", command = command } }
  local function message(role)
    return { type = "message", message = { role = role } }
  end
  run_extension(require("duet.agents.pi").extension_source(spec({ hooks = hooks })), {
    { "session_start", { type = "session_start", reason = "startup" }, "idle", {} },
    { "session_start", { type = "session_start", reason = "new" }, "idle", { { type = "model_change" } } },
    { "session_start", { type = "session_start", reason = "resume" }, "idle", { message("user") } },
    { "session_start", { type = "session_start", reason = "fork" }, "idle", { message("assistant") } },
    { "session_start", { type = "session_start", reason = "reload" }, "idle", { message("toolResult") } },
    -- No getEntries() to call: no field.
    { "session_start", { type = "session_start", reason = "other" }, "idle" },
  })
  local lines
  h.wait(function()
    lines = vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}
    return #lines == 6
  end, 5000)
  local got = {}
  for _, line in ipairs(lines) do
    local p = vim.json.decode(line)
    got[p.reason] = p.empty == nil and "none" or p.empty
  end
  eq(got, { startup = true, new = true, resume = false, fork = false, reload = true, other = "none" })
end

T["capabilities"] = function()
  local agent = pi()
  eq(agent.capabilities.status, { "busy", "done", "needs_you", "idle" })
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
  eq(agent.version_args, { "--version" })
  eq(agent.hook_events, {
    status = {
      { event = "input" },
      { event = "agent_settled" },
      { event = "ui_prompt_start" },
      { event = "ui_prompt_end" },
      { event = "session_start" },
    },
  })
end

-- Every capture: read_screen gives the input box's rows and whether a turn runs, or why the box
-- is not live.
T["read_screen()"] = MiniTest.new_set()

for _, capture in ipairs(captures.all("pi")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready pi capture needs a busy line")
    end
    local want = capture.ready and { ready = true, input = capture.input, busy = capture.busy }
      or { ready = false, reason = capture.reason }
    eq(pi():read_screen(capture.lines), want)
  end
end

local R = "\226\148\128" -- `─`
local RULE = R:rep(40)

---A screen of `rows`, each `"-"` a plain rule of 40 `─`.
---@param rows string[]
---@return string[]
local function screen_of(rows)
  return vim.tbl_map(function(row)
    return row == "-" and RULE or row
  end, rows)
end

-- Rows the captures do not show: what read_screen() makes of them.
T["read_screen()"]["rows"] = MiniTest.new_set({
  parametrize = {
    {
      "a narrow scroll rule on top",
      { R:rep(3) .. " \226\134\145 3 more " .. R:rep(2), "a", R:rep(15) },
      { ready = true, input = "a", busy = false },
    },
    {
      "the indicator's spinner alone",
      { R:rep(2) .. " \226\160\139 " .. R:rep(35), "", "-" },
      { ready = true, input = "", busy = true },
    },
    { "a short rule is no rule", { R:rep(9), "a", R:rep(9) }, { ready = false, reason = "no input box on screen" } },
    { "no row between the rules", { "x", "-", "-" }, { ready = false, reason = "no input box on screen" } },
    { "one rule only", { "x", "", "-" }, { ready = false, reason = "no input box on screen" } },
    { "an indented rule is no rule", { "-", "a", " " .. RULE }, { ready = false, reason = "no input box on screen" } },
    { "trailing spaces", { RULE .. "   ", "a  ", RULE .. " " }, { ready = true, input = "a", busy = false } },
    {
      "an Esc to cancel hint",
      { "-", " Pick one", " Esc to cancel", "-" },
      { ready = false, reason = "a dialog is open: Pick one" },
    },
    {
      "words with esc and cancel in them",
      { "-", "rescue the cancelled job", "-" },
      { ready = true, input = "rescue the cancelled job", busy = false },
    },
    { "blank rows only", { "-", "", "", "-" }, { ready = true, input = "\n", busy = false } },
    { "a blank first line, then text", { "-", "", "a", "-" }, { ready = true, input = "\na", busy = false } },
    {
      "a key hint above the last line is input",
      { "-", "-- press Esc to cancel", "a", "-" },
      { ready = true, input = "-- press Esc to cancel\na", busy = false },
    },
    {
      -- A known limit: an input whose last line reads as a key hint reads as a dialog.
      "a key hint as the last line reads as a dialog",
      { "-", "a", "-- press Esc to cancel", "-" },
      { ready = false, reason = "a dialog is open: a" },
    },
    {
      "a shorter rule and a titled rule in the input are input",
      { "-", "a", R:rep(10), R:rep(2) .. " Summary " .. R:rep(2), "b", "-" },
      {
        ready = true,
        input = "a\n" .. R:rep(10) .. "\n" .. R:rep(2) .. " Summary " .. R:rep(2) .. "\nb",
        busy = false,
      },
    },
    { "an empty screen", {}, { ready = false, reason = "no input box on screen: starting up" } },
    {
      "a loader row right above the rule",
      { " \226\160\135 Working...", "-", "", "-" },
      { ready = true, input = "", busy = true },
    },
    {
      "a loader row, a blank row, the rule",
      { " \226\160\139 Retrying (1/3) in 1s...", "", "-", "", "-" },
      { ready = true, input = "", busy = true },
    },
    {
      "a loader row two blank rows above the rule",
      { " \226\160\135 Working...", "", "", "-", "", "-" },
      { ready = true, input = "", busy = false },
    },
    {
      "a spinner frame without text above the rule",
      { " \226\160\135 ", "-", "", "-" },
      { ready = true, input = "", busy = false },
    },
  },
})

T["read_screen()"]["rows"]["works"] = function(_, rows, want)
  eq(pi():read_screen(screen_of(rows)), want)
end

-- More input rows than pi's editor shows on a 30-line screen (max(5, floor(30 * 0.3)) = 9) still
-- read as the input: the row count tells no dialog.
T["read_screen()"]["13 input rows on a 30-line screen"] = function()
  local rows, lines = {}, {}
  for i = 1, 13 do
    rows[i] = "line " .. i
  end
  for _ = 1, 15 do
    lines[#lines + 1] = ""
  end
  lines[#lines + 1] = RULE
  vim.list_extend(lines, rows)
  lines[#lines + 1] = RULE
  eq(#lines, 30)
  eq(pi():read_screen(lines), { ready = true, input = table.concat(rows, "\n"), busy = false })
end

-- With 'ambiwidth' "double", `─` and an extension's `●` spinner are two cells each, where pi
-- drew one: the top rule still matches the bottom one (by its characters), so the box and its
-- busy are read.
T["read_screen()"]["a custom spinner with 'ambiwidth' double"] = function()
  local width = 40
  local status = "\226\148\128\226\148\128 \226\151\143 Working "
  local top = status .. R:rep(width - 13)
  local bottom = R:rep(width)
  local saved = vim.o.ambiwidth
  vim.o.ambiwidth = "double"
  local ok, got = pcall(function()
    return pi():read_screen({ "", top, "hello", bottom, "~/project (main)" })
  end)
  vim.o.ambiwidth = saved
  assert(ok, got)
  eq(got, { ready = true, input = "hello", busy = true })
end

-- The working indicator's text, for the log.
T["read_screen()"]["the status in the top rule"] = function()
  local screen = require("duet.agents.pi.screen")
  local working = captures.get("pi", "real-1.10.0-working-scrolled")
  eq(screen.parse(working.lines).status, "\226\160\166 Working") -- `⠦ Working`
  eq(screen.parse(captures.get("pi", "real-1.10.0-after-esc").lines).status, nil)
  eq(screen.parse(captures.get("pi", "real-0.84.4-working").lines).status, "\226\160\167 Working...") -- `⠧ Working...`
end

T["read_status()"] = MiniTest.new_set()

local read_status_cases = {
  { name = "input: busy", payload = { hook_event_name = "input", idle = true }, want = "busy" },
  { name = "agent_settled: done", payload = { hook_event_name = "agent_settled", aborted = false }, want = "done" },
  { name = "agent_settled without aborted: done", payload = { hook_event_name = "agent_settled" }, want = "done" },
  {
    name = "aborted agent_settled: idle",
    payload = { hook_event_name = "agent_settled", aborted = true },
    want = "idle",
  },
  {
    name = "ui_prompt_start: needs you",
    payload = { hook_event_name = "ui_prompt_start", kind = "confirm" },
    want = "needs_you",
  },
  {
    name = "ui_prompt_end in a run: busy",
    payload = { hook_event_name = "ui_prompt_end", idle = false },
    want = "busy",
  },
  {
    name = "ui_prompt_end when idle: idle",
    payload = { hook_event_name = "ui_prompt_end", idle = true },
    want = "idle",
  },
  {
    name = "ui_prompt_end without idle: nothing",
    payload = { hook_event_name = "ui_prompt_end" },
    err = "status: ui_prompt_end without idle: no status",
  },
  { name = "session_start: idle", payload = { hook_event_name = "session_start", reason = "new" }, want = "idle" },
  {
    name = "another event",
    payload = { hook_event_name = "turn_end" },
    err = 'status: no status for the pi event "turn_end"',
  },
  { name = "no event", payload = {}, err = "status: no status for the pi event nil" },
  {
    name = "a JSON null event",
    payload = { hook_event_name = vim.NIL },
    err = "status: no status for the pi event nil",
  },
  { name = "not an object", payload = "input", err = "status: the payload is not an object" },
}

for _, case in ipairs(read_status_cases) do
  T["read_status()"][case.name] = function()
    local event, err = pi():read_status(case.payload)
    eq({ event, err }, { case.want, case.err })
  end
end

T["read_status()"]["goes through duet.agents.read_status"] = function()
  eq({ require("duet.agents").read_status(pi(), { hook_event_name = "input" }) }, { "busy" })
end

T["read_conversation()"] = MiniTest.new_set({
  parametrize = {
    { "the session id", { hook_event_name = "input", session_id = "0193-abc" }, { "0193-abc", false } },
    {
      "a session with no message yet",
      { hook_event_name = "session_start", session_id = "p1", empty = true },
      { "p1", true },
    },
    { "one with a message", { hook_event_name = "session_start", session_id = "p1", empty = false }, { "p1", false } },
    { "an empty id", { session_id = "" }, {} },
    { "not a string", { session_id = 7 }, {} },
    { "none", {}, {} },
    { "not an object", "x", {} },
  },
})

T["read_conversation()"]["works"] = function(_, payload, want)
  eq({ require("duet.agents").read_conversation(pi(), payload) }, want)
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

T["parse_version() past a notice line"] = MiniTest.new_set({
  parametrize = {
    { "an older number, with the prefix", "Update available: node 0.5.1\npi v1.10.0\n" },
    { "a newer number, with the prefix", "Now using node v22.1.0\npi 1.10.0\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n1.10.0\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\nv1.10.0\n" },
  },
})

T["parse_version() past a notice line"]["works"] = function(_, output)
  eq(require("duet.agents.pi").parse_version(output), "1.10.0")
end

T["launch()"]["a notice before the version leaves the plan as it is"] = MiniTest.new_set({
  parametrize = {
    { "an older number", "Update available: node 0.5.1\n", "pi 0.84.4\n" },
    { "a newer number", "Now using node v22.1.0\n", "pi v0.84.3\n" },
    { "an older number, no prefix", "Update available: node 0.5.1\n", "0.84.4\n" },
    { "a newer number, no prefix", "Now using node v22.1.0\n", "0.84.3\n" },
  },
})

T["launch()"]["a notice before the version leaves the plan as it is"]["works"] = function(_, notice, version)
  eq(
    pi():launch(spec({ hooks = HOOKS, version = notice .. version })),
    pi():launch(spec({ hooks = HOOKS, version = version }))
  )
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
  {
    name = "warns about a version without the status events",
    lines = { "echo 0.84.3" },
    reports = {
      "ok: pi version: 0.84.3",
      "warn: pi 0.84.3 has no MCP support: duet's tools are off in its sessions (it needs 0.99.0)",
      "warn: pi 0.84.3 reports no agent status: duet leaves its status hooks out (it needs 0.84.4)",
    },
    advice = { [2] = { "Update pi (`pi update`)" }, [3] = { "Update pi (`pi update`)" } },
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
