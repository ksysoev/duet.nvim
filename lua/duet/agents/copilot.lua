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
--- - Skills: `--plugin-dir <dir>` (repeatable), a plugin with `plugin.json` (`name`) at its root and
---   `skills/<skill>/SKILL.md`, YAML frontmatter (`name`, `description`, both required) then the
---   instructions. Copilot 1.0.114 lists a skill of a `--plugin-dir` plugin as
---   `/<plugin>:<skill>`: `/duet:walkthrough`, `/duet:review-pr`.
--- - System prompt: no flag. `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` (comma-separated) adds directories
---   to the custom instructions; of each, Copilot reads `.github/instructions/**/*.instructions.md`
---   (1.0.114 reads no `AGENTS.md` nor `copilot-instructions.md` there). duet's prompt is one such
---   file in the run dir, after the directories the user gives in `agents.copilot.env`. Copilot
---   adds it to the project's `AGENTS.md` and the other instructions it finds.
--- - `copilot --version` prints `GitHub Copilot CLI 1.0.114.` then a line about updates. There is
---   no command that tells the sign-in without a prompt.
--- - The TUI: bracketed paste goes into its input, Enter submits; `@path` attaches a file.
--- - No plan hook (no hook of its plan mode's end), no status hooks yet. duet does not read its
---   screen (no read_screen): a send waits only for its start-up (its output going quiet), not for
---   a dialog (|duet-agents-example|).
--- - tmux: with `TMUX` set, Copilot wraps the escapes it writes (its OSC 7501 program status) in
---   tmux's DCS passthrough, which Neovim's terminal shows as text (see M.TERMINAL_ENV).

local utf8 = require("duet.utf8")

local M = {}

M.name = "copilot"
M.cmd = { "copilot" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
}

-- The variable Copilot reads extra instruction directories from, comma-separated.
M.INSTRUCTIONS_ENV = "COPILOT_CUSTOM_INSTRUCTIONS_DIRS"

-- The variables that tell Copilot it runs in a tmux pane, which a Neovim run in tmux passes on.
-- With them Copilot wraps the escapes it writes (`ESC ] 7501;state=…:app=copilot`, its status at
-- each turn) in tmux's DCS passthrough; the agent's terminal is Neovim's, which shows that as text
-- on the logo and in the input box (seen with 1.0.114). Each is unset in the agent's env, unless
-- the user sets it in `agents.copilot.env`.
M.TERMINAL_ENV = { "TMUX", "TMUX_PANE" }

-- The name of the plugin that holds duet's skills.
M.PLUGIN = "duet"

-- Under the run dir: the MCP config, the plugin, and the instructions directory with the system
-- prompt's file at the path Copilot reads in it.
M.MCP_FILE = "mcp.json"
M.PLUGIN_DIR = "plugin"
M.INSTRUCTIONS_DIR = "instructions"
M.INSTRUCTIONS_FILE = ".github/instructions/duet.instructions.md"

---The JSON text of the file `name`. Its strings are paths, commands and environment values that
---must stay byte-exact, so one that is not valid UTF-8 (which JSON text must be) is refused rather
---than repaired: it throws, and duet.launch reports the error.
---@param name string
---@param value table
---@return string
local function json_file(name, value)
  local bad = utf8.find_invalid(value)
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
  if spec.skills and #spec.skills > 0 then
    -- A plugin of this session only, in the run dir: nothing in ~/.copilot or the project.
    add_file(
      M.PLUGIN_DIR .. "/plugin.json",
      json_file("plugin.json", { name = M.PLUGIN, description = "duet.nvim's skills for this session" })
    )
    for _, skill in ipairs(spec.skills) do
      add_file(("%s/skills/%s/SKILL.md"):format(M.PLUGIN_DIR, skill.name), skill_file(skill))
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

---Quote a word for a POSIX shell, for the label of a command.
---@param word string
---@return string
local function shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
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
  local label = table.concat(vim.tbl_map(shell_quote, argv), " ")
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
