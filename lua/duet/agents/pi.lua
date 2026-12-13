---@brief pi adapter.
--- Maps a duet.LaunchSpec to pi's command line, with every file in the session's run dir, so duet
--- never touches `~/.pi/agent/` or a project's `.pi/`.
--- pi is earendil-works/pi (npm `@earendil-works/pi-coding-agent`, formerly badlogic/pi-mono). From
--- its docs (https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/cli.md,
--- …/docs/extensions.md, …/docs/mcp.md, …/docs/skills.md, …/docs/usage.md) and checked against
--- `pi` 1.10.0:
--- - MCP: built in since 0.99, but read only from `~/.pi/agent/mcp.json` and `.pi/mcp.json`, with no
---   flag for a config of one run. An extension can call `pi.registerMcpServer(name, config)`,
---   which adds a server to the current session only (nothing is saved), `config` an `mcpServers`
---   entry: `command`, `args`, `env`, `exposure`, `timeout`, `description`. `-e <path>`
---   (repeatable) loads an extension file for this run, through jiti: TypeScript or plain JS, no
---   install. So duet writes one, `pi/duet.ts` in the run dir (M.extension_source), which registers
---   `duet`. `exposure = "direct"`: the default (`codemode`) declares no tool to the model, only a
---   script runner that reaches them. `timeout` is in seconds (default 60) per request:
---   `tool_timeout_ms`, exact: a fraction is allowed, and rounding up could take duet's largest
---   value past Node's largest timer, which then fires at once. The first prompt waits up to
---   10 s for a server with `direct` tools.
---   Rejected: an MCP client of duet's own in the extension (more code, when pi has one), and the
---   third-party pi-mcp-adapter (another install, and it changes pi's global settings).
---   Caveats: a server named `duet` in the user's `mcp.json` (or the project's) takes precedence
---   over the registration. An extension that replaces the built-in MCP support (pi-mcp-adapter)
---   makes the registration an extension error. A pi before 0.99 has no `registerMcpServer`: the
---   extension then only tells the user, at the session's start, that duet's tools are off. pi
---   expands `${VAR}` in an `env` value and runs one that starts with `!` as a command; duet's
---   values (a socket, absolute paths, a session id, a log level) are neither.
--- - System prompt: `--append-system-prompt <text|path>` (repeatable) appends the text, or the
---   contents of the file when the path exists: duet's is `system-prompt.md` in the run dir.
--- - Skills: `--skill <path>` (repeatable) loads a skill directory with `SKILL.md` (Agent Skills
---   frontmatter: `name`, `description`); one per skill, `skills/<name>/` in the run dir. pi lists
---   them as `/skill:<name>`. On a name collision pi keeps the first skill it finds.
--- - `pi --version` prints `1.10.0`.
--- - The TUI: Enter submits, Shift+Enter adds a line. `@` opens a file search that inserts a plain
---   path, so a file reference is a plain path.
--- - No hooks: no plan review (pi has no plan mode), no status. duet does not read its screen (no
---   read_screen): a send waits only for its start-up (its output going quiet), not for a dialog
---   (|duet-agents-example|).

local utf8 = require("duet.utf8")

local M = {}

M.name = "pi"
M.cmd = { "pi" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
}

-- The first pi with built-in MCP support and `registerMcpServer`.
M.MCP_VERSION = "0.99.0"

-- Under the run dir: the system prompt, the extension that registers duet's MCP server, and the
-- skills, one directory each.
M.SYSTEM_PROMPT_FILE = "system-prompt.md"
M.EXTENSION_FILE = "pi/duet.ts"
M.SKILLS_DIR = "skills"

-- What the server tells pi of itself (its tool search ranks the server's tools by it).
local DESCRIPTION = "duet.nvim: the Neovim this pi runs in: open files, show documents, ask for reviews"

-- What the extension says, at the session's start, in a pi without registerMcpServer.
local NO_MCP = "duet: this pi has no MCP support (0.99 or later has it): duet's tools are off"

---The JSON text of `value`, a JavaScript literal too. A string in it that is not valid UTF-8
---(which JSON text must be) is refused rather than repaired: it throws, and duet.launch reports it.
---@param value any
---@return string
local function json(value)
  local bad = utf8.find_invalid(value)
  if bad then
    error(
      ("pi: cannot write %s: '%s' is not valid UTF-8, which it must be"):format(M.EXTENSION_FILE, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

---The MCP server's config for `pi.registerMcpServer`: duet's bridge as a stdio server, its tools
---declared to the model (`direct`), and `tool_timeout_ms` as its timeout in seconds, exact.
---Pure.
---@param spec duet.LaunchSpec
---@return table
function M.server_config(spec)
  local mcp = assert(spec.mcp, "pi: no mcp in the spec")
  local env = mcp.env or {}
  return {
    command = mcp.command[1],
    args = vim.list_slice(mcp.command, 2),
    -- An object even when empty: `[]` is not one.
    env = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
    exposure = "direct",
    timeout = spec.tool_timeout_ms and spec.tool_timeout_ms / 1000 or nil,
    description = DESCRIPTION,
  }
end

---The source of the extension that registers duet's MCP server: plain JavaScript (pi loads `.ts`
---through jiti), the server's config one JSON line, `const server = <json>;`. Pure. Throws for a
---value that is not valid UTF-8.
---@param spec duet.LaunchSpec
---@return string
function M.extension_source(spec)
  local mcp = assert(spec.mcp, "pi: no mcp in the spec")
  local server = json(M.server_config(spec))
  return table.concat({
    "// duet.nvim: duet's MCP server, registered for this pi session only. Written by duet.",
    "const name = " .. json(mcp.name) .. ";",
    "const server = " .. server .. ";",
    "",
    "export default function (pi) {",
    '  if (typeof pi.registerMcpServer !== "function") {',
    '    pi.on("session_start", (_event, ctx) => {',
    "      ctx.ui.notify(" .. json(NO_MCP) .. ', "warning");',
    "    });",
    "    return;",
    "  }",
    "  pi.registerMcpServer(name, server);",
    "}",
    "",
  }, "\n")
end

---The text of a skill's SKILL.md (duet.agents.skill_md()), its error worded as this adapter's.
---@param skill duet.LaunchSkill
---@return string
local function skill_file(skill)
  local ok, text = pcall(require("duet.agents").skill_md, skill)
  if not ok then
    error(("pi: cannot write %s/%s/SKILL.md: %s"):format(M.SKILLS_DIR, utf8.repair(skill.name), tostring(text)), 0)
  end
  return text --[[@as string]]
end

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), vim.deepcopy(self.args or {}))
  local env = vim.tbl_extend("force", {}, self.env or {})
  local files = {}

  local function add_file(name, content)
    local path = vim.fs.joinpath(spec.run_dir, name)
    files[#files + 1] = { path = path, content = content }
    return path
  end

  if spec.system_prompt then
    vim.list_extend(argv, { "--append-system-prompt", add_file(M.SYSTEM_PROMPT_FILE, spec.system_prompt) })
  end
  if spec.mcp then
    vim.list_extend(argv, { "-e", add_file(M.EXTENSION_FILE, M.extension_source(spec)) })
  end
  for _, skill in ipairs(spec.skills or {}) do
    local dir = ("%s/%s"):format(M.SKILLS_DIR, skill.name)
    add_file(dir .. "/SKILL.md", skill_file(skill))
    vim.list_extend(argv, { "--skill", vim.fs.joinpath(spec.run_dir, dir) })
  end
  return { argv = argv, env = env, files = files }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`. No `@`: in pi's
---input it opens a file search, which inserts a plain path.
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

---Quote a word for a POSIX shell, for the label of a command.
---@param word string
---@return string
local function shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

---The version in what `pi --version` printed (`1.10.0`): the first version number in it, else its
---first non-blank line, without escape sequences. Pure.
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
---`env`). A version before M.MCP_VERSION is a warning: it has no MCP support, so no duet tools.
function M:health()
  local env = vim.tbl_extend("force", vim.fn.environ(), self.env or {})
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "--version" })
  local label = table.concat(vim.tbl_map(shell_quote, argv), " ")
  local ok, result = pcall(function()
    return vim.system(argv, { text = true, env = env, clear_env = true }):wait(3000) -- convention-ok: sync-wait: a health check, 3 s at most
  end)
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
    return
  end
  if result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
    return
  end
  local version = M.parse_version(result.stdout or "")
  if not version then
    vim.health.warn(label .. " printed no version")
    return
  end
  vim.health.ok("pi version: " .. version)
  local parsed = vim.version.parse(version)
  if parsed and vim.version.lt(parsed, M.MCP_VERSION) then
    vim.health.warn(
      ("pi %s has no MCP support: duet's tools are off in its sessions (it needs %s)"):format(version, M.MCP_VERSION),
      { "Update pi (`pi update`)" }
    )
  end
end

return M
