---@brief GitHub Copilot CLI adapter.
--- Maps a duet.LaunchSpec to Copilot CLI's command line and environment, with every file in the
--- session's run dir, so duet never touches `~/.copilot/` or a project's `.github/`.
--- From Copilot CLI's docs (https://docs.github.com/en/copilot/reference/cli-command-reference,
--- …/copilot-cli-reference/cli-plugin-reference, …/how-tos/copilot-cli/customize-copilot/add-mcp-servers)
--- and checked against `copilot` 1.0.114:
--- - MCP server: `--additional-mcp-config @<file>` (repeatable; for this session only, above
---   `~/.copilot/mcp-config.json` and plugins' servers of the same name): `{ mcpServers = { <name> =
---   { type = "local", command, args, env, tools = { "*" }, timeout } } }`. `tools` is required.
---   The server inherits only `PATH` and a few platform variables: duet's are listed in `env`.
---   `timeout` (ms) bounds tool discovery and each tool call; a review can take long, so it is
---   `tool_timeout_ms`.
--- - Skills and hooks: `--plugin-dir <dir>` (repeatable), a plugin with `plugin.json` (`name`) at
---   its root, `hooks.json` (below) and `skills/<skill>/SKILL.md`, YAML frontmatter (`name`,
---   `description`, both required) then the instructions. Copilot 1.0.114 lists a skill of a
---   `--plugin-dir` plugin as `/<plugin>:<skill>`: `/duet:explain`.
--- - System prompt: no flag. `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` (comma-separated) adds directories
---   to the custom instructions; of each, Copilot reads `.github/instructions/**/*.instructions.md`
---   (1.0.114 reads no `AGENTS.md` nor `copilot-instructions.md` there). duet's prompt is one such
---   file in the run dir, after the directories the user gives in `agents.copilot.env`. Copilot
---   adds it to the project's `AGENTS.md` and the other instructions it finds.
--- - `copilot --version` prints `GitHub Copilot CLI 1.0.114.` then a line about updates. There is
---   no command that tells the sign-in without a prompt.
--- - The TUI: bracketed paste goes into its input, Enter submits; `@path` attaches a file.
--- - Status hook (|duet-status|), from the docs (…/reference/hooks-configuration,
---   …/how-tos/copilot-cli/customize-copilot/use-hooks, the CLI's changelog), not checked against
---   a CLI here: a plugin loads `hooks.json` at its root, `{ version = 1, hooks = { <event> = {
---   { type = "command", bash = <shell string>, timeoutSec, env } } } }`. duet uses PascalCase event
---   names (since 1.0.6), whose input is the VS Code-compatible payload: `hook_event_name`,
---   `session_id` (a Notification's: `sessionId`), from 1.0.21. UserPromptSubmit (busy), Stop
---   (done: the main agent's turn ends; duet writes no `decision`, so it stops), Notification
---   (`notification_type` permission_prompt or elicitation_dialog: needs you; agent_completed,
---   agent_idle and shell_completed are of background work: nothing), SessionStart (idle), and
---   PostToolUse and PostToolUseFailure of every tool (busy again once a permission is granted;
---   not of a subagent's tool call, whose input has `agentId`). A field may come camelCase
---   (`hookEventName`, `notificationType`): the docs give both spellings.
---   Each entry's `env` has duet's variables (the MCP server's): Copilot cleans the environment of
---   its MCP servers, and may of its hooks too.
---   Hooks other than Notification run synchronously: the agent waits for the hook bridge (a
---   short RPC), at most `timeoutSec`; a timeout or a failure fails open. In a folder the user has
---   not trusted, a plugin's hooks run from 1.0.119 (a regression before it skipped them).
---   Checked against 1.0.125: a Ctrl+C mid-turn runs no Stop, and an Esc on a permission request
---   runs no hook; the screen ends the busy or needs-you status they leave. Its Notification
---   hook runs mid-turn before it draws the permission dialog: duet.status waits for the dialog
---   while the screen shows the agent working.
--- - Plan hook (|duet-plan|), from the docs (…/reference/hooks-configuration, the hooks reference,
---   the CLI's changelog) and plannotator's Copilot plugin, not checked against a CLI here: a
---   PreToolUse entry with `matcher = "exit_plan_mode"` (the tool that ends plan mode; a literal
---   matches its runtime name; Copilot honours an entry's `matcher` from 1.0.36, before it the
---   hook ran for every tool). Its input: `tool_name`, `session_id`, `tool_input` (camelCase:
---   `toolName`, `sessionId`, `toolArgs`). The plan is the file `plan.md` of the session's state,
---   `<COPILOT_HOME or ~/.copilot>/session-state/<session id>/plan.md` (M:read_plan). The answer is
---   flat JSON on stdout, `{ permissionDecision = "allow"|"deny", permissionDecisionReason }`;
---   empty stdout with exit 0 is no decision. A deny stops the tool and gives the agent the
---   reason; an allow does not skip Copilot's own plan dialog (github/copilot-cli#2349). A
---   timeout fails open; from 1.0.57 a non-zero exit denies, and the hook bridge exits 0 on
---   every failure.
--- - Versions: `copilot --version` (M.version_args) gives `spec.version`; launch() writes the
---   status hooks from M.STATUS_VERSION and the plan hook from M.PLAN_VERSION, both when the
---   version is unknown (no output within duet.launch's timeout, or none that parses).
--- - The screen (M:read_screen, duet.agents.copilot.screen; 1.0.125 in tmux): a send waits for
---   the input box, not a dialog that replaces it (the folder trust, a permission request, a
---   question, the model picker) nor the sidebar with the focus; `busy`
---   (`capabilities.screen_busy`) from the footer's left part (not the model label): a spinner
---   glyph at its start, `Working` or `ctrl+c interrupt`.
--- - No fork at launch (1.0.128, its changelog and cli-command-reference): `--resume` and
---   `--session-id` reopen the same session; only `/fork`, inside a session (from 1.0.45), copies
---   one. A side session starts fresh, and leaves the user's flags that pick a session or its id out
---   of `args` (M.SIDE_FLAGS: `--continue`, `-r`/`--resume[=VALUE]`, `--session-id <id>`,
---   `--connect[=ID]`; 1.0.128's cli-command-reference): with them it would open the user's session.
--- - Resume (`spec.resume`, a restart; `copilot --help` of 1.0.129): with `--continue` in `args`
---   (M.CONTINUE_FLAGS), which would open the most recent session, maybe a review's side
---   conversation, duet leaves it out and adds `--resume=<id>` (one word: a bare `--resume` opens
---   the picker) after the `args` (before their `--`), the id the hooks gave. Without one, `args`
---   stay as they are. SessionStart carries a `source` of "startup", "resume" or "new"
---   (hooks-configuration reference); 1.0.129 runs it as the first prompt is submitted, with "new"
---   for a fresh session and "resume" for `--resume=<id>` and `--continue` (checked in tmux):
---   read_conversation() calls that session empty for "startup" and "new" only (any other source,
---   or none, not), until the prompt's UserPromptSubmit says it has a turn. A Notification,
---   which can come before any prompt, says nothing about it: duet keeps what it knew.
--- - Read-only (`spec.read_only`; docs …/copilot-cli/allowing-tools, cli-command-reference, 1.0.128):
---   `--deny-tool=write` (M.READ_ONLY_FLAG, last), the tool kind "File creation or modification".
---   A deny wins over `--allow-all`, `--yolo`, `--allow-all-tools`, an `--allow-tool` and approvals
---   saved earlier. The tools stay listed; a call is refused without a prompt. The shell is not
---   covered: a shell command can still write.
--- - tmux: with `TMUX` set, Copilot wraps the escapes it writes (its OSC 7501 program status) in
---   tmux's DCS passthrough, which Neovim's terminal shows as text (see M.TERMINAL_ENV).

local screen = require("duet.agents.copilot.screen")
local utf8 = require("duet.utf8")

local util = require("duet.util")

local M = {}

M.name = "copilot"
M.cmd = { "copilot" }
-- `copilot --version` prints e.g. "GitHub Copilot CLI 1.0.127.": duet.launch gives it as `spec.version`.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = true,
  system_prompt = true,
  skills = true,
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
  -- No fork: Copilot CLI forks only from inside a session (`/fork`).
  resume = true,
  read_only = true,
}

-- The user's flags a side session leaves out of `args` (duet.agents.drop_flags()): each opens,
-- continues or picks a session, or sets the new one's id.
---@type table<string, duet.agents.FlagKind>
M.SIDE_FLAGS = {
  ["--continue"] = "switch",
  ["-r"] = "optional",
  ["--resume"] = "optional",
  ["--session-id"] = "value",
  ["--connect"] = "optional",
}

-- The user's flags that continue the most recent session, which a restart resumes by id instead
-- (`spec.resume`).
---@type table<string, duet.agents.FlagKind>
M.CONTINUE_FLAGS = { ["--continue"] = "switch" }

-- The flag of a read-only session, last: one word, so no variadic option before it takes more.
M.READ_ONLY_FLAG = "--deny-tool=write"

-- The tool that ends Copilot CLI's plan mode: the plan hook's matcher.
M.PLAN_TOOL = "exit_plan_mode"

-- The Copilot CLI events that run each duet hook: PascalCase names, whose input is the
-- VS Code-compatible payload with `hook_event_name` (see M:read_status, M:read_plan). Only the
-- plan hook has a matcher.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  plan_review = { { event = "PreToolUse", matcher = M.PLAN_TOOL } },
  status = {
    { event = "UserPromptSubmit" },
    { event = "Stop" },
    { event = "Notification" },
    { event = "SessionStart" },
    -- After a tool call, whatever the tool: busy again once the user has granted a permission.
    { event = "PostToolUse" },
    { event = "PostToolUseFailure" },
  },
}

-- The variable Copilot reads extra instruction directories from, comma-separated.
M.INSTRUCTIONS_ENV = "COPILOT_CUSTOM_INSTRUCTIONS_DIRS"

-- The variables that tell Copilot it runs in a tmux pane, which a Neovim run in tmux passes on.
-- With them Copilot wraps the escapes it writes (`ESC ] 7501;state=…:app=copilot`, its status at
-- each turn) in tmux's DCS passthrough; the agent's terminal is Neovim's, which shows that as text
-- on the logo and in the input box (seen with 1.0.114). Each is unset in the agent's env, unless
-- the user sets it in `agents.copilot.env`.
M.TERMINAL_ENV = { "TMUX", "TMUX_PANE" }

-- The first Copilot CLI whose status hooks duet reads (their VS Code-compatible input), and the
-- first that runs a plugin's hooks in a folder the user has not trusted.
M.STATUS_VERSION = "1.0.21"
M.UNTRUSTED_STATUS_VERSION = "1.0.119"
-- The first Copilot CLI that honours a hook entry's `matcher`: before it the plan hook would run
-- for every tool.
M.PLAN_VERSION = "1.0.36"

-- What `copilot --version` prints before its version, on the version's line.
local VERSION_PREFIX = "GitHub Copilot CLI "

-- The first Copilot CLI that runs each duet hook as duet writes it.
local HOOK_SINCE = {
  plan_review = M.PLAN_VERSION,
  status = M.STATUS_VERSION,
}

-- The name of the plugin that holds duet's skills and hooks.
M.PLUGIN = "duet"

-- Under the run dir: the MCP config, the plugin, and the instructions directory with the system
-- prompt's file at the path Copilot reads in it.
M.MCP_FILE = "mcp.json"
M.PLUGIN_DIR = "plugin"
-- The plugin's hooks file, at its root, where Copilot looks for one by default.
M.HOOKS_FILE = "hooks.json"
M.INSTRUCTIONS_DIR = "instructions"
M.INSTRUCTIONS_FILE = ".github/instructions/duet.instructions.md"

---The JSON text of the file `name`. Its strings are paths, commands and environment values that
---must stay byte-exact, so one that is not valid UTF-8 (which JSON text must be) is refused rather
---than repaired: it throws, and duet.launch reports the error.
---@param name string
---@param value table
---@param raw any the values `value` is built from, checked instead of it (default `value`), so the
---  error names a value as given (e.g. a hook command before it is quoted for the shell)
---@return string
local function json_file(name, value, raw)
  local bad = utf8.find_invalid(raw == nil and value or raw)
  if bad then
    error(
      ("copilot: cannot write %s: '%s' is not valid UTF-8, which a JSON file must be"):format(name, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

---The session's MCP config: duet's server as a `local` one, with the tools it lists all allowed
---and `tool_timeout_ms` as its timeout. Pure.
---@param spec duet.LaunchSpec
---@return string
function M.mcp_config(spec)
  local mcp = assert(spec.mcp, "copilot: no mcp in the spec")
  local env = mcp.env or {}
  return json_file(M.MCP_FILE, {
    mcpServers = {
      [mcp.name] = {
        type = "local",
        command = mcp.command[1],
        args = vim.list_slice(mcp.command, 2),
        -- An object even when empty: `[]` is not one.
        env = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
        tools = { "*" },
        timeout = spec.tool_timeout_ms,
      },
    },
  })
end

---The plugin's hooks file with every hook of the spec: one `command` entry each under
---`hooks.<event>`, in the spec's order, its `bash` the hook command quoted for the shell, its
---`matcher` the hook's (none without one), its `timeoutSec` the hook's timeout (Copilot's default
---without one), and its `env` the variables `env` gives (none when it is empty or nil). Pure.
---@param hooks duet.HookSpec[]
---@param env? table<string, string> the variables of the hook bridge (the MCP server's: `NVIM`,
---  `DUET_SESSION`, …)
---@return string
function M.hooks_config(hooks, env)
  local hook_env = env and next(env) ~= nil and env or nil
  local by_event = {}
  for _, hook in ipairs(hooks) do
    by_event[hook.event] = by_event[hook.event] or {}
    table.insert(by_event[hook.event], {
      type = "command",
      bash = util.shell_join(hook.command),
      matcher = hook.matcher,
      timeoutSec = hook.timeout_s,
      env = hook_env and vim.deepcopy(hook_env),
    })
  end
  -- The hooks and variables as given: an error names a command before it is quoted for the shell.
  return json_file(M.HOOKS_FILE, { version = 1, hooks = by_event }, { hooks, env })
end

---The value of `COPILOT_CUSTOM_INSTRUCTIONS_DIRS`: the user's (from `agents.copilot.env`), then
---duet's directory. Pure.
---@param dir string duet's instructions directory
---@param user? string
---@return string
function M.instructions_dirs(dir, user)
  if user == nil or vim.trim(user) == "" then
    return dir
  end
  return (user:gsub("[,%s]+$", "")) .. "," .. dir
end

---The text of the system prompt's instructions file: frontmatter that applies it to every request
---(`applyTo: "**"`; Copilot 1.0.114 applies a file without one too), then the prompt. Pure.
---@param prompt string
---@return string
function M.instructions_file(prompt)
  return '---\napplyTo: "**"\n---\n\n' .. prompt
end

---Whether the Copilot whose `--version` printed `version` runs the duet hook `hook` as duet writes
---it: not when the version parses and is before the hook's (HOOK_SINCE); yes when it is unknown
---or does not parse. Pure.
---@param hook duet.HookSpec
---@param version string|nil what `copilot --version` printed (`spec.version`)
---@return boolean
local function runs_hook(hook, version)
  local since = HOOK_SINCE[hook.name]
  return not since or require("duet.agents").version_at_least(version, since, VERSION_PREFIX)
end

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local agents = require("duet.agents")
  local args = vim.deepcopy(self.args or {})
  if spec.side then
    args = agents.drop_flags(args, M.SIDE_FLAGS)
  end
  if spec.resume and not spec.side then
    local kept = agents.drop_flags(args, M.CONTINUE_FLAGS)
    if #kept < #args then
      -- One word: a bare `--resume` opens the picker.
      args = agents.insert_flags(kept, { "--resume=" .. spec.resume })
    end
  end
  local argv = vim.list_extend(vim.deepcopy(self.cmd), args)
  local env = {}
  for _, name in ipairs(M.TERMINAL_ENV) do
    env[name] = vim.NIL
  end
  env = vim.tbl_extend("force", env, self.env or {})
  local files = {}

  local function add_file(name, content)
    local path = vim.fs.joinpath(spec.run_dir, name)
    files[#files + 1] = { path = path, content = content }
    return path
  end

  if spec.mcp then
    vim.list_extend(argv, { "--additional-mcp-config", "@" .. add_file(M.MCP_FILE, M.mcp_config(spec)) })
  end
  local skills = spec.skills or {}
  local hooks = vim.tbl_filter(function(hook)
    return runs_hook(hook, spec.version)
  end, spec.hooks or {})
  if #skills > 0 or #hooks > 0 then
    -- A plugin of this session only, in the run dir: nothing in ~/.copilot or the project.
    add_file(
      M.PLUGIN_DIR .. "/plugin.json",
      json_file("plugin.json", { name = M.PLUGIN, description = "duet.nvim's skills and hooks for this session" })
    )
    for _, skill in ipairs(skills) do
      add_file(
        ("%s/skills/%s/SKILL.md"):format(M.PLUGIN_DIR, skill.name),
        require("duet.agents").skill_file("copilot", M.PLUGIN_DIR .. "/skills", skill)
      )
    end
    if #hooks > 0 then
      -- Each hook gets the MCP server's variables too: Copilot may clean the environment of what
      -- it starts (its MCP servers get only PATH and a few others), and the hook bridge needs them.
      add_file(M.PLUGIN_DIR .. "/" .. M.HOOKS_FILE, M.hooks_config(hooks, spec.mcp and spec.mcp.env))
    end
    vim.list_extend(argv, { "--plugin-dir", vim.fs.joinpath(spec.run_dir, M.PLUGIN_DIR) })
  end
  if spec.system_prompt then
    add_file(M.INSTRUCTIONS_DIR .. "/" .. M.INSTRUCTIONS_FILE, M.instructions_file(spec.system_prompt))
    local user = env[M.INSTRUCTIONS_ENV]
    env[M.INSTRUCTIONS_ENV] =
      M.instructions_dirs(vim.fs.joinpath(spec.run_dir, M.INSTRUCTIONS_DIR), type(user) == "string" and user or nil)
  end
  if spec.read_only then
    argv[#argv + 1] = M.READ_ONLY_FLAG
  end
  return { argv = argv, env = env, files = files }
end

---Refer to a file in a prompt: `@path`, `@path (line 10)` or `@path (lines 10-20)`. Copilot
---attaches the file an `@path` names.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  local ref = "@" .. path
  if not range then
    return ref
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(ref, range[1])
  end
  return ("%s (lines %d-%d)"):format(ref, range[1], range[2])
end

---The TUI's state on its screen, in one read: ready while its input box is live (see
---duet.agents.copilot.screen); not ready while it starts up, shows a dialog (the folder trust, a
---permission request, a question, the model picker) or the sidebar has the focus, with the
---reason. `input` is the box's input rows as shown, without its `┃` margin. `busy` (a ready
---screen only) is whether the footer shows a turn running (duet.agents.copilot.screen.busy);
---nil when there is no footer.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.edge then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
end

-- The status event of each Notification type the hook `status` reports; the others (the end of
-- a background agent or shell) say nothing of the main agent's turn.
local NOTIFICATION_STATUS = {
  permission_prompt = "needs_you",
  elicitation_dialog = "needs_you",
}

-- The status event of each other hook event the hook `status` runs on.
local EVENT_STATUS = {
  UserPromptSubmit = "busy",
  Stop = "done",
  SessionStart = "idle",
  PostToolUse = "busy",
  PostToolUseFailure = "busy",
}

-- The events of a tool call, which a subagent's tool calls run too: those say nothing of the
-- main agent's turn (one after its Stop would make it busy again).
local TOOL_EVENTS = { PostToolUse = true, PostToolUseFailure = true }

---The value of the first of `keys` in `payload` that is not null: a field in the spellings
---Copilot's docs give it (snake_case, camelCase).
---@param payload table
---@param keys string[]
---@return any
local function field(payload, keys)
  for _, key in ipairs(keys) do
    local v = util.arg(payload[key])
    if v ~= nil then
      return v
    end
  end
  return nil
end

---Whether a hook's input is of a subagent's tool call: it names an agent id.
---@param payload table
---@return boolean
local function of_subagent(payload)
  for _, key in ipairs({ "agent_id", "agentId", "parent_agent_id", "parentAgentId" }) do
    local id = payload[key]
    if type(id) == "string" and id ~= "" then
      return true
    end
  end
  return false
end

---The status event in the input of a hook `status` (see M.hook_events): its `hook_event_name`
---(else `hookEventName`), and a Notification's `notification_type` (else `notificationType`).
---A tool call's event of a subagent (one with an agent id) has none. Pure.
---@param payload any the hook's input
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local name = field(payload, { "hook_event_name", "hookEventName" })
  if TOOL_EVENTS[name] and of_subagent(payload) then
    return nil, ("status: %s of a subagent"):format(name)
  end
  if name == "Notification" then
    local kind = field(payload, { "notification_type", "notificationType" })
    local event = NOTIFICATION_STATUS[kind]
    if not event then
      return nil, ("status: no status for the notification %s"):format(vim.inspect(kind))
    end
    return event
  end
  local event = EVENT_STATUS[name]
  if not event then
    return nil, ("status: no status for the hook event %s"):format(vim.inspect(name))
  end
  return event
end

---The session id in a payload of the hook `status`: `session_id`, else `sessionId` (a
---Notification's), nil without one; and whether the session has had no turn yet: a SessionStart
---whose `source` is "startup" or "new" (1.0.129 runs it as the first prompt is submitted, before
---its UserPromptSubmit; not "resume", another source or none); nil (unknown) for a Notification,
---which can come before any prompt. Pure.
---@param payload any the hook's input
---@return string|nil
---@return boolean|nil empty
function M:read_conversation(payload)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil
  end
  for _, key in ipairs({ "session_id", "sessionId" }) do
    local id = payload[key]
    if type(id) == "string" and id ~= "" then
      local name = field(payload, { "hook_event_name", "hookEventName" })
      if name == "Notification" then
        return id, nil
      end
      local source = field(payload, { "source" })
      return id, name == "SessionStart" and (source == "startup" or source == "new")
    end
  end
  return nil
end

---Copilot CLI's home directory: `COPILOT_HOME` of the agent's own environment (`env`), else of the
---editor's, else `~/.copilot`. Reads the editor's environment.
---@param env? table<string, any> the agent's own environment (`agents.copilot.env`)
---@return string
function M.copilot_home(env)
  local mine, editor = (env or {}).COPILOT_HOME, vim.env.COPILOT_HOME
  if type(mine) == "string" and vim.trim(mine) ~= "" then
    return mine
  elseif editor and vim.trim(editor) ~= "" then
    return editor
  end
  return vim.fs.joinpath(vim.uv.os_homedir() or vim.env.HOME or "~", ".copilot")
end

---Whether `id` can name a directory of Copilot's session state: a word of letters, digits, `-`,
---`_` and `.`, not only dots, so a path made with it stays in `session-state/`.
---@param id any
---@return boolean
local function valid_session_id(id)
  return type(id) == "string" and id:match("^[%w%-_.]+$") ~= nil and id:match("^%.+$") == nil
end

---The plan in the PreToolUse input of exit_plan_mode: the file `plan.md` of the session's state,
---`<copilot home>/session-state/<session_id>/plan.md` (M.copilot_home() of the adapter's env).
---The tool and the session id in either spelling (`tool_name`, `toolName`; `session_id`,
---`sessionId`). Another tool, or a session id that is not one word, gives no plan. Pure but for
---the editor's `COPILOT_HOME`.
---@param payload any the hook's input
---@return duet.HookPlan|nil
---@return string|nil err "plan: …"
function M:read_plan(payload)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil, "plan: the payload is not an object"
  end
  local tool = field(payload, { "tool_name", "toolName" })
  if tool ~= M.PLAN_TOOL then
    return nil, ("plan: not %s but %s"):format(M.PLAN_TOOL, vim.inspect(tool))
  end
  local id = field(payload, { "session_id", "sessionId" })
  if not valid_session_id(id) then
    return nil, "plan: no valid session id in the payload"
  end
  return { path = vim.fs.joinpath(M.copilot_home(self.env), "session-state", id, "plan.md") }
end

---The PreToolUse hook's result: no decision (exit 0, no output) for nil, else `decision` with
---`reason`, as one line of Copilot's flat JSON on stdout (`permissionDecision`,
---`permissionDecisionReason`). Pure.
---@param decision? "allow"|"deny"
---@param reason? string
---@return duet.broker.HookResult
function M:plan_decision(decision, reason)
  if not decision then
    return { exit_code = 0 }
  end
  return {
    exit_code = 0,
    stdout = utf8.encode({ permissionDecision = decision, permissionDecisionReason = reason }),
  }
end

---Whether a hook entry's `matcher` runs it for exit_plan_mode: "all" with none (or `*`, `**`),
---"match" when one of its `|`-separated names is exit_plan_mode, or when, as a very magic,
---case-sensitive Vim regex that must match the whole name (Copilot anchors a matcher:
---`^(?:…)$`; best effort), it matches it; "unknown" when Vim cannot compile it.
---@param matcher any
---@return "all"|"match"|"unknown"|nil
local function exit_plan_match(matcher)
  if matcher == nil or matcher == vim.NIL or matcher == "" or matcher == "*" or matcher == "**" then
    return "all"
  end
  if type(matcher) ~= "string" then
    return nil
  end
  if matcher:match("^[%w_|]+$") then
    for name in matcher:gmatch("[^|]+") do
      if vim.trim(name) == M.PLAN_TOOL then
        return "match"
      end
    end
    return nil
  end
  local ok, regex = pcall(vim.regex, "\\v\\C^(" .. matcher .. ")$")
  if not ok then
    return "unknown"
  end
  return regex:match_str(M.PLAN_TOOL) ~= nil and "match" or nil
end

---@class duet.copilot.PlanHookConflict
---@field level "warn"|"info" warn: it runs with duet's plan review; info: it may (every tool, or a matcher duet cannot check)
---@field text string e.g. `preToolUse hook "exit_plan_mode": plan-check runs with duet's plan review`

-- What each kind of match says after the hook.
local MATCH_TEXT = {
  match = { "warn", "runs with duet's plan review" },
  all = { "info", "runs for every tool, exit_plan_mode too: a deny from it wins over duet's plan review" },
  unknown = { "info", "has a matcher duet cannot check: if it matches exit_plan_mode, it runs with duet's plan review" },
}

---What in a Copilot CLI hooks file runs, or may run, with duet's plan review: a PreToolUse entry
---(`preToolUse` or `PreToolUse`) whose matcher names or matches exit_plan_mode (warn); one of
---every tool, or one whose matcher duet cannot check (info). Pure.
---@param config any a hooks file's decoded JSON
---@return duet.copilot.PlanHookConflict[]
function M.plan_hook_conflicts(config)
  local found = {}
  local hooks = type(config) == "table" and config.hooks or nil
  if type(hooks) ~= "table" then
    return found
  end
  for _, event in ipairs({ "preToolUse", "PreToolUse" }) do
    local entries = hooks[event]
    for _, entry in ipairs(type(entries) == "table" and entries or {}) do
      local kind = type(entry) == "table" and exit_plan_match(entry.matcher) or nil
      if kind then
        local what = entry.bash or entry.command or entry.powershell
        local matcher = type(entry.matcher) == "string" and entry.matcher or ""
        local level, says = MATCH_TEXT[kind][1], MATCH_TEXT[kind][2]
        found[#found + 1] = {
          level = level,
          text = ("%s hook %q: %s %s"):format(event, matcher, type(what) == "string" and what or "?", says),
        }
      end
    end
  end
  return found
end

---The `.json` files in `dir` (none when it is missing), sorted.
---@param dir string
---@return string[]
local function json_files(dir)
  local found = {}
  for name, kind in vim.fs.dir(dir) do
    if kind ~= "directory" and vim.endswith(name, ".json") then
      found[#found + 1] = vim.fs.joinpath(dir, name)
    end
  end
  table.sort(found)
  return found
end

---The hooks files Copilot CLI loads besides duet's: the user's (`<copilot home>/hooks/*.json`),
---the project's (`.github/hooks/*.json` in the root a session of the current project runs in,
---duet.terminal.root()), and installed plugins' (a `hooks.json` a few levels under
---`<copilot home>/installed-plugins`: at a plugin's root or in its `hooks/`).
---@param env? table<string, any> the agent's own environment
---@return string[]
local function hooks_files(env)
  local home = M.copilot_home(env)
  local files = json_files(vim.fs.joinpath(home, "hooks"))
  vim.list_extend(files, json_files(vim.fs.joinpath(require("duet.terminal").root(), ".github", "hooks")))
  local plugins = vim.fs.joinpath(home, "installed-plugins")
  local found = {}
  for name, kind in vim.fs.dir(plugins, { depth = 4 }) do
    if kind ~= "directory" and vim.fs.basename(name) == "hooks.json" then
      found[#found + 1] = vim.fs.joinpath(plugins, name)
    end
  end
  table.sort(found)
  return vim.list_extend(files, found)
end

---Read a hooks file: its text, or nil and why it cannot be read (nil, nil for a missing file:
---ENOENT or ENOTDIR, a dangling symlink too). Only a regular file is read (see `duet.fsread`).
---@param path string
---@return string|nil text
---@return string|nil err
local function read_file(path)
  local text, err, code = require("duet.fsread").read(path)
  if code == "ENOENT" then
    return nil, nil
  end
  return text, err
end

---Report other exit_plan_mode hooks in the hooks files Copilot CLI loads (read only): they run
---with duet's plan review, and a deny from either keeps Copilot in plan mode.
---@param env? table<string, any> the agent's own environment
local function check_plan_hooks(env)
  local warned = false
  for _, path in ipairs(hooks_files(env)) do
    local shown = vim.fn.fnamemodify(path, ":~")
    local text, read_err = read_file(path)
    local config
    -- A blank file has no hooks, as a missing one.
    if text and vim.trim(text) ~= "" then
      local ok, decoded = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
      if ok then
        config = decoded
      else
        read_err = decoded
      end
    end
    if read_err then
      -- Not checked: its hooks may run, unseen, so no "no other hook found" then.
      warned = true
      vim.health.warn(util.error_line("cannot read " .. shown, read_err))
    end
    for _, conflict in ipairs(M.plan_hook_conflicts(config)) do
      local msg = ("%s: %s"):format(shown, conflict.text)
      if conflict.level == "warn" then
        warned = true
        vim.health.warn(
          msg .. ", and either one can send Copilot back to planning",
          { "Disable it, or set `plan.enabled = false` to leave plans to it" }
        )
      else
        vim.health.info(msg)
      end
    end
  end
  if not warned then
    vim.health.ok("plan review: no other exit_plan_mode hook found")
  end
end

---The version in what `copilot --version` printed (`GitHub Copilot CLI 1.0.114.`):
---agents.parse_version()'s, after the prefix `GitHub Copilot CLI `. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  return require("duet.agents").parse_version(output, VERSION_PREFIX)
end

---Report the CLI version: the whole `cmd` (a wrapper such as `npx …` reports the agent's) plus
---`--version`, with a short timeout, in the environment a session's agent gets (the editor's, with
---`env`, without M.TERMINAL_ENV unless `env` sets them). The sign-in is not checked: Copilot has
---no command that tells it without a prompt. A `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` only in the
---editor's environment is a warning while sessions get a system prompt, since duet's replaces it.
---With `plan.enabled`: a version before M.PLAN_VERSION is a warning (no plan review), and, for
---another, other exit_plan_mode hooks in the hooks files Copilot loads are reported.
function M:health()
  local plan_enabled = require("duet.config").get().plan.enabled
  -- A Copilot too old for the plan hook gets none: no other plan hook to compare with.
  local plan_too_old = false
  local cli = require("duet.agents.probe").new(self, { unset = M.TERMINAL_ENV, timeout_ms = 5000 })
  local probed = cli:version()
  if probed.out then
    local version = M.parse_version(probed.out)
    if version then
      vim.health.ok("copilot version: " .. version)
      local parsed = vim.version.parse(version)
      if parsed and vim.version.lt(parsed, M.STATUS_VERSION) then
        vim.health.warn(
          ("copilot %s reports no agent status: it needs %s (%s in a folder you have not trusted)"):format(
            version,
            M.STATUS_VERSION,
            M.UNTRUSTED_STATUS_VERSION
          ),
          { "Update Copilot CLI" }
        )
      elseif parsed and vim.version.lt(parsed, M.UNTRUSTED_STATUS_VERSION) then
        -- The plan hook is a plugin hook too: an untrusted folder skips it as well.
        local plan = plan_enabled and not vim.version.lt(parsed, M.PLAN_VERSION)
        vim.health.info(
          ("copilot %s %s only in a folder you trust: in another it needs %s"):format(
            version,
            plan and "reports the agent status and reviews plans" or "reports the agent status",
            M.UNTRUSTED_STATUS_VERSION
          )
        )
      end
      if plan_enabled and parsed and vim.version.lt(parsed, M.PLAN_VERSION) then
        plan_too_old = true
        vim.health.warn(
          ("copilot %s has no plan review: it needs %s"):format(version, M.PLAN_VERSION),
          { "Update Copilot CLI" }
        )
      end
    else
      vim.health.warn(probed.label .. " printed no version")
    end
  end
  vim.health.info("copilot sign-in not checked: sign in with `copilot login` or `/login` before you use it from duet")

  local user = (self.env or {})[M.INSTRUCTIONS_ENV]
  local prompt = require("duet.config").get().system_prompt
  local replaced = prompt ~= false and prompt ~= ""
  if replaced and type(user) ~= "string" and (vim.env[M.INSTRUCTIONS_ENV] or "") ~= "" then
    vim.health.warn(
      ("%s is set in Neovim's environment: duet's own replaces it in the sessions it starts"):format(M.INSTRUCTIONS_ENV),
      {
        ("Set it in agents.copilot.env.%s instead: duet adds its own directory after yours"):format(M.INSTRUCTIONS_ENV),
      }
    )
  end
  if plan_enabled and not plan_too_old then
    check_plan_hooks(self.env)
  end
end

return M
