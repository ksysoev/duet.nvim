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
---   `--plugin-dir` plugin as `/<plugin>:<skill>`: `/duet:walkthrough`, `/duet:review-pr`.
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
--- - No plan hook (no hook of its plan mode's end).
--- - The screen (M:read_screen, duet.agents.copilot.screen; 1.0.125 in tmux): a send waits for
---   the input box, not a dialog that replaces it (the folder trust, a permission request, a
---   question, the model picker) nor the sidebar with the focus; `busy`
---   (`capabilities.screen_busy`) from the footer's left part (not the model label): a spinner
---   glyph at its start, `Working` or `ctrl+c interrupt`.
--- - tmux: with `TMUX` set, Copilot wraps the escapes it writes (its OSC 7501 program status) in
---   tmux's DCS passthrough, which Neovim's terminal shows as text (see M.TERMINAL_ENV).

local screen = require("duet.agents.copilot.screen")
local utf8 = require("duet.utf8")

local M = {}

M.name = "copilot"
M.cmd = { "copilot" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
}

-- The Copilot CLI events that run each duet hook: PascalCase names, whose input is the
-- VS Code-compatible payload with `hook_event_name` (see M:read_status). No matchers.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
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

---Quote a word for a POSIX shell: Copilot runs a hook's `bash` string with bash, and duet labels
---a command with it.
---@param word string
---@return string
local function shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

---@param argv string[]
---@return string
local function shell_join(argv)
  return table.concat(vim.tbl_map(shell_quote, argv), " ")
end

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
---`hooks.<event>`, in the spec's order, its `bash` the hook command quoted for the shell and its
---`timeoutSec` the hook's timeout (Copilot's default without one), and its `env` the variables
---`env` gives (none when it is empty or nil). Pure.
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
      bash = shell_join(hook.command),
      timeoutSec = hook.timeout_s,
      env = hook_env and vim.deepcopy(hook_env),
    })
  end
  -- The hooks and variables as given: an error names a command before it is quoted for the shell.
  return json_file(M.HOOKS_FILE, { version = 1, hooks = by_event }, { hooks, env })
end

---The text of a skill's SKILL.md (duet.agents.skill_md()), its error worded as this adapter's.
---@param skill duet.LaunchSkill
---@return string
local function skill_file(skill)
  local ok, text = pcall(require("duet.agents").skill_md, skill)
  if not ok then
    error(
      ("copilot: cannot write %s/skills/%s/SKILL.md: %s"):format(M.PLUGIN_DIR, utf8.repair(skill.name), tostring(text)),
      0
    )
  end
  return text --[[@as string]]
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

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), vim.deepcopy(self.args or {}))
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
  local hooks = spec.hooks or {}
  if #skills > 0 or #hooks > 0 then
    -- A plugin of this session only, in the run dir: nothing in ~/.copilot or the project.
    add_file(
      M.PLUGIN_DIR .. "/plugin.json",
      json_file("plugin.json", { name = M.PLUGIN, description = "duet.nvim's skills and hooks for this session" })
    )
    for _, skill in ipairs(skills) do
      add_file(("%s/skills/%s/SKILL.md"):format(M.PLUGIN_DIR, skill.name), skill_file(skill))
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

---A payload's value, nil for JSON's null.
---@param v any
---@return any
local function arg(v)
  if v == vim.NIL then
    return nil
  end
  return v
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
    local v = arg(payload[key])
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
  payload = arg(payload)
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
---Notification's), nil without one. Pure.
---@param payload any the hook's input
---@return string|nil
function M:read_conversation(payload)
  payload = arg(payload)
  if type(payload) ~= "table" then
    return nil
  end
  for _, key in ipairs({ "session_id", "sessionId" }) do
    local id = payload[key]
    if type(id) == "string" and id ~= "" then
      return id
    end
  end
  return nil
end

---The version in what `copilot --version` printed (`GitHub Copilot CLI 1.0.114.`): the first
---version number in it, else its first non-blank line. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  local text = output:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27%][^\7]*\7", "")
  local version = text:match("%f[%w]v?(%d+%.%d+[%w%.%-+]*)")
  if version then
    return (version:gsub("%.$", ""))
  end
  for line in text:gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed
    end
  end
  return nil
end

---Report the CLI version: the whole `cmd` (a wrapper such as `npx …` reports the agent's) plus
---`--version`, with a short timeout, in the environment a session's agent gets (the editor's, with
---`env`, without M.TERMINAL_ENV unless `env` sets them). The sign-in is not checked: Copilot has
---no command that tells it without a prompt. A `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` only in the
---editor's environment is a warning while sessions get a system prompt, since duet's replaces it.
function M:health()
  local env = vim.fn.environ()
  for _, name in ipairs(M.TERMINAL_ENV) do
    env[name] = nil
  end
  env = vim.tbl_extend("force", env, self.env or {})
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "--version" })
  local label = shell_join(argv)
  local ok, result = pcall(function()
    return vim.system(argv, { text = true, env = env, clear_env = true }):wait(5000) -- convention-ok: sync-wait: a health check, 5 s at most
  end)
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
  elseif result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
  else
    local version = M.parse_version(result.stdout or "")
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
        vim.health.info(
          ("copilot %s reports the agent status only in a folder you trust: in another it needs %s"):format(
            version,
            M.UNTRUSTED_STATUS_VERSION
          )
        )
      end
    else
      vim.health.warn(label .. " printed no version")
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
end

return M
