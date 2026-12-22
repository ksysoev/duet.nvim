-- Acceptance tests of placeholders typed in the agent's own prompt (issue #798): `:Duet` starts
-- Claude Code (the Claude-like fake) with `--settings <run dir>/settings.json`, whose synchronous
-- UserPromptSubmit hook runs duet's hook bridge `prompt_context`. The case is Claude: it runs the
-- hook's command as Claude runs it (`sh -c`, with the agent's environment), with Claude's input on
-- stdin, and reads the hook's answer, `hookSpecificOutput.additionalContext`, which holds the
-- sections `get_context` gives for the placeholders typed.
--
-- Criterion 9 (the real `claude` answers about the line without a get_context call) needs the
-- real CLI: see "Manual E2E" in the PR.
--
-- Issue #799: an agent without the prompt hook (Copilot CLI, the Copilot-like fake; Kiro CLI)
-- gets a line of the system prompt that names the registered placeholders and asks it to call
-- `get_context`, which takes every registered name, a user provider's too. The real `kiro-cli`
-- calling `get_context` for `{this}` needs the real CLI: see "Manual E2E" in the PR.
--
-- Issue #802: pi (the pi-like fake) runs the prompt hook from duet's extension, on
-- `before_agent_start`, with duet's payload on stdin; its answer is the message the extension
-- injects. The real `pi` answering about the line without a get_context call: "Manual E2E" in the PR.
--
-- Issue #803: opencode v2 (the opencode-like fake, printing a v2 version) runs the hook through
-- duet's plugin, which registers opencode's session hook `prompt`; v1 gets the get_context line.
-- The real `opencode` answering about the line without a get_context call needs the real CLI:
-- see "Manual E2E" in the PR.
--
-- Issue #800: the placeholders typed in a duet agent terminal are highlighted with
-- `DuetPlaceholder` on the lines its window shows (the generic fake: `fake> ` and the input).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local h = dofile("tests/helpers.lua")

local T = MiniTest.new_set()

local claude, child = e.new_set({ claude = true })
T["Claude Code"] = claude

local HEADING =
  "Editor context for the placeholders in the user's prompt (from duet; it is current, so they need no `get_context` call):"
local NONE = { code = 0, stdout = "", stderr = "" }

---Run the agent's prompt hook (UserPromptSubmit) with `prompt` typed, as Claude does.
---@param prompt any
---@param fields? table more of the payload
---@return { code: integer, stdout: string, stderr: string }
local function submit(prompt, fields)
  return e.claude_hook(child, "UserPromptSubmit", vim.tbl_extend("force", { prompt = prompt }, fields or {}), nil, {
    hook = "prompt_context",
  })
end

---The context a hook's answer adds, after checking that it is Claude's UserPromptSubmit answer.
---@param result { code: integer, stdout: string, stderr: string }
---@return string
local function added(result)
  eq({ result.code, result.stderr }, { 0, "" })
  local out = vim.json.decode(result.stdout).hookSpecificOutput
  eq(out.hookEventName, "UserPromptSubmit")
  return out.additionalContext
end

---What `get_context` gives for `names` now in the child, through the tool's renderer.
---@param names string[]
---@return string
local function get_context(names)
  return child.lua("return require('duet.tools.get_context').render(..., vim.fn.getcwd())", { names })
end

-- Criterion 1
claude["{this} adds the cursor line of the code window, as get_context gives it"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "12G")
  e.open_claude(child)
  local context = added(submit("what does {this} do?"))
  eq(context, HEADING .. "\n\nthis:\nsrc/main.lua:L12\n```lua\nline 12\n```")
  eq(context, HEADING .. "\n\n" .. get_context({ "this" }))
end

-- Criterion 2
claude["{selection} adds the last selection made in the code window"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "5G", "V", "2j", "<Esc>", "12G")
  e.open_claude(child)
  eq(
    added(submit("explain {selection}")),
    HEADING .. "\n\nselection:\nsrc/main.lua:L5-L7\n```lua\nline 5\nline 6\nline 7\n```"
  )
end

-- Criterion 3
claude["each registered placeholder adds one section, in the prompt's order; others add none"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "5G", "V", "2j", "<Esc>", "12G")
  e.open_claude(child)
  eq(
    added(submit("{this} and {selection} and {this} and {foo}")),
    table.concat({
      HEADING,
      "this:\nsrc/main.lua:L12\n```lua\nline 12\n```",
      "selection:\nsrc/main.lua:L5-L7\n```lua\nline 5\nline 6\nline 7\n```",
    }, "\n\n")
  )
end

-- Criterion 4
claude["{selection} without a selection adds selection: (none)"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.open_claude(child)
  eq(added(submit("explain {selection}")), HEADING .. "\n\nselection: (none)")
end

-- Criterion 5
claude["a provider added with duet.context.register() resolves when typed"] = function()
  child.lua([[require("duet.context").register("branch", function()
    return { text = "main" }
  end)]])
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  eq(added(submit("which {branch} am I on?")), HEADING .. "\n\nbranch: main")
end

-- Criterion 6
claude["a prompt with no placeholder, or only unknown ones, adds nothing"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  eq(submit("what does this do?"), NONE)
  eq(submit("a table { x = 1 } and {foo}"), NONE)
  eq(submit(""), NONE)
end

-- Criterion 7
claude["placeholders.enabled = false gives no prompt hook; the status hook stays"] = function()
  child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { placeholders = { enabled = false } }))
  ]])
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  assert(at >= 0, "no --settings")
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks
  eq(#hooks.UserPromptSubmit, 1)
  local entry = hooks.UserPromptSubmit[1].hooks[1]
  eq({ vim.endswith(entry.command, " status"), entry.async }, { true, true })
  for event, entries in pairs(hooks) do
    for _, each in ipairs(entries) do
      eq({ event, vim.endswith(each.hooks[1].command, " prompt_context") }, { event, false })
    end
  end
end

-- Criterion 8
claude["a malformed payload exits 0 with no output"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  -- A prompt that is not a string, with a placeholder elsewhere in the payload.
  eq(submit(5, { note = "{this}" }), NONE)
  -- Not a JSON object, and not JSON.
  eq(e.claude_hook(child, "UserPromptSubmit", nil, nil, { hook = "prompt_context", input = "[1, 2, {this}]" }), NONE)
  eq(e.claude_hook(child, "UserPromptSubmit", nil, nil, { hook = "prompt_context", input = "{this} {" }), NONE)
end

-- Fail open: the hook of a session duet does not know adds nothing.
claude["a session duet does not know adds nothing"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  local result = e.claude_hook(child, "UserPromptSubmit", { prompt = "what does {this} do?" }, "no-such-session", {
    hook = "prompt_context",
  })
  eq(result, NONE)
end

-- #799, criterion 2: the line is for agents without the prompt hook.
claude["Claude Code's system prompt has no line on fetching placeholders"] = function()
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--append-system-prompt")
  assert(at >= 0, "no --append-system-prompt")
  eq(args[at + 2]:find("open_file", 1, true) ~= nil, true)
  eq(args[at + 2]:find("placeholders", 1, true), nil)
end

-- #799: a Claude Code that cannot run duet's hooks (the user's args pass --settings) gets the line.
claude["Claude Code with the user's --settings gets the line instead of the prompt hook"] = function()
  child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { agents = { claude = { args = { "--settings", "mine.json" } } } }))
  ]])
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--append-system-prompt")
  assert(at >= 0, "no --append-system-prompt")
  eq(args[at + 2]:find("call `get_context` with `include`", 1, true) ~= nil, true)
end

-- The prompt hook comes after the status one under UserPromptSubmit, and Claude waits for it.
claude["the prompt hook is a synchronous UserPromptSubmit hook after the status one"] = function()
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks
  local first, second = hooks.UserPromptSubmit[1].hooks[1], hooks.UserPromptSubmit[2].hooks[1]
  eq({ vim.endswith(first.command, " status"), first.async }, { true, true })
  eq({ vim.endswith(second.command, " prompt_context"), second.async, second.timeout }, { true, nil, 5 })
end

-- #801: Codex (the Codex-like fake) runs the prompt hook too: `-c hooks.UserPromptSubmit=[…]`
-- holds the status hook's group, then the prompt hook's. The case runs its command as Codex runs
-- it (`sh -c`, Codex's input on stdin) and reads Codex's answer,
-- `hookSpecificOutput.additionalContext`. Criterion 4 (the real `codex` answers about the line
-- without a get_context call) needs the real CLI: see "Manual E2E" in the PR.
local codex, codex_child = e.new_set({ codex = true })
T["Codex"] = codex

---Run Codex's prompt hook (UserPromptSubmit) with `prompt` typed, as Codex does.
---@param prompt any
---@param fields? table more of the payload
---@return { code: integer, stdout: string, stderr: string }
local function codex_submit(prompt, fields)
  return e.codex_hook(
    codex_child,
    "UserPromptSubmit",
    vim.tbl_extend("force", { prompt = prompt }, fields or {}),
    { hook = "prompt_context" }
  )
end

-- #801, criterion 1
codex["the prompt hook is a synchronous UserPromptSubmit hook after the status one"] = function()
  e.open_codex(codex_child)
  local handlers = e.codex_hooks(codex_child, "UserPromptSubmit")
  eq(#handlers, 2)
  eq({ vim.endswith(handlers[1].command, " status"), handlers[1].async }, { true, true })
  eq(
    { vim.endswith(handlers[2].command, " prompt_context"), handlers[2].async, handlers[2].timeout },
    { true, false, 5 }
  )
end

-- #801, criterion 1
codex["placeholders.enabled = false gives no prompt hook; the status hook stays"] = function()
  codex_child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { placeholders = { enabled = false } }))
  ]])
  e.open_codex(codex_child)
  local handlers = e.codex_hooks(codex_child, "UserPromptSubmit")
  eq(#handlers, 1)
  eq({ vim.endswith(handlers[1].command, " status"), handlers[1].async }, { true, true })
  for _, word in ipairs(e.wait_for_info(codex_child).args) do
    eq(word:find("prompt_context", 1, true), nil)
  end
end

-- #801, criterion 2
codex["{this} adds the cursor line of the code window, in Codex's format"] = function()
  e.edit(codex_child, "src/main.lua", e.numbered(20))
  e.type(codex_child, "12G")
  e.open_codex(codex_child)
  local result = codex_submit("what does {this} do?")
  eq({ result.code, result.stderr }, { 0, "" })
  eq(vim.json.decode(result.stdout), {
    hookSpecificOutput = {
      hookEventName = "UserPromptSubmit",
      additionalContext = HEADING .. "\n\nthis:\nsrc/main.lua:L12\n```lua\nline 12\n```",
    },
  })
end

-- #801: a prompt with no registered placeholder, a sub-agent's prompt and a malformed payload add
-- nothing.
codex["no placeholder, a sub-agent's prompt or a malformed payload adds nothing"] = function()
  e.edit(codex_child, "src/main.lua", e.numbered(3))
  e.open_codex(codex_child)
  eq(codex_submit("what does this do?"), NONE)
  eq(codex_submit("a table { x = 1 } and {foo}"), NONE)
  eq(codex_submit("what does {this} do?", { agent_id = "019b-sub" }), NONE)
  eq(codex_submit(5, { note = "{this}" }), NONE)
  local bad = e.codex_hook(codex_child, "UserPromptSubmit", nil, { hook = "prompt_context", input = "{this} {" })
  eq(bad, NONE)
end

-- #801, criterion 3
codex["a Codex session has no get_context line on placeholders"] = function()
  e.open_codex(codex_child)
  local args = e.wait_for_info(codex_child).args
  local prompt
  for i, word in ipairs(args) do
    if args[i - 1] == "-c" and vim.startswith(word, "developer_instructions=") then
      prompt = word
    end
  end
  assert(prompt, "no developer_instructions")
  eq(prompt:find("open_file", 1, true) ~= nil, true)
  eq(prompt:find("call `get_context` with `include`", 1, true), nil)
end

-- #801: a Codex whose args turn its hooks off runs no prompt hook, and gets the line instead.
codex["a Codex with its hooks off gets the line instead of the prompt hook"] = function()
  codex_child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    local args = { "--disable", "hooks" }
    require("duet").setup(vim.tbl_deep_extend("force", opts, { agents = { codex = { args = args } } }))
  ]])
  e.open_codex(codex_child)
  local args = e.wait_for_info(codex_child).args
  local prompt
  for i, word in ipairs(args) do
    eq(word:find("prompt_context", 1, true), nil)
    if args[i - 1] == "-c" and vim.startswith(word, "developer_instructions=") then
      prompt = word
    end
  end
  assert(prompt, "no developer_instructions")
  eq(prompt:find("call `get_context` with `include`", 1, true) ~= nil, true)
end

-- #801: a Codex before 0.150.0 runs none of duet's hooks: it gets the line instead.
local old_codex, old_codex_child =
  e.new_set({ codex = true, agent_env = { FAKE_AGENT_VERSION_LINE = "codex-cli 0.149.0" } })
T["Codex before 0.150.0"] = old_codex

old_codex["gets the line instead of the prompt hook"] = function()
  e.open_codex(old_codex_child)
  local args = e.wait_for_info(old_codex_child).args
  local prompt
  for i, word in ipairs(args) do
    eq(word:find("prompt_context", 1, true), nil)
    if args[i - 1] == "-c" and vim.startswith(word, "developer_instructions=") then
      prompt = word
    end
  end
  assert(prompt, "no developer_instructions")
  eq(prompt:find("call `get_context` with `include`", 1, true) ~= nil, true)
end

local copilot, copilot_child = e.new_set()
T["Copilot CLI"] = copilot

-- The user's own provider, registered before the session starts.
local TICKET = [[
  require("duet.context").register("ticket", function()
    return { text = "T-42", data = { id = "T-42" } }
  end)
]]

---Set duet up with copilot as the agent, its `cmd` the fake agent's in its Copilot-like mode,
---and `config` over that; start `:Duet` and give the session and the info the agent wrote.
---@param config? table
---@return duet.e2e.Session session
---@return table info
local function open_copilot(config)
  local env = {
    FAKE_AGENT_MODE = "copilot",
    FAKE_AGENT_RECORD = e.record_path(copilot_child),
    FAKE_AGENT_EVENTS = e.events_path(copilot_child),
    FAKE_AGENT_INFO = e.info_path(copilot_child),
    FAKE_AGENT_PROMPTS = e.prompts_path(copilot_child),
    FAKE_AGENT_VERSION_LINE = "GitHub Copilot CLI 1.0.127.",
  }
  copilot_child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "copilot",
      agents = { copilot = { cmd = cmd, env = env } },
    }, config))
  ]],
    { env, config or vim.empty_dict() }
  )
  e.cmd(copilot_child, "Duet")
  local session = assert(e.session(copilot_child))
  eq(session.agent, "copilot")
  return session, e.wait_for_info(copilot_child)
end

---The system prompt duet gave the Copilot session: its instructions file in the run dir.
---@param session duet.e2e.Session
---@return string
local function instructions(session)
  local path = session.run_dir .. "/instructions/.github/instructions/duet.instructions.md"
  return table.concat(vim.fn.readfile(path), "\n")
end

-- #799, criterion 1
copilot["the system prompt asks to fetch the typed placeholders with get_context, naming them all"] = function()
  copilot_child.lua(TICKET)
  local session = open_copilot()
  local prompt = instructions(session)
  eq(prompt:find("call `get_context` with `include`", 1, true) ~= nil, true)
  local names = copilot_child.lua_get([[require("duet.context").names()]])
  eq(vim.list_contains(names, "ticket"), true)
  for _, name in ipairs(names) do
    eq({ name, prompt:find("`{" .. name .. "}`", 1, true) ~= nil }, { name, true })
  end
end

-- #799, criterion 3
copilot["placeholders.enabled = false: no line on placeholders"] = function()
  local session = open_copilot({ placeholders = { enabled = false } })
  local prompt = instructions(session)
  eq(prompt:find("open_file", 1, true) ~= nil, true)
  eq(prompt:find("placeholders", 1, true), nil)
end

-- #799, criterion 4: through the bridge duet gave the agent.
copilot["get_context with include holding a user provider returns its section"] = function()
  copilot_child.lua(TICKET)
  local _, info = open_copilot()
  local path = assert(info.args[vim.fn.index(info.args, "--additional-mcp-config") + 2], "no MCP config"):sub(2)
  local server = vim.json.decode(table.concat(vim.fn.readfile(path), "\n")).mcpServers.duet
  local bridge = e.start_bridge(copilot_child, {
    command = vim.list_extend({ server.command }, server.args),
    address = server.env.NVIM,
    session = server.env.DUET_SESSION,
    env = server.env,
  })
  bridge:initialize()
  bridge:request(1, "tools/call", { name = "get_context", arguments = { include = { "ticket" } } })
  local result = bridge:wait_response(1).result
  eq(result.isError, false)
  eq(result.content[1].text, "ticket: T-42")
end

-- pi (#802) ---------------------------------------------------------------------------------

local pi, pi_child = e.new_set()
T["pi"] = pi

---Set duet up with pi as the agent, its `cmd` the fake agent's in its pi-like mode, and `config`
---over that; start `:Duet` and give the session, the extension's source and the info the agent wrote.
---@param config? table
---@return duet.e2e.Session session
---@return string source
---@return table info
local function open_pi(config)
  local env = {
    FAKE_AGENT_MODE = "pi",
    FAKE_AGENT_RECORD = e.record_path(pi_child),
    FAKE_AGENT_EVENTS = e.events_path(pi_child),
    FAKE_AGENT_INFO = e.info_path(pi_child),
    FAKE_AGENT_PROMPTS = e.prompts_path(pi_child),
  }
  pi_child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "pi",
      agents = { pi = { cmd = cmd, env = env } },
    }, config))
  ]],
    { env, config or vim.empty_dict() }
  )
  e.cmd(pi_child, "Duet")
  local session = assert(e.session(pi_child))
  eq(session.agent, "pi")
  local info = e.wait_for_info(pi_child)
  local source = table.concat(vim.fn.readfile(session.run_dir .. "/pi/duet.ts"), "\n")
  return session, source, info
end

---The prompt hooks of the extension (its `const prompt_hooks = <json>;` line), nil without one.
---@param source string
---@return table|nil
local function prompt_hooks(source)
  local value = source:match("\nconst prompt_hooks = ([^\n]*);\n")
  return value and vim.json.decode(value)
end

---The agent's environment the extension's hook commands inherit.
---@param info table
---@return table<string, string>
local function pi_env(info)
  return { NVIM = info.env.NVIM, DUET_SESSION = info.env.DUET_SESSION, DUET_LUA_DIR = info.env.DUET_LUA_DIR }
end

-- Criterion 1
pi["with placeholders.enabled the extension runs the prompt hook on before_agent_start"] = function()
  local _, source = open_pi()
  local hooks = assert(prompt_hooks(source), "no prompt hooks")
  eq(#hooks, 1)
  eq({ hooks[1].event, vim.endswith(hooks[1].command[#hooks[1].command], "prompt_context") }, {
    "before_agent_start",
    true,
  })
  eq(hooks[1].timeout_ms, 5000)
  eq(source:find("pi.on(hook.event, prompt_handler(hook));", 1, true) ~= nil, true)
end

-- Criterion 1
pi["placeholders.enabled = false: the extension has no prompt hook; the status hooks stay"] = function()
  local _, source = open_pi({ placeholders = { enabled = false } })
  eq(prompt_hooks(source), nil)
  eq(source:find("prompt_handler", 1, true), nil)
  eq(source:find("\nconst hooks = ", 1, true) ~= nil, true)
end

-- Criterion 2: the hook command, run as the extension runs it (duet's payload on stdin).
pi["the prompt hook answers the {this} section as the message the extension injects"] = function()
  e.edit(pi_child, "src/main.lua", e.numbered(20))
  e.type(pi_child, "12G")
  local _, source, info = open_pi()
  local hook = assert(prompt_hooks(source))[1]
  local payload = { hook_event_name = "before_agent_start", session_id = "pi-1", prompt = "what does {this} do?" }
  local run = e.start_hook(pi_child, nil, vim.json.encode(payload), { command = hook.command, env = pi_env(info) })
  eq(run:wait_exit(), 0)
  eq(run.stderr, "")
  local message = vim.json.decode(run.stdout).message
  local context = pi_child.lua("return require('duet.tools.get_context').render(..., vim.fn.getcwd())", { { "this" } })
  eq(message, { customType = "duet", content = HEADING .. "\n\n" .. context, display = false })
  eq(context, "this:\nsrc/main.lua:L12\n```lua\nline 12\n```")
end

-- Criterion 2, through the extension itself (Node): its handler returns that message.
pi["the extension's before_agent_start handler returns the hook's message (node)"] = function()
  if vim.fn.executable("node") ~= 1 then
    MiniTest.skip("node is not executable")
  end
  e.edit(pi_child, "src/main.lua", e.numbered(20))
  e.type(pi_child, "5G")
  local session, _, info = open_pi()
  local dir = h.tmp_dir()
  local runner = dir .. "/runner.mjs"
  vim.fn.writefile({
    "const mod = await import(process.argv[2]);",
    "const handlers = {};",
    "mod.default({ on: (name, fn) => (handlers[name] ??= []).push(fn), registerMcpServer: () => {} });",
    "const ctx = { sessionManager: { getSessionId: () => 'pi-1' } };",
    "const event = { type: 'before_agent_start', messageType: 'user', prompt: 'what does {this} do?' };",
    "console.log(JSON.stringify(await handlers.before_agent_start[0](event, ctx)));",
  }, runner)
  -- Node loads the extension as an ES module: give it a .mjs name.
  local ext = dir .. "/duet.mjs"
  vim.fn.writefile(vim.fn.readfile(session.run_dir .. "/pi/duet.ts"), ext)
  local result = vim.system({ "node", runner, ext }, { text = true, env = pi_env(info) }):wait(h.timeout(20000))
  eq({ result.code, result.stderr }, { 0, "" })
  eq(vim.json.decode(result.stdout), {
    message = {
      customType = "duet",
      content = HEADING .. "\n\nthis:\nsrc/main.lua:L5\n```lua\nline 5\n```",
      display = false,
    },
  })
end

-- Criterion 4
pi["pi's system prompt has no line on fetching placeholders"] = function()
  local session = open_pi()
  local prompt = table.concat(vim.fn.readfile(session.run_dir .. "/system-prompt.md"), "\n")
  eq(prompt:find("open_file", 1, true) ~= nil, true)
  eq(prompt:find("placeholders", 1, true), nil)
end

-- opencode (#803) -------------------------------------------------------------------------
-- opencode v2 runs the hook through duet's plugin (`plugins/duet-nvim-status/index.js` in the run
-- dir), which registers opencode's session hook `prompt` and appends the hook's answer to the
-- prompt's text; v1, or a version duet cannot read, gets the get_context line instead. The fake
-- prints the version for `--version` (FAKE_AGENT_VERSION_LINE).

local opencode, opencode_child = e.new_set()
T["opencode"] = opencode

local V2 = "opencode v2.6.7"
local GET_CONTEXT_LINE = "call `get_context` with `include`"

---Set duet up with opencode as the agent, its `cmd` the fake agent's in its opencode-like mode
---printing `version`, and `config` over that; start `:Duet` and give the session and the info the
---agent wrote.
---@param version string
---@param config? table
---@return duet.e2e.Session session
---@return table info
local function open_opencode(version, config)
  local env = {
    FAKE_AGENT_MODE = "opencode",
    FAKE_AGENT_RECORD = e.record_path(opencode_child),
    FAKE_AGENT_EVENTS = e.events_path(opencode_child),
    FAKE_AGENT_INFO = e.info_path(opencode_child),
    FAKE_AGENT_VERSION_LINE = version,
  }
  opencode_child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "opencode",
      agents = { opencode = { cmd = cmd, env = env } },
    }, config))
  ]],
    { env, config or vim.empty_dict() }
  )
  e.cmd(opencode_child, "Duet")
  local session = assert(e.session(opencode_child))
  eq(session.agent, "opencode")
  return session, e.wait_for_info(opencode_child)
end

---The source of v2's plugin in the session's run dir.
---@param session duet.e2e.Session
---@return string
local function v2_plugin(session)
  return table.concat(vim.fn.readfile(session.run_dir .. "/plugins/duet-nvim-status/index.js"), "\n")
end

---The system prompt duet gave the opencode session: its file in the run dir.
---@param session duet.e2e.Session
---@return string
local function opencode_prompt(session)
  return table.concat(vim.fn.readfile(session.run_dir .. "/system-prompt.md"), "\n")
end

local REGISTER = 'ctx.session.hook("prompt", (event) => onPrompt(ctx, event))'

-- #803, criterion 1
opencode["opencode v2's plugin registers the prompt hook"] = function()
  local session = open_opencode(V2)
  local source = v2_plugin(session)
  eq(source:find(REGISTER, 1, true) ~= nil, true)
  local command = vim.json.decode((assert(source:match("\nconst promptCommand = (%b[]);\n"), "no prompt command")))
  eq({ command[2], command[#command] }, { "-l", "prompt_context" })
end

-- #803, criterion 1
opencode["placeholders.enabled = false: opencode v2's plugin registers no prompt hook"] = function()
  local session = open_opencode(V2, { placeholders = { enabled = false } })
  local source = v2_plugin(session)
  -- The plugin still reports the status.
  eq(source:find("ctx.event.subscribe", 1, true) ~= nil, true)
  eq(source:find("ctx.session.hook", 1, true), nil)
  eq(source:find("promptCommand", 1, true), nil)
end

---What `get_context` gives for `names` now in the opencode child, through the tool's renderer.
---@param names string[]
---@return string
local function opencode_get_context(names)
  return opencode_child.lua("return require('duet.tools.get_context').render(..., vim.fn.getcwd())", { names })
end

-- #803, criterion 2
opencode["opencode v2's prompt hook answers {this} as get_context gives it, which the plugin appends"] = function()
  e.edit(opencode_child, "src/main.lua", e.numbered(20))
  e.type(opencode_child, "12G")
  local session, info = open_opencode(V2)
  local source = v2_plugin(session)
  local command = vim.json.decode((assert(source:match("\nconst promptCommand = (%b[]);\n"), "no prompt command")))
  local env = { NVIM = info.env.NVIM, DUET_SESSION = info.env.DUET_SESSION, DUET_LUA_DIR = info.env.DUET_LUA_DIR }
  ---Run the hook as the plugin does: its command, the agent's env, the plugin's payload.
  local function run(text)
    local payload = { sessionID = "ses_1", messageID = "msg_1", prompt = { text = text } }
    local hook = e.start_hook(opencode_child, nil, vim.json.encode(payload), { command = command, env = env })
    local code = hook:wait_exit()
    return { code = code, stdout = hook.stdout, stderr = hook.stderr }
  end
  local context = HEADING .. "\n\nthis:\nsrc/main.lua:L12\n```lua\nline 12\n```"
  eq(context, HEADING .. "\n\n" .. opencode_get_context({ "this" }))
  eq(run("what does {this} do?"), { code = 0, stdout = context, stderr = "" })
  -- No placeholder: nothing.
  eq(run("what does this do?"), NONE)

  -- The plugin itself, under node, with opencode's `ctx` faked: the text it leaves in the prompt.
  if vim.fn.executable("node") == 0 then
    return
  end
  local dir = h.tmp_dir()
  local driver = dir .. "/drive.mjs"
  vim.fn.writefile({
    "const { default: plugin } = await import(" .. vim.json.encode(
      vim.uri_from_fname(session.run_dir .. "/plugins/duet-nvim-status/index.js")
    ) .. ");",
    "let onPrompt;",
    "const subscribe = ({ signal }) => ({ [Symbol.asyncIterator]: () => ({",
    '  next: () => new Promise((r) => signal.addEventListener("abort", () => r({ done: true }))) }) });',
    "const hook = async (name, cb) => ((onPrompt = cb), { dispose() {} });",
    "const get = async () => ({});",
    "const cleanup = await plugin.setup({ event: { subscribe }, session: { hook, get } });",
    'const event = { sessionID: "ses_1", messageID: "msg_1", prompt: { text: "what does {this} do?" } };',
    "await onPrompt(event);",
    "cleanup();",
    "process.stdout.write(event.prompt.text);",
  }, driver)
  local result = vim
    .system({ "node", driver }, { text = true, env = vim.tbl_extend("force", h.isolated_env(dir), env) })
    :wait(h.timeout(15000))
  eq({ result.code, result.stdout, result.stderr }, { 0, "what does {this} do?\n\n" .. context, "" })
end

-- #803, criterion 3
opencode["opencode v1 gets the get_context line in its system prompt, and no prompt hook"] = function()
  local session = open_opencode("1.19.6")
  local prompt = opencode_prompt(session)
  eq(prompt:find("open_file", 1, true) ~= nil, true)
  eq(prompt:find(GET_CONTEXT_LINE, 1, true) ~= nil, true)
  local source = table.concat(vim.fn.readfile(session.run_dir .. "/plugin/duet-nvim-status.js"), "\n")
  eq(source:find("prompt_context", 1, true), nil)
end

-- #803, criterion 3
opencode["opencode v2's system prompt has no line on fetching placeholders"] = function()
  local prompt = opencode_prompt(open_opencode(V2))
  eq(prompt:find("open_file", 1, true) ~= nil, true)
  eq(prompt:find("placeholders", 1, true), nil)
end

-- #803, criterion 3
opencode["an opencode whose version duet cannot read gets the get_context line"] = function()
  local session = open_opencode("garbage")
  eq(opencode_prompt(session):find(GET_CONTEXT_LINE, 1, true) ~= nil, true)
end

-- Highlighting (#800) ---------------------------------------------------------------------

local highlight, highlight_child = e.new_set()
T["highlight"] = highlight

---The `DuetPlaceholder` marks in `buf` (default: the session's terminal), as
---`{ row, start col, end col }` (0-based, end exclusive), sorted.
---@param buf? integer
---@return integer[][]
local function marks(buf)
  return highlight_child.lua_get(
    [[(function(buf)
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_create_namespace("duet.placeholders"), 0, -1, { details = true })) do
        assert(m[4].hl_group == "DuetPlaceholder", m[4].hl_group)
        out[#out + 1] = { m[2], m[3], m[4].end_col }
      end
      table.sort(out, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
      return out
    end)(...)]],
    { buf or e.session(highlight_child).buf }
  )
end

---The 0-based row of the terminal's last line that starts with `prefix`.
---@param prefix string
---@return integer
local function row_of(prefix)
  local lines = e.terminal_lines(highlight_child)
  for i = #lines, 1, -1 do
    if vim.startswith(lines[i], prefix) then
      return i - 1
    end
  end
  error(("no row starts with '%s' in:\n%s"):format(prefix, table.concat(lines, "\n")))
end

---Wait until the marks are `want` (a function of nothing, read after the wait); fails with
---the marks seen.
---@param want fun(): integer[][]
local function wait_marks(want)
  local seen
  h.wait(function()
    seen = marks()
    return vim.deep_equal(seen, want())
  end)
  eq(seen, want())
end

-- #800, criterion 1
highlight["fix {this} typed at the prompt: {this} gets DuetPlaceholder"] = function()
  e.open_agent(highlight_child, "hello")
  e.type(highlight_child, "fix {this}")
  e.wait_for_terminal(highlight_child, "fake> fix {this}")
  local s = #"fake> fix "
  wait_marks(function()
    return { { row_of("fake> fix"), s, s + #"{this}" } }
  end)
  eq(highlight_child.lua_get("vim.api.nvim_get_hl(0, { name = 'DuetPlaceholder' }).link"), "Special")
end

-- #800, criterion 2
highlight["an unregistered {foo} is highlighted once it is registered"] = function()
  e.open_agent(highlight_child, "hello")
  e.type(highlight_child, "fix {foo} and {file}")
  e.wait_for_terminal(highlight_child, "fake> fix {foo} and {file}")
  local file = #"fake> fix {foo} and "
  wait_marks(function()
    return { { row_of("fake> fix"), file, file + #"{file}" } }
  end)
  highlight_child.lua("require('duet.context').register('foo', function() return 'FOO' end)")
  -- The next pass: a key typed in the terminal.
  e.type(highlight_child, " ")
  e.wait_for_terminal(highlight_child, "fake> fix {foo} and {file} ")
  local foo = #"fake> fix "
  wait_marks(function()
    local row = row_of("fake> fix")
    return { { row, foo, foo + #"{foo}" }, { row, file, file + #"{file}" } }
  end)
end

-- #800, criterion 3
highlight["scrolled back, the placeholders in the history are highlighted"] = function()
  local lines = {}
  for i = 1, 100 do
    lines[i] = ("line %d: {file}"):format(i)
  end
  e.open_agent(highlight_child, table.concat(lines, "\n"))
  e.wait_for_terminal(highlight_child, "line 100: {file}")
  local s = #"line 1: "
  -- The window shows the end of the output: the last line is highlighted, line 1 is not (a
  -- pass that ran while the output was printed may have marked it, until the next pass).
  local top, bottom = row_of("line 1:"), row_of("line 100:")
  local function marked(row)
    return vim.tbl_contains(marks(), function(m)
      return m[1] == row
    end, { predicate = true })
  end
  h.wait(function()
    return marked(bottom) and not marked(top)
  end)
  eq({ marked(bottom), marked(top) }, { true, false })
  e.normal_mode(highlight_child)
  e.type(highlight_child, "gg")
  local want = { top, s, s + #"{file}" }
  h.wait(function()
    return vim.deep_equal(marks()[1], want)
  end)
  eq(marks()[1], want)
  -- The window's lines only: the last line printed is no longer shown.
  eq(marked(bottom), false)
end

-- #800, criterion 4
highlight["placeholders.enabled = false by setup() clears the highlights"] = function()
  e.open_agent(highlight_child, "hello")
  e.type(highlight_child, "fix {this}")
  e.wait_for_terminal(highlight_child, "fake> fix {this}")
  h.wait(function()
    return #marks() > 0
  end)
  eq(#marks(), 1)
  e.setup(highlight_child, { placeholders = { enabled = false } })
  e.type(highlight_child, " {file}")
  e.wait_for_terminal(highlight_child, "fake> fix {this} {file}")
  wait_marks(function()
    return {}
  end)
  -- And none come back: a pass would have run within a few `links.debounce_ms` (100 ms).
  e.type(highlight_child, " {selection}")
  e.wait_for_terminal(highlight_child, "{selection}")
  eq(
    h.wait(function()
      return #marks() > 0
    end, 500),
    false
  )
end

-- #800, criterion 5
highlight["a terminal that is not duet's gets no highlights"] = function()
  e.open_agent(highlight_child, "hello {this}")
  h.wait(function()
    return #marks() > 0
  end)
  eq(#marks(), 1)
  local buf = highlight_child.lua_get([[(function()
    vim.cmd("tabnew")
    vim.fn.jobstart({ "sh", "-c", "echo 'fix {this}'; sleep 30" }, { term = true })
    return vim.api.nvim_get_current_buf()
  end)()]])
  h.wait(function()
    return vim.tbl_contains(highlight_child.api.nvim_buf_get_lines(buf, 0, -1, false), "fix {this}")
  end)
  eq(highlight_child.api.nvim_buf_get_lines(buf, 0, 1, false), { "fix {this}" })
  eq(
    h.wait(function()
      return #marks(buf) > 0
    end, 500),
    false
  )
end

return T
