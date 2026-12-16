-- The opencode adapter's agent status (split from test_agents_opencode.lua): its plugin, v1's in
-- the config's `plugin`, v2's in its `plugins`, the plugin's source run under node, and the
-- payloads it sends, read by read_status and read_conversation.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local RUN = "/run/duet/s1"

local function opencode()
  return assert(require("duet.agents").get("opencode"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

---The plan's OPENCODE_CONFIG_CONTENT, decoded (nil without one).
local function content(plan)
  local value = (plan.env or {}).OPENCODE_CONFIG_CONTENT
  return value and vim.json.decode(value) or nil
end

T["launch()"] = MiniTest.new_set()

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

local PLUGIN_DIR_V2 = RUN .. "/plugins/duet-nvim-status"
local PLUGIN_FILE_V2 = PLUGIN_DIR_V2 .. "/index.js"

local plugin_cases = {
  { name = "v1 1.19.6: the plugin", version = "1.19.6", plugin = 1 },
  { name = "v1 1.1.1, the first with permission.asked: the plugin", version = "1.1.1", plugin = 1 },
  { name = "v1 1.0.100, too old: none", version = "1.0.100", plugin = false },
  { name = "v2 2.5.1: v2's plugin", version = "opencode v2.5.1", plugin = 2 },
  { name = "v2 2.0.0, the first: v2's plugin", version = "opencode v2.0.0", plugin = 2 },
  { name = "no version: none", version = nil, plugin = false },
  { name = "a version duet cannot read: none", version = "garbage", plugin = false },
  { name = "a version of neither product: none", version = "3.0.0", plugin = false },
}

for _, case in ipairs(plugin_cases) do
  T["launch()"]["the status plugin"][case.name] = function()
    local plan = opencode():launch(spec({ hooks = status_hooks(), version = case.version }))
    if case.plugin == 1 then
      -- v1's `plugin`, no `plugins`.
      eq(content(plan), { plugin = { PLUGIN_URL } })
      local source = assert(file_at(plan, PLUGIN_FILE), "no plugin file")
      eq(source:find("const command = " .. vim.json.encode(HOOK_CMD) .. ";", 1, true) ~= nil, true)
      eq(#plan.files, 1)
    elseif case.plugin == 2 then
      -- v2's `plugins`: the plugin's dir, no `plugin`.
      eq(content(plan), { plugins = { PLUGIN_DIR_V2 } })
      local source = assert(file_at(plan, PLUGIN_FILE_V2), "no plugin file")
      eq(source:find("const command = " .. vim.json.encode(HOOK_CMD) .. ";", 1, true) ~= nil, true)
      eq(#plan.files, 1)
    else
      eq(content(plan), nil)
      eq(plan.files, {})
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
  -- v2 gets its plugin in `plugins`: duet passes `plugin` as it is.
  local plan = opencode():launch(spec({ hooks = status_hooks(), version = "opencode v2.5.1" }))
  local config = content(plan)
  eq(config.plugin, vim.json.decode(user).plugin)
  eq(config.plugins, { PLUGIN_DIR_V2 })
end

local user_plugins_cases = {
  {
    name = "keeps theirs first, strings and objects",
    user = '{"plugins":["mine",{"package":"/my/p","options":{"a":1}}]}',
    want = { "mine", { package = "/my/p", options = { a = 1 } }, PLUGIN_DIR_V2 },
  },
  { name = "takes null as none", user = '{"plugins":null}', want = { PLUGIN_DIR_V2 } },
  { name = "an empty list", user = '{"plugins":[]}', want = { PLUGIN_DIR_V2 } },
  {
    name = "adds duet's once",
    user = vim.json.encode({ plugins = { PLUGIN_DIR_V2, "x" } }),
    want = { PLUGIN_DIR_V2, "x" },
  },
}

for _, case in ipairs(user_plugins_cases) do
  T["launch()"]["the status plugin"]["the user's plugins (v2): " .. case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    local plan = opencode():launch(spec({ hooks = status_hooks(), version = "opencode v2.5.1" }))
    eq(content(plan).plugins, case.want)
    eq(content(plan).plugin, nil)
  end
end

-- v1 gets its plugin in `plugin`: duet leaves `plugins` (v2's) as it is, even one it cannot merge.
T["launch()"]["the status plugin"]["v1 leaves the user's plugins as it is"] = function()
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = '{"plugins":"x"}' } } } })
  local plan = opencode():launch(spec({ hooks = status_hooks(), version = "1.19.6" }))
  eq(content(plan), { plugins = "x", plugin = { PLUGIN_URL } })
end

T["launch()"]["the status plugin"]["refuses a user plugins (v2) that is not a list"] = MiniTest.new_set({
  parametrize = {
    { "a string", '{"plugins":"x"}' },
    { "an object", '{"plugins":{"a":1}}' },
    { "an empty object", '{"plugins":{}}' },
  },
})

T["launch()"]["the status plugin"]["refuses a user plugins (v2) that is not a list"]["works"] = function(_, user)
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local ok, err = pcall(opencode().launch, opencode(), spec({ hooks = status_hooks(), version = "opencode v2.5.1" }))
  eq({ ok, err }, { false, "opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `plugins` is not a list" })
end

T["launch()"]["the status plugin"]["v2: a directory path, not a URL"] = function()
  local run = "/run/my duet/s1"
  local plan = opencode():launch(spec({ run_dir = run, hooks = status_hooks(), version = "opencode v2.5.1" }))
  eq(content(plan).plugins, { "/run/my duet/s1/plugins/duet-nvim-status" })
  eq(plan.files[1].path, run .. "/plugins/duet-nvim-status/index.js")
end

T["launch()"]["the status plugin"]["v2: refuses a hook command that is not UTF-8"] = function()
  local hooks = status_hooks()
  hooks[1].command = { "/caf\233/nvim" }
  local ok, err = pcall(opencode().launch, opencode(), spec({ hooks = hooks, version = "opencode v2.5.1" }))
  eq(ok, false)
  eq(
    err,
    "opencode: cannot write plugins/duet-nvim-status/index.js: '/caf\239\191\189/nvim' is not valid UTF-8, which it must be"
  )
end

T["launch()"]["argv"] = MiniTest.new_set()

-- v2 runs with --standalone, right after cmd, unless the user's cmd or args pick its server.
local argv_cases = {
  {
    name = "v2: --standalone after cmd",
    version = "opencode v2.5.1",
    args = { "-m", "x" },
    want = { "opencode", "--standalone", "-m", "x" },
  },
  {
    name = "v2 without hooks: --standalone too",
    version = "opencode v2.5.1",
    hooks = false,
    want = { "opencode", "--standalone" },
  },
  { name = "v1: none", version = "1.19.6", want = { "opencode" } },
  { name = "no version: none", version = nil, want = { "opencode" } },
  { name = "a version duet cannot read: none", version = "garbage", want = { "opencode" } },
  {
    name = "v2, the user's --standalone: kept once",
    version = "opencode v2.5.1",
    args = { "--standalone" },
    want = { "opencode", "--standalone" },
  },
  {
    name = "v2, the user's --server: none added",
    version = "opencode v2.5.1",
    args = { "--server", "http://x" },
    want = { "opencode", "--server", "http://x" },
  },
  {
    name = "v2, the user's --server=: none added",
    version = "opencode v2.5.1",
    args = { "--server=http://x" },
    want = { "opencode", "--server=http://x" },
  },
  {
    name = "v2, --standalone in the user's cmd: none added",
    version = "opencode v2.5.1",
    cmd = { "oc", "--standalone" },
    want = { "oc", "--standalone" },
  },
}

for _, case in ipairs(argv_cases) do
  T["launch()"]["argv"][case.name] = function()
    require("duet.config").setup({ agents = { opencode = { cmd = case.cmd, args = case.args } } })
    local hooks = case.hooks ~= false and status_hooks() or nil
    eq(opencode():launch(spec({ hooks = hooks, version = case.version })).argv, case.want)
  end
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

-- Each product's plugin: the hook's events that product sends (in the hook's order), its one
-- export, and no import but node's.
local source_cases = {
  {
    suffix = "",
    major = nil,
    events = {
      "session.status",
      "question.asked",
      "question.replied",
      "question.rejected",
      "permission.asked",
      "permission.replied",
      "duet.started",
    },
    exports = { "export const DuetStatus = async () => {" },
  },
  {
    suffix = " (v2)",
    major = 2,
    events = {
      "session.execution.started",
      "session.execution.succeeded",
      "session.execution.interrupted",
      "session.execution.failed",
      "form.created",
      "form.replied",
      "form.cancelled",
      "permission.asked",
      "permission.replied",
      "duet.started",
    },
    exports = { "export default {" },
  },
}

for _, case in ipairs(source_cases) do
  T["plugin_source()"]["runs the hook's command for the hook's events, with one export and no npm import" .. case.suffix] = function()
    local source = require("duet.agents.opencode").plugin_source(spec({ hooks = status_hooks() }), case.major)
    eq(source:find("const command = " .. vim.json.encode(HOOK_CMD) .. ";", 1, true) ~= nil, true)
    eq(source:find("const events = new Set(" .. vim.json.encode(case.events) .. ");", 1, true) ~= nil, true)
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
    eq(exports, case.exports)
    if case.major == 2 then
      eq(source:find('\n  id: "duet-nvim-status",\n', 1, true) ~= nil, true)
    end
  end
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

---A session as the fake `ctx.session.get` knows it (see run_under_node).
---@class FakeSession
---@field parent? string its parentID
---@field delay_ms? integer an answer that late
---@field hang? boolean no answer ever
---@field fail_times? integer that many rejections before it answers

---Run the plugin under node with a hook command (a sh stub) that appends `start <payload>` to a
---log as it starts and `end` as it ends, after a short sleep; a payload with `slow` in it sleeps 5 s
---instead and writes no end. `steps` drives it: each step's `send` events go to the plugin, then
---the driver waits for `starts` start lines or `ends` end lines in the log; at the end it lets
---300 ms pass, so a hook started after the last is seen. v1's plugin (`opts.major` nil or 1): the
---events go to its handler (each awaited, as opencode does not); a step with `instance` first
---calls the export again, as opencode does for a new instance in the same process, and its events
---(and the later steps') go to that instance's handler. v2's (`opts.major` 2): the driver is
---opencode's `ctx.event.subscribe({ types, signal })`, and each event goes to every live
---subscription whose `types` hold its type; a step with `instance` first calls `setup` again (a
---second subscription), one with `cleanup` first calls the cleanup the oldest live setup returned
---(ending its subscription). v2's `ctx.session.get({ sessionID })` answers from `opts.sessions`
---(by id: `parent`, its parentID; `delay_ms`, an answer that late; `hang`, none ever; `fail_times`,
---that many rejections before it answers) and rejects
---for a session not in it, as opencode does for an unknown one; with `opts.no_session_api`, `ctx`
---has no `session`.
---@param steps { instance?: boolean, cleanup?: boolean, send?: table[], starts?: integer, ends?: integer }[]
---@param opts? { timeout_s?: integer, slow?: string, major?: 1|2, sessions?: table<string, FakeSession>, no_session_api?: boolean }
---@return string[] log "start <type> <sessionID> [<status or reason>]" or "end", in the order written
---@return string[]|nil types v2's: the types of each subscription, joined with spaces
---@return string[]|nil lookups v2's: the session of each `ctx.session.get`, in order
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
    vim.split(require("duet.agents.opencode").plugin_source(spec({ hooks = hooks }), opts.major), "\n"),
    dir .. "/duet.mjs"
  )
  local drive
  if opts.major == 2 then
    drive = {
      'import plugin from "./duet.mjs";',
      "const subs = [];",
      "const subscribe = ({ types, signal }) => {",
      "  const sub = { types, items: [], wake: null, done: false };",
      "  subs.push(sub);",
      "  const wake = () => {",
      "    const w = sub.wake;",
      "    sub.wake = null;",
      "    if (w) w();",
      "  };",
      "  sub.push = (event) => {",
      "    sub.items.push(event);",
      "    wake();",
      "  };",
      '  if (signal) signal.addEventListener("abort", () => {',
      "    sub.done = true;",
      "    wake();",
      "  });",
      "  return {",
      "    [Symbol.asyncIterator]: () => ({",
      "      next: async () => {",
      "        while (sub.items.length === 0 && !sub.done) await new Promise((r) => (sub.wake = r));",
      "        if (sub.done) return { done: true, value: undefined };",
      "        return { done: false, value: sub.items.shift() };",
      "      },",
      "    }),",
      "  };",
      "};",
      "const sessions = " .. vim.json.encode(opts.sessions or vim.empty_dict()) .. ";",
      "const lookups = [];",
      "const get = async ({ sessionID }) => {",
      "  lookups.push(sessionID);",
      "  const session = Object.hasOwn(sessions, sessionID) ? sessions[sessionID] : undefined;",
      '  if (!session) throw new Error("Session.NotFoundError");',
      "  if (session.fail_times > 0) {",
      "    session.fail_times -= 1;",
      '    throw new Error("database is locked");',
      "  }",
      "  if (session.hang) return new Promise(() => {});",
      "  if (session.delay_ms) await new Promise((r) => setTimeout(r, session.delay_ms));",
      "  return session.parent ? { id: sessionID, parentID: session.parent } : { id: sessionID };",
      "};",
      "const ctx = "
        .. (opts.no_session_api and "{ event: { subscribe } }" or "{ event: { subscribe }, session: { get } }")
        .. ";",
      "const cleanups = [await plugin.setup(ctx)];",
      "for (const step of " .. vim.json.encode(steps) .. ") {",
      "  if (step.instance) cleanups.push(await plugin.setup(ctx));",
      "  if (step.cleanup) cleanups.shift()();",
      "  for (const event of step.send || []) {",
      "    for (const sub of subs) if (!sub.done && sub.types.includes(event.type)) sub.push(event);",
      "    await new Promise((r) => setTimeout(r, 0));",
      "  }",
      '  if (step.starts) await until("start", step.starts);',
      '  if (step.ends) await until("end", step.ends);',
      "}",
      "await new Promise((r) => setTimeout(r, 300));",
      'process.stdout.write(JSON.stringify({ types: subs.map((sub) => sub.types.join(" ")), lookups }));',
    }
  else
    drive = {
      'import { DuetStatus } from "./duet.mjs";',
      "let hooks = await DuetStatus({});",
      "for (const step of " .. vim.json.encode(steps) .. ") {",
      "  if (step.instance) hooks = await DuetStatus({});",
      "  for (const event of step.send || []) await hooks.event({ event });",
      '  if (step.starts) await until("start", step.starts);',
      '  if (step.ends) await until("end", step.ends);',
      "}",
      "await new Promise((r) => setTimeout(r, 300));",
    }
  end
  local driver = dir .. "/drive.mjs"
  vim.fn.writefile(
    vim.list_extend({
      'import { readFileSync } from "node:fs";',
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
    }, drive),
    driver
  )
  local result = vim.system({ "node", driver }, { text = true }):wait(h.timeout(15000))
  eq({ result.code, result.stderr }, { 0, "" })
  local lines = {}
  for _, line in ipairs(vim.fn.readfile(log)) do
    local payload = line:match("^start (.*)$")
    if payload then
      local event = vim.json.decode(payload)
      local props = event.properties or event.data
      local detail = props.status and props.status.type or props.reason
      local kind = detail and (" " .. detail) or ""
      local session = props.sessionID or (props.form and props.form.sessionID)
      lines[#lines + 1] = ("start %s %s%s"):format(event.type, tostring(session), kind)
    else
      lines[#lines + 1] = line
    end
  end
  if opts.major ~= 2 then
    return lines
  end
  local out = vim.json.decode(result.stdout)
  return lines, out.types, out.lookups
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

---An event of opencode 2.5.1's shape: `{ id, type, data }`.
---@param id string
---@param type string
---@param data table
---@return table
local function v2_event(id, type, data)
  return { id = id, type = type, data = data }
end

---A session.execution.* event of opencode 2.5.1.
---@param id string the event's id
---@param session string
---@param what string started, succeeded, interrupted or failed
---@param reason? string an interrupt's
---@return table
local function execution(id, session, what, reason)
  return v2_event(id, "session.execution." .. what, { sessionID = session, reason = reason })
end

-- What opencode 2.5.1 would send the plugin (its event shapes), and what reaches the hook: one
-- hook at a time, in the events' order; a subagent's executions dropped, its permission sent; the
-- types it subscribes to: the hook's events and session.created. A session it saw created is not
-- looked up.
T["plugin_source()"]["under node (v2): one hook at a time, in order, no subagent's executions"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, types, lookups = run_under_node({
    {
      send = {
        v2_event("evt_1", "session.created", { sessionID = S }),
        execution("evt_2", S, "started"),
        v2_event("evt_3", "session.created", { sessionID = C, parentID = S }),
        execution("evt_4", C, "started"),
        v2_event("evt_5", "permission.asked", { id = "per_1", sessionID = C, action = "shell" }),
        execution("evt_6", C, "succeeded"),
        v2_event("evt_7", "session.step.started", { sessionID = S }),
        v2_event("evt_8", "form.created", { form = { id = "frm_1", sessionID = S, title = "Questions" } }),
        v2_event("evt_9", "form.replied", { id = "frm_1", sessionID = S, answer = { q0 = "Red" } }),
        execution("evt_10", S, "succeeded"),
      },
      ends = 6,
    },
  }, { major = 2 })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_main",
    "end",
    "start permission.asked ses_child",
    "end",
    "start form.created ses_main",
    "end",
    "start form.replied ses_main",
    "end",
    "start session.execution.succeeded ses_main",
    "end",
  })
  eq(types, {
    table.concat({
      "session.created",
      "session.execution.started",
      "session.execution.succeeded",
      "session.execution.interrupted",
      "session.execution.failed",
      "form.created",
      "form.replied",
      "form.cancelled",
      "permission.asked",
      "permission.replied",
    }, " "),
  })
  eq(lookups, {})
end

-- A subagent session made in an earlier opencode process (one the subagent tool continues) has no
-- session.created in this one: the plugin asks opencode for its parent, once, and drops its
-- executions; the main session, looked up too, has none. The main session's slow lookup holds
-- back the events after it, so they reach the hook in order.
T["plugin_source()"]["under node (v2): a subagent from an earlier process, by its parent"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, _, lookups = run_under_node({
    {
      send = {
        execution("evt_1", S, "started"),
        v2_event("evt_2", "permission.asked", { id = "per_1", sessionID = S, action = "shell" }),
        execution("evt_3", C, "started"),
        v2_event("evt_4", "permission.asked", { id = "per_2", sessionID = C, action = "shell" }),
        execution("evt_5", C, "succeeded"),
        execution("evt_6", C, "started"),
        execution("evt_7", C, "interrupted", "user"),
        execution("evt_8", S, "succeeded"),
      },
      ends = 5,
    },
  }, { major = 2, sessions = { [S] = { delay_ms = 300 }, [C] = { parent = S } } })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_main",
    "end",
    "start permission.asked ses_main",
    "end",
    "start permission.asked ses_child",
    "end",
    "start session.execution.succeeded ses_main",
    "end",
  })
  eq(lookups, { S, C })
end

-- Fail open: a session whose parent the plugin cannot learn (opencode rejects the lookup, takes
-- longer than PARENT_LOOKUP_MS, or has no ctx.session) is taken for the main one, as before; its
-- next event asks again once the lookup has ended (a hung one never ends, so is not asked again).
local fail_open_cases = {
  { name = "a rejected lookup", opts = {}, lookups = { C, C } },
  { name = "a lookup with no answer", opts = { sessions = { [C] = { hang = true } } }, lookups = { C } },
  { name = "no ctx.session", opts = { no_session_api = true }, lookups = {} },
}

for _, case in ipairs(fail_open_cases) do
  T["plugin_source()"]["under node (v2): fails open: " .. case.name] = function()
    if vim.fn.executable("node") == 0 then
      MiniTest.skip("no node on PATH")
    end
    local log, _, lookups = run_under_node({
      { send = { execution("evt_1", C, "started"), execution("evt_2", C, "succeeded") }, ends = 3 },
    }, vim.tbl_extend("force", { major = 2 }, case.opts))
    eq(log, {
      "start duet.started nil",
      "end",
      "start session.execution.started ses_child",
      "end",
      "start session.execution.succeeded ses_child",
      "end",
    })
    eq(lookups, case.lookups)
  end
end

-- A failed lookup is not remembered: the subagent's first event is sent (fail open), the next one
-- asks again, learns its parent, and from then on its executions are dropped without a lookup.
T["plugin_source()"]["under node (v2): a failed lookup, asked again"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, _, lookups = run_under_node({
    {
      send = {
        execution("evt_1", C, "started"),
        execution("evt_2", C, "succeeded"),
        execution("evt_3", C, "started"),
        v2_event("evt_4", "permission.asked", { id = "per_1", sessionID = C, action = "shell" }),
      },
      ends = 3,
    },
  }, { major = 2, sessions = { [C] = { parent = S, fail_times = 1 } } })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_child",
    "end",
    "start permission.asked ses_child",
    "end",
  })
  eq(lookups, { C, C })
end

-- An answer later than PARENT_LOOKUP_MS: the event that asked is sent (fail open), but the answer
-- still counts, so the subagent's next executions are dropped without another lookup.
T["plugin_source()"]["under node (v2): a late answer counts from the next event"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, _, lookups = run_under_node({
    { send = { execution("evt_1", C, "started") }, ends = 2 },
    {
      send = {
        execution("evt_2", C, "succeeded"),
        v2_event("evt_3", "permission.asked", { id = "per_1", sessionID = C, action = "shell" }),
      },
      ends = 3,
    },
  }, { major = 2, sessions = { [C] = { parent = S, delay_ms = 1200 } } })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_child",
    "end",
    "start permission.asked ses_child",
    "end",
  })
  eq(lookups, { C })
end

-- A superseded interrupt is dropped before any lookup: it holds back no event.
T["plugin_source()"]["under node (v2): no lookup for a superseded interrupt"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, _, lookups = run_under_node({
    { send = { execution("evt_1", C, "interrupted", "superseded") }, ends = 1 },
  }, { major = 2 })
  eq(log, { "start duet.started nil", "end" })
  eq(lookups, {})
end

-- A busy (started) or an end queued behind one alike still waiting to start is dropped. A
-- superseded interrupt is never sent: queued, it would take the place of the next execution's end.
T["plugin_source()"]["under node (v2): a repeated start, sent unless one alike waits"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log = run_under_node({
    -- duet.started runs, the first start waits: the second is dropped.
    { send = { execution("evt_1", S, "started"), execution("evt_2", S, "started") }, starts = 2 },
    -- The started runs: a superseded interrupt, the next start and its end all arrive meanwhile;
    -- the end is sent.
    {
      send = {
        execution("evt_3", S, "interrupted", "superseded"),
        execution("evt_4", S, "started"),
        execution("evt_5", S, "succeeded"),
      },
      ends = 4,
    },
  }, { major = 2 })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_main",
    "end",
    "start session.execution.started ses_main",
    "end",
    "start session.execution.succeeded ses_main",
    "end",
  })
end

-- opencode may call setup again in the same process (a new instance): no second duet.started, one
-- queue, and an event both subscriptions see is sent once; once the first one's cleanup has run,
-- the second goes on alone.
T["plugin_source()"]["under node (v2): a second setup sends no duet.started, and an event once"] = function()
  if vim.fn.executable("node") == 0 then
    MiniTest.skip("no node on PATH")
  end
  local log, types = run_under_node({
    { send = { execution("evt_1", S, "started") }, starts = 2 },
    { instance = true, send = { v2_event("evt_2", "permission.asked", { id = "per_1", sessionID = S }) }, ends = 3 },
    { cleanup = true, send = { execution("evt_3", S, "started") }, ends = 4 },
  }, { major = 2 })
  eq(log, {
    "start duet.started nil",
    "end",
    "start session.execution.started ses_main",
    "end",
    "start permission.asked ses_main",
    "end",
    "start session.execution.started ses_main",
    "end",
  })
  eq(#assert(types, "no types"), 2)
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

-- The events opencode 2.5.1 gave a plugin (abbreviated: long fields left out, its scratch
-- directory made /work), and the plugin's own duet.started.
local SES2 = "ses_d8232926affemSVfLbNaiZdBjZ"
local V2_EVENTS = {
  started = {
    id = "evt_27dcd6dc30010P2SsXAEDb2Joe",
    created = 1797406944707,
    type = "session.execution.started",
    durable = { aggregateID = SES2, seq = 2, version = 1 },
    data = { sessionID = SES2 },
  },
  succeeded = {
    id = "evt_27dcdeb2b001izk7SlPXPO0RdU",
    created = 1797406976811,
    type = "session.execution.succeeded",
    durable = { aggregateID = SES2, seq = 25, version = 1 },
    data = { sessionID = SES2 },
  },
  interrupted = {
    id = "evt_27dcf455f001pngLF68Lh6dP4h",
    created = 1797407065439,
    type = "session.execution.interrupted",
    durable = { aggregateID = SES2, seq = 61, version = 1 },
    data = { sessionID = SES2, reason = "user" },
  },
  -- Of the schema (packages/schema), not captured.
  superseded = {
    id = "evt_1",
    type = "session.execution.interrupted",
    data = { sessionID = SES2, reason = "superseded" },
  },
  failed = {
    id = "evt_2",
    type = "session.execution.failed",
    data = { sessionID = SES2, error = { type = "unknown", message = "boom" } },
  },
  permission_asked = {
    id = "evt_27dcd7561002voB2UJpJbMJsRv",
    created = 1797406946657,
    type = "permission.asked",
    location = { directory = "/work" },
    data = {
      id = "per_27dcd7561001vp5BY5iPitqBYX",
      sessionID = SES2,
      action = "shell",
      resources = { "echo duet-probe" },
      save = { "echo *" },
      source = { type = "tool", messageID = "msg_27dcd6de3001ti5TPCAaH4FdJA" },
    },
  },
  permission_replied = {
    id = "evt_27dcddfa3001IuXy5SuV0U5IPN",
    created = 1797406973859,
    type = "permission.replied",
    location = { directory = "/work" },
    data = { sessionID = SES2, requestID = "per_27dcd7561001vp5BY5iPitqBYX", reply = "once" },
  },
  form_created = {
    id = "evt_27dce3b51002RFitNVaon0K7BU",
    created = 1797406997329,
    type = "form.created",
    location = { directory = "/work" },
    data = {
      form = {
        id = "frm_27dce3b510017wV7bfHT8tU8tj",
        sessionID = SES2,
        title = "Questions",
        metadata = { kind = "question" },
        fields = { { key = "q0", title = "Color", type = "string", custom = true } },
      },
    },
  },
  form_replied = {
    id = "evt_27dcea4de001B5JrOtZgA6hkO6",
    created = 1797407024350,
    type = "form.replied",
    location = { directory = "/work" },
    data = { id = "frm_27dce3b510017wV7bfHT8tU8tj", sessionID = SES2, answer = { q0 = "Red" } },
  },
  form_cancelled = {
    id = "evt_27dcf455b001nYbW85KHHksMn2",
    created = 1797407065435,
    type = "form.cancelled",
    location = { directory = "/work" },
    data = { id = "frm_27dceeab1001SkgipBrWatw4z7", sessionID = SES2 },
  },
  started_duet = { type = "duet.started", data = vim.empty_dict() },
  step = {
    id = "evt_27dcd74070010inNi4Rlwql4I1",
    type = "session.step.started",
    data = { sessionID = SES2, assistantMessageID = "msg_27dcd6de3001ti5TPCAaH4FdJA", agent = "build" },
  },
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
  -- opencode 2.x.
  { name = "v2 session.execution.started: busy", payload = V2_EVENTS.started, want = "busy" },
  { name = "v2 session.execution.succeeded: done", payload = V2_EVENTS.succeeded, want = "done" },
  { name = "v2 session.execution.interrupted by the user: done", payload = V2_EVENTS.interrupted, want = "done" },
  {
    name = "v2 session.execution.interrupted superseded: none",
    payload = V2_EVENTS.superseded,
    err = "status: no status for session.execution.interrupted superseded: a new execution follows",
  },
  {
    name = "v2 session.execution.interrupted at shutdown: none",
    payload = { id = "evt_3", type = "session.execution.interrupted", data = { sessionID = SES2, reason = "shutdown" } },
    err = "status: no status for session.execution.interrupted shutdown: opencode is exiting",
  },
  { name = "v2 session.execution.failed: done", payload = V2_EVENTS.failed, want = "done" },
  { name = "v2 permission.asked: needs you", payload = V2_EVENTS.permission_asked, want = "needs_you" },
  { name = "v2 permission.replied: busy", payload = V2_EVENTS.permission_replied, want = "busy" },
  { name = "v2 form.created: needs you", payload = V2_EVENTS.form_created, want = "needs_you" },
  { name = "v2 form.replied: busy", payload = V2_EVENTS.form_replied, want = "busy" },
  { name = "v2 form.cancelled: busy", payload = V2_EVENTS.form_cancelled, want = "busy" },
  { name = "v2 duet.started: idle", payload = V2_EVENTS.started_duet, want = "idle" },
  {
    name = "v2 session.step.started: none",
    payload = V2_EVENTS.step,
    err = 'status: no status for the event "session.step.started"',
  },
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
  -- opencode 2.x: its executions' data.sessionID.
  { name = "v2 session.execution.started", payload = V2_EVENTS.started, want = SES2 },
  { name = "v2 session.execution.succeeded", payload = V2_EVENTS.succeeded, want = SES2 },
  { name = "v2 session.execution.interrupted", payload = V2_EVENTS.interrupted, want = SES2 },
  { name = "v2 permission.asked: none", payload = V2_EVENTS.permission_asked, want = nil },
  { name = "v2 form.created: none", payload = V2_EVENTS.form_created, want = nil },
  { name = "v2 duet.started: none", payload = V2_EVENTS.started_duet, want = nil },
  { name = "v2 an execution without data", payload = { type = "session.execution.started" }, want = nil },
  {
    name = "v2 an execution with properties, not data",
    payload = { type = "session.execution.started", properties = { sessionID = SES2 } },
    want = nil,
  },
}

for _, case in ipairs(conversation_cases) do
  T["read_conversation()"][case.name] = function()
    eq(opencode():read_conversation(case.payload), case.want)
  end
end

return T
