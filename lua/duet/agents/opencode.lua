---@brief opencode adapter.
--- Maps a duet.LaunchSpec to opencode's environment: duet's MCP server and the file of its system
--- prompt go in `OPENCODE_CONFIG_CONTENT`, a config given inline for one run, so duet never touches
--- `~/.config/opencode/` or a project's `opencode.json`.
--- From opencode's docs (https://opencode.ai/docs/config, https://opencode.ai/docs/mcp-servers,
--- https://opencode.ai/docs/rules) and source (github.com/sst/opencode, v1.19.6 and v2 dev):
--- - Two products ship a binary `opencode`: v1 (`opencode-ai`, `--version` prints `1.19.6`) and v2
---   (`@opencode/cli`, `opencode v2.5.1`, maybe with colour escapes). Both read what follows.
--- - `OPENCODE_CONFIG_CONTENT`: a config (JSON) that ranks above the user's and the project's (only an
---   administrator's managed config is above it). Configs are merged: `instructions` lists are
---   joined, MCP servers are keyed by name, and a later one replaces an earlier one of that name.
---   A value the user gives in `agents.opencode.env` is merged with duet's here (M.config_content).
--- - MCP server: `mcp.<name> = { type = "local", command = [...], environment = {...}, enabled =
---   true, timeout = <ms> }`. v1 waits 60 s for a tool call unless `timeout` is set (it applies to
---   connect, list and call); v2 takes a number as its start-up, list and call timeout.
--- - `instructions`: files added to the system prompt; absolute paths work, a missing file is skipped.
--- - The TUI: bracketed paste goes into its input (several lines shown as `[Pasted ~N lines]`), Enter
---   submits. `@` opens a fuzzy file search, and a pasted `@path` stays text, so a file reference
---   is a plain path.
--- - Skills exist (`skills.paths`) but are not wired: capabilities.skills is off. Nor are hooks:
---   no plan review, no status.
--- - The screen (M:read_screen, duet.agents.opencode.screen; v1 1.19.6 and v2 2.5.1 in tmux): a
---   send waits for the input box, not a dialog drawn over it (the command palette, the model
---   picker, v2's What's new), a permission request or a question, which replace it; `busy`
---   (`capabilities.screen_busy`) from the footer's progress bar and `esc interrupt`.

local screen = require("duet.agents.opencode.screen")
local utf8 = require("duet.utf8")

local M = {}

M.name = "opencode"
M.cmd = { "opencode" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = false,
  screen_busy = true,
}

-- The variable opencode reads a config from, inline.
M.CONFIG_ENV = "OPENCODE_CONFIG_CONTENT"

-- The file in the run dir that holds duet's system prompt, named in the config's `instructions`.
M.SYSTEM_PROMPT_FILE = "system-prompt.md"

---Whether a decoded JSON value is an object: a table that is not a list (`{}` decodes to
---vim.empty_dict(), which is not one).
---@param value any
---@return boolean
local function is_object(value)
  return type(value) == "table" and not vim.islist(value)
end

---The user's config, decoded: the value of `agents.opencode.env.OPENCODE_CONFIG_CONTENT`. JSON
---null stays vim.NIL and an empty object vim.empty_dict(), so it encodes back as it was. Throws
---(`error(msg, 0)`) when it is not a JSON object (JSONC comments included).
---@param user string
---@return table
local function decode_user(user)
  local bad = utf8.find_invalid(user)
  if bad then
    error(("opencode: agents.opencode.env.%s is not valid UTF-8, which JSON must be"):format(M.CONFIG_ENV), 0)
  end
  local ok, decoded = pcall(vim.json.decode, user)
  if not ok then
    error(
      ("opencode: agents.opencode.env.%s is not valid JSON (comments are not allowed): %s"):format(
        M.CONFIG_ENV,
        tostring(decoded)
      ),
      0
    )
  end
  if not is_object(decoded) then
    error(("opencode: agents.opencode.env.%s is not a JSON object"):format(M.CONFIG_ENV), 0)
  end
  return decoded
end

---Why the user's config cannot be merged with duet's, or nil when it can (or when there is none):
---what launch would throw. For :checkhealth.
---@param user? string
---@return string|nil
function M.check_user_config(user)
  if user == nil or vim.trim(user) == "" then
    return nil
  end
  -- A spec that offers both, so every check of the merge runs.
  local probe = { run_dir = "/", mcp = { name = "duet", command = { "nvim" } }, system_prompt = "." }
  local ok, err = pcall(M.config_content, probe, user)
  if ok then
    return nil
  end
  return tostring(err)
end

---The config duet gives opencode in `OPENCODE_CONFIG_CONTENT` (JSON, one line), with the user's
---merged in: their keys kept, their MCP servers kept but one named like duet's (which duet's
---replaces), their `instructions` (a string or a list) first, then duet's file. nil when the spec
---offers neither an MCP server nor a system prompt (the user's value then goes to opencode as it
---is). Pure. Throws (`error(msg, 0)`) for a user value that is not a JSON object, and for a path or
---an environment value that is not valid UTF-8, which JSON must be: duet.launch reports it.
---@param spec duet.LaunchSpec
---@param user? string the user's `OPENCODE_CONFIG_CONTENT`, from `agents.opencode.env`
---@return string|nil json
function M.config_content(spec, user)
  vim.validate("spec", spec, "table")
  vim.validate("user", user, "string", true)
  local mcp = spec.mcp
  local prompt_file = spec.system_prompt and vim.fs.joinpath(spec.run_dir, M.SYSTEM_PROMPT_FILE) or nil
  if not mcp and not prompt_file then
    return nil
  end
  local bad = utf8.find_invalid({ mcp, prompt_file })
  if bad then
    error(("opencode: cannot pass '%s': it is not valid UTF-8, which JSON must be"):format(utf8.repair(bad)), 0)
  end

  local config = (user and vim.trim(user) ~= "") and decode_user(user) or {}
  if mcp then
    local servers = config.mcp
    if servers == nil or servers == vim.NIL then
      servers = vim.empty_dict()
    elseif not is_object(servers) then
      error(("opencode: agents.opencode.env.%s: `mcp` is not an object"):format(M.CONFIG_ENV), 0)
    end
    local env = mcp.env or {}
    servers[mcp.name] = {
      type = "local",
      command = vim.deepcopy(mcp.command),
      -- An object even when empty: `[]` is not one.
      environment = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
      enabled = true,
      timeout = spec.tool_timeout_ms,
    }
    config.mcp = servers
  end
  if prompt_file then
    local list = config.instructions
    if list == nil or list == vim.NIL then
      list = {}
    elseif type(list) == "string" then
      list = { list }
    elseif type(list) ~= "table" or not vim.islist(list) then
      error(("opencode: agents.opencode.env.%s: `instructions` is not a string or a list"):format(M.CONFIG_ENV), 0)
    end
    list[#list + 1] = prompt_file
    config.instructions = list
  end
  return vim.json.encode(config)
end

---Build the command line, environment and files for a session. Pure: no I/O. The system prompt
---goes in a file in the run dir, which the config's `instructions` names.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), vim.deepcopy(self.args or {}))
  local env = vim.tbl_extend("force", {}, self.env or {})
  local files = {}
  if spec.system_prompt then
    files[1] = { path = vim.fs.joinpath(spec.run_dir, M.SYSTEM_PROMPT_FILE), content = spec.system_prompt }
  end
  local user = env[M.CONFIG_ENV]
  local content = M.config_content(spec, type(user) == "string" and user or nil)
  if content then
    env[M.CONFIG_ENV] = content
  end
  return { argv = argv, env = env, files = files }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`. No `@`: in
---opencode's input it opens a file search, and a pasted `@path` stays text.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  if not range then
    return path
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(path, range[1])
  end
  return ("%s (lines %d-%d)"):format(path, range[1], range[2])
end

---The TUI's state on its screen, in one read: ready while its input box is live (see
---duet.agents.opencode.screen); not ready while it starts up or shows a dialog, a permission
---request or a question, with the reason. `input` is the box's input rows as shown, without its
---`┃` margin and the sidebar's text (the text, or the placeholder `Ask anything… "…"`). `busy`
---(a ready screen only) is whether the footer shows a turn running
---(duet.agents.opencode.screen.busy); nil when there is no footer.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.edge then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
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

---The version in what `opencode --version` printed: its first non-blank line without escape
---sequences and without a leading `opencode ` (v1 prints `1.19.6`, v2 `opencode v2.5.1`). Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  local text = output:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27%][^\7]*\7", "")
  for line in text:gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return (trimmed:gsub("^opencode%s+", ""))
    end
  end
  return nil
end

---Report the CLI version: the whole `cmd` (a wrapper such as `npx …` reports the agent's) plus
---`--version`, with a short timeout, in the environment a session's agent gets (the editor's, with
---`env`). Then the config the user gives: an `OPENCODE_CONFIG_CONTENT` in `agents.opencode.env`
---that duet cannot merge (not a JSON object) is an error; one only in the editor's environment is a
---warning, since duet's replaces it in the sessions it starts.
function M:health()
  local env = vim.tbl_extend("force", vim.fn.environ(), self.env or {})
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "--version" })
  local label = table.concat(vim.tbl_map(shell_quote, argv), " ")
  local ok, result = pcall(function()
    return vim.system(argv, { text = true, env = env, clear_env = true }):wait(3000) -- convention-ok: sync-wait: a health check, 3 s at most
  end)
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
  elseif result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
  else
    local version = M.parse_version(result.stdout or "")
    if version then
      vim.health.ok("opencode version: " .. version)
    else
      vim.health.warn(label .. " printed no version")
    end
  end

  local user = (self.env or {})[M.CONFIG_ENV]
  if type(user) == "string" then
    local err = M.check_user_config(user)
    if err then
      vim.health.error(err, {
        "duet merges it with its own config: write it as plain JSON (no comments), an object",
        "Or move it to a file and point OPENCODE_CONFIG at it",
      })
    end
  elseif (vim.env[M.CONFIG_ENV] or "") ~= "" then
    vim.health.warn(
      ("%s is set in Neovim's environment: duet's own config replaces it in the sessions it starts"):format(
        M.CONFIG_ENV
      ),
      {
        ("Set it in agents.opencode.env.%s instead: duet merges that with its own"):format(M.CONFIG_ENV),
      }
    )
  end
end

return M
