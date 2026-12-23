---@brief Agent adapter registry and user overrides.
--- Adapters describe how to launch an agent CLI and what it supports. The core only talks
--- to adapters, and branches on `capabilities`, never on the agent's name. Built-in
--- adapters load lazily the first time `get()` asks for them. See |duet-agents|.

local M = {}

---@class duet.LaunchSpec
---@field cwd string working directory of the agent
---@field session_id string duet session id
---@field run_dir string absolute per-session directory; every file in the plan must live in it
---@field mcp? { name: string, command: string[], env: table<string, string> } bridge server to attach
---@field hooks? duet.HookSpec[] hook commands the agent should run, each on one of its events
---@field system_prompt? string text added to the agent's system prompt
---@field skills? duet.LaunchSkill[] skills the agent loads for this session (duet.launch.register_skill())
---@field tool_timeout_ms? integer how long the agent waits for a tool call
---@field version? string what `cmd` plus the adapter's `version_args` printed, trimmed (duet.launch.agent_version());
---  nil without `version_args` or a bridge, or when the CLI has not said it (within a second at the first
---  session of a root; a later answer comes to the next session there)
---@field fork? string start with a copy of this conversation of the agent (an id its read_conversation() gave),
---  which goes on undisturbed in its own session; only with `capabilities.fork`
---@field read_only? boolean start unable to change files with the agent's own tools, whatever the user's
---  settings, `args` or env allow: its edit tools refused on every path the CLI has, over the user's `args`
---  (less those of them that conflict); the tools kept listed where the CLI can, so a fork reuses the
---  original's prompt cache. Only with `capabilities.read_only`
---@field side? boolean a side session (duet.terminal.start_side()): it starts a new conversation, or
---  `fork`'s copy, never one the user's `args` pick, so the adapter leaves its CLI's flags that open,
---  continue or pick a conversation, or set the new one's id, out of `args` (M.drop_flags()), whether
---  it forks or not; for every agent, no capability needed
---@field resume? string the conversation (an id its read_conversation() gave, one with a turn) of the
---  session this one restarts (duet.Session:restart()): when the user's `args` carry the CLI's flag
---  that continues the most recent conversation (which may be a review's side conversation), the
---  adapter leaves that flag out and resumes this one by id in its place; without such a flag,
---  `args` stay as they are. Only with `capabilities.resume`; never set with `fork` or `side`
---@field config? any what the adapter's `read_config(cwd)` returned for this session; nil without
---  `read_config`, when it returned nil or when it threw

---A skill given to the agent: its instructions, which the agent loads when a request matches the
---description.
---@class duet.LaunchSkill
---@field name string 1 to 64 bytes: words of `a-z` and `0-9` joined by single `-`
---@field description string when the agent should use it
---@field content string its instructions (markdown)

---A hook the session offers its agent (duet.LaunchOpts.hooks, built by duet.launch.options()).
---@class duet.HookOffer
---@field name string the duet hook (duet.broker.register_hook()), e.g. "plan_review"
---@field command string[] argv of the hook command (duet.launch.hook_command())
---@field timeout_s? integer how long the agent waits for the hook, in seconds
---@field async? boolean the hook may run in the background: the agent does not wait for it. An
---  agent with no background hooks (Copilot) runs it in the foreground, waiting at most `timeout_s`

---An agent event that runs a duet hook: an entry of the adapter's `hook_events[name]`.
---@class duet.HookEvent
---@field event string the agent's event, e.g. Claude Code's "PreToolUse"
---@field matcher? string the agent's matcher for that event, e.g. "ExitPlanMode"

---A hook in the launch spec: one per offered hook and event of the adapter's `hook_events` that runs it.
---@class duet.HookSpec
---@field name string the duet hook
---@field event string the agent's event
---@field matcher? string the agent's matcher for that event
---@field command string[] argv of the hook command
---@field timeout_s? integer how long the agent waits for the hook, in seconds
---@field async? boolean the hook may run in the background: the agent does not wait for it. An
---  agent with no background hooks (Copilot) runs it in the foreground, waiting at most `timeout_s`

---@class duet.LaunchFile
---@field path string absolute path inside `spec.run_dir`
---@field content string

---A directory of the run dir that mirrors another directory through symlinks: the core creates
---`path` (mode 0700) and links each entry of `source` in it (`path/<name>` → `source/<name>`),
---except a name `path` already holds (a file of the plan, a directory of the plan's `dirs`, a
---directory a file or an earlier mirror made), after it has written the plan's files, so no file
---of the plan is written through a link.
---A missing `source`, or one that is not a directory, links nothing. The links are the only way
---a plan reaches outside the run dir: what the agent writes through them lands in the files they
---point to. Removing the run dir removes the links, never what they point to.
---@class duet.LaunchMirror
---@field path string absolute path of a directory inside `spec.run_dir`
---@field source string absolute path of the directory whose entries are linked

---@class duet.LaunchPlan
---@field argv string[]
---@field env? table<string, string|vim.NIL> environment for the agent, over the editor's; `vim.NIL`
---  unsets a variable the agent would inherit. Missing means none
---@field files? duet.LaunchFile[] written by the core (mode 0600) before spawning; missing means none
---@field mirrors? duet.LaunchMirror[] directories of links the core makes after the files, in order;
---  missing means none
---@field dirs? string[] absolute paths of empty directories inside `spec.run_dir` that the core
---  makes (mode 0700) before the files, where a mirror would otherwise link the source's entry of
---  that name (an agent that refuses a link there). Missing means none
---@field skills_off? string why the agent takes none of `spec.skills` (e.g. its version is unknown): duet.launch
---  logs it (the adapter does not), and the session records no skills, so duet's MCP prompts of those names stay
---  listed. Missing: it takes them all
---@field fork_off? string why the agent was not given `spec.fork` (e.g. its version has no fork): the session
---  starts fresh, its `forked_from` nil. Missing: it was

---@class duet.Capabilities
---@field mcp boolean the agent can attach duet's MCP server
---@field plan_hook boolean the agent can run a hook before it leaves plan mode
---@field question_hook? boolean the agent can run a hook before its own question tool asks the user, and take
---  the answers from it (the hook `ask_user`, answered in duet's question popup). Requires read_questions and
---  question_answer. Missing: the agent asks with the MCP tool ask_user, or its own dialog
---@field system_prompt boolean the agent accepts extra system prompt text
---@field skills? boolean the agent loads skills given for one session (`spec.skills`)
---@field status? duet.StatusEvent[] the status events the agent reports through the duet hook `status`
---  (see |duet-status|): a non-empty list. Missing: none, only the session's lifecycle states
---@field screen_busy? boolean the adapter's read_screen reports `busy` on a ready screen (it shows when
---  the agent works), so duet can end a busy or needs-you status the screen no longer shows (|duet-status|).
---  Requires read_screen
---@field status_trust? boolean the agent runs the hooks of its busy only once the user trusts them, while its
---  done always comes (Codex: its hooks, and its `notify`): until a busy arrives in a session, a send through
---  duet makes it busy (|duet-status|)
---@field fork? boolean the agent can start with a copy of one of its conversations, also while that one runs
---  a tool (`spec.fork`). Requires read_conversation, which gives duet the id. Missing: a side session that
---  would be a copy starts fresh
---@field resume? boolean on a restart, the agent can resume one of its conversations by id in place of
---  the user's flag that continues the most recent one (`spec.resume`). Requires read_conversation,
---  which gives duet the id. Missing: a restart keeps the user's `args` as they are
---@field read_only? boolean the agent can start with its own tools barred from changing files
---  (`spec.read_only`); its shell may still do so. Missing: only its instructions say not to
---@field prompt_hook? boolean the agent can run a synchronous hook when the user submits a prompt, whose
---  answer adds context to it (|duet-context-typed|). Requires read_prompt, prompt_context and
---  `hook_events.prompt_context`

---A status event an agent reports (its adapter's read_status): it took a prompt (`busy`), ended its
---turn (`done`), asks the user something (`needs_you`) or waits for a prompt (`idle`).
---@alias duet.StatusEvent "busy"|"done"|"needs_you"|"idle"

---@class duet.Agent
---@field name string
---@field cmd string[] command line, before any arguments duet adds
---@field args? string[] extra arguments, after `cmd` (from `agents.<name>.args`)
---@field env? table<string, string> extra environment (from `agents.<name>.env`)
---@field capabilities duet.Capabilities
---@field version_args? string[] arguments that make `cmd` print its version (e.g. `{ "--version" }`): duet
---  runs it in the session's root before the first session there, once per editor for a command, env and root,
---  and gives the output as `spec.version`
---@field hook_events? table<string, duet.HookEvent[]> for each duet hook the agent can run, the agent's
---  events that run it. `plan_review` is required with `capabilities.plan_hook`, `ask_user` with
---  `capabilities.question_hook`, `status` with `capabilities.status`, `prompt_context` with
---  `capabilities.prompt_hook`
---@field launch fun(self: duet.Agent, spec: duet.LaunchSpec): duet.LaunchPlan pure: no I/O
---@field read_config? fun(self: duet.Agent, cwd: string): any, string[]|nil reads what `launch` needs
---  from the user's own files (only files: no processes; quick, synchronous), once per session start,
---  in the session's root `cwd`: a value for `spec.config` (nil: none) and warnings, each one line
---  that duet shows the user (duet.launch.options()); never a throw for the user's content (a problem in it is a
---  warning). Called under pcall: a throw is a warning, no config
---@field read_screen? fun(self: duet.Agent, lines: string[]): duet.ScreenState the TUI's state on its screen.
---  Without it, the agent is ready once its start-up output has gone quiet (see duet.Session:read)
---@field format_ref? fun(self: duet.Agent, path: string, range?: integer[]): string file reference
---@field submit_text? fun(self: duet.Agent, text: string): string the text to paste before Enter, so the
---  TUI takes Enter as submit (Claude Code: no `\` at the end)
---@field health? fun(self: duet.Agent) extra :checkhealth reports (vim.health.*)
---@field read_plan? fun(self: duet.Agent, payload: any): duet.HookPlan|nil, string|nil pure: the plan in
---  the payload of the hook `plan_review`, or nil and why ("plan: …"). Required with `capabilities.plan_hook`
---@field plan_decision? fun(self: duet.Agent, decision?: "allow"|"deny", reason?: string, payload?: any): duet.broker.HookResult
---  pure: the hook `plan_review`'s result for the agent: allow or deny with `reason`, or no decision for nil;
---  `payload` is the hook's input (as read_plan got it). Required with `capabilities.plan_hook`
---@field read_questions? fun(self: duet.Agent, payload: any): table|nil, string|nil pure: the questions in the
---  payload of the hook `ask_user`, in the MCP tool ask_user's input shape (`{ questions = { { question, header,
---  options = { { label, description? } }, multi_select? } } }`, which duet.ask.model.parse() checks), or nil
---  and why ("ask: …"). Required with `capabilities.question_hook`
---@field question_answer? fun(self: duet.Agent, answers?: table<string, string>, reason?: string, payload?: any): duet.broker.HookResult
---  pure: the hook `ask_user`'s result for the agent: `answers` (each question's text, as read_questions gave
---  it, to its answer's text) answer the question; without them, `reason` refuses it (the user dismissed it);
---  neither is no decision (the agent asks in its own dialog). `payload` is the hook's input. Required with
---  `capabilities.question_hook`
---@field read_prompt? fun(self: duet.Agent, payload: any): string|nil, string|nil pure: the prompt as the
---  user typed it in a payload of the hook `prompt_context`, or nil and why ("prompt: …"). Required with
---  `capabilities.prompt_hook`
---@field prompt_context? fun(self: duet.Agent, text: string, payload?: any): duet.broker.HookResult pure: the
---  hook `prompt_context`'s result for the agent, adding `text` as context to the prompt; `payload` is the
---  hook's input (as read_prompt got it). Required with `capabilities.prompt_hook`
---@field read_status? fun(self: duet.Agent, payload: any): duet.StatusEvent|nil, string|nil pure: the
---  status event in a payload of the hook `status`, or nil and why ("status: …"). Required with
---  `capabilities.status`
---@field hook_off? fun(self: duet.Agent, name: string, version?: string): string|false|nil pure: why this
---  instance (its `cmd`, `args` and `env` as the user set them, and `version`, what its CLI printed for
---  `version_args` when duet knows it) cannot run the duet hook `name`, nil or false when it can. duet then
---  does not offer that hook (duet.launch.spec())
---@field read_conversation? fun(self: duet.Agent, payload: any): string|nil, boolean|nil pure: the agent's
---  conversation id in a payload of the hook `status`, nil when it has none; and true when the payload says
---  that the conversation has had no turn yet, so there is nothing to fork, false when it says it has had
---  one, nil when this payload says nothing about it (duet keeps what it knew of that id). Required with
---  `capabilities.fork`
---@field read_turn? fun(self: duet.Agent, payload: any): string|nil pure: the turn a payload of the hook
---  `status` belongs to, nil when it has none: an agent that reports a turn's end twice (Codex's Stop hook
---  and its `notify`) gives both the same turn, and duet.status takes one done per turn

---The plan in a hook's payload, as the adapter's read_plan finds it: its text, or a file that holds it
---(absolute, or relative to the session's root), which duet reads.
---@class duet.HookPlan
---@field text? string
---@field path? string

---What the adapter's read_screen tells from the terminal's screen.
---@class duet.ScreenState
---@field ready boolean the TUI accepts input: its input prompt is on screen, not a dialog
---@field input? string the text typed in the input box, without its chrome (prompt character, margins,
---  indents): "" when the box is empty or shows its placeholder; nil if none (or the adapter can't read
---  it). A send waits for it to change, and a submitting send for it to be empty
---  (duet.send.box.holds_text)
---@field reason? string why it is not ready, for the log and the error of a send that times out
---@field busy? boolean the agent shows it works (a spinner, a hint to interrupt it): true; the screen shows
---  it does not: false; nil when the adapter can't tell. Read with `capabilities.screen_busy` only

---Whether an agent's CLI is signed in, as a built-in adapter's health() reports it: the
---vim.health function to call (`level`), its message and its advice.
---@class duet.agents.AuthReport
---@field level "ok"|"warn"|"info"
---@field message string
---@field advice? string[]

---Built-in adapters, loaded on first use.
---@type table<string, string>
local builtin = {
  claude = "duet.agents.claude",
  codex = "duet.agents.codex",
  copilot = "duet.agents.copilot",
  kiro = "duet.agents.kiro",
  opencode = "duet.agents.opencode",
  pi = "duet.agents.pi",
}

---@type table<string, duet.Agent>
local registry = {}

local function is_string_list(v)
  if type(v) ~= "table" or not vim.islist(v) then
    return false
  end
  for _, item in ipairs(v) do
    if type(item) ~= "string" then
      return false
    end
  end
  return true
end

---Whether `v` is a valid `hook_events`: a table of duet hook names to lists of duet.HookEvent.
---@param v any
---@return boolean
local function is_hook_events(v)
  if type(v) ~= "table" then
    return false
  end
  for name, events in pairs(v) do
    if type(name) ~= "string" or type(events) ~= "table" or not vim.islist(events) then
      return false
    end
    for _, ev in ipairs(events) do
      if type(ev) ~= "table" or type(ev.event) ~= "string" or ev.event == "" then
        return false
      end
      if ev.matcher ~= nil and type(ev.matcher) ~= "string" then
        return false
      end
    end
  end
  return true
end

-- The status events an agent may report (duet.StatusEvent).
local STATUS_EVENTS = { busy = true, done = true, needs_you = true, idle = true }

---Whether `v` is a valid `capabilities.status`: a non-empty list of known status events.
---@param v any
---@return boolean
local function is_status_list(v)
  if type(v) ~= "table" or not vim.islist(v) or #v == 0 then
    return false
  end
  for _, event in ipairs(v) do
    if not STATUS_EVENTS[event] then
      return false
    end
  end
  return true
end

---Register an adapter, replacing any adapter with the same name (built-ins included).
---Throws on a malformed adapter: that is a programmer error. An adapter with `is_ready` or
---`read_input` (removed: `read_screen` reads both) is one, and so is one with `capabilities.plan_hook`
---but without `read_plan`, `plan_decision` and the events that run the hook (`hook_events.plan_review`),
---one with `capabilities.question_hook` but without `read_questions`, `question_answer` and the events
---that run the hook `ask_user` (`hook_events.ask_user`),
---one whose `capabilities.prompt_hook` is not a boolean, or is true without `read_prompt`,
---`prompt_context` and the events that run the hook (`hook_events.prompt_context`),
---one whose `capabilities.status` is not a non-empty list of status events, one with it but
---without `read_status` and the events that run the hook `status` (`hook_events.status`), and one
---whose `capabilities.screen_busy` is not a boolean, or is true without `read_screen`, and one whose
---`capabilities.status_trust`, `capabilities.fork`, `capabilities.resume` or `capabilities.read_only`
---is not a boolean, or whose `capabilities.fork` or `capabilities.resume` is true without
---`read_conversation`; a malformed
---`hook_events`, and a `hook_off`, `read_conversation` or `read_turn` that is not a function, are too.
---@param adapter duet.Agent
function M.register(adapter)
  vim.validate("adapter", adapter, "table")
  vim.validate("adapter.name", adapter.name, "string")
  vim.validate("adapter.cmd", adapter.cmd, function(v)
    return is_string_list(v) and #v > 0
  end, "non-empty list of strings")
  vim.validate("adapter.capabilities", adapter.capabilities, "table")
  vim.validate("adapter.launch", adapter.launch, "function")
  vim.validate("adapter.read_screen", adapter.read_screen, "function", true)
  vim.validate("adapter.format_ref", adapter.format_ref, "function", true)
  vim.validate("adapter.submit_text", adapter.submit_text, "function", true)
  vim.validate("adapter.health", adapter.health, "function", true)
  vim.validate("adapter.hook_off", adapter.hook_off, "function", true)
  vim.validate("adapter.read_conversation", adapter.read_conversation, "function", true)
  vim.validate("adapter.read_turn", adapter.read_turn, "function", true)
  vim.validate("adapter.read_config", adapter.read_config, "function", true)
  vim.validate("adapter.version_args", adapter.version_args, is_string_list, true, "list of strings")
  -- An agent that runs the plan hook must read its payload and answer it.
  -- Truthy, as duet.launch gates the hook.
  local plan_hook = not not adapter.capabilities.plan_hook
  vim.validate("adapter.read_plan", adapter.read_plan, "function", not plan_hook)
  vim.validate("adapter.plan_decision", adapter.plan_decision, "function", not plan_hook)
  vim.validate("adapter.hook_events", adapter.hook_events, is_hook_events, true, "table of duet hook names to events")
  if plan_hook then
    local events = (adapter.hook_events or {}).plan_review
    vim.validate("adapter.hook_events.plan_review", events, function(v)
      return type(v) == "table" and #v > 0
    end, "non-empty list of events")
  end
  -- So must an agent that runs the question hook.
  local question_hook = not not adapter.capabilities.question_hook
  vim.validate("adapter.read_questions", adapter.read_questions, "function", not question_hook)
  vim.validate("adapter.question_answer", adapter.question_answer, "function", not question_hook)
  if question_hook then
    vim.validate("adapter.hook_events.ask_user", (adapter.hook_events or {}).ask_user, function(v)
      return type(v) == "table" and #v > 0
    end, "non-empty list of events")
  end
  -- An agent that runs the prompt hook must read its payload and answer it.
  local prompt_hook = adapter.capabilities.prompt_hook
  vim.validate("adapter.capabilities.prompt_hook", prompt_hook, "boolean", true)
  vim.validate("adapter.read_prompt", adapter.read_prompt, "function", not prompt_hook)
  vim.validate("adapter.prompt_context", adapter.prompt_context, "function", not prompt_hook)
  if prompt_hook then
    vim.validate("adapter.hook_events.prompt_context", (adapter.hook_events or {}).prompt_context, function(v)
      return type(v) == "table" and #v > 0
    end, "non-empty list of events")
  end
  -- An agent that reports its status must read the hook's payload, and run the hook.
  local status = adapter.capabilities.status
  vim.validate("adapter.capabilities.status", status, is_status_list, true, "non-empty list of status events")
  vim.validate("adapter.read_status", adapter.read_status, "function", status == nil)
  if status ~= nil then
    vim.validate("adapter.hook_events.status", (adapter.hook_events or {}).status, function(v)
      return type(v) == "table" and #v > 0
    end, "non-empty list of events")
  end
  -- An agent whose screen shows that it works reads it with read_screen.
  local screen_busy = adapter.capabilities.screen_busy
  vim.validate("adapter.capabilities.screen_busy", screen_busy, "boolean", true)
  vim.validate("adapter.capabilities.status_trust", adapter.capabilities.status_trust, "boolean", true)
  if screen_busy and not adapter.read_screen then
    error(("agents: %s: capabilities.screen_busy needs read_screen"):format(adapter.name), 2)
  end
  vim.validate("adapter.capabilities.read_only", adapter.capabilities.read_only, "boolean", true)
  vim.validate("adapter.capabilities.fork", adapter.capabilities.fork, "boolean", true)
  -- What a fork is of comes from the hook `status`.
  if adapter.capabilities.fork and not adapter.read_conversation then
    error(("agents: %s: capabilities.fork needs read_conversation"):format(adapter.name), 2)
  end
  vim.validate("adapter.capabilities.resume", adapter.capabilities.resume, "boolean", true)
  -- So does the id a restart resumes.
  if adapter.capabilities.resume and not adapter.read_conversation then
    error(("agents: %s: capabilities.resume needs read_conversation"):format(adapter.name), 2)
  end
  if adapter.name == "" then
    error("agents: adapter name must not be empty", 2)
  end
  for _, field in ipairs({ "is_ready", "read_input" }) do
    if adapter[field] ~= nil then
      error(("agents: %s: %s is no longer supported: define read_screen instead"):format(adapter.name, field), 2)
    end
  end
  registry[adapter.name] = adapter
end

---Find the base adapter for `name`, loading a built-in on first use.
---@param name string
---@return duet.Agent|nil
---@return string|nil err
local function base(name)
  if registry[name] then
    return registry[name]
  end
  local module = builtin[name]
  if not module then
    return nil, ("agents: unknown agent '%s' (available: %s)"):format(name, table.concat(M.list(), ", "))
  end
  local ok, adapter = pcall(require, module)
  if not ok then
    return nil, ("agents: failed to load '%s': %s"):format(name, adapter)
  end
  M.register(adapter)
  return adapter
end

---Get an adapter with the user's overrides from `agents.<name>` applied.
---Each call returns a new instance built from the current config, so changing the
---instance does not affect the adapter or later calls.
---@param name? string agent name (default: the `agent` option)
---@return duet.Agent|nil agent
---@return string|nil err
function M.get(name)
  local config = require("duet.config").get()
  name = name or config.agent
  local adapter, err = base(name)
  if not adapter then
    return nil, err
  end
  local override = config.agents[name] or {}
  local agent = setmetatable({}, { __index = adapter })
  agent.cmd = vim.deepcopy(override.cmd or adapter.cmd)
  agent.args = vim.deepcopy(override.args or adapter.args or {})
  agent.env = vim.tbl_extend("force", vim.deepcopy(adapter.env or {}), vim.deepcopy(override.env or {}))
  agent.capabilities = vim.deepcopy(adapter.capabilities)
  return agent
end

---Names of all known adapters (built-in and registered), sorted.
---@return string[]
function M.list()
  local names = {}
  for name in pairs(builtin) do
    names[name] = true
  end
  for name in pairs(registry) do
    names[name] = true
  end
  local list = vim.tbl_keys(names)
  table.sort(list)
  return list
end

---Adapter names that start with `arglead`, for command completion.
---@param arglead string
---@return string[]
function M.complete_names(arglead)
  return vim.tbl_filter(function(name)
    return vim.startswith(name, arglead)
  end, M.list())
end

---Whether the agent's adapter reads its input box from the screen: it has `read_screen`.
---@param agent duet.Agent
---@return boolean
function M.reads_input(agent)
  return agent.read_screen ~= nil
end

---Whether the agent's adapter reports from the screen whether the agent works (duet.ScreenState's
---`busy`): `capabilities.screen_busy` and `read_screen`.
---@param agent duet.Agent
---@return boolean
function M.reads_busy(agent)
  return (agent.capabilities or {}).screen_busy == true and agent.read_screen ~= nil
end

---The text to paste before Enter submits it: the adapter's `submit_text` of `text`, or `text`
---for an adapter without it. One that fails, or returns no string or a blank one, leaves `text` as it is (the
---error is logged): the send goes on.
---@param agent duet.Agent
---@param text string sanitized text
---@return string
function M.submit_text(agent, text)
  if not agent.submit_text then
    return text
  end
  local ok, result = pcall(agent.submit_text, agent, text)
  if not ok then
    require("duet.log").error("agents: %s submit_text failed: %s", agent.name, result)
    return text
  elseif type(result) ~= "string" then
    require("duet.log").error("agents: %s submit_text returned %s, not a string", agent.name, type(result))
    return text
  elseif vim.trim(result) == "" then
    require("duet.log").error("agents: %s submit_text returned blank text", agent.name)
    return text
  end
  return result
end

---Read the agent's state from its terminal's screen: one `read_screen` call. An adapter
---without it is ready, with no input box.
---The result is normalised: `ready` is a boolean, `input` and `reason` strings or nil, `busy` a
---boolean or nil.
---@param agent duet.Agent
---@param lines string[] the terminal's screen (see duet.terminal.screen)
---@return duet.ScreenState|nil state
---@return string|nil err read_screen failed, or returned no table
function M.read_screen(agent, lines)
  if not agent.read_screen then
    return { ready = true }
  end
  local ok, result = pcall(agent.read_screen, agent, lines)
  if not ok then
    return nil, ("%s read_screen failed: %s"):format(agent.name, result)
  elseif type(result) ~= "table" then
    return nil, ("%s read_screen returned %s, not a table"):format(agent.name, type(result))
  end
  local ready = result.ready == true
  ---@type boolean|nil
  local busy
  if type(result.busy) == "boolean" then
    busy = result.busy
  end
  return {
    ready = ready,
    input = type(result.input) == "string" and result.input or nil,
    reason = not ready and type(result.reason) == "string" and result.reason or nil,
    busy = busy,
  }
end

---The plan in a payload of the hook `plan_review`: the adapter's `read_plan`. Fails for an adapter
---without it, one that fails or returns neither a non-blank `text` nor a non-empty `path`.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return duet.HookPlan|nil plan `{ text }` or `{ path }`
---@return string|nil err "plan: …"
function M.read_plan(agent, payload)
  if not agent.read_plan then
    return nil, ("plan: %s has no read_plan"):format(agent.name)
  end
  local ok, result, err = pcall(agent.read_plan, agent, payload)
  if not ok then
    return nil, ("plan: %s read_plan failed: %s"):format(agent.name, result)
  elseif result == nil then
    return nil, type(err) == "string" and err or ("plan: %s found no plan in the payload"):format(agent.name)
  elseif type(result) ~= "table" then
    return nil, ("plan: %s read_plan returned %s, not a table"):format(agent.name, type(result))
  elseif type(result.text) == "string" and vim.trim(result.text) ~= "" then
    return { text = result.text }
  elseif type(result.path) == "string" and result.path ~= "" then
    return { path = result.path }
  end
  return nil, ("plan: %s read_plan returned neither a text nor a path"):format(agent.name)
end

---A hook's answer from the adapter's function `fn`, called with `...`, checked: exit 0 and no output
---(the error is logged) for an adapter without it, one that fails or returns no hook result.
---@param agent duet.Agent
---@param fn "plan_decision"|"question_answer"|"prompt_context"
---@param ... any the function's arguments after the agent
---@return duet.broker.HookResult
local function hook_answer(agent, fn, ...)
  local none = { exit_code = 0 }
  if not agent[fn] then
    require("duet.log").error("agents: %s has no %s", agent.name, fn)
    return none
  end
  local ok, result = pcall(agent[fn], agent, ...)
  if not ok then
    require("duet.log").error("agents: %s %s failed: %s", agent.name, fn, result)
    return none
  end
  local code = type(result) == "table" and result.exit_code or nil
  if type(code) ~= "number" or code ~= math.floor(code) or code < 0 or code > 255 then
    require("duet.log").error("agents: %s %s returned no hook result", agent.name, fn)
    return none
  end
  local stdout = result.stdout ~= vim.NIL and result.stdout or nil
  if stdout ~= nil and type(stdout) ~= "string" then
    require("duet.log").error("agents: %s %s returned a stdout that is not a string", agent.name, fn)
    return none
  end
  return { exit_code = code, stdout = stdout }
end

---The result of the hook `plan_review` for the agent: the adapter's `plan_decision`. An adapter
---without it, one that fails or returns no hook result gives no decision: exit 0 and no output (the
---error is logged), as the hook fails open.
---@param agent duet.Agent
---@param decision? "allow"|"deny" nil for no decision
---@param reason? string
---@param payload? any the hook's input, for an adapter whose answer echoes it
---@return duet.broker.HookResult
function M.plan_decision(agent, decision, reason, payload)
  return hook_answer(agent, "plan_decision", decision, reason, payload)
end

---The questions in a payload of the hook `ask_user`: the adapter's `read_questions`, checked as
---the MCP tool ask_user's input is (duet.ask.model.parse()). Fails for an adapter without it, one
---that fails, finds none or returns questions duet cannot ask. With the questions, their texts as
---the adapter gave them (duet.ask.model.parse() normalises line ends), to key the answers by.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return duet.ask.Question[]|nil questions
---@return string|nil err "ask: …"
---@return string[]|nil texts each question's text, as the adapter gave it
function M.read_questions(agent, payload)
  if not agent.read_questions then
    return nil, ("ask: %s has no read_questions"):format(agent.name)
  end
  local ok, result, err = pcall(agent.read_questions, agent, payload)
  if not ok then
    return nil, ("ask: %s read_questions failed: %s"):format(agent.name, result)
  elseif result == nil then
    return nil, type(err) == "string" and err or ("ask: %s found no questions in the payload"):format(agent.name)
  elseif type(result) ~= "table" then
    return nil, ("ask: %s read_questions returned %s, not a table"):format(agent.name, type(result))
  end
  local questions, parse_err = require("duet.ask.model").parse("ask", result)
  if not questions then
    return nil, parse_err
  end
  local texts = {}
  for i, item in ipairs(result.questions) do
    texts[i] = item.question
  end
  return questions, nil, texts
end

---The result of the hook `ask_user` for the agent: the adapter's `question_answer`. An adapter
---without it, one that fails or returns no hook result gives no decision: exit 0 and no output (the
---error is logged), as the hook fails open.
---@param agent duet.Agent
---@param answers? table<string, string> each question's text to its answer's text; nil: not answered
---@param reason? string why it was not answered (dismissed); nil with no answers: no decision
---@param payload? any the hook's input, for an adapter whose answer echoes it
---@return duet.broker.HookResult
function M.question_answer(agent, answers, reason, payload)
  return hook_answer(agent, "question_answer", answers, reason, payload)
end

---The prompt in a payload of the hook `prompt_context`: the adapter's `read_prompt`. Fails for an
---adapter without it, one that fails or returns no string.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return string|nil text the prompt as the user typed it (may be empty)
---@return string|nil err "prompt: …"
function M.read_prompt(agent, payload)
  if not agent.read_prompt then
    return nil, ("prompt: %s has no read_prompt"):format(agent.name)
  end
  local ok, result, err = pcall(agent.read_prompt, agent, payload)
  if not ok then
    return nil, ("prompt: %s read_prompt failed: %s"):format(agent.name, result)
  elseif result == nil then
    return nil, type(err) == "string" and err or ("prompt: %s found no prompt in the payload"):format(agent.name)
  elseif type(result) ~= "string" then
    return nil, ("prompt: %s read_prompt returned %s, not a string"):format(agent.name, type(result))
  end
  return result
end

---The result of the hook `prompt_context` for the agent: the adapter's `prompt_context`, adding `text`
---as context to the prompt. An adapter without it, one that fails or returns no hook result adds
---nothing: exit 0 and no output (the error is logged), as the hook fails open. So does a result
---with another exit code than 0: the agent may take it as a refusal of the user's prompt.
---@param agent duet.Agent
---@param text string the context to add
---@param payload? any the hook's input, for an adapter whose answer echoes it
---@return duet.broker.HookResult
function M.prompt_context(agent, text, payload)
  local result = hook_answer(agent, "prompt_context", text, payload)
  if result.exit_code ~= 0 then
    require("duet.log").error("agents: %s prompt_context returned exit code %d, not 0", agent.name, result.exit_code)
    return { exit_code = 0 }
  end
  return result
end

---Whether the agent reports the status event `event` (its `capabilities.status` lists it).
---@param agent duet.Agent
---@param event string
---@return boolean
function M.reports(agent, event)
  return vim.list_contains((agent.capabilities or {}).status or {}, event)
end

---The status event in a payload of the hook `status`: the adapter's `read_status`. Fails for an
---adapter without it, one that fails, and an event its `capabilities.status` does not list.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return duet.StatusEvent|nil event
---@return string|nil err "status: …"
function M.read_status(agent, payload)
  if not agent.read_status then
    return nil, ("status: %s has no read_status"):format(agent.name)
  end
  local ok, result, err = pcall(agent.read_status, agent, payload)
  if not ok then
    return nil, ("status: %s read_status failed: %s"):format(agent.name, result)
  elseif result == nil then
    return nil, type(err) == "string" and err or ("status: %s found no status in the payload"):format(agent.name)
  elseif type(result) ~= "string" or not M.reports(agent, result) then
    return nil, ("status: %s read_status returned %s, which it does not report"):format(agent.name, vim.inspect(result))
  end
  return result
end

---Why the agent cannot run the duet hook `name`: the adapter's `hook_off`. Nil when it can (the
---adapter gives nil or false), and for an adapter without it; one that throws or gives another
---value than a string, nil or false is logged, and nil.
---@param agent duet.Agent
---@param name string the duet hook
---@param version? string what the agent's CLI printed for `version_args` (`spec.version`), when known
---@return string|nil reason
function M.hook_off(agent, name, version)
  if not agent.hook_off then
    return nil
  end
  local ok, result = pcall(agent.hook_off, agent, name, version)
  if not ok then
    require("duet.log").error("agents: %s hook_off failed: %s", agent.name, result)
    return nil
  elseif result == nil or result == false then
    return nil
  elseif type(result) ~= "string" then
    require("duet.log").error("agents: %s hook_off returned %s", agent.name, vim.inspect(result))
    return nil
  end
  return result
end

---The agent's conversation id in a payload of the hook `status`: the adapter's
---`read_conversation`. Nil for an adapter without it, one that throws (logged) and a value that
---is not a non-empty string.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return string|nil id
---@return boolean|nil empty with an id: whether the conversation has had no turn yet; nil when the
---  adapter gives nil, the payload saying nothing about it
function M.read_conversation(agent, payload)
  if not agent.read_conversation then
    return nil
  end
  local ok, result, empty = pcall(agent.read_conversation, agent, payload)
  if not ok then
    require("duet.log").error("agents: %s read_conversation failed: %s", agent.name, result)
    return nil
  end
  if type(result) ~= "string" or result == "" then
    return nil
  end
  if empty == nil then
    return result, nil
  end
  return result, empty == true
end

---The turn a payload of the hook `status` belongs to: the adapter's `read_turn`. Nil for an
---adapter without it, one that throws (logged) and a value that is not a non-empty string.
---@param agent duet.Agent
---@param payload any the hook's payload (decoded JSON; `vim.NIL` for null)
---@return string|nil turn
function M.read_turn(agent, payload)
  if not agent.read_turn then
    return nil
  end
  local ok, result = pcall(agent.read_turn, agent, payload)
  if not ok then
    require("duet.log").error("agents: %s read_turn failed: %s", agent.name, result)
    return nil
  end
  if type(result) ~= "string" or result == "" then
    return nil
  end
  return result
end

---Refuses a value duet is about to write as JSON when it holds a string that is not valid UTF-8,
---which JSON text must be: the value is never repaired (bridge/AGENTS.md, "JSON duet writes"). It
---throws (`error(msg, 0)`) `<subject>: '<the string, repaired>' is not valid UTF-8, which <tail> must be`.
---@param subject string what cannot be done, the error's first words
---@param value any
---@param tail string what must be valid UTF-8
local function check_utf8(subject, value, tail)
  local utf8 = require("duet.utf8")
  local bad = utf8.find_invalid(value)
  if bad then
    error(("%s: '%s' is not valid UTF-8, which %s must be"):format(subject, utf8.repair(bad), tail), 0)
  end
end

---The MCP config most agent CLIs read, for an adapter's `launch` to write in the run dir: one line
---of JSON, `{"mcpServers":{"<name>":{"type":"stdio","command":…,"args":[…],"env":{…}}}}`, of
---`spec.mcp` (duet's bridge). Pure. nil when the spec has no `mcp` (the adapter's capability is off,
---or duet found no bridge). Its values are paths and environment values that must stay byte-exact,
---so one that is not valid UTF-8 (which JSON text must be) throws (`error(msg, 0)`) rather than being
---repaired: duet.launch reports it, as it does any error of `launch`.
---@param spec duet.LaunchSpec
---@return string|nil json
function M.mcp_json(spec)
  vim.validate("spec", spec, "table")
  local mcp = spec.mcp
  if not mcp then
    return nil
  end
  check_utf8("cannot write the MCP config", mcp, "a JSON file")
  local env = mcp.env or {}
  return vim.json.encode({
    mcpServers = {
      [mcp.name] = {
        type = "stdio",
        command = mcp.command[1],
        args = vim.list_slice(mcp.command, 2),
        -- An object even when empty: `[]` is not one.
        env = next(env) == nil and vim.empty_dict() or env,
      },
    },
  })
end

---A YAML double-quoted scalar of `text` (valid UTF-8): `\` and `"` escaped, and the characters
---YAML does not print as they are as escapes: C0 controls and DEL as `\xNN`, C1 controls
---(U+0080 to U+009F) as `\uNNNN`, U+FFFE and U+FFFF as `\uFFFE`, `\uFFFF`.
---@param text string
---@return string
local function yaml_string(text)
  local escaped = text
    :gsub('[\\"]', "\\%0")
    :gsub("[%z\1-\31\127]", function(c)
      return ("\\x%02x"):format(c:byte())
    end)
    :gsub("\194([\128-\159])", function(c)
      return ("\\u%04X"):format(c:byte())
    end)
    :gsub("\239\191([\190\191])", function(c)
      return ("\\u%04X"):format(0xFFC0 + c:byte() - 128)
    end)
  return '"' .. escaped .. '"'
end

---The text of a skill's SKILL.md, the Agent Skills format Claude Code and GitHub Copilot CLI
---read from a plugin's `skills/<name>/SKILL.md`, and pi from a skill directory: YAML frontmatter with its `name` and `description`, then its
---content, ending with a newline. Pure. Text that is not valid UTF-8 throws (`error(msg, 0)`):
---`the skill's <field> is not valid UTF-8`, naming the field, not its text (the content can be
---long), for the adapter to say which file.
---@param skill duet.LaunchSkill
---@return string
function M.skill_md(skill)
  vim.validate("skill", skill, "table")
  local utf8 = require("duet.utf8")
  for _, field in ipairs({ "name", "description", "content" }) do
    if utf8.find_invalid(skill[field]) then
      error(("the skill's %s is not valid UTF-8"):format(field), 0)
    end
  end
  return table.concat({
    "---",
    "name: " .. yaml_string(skill.name),
    "description: " .. yaml_string(skill.description),
    "---",
    "",
    skill.content,
  }, "\n") .. (vim.endswith(skill.content, "\n") and "" or "\n")
end

---The text of a skill's SKILL.md (skill_md()), its error worded as an adapter's: on text that is
---not valid UTF-8 it throws (`error(msg, 0)`) `<adapter>: cannot write <dir>/<name>/SKILL.md:
---<reason>`, with the name repaired and skill_md()'s reason. Pure.
---@param adapter string the adapter's name, which the error starts with
---@param dir string the adapter's skills dir, relative to the run dir
---@param skill duet.LaunchSkill
---@return string
function M.skill_file(adapter, dir, skill)
  local ok, text = pcall(M.skill_md, skill)
  if not ok then
    local name = require("duet.utf8").repair(skill.name)
    error(("%s: cannot write %s/%s/SKILL.md: %s"):format(adapter, dir, name, tostring(text)), 0)
  end
  return text --[[@as string]]
end

---@class duet.agents.JsonOpts
---@field raw? any the values `value` is built from, checked instead of it (default `value`), so the
---  error names a value as the user gave it (a hook command before shell quoting)
---@field must? string what must be valid UTF-8, the error's last words (default "it")

---The JSON text of `value` for `file`, its error worded as an adapter's. Pure. Its strings are
---paths, commands and environment values that must stay byte-exact, so one that is not valid UTF-8
---(which JSON text must be) is refused rather than repaired: it throws (`error(msg, 0)`)
---`<adapter>: cannot write <file>: '<the string, repaired>' is not valid UTF-8, which <must> must
---be`, and duet.launch reports it.
---@param adapter string the adapter's name, which the error starts with
---@param file string the file it goes in, as the error names it
---@param value any
---@param opts? duet.agents.JsonOpts
---@return string
function M.json(adapter, file, value, opts)
  opts = opts or {}
  local checked = value
  if opts.raw ~= nil then
    checked = opts.raw
  end
  check_utf8(("%s: cannot write %s"):format(adapter, file), checked, opts.must or "it")
  return vim.json.encode(value)
end

---How drop_flags() reads a flag: `"switch"` takes no value, `"value"` takes the next word, `"optional"`
---the next word unless it starts with `-`.
---@alias duet.agents.FlagKind "switch"|"value"|"optional"

---`words` (the user's `args`) without the flags of `flags` and their values, the others in order:
---a flag's value is the next word (`"value"`; `"optional"`: unless it starts with `-`) or, for a
---long flag (`--name`), after `=` in the same word (`--name=value`, any kind). From a `--` on,
---every word is kept. A short flag with its value in the same word (`-rX`) is kept: CLIs read it
---in different ways; so is a group of short switches (`-cd`). It knows no other flag of the CLI,
---so a word given as another flag's value that is the name of one of `flags` is dropped too. Pure.
---@param words string[]
---@param flags table<string, duet.agents.FlagKind>
---@return string[]
function M.drop_flags(words, flags)
  vim.validate("words", words, "table")
  vim.validate("flags", flags, "table")
  local out = {}
  local i = 1
  while i <= #words do
    local word = words[i]
    local kind = flags[word]
    local long = word:match("^(%-%-[^=]+)=")
    if word == "--" then
      vim.list_extend(out, words, i)
      break
    elseif kind == "value" then
      i = i + 1
    elseif kind == "optional" then
      local value = words[i + 1]
      if value and not vim.startswith(value, "-") then
        i = i + 1
      end
    elseif not kind and not (long and flags[long]) then
      out[#out + 1] = word
    end
    i = i + 1
  end
  return out
end

---`words` (the user's `args`) with `flags` inserted before their first `--` (after which every
---word is positional), or at the end without one; a new list. Pure.
---@param words string[]
---@param flags string[]
---@return string[]
function M.insert_flags(words, flags)
  vim.validate("words", words, "table")
  vim.validate("flags", flags, "table")
  local dashes = (vim.iter(ipairs(words)):find(function(_, word)
    return word == "--"
  end)) or (#words + 1)
  local out = vim.list_slice(words, 1, dashes - 1)
  vim.list_extend(out, flags)
  return vim.list_extend(out, words, dashes)
end

-- A version: `1.2`, `1.2.3`, `1.2.3-beta.1+build.7`, a `v` before it, a dot after it (captured).
local VERSION = "v?(%d+%.%d+[%w%.%-+]*)"

---@class duet.agents.VersionLine what a CLI prints around its version on that line
---@field prefix? string e.g. `"codex-cli "`
---@field suffix? string e.g. `" (Claude Code)"`

---The version in what an agent CLI's `--version` printed (`agent 1.2.3.`), without escape
---sequences, a `v` before it or a dot after it: the first line that is only a version, after
---trimming it and dropping `line`'s literal prefix at its start and suffix at its end (so a notice
---printed before it, such as `Update available: node 0.5.1`, is passed over); else the first
---version number in it; else its first non-blank line; nil when it printed nothing. Pure.
---@param output string
---@param line? string|duet.agents.VersionLine what the CLI prints around its version on that
---line; a string is the prefix (e.g. `"agent "`)
---@return string|nil
function M.parse_version(output, line)
  local around = type(line) == "table" and line or { prefix = line }
  local prefix, suffix = around.prefix, around.suffix
  local text = output:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27%][^\7]*\7", "")
  local version
  for raw in text:gmatch("[^\r\n]+") do
    local trimmed = vim.trim(raw)
    if prefix and vim.startswith(trimmed, prefix) then
      trimmed = vim.trim(trimmed:sub(#prefix + 1))
    end
    if suffix and suffix ~= "" and vim.endswith(trimmed, suffix) then
      trimmed = vim.trim(trimmed:sub(1, #trimmed - #suffix))
    end
    version = trimmed:match("^" .. VERSION .. "$")
    if version then
      break
    end
  end
  version = version or text:match("%f[%w]" .. VERSION)
  if version then
    return (version:gsub("%.$", ""))
  end
  return require("duet.util").first_line(text)
end

---Whether the agent CLI whose `--version` printed `output` has a feature first released in
---`since`: not when its version (parse_version(), with `line`) parses and is before `since`; yes
---when `output` is nil (unknown) or the version does not parse. Pure.
---@param output string|nil what the CLI's `--version` printed (`spec.version`)
---@param since string the first release with the feature, e.g. "1.0.21"
---@param line? string|duet.agents.VersionLine parse_version()'s
---@return boolean
function M.version_at_least(output, since, line)
  if not output then
    return true
  end
  local parsed = vim.version.parse(M.parse_version(output, line) or "")
  return not parsed or not vim.version.lt(parsed, since)
end

local FEATURES = {
  { key = "mcp", desc = "agent → editor tools (MCP)" },
  { key = "plan_hook", desc = "plan review" },
  { key = "system_prompt", desc = "system prompt" },
  { key = "skills", desc = "skills" },
  { key = "status", desc = "agent status" },
  { key = "prompt_hook", desc = "typed placeholders (prompt hook)" },
}

-- How long the health check waits for `cmd` plus `version_args`, in milliseconds.
local HEALTH_VERSION_TIMEOUT_MS = 3000

---The advice of check_launch_version()'s warning about `miss`.
---@param miss duet.launch.VersionMiss
---@return string
local function version_advice(miss)
  if miss.pending then
    return "It is still answering: the next session there gets the version once it has"
  end
  if vim.startswith(miss.reason, "no answer") then
    return "A CLI slow on its first run (a cold npm shim, a version manager) does this: duet asks "
      .. "again after Neovim restarts"
  end
  return "duet keeps the failure until Neovim restarts, then asks again"
end

---Warn about each root where a session of `agent` started without its version (the launch's
---probe timed out, is still answering, or failed: duet.launch.version_misses()) while the CLI
---answers health's own probe there: those sessions lacked the parts that need the version. No
---warning when health's probe gets none either: the adapter's own check reports a CLI that does
---not answer.
---@param name string
---@param agent duet.Agent
local function check_launch_version(name, agent)
  local misses = require("duet.launch").version_misses(agent)
  if #misses == 0 then
    return
  end
  local argv = vim.list_extend(vim.deepcopy(agent.cmd), vim.deepcopy(agent.version_args or {}))
  local label = require("duet.util").shell_join(argv)
  for _, miss in ipairs(misses) do
    local ok, result = pcall(function()
      local opts = { text = true, env = agent.env, cwd = miss.cwd }
      return vim.system(argv, opts):wait(HEALTH_VERSION_TIMEOUT_MS) -- convention-ok: sync-wait: a health check, 3 s at most
    end)
    if ok and result and result.code == 0 and vim.trim(result.stdout or "") ~= "" then
      vim.health.warn(
        ("%s: no version from `%s` when a session started in %s (%s), though it answers now: "):format(
          name,
          label,
          miss.cwd,
          miss.reason
        ) .. "sessions started there lacked the parts that need the version",
        { version_advice(miss) }
      )
    end
  end
end

---Report one agent: its binary, its own checks and its capabilities.
---@param name string
---@param is_default boolean
local function check_agent(name, is_default)
  local agent, err = M.get(name)
  if not agent then
    -- An unknown default agent breaks :Duet; overrides for an unknown agent are only unused.
    local report = is_default and vim.health.error or vim.health.warn
    report(err --[[@as string]])
    return
  end
  local label = is_default and (name .. " (default)") or name
  local bin = agent.cmd[1]
  if vim.fn.executable(bin) == 1 then
    -- Show the resolved file, so a wrong binary earlier on PATH is easy to spot.
    vim.health.ok(("%s: `%s` → %s"):format(label, bin, vim.fn.exepath(bin)))
  elseif bin:find("/", 1, true) then
    vim.health.error(
      ("%s: `%s` is not an executable file"):format(label, bin),
      { ("Check `agents.%s.cmd`"):format(name) }
    )
    return
  else
    vim.health.error(
      ("%s: `%s` not found on PATH"):format(label, bin),
      { ("Install it, or set `agents.%s.cmd` to the full path"):format(name) }
    )
    return
  end
  if agent.health then
    local ok, msg = pcall(agent.health, agent)
    if not ok then
      vim.health.error(("%s: check failed: %s"):format(name, msg))
    end
  end
  check_launch_version(name, agent)
  local missing = {}
  for _, feature in ipairs(FEATURES) do
    if not agent.capabilities[feature.key] then
      missing[#missing + 1] = feature.desc
    end
  end
  if #missing > 0 then
    vim.health.info(("%s: not supported, so disabled: %s"):format(name, table.concat(missing, ", ")))
  end
end

---Report on the default agent and every agent configured under `agents`.
---Used by :checkhealth duet.
function M.health()
  local config = require("duet.config").get()
  local names = { config.agent }
  local configured = vim.tbl_keys(config.agents)
  table.sort(configured)
  for _, name in ipairs(configured) do
    if name ~= config.agent then
      names[#names + 1] = name
    end
  end
  for _, name in ipairs(names) do
    check_agent(name, name == config.agent)
  end
end

return M
