local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local capture

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
      capture = h.capture_notify()
    end,
    post_case = function()
      capture.restore()
    end,
  },
})

local function agents()
  return require("duet.agents")
end

local function fake(name, extra)
  return vim.tbl_extend("force", {
    name = name,
    cmd = { "fake-" .. name },
    capabilities = { mcp = false, plan_hook = false, system_prompt = false },
    launch = function(self, _)
      return { argv = vim.list_extend(vim.deepcopy(self.cmd), self.args or {}), env = self.env or {}, files = {} }
    end,
  }, extra or {})
end

local SPEC = { cwd = "/w", session_id = "s1", run_dir = "/run/duet/s1" }

T["get()"] = MiniTest.new_set()

T["get()"]["returns the default agent"] = function()
  local agent = assert(agents().get())
  eq(agent.name, "claude")
  eq(agent.cmd, { "claude" })
  eq(agent.capabilities, {
    mcp = true,
    plan_hook = true,
    question_hook = true,
    system_prompt = true,
    skills = true,
    status = { "busy", "done", "needs_you", "idle" },
    screen_busy = true,
    fork = true,
    resume = true,
    read_only = true,
    prompt_hook = true,
  })
end

T["get()"]["returns the built-in codex adapter"] = function()
  local agent = assert(agents().get("codex"))
  eq(agent.name, "codex")
  eq(agent.cmd, { "codex" })
  eq(agent.capabilities, {
    mcp = true,
    plan_hook = false,
    system_prompt = true,
    skills = false,
    status = { "busy", "done", "needs_you", "idle" },
    screen_busy = true,
    status_trust = true,
    fork = true,
    resume = true,
    read_only = true,
    prompt_hook = true,
  })
  eq(agents().complete_names("co"), { "codex", "copilot" })
  eq(agents().complete_names("cod"), { "codex" })
end

-- get() registers a built-in, so its status passes register()'s pairing checks.
T["get()"]["returns the built-in copilot adapter, with its status and plan hook"] = function()
  local agent = assert(agents().get("copilot"))
  eq(agent.name, "copilot")
  eq(agent.capabilities, {
    mcp = true,
    plan_hook = true,
    system_prompt = true,
    skills = true,
    status = { "busy", "done", "needs_you", "idle" },
    screen_busy = true,
    resume = true,
    read_only = true,
  })
  eq(type(agent.read_status), "function")
  eq(#agent.hook_events.status, 6)
  eq(agent.hook_events.plan_review, { { event = "PreToolUse", matcher = "exit_plan_mode" } })
  eq({ type(agent.read_plan), type(agent.plan_decision) }, { "function", "function" })
end

T["get()"]["follows the agent option"] = function()
  agents().register(fake("other"))
  require("duet.config").setup({ agent = "other" })
  eq(agents().get().name, "other")
end

T["get()"]["reports an unknown agent"] = function()
  local agent, err = agents().get("nope")
  eq(agent, nil)
  eq(err, "agents: unknown agent 'nope' (available: claude, codex, copilot, kiro, opencode, pi)")
end

T["get()"]["returns independent instances"] = function()
  local a = assert(agents().get("claude"))
  a.cmd[1] = "changed"
  a.capabilities.mcp = false
  local b = assert(agents().get("claude"))
  eq(b.cmd, { "claude" })
  eq(b.capabilities.mcp, true)
  eq(require("duet.agents.claude").cmd, { "claude" })
end

T["overrides"] = MiniTest.new_set()

local override_cases = {
  {
    name = "no overrides",
    opts = {},
    argv = { "claude" },
    env = {},
  },
  {
    name = "cmd replaces the command",
    opts = { cmd = { "/opt/bin/claude", "--verbose" } },
    argv = { "/opt/bin/claude", "--verbose" },
    env = {},
  },
  {
    name = "args are appended after cmd",
    opts = { args = { "--model", "opus" } },
    argv = { "claude", "--model", "opus" },
    env = {},
  },
  {
    name = "env is added",
    opts = { env = { FOO = "1" } },
    argv = { "claude" },
    env = { FOO = "1" },
  },
  {
    name = "all together",
    opts = { cmd = { "c" }, args = { "-a" }, env = { A = "x" } },
    argv = { "c", "-a" },
    env = { A = "x" },
  },
}

---A plan's env without the variables it unsets (the Claude adapter's session variables).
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

for _, case in ipairs(override_cases) do
  T["overrides"][case.name] = function()
    eq(require("duet.config").setup({ agents = { claude = case.opts } }), true)
    local plan = agents().get("claude"):launch(SPEC)
    eq(plan.argv, case.argv)
    -- With the variables the adapter sets in every session (prompt suggestions off).
    eq(set_env(plan.env), vim.tbl_extend("force", require("duet.agents.claude").SUGGESTION_ENV, case.env))
  end
end

T["overrides"]["user env wins over the adapter's env"] = function()
  require("duet.config").setup({
    agents = { claude = { env = { MCP_TOOL_TIMEOUT = "5", CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "6" } } },
  })
  local plan = agents().get("claude"):launch(vim.tbl_extend("force", SPEC, { tool_timeout_ms = 1000 }))
  eq(set_env(plan.env), {
    MCP_TOOL_TIMEOUT = "5",
    CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = "6",
    CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION = "false",
  })
end

T["overrides"]["are read when get() is called"] = function()
  require("duet.config").setup({ agents = { claude = { cmd = { "first" } } } })
  eq(agents().get("claude").cmd, { "first" })
  require("duet.config").setup({ agents = { claude = { cmd = { "second" } } } })
  eq(agents().get("claude").cmd, { "second" })
end

T["overrides"]["apply to registered adapters"] = function()
  agents().register(fake("other", { env = { BASE = "1", KEEP = "1" } }))
  require("duet.config").setup({ agents = { other = { args = { "-x" }, env = { BASE = "2" } } } })
  local plan = agents().get("other"):launch(SPEC)
  eq(plan.argv, { "fake-other", "-x" })
  eq(plan.env, { BASE = "2", KEEP = "1" })
end

T["register()"] = MiniTest.new_set()

T["register()"]["adds an adapter"] = function()
  agents().register(fake("zeta"))
  agents().register(fake("alpha"))
  eq(agents().list(), { "alpha", "claude", "codex", "copilot", "kiro", "opencode", "pi", "zeta" })
  eq(agents().complete_names("a"), { "alpha" })
  eq(agents().get("zeta").cmd, { "fake-zeta" })
end

T["register()"]["replaces a built-in"] = function()
  agents().register(fake("claude"))
  eq(agents().get("claude").cmd, { "fake-claude" })
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi" })
end

local bad_adapters = {
  { name = "not a table", adapter = "x" },
  { name = "missing name", adapter = { cmd = { "x" }, capabilities = {}, launch = function() end } },
  { name = "empty name", adapter = fake("") },
  { name = "empty cmd", adapter = fake("x", { cmd = {} }) },
  { name = "cmd is a string", adapter = fake("x", { cmd = "x" }) },
  { name = "missing launch", adapter = fake("x", { launch = 1 }) },
  { name = "read_screen not a function", adapter = fake("x", { read_screen = true }) },
  { name = "submit_text not a function", adapter = fake("x", { submit_text = "x" }) },
  { name = "read_plan not a function", adapter = fake("x", { read_plan = 1 }) },
  { name = "plan_decision not a function", adapter = fake("x", { plan_decision = 1 }) },
  {
    name = "plan_hook without read_plan",
    adapter = fake("x", {
      capabilities = { mcp = false, plan_hook = true, system_prompt = false },
      plan_decision = function() end,
    }),
  },
  {
    name = "plan_hook without plan_decision",
    adapter = fake("x", {
      capabilities = { mcp = false, plan_hook = true, system_prompt = false },
      read_plan = function() end,
      hook_events = { plan_review = { { event = "E" } } },
    }),
  },
}

-- An adapter with the plan hook, read_plan and plan_decision, and `hook_events`.
local function plan_adapter(hook_events)
  return fake("x", {
    capabilities = { mcp = false, plan_hook = true, system_prompt = false },
    read_plan = function() end,
    plan_decision = function() end,
    hook_events = hook_events,
  })
end

-- Each with the error's field: `hook_events` itself, or the plan hook's events.
local hook_events_errors = {
  { name = "plan_hook without hook_events", events = nil, field = "adapter.hook_events.plan_review" },
  {
    name = "plan_hook with no event for plan_review",
    events = { other = { { event = "E" } } },
    field = "adapter.hook_events.plan_review",
  },
  { name = "plan_hook with an empty list", events = { plan_review = {} }, field = "adapter.hook_events.plan_review" },
  { name = "hook_events not a table", events = "PreToolUse", field = "adapter.hook_events" },
  { name = "events not a list", events = { plan_review = { event = "E" } }, field = "adapter.hook_events" },
  { name = "an event without a name", events = { plan_review = { { matcher = "M" } } }, field = "adapter.hook_events" },
  { name = "an empty event name", events = { plan_review = { { event = "" } } }, field = "adapter.hook_events" },
  {
    name = "a matcher not a string",
    events = { plan_review = { { event = "E", matcher = 1 } } },
    field = "adapter.hook_events",
  },
  {
    name = "a key not a string",
    events = { plan_review = { { event = "E" } }, [1] = { { event = "E" } } },
    field = "adapter.hook_events",
  },
}

for _, case in ipairs(hook_events_errors) do
  T["register()"]["rejects hook_events: " .. case.name] = function()
    local ok, err = pcall(agents().register, plan_adapter(case.events))
    eq(ok, false)
    eq(tostring(err):find(case.field .. ":", 1, true) ~= nil, true)
  end
end

local hook_events_ok = {
  { name = "plan_review on one event", events = { plan_review = { { event = "E" } } } },
  { name = "a matcher and two events", events = { plan_review = { { event = "E", matcher = "M" }, { event = "F" } } } },
  { name = "other hooks too", events = { plan_review = { { event = "E" } }, status = { { event = "S" } } } },
}

for _, case in ipairs(hook_events_ok) do
  T["register()"]["takes hook_events: " .. case.name] = function()
    agents().register(plan_adapter(case.events))
    eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
  end
end

-- An adapter that reports status, with read_status and `hook_events.status`, over `extra`.
local function status_adapter(extra)
  return fake(
    "x",
    vim.tbl_extend("force", {
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = { "busy", "done" } },
      read_status = function() end,
      hook_events = { status = { { event = "S" } } },
    }, extra)
  )
end

-- Each with the error's field.
local status_errors = {
  {
    name = "an empty list",
    extra = { capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = {} } },
    field = "adapter.capabilities.status",
  },
  {
    name = "an unknown event",
    extra = { capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = { "busy", "x" } } },
    field = "adapter.capabilities.status",
  },
  {
    name = "not a list",
    extra = { capabilities = { mcp = false, plan_hook = false, system_prompt = false, status = true } },
    field = "adapter.capabilities.status",
  },
  { name = "no read_status", extra = { read_status = false }, field = "adapter.read_status" },
  {
    name = "no hook_events.status",
    extra = { hook_events = { other = { { event = "S" } } } },
    field = "adapter.hook_events.status",
  },
  {
    name = "an empty hook_events.status",
    extra = { hook_events = { status = {} } },
    field = "adapter.hook_events.status",
  },
}

for _, case in ipairs(status_errors) do
  T["register()"]["rejects capabilities.status: " .. case.name] = function()
    local adapter = status_adapter(case.extra)
    if adapter.read_status == false then
      adapter.read_status = nil
    end
    local ok, err = pcall(agents().register, adapter)
    eq(ok, false)
    eq(tostring(err):find(case.field .. ":", 1, true) ~= nil, true)
  end
end

T["register()"]["takes capabilities.status with read_status and hook_events.status"] = function()
  agents().register(status_adapter({}))
  local agent = assert(agents().get("x"))
  eq({ agents().reports(agent, "busy"), agents().reports(agent, "idle") }, { true, false })
end

for _, field in ipairs({ "hook_off", "read_conversation", "read_turn", "read_config" }) do
  T["register()"]["rejects a " .. field .. " that is not a function"] = function()
    local ok, err = pcall(agents().register, fake("x", { [field] = "no" }))
    eq(ok, false)
    eq(tostring(err):find("adapter." .. field .. ":", 1, true) ~= nil, true)
  end
end

T["register()"]["takes hook_off, read_conversation and read_turn"] = function()
  agents().register(fake("x", {
    hook_off = function() end,
    read_conversation = function() end,
    read_turn = function() end,
  }))
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
end

T["register()"]["rejects capabilities.status_trust that is not a boolean"] = function()
  local caps = { mcp = false, plan_hook = false, system_prompt = false, status_trust = "yes" }
  local ok, err = pcall(agents().register, fake("x", { capabilities = caps }))
  eq(ok, false)
  eq(tostring(err):find("adapter.capabilities.status_trust:", 1, true) ~= nil, true)
end

-- #479: capabilities.screen_busy, which needs read_screen.
local CAPS = { mcp = false, plan_hook = false, system_prompt = false }
local screen_busy_errors = {
  { name = "not a boolean", busy = "yes", read_screen = true, err = "adapter.capabilities.screen_busy:" },
  { name = "without read_screen", busy = true, read_screen = false, err = "screen_busy needs read_screen" },
}

for _, case in ipairs(screen_busy_errors) do
  T["register()"]["rejects capabilities.screen_busy " .. case.name] = function()
    local adapter = fake("x", {
      capabilities = vim.tbl_extend("force", CAPS, { screen_busy = case.busy }),
      read_screen = case.read_screen and function()
        return { ready = true }
      end or nil,
    })
    local ok, err = pcall(agents().register, adapter)
    eq(ok, false)
    eq(tostring(err):find(case.err, 1, true) ~= nil, true)
  end
end

-- #751: capabilities.fork, which needs read_conversation, and capabilities.read_only.
local side_caps_errors = {
  { name = "fork not a boolean", caps = { fork = "yes" }, reads = true, err = "adapter.capabilities.fork:" },
  { name = "fork without read_conversation", caps = { fork = true }, err = "fork needs read_conversation" },
  { name = "read_only not a boolean", caps = { read_only = 1 }, err = "adapter.capabilities.read_only:" },
  { name = "resume not a boolean", caps = { resume = "yes" }, reads = true, err = "adapter.capabilities.resume:" },
  { name = "resume without read_conversation", caps = { resume = true }, err = "resume needs read_conversation" },
}

for _, case in ipairs(side_caps_errors) do
  T["register()"]["rejects capabilities: " .. case.name] = function()
    local adapter = fake("x", {
      capabilities = vim.tbl_extend("force", CAPS, case.caps),
      read_conversation = case.reads and function() end or nil,
    })
    local ok, err = pcall(agents().register, adapter)
    eq({ ok, tostring(err):find(case.err, 1, true) ~= nil }, { false, true })
  end
end

local reads_busy_cases = {
  { name = "screen_busy and read_screen", busy = true, read_screen = true, want = true },
  { name = "screen_busy false", busy = false, read_screen = true, want = false },
  { name = "no screen_busy", busy = nil, read_screen = true, want = false },
  { name = "neither", busy = nil, read_screen = false, want = false },
}

for _, case in ipairs(reads_busy_cases) do
  T["register()"]["reads_busy(): " .. case.name] = function()
    agents().register(fake("x", {
      capabilities = vim.tbl_extend("force", CAPS, { screen_busy = case.busy }),
      read_screen = case.read_screen and function()
        return { ready = true }
      end or nil,
    }))
    eq(agents().reads_busy(assert(agents().get("x"))), case.want)
  end
end

T["register()"]["takes hook_events without plan_hook"] = function()
  agents().register(fake("x", { hook_events = { status = { { event = "S" } } } }))
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
end

local read_screen_cases = {
  { name = "no screen methods: ready", methods = {}, state = { ready = true }, reads = false },
  {
    name = "read_screen, normalised",
    methods = {
      read_screen = function()
        return { ready = 1, input = 2, reason = "busy" }
      end,
    },
    state = { ready = false, reason = "busy" },
    reads = true,
  },
}
-- #479: busy is a boolean or nil, false kept.
for _, busy in ipairs({ { true, true }, { false, false }, { "yes", nil }, { 1, nil } }) do
  read_screen_cases[#read_screen_cases + 1] = {
    name = "busy " .. vim.inspect(busy[1]) .. ": " .. vim.inspect(busy[2]),
    methods = {
      read_screen = function()
        return { ready = true, input = "❯", busy = busy[1] }
      end,
    },
    state = { ready = true, input = "❯", busy = busy[2] },
    reads = true,
  }
end

T["read_screen()"] = MiniTest.new_set()
for _, case in ipairs(read_screen_cases) do
  T["read_screen()"][case.name] = function()
    local agent = fake("x", case.methods)
    local state, err = agents().read_screen(agent, { "box" })
    eq({ state, err, agents().reads_input(agent) }, { case.state, nil, case.reads })
  end
end

local submit_text_cases = {
  { name = "no submit_text: the text as it is", methods = {}, want = "a\\" },
  {
    name = "the adapter's text",
    methods = {
      submit_text = function(_, text)
        return text .. "!"
      end,
    },
    want = "a\\!",
  },
  {
    name = "one that fails: the text as it is",
    methods = {
      submit_text = function()
        error("boom")
      end,
    },
    want = "a\\",
  },
  {
    name = "one that returns no string: the text as it is",
    methods = {
      submit_text = function()
        return 1
      end,
    },
    want = "a\\",
  },
  {
    name = "one that returns blank text: the text as it is",
    methods = {
      submit_text = function()
        return " \n"
      end,
    },
    want = "a\\",
  },
}

T["submit_text()"] = MiniTest.new_set()
for _, case in ipairs(submit_text_cases) do
  T["submit_text()"][case.name] = function()
    eq(agents().submit_text(fake("x", case.methods), "a\\"), case.want)
  end
end

T["register()"]["rejects a truthy plan_hook without read_plan and plan_decision"] = function()
  MiniTest.expect.error(function()
    agents().register(fake("x", { capabilities = { mcp = false, plan_hook = 1, system_prompt = false } }))
  end)
end

T["register()"]["takes plan_hook with read_plan and plan_decision"] = function()
  agents().register(fake("x", {
    capabilities = { mcp = false, plan_hook = true, system_prompt = false },
    read_plan = function() end,
    plan_decision = function() end,
    hook_events = { plan_review = { { event = "E" } } },
  }))
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
end

---A fake adapter whose read_plan returns `...` (packed).
local function plan_reader(...)
  local n, values = select("#", ...), { ... }
  return fake("x", {
    read_plan = function()
      return unpack(values, 1, n)
    end,
  })
end

local read_plan_cases = {
  { name = "a text", agent = plan_reader({ text = "# Plan", path = "p.md" }), want = { { text = "# Plan" } } },
  { name = "a path", agent = plan_reader({ text = "", path = "p.md" }), want = { { path = "p.md" } } },
  { name = "the adapter's error", agent = plan_reader(nil, "plan: no plan"), want = { nil, "plan: no plan" } },
  {
    name = "nil without an error",
    agent = plan_reader(nil),
    want = { nil, "plan: x found no plan in the payload" },
  },
  {
    name = "a blank text and no path",
    agent = plan_reader({ text = " \n" }),
    want = { nil, "plan: x read_plan returned neither a text nor a path" },
  },
  {
    name = "neither a text nor a path",
    agent = plan_reader({ text = 1 }),
    want = { nil, "plan: x read_plan returned neither a text nor a path" },
  },
  {
    name = "not a table",
    agent = plan_reader("plan"),
    want = { nil, "plan: x read_plan returned string, not a table" },
  },
  { name = "no read_plan", agent = fake("x"), want = { nil, "plan: x has no read_plan" } },
}

T["read_plan()"] = MiniTest.new_set()
for _, case in ipairs(read_plan_cases) do
  T["read_plan()"][case.name] = function()
    eq({ agents().read_plan(case.agent, { any = "payload" }) }, case.want)
  end
end

T["read_plan()"]["an adapter that throws"] = function()
  local agent = fake("x", {
    read_plan = function()
      error("boom", 0)
    end,
  })
  eq({ agents().read_plan(agent, {}) }, { nil, "plan: x read_plan failed: boom" })
end

T["read_plan()"]["gives the payload to the adapter"] = function()
  local seen
  local agent = fake("x", {
    read_plan = function(self, payload)
      seen = { self.name, payload }
      return { text = "t" }
    end,
  })
  agents().read_plan(agent, { tool_input = 1 })
  eq(seen, { "x", { tool_input = 1 } })
end

---A fake adapter whose plan_decision returns `result`.
local function decider(result)
  return fake("x", {
    plan_decision = function(_, kind, reason)
      if type(result) == "function" then
        return result(kind, reason)
      end
      return result
    end,
  })
end

local NONE = { exit_code = 0 }

local plan_decision_cases = {
  {
    name = "the adapter's result",
    agent = decider(function(kind, reason)
      return { exit_code = 0, stdout = kind .. ": " .. reason }
    end),
    want = { exit_code = 0, stdout = "deny: why" },
  },
  {
    name = "another exit code, other fields dropped",
    agent = decider({ exit_code = 2, extra = 1 }),
    want = { exit_code = 2 },
  },
  { name = "stdout null", agent = decider({ exit_code = 0, stdout = vim.NIL }), want = NONE },
  { name = "no plan_decision", agent = fake("x"), want = NONE },
  { name = "not a table", agent = decider("deny"), want = NONE },
  { name = "no exit code", agent = decider({ stdout = "x" }), want = NONE },
  { name = "an exit code out of range", agent = decider({ exit_code = 256 }), want = NONE },
  { name = "a fractional exit code", agent = decider({ exit_code = 0.5 }), want = NONE },
  { name = "stdout not a string", agent = decider({ exit_code = 0, stdout = 1 }), want = NONE },
  {
    name = "an adapter that throws",
    agent = decider(function()
      error("boom")
    end),
    want = NONE,
  },
}

T["plan_decision()"] = MiniTest.new_set()
for _, case in ipairs(plan_decision_cases) do
  T["plan_decision()"][case.name] = function()
    eq(agents().plan_decision(case.agent, "deny", "why"), case.want)
  end
end

T["plan_decision()"]["gives the payload to the adapter"] = function()
  local seen
  local agent = fake("x", {
    plan_decision = function(_, kind, reason, payload)
      seen = { kind, reason, payload }
      return { exit_code = 0 }
    end,
  })
  agents().plan_decision(agent, "allow", "ok", { tool_input = 1 })
  eq(seen, { "allow", "ok", { tool_input = 1 } })
end

-- The question hook ------------------------------------------------------------------------

---A fake adapter with the question hook, and `extra` over its functions and events.
---@param extra? table
---@return table
local function question_adapter(extra)
  return fake(
    "x",
    vim.tbl_extend("force", {
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, question_hook = true },
      read_questions = function() end,
      question_answer = function() end,
      hook_events = { ask_user = { { event = "E", matcher = "M" } } },
    }, extra or {})
  )
end

local question_hook_errors = {
  { name = "without read_questions", extra = { read_questions = false }, field = "adapter.read_questions" },
  { name = "without question_answer", extra = { question_answer = false }, field = "adapter.question_answer" },
  { name = "without hook_events", extra = { hook_events = false }, field = "adapter.hook_events.ask_user" },
  {
    name = "with no event for ask_user",
    extra = { hook_events = { plan_review = { { event = "E" } } } },
    field = "adapter.hook_events.ask_user",
  },
  { name = "with an empty list", extra = { hook_events = { ask_user = {} } }, field = "adapter.hook_events.ask_user" },
}

for _, case in ipairs(question_hook_errors) do
  T["register()"]["rejects question_hook " .. case.name] = function()
    local adapter = question_adapter()
    for key, value in pairs(case.extra) do
      adapter[key] = value or nil
    end
    local ok, err = pcall(agents().register, adapter)
    eq(ok, false)
    eq({ case.field, tostring(err):find(case.field .. ":", 1, true) ~= nil }, { case.field, true })
  end
end

T["register()"]["takes question_hook with read_questions, question_answer and hook_events.ask_user"] = function()
  agents().register(question_adapter())
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
end

---A fake adapter whose read_questions returns `...` (packed).
local function question_reader(...)
  local n, values = select("#", ...), { ... }
  return fake("x", {
    read_questions = function()
      return unpack(values, 1, n)
    end,
  })
end

local QUESTION = { question = "Which?", header = "H", options = { { label = "A" }, { label = "B" } } }

local read_questions_cases = {
  {
    name = "questions, parsed, with their texts as given",
    agent = question_reader({
      questions = { vim.tbl_extend("force", QUESTION, { question = "Which\r\none?", multi_select = true }) },
    }),
    want = {
      {
        {
          question = "Which\none?",
          header = "H",
          options = { { label = "A" }, { label = "B" } },
          multi_select = true,
        },
      },
      nil,
      { "Which\r\none?" },
    },
  },
  { name = "the adapter's error", agent = question_reader(nil, "ask: none"), want = { nil, "ask: none" } },
  {
    name = "nil without an error",
    agent = question_reader(nil),
    want = { nil, "ask: x found no questions in the payload" },
  },
  {
    name = "not a table",
    agent = question_reader("q"),
    want = { nil, "ask: x read_questions returned string, not a table" },
  },
  {
    name = "questions duet cannot ask",
    agent = question_reader({ questions = { vim.tbl_extend("force", QUESTION, { options = { { label = "A" } } }) } }),
    want = { nil, "ask: questions[1].options must be a list of 2 to 4 options (got 1)" },
  },
  { name = "no read_questions", agent = fake("x"), want = { nil, "ask: x has no read_questions" } },
  {
    name = "an adapter that throws",
    agent = fake("x", {
      read_questions = function()
        error("boom", 0)
      end,
    }),
    want = { nil, "ask: x read_questions failed: boom" },
  },
}

T["read_questions()"] = MiniTest.new_set()
for _, case in ipairs(read_questions_cases) do
  T["read_questions()"][case.name] = function()
    eq({ agents().read_questions(case.agent, { any = "payload" }) }, case.want)
  end
end

---A fake adapter whose question_answer returns `result` (a function: called with the arguments).
local function answerer(result)
  return fake("x", {
    question_answer = function(_, answers, reason, payload)
      if type(result) == "function" then
        return result(answers, reason, payload)
      end
      return result
    end,
  })
end

local question_answer_cases = {
  {
    name = "the adapter's result, given the answers, the reason and the payload",
    agent = answerer(function(answers, reason, payload)
      return { exit_code = 0, stdout = vim.inspect({ answers, reason, payload }, { newline = "", indent = "" }) }
    end),
    want = { exit_code = 0, stdout = vim.inspect({ { q = "a" }, "why", { p = 1 } }, { newline = "", indent = "" }) },
  },
  { name = "no question_answer", agent = fake("x"), want = NONE },
  { name = "not a table", agent = answerer("allow"), want = NONE },
  { name = "an exit code out of range", agent = answerer({ exit_code = -1 }), want = NONE },
  { name = "stdout not a string", agent = answerer({ exit_code = 0, stdout = {} }), want = NONE },
  {
    name = "an adapter that throws",
    agent = answerer(function()
      error("boom")
    end),
    want = NONE,
  },
}

T["question_answer()"] = MiniTest.new_set()
for _, case in ipairs(question_answer_cases) do
  T["question_answer()"][case.name] = function()
    eq(agents().question_answer(case.agent, { q = "a" }, "why", { p = 1 }), case.want)
  end
end

-- #798: capabilities.prompt_hook, which needs read_prompt, prompt_context and their events.
local PROMPT_EVENTS = { prompt_context = { { event = "P" } } }
local prompt_hook_errors = {
  { name = "not a boolean", caps = { prompt_hook = 1 }, err = "adapter.capabilities.prompt_hook:" },
  { name = "without read_prompt", without = "read_prompt", err = "adapter.read_prompt:" },
  { name = "without prompt_context", without = "prompt_context", err = "adapter.prompt_context:" },
  { name = "without hook_events", events = false, err = "adapter.hook_events.prompt_context:" },
  {
    name = "with no event for prompt_context",
    events = { status = { { event = "S" } } },
    err = "adapter.hook_events.prompt_context:",
  },
  { name = "with an empty list", events = { prompt_context = {} }, err = "adapter.hook_events.prompt_context:" },
  { name = "read_prompt not a function", read_prompt = 1, caps = {}, err = "adapter.read_prompt:" },
}

---A fake adapter with the prompt hook (`caps` over it), its functions but `without`, and `events`
---(false: none) as its hook_events.
local function prompt_adapter(case)
  local adapter = fake("x", {
    capabilities = vim.tbl_extend("force", CAPS, { prompt_hook = true }, case.caps or {}),
    read_prompt = case.read_prompt or function() end,
    prompt_context = function() end,
    hook_events = case.events == nil and PROMPT_EVENTS or case.events or nil,
  })
  if case.without then
    adapter[case.without] = nil
  end
  return adapter
end

for _, case in ipairs(prompt_hook_errors) do
  T["register()"]["rejects capabilities.prompt_hook " .. case.name] = function()
    local ok, err = pcall(agents().register, prompt_adapter(case))
    eq({ ok, tostring(err):find(case.err, 1, true) ~= nil }, { false, true })
  end
end

T["register()"]["takes prompt_hook with read_prompt, prompt_context and their events"] = function()
  agents().register(prompt_adapter({}))
  eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi", "x" })
end

---A fake adapter whose read_prompt returns `...`.
local function prompt_reader(...)
  local values, n = { ... }, select("#", ...)
  return fake("x", {
    read_prompt = function()
      return unpack(values, 1, n)
    end,
  })
end

local read_prompt_cases = {
  { name = "a text", agent = prompt_reader("what does {this} do?"), want = { "what does {this} do?" } },
  { name = "an empty text", agent = prompt_reader(""), want = { "" } },
  { name = "the adapter's error", agent = prompt_reader(nil, "prompt: none"), want = { nil, "prompt: none" } },
  {
    name = "nil without an error",
    agent = prompt_reader(nil),
    want = { nil, "prompt: x found no prompt in the payload" },
  },
  {
    name = "not a string",
    agent = prompt_reader({ "p" }),
    want = { nil, "prompt: x read_prompt returned table, not a string" },
  },
  { name = "no read_prompt", agent = fake("x"), want = { nil, "prompt: x has no read_prompt" } },
}

T["read_prompt()"] = MiniTest.new_set()
for _, case in ipairs(read_prompt_cases) do
  T["read_prompt()"][case.name] = function()
    eq({ agents().read_prompt(case.agent, { any = "payload" }) }, case.want)
  end
end

T["read_prompt()"]["an adapter that throws"] = function()
  local agent = fake("x", {
    read_prompt = function()
      error("boom", 0)
    end,
  })
  eq({ agents().read_prompt(agent, {}) }, { nil, "prompt: x read_prompt failed: boom" })
end

---A fake adapter whose prompt_context returns `result` (a function: called with the text).
local function contexter(result)
  return fake("x", {
    prompt_context = function(_, text)
      if type(result) == "function" then
        return result(text)
      end
      return result
    end,
  })
end

local prompt_context_cases = {
  {
    name = "the adapter's result",
    agent = contexter(function(text)
      return { exit_code = 0, stdout = "ctx: " .. text }
    end),
    want = { exit_code = 0, stdout = "ctx: this: a.lua:L1" },
  },
  { name = "no prompt_context", agent = fake("x"), want = NONE },
  { name = "not a table", agent = contexter("ctx"), want = NONE },
  { name = "an exit code out of range", agent = contexter({ exit_code = -1 }), want = NONE },
  -- Claude Code takes exit 2 of UserPromptSubmit as a refusal of the prompt.
  { name = "an exit code other than 0", agent = contexter({ exit_code = 2, stdout = "no" }), want = NONE },
  { name = "stdout not a string", agent = contexter({ exit_code = 0, stdout = {} }), want = NONE },
  {
    name = "an adapter that throws",
    agent = contexter(function()
      error("boom")
    end),
    want = NONE,
  },
}

T["prompt_context()"] = MiniTest.new_set()
for _, case in ipairs(prompt_context_cases) do
  T["prompt_context()"][case.name] = function()
    eq(agents().prompt_context(case.agent, "this: a.lua:L1"), case.want)
  end
end

T["prompt_context()"]["gives the text and the payload to the adapter"] = function()
  local seen
  local agent = fake("x", {
    prompt_context = function(_, text, payload)
      seen = { text, payload }
      return { exit_code = 0 }
    end,
  })
  agents().prompt_context(agent, "t", { prompt = "p" })
  eq(seen, { "t", { prompt = "p" } })
end

for _, field in ipairs({ "is_ready", "read_input" }) do
  for kind, value in pairs({
    ["a function"] = function()
      return true
    end,
    ["not a function"] = true,
  }) do
    T["register()"]["rejects " .. field .. " (" .. kind .. "), naming read_screen"] = function()
      MiniTest.expect.error(function()
        agents().register(fake("x", { [field] = value }))
      end, "x: " .. field .. " is no longer supported: define read_screen instead")
      eq(agents().list(), { "claude", "codex", "copilot", "kiro", "opencode", "pi" })
    end
  end
end

for _, case in ipairs(bad_adapters) do
  T["register()"]["rejects " .. case.name] = function()
    MiniTest.expect.error(function()
      ---@diagnostic disable-next-line: param-type-mismatch -- bad adapters, on purpose
      agents().register(case.adapter)
    end)
  end
end

T["hook_off()"] = MiniTest.new_set()

-- What hook_off() gives for an adapter whose hook_off is `fn` (nil: none), and whether it logs an error.
local hook_off_cases = {
  { name = "no hook_off: nil", fn = nil, want = nil },
  {
    name = "a reason",
    fn = function(_, name)
      return name == "status" and "off" or nil
    end,
    want = "off",
  },
  { name = "nil: the hook runs", fn = function() end, want = nil },
  {
    name = "false: the hook runs",
    fn = function()
      return false
    end,
    want = nil,
  },
  {
    name = "a throw: nil",
    fn = function()
      error("boom")
    end,
    want = nil,
    logged = true,
  },
  {
    name = "not a string: nil",
    fn = function()
      return true
    end,
    want = nil,
    logged = true,
  },
}

for _, case in ipairs(hook_off_cases) do
  T["hook_off()"][case.name] = function()
    local errors = {}
    -- The log module is reloaded for each case (h.reset_modules).
    rawset(require("duet.log"), "error", function(fmt, ...)
      errors[#errors + 1] = fmt:format(...)
    end)
    agents().register(fake("x", { hook_off = case.fn }))
    eq(agents().hook_off(assert(agents().get("x")), "status"), case.want)
    eq(#errors > 0, case.logged == true)
  end
end

T["hook_off()"]["gives the hook's name to the adapter"] = function()
  local seen
  agents().register(fake("x", {
    hook_off = function(self, name)
      seen = { self.name, name }
    end,
  }))
  agents().hook_off(assert(agents().get("x")), "plan_review")
  eq(seen, { "x", "plan_review" })
end

T["hook_off()"]["gives the agent's version to the adapter"] = function()
  local seen = {}
  agents().register(fake("x", {
    hook_off = function(_, name, version)
      seen[#seen + 1] = { name, version }
    end,
  }))
  agents().hook_off(assert(agents().get("x")), "prompt_context", "2.0.0")
  agents().hook_off(assert(agents().get("x")), "prompt_context")
  eq(seen, { { "prompt_context", "2.0.0" }, { "prompt_context", nil } })
end

T["read_conversation()"] = MiniTest.new_set()

-- What read_conversation() gives for an adapter whose read_conversation is `fn` (nil: none).
local conversation_cases = {
  { name = "no read_conversation: nil", fn = nil, want = nil },
  {
    name = "an id",
    fn = function(_, payload)
      return payload.id
    end,
    want = "T1",
  },
  {
    name = "an empty string: nil",
    fn = function()
      return ""
    end,
    want = nil,
  },
  {
    name = "not a string: nil",
    fn = function()
      return 42
    end,
    want = nil,
  },
  {
    name = "a throw: nil",
    fn = function()
      error("boom")
    end,
    want = nil,
  },
}

for _, case in ipairs(conversation_cases) do
  T["read_conversation()"][case.name] = function()
    agents().register(fake("x", { read_conversation = case.fn }))
    eq(agents().read_conversation(assert(agents().get("x")), { id = "T1" }), case.want)
  end
end

-- nil passes through: the payload says nothing about a turn (duet.status keeps what it knew).
for _, case in ipairs({ { true, true }, { false, false }, { nil, nil }, { "yes", false } }) do
  T["read_conversation()"]["empty: " .. tostring(case[1])] = function()
    agents().register(fake("x", {
      read_conversation = function()
        return "T1", case[1]
      end,
    }))
    eq({ agents().read_conversation(assert(agents().get("x")), {}) }, { "T1", case[2] })
  end
end

T["read_turn()"] = MiniTest.new_set()

-- read_turn() checks what the adapter gives as read_conversation() does.
for _, case in ipairs(conversation_cases) do
  local name = case.name:gsub("read_conversation", "read_turn")
  T["read_turn()"][name] = function()
    agents().register(fake("x", { read_turn = case.fn }))
    eq(agents().read_turn(assert(agents().get("x")), { id = "T1" }), case.want)
  end
end

T["mcp_json()"] = MiniTest.new_set()

local MCP = {
  name = "duet",
  command = { "/bin/nvim", "-l", "/duet/bridge/mcp.lua" },
  env = { NVIM = "/tmp/s.sock", DUET_SESSION = "s1" },
}

local mcp_json_cases = {
  {
    name = "the bridge as a stdio server",
    mcp = MCP,
    want = {
      mcpServers = {
        duet = {
          type = "stdio",
          command = "/bin/nvim",
          args = { "-l", "/duet/bridge/mcp.lua" },
          env = { NVIM = "/tmp/s.sock", DUET_SESSION = "s1" },
        },
      },
    },
  },
  {
    name = "a command alone: no args, an empty env object",
    mcp = { name = "other", command = { "srv" }, env = {} },
    want = { mcpServers = { other = { type = "stdio", command = "srv", args = {}, env = {} } } },
    -- JSON's forms: env an object, args an array.
    has = { '"env":{}', '"args":[]' },
  },
  {
    name = "no env: an empty env object",
    mcp = { name = "other", command = { "srv", "--x" } },
    want = { mcpServers = { other = { type = "stdio", command = "srv", args = { "--x" }, env = {} } } },
    has = { '"env":{}' },
  },
}

for _, case in ipairs(mcp_json_cases) do
  T["mcp_json()"][case.name] = function()
    local spec = vim.tbl_extend("force", SPEC, { mcp = case.mcp })
    local before = vim.deepcopy(spec)
    local json = assert(agents().mcp_json(spec))
    eq(vim.json.decode(json), case.want)
    for _, text in ipairs(case.has or {}) do
      eq({ text, json:find(text, 1, true) ~= nil }, { text, true })
    end
    -- One line: a file the agent reads as is.
    eq(json:find("\n", 1, true), nil)
    -- Pure: the spec is left as it was.
    eq(spec, before)
  end
end

T["mcp_json()"]["nil without mcp"] = function()
  eq(agents().mcp_json(SPEC), nil)
end

T["mcp_json()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } },
      "cannot write the MCP config: '/caf\239\191\189/bridge/mcp.lua' is not valid UTF-8, which a JSON file must be",
    },
    {
      "an env value",
      { env = { NVIM = "/tmp/\255.sock" } },
      "cannot write the MCP config: '/tmp/\239\191\189.sock' is not valid UTF-8, which a JSON file must be",
    },
  },
})

T["mcp_json()"]["refuses a value that is not UTF-8"]["throws"] = function(_, extra, want)
  local spec = vim.tbl_extend("force", SPEC, { mcp = vim.tbl_extend("force", MCP, extra) })
  local ok, err = pcall(agents().mcp_json, spec)
  eq({ ok, err }, { false, want })
end

T["skill_file()"] = MiniTest.new_set()

T["skill_file()"]["the skill's SKILL.md"] = function()
  local skill = { name = "tour", description = "A tour.", content = "Look around." }
  local before = vim.deepcopy(skill)
  eq(agents().skill_file("x", "skills", skill), agents().skill_md(skill))
  -- Pure: the skill is left as it was.
  eq(skill, before)
end

local skill_file_errors = {
  {
    name = "a description that is not UTF-8",
    adapter = "x",
    dir = "skills",
    skill = { name = "tour", description = "caf\233", content = "c" },
    want = "x: cannot write skills/tour/SKILL.md: the skill's description is not valid UTF-8",
  },
  {
    name = "content that is not UTF-8, under a nested dir",
    adapter = "other",
    dir = "plugin/skills",
    skill = { name = "tour", description = "d", content = "\255" },
    want = "other: cannot write plugin/skills/tour/SKILL.md: the skill's content is not valid UTF-8",
  },
  {
    name = "a name that is not UTF-8: repaired in the path",
    adapter = "x",
    dir = "skills",
    skill = { name = "t\255r", description = "d", content = "c" },
    want = "x: cannot write skills/t\239\191\189r/SKILL.md: the skill's name is not valid UTF-8",
  },
}

for _, case in ipairs(skill_file_errors) do
  T["skill_file()"]["throws: " .. case.name] = function()
    local ok, err = pcall(agents().skill_file, case.adapter, case.dir, case.skill)
    eq({ ok, err }, { false, case.want })
  end
end

T["json()"] = MiniTest.new_set()

local json_cases = {
  { name = "a table", value = { a = "caf\195\169" }, want = '{"a":"caf\195\169"}' },
  { name = "a string", value = "duet", want = '"duet"' },
  { name = "a number", value = 3600, want = "3600" },
  { name = "vim.NIL", value = vim.NIL, want = "null" },
  {
    name = "raw is checked, value encoded",
    value = { bash = "'quoted'" },
    opts = { raw = { "plain" } },
    want = [[{"bash":"'quoted'"}]],
  },
}

for _, case in ipairs(json_cases) do
  T["json()"][case.name] = function()
    local before = vim.deepcopy(case.value)
    eq(agents().json("x", "file.json", case.value, case.opts), case.want)
    -- Pure: the value is left as it was.
    eq(case.value, before)
  end
end

local json_errors = {
  {
    name = "the default ending",
    adapter = "x",
    file = "agent.json",
    value = { path = "/caf\233/a" },
    want = "x: cannot write agent.json: '/caf\239\191\189/a' is not valid UTF-8, which it must be",
  },
  {
    name = "must",
    adapter = "other",
    file = "plugin/hooks.json",
    value = { env = { NVIM = "/tmp/\255.sock" } },
    opts = { must = "a JSON file" },
    want = "other: cannot write plugin/hooks.json: '/tmp/\239\191\189.sock' is not valid UTF-8, which a JSON file must be",
  },
  {
    name = "a scalar",
    adapter = "x",
    file = "plugin.js",
    value = "\255",
    want = "x: cannot write plugin.js: '\239\191\189' is not valid UTF-8, which it must be",
  },
  {
    name = "raw in place of the value: the error names the value as given",
    adapter = "x",
    file = "settings.json",
    value = { bash = "'caf\233'" },
    opts = { raw = { "caf\233" }, must = "a JSON file" },
    want = "x: cannot write settings.json: 'caf\239\191\189' is not valid UTF-8, which a JSON file must be",
  },
  {
    name = "raw in place of the value: a bad value is not looked at",
    adapter = "x",
    file = "settings.json",
    value = { bash = "\255" },
    opts = { raw = { "\254" } },
    want = "x: cannot write settings.json: '\239\191\189' is not valid UTF-8, which it must be",
  },
}

for _, case in ipairs(json_errors) do
  T["json()"]["throws: " .. case.name] = function()
    -- At level 0: the message has no position before it.
    local ok, err = pcall(agents().json, case.adapter, case.file, case.value, case.opts)
    eq({ ok, err }, { false, case.want })
  end
end

T["parse_version()"] = MiniTest.new_set()

local parse_version_cases = {
  { name = "a plain version", output = "1.10.0\n", want = "1.10.0" },
  { name = "after a prefix", output = "agent-cli 3.10.2\n", want = "3.10.2" },
  { name = "a v before it", output = "agent v0.84.4\n", want = "0.84.4" },
  { name = "a trailing dot", output = "Agent CLI 1.0.114.\n", want = "1.0.114" },
  { name = "a prerelease", output = "agent 2.0.0-beta.3+build.7\n", want = "2.0.0-beta.3+build.7" },
  { name = "colour codes", output = "\27[1magent\27[0m \27[32m1.2.3\27[0m\27]0;title\7\n", want = "1.2.3" },
  { name = "no number: the first non-blank line", output = "\n  \n  dev build  \nmore\n", want = "dev build" },
  { name = "nothing", output = "", want = nil },
  { name = "blank lines only", output = " \n\t\n", want = nil },
}

for _, case in ipairs(parse_version_cases) do
  T["parse_version()"][case.name] = function()
    eq(agents().parse_version(case.output), case.want)
  end
end

-- The first line that is only a version, after the prefix, wins over a notice before it.
local version_line_cases = {
  { name = "past an older notice", output = "Update available: node 0.5.1\n1.10.0\n", want = "1.10.0" },
  { name = "past a newer notice", output = "Now using node v22.1.0\n1.10.0\n", want = "1.10.0" },
  {
    name = "after the prefix",
    output = "Update available: node 0.5.1\nAgent CLI 1.0.114\n",
    prefix = "Agent CLI ",
    want = "1.0.114",
  },
  {
    name = "the prefix, a v and a trailing dot",
    output = "Now using node v22.1.0\nAgent CLI v1.0.114.\nRun 'agent version' to check for updates.\n",
    prefix = "Agent CLI ",
    want = "1.0.114",
  },
  {
    name = "a prerelease",
    output = "Update available: node 0.5.1\nagent 2.0.0-beta.3+build.7\n",
    prefix = "agent ",
    want = "2.0.0-beta.3+build.7",
  },
  {
    name = "CRLF",
    output = "Update available: node 0.5.1\r\n  agent 3.10.2  \r\n",
    prefix = "agent ",
    want = "3.10.2",
  },
  {
    name = "colour codes",
    output = "Update available: node 0.5.1\n\27[1magent\27[0m \27[32m1.2.3\27[0m\n",
    prefix = "agent ",
    want = "1.2.3",
  },
  {
    name = "the first of two version lines",
    output = "notice\n1.2.3\nagent 4.5.6\n",
    prefix = "agent ",
    want = "1.2.3",
  },
  {
    name = "another prefix is no version line: the first number",
    output = "Update available: node 0.5.1\nother 1.10.0\n",
    prefix = "agent ",
    want = "0.5.1",
  },
  {
    name = "no version-only line: the first number",
    output = "Update available: node 0.5.1\nagent 1.10.0 (build 7)\n",
    prefix = "agent ",
    want = "0.5.1",
  },
  {
    name = "no number at all: the first line",
    output = "\nUpdate available\ndev build\n",
    prefix = "agent ",
    want = "Update available",
  },
}

for _, case in ipairs(version_line_cases) do
  T["parse_version()"]["a version line: " .. case.name] = function()
    eq(agents().parse_version(case.output, case.prefix), case.want)
  end
end

-- A line around the version: a table with a prefix, a suffix or both (both literal).
local version_around_cases = {
  {
    name = "a suffix alone",
    output = "Update available: node 0.5.1\n2.1.200 (Claude Code)\n",
    line = { suffix = " (Claude Code)" },
    want = "2.1.200",
  },
  {
    name = "a suffix alone, past a newer notice",
    output = "Now using node v22.1.0\n  2.1.78 (Claude Code)  \r\n",
    line = { suffix = " (Claude Code)" },
    want = "2.1.78",
  },
  {
    name = "a prefix and a suffix",
    output = "Update available: node 0.5.1\nagent v1.2.3 (build)\n",
    line = { prefix = "agent ", suffix = " (build)" },
    want = "1.2.3",
  },
  {
    name = "another remark: the first number",
    output = "Update available: node 0.5.1\n2.1.200 (built with node 22.1.0)\n",
    line = { suffix = " (Claude Code)" },
    want = "0.5.1",
  },
  {
    name = "a table without a suffix is the prefix",
    output = "Update available: node 0.5.1\nagent 3.10.2\n",
    line = { prefix = "agent " },
    want = "3.10.2",
  },
  {
    name = "a table without a suffix: a suffix is no version line",
    output = "Update available: node 0.5.1\n2.1.200 (Claude Code)\n",
    line = {},
    want = "0.5.1",
  },
}

for _, case in ipairs(version_around_cases) do
  T["parse_version()"]["around the version: " .. case.name] = function()
    eq(agents().parse_version(case.output, case.line), case.want)
  end
end

T["version_at_least()"] = MiniTest.new_set()

local version_at_least_cases = {
  { name = "before", output = "agent 1.0.20\n", want = false },
  { name = "a prerelease of it is before", output = "agent 1.0.21-rc.1\n", want = false },
  { name = "equal", output = "agent 1.0.21\n", want = true },
  { name = "after", output = "agent v1.1.0.\n", want = true },
  { name = "unknown", output = nil, want = true },
  { name = "not parseable", output = "dev build\n", want = true },
  { name = "nothing printed", output = "", want = true },
}

for _, case in ipairs(version_at_least_cases) do
  T["version_at_least()"][case.name] = function()
    eq(agents().version_at_least(case.output, "1.0.21"), case.want)
  end
end

T["version_at_least()"]["reads the version past a notice, after the prefix"] = function()
  local output = "Update available: node 0.5.1\nagent 1.0.21\n"
  eq(agents().version_at_least(output, "1.0.21", "agent "), true)
  eq(agents().version_at_least("Now using node v22.1.0\nagent 1.0.20\n", "1.0.21", "agent "), false)
end

T["version_at_least()"]["passes the line around the version on"] = function()
  local line = { suffix = " (Claude Code)" }
  eq(agents().version_at_least("Update available: node 0.5.1\n2.1.78 (Claude Code)\n", "2.1.78", line), true)
  eq(agents().version_at_least("Now using node v22.1.0\n2.1.77 (Claude Code)\n", "2.1.78", line), false)
end

T["drop_flags()"] = MiniTest.new_set()

local DROP_FLAGS = { ["-c"] = "switch", ["--continue"] = "switch", ["-r"] = "optional", ["--resume"] = "optional" }
DROP_FLAGS["--session-id"] = "value"

local drop_flags_cases = {
  { name = "keeps other words", words = { "--model", "x", "--verbose" }, want = { "--model", "x", "--verbose" } },
  { name = "drops a switch", words = { "-c", "--model", "x", "--continue" }, want = { "--model", "x" } },
  { name = "drops a value flag and its value", words = { "--session-id", "abc", "-v" }, want = { "-v" } },
  { name = "a value flag takes a word with a dash", words = { "--session-id", "-v", "x" }, want = { "x" } },
  { name = "a value flag at the end", words = { "-v", "--session-id" }, want = { "-v" } },
  { name = "an optional value is taken", words = { "--resume", "abc", "-v" }, want = { "-v" } },
  { name = "an optional value is not a flag", words = { "-r", "--model", "x" }, want = { "--model", "x" } },
  { name = "an optional flag at the end", words = { "-v", "--resume" }, want = { "-v" } },
  { name = "drops a long flag's = form", words = { "--resume=abc", "--session-id=x", "-v" }, want = { "-v" } },
  { name = "drops a switch's = form", words = { "--continue=true", "-v" }, want = { "-v" } },
  {
    name = "keeps another flag's = form",
    words = { "--model=x", "--resumes=y" },
    want = { "--model=x", "--resumes=y" },
  },
  { name = "keeps a short flag with its value", words = { "-rabc" }, want = { "-rabc" } },
  { name = "keeps everything from --", words = { "-c", "--", "-c", "--resume" }, want = { "--", "-c", "--resume" } },
  { name = "nothing", words = {}, want = {} },
}

for _, case in ipairs(drop_flags_cases) do
  T["drop_flags()"][case.name] = function()
    local words = vim.deepcopy(case.words)
    eq(agents().drop_flags(words, DROP_FLAGS), case.want)
    eq(words, case.words)
  end
end

T["insert_flags()"] = MiniTest.new_set({
  parametrize = {
    { "at the end without --", { "-v", "x" }, { "-v", "x", "--r", "1" } },
    { "before the first --", { "-v", "--", "x", "--" }, { "-v", "--r", "1", "--", "x", "--" } },
    { "-- first", { "--", "-c" }, { "--r", "1", "--", "-c" } },
    { "nothing", {}, { "--r", "1" } },
  },
})

T["insert_flags()"]["works"] = function(_, words, want)
  local given = vim.deepcopy(words)
  eq(agents().insert_flags(given, { "--r", "1" }), want)
  eq(given, words)
end

return T
