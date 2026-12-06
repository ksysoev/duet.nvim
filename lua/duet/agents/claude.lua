---@brief Claude Code adapter.
--- Maps a duet.LaunchSpec to Claude Code's command line. Verified against Claude Code
--- 2.1.330 and https://code.claude.com/docs/en/cli-reference, …/mcp, …/hooks, …/settings:
--- - MCP server: `--mcp-config <file>` with `{ mcpServers = { <name> = { type = "stdio", … } } }`.
---   The flag takes several values, so duet's flags come after the user's `args`.
--- - Hooks: `--settings <file>`, `hooks.<event>` a list of `{ matcher?, hooks = { { type =
---   "command", command, timeout, async? } } }` (no matcher: every occurrence of the event;
---   `async = true`: the hook runs in the background and cannot block). Its hooks merge with the
---   user's own hooks.
---   Claude Code takes only the last `--settings` (2.1.332): with one in `cmd` or `args`, duet's is left
---   out, so the user's applies and duet's hooks, plan review among them, are off (health() warns).
---   A hook `timeout` is in seconds.
--- - Plan hook: a PreToolUse hook of ExitPlanMode. Its input carries the plan in `tool_input.plan`
---   (or a file in `tool_input.planFilePath`), and it answers with one line of JSON on stdout,
---   `hookSpecificOutput` with `hookEventName = "PreToolUse"`, `permissionDecision` ("allow" or
---   "deny") and `permissionDecisionReason`; exit 0 with no output is no decision.
--- - Status hook (|duet-status|): async hooks, which the agent does not wait for, on
---   UserPromptSubmit (busy), Stop (done), StopFailure (done: it runs instead of Stop when an API
---   error ends the turn; Claude Code 2.1.78 added it, and before 2.1.101 a settings file that
---   names an event Claude Code does not know is ignored whole, plan review with it: so only when
---   `spec.version` says 2.1.78 or later, see M.STOP_FAILURE_SINCE), Notification
---   (`notification_type` permission_prompt, elicitation_dialog or agent_needs_input: needs you;
---   idle_prompt: idle; a matcher of names joined by `|` is a list of exact names),
---   SessionStart of startup, resume or clear (idle; not compact, which can run during a turn),
---   and PostToolUse and PostToolUseFailure of every tool (busy: no event comes with the user's
---   answer to a permission prompt, and PreToolUse runs before the check, so needs you clears
---   once the granted tool has run; PostToolUseFailure only from 2.1.119, the first version its
---   changelog names, see M.POST_TOOL_USE_FAILURE_SINCE).
---   Each input has `hook_event_name`. A user's interrupt runs no hook, neither Stop nor an
---   idle_prompt notification (2.1.337), so duet ends a busy or needs-you status from the screen:
---   read_screen's `busy` (`capabilities.screen_busy`), from the spinner row above the box and
---   `esc to interrupt` in the footer (2.1.337; see duet.agents.claude.screen.busy and
---   |duet-status|). An API error before 2.1.78 runs no hook either.
--- - System prompt: `--append-system-prompt <text>`.
--- - Skills: a plugin loaded for this session only with `--plugin-dir <dir>` (repeatable; listed by
---   `claude --help` in 2.1.334; https://code.claude.com/docs/en/plugins-reference,
---   …/skills): `<dir>/.claude-plugin/plugin.json` (`name` is its one required key) and
---   `<dir>/skills/<skill>/SKILL.md`, YAML frontmatter (`name`, `description`) then the
---   instructions. Claude invokes a skill when a request matches its description, and the user
---   as `/<plugin>:<skill>`: duet's plugin is `duet`, so `/duet:walkthrough`.
--- - Tool timeout: `MCP_TOOL_TIMEOUT` in milliseconds. A stdio server's call is also dropped
---   after `CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT` ms without progress (30 min by default, capped at
---   `MCP_TOOL_TIMEOUT`; Claude Code >= 2.1.187): duet sets it to the same value, so a review
---   the agent waits for (request_review) is not dropped before duet's timeout.
--- - Session variables: Claude Code sets `CLAUDECODE`, `CLAUDE_PID`, `CLAUDE_CODE_SESSION_ID`
---   and others in the processes it starts (https://code.claude.com/docs/en/env-vars). A
---   `claude` that inherits them runs as part of the outer session (see M.SESSION_ENV).
--- - File references: `@path` (relative or absolute) includes the file in the prompt
---   (https://code.claude.com/docs/en/common-workflows). The docs give no form for a line
---   range, so the lines are named in words after the reference, and no way to quote a
---   path, so a path with whitespace is written without the `@`.
--- - Slash commands: typing `/` opens a menu below the input box, and <Enter> runs its
---   highlighted entry, which is the typed command when the full name is typed (a prefix
---   such as `/co` runs the first match, `/copy`). Arguments after a space close the menu.

local screen = require("duet.agents.claude.screen")
local utf8 = require("duet.utf8")

local M = {}

M.name = "claude"
M.cmd = { "claude" }
-- `claude --version` prints e.g. "2.1.337 (Claude Code)": duet.launch gives it as `spec.version`.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = true,
  system_prompt = true,
  skills = true,
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
}

-- The Claude Code events that run each duet hook.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  plan_review = { { event = "PreToolUse", matcher = "ExitPlanMode" } },
  status = {
    { event = "UserPromptSubmit" },
    { event = "Stop" },
    -- Only with M.STOP_FAILURE_SINCE or later: launch() leaves it out otherwise.
    { event = "StopFailure" },
    { event = "Notification", matcher = "permission_prompt|elicitation_dialog|agent_needs_input|idle_prompt" },
    { event = "SessionStart", matcher = "startup|resume|clear" },
    -- After a tool call, whatever the tool: busy again once the user has granted a permission.
    { event = "PostToolUse" },
    -- Only with M.POST_TOOL_USE_FAILURE_SINCE or later: launch() leaves it out otherwise.
    { event = "PostToolUseFailure" },
  },
}

-- The variables an outer Claude Code session sets in the processes it starts, which a Neovim
-- run from it passes on: with them, the agent duet starts runs as part of that session and
-- labels its input box with the session's name. Each is unset in the agent's env, unless the
-- user sets it in `agents.claude.env`. Only names Claude Code sets itself are listed; its
-- configuration variables (`CLAUDE_CONFIG_DIR`, `CLAUDE_CODE_USE_BEDROCK`, …) stay. The ones
-- the env-vars docs don't name are from Claude Code 2.1. CLAUDE_CODE_SSE_PORT is the IDE
-- extensions' (in their terminals, with CLAUDECODE): duet is the editor here. Cloud sessions'
-- CLAUDE_CODE_REMOTE* describe the host, not a parent session, and stay.
M.SESSION_ENV = {
  "CLAUDECODE",
  "CLAUDE_CODE_BRIDGE_SESSION_ID",
  "CLAUDE_CODE_CHILD_NOTES_DIR",
  "CLAUDE_CODE_CHILD_SESSION",
  "CLAUDE_CODE_ENTRYPOINT",
  "CLAUDE_CODE_EXECPATH",
  "CLAUDE_CODE_HOST_SHORT_TEMP_DIRS",
  "CLAUDE_CODE_MESSAGING_SOCKET",
  "CLAUDE_CODE_MESSAGING_TOKEN",
  "CLAUDE_CODE_SESSION_ATTENDED",
  "CLAUDE_CODE_SESSION_ID",
  "CLAUDE_CODE_SSE_PORT",
  "CLAUDE_EFFORT",
  "CLAUDE_JOB_DIR",
  "CLAUDE_PID",
}

-- Claude's default hook timeout is 600 s; a plan review can take longer.
M.DEFAULT_HOOK_TIMEOUT_S = 3600

---Quote a word for a POSIX shell. Claude runs a hook `command` string with `sh -c`.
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

---A JSON object, even when empty (an empty Lua table encodes as `[]`).
---@param t table<string, string>|nil
---@return table
local function object(t)
  if t == nil or next(t) == nil then
    return vim.empty_dict()
  end
  return t
end

---The JSON text of the file `name`. Its strings are paths, commands and environment values that
---must stay byte-exact, so one that is not valid UTF-8 (which JSON text must be) is refused
---rather than repaired: it throws, and duet.launch reports the error.
---@param name string
---@param value table
---@param raw any the values `value` is built from, checked instead of it (default `value`), so the
---  error names a value as given (e.g. a hook command before it is quoted for the shell)
---@return string
local function json_file(name, value, raw)
  local bad = utf8.find_invalid(raw == nil and value or raw)
  if bad then
    error(
      ("claude: cannot write %s: '%s' is not valid UTF-8, which a JSON file must be"):format(name, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

-- The name of the plugin that holds duet's skills: Claude Code shows them as `/duet:<skill>`.
M.PLUGIN = "duet"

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

---The text of a skill's SKILL.md: YAML frontmatter with its name and description, then its
---content. Text that is not valid UTF-8 throws, as for the JSON files; the error names the field,
---not its text (the content can be long).
---@param skill duet.LaunchSkill
---@return string
local function skill_file(skill)
  local name = ("plugin/skills/%s/SKILL.md"):format(utf8.repair(skill.name))
  for _, field in ipairs({ "name", "description", "content" }) do
    if utf8.find_invalid(skill[field]) then
      error(("claude: cannot write %s: the skill's %s is not valid UTF-8"):format(name, field), 0)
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

---@param mcp { name: string, command: string[], env: table<string, string> }
---@return string
local function mcp_config(mcp)
  return json_file("mcp.json", {
    mcpServers = {
      [mcp.name] = {
        type = "stdio",
        command = mcp.command[1],
        args = vim.list_slice(mcp.command, 2),
        env = object(mcp.env),
      },
    },
  })
end

---The settings file with every hook of the spec: one entry each under `hooks.<event>`, in the
---spec's order.
---@param hooks duet.HookSpec[]
---@return string
local function settings_json(hooks)
  local by_event = {}
  for _, hook in ipairs(hooks) do
    local entry = {
      type = "command",
      command = shell_join(hook.command),
      timeout = hook.timeout_s or M.DEFAULT_HOOK_TIMEOUT_S,
      async = hook.async and true or nil,
    }
    by_event[hook.event] = by_event[hook.event] or {}
    table.insert(by_event[hook.event], { matcher = hook.matcher, hooks = { entry } })
  end
  -- The hooks as given: an error names a command before it is quoted for the shell.
  return json_file("settings.json", { hooks = by_event }, hooks)
end

---Whether the agent's `cmd` (a wrapper such as `claude --settings x`) or `args` pass Claude Code a
---settings file (`--settings <file>` or `--settings=<file>`). Claude Code takes only the last
---`--settings`, so duet's would drop the user's.
---@param agent { cmd: string[], args?: string[] }
---@return boolean
local function passes_settings(agent)
  for _, list in ipairs({ agent.cmd or {}, agent.args or {} }) do
    for _, arg in ipairs(list) do
      if arg == "--settings" or vim.startswith(arg, "--settings=") then
        return true
      end
    end
  end
  return false
end

---Why this instance cannot run a duet hook, nil when it can: duet's hooks, all of them, go in a
---settings file passed with `--settings`, which one in `cmd` or `args` replaces. Pure.
---@return string|nil
function M:hook_off(_)
  if passes_settings(self) then
    return "agents.claude.cmd or args pass --settings, and Claude Code takes only the last --settings"
  end
  return nil
end

-- The hook events that only some versions have, each with the check of `--version`'s output
-- (spec.version): a Claude Code before 2.1.101 ignores the whole settings file for an event it
-- does not know, plan review with it.
local GATED_EVENTS = {
  StopFailure = "has_stop_failure",
  PostToolUseFailure = "has_post_tool_use_failure",
}

---Whether launch() may name hook event `event` for the Claude Code of `--version`'s output
---`version`: an event of GATED_EVENTS only when the version is known and has it. Pure.
---@param event string
---@param version string|nil
---@return boolean
local function gated_event_ok(event, version)
  local has = GATED_EVENTS[event]
  return not has or M[has](version) == true
end

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), vim.deepcopy(self.args or {}))
  local env = {}
  for _, name in ipairs(M.SESSION_ENV) do
    env[name] = vim.NIL
  end
  local files = {}

  local function add_file(name, content)
    local path = vim.fs.joinpath(spec.run_dir, name)
    files[#files + 1] = { path = path, content = content }
    return path
  end

  if spec.mcp then
    vim.list_extend(argv, { "--mcp-config", add_file("mcp.json", mcp_config(spec.mcp)) })
  end
  -- Claude Code takes only the last `--settings`: the user's own file in `cmd` or `args` wins,
  -- and duet's hooks are off (health() says so).
  local hooks = vim.tbl_filter(function(hook)
    return gated_event_ok(hook.event, spec.version)
  end, spec.hooks or {})
  if #hooks > 0 and not passes_settings(self) then
    vim.list_extend(argv, { "--settings", add_file("settings.json", settings_json(hooks)) })
  end
  if spec.skills and #spec.skills > 0 then
    -- A plugin of this session only, in the run dir: nothing in ~/.claude or the project's .claude/.
    local plugin = vim.fs.joinpath(spec.run_dir, "plugin")
    add_file(
      "plugin/.claude-plugin/plugin.json",
      json_file("plugin.json", { name = M.PLUGIN, description = "duet.nvim's skills for this session" })
    )
    for _, skill in ipairs(spec.skills) do
      add_file(("plugin/skills/%s/SKILL.md"):format(skill.name), skill_file(skill))
    end
    vim.list_extend(argv, { "--plugin-dir", plugin })
  end
  if spec.system_prompt then
    vim.list_extend(argv, { "--append-system-prompt", spec.system_prompt })
  end
  if spec.tool_timeout_ms then
    -- "%d": tostring() writes a large number as e.g. "1e+15".
    env.MCP_TOOL_TIMEOUT = ("%d"):format(spec.tool_timeout_ms)
    env.CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT = env.MCP_TOOL_TIMEOUT
  end

  return {
    argv = argv,
    env = vim.tbl_extend("force", env, self.env or {}),
    files = files,
  }
end

---The text to paste before Enter: Claude Code takes Enter after a `\` as "insert a newline"
---(and drops the `\`), pasted text included, so a text that ends with one gets a space after
---it and is submitted as it is.
---@param text string
---@return string
function M:submit_text(text)
  if text:sub(-1) == "\\" then
    return text .. " "
  end
  return text
end

---Refer to a file in a prompt: `@path`, `@path (line 10)` or `@path (lines 10-20)`. A path
---with whitespace gets no `@`: the mention would end at the first space and name a file
---that doesn't exist, while a plain path still tells Claude which file to read.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  local ref = path:find("%s") and path or ("@" .. path)
  if not range then
    return ref
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(ref, range[1])
  end
  return ("%s (lines %d-%d)"):format(ref, range[1], range[2])
end

---The TUI's state on its screen, in one read: ready while its input box is live (see
---duet.agents.claude.screen); not ready while it starts up or shows a dialog, with the
---reason there is no live box, or the dialog drawn above it.
---`input` is the box's lines as shown, from its first row to the line above its closing rule
---(or the last line, if the box is cut off), with trailing spaces removed: the typed text,
---a placeholder such as `❯ Try "…"`, or a summary such as `[Pasted text #1 +20 lines]`.
---When the input is taller than the box and scrolls (see duet.agents.claude.screen), these
---are the rows shown, from the first one under the top rule. A paste that only changes the
---counts of hidden lines in the labels then reads as no change, so send waits out its grace
---time (`grace_ms` in duet.send.delivery) before it presses Enter.
---`busy` (a ready screen only) is whether the screen shows the agent working: the spinner row
---above the box or `esc to interrupt` in its footer (duet.agents.claude.screen.busy); with no
---spinner, nil when no footer row is on screen or the slash-command menu or the file picker is
---open where the hint would be.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.box then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.box_text(lines, parsed.box), busy = screen.busy(lines, parsed) }
end

---JSON null (`vim.NIL`) as nil. Not duet.tools.common's `arg`: an adapter does not load the tools layer.
local function arg(v)
  if v == vim.NIL then
    return nil
  end
  return v
end

---The plan in the PreToolUse input of ExitPlanMode: `tool_input.plan` when it is not blank, else
---the file at `tool_input.planFilePath`.
---@param payload any the hook's input
---@return duet.HookPlan|nil
---@return string|nil err "plan: …"
function M:read_plan(payload)
  payload = arg(payload)
  local input = type(payload) == "table" and arg(payload.tool_input) or nil
  if type(input) ~= "table" then
    return nil, "plan: no tool_input in the payload"
  end
  local plan, path = arg(input.plan), arg(input.planFilePath)
  if type(plan) == "string" and vim.trim(plan) ~= "" then
    return { text = plan }
  end
  if type(path) == "string" and path ~= "" then
    return { path = path }
  end
  return nil, "plan: no plan in the payload"
end

---The PreToolUse hook's result: no decision (exit 0, no output) for nil, else `decision` with
---`reason`, as one line of JSON on stdout. An allow echoes the payload's `tool_input` as
---`updatedInput`: Claude Code shows its own approval dialog for ExitPlanMode after an allow
---without it (https://code.claude.com/docs/en/hooks, "Tools that require user interaction").
---@param decision? "allow"|"deny"
---@param reason? string
---@param payload? any the hook's input
---@return duet.broker.HookResult
function M:plan_decision(decision, reason, payload)
  if not decision then
    return { exit_code = 0 }
  end
  local output = {
    hookSpecificOutput = {
      hookEventName = "PreToolUse",
      permissionDecision = decision,
      permissionDecisionReason = reason,
    },
  }
  payload = arg(payload)
  local input = type(payload) == "table" and arg(payload.tool_input) or nil
  if decision == "allow" and type(input) == "table" then
    output.hookSpecificOutput.updatedInput = input
  end
  return { exit_code = 0, stdout = utf8.encode(output) }
end

-- The status event of each Notification type the hook `status` runs on.
local NOTIFICATION_STATUS = {
  permission_prompt = "needs_you",
  elicitation_dialog = "needs_you",
  agent_needs_input = "needs_you",
  idle_prompt = "idle",
}

-- The status event of each other hook event the hook `status` runs on.
local EVENT_STATUS = {
  UserPromptSubmit = "busy",
  Stop = "done",
  StopFailure = "done",
  SessionStart = "idle",
  PostToolUse = "busy",
  PostToolUseFailure = "busy",
}

---The status event in the input of a hook `status` (see M.hook_events): its `hook_event_name`,
---and a Notification's `notification_type`.
---@param payload any the hook's input
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  payload = arg(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local name = arg(payload.hook_event_name)
  if name == "Notification" then
    local kind = arg(payload.notification_type)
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

---How a PreToolUse `matcher` (https://code.claude.com/docs/en/hooks) applies to the tool
---ExitPlanMode: "all" for none, "" and "*" (every tool); a matcher of only letters, digits,
---`_`, `-`, spaces, `,` and `|` names tools exactly (split on `|` and `,`): "match" when one is
---ExitPlanMode; another matcher is a JavaScript regular expression, unanchored, tried as a very
---magic, case-sensitive Vim regex (best effort): "match" when it matches, "unknown" when Vim
---cannot compile it or it has JavaScript-only syntax (`(?…)` groups, `\b`, `\B`).
---@param matcher any
---@return "all"|"match"|"unknown"|nil
local function exit_plan_match(matcher)
  if matcher == nil or matcher == vim.NIL or matcher == "" or matcher == "*" then
    return "all"
  end
  if type(matcher) ~= "string" then
    return nil
  end
  if matcher:match("^[%w_%-%s,|]+$") then
    for name in matcher:gmatch("[^|,]+") do
      if vim.trim(name) == "ExitPlanMode" then
        return "match"
      end
    end
    return nil
  end
  if matcher:find("(?", 1, true) or matcher:find("\\[bB]") then
    return "unknown"
  end
  -- \C: whatever 'ignorecase' and 'smartcase' say, as JavaScript's.
  local ok, regex = pcall(vim.regex, "\\v\\C" .. matcher)
  if not ok then
    return "unknown"
  end
  return regex:match_str("ExitPlanMode") ~= nil and "match" or nil
end

---@class duet.claude.PlanHookConflict
---@field level "warn"|"info" warn: it runs with duet's plan review; info: it may (every tool, or a matcher duet cannot check)
---@field text string e.g. `PreToolUse hook "ExitPlanMode": revdiff-plan-review runs with duet's plan review`

-- What each kind of match says after the hook.
local MATCH_TEXT = {
  match = { "warn", "runs with duet's plan review" },
  all = { "info", "runs for every tool, ExitPlanMode too: a deny from it wins over duet's plan review" },
  unknown = { "info", "has a matcher duet cannot check: if it matches ExitPlanMode, it runs with duet's plan review" },
}

---What in a Claude Code settings table runs, or may run, with duet's plan review: a PreToolUse
---hook whose matcher names or matches ExitPlanMode, or the revdiff-planning plugin enabled
---(warn); a hook of every tool, or one whose matcher duet cannot check (info). Pure.
---@param settings any a settings file's decoded JSON
---@return duet.claude.PlanHookConflict[]
function M.plan_hook_conflicts(settings)
  local found = {}
  if type(settings) ~= "table" then
    return found
  end
  local hooks = type(settings.hooks) == "table" and settings.hooks.PreToolUse or nil
  if type(hooks) == "table" then
    for _, entry in ipairs(hooks) do
      local kind = type(entry) == "table" and exit_plan_match(entry.matcher) or nil
      if kind then
        local commands = {}
        for _, hook in ipairs(type(entry.hooks) == "table" and entry.hooks or {}) do
          if type(hook) == "table" then
            local what = hook.command or hook.url or hook.prompt or hook.type
            commands[#commands + 1] = type(what) == "string" and what or "?"
          end
        end
        if #commands > 0 then
          local matcher = type(entry.matcher) == "string" and entry.matcher or ""
          local level, says = MATCH_TEXT[kind][1], MATCH_TEXT[kind][2]
          found[#found + 1] = {
            level = level,
            text = ("PreToolUse hook %q: %s %s"):format(matcher, table.concat(commands, ", "), says),
          }
        end
      end
    end
  end
  if type(settings.enabledPlugins) == "table" then
    local names = {}
    for name, on in pairs(settings.enabledPlugins) do
      if on == true and type(name) == "string" and name:find("revdiff-planning", 1, true) then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    for _, name in ipairs(names) do
      found[#found + 1] = { level = "warn", text = ("plugin %s runs with duet's plan review"):format(name) }
    end
  end
  return found
end

---The settings files of Claude Code whose hooks merge with duet's, each once: the user's (in
---`$CLAUDE_CONFIG_DIR`, default `~/.claude`) and the project's, in the root a session of the
---current project runs Claude in (duet.terminal.root()).
---@param env? table<string, any> the agent's own environment (`agents.claude.env`), over the editor's
---@return string[]
local function settings_files(env)
  local config_dir = env and env.CLAUDE_CONFIG_DIR
  if type(config_dir) ~= "string" or config_dir == "" then
    config_dir = vim.env.CLAUDE_CONFIG_DIR
  end
  if not config_dir or config_dir == "" then
    config_dir = vim.fs.joinpath(vim.uv.os_homedir() or vim.env.HOME or "~", ".claude")
  end
  local root = require("duet.terminal").root()
  local files, seen = {}, {}
  for _, path in ipairs({
    vim.fs.joinpath(config_dir, "settings.json"),
    vim.fs.joinpath(root, ".claude", "settings.json"),
    vim.fs.joinpath(root, ".claude", "settings.local.json"),
  }) do
    -- The project's file is the user's own when the root is the home directory.
    local key = vim.uv.fs_realpath(path) or vim.fs.normalize(path)
    if not seen[key] then
      seen[key] = true
      files[#files + 1] = path
    end
  end
  return files
end

---Report other ExitPlanMode hooks in Claude Code's settings files (read only): they run with
---duet's plan review, and a deny from either keeps Claude in plan mode.
---@param env? table<string, any> the agent's own environment
local function check_plan_hooks(env)
  local warned = false
  for _, path in ipairs(settings_files(env)) do
    local shown = vim.fn.fnamemodify(path, ":~")
    local fd, open_err = io.open(path, "rb")
    local text, read_err
    if fd then
      text, read_err = fd:read("*a")
      fd:close()
    elseif vim.uv.fs_stat(path) then
      read_err = open_err
    end
    local settings
    -- A blank file has no settings, as a missing one.
    if text and vim.trim(text) ~= "" then
      local ok, decoded = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
      if ok then
        settings = decoded
      else
        read_err = decoded
      end
    end
    if read_err then
      -- Its hooks may run, unseen: no "no other hook found" then. A missing file is fine.
      warned = true
      vim.health.warn(require("duet.util").error_line("cannot read " .. shown, read_err))
    end
    for _, conflict in ipairs(M.plan_hook_conflicts(settings)) do
      local msg = ("%s: %s"):format(shown, conflict.text)
      if conflict.level == "warn" then
        warned = true
        vim.health.warn(
          msg .. ", and either one can send Claude back to planning",
          { "Disable it, or set `plan.enabled = false` to leave plans to it" }
        )
      else
        vim.health.info(msg)
      end
    end
  end
  if not warned then
    vim.health.ok("plan review: no other ExitPlanMode hook found")
  end
end

---The first non-blank line of `text`, trimmed, or nil.
---@param text string|nil
---@return string|nil
local function first_line(text)
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed
    end
  end
  return nil
end

---Say whether Claude Code is signed in, from what `claude auth status` gave (Claude Code
---2.1.332: a JSON object with `loggedIn` and `authMethod`, exit 1 when not signed in). Shows
---`authMethod` only, never the account (`email`, the organization). Pure.
---@param result vim.SystemCompleted|string what the command gave, or why it could not run
---@return duet.agents.AuthReport
function M.auth_report(result)
  local function unknown(detail)
    return { level = "info", message = "could not tell whether claude is signed in: " .. detail }
  end
  if type(result) ~= "table" then
    return unknown(first_line(tostring(result)) or "the command failed")
  end
  if result.code == 124 and result.signal == 9 then
    return unknown("`claude auth status` did not answer in time")
  end
  local ok, status = pcall(vim.json.decode, result.stdout or "")
  if ok and type(status) == "table" then
    if status.loggedIn == true then
      local method = type(status.authMethod) == "string" and status.authMethod ~= "" and status.authMethod or nil
      return { level = "ok", message = "claude: signed in" .. (method and (" (" .. method .. ")") or "") }
    elseif status.loggedIn == false then
      return {
        level = "warn",
        message = "claude: not signed in",
        advice = { "Run `claude auth login`, or run claude in a terminal and sign in" },
      }
    end
    -- Other JSON may name the account: none of it is shown.
    return unknown("`claude auth status` gave no loggedIn")
  end
  -- Never its stdout, which may name the account: the exit code and stderr's first line.
  if result.code ~= 0 then
    local detail = first_line(result.stderr)
    return unknown(("`claude auth status` exited with %d%s"):format(result.code, detail and (": " .. detail) or ""))
  end
  return unknown("`claude auth status` gave no JSON")
end

-- The first Claude Code release with `claude auth status`.
M.AUTH_STATUS_SINCE = { 2, 1, 40 }

-- The first Claude Code release with the hook event StopFailure.
M.STOP_FAILURE_SINCE = { 2, 1, 78 }

-- The first Claude Code release whose changelog names the hook event PostToolUseFailure.
M.POST_TOOL_USE_FAILURE_SINCE = { 2, 1, 119 }

---Whether the Claude Code of `--version`'s output is `since` or later, from the first
---`<major>.<minor>.<patch>` in it. Pure.
---@param output string|nil what `claude --version` printed
---@param since integer[] major, minor, patch
---@return boolean|nil at_least true or false, nil when the output has no version
local function version_at_least(output, since)
  local major, minor, patch = (output or ""):match("(%d+)%.(%d+)%.(%d+)")
  if not major then
    return nil
  end
  local version = { tonumber(major), tonumber(minor), tonumber(patch) }
  for i, part in ipairs(since) do
    if version[i] ~= part then
      return version[i] > part
    end
  end
  return true
end

---Whether the Claude Code of `--version`'s output has `claude auth status`
---(M.AUTH_STATUS_SINCE or later), from the first `<major>.<minor>.<patch>` in it. Pure.
---@param output string|nil what `claude --version` printed
---@return boolean|nil has true or false, nil when the output has no version
function M.has_auth_status(output)
  return version_at_least(output, M.AUTH_STATUS_SINCE)
end

---Whether the Claude Code of `--version`'s output runs the hook event StopFailure
---(M.STOP_FAILURE_SINCE or later), from the first `<major>.<minor>.<patch>` in it. Pure.
---@param output string|nil what `claude --version` printed (`spec.version`)
---@return boolean|nil has true or false, nil when the output has no version
function M.has_stop_failure(output)
  return version_at_least(output, M.STOP_FAILURE_SINCE)
end

---Whether the Claude Code of `--version`'s output runs the hook event PostToolUseFailure
---(M.POST_TOOL_USE_FAILURE_SINCE or later), from the first `<major>.<minor>.<patch>` in it. Pure.
---@param output string|nil what `claude --version` printed (`spec.version`)
---@return boolean|nil has true or false, nil when the output has no version
function M.has_post_tool_use_failure(output)
  return version_at_least(output, M.POST_TOOL_USE_FAILURE_SINCE)
end

---Whether `claude --help` lists `--plugin-dir` (a line that starts with it, after spaces), which
---loads duet's skills (Claude Code 2.1.334 lists it). Pure.
---@param output string|nil what `claude --help` printed
---@return boolean
function M.has_plugin_dir(output)
  return ("\n" .. (output or "")):find("\n[ \t]*%-%-plugin%-dir[%s=,]") ~= nil
end

---Report the CLI version. Runs the whole `cmd` (so wrappers such as `npx …` or
---`env FOO=1 claude` report the agent's version, not the wrapper's) plus `--version`,
---with a short timeout. The user's `args` are left out: they don't affect the version.
---Then, once that worked and the version has it (M.has_auth_status), whether Claude Code is
---signed in: `cmd` plus `auth status` (see M.auth_report). Unless `--settings` turns duet's hooks
---off, says when the version is too old for StopFailure (M.has_stop_failure) or
---PostToolUseFailure (M.has_post_tool_use_failure). Both run in the environment a session's agent gets: the editor's without
---M.SESSION_ENV (unless `env` sets them), with `env`. When a session gets skills, whether
---`cmd` plus `--help` lists `--plugin-dir` (M.has_plugin_dir). With `plan.enabled`, also warns
---about other ExitPlanMode hooks in Claude Code's settings.
function M:health()
  local env = vim.fn.environ()
  for _, name in ipairs(M.SESSION_ENV) do
    env[name] = nil
  end
  env = vim.tbl_extend("force", env, self.env or {})
  ---@param extra string[]
  ---@return boolean ok
  ---@return vim.SystemCompleted|string result
  local function run(extra)
    local argv = vim.list_extend(vim.deepcopy(self.cmd), extra)
    return pcall(function()
      return vim.system(argv, { text = true, env = env, clear_env = true }):wait(3000) -- convention-ok: sync-wait: a health check, 3 s at most
    end)
  end
  local label = shell_join(vim.list_extend(vim.deepcopy(self.cmd), { "--version" }))
  local ok, result = run({ "--version" })
  local version_ok = false
  ---@type string|nil
  local version_out
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
  elseif result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
  else
    version_ok, version_out = true, result.stdout
    vim.health.ok("claude version: " .. vim.trim(result.stdout or ""))
  end
  -- A CLI that fails to say its version would fail this as well: one warning is enough.
  local has_auth = version_ok and M.has_auth_status(version_out)
  if version_ok and has_auth == nil then
    vim.health.info("sign-in not checked: cannot read the version")
  elseif version_ok and not has_auth then
    vim.health.info(
      ("sign-in not checked: `claude auth status` needs Claude Code %s or later"):format(
        table.concat(M.AUTH_STATUS_SINCE, ".")
      )
    )
  elseif has_auth then
    local auth_ok, auth = run({ "auth", "status" })
    local report = M.auth_report(auth_ok and auth or tostring(auth))
    vim.health[report.level](report.message, report.advice)
  end
  -- The skills a session gets: none while the option is off (or every skill is empty).
  local skills = version_ok and require("duet.launch").skills() or nil
  if skills then
    local help_ok, help = run({ "--help" })
    if not help_ok or help.code ~= 0 then
      vim.health.info("skills not checked: `claude --help` failed")
    elseif M.has_plugin_dir(help.stdout) then
      local commands = vim.tbl_map(function(skill)
        return ("`/%s:%s`"):format(M.PLUGIN, skill.name)
      end, skills)
      vim.health.ok(("skills: `--plugin-dir` loads duet's plugin (%s)"):format(table.concat(commands, ", ")))
    else
      vim.health.warn("this Claude Code has no `--plugin-dir`: a session with duet's skills cannot start", {
        "Update Claude Code, or set `skills = false`",
      })
    end
  end
  local plan_enabled = require("duet.config").get().plan.enabled
  if passes_settings(self) then
    -- duet's hooks are off: no other plan hook to compare with. Without plan review, only the
    -- status is affected: info, so a user who wants their --settings is not warned forever.
    local off = plan_enabled and "plan review and agent status are off" or "agent status is off"
    local report = plan_enabled and vim.health.warn or vim.health.info
    report(
      ("%s: agents.claude.cmd or args pass --settings, and Claude Code takes only the last --settings"):format(off),
      {
        "Move those settings to .claude/settings.local.json or ~/.claude/settings.json and drop the flag",
      }
    )
  else
    if version_ok and M.has_stop_failure(version_out) == false then
      local since = table.concat(M.STOP_FAILURE_SINCE, ".")
      vim.health.info(
        "agent status: a turn that an API error ends stays busy until the next one: "
          .. ("StopFailure needs Claude Code %s or later"):format(since)
      )
    end
    if version_ok and M.has_post_tool_use_failure(version_out) == false then
      local since = table.concat(M.POST_TOOL_USE_FAILURE_SINCE, ".")
      vim.health.info(
        "agent status: needs you stays until the turn ends when a granted tool fails: "
          .. ("PostToolUseFailure needs Claude Code %s or later"):format(since)
      )
    end
    if plan_enabled then
      check_plan_hooks(self.env)
    end
  end
end

return M
