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

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local claude, child = e.new_set({ claude = true })
T["Claude Code"] = claude

local HEADING = "Editor context for the placeholders in the user's prompt (from duet):"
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
  eq(context, HEADING .. "\n\nthis: src/main.lua:L12")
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
      "this: src/main.lua:L12",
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
      additionalContext = HEADING .. "\n\nthis: src/main.lua:L12",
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

return T
